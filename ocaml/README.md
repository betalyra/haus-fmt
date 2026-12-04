# haus in OCaml (clean-room test implementation)

An implementation of haus written from [`spec/`](../spec) and the
[conformance suite](../test-suite) only, without looking at any other
binding. Its purpose is to test the specification: where the spec text was
ambiguous or silent, the choice made is a finding in
[`plans/ocaml-findings.md`](../plans/ocaml-findings.md). It is not published.

**Phase 1, the text core (§1–§12):** the parser (every syntax and limit error
with its code and line and column), the chunked stream reader with strict mode
and the value limit, the pretty, compact and minimised layouts of documents
(comments kept in pretty) and of values built in code, checking constructors,
the canonical form, `hash`, `hashAll`, `equals` and `compare`.

**Phase 2, schemas, decoding and packages (§13–§15, packages 0.2):**

- schema files (`Schema_parser`, `Schema`): every error of §14 and of the
  schema grammar, the warnings of a schema file (`unknown-attribute`,
  `deprecated`, `no-json-form`) at their line and column; the prelude and
  `std/time` built in;
- decoding with a schema (`Decode`) into a generic decoded tree (OCaml has
  no code generator): every built-in type, records, variants, unknown values,
  generic and recursive types, floats rounded from their exact decimal and
  written in their one spelling, the std/time rule (`Time_rule`), `Secret`
  (held in a closure, refused by `encode` without `~reveal_secrets`,
  `invalid-secret` at the secret), encoding back to values; the check-only
  mode (`Decode.read_text`) with every error or the first, hints, and
  streams checked item by item through the stream reader;
- packages (`Packages`): package values from directories, folders or plain
  data (`read_dir`, `read_folder`, `make`), the official packages built in
  byte for byte (`Official`), the manifest's `rules` field and rule
  documents, relative imports with the root option, links, exact spellings
  and the file checks of §13.3 (`compile`), `missing-rule` with its list,
  shape-only packages and supplied rules;
- the official rules `iso`, `wgs84` and `rfc9562` (`Rules`), on by default
  on the codec-free decoded value: `rule-rejected` with the type id and the
  rule.

**The rule language ([`spec/rules.md`](../spec/rules.md)),** written from the
spec text and its conformance suite only:

- `Rule_parser` reads `chars`, `pattern` and `fn` definitions and a type's
  `by … where … ok/bad` in any schema file (`Schema_parser` calls it);
  nesting recurses once per level and stops at 2000 levels with
  `rule-too-large` (§7.7), operator chains, sequences and alternatives are
  loops;
- `Rule_load` checks the definitions in source order through the steps of
  §8 (place, scope and kinds, size, intervals, patterns, examples), then the
  functions no definition calls. Sizes are counted without expanding,
  saturating; functions are checked once per combination of their
  arguments' kinds or intervals; the 64-bit check is exact (`Int64` with
  overflow detection). `Schema.check` runs it after the checks of §14 and
  sets each rule on its type (`Types.def.lang_rule`); `~lenient:true` leaves
  the errors of §14 out, for the batch runner;
- `Rule_auto` expands patterns into Glushkov automata with the tags on their
  edges, decides ambiguity exactly over pairs of states, and matches in one
  pass: a lazily built DFA over sets of positions (states cached per
  automaton, a mutex taken only to add one), the tags carried along while
  one path is alive, else found on the way back; the position automaton is
  simulated when the cache is full;
- `Rule_eval` checks a value: tag clause, binder, conditions in source
  order, length first, the match and the post-order checks, with the
  messages of §9.3. Conditions are compiled to closures, functions inlined
  (bounded by the 4096 condition nodes); integers are OCaml's own where every
  interval of the clause fits 63 bits, else `Int64`;
- `Decode` checks a type's rule where the type is decoded, after its parts
  and before its codec, on every path (text, values, streams, the check-only
  mode): `rule-rejected` at the value's place with the type id, inside a
  `Secret` `invalid-secret`. This binding encodes the decoded tree without
  its schema and reads no JSON, so neither checks rules;
- `Rule_batch` and `fuzz/rule_runner.exe` are the batch runner of Appendix A;
  `test/rules_test.exe` runs the rules suite in process, and
  `test/rules_bench.exe` times std/time's rules against `Time_rule`.

The package rules of packages.md 0.2 (`Rules`, `missing-rule`, the
manifest's `rules` field) stay until the switch-over.

Not implemented: JSON (§16); codecs beyond what the rule vectors need (a
codec is a function on the decoded tree whose host value is a wrapper,
`Decode.Hosted`; no `unused-codec`, `codec-unreachable` or `cannot-encode`
from a codec); the `missing-rule` hint of tools that check without a
program; `step-budget` and the error cap of `haus check` (every error is
reported).

The parser and the writers recurse once per nesting level. OCaml 5 runs OCaml
code on stacks that grow on demand, on every domain, so the supported depth
limit is 100,000 (`Limits.max_supported_depth`; a larger one is
`unsupported-depth`). The canonical form, hashing, `equals` and `compare` don't
recurse and take any depth.

Needs OCaml 5 with dune and [digestif](https://github.com/mirage/digestif)
(SHA-256), its only dependency besides OCaml's own `unix` library (for the
file checks of packages).

```sh
cd ocaml
dune build                    # library (src/), tests (test/), fuzz runner (fuzz/)
dune test                     # the conformance suite, unit tests and the rules suite
./_build/default/test/suite.exe   # the suite alone, pass counts per directory (VERBOSE=1 for every failure)
./_build/default/fuzz/rule_runner.exe DIR N   # the rules batch runner (spec/rules.md, Appendix A)
node ../test-suite/rules/check.ts -- ./_build/default/fuzz/rule_runner.exe
```

The suite runner covers `valid/`, `invalid/`, `positions/`, `equality/`,
`stream/` (with `typed`), `format/`, `schema/` (also with every attribute
removed) and `schema/invalid/`, `check/`, `packages/cases.haus` and
`packages/rules.haus` (file trees written once under the temporary
directory, by a digest of the case), the official packages' texts against
`extensions/`, and the rule vectors of `extensions/*/rules/` (also with their
`looser` and `reshaped` codecs, and through the check-only mode).

The fuzz runner, `_build/default/fuzz/runner.exe`, follows
[`fuzz/README.md`](../fuzz/README.md): `DIR N`, `--stream`, `--canonical`,
`--format STYLE` and `--write STYLE` (with `--indent N --width N`, and
`--stream` for the stream option of spec §11: `Layout.options ~stream:true`,
taken by `Layout.format` and `Layout.write_all`, writes a comma after a single
item too; `--write` applies it to its `"file"`); and `--schema FILE`,
`--schema-check FILE` and `--rule FILE` for the schema decoder, the
schema-file checker and the official rules. Every parser mode's error line is
`err LINE COLUMN CODE REASON`, `0 0` where there is no place.
