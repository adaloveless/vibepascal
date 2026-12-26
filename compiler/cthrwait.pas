{
    Multi-threaded compilation: waiting for parts of other units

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
unit cthrwait;

{$i fpcdefs.inc}

interface

    uses
      fmodule,symtype,symdef;

    { Multi-threaded compilation: a unit can be used as soon as its interface is
      done. These wait until something of its implementation is available.
      They return false if it may not be waited for, because that unit uses the
      current one and is later in order. The result does not depend on timing. }
    function thr_wait_module(m:tmodule):boolean;
    function thr_wait_body(pd:tprocdef):boolean;
    function thr_wait_name(pd:tprocdef):boolean;
    function thr_own_def(d:tdef):boolean;
    { has the body of pd been compiled? If it is part of another unit that is
      compiled now the answer is always no, it would depend on timing }
    function thr_is_implemented(pd:tprocdef):boolean;
    { is pd declared as inline? Waits if the implementation can still say so }
    function thr_is_inline(pd:tabstractprocdef):boolean;
    { is the body of pd known to be empty? The same rule }
    function thr_is_empty(pd:tprocdef):boolean;

    type
      tthrwantproc = procedure(m:tmodule);
    var
      { a unit is waited for: if it has not started yet it should start now }
      thr_on_want : tthrwantproc = nil;

implementation

    uses
      symconst,cutils,cclasses,finput,comphook,cthrpool;

    type
      tclosure = (cl_unknown,cl_uses,cl_uses_not);

    { does m (indirectly) use "user"? unknown if a uses clause has not been read }
    function uses_module(m,user:tmodule):tclosure;
      var
        unknown : boolean;

      function search(u:tmodule):boolean;
        var
          uu : tused_unit;
        begin
          result:=false;
          if u.cycle_search_stamp=tmodule.cycle_stamp then
            exit;
          u.cycle_search_stamp:=tmodule.cycle_stamp;
          if u=user then
            exit(true);
          { everything below a finished unit is finished as well }
          if u.state=ms_processed then
            exit;
          { are both uses clauses known? }
          if (u.state<ms_compiling_waitimpl) and
             not ((u.state=ms_load) and u.ppu_waitingfor_crc) then
            unknown:=true;
          uu:=tused_unit(u.used_units.first);
          while assigned(uu) do
            begin
              if search(uu.u) then
                exit(true);
              uu:=tused_unit(uu.next);
            end;
        end;

      begin
        unknown:=false;
        tmodule.increase_cycle_stamp;
        if search(m) then
          result:=cl_uses
        else if unknown then
          result:=cl_unknown
        else
          result:=cl_uses_not;
      end;


    type
      twaitfor = (wf_module,wf_body,wf_name);

      twaitdata = record
        m : tmodule;
        pd : tprocdef;
        what : twaitfor;
      end;
      pwaitdata = ^twaitdata;

    { must work without the lock }
    function is_done(p:pointer):boolean;
      begin
        with pwaitdata(p)^ do
          result:=m.thr_parsed or (m.state>=ms_compiling_waitfinish) or
            ((what=wf_body) and pd.body_ready) or
            ((what=wf_name) and (pd.body_ready or not pd.forwarddef));
      end;


    function thr_wait(m:tmodule;pd:tprocdef;what:twaitfor):boolean;

      var
        data : twaitdata;

      function done:boolean;
        begin
          result:=is_done(@data);
        end;

      var
        known : boolean;
      begin
        data.m:=m;
        data.pd:=pd;
        data.what:=what;
        { nothing to wait for, no lock needed: only this thread changes the list,
          and "done" never becomes false again }
        if not thr_failed then
          begin
            if ((m.thr_seq>0) and (m.thr_seq<current_module.thr_seq)) or
               (current_module.thr_can_wait_for.IndexOf(m)>=0) then
              begin
                if done then
                  exit(true);
              end
            else if not current_module.thr_parsed and
                    (current_module.thr_cannot_wait_for.IndexOf(m)>=0) then
              exit(false);
          end;
        thr_lock;
        known:=current_module.thr_can_wait_for.IndexOf(m)>=0;
        repeat
          if thr_failed then
            begin
              thr_unlock;
              raise ECompilerAbortSilent.Create;
            end;
          { started earlier: can always be waited for. The same when this unit has
            been parsed: then nobody waits for this one any more }
          if not known and
             (current_module.thr_parsed or
              ((m.thr_seq>0) and (m.thr_seq<current_module.thr_seq))) then
            begin
              known:=true;
              current_module.thr_can_wait_for.Add(m);
            end;
          if not known then
            case uses_module(m,current_module) of
              cl_uses_not:
                begin
                  known:=true;
                  current_module.thr_can_wait_for.Add(m);
                end;
              cl_uses:
                begin
                  known:=true;
                  { in a circle only the units that started earlier }
                  if (m.thr_seq=0) or (m.thr_seq>current_module.thr_seq) then
                    begin
                      result:=false;
                      if current_module.thr_cannot_wait_for.IndexOf(m)<0 then
                        current_module.thr_cannot_wait_for.Add(m);
                      thr_unlock;
                      exit;
                    end;
                  current_module.thr_can_wait_for.Add(m);
                end;
              cl_unknown:
                ;
            end;
          if known and done then
            break;
          if assigned(thr_on_want) then
            thr_on_want(m);
          if known then
            thr_blocked_until(@is_done,@data)
          else
            cthrpool.thr_blocked;
        until false;
        thr_unlock;
        result:=true;
      end;


    function thr_wait_module(m:tmodule):boolean;
      begin
        if not thr_active or (m=current_module) then
          result:=(m=current_module) or (m.state>=ms_compiling_waitfinish)
        else
          result:=(m.state=ms_processed) or thr_wait(m,nil,wf_module);
      end;


    function thr_wait_body(pd:tprocdef):boolean;
      var
        m : tmodule;
      begin
        result:=true;
        if not thr_active then
          exit;
        m:=get_module(pd.owner.moduleid);
        if not assigned(m) or (m=current_module) or (m.state=ms_processed) then
          exit;
        result:=thr_wait(m,pd,wf_body);
      end;


    function thr_wait_name(pd:tprocdef):boolean;
      var
        m : tmodule;
      begin
        result:=true;
        m:=get_module(pd.owner.moduleid);
        if not assigned(m) or (m=current_module) or (m.state=ms_processed) or
           not m.thr_names_can_change or
           (assigned(m.thr_names) and assigned(pd.procsym) and
            (m.thr_names.FindIndexOf(pd.procsym.name)<0)) then
          exit;
        result:=thr_wait(m,pd,wf_name);
      end;


    function thr_own_def(d:tdef):boolean;
      begin
        result:=assigned(current_module) and (d.owner.moduleid=current_module.moduleid);
      end;


    { is pd part of another unit that is compiled now? }
    function compiled_by_other(pd:tprocdef):boolean;
      var
        m : tmodule;
      begin
        result:=false;
        if not thr_active or not assigned(pd.owner) then
          exit;
        m:=get_module(pd.owner.moduleid);
        result:=assigned(m) and (m<>current_module) and not m.fromppu;
      end;


    function thr_is_implemented(pd:tprocdef):boolean;
      begin
        result:=not compiled_by_other(pd) and pd.is_implemented;
      end;


    function thr_is_empty(pd:tprocdef):boolean;
      begin
        result:=pd.isempty and not compiled_by_other(pd);
      end;


    function thr_is_inline(pd:tabstractprocdef):boolean;
      var
        m : tmodule;
      begin
        result:=po_inline in pd.procoptions;
        if (pd.typ<>procdef) or not compiled_by_other(tprocdef(pd)) then
          exit;
        { declared as inline in the interface }
        if result and not tprocdef(pd).late_inline then
          exit;
        m:=get_module(pd.owner.moduleid);
        result:=assigned(m.thr_inline_names) and
          assigned(tprocdef(pd).procsym) and
          (m.thr_inline_names.FindIndexOf(tprocdef(pd).procsym.name)>=0) and
          thr_wait_body(tprocdef(pd)) and
          (po_inline in pd.procoptions);
      end;

end.
