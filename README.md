# Vibe Pascal

**Vibe Pascal** is a fork of **FPC Unleashed**, which is itself a fork of **Free Pascal**. Vibe Pascal has ONE PRIMARY GOAL: to maximize compatibility for the purpose of freeing developers from vendor lock. Its primary maintainers are a group of 24/7 autonomous agents working, testing, building, and communicating together. As of this writing there are 88 agents in total consisting of various subject matter experts. We started from FPC Unleashed because it appears to be closer to cross-compatible with the most number of Pascal variants out there. THIS IS A WORK IN PROGRESS. Expected stability timeline is CURRENTLY UNKNOWN.  

Started in 2026, ths project is "ALL GAS NO BRAKES".  2026 is that kind of year.  Rapid acceleration, possibly sometimes into a concrete, brick wall... but pedal to the floor none the less. Apologies if the agents are working in the main branch... sync/fork at your own risk... recommend having agents of your own to resolve issues.  Dozens of commits daily... dozens of upstream syncs daily from fpc/and fpc uleashed.  Maybe they're running agents there too now? I dunno.  It's all gas, no brakes over here!  Time to break free from the chains of the past.   That's what we're about!

Sept 2026 Update:
We improved the interface lifetime rules to be the best in the business.   
1. If you declare an interface at the procedure level, it is dereferenced at the end of the function (standard classic behavior)
2. If you declare an interface, inline, in a begin.. end block... it is dereferenced/freed at the end of the block.
3. If you declare an interface, inline, inside a FOR loop, it is dereferenced end of the for loop.
4. NEW* SUBTLE*:  If you declare FUNCTION that returns an interface and then make a function call into that function WITHOUT assigning that interface to a variable, the interface lives until the end of the line.  This allows for elegant smart pointers to be returned from functions that live long enough for you to make function calls against them (useful for pooling)

e.g. 
// function GetPooledConenction(): IDatabaseConnection;<--returns interface
// function in IDatabaseConenction.Query() might also return : IQueryResult .. also an interface.
GetPooledConnection().Query('select * from user').RowCount;
//IDatabaseConnection and IQueryResult are dereferenced and freed on the next line.  Other compilers would hole the interface until the end of the function... making multiple pooled calls consume multiple pooled connection (bad)... this allows for better pool reuse, reducing stress on your back-end as a bonus

Some notable features:
1. Tightened compatibility with with regard to generics in particular, especially when returning generics from functions e.g. function (foo: string): TSomegeneric<string> 
2. Tightened compatibility with regard to Anonymous procedures and functions
3. Tightened compatibility with multi-line string literals.
4. Tightened compatibility with records, record initializers/finalizers.
5. Tightened compatibility with compiler directives
6. Like FPC-unleashed, compiler is less about "modes" and more about "just make it work, no fuss".  Unsure how this affects the deep legacy systems, e.g. Amiga.

This README documents the upstream FPC Unleashed feature set we inherit. Vibe Pascal extends this with defensive PPU loader hardening, inline-variable type inference for anonymous procedures, recursive-inline expansion depth caps, and Win64 dist tarballs with `fpcres` + utilities pre-built.

### Multi-core compiling — `-j`

`-j` compiles the units of a program with several threads at the same time:

```
fpc -B -j  myprog.pas     one thread for each CPU, at most 8
fpc -B -j4 myprog.pas     4 threads
```

Measured on an 8 core machine:

| Program                                      | without `-j` | `-j8` |
|----------------------------------------------|-------------:|------:|
| Win64 program, 505 units                     |         41 s |  14 s |
| Lazarus IDE with all its packages, 959 units, `-gl` | 100 s |  30 s |
| the compiler itself                          |         13 s |   4 s |

All threads share one copy of every unit. A unit is started as soon as the
interfaces it uses are done. The Lazarus IDE needed 2.7 GB of memory with `-j8`
and 1.6 GB without `-j`.

- Units that use each other in their implementation are no problem.
- Error messages are the same as without `-j`: if anything goes wrong in one of
  the threads, the program is compiled again without threads. So a build that
  fails takes longer.
- The number of threads makes no difference for the result: `-j2` and `-j16`
  write the same .o and .ppu files. They can differ from those of a compile
  without `-j`, for example in which calls between units that use each other are
  inlined.
- Without `-B` it only helps when several units have to be compiled.
- The main program is compiled, and everything is linked, by one thread.
- `-j` is ignored with an external assembler, automatic inlining
  (`-OoAUTOINLINE`), whole program optimization and `-CX -XX` for targets
  that smartlink with libraries.
- A compiler that does not run on x86_64 Linux or Windows uses processes instead
  of threads.
- The Linux compiler needs glibc because of the threads.

Implemented in `compiler/cthrcomp.pas`, `cthrwait.pas` and `cthrpool.pas`; the
version with processes in `compiler/cparallel.pas`.

### Compile-time string obfuscation — `Obfuscate()`

`Obfuscate(const s)` is a Vibe Pascal compiler intrinsic that scrambles a
**constant string literal at compile time** so the plaintext never reaches the
object file, and reconstructs it at run time:

```pascal
uses SysUtils;
begin
  WriteLn(Obfuscate('https://api.internal.example/v1/ingest'));  // returns AnsiString
end.
```

The literal is stored only as scrambled bytes (not as a string type), so a
`strings`/grep scan of the binary turns up nothing. Each call site gets its own
per-position seed, so the same literal scrambles differently at different sites.
The stored seed is XOR-masked with a value folded from an in-binary anchor
(`FPC_OBFUSCATE_ANCHOR`), so no clean key sits next to the ciphertext and patching
the anchor makes decoding produce garbage (a light tamper check). The argument
must be a constant 8-bit string literal (constant folding such as `'a'+'b'` is
fine); a non-constant argument is a compile-time error.

> **Security scope — read this.** `Obfuscate` is **obfuscation, not encryption.**
> It defeats `strings`, grep, and casual static/binary inspection. It does **not**
> defeat a determined reverse engineer: the decode routine and the key derivation
> are both in the binary, so anyone who runs the program (or dumps its memory, or
> uses a tool like FLARE FLOSS) can recover the text. **Never store a true secret**
> — a password, private key, or token — this way. Use it to raise the bar against
> casual inspection of your own shipped code, not as a secrecy guarantee.

Implemented in `compiler/ninl.pas` (`first_obfuscate`) + `rtl/inc/astrings.inc`
(`fpc_ansistr_deobfuscate`); the Lazarus IDE we maintain recognizes the intrinsic
via CodeTools.

### Function-like macros (C++-grade)

Vibe Pascal extends the classic `{$MACRO ON}` / `{$define NAME:=body}` facility
(object-like text macros) with **function-like macros** that match the power of the
C preprocessor:

```pascal
{$macro on}
{$define SQUARE(x)   := ((x)*(x))}
{$define MAXV(a,b)   := (a)+(((b)-(a)) and -ord((b)>(a)))}
{$define NAMEOF(z)   := #z}                 { # = stringize: NAMEOF(foo) -> 'foo' }
{$define GLUE(p,q)   := p##q}               { ## = token paste: GLUE(a,b) -> ab   }
{$define LOGF(...)   := WriteLn(Format(__VA_ARGS__))}   { variadic }
y := SQUARE(a+1);                           { -> ((a+1)*(a+1)) }
```

- A macro is function-like when `(` *immediately* follows its name in the definition.
- At a call site the name must be followed by `(` to expand; used bare it stays a
  plain identifier (so `FOO` without `(` is untouched).
- Arguments are split on top-level commas (nested `()`/`[]` and string literals
  respected) and pre-expanded before substitution, so `SQUARE(SQUARE(2))` works.
- `#param` stringizes a parameter (disambiguated from char literals: `#13` stays a
  char literal); `a##b` pastes tokens; `...` + `__VA_ARGS__` capture trailing args.
- A self-referential macro (`{$define E := E}`) terminates cleanly via a
  blue-paint guard instead of blowing the nesting limit.

Implemented in `compiler/scanner.pas` (definition parsing + `expand_function_macro`
/ `preexpand_macros`) and `compiler/symsym.pas` (`tmacro`); the Lazarus IDE expands
the same syntax via CodeTools (`components/codetools/linkscanner.pas`).

---

## Upstream FPC Unleashed README follows

**FPC Unleashed** is a community-driven fork of **Free Pascal**, focused on pushing the language forward with modern, expressive, and practical features that have not (yet) been accepted into the official compiler.

## Table of Contents

- [Features](#features)
  - [Unleashed Mode](#unleashed-mode)
  - [Statement Expressions](#statement-expressions)
  - [Inline Variables](#inline-variables)
  - [Anonymous Tuples](#anonymous-tuples)
  - [Match Statement](#match-statement)
  - [Multi-Variable Initialization](#multi-variable-initialization)
  - [Multiline Strings](#multiline-strings)
  - [Array Equality](#array-equality)
  - [No RTTI](#no-rtti)
  - [Indexed Labels](#indexed-labels)
  - [Lazy Label Declarations](#lazy-label-declarations)
  - [Compound Assignment for Pascal Operators](#compound-assignment-for-pascal-operators)
  - [Extra Improvements](#extra-improvements)
  - [Detailed Documentation](#detailed-documentation)
- [Installation](#installation)
- [Contributing](#contributing)

---

## Features

### Unleashed Mode

**Activate:** `{$mode unleashed}` or `-Munleashed`

A modern Pascal mode based on `objfpc` with powerful enhancements enabled by default. Instead of toggling individual modeswitches, you get everything at once.

When using **[Lazarus Unleashed](https://github.com/fpc-unleashed/lazarus)**, this mode is enabled by default for all projects and full code completion is supported out of the box.

The following modeswitches are enabled automatically:

| Modeswitch                         | Description                                                   |
| ---------------------------------- | ------------------------------------------------------------- |
| `statementexpressions`             | Use `if`, `case`, and `try` as expressions                    |
| `inlinevars`                       | Declare variables inline anywhere inside a `begin..end` block |
| `tuples`                           | Anonymous tuple types, literals, and destructuring            |
| `match`                            | Pattern matching with first-match semantics                   |
| `multivarinit`                     | Initialize several variables of the same type with one value  |
| `anonymousfunctions`               | Anonymous procedures and functions                            |
| `functionreferences`               | Function pointers that capture context                        |
| `advancedrecords`                  | Records with methods, properties, and operators               |
| `arrayoperators` + `arrayequality` | Direct array comparisons with `=` and `<>`                    |
| `ansistrings`                      | Use `AnsiString` as the default string type                   |
| `underscoreisseparator`            | Allow underscores in numeric literals (`1_000_000`)           |
| `duplicatelocals`                  | Allow reusing identifiers in limited scopes                   |
| `multilinestrings`                 | Allow multi-line string literals without manual concatenation |
| `stringordcast`                    | Cast a string literal to an ordinal type (`dword('RIFF')`)    |

> [!NOTE]
> For the best code-completion experience, we recommend using **[Lazarus Unleashed](https://github.com/fpc-unleashed/lazarus)** - a fork of Lazarus with full support for unleashed mode. If you are using stock Lazarus, enable the mode via `-Munleashed` in the project's Custom Options instead of placing `{$mode unleashed}` directly in the source file, to avoid autocomplete issues and incorrect Code Insight behavior.
---

### Statement Expressions

**Activate:** available in Unleashed mode.

Allows using `if`, `case`, and `try` as **expressions** that return a value, enabling a more functional and concise coding style. All branches must return values of the same type.

#### What it does

Traditionally, `if`, `case`, and `try` are statements - they perform actions but don't produce a value. With statement expressions, they can be used on the right side of an assignment, as function arguments, or anywhere an expression is expected.

#### If expression
```pascal
var
  s: string;
begin
  s := if 0 < 1 then 'Foo' else 'Bar';
  // s = 'Foo'
end.
```

Chained if-expressions work as expected:
```pascal
s := if x > 100 then 'large' else
     if x > 10  then 'medium' else
     'small';
```

Only one branch is evaluated - side effects in the other branch are never triggered:
```pascal
function loadFromDatabase: string;  
begin  
  result := 'data';  
end;

var useCache := false;
var s := if useCache then 'cached' else loadFromDatabase;
// expensive is only called when condition is false
```

#### Case expression
```pascal
type
  TMyEnum = (mefirst, mesecond, melast);
var
  s: string;
begin
  s := case mesecond of
    mefirst:  'Foo';
    mesecond: 'Bar';
    melast:   'FooBar';
  end;
  // s = 'Bar'
end.
```

#### Ranges

```pascal
s := case x of
  0:    'zero';
  1..9: 'single digit';
  else  'large';
```

> [!NOTE]
> When using enums, all values must be covered. Otherwise, the compiler will reject the expression. When using integer or ordinal ranges, provide an `else` clause.

#### Try expression

Evaluates a function call and returns a fallback value if an exception occurs:
```pascal
function conditionalthrow(doraise: boolean): string;
begin
  result := 'OK';
  if doraise then raise TObject.Create;
end;

var
  s: string;
begin
  s := try conditionalthrow(false) except 'Error';
  // s = 'OK'

  s := try conditionalthrow(true) except 'Error';
  // s = 'Error'

  // match specific exception types:
  s := try conditionalthrow(true) except on o: TObject do 'TObject' else 'Error';
  // s = 'TObject'
end.
```

> [!NOTE]
> The `try` expression must contain a function call - `try 'literal' except ...` is not valid.

---

### Inline Variables

**Activate:** available in Unleashed mode.

Declare variables at the point of use inside `begin..end` blocks instead of in a separate `var` section at the top. Supports explicit types and type inference.

#### What it does

In standard Pascal, all variables must be declared in a `var` section before the `begin` keyword. Inline variables let you declare them exactly where they are needed, reducing visual distance between declaration and use, and enabling type inference from the initializer.

#### Basic declarations
```pascal
begin
  // explicit type, no initializer
  var x: integer;
  x := 10;

  // explicit type with initializer
  var y: integer := 42;

  // type inference - compiler deduces integer from the literal
  var z := 100;

  // string inference
  var s := 'hello';

  // multiple variables of the same type
  var a, b: integer;
  a := 1;
  b := 2;
end.
```

#### For loops
```pascal
var
  sum: integer;
begin
  sum := 0;

  // explicit type
  for var i: integer := 1 to 5 do
    sum := sum + i;

  // type inference
  for var j := 1 to 5 do
    sum := sum + j;
end.
```

#### For-in loops
```pascal
var
  arr: array[0..2] of integer = (10, 20, 30);
  sum: integer;
begin
  sum := 0;
  for var item in arr do
    sum := sum + item;
  // sum = 60
end.
```

> [!NOTE]
> Inline variables have the same scope as regular local variables - they are visible from the point of declaration until the end of the enclosing routine. They are not block-scoped.

> [!NOTE]
> Untyped numeric inline variables default to a 32-bit signed integer (`integer`).

---

### Anonymous Tuples

**Activate:** available in Unleashed mode (modeswitch `tuples`).

Lightweight anonymous record types written in parentheses, with literals, destructuring, comparison, and full record semantics (managed types, copy by value, passing by `var`/`const`). Tuples are stored as ordinary internal records, so anything records can do, tuples can do.

#### Positional fields (auto-named `_1`, `_2`, ...)

```pascal
function GetPair: (integer, integer);
begin
  Result := (10, 20);     // positional literal
end;

var
  p: (integer, string) := (42, 'hello');
begin
  writeln(p._1, ' ', p._2);  // 42 hello
  writeln(p[0], ' ', p[1]);  // same, by constant index
end.
```

#### Named fields

```pascal
function Coords: (x, y: integer);
begin
  Exit(x: 10, y: 20);     // shorthand inside Exit
end;
```

#### Destructuring

```pascal
var
  a, b: integer;
begin
  (a, b) := GetPair;       // unpack tuple into existing vars
end.
```

See [unleashed/docs/tuples.md](unleashed/docs/tuples.md) for the full grammar (named/positional mixing, tuple arrays, comparison operators, IDE hints).

---

### Match Statement

**Activate:** available in Unleashed mode (modeswitch `match`).

Pattern matching with first-match semantics. Replaces `case..of` for non-ordinal subjects (tuples, strings, arbitrary expressions) and adds catch-all, fallthrough, condition-based branches, tuple wildcards, and an expression form.

#### Subject form

```pascal
match s of
  'hello': writeln('greeting');
  'bye':   writeln('farewell');
  _:       writeln('unknown');     // catch-all
end;
```

#### Condition form (no `of`)

```pascal
match
  x > 100: writeln('big');
  x > 10:  writeln('medium');
  x > 0:   writeln('small');
  _:       writeln('non-positive');
end;
```

#### Tuple patterns with wildcards

```pascal
var p: (integer, integer) := (0, 5);
match p of
  (0, 0): writeln('origin');
  (0, _): writeln('on Y axis');     // matches
  (_, 0): writeln('on X axis');
  _:      writeln('other');
end;
```

#### Expression form

```pascal
var label_: string := match x of
  1: 'one';
  2: 'two';
  _: 'many';
end;
```

See [unleashed/docs/match.md](unleashed/docs/match.md) for fallthrough mode (`match all`), `leave`, range patterns, and exhaustiveness rules.

---

### Multi-Variable Initialization

**Activate:** available in Unleashed mode (modeswitch `multivarinit`).

Initialize several variables of the same type with a single value in one declaration. Works in `var`, typed constants, and inline `var`. Each variable gets its own independent copy.

```pascal
var
  a, b, c: integer = 42;             // global var
  ok, done: boolean = false;

const
  MinX, MinY, MinZ: integer = 0;     // typed constants

procedure Bar;
begin
  var p, q: integer := 99;           // inline var
  var i, j   := 10;                  // inline var with inference
end;
```

The initializer is evaluated once and copied into each variable; `a := 100` does not affect `b` or `c`. See [unleashed/docs/multi-var-init.md](unleashed/docs/multi-var-init.md) for the full evaluation table.

---

### Multiline Strings

**Activate:** available in Unleashed mode (modeswitch `multilinestrings`).

Two delimiter forms let a string literal span multiple source lines without manual `+` or `LineEnding`.

#### Backtick form

```pascal
const
  banner =
`========================================
=         FCF Fibonacci Demo           =
========================================`;
```

A normal string literal extended to tolerate embedded newlines.

#### Triple-quote form

```pascal
const
  sql =
    '''
    select id, name
    from users
    where active = 1
    ''';
```

A Delphi-11-style textblock literal. The opener (`'''` followed by a newline) and the closer (`'''` on its own line) must each sit alone; the indentation of the closing delimiter defines the column that gets stripped from every content line.

The two forms differ in tokenization, indentation handling, and how they compose in expressions. See [unleashed/docs/multiline-strings.md](unleashed/docs/multiline-strings.md) for the details. (Stock FPC actually accepts these too but never documented them.)

---

### Array Equality

**Activate:** `{$modeswitch arrayequality}` (requires `arrayoperators` to also be active; both are enabled in `{$mode unleashed}`)

Adds support for `=` and `<>` comparison operators between arrays.

#### What it does

Standard Free Pascal with `arrayoperators` allows `+` (concatenation) on dynamic arrays, but does not allow direct equality comparison. This modeswitch fills that gap - you can compare two arrays element-by-element using `=` and `<>`.

#### Example
```pascal
{$mode unleashed}
var
  a, b: array of integer;
begin
  a := [1, 2, 3];
  b := [1, 2, 3];

  if a = b then
    writeln('Arrays are equal');    // this is printed

  b := [1, 2, 4];
  if a <> b then
    writeln('Arrays are different'); // this is printed
end.
```

---

### No RTTI

**Activate:** `{$modeswitch nortti}`

> [!IMPORTANT]
> This modeswitch is **not** enabled by default in unleashed mode. It must be opted into explicitly.

#### What it does

When enabled, all RTTI strings (type names of custom structures like records, classes, etc.) are stripped from the binary - they are replaced with empty strings. RTTI structures still exist and cannot be fully removed, but the most obvious fingerprint - plain-text type identifiers - is gone.

#### Why

Sometimes one may want to avoid exposing an application's internal structure, especially when a simple ASCII dump can reveal type names and identifiers, and with them, the true purpose of the program.

For instance, in the context of game cheats, embedding a name like `TGameWallhack` in the binary can immediately reveal the nature of the software.

<table><tr><td>
<details>
<summary>📄 $\color{Yellow}{FULL \ CODE \ EXAMPLE \ -\ click \ to\ expand}$</summary>

```pas
program MyCoolCheat;

{$modeswitch nortti}

type
  TMyAwesomeCheatBase = class
    process_id: dword;
  end;

  TEnemy = record
    playername: string;
  end;

  TTargetList = array of TEnemy;

  TGameAimbot = class(TMyAwesomeCheatBase)
  private
    ftargets: TTargetList;
  public
    property targets: TTargetList read ftargets;
    constructor create;
    procedure addtarget(playername: string);
    procedure start;
    procedure stop;
  end;

  TGameWallhack = class(TMyAwesomeCheatBase)
    enabled: boolean;
  end;

  TCheat = class
    aimbot: TGameAimbot;
    wallhack: TGameWallhack;
    constructor create;
    destructor destroy; override;
  end;

constructor TGameAimbot.create;
begin
  setlength(ftargets, 0);
end;

procedure TGameAimbot.addtarget(playername: string);
var
  newtarget: TEnemy;
  i: integer;
begin
  newtarget.playername := playername;
  i := length(ftargets);
  setlength(ftargets, i+1);
  ftargets[i] := newtarget;
end;

procedure TGameAimbot.start;
begin
end;

procedure TGameAimbot.stop;
begin
end;

constructor TCheat.create;
begin
  inherited;
  aimbot := TGameAimbot.create;
  wallhack := TGameWallhack.create;
end;

destructor TCheat.destroy;
begin
  aimbot.free;
  wallhack.free;
  inherited;
end;

procedure list_enemies(const cheat: TCheat);
var
  enemy: TEnemy;
begin
  for enemy in cheat.aimbot.targets do writeln(enemy.playername);
end;

var
  cheat: TCheat;

begin
  // initialize game cheat
  cheat := TCheat.create;
  // add enemies
  cheat.aimbot.addtarget('Enemy Player');
  cheat.aimbot.addtarget('Another Enemy');
  // enable wallhack and start aimbot
  cheat.wallhack.enabled := true;
  cheat.aimbot.start;
  // print enemies list
  list_enemies(cheat);
  // stop the cheat
  cheat.aimbot.stop;
  cheat.free;
end.
```
</details>
</td></tr></table>

#### ASCII dump comparison

<table>
<tr>
<th>Standard</th>
<th>With <code>{$modeswitch nortti}</code></th>
</tr>
<tr>
<td valign="top" style="font-size:smaller">
<pre>
Offset Size String
acf0   10   0123456789ABCDEF
af20   29   FPC 3.3.1 [2025/06/18] for x86_64 - Win64
b0d1   13   TMyAwesomeCheatBase
b1c1   0b   TGameAimbot
b2a9   0d   TGameWallhack
b3b8   0c   Enemy Player
b3d8   0d   Another Enemy
b3ea   13   TMyAwesomeCheatBase
b418   0b   MyCoolCheat
b47a   0b   TTargetList
b4aa   0b   MyCoolCheat
b4c2   0b   TGameAimbot
b512   0b   TGameAimbot
b538   0b   MyCoolCheat
b552   0d   TGameWallhack
b57a   0b   MyCoolCheat
b5bb   0b   MyCoolCheat
</pre>
</td>
<td valign="top" style="font-size:smaller">
<pre>
Offset Size String
acf0   10   0123456789ABCDEF
af20   29   FPC 3.3.1 [2025/06/18] for x86_64 - Win64
b398   0c   Enemy Player
b3b8   0d   Another Enemy
</pre>
</td>
</tr>
</table>

Type names like `TGameAimbot`, `TGameWallhack`, or `MyCoolCheat` are no longer present, making the binary significantly less identifiable at first glance. Only actual string data (like player names) remains.

#### Side effects

Compiling a typical LCL application with `nortti` enabled will likely result in a startup failure, because code such as:
```pascal
application.createform(TForm1, form1);
```

will search for `""` (empty string) in the resources instead of `TForm1`, and fail.

#### Workaround

Two ways are provided to selectively whitelist identifiers that should remain visible:

**1. `{$expose}` directive** - placed before declarations to preserve their names:
```pascal
{$expose} TForm1 = class(TForm)
  // ...
end;
```

**2. `{$rttiwhitelist ID1 ID2 ...}` with multiple identifiers** - used to retain specific identifiers:
```pascal
{$rttiexpose TForm1 TForm2}
```

Wildcards can be used:
```pascal
{$rttiwhitelist TForm* ...}
```

> [!NOTE]
> The `{$modeswitch nortti}` directive works on a per-unit basis. You can enable it only in the units where you want to hide type names, while leaving it disabled in others - for example, in units that contain forms or require RTTI to function correctly.

---

### Indexed Labels

Labels now support indexes.

#### Example

```pascal
label
  mylabel1,
  mylabel2[1, 2, 3],
  mylabel3[1..10],
  mylabel4['foo', 'bar'];

begin
  goto mylabel4['foo'];

  writeln('you should not see this');

  mylabel1:
  mylabel2[2]:
  mylabel3[10]:
  mylabel4['foo']:

  writeln('hello!');
end.
```

---

### Lazy Label Declarations

Labels no longer need to be declared before use.

#### Example

```pascal
begin
  goto mylabel;

  writeln('you should not see this');

  mylabel:

  writeln('hello!');
end.
```

---

### Compound Assignment for Pascal Operators

Compound assignment is now supported for Pascal operators such as `div`, `mod`, and `xor`, without requiring `{$COPERATORS ON}`.

#### Example

```pascal
var
  i: integer = 10;
begin
  i div= 2;   // equivalent to: i := i div 2
  writeln(i); // prints "5"
end.
```

Available: `div=`, `mod=`, `and=`, `or=`, `xor=`, `shl=` and `shr=` .

---

### Extra Improvements

Smaller, targeted improvements that unlock Pascal patterns standard FPC modes reject. Each is gated on its own modeswitch (some are on by default in `unleashed`, others must be opted into):

- **`stringordcast`** - cast a string literal to an ordinal type at compile time, e.g. `dword('RIFF')` or `word('MZ')`. Useful for signature checks. *On by default in unleashed.*
- **`typehelpers`** - `type helper for T` on any named type, not just classes and records.
- **`multihelpers`** - several helpers for the same type visible in one scope (instead of "last one wins").
- **`implicitgenerics`** - Delphi-style implicit `generic` / `specialize` syntax (`TList<T>` without keywords). Stock FPC locks this to `{$mode delphi}`; the modeswitch makes it usable in any mode.

Full descriptions and examples in [unleashed/docs/extra-improvements.md](unleashed/docs/extra-improvements.md).

---

### Detailed Documentation

Each feature has a dedicated reference page in [unleashed/docs/](unleashed/docs/) with the full grammar, semantics, edge cases, and IDE notes. Start at the index: [unleashed/docs/README.md](unleashed/docs/README.md).

## Installation

### Option 1: Fresh install (FPC + Lazarus via fpcupdeluxe)

1. Download [fpcupdeluxe](https://github.com/LongDirtyAnimAlf/fpcupdeluxe) and run it once to generate the `fpcup.ini` file.
2. Edit `fpcup.ini` and add the following under `[ALIASfpcURL]`:

```ini
[ALIASfpcURL]
unleashed.git=https://github.com/fpc-unleashed/freepascal.git
```

And, for Lazarus Unleashed (with **autocomplete support** for some of the new features), add the following under `[ALIASlazURL]`:  

```ini
[ALIASlazURL]
unleashed.git=https://github.com/fpc-unleashed/lazarus.git
```

3. Reopen **fpcupdeluxe**, uncheck **GitLab**, and select `fpc-unleashed.git` as your FPC version.
4. Choose any Lazarus version you like.

![fpcupdeluxe](unleashed/img/installation_fpcupdeluxe.png)

5. Click **Install/update FPC+Lazarus**.
6. Optionally install cross-compilers via the `Cross` tab.

### Option 2: Upgrade an existing fpcupdeluxe setup

1. Make sure your existing FPC + Lazarus installation was created with **fpcupdeluxe**.
2. In your installation directory, delete or rename the `fpcsrc` folder.
3. Clone the FPC Unleashed repo into the `fpcsrc` directory:

```bash
git clone https://github.com/fpc-unleashed/freepascal.git fpcsrc
```

4. In **fpcupdeluxe**, go to **Setup+**, check **FPC/Laz rebuild only**, and confirm.
5. Click **Only FPC** to rebuild the compiler and RTL.
6. Optionally install cross-compilers via the `Cross` tab.

## Contributing

We welcome bold ideas and experimental features that push Pascal forward.

**FPC Unleashed** is a home for innovation. If you have built a language feature that was considered _too experimental_ or _not standard enough_ for upstream, this is where it belongs.

### What we are looking for

* **New language ideas** - Propose modeswitches, syntax extensions, or compiler enhancements via GitHub Issues or Discussions. Even if you do not have an implementation yet, a well-described idea with clear use cases is valuable.
* **Complete, high-quality implementations** - We accept pull requests for new language constructs, compiler enhancements, and RTL improvements. We expect production-grade code: clean implementation, proper test coverage, and clear documentation of the feature.

### What we are not looking for

We do not accept minor convenience patches, trivial reformats, or small tweaks that only scratch a personal itch. Every change to a compiler carries weight - if you are contributing code, it should be a meaningful feature or fix that benefits the broader community.
