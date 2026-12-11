{ VibePascal: C++-grade function-like macros (Phase 2).
  Exercises arguments, nested same-macro calls, '#' stringize, '##' paste,
  variadics (__VA_ARGS__), a name used without '(' , and the self-reference
  (blue-paint) guard.  halt(n<>0) signals failure. }
{$mode objfpc}{$H+}
{$macro on}
{$define SQUARE(x)    := ((x)*(x))}
{$define MAXV(a,b)    := (a)+(((b)-(a)) and -ord((b)>(a)))}
{$define NAMEOF(z)    := #z}
{$define GLUE(p,q)    := p##q}
{$define JOINV(...)   := Concat(__VA_ARGS__)}
{$define E            := E}   { self-referential: must terminate (blue-paint) }

program tmacrofn1;

procedure chk(const got, expect: ansistring; id: longint);
begin
  if got<>expect then
    begin
      writeln('FAIL ', id, ': got "', got, '" expected "', expect, '"');
      halt(id);
    end;
end;

procedure chki(got, expect, id: longint);
begin
  if got<>expect then
    begin
      writeln('FAIL ', id, ': got ', got, ' expected ', expect);
      halt(id);
    end;
end;

const
  E = 99;   { the self-referential macro E leaves this identifier intact }

var
  GLUEab : longint;   { target for the paste test: GLUE(GLUE,ab) -> GLUEab }
begin
  { basic + argument re-use }
  chki(SQUARE(3+1), 16, 1);
  { multi-arg }
  chki(MAXV(7,12), 12, 2);
  chki(MAXV(30,4), 30, 3);
  { nested same-macro (needs argument pre-expansion) }
  chki(SQUARE(SQUARE(2)), 16, 4);
  { stringize: raw argument text becomes a string literal }
  chk(NAMEOF(hello world), 'hello world', 5);
  { token paste: GLUE(GLUE,ab) -> GLUEab, a real identifier }
  GLUEab := 42;
  chki(GLUE(GLUE,ab), 42, 6);
  { variadics: commas preserved for a real call }
  chk(JOINV('a','b','c'), 'abc', 7);
  chk(JOINV('solo'), 'solo', 8);
  { self-reference terminated cleanly: E is left as the identifier E,
    which resolves to the const below }
  chki(E, 99, 9);
  writeln('ok');
end.
