{ %OPT=-j4 -B -gw3 }
{ debug information and inline routines of units that are compiled at the same time }
{$mode objfpc}
uses uparallel2b,uparallel2c,uparallel2a;
var
  f : tfirst;
  s : tsecond;
  r : trec;
begin
  f:=tfirst.create;
  if f.go<>5+6+10 then
    halt(1);
  s:=tsecond.create;
  r.a:=1;
  if s.f(r)<>1+6+10 then
    halt(2);
  if count(2)<>14 then
    halt(3);
  s.free;
  f.free;
end.
