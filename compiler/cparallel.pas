{
    Multi-process parallel compilation (-j<n>)

    This program is free software; you can redistribute it and/or modify
    it under the terms of the GNU General Public License as published by
    the Free Software Foundation; either version 2 of the License, or
    (at your option) any later version.

    This program is distributed in the hope that it will be useful,
    but WITHOUT ANY WARRANTY; without even the implied warranty of
    MERCHANTABILITY or FITNESS FOR A PARTICULAR PURPOSE.  See the
    GNU General Public License for more details.

 ****************************************************************************
}
{ How it works

  The compiler started by the user (the parent) starts n copies of itself with
  the same command line (the workers) and waits for them. Every worker walks
  through the complete program in the normal order, but when it arrives at the
  implementation of a unit it first tries to claim that unit:

    - claimed: the unit is compiled normally, .o and .ppu are written
    - claimed by another worker ("foreign"): the bodies are skipped, except
      those other units can need (inline, generics), and nothing is written

  A worker stops when only the main program is left. It cannot know the
  implementation crc of foreign units, so it writes its .ppu files under a
  temporary name; the parent fills in the crcs, renames them, and then does a
  normal compile that loads all those units, compiles the program and links.

  A unit whose .ppu would refer to something that only got its number inside a
  foreign implementation is not published; the parent compiles it itself.

  When a worker fails for whatever reason, everything the workers did is
  dropped and the parent compiles as if -j was not given. So errors are always
  reported by a normal compile. }
unit cparallel;

{$i fpcdefs.inc}

interface

    uses
      globtype;

    var
      { number of workers asked for with -j: 0=off, -1=one per cpu }
      parallel_jobs : longint = 0;
      { this process is a worker }
      parallel_worker : boolean = false;

    { worker: try to become the owner of this unit }
    function parallel_claim(const modname:string):boolean;
    { worker: name to use for writing a .ppu file }
    function parallel_ppuname(const ppufilename:TPathStr):TPathStr;
    { worker: a .ppu file has been written }
    procedure parallel_publish(const modname:string;const ppufilename:TPathStr;crc,intfcrc:cardinal;usable:boolean);
    { worker: all units are done, does not return }
    procedure parallel_worker_done;
    { worker: the source could not be handled, does not return }
    procedure parallel_worker_failed;
    function cpu_count:longint;
    { returns a reason if this compilation cannot be split }
    function not_possible:string;
    { parent: compile the units with parallel_jobs workers }
    procedure parallel_run_workers;

implementation

    uses
{$ifdef windows}
      windows,
{$endif windows}
{$ifdef hasunix}
      baseunix,unix,
{$endif hasunix}
{$ifdef linux}
      syscall,
{$endif linux}
      sysutils,
      cutils,cclasses,systems,globals,verbose,comphook,entfile,ppu;

    const
      parallel_env = 'VIBEPASCAL_PARALLEL_WORKER';
      parallel_ext = '.par';
      msgmark = #1;

    var
      workerdir : ansistring;
      workernr : longint;
      claimed : TFPHashList;
      pubfile,
      msgfile : text;
      old_do_comment : tcommentfunction;

{*****************************************************************************
                                   Worker
*****************************************************************************}

    function upper_name(const s:string):string;
      begin
        result:=upper(s);
      end;


    function parallel_claim(const modname:string):boolean;
      var
        n : string;
        i : longint;
      begin
        n:=upper_name(modname);
        i:=claimed.FindIndexOf(n);
        if i>=0 then
          exit(ptruint(claimed[i])=1);
        { creating a directory is atomic everywhere }
{$push}{$i-}
        mkdir(workerdir+'u_'+n);
{$pop}
        result:=ioresult=0;
        if result then
          begin
            claimed.Add(n,pointer(ptruint(1)));
            writeln(pubfile,'C',n);
            flush(pubfile);
          end
        else
          begin
            { only "already exists" means that another worker has it }
            if not DirectoryExists(workerdir+'u_'+n) then
              halt(1);
            claimed.Add(n,pointer(ptruint(2)));
          end;
      end;


    function parallel_ppuname(const ppufilename:TPathStr):TPathStr;
      begin
        result:=ppufilename;
        if parallel_worker then
          result:=result+parallel_ext;
      end;


    procedure parallel_publish(const modname:string;const ppufilename:TPathStr;crc,intfcrc:cardinal;usable:boolean);
      begin
        writeln(pubfile,'P',hexstr(crc,8),hexstr(intfcrc,8),ord(usable),upper_name(modname),'|',ExpandFileName(ppufilename));
        flush(pubfile);
      end;


    procedure parallel_worker_done;
      begin
        if status.errorcount<>0 then
          halt(1);
        close(msgfile);
        writeln(pubfile,'E');
        close(pubfile);
        halt(0);
      end;


    procedure parallel_worker_failed;
      begin
        quiet_comments:=false;
        Comment(V_Fatal or V_LineInfo,'-j: cannot skip this body');
      end;


    { all messages go to a file, preceded by the unit they belong to. The parent
      shows those of the units this worker owns }
    function worker_comment(level:longint;const s:ansistring):boolean;
      var
        old_redir,old_stderr,old_bug : boolean;
        old_file : text;
      begin
        writeln(msgfile,msgmark,hexstr(level,8),upper_name(status.currentmodule));
        old_redir:=status.use_redir;
        old_stderr:=status.use_stderr;
        old_bug:=status.use_bugreport;
        old_file:=status.redirfile;
        status.use_redir:=true;
        status.use_stderr:=false;
        status.use_bugreport:=false;
        flush(msgfile);
        status.redirfile:=msgfile;
        result:=old_do_comment(level,s);
        msgfile:=status.redirfile;
        status.redirfile:=old_file;
        status.use_redir:=old_redir;
        status.use_stderr:=old_stderr;
        status.use_bugreport:=old_bug;
      end;


    procedure init_worker;
      var
        s : ansistring;
        i : longint;
      begin
        s:=GetEnvironmentVariable(parallel_env);
        i:=pos(':',s);
        if i=0 then
          exit;
        workernr:=StrToIntDef(copy(s,1,i-1),0);
        workerdir:=copy(s,i+1,length(s));
        parallel_worker:=true;
        claimed:=TFPHashList.Create;
        assign(pubfile,workerdir+'pub'+tostr(workernr));
        rewrite(pubfile);
        assign(msgfile,workerdir+'msg'+tostr(workernr));
        rewrite(msgfile);
        old_do_comment:=do_comment;
        do_comment:=@worker_comment;
      end;

{*****************************************************************************
                              Process handling
*****************************************************************************}

    function cpu_count:longint;
{$if defined(linux)}
      var
        mask : array[0..127] of byte;
        i,n : longint;
      begin
        result:=0;
        fillchar(mask,sizeof(mask),0);
        n:=do_syscall(syscall_nr_sched_getaffinity,0,sizeof(mask),tsysparam(@mask));
        if n>0 then
          for i:=0 to sizeof(mask)*8-1 do
            if (mask[i shr 3] and (1 shl (i and 7)))<>0 then
              inc(result);
        if result<1 then
          result:=1;
      end;
{$elseif defined(windows)}
      var
        si : system_info;
      begin
        GetSystemInfo(si);
        result:=si.dwNumberOfProcessors;
      end;
{$else}
      begin
        result:=4;
      end;
{$endif}


    type
{$if defined(windows)}
      tworkerhandle = THandle;
{$else}
      tworkerhandle = longint;
{$endif}
      tworkers = array of tworkerhandle;

{$if defined(hasunix)}
    function start_worker(const env:ansistring;out h:tworkerhandle):boolean;
      var
        exe,s : ansistring;
        newenv : array of pchar;
        n : longint;
      begin
        exe:=exepath+ExtractFileName(system.paramstr(0));
        s:=parallel_env+'='+env;
        n:=0;
        while assigned(envp[n]) do
          inc(n);
        setlength(newenv,n+2);
        if n>0 then
          move(envp^,newenv[0],n*sizeof(pchar));
        newenv[n]:=pchar(s);
        newenv[n+1]:=nil;
        h:=fpfork;
        if h=0 then
          begin
            fpexecve(exe,argv,@newenv[0]);
            fpexit(127);
          end;
        result:=h>0;
      end;


    { waits for one worker to stop, returns its index }
    function wait_worker(var w:tworkers;out ok:boolean):longint;
      var
        pid,st : longint;
      begin
        repeat
          st:=0;
          pid:=fpwaitpid(-1,st,0);
          if pid<0 then
            begin
              if fpgeterrno=ESysEINTR then
                continue;
              ok:=false;
              exit(-1);
            end;
          for result:=0 to high(w) do
            if w[result]=pid then
              begin
                ok:=wifexited(st) and (wexitstatus(st)=0);
                w[result]:=0;
                exit;
              end;
        until false;
      end;


    procedure kill_worker(h:tworkerhandle);
      begin
        fpkill(h,SIGKILL);
      end;
{$elseif defined(windows)}
    function start_worker(const env:ansistring;out h:tworkerhandle):boolean;
      var
        si : TStartupInfoW;
        pi : TProcessInformation;
        cmd : unicodestring;
      begin
        fillchar(si,sizeof(si),0);
        si.cb:=sizeof(si);
        fillchar(pi,sizeof(pi),0);
        { CreateProcessW may write to the command line }
        cmd:=unicodestring(GetCommandLineW);
        uniquestring(cmd);
        SetEnvironmentVariableA(parallel_env,pchar(env));
        result:=CreateProcessW(nil,pwidechar(cmd),nil,nil,true,0,nil,nil,si,pi);
        SetEnvironmentVariableA(parallel_env,nil);
        h:=pi.hProcess;
        if result then
          CloseHandle(pi.hThread);
      end;


    function wait_worker(var w:tworkers;out ok:boolean):longint;
      var
        h : array[0..MAXIMUM_WAIT_OBJECTS-1] of THandle;
        idx : array[0..MAXIMUM_WAIT_OBJECTS-1] of longint;
        i,n : longint;
        r,code : dword;
      begin
        ok:=false;
        n:=0;
        for i:=0 to high(w) do
          if w[i]<>0 then
            begin
              h[n]:=w[i];
              idx[n]:=i;
              inc(n);
            end;
        r:=WaitForMultipleObjects(n,@h,false,INFINITE);
        if r>=dword(n) then
          exit(-1);
        result:=idx[r];
        code:=1;
        ok:=GetExitCodeProcess(h[r],code) and (code=0);
        CloseHandle(h[r]);
        w[result]:=0;
      end;


    procedure kill_worker(h:tworkerhandle);
      begin
        TerminateProcess(h,1);
      end;
{$else}
    function start_worker(const env:ansistring;out h:tworkerhandle):boolean;
      begin
        h:=0;
        result:=false;
      end;

    function wait_worker(var w:tworkers;out ok:boolean):longint;
      begin
        ok:=false;
        result:=-1;
      end;

    procedure kill_worker(h:tworkerhandle);
      begin
      end;
{$endif}

{*****************************************************************************
                                   Parent
*****************************************************************************}

    type
      tpublished = class
        ppuname : TPathStr;
        crc,intfcrc : cardinal;
        usable : boolean;
      end;

    { fill in the crcs of the used units that were compiled by other workers.
      Returns false if this .ppu cannot be used }
    function patch_ppu(const fn:TPathStr;units:TFPHashObjectList):boolean;
      var
        f : file;
        buf : array of byte;
        e : tentry;
        size,p,q,stop : longint;
        name : string;
        u : tpublished;
        crc : cardinal;
        changed : boolean;
      begin
        result:=false;
        assign(f,fn);
{$push}{$i-}
        reset(f,1);
        if ioresult<>0 then
          exit;
        size:=filesize(f);
        setlength(buf,size);
        if size>0 then
          blockread(f,buf[0],size);
        if (ioresult<>0) or (size<sizeof(tppuheader)) then
          begin
            close(f);
            if ioresult<>0 then ;
            exit;
          end;
        result:=true;
        changed:=false;
        p:=sizeof(tppuheader);
        while p+sizeof(tentry)<=size do
          begin
            move(buf[p],e,sizeof(e));
            inc(p,sizeof(e));
            if (e.size<0) or (e.size>size-p) then
              begin
                result:=false;
                break;
              end;
            if (e.id=mainentryid) and (e.nr=ibloadunit) then
              begin
                q:=p;
                stop:=p+e.size;
                while q<stop do
                  begin
                    move(buf[q],name[0],buf[q]+1);
                    inc(q,length(name)+1);
                    u:=tpublished(units.Find(upper_name(name)));
                    if assigned(u) then
                      begin
                        move(buf[q+4],crc,4);
                        if (crc<>u.intfcrc) or not u.usable then
                          result:=false;
                        move(u.crc,buf[q],4);
                        changed:=true;
                      end;
                    inc(q,12);
                  end;
              end;
            inc(p,e.size);
          end;
        if result and changed then
          begin
            seek(f,0);
            blockwrite(f,buf[0],size);
          end;
        close(f);
        if ioresult<>0 then
          result:=false;
{$pop}
      end;


    procedure show_messages(const fn:ansistring;owned:TFPHashList);
      var
        f : text;
        s : ansistring;
        show : boolean;
        level : longint;
      begin
        assign(f,fn);
{$push}{$i-}
        reset(f);
{$pop}
        if ioresult<>0 then
          exit;
        show:=false;
        while not eof(f) do
          begin
            readln(f,s);
            if (s<>'') and (s[1]=msgmark) then
              begin
                show:=owned.FindIndexOf(copy(s,10,255))>=0;
                if show then
                  begin
                    level:=longint(StrToInt64Def('$'+copy(s,2,8),0));
                    if (level and V_Warning)<>0 then
                      inc(status.countWarnings)
                    else if (level and V_Note)<>0 then
                      inc(status.countNotes)
                    else if (level and V_Hint)<>0 then
                      inc(status.countHints);
                  end;
              end
            else if show then
              begin
                if status.use_stderr then
                  writeln(StdErr,s)
                else if status.use_redir then
                  writeln(status.redirfile,s)
                else
                  writeln(s);
              end;
          end;
        close(f);
      end;


    procedure remove_dir(const dir:ansistring);
      var
        sr : TSearchRec;
      begin
        { contains only what the workers created: files and empty directories }
        if dir='' then
          exit;
        if FindFirst(dir+'*',faAnyFile,sr)=0 then
          repeat
            if (sr.name='.') or (sr.name='..') then
              continue;
            if (sr.attr and faDirectory)<>0 then
              RemoveDir(dir+sr.name)
            else
              SysUtils.DeleteFile(dir+sr.name);
          until FindNext(sr)<>0;
        FindClose(sr);
        RemoveDir(ExcludeTrailingPathDelimiter(dir));
      end;


    { returns a reason if this compilation cannot be split }
    function not_possible:string;
      begin
        result:='';
        if target_info.endian<>source_info.endian then
          result:='target has a different endianness'
        else if [cs_asm_extern,cs_asm_leave]*init_settings.globalswitches<>[] then
          result:='external assembler used'
        else if not(af_outputbinary in target_asm.flags) then
          result:='external assembler used'
        else if (cs_link_smart in init_settings.globalswitches) and
                not(tf_smartlink_sections in target_info.flags) then
          result:='smartlinking with libraries'
        else if cs_opt_autoinline in init_settings.optimizerswitches then
          result:='automatic inlining needs all bodies'
        else if (init_settings.dowpoptimizerswitches<>[]) or (init_settings.genwpoptimizerswitches<>[]) then
          result:='whole program optimization needs all units';
      end;


    procedure parallel_run_workers;
      var
        dir,s,why : ansistring;
        w : tworkers;
        units : TFPHashObjectList;
        owned : TFPHashList;
        u : tpublished;
        f : text;
        i,j,n,running,done : longint;
        ok,again : boolean;
      begin
        n:=parallel_jobs;
        if n<0 then
          begin
            n:=cpu_count;
            if n>8 then
              n:=8;
          end;
        if n>64 then
          n:=64;
        if parallel_worker or (n<2) then
          exit;
        why:=not_possible;
        if why<>'' then
          begin
            Comment(V_Normal,'Compiling without -j: '+why);
            exit;
          end;
        dir:=IncludeTrailingPathDelimiter(GetTempDir(false))+'vpj'+tostr(GetProcessID)+'_'+
          hexstr(GetTickCount64,8)+DirectorySeparator;
        if not CreateDir(dir) then
          begin
            Comment(V_Normal,'Compiling without -j: cannot create '+dir);
            exit;
          end;
        { nothing buffered may be written twice }
        flush(output);
        setlength(w,n);
        running:=0;
        ok:=true;
        for i:=0 to n-1 do
          begin
            w[i]:=0;
            if ok then
              if start_worker(tostr(i)+':'+dir,w[i]) then
                inc(running)
              else
                begin
                  w[i]:=0;
                  ok:=false;
                end;
          end;
        if not ok then
          for i:=0 to n-1 do
            if w[i]<>0 then
              kill_worker(w[i]);
        while running>0 do
          begin
            i:=wait_worker(w,again);
            if i<0 then
              begin
                ok:=false;
                break;
              end;
            dec(running);
            if not again and ok then
              begin
                { no use to continue }
                ok:=false;
                for j:=0 to n-1 do
                  if w[j]<>0 then
                    kill_worker(w[j]);
              end;
          end;

        { collect what has been written }
        units:=TFPHashObjectList.Create(true);
        done:=0;
        for i:=0 to n-1 do
          begin
            assign(f,dir+'pub'+tostr(i));
{$push}{$i-}
            reset(f);
{$pop}
            if ioresult<>0 then
              continue;
            while not eof(f) do
              begin
                readln(f,s);
                if s='E' then
                  inc(done)
                else if (s<>'') and (s[1]='P') then
                  begin
                    j:=pos('|',s);
                    if units.FindIndexOf(copy(s,19,j-19))>=0 then
                      continue;
                    u:=tpublished.create;
                    u.crc:=cardinal(StrToInt64('$'+copy(s,2,8)));
                    u.intfcrc:=cardinal(StrToInt64('$'+copy(s,10,8)));
                    u.usable:=s[18]='1';
                    u.ppuname:=copy(s,j+1,length(s));
                    units.Add(copy(s,19,j-19),u);
                  end;
              end;
            close(f);
          end;
        if done<>n then
          ok:=false;

        if ok then
          begin
            { a unit using an unusable unit is unusable as well: its stored crc
              will not match }
            repeat
              again:=false;
              for i:=0 to units.count-1 do
                begin
                  u:=tpublished(units[i]);
                  if u.usable and not patch_ppu(u.ppuname+parallel_ext,units) then
                    begin
                      u.usable:=false;
                      again:=true;
                    end;
                end;
            until not again;
          end;
        n:=0;
        for i:=0 to units.count-1 do
          begin
            u:=tpublished(units[i]);
            if ok then
              begin
                { an old .ppu must not be used either }
                SysUtils.DeleteFile(u.ppuname);
                if u.usable and RenameFile(u.ppuname+parallel_ext,u.ppuname) then
                  inc(n);
              end;
            if not ok or not u.usable then
              SysUtils.DeleteFile(u.ppuname+parallel_ext);
          end;

        if ok then
          begin
            for i:=0 to high(w) do
              begin
                owned:=TFPHashList.Create;
                assign(f,dir+'pub'+tostr(i));
                reset(f);
                while not eof(f) do
                  begin
                    readln(f,s);
                    if (s<>'') and (s[1]='C') then
                      begin
                        u:=tpublished(units.Find(copy(s,2,255)));
                        { the parent repeats the messages of what it recompiles }
                        if assigned(u) and u.usable then
                          owned.Add(copy(s,2,255),u);
                      end;
                  end;
                close(f);
                show_messages(dir+'msg'+tostr(i),owned);
                owned.free;
              end;
            { -B has been done }
            do_build:=false;
            Comment(V_Info,tostr(n)+' of '+tostr(units.count)+' units compiled by '+tostr(length(w))+' processes');
          end
        else
          Comment(V_Info,'Parallel compilation failed, compiling with one process');
        units.free;
        remove_dir(dir);
      end;

initialization
  init_worker;
end.
