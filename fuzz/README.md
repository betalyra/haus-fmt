# Differential testing

Generated inputs go through every haus parser: the Lean reference parser
(`spec/lean`), Rust, Roc, TypeScript, Python, Go, Swift, the JVM and Zig (and, with `--schema`,
through every schema decoder: see [Schema decoding](#schema-decoding); with
`--all-errors`, through every data checker: see [Every error](#every-error); with
`--json`, through every JSON converter: see [JSON](#json); with `--format`,
through the formatters and value writers: see [Formatters](#formatters); with
`--schema-check`, through every schema-file checker: see
[Schema files](#schema-files); with `--build`, `--imports` and `--strings`,
through the APIs that take no bytes: see [Values built in code](#values-built-in-code),
[Relative imports](#relative-imports) and [String APIs](#string-apis); and
[`src/timing.ts`](src/timing.ts) times them on hostile inputs: see
[Timing](#timing)), and hostile schemas and rules: see
[The scaling matrix](#the-scaling-matrix)). They must agree on every input:
accepted with the same values, or rejected. A disagreement is a bug in at
least one of them, or a gap in the spec.

```sh
sh fuzz/build.sh                       # build the parsers under test
sh fuzz/build.sh lean rust             # or only some (parts: lean rust typescript python go zig swift jvm roc ocaml, and blood, only when named)
node fuzz/src/main.ts --count 100000   # about a minute
node fuzz/src/main.ts --seed 7         # repeat a run
```

The modes with their own sections below run their own runners and say which
binding sits out (Zig, Swift, Roc and Blood: [Where they sit out](#where-zig-swift-roc-and-blood-sit-out)).

Needs Node 23.6 or later (it runs the TypeScript directly), Lean (elan),
Rust, Roc, Python (uv), Go, Swift, Zig 0.17.1 and a JDK 17 or later (`JAVA_HOME`). The Go runner, [`go/`](go), is one program
for every fuzzer (`go-runner MODE …`), a module of its own that builds
against the checkout; it finds the schema files and extensions through the
path it was built from, as the Rust runners do. The JVM runner, [`jvm/`](jvm),
is a project of the Gradle build in [`../jvm`](../jvm), installed into
`.build/jvm-runner` (`jvm-runner MODE …`, the same protocol as Go's). CI ([`ci.yml`](../.github/workflows/ci.yml)) runs every
fuzzer on every pull request with a new seed, and much longer every night;
a failure prints the seed and keeps the shrunk inputs as an artifact.

## How it works

| Step | |
|---|---|
| Generate | [`src/generate.ts`](src/generate.ts): random haus text with varied formatting (spacing, comments, CRLF, byte order mark, number spellings, quoted keys, block strings, both payload forms, trailing commas), values at and just past the limits, the conformance suite as seeds. Half of the inputs are then mutated: bytes deleted, edge characters inserted (quotes, `*/`, control and bidi characters, invalid UTF-8), slices duplicated, cut short. |
| Run | [`src/runners.ts`](src/runners.ts): each parser reads a batch of files and prints one line per file, `ok <values>` in the test-suite JSON encoding with its keys written without `_`, or `err <line> <column> <code> <reason>` ("The line formats", below). The stream readers of Rust, Roc, TypeScript, Python, Go, Swift, the JVM and Zig run too, on the same inputs cut into chunks (sizes 1, 2, 3, 5, 8, 13, 64 in turn), and must give what parsing the whole input gives. A runner that crashes is rerun case by case, and the crash counts as a disagreement. |
| Compare | [`src/main.ts`](src/main.ts): accept/reject and the values must agree, and so must the error codes (spec §17) of runners that report them, wherever two report an error at the same position. |
| Shrink | A disagreeing input is cut down to the smallest input that still disagrees, and saved to `.out/failures/` with every parser's result. |

Error positions are reported separately: the spec fixes their units (§8)
but not which error a parser reports first, so they may differ. Error codes
are compared where positions agree: an error at the same place is the same
mistake. A runner that reports codes prints `err <line> <column> <code>
<reason>` and is marked `{ codes: true }` in `runners.ts`; the others print
`err <line> <column> <reason>`, and their codes aren't compared. Today all of
them report codes.

## The runners

| Parser | Runner |
|---|---|
| Lean | `haus-ref --batch DIR N` ([`spec/lean/Main.lean`](../spec/lean/Main.lean)) |
| Rust | [`rust/haus/examples/fuzz_runner.rs`](../rust/haus/examples/fuzz_runner.rs) |
| Roc | [`roc/fuzz/runner.roc`](../roc/fuzz/runner.roc) |
| TypeScript | in this process ([`src/runners.ts`](src/runners.ts)) |
| Python | [`python/fuzz/runner.py`](../python/fuzz/runner.py) |
| Go | [`go/`](go) (`go-runner`) |
| Swift | [`swift-runner/`](swift-runner): a package of its own on [`../swift`](../swift) (a directory named `swift` would clash with it: SwiftPM names packages by their directory) |
| JVM | [`jvm/`](jvm) (`jvm-runner`) |
| Zig | [`zig/test/fuzz_runner.zig`](../zig/test/fuzz_runner.zig) (`zig-runner`, built by `zig build fuzz-runner`) |
| OCaml | [`ocaml/fuzz/runner.ml`](../ocaml/fuzz/runner.ml) (`ocaml/_build/default/fuzz/runner.exe`, built by dune): a clean-room test implementation of the spec, with `--stream`, `--canonical`, and `--format STYLE` / `--write STYLE` (`--indent N --width N`) in the formatter protocol below, not yet in the formatter fuzzer's runner list; also `--schema` and `--schema-check` (below) |
| Blood | [`blood/fuzz/`](../blood/fuzz) (`fuzz/.build/blood-runner`, built by `sh fuzz/build.sh blood`): every mode of the runners but `--time`, `--imports` and `--strings` |
| Stream readers | the same runners with `--stream` (TypeScript: in this process) |

A new binding needs a program that reads `DIR/00000.haus` … `DIR/{N-1}.haus`
and prints those lines (with `--stream`: through its stream reader, chunk k
of case i being `[1, 2, 3, 5, 8, 13, 64][(i + k) % 7]` bytes), plus an entry
in `runners.ts`; for the timing suite's flat-memory check, also
`--stream-stdin` (below) and `stdin: true` in its entry of `BINDINGS` in
`src/timing.ts`.

**The line formats.** A runner is called `program [MODE …] DIR N` and prints
exactly one line per case, in order, and nothing else on standard output:

| Mode | A case that is accepted | A case that is rejected |
|---|---|---|
| (none), `--stream` | `ok ` and a JSON array with one element per top-level value, each in the suite's JSON encoding of `test-suite/README.md` but with its keys written without `_`: `{"num": "19.90"}`, `{"bytes": "0b34"}`, `{"rec": {…}}`, `{"tag": "Some", "args": […]}` (`{"tag": "None"}` without arguments) | `err LINE COLUMN CODE REASON` |
| `--stream-stdin` (no `DIR N`) | one stream read from standard input through the binding's stream reader as a program would read it (Rust `haus::stream::values`, TypeScript `parseStream`, Python `parse_stream`, Go `NewStreamReader`, the JVM's `StreamReader` on `System.in`; Swift, Zig and OCaml push 64 KiB reads, Zig's values in an arena reset after each; Roc pushes `Stdin.bytes!` chunks), each value dropped once read: `ok COUNT`, the number of values (the timing suite's `--flat`, below) | `err LINE COLUMN CODE REASON` |
| `--canonical` | `ok ` and a JSON array of strings, the canonical form (spec §12) of each top-level value | `err LINE COLUMN CODE REASON` |
| `--format STYLE --indent N --width N [--stream]` | `ok ` and the formatted text as a JSON string; with `--stream`, formatted as a stream (spec §11: a comma after a single item too) | `err LINE COLUMN CODE REASON` |
| `--write STYLE --indent N --width N [--stream]` | `ok ` and a JSON object: `"values"`, the array of each value written alone, and `"file"` (the whole file; with `--stream`, written as a stream, a comma after a single value too) or `"stream"` (a writer that always writes a stream: every value with a comma, `--stream` or not), or `null` where the binding has no such writer | `err LINE COLUMN CODE REASON` (an encoding error `0 0`: a writer's error has a path, not a place, and paths aren't compared) |

`LINE` and `COLUMN` are the error's place (spec §8), 1-based; `0 0` where
the binding gives none, as for `invalid-utf8`, whose place is informative
(spec §8) and never compared. `CODE` is the code of spec §17, and `REASON`
the rest of the line, free text. JSON key order and whitespace don't
matter: lines are compared as parsed JSON. The parser and stream runners
are registered in `runners` and `canonicalRunners` of
[`src/runners.ts`](src/runners.ts); the formatter runners (`--format`) in
`FORMATTERS`, and the value writers (`--write`) in `WRITERS`, of
[`src/format.ts`](src/format.ts).

`--stream` with `--format` or `--write` is the stream option of spec §11; it
comes after the mode's other arguments, before `DIR N` (a runner may take it
anywhere before them; `--stream` alone is still the stream reader). It
changes only the file: `"values"` are each value alone, never followed by a
comma, and the key stays `"file"`. A runner that takes it says so with
`stream: true` in its entry of `FORMATTERS` and `WRITERS`: a batch formatted
as streams runs Lean, TypeScript and those runners only.

## Found so far

| | |
|---|---|
| Rust stream reader crashed on input ending in `/` | design review S13 |
| Stream readers accepted a byte order mark after a comma | design review S14 |
| Roc's std/time check accepted durations with more than ~309 digits (too large for a float) | fixed: exact integers |
| Effect dropped a record field or map key named `_tag` (`{ _tag: 1 }` as `Map Int` decodes and reads from JSON as `{}`) | fixed (`--schema`, `--json`) |
| Effect rejected an open record payload with an unlisted field `_tag` (`Circle { _tag: 1, r: 1 }`) instead of ignoring it | fixed (`--schema`, `--json`) |
| Roc's plain JSON readers didn't check the depth of the value read (257 nested `{"_tag": "Some", "value": …}` read as `Loop`) | fixed (`--json`) |
| TypeScript and Effect rejected a schema file with a record payload field named `_tag` (`< Odd { _tag: Int32 } >`), where the others report only its JSON | fixed: the schema compiles, the case nests its payload as `value` (`--json`, [`json/names.schema.haus`](json/names.schema.haus)) |
| TypeScript, Effect and Python reported a tagged `Maybe` without `"_tag"` (`{}`) as `unknown-tag`, not `missing-member` | fixed (`--json`, codes; [`json/plain.cases.haus`](../test-suite/json/plain.cases.haus)) |
| TypeScript, Effect and Rust reported an unknown member of a closed record in plain JSON at the record, not at the member (`$.x`) as when decoding | fixed (`--json`, codes) |
| Go reported `"""` at the end of input as `unterminated-block-string`, not `block-string-opening`, and a raw control character on an under-indented block-string line before the indent | fixed (parser) |
| Go's `strconv.ParseFloat` rounds literals of more than 800 significant digits wrongly (a halfway value near the smallest normal float64, 10⁸ too small) | fixed: Go rounds those exactly (`--schema`) |
| Go's formatter: a comment after a multi-line comment trailed the entry; a comma on its own line made a blank line; a comment between a key and its value went below the entry's blank line; a blank line before a payload record's `}` was lost | fixed (`--format`) |
| TypeScript and Effect overflowed the stack on a record that reaches its own record case by name (`type C = { s: < S B > }`, `type B = C`) | fixed (`--schema-check`) |
| The same schema overflowed the stack in [`schema-types.ts`](../spec/lean/scripts/schema-types.ts), which resolves the suite's types for Lean and these fuzzers (haus-gen, haus-fmt-build, Python and Go were fine) | fixed: inside its own record such a case has only `"named"`; in the schema suite ([`variants.schema.haus`](../test-suite/schema/variants.schema.haus)) |
| Rust had no nesting limit for types (`type-too-deep`), and Go counted each parenthesis twice | fixed (`--schema-check`) |
| A `/` that starts no comment was `schema-syntax` in every binding, `stray-slash` (as in data) in Lean | fixed in TypeScript, Python, Rust and Go (`--schema-check`) |
| Attribute arguments without their `)` after a value (`@deprecated("x"`) were `unclosed-bracket` in Rust and Go, `missing-comma` in Lean | fixed (`--schema-check`) |
| `"""` as a field key was `block-string-key` (Python, Go) or `string-line-break` (TypeScript); Lean reads the key `""` and then a `"` (`schema-syntax`) | fixed (`--schema-check`) |
| Go reported a quoted key cut by a line break as `unterminated-string`, not `string-line-break` (or `control-character` for CR LF) | fixed (`--schema-check`) |
| Rust reported a lexical mistake anywhere in the file before a syntax error earlier in it | fixed: the grammar is read up to the lexical mistake (`--schema-check`) |
| Rust and Go read an attribute's arguments as a file of their own: a byte order mark at their start was skipped (`@deprecated(` U+FEFF `"x")` accepted), and `#haus` there was `version-directive`; both are `expected-value` | fixed (`--schema-check`) |
| Go read `{"_tag": "A", "": 0}` for a tag without payload as `A`: a member named `""` passed as the payload member a tag without one doesn't have | fixed: `unexpected-member` (`--json`) |
| Go's stream reader reported `#haus` after a comma (`1,#haus 2`) as `version-directive`, not `expected-value` | fixed (found with the above) |
| Rust's `Number::new` and Python's `Number` rejected a literal whose exponent doesn't fit 64 bits (`3E70955681357760880162`) as `invalid-number` | fixed (`--build`) |
| Blood's data checker (`check_data_text`) and its stream decoder didn't check the rule of the type itself, only those of the types inside it: `Date("")` as `Date` had no error | fixed (`--all-errors`) |
| Blood refused self-describing JSON of `T { a: … }` at the deepest level the limit allows (4·256 + 2 levels of JSON) | fixed (`--json`) |
| Blood's formatter took a line break before a payload's `{` and one after it for a blank line, and lost a blank line between two comments moved from around a colon | fixed (`--format`) |
| Blood reported `import ../x` in a schema text without files as `import-outside-root`, not `import-unavailable` | fixed (`--schema-check`) |
| Blood copied the arguments, tags and keys of spread cases and fields for each copy (over 3 GB for a small schema), and looked at spreads of empty types again for every instance | fixed (the scaling matrix) |

## Canonical forms

`node fuzz/src/main.ts --canonical` runs the same inputs through each
binding's `canonical` (spec §12) instead of its parser: for every accepted
input, all bindings must write exactly the same text (the Lean reference encoder
through `haus-ref --canonical-batch`, the others through their runners with
`--canonical`).

## std/time

The same idea for the std/time checkers (spec §13.2,
[`std/time.md`](../spec/std/time.md)): generated strings through the Lean
model ([`spec/lean/Haus/Time`](../spec/lean/Haus/Time), proven to compute
the rules) and the TypeScript, Rust, Roc, Python, Go, Swift, JVM and Zig checkers, which must agree on
every one.

```sh
node fuzz/src/time.ts --count 2000000   # about half a minute
node fuzz/src/time.ts --runners lean,go,jvm   # only some checkers, Lean first
```

[`src/time.ts`](src/time.ts) builds strings for each type from their parts,
weighted towards the edges: leap and century years, day 29–32, `24:00:00`
and `:60`, fractions of 0, 9 and 10 digits, `-00:00` and `+24:00`, zones
with `.`, `..` and empty parts or 255–256 characters, durations at the 2³²
and 2⁵³ bounds and with hundreds of digits, zero components among ones that
aren't, and zero seconds alone (`PT0S`, `PT0.000S`). Some are given to the wrong
type, and 40% are then mutated (characters removed, inserted or replaced
with separators, `NUL`, non-ASCII). A disagreeing string is shrunk like
above.

| Checker | Runner (`FILE` of lines `TYPE HEX`, the text as hex UTF-8; prints `ok` or `no`) |
|---|---|
| Lean | `haus-ref --time-batch FILE` ([`spec/lean/Main.lean`](../spec/lean/Main.lean)) |
| Rust | [`rust/haus/examples/time_runner.rs`](../rust/haus/examples/time_runner.rs) |
| Roc | [`roc/fuzz/time_runner.roc`](../roc/fuzz/time_runner.roc) |
| TypeScript | in this process |
| Python | [`python/fuzz/time_runner.py`](../python/fuzz/time_runner.py) |
| Go | [`go-runner --time`](go/time.go): `schema.CheckTime` |
| Swift | [`swift-runner --time`](swift-runner/Sources/swift-runner/Lines.swift): `checkTime` |
| JVM | [`jvm-runner --time`](jvm/src/main/java/org/hausfmt/fuzz/TimeMode.java): `StdTime.check` |
| Zig | [`zig-runner --time`](../zig/test/fuzz_schema.zig): `time.check` |

## Rules

The same idea for the rules of the official schemas (spec/packages.md §6,
spec/rules.md): `Money` and `Currency` of `@haus-fmt/money`, `LatLng` and
`BBox` of `@haus-fmt/geo`, `Url`, `Email`, `Ipv4`, `Ipv6` and `Ip` of
`@haus-fmt/net`, and `Uuid` of `std/uuid`, their rules in the rule
language in their schemas. Generated values and near misses of each type are
decoded as whole values (rules.md Appendix A, `=TYPE HEX`) with the suite's
copies of the schemas (`test-suite/rules/schemas/`, byte for byte the live
files) by every rule-language runner of the batch format, the ones
[`rule-diff.ts`](src/rule-diff.ts) runs ([`src/rule-runners.ts`](src/rule-runners.ts)):
`lean`, `rust`, `python`, `go`, `zig`, `swift` (`fuzz/.build/swift-rule-runner`),
`roc` (`roc/scripts/rule-runner.sh`), `jvm` (`jvm/scripts/rule-runner.sh`, from
the class directories `fuzz/build.sh jvm` builds), `ocaml`
(`ocaml/_build/default/fuzz/rule_runner.exe`) and `blood`
(`fuzz/.build/blood-runner --rules`), TypeScript's always.

```sh
sh fuzz/build.sh                           # also builds the rule runners
node fuzz/src/rules.ts --count 200000      # cases per schema
node fuzz/src/rules.ts --seed 7 --schemas geo --runners lean,rust,python
```

[`src/rules.ts`](src/rules.ts) generates, for `Money` and `Currency`:
currency tags of 1–6 characters, mostly 2–4 capitals, some with lowercase
letters, digits, `_` or characters that can't be in a tag, and with payloads
(`EUR(1)`, `EUR {}`, `EUR([])`); amounts in every spelling of a `Decimal`
(scales, exponents, `-0.00`, hex and binary, `_`, at the length and exponent
limits) and things that aren't one (`NaN`, strings, tags). For `LatLng` and
`BBox`: coordinates at ±90 and ±180 and one float either side, exactly
halfway to the next float beyond a bound (ties to even: onto the bound) and
a hair either side, literals that round onto a bound
(`90.00000000000000001`) or just below it (`89.999…9`), `-0` and `0` in every
spelling, `NaN` and the infinities, overflow, underflow to zero and
subnormals, integers and floats, hex and binary, hundreds of digits; boxes
with the latitudes in and out of order, equal, `-0` against `0` and one float
apart, across the antimeridian and at ±180. For `Uuid`: texts of any version
and variant, the nil and the max UUID, and near misses of them (uppercase
digits, one or all; a character that is no lowercase digit, non-ASCII digits
and hyphens among them; hyphens moved, missing or replaced; one character
more or less; braces, `urn:uuid:`, space around), some characters written as
escapes. For `@haus-fmt/net`'s types: URIs of several schemes with an
authority (a name, an IPv4 address, an IPv6 or IPvFuture literal in brackets,
userinfo, a port), a path, a query and a fragment, percent-encodings good and
bad; dot-atom addresses with labels at and over 63 characters and domains at
the lengths of RFC 5321; IPv4 octets with leading zeros and out of range;
IPv6 texts of up to ten groups with `::` none, once or twice, IPv4 tails and
zone ids; each also as a near miss (a character removed, doubled or replaced
by one a URL, an address or an IP never takes) or as another type's text,
some characters written as escapes. Near misses: the wrong number of
arguments), record payloads, other tags, other kinds of values, the other type
of the schema; a few are mutated as text.

Compared, line by line, with the first runner (Lean's model when it is
given): the verdict of the batch format, `ok`, `no HEX` (the type's own
rule), `at PATH HEX` (a part's rule, at its place) or `err CODE` (the schema
or the syntax), the rule's message included. A disagreeing case is written
with each runner's verdict, at most three per pattern of disagreement.

### Rules files

[`src/rule-diff.ts`](src/rule-diff.ts) fuzzes the rule language itself:
generated rules files and test strings ([`src/rule-gen.ts`](src/rule-gen.ts))
through the same runners, comparing each file's load verdict (with its error
code) and every case's verdict and message. Each runner's batch has a time
limit, so a cost bug that every engine shares still fails. A share of the
files (`--hostile-share`, 2%) are worst cases ([`src/rule-hostile.ts`](src/rule-hostile.ts)),
and `--hostile` runs only those, one category a batch (`--categories`), and
prints each runner's batch times by category:

```sh
node fuzz/src/rule-diff.ts --count 2000 --runners lean,rust,python,go,zig,swift,jvm,ocaml,blood
node fuzz/src/rule-diff.ts --hostile --categories budget-uses,ambig-grid --count 100 --runners zig,lean
```

The worst-case categories: function chains that double or triple (`fn-cond`,
`fn-range`, `fn-named`, `fn-tag`, `fn-unused`, `fn-kinds`), patterns at the
position limits (`pat-1024`, `pat-256`), nesting at 128 and deep text
(`nest-128`, `deep-text`), long chains of operators and items (`op-chain`),
64 examples (`examples-64`) and thousands of definitions (`many-defs`); and
security round 2's, most of them near and past the load cost budget of a
schema (2^24, a use costing `32 × N + P × (P + R)`, spec/rules.md §7.3; a file
near the budget starts with a comment giving its cost):

| Category | What | Size |
|---|---|---|
| `budget-uses` | one pattern of about 1024 positions (1024 alternatives under a star, 1024 literal characters, wide sets before distinct characters, two such universes, a star and a long tail) used one fewer than the most the budget allows, the most, one or two more, and 100 times: by name, written out for each use, all in one clause, in tag clauses | ≤ 130 KB |
| `budget-nodes` | uses that cost by their nodes: `(""*255)*255 ""*253` 255–1000 times, 1024 characters before or after 1000–62,000 `""`, stars nested 64–129 deep around 256 or 1024 alternatives | ≤ 230 KB |
| `wide-sets` | sets of 1000–10,000 items against texts of up to 15,000 of their characters, unions, patterns of such sets just under and past the budget alone, 1024 crossed sets of 13–15 runs (15: over by the nodes alone), hundreds of copies of a 10,000-item set | ≤ 300 KB |
| `ambig-grid` | the ambiguity check's worst families: grid(k) up to k = 202 (0.97 of the budget at 200), with a capture, ambiguous two levels down; tries(l, k); 512 nested ranges and 512 sets of 27–29 runs | ≤ 390 KB |
| `empty-readings` | `({c1: ""} \| "") … "a"` (2^n readings, rule-invalid at once), its variants and places, and the unambiguous `({c1: "b"} \| "") …`; n up to 33 | ≤ 2 KB |
| `big-numbers` | rule numbers of 999–100,000 characters (`_` counted) in comparisons, sets (with data numbers of up to 1001 digits), counts, capture ranges, calls, examples | ≤ 110 KB |
| `messages` | `otherwise`/`by` texts of 1–20,000 characters (511–513 code points with astral characters, escapes, combining marks), with control, bidi and U+2028/9 characters escaped or raw, or allowed neighbours | ≤ 200 KB |
| `deep-chains` | chains of up to 10,000 definitions (functions, sets, named patterns plain, doubling, counted), calls nested up to 20,000 deep, captures up to 5000 | ≤ 270 KB |
| `new-limits` | binders, `chars` unions, function parameters and `is` conditions at and past their limits | ≤ 300 KB |
| `quotes` | quotes in a row (`""""` is two strings, never the start of a block string), and after them types in up to 4000 parentheses or a comment with a character that no file may hold | ≤ 10 KB |
| `dead` | what has no effect: parts of up to 4000 positions repeated no times (`p*0`, `p*0..0`), a few times or thousands of times, near and past the budget; long sums and thousands of calls for a parameter that isn't used; patterns, sets and functions that nothing uses; spreads of nothing in types with thousands of instances | ≤ 150 KB |
| `decimal-ext` | comparisons of two `Decimal`s with exponents of ±6144 and literals of 1000 characters, of one value in two spellings, and of values that differ in the last digit; also 1000 of them in one value | ≤ 2 MB of cases |

## Schema decoding

The same idea for decoding with a schema (spec §15): generated values are
decoded with a type of the schema suite ([`test-suite/schema`](../test-suite/schema),
plus [`schema/fuzz.schema.haus`](schema/fuzz.schema.haus) for the integer
sizes, std/time types and nestings the suite leaves out) and encoded again,
by the Lean reference decoder and by each binding. They must agree on
accepting or rejecting, and on the canonical form (§12) of what is encoded;
error messages and places may differ.

```sh
sh fuzz/build.sh                               # also builds the schema runners
node fuzz/src/main.ts --schema --count 20000   # about 15 seconds
node fuzz/src/main.ts --schema --seed 7 --runners lean,typescript,rust
```

[`src/schema-gen.ts`](src/schema-gen.ts) generates a value for each type
from its resolved form (the JSON that
[`spec/lean/scripts/schema-types.ts`](../spec/lean/scripts/schema-types.ts)
writes for Lean): mostly values the type accepts, written with varied
formatting, and near misses: the wrong kind of value, missing and extra
fields, unknown tags in open and closed variants, the wrong number of
arguments, `Some` without its argument. Numbers sit on the edges: integers
at and just past each range and at the number limit (where the canonical
form switches to hex), `-0` in every spelling, floats as their exact decimal
value or exactly halfway to the next float (or a hair either side, which
catches rounding to binary64 before binary32), near overflow and underflow;
decimals with scales, exponents and negative zeros. Strings have escapes,
control and bidi characters and astral characters; keys sort differently by
code points and by UTF-16 units; `Any` gets arbitrary values; recursive
types sometimes go down to the nesting limit (256) and past it. A case that
disagrees is shrunk to the smallest value with the same pattern of
disagreement. An error inside a `Secret` that shows a part of the value is
reported too: a part of it (5 characters or more) in the message, unless the
message still has it when the case is run again with that part disguised
(then it is a word of the binding's own message, such as a key `value`
against "the value is not shown"). [`src/secret.test.ts`](src/secret.test.ts)
tests the check: `node --test fuzz/src/`.

| Decoder | Runner (`FILE` of lines `SUITE TYPE HEX`, the value's text as hex UTF-8; prints `ok <canonical>` or `err …`) |
|---|---|
| Lean | `haus-ref --schema-batch TYPES FILE` ([`spec/lean/Main.lean`](../spec/lean/Main.lean)) |
| TypeScript | in this process: `compileSchemaFile`, `h.decode`, `h.encode` |
| TypeScript (`typescript-codec`) | in this process: `h.parse` of the text and `h.stringify` (minimised) of the result on the generic path (`withCodec(…, "generic")`, compared with Lean), and on each compiled path checked against it: closures, code generated at runtime, and code generated ahead by @haus-fmt/import (each schema file built into a module with `optimize` for all its types, loaded, which marks its schemas as `h.optimize` does; needs `typescript/packages/import/dist`). On the case, on texts near it and on values near the decoded one: the same values, texts and errors, and no falling back on what the generic path accepts ([`src/codec.ts`](src/codec.ts)); a difference is a crash |
| Effect | in this process: its schema builder (`compileSchemaFile` of `dist/schema-file.js`, behind `Haus.compile`), `decodeValue`, `encodeValue` |
| Rust | [`schema-rust`](schema-rust): the code haus-fmt-build generates for each schema |
| Rust (`rust-check`) | [`schema-rust/src/check_runner.rs`](schema-rust/src/check_runner.rs): haus-fmt-schema's runtime checker, `Schema::decode` |
| Roc | [`roc/schema_runner.roc`](roc/schema_runner.roc), with the modules `haus-gen roc` generates ([`roc/gen_schemas.ts`](roc/gen_schemas.ts)) |
| Python | [`python/fuzz/schema_runner.py`](../python/fuzz/schema_runner.py): `haus.schema.compile_schema`, `decode`, `encode`; with `--compare`, each case is also decoded with the native core switched off (from the text and from the value, with the default limits, small ones and a small step budget), and a decoded value or error that differs is a crash. To compare on many cases: `node fuzz/src/schema.ts --runners lean --count 50000 --batch 50000 --out DIR`, then `python/.venv/bin/python python/fuzz/schema_runner.py --compare DIR/cases.txt.lean` |
| Go | [`go-runner --schema`](go/schema.go): package schema's `Parse`, `Type.Decode`, `Type.Encode` |
| Swift | [`swift-runner --schema`](swift-runner/Sources/swift-runner/Lines.swift): `HausSchema(bytes:)`, `SchemaType.decode`, `encode` |
| JVM | [`jvm-runner --schema`](jvm/src/main/java/org/hausfmt/fuzz/SchemaModes.java): `Schema.parse`, `SchemaType.decode`, `SchemaType.encode` |
| Zig | [`zig-runner --schema`](../zig/test/fuzz_schema.zig): `schema.load`, `decoding.decode`, `decoding.encode` |
| OCaml | [`runner.exe --schema`](../ocaml/fuzz/lines.ml): `Packages.compile` of the schema text, `Decode.decode_value`, `Decode.encode` (revealing secrets) |
| Blood | [`blood-runner --schema`](../blood/fuzz/lines.blood): `compile_text_with_packages` of the schema text, `decode_value_with`, `encode_decoded` (revealing secrets) |

A SUITE with a `/` in it is a path from `test-suite/schema` to a schema file,
without `.schema.haus`. [The scaling matrix](#the-scaling-matrix) uses it for
its own schemas. The runners of Go, Rust (`rust-check`), the JVM, Swift, Zig,
OCaml and Blood take it, in `--schema`, `--all-errors` and `--json write` where they
have them.

Nothing is masked: every binding's default host types keep the value (spec
§13.4), so every runner must agree with Lean exactly. Where Lean and another
runner both report an error code (spec §17) at the same place, the codes must
agree too: Lean's `--schema-batch` prints `err <place> <code> <reason>`, and a
runner made with `external(…, codes = true)` in
[`src/schema-runners.ts`](src/schema-runners.ts) is read the same way
(TypeScript and Effect report codes in this process, and Python, Roc, Go, Swift, Zig, OCaml, Blood and both Rust runners are made so). Lossy host types (Effect's
`BigDecimal` and `DateTime`) are opt-in codecs that the runners don't use.

## Every error

`--all-errors` tests data checking in every-error mode (spec §14, "Every
error"): generated documents and streams are checked against the types of
[`test-suite/schema`](../test-suite/schema), [`schema/fuzz.schema.haus`](schema/fuzz.schema.haus),
[`test-suite/stream/typed.schema.haus`](../test-suite/stream/typed.schema.haus)
and [`test-suite/rules/schemas`](../test-suite/rules/schemas) by every
binding that implements a data checker (TypeScript, Rust, Go, Zig, OCaml and Blood;
Python, Swift, the JVM and Roc have no data checker with hints and all-errors
mode).

```sh
sh fuzz/build.sh rust typescript go zig ocaml blood
node fuzz/src/main.ts --all-errors --count 2000
node fuzz/src/main.ts --all-errors --seed 7 --runners typescript,rust,go,zig,ocaml,blood
```

[`src/all-errors.ts`](src/all-errors.ts) generates a mix of valid values,
single-error and multi-error values (records with multiple missing/wrong/extra
fields, arrays and maps with multiple failing elements, positional variants
with multiple bad arguments), values hitting `Secret` (verifying one
`invalid-secret` at the secret and zero hints inside), `@deprecated` fields
and tags, `std/time`, `std/uuid` and ruled types (verifying `rule-rejected` /
`invalid-time` and that failed parts suppress the outer rule), and `Stream`
inputs with valid items, failing items, and trailing syntax or invalid-UTF-8
errors.

Each runner takes `--all-errors FILE` with lines `SUITE TYPE MODE HEX` (`MODE`
is `all` or `first`; `HEX` is raw UTF-8 bytes) and prints one JSON line per
case: `ok [{"kind":"error"|"hint"|"syntax","code":"…","place":"$.a","line":0,"column":0}, …]`.
In `all` mode, `error` and `hint` issues are compared as a **multiset** of
`(kind, code, place)` (spec §14, `schema.check.all-errors-no-order`), and
`syntax` errors by `(code, line, column)` (`invalid-utf8` by code only, spec
§8). Every runner is also checked for consistency between `all` and `first`
modes: `first` reports 0 errors iff `all` reports 0 errors, at most 1 error,
and every issue in `first` appears in `all`'s multiset. Shrunk disagreements
are saved to `.out/all-errors/failures/`.

| Checker | Runner (`--all-errors FILE`) |
|---|---|
| TypeScript | in this process: `parseSchemaFile`, `checkText` |
| Rust | [`schema-rust/src/check_runner.rs`](schema-rust/src/check_runner.rs) `--all-errors`: `Schema::check_bytes_report` |
| Go | [`go-runner --all-errors`](go/schema.go): `Schema.CheckTextResult` |
| Zig | [`zig-runner --all-errors`](../zig/test/fuzz_schema.zig): `haus.decoding.checkReport` |
| OCaml | [`runner.exe --all-errors`](../ocaml/fuzz/lines.ml): `Decode.read_text` |
| Blood | [`blood-runner --all-errors`](../blood/fuzz/lines.blood): `check_data_text` |

## JSON

The same idea for the JSON mappings (spec §16): generated inputs go through
the Lean reference converters and every binding's, in five directions, and
must agree on accepting or rejecting and on the result, and on the error
code (spec §17) of errors at the same place.

| Mode | Input | Does | Compared |
|---|---|---|---|
| `write` | haus text and a type | decode, write schema-based JSON (§16.3) | the JSON as data: member order doesn't matter, numbers compare by their text |
| `read` | JSON text and a type | read schema-based JSON, encode | the canonical form (§12) |
| `haus-json-write` | haus text | self-describing JSON, in its envelope (§16.2) | the JSON as data |
| `haus-json-read` | JSON text | read self-describing JSON | the canonical form |
| `import` | JSON text | import JSON, without a schema (§16.1) | the canonical form |

```sh
sh fuzz/build.sh                                   # also builds the JSON runners
node fuzz/src/main.ts --json --count 4000          # cases per mode; two or three minutes
node fuzz/src/main.ts --json --seed 7 --modes read,import --runners lean,typescript,rust
```

The types are the schema fuzzer's, plus
[`test-suite/json/schema-based.schema.haus`](../test-suite/json/schema-based.schema.haus)
and [`json/names.schema.haus`](json/names.schema.haus) (a record payload with
a field named `_tag`, which has no schema-based form). A schema file a binding
rejects makes every case of it `err` for that binding.
[`src/json-gen.ts`](src/json-gen.ts) generates the JSON:

- `write` takes the schema fuzzer's values (above). `haus-json-write` takes
  random haus values, values of the schema types, the conformance suite's
  valid files, and nesting at the depth limit (`[`, `{ a:`, `Some(`,
  `T { a:`).
- `read` takes schema-based JSON generated from the type, and the JSON Lean writes
  for generated values (a third of the cases), then near misses: the wrong
  kind of value; missing, extra and repeated members; `_tag` missing,
  renamed, repeated, not a string, not a tag; `value` and `values` swapped
  or of the wrong length; `null` for a `Maybe` that is tagged and the tagged
  form for one that uses `null`, `null` for an optional field; unknown tags
  bare, with `_args` (empty, not an array, not self-describing values) or with other members (`args` among them, an ordinary member); base64
  without padding, with the URL alphabet, whitespace or pad bits; integer
  strings with `+`, leading zeros, exponents, separators, at the 64-bit and
  number limits; decimal strings that aren't JSON numbers; floats exactly at
  and halfway between floats, `"NaN"` and its misspellings; lone surrogates.
- `haus-json-read` takes the self-describing JSON of random values and
  mutations of it: envelopes missing, with other members, another `_haus`
  (`2`, `"1"`, `1.0`) or a member missing; bare numbers, `true`, `null`,
  `_num`s that aren't normalized or are past the number limit (and integers
  whose hex form fits), uppercase or odd hex, tags that aren't tags, empty
  `_args`, the old keys without `_`, extra members, records of bare values;
  raw DEL, C1 and bidi controls; and nesting at the JSON limit (4·256 + 2).
- `import` takes any JSON (envelopes and `_tag` objects among it, which it
  reads as records): numbers at the edges (`-0`, `1E+05`,
  exponent and length limits), strings with escapes, duplicate names, and
  nesting at the limit (256), as well as text that isn't JSON.

All of it is written with varied whitespace and escapes (`\u` for any
character, surrogate pairs, `\/`), sometimes with a byte order mark, and
some of it is edited as text (characters deleted, inserted, duplicated, cut
short) or isn't UTF-8. A disagreeing case is shrunk: JSON by removing
members, elements and characters, haus as for schema decoding.

| Converter | Runner (`MODE FILE`; lines `SUITE TYPE HEX` for `write` and `read`, `HEX` for the others) |
|---|---|
| Lean | `haus-ref --json-batch`, `--json-read-batch`, `--haus-json-batch`, `--haus-json-read-batch`, `--import-batch` ([`spec/lean/Main.lean`](../spec/lean/Main.lean)) |
| TypeScript | in this process: `h.decode` and `h.toJson`, `h.fromJson` and `h.encode`, `toHausJson`, `fromHausJson`, `importJson` |
| Effect | in this process: `decodeValue` and `Haus.toJson`, `Haus.fromJson` and `encodeValue`, `Haus.toHausJson`, `Haus.fromHausJson`, `Haus.importJson` |
| Rust | [`schema-rust/src/json_runner.rs`](schema-rust/src/json_runner.rs): the `ToJson` and `FromJson` code haus-fmt-build generates, `haus::json::to_string` and `from_str`, `haus::to_haus_json`, `from_haus_json`, `import_json` |
| Roc | [`roc/json_runner.roc`](roc/json_runner.roc), with the modules `haus-gen roc --json` generates ([`roc/gen_json_schemas.ts`](roc/gen_json_schemas.ts)) and `JsonValue` |
| Python | [`python/fuzz/json_runner.py`](../python/fuzz/json_runner.py): `SchemaType.to_json` and `from_json`, `haus.to_haus_json`, `from_haus_json`, `import_json` |
| Go | [`go-runner --json MODE`](go/json.go): `Type.Decode` and `Type.ToJSON`, `Type.FromJSON` and `Type.Encode`, `haus.ToHausJSON`, `FromHausJSON`, `ImportJSON` |
| JVM | [`jvm-runner --json MODE`](jvm/src/main/java/org/hausfmt/fuzz/SchemaModes.java): `SchemaType.decode` and `toJson`, `fromJson` and `encode`, `HausJson.toHausJson`, `fromHausJson`, `importJson` |
| Swift | [`swift-runner --json MODE`](swift-runner/Sources/swift-runner/Lines.swift): `SchemaType.decode` and `toJSON`, `fromJSON` and `encode`, `toHausJSON`, `fromHausJSON`, `importJSON` |
| Zig | [`zig-runner --json MODE`](../zig/test/fuzz_schema.zig): `decoding.decode` and `json.toJson`, `json.fromJson` and `decoding.encode`, `json.toHausJson`, `fromHausJson`, `importJson` |
| Blood | [`blood-runner --json MODE`](../blood/fuzz/lines.blood): `decode_value_with` and `to_schema_json`, `from_schema_json_bytes` and `encode_decoded`, `to_haus_json`, `from_haus_json_bytes`, `import_json_bytes` |

Every runner prints an error as `err <place> <code> <reason>`: the place in
the value (`$.items[2].price`), `$` for an error in the JSON text, and `-` for
no code (haus text that isn't one value). Codes are compared where Lean's and
a runner's places agree, as for schema decoding; Lean's JSON readers report
no positions in the text and no places inside self-describing or imported JSON, so
there their errors are at `$`. A runner made with `external(…, codes = true)`
in [`src/json-runners.ts`](src/json-runners.ts) is read this way (all of them
today; TypeScript and Effect report codes in this process).

The output of a run ends with the number of cases each mode accepted and of
error codes compared, and `fuzz/.out/json/coverage.txt` has it per type for
`write` and `read`.

## Formatters

`--format` tests the standard layouts of spec §11 (audit item C2, phase L1
of [`spec/lean/PLAN.md`](../spec/lean/PLAN.md)). Generated documents go
through Lean's model of the formatter (`haus-ref --format-batch`, the reference)
and the TypeScript, Rust, Go, Swift, JVM, Python and Zig formatters in the pretty,
compact and minimised layouts; the values they hold go through the value writers
of TypeScript, Rust, Roc, Go, Swift, the JVM, Python and Zig, which must write what
Lean's layout writers write.

```sh
sh fuzz/build.sh                               # haus-ref and the Rust, Roc, Go, Swift, JVM and Python runners
node fuzz/src/main.ts --format --count 20000   # about four minutes
node fuzz/src/main.ts --format --seed 7
```

[`src/format-gen.ts`](src/format-gen.ts) writes documents as people do:
containers on one line or one entry per line, with comments on their own
line, after an entry's comma, before a closing bracket, between a key and
its value, inside `Tag( … )` around the braces of its record and between
top-level items (line and block comments, nested, over several lines, with
blanks at the ends of their lines); blank lines, some with blanks on them;
LF, CR LF or both; a byte order mark; streams with and without a trailing
comma; positional payloads of strings as long as 0 to 80 code points (some
of them wide: `é`, `😀`) so that lines land on both sides of the width;
block strings with blanks at the ends of lines; the spellings layouts keep
(`0xFF_ff`, `1E+05`, `x"9f86 D081"`, `-0x0`); keys with a raw U+2028. Some
inputs come from the parser fuzzer's generator or are files of the suites,
some get whitespace and comments inserted at random places (inside tokens
that mostly makes them invalid), and a few are mutated. Most batches use the
default options; some use another indentation and width (down to 0 and 0).
Every fourth batch, the second first, is formatted and written as streams
(`--stream`, spec §11: a comma after a single item too), by Lean, TypeScript
and the runners that take the flag: all of them (Roc's writers always write a
stream, so `--stream` changes nothing there). Every check below
holds for them too, a single item then with its comma. To add a runner, make
its `--format` and `--write` take `--stream` after their other arguments and
set `stream: true` in its entry of `FORMATTERS` and `WRITERS` in
[`src/format.ts`](src/format.ts); until then it sits those batches out.

For every input, and each layout:

| Check | |
|---|---|
| Same bytes | TypeScript, Rust, Go, Swift, the JVM and Python write the same text, or all reject the input; a crash is a finding. |
| Values | The output parses to the input's values (compared by their canonical forms, spec §12). |
| Idempotence | Formatting the output again in the same layout gives it back, in every formatter. |
| Comments | Pretty keeps every comment, in order (a CR LF in one is written as LF); compact and minimised have none. |
| Lines | Compact and minimised: one top-level item per line, each a value on its own, with a comma in a stream and none for a single item; no carriage return, U+2028 or U+2029 anywhere. |
| Minimised | No space or tab outside strings and byte strings. Formatted as pretty, it gives what compact formatted as pretty gives, and the pretty file without its comments and blank lines. |
| Trailing blanks | No pretty line ends in a space or tab outside a comment, and trimming them keeps the values. |
| Layout | Read from the output, without either formatter: keys bare when they can be; one space after `:` and `,`, one between a tag and its `{`, none before `(`; every non-empty record and array broken, each entry one level deeper than its brackets, block strings one level deeper than their entry; a positional payload inline exactly when it fits the width (in code points, with the comma after the entry) and holds no comment, block string or non-empty container; at most one blank line in a row; in a pretty stream a comma after every item and a blank line after each multi-line item that another follows. |

The value writers (no source text: numbers normalized, byte strings in
lowercase hex) are compared with Lean's layout writers
([`spec/lean/Haus/Layout`](../spec/lean/Haus/Layout): `compact`,
`minimised` and `pretty`, proven to parse back to the values), in each
layout and with the batch's indentation and width: every binding must write
each value, and the whole file or stream where it has a writer for one,
byte for byte as Lean does. Lean's text is read back without any writer too:
it holds the values and keeps the layout's rules (above), which checks the
checks.

| Writer | Each value | The file (one value alone, more each with a comma) or a stream (a comma after every value) |
|---|---|---|
| Lean (the reference) | `haus-ref --write-batch LAYOUT [--stream] DIR N`: `Layout.compact`, `minimised`, `pretty o [] 0` | the file: `compactAll`, `minimisedAll`, `prettyAll o` (with `--stream`, `stream` set) |
| TypeScript | `stringify(v, { style, indent, width })`, in this process | the file: `format(values, { style, indent, width, stream })` |
| Rust | `haus::to_string`, `to_string_minimised` (no pretty writer from values) | a stream: `haus::to_string_all` (compact), `--stream` or not |
| Roc | `Encode.to_str`, `Encode.minimised` (no pretty writer from values) | a stream: `Encode.stream`, `Encode.stream_minimised` |
| Go | `haus.FormatValue` in every layout, with every option | the file: `haus.FormatValues` (`FormatOptions.Stream` with `--stream`) |
| Swift | `stringify` in every layout | the file: `stringifyAll` |
| JVM | `Haus.write` in every layout, every option | the file: `Haus.writeAll` |
| Python | `haus.stringify` in every layout, every option (0 included) | the file: `haus.stringify_all` |
| Zig | `stringify` in every layout, every option | the file: `stringifyAll` |
| Blood | `stringify_with` in every layout, every option | the file: `stringify_all_with` |

A failing input is shrunk to the smallest input that still fails the same
check (at most three per check), and saved to `.out/format/failures/` with
the check, what was seen, and every formatter's output in every layout.

| Formatter / writer | Runner (`DIR N`, as for the parsers; prints `ok` and the output as a JSON string, or `err …`) |
|---|---|
| TypeScript | in this process: `parseDocument`, `format(values, { style, indent, width, stream, source, comments })`, `stringify` |
| Lean | `haus-ref --format-batch STYLE INDENT WIDTH [--stream] DIR N`; `haus-ref --write-batch LAYOUT [--stream] DIR N` ([`spec/lean/Main.lean`](../spec/lean/Main.lean)): `ok {"values": […], "file": …}` |
| Rust | [`fuzz_runner`](../rust/haus/examples/fuzz_runner.rs) `--format STYLE --indent N --width N [--stream]`: `haus::format`; `--write STYLE [--stream]`: `ok {"values": […], "stream": …}` |
| Roc | [`runner.roc`](../roc/fuzz/runner.roc) `--write STYLE [--stream]`: `ok {"values": […], "stream": …}` (`--stream` changes nothing: its writers always write a stream) |
| Go | [`go-runner`](go/parse.go) `--format STYLE --indent N --width N [--stream]`: `haus.Format`; `--write STYLE --indent N --width N [--stream]`: `ok {"values": […], "file": …}`, every option, 0 included |
| Swift | [`swift-runner`](swift-runner/Sources/swift-runner/main.swift) `--format STYLE --indent N --width N [--stream]`: `format`; `--write STYLE --indent N --width N [--stream]`: `ok {"values": […], "file": …}` |
| JVM | [`jvm-runner`](jvm/src/main/java/org/hausfmt/fuzz/Runner.java) `--format STYLE --indent N --width N`: `Haus.format`; `--write STYLE --indent N --width N`: `ok {"values": […], "file": …}`, every option, 0 included |
| Python | [`python/fuzz/runner.py`](../python/fuzz/runner.py) `--format STYLE --indent N --width N`: `haus.format`; `--write STYLE --indent N --width N`: `ok {"values": […], "file": …}`, every option, 0 included |
| Zig | [`zig-runner`](../zig/test/fuzz_runner.zig) `--format STYLE --indent N --width N [--stream]`: `format`; `--write STYLE --indent N --width N [--stream]`: `ok {"values": […], "file": …}` |
| Blood | [`blood-runner`](../blood/fuzz/main.blood) `--format STYLE --indent N --width N [--stream]`: `format_bytes_with`; `--write STYLE --indent N --width N [--stream]`: `ok {"values": […], "file": …}` |

[`src/format.test.ts`](src/format.test.ts) tests the generator and the
checks (`node --test fuzz/src/`): the format suite's expected files keep
every rule, and outputs that break one are caught.

So far the formatters and writers agree, and keep every rule, on every
input generated (Go's formatter after the fixes below), and every value
writer writes what Lean's writes, in every layout.

## Schema files

`--schema-check` tests the schema-file checkers (spec §14): generated schema
files go through the Lean reference checker (`Haus.SchemaFile.load`) and
every binding's, which must agree on accepting or rejecting every file.

```sh
sh fuzz/build.sh                                      # also builds the schema-file runners
node fuzz/src/main.ts --schema-check --count 20000    # about 20 seconds
node fuzz/src/main.ts --schema-check --seed 7 --runners lean,typescript,go
```

[`src/schema-check-gen.ts`](src/schema-check-gen.ts) writes files of one to
six definitions: records and variants (open and closed, optional and quoted
fields, record and positional payloads, spreads of the file's records and
variants), applications of the prelude's and the file's generic types,
parameters, std/time imports, attributes this version defines and ones it
doesn't, doc comments, and the formatting of data files (comments, line
breaks, CR LF, a byte order mark). In half of the files every generic type
is used by a type `Uses`, so that instances of it are checked too; recursion
may be unguarded or growing, used or not. Half of the files get one mistake
of §14: a duplicate, unknown or prelude name, a wrong arity (`Stream`'s
included), a bad parameter, duplicate fields and tags, `closed < >`, a `|`
after the last alternative, spreads of the wrong kind or of themselves (also
through nested spreads), `...r`, the attribute errors, `Stream` out of place,
unguarded and growing recursion (also in types nothing uses), the import
errors (unknown modules and names, package names, versions, whitespace in a
module, packages and files, which nothing resolves here: a well-formed
package import names `@acme/money`, as the official packages are built into
Go's `schema.Parse` (packages.md §3), which reports a package nothing gives as
`import-not-found` where Lean's checker, without a resolver, says
`import-unavailable`), the lexical errors
of data files, and nesting at the limit (128). A sixth of the rest are edited
as text, a few get invalid UTF-8.

Error codes (spec §17) are compared on the files with exactly one mistake:
the generator's mistake added to a file that every checker accepts. Which
error a file with several mistakes reports is not fixed (§17). Positions are
not compared: Lean reports none. A disagreeing file is shrunk to the
smallest text with the same pattern of disagreement.

| Checker | Runner (`FILE` of lines `HEX`, a file's bytes as hex; prints `ok` or `err [LINE COLUMN] CODE REASON`) |
|---|---|
| Lean | `haus-ref --schema-check-batch FILE` ([`spec/lean/Main.lean`](../spec/lean/Main.lean)): `Haus.SchemaFile.load`, no position |
| TypeScript | in this process: `compileSchemaFile` |
| Effect | in this process: its schema builder (`compileSchemaFile` of `dist/schema-file.js`: TypeScript's parser and checker, its own schema builder) |
| Rust | [`schema-rust/src/schema_check_runner.rs`](schema-rust/src/schema_check_runner.rs): `haus_schema::Schema::parse` |
| Python | [`python/fuzz/schema_check_runner.py`](../python/fuzz/schema_check_runner.py): `haus.schema.compile_schema` |
| Go | [`go-runner --schema-check`](go/check.go): `schema.Parse` |
| Swift | [`swift-runner --schema-check`](swift-runner/Sources/swift-runner/Lines.swift): `HausSchema(bytes:)` |
| JVM | [`jvm-runner --schema-check`](jvm/src/main/java/org/hausfmt/fuzz/SchemaModes.java): `Schema.parse` |
| Zig | [`zig-runner --schema-check`](../zig/test/fuzz_schema.zig): `schema.load` |
| OCaml | [`runner.exe --schema-check`](../ocaml/fuzz/lines.ml): `Packages.compile` of the text, the official packages built in (a package nothing gives is `import-not-found`, a file `import-unavailable`) |
| Blood | [`blood-runner --schema-check`](../blood/fuzz/lines.blood): `compile_text_with_packages`, the official packages built in, as OCaml |

Roc has no schema-file checker of its own (its types are generated by
`haus-gen`, TypeScript's), so it sits out.

There are no known disagreements (`KNOWN` in
[`src/schema-check.ts`](src/schema-check.ts) is empty). The last five were
decided on 2026-11-19: guarded recursion is checked on every definition,
used or not; a spread cycle through nested spreads is `spread-cycle`; a `|`
after a variant's last alternative is a syntax error, as in the grammar;
`Stream`'s arity is checked before its place (`type Q = Stream` and
`{ e: Stream }` are `wrong-arity`); a package import is checked as the
bindings check it (`@Haus/money` is `unknown-module`). A module is one word,
as in the grammar (`import std/ time` and `import foo/bar` are syntax
errors), in every checker.

## Values built in code

`--build` tests spec §11 "Values built in code" and §12 (Zig finding Z1 of
`plans/zig-recheck-findings.md`): generated value trees are given to each
binding as build instructions, built with its constructors, and written: the
canonical form, the hash and the compact writer. A value that isn't a haus
value, or is beyond the default limits of §7 (a number too long, an
exponent too large, nesting too deep), must fail when it is built, with the
code of one of its mistakes or limits; one that isn't must be built, and
writing it never fails (§11).

```sh
sh fuzz/build.sh lean rust typescript python go jvm zig swift roc
node fuzz/src/main.ts --build --count 20000      # about ten seconds
node fuzz/src/main.ts --build --seed 7 --runners lean,typescript,go
node fuzz/src/main.ts --build --shrink-seconds 30  # time for shrinking (default 120)
```

CI runs `--runners lean,typescript,rust,go,python,jvm,zig,zig-value,swift`: not
yet Roc, which disagrees on values built too deep (below).

[`src/build.ts`](src/build.ts) generates trees of numbers (the parser
fuzzer's literals and spellings such as `1E+05`, `0xFF`, `-0.0`, `1_000`,
and numbers past the number limits: 1001 digits, `1e6145`, 830 hex
digits, exponents past 64 bits), strings (escapes and controls, `U+2028`, `U+FEFF`, astral and
combining characters), byte strings, keys (`""`, `__proto__`, NFC and NFD
`é`), tags, and chains of containers 128 to 1000 deep. Half of them then get
one mistake or several: a literal that isn't one (`01`, `NaN`, `" 1"`, `1.`,
`１`, mutated literals), a lone surrogate in a string or a key, a key
twice, a tag that isn't one (`lower`, `A-B`, `É`, one with a lone
surrogate). Every runner must build the value or every runner refuse it,
and those that build it must write the same canonical form, hash and text.
The generator knows the spec's answer and checks it too: from the tree it
finds every mistake and every limit the value breaks (the number limits on
the normalized literal, the depth as §7 counts a value built in code), so a
value with none is built, and one with any is refused by each runner with
one of their codes. Which one is not fixed when there are several (§11,
§17), so a runner agrees when its code is in that set. A key with an
unpaired surrogate that is there twice is both `cannot-encode` and
`duplicate-key`; a tag with a lone surrogate is `invalid-tag` only (§11;
finding F1 of round C, below). A disagreement is shrunk within
`--shrink-seconds` for the whole run, a quarter of it at most per pattern.

The instructions, one value per line in prefix order: `n:HEX` a number from
a literal's text, `s:HEX` a string, `b:HEX` a byte string, `a:N` an array of
the N values that follow, `r:N` a record of N fields (`k:HEX` and a value
each), `v:HEX:N` a variant with N arguments. Text is hex of generalized
UTF-8, a lone surrogate as the three bytes UTF-8 would give it. A runner
prints `err CODE` if a constructor rejects the value, else `ok C H W`, each
`!CODE` if it fails or `-` if the binding has no such operation (Swift's hash
where there is no CryptoKit, on Linux: not compared), or `na` if its strings
can't hold the text.

| Constructors | Runner |
|---|---|
| Lean | no constructors: `haus-ref --canonical-batch` on the value written as text, where every runner built it (its canonical form must be the runners'), and on the compact writer's text (it must hold the same value); a literal every runner rejects with `invalid-number`, written as one token, must not parse |
| TypeScript | in this process: `num`, `str`, `bytes`, `arr`, `rec`, `variant`; `canonical`, `hash`, `stringify` |
| Rust | [`schema-rust/src/build_runner.rs`](schema-rust/src/build_runner.rs): `Value::number`, `Value::record`, `Value::variant`; `canonical`, `hash`, `to_string` (`na` for a lone surrogate) |
| Python | [`python/fuzz/api_runner.py --build`](../python/fuzz/api_runner.py): `Number`, `String`, `Bytes`, `Array`, `Record`, `Variant`; `canonical`, `hash`, `stringify` |
| Go | [`go-runner --build`](go/api.go): `ParseNumber`, `NewRecord`, `NewTag`, `String`; `Canonical`, `Hash`, `FormatValue` (a lone surrogate's bytes are a `String` that isn't UTF-8) |
| JVM | [`jvm-runner --build`](jvm/src/main/java/org/hausfmt/fuzz/ApiModes.java): `Value.number`, `string`, `bytes`, `array`, `record`, `variant`; `Haus.canonical`, `hash`, `write` |
| Zig | [`zig-runner --build`](../zig/test/fuzz_api.zig): the C ABI's builders `haus_new_number`, `_string`, `_bytes`, `_array`, `_record`, `_variant`; `haus_value_canonical`, `haus_value_hash`, `haus_stringify` (a lone surrogate's bytes are a string that isn't UTF-8: `cannot-encode`) |
| Zig (`zig-value`) | [`zig-runner --build-value`](../zig/test/fuzz_api.zig): Zig's own constructors, `haus.values.number`, `string`, `bytes`, `array`, `record`, `variant`; `canonical`, `hash`, `stringify` |
| Swift | [`swift-runner --build`](swift-runner/Sources/swift-runner/Api.swift): `HausNumber(_:)`, `HausValue.array(_:)`, `HausRecord(_:)`, `HausValue.variant(_:_:)`; `canonical`, `hash` (`-` without CryptoKit), `stringify` (`na` for a lone surrogate) |
| Roc | [`runner.roc --build`](../roc/fuzz/runner.roc): `Value.num`, `text`, `bytes`, `arr`, `rec`, `tag`; `Encode.canonical`, `hash`, `to_str` (`na` for a lone surrogate) |
| Blood | [`blood-runner --build`](../blood/fuzz/lines.blood): `Value.number`, `string`, `bytes`, `array`, `record`, `variant`; `canonical`, `hash`, `stringify` (`na` for a lone surrogate) |

Known, not yet in CI: values nested too deep (§7, a chain of 257 or more
containers built in code). Every binding refuses them when they are built
(`nesting-too-deep`), except Roc: its `Value.arr`, `rec` and `tag` build them,
and its canonical form and hash take them.

## Relative imports

`--imports` tests relative imports on real file trees (spec §13.3,
"Resolution", "The root", "Files read"): each case is a small tree of schema
files written into a directory of its own under `$TMPDIR` (a directory per
run, `haus-imports-*`, which the fuzzer never deletes), and each binding
builds the schema of its entry file with no packages. They must agree with
each other on the outcome (built with the same own and imported type names,
or the error code), and with the Lean resolver on a model of the same tree
(`haus-ref --packages-batch`, the cases in the package suite's format). Unix
only: on Windows it skips (links).

```sh
node fuzz/src/main.ts --imports --count 1000     # about a minute and a half (Lean's resolver is the slowest)
node fuzz/src/main.ts --imports --seed 7 --runners lean,typescript,go
```

[`src/imports.ts`](src/imports.ts) puts one to four schema files in the
entry file's directory, below it, above it, beside it and outside it, which
import each other with `./` and `../` paths (a cycle now and then), and
misspells some imports: a name in another case (`Common`, `Lib` beside
`lib`: macOS file systems ignore case), a name in another script, a `/` at
the end, `//`, a `.` or `..` inside, `./` or `../` alone, `.schema.haus`
added, a bare word, too many `..`. Some trees have links: a directory link on
an import's path, a file link as the imported file, a dangling one, the entry
file or its directory reached through a link. Some have a package's directory
(an import into it is `package-path`) or a directory named `x.schema.haus`.
Most builds get a `root` option: an ancestor of the entry file, one reached
through a link, or a directory that doesn't contain the entry file. Codes are
compared where a tree has at most one import that may fail (which mistake a
file with several reports first is not fixed, §17).

A runner reads lines `ENTRY ROOT` (absolute paths as hex of UTF-8, `-` for no
root option) and prints `ok OWN IMPORTED` (type names, sorted, joined by `,`)
or `err CODE`.

| Loader | Runner |
|---|---|
| Lean | `haus-ref --packages-batch FILE` ([`spec/lean/Main.lean`](../spec/lean/Main.lean)): `Packages.resolveIn` on the case's tree; `ok` or `err CODE` (no type names) |
| TypeScript | in this process: `schemaFileAt` with `nodeFiles` (`@haus-fmt/haus/node`) and `parseSchemaFile` |
| Effect | in this process: the TypeScript reader's options and its schema builder (`compileSchemaFile` of `dist/schema-file.js`) |
| Rust | [`schema-rust/src/import_runner.rs`](schema-rust/src/import_runner.rs): `Schema::load_with` |
| Python | [`python/fuzz/api_runner.py --imports`](../python/fuzz/api_runner.py): `haus.schema.load_schema` |
| Go | [`go-runner --imports`](go/api.go): `schema.Load` |
| JVM | [`jvm-runner --imports`](jvm/src/main/java/org/hausfmt/fuzz/ApiModes.java): `Schema.load` |
| Zig | [`zig-runner --imports`](../zig/test/fuzz_api.zig): `packages.build` with the `root` option; the root schema's `defs` and `imported` |
| Swift | [`swift-runner --imports`](swift-runner/Sources/swift-runner/Api.swift): `HausSources.read(_:root:)` and `HausSchema.compile`; `definitions` and `imported` |

Roc has no schema loader of its own (its types are generated by `haus-gen`), and Blood
reads no files (a program gives it the texts), so they sit out.

Known, not counted: Lean's resolver reads imports with a scanner of its own
([`Haus/Packages/SchemaFile.lean`](../spec/lean/Haus/Packages/SchemaFile.lean)),
which reports a word that is no module (`import Lib/x`, `import .`) as
`unknown-module`, where Lean's schema-file checker and every binding report
`schema-syntax` (finding F2 of round C, below).

## String APIs

`--strings` tests the APIs that take the language's string instead of bytes
(spec §4 "Host strings", §11, §12; gap G1 of
`plans/notes/haus-json-issues-analysis.md`), in the bindings whose strings
can hold an unpaired surrogate: TypeScript and Effect (UTF-16), Python
(`str`) and the JVM (UTF-16). Rust, Go, Swift, Roc and Zig strings are UTF-8
or bytes and can't hold one; the byte fuzzers cover them. Generated data
files, schema files and JSON get lone surrogates put anywhere in them (in
strings, keys, comments, between tokens), a pair now and then, or none, and
go through the parser (`P`), the formatter (`F`), the schema-file reader
(`S`) and the JSON import (`J`); strings with them are built into a string, a
key and a tag and written (`W`). The runners must agree, and with the spec:
text with an unpaired surrogate is `invalid-utf8`, at the surrogate's place,
when read; a value holding one is `cannot-encode` when written, hashed or put
in canonical form (or its constructor rejects it so), and a tag holding one is
`invalid-tag`. Where the text has no
lone surrogate only accepting or rejecting is compared (the byte fuzzers
compare the codes).

```sh
node fuzz/src/main.ts --strings --count 20000    # about ten seconds
```

A runner reads lines `KIND HEX`, the text as hex of its UTF-16 code units;
[`src/strings.ts`](src/strings.ts) lists what each kind prints.

| String API | Runner |
|---|---|
| TypeScript | in this process: `parseAll`, `parseDocument` and `format`, `compileSchemaFile`, `importJson`; `str`, `rec`, `variant` with `canonical` and `stringify` |
| Effect | in this process: its schema builder, `compileSchemaFile` of `dist/schema-file.js` (`S` only) |
| Python | [`python/fuzz/api_runner.py --strings`](../python/fuzz/api_runner.py): `parse_all`, `format`, `compile_schema`, `import_json`; `String`, `Record`, `Variant` with `canonical`, `hash`, `stringify` |
| JVM | [`jvm-runner --strings`](jvm/src/main/java/org/hausfmt/fuzz/ApiModes.java): `Haus.parseAll(String)`, `Haus.format(String, …)`, `Schema.parse(String)`, `HausJson.importJson(String)`; `Value.string`, `record`, `variant` with `Haus.canonical`, `hash`, `write` |

### Where Zig, Swift, Roc and Blood sit out

Each of them runs in every mode its library has the API for:

| Mode | Zig | Swift | Roc | Blood |
|---|---|---|---|---|
| `--build` | yes, twice: the C ABI's builders, and a `Value` made directly (`zig-value`) | yes | yes | yes |
| `--imports` | yes | yes | no schema loader (types generated by `haus-gen`) | the binding reads no files |
| `--strings` | strings are bytes: the byte fuzzers cover a lone surrogate's bytes (`cannot-encode`, Z2) | strings are Unicode scalars | `Str` is UTF-8 | `str` is UTF-8 |
| `--schema-check` | yes | yes | no schema-file checker | yes |
| `--format` | yes | yes | writers only (`--write`): no formatter of documents, no pretty writer | yes |
| rules | yes (the batch format's runner) | yes (`haus-rule-runner`, which `fuzz/build.sh swift` builds) | yes (`roc/scripts/rule-runner.sh`) | yes (`blood-runner --rules`) |

Zig's constructors (`haus_new_number` and `haus.values.number`) read a
literal's exponent of any length (saturated) and refuse one past the limit
when the number is built, with `exponent-too-large` (§11, F3 below).

### Round C (2026-11-23)

Seeds and counts: see the report of that round. Every binding agreed with the
spec and with each other except:

| | |
|---|---|
| F3 | Rust's `Number::new` and Python's `Number` rejected a literal whose exponent doesn't fit 64 bits (`3E70955681357760880162`, `1e+99999999999999999999`) as `invalid-number`; TypeScript, Go and the JVM build it, and the writers reject it (`exponent-too-large`), as §11 says (a number past a limit is still a number). Only the normalized spelling (`1e9999…`) was built. Fixed: an exponent limit of `u64::MAX` is none in Rust's checks (`Limits::exponent_exceeds`), and Python's parser reads any exponent with the constructors' limits (`UNLIMITED`); unit tests in `rust/haus/tests/values.rs` and `python/tests/test_canonical.py`. |
| F1 | A tag with an unpaired surrogate (`variant("\uD800")`): TypeScript and Python report `cannot-encode`, Go and the JVM `invalid-tag`. §11 listed both and ordered neither. Decided in spec round 3: `invalid-tag` (a tag is checked before it is encoded); TypeScript and Python fixed, and `--build` and `--strings` expect `invalid-tag`. |
| F2 | Lean's package resolver calls `import Lib/x` and `import .` `unknown-module`; its schema-file checker and every binding `schema-syntax`. For `Lib/x` the grammar agrees with them ("any other word where a module belongs (foo/bar) is a syntax error"); for `.` alone its comment reads the other way ("one that starts with "." but not with "./" or "../" … is unknown-module"), while every checker makes `..` and `.x` `unknown-module` and `.` `schema-syntax`. Decided in spec round 3: `schema-syntax` for both (errors.haus, grammar); Lean's resolver fixed, and `--imports` counts them again. |

## Timing

[`src/timing.ts`](src/timing.ts) checks spec §7 "Work" (rule
`limits.work.proportional`): parsing and the canonical form take time
O(*n* log *n*) in their input, whatever the input. It runs each binding's
runner (parse, `--canonical`, `--stream`; the protocol above, one case per
call; TypeScript through [`src/ts-runner.ts`](src/ts-runner.ts), the same
runner as a program of its own) on families of hostile documents that grow
step by step, and fails a family when the time or the memory grows clearly
faster than the input (spec §7: parse memory linear in the input). It
compares no results: a document that gives another outcome than the family
expects (accepted, or rejected with a code) is only noted. With `--flat` it
checks instead that each stream reader's memory stays flat on a long stream
(below).

```sh
node fuzz/src/timing.ts --quick                     # every runner that is built (CI's setting)
node fuzz/src/timing.ts --runners rust,go --families keys-murmur,hex-length --modes canonical
node fuzz/src/timing.ts --max 32M --timeout 120     # bigger documents; default 64K → 8M, 60 s a call
node fuzz/src/timing.ts --no-memory                 # memory reported, not judged (--mem-floor MB: 32 by default)
node fuzz/src/timing.ts --flat                      # 1G of small values through every stream reader
node fuzz/src/timing.ts --flat --quick --runners go # 256M
node fuzz/src/timing.ts --list                      # the families
node fuzz/src/timing.ts --show keys-murmur --min 1K # one family's document, to look at
node fuzz/src/timing.ts --program ocaml=PATH        # a runner built elsewhere
```

| Families | |
|---|---|
| Keys | many keys in one record (`keys-many`); keys that collide under `h = 31·h + c`, Java's `String.hashCode` (`keys-collide`), and in MurmurHash3 whatever its seed, OCaml's `Hashtbl.hash` among others (`keys-murmur`: 8-byte segments in two spellings with one hash, 2^20 keys); keys sharing a 200-character prefix; a duplicate key after all of them (`dup-late`, `dup-late-murmur`); one key or tag of *n* characters |
| Numbers | many literals at the limits (829 hex digits, 1000 digits, exponents ±6144), and, with the bytes fixed, literals whose length or exponent doubles up to the limit (`hex-length`, `decimal-length`, `fraction-length`, `exponent-size`): the work per byte must stay flat |
| Strings | one long string, of escapes only, of 2- to 4-byte characters; a block string of many lines; a long byte string |
| Shape | wide arrays and payloads, many lines, many top-level values, many comments, block comments nested *n* deep (they have no depth limit); an error at the end of a long line or of many lines (its place is counted); values nested 256 deep, doubling the depth with the bytes fixed (`depth`), and one level past the limit around *n* bytes (`deep-past`: rejected at once) |

**Measuring.** A run's time is its CPU time, or the time by the clock if that
is less (a garbage collector on several threads). So other programs on the
machine change it little. A small `python3` wrapper asks the system for it
(`wait4`), and for the peak memory; without `/usr/bin/python3` it is the time by
the clock. Each call pays the start of its process (a JVM, Python,
Node), which would flatten the ratios at small sizes. So a tiny document
(`0`) is timed three times first, the runner's baseline, and its fastest
time is subtracted from every run: what is left is the work. A later run that
is faster lowers the baseline. A step whose
work is near or above the floor is timed three times and the fastest
counts (noise only adds time); while the work is tiny, one run, and the
sizes grow fourfold.

**Judging.** The ratio of a step is how its work grew against the step
before, scaled to a doubling of the input: 2 is linear, about 2.1–2.2 is
*n* log *n* at these sizes, 4 is quadratic. For the families that keep the
bytes fixed it is the growth of the work per byte as the parameter doubles,
on the same scale (flat is 2). A ratio counts (is *judged*) only when both
steps did at least 25 ms of work (`--floor`): below that, start-up noise,
JITs and caches decide it. A family fails when two judged steps in a row
have a ratio above 3: one high ratio is often a garbage collection, two in a
row are not, and a quadratic binding gives 4 at every step. A suspected
failure is timed again (three runs of the last three steps) before it
counts. A step that runs out of time where the step before predicted far
less fails too; a family stops growing at its first failure or crash, and
before a step that would take about half the time limit (a warning, not a
failure, when the last ratio was above 3: rerun it with a larger `--timeout`
or a smaller `--min` to confirm).

**Memory.** Each run's peak RSS is recorded (the larger of what `wait4` says
and the high-water mark, below),
and the baseline document's peak is subtracted, as its time is: what is
left (column `MB`) is the memory the input took. A step's memory is the
smallest peak of its runs. Memory is judged as time is: its ratio per
doubling of the input (`memory ratios`; 2 linear, 4 quadratic; flat on the
`param` families), judged when both steps took at least 32 MB
(`--mem-floor`: below that, allocator and heap sizing decide), and a family
fails when two judged ratios in a row are above 3 (measured again first, as
for time). `--no-memory` reports the memory without judging it. The
default sizes (up to 8M) judge only the steps above the floor, a few per
family; `--quick` (up to 1M) rarely reaches the floor, so in CI the memory
is mostly reported. Without the wrapper a peak is unknown (`?`) when a run
ended before the first poll (25 ms); the baseline's peak is then taken as 0. On 2026-12-18
(Rust, TypeScript, Go, Zig, the JVM, Swift; canonical and stream, the
default sizes, 20 minutes) no family's memory grew faster than linear (the
judged ratios 1.0 to 2.9). Many small values cost the most: Rust's runner takes
about 420 MB for a 2M `wide-array` and Go's about 240 MB, in parse and
stream mode alike (the values, then their JSON for the output line), so
Rust's and Go's stream mode on `wide-array`, `wide-payload`, `many-values`
and `deep-many` reach the 1500 MB watchdog at 4M or 8M: warnings, not
failures.

**Flat memory** (`--flat`). Spec §7: a stream reader holds at most the
longest value (`maxValueLength`), one chunk and a bounded amount per
nesting level, never the values it has given. A proof of the reader's
design can't see a binding that keeps the values it read or never shrinks
its buffer, so this streams small values (about 50 bytes each, of every
kind: records, strings with escapes, block strings, byte strings, numbers,
variants, comments) through each runner's `--stream-stdin` mode (the
protocol above): made piece by piece as the runner reads them, through a
pipe, never written to disk. Three streams per runner: 16M (a warm-up:
garbage-collected heaps grow to their working size; the JVM gets one of 128 MB,
as its own choice grew from 300 to 690 MB, and up to 256M), 64M (the reference) and 1G (`--flat-max`;
256M with `--quick`), each checked for the right number of values. A runner
fails when its peak RSS at the largest stream is more than 32 MB
(`--slack`) above the reference's, twice: a reader that keeps its values or its
input grows by at least the bytes between the two (960 MB; 192 MB with
`--quick`), and one that leaks a few bytes per value by tens of MB, while
the readers that keep nothing stay within a few MB (below). A kill by the
memory watchdog is a failure here.

Two more streams are one value that never ends and isn't UTF-8: a run of
continuation bytes (0x80), outside a string (`continuation`) and inside one
(`continuation-in-string`). A reader must reject them, with any code, and its
memory must stay as flat. A reader that counts characters towards the value
limit counts none here, so it keeps the whole stream. The readers that fail
today are in [`src/known.ts`](src/known.ts), as `flat/…`
([Known failures](#known-failures)). A runner without `--stream-stdin` (Lean
has no stream reader) is skipped with a note.

| `--flat`, peak RSS in MB, M-series laptop, 2026-12-18 | 16M | 64M | 1G | MB/s | 1G takes |
|---|---|---|---|---|---|
| Rust | 3 | 3 | 3 | 60 | 17 s |
| TypeScript | 188 | 190 | 185 | 26 | 39 s |
| Python (pure) | 27 | 28 | 29 | 3 | 389 s |
| Go | 13 | 13 | 13 | 63 | 16 s |
| Zig | 3 | 3 | 3 | 49 | 21 s |
| JVM (`-Xmx128m`, 2026-12-25) | 154 | 153 | 155 | 82 | 13 s |
| Swift | 6 | 6 | 6 | 33 | 31 s |

The whole `--flat` run takes about 10 minutes, 7 of them Python's pure
reader (about 3 MB/s); `--flat --quick` about 3 minutes (Python 2.5 of
them, the others 5 to 15 s each). `--flat --quick` runs nightly in CI.

**Safety.** One runner call at a time, never in parallel. Each call has a
time limit (`--timeout`, of CPU time; 5 times it by the clock; 600 s with `--flat`, which stops before a
stream that the speed so far says would take most of it) and a memory
watchdog: the resident memory of the runner's process tree is read every
25 ms (Linux: `/proc`, VmRSS and the high-water mark VmHWM; macOS:
libproc's `proc_pid_rusage` through one `python3` helper, the larger of the
resident size and the footprint, which counts compressed and swapped pages,
and the lifetime maximum footprint as the high-water mark; else `ps`, whose
peak is the largest poll), and the tree is killed above `--rss` MB (1500 by
default): macOS caps no process's memory, and swapping hurts the machine.
Since the high-water mark is read, a peak between two polls is not missed,
only one after the last. A kill for memory is a warning, not a failure
(except with `--flat`). Without a way to read memory the run stops, unless
`--rss 0` (no watchdog, and no memory to judge). Documents go to one
temporary directory, removed at the end.

`--quick` (CI): sizes 256K → 1M, every other parameter, one run per step,
10 s a call, a family stops after two judged steps that pass (judged for
time; the memory is judged where it reaches the floor); parse mode
only for the rejected documents (canonical mode parses the accepted ones,
with less output to print). On a laptop (M-series): Rust, Go and Zig about
5 s each, Swift 10 s, OCaml and Roc 15 s, the JVM 30 s, Lean 40 s,
TypeScript 45 s, Python 70 s; all ten about 4 minutes.

The code that runs, measures and judges is in
[`src/measure.ts`](src/measure.ts). The scaling matrix uses it too.

## The scaling matrix

`timing.ts --matrix` does the same for schemas and rules: it runs generated
hostile inputs at growing sizes and fails when the time or the memory grows
faster than the input. The cells are in [`src/scaling.ts`](src/scaling.ts).

```sh
node fuzz/src/timing.ts --matrix --quick                 # what a pull request runs
node fuzz/src/timing.ts --matrix                         # larger sizes, 30 s a call: the nightly run
node fuzz/src/timing.ts --matrix --cells alias/chain --runners go,zig   # the cells whose names start so
node fuzz/src/timing.ts --matrix --list                  # the cells, the known failures, what is left out and why
node fuzz/src/timing.ts --matrix --show spread/chain/schema-load --min 4   # one cell's input at size 4
```

**A cell** is `construct/shape/operation`, sometimes with a variant at the
end.

| Part | Values |
|---|---|
| Construct: what refers to something | alias, spread, generic application, import, function call, named pattern, `chars` reference, nested binder, field, attribute, `is` condition, condition clause; and two that are only data, literal and comment |
| Shape: how the references lie | `chain` (each to the one before), `fan` (many to one), `diamond` (each twice to the one before: 2^n paths), `wide` (one definition with many parts), `deep` (one definition nested deep), `dead` (something large that has no effect: unused definitions, parameters and imports, `p*0`, spreads of nothing) |
| Operation | `schema-load`, `rule-load`, `decode`, `check` (a rule), `all-errors`, `json`, `format`, `hash`; and two functions of TypeScript, `plain` and `declarations` |

**The input** is everything the binding reads: the schema and the data. A
cell that decodes doubles both. So work of schema size × data size counts as
quadratic, although it is linear in the data for any one schema.

**Judging** is that of [Timing](#timing), with these differences:

- The threshold for two steps in a row is a ratio of 2.8, halfway between linear (2) and quadratic (4).
- When only the last ratio is high, a size in between is measured to decide.
- A kill, for time or for memory (3 GB), is a failure. So is an answer the cell doesn't expect.
- A cell marked `refusable` may end in a clean limit error, one of `LIMITS`.
  Then the growth before the first refusal is forgiven, because the limit
  bounds it. What the refusals cost is still judged, so a limit that is
  checked after the work fails.
- A cell with a `cost` is judged against that instead of the input's size: where
  the load cost pays for more than the text, such as P² for the P positions of a
  pattern, or the members that spreads copy.
- `step-budget` is never a limit. It is a binding's own mistake (spec §14, §15),
  so a cell that ends in it fails, and so does a case of the other fuzzers, also
  when every runner says it ([`src/step-budget.ts`](src/step-budget.ts)).
- The JVM gets a heap of 2 GB (`-Xmx2g`), and its memory is judged only from
  1 GB: its heap grows a good while before it is collected.

- A cell with a `stackKb` gives the program's main thread a stack of that size
  (`ulimit -s`). TypeScript, Go and the JVM sit it out: their runtimes give a
  thread a stack of its own.

**Runners.** A cell uses the modes that the fuzzers above use: `--schema-check`,
`--imports`, the batch format of the rule runners (also for `decode`: a value
of any schema), `--all-errors`, `--json`, `--format` and `--build`. A binding
whose runner has no mode for a cell sits it out, and the end of the output says
why (`BINDING_TOOLS` in [`src/matrix.ts`](src/matrix.ts)).

### Known failures

[`src/known.ts`](src/known.ts) lists the cells that fail today: the bindings,
the cells and the finding. A run fails only on a failure that isn't in it.
A cell in the list that passes is printed under "Now passing". Take it out then. With
`--strict`, as in the nightly run, it fails the run, so the list can only get
shorter. An entry marked `fullOnly` needs the sizes of the full form to fail. One
marked `unsteady` is so near the threshold that some runs pass it; it is never
reported. `until` names a commit that should fix the entry: when it is merged, run
the cells and take the entry out.

`KNOWN_RULES` in the same file lists the runners that are known to fail on a
category of hostile rule files ([Rules files](#rules-files)). `rule-diff.ts`
gives them those files one by one, and counts a failure there without failing
the run. When a listed runner agrees on all of them, it says so.

Before you add an entry, run the cell alone, twice, on a quiet machine.

### Adding a row

1. Add the construct to `CONSTRUCTS` in [`src/scaling.ts`](src/scaling.ts).
2. Add its cells to `CELLS`: a generator that takes a size, and three sizes
   (the first, the last with `--quick`, the last without). Start small enough
   that a quadratic binding gets three steps between 25 ms and a few seconds.
3. Mark a cell `refusable` only if a limit of the spec may stop it.
4. Run `node --test fuzz/src/scaling.test.ts`. It names every shape and
   operation that has neither a cell nor a reason in `LEFT_OUT`, and checks that
   the schemas load.
5. Run the cells on every binding: `--matrix --cells NAME`.

## When it finds something

Decide what the spec says, fix the parser (or the spec), and add the shrunk
input to [`../test-suite`](../test-suite) so it stays fixed.

## Coverage

[`src/coverage.ts`](src/coverage.ts) measures what the fuzzers exercise: it
makes one corpus per mode with the fuzzers' own generators (parse,
canonical, format, json, schema, schema-check; 3000 cases each by default,
seed 1), replays it through instrumented builds of the Rust, Go and
TypeScript runners, and lists per source file the lines, regions or
statements and functions the corpus never reaches. Not run in CI.

```sh
node fuzz/src/coverage.ts                          # about a minute; builds what it needs
node fuzz/src/coverage.ts --langs go --modes schema,json --count 10000
node fuzz/src/coverage.ts --no-generate --no-build # replay the corpus again
node fuzz/src/coverage.ts --report RUN --no-build  # only the reports again, from .out/coverage/raw/RUN
```

| Language | Instrumented with | Counts |
|---|---|---|
| Rust | `RUSTFLAGS=-C instrument-coverage` (the runners of `rust/haus` and [`schema-rust`](schema-rust), built into `.out/coverage/build`), `llvm-profdata` and `llvm-cov` of rustc's LLVM version (rustup's `llvm-tools`, or one on `PATH`; `LLVM_PROFDATA` and `LLVM_COV` override) | lines, regions (an arm, a `?`, an operand of `&&`: stable rustc has no branch counters) |
| Go | `go build -cover` of [`go/`](go) over the module's packages, `GOCOVERDIR`, `go tool covdata` and `go tool cover` | lines, statements (Go counts nothing finer) |
| TypeScript | Node's own block coverage (`NODE_V8_COVERAGE`) of the in-process runners, mapped from `typescript/packages/haus/dist` to `src` through the source maps; no dependency | lines, places never run (V8 folds a block that ran into its parent, so there is no total to divide by) |

The corpus goes to `.out/corpus/<mode>/`, in the runners' input formats
(with a `manifest.json`); the reports to `.out/coverage/<lang>/`
(`summary.md` per area and file, `uncovered.txt` with every function never
called and every place never reached, with its source line, and HTML) and
`.out/coverage/summary.md`. Raw profiles go to `.out/coverage/raw/<run>/`,
a directory per run that the script never deletes. The corpus follows the
fuzzers' generation loops, with two differences: the formatter batches are
250 cases (so a small corpus sees the other options), and the third of
`read` that the JSON fuzzer seeds from Lean's JSON is seeded from
TypeScript's (the fuzzer keeps them equal), so Lean needn't be built.
std/time and the rules (`time.ts`, `rules.ts`) and the Effect runners
are not measured.
