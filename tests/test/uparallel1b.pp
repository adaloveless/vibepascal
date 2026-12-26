unit uparallel1b;
{$mode objfpc}
interface
uses uparallel1a;
type
  tmyerror = class end;
  tlongbox = specialize tbox<longint>;
  tchild = class(tthing)
    function calc:longint; override;
  end;
function other(x:longint):string;
procedure fail_now;
implementation
function tchild.calc:longint;
  begin
    result:=inherited calc+twice(1);
  end;
function other(x:longint):string;
  begin
    str(twice(x),result);
  end;
procedure fail_now;
  begin
    raise tmyerror.create;
  end;
end.
