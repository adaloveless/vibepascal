{
    Multi-threaded compilation (-j<n>)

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

  The main thread loads units and parses interfaces, one after the other. As
  soon as the interfaces used by the implementation of a unit are done, that
  implementation is given to one of the worker threads, which parses it,
  generates the code and writes the object file. All units are in memory only
  once and are shared by all threads.

  Implementations start in a fixed order (thr_seq). A unit that needs an inline
  body or a generic of a unit that is still being compiled waits for it, see
  cthrwait. Which units are waited for depends on the order only, so the result
  is always the same.

  When all units are done the main thread compiles the program and links.

  When anything goes wrong, errors in the source included, all threads stop and
  the compiler starts again without threads. So errors are always reported by a
  normal compilation. }
unit cthrcomp;

{$i fpcdefs.inc}

interface

    { compiles the units used by the main module with several threads, if asked
      for and possible }
    procedure thr_compile_units;
    { this .ppu has been written }
    procedure thr_ppu_written(const fn:string);

implementation

    uses
{$ifdef windows}
      windows,
{$endif windows}
{$ifdef hasunix}
      baseunix,unix,
{$endif hasunix}
      sysutils,
      globtype,cutils,cclasses,systems,globals,verbose,comphook,cfileutl,
      finput,fmodule,ctask,cparallel,cthrwait,ncgrtti,import,export,symbase,cthrpool;

    const
      nothreads_env = 'VIBEPASCAL_NO_THREADS';

    type
      tthrmessage = class
        level : longint;
        text : ansistring;
        module,
        sourceppu,
        sourcepath,
        source : ansistring;
        line,
        column : longint;
        no_init : tmodule;     { see thr_msg_no_init }
      end;

    var
      queue : TFPList;
      seqnr : longint;
      { threads that may compile, and those that do }
      maxactive,
      { units that may be started and not finished, not counting those that others
        wait for }
      maxopen,
      active,
      workers,
      idle : longint;
      wantcrc,
      stopping : boolean;
      { environment variable VIBEPASCAL_THREADS_DEBUG: do not start again when
        something goes wrong, but show what it was }
      debug : boolean;
      unitsdone : longint;
      lastcrc : int64;
      reason : ansistring;
      messages : TFPList;    { a list for every moduleid }
      written : TCmdStrList;
      old_do_comment : tcommentfunction;
      main_status : PCompilerStatus;
      { totals of the workers }
      sum_lines,sum_warnings,sum_notes,sum_hints : longint;


{*****************************************************************************
                                 Messages
*****************************************************************************}

    { messages are kept and shown per unit when all units are done }
    function thr_comment(level:longint;const s:ansistring):boolean;
      var
        m : tthrmessage;
        i : longint;
      begin
        result:=false;
        m:=tthrmessage.create;
        m.level:=level;
        m.text:=s;
        m.module:=status.currentmodule;
        m.sourceppu:=status.currentsourceppufilename;
        m.sourcepath:=status.currentsourcepath;
        m.source:=status.currentsource;
        m.line:=status.currentline;
        m.column:=status.currentcolumn;
        m.no_init:=tmodule(thr_msg_no_init);
        i:=0;
        if assigned(current_module) then
          i:=current_module.moduleid;
        thr_lazy_enter;
        while messages.count<=i do
          messages.add(nil);
        if not assigned(messages[i]) then
          messages[i]:=TFPList.Create;
        TFPList(messages[i]).Add(m);
        thr_lazy_leave;
      end;


    procedure show_messages(show:boolean);
      var
        i,j : longint;
        l : TFPList;
        m : tthrmessage;
      begin
        for i:=0 to messages.count-1 do
          begin
            l:=TFPList(messages[i]);
            if not assigned(l) then
              continue;
            for j:=0 to l.count-1 do
              begin
                m:=tthrmessage(l[j]);
                if assigned(m.no_init) and
                   (m.no_init.moduleflags*[mf_init,mf_finalize]<>[]) then
                  begin
                    if (m.level and V_Hint)<>0 then
                      dec(sum_hints)
                    else if (m.level and V_Note)<>0 then
                      dec(sum_notes);
                  end
                else if show then
                  begin
                    status.currentmodule:=m.module;
                    status.currentsourceppufilename:=m.sourceppu;
                    status.currentsourcepath:=m.sourcepath;
                    status.currentsource:=m.source;
                    status.currentline:=m.line;
                    status.currentcolumn:=m.column;
                    do_comment(m.level,m.text);
                  end;
                m.free;
              end;
            l.free;
          end;
        messages.free;
        messages:=nil;
      end;


    procedure thr_ppu_written(const fn:string);
      begin
        if thr_active then
          written.insert(fn);
      end;

{*****************************************************************************
                                  Workers
*****************************************************************************}

    procedure fail(const s:ansistring);
      begin
        if reason='' then
          reason:=s;
        thr_failed:=true;
        thr_wake_idle(maxint);
        thr_notify;
      end;


    { index of the unit in the queue that can start now, or -1. When many units
      have been started and wait for others, only the units they wait for: every
      started unit needs a thread and memory }
    function next_in_queue:longint;
      begin
        result:=-1;
        if (queue.count=0) or (active>=maxactive) then
          exit;
        if workers-idle<=maxopen then
          exit(0);
        for result:=0 to queue.count-1 do
          if tmodule(queue[result]).thr_wanted then
            exit;
        result:=-1;
      end;


    procedure worker; forward;

    { makes sure that a thread takes the next unit, called with the lock }
    procedure start_next;
      begin
        if next_in_queue<0 then
          exit;
        if idle>0 then
          thr_wake_idle(1)
        else if workers<maxthreads then
          begin
            inc(workers);
            thr_start(1,@worker);
          end
        else if active=0 then
          { everybody waits and nobody is left to do the work }
          fail('too many threads');
      end;


    procedure worker;
      var
        m : tmodule;
        i : longint;
      begin
        InitThreadVerbose;
        status:=main_status^;
        status.verbosity:=thr_verbosity;
        status.errorcount:=0;
        status.compiledlines:=0;
        status.countWarnings:=0;
        status.countNotes:=0;
        status.countHints:=0;
        status.skip_error:=false;
        current_settings:=init_settings;
        current_settings.pmessage:=nil;
        rttiwriter:=trttiwriter.create;
        InitImport;
        InitExport;
        thr_call_inits;
        m:=nil;
        thr_lock;
        try
          try
            while not stopping and not thr_failed do
              begin
                i:=next_in_queue;
                if i<0 then
                  begin
                    inc(idle);
                    thr_wait_idle;
                    dec(idle);
                    continue;
                  end;
                m:=tmodule(queue[i]);
                queue.delete(i);
                m.thr_running:=true;
                inc(active);
                try
                  task_handler.continue_module(m);
                finally
                  thr_release;
                  thr_lock;
                  dec(active);
                  m.thr_running:=false;
                end;
                if status.errorcount<>0 then
                  fail('errors in '+m.modulename^);
                if m.state=ms_processed then
                  inc(unitsdone);
                thr_notify;
              end;
          except
            on e:Exception do
              begin
                if debug and not (e is ECompilerAbortSilent) and (reason='') then
                  DumpExceptionBackTrace(stderr);
                if e is ECompilerAbortSilent then
                  fail('stopped')
                else if assigned(m) then
                  fail(e.classname+' '+e.message+' in '+m.modulename^)
                else
                  fail(e.classname+' '+e.message);
              end;
          end;
        finally
          dec(workers);
          inc(sum_lines,status.compiledlines);
          inc(sum_warnings,status.countWarnings);
          inc(sum_notes,status.countNotes);
          inc(sum_hints,status.countHints);
          thr_release;
          { after a failure memory can be in any state, the process ends soon }
          if not thr_failed then
            begin
              DoneImport;
              DoneExport;
              rttiwriter.free;
              rttiwriter:=nil;
              DoneThreadVerbose;
            end;
        end;
      end;


    { called in the middle of a unit that cannot continue now: let another
      thread use the processor }
    procedure on_block;
      begin
        if (thr_number>0) then
          begin
            dec(active);
            start_next;
          end;
      end;

    { a thread waits for m, called with the lock }
    procedure on_want(m:tmodule);
      var
        i : longint;
      begin
        m.thr_wanted:=true;
        i:=queue.IndexOf(m);
        if i>0 then
          queue.move(i,0);
        { a precompiled unit that needs a last step }
        if (m.state in [ms_load,ms_compiled_waitcrc]) and not wantcrc then
          begin
            wantcrc:=true;
            thr_notify;
          end;
      end;

    procedure on_unblock;
      begin
        if (thr_number>0) then
          inc(active);
      end;

{*****************************************************************************
                                 Main thread
*****************************************************************************}

    { finds the routines for which the implementation specifies another name with
      external, alias, ... The names are collected in m.thr_names, if that is not
      possible every name can change }
    procedure find_changed_names(m:tmodule);

      const
        letters = ['a'..'z','0'..'9','_'];

      function scan(const fn:ansistring;isinclude:boolean):boolean;
        var
          f : file;
          s,dir : ansistring;
          n : longint;

        function skip_spaces(i:longint):longint;
          begin
            while (i<=length(s)) and (s[i] in [' ',#9,#10,#13]) do
              inc(i);
            result:=i;
          end;

        { stores the name of the last routine before position i }
        procedure add_name(list:TFPHashList;i:longint);
          var
            j : longint;
            name : string;
          begin
            while i>1 do
              begin
                if (s[i] in ['p','f']) and not (s[i-1] in letters) then
                  begin
                    if copy(s,i,9)='procedure' then
                      j:=i+9
                    else if copy(s,i,8)='function' then
                      j:=i+8
                    else
                      j:=0;
                    if j>0 then
                      begin
                        repeat
                          j:=skip_spaces(j);
                          name:='';
                          while (j<=length(s)) and (s[j] in letters) do
                            begin
                              name:=name+s[j];
                              inc(j);
                            end;
                          j:=skip_spaces(j);
                          if (j>length(s)) or (s[j]<>'.') then
                            break;
                          inc(j);
                        until false;
                        if name<>'' then
                          begin
                            name:=upper(name);
                            if list.FindIndexOf(name)<0 then
                              list.Add(name,m);
                            exit;
                          end;
                      end;
                  end;
                dec(i);
              end;
          end;

        { finds directives: "; w", in case of public only if a name can follow }
        procedure find(list:TFPHashList;const w:ansistring);
          var
            i,j : longint;
          begin
            i:=pos(w,s);
            while i>0 do
              begin
                j:=i-1;
                while (j>0) and (s[j] in [' ',#9,#10,#13]) do
                  dec(j);
                { there can be a comment in front of it }
                if (j>0) and (s[j] in [';','}',')']) then
                  begin
                    j:=skip_spaces(i+length(w));
                    if (w<>'public') or
                       ((j<=length(s)) and
                        ((s[j] in [';','[','{']) or (copy(s,j,4)='name') or (copy(s,j,5)='alias'))) then
                      add_name(list,i);
                  end;
                i:=pos(w,s,i+length(w));
              end;
          end;

        { files included with $i or $include }
        function find_includes(const w:ansistring):boolean;
          var
            i,j : longint;
            inc_name : ansistring;
          begin
            result:=true;
            i:=pos(w,s);
            while i>0 do
              begin
                j:=i+length(w);
                while (j<=length(s)) and (s[j]<>'}') do
                  inc(j);
                inc_name:=trim(copy(s,i+length(w),j-i-length(w)));
                { %name% is a string }
                if (inc_name<>'') and (inc_name[1]<>'%') then
                  begin
                    if inc_name[1]='''' then
                      inc_name:=copy(inc_name,2,length(inc_name)-2);
                    if not scan(dir+inc_name,true) then
                      exit(false);
                  end;
                i:=pos(w,s,i+length(w));
              end;
          end;

        begin
          result:=false;
          dir:=extractfilepath(fn);
          assign(f,fn);
{$push}{$i-}
          filemode:=0;
          reset(f,1);
          if ioresult<>0 then
            exit;
          n:=filesize(f);
          setlength(s,n);
          inc(m.thr_size,n);
          if n>0 then
            blockread(f,s[1],n,n);
          close(f);
          if ioresult<>0 then
            exit;
{$pop}
          s:=SysUtils.LowerCase(s);
          if not isinclude then
            begin
              n:=pos('implementation',s);
              if n>0 then
                delete(s,1,n);
            end;
          find(m.thr_names,'external');
          find(m.thr_names,'weakexternal');
          find(m.thr_names,'alias');
          find(m.thr_names,'public');
          find(m.thr_names,'syscall');
          find(m.thr_inline_names,'inline');
          result:=find_includes('{$i ') and find_includes('{$include ');
        end;

      begin
        m.thr_scanned:=true;
        m.thr_names_can_change:=true;
        if not assigned(m.sourcefiles) or not assigned(m.sourcefiles.get_file(1)) then
          exit;
        m.thr_names:=TFPHashList.Create;
        m.thr_inline_names:=TFPHashList.Create;
        if not scan(m.sourcefiles.get_file(1).path+m.sourcefiles.get_file(1).name,false) then
          begin
            FreeAndNil(m.thr_names);
            FreeAndNil(m.thr_inline_names);
          end
        else if m.thr_names.count=0 then
          m.thr_names_can_change:=false;
      end;


    { gives the implementations that can be compiled to the workers }
    procedure enqueue;
      var
        m,w : tmodule;
        added : boolean;
        i : longint;
      begin
        added:=false;
        m:=tmodule(loaded_units.first);
        while assigned(m) do
          begin
            if not m.is_initial and not m.fromppu and not m.thr_running and
               not m.do_reload and not m.do_recompile and
               (queue.IndexOf(m)<0) and
               (((m.state=ms_compiling_waitimpl) and m.usedunitsloaded(false,w)) or
                ((m.state=ms_compiling_waitfinish) and m.nowaitingforunits(w))) then
              begin
                if m.thr_seq=0 then
                  begin
                    inc(seqnr);
                    m.thr_seq:=seqnr;
                    if not m.thr_scanned then
                      find_changed_names(m);
                  end;
                i:=0;
                while (i<queue.count) and (tmodule(queue[i]).thr_size>=m.thr_size) do
                  inc(i);
                queue.insert(i,m);
                added:=true;
              end;
            m:=tmodule(m.next);
          end;
        if added then
          thr_wake_idle(maxactive-active);
        { all threads can be waiting }
        if idle=0 then
          start_next;
      end;


    { loads or parses one interface, returns false if there is nothing to do }
    function interface_step(out flagged:boolean):boolean;
      var
        m,w : tmodule;
      begin
        result:=false;
        flagged:=false;
        m:=tmodule(loaded_units.first);
        while assigned(m) do
          begin
            if m.do_recompile and (m.thr_seq=0) and not m.interface_compiled and
               (m.state=ms_compile) then
              begin
                { nobody has used anything of it }
                task_handler.recompile_module(m);
                set_current_module(nil);
                exit(true);
              end
            else if m.do_reload or m.do_recompile then
              flagged:=true
            else if (m.state in [ms_registered,ms_load,ms_compile,ms_compiling_waitintf]) and
                    not m.thr_running and
                    not ((m.state=ms_load) and m.ppu_waitingfor_crc) and
                    task_handler.cancontinue(m,w) then
              begin
                task_handler.continue_module(m);
                { before another thread can use this unit }
                if m.interface_compiled and not m.fromppu and not m.thr_scanned then
                  find_changed_names(m);
                exit(true);
              end;
            m:=tmodule(m.next);
          end;
      end;


    { writes the .ppu files of circular units, if everything they use is done }
    function crc_step:boolean;

      function waits(m:tmodule):boolean;
        begin
          result:=not m.thr_running and
            ((m.state=ms_compiled_waitcrc) or
             ((m.state=ms_load) and m.ppu_waitingfor_crc));
        end;

      var
        m,w : tmodule;
      begin
        result:=false;
        wantcrc:=false;
        lastcrc:=thr_now;
        m:=tmodule(loaded_units.first);
        while assigned(m) and not waits(m) do
          m:=tmodule(m.next);
        if not assigned(m) then
          exit;
        task_handler.update_circular_unit_groups;
        tmodule.increase_cycle_stamp;
        task_handler.search_finished_scc(main_module);
        while assigned(m) do
          begin
            if waits(m) and
               not m.do_reload and not m.do_recompile and
               not m.scc_finished and task_handler.cancontinue(m,w) and
               { the circles are searched from the main module, units that are not
                 (yet) connected to it are not found that way }
               (m.find_used_unit_compiling=nil) then
              begin
                if task_handler.continue_module(m) then
                  inc(unitsdone);
                if not waits(m) then
                  result:=true;
                thr_let_others_in;
              end;
            m:=tmodule(m.next);
          end;
      end;


    procedure restart_without_threads;
{$if defined(hasunix)}
      var
        exe,s : ansistring;
        newenv : array of pchar;
        n : longint;
      begin
        exe:=exepath+ExtractFileName(system.paramstr(0));
        s:=nothreads_env+'=1';
        n:=0;
        while assigned(envp[n]) do
          inc(n);
        setlength(newenv,n+2);
        if n>0 then
          move(envp^,newenv[0],n*sizeof(pchar));
        newenv[n]:=pchar(s);
        newenv[n+1]:=nil;
        fpexecve(exe,argv,@newenv[0]);
        writeln(stderr,'Fatal: cannot start ',exe);
        halt(1);
      end;
{$elseif defined(windows)}
      var
        si : TStartupInfoW;
        pi : TProcessInformation;
        cmd : unicodestring;
        code : dword;
      begin
        fillchar(si,sizeof(si),0);
        si.cb:=sizeof(si);
        fillchar(pi,sizeof(pi),0);
        cmd:=unicodestring(GetCommandLineW);
        uniquestring(cmd);
        SetEnvironmentVariableA(nothreads_env,'1');
        code:=1;
        if CreateProcessW(nil,pwidechar(cmd),nil,nil,true,0,nil,nil,si,pi) then
          begin
            WaitForSingleObject(pi.hProcess,INFINITE);
            GetExitCodeProcess(pi.hProcess,code);
          end
        else
          writeln(stderr,'Fatal: cannot start the compiler again');
        ExitProcess(code);
      end;
{$else}
      begin
        halt(1);
      end;
{$endif}


    procedure thr_compile_units;
      var
        n : longint;
        why : ansistring;
        flagged : boolean;
        p : TCmdStrListItem;
      begin
        if parallel_jobs=0 then
          exit;
{$ifndef hasthreads}
        parallel_run_workers;
        exit;
{$endif}
        if GetEnvironmentVariable(nothreads_env)<>'' then
          exit;
        debug:=GetEnvironmentVariable('VIBEPASCAL_THREADS_DEBUG')<>'';
        n:=parallel_jobs;
        if n<0 then
          begin
            n:=cpu_count;
            if n>8 then
              n:=8;
          end;
        if n>64 then
          n:=64;
        if n<2 then
          exit;
        why:=not_possible;
        if why<>'' then
          begin
            Comment(V_Normal,'Compiling without -j: '+why);
            exit;
          end;

        thr_init;
        lastcrc:=0;
        queue:=TFPList.Create;
        messages:=TFPList.Create;
        written:=TCmdStrList.Create;
        seqnr:=0;
        maxactive:=n;
        maxopen:=4*n;
        active:=0;
        idle:=0;
        stopping:=false;
        unitsdone:=0;
        workers:=n;
        main_status:=@status;
        thr_verbosity:=status.verbosity;
        mainmsg:=msg;
        { these are cached }
        GetCurrentDir;
        thr_on_block:=@on_block;
        thr_on_unblock:=@on_unblock;
        thr_on_want:=@on_want;
        old_do_comment:=do_comment;
        do_comment:=@thr_comment;
        thr_active:=true;
        thr_lock;
        thr_start(n,@worker);
        try
          { this reads the uses clause of the program }
          task_handler.continue_module(main_module);
          if main_module.state<ms_compiled then
            while not thr_failed do
              begin
                enqueue;
                if wantcrc and (thr_now-lastcrc>30) then
                  begin
                    crc_step;
                    thr_let_others_in;
                  end;
                if interface_step(flagged) then
                  begin
                    if status.errorcount<>0 then
                      fail('errors');
                    { give the others a chance to get the lock }
                    thr_let_others_in;
                    continue;
                  end;
                { searching the circles takes a while and nobody waits for it }
                if (((queue.count=0) and (active=0)) or (thr_now-lastcrc>1000) or
                    (wantcrc and (thr_now-lastcrc>30))) and crc_step then
                  continue;
                if (queue.count=0) and (active=0) then
                  begin
                    if not flagged then
                      break;
                    task_handler.processqueue(true);
                    continue;
                  end;
                thr_wait;
              end;
        except
          on e:Exception do
            begin
              if debug then
                DumpExceptionBackTrace(stderr);
              fail('main '+e.classname+' '+e.message);
            end;
        end;
        stopping:=true;
        thr_wake_idle(maxint);
        thr_notify;
        thr_release;
        thr_join;
        thr_active:=false;
        do_comment:=old_do_comment;
        if thr_failed then
          begin
            if debug then
              begin
                show_messages(true);
                writeln(stderr,'threads failed: ',reason);
                flush(stderr);
                halt(99);
              end;
            flush(output);
            p:=TCmdStrListItem(written.first);
            while assigned(p) do
              begin
                SysUtils.DeleteFile(p.str);
                p:=TCmdStrListItem(p.next);
              end;
            restart_without_threads;
          end;
        show_messages(true);
        inc(status.compiledlines,sum_lines);
        inc(status.countWarnings,sum_warnings);
        inc(status.countNotes,sum_notes);
        inc(status.countHints,sum_hints);
        Comment(V_Info,tostr(unitsdone)+' units compiled by '+tostr(n)+' threads');
        written.free;
        queue.free;
        thr_done;
      end;

end.
