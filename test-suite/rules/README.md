# Rules conformance suite

Tests for the rule language of [`spec/rules.md`](../../spec/rules.md), run by
every implementation of it through its batch runner (Appendix A). The suite
has two halves:

- the schemas of `std/time`, `std/uuid`, `@haus-fmt/money` and `@haus-fmt/geo`
  with their rules written inline, and cases for them, every `ok` and `bad`
  example among them;
- hand-written cases for the language itself: every limit of §7 on both sides
  of its edge, the order of load errors, the messages, whole values of any
  type (`values.batch`), and one case for each disagreement the spike's
  cross-fuzz and clean rooms found.

Every expected output is written from the spec: see "Where the expected
output comes from" below.

## Running it

```sh
node test-suite/rules/check.ts -- rust-spike/haus-rules/target/release/rule_runner
node test-suite/rules/check.ts -- spec/lean/.lake/build/bin/haus-rulelang
node test-suite/rules/check.ts -- node fuzz/src/rule-runner-ts.ts   # after building typescript/packages/haus
node test-suite/rules/check.ts messages syntax -- RUNNER-COMMAND…   # some files only
node test-suite/rules/check.ts --keep -- RUNNER-COMMAND…            # keep the batch directories
```

Everything after `--` is the runner's command; the script appends `DIR N`.
For each file of `cases/`, `check.ts` writes a batch directory (`00000.rules`,
`00000.cases`, …), runs the runner once on it, and compares its standard
output with the file's expected output, line by line, batch by batch. It
prints each line that differs, with messages decoded, and exits with status 1
if any line differs or the runner exits with a status other than 0 (2 for a
broken suite file or command line). It is plain Node (type stripping), with
no dependencies.

## Layout

| Path | What |
|---|---|
| `schemas/NAME.schema.haus` | the standard modules and official packages with their rules (below) |
| `cases/NAME.batch` | test files: rules, cases and the expected output of a runner |
| `check.ts` | the runner harness |

### The `.batch` format

A `.batch` file is one batch of Appendix A: a list of sections, each a rules
file with its cases and its expected output. UTF-8 text, LF line endings
(CRLF is read too). Lines before the first marker are a comment. A line that
starts with `=== ` is a marker:

| Marker | Starts |
|---|---|
| `=== rules TITLE` | a section; the lines up to the next marker are its rules file |
| `=== rules-file PATH` | a section whose rules file is `PATH`, relative to `test-suite/rules/` |
| `=== rules-hex TITLE` | a section whose rules file is the bytes these lines spell in hex (blanks ignored), for files that are not UTF-8 |
| `=== cases` | the section's cases file (optional: none means an empty file) |
| `=== expected` | the section's expected output |

Section `k` (from 0, in file order) becomes `k.rules` and `k.cases`. A rules
or cases body is its lines, each ended by a line break, with trailing blank
lines left out; so a rules file always ends with one line break, and a rules
file without one is written with `rules-hex`. No body line may start with
`=== `.

The cases are the lines of Appendix A as they are, `TYPE HEX`, `@TYPE HEX` or
`=TYPE HEX` (haus text, a whole value). Runners ignore the fields after `HEX`,
and the files use them for notes: the text itself when it is short and plain
(`"2026-11-09"`, `LatLng(91, 0)`), and where a case comes from
(`(time.cases.haus:8)`, `(bad example, geo.schema.haus:32)`).

The expected output is the exact output of a runner for that section,
`k` included: `k load ok` and a line per counted case line (`k i ok`,
`k i no HEX`, `k i at PATH HEX` for an `=` line whose part's rule rejects it,
`k i err CODE`), or `k load err CODE` alone. Messages are part of it, as
lowercase hex. Blank lines are ignored. Joined in order, the expected sections
of a file are the runner's whole output for its batch directory.

Most sections define one type `T` with one clause and give every condition
its own `otherwise` message (`"m"`, `"m2"`), so a message names the condition
that failed; `messages.batch` leaves them out where the fixed texts are
tested. Very long rules (chains of 2046 terms, 2000 levels of parentheses) say
in a comment how they are built.

### Files and counts

| File | Sections | Load ok / err | Case lines | What |
|---|---|---|---|---|
| `std-time.batch` | 2 | 2 / 0 | 361 | `schemas/std-time.schema.haus`: 310 `String` lines; its 51 examples as `=` lines |
| `std-uuid.batch` | 2 | 2 / 0 | 34 | `schemas/std-uuid.schema.haus`: 26 `String` lines; its 8 examples as `=` lines |
| `money.batch` | 2 | 2 / 0 | 33 | `schemas/money.schema.haus`: 22 `@`/`String` lines; its 11 examples as `=` lines |
| `geo.batch` | 1 | 1 / 0 | 42 | `schemas/geo.schema.haus`, `=` lines: its 19 examples, the vector failing at `$[1]`, NaN, `-0`, infinities, errors |
| `limits-positions.batch` | 22 | 10 / 12 | 20 | 1024 and 256 positions (§7.3) |
| `limits-pattern-nodes.batch` | 20 | 10 / 10 | 14 | 65,536 nodes of a pattern (§7.2) |
| `limits-condition-nodes.batch` | 27 | 14 / 13 | 29 | 4096 nodes of a clause's conditions (§7.4) |
| `limits-nesting.batch` | 35 | 17 / 18 | 24 | 128 levels (§7.5, §7.6) |
| `limits-deep-text.batch` | 11 | 0 / 11 | 0 | text 2000 levels deep, chains of 20,000 terms (§7.7) |
| `limits-captures.batch` | 11 | 5 / 6 | 6 | 32 captures, markers included (§7.3) |
| `limits-integer-captures.batch` | 10 | 3 / 7 | 12 | 18 digits of an integer capture (§5.4) |
| `limits-counts.batch` | 11 | 4 / 7 | 7 | counts up to 255 (§5.1) |
| `limits-examples.batch` | 7 | 4 / 3 | 4 | 64 examples of each kind (§4.4) |
| `syntax.batch` | 62 | 19 / 43 | 33 | words, names, blanks, numbers, the end of a pattern, examples, shapes (§3) |
| `meaning.batch` | 108 | 34 / 74 | 70 | operators and kinds, 64-bit intervals, captures, functions, ambiguity, binders, places (§4-§6) |
| `tag-clauses.batch` | 15 | 9 / 6 | 33 | tag clauses and `@TYPE` lines (§4.3) |
| `error-order.batch` | 29 | 0 / 29 | 0 | the order of load errors (§8) |
| `messages.batch` | 29 | 29 / 0 | 55 | fixed messages, `otherwise`, length first, the order of checks (§9.2, §9.3) |
| `batch-format.batch` | 5 | 3 / 2 | 18 | case lines, hex, unknown types, UTF-8, imports (Appendix A) |
| `values.batch` | 16 | 16 / 0 | 180 | whole values (`=` lines, Appendix A "Whole values"): nested binders, NaN, `-0`, infinities, `Decimal`, compared-only literal bounds, `len` on `Bytes`, integer types at their bounds, parts' rules at their places, `Secret`, tag clauses, shape and syntax errors |
| `clean-rooms.batch` | 22 | 12 / 10 | 18 | decisions from the clean rooms: the `len` bound and parentheses, digits only as written, named patterns with conditions through others, float set literals, `"""` in patterns, chained `*`, `len` of a literal and condition nodes in capture range ends, undefined types in a runner, kind errors in function bodies, arguments passed on to unused parameters, `closed < >` without a rule in a runner |
| **Total** | **447** | **196 / 251** | **993** (293 `=`) | |

## Where the expected output comes from

The hand-written files were written from `spec/rules.md` first, and only then
run: where a runner disagreed, the case was checked against the text again,
and either the case was wrong (a few slips: `len` adds a level under `not`,
an example that didn't fit its shape; fixed) or the runner is
(below, "Known failures"). Each limit is tested at the edge the text names and
one over, mostly with the text's own examples (`(""*255)*255 ""*253`,
`f128(len(s))`, `len(s) + -1 + …` with 2046 terms), and through each way of
reaching it that counts differently (a reference, `p*n..`, `p*n..m`, an option,
a capture, an unused argument, a negative literal, `has`, `??`).

The official schemas' verdicts are those of A3 (below). Their messages are
the runners' (Lean and Rust agree on every line, and agree with the A3
verdicts), checked against the schemas: the length-first messages against
bounds worked out by hand (`Date` 10, `Time` 18, `Instant` 35,
`ZonedDateTime` 292, `Duration` 132, `YearMonth` 7, `TimeZone` 255, `Uuid` 36),
the others by the condition their text names.

The `=` lines were written from the spec too, and their expected output is
where the TypeScript runner (the binding's own decoder, `wholeValues` in
`typescript/packages/haus/src/rules/batch.ts`) and the Lean runner
(`Haus.RuleLang.Whole`, the reference decoder with the rules inside out)
agree, every line checked against the text. Every `ok` example gives `ok` and
every `bad` example `no` (§10). They disagreed on four values only, each with
two errors in different fields of a record (`{ c: 1, a: Pos(0), b: "x" }` for
`closed { a: Pos, b: String }`): TypeScript decodes a record's fields in the
type's order and reports missing and unknown fields after them, Lean in the
text's order with missing fields first. Core §17 leaves open which of several
errors comes first, so those values are not in the suite, nor is any value with
errors in two parts (`BBox(LatLng(-91, 0), LatLng(91, 1))`). What one clause
checks first is fixed (§9.1) and tested.

The order of errors within one step of one definition (§8.1) is not tested:
every step but size reports `rule-invalid`, so the batch format can't see it.
Nor are files deeper than 2000 levels whose first error comes earlier (§7.7
leaves them open).

## Known failures

The three runners were built and run on every file (`cargo build --release
--manifest-path rust-spike/haus-rules/Cargo.toml`, `cd spec/lean && lake build
haus-rulelang`, `cd typescript/packages/haus && npx tsc -p
tsconfig.build.json`).

**Lean (`haus-rulelang`)** and **TypeScript (`fuzz/src/rule-runner-ts.ts`)**:
none. All 445 sections give exactly the expected output, except `clean-rooms.batch` [13]–[21] (2026-12-03 decisions, being implemented: see below).

**Rust spike (`rule_runner`)**: 34 of 425 sections fail: 19 because it has no
`=` lines yet (B2 adds them; it reads `=T` as a type name), and the 15 known
before (`geo` [0] has `=` lines now, and failed before them).

| File [section] | Case | Rust gives | The spec says |
|---|---|---|---|
| `std-time` [1], `std-uuid` [1], `money` [1] | the examples as `=` lines | `no` with "not a type of these rules" on every line | `ok` and `no` from the whole value. No `=` lines yet |
| `values` [0]–[13] | whole values with arguments other than `String` | `load err rule-invalid` | load, then the values' verdicts. Known gap: only `String` arguments; and no `=` lines yet |
| `values` [14], [15] | whole values of `String` types | `no` with "not a type of these rules" on the `=` lines | the values' verdicts. No `=` lines yet |
| `geo` [0] | `schemas/geo.schema.haus` | `load err rule-invalid` | loads: `Float64` binder names (§4.2). Known gap: only `String` arguments |
| `meaning` [93] | a nested binder | `load err rule-invalid` | loads (§4.2). Same gap |
| `error-order` [19] | a named pattern: step 4 (an empty range) before a step-3 error | `rule-invalid` | `rule-too-large`: an empty range is step 4, after size (§8.2). Known gap: capture ranges evaluated in step 2 |
| `limits-nesting` [31] | a named pattern's condition at 128 levels, used (`s is e`) | `load err rule-too-large` | loads: a named pattern's conditions are limited on their own, at the definition, and not counted inside the pattern that uses it (§7.5 end, §7.6) |
| `limits-nesting` [32] | the same with `e` in 127 parentheses | `load err rule-too-large` | loads (same) |
| `limits-counts` [7] | `"a"*99999999999999999999` | `schema-syntax` | `rule-too-large`: a count is a `nat` of any length (§3.3), above 255 too large (§5.1) |
| `meaning` [13] | `len(s) < 9223372036854775808` | `schema-syntax` | `rule-invalid`: a literal must fit 64 bits (§6.5), and `nat` has any length |
| `meaning` [14] | `len(s) > -9223372036854775808` | `schema-syntax` | `rule-invalid` (§6.5: it can't be written) |
| `meaning` [16] | `len(s) in {99999999999999999999, 1}` | `schema-syntax` | loads: the literals of a set are not checked (§6.5) |
| `syntax` [6] | `len(s) < 1_000` | `schema-syntax` | loads: single `_` between digits (§3.2) |
| `syntax` [15] | `len(s) in {- 5, 1}` | loads | `schema-syntax`: a negative literal in a set is one token (§3.2) |
| `syntax` [16] | `(n ?? - 1) == 1` | loads | `schema-syntax`: likewise after `??` (§3.2) |
| `syntax` [46] | `ok  T /* c */ ("a")` | loads | `schema-syntax`: only spaces and tabs between a tag and its payload (core grammar `variant`); the design record's known gap |
| `batch-format` [0] | the line `T 4A` | `00000 5 no 6d` (reads uppercase hex) | `00000 5 err bad-hex`: only `0`-`9` and `a`-`f` (Appendix A) |
| `batch-format` [4] | a rules file that is not UTF-8 | nothing, and exit status 1 | `00004 load err invalid-utf8` (Appendix A). It is the last section of its file, so the others still run |

The known gap "stack depth on very long operator chains" doesn't show: the
spike reads and evaluates every chain here (20,000 terms, 4096 nodes).

## Regressions

One case at least for each disagreement class and decision of the design
record's "Spike results" (`plans/haus-rule-language-design-draft.md`), and for
the findings fixed since. Titles are section titles of the files.

| Where it came from | Case (file: section titles) |
|---|---|
| Cross-fuzz 1: a syntax error in an example value | syntax: "an example that is no haus value: T(007)", "an example with an unterminated string" |
| Cross-fuzz 1, 2: a syntax error in the type's shape | syntax: "a broken shape: < T St\|ring >" |
| Cross-fuzz 1: an unused named pattern with 33 captures | limits-captures: "an unused named pattern with 33 captures" |
| Cross-fuzz 1: rule-invalid, then nesting over 128 | error-order: "rule-invalid, then nesting over 128" |
| Cross-fuzz 1: a word as a capture name | syntax: "a built-in character set as a capture name" |
| Cross-fuzz 1: nesting over 128, then a word as a name | error-order: "nesting over 128, then a word as a name: schema-syntax" |
| Cross-fuzz 1: length first with stars and `p*0` in a capture, the smallest N | messages: "length first: whatever the capture holds", "the longest text is exact: p*0", "length first: the smallest bound", "length first: the pattern's bound is smaller" |
| Cross-fuzz 2: a comma between examples; a leading bar; empty binder parentheses; `len()` | syntax: sections so named |
| Cross-fuzz 2: an unknown character set in an integer capture (the Rust panic) | meaning: "an unknown character set inside an integer capture" |
| Cross-fuzz 2 smoke: a second case without a rule | syntax: "a second case without a rule: the clause still applies" |
| Cross-fuzz 3: `18 in {}`; a trailing comma in a payload; a bare `len` | syntax: "an empty set", "a trailing comma in an example's payload", "a bare len" |
| Known gaps: a comment between a tag and its payload; spreads | syntax: "a comment between a tag and its payload in an example"; meaning: "a clause for a case copied by a spread", "a spread beside a case with a clause" |
| Lean phase 1: a keyword with no blank before it | syntax: "a word right after a number: 0..5otherwise", "… 2in", "a word right after a count" |
| Lean phase 1: a named pattern 128 levels deep | limits-nesting: "s is p128 has 128 levels; p129 defined, unused", "s is p129 …", "p130, unused …" |
| Decision: `p*n..m` as nested options | meaning: "p*n..m is nested options"; limits-pattern-nodes and limits-positions: "p*n..m counts …" |
| Decision: the fixed texts | messages: "does not match", "a capture is out of its range", "a condition does not hold" |
| Decision: kinds (step 2) before size (step 3) | error-order: "a type: step 2 (a kind) after a step-3 error" and the other step cases |
| Decision: `*` by a literal; `(3)` is no literal | meaning: "* by a number literal", "(3) is not a literal", "div (3)", … |
| Decision: the intervals of `mod k` and `len` | meaning: "len is 0..16 Mi whatever its argument", "mod k is 0..k-1 …" |
| Decision: `has` and `??` on a capture always present | meaning: "has and ?? on a capture that is always present" |
| Decision: a character set item longer than one character | meaning: "a character set item of two characters" |
| Decision: names of definitions as capture, parameter or binder names | syntax: "a pattern name as a capture name", "a function name defined later …", "a pattern name as a binder name", "a character set name as a parameter name"; error-order: "a name rule (schema-syntax) beats an earlier rule-invalid" |
| Decision: a name or type defined twice | meaning: "a pattern defined twice", "a function and a pattern of one name", "a type defined twice" |
| Decision: `closed < >` with a rule | meaning: "closed < > with a case clause", "closed < > with a tag clause" |
| Decision: unused functions, reported last | meaning: "an unused function"; error-order: "an unused function comes last", … |
| Decision: the length-first form | messages: "length first: len(c) <= n …", "no length first: in parentheses", "… n >= len(c)", "… inside and", "… <", "… the capture is not the whole text" |
| Decision: a named pattern's marker is a tag, for ambiguity too | meaning: "ambiguous: (e \| "") …", "unambiguous: (e \| "")" |
| Decision: a batch line for a type with no rule | batch-format: the first section (`U`, `V`); tag-clauses: "a type without a tag clause accepts every @ line" |
| Decision: an unused parameter's argument is checked where written | meaning: "an argument of an unused parameter is checked where it is written" |
| Phase 2: an unused argument escaped the counts | limits-condition-nodes: "an unused argument counts once"; limits-nesting: "an unused argument counts at the call", "passed on to an unused parameter" |
| Phase 2: call nesting counted three ways | limits-nesting: "f128(1) …", "f128(len(s)) …", "f127((len(s))) …", "f1 with 126/127 parentheses …" |
| Counting fixes: `-5`, `has`, `??` one node; chains flat, read without recursion | limits-condition-nodes: "4096 nodes: len(s) and 2046 terms -1", "a set of 4093 negative literals", "has(c) is one node", "c ?? d is one node", "a flat or/and chain …"; limits-nesting: "-5 in 128 parentheses", "-(5) …"; limits-deep-text: "an operator chain of 20,000 terms" |
| `import` ends a pattern | syntax: "import ends a named pattern", "import ends a named pattern's conditions and a type's examples", "import ends a pattern; a clause then needs its examples" |
| `import` and `_` are no names | syntax: "import as a pattern name", "… capture name", "… parameter name", "_ as a pattern name" |
| Tag clauses with captures and conditions, checked as an `is` without length first; judged on the pattern alone | tag-clauses: every section |
| `@TYPE` lines | tag-clauses; batch-format |
| A lowercase type name | syntax: "a lowercase type name" |
| An uppercase word after a pattern (cross-fuzz 2300) | syntax: "an uppercase word ends a pattern" |
| A type named before it is defined | syntax: "a type named before it is defined"; money.batch |
| `class` became `chars` | syntax: "class is an ordinary name", "chars is a word" |
| Spreads count for nested binders (§4.2): fixed in the TypeScript batch loader and the Lean model with the `=` lines | values: "a nested binder into a case copied by a spread" |
| `=TYPE` lines (Appendix A, "Whole values") | values; geo; the second sections of std-time, std-uuid, money |

Attributes inside a rule type's shape (the TypeScript spike's known gap) have
no case: a batch runner leaves core §14 out, and which attributes it accepts
is not the chapter's to say.

## Values other than strings

The `String` lines can't write `LatLng(91, 0)`, a nested binder, `NaN`, `-0`
and the infinities, `Decimal` comparison (`19.90` and `19.9`), the literal
bounds of compared-only numbers or `len` on `Bytes`. These are tested by
`=TYPE HEX` lines, which decode a whole value: `spec/rules.md` Appendix A,
"Whole values". The TypeScript runner (B1, with the binding's own decoder)
and the Lean runner implement them; the Rust runner (B2) and the A5 clean
rooms don't yet. They are `values.batch`, geo's cases, and every `ok` and
`bad` example of `schemas/` (89: the second sections of `std-time`,
`std-uuid` and `money`, and `geo`). Hex keeps one rule for splitting lines;
the rest of the line as value text (`=LatLng LatLng(91, 0)`) reads better but
makes generators escape line breaks and leaves trailing blanks ambiguous.

How the runners read "Whole values" where the text leaves room:

- The file's types are compiled as a schema file is, the core checks of §14
  included (the runner leaves them out for loading only); a file whose types
  can't be compiled gives that error's code on every `=` line. A generic type
  has no schema of its own: `err unknown-type`. The suite has neither.
- `no` is for `TYPE`'s own rule only. A rule rejecting at `$` that belongs to
  another type, as in `type Alias = Pos`, is `at $`.
- Inside a `Secret`, a part's rule gives `err invalid-secret` (§9.5).

## The official schemas

No binding reads `schemas/` yet. At the end of phase B of the rule-language
integration, when the bindings parse rule syntax, they replace the live files:

| Here | Replaces |
|---|---|
| `schemas/std-time.schema.haus` | `spec/std/time.schema.haus`, and the rule tables of `spec/std/time.md` |
| `schemas/std-uuid.schema.haus` | `extensions/uuid/schema.haus` and `rules/rfc9562.md` (`Uuid` becomes `std/uuid`, spec §13.2) |
| `schemas/money.schema.haus` | `extensions/money/schema.haus` and `rules/iso.md` |
| `schemas/geo.schema.haus` | `extensions/geo/schema.haus` and `rules/wgs84.md` |

Their cases (`cases/std-time.batch`, `std-uuid`, `money`) replace the old
vectors (`extensions/*/rules/*.vectors.haus`) and cover the rule rows of
`test-suite/schema/time.cases.haus`.

### Where the cases come from

- `std-time`: every `Ok` case and every `Err` case with `invalid-time` in
  `test-suite/schema/time.cases.haus` and `builtins.cases.haus`, written with
  the type's own name (`Day` is `Date`). Cases that fail the shape
  (`type-mismatch`) are left out. Then every case of the TypeScript tests
  (`typescript/packages/haus/test/std-time.test.ts`), the rules' own `ok` and
  `bad` examples, and boundary cases judged by the Lean model of `time.md`
  (`haus-ref --time-batch`). Every verdict agrees with `haus-ref`.
- `std-uuid`: every vector of `extensions/uuid/rules/rfc9562.vectors.haus`,
  with its escapes decoded (`\u{2d}` is `-`), the examples, and a few extra
  cases.
- `money`: every vector of `extensions/money/rules/iso.vectors.haus`. A vector
  `Money(19.99, Eur)` becomes `@Currency` with the tag `Eur`: `Money` has no
  rule of its own, and a value's parts are checked first. The batch format
  can't write `CHF(1)`. A value with a payload is tested by the line
  `Currency 31`, the value `Currency("1")`.
- `geo`: `=` lines, as `LatLng` and `BBox` take `Float64`s. The vectors of
  `rules/wgs84.vectors.haus` are the rules' `ok` and `bad` examples, all of
  them `=` lines here. One vector is not an example:
  `BBox(LatLng(0, 0), LatLng(91, 1))` fails at `$[1]`, by `LatLng`'s rule, and
  a `bad` example must fail at `$` (§10); it is a case of its own
  (`at $[1]`). Then extra cases: NaN, `-0`, the infinities, literals that
  round to a bound (`90.000000000000001`), and shape and syntax errors.
- Every file: the schema's `ok` and `bad` examples, as `=` lines, in a
  section of their own (geo's in its one section), so a runner without `=`
  lines still runs the `String` lines.

### `Currency` and the old `iso` profile

`iso` was a rule option on `Currency`, on by default. Here it is the rule of
`Currency` itself: `where tag is upper*3`, the form of an ISO 4217 code. It
doesn't check that the code is assigned, so `BTC` is accepted. This keeps the
set of values the package accepts today, so it is not a major version. `Money`
keeps one definition, and its currency is checked as a `Currency`. An
application that takes other codes (`Bitcoin`) defines a type of its own, as
`iso.md` already says.

The alternative was an unrestricted `type Currency = < >` beside
`type IsoCurrency = < >` with the rule. `Money` would then need a second
definition (`IsoMoney`), or a parameter (`type Money c = closed < Money
Decimal c >`). The type that most applications want would carry the longer
name. An unrestricted `Currency` also accepts `Eur` beside `EUR`, two
spellings of one code.

The rule doesn't need the ISO list. If a package ever checks the list, it fits
the limits of §7 as a flat pattern of alternatives: the 179 codes of the
current list (`"AED" | "AFN" | … | "ZWG"`) take 537 positions (the limit is
1024, since a tag clause has no capture) and 717 nodes. Both runners load it.
