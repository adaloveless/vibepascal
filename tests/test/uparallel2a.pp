{$mode objfpc}
{ only types }
unit uparallel2a;
interface
type
  tenum=(e1,e2,e3);
  prec=^trec;
  trec=record
    a,b : longint;
  end;
  tarr=array[tenum] of trec;
  tnode=class
    data : prec;
    next : tnode;
  end;
implementation
end.
