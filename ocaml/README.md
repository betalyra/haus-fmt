# haus in OCaml (clean-room test implementation)

An implementation of haus written from [`spec/`](../spec) and the
[conformance suite](../test-suite). Its purpose is to test the specification:
where the spec text was ambiguous or silent, the choice made is a finding in
[`plans/ocaml-findings.md`](../plans/ocaml-findings.md). It is not published.

```ocaml
open Haus

let value = Parser.parse {|{ id: 7, tags: ["a", "b"] }|}
let text = Layout.write Layout.Pretty value
let hash = Canonical.hash value

let schema = Schema.check_text "type Order = { id: Int, tags: Array String, key?: Secret String }"
let order = Option.get (Schema.find schema "Order")

let () =
  match Decode.decode_value order value with
  | Ok decoded ->
      print_endline (Decoded.to_string decoded);
      print_endline (Layout.write Layout.Compact (Decode.encode order decoded))
  | Error e -> Printf.printf "%s at %s: %s\n" e.code e.path e.message
```

A mistake in a text, a schema or a value built in code raises
`Error.Haus_error`, with the code of [`spec/errors.md`](../spec/errors.md), a
message and a place. `Decode` gives its errors as results or issues, and
`Decode.encode` raises `Decode.Failed`. `Invalid_argument` is only for a
misuse of the functions themselves: a negative limit or indent,
`Stream.push` after `Stream.finish`, `make_exn` of `Host`.

## Text (§1 to §12)

- **`Limits`** has the four limits of §7: depth (256), characters in a number
  (1000), exponent (6144) and the text limit (16 Mi characters). Every function
  that reads, builds, formats or encodes takes `~limits`.
- **`Parser.parse`** reads a document, `Parser.parse_all` every value of a file.
  The text's characters are counted before it is parsed (`text-too-long`).
- **`Stream`** reads a stream in pieces: `Stream.values` turns a sequence of
  strings into a sequence of values, `Stream.pieces_of_channel` reads a channel
  for it, and `Stream.push` and `Stream.finish` are for a program that gets its
  input in callbacks. Values and the first error come in the order of the
  stream, whatever the pieces are. The reader holds the text of the open item,
  one byte for each open bracket, and at most 64 KiB more; `~strict:true`
  requires the comma after the last value.
- **`Value`** builds values. Its constructors check what they build and take
  `~limits`. Each container records its length as it is written out and its
  depth (`Value.length`, `Value.depth`), one addition per part, so a value
  whose arrays share an element is refused where it first gets too long.
  `Value.Unsafe` builds without checks, for code that has checked already.
- **`Layout`** formats documents (`format`: comments kept in pretty) and writes
  values (`write`, `write_all`), as a string or, with `_to`, into an
  `Output.sink`: a `Buffer`, an `out_channel` or a function that takes pieces.
  The text limit applies to what the formatter writes, and to values written in
  pretty.
- **`Canonical`** gives the canonical form (`canonical`, or `write` into a
  sink), `hash`, `hash_all`, `equals` and `compare`.

**Work (§7.1).** Every path is O(n log n) in its input. Keys and names are
found in balanced trees (`Keys`, `Ptbl`), never in a hash table, as OCaml's
`Hashtbl.hash` has collisions whatever its seed. A number is counted before it
is converted, and hex digits are converted 32 bits at a time. What a message
quotes is escaped and cut at 40 characters, and only those are looked at.

**Depth.** The parser, the writers and the decoder take one step of the stack
for each level. OCaml 5 runs OCaml code on stacks that grow on demand, on
every domain alike, so the supported depth is 100,000
(`Limits.max_supported_depth`; a larger one is `unsupported-depth`). The
canonical form, hashing, `equals` and `compare` take any depth.

## Schemas and decoding (§13 to §15)

- **Loading.** `Schema.check_text` compiles a schema text, `Packages.compile`
  one with its imports. Each type of a definition or an instance is made once
  (`Types`), spreads copy references, and aliases are followed once. The load
  cost of §14 is paid before the work it stands for (`Load_cost`; the budget is
  2^24, `schema-too-large`), one budget for all files of a schema. `cost` is
  what a schema took, `compile_report` its lines as in Appendix B of the rules.
  `warnings` are those of the entry file, each `Schema.file` has its own, at
  most 200 in all (`warnings_left_out` counts the others).
- **Decoding.** `Decode.decode_value` gives a decoded tree (`Decoded.t`; OCaml
  has no code generator) or the first error. A value costs steps in proportion
  to its characters, whatever the schema; a meter ends a decode with
  `step-budget` past what §15 allows (101 for each value, 65 for each
  character, 1024 once).
- **Checking.** `Decode.read_text` checks a text with every error or only the
  first, and with hints; `Decode.read_stream` does the same for a stream in
  pieces, in bounded memory. A check stops after 200 errors, and reports 200
  hints and counts the others; a `Decode.Stopped` issue says so. Long keys are
  cut in the paths of issues; the error of `decode_value` has them whole
  (`~cut:false` gives that for texts too).
- **Encoding.** `Decode.encode order decoded` writes a decoded tree back as a
  value of its type. It checks what it writes as the constructors of `Value`
  do, and then as decoding does, the rules too: a value the type doesn't
  accept is `cannot-encode` at its place, a field that a closed record doesn't
  list `unknown-field`, and anything wrong inside a `Secret` `invalid-secret`.
  A field that an open record doesn't list is left out. A plain value in a tree
  built in code that stands where the type has a `Secret` is refused as one.
- **Secrets.** A `Secret` is held in a closure. `Decoded.to_string` and
  `Decoded.pp` show `<redacted>`, at any depth, `encode` refuses it without
  `~reveal_secrets:true`, and comparing, hashing or marshalling a tree with one
  with the standard library raises an exception. An error inside a secret is
  `invalid-secret` at the secret; one about a value where a type holds a secret
  names only the kind of the value.
- **Standard modules** are built in from the texts of `spec/std/`
  (`Official.std`). The types of `std/time` are built-in types; `std/uuid` is an
  ordinary file with the ids `std/uuid#Uuid`.
- **`Host`** has a private string type for each of `Decimal`, the types of
  `std/time` and `Uuid`.

## Packages (§13.3, packages 0.3)

Package values come from directories, folders, file trees or plain data
(`Packages.read_dir`, `read_folder`, `read_tree`, `make`; a tree is the names
its top lists and a reader of its files, `dir_tree` or `files_tree`, checked as
a directory is). The official packages `@haus-fmt/money`, `@haus-fmt/geo` and
`@haus-fmt/net` are built in byte for byte (`Official`), their rules in their
schemas. `compile` follows relative imports, with the root option, links, exact
spellings and the file checks of §13.3.

- A manifest with the field `rules` of packages.md 0.2 is `package-manifest` at
  the import that reaches the package. A name in the scope `@haus-fmt/` that
  isn't an official package built in is `package-manifest` (in a folder:
  skipped). `import @haus-fmt/uuid` is `import-not-found`, saying to import
  `std/uuid` (§13.2).
- A package given by its directory or as a tree is used instead of one of its
  name found in a folder; a package value replaces none (two of one name with
  other files are `duplicate-package`).
- Reading stops at the limits of §13.3, `too-many-files`, which `~limits`
  (`Packages.limits`) can raise, but for the 1 MiB of a schema text, given in
  code too (`file-too-large`): 256 schema files, 16 MiB of all files
  together (those given as values too), 4096 entries in a folder of packages,
  and 1,048,576 in the other directories a build lists. Directories are read
  one entry at a time.
- A package's `schema.haus` given as the entry file (its directory lists
  `package.haus`) is that package's schema, read as `read_dir` reads it: its
  types have the package's ids (`@acme/orders@1#Order`), it is among the
  packages the schema reaches, a relative import in it is `package-path`, and a
  package given with its name and other files is `duplicate-package`.
- The id of a type in a file outside a package is `./` and its path from the
  root without `.schema.haus`, then `#` and the name (`./billing/order#Order`);
  an entry file not so named keeps its whole name (`./app.haus#Root`), and a
  schema text given in code is `./schema`. The names from the root to the entry
  file must be path names (`[A-Za-z0-9_-][A-Za-z0-9_.-]*`), else
  `import-not-found` naming the name, before the file is read.
- A message about a relative import shows it as written (quoted, at most 40
  characters) and then its path from the root
  (`./billing/order (billing/order.schema.haus): …`). An error inside an
  imported file is reported at the import, its message starting with each
  import of the chain and the place in that file (`./a (5:9): ./b (3:7): …`).

The walk down a relative import's names can't be made on handles: OCaml's
`Unix` has no `openat` (§13.3, "walk-by-handle"). Each name is checked with
`lstat` and the directory's listing, and the file is opened and checked on its
handle (a regular file, the device and inode `lstat` saw). On Linux the opened
file's path, read from `/proc/self/fd/N`, must also be the real path the walk
checked, inside the root. **On macOS there is no such check, and a race is
left:** a directory on the path swapped for a symbolic link between the walk
and the open can still be followed there (the file opened is still checked to
be a regular file).

## The rule language ([`spec/rules.md`](../spec/rules.md))

- `Rule_parser` reads `chars`, `pattern` and `fn` definitions and a type's
  `by … where … ok/bad`, at most 128 levels deep.
- `Rule_load` takes the definitions in source order through the steps of §8,
  and then the functions that no definition calls. What a pattern or a program
  costs is paid before the work.
- `Rule_program` finds the kinds and intervals of expressions and turns the
  conditions of a clause into a list of operations, equal ones once.
- `Rule_auto` lays a pattern out as an automaton on rows of bits, proves that
  no text has two readings, and makes a DFA of it if one fits a bound that the
  pattern's cost gives. Matching is one pass over the text, with a trail of the
  tags crossed for each live state.
- `Rule_eval` checks a value on numbered slots: the tag clause, then the
  clause of its case. Integers are 64 bits wide, which the interval check makes
  exact, and 128 bits for a text longer than the default text limit.
- `Rule_batch` and `fuzz/rule_runner.exe` are the batch runner of Appendix A.

Every rule, those of `std/time` and `std/uuid` included, is checked by this
engine; there is no code of its own for particular types.

## Not implemented

JSON (§16; `Json_out` writes the form of the test suite's `.jsonl` files, for
the tests), and codecs beyond what the tests need: a codec is a function on the
decoded tree whose host value is a wrapper, `Decode.Hosted`, and runs after the
type's rule; there is no `unused-codec`, `codec-unreachable` or `cannot-encode`
from a codec.

## Build and test

Needs OCaml 5 with dune and [digestif](https://github.com/mirage/digestif)
(SHA-256), its only dependency besides OCaml's own `unix` library (for the
file checks of packages).

```sh
cd ocaml
dune build                    # library (src/), tests (test/), fuzz runner (fuzz/)
dune build bench/speed.exe    # the speed benchmark (../bench/README.md), which needs Yojson
dune test                     # the conformance suite, unit tests, loading, the memory held and the rules suite
./_build/default/test/suite.exe   # the suite alone, pass counts per directory (VERBOSE=1 for every failure)
./_build/default/test/rules_bench.exe 1   # the time of std/time's rules, for each type
./_build/default/fuzz/rule_runner.exe DIR N   # the rules batch runner (spec/rules.md, Appendix A)
node ../test-suite/rules/check.ts -- ./_build/default/fuzz/rule_runner.exe
```

The suite runner covers `valid/`, `invalid/`, `positions/`, `equality/`,
`stream/` (with `typed`), `format/`, `schema/` (also with every attribute
removed) and `schema/invalid/`, `check/`, `packages/cases.haus` and
`packages/rules.haus` (file trees written once under the temporary directory,
by a digest of the case; every id of `ids` compared exactly), and the built-in
texts against `extensions/` and `spec/std/`.

The fuzz runner, `_build/default/fuzz/runner.exe`, follows
[`fuzz/README.md`](../fuzz/README.md): `DIR N`, `--stream`, `--canonical`,
`--format STYLE` and `--write STYLE` (with `--indent N --width N`, and
`--stream` for the stream option of spec §11), and `--schema FILE`,
`--all-errors FILE`, `--schema-check FILE` and `--rule FILE` for the decoder,
the checker, schema files and the rules of the official packages. Every parser
mode's error line is `err LINE COLUMN CODE REASON`, `0 0` where there is no
place.
