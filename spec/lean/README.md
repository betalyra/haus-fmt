# haus in Lean

A formal model of the haus data format: the grammar as a precise definition,
and a reference parser that computes it.

| File | Contents |
|---|---|
| [`Haus/Value.lean`](Haus/Value.lean) | The data model (spec §1) and equality (§2) |
| [`Haus/Grammar.lean`](Haus/Grammar.lean) | [`grammar.ebnf`](../grammar.ebnf) as a relation: `File L t vs` says text `t` is a file with values `vs` within the limits `L` (§7). This is the specification. |
| [`Haus/Parser.lean`](Haus/Parser.lean) | The reference parser: total functions that compute `File` |
| [`Haus/Lexical.lean`](Haus/Lexical.lean) | Character classes, limits, number normalization, and text quoted in messages (spec §9.2: escaped, at most 40 characters) |
| [`Haus/Sound/`](Haus/Sound) | Proofs that the parser only accepts what the grammar allows |
| [`Haus/Complete/`](Haus/Complete) | Proofs that the parser accepts everything the grammar allows |
| [`Haus/Correct.lean`](Haus/Correct.lean) | Both together, and unambiguity |
| [`Haus/DupKeys.lean`](Haus/DupKeys.lean) | Duplicate keys found by sorting (spec §7): the same answer as a scan of the keys before each, in n log n comparisons |
| [`Haus/Linear/`](Haus/Linear), [`Haus/Stream/Cost.lean`](Haus/Stream/Cost.lean) | Linear time (spec §7): a cost model (steps counted next to results), a reference parser with a trie of keys that returns what the parser returns and takes at most `256 · n + 68` steps, the stream reader's buffer in at most `3 · n + 3 · p + 6` steps, the design before S17 shown quadratic |
| [`Haus/Stream/Memory.lean`](Haus/Stream/Memory.lean) | Bounded memory (spec §7, "Memory"): the stream reader with the value limit holds at most the limit, 3 characters and one chunk, however long the stream, and stops only where the spec's answer no longer depends on what it hasn't kept |
| [`Haus/Canonical.lean`](Haus/Canonical.lean), [`Haus/RoundTrip/`](Haus/RoundTrip) | The canonical form (spec §12), and the proofs that it parses back and is unique |
| [`Haus/Built.lean`](Haus/Built.lean) | Values checked when built, total afterwards (spec §7.2, §11, §12): `Value.Valid` (numbers normalized, tags, unique keys), `Built` (a valid value with its written length and depth recorded), constructors that are the only fallible step (`invalid-number`, `invalid-tag`, `duplicate-key`, numbers on their normalized literal, depth, and the written length as `text-too-long`), `parse_valid` (parsing builds valid values), and the canonical form, hash input, equality, order and layouts as total functions of a built value |
| [`Haus/Pretty/`](Haus/Pretty) | The block strings of the pretty layout (spec §4, §11), and the proofs that they parse back and that no line ends in a blank |
| [`Haus/Layout/`](Haus/Layout) | The three layouts of spec §11 written from values, without comments: compact and minimised (one writer, the spacing a parameter; minimised is `Canonical.write`) and pretty, with the proofs that they parse back and that a compact or minimised stream splits by lines; and the standard formatter (`Format.lean`), which keeps comments, blank lines and spellings, on a concrete syntax tree, with the proofs that all three layouts (pretty, compact and minimised) keep the values |
| [`Haus/Stream.lean`](Haus/Stream.lean), [`Haus/Stream/`](Haus/Stream) | A model of the bindings' stream readers (spec §6), and the proofs that the chunks don't matter and that it reads what `parse` does; the value limit (§7) and strict mode (§6) on top of it (`Stream/Limited.lean`) |
| [`Haus/Time/`](Haus/Time) | std/time ([`std/time.md`](../std/time.md)): checked by the rule engine on the live schema [`std/time.schema.haus`](../std/time.schema.haus) (`Check.lean`); the rules as Lean definitions (`Spec.lean`) and what valid values guarantee: one spelling per value, zone names that stay in the tz database, durations that fit, the calendar |
| [`Haus/Schema/`](Haus/Schema) | Decoding with a schema (spec §15): resolved types, exact float rounding and spelling, the reference decoder and encoder, the rules they follow, and the round trip |
| [`Haus/SchemaFile/`](Haus/SchemaFile) | Schema files (spec §14): types as written, a reader for `.schema.haus` text, the checker of §14's static rules, instances of generic types and their resolved types (`load`: text to the environment decoding reads); the proofs that a checked file has finitely many instances (§9.10, with a bound) and that decoding with what `load` returns never fails because of the schema |
| [`Haus/Schema/Listed.lean`](Haus/Schema/Listed.lean) | Writing a field that the type doesn't list (spec §15, "Encoding"), for haus and schema-based JSON: `unknown-field` at the field in a closed record, `invalid-secret` inside a `Secret`, left out by an open record (`listed`); a decoded value is written as it is (`decode_listed`), and a closed record only with listed fields (`listed_closed`, `encodeWith_closed`) |
| [`Haus/Schema/Secrets.lean`](Haus/Schema/Secrets.lean) | Encoding a secret (spec §15): refused without `revealSecrets` (`cannot-encode` at the first secret, `secretAt`), written in full with it (`encodeWith`), and completeness (`secretAt_none_noSecret`, `encodeWith_no_secret_leak`: no secret in a decoded value can slip past `secretAt` and leak without `revealSecrets`) |
| [`Haus/Schema/Codec.lean`](Haus/Schema/Codec.lean) | Codecs (spec §13.4): a codec as a check on the value the schema decoded, the laws of §13.4 proven once for every codec, rule + application codec composition (`decodeWithRule`, `Codec.compose`: ordering, non-override, rule isolation, round-trip), and `Secret` redaction across schema, rule, and codec errors (`decodeWithRuleSecret`) |
| [`Haus/Schema/Evolution.lean`](Haus/Schema/Evolution.lean) | Package SemVer & schema evolution (spec §13.3, `rules.md` §11): both directions of minor compatibility on `Schema.decode` (`older_decodes_newer`, `newer_decodes_older` with `ListedOnly`), Major-column tightness counterexamples, and a verified decidable SemVer checker (`checkMinor_sound`, `classifyBump`, conservative `classifyRuleChange`) |
| [`Haus/Version.lean`](Haus/Version.lean) | Versions (spec §10, §13.2): `Extends old new` (JSON mappings, hash, default limits, error codes, `std/uuid`), `Limits.Le` grammar and parser monotonicity (`Grammar.Val.monoLimits`, `Grammar.File.monoLimits`, `Parser.parse_mono_limits`), `ExtendsExcept` for audited security & spec-bug carve-outs, and `extends_new_edition` showing Edition 2 / `std/time@2` additions preserve `Extends` unconditionally |
| [`Haus/Json/`](Haus/Json) | The JSON mappings (spec §16): JSON as data and as text, base64 and hex, the JSON import, self-describing and schema-based JSON, and the proofs that they round-trip and are unique, that naming a record case's record changes nothing, that an older reader reads a newer writer's JSON (§13.3), and that the readers return no duplicate keys |
| [`Haus/Packages/`](Haus/Packages) | Package resolution (spec §13.3): a file tree with symbolic links, the reference resolver, the package suite's runner; one package per name and injective ids, the read set and non-interference, bounded work, name isolation, order independence, and folders that never change a successful result. On top of the resolver, the package layer's compile ([`packages.md`](../packages.md) §3, §4, §6; `Compile.lean`, `Official.lean`): the built-in official packages, no `rules` field in a manifest, and the rules in each reached package's `schema.haus` loaded by the rule engine |
| [`Haus/Compiled/`](Haus/Compiled) | **Loading a schema** (spec §14, `rules.md` §3–§9): one reader for types, rules and imports (`Parse`), the load budget (`Meter`), the compiled types (`Types`), patterns, their cost, width and matching (`Pattern`), conditions as programs (`Program`), the steps of loading rules (`Rules`), the one `load` (`Load`), the metered decoder that checks every rule (`Decode`), the compile report (`Report`), the batch runner's answers (`Runner`) and what is proven of them (`Proofs.lean`, `Proofs/`). Every runner loads schemas with it; see "The compiled schema" below |
| [`Haus/Stream/Bytes.lean`](Haus/Stream/Bytes.lean) | The stream reader over bytes, item by item (spec §4, §6, §7.1, §7.2): a function of a state and one byte, so the pieces don't matter (`read_pieces`), holding at most one character more than the text limit (`held_le`) |
| [`Main.lean`](Main.lean) | `haus-ref`, the parser, the layout writers, the schema-file reader and the decoders on the command line |
| [`Haus/RuleLang/`](Haus/RuleLang) | The first model of the rule language, under the limits before the compiled schema. It checks std/time and std/uuid for `Haus.Schema.decode`, and its proofs about patterns, automata, ambiguity and intervals are what `Haus/Compiled` rests on; its `load` runs nowhere else. A model of the rule language ([`rules.md`](../rules.md); written from design draft 3): the parser, the load checks (scope and kinds, sizes, 64-bit intervals, the position automaton and its exact ambiguity check), the one-pass matcher and the conditions, and whole values (`Whole.lean`: a value decoded with the reference decoder, every part's rule checked inside out, for the batch format's `=TYPE` lines). Written clean-room from the draft; it imports the data parser and, for whole values, the schema-file reader and the reference decoder, and none of the proofs. `RuleLang.lean` is `haus-rulelang`, the runner of the rules suite and the differential rule fuzz (`DIR N`, the batch format of `rules.md` Appendix A) and of an engine check against the patterns' meaning (`--engine SEED COUNT`). The model checks std/time and loads the rules of packages with this engine |
| [`scripts/schema-types.ts`](scripts/schema-types.ts), [`schema-suite.haus`](schema-suite.haus), [`json-suite.haus`](json-suite.haus) | The schema suite's and the JSON suite's types, resolved by the TypeScript binding's schema-file parser and read by the model's own parser: `--json-suite` decodes with them, `--schema-suite` compares them with the Lean reader's on every case; a record case written by name keeps the name, and the model finds the record itself |

It needs [elan](https://github.com/leanprover/elan) (`brew install elan-init`);
the Lean version is pinned in `lean-toolchain`. No Mathlib.

```sh
lake build
.lake/build/bin/haus-ref FILE                    # values as self-describing JSON Lines (spec §16.2)
.lake/build/bin/haus-ref --document FILE         # a single document (spec §6): its one value as self-describing JSON,
                                                 #   or not-one-value for none or several (a trailing comma allowed)
.lake/build/bin/haus-ref --suite ../../test-suite # the conformance suite
.lake/build/bin/haus-ref --compact FILE           # FILE's values in a layout of spec §11, from values:
.lake/build/bin/haus-ref --minimised FILE         #   numbers normalized, keys in source order, no comments
.lake/build/bin/haus-ref --pretty FILE [INDENT WIDTH]  # default indent 2, width 80
.lake/build/bin/haus-ref --write-batch pretty 4 40 DIR N  # the same for fuzz/: each value, and the file, as JSON
.lake/build/bin/haus-ref --time Date 2026-02-29     # a std/time check
.lake/build/bin/haus-ref --schema-suite ../../test-suite/schema  # the schema suite (spec §14, §15)
.lake/build/bin/haus-ref --json-suite ../../test-suite/json      # the JSON suite (spec §16)
.lake/build/bin/haus-ref --packages ../../test-suite/packages/cases.haus  # the package suite (spec §13.3)
.lake/build/bin/haus-ref --packages ../../test-suite/packages/rules.haus  # its rules cases (packages.md §3, §4, §6)
.lake/build/bin/haus-ref --stream-suite ../../test-suite/stream  # the stream suite (spec §6, §7, §15 "Streams")
.lake/build/bin/haus-ref --positions ../../test-suite/positions/cases.haus  # error lines and columns (spec §8)
.lake/build/bin/haus-ref --equality ../../test-suite/equality/cases.haus    # equals and compare (spec §2, §12)
.lake/build/bin/haus-ref --format-options ../../test-suite/format/options.cases.haus  # the pretty layout's options (spec §11)
.lake/build/bin/haus-ref --format-suite ../../test-suite/format  # the format suite with the standard formatter (spec §11)
.lake/build/bin/haus-ref --format-batch pretty 2 80 DIR N  # the standard formatter for fuzz/: each file reformatted, as JSON
.lake/build/bin/haus-rulelang DIR N               # the rule language's batch runner (fuzz/src/rule-diff.ts --runner lean=…)
node ../../test-suite/rules/check.ts -- .lake/build/bin/haus-rulelang  # the rules suite (rules.md Appendix A)
.lake/build/bin/haus-rulelang --report FILE…      # the compile report of each schema file (rules.md Appendix B)
.lake/build/bin/haus-ref --packages-report ../../test-suite/packages/rules.haus  # the same for each case, with its imports
.lake/build/bin/haus-rulelang --engine 1 3000     # matcher, captures and ambiguity against the enumerated meaning
```

The other suites: `--stream-suite` reads each case of `limits.cases.haus`
with the stream reader (`Stream.Bytes.read`) whole, one byte at a time and
split at every byte, and parses a case's `whole` text with `parse`
(default limits). It decodes `typed.cases.haus` with `typed.schema.haus`
(read by `Compiled.loadText`): a `Stream a` definition's text by the stream
reader (`Stream.Bytes.read`), and the items it read before any syntax error by
the compiled schema's decoder, which puts the item's index in the place (so an
item's error comes before a later item's syntax error), any other
type's one value by `Schema.decode`; a text that doesn't hold one value for
such a type is `not-one-value`, at `$`. It reads each text of
`document.cases.haus` as a single document (`Parser.parseDocument`, spec
§6). `--json-suite` also reads
`lines.cases.haus` as JSON Lines (`JSON.readHausJsonLines`, places by
`JSON.readHausJsonLinesAt`). `--positions` parses each text whole and
compares the code, line and column (1-based, columns in characters).
`--equality` compares `Value.equiv` and `compare`, the order of the UTF-8
bytes of the canonical forms (§12), in both directions. `--format-options`
writes each input with `Layout.prettyAll` (the inputs have no comments); the
options are natural numbers, so a negative one is rejected by the types. The
model has no checker that reports warnings or hints, so
`test-suite/check` isn't run.

`--schema-suite` reads each `NAME.schema.haus` of the schema suite itself
(its bytes decoded as UTF-8 first, `invalid-utf8` as in data; then
`Haus.Compiled.loadText`: `file-too-large` over 1 MiB, then types and rules, with the load
budget)
and decodes `NAME.cases.haus` with it; every `invalid/NAME.schema.haus` must
be rejected with the code in `invalid/NAME.error`. It then runs the cases
again with the types the TypeScript binding (`typescript/packages/haus`,
built with `pnpm build`) resolved:
[`scripts/schema-types.ts`](scripts/schema-types.ts) writes them to
[`schema-suite.haus`](schema-suite.haus); run it again after changing a
schema file (`node scripts/schema-types.ts --haus > schema-suite.haus`).
`haus-ref --schema-batch TYPES FILE` decodes one value per line, for fuzzing.
The JSON suite's types are written the same way, from `test-suite/json`
(`node scripts/schema-types.ts --haus ../../test-suite/json > json-suite.haus`).
Both are haus, read by the model's own parser, with 512 levels of nesting (a
type written out can be deeper than the default 256). The fuzzers give the
same as JSON, without `--haus`: a TYPES file whose name ends in `.json` is
read by the model's JSON import.
For fuzzing the JSON mappings, one case per line: `--json-batch TYPES FILE`
(`SUITE TYPE HEX`, a haus value: decode and write schema-based JSON),
`--json-read-batch TYPES FILE` (`SUITE TYPE HEX`, JSON text: read with the
type), `--haus-json-batch FILE` (a haus value: its self-describing JSON, in
the envelope), `--haus-json-read-batch FILE` (an envelope read as a haus
value) and `--import-batch FILE` (any JSON text imported as a haus value).
Each prints `ok …` or `err …`.

Errors carry the code of spec §17 ([`Haus/ErrorCode.lean`](Haus/ErrorCode.lean)):
the parser's (syntax and limits), the schema-file checker's, the schema
decoder's and the JSON mappings'. `--batch` prints `err LINE COLUMN CODE REASON`, `--schema-batch`
and the JSON batch modes print `err PLACE CODE REASON` (`-` where there is
none), and `--suite`, `--schema-suite` and `--json-suite` check the codes
the suite expects; `--schema-suite` also checks the place (`path`, spec §15
"General rules": `$.items[2].price`, `$.m["pt-BR"]`, `$[0]` for an argument),
and `--json-suite` the place in the JSON where a case gives one (§16.3
"Places": `$.shape.values[1]`, `$._value._args[1]._num`). Schema-based
JSON's reader names that place itself; the self-describing reader's errors
are placed by `JSON.hausJsonPlace`, the first part it rejects in reading
order, and in JSON Lines by `JSON.readHausJsonLinesAt`, the line's index
first (`$[3]`).

## The compiled schema (spec §14, `rules.md` §7)

`Haus.Compiled.load` is the reference for "does this schema load, and what
does it cost". It is written from the text of core §14 and `rules.md` §5–§9
and Appendix B, and runs in every mode that loads a schema: `--schema-suite`,
`--schema-check-batch`, `--packages`, the typed streams, and all of
`haus-rulelang`.

**One pass, one budget.** Everything that costs goes through `charge` and
`chargePairs` (`Meter.lean`), which compare the sum with 2²⁴ *before*
recording it and before the work it stands for. `LoadSt.work` counts the
rounds of the loops beside it, in the function that runs. References
between definitions (names, spreads, instances, function calls, named
patterns) are followed by loops over arrays, never on the call stack; types,
expressions and patterns are flat arrays of nodes in the order they end.

**The compile report.** `haus-rulelang --report FILE…` prints the report of
`rules.md` Appendix B for each file, read as a schema given as text (ids
`./schema#…`, standard modules the only imports); with more than one file
each comes after `== FILE`. `haus-ref --packages-report FILE` prints it for
each case of a package suite file, after `== NAME`, with everything the case
imports. A schema that doesn't load is `error CODE`.

**What is proven** (no axiom beyond Lean's own):

| Theorem | Says |
|---|---|
| `charge_within`, `chargePairs_within` (Meter) | What is recorded never passes the budget |
| `pairSearch_fst` (Pattern) | The search the width is read from gives the verdict of `Auto.masked`, proven to be the ambiguity of `rules.md` §5.5 |
| `Runs.find_eq` (Pattern), `runsOf_find` (Proofs/Matching) | Looking up a character's targets in the interval tree gives what trying every run gives |
| `patAuto_ok`, `patAuto_accepts` (Proofs) | A pattern that loads is well formed and unambiguous, and its automaton accepts exactly its texts; `load` gets every automaton from `patAuto` |
| `patAuto_width`, `Peels.unique`, `live_le_width` (Proofs/CoLive, Width) | The width a pattern loads with is the number of `rules.md` §7.5: positions joined when some text reaches both, the one with the fewest neighbours left taken away again and again, the largest number met, plus one; the same whichever is taken first. The positions live after any text are at most that many |
| `run_eq_auto`, `run_accepts`, `run_captures_eq` (Proofs/Matching) | `Matcher.run`, which every check of `s is p` runs, answers what `Auto.run` answers: the texts the pattern accepts, the captures of the text's one reading |
| `run_live_le`, `run_steps_le` (Proofs/Matching) | It keeps at most *width* paths, and the steps it counts are at most `2 · width` for each character |
| `nodes_counted`, `positions_counted`, `runs_counted` (Proofs/Counts) | The rows of `rules.md` §7.3 for `p*n`, `p*n..m` and `p*n..` count what the copies written out would, with one copy for `p*0` |
| `loadRules_counts`, `loadRule_counts`, `use_counts` (Proofs/FileCounts, Counts) | For a file whose rules load, `N`, `P` and `R` of every use (of its named patterns and of its rules' clauses) are those of the pattern's expansion with its named patterns inlined, every `p*0` as `p*1`; the core that is built has at most `P` positions with `R` runs |
| `mergeRuns_spec`, `maximal_unique` (Proofs/Runs) | A character set defined has the maximal runs of what it holds, and there is one such list |
| `buildPat_same`, `patAuto_expansion`, `run_expansion` (Proofs/Expansion) | The core that is built has the readings of the expansion as `rules.md` §5.5 writes it, so the verdict on ambiguity and the matcher's answer are those of §5.5 |
| `loadRules_means`, `loadRule_means` (Proofs/RuleMeaning) | For a file whose rules load, each clause of each rule, as it runs, decides what its conditions say as they are written (`mItems`), with every function call written out as the function's body with its arguments (`Exp.inl`, `callsOf`): sharing equal calls and operations, working out what is made of literals, leaving out what no condition needs and renumbering the rest change no result. Its 64-bit check accepts a clause exactly when it accepts each of these conditions written out (`MItem.Fits`), those of the named patterns it uses included |
| `clause_ok`, `items_run` (Proofs/Clause, Running) | The same for one clause, with its steps: at most the operations counted when it was loaded, the steps of its matches, and one for each character that an operation it needs reads |
| `Schema.decode_within`, `decode_text_within` (Proofs/Checking), `loadAll_within` (Packages/Checking) | **Checking stays within the budget** (core §9 item 8, §15; `rules.md` §7.4, §7.5). For every schema that loads, from one text or from a tree of files with packages, each of its types and each value, accepted or not: `Schema.decode`, which every runner uses, never ends with `step-budget`, and takes at most `101 · values + 65 · characters` steps, those of the value given (`measure`), with no allowance. Counted are a set's lookup (1 + ⌈log₂ k⌉, for each character that is read too) and the `len` of a text argument (its characters, once for a clause) |
| `Sorted.has_iff` (Lookup), `set_plain` (Proofs/Programs) | A value is looked up in a set by halving a sorted array, in at most the 1 + ⌈log₂ k⌉ rounds that are counted, and these find it exactly when it is equal to one of the literals written |
| `RuleParts.cost`, `ClauseMeans.cost` (Proofs/Cost), `takes_nests` (Proofs/Binding), `decode_safe` (Budget), `stdOk`, `loadUnits_ok` (Checking), `decode_meets` (Met) | The parts: a rule on any arguments takes at most the operations of its longest clause, which are at most 96 (`RuleParts.ops_le`), reaching the value of each nested binder among them (`takes_nests`: the steps of `fill` are the nested binders that loading counted), also a value without payload that has a tag clause and a case clause (`items_quiet`: the latter was worked out at load); 64 steps for each character of the tag, and for each character of an argument the steps that loading has added up; all rules that read one text take at most 64 together, through nested binders; at most 4 `Secret`s stand directly around a value; the rules of std/time and std/uuid keep to the same; the meter counts no value or character that the input doesn't have |
| `follow_ok` (Proofs/Follow) | Where names end (core §9.9, §14): for types whose names lead to nodes that are there, `follow` gives every node the answer of `Followed`, never ends by its fuel, and takes at most 3 steps for each node, whether it ends or finds an unguarded recursion |
| `buildTypes_runs` (Proofs/Building) | **The types of every schema are as decoding relies on, and are built in linear time** (core §14, "The work of loading"). For all files that the parser gives (`parse_parsed`, Proofs/Reading), whether loading ends or fails: no loop ends by its fuel; the steps are at most `6400 · allWeight + 270 · entries + 1`, `allWeight` being the definitions, parameters, nodes, members, arguments and imported names written; and the types satisfy `Types.sound`: every place leads to places that are there, with at most 4 `Secret`s around it. Without the warnings (`uninhabited`) and the rules |
| `chain_ends` (Proofs/Heads), `instances_runs` (Instances) | Every chain of names, through instances and their arguments, ends; every instance is made, each new one charged for before it is there |
| `loadRules_decides` (Proofs/Value) | `loadRules_means` on the arguments of a value: each case clause, run as decoding runs it, decides what is written, each name of its binder being the part of the value at its place. A name that no condition reads takes no work, and that changes nothing (`run_unread`) |
| `valueOf_ok` (Proofs/Compile), `kindOf_ok` (Kinds), `resolveExp_ok` (Resolved) | The parts: a condition's value in the program is the condition with its calls written out, in value, interval and kind; the kinds of a function, found at its first call, are those of its body |
| `condition_intsFit`, `eval_iv`, `eval_kind` (Proofs/Clause, Meaning) | Every integer that a checked condition computes fits 64 bits, for all operations, by the intervals of the table of `rules.md` §6.5 |
| `Dec.int?_iff` (Proofs/Literals) | The integer a program has for a number literal is the one its value is equal to, however it is written: `1.0` and `1` are one literal |
| `Op.interval_sound` (Proofs) | `+`, `-` and unary minus stay in the interval loading computes |
| `read_pieces`, `held_le` (Stream.Bytes) | The stream reader's answer doesn't depend on the pieces; it holds at most the text limit and one character |
| `read_directive` (Stream.Bytes) | For every text limit of at least 4 characters, a stream that starts with `#haus`, after a byte order mark or none, gives no value and `version-directive` at the `#`, whatever bytes follow and however it is cut (spec §6, §10) |
| `loadRule_ambiguous` (Proofs/ErrorOrder) | Ambiguity first (`rules.md` §8.2): when steps 1 to 4 of a type's rule pass and a pattern of any of its clauses is ambiguous in its expansion (§5.5), loading the rule fails in step 5, never with `rule-too-large`. The code is `rule-invalid`, or that of the model's check on itself that a pattern is well formed (`patAuto`), which never comes for a pattern that was read, but that is not proven |
| `fitText_ok` (Layout/Limit), `parseText_format_pretty` (Layout/FormatRoundTrip) | What a formatter gives is within the text limit, else it fails with `text-too-long`, so a reader with the same limit reads the same values back |
| `parseText_correct` (Correct) | A text given whole is read exactly when it is within the text limit and the grammar describes it |

**The work of loading** (core §14), against the text:

| Theorem | Says |
|---|---|
| `compileTypes_runs` (Proofs/Waiting) | All of the types, the warning for types without a value and those for attributes included: at most `6401 · allWeight + 456 · entries + 1` steps, whether loading ends or fails, and no loop ends by its fuel |
| `parse_weighs` (Proofs/Weighing) | What a file holds (`File.weight`: definitions, nodes, members, arguments, conditions, strings, the values of examples) is at most `8 · characters + 1` |
| `compileTypes_text` (Proofs/Loading) | Both together: at most `51208 · (characters + files) + 456 · entries + 1` steps for the types of a schema |
| `loadDefs_text` (Proofs/DefWork), `kindOf_costs`, `valueOf_costs`, `loadPat_costs` | The character sets, functions and named patterns of a file: at most `1010 · W · (lookupSteps W + 12)` steps, `W = 8 · characters + 1`, and 1000 for each entry and pair charged, whether loading ends or fails; the logarithm is that of sorting the literals of a set (core §7.1). For files whose types have no rules |
| `loadUnits_constant`, `loadText_linear` (Proofs/SchemaLoading) | **Loading a schema takes linear work**, whether it loads or not: at most `34049120 · (characters + files + load cost) + 1` steps for the whole of `loadUnits`, from the names of the types to the examples, for files with at most 2²⁵ characters in all (a build has at most 2²⁴ bytes, core §13.3). The constant is far from tight. `loadText_linear` says it of one text that loads; one of more than 1 MiB of UTF-8 is `file-too-large` before it is parsed (`loadText_too_large`) |
| `loadUnits_linear` (Proofs/SchemaLoading) | The same for files of any length: at most `791840 · (A + 2) · (characters + files + entries + pairs) + 1` steps, `A` a constant and the logarithm of sorting (`sortSteps`) |
| `useChecks_runs`, `loadPat_fits` (Proofs/UseWork), `valueLoop_same` (Proofs/Renaming) | The conditions of a named pattern are compiled again for each use of it, and the entries that the use is charged for them pay: both runs make the same distinct calls, as their values are the same up to a renaming that is one to one |
| `loadRule_runs` (Proofs/RuleLoading), `loadRules_runs` (Proofs/FileLoading), `decode_steps` (Proofs/Met) | The parts: the rule of a type; the rules of a file, their examples included, which decoding takes at most 101 steps for each value and 65 for each character of |
| `written_le`, `coreSize_le`, `use_once` (Proofs/Once) | **Patterns: everything written counts.** Every node written in a pattern, but parentheses, is one of the `N` that its use is charged, also in the named patterns it uses and inside a `p*0`. What is built for the use is at most that: less than two nodes for each of the `N`, and one for each entry of the conditions its named patterns bring with them; at most `P` positions with `R` runs |
| `resolveExp_count`, `ENode.count_pos` (Proofs/Once) | **Conditions: everything written counts.** An expression is charged one for each of its nodes, but parentheses (of `has(x)`, the name), and one for each literal of a set |
| `compileTypes_once` (Proofs/OnceTypes) | **Types: everything written counts.** When the types of a schema compile, its load cost has an entry at least for each type expression, field and case written in any of its files, also in definitions nothing uses and in generic ones never applied. (A spread is none itself: the members it copies are.) |

**Reading a schema file** (core §14): `work` starts after the parser, whose
own steps are counted apart, in a copy of it that gives the same result:

| Theorem | Says |
|---|---|
| `parseC_eq` (Proofs/ParseAgrees), `parseC_work` (Proofs/ParseWorkRules) | `parseC` ([`Compiled/ParseCount.lean`](Haus/Compiled/ParseCount.lean)) is `parse` line by line in a monad that counts, and gives the same file or the same error, for every text; it takes at most `620 · n + 506` steps for `n` characters. Counted are every `do` line that runs, and beside that what reads more than one character: blanks, words, numbers, strings and values (those as `Haus/Linear` counts them, with its trie of keys), an error's message, and the last check of names |
| `valueLen_ok` (Proofs/ValueLength) | The characters that the parser counts for a value of an example or attribute are those that the data parser read, so the places after it are right |

**Memory** (core §7.1, §14). A *piece* is what an implementation has to hold
something for: a value, an entry of a list or table, a node, a character or
byte of a value. The counts are of the structures that `parse`, `decode` and
`load` return ([`Compiled/Pieces.lean`](Haus/Compiled/Pieces.lean),
Proofs/DataPieces):

| Theorem | Says |
|---|---|
| `parse_pieces` (Proofs/DataPieces) | The values of a text of `n` characters, with their characters, bytes, keys and list entries, are at most `3 · n + 1` pieces. The densest texts have 1.5 for a character (`1,1,1,…`) |
| `decode_pieces`, `decode_text_pieces` (Proofs/DataPieces) | A decoded value has at most the pieces of the value and 6 for each value in it, so at most 7 times its pieces, and `21 · n + 7` against the text, whatever the schema is: a field that is missing adds nothing |
| `compileTypes_pieces` (Proofs/OnceTypes), `loadUnits_typePieces`, `loadText_typePieces` (Proofs/SchemaLoading) | What a loaded schema holds of its **types** (definitions, nodes, members and their tables, instances with their arguments and names, terms, keys): at most `3160 · allWeight + 1050 · entries + 4` pieces; `25280 · (characters + files) + 1050 · entries + 4` against the text. Measured: at most 9 for a character, 0.2 for a point of load cost |
| `make_pieces`, `use_matcher` (Proofs/MatcherPieces) | The **matcher** of a pattern with `P` positions, `R` runs and `T` tags (captures, uses of named patterns with conditions), every tree of every state made: at most `(1 + 2T) · (P + 1) · (R + 2)` pieces, and for a use `2 · (1 + 2T) · (P · (P + R) + 1)`, `P · (P + R)` being what it was charged. Each tag is an operation, so a clause has at most 96. The densest pattern found is 95 optional captures of different characters in a row: 10 pieces for a point of load cost, almost all of them numbers of tags |

What is shared counts once: a text (a key, a message, a literal) is one piece
where it is referred to, and the arguments of a case that a spread copies are
those of the case. An implementation that copies them with each entry holds
more than this, and more than the load cost pays for. The one text that is
made new is a type's id, the file's id with the type's name: with a long file
id, one for each type.

**The loops over a condition end by themselves** (Proofs/Rounds):
`kindOf_ends`, `valueOf_ends`, `segment_ends`. Each round takes a step, and
the bounds on the steps are lower than the rounds given. They are about one
call, in a state as loading has it: functions that call only those before
them (`FnsFit`), a cost within the budget, and `KindsCounted`, which defining
a function and finding a kind keep (`loadFn_counts`, `kindOf_counts`). For
checking a value there is nothing left: `decode_within` says that it never
ends with `step-budget`, and `decode` has no other limit of its own.

`lake env lean Axioms.lean`, after `lake build`, fails if a main theorem is
gone or rests on more than `propext`, `Classical.choice` and `Quot.sound`.

**What isn't yet**, for `Haus.Compiled` (`PLAN.md`, "C"):

- the pieces of all rules of a schema added up (`TRule.pieces`: programs,
  binders, checks, and the matchers of all uses together), and of what is
  held only while loading, against the characters and the load cost;
- that the checks that say `out-of-fuel` while rules load can't fail: that the
  parser writes expressions and patterns as trees (`bodyOk`, `patOk`) with at
  most 128 parentheses around a node (`bodySteps`), that a pattern that is
  built is well formed (`patAuto`), and that the operations of a match are
  those counted; and that the conditions of a named pattern, compiled again
  for a use, stay within their rounds. Their steps are bounded whether they
  can fail or not. Nor is it proven that the schema parser's own fuel is enough;
- that `work` counts what the model does for an ambiguity check: it counts a
  pattern's `(P + 1)²`, as `rules.md` §9.6 has it, but the model also compares
  the tags of edges, so a named pattern of 1,600 optional captures takes it 16
  seconds (0.5 without captures). A clause has at most 96;
- that the cost doesn't depend on the order; what the ends of a capture's
  range come to (`constant`).

The theorems of "The rule language" below about `load`, kinds, sized
evaluation, captures and length first, and those of `Haus/SchemaFile` about
finitely many instances and decoding, are about the earlier definitions
(`Haus.RuleLang.load`, `Haus.SchemaFile.load`), which follow the spec's
syntax and checks but keep the limits they had; the runners no longer use
them.

## What is proven

**About every valid file** (theorems about the grammar, so about every
possible input):

| Theorem | Says |
|---|---|
| `File.noBidi` (A1) | It contains no raw bidi control character, anywhere |
| `File.controls` (A2) | Its only control characters are tab, LF and CR |
| `File.noLineSep` (A2) | It contains no raw U+2028 or U+2029, at which some editors start a new line: no text after one, in a comment say, can look like data. The parser accepts no other file (`parse_noLineSep`) |
| `File.crlf` (A2) | Every CR is directly followed by LF: no lone carriage returns |
| `File.uniqueKeys` (A3) | Every record in it, at any depth, has unique keys |
| `File.bounded` (A4) | Every value is within the limits: depth, numbers, strings, byte strings, record keys and tags |
| `char_isScalar` (A5) | Every string is valid Unicode, with no lone surrogates |

**About the reference parser:** it computes exactly the grammar. It accepts
a text if and only if the grammar describes it, and returns the values the
grammar gives:

```lean
theorem parse_correct (L : Limits) (input : Text) (vs : List Value) :
    Parser.parse L input = .ok vs ↔ File L input vs
```

| Theorem | Says |
|---|---|
| `parse_sound` | Whatever the parser accepts is a haus file with exactly the values it returned |
| `parse_complete` | Every haus file is accepted, with its values |
| `File.unique` | A text has at most one meaning: two derivations give the same values |

By soundness, A1–A4 hold for everything the parser returns
([`Haus/Secure.lean`](Haus/Secure.lean): `parse_noBidi`, `parse_controls`,
`parse_uniqueKeys`, `parse_bounded`).

**Duplicate keys in n log n** (spec §7, design review D2), in
[`Haus/DupKeys.lean`](Haus/DupKeys.lean). Checking each key against the
keys before it (`scanDup`) is quadratic; the reference parser uses a trie
instead (below, `KeySet`). Sorting the keys and comparing neighbours
(`keysDup`, a merge sort that counts its comparisons) reports a duplicate
exactly when the scan does
(`keysDup_eq_scanDup`, `keysDup_iff`: exactly when the keys aren't
distinct), in at most `n · (log₂ n + 2)` comparisons of two keys
(`keysDup_cost`; `msort_cost`: `n ≤ 2^k` keys sort in `n · k`).

**Linear time** (spec §7, plan phase P, design review S17 and C6), in
[`Haus/Linear/`](Haus/Linear) and
[`Haus/Stream/Cost.lean`](Haus/Stream/Cost.lean). Lean proofs say nothing
about time by themselves, so the cost model is explicit: the counting
functions return their steps next to their result (`PC`, a parser monad
with a step count, [`Linear/Monad.lean`](Haus/Linear/Monad.lean)). The
input is an array (a position, an error's position and skipping take one
step); a list function takes one step per element it visits; arithmetic one
step per operation. Steps are proven with a small Hoare-style calculus
(`Spec`, [`Linear/Spec.lean`](Haus/Linear/Spec.lean)).

| Theorem | Says |
|---|---|
| `parseC_eq` | `parseC`, the reference parser written with step counts, returns exactly what `parse` returns: values, errors and positions. Both keep a record's keys in a `KeySet`, a binary trie over the 21 bits of each code point, so a duplicate check takes `21 · n + 1` steps for a key of `n` characters, with no hashing and no `log` factor (`KeysOf`: the trie answers as a scan of the keys would; `KeySet.memC_cost`, `KeySet.insertC_cost`) |
| `parseC_cost` | On any input of `n` characters, valid or not, crafted or not, `parseC` takes at most `256 · n + 68` steps |
| `splitB_view`, `splitB_steps` | The stream reader with one buffer (`Buf`: offsets for the current value and the scan, the completed values dropped once per chunk, as Rust's reader since S17) finds the pieces of `split`, and takes at most `3 · n + 3 · p + 6` steps for `n` characters in `p` chunks: each character appended once, scanned once, moved at most once |
| `splitOld_view`, `splitOld_steps_vals`, `splitOld_not_linear` | The design before S17 (each value's bytes dropped as its comma is found) finds the same pieces, but `k` values `0,` in one chunk take at least `k · (k + 1)` steps, so no linear bound holds for it |
| `readCost_le` | The whole stream reader, scanning and parsing every piece: at most `259 · n + 3 · p + 75` steps |

**Bounded memory** (spec §7, "Memory", rule `limits.memory.stream-reader`),
in [`Haus/Stream/Memory.lean`](Haus/Stream/Memory.lean): `Buf.pushL` is
`Buf.push` that stops once the current value's text, counted as §7 counts it,
is over the value limit; the values found are handed out, the reader holds
its buffer.

| Theorem | Says |
|---|---|
| `readL_memory` | After any chunks, the buffer holds at most `maxValueLength + 3 + c` characters, `c` the longest chunk, whatever the stream's length; between chunks a reader that goes on holds at most `maxValueLength + 3` (the current value, a byte order mark, two characters of lookahead) |
| `stop_sound` | If after some chunks the current value is over the limit, then whatever follows, `readWith` gives the values of the pieces already found, then their first error or `value-too-long` at the start of the current value (`stopWith`): stopping there loses nothing. (A stream that starts with `#haus` gives `version-directive` instead, and what was read tells which it is: `startsLater_known`.) A spec change that needs more memory (not counting the text after the last comma when it holds no value, strict mode before the value limit, `value-too-long` placed elsewhere than the value's start) breaks it |
| `readL_correct` | The limited reader is `Buf.push` on a first part of the chunks: stopped as in `stop_sound`, or at a `#haus`, or it read them all and finishing gives `split` |

Not covered: the bindings' own code and constant factors (the benchmarks'
doubling tests are for that), and bit-level costs of big numbers (a hex
literal's conversion is quadratic in its digits, at most
`maxNumberLength`). Schema decoding (I7): `decode_linear` in
[`Linear/Decode.lean`](Haus/Linear/Decode.lean), at most
`costK env M k · inputSize v` steps, `M` the size of the largest type, for
leaf costs (float rounding, std/time checks) linear in their literal, which
are assumed, not counted.

Both directions are proven one file per part of the parser: numbers and
strings, whitespace and nested comments, byte strings, block strings, and
values, records, arrays, payloads and files together (they call each
other). Soundness goes by induction on the parser's fuel, completeness by
induction on the grammar's derivation; it also shows that the parser's fuel
is always enough. Only Lean's standard axioms are used
(`#print axioms parse_correct`).

The full plan, including the security properties, is in [`PLAN.md`](PLAN.md).

**About std/time:** its rules are written in the rule language, in the live
schema [`std/time.schema.haus`](../std/time.schema.haus), and the model
checks a string as a binding does: the rule engine loads that file
(`include_str`) and `Time.check ty s` runs the rule of `ty` on `ty(s)`
([`Haus/Time/Check.lean`](Haus/Time/Check.lean)); a rejection is still
`invalid-time`. `haus-ref --time`, the decoders and the JSON reader use it.
Every row of the rules table of [`std/time.md`](../std/time.md) is a
`#guard` test there, run through the engine. The rules are also written as
Lean definitions, `Valid`, in [`Haus/Time/Spec.lean`](Haus/Time/Spec.lean),
for the theorems below. That the engine on the file accepts exactly `Valid`
is not proven: the hand-written checker it replaced had that proof
(`check_iff`), which went with it; restating it for the engine would mean
proving what the file's patterns and conditions accept, through the engine's
own theorems (`load_run_iff` and the others below), and is not done. The
theorems below are about `Valid`; the pieces that read a valid string's value
(`Parts.lean`, with their lemmas in `PartsCorrect.lean`) were the checker's.
[`Haus/Time/Props.lean`](Haus/Time/Props.lean) proves what valid values
guarantee: a zone name looked up as a file under a directory stays inside
it (`ZoneName.lookup_eq`), and a duration's fields fit in 32 bits, 2⁵³
seconds and 10⁹ nanoseconds (`Duration.fits`, `Fraction.nanos_lt`).
[`Haus/Time/Calendar.lean`](Haus/Time/Calendar.lean) proves the calendar
right (`date_iff`): valid `Date` strings are exactly the days from 0000-01-01
to 9999-12-31, one string per day, checked against the standard day-count
formula, which doesn't use the month-length table the rules use.
[`Haus/Time/Spelling.lean`](Haus/Time/Spelling.lean) proves one spelling per
value: two valid strings of a type are the same value exactly when they
differ at most in trailing zeros of a fraction (and, for instants, in the
offset); `Date` and `YearMonth` have exactly one spelling. The offset zero
has two spellings, `Z` and `+00:00` (`offset_same_iff`, `instant_offset_zero`):
two `Instant`s are the same value (the same instant with the same offset)
exactly when they differ at most in trailing zeros and in that
(`instant_value_same_iff`). `-00:00` is no offset (`not_offset_minusZero`),
so no `Instant` ends in it (`not_instant_minusZero`).

**About the canonical form** (spec §12), in [`Haus/RoundTrip/`](Haus/RoundTrip):

| Theorem | Says |
|---|---|
| `parse_canonical` | The canonical form of a parsed value parses back to that value: nothing can break out of its quotes (E) |
| `canonical_eq_iff` | Two parsed values have the same canonical form exactly when they are equal (§2), so hashes are well defined (H) |
| `canonicalAll_eq_iff` | Two parsed files have the same `hashAll` text exactly when they hold equal values in the same order (H) |
| `NumberLit.normalize_fits`, `Bounded.num_fits` | Every number parsed within limits `L`, at any depth, has a canonical text (its normalized literal, always decimal) of at most `L.maxNumberLength` characters: what the hex digit limit of §7 is for |
| `canonical_eq_canonicalAll_iff` | A value's canonical form is the text of a list only for one equal value: `hash v = hashAll [v]`, and nothing else collides (H) |
| `hashText_eq`, `canonicalAll_prefix`, `read_canonicalAll` | Hashing value by value as a stream is read gives `hashAll` of the file; the values read so far give a prefix of the text (H) |

They hold for any limits. The canonical form writes every number as its
normalized literal, always in decimal, and that text is within the limits
the number was parsed with (`NumberLit.normalize_fits`, `Bounded.num_fits`):
a decimal literal only gets shorter, and a hex literal has at most
`maxHexDigits` hex digits (§7: the largest `h` with `16^h ≤ 10^(n−1)`,
`Limits.maxHexDigits_iff`; 829 for the default 1000), so its decimal form,
sign included, has at most `maxNumberLength` characters.

**About block strings** (spec §4, §11), in
[`Haus/Pretty/BlockString.lean`](Haus/Pretty/BlockString.lean).
`blockString ind s` is what the pretty layout writes for a string `s` at the
indent `ind`: each line after the indent, `\`, `\r`, `\"` before two more
quotes, `\u{…}` for controls, bidi controls and U+2028, U+2029, and the last
space or tab of a line as `\u{20}` or `\t`.

| Theorem | Says |
|---|---|
| `blockString_parses`, `parse_blockString` | It is a block string of the grammar with the value `s`, so the parser reads it as exactly `s`, for every string within the limit |
| `blockString_noTrailingBlank` | No line of it ends in a space or a tab |
| `trimLines_blockString`, `parse_trimLines_blockString` | Trimming the spaces and tabs at the end of every line, as editors do, leaves it unchanged, so it still parses to `s` |

**About the layouts** (spec §11), written from values without comments, in
[`Haus/Layout/`](Haus/Layout). `compact v` and `minimised v` write a value
on one line (`Tag { a: 1, b: [1, 2] }`, `Tag{a:1,b:[1,2]}`), `compactAll` and
`minimisedAll` a file or stream one value per line; `pretty o ind used v` and
`prettyAll o vs` write the pretty layout with the options `o` (indent, line
width). Told that the values are a stream (`compactAll vs true`,
`prettyAll { stream := true }`, spec §11), the file writers put a comma
after a single value too. Fields in the order given, numbers normalized,
bytes as lowercase hex, as when a binding serializes values. They hold for
any limits and any options, the stream option included:

| Theorem | Says |
|---|---|
| `minimised_eq_write`, `canonical_eq_minimised` | The minimised layout is `Canonical.write`: the canonical form is the minimised layout of the value in canonical order |
| `parse_compact`, `parse_minimised` | The compact and the minimised layout of a parsed value parse back to exactly that value, fields in the same order (L3) |
| `parse_compactAll`, `parse_minimisedAll` | A parsed file or stream in either layout parses back to the same values in the same order (L3) |
| `Val.line_noLF`, `compactAll_split`, `minimisedAll_split` | A value's compact or minimised layout holds no line feed, so a stream in either layout, split at its line feeds, is one line per value, each parsing alone to its value (L3, like NDJSON) |
| `parse_pretty` | The pretty layout of a parsed value parses back to exactly that value, at every indent and column, whichever way the width decides each payload (L5) |
| `parse_prettyAll` | A parsed file or stream in the pretty layout parses back to the same values in the same order (L5) |

**About the standard formatter** (spec §11), in
[`Haus/Layout/Format.lean`](Haus/Layout/Format.lean): `format L style o
input` reads the text into a concrete syntax tree (`read`: rejected exactly
when `Parser.parse` rejects it; the gaps between tokens keep their comments,
line breaks and blank lines, the leaves their spelling) and writes it in a
layout, as the bindings' formatters do, the rules the spec leaves open
included (`plans/zig-findings.md` F15–F20d; `#guard`s). `haus-ref
--format-suite` runs every check of `test-suite/format/README.md` with it
(all inputs and `options.cases.haus` pass), and it is the reference of the
format fuzzer (`haus-ref --format-batch`). Proven in
[`Layout/FormatRoundTrip.lean`](Haus/Layout/FormatRoundTrip.lean), for any
limits and options, `stream` included (a file is a stream: a comma after a
single item too, in every layout):

| Theorem | Says |
|---|---|
| `parse_format_pretty`, `parse_prettyFile` | When the formatter writes a document in the pretty layout (keeping comments, blank lines, spellings, block strings, and inline scalar arrays / flat payloads), the text parses to exactly the document's values, in the same order |
| `parse_format_compact`, `parse_format_minimised` | When the formatter writes a document in the compact or minimised layout, the text parses to exactly the document's values, in the same order (spellings kept, comments dropped) |
| `Node.pretty_val`, `Node.line_val` | Both the pretty layout (with comments and kept spellings) and the one-line layout of a tree are derived for its value wherever the value is derived (same depth) |

Three facts about the tree are checked by `read`, not proven of the tree
reader: its values are the parser's, each leaf's spelling read again alone
by the parser's reader for its kind gives its value, and each gap's comments
are valid and properly terminated (`File.gapsOk`). Not proven: idempotence
(PLAN.md L6).

The expected files of [`test-suite/format`](../../test-suite/format) are
written by the formatter, which keeps source spellings (`0xFF`, `1_000`,
`\u{41}`, blanks in byte strings), comments and blank lines; the writers here agree with
them byte for byte on every input without those (60 of 70 compact and
minimised files, 30 of 70 pretty files; PLAN.md L3, L5). The bindings'
value writers are fuzzed against them (`haus-ref --write-batch`, `node
fuzz/src/main.ts --format`, [`fuzz/README.md`](../../fuzz/README.md#formatters)).

**About streams** (spec §6), in [`Haus/Stream/`](Haus/Stream). The model in
[`Haus/Stream.lean`](Haus/Stream.lean) works like the readers of all three
bindings: a scanner finds the commas between top-level values (it tracks
brackets, strings and comments, and waits when a chunk ends before it can
decide), and each piece is parsed on its own.

| Theorem | Says |
|---|---|
| `read_chunks` | However the text is split into chunks, the reader returns the same values and the same error |
| `pieces_prefix` | A value returned after some of the chunks is never taken back: it is one of the final values |
| `read_correct` | The reader returns `vs` without an error exactly when `parse` accepts the whole text with `vs` |
| `read_error` | When `parse` rejects a text, the reader reports an error |

The value limit (§7) and strict mode (§6) are added on top
([`Stream/Limited.lean`](Haus/Stream/Limited.lean), `readWith`). A value's
characters are counted from the previous top-level comma (or the start,
after a byte order mark) up to the next one, the text after the last comma
included (`valueLengths`); the limit is checked on a value before it is
parsed, so the first error in the stream wins. The whole-text `parse` doesn't
apply it.

| Theorem | Says |
|---|---|
| `readWith_chunks` | However the text is split, the same values and error |
| `readWith_cases` | For any text, the reader gives what `read` gives, or stops with `text-too-long` or, in strict mode, `stream-truncated`, after some of `read`'s values |
| `readWith_valid` | For a text `parse` accepts: `text-too-long` exactly when some value's characters exceed the limit (`Fits`), else `stream-truncated` exactly when in strict mode a value follows the last top-level comma (`Terminated`), else no error; the values are the first values of the whole text, all of them without an error |
| `readWith_correct` | The reader returns `vs` without an error exactly when `parse` accepts the whole text with `vs`, every value fits, and in strict mode the stream is terminated |
| `readWith_eq_read` | Within the limit and not strict, it is `read` |
| `readWith_directive` | A stream that starts with `#haus` (after a byte order mark or none), with a limit of at least 4: no value and `version-directive` at the `#` of its first item, however long that is |

Not modelled: UTF-8 decoding and error positions.

**About schema decoding** (spec §15), in [`Haus/Schema/`](Haus/Schema).
`Ty` is a resolved type: built-in types, `Secret`, `Array`, `Map`, records
and variants (open or closed, every payload form), std/time types, and
named references into an environment, generic types applied. Attributes
(§14) are not part of it: a `Schema` keeps them in a table of their own,
which decoding never reads. `decode` recurses on the value, so it always
terminates; a reference that comes up again before any input is consumed
is an error. Floats are rounded and spelled exactly, with integer
arithmetic ([`Float.lean`](Haus/Schema/Float.lean)). All cases of
`test-suite/schema` pass.

| Theorem | Says |
|---|---|
| `decode_iff` | The decoder computes the rules of §15, written as an inductive relation (`Dec`, one rule per row of §15's tables): `decode env t v = .ok x ↔ Dec env t v x` |
| `decodeStream_error` | An error decoding a stream (`decodeStream`) is the error of one item, its place starting with the item's index (`$[3].price`, §15) |
| `decode_encode` | Decode, encode, decode is decode: when `t` accepts `v` as `x`, it accepts `encode x`, again as `x` |
| `encode_agree` | `encode x` is `v`, except for the fields an open record ignores, the spelling of floats and `-0` decoded as an integer (`Agree`) |
| `floatLaw` | The spelling of a decoded float (`Float64` or `Float32`) decodes to the same float |
| `secret_error` | An error inside a `Secret` is the same for every value: its place and type, nothing of the value |
| `Schema.decode_erase` | Attributes don't matter: decoding with the schema without its attributes is decoding with the schema (`rfl`) |

`floatLaw` ([`FloatLaw.lean`](Haus/Schema/FloatLaw.lean)) is what makes
the round trip hold for floats: rounding depends only on the value of the
fraction (`roundMag_cross`), a float rounds to itself (`roundMag_self`), so
the search for the shortest spelling always finds one within its 1100 tries
(`shortest_float`), and the text `layout` writes reads back as the digits
and exponent it was given (`decBody_layout`). Rounding and spelling also
matched JavaScript's `Number` and `toString` exactly on 20,000 random
literals.

**About schema files** (spec §14), in [`Haus/SchemaFile/`](Haus/SchemaFile).
A type as written is a term `Tm`: a parameter, a name applied to arguments,
or a record or variant node (a spread `...Name` is the name `Name` in it).
`parse` reads a schema file's text (with the data parser's comments,
strings and attribute values), `declare` and `check` apply the static rules
of §14, `Source.instances` finds the instances of generic types that the
definitions without parameters reach, `translate` turns each into a `Ty`
(spreads copied in), and guarded recursion (§9.9) is checked on the result
with the decoder's own `whnf`, and on every definition, used or not (a
generic one with `Any` for its parameters, `Source.templates`); `load` does
all of it, text to `Env`. Spread cycles are found at any depth
(`checkSpreadCycles`: the definitions a definition's spreads, and the names
they stand for, need built first, without fuel). A package or file import is
checked as the bindings check it (`checkModule`: `unknown-module` with the
package model's `isPackageName`, `import-version`) and is then
`import-unavailable`: resolving it (finding the package and bringing its
definitions in) is `Haus.Packages`'s, and not wired into `load`. All cases
of `test-suite/schema` pass with it, and every schema file in
`test-suite/schema/invalid` is rejected with its code.

| Theorem | Says |
|---|---|
| `Source.reach_finite` (I6) | In a file without an expansive cycle (§9.10: `GrowthOk`, no expanding edge of the parameter graph on a cycle), the instances reachable from any types `ts` are at most `instBound F ts`, a number computed from the file and `ts` |
| `check_finite` (I6) | The same for every file `check` accepts: its rule for §9.10 (`checkGrowth`) holds exactly when `GrowthOk` does (`checkGrowth_iff`, through `iterReach_complete`/`iterReach_sound`: the checker's rounds find exactly the parameters a parameter leads to) |
| `Source.infinite_of_expansive`, `Source.growthOk_iff_finite`, `checkGrowth_iff_finite` (I6) | The converse: in a file `declare` and `checkParams` accept (`WellFormed`), an expanding edge on a cycle makes a type without parameters (`A Int … Int`) reach infinitely many instances; so §9.10 holds exactly when every type reaches finitely many, and `checkGrowth` decides it |
| `wellFormed_of_declare`, `check_wellFormed`, `load_wellFormed`, `declare_checkGrowth_iff_finite` | `WellFormed` is what `declare` and `checkParams` check (names found, parameters distinct, bodies using their own), proven, not assumed: so §9.10's check passes exactly when every type reaches finitely many instances, for every file `declare` and `checkParams` accept |
| `doubling_infinite`, `doubling_checks_without_growth`, `doubling_rejected` | §9.10's example (`type A a = < X (B (P a a)) \| Done >`, `type B a = < Y (A (P a a)) \| Stop >`) passes every other rule, reaches infinitely many instances, and is rejected by §9.10's rule |
| `Source.instances_reach`, `Source.instances_some` | What the reference computes is exactly the reachable instances; for a checked file it returns whenever `instBound` is within the bindings' limit |
| `load_decode` (I4) | For every schema file `load` accepts and every name in it, decoding any value never fails with `unknown-type` or `unguarded-recursion`; `whnf_ok`: following names succeeds on every closed type within `env.fuel` steps |

**About codecs and rules** (spec §13.4, [`packages.md`](../packages.md) §6). A codec
([`Schema/Codec.lean`](Haus/Schema/Codec.lean)) reads the value the type's
schema decoded into a host type, or rejects it, and writes a host value
back as a decoded value for the schema's encoder; a package's rule is a check, a
codec that keeps the decoded value (`Codec.check`). The laws of §13.4 are
proven once, for every codec that keeps the value (`Codec.Keeps`, which
every check does):

| Theorem | Says |
|---|---|
| `Codec.decode_ok`, `Codec.decode_schema` | It accepts only what the schema accepts: exactly what it reads from a value the schema decoded |
| `Codec.decode_error` | It rejects more, never fewer: what the schema rejects, it rejects with the schema's error |
| `Codec.decode_encode` | Decode, encode, decode is decode, from the schema's `decode_encode` |
| `Codec.decoded`, `Codec.dec` | What it decodes is the value the schema decoded (and so follows the rules of §15) |
| `Codec.encode_eq`, `Codec.encode_equiv`, `Codec.encode_agree` | Encoding through it writes what the schema's encoding of the decoded value writes: equal (§2), the same canonical form and hash, and the input except where §15 says |
| `Codec.same_value` | Two codecs that both accept a value agree on what it is; they differ only in what they accept |
| `Codec.decode_encode_of` | A codec whose host type keeps less (a `Date` for an `Instant`) still has decode, encode, decode, when what it writes is a value of the type that reads back as the same host value |
| `Codec.decodeWithRule_rule_before_codec`, `Codec.decodeWithRule_codec_cannot_override_rule`, `Codec.decodeWithRule_rule_isolation`, `Codec.decodeWithRule_encode`, `Codec.decodeWithRule_same_value` | Rule + application codec composition (`decodeWithRule`, `Codec.compose`): schema runs first, then package rule (`rule-rejected`), then application codec (`codec-rejected`); no application codec can override a rule rejection; two codecs over the same rule reject the exact same values with `rule-rejected`; value-preserving composition round-trips and preserves decoded/encoded values |
| `Codec.decodeWithRuleSecret_error`, `Codec.decodeWithRuleSecret_schema_error`, `Codec.decodeWithRuleSecret_rule_rejected`, `Codec.decodeWithRuleSecret_codec_rejected`, `Codec.decodeWithRuleSecret_indistinguishable`, `Codec.decodeWithRuleSecret_at_path`, `Codec.encodeWith_no_secret_leak_codec` | `Secret` redaction with rules and codecs (§13.4, §15): decoding under `Secret` collapses schema error, `rule-rejected`, and `codec-rejected` alike into `invalid-secret` at the secret path with no leak of the underlying error or value, and value-preserving codecs cannot smuggle secrets past `encodeWith` |

The official packages' rules (`@haus-fmt/money`, `@haus-fmt/geo`, `@haus-fmt/net`) and
std/uuid's are written in the rule language in their schemas, like
std/time's. The model has no Lean code of its own for them: the rule engine
loads the live files, and [`Haus/RuleLang/Tests.lean`](Haus/RuleLang/Tests.lean)
checks that each loads and that every `ok` and `bad` example of its rules
holds, decoded with every rule (`checkValueWhole`); the rules suite
(`test-suite/rules/`) runs them through `haus-rulelang`. Until packages 0.3
they were Lean definitions with checkers proven to compute them
(`Money.check_iff`, `Geo.check_iff`, `Uuid.check_iff`), codecs with the laws
above (`codec_decode`, `codec_keeps`, `codec_decode_encode`), one spelling
per UUID (`Uuid.one_spelling`) and a runner of their test vectors
(`haus-rules`); those went with the rules they were about.

**About schema evolution and versioning** (spec §10, §13.2, §13.3,
`rules.md` §11), in [`Haus/Schema/Evolution.lean`](Haus/Schema/Evolution.lean)
and [`Haus/Version.lean`](Haus/Version.lean). Reusing `Env.Minor`, `MinorTy`,
and `Older` from [`Haus/Json/Evolution.lean`](Haus/Json/Evolution.lean), the
same minor-compatibility relation covers both haus decoding and schema-based
JSON:

| Theorem | Says |
|---|---|
| `older_decodes_newer`, `older_decodes_newer_name` | Newer data, older reader (§13.3): when `env.Minor env'` and `decode env' t' v = .ok x'`, `decode env t v = .ok y` with `Older x' y` (new optional fields ignored, new variant tags decoded to `Typed.unknown`) |
| `newer_decodes_older`, `newer_decodes_older_name` | Older data, newer reader (§13.3, `packages.versions.unlisted-reserved`): when `env.Minor env'`, `decode env t v = .ok x`, and `ListedOnly env t v`, `decode env' t' v = .ok x` with the exact same decoded value (`newer_decodes_older_needs_listedOnly` witnesses necessity of `ListedOnly`) |
| `major_add_required_maybe_field`, `major_add_field_closed_record`, `major_add_tag_closed_variant`, `major_open_to_closed_record`, `major_open_to_closed_variant`, `major_closed_to_open_record`, `major_closed_to_open_variant`, `major_optional_to_required`, `major_required_to_optional`, `major_remove_required_field`, `major_remove_optional_field`, `major_remove_tag_closed`, `major_remove_tag_open`, `major_change_field_type`, `major_change_tag_payload` | Tightness of §13.3's Major column: concrete witnesses showing each major change breaks compatibility |
| `checkMinor_sound`, `classifyBump_minor_sound`, `classifyPackageBump_minor_sound` | Verified, decidable SemVer checker (`checkMinor`, `classifyBump`, plus conservative `classifyRuleChange` ignoring `by`, `otherwise` messages, and examples while treating rule-logic changes as `.major` per `rules.md` §11): passing implies `old.Minor new` |
| `Limits.Le.maxHexDigits`, `Grammar.Val.monoLimits`, `Grammar.File.monoLimits`, `Parser.parse_mono_limits`, `Limits.Le.keeps_parse` | Widening default limits (`Limits.Le L L'`, including derived `maxHexDigits`) preserves grammar derivations (`NumberLit`, `BasicString`, `BlockString`, `Key`, `Val`, `Items`, `Fields`, `Record`, `FileItems`, `File`) and `Parser.parse` (satisfying the `parse` obligation of `Extends`) |
| `ExtendsExcept.of_extends`, `ExtendsExcept.to_extends`, `ExtendsExcept.iff_extends`, `ExtendsExcept.refl`, `ExtendsExcept.trans`, `ExtendsExcept.mono` | Audited security & spec-bug carve-out (§10): `ExtendsExcept Bad old new` agrees with `Extends` outside `Bad`, reduces to `Extends` when `Bad = False`, and composes carve-outs by disjunction `B1 ∨ B2` |
| `extends_new_edition` | Extending `schema` only where `old.schema` returns `none` (e.g. `#haus 2` schema editions rejected with `version-directive` by `SchemaFile.parse`, or `import std/time@2`) preserves `Extends` unconditionally |

**About JSON** (spec §16), in [`Haus/Json/`](Haus/Json). JSON is modelled
as data (`JSON`): numbers keep their text, and `JSON.Equiv` compares as §16
does, member order ignored and numbers by text. A strict reader for JSON text
(I-JSON, the limits, a leading byte order mark, JSON Lines) reads back what
the compact writer writes, for exactly the JSON the reader returns; the
writer escapes every control character, bidi control and U+2028, U+2029. An
error in the text has a line and a column (§8, `JSON.Error.place`), in JSON
Lines the stream's; `haus-ref --limits-batch` prints them after the path
(`$:1:4`), so the fuzzer compares them with the bindings'. An error in what
the JSON says (`haus-json-form`, a value over a limit) has a path only. Three forms sit
on it: the JSON import (`JSON.toValue`, `readImport`), self-describing JSON
(`selfDescribing`, the value without the envelope, as in `Any`; `hausJson`,
the envelope `{"_haus": 1, "_value": …}` around it; `readHausJson`, which
also rejects raw DEL, C1 and bidi controls), and schema-based JSON
(`toJson`, `fromJson`, `readJson`). All cases of `test-suite/json` pass,
and every `valid/NAME.jsonl` reads back as its file's values, one envelope
per line. A value is *well formed* (`Value.wf`) when its numbers are
normalized literals and its tags are tags, as every parsed value is
(`parse_wf`).

| Theorem | Says |
|---|---|
| `hausJson_read_write`, `fromHausJson_hausJson` | Reading the self-describing JSON of a well-formed value gives the value back (§16.2); `selfDescribing_read_write`, `fromSelfDescribing_selfDescribing` without the envelope |
| `hausJson_unique`, `selfDescribing_unique` | Every JSON the self-describing reader accepts is, as data, the self-describing JSON of the value it reads |
| `hausJson_equiv_iff`, `selfDescribing_equiv_iff` | Two values have the same self-describing JSON, as data, exactly when they are equal (§2); for every value |
| `fromHausJson_wf`, `fromSelfDescribing_wf` | What the self-describing reader returns is well formed |
| `schemaBased_round_trip` | If `decode env t v = .ok x` (`v` well formed) and `toJson env t x = .ok j`, then `fromJson env t j = .ok x` (§16.3) |
| `schemaBased_injective` | Two values decoded with `t` (from well-formed values) with the same schema-based JSON are the same |
| `toJson_error` | Writing a decoded value fails only for a record payload with a field named `_tag` or `_args` (§16.3) |
| `record_case_named`, `record_case_ref` | Naming a record changes nothing (§15, design review B7): in a variant, the case `Tag T` with `T` a record through names (in parentheses, `type Disc = { … }`, an alias chain, an applied generic's instance) and `Tag { … }` written in place decode the same haus text, write the same schema-based JSON and read the same JSON, for every value and every fuel of the `Maybe` chains |
| `positional_one_toJson`, `positional_one_fromJson`, `result_ok_toJson`, `result_ok_fromJson` | A type parameter never makes a record case: one positional argument, `Ok a` of `Result` included, is written as `{"_tag": …, "value": J}` and read from `value` alone, `J` the argument's own JSON, whatever its type (`Case.resolve_positional`) |
| `parse_error_within`, `parseText_error_within` | Every error of the JSON text reader has a place in the text or at its end (§8, [`Json/Places.lean`](Haus/Json/Places.lean)) |
| `base64_decode_encode`, `base64_encode_decode` | Base64 reads back, and only canonical base64 is read |
| `hex_decode_encode`, `hex_encode_decode` | The same for lowercase hex (self-describing `_bytes`) |
| `normalizeNumber_normal` | A normalized literal normalizes to itself, so a `Decimal` reads back unchanged |
| `parse_wf`, `hausJson_parsed`, `schemaBased_parsed` | Every value the parser returns is well formed, so both round trips hold for every value of every haus text |
| `JSON.parse_write`, `JSON.parse_sound`, `JSON.parse_write_iff` | `JSON.parse L (JSON.write j) = .ok j` exactly when `j` is well formed (`JSON.WellFormed`: number tokens, no duplicate member names) and within the limits (`JSON.Fits`), and its text within the text limit (§16) |
| `JSON.parseText_too_long`, `JSON.parseText_length` | JSON text is counted before it is parsed: one over the text limit is `text-too-long`, whatever it holds |
| `JSON.overLimit_none` | `JSON.overLimit` finds what a value read from JSON has over the limits, with its code and its place in the JSON (§16.3); it finds nothing exactly when the depth and every number are within them |
| `numberPrefix_eq_fast` (Json/NumberPrefix) | The longest JSON number that a wrong number starts with, which decides its error code, is found by reading it once |
| `JSON.parseLines_writeLines`, `JSON.parseLines_sound` | The same for JSON Lines: the compact writer writes nothing below U+0020 (`JSON.write_chars`), so each value is one line |
| `JSON.write_clean` | The writer writes no control character (C0, DEL, C1), no bidi control and no U+2028, U+2029 raw: it escapes them all (§16). The strict reader rejects only the first two raw (`strictRejects`) |
| `JSON.hausJson_wellFormed`, `toJson_wellFormed` | The self-describing and the schema-based JSON of a value without duplicate keys are well formed: number tokens (`spell_json`: a float's spelling is a JSON number), distinct member names |
| `JSON.hausJson_fits`, `toJson_fits` | The self-describing and the schema-based JSON of a value within the haus limits (`Value.fits`) are within the JSON limits (`JSON.Fits`; nesting `4 · maxDepth + 2` with the envelope, `4 · maxDepth + 1` without), when the limits leave room for the forms' member names and numbers (`SelfDescribingOk`, `SchemaBasedOk`: true of the defaults) |
| `JSON.readHausJson_writeHausJson`, `readJson_write`, `hausJson_text_parsed`, `schemaBased_text_parsed` | The self-describing and schema-based round trips through JSON text, for a value without duplicate keys within the limits, whose text is within the reader's text limit; `readHausJson_writeHausJson_raised` and `readJson_write_raised`: for a text of any length, with the limit raised to it |
| `JSON.readHausJsonLines_writeHausJsonLines`, `hausJsonLines_text_parsed` | The same for self-describing JSON Lines, one envelope per line: a parsed file's values read back from them |
| `older_reads_newer`, `older_reads_newer_name`, `older_reads_newer_parsed` | An older reader accepts a newer writer (§13.3, §16.3): when `env'` is a later minor version of `env` (`Env.Minor`) and `t'` the newer version of `t` (`MinorTy`), the older reader reads the newer writer's schema-based JSON of every value `t'` decodes (well formed, no duplicate keys: every parsed value) without an error, as the value with each case the older schema doesn't list read as an unknown value and each field it doesn't list left out (`Older`); for every fuel `F` of the `Maybe` chains, the same on both sides |
| `JSON.toValue_uniqueKeys`, `JSON.readImport_uniqueKeys` | What the JSON import returns has no duplicate keys (`UniqueKeys`), as `parse_uniqueKeys` says of the haus parser |
| `JSON.fromSelfDescribing_uniqueKeys`, `JSON.fromHausJson_uniqueKeys`, `JSON.readHausJson_uniqueKeys`, `JSON.readHausJsonLines_uniqueKeys` | The same for the self-describing reader, without and with the envelope, from text and from JSON Lines |
| `json_paths_agree` | A value's self-describing JSON read back and decoded with `t` gives what its schema-based JSON read with `t` gives |
| `toJson_eq`, `fromJson_eq`, `toJsonF_fuel`, `fromJsonF_fuel`, `chainNull_fuel` | `nullFuel` is enough for every chain of `Maybe`s: from `env.fuel` on, the fuel changes nothing, and `toJson`/`fromJson` are `toJsonF`/`fromJsonF` at any such fuel (`toJson` for a value with the fields its type lists, as every decoded one: `decode_listed`) |
| `record_case_named_json`, `older_reads_newer_json` | J11 and J9 for `toJson` and `fromJson` themselves, each type and schema with its own `nullFuel` |

A case is a record case when it is written `Tag { … }` or when its one
argument, written as a name or in parentheses, is a record through
references (`Case.resolve`, `recordOf?`); `caseOf?` returns the resolved
case, so decoding, the rules and both JSON directions see record cases only
as `Tag { … }`, and the round trip covers record cases written by name.
`record_case_named` holds for each fuel, and `record_case_named_json` for
`toJson` and `fromJson` themselves, whose fuel (`nullFuel`) counts the two
types differently. [`Json/RecordCases.lean`](Haus/Json/RecordCases.lean) has
the theorems.

The schema-based round trip goes by induction on the rules of decoding (`Dec`),
with `floatLaw` for floats. A `Maybe` writes `None` as `null` only when its
argument's JSON can't be `null` (`nullArg?_next`, `toJsonC_null`), whatever
the rule for cycles of `Maybe`s decides, so `null` is never ambiguous.
`#print axioms` shows only `propext`, `Classical.choice` and `Quot.sound`.

**A newer writer, an older reader** (§13.3), in
[`Json/Evolution.lean`](Haus/Json/Evolution.lean). `Env.Minor env env'`
is §13.3's minor version: every type of `env` is defined in `env'` as the old
definition with new optional fields in open records (`MinorFields.add`) and
new tags, of any payload, in open variants (`MinorCases.add`), anywhere
inside, and `env'` may define new types. A new field key or tag is not one
the record or variant already has after it; a new tag is a tag. A
`closed < None | Some a >` (the prelude's `Maybe`) keeps its argument as it
is written (a name in it may change). `older_reads_newer` goes by induction
on the newer decoding, like the round trip; the two schemas follow the same
names (`whnf_minor`, `recordOf?_minor`), take the same `Bool`
(`boolTy_minor`), the same origins and the same cases and fields
(`caseOf?_minor`, `find_minorFields`), and write `null` for the same
`Maybe`s (`nullArg?_minor`). Each schema follows names with its own fuel,
`env.fuel`, which grows with the number of definitions; it is enough for
every name chain ([`Json/Fuel.lean`](Haus/Json/Fuel.lean): `whnfNames_nodup`,
a chain that ends visits each name once, so `whnf_enough`), so more fuel
gives the same results (`whnf_fuel`, `recordOf?_fuel`, `lastRef_fuel`,
`reachesBool_fuel`). Types are compared structurally (`Ty.beq`, lawful);
the derived `BEq` was a `partial` function nothing could be proven about.
The theorem is stated for one fuel `F` of the `Maybe` chains on both sides;
`older_reads_newer_json` states it for `toJson` and `fromJson`, each schema
with its own `nullFuel`. Not modelled: a `Maybe`'s argument written in place
(`Maybe < A | B >`, rather than a name) can't grow.

**The chains of `Maybe`s** (J9, J11), in
[`Json/NullFuel.lean`](Haus/Json/NullFuel.lean). After its first link, a
chain goes on only at the body of a definition of the prelude's `Maybe`
(`links_mem`; a type written in place inside one is the schema's own,
`origin`), so it meets at most `env.fuel` links that go on; for any function
with such a bound, a chain ends at the same place from that many steps on
(`endOf_stable`, by pigeonholes). So `chainNull_fuel`, `nullArg?_fuel`; the
JSON functions see the fuel only through `nullArg?` (`toJson_congr`,
`fromJson_congr`, by their functional induction), so `toJsonF_fuel`,
`fromJsonF_fuel`; and `nullFuel env t ≥ env.fuel` (`fuel_le_nullFuel`), so
`toJson_eq`, `fromJson_eq`: `toJson` and `fromJson` are `toJsonF` and
`fromJsonF` at every fuel from `env.fuel` on.

**About versions** (spec §10), in [`Haus/Version.lean`](Haus/Version.lean).
A `Version` is what a version fixes: its default limits (§7, the stream
value limit too), its catalogue of error codes and the codes it fixes for
texts with one mistake (§17), its files (values, or an error's code), its
canonical form and what `hash` and `hashAll` hash (§12), its built-in types
and schema files, each type with its decoder and its schema-based JSON
(§16.3), its self-describing JSON and JSON import (§16.1, §16.2), and its
compact and minimised layouts (§11).
Everything is written on haus values and texts, with codes by name, so
versions with different host types and catalogues compare. `Extends old
new` says: every text `old` accepts, `new` accepts with the same values; on
what `old` can express, the canonical form, the hash, the self-describing
JSON, and every built-in type and type of a schema `old` accepts (decoding
and schema-based JSON) are the same; each JSON reader reads what the old one
reads, alike; the default limits only grow; no code leaves the catalogue;
a text whose code `old` fixes keeps it, unless it has become valid; and the
compact and minimised layouts write what `old` can express as `old` does
(the pretty layout may change, §10).
Proven: `Extends.refl`, `Extends.trans`, `Extends.expresses`,
`Extends.hash`, `Extends.hashAll_parse`, `Extends.readHausJson_write` and
`current_extends_self`; for this version, `current_hash` (`hash` hashes the
canonical form) and `current_parse_code` (every code its parser reports is
in its catalogue). Each release will prove that it extends the one before.

Codes are compared only where §17 fixes them, for a text with one mistake
(the suite's error cases, `fixed`): with several mistakes, a larger limit or
new syntax can legitimately change which one is found first. The decoders'
and JSON readers' error codes are not compared, only what they accept.

**About package resolution** (spec §13.3), in
[`Haus/Packages/`](Haus/Packages). A file tree with directories, regular
files, symbolic links and other files (`Fs.lean`), and the reference
resolver on it (`Resolve.lean`), which reads files only through one function
that records them; `haus-ref --packages` runs the package suite with it. On
it: the packages a run makes have distinct names, and on success they are
the result (`one_package_per_name`, `resolveIn_ok`); a copy is one package
with another only if its `package.haus`, `schema.haus` and imports are the
same (`addClass_same`); and type ids `@org/name@N#Type` are injective
(`typeId_injective`). A relative import follows no link: its names are
walked down from the importer's real directory (`walkNames`), and its checks
come in the order of §13.3 (`fileTarget`, `inPackage`, `resolveImport`); a
message about one shows it as written (cut at 40 characters) and then the
path it resolves to from the root, never cut (`importShown`, `../…` above the
root). The limits come before the work they guard: a schema file is counted
(256; no standard module is one) before it is opened, a text (16 MiB
together) when its size is known and before it is read, a directory's entries
(1,048,576 together) when it is listed; what is built in counts nothing
(`count`, `openFile`, `listDir`), and a folder's subdirectory isn't skipped
after one (`endIfRefused`). The tree has no permissions (`Tree.listable` holds of every
directory), so the suite's cases with a `Mode` entry are not run.

The entry file (§13.3, "Identity"): after the root option, the names on its
path from the root must be path names as an import spells them
(`entryNameFault`, checked in `baseRes`: `import-not-found` before it is
read). A relative import that reaches a file with the entry file's id,
`order.schema.haus` beside an entry file `order`, is an `import-cycle` once
the file is found, before it is read (`isEntry`). A package's `schema.haus` as the entry file (its directory lists
`package.haus`, `entryPkgDir`) is loaded as that package's copy
(`entryTarget`): its manifest is read, it imports no files, and it is one of
the schema's packages, given by its directory (`withEntry`): a copy of its
name in a folder is replaced by it, and one given by its directory must be
byte for byte the same (`checkEntryCopies`, else `duplicate-package`).
Messages name it by its directory's path from the root's parent
(`entryShown`). This step only reads a package's own files and leaves the
loading state alone (`entryTarget_spec`, `entryTarget_at`, `NI.entryTarget`,
`Keeps.entryTarget`), so the theorems below cover it; with folders, both runs
get the same target and still wider packages (`EntryRes.wider`).

The resolver sees the tree only through `look`, which tells kinds, names,
links and real paths but never a file's bytes, and `openFile`, which records
each file it opens (`openSized`) and counts it before it reads it. Properties of whole runs are proven a function at a
time, with Hoare-style triples for the resolver's monad (`Run.lean`) and
`load` by induction on its fuel:

| Theorem | Says |
|---|---|
| `reads_allowed` | Every file a run opens is a package's own `package.haus` or `schema.haus` (a regular file directly in a directory with a `package.haus`, never through a link), or a regular file whose real path ends in `.schema.haus` (or the root): a build reads no other file (R7, P1) |
| `resolveIn_same`, `resolveIn_other_files` | Two trees that differ only in the bytes of files the run doesn't open give the same result, message and reads; so changing a file outside the read set changes nothing (R7, P2) |
| `reads_nodup`, `reads_length_le` | Each file is opened at most once, so at most as many as the tree has (R4) |
| `count_le`, `openFile_spec` | At most `Limits.files` schema files, the root included; the bytes of a file opened are within its limit, or the run fails before using them (R4) |
| `texts_le`, `entries_le`, `runIn_sums` | Whatever the outcome, the texts read have at most `Limits.texts` bytes together (16 MiB), and the directories listed at most `Limits.dirEntries` entries (1,048,576), each counted once, with its own size (R4; `Together.lean`) |
| `lookups_le`, `lookups_le_files` | The searches for a package are at most the imports of the files loaded: files × the most imports in one file (R4) |
| `candidates_from`, `candidates_tree_indep` | A package found for `@org/name` is one given explicitly with that name, in a folder only when none is given by its directory; finding it looks at no file or directory (R5) |
| `runIn_closed`, `classes_topo` | In every state of every run, a package imports only packages made before it, and every copy loaded names a package made: the packages reached and their imports form a graph without cycles, made imports first (a step of R3, `Closed.lean`) |
| `resolveIn_walk`, `resolveIn_walk_error` | The result doesn't depend on the order the imports of each file are walked in (`Walk`): a run that succeeds succeeds in every order with the same packages, one that fails fails in every order (R3, F4; the error code may differ; `Walk.lean`) |
| `load_good`, `load_sim` | A successful run's finished targets pass their checks as properties of the tree and import only targets finished before them (`Done.lean`); a run in another order stays below such a state and never fails (R3, `Walk.lean`) |
| `load_cnt`, `CntE.not_refused` | What a run counts is what the targets it starts say (`foot`, a property of the tree), all of it for those it finishes; so a run that starts only what a successful run finished is within the limits of all files together too, in any order (R3, `Together.lean`) |
| `one_id_one_file` | Two different files outside packages that a successful run loads, the entry file and what relative imports reach, never have the same id (`fileId`), in a tree whose names are not empty and have no `/` (`Tree.Named`, `Ids.lean`) |
| `resolveIn_addFolders`, `resolveIn_folders` | Adding folders of packages never turns a successful result into a different one: the same packages, or an error; for any settings with more folders and everything else the same (`MoreFolders`), in any walk orders (R6, F2; `Folders.lean`) |
| `givenPackages_ok`, `load_reach`, `load_wider` | The packages given are exactly those of the directories and folders given; every target a run finishes is reached from the root; two successful loads, the second with more packages in folders (`Wider`: the same packages given by directory), make the same packages (R6) |

**The package layer's compile** ([`packages.md`](../packages.md) §3, §4,
§6), in [`Packages/Compile.lean`](Haus/Packages/Compile.lean), runs on top
of the resolver, which it doesn't change, so the theorems above hold as they
are. `compile tree config root`: first the packages given are compared
(`checkGiven`): two with one name must be byte for byte the same, and one
with an official package's name the built-in one, else `duplicate-package`,
imported or not; the built-in packages
([`Packages/Official.lean`](Haus/Packages/Official.lean), the files of
`extensions/` read with `include_str`) are written into the tree and given
by their directory; then `resolveIn`; then, on success, every package
reached (`checkPackage`): a manifest with the field `rules` (packages.md
0.2's) is `package-manifest`, and the rules in its `schema.haus` must load
with the rule engine (`rule-invalid`, `rule-too-large`, `schema-syntax`),
the engine knowing the types of the packages and standard modules the file
imports (`importedTypes`). The engine checks a rule's examples against the
type's shape and doesn't run them. `haus-ref --packages` runs `cases.haus`
and `rules.haus` with it. Nothing about it is proven yet. The application's
own schema files are read only for their imports here: whether their rules
load is the schema-file checker's matter, and `Haus.SchemaFile` doesn't
read rules (nor `std/uuid`) yet.

With two mistakes in one schema, the error reported does depend on the
order (`Order.lean`); the spec doesn't say which one is reported, and R3 is
about success, failure and the packages. R6 is about two successful runs: a
folder can turn a success into an error (a second copy of a package with
other files is `duplicate-package`), as intended.

## The rule language: what is proven (phases 2 to 5)

Proofs about the rule language's model (`Haus/RuleLang/`, design draft 3),
in [`Haus/RuleLang/Proofs/`](Haus/RuleLang/Proofs), imported by
`Haus.RuleLang.Proofs` and built with the library. No `sorry`, no axiom
beyond Lean's own (`propext`, `Classical.choice`, `Quot.sound`). A pattern
is a `Core`; `e.numbered` is it with its positions numbered from 0, as
`e.auto` reads it (ambiguity is defined on positions numbered once).

| Theorem | Says | Hypotheses |
|---|---|---|
| `reads_iff_path` (Glushkov) | The event lists a pattern reads (`Reads`) are exactly the paths of Glushkov's sets, tags included: `first`, `follow`, `last` and the empty readings match the meaning | positions numbered once; position `i` reads `σ i`; no tag inside a repetition |
| `reads_iff_auto`, `accepts_numbered` (Auto) | The stored automaton (`groupFollow`, the `last` table, the sets) has Glushkov's edges, so its paths are the readings of `e.numbered`; numbering changes no accepted text | no tag inside a repetition |
| `run_ne_none_iff` (Match) | `e.auto.run tags w ≠ none ↔ Accepts e w`: one-pass matching is sound and complete, for any `tags` | no tag inside a repetition |
| `run_captures` (Captures) | If `Unambiguous e.numbered` and `run` returns `cs`, then `cs = capsOf tags u` for every reading `u` of `w`: the captures are those of the one reading | no tag inside a repetition; tags distinct and below `tags` |
| `ambiguous_eq_false_iff` (Ambiguity) | `e.auto.ambiguous = false ↔ Unambiguous e.numbered`: the check decides the draft's definition, tags included (named-pattern markers and inner captures are tags) | no tag inside a repetition; every range of every set starts at a character and is written low to high (`Core.SetsOk`) |
| `ambiguous_iff_reach`, `reach_iff_twoPaths` (Search) | The worklist search visits exactly the reachable pair states, its fuel never runs out, and a reachable state ends two ways exactly when two different paths read one text | edges lead to positions in range; `pairStep` steps on shared characters |
| `pairStep_iff_spec`, `mem_meetingPairs` (MeetingPairs) | `pairStep` and `pairStepSpec` give the same pair states (as sets); the interval join lists exactly the index pairs whose sets meet | ranges written low to high |
| `ambiguous_eq_ambiguousFast` (AmbiguityFast) | `ambiguousFast`, the check the compiled code runs (the same pair search, stepping with a table of which positions' sets meet, built once), returns what `ambiguous` returns | — |
| `ivOf_sound`, `ivOf_fits`, `intsFit` (Intervals) | When `ivOf` accepts an expression, every integer `evalExpr` computes lies in the computed interval, the interval fits 64 bits, and so every intermediate integer, at every node and inside called functions, fits a signed 64-bit integer | the expression is kinded (`HasKind`: the step-3 rules the claim needs); each integer name's value lies in its interval (captures in their ranges, arguments in their types); the functions `evalExpr` calls are those `ivOf` reads (`AgreeFns`) |
| `ivOf_mod`, `ivOf_len`, `ofType_fits`, `const_fits` | `a mod k` is `0..k−1` and `len` is `0..16 Mi`, whatever the operand; argument types and capture range ends fit 64 bits | — |
| `evalExpr_stable` (Fuel) | If evaluating an expression with fuel `n` never runs out (`Enough`), every larger fuel gives the same value: a condition's meaning doesn't depend on the fuel once it suffices | — |
| `step_live`, `runCost_le`, `auto_runCost_le` (Cost) | After every step the live entries have distinct states in range (one per position); `run` costs at most `(|w|+1)·(positions+1)·(d+1)` units in a step-count model (one per live entry and per edge followed), `d` the edges out of a state | edges in range (always true of `e.auto`) |

Definition change made for the proofs: `meetingPairs` sorts with
`List.mergeSort` instead of `Array.qsort` (core has lemmas for the first,
none for the second). Its output is the same list (a sorted, deduplicated
list of the same pairs; compared on 20,000 random inputs), the build-time
checks pass and the engine check (`--engine 1 3000`) agrees.

Faster code, proven equal (2026-12-04). Where a definition the proofs read
takes time quadratic in the rules file, the compiled code runs a faster
function proven equal to it for every input, through Lean's `@[csimp]`; the
proofs still read the first:

| Definition | Compiled as | Why it was slow |
|---|---|---|
| `Parser.ws`, `Parser.basicString` | `wsFast`, `basicStringFast` (`ws_eq_wsFast`, `basicString_eq_basicStringFast`) | counted the rest of the input for their fuel at every token |
| `loadClass` | `loadClassFast` (`loadClass_eq_fast`) | copied the set so far at each item |
| `undefinedOf` | `undefinedOfFast` (`undefinedOf_eq_fast`) | added up the names of every type for its fuel, at each type |
| `loadDefs` | `loadDefsFast` (`loadDefs_eq_fast`) | copied the list of types so far and looked through the names so far, at each definition |
| `Auto.step` | `stepFast` (`step_eq_stepFast`) | looked through the states reached so far for each edge |
| `Auto.ambiguous` | `ambiguousFast` (`ambiguous_eq_ambiguousFast`) | sorted both states' ranges for every pair state |
| `Core.auto` | `autoFast` (`auto_eq_autoFast`, [AutoFast](Haus/RuleLang/Proofs/AutoFast.lean)) | kept every repeat in the `after` lists (127 stars around 256 alternatives: 8 million edges for `groupFollow`), computed `after` lists for parts without positions, copied `first`/`last` through `""` parts; the fast pass cuts each `after` list to its first occurrences with a hash set (`groupFollow` keeps first occurrences per source, `groupFollow_congr`, `flwF_spec`) |
| `Auto.maskedC`, `Auto.masked` | `maskedCF`, `maskedF` (`maskedC_eq_fast`, `masked_eq_fast`, [MaskedFast](Haus/RuleLang/Proofs/MaskedFast.lean)) | hash sets of pairs and rows, a state's targets recomputed per row, every row's bits looked at; the fast search is the same search step for step (simulation `MRel`): pairs found as bit rows (natural numbers) and a flat table, rows taken as a flat table, targets and `meets` rows computed once (when first needed), a row whose `T(q) ∧ meets(x) ∧ ¬seen[x]` is zero skipped, and none of `x`'s once `meets(x) ⊆ seen[x]`; `meets` of two sorted sets in one pass (`meetsSorted_iff`) |
| `compilePat` | `compilePatFast` (`compilePat_eq_fast`) | built the automaton twice (for the check and the match); a pattern without positions or tags takes the automaton of `""` (`auto_plain`) |
| `expand` | `expandFast` (`expand_eq_fast`) | appended each part of a sequence to the list so far (62,000 `""`) |
| `Core.shift` | `shiftFast` (`shift_eq_fast`) | copied a named pattern's body to shift its tags by 0 |

The rules parser (`RuleLang.Parse`) has no proofs over its insides; it
gathers lists last first and reads example values with the file's fuel.

Whole values (`Whole.lean`, Appendix A's `=TYPE` lines) added to the model:
compared-only numbers as values (`Val.num`, compared by value, NaN false),
the NaN rule of §6.6 in `runConds` (a condition that names a NaN fails),
nested binders (`bindNested`, `checkValue`; `checkCase` and `bindArgs` are
unchanged) and spreads counted for them (`oneCase?`, `spreadCases`). The
proofs changed only where they spell these out: `ValOk` gives a number a
compared-only kind, and `eval_lenCond` and its uses read past the NaN test.

The clean rooms' decisions (rules.md §5.4, §7.4, Appendix A): a capture
range's ends count as condition nodes (`patFacts`' `condNodes`), so the size
step rejects a doubling function chain in a range end before step 5
evaluates it; and a type with a rule whose shape reaches a type the file
doesn't define is `rule-invalid` in step 2 (`undefinedOf`, folded into the
match on the type's body, so the proofs over `loadType` keep their shape).

### Phase 3: from `load` to the hypotheses, end to end

In [`LoadPatterns`](Haus/RuleLang/Proofs/LoadPatterns.lean),
[`LoadKinds`](Haus/RuleLang/Proofs/LoadKinds.lean),
[`LoadLoops`](Haus/RuleLang/Proofs/LoadLoops.lean),
[`Loaded`](Haus/RuleLang/Proofs/Loaded.lean),
[`EndToEnd`](Haus/RuleLang/Proofs/EndToEnd.lean),
[`Checking`](Haus/RuleLang/Proofs/Checking.lean),
[`LoadCaptures`](Haus/RuleLang/Proofs/LoadCaptures.lean),
[`LoadFuel`](Haus/RuleLang/Proofs/LoadFuel.lean) and
[`IntsFit`](Haus/RuleLang/Proofs/IntsFit.lean). No model definition changed
for them. The theorems on `load`
are stated on what it returns (`Rules`) and what `checkCase` runs: the
automaton of an `s is p` (`c.auto.run c.tags`, inside `runIs`), a tag rule's
(since phase 4 an `IsC` too, run by `runTag`), and the condition expressions.

| Theorem | Says | Hypotheses |
|---|---|---|
| `load_patterns` (EndToEnd) | Every compiled `s is p` is the automaton of a core (`IsC.Ok`): no tag inside a repetition, every range of every set from a character low to high, every set non-empty (`Core.SetsNonempty`), tags distinct and below the tag count `run` is given, not ambiguous; since phase 4 the same for the tag clause's pattern (`CType.HasPat`), and every capture range it checks is on a capture of at most 18 characters | — |
| `load_kinds` (EndToEnd) | Every compiled condition expression is `HasKind … .bool` with the functions evaluation calls (`R.fns`) | — (until phase 4: the file's text literals within the string limit, `Def.LitsOk`) |
| `load_agreeFns` (EndToEnd) | `R.fns` is `env.fns` of definitions with each name once, and `AgreeFns env R.fns` | — |
| `load_run_iff` (EndToEnd) | For every loaded `s is p` there is a core `e` with `c.auto = e.auto` and `c.auto.run c.tags w ≠ none ↔ Accepts e w`; the same for the tag clause's pattern | — |
| `load_captures` (EndToEnd) | … and `Unambiguous e.numbered`, and the captures `run` reports are those of the one reading (`capsOf c.tags u`) | — |
| `load_masked_eq` (EndToEnd) | … and `e.SetsNonempty`, so `c.auto.masked = c.auto.ambiguous` and `c.auto.masked = false` unconditionally for every pattern `load` accepts | — |
| `scopePat_wf`, `expand_ok`, `loadPat_ok` (LoadPatterns) | Step 3's scoping gives `PatWF`; expanding such a pattern gives a well-formed core with tags `k … next − 1`, each once, `next − k` its count of captures and markers; named patterns are stored that way (`EnvOk`) | — |
| `kindOf_hasKind`, `scopePat_table`, `agreeFns` (LoadKinds) | `kindOf` accepting gives `HasKind` with `Env.fns`, and keeps its table of checked calls valid (`TableOk`); with each name once, `Env.fns` agrees with `Env.fn?` | text literals within the limit |
| `loadType_steps` (LoadLoops), `loadType_ok`, `loadDefs_ok`, `load_spec` (Loaded) | Steps 3 and 6 of `loadType`, read off its loops (`forIn_inv`); every type's rule well formed (`CType.Ok`); the definitions keep `EnvOk` | — |
| `load_intsFit` (IntsFit) | For `checkCase R type args`: every integer checking computes (`ClausesFit`: each condition `runConds` evaluates, at every node and inside called functions, and each named pattern's conditions run after a match, `PostFits`, and, since phase 4, each integer capture's own value before its range check, `CapsFit`) fits a signed 64-bit integer; and every condition it evaluates is `Enough` with `R.fuel`, so checking never runs out of fuel (with `evalExpr_stable`, a condition's value is the one any larger fuel gives) | the arguments are values of the case's types (`ArgsFit`: an integer argument within its type's range, a text or bytes within the string limit) |
| `loadType_clauses`, `condsFit`, `loadType_fits`, `loadDefs_fits` (IntsFit) | Steps 2, 3, 5 and 6 of a case clause, condition by condition, with the names before each (`ClauseLoaded`); checking a clause keeps the names it binds in agreement with them (`EnvRel`, `IvsOk`), so `intsFit` applies at each condition | as above |
| `loadPat_checksFit` (IntsFit), `expand_checksFit` (LoadCaptures) | A named pattern's conditions, and every list of checks a pattern expands to, compute only integers that fit (`ChecksFit`), with the file's functions or more | as above |
| `scopePat_caps`, `scopePat_ranges`, `own_ranges`, `caps_envRel` (LoadCaptures) | Step 3's captures are expanding's (names and kinds, each name once and new); every integer capture has a range that fits 64 bits and a range check after the match; after a match whose checks pass, the captures hold what step 5 assumed | — |
| `ivOf_enough`, `enough_append` (LoadFuel) | When step 5 (`ivOf`) accepts a kinded expression with fuel `n`, evaluating it with fuel `n` never runs out, whatever the names' values: `ivOf` recurses into every node evaluation can reach (both branches of an `if`, every argument, every called body) at the same depth, and `load` gives both the same fuel. So the limits need not bound the fuel, and no parser fact is needed | the functions agree (`AgreeFns`) |
| `postChecks_ranges`, `postFits_append`, `postFits_shift`, `eval_append`, `intsFit_append` (Checking) | What passing the checks after a match says; checks of named patterns, shifted; more functions after the ones an expression calls change neither its value nor its integers | — |

### Phase 4: the remaining assumptions, the spec's chapter, length first

In [`Longest`](Haus/RuleLang/Proofs/Longest.lean),
[`Bound`](Haus/RuleLang/Proofs/Bound.lean),
[`LengthFirst`](Haus/RuleLang/Proofs/LengthFirst.lean) and the files above.

| Theorem | Says | Hypotheses |
|---|---|---|
| `expand_longest` (LoadPatterns) | **The longest text is sound**: every text the expanded pattern accepts (`Accepts`, so every reading's text) has at most `(patFacts env p).longest` characters; named patterns are stored that way (`PatEntry.Ok.longest`) | the pattern passed step 3 (`PatWF`; a count's end not below its start is now part of it) |
| `within_seq`, `within_alt`, `within_star`, `within_count_some`, `within_count_none`, `within_shift`, … (Longest) | `patFacts`' rules for the longest text (`addO`, `maxO`, `starO`, `mulO`) hold of the cores expanding builds (`Within`) | a bounded count's end not below its start |
| `span_le`, `run_span_le` (Longest) | In a reading (and so in what `run` reports), a tag whose body accepts only texts of at most `N` characters closes at most `N` characters after it opens | distinct tags, none in a repetition (what loading gives) |
| `expand_ranges` (LoadPatterns) | Every capture range a pattern's checks test, its own and its named patterns', is on a tag whose body reads at most `maxDigits` (18) characters | steps 3 and 4 (`ownLimits`) passed |
| `capVal_fits`, `digitsValue_lt` (Checking), `isC_capsFit` (IntsFit) | So an integer capture's own value, read before its range check, is below `2 · 10¹⁸` and fits 64 bits; `load_intsFit` now includes it (`IsFits` has `CapsFit`) | — |
| `checkTexts_ok` (Loaded), `load_spec` (EndToEnd) | Every text literal of the file's expressions is within the string limit of core §7 (`Def.LitsOk`), read off `load`'s `checkTexts`; so `load_kinds` and `load_intsFit` no longer take it as a hypothesis | — |

Definition change for the text literals: `load` checks, right after
parsing, that every text literal of every definition's expressions is within
the string limit (`checkTexts`, `schema-syntax`, the parser's message). The
parser's `basicString` already rejects such a file, so the check never
fires and no verdict changes; it is the shortcut, chosen over proving the
invariant through the mutual parser. `Expr.texts` and `Pat.texts` moved from
the proofs to `Load.lean` for it.
| `loadType_tagFits`, `load_intsFit` (IntsFit) | The tag clause now runs its pattern's checks (below), so `load_intsFit` covers it too (`TagFits`): its integer captures' own values and its named patterns' conditions fit 64 bits | the tag within the string limit, as every parsed tag is |
| `load_patterns`, `load_run_iff`, `load_captures` (EndToEnd) | Stated for every compiled pattern of a type, the tag clause's included (`CType.HasPat`) | — |

Definition changes for the Rules chapter (`spec/rules.md`), which change
what the runner reports:

* **`import` ends a pattern** (§3.3, `pname` excludes `import`):
  `startsPart` no longer reads `import` as a pattern reference, so
  `pattern p = "a" import std/time (Date)` is a named pattern followed by an
  import (it was `schema-syntax`).
* **A tag clause is checked as an `is`, without length first** (§4.3, §7.4,
  §9.3): the tag rule is compiled to an `IsC` (`CType.tagRule`), and
  `checkCase` runs it with `runTag` (the match, then in post-order its
  capture ranges and its named patterns' conditions, with the messages of
  an `is`); before, only the match ran, with no tag. Step 4 limits its named
  patterns' condition nodes to 4096 (`rule-too-large`); before, a tag clause's
  conditions were not counted.

Tests guard both (`Tests.lean`, "The Rules chapter").

**Length first** (rules.md §9.2):

| Theorem | Says | Hypotheses |
|---|---|---|
| `load_lengthFirst` (LengthFirst) | For every rule that loads, `checkCase R type args` accepts exactly when `checkCase R.noBounds type args` does: rejecting a text longer than an `is`'s bound N before matching gives the verdict of matching and then checking (`Rules.noBounds`, every bound taken out); only a rejection's message may differ | — |
| `expand_bound` (LoadPatterns), `withinB_seq`, `withinB_tag2`, `withinB_shift`, … (Bound) | The pattern's bound (`patFacts`' `bound`: its longest text, or less by a named pattern's own `len(c) <= n`) bounds every reading in which the spans the checks vouch for hold (`WithinB`, `JOf`); named patterns are stored that way (`PatEntry.Ok.bound`) | the pattern passed step 3 |
| `justified_len` (Bound) | A named pattern's `len(c) <= n`, `c` its whole body, passing after a match bounds the span of `c` (`Justified`) | — |
| `expand_run_bound` (LengthFirst) | So a text that matches and passes the checks after the match is within the pattern's bound | the pattern passed step 3 |
| `run_whole`, `runConds_none_len`, `condsLen` (LengthFirst) | A whole-text `len(c) <= n` of the clause: `c` spans the whole text (`run_whole`); written after the `is` and passing, it bounds the text; written before, `c` is not bound yet (`KeysSub`, step 3's fresh names) and it fails. So a clause passes without length first only if it passes with it | step 3's facts (`ClauseLoaded`, now with `PatWF` and the compiled bound) |

**Inlining** (rules.md §6.4, "as if inlined"), in
[`Inlinable`](Haus/RuleLang/Proofs/Inlinable.lean) and
[`Inline`](Haus/RuleLang/Proofs/Inline.lean):

| Theorem | Says | Hypotheses |
|---|---|---|
| `eval_inline` (Inline) | A call `f(a₁, …, aₙ)` evaluated with fuel `n + 1` that suffices (`Enough`) has the value of `f`'s body with each parameter replaced by its argument (`Expr.subst`), evaluated in the call's place with any fuel from `2n` on | `f` is not `has` or `len`; as many arguments as parameters; the body names only its parameters, with no `??` or `has` (`Expr.Inlinable`) |
| `eval_subst` (Inline) | The same for any expression over the parameters, with the arguments' values bound | as above |
| `scopeFn_inlinable`, `loadFn_inlinable` (Inlinable), `load_inlinable` (Inline) | Step 3 (`scopeFn`) leaves every function body inlinable; so every function of a loaded file (`R.fns`) is (`Entry.Ok` of a function now says so) | — |

Definition change for it, behaviour identical: `wholeBound`, the whole-text
`len` bound of a pattern, is a named function now (it was written inline
twice, in `loadPat` and `loadType`).

Open:

* **Inlining at the level of the limits**: `eval_inline` is about values.
  That the inlined body's node count and nesting are what `sizeForm` and
  `depthForm` compute (§7.4, §7.5), and that step 5 checking the body once
  per call equals checking the inlined body, are not proven. (Step 3 no
  longer works per call: since 2026-12-04 a function's parameters take the
  kinds of its first call, rules.md §6.4; see phase 5.)

### Phase 5: loading can't do unbounded work evaluating

The bug of 2026-12-03 (capture ranges' ends evaluated in step 5 without
being counted in step 4, so `0..f60(0)` with a doubling chain of functions
cost 2^60 in every engine, this model included) broke no proof: the proofs
were about checking values, and nothing said that loading itself is cheap.
In [`EvalCost`](Haus/RuleLang/Proofs/EvalCost.lean) and
[`LoadSized`](Haus/RuleLang/Proofs/LoadSized.lean):

| Theorem | Says | Hypotheses |
|---|---|---|
| `load_sized` (LoadSized) | **Nothing is evaluated before step 4 has checked its size**: for every text, `load` gives exactly what loading with `LoadEval.sized` gives, an evaluator that refuses (no value, or the error `unsizedError`) every expression over 4096 nodes or 128 levels as step 4 counts them (`Sized`: `exprNodes`, `exprDepth`, after inlining), and every expression in definitions not built as loading builds them (`GoodEnv`). A step that evaluates before step 4, or a range end left out of step 4's count, makes it false: with the doubling chain, `sized` reports `unsizedError` where `load` reports `rule-too-large` (or accepts) | — |
| `load_eval_cheap` (LoadSized) | **Load-time evaluation is cheap**: `load_sized`, and wherever `LoadEval.sized` evaluates, `evalConst`'s evaluation and `ivOf` each take at most `4096 · (2 · 128 + 2) = 1,056,768` steps (`maxEvalSteps`), whatever the fuel | — |
| `loadPat_sized`, `loadType_sized`, `loadDefs_sized` (LoadSized) | The same for a named pattern, a type's rule and the definitions: steps 5 and 6 run only after step 4 passed, and step 4 passing (with step 3's scoping) puts every range end they evaluate and every condition within the limits; the definitions `loadDefs` passes on stay `GoodEnv` | `GoodEnv env` (the definitions so far) |
| `rangeEnds_sized`, `rangeEnds_rep` (LoadSized) | A pattern's range ends (`Pat.rangeEnds`, those `capRanges`, `capIv` and `expand` evaluate) are within its condition nodes and its nesting (`patFacts`' `condNodes`, `depth`); in a repetition there are none | step 3's `PatWF` |
| `capRanges_congr`, `capIv_congr`, `expand_congr`, `compilePat_congr` (LoadSized) | Those steps depend on the evaluator only at the pattern's range ends | — |
| `scopeFn_calls`, `goodEnv_cons` (LoadSized) | A function body that passed step 3 calls only functions defined before it; adding a definition that `fresh` and `loadFn` accepted keeps `GoodEnv` | — |
| `evalExprC_fst`, `ivOfC_fst` (EvalCost) | `evalExprC` and `ivOfC`, `evalExpr` and `ivOf` with a step counted per invocation (one per node visited, called bodies included; `ivOfC` keeps the steps taken up to an error), return what the originals return | — |
| `evalExprC_le`, `ivOfC_le` (EvalCost) | Their steps are at most `work`, a walk that visits every node, both branches of an `if`, every argument and then the called body | — |
| `work_le_bnd`, `work_le_nodes` (EvalCost) | **The walk is within step 4's count**: at most `nodes · (2 · depth + 2)`, `nodes` and `depth` what `sizeForm` and `depthForm` compute; for a body, the affine forms bound it parameter by parameter (each parameter weighted by the depth it stands at) | `GoodEnv` (each function's stored forms are those of its body, its body calls earlier functions only, each name once) |
| `evalConst_cost`, `ivOf_cost`, `sized_cost` (EvalCost) | So evaluating a constant and computing an interval cost at most `nodes · (2 · depth + 2)`, and within the limits at most `maxEvalSteps` | `GoodEnv` |
| `forms_ok` (EvalCost) | Step 4's forms are well formed: vectors of one entry per parameter, a parameter counted only where it stands at some depth, at least one node or parameter | the stored forms are |

Definition changes for it:

* **The load-time evaluator is a parameter** (`LoadEval`, in `Load.lean`):
  `capRanges`, `capIv`, `expand`, `compilePat`, `loadPat`, `loadType`,
  `loadDefs` and `load` take an instance argument, and their range ends and
  intervals go through `LoadEval.const` and `LoadEval.iv`. The only instance
  is `LoadEval.std` (`evalConst`, `ivOf`), so `load input` means what it
  meant and no other proof changed; `LoadEval.sized` is a definition used
  only in the theorems. A pure function can't say what it evaluates; a
  parameter it evaluates through can.
* **Step 4's count of a call follows evaluation's dispatch** (`sizeForm`,
  `depthForm`): `has(x)` and `len(a)` are recognized before a function of
  that name is looked up, as in `evalExpr` and `kindOf`, and a call with the
  wrong number of arguments counts an argument beyond the parameters once
  and a parameter without one as a name. Step 3 rejects all of these before
  step 4 runs, so no verdict changes (the conformance suite: 21 files, 453
  sections, 0 failed); without it, `f(1, <huge>)` with a one-parameter `f`
  would have been counted without its second argument.

The cost model is explicit, as for the data parser: one step per invocation
of `evalExpr` or `ivOf`. Arithmetic on the 64-bit integers step 5 allows,
and the lookups of names and functions (linear in their number), are not
counted separately.

Not covered:

* **The rest of loading has no step counter**: parsing, step 3 (scope and
  kinds), computing step 4's forms, expanding patterns, Glushkov's sets, the
  ambiguity search, and the examples. A whole-load bound polynomial in the
  text needs, for each, a counted version proven to return what the model
  returns (`parseC` in [`Haus/Linear`](Haus/Linear) is the pattern): the rules
  parser (recursive descent, linear with the `Linear` monad); step 4's forms
  (each function's computed once at its definition, `O(|body| · params)`,
  and `ownLimits` recomputes `patFacts` at each capture, so quadratic at
  worst); steps 5 and 6 (at most a few evaluations per range end and one
  interval per condition, each at most `maxEvalSteps`, now proven); the
  position automaton (at most 1024 positions, so `O(positions²)` sets) and
  the pair search (at most `1025²` pair states, each with at most 1024
  edges); and step 7 (`fits`, linear in the example).
* **Step 3 was not polynomial (fixed 2026-12-04, below)**: `kindOf`
  checked a function's body once per combination of argument kinds. A chain
  `fn f_i(a1, …, ap) = f_(i−1)(a2, a1, a3, …, ap) and f_(i−1)(a2, …, ap,
  a1)` (a transposition and a rotation, which generate every order of the
  arguments), called with `p` arguments of three kinds, reached up to
  `min(2^n, p! / (k₁! k₂! k₃!))` combinations per function. Step 4 would
  reject the file, but step 3 runs first. With `haus-rulelang`, on 1 to 5 KB
  files: `p = 9, n = 40` took 8 s, `p = 12, n = 20` 5 s, `p = 12, n = 40`
  more than 120 s; the TypeScript binding hung (more than 120 s) on `p = 9,
  n = 40`.

#### Step 3: one kind per parameter, fixed at the first call (2026-12-04)

The spec's decision (rules.md §6.1, §6.4, §8.2): a function's parameters
take the kinds of its arguments at its **first call** (the first the kind
step meets: definitions in source order, the parts of each in source order,
a call's arguments before the call, a body at its first call); every later
call passes the same kinds or is `rule-invalid`, in the kinds step of the
definition that has the call. Intervals stay per call (step 5, after step 4
has bounded the inlined expression).

Definition changes:

* `kindOf`'s table (`KState`) has one entry per function: its name, the
  kinds its first call fixed, its body's kind. A call looks up its
  function's entry with its arguments' kinds: found, the kind is the entry's;
  not found and the function has an entry (other kinds), `rule-invalid`; no
  entry, the body is checked and the entry added.
* The table goes from one definition to the next: `loadPat` and `loadType`
  take it and return it with their result (`Load (PatEntry × KState)`,
  `Load (CType × KState)`), `loadDefs` threads it, `load` starts it empty.
  The theorems about them take `TableOk env tbl` for the table they start
  with; `loadType_steps` also gives it for the table it returns, and
  `loadPat_table` (Loaded) does for a named pattern; `TableOk.cons`: adding
  a definition keeps a table `TableOk`. `loadDefs_ok` now takes the text
  literals' limit (`∀ d ∈ ds, d.LitsOk`, which `load` checks) as a
  hypothesis, as `loadDefs_fits` did.
* No other proof changed in substance: `kindOf_hasKind`'s call case has one
  more `need` before a body is checked.

New theorems, in [`KindsOnce`](Haus/RuleLang/Proofs/KindsOnce.lean):

| Theorem | Says | Hypotheses |
|---|---|---|
| `kindOf_fresh` | **The kind step checks each function's body once**: a run of `kindOf` that succeeds only adds entries in front of the table, each for a function of the definitions it may reach, and keeps the table's names distinct (`Fresh`). A body is checked only in the branch that then adds its function's entry, so the bodies checked are the entries added | `GoodEnv` (each name once; each body calls only functions defined before it); the expression's calls in a suffix `E` of the definitions, or `E` all of them |
| `scopePat_fresh` | The same for a pattern's capture ranges' ends (`scopePat`) | `GoodEnv` |
| `table_length_le` | A table whose names are distinct functions of the definitions has at most one entry per function | — |
| `Fresh.trans` | Runs one after another compose: the table `loadDefs` threads through every definition stays `Fresh` from the empty table | — |

So over the whole kind step at most one body check per function, each a
walk of that body's nodes. Not proven: the step count of the whole kind
step (a counted `kindOfC` returning what `kindOf` returns, and a bound
`|conditions| + Σ |bodies|` walks, each call looking up the table, which
has at most one entry per function); and the load-level statement (step 3
of `loadPat` and `loadType`, their loops, and `loadDefs`), which follows
from `kindOf_fresh`, `scopePat_fresh` and `Fresh.trans` along the lines of
`loadType_steps` but is not written out. Measured, `p = 9, n = 40` loads
(`rule-invalid`, the first reordered call) in about 0.4 s including process
start, and `p = 12, n = 40` and the one-kind version (`rule-too-large` from
step 4) as fast (`Tests.lean`, `reorderRule`).
* **Inlining at the level of the limits** (still open from phase 4): that
  `sizeForm` and `depthForm` are the node count and nesting of the actually
  inlined expression is not proven. For the cost, it isn't needed: the
  bound is proven against `sizeForm` and `depthForm` themselves, the numbers
  step 4 compares with the limits.

### The load cost of a file (rules.md §7.8, 2026-12-13)

Definitions (`Load.lean`): `loadBudget` (2²⁴, the one place to change B),
read through the new field `LoadEval.budget` (default `loadBudget`; tests
load with a smaller one, `Tests.lean`, `loadsWith`); `CharSet.merged`
(sorted, overlapping or adjacent ranges joined: the runs), `Core.ranges`,
`patRanges` (R, computed as `patFacts` computes P), `useCost env p =
P · (P + R)`, `ruleCost` (a type's tag clause and `is` conditions).
`loadPat` and `loadType` take `spent`, the file's cost so far, and in their
size step check `spent + cost ≤ budget` (`rule-too-large`) before step 5 and
any automaton; `loadDefs` threads it, a named pattern's definition counting
as a use. Also new: texts (`textsChars` in step 3, `rule-invalid`;
`textsLength`, 512, in step 4), numbers of more than 1000 characters
(`number-too-long`, a new `ErrCode`, in the parser). The proofs over
`loadPat`/`loadType`/`loadDefs` changed only by the new argument and the new
binds. Core §14: `maxInstances` counts instances of generic types only
(`genericCount`).

Theorems ([`LoadCost`](Haus/RuleLang/Proofs/LoadCost.lean)):

| Theorem | Says |
|---|---|
| `searchC_fst`, `ambiguousC_fst` | The search with its work counted (one unit per pair state taken from the work list, one per pair of edges out of its states) answers as `search` / `ambiguous` |
| `ambiguousC_le`, `auto_ambiguousC` | Its work is at most `(2 (P + 1)² + 1) · (1 + E²)`, `P` the positions, `E` the automaton's edges (`edgeCount`) |
| `stepCost_le_edges`, `runCost_le_edges`, `auto_runCost_le_edges` | Matching a text of length `L` costs at most `(L + 1) · (P + 1 + E)` units: the live states are distinct, so a step follows each edge at most once |

Not proven: `E ≤ P · (P + 1)` for a pattern that loads (so the bounds are
not yet in P and R alone), the work of building the automaton (`glushkov`,
`groupFollow`) and of `meetingPairs`' sorting. The model is not
`O(P · (P + R))` in any case: its `glushkov` appends lists (`"a"* "b"* …`
with P positions copies about P³/6 edges), its search can visit about
`P²/4` pair states with `P²/4` successors each (two starred alternations of
k sets each, every set of one meeting every set of the other: P⁴/16 pairs of
edges against a cost of 4k³), and a pattern of no position, `({c1: ""} |
"") … ({cn: ""} | "") "a"`, has 2ⁿ readings of the empty text, which
`glushkov` lists before the search rejects it (n = 12: 23 s; the bindings
reject it at once).

Linear loading (R1-M4), compiled code proven equal: `kindOf` →
`kindOfFast` (`kindOf_eq_fast`: functions looked up through an index of
chunks of 1, 2, 4, … definitions, each built when first reached, instead of
walking the list per call), `scopePat` → `scopePatFast` and `captureVars`
→ `captureVarsFast` (`scopePat_eq_fast`, `captureVars_eq_fast`: hash sets
for the names bound and present), the unused-function check
(`checkCalled_eq_fast`), and the parser's check of local names (a hash
set). Measured with `haus-rulelang` (before → after): function chain
20,000 2.04 → 0.11 s, 40,000 8.63 → 0.22 s, 100,000 78.3 → 0.56 s; nested
captures 20,000 1.33 → 0.02 s, 40,000 5.87 → 0.05 s, 100,000 41.2 → 0.13 s.

### The load cost revised (D11) and one budget per schema (2026-12-13)

The cost of a use is `N + P · (P + R)` (`useCost`, `N` = `patFacts`'
`nodes`); the budget 2²⁴ is the schema's, shared by every file it loads:
the package compile (`Packages.compile`, `checkPackages`) loads the
standard modules reached, the application's schema files the run read (the
entry and its relative imports, `appFiles`; for their cost only: an error of
their own rules stays the schema-file checker's), then each reached
package, each file once, on top of the cost so far (`loadWithFrom`,
`defsCost`); a rules file run alone is one schema. Package rules suite
19/19 (with D12's two cases). `Packages.Compile` checks the spec's numbers: `std/time`
75,543, `std/uuid` 3,790, `@haus-fmt/money` 22.

The plain pair search (`ambiguous`) stays the specification. New:

| Theorem | Says |
|---|---|
| `Auto.masked_eq_ambiguous` ([MaskedSearch](Haus/RuleLang/Proofs/MaskedSearch.lean)) | The masked search of §9.6 (rows `T(p) ∧ ¬taken[q]`, `T(q) ∧ meets(x) ∧ ¬seen[x]`, each `(x, q)` row once, the test `T(p) ∧ T(q)` for `p ≠ q`, the stops at both final / two final tag sequences / two edges to one target with different tags) answers as `ambiguous`, on an automaton whose edges stay in range, whose `pairStep` steps on shared characters, whose `meetsAt` is "a character in both", and whose every position has a character and a path to the end |
| `auto_masked_eq`, `auto_masked_eq_false_iff` | Hence on every `Core.auto` with no tag in a repetition, sets well formed and **every set non-empty** (`Core.SetsNonempty`): `masked = ambiguous`, false exactly when the pattern is unambiguous |
| `Auto.maskedC_le`, `auto_maskedC_le` | At most `2 + 2 P (P + 1) ≤ 2 (P + 1)²` row operations |
| `emp_compile_verdict`, `emp_none_ambiguous` ([EmptyReadings](Haus/RuleLang/Proofs/EmptyReadings.lean)) | `compilePat` first rejects a node with two empty readings (`Core.emp`, linear, before the automaton): same verdict as `ambiguous` (sets non-empty) |
| `emp_glushkov_empty` | After that test every node's `empty` list has at most one entry |
| `mem_followTD_nil`, `mem_flw_nil` ([FollowTD](Haus/RuleLang/Proofs/FollowTD.lean)) | `Core.auto` now builds the edges top down (`Core.flw`: `fl` bottom up, `after(n)` top down, edges in front of an accumulator): exactly Glushkov's edges as sets, no hypothesis |
| `useWork_le`, `schemaWork_le` ([UseWork](Haus/RuleLang/Proofs/UseWork.lean)) | A use's work (edges `2N`, meets rows `P(2R + 1)` by the note's method, the masked search) is at most `2 · (N + P(P + R)) + 3P + 2` row operations of the expanded core; uses whose costs sum to at most `B`: `2B` plus `3P + 2` each |

Why `SetsNonempty`: with an empty set, `({c: ""} | "") X` reads no text and
is unambiguous by §5.5, yet its first part has two empty readings, and in
`("a" | "a") X` the test `T(p) ∧ T(q)` stops at the pair of the two `"a"`
on the target `X`, which no text reaches. `loadClass` rejects an empty item
list, `Entry.Ok` / `PatEntry.Ok` / `IsC.Ok` carry non-emptiness, and
`load_masked_eq` (`EndToEnd`) discharges `Core.SetsNonempty` end to end from
`load`. Not proven: that the core's `N`, `P`, `R` are those `useCost`
computes without expanding (so the constant on `useCost` itself, expected
about 4: the core's nodes are up to about twice the pattern's); the meets
rows (the model doesn't build them by atoms); the spec note's "one tag
sequence per first/last position per node" stop (the model stops on two
final tag sequences and on `twoTags` in the search instead, which the
theorem covers).

`compilePat` now runs: `Core.emp` (no automaton is built at a node with two
empty readings: its `.2` is then `default`; `compilePat_auto` gives the
automaton of every pattern that compiles), then `Core.ambiguityCheck`: the
masked search when the pattern passes a linear test of the hypotheses
(`starsUntaggedB`, `setsOkB`: non-empty, well-formed sets), else
`ambiguous`; `ambiguityCheck_eq`: it is `ambiguous` on every core, no
hypothesis. `shareTarget` runs with `T(q)` in a hash set
(`shareTarget_eq_fast`).

Measured (`haus-rulelang`, `haus-ref`): `({c1: ""} | "") … ({c12: ""} |
"") "a"` 27.7 → 0.36 s, with `c31` (limits-load-cost [16]) killed after
5 min (memory) → 0.015 s (rule-invalid); the regenerated
limits-load-cost batch (20 sections, nested stars 126 × 256 at the budget
included) 5.1 s; the schema suite 61.8 → 2.8 s
(`many-types.schema.haus`, 20,000 types: 61 → 1.5 s): the schema-file
parser measured the text left at every definition (`typeDecl`, `items`:
now the item loop's fuel), and `csimp`s proven equal give `Source` an index
by name (`Source.lookup_eq_fast`), hash sets for `declareDefs` and
`rootInsts`, `F.fuel`/`env.fuel`/`F.defs.length` counted once (`envOf`,
`guarded`, `spreadCycle?`), and `iterReach` stopping at a round that adds
nothing. Left: `guarded`'s `whnf` looks names up in the decoder's `Env`
list (about 0.7 s twice at 20,000 types). The D7 scope: `parseManifest`
refuses a name in `@haus-fmt/` that isn't an official package's
(`reservedName`); the package rules suite passes 19/19.
