{ %OPT=-j3 -B }
{ units that use each other and all kinds of bodies, compiled in parallel }
{$mode objfpc}
uses uparallel1a,uparallel1b;
var
  c : tchild;
  b : tlongbox;
procedure check(ok:boolean; nr:longint);
  begin
    if not ok then
      halt(nr);
  end;
begin
  c:=tchild.create(2);
  check(c.calc=21+18,1);
  b:=tlongbox.create;
  b.v:=5;
  check(b.get=5,2);
  check(kind(0)='zero',3);
  check(kind(2)='few',4);
  check(kind(-2)='neg',5);
  check(kind(9)='34',6);
  check(nested(1)=8,7);
  check(catcher(0)=101,8);
  check(catcher(3)=4,9);
  check(lowlevel(4)=9,10);
end.
