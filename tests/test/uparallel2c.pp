{$mode objfpc}
unit uparallel2c;
interface
uses uparallel2a,uparallel2b;
type
  tsecond=class
    a : tfirst;
    function f(const r:trec):longint;
  end;
implementation
function tsecond.f(const r:trec):longint;
  var
    b : trecbox;
  begin
    b:=trecbox.create;
    b.v:=r;
    result:=b.get.a+b.sum([1,2,3])+count(1);
    b.free;
  end;
end.
