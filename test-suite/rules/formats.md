# Test formats of the rule language

How the test programs of the bindings talk to the suite and the fuzzers. This
is a testing interface, no part of the language or of the specification: it
may change at any time. `§` refers to [`spec/rules.md`](../../spec/rules.md),
"core §" to [`spec/README.md`](../../spec/README.md). The two sections were
appendices A and B of `rules.md`, and keep their names.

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
the core error's code, as above: `err unknown-type`, `err unknown-parameter`).
A type whose definition has another of these errors (`type R = R`) is left out
too, and a type with a rule that names it sees it as `Any`. A type defined twice is `rule-invalid` there, in the first step of
the second definition (in a schema binding, `duplicate-type`), and
`closed < >` with a rule is `rule-invalid` (the clause names no case; in a
schema binding also `closed-empty-variant`). A runner reports the errors of
comments, whitespace and strings, also inside examples, and an example beyond
the depth or the exponent limit, as `schema-syntax`.

## Appendix B. Compile report

*A testing interface, not a feature of the language.* It lets tests compare
what a schema costs in two implementations (core §14, "The compile report").
A schema that doesn't load gives one line, `error CODE`. One that loads gives
these lines, sorted by their bytes, the fields separated by one space:

- `cost TOTAL ENTRIES PAIRS`: the load cost, the entries, and the sum of
  `P × (P + R)` over the uses of patterns (`TOTAL` is 32 × `ENTRIES` +
  `PAIRS`).
- `type ID ENTRIES OPERATIONS`, for each type definition of the schema's
  files, unused ones too: its type nodes and members, without its instances
  and its rule, and the operations of its rule (§7.4): the most that one of its
  clauses has, 0 without a rule.
- `argument ID CASE PATH STEPS`, for each argument on which a case clause of
  the type itself takes a step (§7.5): `CASE` is the
  clause's tag, `PATH` the place of the argument from the value, and `STEPS`
  the sum over every clause that reads it, those of the types inside included.
  A type with a tag clause has one more line, with `-` for `CASE` and `PATH`
  and the steps for a character of the tag.
- `use ID K N P R WIDTH`, for each use of a pattern (§7.3): `K` is the place
  of the `is` or the tag clause among those of the type, from 0. `N`, `P` and
  `R` are what the use counts, `WIDTH` is that of its automaton (§7.5). For a named
  pattern `ID` is `FILE#name`, with the file's part of its types' ids, and
  `K` is 0.

`ID` is a type's id (core §13.3). `PATH` is a path of core §15 from the value
of the type (`$[0]`; `$[1][0]` for the first argument inside the nested binder
at place 1), its keys whole and a space in one written `\u{20}`, so that a
line always splits at its spaces. The standard modules have no lines: they
don't count (core §14). For `std/uuid`'s text given as a schema without a file
name, the report is:

```
argument ./schema#Uuid Uuid $[0] 2
cost 5408 52 3744
type ./schema#Uuid 3 1
use ./schema#Uuid 0 46 36 68 1
```
