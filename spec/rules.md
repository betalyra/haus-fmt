# haus rules — draft 0.1

This document is the rule language of haus: how a schema file (a standard
module, a schema package or an application's own) says, beside a type's shape, which of the values the shape
accepts are values of the type; what a binding checks when it loads such a
schema; and how it checks a value. It is a chapter of the schema language
of the specification, [`README.md`](README.md), which it calls "the core":
references such as "core §14" are to sections of the core, the other
references are to this document. The syntax is also in
[`grammar.ebnf`](grammar.ebnf).

This chapter is a draft: anything in it may still change. The rules of the
standard modules ([`std/time`](std/time.schema.haus),
[`std/uuid`](std/uuid.schema.haus)) and of the official packages are written
in this language, in their schemas. A package's rules are written in its
`schema.haus`, and every schema binding checks them
([`packages.md`](packages.md) §6).

"MUST", "SHOULD" and "MAY" are used as in RFC 2119.

## 1. Overview

A **rule** says which values of a type's shape are values of the type: that
`2025-02-29` is no date, that a latitude stops at 90. It is written after
the type's definition, here in a package's `schema.haus`:

```haus-schema
fn leap(y)       = y mod 4 == 0 and (y mod 100 != 0 or y mod 400 == 0)
fn days_in(y, m) = if m == 2 then (if leap(y) then 29 else 28)
                   else if m in { 4, 6, 9, 11 } then 30 else 31

pattern date = {year: digit*4 in 0..9999} "-" {month: digit*2 in 1..12} "-" {day: digit*2 in 1..31}
  where day in 1..days_in(year, month)        otherwise "the month has no such day"

type Date = closed < Date String >
  by "RFC 3339, section 5.6"
  where Date(s): s is date
  ok  Date("2024-02-29")
  bad Date("2025-02-29")

type Currency = < >
  by "ISO 4217, the form of a code"
  where tag is upper*3
  ok  EUR, CHF
  bad Eur, EURO

type LatLng = closed < LatLng Float64 Float64 >
  by "WGS 84, degrees, latitude first"
  where LatLng(lat, lng):
    lat in -90..90                            otherwise "the latitude is out of range",
    lng in -180..180                          otherwise "the longitude is out of range"
  ok  LatLng(38.7223, -9.1393)
  bad LatLng(91, 0)

type BBox = closed < BBox LatLng LatLng >
  by "RFC 7946, section 5"
  where BBox(LatLng(south, _), LatLng(north, _)):
    south <= north                            otherwise "the south edge is north of the north edge"
  ok  BBox(LatLng(0, 170), LatLng(10, -170))
  bad BBox(LatLng(10, 0), LatLng(0, 0))
```

Data stays plain haus. An application imports `Date` from the package and
writes `{ day: Date }`. Decoding
`{ day: Date("2025-02-29") }` with it is `rule-rejected` at `$.day`, with the
message "the month has no such day", in every binding. (`std/time`'s `Date`
is built in, and reports `invalid-time`: core §15.)

The language has no loops and no recursion, patterns are matched in one
pass without backtracking, every size is bounded and computed when the
schema is loaded, integers are exact and proven at load to fit 64 bits, and
no operation can fail. So every check terminates, takes time linear in the
value, and gives the same answer in every binding; and a schema with rules
is data, safe to load from anyone. What a rule can't say (a checksum over a
variable length, membership in a registry, anything about another field, the
clock) is not part of the type: it stays in the application.

## 2. Where rules are written

### 2.1 Files

A rule, and the definitions it uses (character sets, named patterns and
functions, §3), may be written in any schema file: a standard module (core
§13.2), a schema package's `schema.haus` (core §13.3), or an application's own
files. The language is the same everywhere, with the same limits.

Where a rule stands decides who it speaks for. A rule in a standard module or
a package defines a type for everyone who imports it, and meets the four
requirements of core §13.1: it decides what a value is, never whether an
application accepts it. A rule in an application's own schema is that
application's decision, and may also state a preference (`where
Passengers(n): n <= 9`); such a rule belongs there, never in a package that
others import.

### 2.2 Types

- A rule stands only on a variant written directly as the type's definition,
  open or closed: `type T = closed < … >` or `type T = < … >`. On any other
  type, also a variant in parentheses (`type T = (closed < … >)`), on a type
  with parameters, and on a `Stream`, it is `rule-invalid`.
- A rule has **clauses**. A **case clause**, `where Tag(…): conditions`,
  names one case written in the variant itself (not one copied by a spread),
  and applies to the values of that case. A type has at most one clause per
  case.
- A **tag clause**, `where tag is pattern`, applies to every value of the
  type: it accepts a value without payload whose tag the pattern accepts
  (§4.3). A type has at most one.
- A case without a clause, and an unknown value of an open variant (core
  §15), are not checked by the rule, unless the type has a tag clause.

### 2.3 What a rule sees

A rule is checked on the value the type's shape decoded (core §15), free of
codecs: a `Float64` is the float its literal rounds to, a `Decimal` its exact
number, a `String` its code points after escapes, and each part of the value
as the shape decoded it, whatever codecs the application set (core §13.4).
The rules of a value's parts are checked before its own (§9.1). A rule
changes nothing about equality, the canonical form or the hash (core §2,
§12): two spellings of one value that a rule accepts stay two haus values.

## 3. Syntax

### 3.1 Words and names

These are the **words** of the rule language:

`type` `fn` `pattern` `chars` `where` `is` `otherwise` `in` `by` `ok` `bad`
`tag` `if` `then` `else` `and` `or` `not` `div` `mod` `has` `len`

and these the names of the **built-in character sets**: `digit` `upper`
`lower` `alpha` `alnum`.

A word or name is a whole run of `[A-Za-z0-9_]` that starts with a letter or
`_`: `index` is a name, not `in` followed by `dex`. A number may be followed
directly by a word: `2in` is the number 2 and the word `in`.

- A **name** (of a character set, named pattern, function, parameter,
  capture, or a binder's argument) is `[a-z_][A-Za-z0-9_]*`, and not `_`, a
  word, `import`, or the name of a built-in character set. A word, `import`
  or a built-in character set name where a name is written is `schema-syntax`
  (a capture `{alnum: "a"}`, a function `fn tag() = 1`, `pattern import = "a"`).
- Character sets, named patterns and functions share one namespace. A
  capture, parameter or binder name that is the name of a character set,
  named pattern or function defined anywhere in the file, also after it, is
  `schema-syntax` (checked once the whole file is read). A character set,
  pattern or function defined twice is `rule-invalid`.
- `len` and `has` stand only as calls: `len(s)`. A bare `len` in an
  expression, or `digit == 3`, is `schema-syntax`.
- In a schema file, the words and the built-in character set names can't be
  type parameters (core §14): `type T in = …` is `schema-syntax`. (`closed`
  is a schema-type keyword that type parameters exclude, core §14, and is not
  a word of the rule language.)

### 3.2 Blanks, numbers and strings

Blanks are `ws` of the core grammar: spaces, tabs, line breaks and comments.
They may stand between any two tokens, except before a pattern's suffix `?`
or `*`, and may be empty where nothing else separates the tokens:
`len(s) in 0..5otherwise "m"` is valid. They separate parts and never count:
a space in a text is written `" "`. These are single tokens, with no blank
inside: a count `*n`, `*n..m`, `*n..`; a range of
characters `"a".."f"`, in patterns and character sets; a negative literal
`-5` in a set or after `??`; and the operators `==`, `!=`, `<=`, `>=` and `??`. In
`a in x..y` and in a capture's range, blanks may stand around `..`.

**Numbers** of the rule language (literals, counts, range ends) are decimal
integers that follow the haus `int` rule (core grammar), without a sign:
`0`, or a digit 1–9 followed by digits, with single `_` between digits.
A number may not be followed by a digit, a `_`, or a `.` that doesn't start
`..`: `p*01`, `1_`, `1.5` and `0x1` are `schema-syntax`. A number has at most
1000 characters, its `_` counted, as a number literal of the core (core §7):
a longer one is `number-too-long`, found while the file is read, in source
order with the syntax errors (§8.1), wherever it stands (a literal, a count, a
range end, a set's element).

**Strings** are basic strings of the core grammar (`"…"`, with the escapes
of core §4), never block strings. Their value is the code points after the
escapes. A string ends at its first unescaped quote, so `"""a"` in a pattern
is `""` followed by `"a"` (blanks may be empty), never a block string
(examples are haus values, §4.4, where the core reads them).

### 3.3 Grammar

The rule language adds these productions to the schema file grammar of
[`grammar.ebnf`](grammar.ebnf), which holds the same text; `ws`,
`basic_string`, `value`, `tag`, `type_name`, `param`, `type`, `attribute`
and `import` are the core's.

```
schema_file ::= ws ( ( import | typedef | fndef | patdef | charsdef ) ws )*
typedef     ::= ( attribute ws )* "type" ws type_name ( ws param )* ws "=" ws type [ ws rule ]

rule        ::= "by" ws basic_string ( ws clause )* ( ws example )+
clause      ::= "where" ws binder ws ":" ws cond ( ws "," ws cond )* [ ws "," ]
              | "where" ws "tag" ws "is" ws pattern [ ws "otherwise" ws basic_string ]
binder      ::= tag [ ws "(" ws sub ( ws "," ws sub )* ws ")" ]
sub         ::= "_" | name | binder
cond        ::= ( name ws "is" ws pattern | expr ) [ ws "otherwise" ws basic_string ]
example     ::= ( "ok" | "bad" ) ws value ( ws "," ws value )*

fndef       ::= "fn" ws name ws "(" ws [ name ( ws "," ws name )* ws ] ")" ws "=" ws expr
patdef      ::= "pattern" ws name ws "=" ws pattern
                [ ws "where" ws cond ( ws "," ws cond )* [ ws "," ] ]
charsdef    ::= "chars" ws name ws "=" ws citem ( ws "|" ws citem )*
citem       ::= basic_string [ ".." basic_string ] | pname

pattern     ::= pseq ( ws "|" ws pseq )*
pseq        ::= prep ( ws prep )*
prep        ::= pprim [ "?" | "*" [ nat [ ".." [ nat ] ] ] ]
pprim       ::= basic_string [ ".." basic_string ]
              | pname
              | "(" ws pattern ws ")"
              | "{" ws name ws ":" ws pattern [ ws "in" ws sum ws ".." ws sum ] ws "}"

expr        ::= "if" ws expr ws "then" ws expr ws "else" ws expr | disj
disj        ::= conj ( ws "or" ws conj )*
conj        ::= neg ( ws "and" ws neg )*
neg         ::= "not" ws neg | cmp
cmp         ::= sum [ ws ( cmpop ws sum
                         | "in" ws ( sum ws ".." ws sum
                                   | "{" ws literal ( ws "," ws literal )* ws "}" ) ) ]
cmpop       ::= "==" | "!=" | "<=" | ">=" | "<" | ">"
sum         ::= term ( ws ( "+" | "-" ) ws term )*
term        ::= unary ( ws ( "*" | "div" | "mod" ) ws unary )*
unary       ::= "-" ws unary | nat | basic_string | "(" ws expr ws ")"
              | ( "len" | "has" ) ws "(" ws args ")"
              | name [ ws "(" ws args ")" | ws "??" ws literal ]
args        ::= [ expr ( ws "," ws expr )* ws ]
literal     ::= "-"? nat | basic_string

name        ::= [a-z_] [A-Za-z0-9_]*   (* not "_", a word, "import", or a built-in character set name *)
pname       ::= [a-z_] [A-Za-z0-9_]*   (* a character set or a named pattern: not "_", a word, or "import" *)
nat         ::= "0" | [1-9] ( "_"? [0-9] )*
```

Where the grammar allows several readings, these decide:

- A pattern continues as long as the next token can start a part (a string,
  `(`, `{`, or a `pname`) or is `|`. So it ends at `,`, at the words
  (`otherwise`, `where`, `in`, `ok`, …), at `import`, `}`, `)` and `@`, and at
  the end of the file. A suffix `?` or `*` follows its part directly:
  `"a" ?` is `schema-syntax`.
- After a comma, a clause's conditions end where `where`, `ok` or `bad`
  follows (a comma after the last condition); a named pattern's conditions
  end where `type`, `fn`, `pattern`, `chars`, `import`, `@` or the end of the
  file follows.
- In a `cond`, a name followed by the word `is` starts `name is pattern`;
  anything else is an expression.
- A `-` where a binary operator can stand is subtraction: `x -5` is `x - 5`.
- Precedence, from loosest: `if`; `or`; `and`; `not`; comparisons and `in`
  (not chained: `a < b < c` is `schema-syntax`); `+` and `-`; `*`, `div` and
  `mod`; unary `-`. Binary operators group to the left. An `if` inside an
  operand is written in parentheses.

These are `schema-syntax` too: a type with a rule and no `by`, a rule with no
example, a set with no literal (`x in {}`), a call written `T()` as a
binder, a comma after an example's last value (a comma must be followed by a
value: `ok T("a"),` before `bad`, `type`, `where`, another comma or the end
of the file; so also a comma between two examples, `ok T("a"), bad T("b")`),
and an example value that is not a
valid haus value within the default limits of core §7 (`ok T(007)`). The
comments, whitespace and strings of a schema file have the codes of core §14
(`unterminated-string`, `control-character`, …).

## 4. Rules on types

### 4.1 `by`

A rule starts with `by` and a string: the published definition it rests on
(core §13.1, requirement 1), such as `"RFC 9562, section 4"`. It is required
in packages and standard modules alike. Tools show it; it changes nothing. A
`by` without any clause is `rule-invalid`.

The string of a `by` and of every `otherwise` (§4.2, §4.3, §5.3) is a
**text**, which tools and error messages show as it is (§9.3). After its
escapes, a text holds no control character (U+0000–U+001F, U+007F–U+009F,
tab and line feed included), no bidirectional control (U+202A–U+202E,
U+2066–U+2069), and neither U+2028 nor U+2029, the characters core §4 forbids
raw and messages escape (core §9, item 2): `otherwise "a\u{1B}[2J"` and
`by "line\nbreak"` are `rule-invalid`. A text has at most 512 characters (code
points, after escapes), else `rule-too-large` (§7.1).

### 4.2 Clauses and binders

A case clause binds names to the case's arguments with a **binder** written
as the data is written: `Tag` for a case without payload, `Tag(sub, …)` with
one `sub` per argument of the case (a record case has one argument). Each
`sub` is:

- a **name**, for an argument whose type is written as `String`, `Bytes` or a
  number type of the prelude (`Int8`…`Int64`, `UInt8`…`UInt64`, `Int`,
  `Float32`, `Float64`, `Decimal`), in parentheses or not;
- `_`, which skips an argument of any type. An argument of any other type
  (an array, map, record, `Maybe`, `Secret`, a named type, a parameter) can
  only be skipped;
- a nested binder `Tag2(…)`, for an argument whose type is a type name
  defined directly as a closed variant with exactly one case, whose tag is
  `Tag2` (`BBox(LatLng(south, _), LatLng(north, _))`), written without
  parentheses around the variant (`type In = (closed < In String >)` is not
  direct, as in §2.2). Its cases are
  counted after spreads are resolved (core §9), so a case copied by a spread
  counts. `std/time` types have no variant definition of their own and are not
  targets of a nested binder; `std/uuid`'s `Uuid` is defined directly as
  `closed < Uuid String >` and can be bound as `Uuid(s)`. The inner type's own
  rule is checked before (§9.1).

A binder whose tag is not a case of the type, whose number of `sub`s is not
the case's, that names an argument of another type, or that binds one name
twice, is `rule-invalid`. A rule can't read inside an array, map, record or
`Maybe`, and functions can't recurse: no rule walks a recursive or nested
structure. Recursive types are unaffected: each node's own rule is checked
where the decoder meets it.

The **conditions** of a clause are separated by commas, and all must hold.
They are checked in source order (§9.1), and each may end with
`otherwise "message"`, the message of the error when it fails (§9.3).

The layout is free, as blanks never count (§3.2), but rules are written
alike: a clause with one condition keeps it on the clause's line
(`where Date(s): s is date`); a clause with several puts each on its own
line, indented below the clause (`LatLng` in §1). The same holds for a named
pattern's conditions. Indentation is only this convention: it means nothing.

### 4.3 Tag clauses

A tag clause, `where tag is pattern [otherwise "message"]`, gives the tags a
type's values may have: `type Currency = < >` with `where tag is upper*3`
accepts `EUR` and rejects `Eur`, and `EUR(1)`, a value with a payload, is
rejected too, all with `rule-rejected`. A record case's value (`T {}`,
`T { a: 1 }`) has a payload, even an empty one. The pattern MUST accept only tags:
every text it accepts matches `[A-Z][A-Za-z0-9_]*`, and it doesn't accept
the empty text; otherwise it is `rule-invalid`. This is judged on the
pattern alone (its expansion, §5.5), not on its named patterns' conditions or
capture ranges, which can only reject more. The tag is checked as
`s is pattern` checks a string (§9.2), without length first.

### 4.4 Examples

A rule ends with one or more examples, haus values of the type: `ok VALUE`,
a value the rule accepts, and `bad VALUE`, a value it rejects. `ok` and
`bad` may take several values separated by commas, each one example:
`ok EUR, CHF` is `ok EUR` followed by `ok CHF`. A comma inside a value (a
payload, a record, an array, a string) belongs to the value, which the core
reads (§3.2). A rule has at
least one example of each kind (else `rule-invalid`) and at most 64 of each,
counting values (else `rule-too-large`). When a schema is loaded, each example must be a value of
the type's shape, decoded as the shape decodes it, rules not applied (else
`rule-invalid`). Examples are run only by tools and tests (§10).

## 5. Patterns

A condition `s is pattern` says which texts a `String` argument may be. A
pattern describes the whole text: there are no anchors, and no partial
match.

### 5.1 Forms

| Form | Meaning |
|---|---|
| `"text"` | that text, code point by code point; `""` is the empty text |
| `"a".."f"` | one code point from the first to the second, both included. Each end is one code point, and both are digits, or both lowercase ASCII letters, or both uppercase ASCII letters, or both outside ASCII (U+0080 and above), the first not after the second; otherwise `rule-invalid` (`"A".."z"`, `"f".."a"`) |
| `digit` `upper` `lower` `alpha` `alnum` | the built-in character sets: `0`–`9`; `A`–`Z`; `a`–`z`; `upper` and `lower`; `digit`, `upper` and `lower` |
| a character set name | one code point of the set (§5.2) |
| `p q` | `p`, then `q` |
| `p \| q` | `p` or `q` |
| `p?` | `p` or the empty text |
| `p*` | any number of `p`, zero included |
| `p*n` | exactly `n` times `p` |
| `p*n..m` | `n` to `m` times `p` |
| `p*n..` | `n` or more times `p` |
| `( p )` | `p` |
| `{name: p}` | `p`, and `name` is the text it matched: a text capture (§5.4) |
| `{name: p in a..b}` | `p`, and `name` is the integer its digits spell, from `a` to `b`: an integer capture (§5.4) |
| a pattern name | the named pattern's body, and its conditions (§5.3) |

A count `n` or `m` is at most 255 (else `rule-too-large`), and in `p*n..m`,
`m` is not below `n` (else `rule-invalid`). A quoted string is one unit:
`"ab"*2` is `abab`. The `*` of a count is meant as a multiplication of
patterns: `digit*4` is `digit digit digit digit`, as `3 * 4` is
`3 + 3 + 3 + 3`; so counts are written `*n`, not as a regular expression's
`{n}`. There are no backreferences, lookarounds, anchors,
flags, wildcards, intersection or complement.

### 5.2 Character sets (`chars`)

`chars name = item | item | …` defines a set of characters (code points), at
the top level of the file. An item is one character (a string of exactly one
code point), a range `"a".."f"` with the rules of §5.1, or a built-in
character set or a `chars` defined before. An item of another length, a bad
range, or a name that is not a character set defined before is
`rule-invalid`. Items may overlap.

A character set always reads one character: it is **one position** (§5.5),
whatever its items. An alternation of character sets or characters is not:
`hex | digit`, with `chars hex = digit | "a".."f" | "A".."F"`, is two
positions and ambiguous on `7`. Unused character sets are allowed.

### 5.3 Named patterns

`pattern name = pattern`, at the top level, optionally followed by
`where` and conditions over the pattern's captures. Wherever the named
pattern is used, its conditions are checked (§9.2): a type can't use `date`
and forget the calendar. Its captures are visible only to its own
conditions, as a function's parameters are to its body, so one pattern can
be used twice in another. A named pattern without conditions has captures
no one sees: not the clause, not another named pattern that uses it (their
ranges are still checked, §9.2). Its conditions are expressions: an `is` condition
in them is `rule-invalid`. Unused named patterns are allowed, and are checked
where they are defined (§8).

### 5.4 Captures

A **capture** `{name: p}` names the text `p` matched. It may stand inside an
option or an alternative, never inside a repetition (`p*`, `p*n`, `p*n..m`,
`p*n..`, also `p*1` and `p*0..1`: write `p` and `p?`), else `rule-invalid`.
Nor may a named pattern that has captures or conditions, also through
other named patterns (`pattern q = p`, with `p` having conditions: `q*` is
`rule-invalid`). A name is bound
once in a clause: a capture named like a binder name or an earlier capture
of the clause, or bound twice in a pattern (`{x: "a"} | {x: "b"}`), is
`rule-invalid`. A capture is visible to the conditions after its `is`.

A capture is an **integer** exactly when it is written with `in a..b`; every
other capture is text, also one of digits only. So a capture's kind is
visible where it is written, never inferred from what its pattern accepts.
For an integer capture:

- its pattern reads digits only (`0`–`9`) and doesn't accept the empty text,
  else `rule-invalid` (`{d: alpha in 0..9}`, `{d: digit? in 0..9}`). Digits
  only is judged as written: every literal, range and character set in it,
  through named patterns, holds only digits (`""` does), so
  `{d: alpha*0 "1" in 0..9}` is `rule-invalid`;
- its pattern's longest text is at most 18 characters, else `rule-too-large`
  (`{d: digit*19 in 0..9}`, and `{d: digit*1.. in 0..9}`, which has no
  longest text);
- `a` and `b` are constant integer expressions: literals, operators, `if`,
  `len` of a string literal, and calls whose arguments are constant
  (`1..9007199254740991 div 86400`, `0..len("ab")`), evaluated when the
  schema is loaded, after the size step: their nodes count as conditions
  (§7.4), so no constant takes more than the condition limit to evaluate. An end with a name in it, or of
  another kind, is `rule-invalid`, and so is an empty range (`a` above `b`),
  or an end outside 64 bits (§6.5);
- its value is the number its digits spell in decimal, leading zeros
  included (`007` is 7). It must lie in `a..b`, checked after the match
  (§9.2).

A capture **may be absent** when it stands inside an option `p?` or an
alternative `p | q` of the pattern it is written in, the `is` pattern or a
named pattern's body (groups and enclosing captures don't change this):
`{x: "a"}?`, `({x: "a"} "b")?`, `{x: "a"} | "b"`. Any other capture is always
present, also `{x: "a" | "b"}`. A capture that may
be absent is used only as `has(name)` or `name ?? default` (§6.3).

### 5.5 Readings and ambiguity

**Expansion.** A pattern's meaning is defined on its expansion: character
sets and ranges become sets of code points, each named pattern its body, and each
count copies:

- `p*n`, and `p*n..m` with `m` = `n`: `n` copies of `p` in a sequence (`p*0`
  is the empty text);
- `p*n..m` with `m` > `n`: `n` copies, followed by `m` − `n` copies nested
  in options, so that a text has one reading: `p*0..2` is `(p (p)?)?`,
  `p*1..3` is `p (p (p)?)?`;
- `p*n..`: `n` copies, followed by `p*`.

In the expansion, each character of a literal and each character set or range is a
**position**, which reads one character of its set. Every position is its
own, also in copies and in each use of a named pattern. Each capture, and
each use of a named pattern with conditions, is a **tag** around its
expansion; a named pattern without conditions is its body, with the tags
of the captures in it.

**Readings.** A reading of a text is the list of what the pattern passes
reading it: each position with the character it reads there, and each tag's
opening and closing, in order. The readings of:

- the empty text: one, the empty list;
- a position: one for each character of its set;
- `p q`: a reading of `p` followed by one of `q`;
- `p | q`: a reading of `p`, or one of `q`;
- `p?`: the empty list, or a reading of `p`;
- `p*`: the empty list, or a reading of `p` followed by one of `p*`;
- a tag around `p`: its opening, a reading of `p`, its closing.

A pattern **accepts** a text when one of its readings reads that text.
Readings are lists: two ways to the same list are one reading, so readings
differ by their positions and tags only, never by the branch taken. So `("" | "")`
has one reading of the empty text, and `("a"*)*` one of each text it
accepts.

**Ambiguity.** A pattern is **ambiguous** when some text has two different
readings. Every pattern MUST be unambiguous, with or without captures, else
`rule-invalid`. Then a matching text has one reading, its captures one
value, and matching costs at most one live path per position. Ambiguous:

- `({x: ""} | "")` and `{c: alpha*}?`: the empty text with and without the tag;
- `({a: ""} | {b: ""}) "x"` and `"x" ({a: ""} | {b: ""})`;
- `{x: "a"} ("b" | "b")`: one capture value, but two positions read `b`;
- `("a"?)*0..2`: the two copies of `"a"` are two positions;
- `"a"* "a"*` and `hex | digit` (§5.2);
- `(e | "")` with `pattern e = "" where 1 == 1`: the reading decides
  whether `e`'s conditions run.

Unambiguous: `("" | "")`, `"a" ("" | "")`, `("a"*)*`, `"a"*0..2`,
`digit* digit`, and `(e | "")` with `pattern e = ""`.

In terms of the position automaton (Glushkov's, with the tags crossed on its
edges), whose states are the start and the positions, an edge is a triple: a
source, a target, and the sequence of tags crossed between them; two ways
with the same triple are one edge. Two readings of one text are two paths
that differ in at least one edge, or that end with different final tag
sequences. A binding decides ambiguity over the pairs of states `(p, q)`,
`p` = `q` included. The error's message SHOULD give a text with two
readings; which text is not specified.

**Captures.** A capture takes part in a match when its tag is in the
reading, and its text is the text read between the tag's opening and
closing.

## 6. Conditions

### 6.1 Kinds

Every expression has a **kind**:

| Kind | What has it |
|---|---|
| integer | number literals, integer captures, binder names of `Int8`, `Int16`, `Int32`, `Int64`, `UInt8`, `UInt16`, `UInt32`, and arithmetic |
| compared-only number of a type | binder names of `Int`, `UInt64`, `Decimal`, `Float32`, `Float64`, one kind per type (§6.6) |
| text | string literals, text captures, binder names of `String` |
| bytes | binder names of `Bytes` |
| condition | comparisons, `in`, `has`, `not`, `and`, `or` |

A function's parameter has one kind, that of its arguments, the same at
every call (§6.4).
Each condition of a clause or a named pattern is of kind condition.
Anything else is `rule-invalid`.

### 6.2 Operators

| Expression | Operands | Kind |
|---|---|---|
| `a + b`, `a - b` | integers | integer |
| `a * b` | integers, one of them a number literal, optionally negated (`3`, `-3`; `(3)` is not a literal) | integer |
| `a div k`, `a mod k` | an integer and a positive number literal `k` (not negated, not in parentheses) | integer |
| `-a` | an integer | integer |
| `a == b`, `a != b` | two integers; two texts; two compared-only numbers of one type; or a compared-only number and a number literal (§6.6) | condition |
| `a < b`, `<=`, `>`, `>=` | the same, without texts | condition |
| `a in x..y` | an integer and integer ends; or a compared-only number and number literals as ends | condition |
| `a in { l, … }` | an integer and number literals; a text and string literals; or a compared-only number and number literals | condition |
| `not c`, `c and d`, `c or d` | conditions | condition |
| `if c then a else b` | a condition, and two integers or two conditions | that of `a` |
| `len(x)` | a text (its code points) or bytes (its bytes) | integer |
| `has(x)`, `x ?? d` | a capture (§6.3) | condition; the capture's |
| `f(a, …)` | §6.4 | that of `f`'s body |
| `( e )` | any | that of `e` |

The elements of `in { … }` and the default after `??` are the grammar's
`literal` (§3.3), with no blank after a minus, so anything else there
(`{(3)}`, `{- 5}`, `?? - 1`) is `schema-syntax`, not a kind error. The other
literals of the table (the ends of `in x..y` for compared-only numbers, the
literal of `*`, the `k` of `div` and `mod`) are judged by kind: `a * (3)` is
`rule-invalid`, and so is `2 * 3 * len(s)`, as `*` groups to the left and
`2 * 3` is no literal.

`a in x..y` holds when `x <= a` and `a <= y`: both ends are included, here
as in counts and capture ranges. `div` rounds down, and `mod` gives
`0..k−1` (`-7 div 2` is −4, `-7 mod 2` is 1). Texts are equal when their
code points are. `=` is not an operator. A **negative literal** is a unary
`-` whose operand is a number literal itself (blanks may stand between
them): `-5`. `-x` and `-(5)` are a unary minus, and so is the outer `-` of
`- -5`.

### 6.3 Captures that may be absent

A capture that may be absent (§5.4) is used only in `has(x)`, which holds
when it took part in the match, and in `x ?? d`, which is its value when it
took part and `d` when not. `d` is a number literal, possibly negative, for
an integer capture, and a string literal for a text capture. Any other use
of such a capture is `rule-invalid`, also as the argument of a function or
of `len`. There is no narrowing: `not has(d) or d != 4` is `rule-invalid`;
write `(d ?? 0) != 4`. `has` and `??` may also be used on a capture that is
always present, and on nothing else: on a binder name, a parameter, a
literal or a name in parentheses (`has((c))`) they are `rule-invalid`.

### 6.4 Functions

`fn name(a, b, …) = expression`, at the top level, defines a function; it
may have no parameters (`fn f() = 3`). Its parameters are distinct names
(else `rule-invalid`). Its body may use its parameters, `len`, and functions
defined before it, each called with as many arguments as it has parameters,
and `*`, `div` and `mod` with their literals (§6.2), which are written in the
body: a parameter is never a literal (`fn f(x, k) = x * k` is `rule-invalid`);
not `has` or `??`, which
apply to captures only. So no function can call itself, directly or not.
Anything else in a body is `rule-invalid` where the function is defined.
Kinds are not judged there (a body's parameters have none until its first
call, below): a kind error in a body, such as `fn f(x) = x and 1`, is
`rule-invalid` at the function's first call, and a function nobody calls is
reported only as uncalled.

A function's parameters have no declared kinds: each takes the kind of its
argument at the function's **first call**, and every later call passes
arguments of the same kinds, else that call is `rule-invalid`
(`fn same(a, b) = a == b` can't be called with two integers and then with two
texts). Kinds are those of §6.1: `Int8` and `UInt32` binder names are both
integers, a `Float64` and a `Decimal` are not one kind. The first call is the
first the kind step meets: definitions in source order, the parts of each in
source order, the text of an expression as written with a call's arguments
before the call, and a function's body at its first call. So each body is
checked for kinds once, and the kind step is linear in the rules.

Intervals are worked out per call: each call is checked as if the body were
written there with each parameter replaced by its argument (the 64-bit check,
§6.5). That happens after the size step (§8.2), which has bounded the inlined
expression. An argument is checked where it is written (scope, kind, a
capture that may be absent, the 64-bit check), whether or not the body uses
its parameter: with `fn f(a) = 1 > 0`, `f(15 + x)` with `x` a capture that may
be absent is `rule-invalid`, and its kind fixes the parameter's. A binding
never inlines naively (`fn f_i(x) = f_(i−1)(x) + f_(i−1)(x)` would take 2⁴⁰
steps).

A function that no definition of the file calls (a rule, a named pattern, a
capture range, or another function, used or not) is `rule-invalid`,
reported after every definition (§8.1). Functions, like named patterns and
character sets, are local to their file and can't be imported.

### 6.5 Integers and the 64-bit check

Integers are exact. When a schema is loaded, every integer expression is
given an **interval**, and every one, at every place where it is evaluated,
MUST lie within the signed 64-bit integers, −2⁶³ to 2⁶³ − 1; else the rule
is `rule-invalid`. So no binding can overflow, wrap or round. The intervals:

| Expression | Interval |
|---|---|
| a number literal `n` | `n..n`; `n` itself must fit, before a minus: `-9223372036854775808` can't be written (write `-9223372036854775807 - 1`) |
| a binder name of `Int8`, `Int16`, `Int32`, `Int64`, `UInt8`, `UInt16` or `UInt32` | the type's range |
| an integer capture | its range `a..b` |
| `x ?? d` on an integer capture | the hull of its range and `d`; `d` is a literal, so its `n` must fit before the minus, as above |
| `len(x)` | `0..16777216` (the string limit of core §7), whatever `x` |
| `-a` | `−hi..−lo` |
| `a + b`, `a - b` | `lo₁ + lo₂..hi₁ + hi₂`, `lo₁ − hi₂..hi₁ − lo₂` |
| `a * k`, `k * a` | each end times `k` (ordered) |
| `a div k` | each end divided by `k`, rounded down |
| `a mod k` | `0..k−1`, whatever `a` |
| `if c then a else b` | the hull of `a`'s and `b`'s |
| `f(a, …)` | that of `f`'s body, with each parameter's interval its argument's |

No tighter analysis is made, since that would change which rules load. The
literals of a set `in {…}` are not checked: a set may hold any integer, and
one beyond 64 bits matches no value of kind integer. A capture's
interval is its declared range: that is sound because the range is checked
before any condition reads the capture (§9.2). With `len(s) * 549755813887 > 0`
a rule loads; with `len(s) * 549755813888 > 0` it is `rule-invalid`.
`len(x)`'s static interval `0..16777216` is fixed at the default string limit
of core §7 (and does not grow with later minor versions, core §10): if a
binding decodes with a higher configured string limit and a rule evaluates
`len(x)` on a `String` or `Bytes` longer than 16,777,216, it MUST evaluate
the expression with exact arithmetic that cannot overflow (such as
arbitrary-precision or checked wider integers), and MUST NOT wrap, trap, or
reject the value with `string-too-long`.
An `Int64` binder name spans all 64 bits, so `g + 1`, `g - 1` and `-g` are
`rule-invalid`; it can be compared, and `g div k`, `g mod k` and `g * 1`
load.

### 6.6 Compared-only numbers

Arguments of `Int`, `UInt64`, `Decimal`, `Float32` and `Float64` take no
arithmetic. Two of the same type compare by their numeric value (`19.90`
and `19.9` as `Decimal`s are equal); one compares with a number literal,
possibly negated, on either side, written there: a parameter or a call is
never one (`x == three()` with `fn three() = 3` is `rule-invalid`); the ends of `in a..b` and the elements of
`in {…}` on them are such literals, not expressions. A literal compared with
a `Float64` is at most 2⁵³ in magnitude, and with a `Float32` at most 2²⁴,
so that the float type holds it exactly, set elements included
(`lat in {9007199254740993}` is invalid); else `rule-invalid`, in the step
of kinds (§8.2). A literal in a comparison or a range is also subject to the
64-bit check of §6.5; set elements are not (§6.5).

A float compares as its value: `-0` equals `0`, and `Infinity` and
`NegInfinity` compare as the infinities. A **NaN** fails every condition in
which the name of its argument is written, also as the argument of a call,
with that condition's message, whatever the condition says: `not (lat > 90)`
doesn't let `NaN` through.

## 7. Limits

### 7.1 The limits

Every limit is fixed, computed on the rule when the schema is loaded,
without expanding anything, and gives `rule-too-large` when it is exceeded.
The counts can grow far beyond any limit before they are compared (a
parameter used twice in each of a chain of functions, counts of 255 nested):
a binding counts with saturating arithmetic, or stops counting once a limit is
passed.

| Limit | Value | Loads | Doesn't |
|---|---|---|---|
| positions of one pattern (§7.3) | 1024 | `"a"*255 "b"*255 "c"*255 "d"*255 "e"*4` | `… "e"*5` |
| positions of a pattern with a capture or a named pattern with conditions anywhere in it (§7.3) | 256 | `{x: "a"*255 "b"}` | `{x: "a"*255 "b"*2}` |
| a count `n` or `m` | 255 | `"a"*255` | `"a"*256` |
| nodes of one pattern (§7.2) | 65,536 | `(""*255)*255 ""*253` | `(""*255)*255 ""*254` |
| captures of one pattern (§7.3) | 32 | 32 captures | 33; 32 in a named pattern with conditions |
| digits of an integer capture (§5.4) | 18 | `{d: digit*18 in 0..999999999999999999}` | `digit*19`, `digit*1..` |
| nodes of one clause's conditions (§7.4) | 4096 | `len(s) + -1 + … > 0` with 2046 terms `-1` | 2047 terms |
| `is` conditions in one clause | 256 | 256 `s is "a"` conditions | 257 |
| parameters of a function (§6.4) | 32 | `fn f(a1, …, a32) = a1` | 33 parameters |
| runs expanded in one `chars` definition (§5.2) | 4096 | `chars c = …` whose items sum to 4096 runs before merging | 4097 runs |
| nesting of a pattern, an expression or a binder (§7.5) | 128, as for types (core §14) | `f128(1)` (§7.5) | `f128(len(s))` |
| examples of one kind (values, §4.4) | 64 | 64 `ok` values | 65 `ok` values |
| characters of a text (`by`, `otherwise`), after escapes (§4.1) | 512 | `otherwise` and 512 characters | 513 |
| load cost of a schema, all its files together (§7.8) | 2²⁴ (16,777,216) | 7 uses of a pattern of 1024 literal characters, its definition included | 8 |

A number's length (§3.2) is limited where the file is read, as a number
literal of the core is: more than 1000 characters is `number-too-long`.

### 7.2 Nodes of a pattern

The nodes of a pattern are counted on its expansion, with named patterns
inlined:

| Part | Nodes |
|---|---|
| a literal `"text"` | 1 plus its code points; `""` counts 1 |
| a range, a character set (built-in or defined) | 1 |
| a sequence `p q …` of two or more, an alternative `p \| q \| …` of two or more | 1 plus its parts |
| `p?`, `p*`, a capture `{x: p}` (also with a range) | 1 plus `p` |
| `( p )` | `p` |
| a reference to a named pattern | its body; the reference itself counts nothing |
| `p*n..m` | 1 + m × `p` + (m − n): one sequence of `m` copies, the last `m − n` in options, one node each, as counted here whatever the nesting of §5.5 |
| `p*n` | as `p*n..n`: 1 + n × `p` (`p*0` counts 1) |
| `p*n..` | 1 + n × `p` + 1 + `p`: one sequence of `n` copies, and a star of one more |

So `"a" "b"` has 5 nodes, `p*0..2` (`(p (p)?)?`) has 3 + 2 × `p`, and
`(""*255)*255` has 1 + 255 × 256 = 65,281. A capture's range is no node.

### 7.3 Positions and captures

The **positions** of a pattern are those of its expansion (§5.5): a literal
has one per code point (`""` none), a character set or range one, a reference its
body's, `p*n..m` and `p*n` m × `p`'s, and `p*n..` (n + 1) × `p`'s. The
smaller limit, 256, applies when the pattern has a capture or a use of a
named pattern with conditions anywhere in it, following references; the
conditions of the clause the `is` stands in don't count.

The **captures** of a pattern are counted after inlining named patterns:
each capture, the captures inside the named patterns it uses, and one marker
for each use of a named pattern with conditions.

### 7.4 Nodes of conditions

The nodes of an expression are counted after inlining functions:

| Expression | Nodes |
|---|---|
| a number or string literal, a negative literal `-5`, a name, `has(x)`, `x ?? d` | 1 |
| `( e )` | `e` |
| `-e`, `not e`, `len(e)` | 1 plus `e` |
| a binary operator, a comparison | 1 plus both operands: `a + b + c` counts 5 |
| `a in x..y`, `if c then a else b` | 1 plus its three parts |
| `a in { l₁, …, lₖ }` | 1 plus `a` plus k |
| `f(a₁, …, aₙ)` | `f`'s body with each parameter replaced by its argument; the call itself counts nothing |

For a call: the body is counted with each occurrence of a parameter replaced
by its argument, and the body's own calls are counted the same way, so an
argument counts once for each place it ends up in; an argument whose
parameter the function doesn't use counts once, as written, at that call
(also inside a body: with `fn f(x) = 1` and `fn g(a) = f(a) + f(a)`, `g(X)`
counts 3 + 2 × `X`). So with
`fn f(a) = 1 > 0` (3 nodes), `f(x)` with an argument of 4093 nodes counts
4096 and loads, with one of 4094 it doesn't; with
`fn f_i(x) = f_(i−1)(x) + f_(i−1)(x)` and `fn f_1(x) = x`, `f11(len(s)) == 1`
counts 1023 + 1024 × 2 + 2 = 3073 and loads, and `f12(len(s)) == 1` doesn't.

The nodes of one **clause** are the nodes of its expression conditions, and,
for each `s is p`, the nodes of the conditions of the named patterns `p`
uses, each use counted, nested uses included, and the nodes of both ends of
every capture range in `p` and in those named patterns, counted the same way;
`s is p` counts nothing itself. A tag clause's nodes are those of the named
patterns and capture ranges its pattern uses, counted the same way. So
`s is {d: digit in 0..f(0)}`, with `fn f1(x) = x` and
`fn f_i(x) = f_(i−1)(x) + f_(i−1)(x)` (`f_i(0)` has 2^i − 1 nodes), loads
with `f12` (1 + 4095 = 4096 nodes) and is `rule-too-large` with `f13`, before
anything is evaluated. `len(s) + -1 + … + -1 > 0` with `t` terms
has 2 + 2t + 2 nodes: 2046 terms load, 2047 don't; with terms `-len(s)`
(a unary minus, 3 nodes each, and its `+`) it has 2 + 4t + 2: 1023 terms
load, 1024 don't. The nodes of a **named pattern** are those of its own
conditions, its capture ranges' ends, and the named patterns its body uses,
and are limited where it is defined too.

### 7.5 Nesting

Nesting is counted after inlining named patterns and functions, so a chain
`pattern p_i = p_(i−1)`, or `fn f_i(x) = f_(i−1)(x)`, counts every link.
The **depth** of a pattern:

| Pattern | Depth |
|---|---|
| a literal, a range, a character set | 0 |
| `( p )` | 1 + `p` |
| `{x: p}` | 1 + `p`; with a range `in a..b`, 1 + the deepest of `p`, `a` and `b` |
| a reference to a named pattern | 1 + its body |
| a sequence, an alternative, `p?`, `p*`, a count | the deepest of its parts: no level |

The depth of an expression:

| Expression | Depth |
|---|---|
| a literal, a negative literal `-5`, a name, `has(x)`, `x ?? d` | 0 |
| `( e )`, `not e`, `-e` (a unary minus) | 1 + `e` |
| `if c then a else b` | 1 + the deepest of its three parts |
| a binary operator, a comparison, `a in x..y`, `a in {…}` | the deepest operand: no level, so a chain `a + b + … + z` is flat |
| `len(a)` | 1 + `a` |
| `f(a₁, …, aₙ)` | 1 + the depth of `f`'s body with each parameter replaced by its argument |

A call counts **one** level together with its arguments, and each argument
counts at its parameter's place in the inlined body, not where it is
written: 1 + max(D, max over j of (dⱼ + depth of aⱼ)), where D is the depth
of `f`'s body with its parameters counted as names, and dⱼ the deepest level
at which parameter j stands in it, or is passed to a parameter its callee
doesn't use (at that call's level). An argument whose parameter the body
doesn't use at all counts at the call, as written (dⱼ = 0). With `fn f1(x) = x` and
`fn f_i(x) = f_(i−1)(x)`:

- `f128(1)` has 128 levels and loads; `f129(1)`, `f128(len(s))` and
  `f127((len(s)))` have 129: too deep;
- `f1((…len(s)…))` with 126 parentheses has 1 + 126 + 1 = 128 and loads;
- with `fn f(a) = 1 > 0`, `f(((…1…)))` with 127 parentheses has 128 and
  loads, with 128 it doesn't;
- `len(s) > ((…(-5)…))` with 128 parentheses loads (`-5` is a literal);
  with `-(5)` inside, 126 parentheses load and 127 don't; with `-len(s)`
  inside, 128 don't.

Each `is` pattern, tag clause pattern, and condition is limited on its own:
an `s is p` adds no level to `p`, and the conditions of a named pattern are
not counted inside the pattern that uses it.

The **depth** of a binder is 0 for `Tag` or `Tag(sub, …)` whose `sub`s are
only `_` and names, and 1 + the deepest nested binder among its `sub`s
otherwise (so `BBox(LatLng(s, _), LatLng(n, _))` has depth 1). A binder of
depth above 128 is `rule-too-large`.

### 7.6 Where the limits apply

The limits apply to each `is` and tag clause where it is written, after
inlining. They apply to a named pattern also where it is defined, counted as
if it were used alone (`s is p`): its own marker counts when it has
conditions, so a pattern with 33 captures, or with 32 and conditions, is
`rule-too-large` even if no rule uses it. At the definition, the nesting is
that of the body itself: the reference level of `s is p` is not counted
there. So with `pattern p1 = "a"` and `pattern p_i = p_(i−1)`, `p129`
(whose body is 128 levels deep) loads and `p130` doesn't; `s is p128` loads
and `s is p129` doesn't. A named pattern `g` whose body is `"a"` in 128
parentheses loads, and can't be used; with 127, `s is g` loads. Each
condition of a named pattern is limited to 128 levels at the definition.

### 7.7 Deep text

A binding that reads rules with the call stack MAY stop reading a pattern,
expression or binder nested deeper, as written, than a depth it documents,
of at least 2000 levels counted as §7.5 counts them before inlining (a call
`f(…)` then counts one level, as `len(…)` does, and each nested binder
`Tag(…)` inside a binder counts one level), and report
`rule-too-large` (such text is over the limit of 128 in any case). It MUST
NOT overflow its stack on deeper text. It MUST read operator chains of any
length, as long as the node limit allows (a chain of 4096 nodes loads and
evaluates), without recursing per operator. A binding that stops there may
report `rule-too-large` where a file has an error earlier in the order of
§8.1; the conformance tests don't compare such files.

### 7.8 The load cost of a schema

Loading a pattern builds its automaton and checks it for ambiguity (§5.5,
§9.6): work that grows with its nodes, its positions and their character
sets. The limits above bound one pattern, and a file can use one pattern many
times, and a schema can import many files (core §14: 256), so a schema has a
budget for the patterns its files load:

- The **uses** of a file are each `is`, each tag clause's pattern, and each
  named pattern's definition (checked as if used alone, §7.6). Each counts
  where it is written, also when it names a pattern another use names: a
  binding need not cache automata.
- The **cost** of a use is `N + P × (P + R)`, where `N` is its nodes (§7.2,
  named patterns inlined), `P` its positions (§7.3, named patterns inlined)
  and `R` the sum, over those positions, of the ranges of each position's
  set: a character of a literal, and a range
  `"a".."f"`, count 1; a character set counts the maximal runs of
  consecutive code points it holds, its items merged, counted on its
  definition (`chars hex = digit | "a".."f" | "A".."F"` counts 3,
  `chars c = "a" | "b" | "c".."e"` counts 1); the built-in sets count 1
  (`digit`, `upper`, `lower`), 2 (`alpha`) and 3 (`alnum`). `N`, `P` and
  `R` are computed as §7.2 and §7.3 compute nodes and positions, without
  expanding anything (`p*n` has n times the `R` of `p`).
- The **load cost** of a schema is the sum of the costs of the uses of every
  file it loads (the entry file, the files it imports, the standard modules
  and the packages it reaches, each file once), and is at most 2²⁴
  (16,777,216). One budget is shared by all of them, so a schema of many
  small files costs no more to load than one file with the same rules. It
  is counted in the size step of each definition (§8.2), in source order
  within a file, each use before its automaton is built, with saturating
  arithmetic (§7.1); the use that brings the sum above 2²⁴ is
  `rule-too-large`. Whether a schema is over the budget doesn't depend on the
  order in which a binding loads its files; which use it reports, when the
  files together pass it, may (a binding names the file and place of the use
  it reports). When that use is in a standard module, the error is reported
  at the import of that module.

So a pattern of 1024 literal characters (`"a"*255 "b"*255 "c"*255 "d"*255
"e"*4`) has 2054 nodes and costs 2054 + 1024 × 2048 = 2,099,206 (2²¹ +
2054). A schema may load it 7 times, its definition included (14,694,442);
the 8th use is `rule-too-large` (16,793,648), whether its 8 uses are in one file or spread over several. A use without positions costs
its nodes: `(""*255)*255 ""*253` costs 65,536 (2¹⁶), and 256 such uses
fill the budget. One `is` of 1024 positions of one set of 14 runs
(`c*255 c*255 c*255 c*255 c*4`, 1030 nodes) costs 1030 + 1024 × (1024 +
1024 × 14) = 15,729,670; with 15 runs it is over the budget alone. The
official schemas are far below it: `std/time` costs 75,543 (0.45%; its
largest use, `Duration`'s pattern, 54,841), `std/uuid` 3,790,
`@haus-fmt/money` 22, `@haus-fmt/geo` 0 (it has no pattern) and
`@haus-fmt/net` 1,743,425 (10%; its largest use, `Url`'s pattern, with the
IPv6 grammar inside, 517,541). The largest of
`test-suite/rules/candidates`, `ipv6.rules`, costs 2,549,650, about 15% of
the budget, most of it its pattern `ipv6` (1353 nodes, 678 positions, 1190
runs: 1,267,857), counted twice (its definition and its use).

The cost bounds what loading builds for a use: at most `P × (P + 1)` edges,
`P` rows of the positions whose sets meet a position's own, and at most `2R`
boundaries of the classes the alphabet is cut into. It bounds the work too:
loading a use takes at most a constant times its cost in operations on rows
of `P + 1` bits (§9.6).

## 8. Loading a schema with rules

### 8.1 The order of errors

When a schema is loaded, a binding checks its rules, and reports the first
error in this order:

1. The whole file is read first: any syntax error is reported before
   anything else, the first in source order (`schema-syntax`, with the
   codes of core §14 for comments, whitespace and strings, also inside an
   example: an unterminated string there is `unterminated-string`; a number
   of the rule language over 1000 characters is `number-too-long`, §3.2). Nesting beyond
   128 and an integer capture of more than 18 digits are never syntax
   errors, wherever a binding finds them (except as §7.7 allows).
2. Then the definitions, in source order. Within one definition, the steps
   below in order, each over the whole definition before the next: an
   error of an earlier step is reported before one of a later step, wherever
   in the definition they are. Within one step of one definition, errors
   are reported in source order: the step goes through the definition's
   parts (its clauses, the conditions of a clause, the items of a pattern,
   the examples) in the order they are written, and reports the first error
   it finds. A tag clause written before a case clause is checked first, so
   when both have an error of the same step, the tag clause's is reported;
   written after it, the case clause's. An error about the definition as a
   whole, which has no part of its own (a rule on a type with parameters, a
   rule without an `ok` example), comes before those of its parts in the
   same step.
3. Then every function that no definition calls (§6.4), the first in source
   order.

The errors of core §14 (an unknown type, a type defined twice, `closed < >`,
…) are reported as the core says; which is reported first, one of them or a
rule's, is not specified (core §17).

### 8.2 The steps

The steps of each kind of definition are listed in their order. What a step
lists is not an order: within a step, the definition's parts are checked in
source order, and the first error found is reported (§8.1).

For a **character set** (`chars`): its name defined twice (`rule-invalid`);
its items (§5.2); the sum of its items' runs before merging is at most 4096
(1 for a character, range, `digit`, `upper` or `lower`, 2 for `alpha`, 3 for
`alnum`, and the merged run count of a referenced `chars`; checked with
saturating arithmetic before copying or merging, else `rule-too-large`).

For a **function**: its name defined twice; its parameters and body (§6.4);
at most 32 parameters (`rule-too-large`).
Its parameters' kinds are fixed at its first call, where its body is checked
for kinds; a later call with other kinds is an error of the definition that
has that call, in its kinds step. Its intervals are checked at each call.

For a **named pattern**, as if it were used alone:

1. Its name defined twice.
2. Scope and kinds (`rule-invalid`): every name in its body is a character set
   or a named pattern defined before; ranges of characters (§5.1); counts not
   reversed; captures neither in a repetition nor bound twice; named
   patterns with captures or conditions not in a repetition; integer
   captures (digits only, never empty, range ends constant integer
   expressions); its conditions (no `is`, kinds, captures that may be
   absent, functions); the characters of its texts (§4.1).
3. Size (`rule-too-large`): the limits of §7, at the definition (§7.6), the
   length of its texts (§4.1), and its cost added to the file's load cost
   (§7.8).
4. Intervals (`rule-invalid`): its capture ranges and conditions fit 64 bits
   (§6.5); capture ranges are evaluated and not empty.
5. Ambiguity (`rule-invalid`, §5.5).

For a **type with a rule**:

1. Place (`rule-invalid`): a rule not on a variant written directly, a type with parameters, `by` without a
   clause, a rule without an `ok` or without a `bad` example, two clauses
   for one case or two tag clauses, a clause for a case the type doesn't
   have, and a binder that doesn't fit its case (§4.2).
2. Scope and kinds (`rule-invalid`): `is` only on a binder name of a
   `String`; patterns as for a named pattern; every name defined before its
   use; the kinds of §6; captures that may be absent (§6.3); the characters
   of its texts, the `by` and each `otherwise` (§4.1).
3. Size (`rule-too-large`): the limits of §7 for each binder's nesting
   (128), each `is` and tag clause, the number of `is` conditions in a
   clause (256), and each clause's conditions; at most 64 examples of each kind; the
   length of its texts (§4.1); the cost of each `is` and tag clause added to
   the file's load cost (§7.8).
4. Intervals (`rule-invalid`, §6.5): capture ranges are evaluated and not
   empty, and every expression fits 64 bits.
5. Patterns (`rule-invalid`): ambiguity (§5.5); a tag clause's pattern
   accepts only tags (§4.3).
6. Examples (`rule-invalid`): each is a value of the type's shape (§4.4).
   They are not run (§10).

### 8.3 Error codes

| Code | When |
|---|---|
| `schema-syntax` | the grammar (§3); a word or built-in character set name as a name; a capture, parameter or binder named like a character set, pattern or function of the file; a missing `by`; a rule without examples; an example that is not a valid haus value |
| `number-too-long` | a number of more than 1000 characters (§3.2) |
| `rule-invalid` | a rule that breaks the rules of §2, §4, §5 or §6: its place, its names and kinds, a capture, a range or count, the 64-bit check, an ambiguous pattern, a tag pattern that accepts more than tags, an example that doesn't fit the shape, a missing `ok` or `bad`, a name defined twice, a function no definition calls, a control or bidirectional character, U+2028 or U+2029 in a text (§4.1) |
| `rule-too-large` | a limit of §7: positions, nodes, captures, counts, digits of an integer capture, condition nodes, nesting, examples, the length of a text, the load cost of a schema; text nested too deep to read (§7.7) |
| `rule-rejected` | a value a rule rejects (§9.5) |
| `rule-example` | an example that doesn't hold, from a tool that runs them (§10) |

Like the other errors of schema files, their places are informative (core
§8): at what they are about, such as the definition, the clause, the
condition or the pattern. An error of a text (§4.1) is placed at the text,
or at the `by`, clause or condition it belongs to: which is the binding's.

## 9. Checking a value

### 9.1 Order

A schema binding checks a type's rule on every value of the type it decodes
or encodes (§9.5), after the value's shape is decoded, and after its parts
are, with their own rules and codecs (core §13.4, inside out); then the
type's rule; then the type's codec, which can reject more values, never
fewer. A value whose shape or parts fail is not checked by its type's rule:
when a check reports every error (core §14), what fails inside a value is
reported, and the value's rule is not checked.

The rule of a value:

1. If the type has a tag clause, the value has no payload and its tag
   matches the clause's pattern (§4.3), whatever its place in the source.
2. If the type has a clause for the value's case, its binder binds each
   name to its argument, and its conditions are checked in source order.
   An `s is p` is one unit at its place in that order (§9.2).
3. The first that fails rejects the value, with its message (§9.3). If
   none fails, the rule accepts the value.

### 9.2 `s is p`

An `s is p` is checked in three steps, and the first that fails gives the
error:

1. **Length first.** If the `is` has a bound N (below), a text longer than
   N characters is rejected before matching, with the message
   `longer than N characters` (N in decimal: `longer than 10 characters`).
   A binding MAY stop counting the text's characters once it has more than
   N, so a text of 16 Mi characters costs nothing.
2. **The match.** The text's code points are read once, left to right,
   by the position automaton; a text the pattern doesn't accept is rejected.
   The match gives the one reading of the text (§5.5) and its captures'
   texts.
3. **Post-order.** Then, still within the `is`, for each capture and each
   use of a named pattern with conditions that took part in the match,
   innermost first and left to right: a capture's range (an integer capture's
   value in `a..b`), after the checks inside it; a named pattern's
   conditions, in their source order, after the checks of its body.
   Captures and uses that took no part are not checked.

The captures of `p` (not those inside named patterns) are then visible to
the clause's later conditions.

**The bound N.** The bound of a pattern is computed from its parts:

| Pattern | Bound |
|---|---|
| a literal | its code points |
| a range, a character set | 1 |
| `( p )`, `p?`, a capture `{x: p}` | that of `p` |
| `p q` | the sum; none if either has none |
| `p \| q` | the larger; none if either has none |
| `p*`, `p*n..` | 0 if `p`'s longest text is empty, else none |
| `p*n..m`, `p*n` | m × that of `p` (0 for m = 0, even if `p` has none) |
| a named pattern | that of its body, or less (below) |

The longest text of a pattern is computed the same way, without the `len`
bounds below; it is exact (`p*0` accepts only the empty text). A
**`len` bound** is a condition written exactly `len(c) <= n`, with `n` a
number literal, as a whole condition of the clause (not inside `and`, not
`n >= len(c)`, not in parentheses, with or without `otherwise`), where `c`
is a capture that spans the whole text: the pattern of the `is` is exactly
`{c: …}`, or a named pattern's body is exactly `{c: …}` and the condition is
one of its own, not in parentheses (`s is ({c: digit*})` has no bound). Such a bound applies whatever the capture contains, stars
included, also when it is written after the `is`; when several apply, the
smallest. A named pattern's bound is the smaller of its body's and its own
`len` bound; the `is`'s N is the smaller of its pattern's and the clause's
`len` bound. So a bound carries out through sequences, alternatives,
options, bounded counts, captures and references, and not through `p*` or
`p*n..`. `date "T" clock offset "[" zone "]"` of `std/time` gets one, as
`zone_name` has `len(name) <= 255`. An `is` whose pattern has no bound has
no length first.

### 9.3 Messages

The message of a failure is:

| What failed | Message |
|---|---|
| a condition | its `otherwise`, else `a condition does not hold` |
| the match of an `is` | the `is` condition's `otherwise`, else `does not match` |
| a capture's range | the `is` condition's `otherwise`, else `a capture is out of its range` |
| a named pattern's condition | its own `otherwise`, else the `is` condition's, else `a condition does not hold` |
| length first | `longer than N characters`, always |
| a tag clause | its `otherwise`, else `does not match`; a capture range and a named pattern's condition in it as in an `is` |

Messages are fixed text: they hold no part of the value.

### 9.4 Evaluation

Integers are exact; the 64-bit check makes 64-bit arithmetic exact for
them. No operation is partial: there is no division by a variable or by
zero, no indexing, no conversion that can fail. So a condition's value
doesn't depend on evaluation order, and `and` and `or` need no rule for it:
a binding MAY evaluate both sides, or stop at the deciding one. A call is
evaluated as its body with its parameters bound to its arguments' values.
An integer capture's value is the number its digits spell; a text capture's
the text it read; `len` counts code points of a text and bytes of a
`Bytes`.

> **Note.** A binding whose numbers are binary64 (JavaScript) evaluates in
> them where the intervals of §6.5 show every value within ±2⁵³, and
> otherwise in big integers.

### 9.5 Errors

A value a rule rejects is the error `rule-rejected`, at the place of the
type (core §15), with the type's id as the member `type` (core §13.3,
§17) and the failure's message (§9.3) as its message:

```
{ code: "rule-rejected", path: "$.at", type: "@haus-fmt/geo@1#LatLng", message: "the latitude is out of range" }
```

A rule has no name, so the error names only its type. Inside a
`Secret` the error is `invalid-secret`, at the secret, with nothing of the
value and no type (core §15). When encoding, a value its type's rule rejects
is `cannot-encode`, at the place of the type.

A rule is checked wherever a binding decodes or encodes haus: text, a parsed
value, schema-based JSON (core §16.3), where the error's place is the
value's place in the JSON (`$.at`, `$[3].at` in JSON Lines). Self-describing
JSON (core §16.2) is read without a schema, so no rule is checked when it is
read; decoding the value read with a type checks them. Every schema binding
checks every rule of the schemas it loads, a package's included, always,
with no codec needed ([`packages.md`](packages.md) §6). A binding with a check-only mode
checks rules there too, on the value the shape decoded, so that checking and
decoding accept the same values and reject the others with the same error.
A binding's host types, and any schema of a host framework it gives for
them, describe the shape only.

### 9.6 Cost

Checking a value is linear in its length, with a constant fixed when the
schema is loaded. A binding MUST match a pattern in one pass over the text,
without backtracking: in an unambiguous pattern at most one path enters each
position, so a simulation of the position automaton keeps at most one path
per position. No two live paths have an edge to one position (that would be
two paths meeting, §5.5), so at most `P + 1` edges are tried per character.
A binding MUST test whether a character is in a position's set in time
logarithmic in the set's ranges or better (a binary search over its ranges,
or a table of the classes below), never by a scan of them. Per character,
the cost is then `O(P × log R + tagged edges × captures)` (`P` and `R` as
in §7.8); capture offsets are shared between
paths and copied only on an edge that crosses a tag. The conditions take at
most 4096 steps. Comparing two `Decimal` values (§6.6) MUST take time linear
in the length of their literals (comparing sign, leading-digit order of
magnitude and stripped significant digits, never rescaling by 10 raised to the
difference of exponents). A matcher SHOULD stop as soon as no state is live.
A binding MAY cache automaton states (a lazy DFA): the
captures then come from the one reading, followed back from the end, since in
an unambiguous pattern each position on it has one predecessor. A binding
checks every rule, a standard module's included, with its rule engine: no
code of its own for particular types.

*Note (not normative).* At the string limit of core §7 (16 Mi characters),
checking one value can take tens of seconds: the bindings measured take about
2–3 µs per character with a pattern of many live positions and captures.
There is no smaller limit for strings checked by rules; an application that
checks long strings from untrusted sources bounds their length itself.

Loading a use (§7.8) of `N` nodes and `P` positions, whose sets have `R`
runs, MUST take `O(N + P² + P × R)` operations on rows of `P + 1` bits, one
bit for each state of its automaton (the start and the positions). An
operation is an and, or, and-not, copy or emptiness test of rows, or setting
or reading one bit; a row is ⌈(P + 1) / w⌉ machine words of `w` bits. That
is at most a constant times the use's cost, so the load cost of a schema
bounds the work of loading its patterns. The character sets count as merged
into sorted runs, which is done once, where each set is defined. A binding
may use any method that gives the verdict of §5.5 within this bound; the
note below gives one. It relies on every position reading at least one
character: no character set is empty (a `chars` definition has at least one
item, §5.2, and no built-in set is empty), so every position can be entered
by some text. The Lean model proves the note's method gives the verdict of
the plain pair search on every pattern that loads, within these counts
(`spec/lean`, `Proofs/MaskedSearch.lean`, `Proofs/UseWork.lean`). Apart from that, loading SHOULD take time about linear
in the length of the schema text (work for one definition does not scan all
the others).

Two facts make the bound possible. Both follow from §5.4 and §5.5:

- **At most one empty reading per node.** If a node of a pattern has two
  different readings of the empty text, the pattern is ambiguous: some text
  has a reading that passes through the node, and it can pass either way
  (`({x: ""} | "") "a"`). Two empty readings with the same tags are one
  (§5.5): `("" | "") "a"` and `{x: "" | ""} "a"` are not ambiguous. In the same way, a position in the first set of a
  node has one tag sequence from the node's start to it, and a position in
  its last set one from it to the node's end; a second is an ambiguity. So a
  binding keeps at most one of each and stops at the second, found bottom
  up. It never keeps a set of them: with
  `({c1: ""} | "") … ({c31: ""} | "") "a"` (one position) such a set grows
  as 2 to the power of the captures.
- **An edge's tags are fixed by the tree.** No capture and no named pattern
  with conditions stands inside a repetition (§5.4), so an edge made by a
  star crosses no tags. Any other edge from `p` to `q` crosses the tags
  after `p` up to the sequence where `p` and `q` meet, the empty readings of
  the parts between them, and the tags down to `q`: with one empty reading
  and one tag sequence of each kind per node, an edge's tags are known once
  its source and target are.

*Note (not normative).* A method within the bound, in three parts, on the
expansion of §5.5.

1. **The edges.** Bottom up, each node gets whether it accepts the empty
   text, its empty reading, and the rows `first(n)` and `last(n)` with each
   position's one tag sequence (stopping at a second, above). Then top down,
   each node gets the row `after(n)` of the positions that may follow its
   end, with a flag for the end of the text:
   - the whole pattern: no position, and the flag;
   - `a b`: `after(b)` is `after(n)`; `after(a)` is `first(b)`, or with
     `after(n)` and its flag when `b` accepts the empty text;
   - `a*`: `after(a)` is `first(a) ∨ after(n)`;
   - an alternative, an option, a tag: each part has `after(n)`.

   The targets of a position `p` are `after(p)`, and `p` is final when the
   flag reaches it; the start's targets are `first` of the whole pattern,
   and the start is final when the whole pattern accepts the empty text.
   This takes a few row operations per node, `O(N)` in all. Adding
   `last(a) × first(b)` at each sequence and star instead costs `N × P` (a
   pattern of many last positions followed by thousands of `""`) or `P²` per
   level (stars nested 127 deep).
   Brüggemann-Klein's star normal form also builds each edge once.
2. **The meets rows.** For each position `x`, `meets(x)` is the row of the
   positions whose sets meet its own. Cut the alphabet at the boundaries of
   the sets' runs (at most `2R`) into classes; each class has the row of the
   positions whose set holds it, and `meets(x)` is the or of the rows of the
   classes in `x`'s set: at most `P × (2R + 1)` row operations. Merging the
   sorted runs of two sets at a time also stays within `O(P × R)`.
3. **The pair search.** Rows: `T(s)`, the targets of each state `s`;
   `taken[q]` for each state `q`; `seen[x]` for each position `x`. The
   search starts from the pair `(start, start)`; a pair of one state twice
   is one path so far. For each pair `(p, q)`, in any order:
   - if `p ≠ q` and `T(p) ∧ T(q)` is not empty, two paths meet: ambiguous;
   - for each `x` in `T(p) ∧ ¬taken[q]`: set `x` in `taken[q]`, then for
     each `y` in `T(q) ∧ meets(x) ∧ ¬seen[x]`, set `y` in `seen[x]` and `x`
     in `seen[y]`; `(x, y)` is a new pair, and if `x ≠ y` and both are
     final, ambiguous.

   The pairs found from `(p, q)` through `x` are those of
   `T(q) ∧ meets(x)`, whatever `p` is, so each `(x, q)` row is taken once.
   The only stop that depends on `p`, `x = y` with `p ≠ q`, is the test
   `T(p) ∧ T(q)`, made for every pair: it also catches an `x` already taken
   for `q` from the pair `(q, q)`. Every bit found in a row is a new pair.
   That is at most two row operations per pair and one per `(x, q)`: at
   most `2(P + 1)²` in all, `O(P³ / w)` words. Scanning `T(q) ∧ meets(x)`
   again for every pair and every `x` in `T(p)` instead does work up to
   `P⁴`, which the cost doesn't bound.

Stopping where two paths meet is exact because every position reads at least
one character (§5.2) and can reach a final state. The other ambiguities, a
second empty reading or tag sequence of a node (two edges to one target with
different tags, two final tag sequences of one state), are found while the
edges are built.

At 1024 positions the search takes at most 2,101,250 row operations of 17
words of 64 bits, about 3.6 × 10⁷ words: milliseconds in a compiled
language. Without the masks it can take seconds at a few hundred positions,
within the budget. Matching a long text then costs more than loading.

## 10. Examples, run by tools

A rule's examples document it beside its text. An `ok` example holds when it
decodes as the type, with every rule; a `bad` example holds when it fails
with `rule-rejected` at `$`, the example itself, for the type's own rule. An
example that doesn't hold is `rule-example`, at the example.

Examples are run by `haus package check` (before publishing), by `haus check`
and editors, and by the conformance suite, where every binding runs every
official package's examples. A binding's runtime compile reads them and
checks them against the type's shape (§4.4), and doesn't run them: an
interpreter's bug would otherwise stop every program that loads the package,
instead of failing a test.

## 11. Versions of a rule

A package's rule changes which values are valid. A change to the set of
values a rule accepts is a major version (core §13.3), as a change to a
closed type is. Messages, `by`, examples, and rewrites that keep the set are
a patch.

Breaking changes to the **rule language itself** (new keywords, revised
semantics or stricter limits beyond core §10's narrow security carve-out)
belong to per-file schema and rule editions (`#haus 2` at the start of a
`.schema.haus` file, core §10, §14), leaving Edition 1 schemas and haus 1.x
data unchanged.

## Appendix A. Batch format for differential runners

*A testing interface, not a feature of the language.* Every implementation
of the rule language offers a runner with this format, so that generated
rules can be compared across implementations.

**Scope.** Rules on a closed variant type `T` whose case `T String` (the
tag is the type's name) carries a clause; the type may have other cases
without a rule (`closed < T String | Other (Maybe String) >`), which are
read and checked for their shape and not tested. A `TYPE` line on a case
that doesn't take one `String` is outside this scope: a runner answers it
somehow (it doesn't crash), and the answer is not compared. Tag clauses, through
`@TYPE` lines (below). Covered: `String`
arguments, patterns, conditions, functions, named patterns, character sets.
Every other rule (other argument types, nested binders, parts with rules of
their own) through `=TYPE` lines (below), which decode a whole value.

**Invocation.** `RUNNER DIR N`. For each `k` in `0 … N−1`, written with five
digits (`00000`) in file names and in the output:

- `DIR/k.rules`: a UTF-8 rules file, read as a package's `schema.haus`
  (§2.1): optional `chars`, `pattern` and `fn` definitions and `type`
  definitions, each type with `by` and at least one `ok` and one `bad`
  example, checked as §8 says (not run).
- `DIR/k.cases`: one line per test, `TYPE HEX`: a type of the file, a space,
  and the string argument as lowercase hex of its UTF-8 bytes (empty for the
  empty string; a trailing space is allowed). A line is split at each space,
so two spaces in a row leave an empty field between them;
  the first field is `TYPE`, the second `HEX` (empty when missing), and
  further fields are ignored. Lines of only whitespace are skipped, and not
  counted.

**Output**, on standard output, in order, for each `k`:

- one line `k load ok`, or `k load err CODE` with the code of the first
  error (§8.1), and then nothing more for this `k`; a rules file that isn't
  valid UTF-8 is `k load err invalid-utf8`;
- after `load ok`, one line per counted line of `k.cases`, in order, `i`
  counting from 0: `k i ok` when the value is accepted, `k i no HEX` when it
  is rejected, with the message (§9.3) as lowercase hex of its UTF-8 bytes.

A line tests the value `TYPE(s)`: the type's tag clause, if it has one
(which rejects the value, as it has a payload), and the clause of the case
whose tag is `TYPE`, if any. A line whose first field is `@TYPE` instead
tests the value without payload whose tag is `s` (§4.3): the type's tag
clause only, as §9 checks it (the pattern, then its capture ranges and named
patterns' conditions, without length first); a type without a tag clause
accepts it. So types like `type C = < > where tag is …` are covered too. On these two kinds of line the runner checks the rule only, not the
value's shape: a type without a rule, or without a clause for that case,
accepts every line. A `TYPE` (or the type of an `@TYPE` line) that isn't a type of the file gives
`k i no` with the hex of `not a type of these rules`, after the hex and its UTF-8 are checked; bad hex (an odd number of
digits, or a character other than `0`–`9` and `a`–`f`) gives `k i err bad-hex`,
and bytes that aren't UTF-8 `k i err invalid-utf8`.

**Whole values.** A line whose first field is `=TYPE` tests a whole value of
any type of the file, of any shape: `HEX` is haus text, a document of one
value (core §4), as lowercase hex of its UTF-8 bytes
(`=LatLng 4c61744c6e672839312c203029` is `LatLng(91, 0)`). The runner decodes
it with `TYPE` as a schema binding does (core §15), with the default limits
and no codecs: the shape, the parts' rules inside out, then the type's own
rule (§9.1). The output is the first error such a decoder reports when it
stops at its first error, or none:

- `k i ok`: the value decodes, every rule included;
- `k i no HEX`: `TYPE`'s own rule rejects it (at `$`), with its message;
- `k i at PATH HEX`: the rule of a part rejects it, at `PATH` (core §15,
  `$[1]`, `$.from`), with that rule's message: `BBox(LatLng(0, 0), LatLng(91,
  1))` gives `at $[1]` and the message of `LatLng`'s rule. The rule of
  another type that rejects at `$` gives `at $` (`type Alias = Pos` and
  `=Alias` with a value `Pos`'s rule rejects); a part's rule inside a
  `Secret` gives `err invalid-secret` (§9.5);
- `k i err CODE`: any other error, with its code: the text is not one haus
  value (`unterminated-string`, …) or doesn't fit the shape
  (`type-mismatch`, `missing-field`, …). Only the code is compared; core
  §17 leaves these messages open.

An unknown `TYPE`, bad hex and bytes that aren't UTF-8 are answered as on the
other lines. Decoding needs the file's types resolved: a file that loads but
breaks core §14 (`unknown-type`, `duplicate-type`, …) gives `k i err CODE`
with that error's code on every `=` line. These lines are defined for types
whose shapes name no imported type, as the runner resolves no import, and for
values with at most one error: which of two errors a decoder reports first is
open (core §17; fields in text or schema order, missing fields first or
last). The suite has no other. They also run
examples as tests: an `ok` example is an `=` line that must give `ok`, a
`bad` example one that must give `no` (§10).

The generator gives every condition and every `is` its own `otherwise`
message, so that messages identify the failing condition, apart from the
fixed message of length first. A runner exits with status 0 unless it can't
read its input; then it prints what it read so far and exits 1. A crash is
reported by the harness, not by the format.

**What a runner leaves out.** A runner applies this chapter, not the rest of
core §14: it reads `import` lines for their syntax only and resolves nothing,
and reports no error of core §14 when loading (`closed < >` without a rule
loads, and so does a file whose types don't resolve, such as `type R = R`:
its `=` lines give that error's code). A file with another error of core §14
(a wrong number of type arguments, a field or tag written twice, a misplaced
`Stream`) is outside this format: a runner answers it somehow, and the
answer is not compared. It still resolves the file's types as the core does (spreads, aliases,
record cases) where a step needs them, such as examples against the shape and
`=` lines. A type with a rule whose shape reaches a type the file doesn't
define (a typo, an imported type, or a parameter the type doesn't have, such
as `closed < T tring >`), directly or through the types it names
(`type X = Strig` and a case `U X`), is `rule-invalid`, in its first step
(place); a type without a rule may, and the file loads (its `=` lines give
the core error's code, as above: `err unknown-type`, `err unknown-parameter`). A type defined twice is `rule-invalid` there, in the first step of
the second definition (in a schema binding, `duplicate-type`), and
`closed < >` with a rule is `rule-invalid` (the clause names no case; in a
schema binding also `closed-empty-variant`). A runner reports the errors of
comments, whitespace and strings, also inside examples, as `schema-syntax`.
