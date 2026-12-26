{ %OPT=-Faufaunit1 }
{ -Fa with a unit that still has to be compiled gave an internal error }
begin
  if exitcode<>17 then
    halt(1);
  exitcode:=0;
end.
