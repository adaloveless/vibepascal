{$mode objfpc}
{ uses uparallel2c in the implementation, which uses this unit in its interface }
unit uparallel2b;
interface
uses uparallel2a;
type
  tfirst=class
  strict private
    type
      tinner=record
        z : tarr;
      end;
    var
      i : tinner;
  public
    r : prec;
    function go:longint;
  end;
  generic tbox<t>=class
    v : t;
    function get:t; inline;
    function sum(const x : array of longint):longint; inline;
  end;
  trecbox=specialize tbox<trec>;
{ the local types of an inline routine are used in the units that call it }
function count(n:longint):longint; inline;
implementation
uses uparallel2c;
function count(n:longint):longint; inline;
  type
    tlocal=array[0..3] of longint;
  var
    l : tlocal;
    p : ^tlocal;
    k : longint;
  begin
    p:=@l;
    for k:=0 to 3 do
      p^[k]:=n+k;
    result:=l[0]+l[1]+l[2]+l[3];
  end;
function tfirst.go:longint;
  var
    s : tsecond;
  begin
    s:=tsecond.create;
    s.a:=self;
    i.z[e1].a:=5;
    result:=s.f(i.z[e1]);
    s.free;
  end;
function tbox.get:t;
  begin
    result:=v;
  end;
function tbox.sum(const x : array of longint):longint;
  var
    k : longint;
  begin
    result:=0;
    for k in x do
      result:=result+k;
  end;
end.
