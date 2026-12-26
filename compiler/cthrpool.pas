{
    Locks and worker threads for multi-threaded compilation (-j<n>)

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

  Loading units, parsing interfaces and all scheduling is done while holding
  one lock (thr_lock). The implementation of a unit is parsed and compiled
  without that lock, by several threads at the same time.

  State that belongs to the unit being compiled is in threadvars. Units whose
  interface is complete are shared. The few things that are still filled in
  later (parameter locations, mangled names, ...) are protected by thr_lazy. }
unit cthrpool;

{$i fpcdefs.inc}

interface

    const
      maxthreads = 1000;

    type
      tthrproc = procedure;
      tthrcheck = function(p:pointer):boolean;

    var
      { called when a thread is about to wait in the middle of a unit }
      thr_on_block : tthrproc = nil;
      thr_on_unblock : tthrproc = nil;
      { more than one thread may be compiling }
      thr_active : boolean = false;
      { message verbosity of the command line, every unit starts with it }
      thr_verbosity : longint = 0;
      { something went wrong, all threads have to stop }
      thr_failed : boolean = false;

    { the lock for everything that is not compiling an implementation }
    procedure thr_lock;
    procedure thr_unlock;
    { gives up the lock completely, returns how often it was held }
    function thr_release:longint;
    procedure thr_reacquire(n:longint);

    { short lock for data of finished units that is filled in when needed }
    procedure thr_lazy_enter;
    procedure thr_lazy_leave;

    { something changed: wake up everybody who waits }
    procedure thr_notify;
    { waits for a change (or a short time), the lock must be held }
    procedure thr_wait;

    { the unit that is being compiled has to wait for another one: lets another
      thread use this processor and waits, the lock must be held }
    procedure thr_blocked;
    { the same until check returns true or everything has to stop. check is called
      without the lock }
    procedure thr_blocked_until(check:tthrcheck;p:pointer);
    { for threads without work: waits until woken up, the lock must be held }
    procedure thr_wait_idle;
    { wakes up at most n of them }
    procedure thr_wake_idle(n:longint);

    { p creates what a thread needs in its threadvars, called in every thread }
    procedure thr_register_init(p:tthrproc);
    procedure thr_call_inits;

    { starts n threads that run p }
    procedure thr_start(n:longint;p:tthrproc);
    { waits until they have all returned, the lock may not be held }
    procedure thr_join;

    { number of this thread, 0 = main thread }
    function thr_number:longint;

    procedure thr_init;
    procedure thr_done;

    threadvar
      { the next message is only right if this unit (tmodule) turns out to have no
        initialization or finalization }
      thr_msg_no_init : tobject;

    { milliseconds }
    function thr_now:int64;
    { gives the lock to the threads that wait for it }
    procedure thr_let_others_in;

implementation

    uses
      sysutils;

    const
      stacksize = 64*1024*1024;

    type
      tthrinfo = record
        id : TThreadID;
        event,
        lockevent : PRTLEvent;
        waiting,
        idle : boolean;
      end;

    var
      { the big lock is given to the waiting threads in the order in which they
        asked for it. With a normal critical section the main thread, that has it
        most of the time, nearly always gets it back at once }
      guard,
      lazylock : TRTLCriticalSection;
      owner : longint = -1;
      waitqueue : array[0..maxthreads] of longint;
      waitfirst,
      waitcount : longint;
      threads : array[0..maxthreads] of tthrinfo;
      threadcount : longint;
      mainproc : tthrproc;
      inited : boolean;
      inits : array[0..15] of tthrproc;
      initcount : longint;

    threadvar
      depth : longint;
      nr : longint;


    function thr_now:int64;
      begin
        result:=GetTickCount64;
      end;


    procedure biglock_enter;
      begin
        EnterCriticalSection(guard);
        if owner<0 then
          begin
            owner:=nr;
            LeaveCriticalSection(guard);
            exit;
          end;
        RTLEventResetEvent(threads[nr].lockevent);
        waitqueue[(waitfirst+waitcount) mod length(waitqueue)]:=nr;
        inc(waitcount);
        LeaveCriticalSection(guard);
        while owner<>nr do
          RTLEventWaitFor(threads[nr].lockevent,1000);
        ReadBarrier;
      end;


    procedure biglock_leave;
      begin
        EnterCriticalSection(guard);
        if waitcount>0 then
          begin
            owner:=waitqueue[waitfirst];
            waitfirst:=(waitfirst+1) mod length(waitqueue);
            dec(waitcount);
            RTLEventSetEvent(threads[owner].lockevent);
          end
        else
          owner:=-1;
        LeaveCriticalSection(guard);
      end;


    procedure thr_lock;
      begin
        if not thr_active then
          exit;
        if depth=0 then
          biglock_enter;
        inc(depth);
      end;


    procedure thr_unlock;
      begin
        if not thr_active then
          exit;
        dec(depth);
        if depth=0 then
          biglock_leave;
      end;


    function thr_release:longint;
      begin
        result:=0;
        if not thr_active then
          exit;
        result:=depth;
        depth:=0;
        if result>0 then
          biglock_leave;
      end;


    procedure thr_reacquire(n:longint);
      begin
        if not thr_active or (n=0) then
          exit;
        biglock_enter;
        depth:=n;
      end;


    procedure thr_let_others_in;
      begin
        if waitcount>0 then
          thr_reacquire(thr_release);
      end;


    procedure thr_lazy_enter;
      begin
        if thr_active then
          EnterCriticalSection(lazylock);
      end;


    procedure thr_lazy_leave;
      begin
        if thr_active then
          LeaveCriticalSection(lazylock);
      end;


    procedure thr_notify;
      var
        i : longint;
      begin
        if not thr_active then
          exit;
        thr_lock;
        for i:=0 to threadcount do
          if threads[i].waiting then
            begin
              threads[i].waiting:=false;
              RTLEventSetEvent(threads[i].event);
            end;
        thr_unlock;
      end;


    procedure thr_wait;
      var
        n : longint;
      begin
        threads[nr].waiting:=true;
        RTLEventResetEvent(threads[nr].event);
        n:=thr_release;
        RTLEventWaitFor(threads[nr].event,20);
        thr_reacquire(n);
        threads[nr].waiting:=false;
      end;


    procedure thr_blocked_until(check:tthrcheck;p:pointer);
      var
        n : longint;
      begin
        if assigned(thr_on_block) then
          thr_on_block();
        n:=thr_release;
        repeat
          threads[nr].waiting:=true;
          RTLEventResetEvent(threads[nr].event);
          if thr_failed or check(p) then
            break;
          RTLEventWaitFor(threads[nr].event,10);
        until false;
        threads[nr].waiting:=false;
        thr_reacquire(n);
        if assigned(thr_on_unblock) then
          thr_on_unblock();
      end;


    procedure thr_wait_idle;
      var
        n : longint;
      begin
        RTLEventResetEvent(threads[nr].event);
        threads[nr].idle:=true;
        n:=thr_release;
        RTLEventWaitFor(threads[nr].event,500);
        thr_reacquire(n);
        threads[nr].idle:=false;
      end;


    procedure thr_wake_idle(n:longint);
      var
        i : longint;
      begin
        for i:=1 to threadcount do
          begin
            if n<=0 then
              exit;
            if threads[i].idle then
              begin
                threads[i].idle:=false;
                RTLEventSetEvent(threads[i].event);
                dec(n);
              end;
          end;
      end;


    procedure thr_blocked;
      begin
        if assigned(thr_on_block) then
          thr_on_block();
        thr_wait;
        if assigned(thr_on_unblock) then
          thr_on_unblock();
      end;


    procedure thr_register_init(p:tthrproc);
      begin
        if initcount>high(inits) then
          runerror(217);
        inits[initcount]:=p;
        inc(initcount);
      end;


    procedure thr_call_inits;
      var
        i : longint;
      begin
        for i:=0 to initcount-1 do
          inits[i]();
      end;


{$if defined(linux) and defined(cpux86_64) and defined(hasthreads)}
    { cthreads looks up the threadvars with pthread_getspecific from the start,
      which costs almost 10% of the speed. As long as there is only one thread
      they are always at the same place }
    {$define fastthreadvars}
    var
      relocate_proc : TRelocateThreadVarHandler; external name 'FPC_THREADVAR_RELOCATE';
      normal_relocate : TRelocateThreadVarHandler;
      main_threadvars : pointer;


    function main_relocate(offset:dword):pointer;
      begin
        result:=main_threadvars+offset;
      end;


    procedure single_thread;
      begin
        if not assigned(relocate_proc) then
          exit;
        normal_relocate:=relocate_proc;
        main_threadvars:=normal_relocate(0);
        relocate_proc:=@main_relocate;
      end;


    procedure several_threads;
      begin
        if assigned(normal_relocate) then
          relocate_proc:=normal_relocate;
      end;
{$endif}


    function threadmain(p:pointer):ptrint;
      begin
        nr:=ptrint(p);
        depth:=0;
        mainproc();
        result:=0;
      end;


    procedure thr_start(n:longint;p:tthrproc);
      var
        i : longint;
      begin
        mainproc:=p;
{$ifdef fastthreadvars}
        if threadcount=0 then
          several_threads;
{$endif}
        for i:=1 to n do
          begin
            if threadcount>=maxthreads then
              exit;
            inc(threadcount);
            threads[threadcount].event:=RTLEventCreate;
            threads[threadcount].lockevent:=RTLEventCreate;
            threads[threadcount].waiting:=false;
            threads[threadcount].idle:=false;
            threads[threadcount].id:=BeginThread(@threadmain,pointer(ptrint(threadcount)),threads[threadcount].id,stacksize);
          end;
      end;


    procedure thr_join;
      var
        i : longint;
      begin
        i:=1;
        while i<=threadcount do
          begin
            WaitForThreadTerminate(threads[i].id,0);
            CloseThread(threads[i].id);
            RTLEventDestroy(threads[i].event);
            RTLEventDestroy(threads[i].lockevent);
            inc(i);
          end;
        threadcount:=0;
{$ifdef fastthreadvars}
        single_thread;
{$endif}
      end;


    function thr_number:longint;
      begin
        result:=nr;
      end;


    procedure thr_init;
      begin
        if inited then
          exit;
        inited:=true;
        InitCriticalSection(guard);
        owner:=-1;
        waitfirst:=0;
        waitcount:=0;
        InitCriticalSection(lazylock);
        threadcount:=0;
        threads[0].event:=RTLEventCreate;
        threads[0].lockevent:=RTLEventCreate;
        threads[0].waiting:=false;
        depth:=0;
        nr:=0;
      end;


    procedure thr_done;
      begin
        if not inited then
          exit;
        inited:=false;
        RTLEventDestroy(threads[0].event);
        RTLEventDestroy(threads[0].lockevent);
        DoneCriticalSection(lazylock);
        DoneCriticalSection(guard);
      end;

{$ifdef fastthreadvars}
initialization
  single_thread;
{$endif}
end.
