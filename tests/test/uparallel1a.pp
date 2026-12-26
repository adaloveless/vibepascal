unit uparallel1a;
{$mode objfpc}{$modeswitch statementexpressions+}
interface
type
  generic tbox<T> = class
    v : T;
    function get:T;
  end;
  tthing = class
    n : longint;
    constructor create(a:longint);
    function calc:longint; virtual;
  end;
function kind(x:longint):string;
function twice(x:longint):longint; inline;
function nested(x:longint):longint;
function catcher(x:longint):longint;
function lowlevel(x:longint):longint;
implementation
uses uparallel1b;

const hidden : longint = 7;

function helper(x:longint):longint;
  begin
    result:=x+hidden;
  end;

function twice(x:longint):longint; inline;
  begin
    result:=helper(x)*2;
  end;

function tbox.get:T;
  begin
    result:=v;
  end;

constructor tthing.create(a:longint);
  begin
    n:=a;
  end;

function tthing.calc:longint;
  begin
    result:=case n of
      0: 10;
      1,2: 20
      else 30;
    result:=result+if n>1 then 1 else 2;
  end;

function kind(x:longint):string;
  begin
    case x of
      0: kind:='zero';
      1..3: begin kind:='few'; end;
      else if x<0 then kind:='neg' else kind:=other(x);
    end;
  end;

function nested(x:longint):longint;
  type
    trec = record
      a : longint;
      case boolean of
        true: (b:longint);
        false: (c:record d:longint; end);
    end;
    tfn = function(y:longint):longint;
  var
    r : trec;
  procedure fwd(z:longint); forward;
  function inner(y:longint):longint;
    var q : array[0..1] of record i:longint; end;
    begin
      q[0].i:=y;
      fwd(q[0].i);
      inner:=q[0].i+r.a;
    end;
  procedure fwd(z:longint);
    begin
      with r do a:=z;
    end;
  begin
    {$if sizeof(r)>100000} this does not compile {$endif}
    r.a:=0;
    repeat
      x:=x+1;
    until x>3;
    nested:=inner(x);
  end;

function catcher(x:longint):longint;
  var on1 : longint;
  begin
    on1:=0;
    try
      try
        if x=0 then
          fail_now;
        for on1:=x downto 1 do ;
      finally
        inc(x);
      end;
    except
      on e:tmyerror do x:=x+100;
      else x:=-1;
    end;
    catcher:=x;
  end;

{$asmmode intel}
function lowlevel(x:longint):longint;
  begin
{$ifdef cpux86_64}
    asm
      { end } // end
      mov eax, x
@@end_1:
      add eax, 5
      mov @result, eax
    end ['rax'];
{$else}
    result:=x+5;
{$endif}
  end;

initialization
  inc(hidden);
finalization
  dec(hidden);
end.
