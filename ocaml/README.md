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

The constructors (`Value.number`, `string`, `bytes`, `array`, `record`,
`variant`) check the limits of §7 for values built in code, with the default
limits: each number on its normalized literal (`number-too-long`,
`exponent-too-large`; a hex literal whose decimal form is too long is refused
before it is converted), the length of each string, key and tag, the depth
and the size. Each container records its size and depth when it is built
(`Value.size`, `Value.depth`), one addition per part, so a value whose arrays
share an element is counted as it is written out: the first array over 64 Mi
values is refused where it is built. `Value.Unsafe` builds without checks
(the parser, and encoders that check with their own limits) and records them
too. The canonical form counts nothing (a value that exists is within its
limits); `~max_nodes` bounds it only when given.

**Work (§7).** Every path is O(n log n) in its input: duplicate keys are
found with a sorted set (`Set.Make (String)`), never a hash table, as OCaml's
`Hashtbl.hash` has collisions whatever its seed; the schema checker, the rule
loader and the package layer use `Ptbl` (a balanced tree under the name
`Hashtbl`) for the names they read; a hex or binary literal is counted
(characters, hex digits) before it is converted to decimal, and converted
32 bits at a time (8 hex digits a pass over the decimal limbs); the canonical
form pushes lists of any length in a loop; the pretty layout writes a
positional payload inline only when it fits, stopping at the width, and
looks for a line break from the value's start only; recursion and spread
cycles in a schema are found with one pass of strongly connected components.
Text quoted in a message (`Error.quote`) is escaped, bytes that aren't UTF-8
are U+FFFD, and at most 40 characters are shown, a cut marked `…` within
them; only the characters shown are looked at. Messages that list a module's
types show five of them and say how many more.

**Phase 2, schemas, decoding and packages (§13–§15, packages 0.3):**

- schema files (`Schema_parser`, `Schema`): every error of §14 and of the
  schema grammar, the warnings of a schema file (`unknown-attribute`,
  `deprecated`, `no-json-form`) at their line and column; the prelude and
  the standard modules built in from the texts of `spec/std/` (`Official.std`):
  `std/time`, whose types stay built in (§15: `type-mismatch` at the value,
  `invalid-time` at the string, with the message of the type's rule), and
  `std/uuid`, an ordinary file with the ids `std/uuid#Uuid`;
- decoding with a schema (`Decode`) into a generic decoded tree (OCaml has
  no code generator): every built-in type, records, variants, unknown values,
  generic and recursive types, floats rounded from their exact decimal and
  written in their one spelling, std/time's rules, `Secret`
  (held in a closure, refused by `encode` without `~reveal_secrets`,
  `invalid-secret` at the secret), encoding back to values; the check-only
  mode (`Decode.read_text`) with every error or the first, hints, and
  streams checked item by item through the stream reader. A record's fields
  and a variant's cases are found in tables made once per type
  (`Types.record_table`, `variant_table`: maps over strings), so a value
  costs O(fields log fields) whatever the schema. The check that reports
  every error stops after 100 errors (one cap for the whole check, a stream's
  items together) and reports at most 100 hints, counting the others; either
  cap adds a `Decode.Stopped` issue that says so (spec §14). A decode has a
  work budget of 16 steps per value of its input (`step-budget` at `$`,
  §9.8): a step is a value visited at its own level, and the decoder visits
  each value once, so the budget guards the decoder rather than limits data.
  Encoding counts the values it writes (a decoded tree may share parts):
  more than the node limit is `too-many-nodes` at `$`, deeper than the depth
  limit `nesting-too-deep`;
- packages (`Packages`): package values from directories, folders, file
  trees or plain data (`read_dir`, `read_folder`, `read_tree`, `make`; a
  tree is the names its top lists and a reader of its files, `dir_tree` or
  `files_tree`, checked as a directory is), the official packages
  `@haus-fmt/money`, `@haus-fmt/geo` and `@haus-fmt/net` built in byte for byte (`Official`),
  their rules in their schemas; relative imports with the root option, links,
  exact spellings and the file checks of §13.3 (`compile`). A manifest with
  the field `rules` of packages.md 0.2 is `package-manifest` at the import
  that reaches the package; a mistake in a package's schema is reported at
  the import, naming the package; `import @haus-fmt/uuid` is
  `import-not-found`, saying to import `std/uuid` (§13.2). A name in the
  scope `@haus-fmt/` that isn't an official package built in is
  `package-manifest` (in a folder: skipped). A package given by its
  directory or as a tree is used instead of one of its name found in a
  folder; a package value replaces none (two of one name with other files
  are `duplicate-package`). A folder of packages is listed one entry at a
  time and refused past 4096 entries. A package's `schema.haus` given as
  the entry file (its directory lists `package.haus`) is that package's
  schema, read as `read_dir` reads it: its types have the package's ids
  (`@acme/orders@1#Order`), it is among the packages the schema reaches, a
  relative import in it is `package-path`, and a package given with its
  name and other files is `duplicate-package` (it is used instead of a
  folder's copy, as a package given by its directory is).
  The id of a type in a file outside a package is `./` and its path from
  the root without `.schema.haus`, then `#` and the name (`./order#Order`,
  `./billing/order#Order`); an entry file not so named keeps its whole name
  (`./app.haus#Root`), and a schema text given in code is `./schema`. The
  names from the root to the entry file must be path names
  (`[A-Za-z0-9_-][A-Za-z0-9_.-]*`), else `import-not-found` naming the
  name, before the file is read. A message about a relative import shows
  it as written (quoted, at most 40 characters) and then its path from the
  root, escaped and never cut (`./billing/order (billing/order.schema.haus):
  …`); one in a package's schema names the package and the import. An
  error inside an imported file is reported at the import, its message
  starting with each import of the chain and the place in that file
  (`./a (5:9): ./b (3:7): …`). The load cost of patterns
  (rules.md §7.8) is one budget for the whole schema: every file it loads,
  each once, the standard modules it imports (std/time 75,543, std/uuid
  3,790) and the packages it reaches included (`Schema.load`). A standard
  module's cost is added, whole and once, at its first import, so a schema
  it brings over the budget is `rule-too-large` at that import (§7.8).

  The walk down a relative import's names can't be made on handles: OCaml's
  `Unix` has no `openat` (§13.3, "walk-by-handle"). Each name is checked
  with `lstat` and the directory's listing, and the file is opened and
  checked on its handle (a regular file, the device and inode `lstat` saw).
  On Linux the opened file's path, read from `/proc/self/fd/N`, must also be
  the real path the walk checked, inside the root. **On macOS there is no
  such check, and a race is left:** a directory on the path swapped for a
  symbolic link between the walk and the open can still be followed there
  (the file opened is still checked to be a regular file).

**The rule language ([`spec/rules.md`](../spec/rules.md)),** written from the
spec text and its conformance suite only:

- `Rule_parser` reads `chars`, `pattern` and `fn` definitions and a type's
  `by … where … ok/bad` in any schema file (`Schema_parser` calls it);
  nesting recurses once per level (a call `f(` one level, as `len(`) and
  stops at 2000 levels with `rule-too-large` (§7.7), operator chains, sequences and alternatives are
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
  edges and loads them as §9.6 says, in O(N + P² + P × R) row operations:
  the expansion is normalized in one pass (a part without positions becomes
  its one empty reading, a second one is an ambiguity; sequences and
  alternatives flattened; options and stars merged), which leaves O(P)
  nodes; bottom up each node's empty reading and first and last positions
  with their one tag sequence; top down each node's `after` set, which gives
  every position's edges and whether it is final. Ambiguity is then decided
  by `Rule_auto.pair_search`, one function: the pairs of states from
  (start, start), with the rows `taken` and `seen` so that each (x, q) row
  is taken once and each pair found once, and the meets rows built from the
  classes the alphabet is cut into. The load cost of each use,
  N + P × (P + R), is added in the size step (§7.8). A character outside
  ASCII is looked up in a position's set by halves over its runs. Matching
  is one pass: a lazily built DFA over sets of positions (states cached per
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
  `test/rules_bench.exe [SECONDS]` times the engine on std/time's rules, valid
  and invalid strings apart.

Every rule, std/time's and std/uuid's included, is checked by this rule
engine; there is no code of its own for particular types (rules.md §9.6).

Not implemented: JSON (§16); codecs beyond what the tests need (a codec is a
function on the decoded tree whose host value is a wrapper, `Decode.Hosted`;
it runs after the type's rule; no `unused-codec`, `codec-unreachable` or
`cannot-encode` from a codec). The schema checker has no bound on the
instances of generic types (spec §14, "Instances": a binding MAY have one);
the expansive-cycle rule is what keeps them finite.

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
directory, by a digest of the case; 101 and 19 cases, every id of `ids`
compared exactly), and the built-in texts
against `extensions/` and `spec/std/`.

The fuzz runner, `_build/default/fuzz/runner.exe`, follows
[`fuzz/README.md`](../fuzz/README.md): `DIR N`, `--stream`, `--canonical`,
`--format STYLE` and `--write STYLE` (with `--indent N --width N`, and
`--stream` for the stream option of spec §11: `Layout.options ~stream:true`,
taken by `Layout.format` and `Layout.write_all`, writes a comma after a single
item too; `--write` applies it to its `"file"`); and `--schema FILE`,
`--schema-check FILE` and `--rule FILE` for the schema decoder, the
schema-file checker and the rules of the official packages and std/uuid. Every parser mode's error line is
`err LINE COLUMN CODE REASON`, `0 0` where there is no place.
