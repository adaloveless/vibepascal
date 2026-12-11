{ VibePascal: compile-time string obfuscation intrinsic Obfuscate().

  The literal is scrambled at compile time (no plaintext in the binary) and
  rebuilt at run time by fpc_ansistr_deobfuscate.  A correct round-trip also
  proves the compiler-side scramble (compiler/ninl.pas, first_obfuscate) and the
  RTL-side descramble (rtl/inc/astrings.inc) use byte-identical algorithms --
  if they ever drift apart, these checks produce garbage and halt. }
program tobfusc1;

procedure check(const got, expect: ansistring; id: longint);
begin
  if got <> expect then
    begin
      writeln('FAIL ', id, ': got "', got, '" expected "', expect, '"');
      halt(id);
    end;
end;

var
  a, b: ansistring;
begin
  { basic round-trip }
  check(Obfuscate('hello world'), 'hello world', 1);
  { empty literal }
  check(Obfuscate(''), '', 2);
  { control/non-printable bytes must survive }
  check(Obfuscate('line1'#10'line2'#9'tab'#0'nul'), 'line1'#10'line2'#9'tab'#0'nul', 3);
  { longer literal }
  check(Obfuscate('The quick brown fox jumps over the lazy dog 0123456789'),
        'The quick brown fox jumps over the lazy dog 0123456789', 4);
  { compile-time constant folding feeds the intrinsic }
  check(Obfuscate('abc' + 'def'), 'abcdef', 5);
  { the same literal at two distinct call sites still decodes correctly
    (each site gets its own per-position seed, so the stored ciphertext
    differs, but both reconstruct the original) }
  a := Obfuscate('same-literal-two-sites');
  b := Obfuscate('same-literal-two-sites');
  check(a, 'same-literal-two-sites', 6);
  check(b, 'same-literal-two-sites', 7);
  if a <> b then
    begin
      writeln('FAIL 8: decoded values differ');
      halt(8);
    end;
  writeln('ok');
end.
