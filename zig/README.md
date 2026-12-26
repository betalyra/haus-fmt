# haus for Zig

The Zig binding of the haus data format, for Zig 0.17, with a C ABI
(`libhaus`, [`include/haus.h`](include/haus.h)) for C and every language that
calls C.

It is also the project's check of its specification. It is written from the
specification ([`../spec`](../spec)) and the conformance suite
([`../test-suite`](../test-suite)) only, never from another binding's code:
where the spec wasn't complete or clear, the choice made is noted (and checked
against the Lean reference, `haus-ref`, as a black box). It implements the
specification's core and its package layer ([`../spec/packages.md`](../spec/packages.md),
draft 0.3): haus 1.0, packages 0.3. For the shape of its public API, it
looked at the other bindings' READMEs and examples, nothing else.

## Install

There is no Zig package registry: each release is a tarball on GitHub.

```sh
zig fetch --save=haus https://github.com/betalyra/haus-fmt/releases/download/zig-v0.1.0/haus-zig-0.1.0.tar.gz
```

```zig
// build.zig
const haus = b.dependency("haus", .{ .target = target, .optimize = optimize });
exe.root_module.addImport("haus", haus.module("haus"));
// libhaus and haus.h, for C code in the same build:
exe.root_module.linkLibrary(haus.artifact("haus"));
```

A C project builds the library from this directory (or takes it from the
release, built for several targets):

```sh
zig build -Doptimize=ReleaseSafe                       # zig-out/lib/libhaus.a, zig-out/include/haus.h
zig build -Doptimize=ReleaseSafe -Dlinkage=dynamic     # libhaus.so / .dylib / haus.dll
cc app.c $(PKG_CONFIG_PATH=zig-out/lib/pkgconfig pkg-config --cflags --libs haus)
```

The static library carries Zig's compiler runtime, so any C toolchain links
it; it needs no libc.

The released library is built ReleaseSafe, the mode CI tests: where Zig's
checks catch a bug (an overflow, an index out of bounds), the program stops,
and ReleaseFast would go on with undefined behaviour. It costs about a quarter
of the speed, and no size.

## What is implemented

| | |
|---|---|
| Values, equality, order (§1, §2) | `Value`, `equals`, `compare` (by canonical bytes) |
| Numbers (§3) | exact: the normalized literal; hex and binary to decimal of any size |
| Strings (§4) | UTF-8, escapes, block strings, control and bidi characters |
| Parser (§1–§8, §17) | `parseAll` (a file), `parse` (one document, `not-one-value`), `parseDocument` (with positions and comments); every error with its code, line and column |
| Streams (§6, §7) | `StreamReader`: chunks of bytes in, values out once their comma arrives, an error after the values before it (from the next call); the text limit for each value and strict mode; the same results for every way of cutting the input |
| Limits (§7) | `Limits`, the spec's defaults, all configurable: the depth, the numbers, and one limit of length, `max_text_length` (16 Mi characters: a text given whole, a value of a stream, a value built in code, and what the formatter and the pretty layout write; `text-too-long`). The depth this binding supports is 256 (`unsupported-depth` above): the parser, writers, formatter, decoder and JSON readers recurse once per level, and at 256 all of them, decoding with rules and codecs too, run on a thread with a 512 KiB stack in ReleaseSafe (tested); a Debug build needs about 2 MiB. `canonical`, `hash`, `equals` and `compare` take any depth, and nothing recurses along the references of a schema |
| Layouts (§11) | `format` (a document's text, spellings as written, comments in pretty), `stringify`, `stringifyAll` (values), and `formatTo`, `stringifyTo`, `stringifyAllTo` and `canonicalTo` into a `std.Io.Writer`, in pieces; pretty with `indent` (at most 16, else `error.Configuration`) and `width`, compact, minimised; `.stream = true` for `format` and `stringifyAll`: the file is a stream, so a single item has a comma after it too (a file of none or several is written as without it) |
| Canonical form and hashes (§12) | `canonical`, `hash`, `hashAll` (SHA-256 of `std.crypto`) |
| Standard modules (§13.2) | `std/time` and `std/uuid`, built in (`official.std_time`, `official.std_uuid`: byte for byte `../spec/std`); their rules are checked by the rule engine (below) |
| Schema files (§14) | `schema.load`: the grammar, names, arities, parameters, spreads, `Stream`, attributes, guarded and growing recursion; warnings (`unknown-attribute`, `deprecated`, `spread-drops-rule`, `uninhabited-type`, `no-json-form`) with their line and column, the first 200 of a schema; the load cost, at most 2²⁴ (`schema-too-large`), and the compile report (`report.write`); every type's id (`Def.id`, §13.3 "Identity") |
| Decoding (§15) | `decoding.decode` to a `Decoded` (a `Secret` is hidden, below), `decoding.encode` (a `Secret` refused unless `.reveal_secrets = true`), `decoding.decodeText`, `TypedStreamReader` (`$[i]` places; the items before an error first, then the error from the next call), `decoding.check` / `checkWith` / `checkReport` (as a checker reports them, §14 "Every error": the hints and every error, each once (two missing fields are two `missing-field` at the record); a document with a syntax or limit error has that one error; a `Stream` is checked item by item, the items' errors before the syntax error that ends it, which has a line and column and no path; nothing below a value that failed at its own level, any error inside a `Secret` one `invalid-secret` at it; `.first = true` stops at the first error, with the hints found before it; at most `max_errors` errors in the whole check, hints not counted, 200 by default, and `CheckReport.stopped` says when it stopped; at most `max_hints` hints, a cap of their own, 200 by default, and `CheckReport.hints_left_out` counts the others). Decoding still ends at the first error |
| Codecs (§13.4) | `Codec(T)`, `Codecs` by type id (`Build.makeCodecs` checks them against a build); std/time as Zig values in `codecs` (below) |
| Rules (spec/rules.md, packages.md §6) | the rule language: loaded with each schema file (`haus.rulelang`), checked on every value of a type with a rule (below) |
| JSON (§16) | `json.importJson` (§16.1), `json.toHausJson` / `fromHausJson` / `fromHausJsonLines` (§16.2), `json.toJson` / `fromJson` (§16.3) |
| Packages (§13.3, packages.md) | `packages.build(gpa, io, entry, options)`: the official packages built in (`official`), packages given as values (`Package`: plain data or a library's bundle), by directory, by folder, or as file trees in code (`packages.Tree`: files embedded with `@embedFile`, or a directory handle); the build's root (`import-outside-root`), checked before the entry file is read; no links followed in relative imports, walked on directory handles; regular files only, checked on the open handle; names spelled as their directory lists them; manifests (the `rules` field of packages 0.2 is `package-manifest`, and so is a name in the reserved scope `@haus-fmt/` that isn't built in), the version check, duplicates (a value and a folder's package of one name with other files too), cycles and the limits, which `Options` can raise (`max_schema_files`, 256; `max_total_bytes` of all files together, 16 MiB; `max_folder_entries`, 4096; `max_listed_entries` of all other directories together, 1,048,576; reading stops there, `too-many-files`); a package's `schema.haus` given as the entry file is that package's schema, and one of the build's packages, given as by its directory (it replaces a folder's copy); the names on the entry file's path from the root must be path names (`import-not-found`); a package given by its directory or as a tree is used instead of one with its name in a folder; messages show paths relative to the root, escaped and never cut, and a relative import as written (quoted, cut at 40, an escape never split) followed by its path from the root (`'./billing/order' ('billing/order.schema.haus')`). This binding belongs to no package manager's ecosystem: it never reads `node_modules` |
| Values built in code (§7, §11) | `values`: `number`, `string`, `bytes`, `array`, `record`, `variant` check what they are given and the limits when a value is built (below) |
| Errors (§17) | `Diagnostic`: code, line and column, message, `path()`, `typeId()`, `cause`; `writeJson` gives the JSON form. `Code` has the 120 codes of `spec/errors.md` |
| C ABI | `include/haus.h`, `src/c_api.zig` (below) |

A decoded `Secret` (`Decoded.secret`, a `Decoded.Hidden`) shows nothing of its
value (spec §15, "Hiding"): `{f}` prints `<redacted>`, `{any}` an opaque
pointer, `std.json` `"<redacted>"`, and `decoding.toValue` (the value without
its schema, for the canonical form, the hash, the writers, `equals` and
`compare`, which take `Value`s only) refuses it with `cannot-encode` at the
secret's place. `reveal()` and `decoding.toValueRevealed` are the explicit
calls that give it out. The encoders with a schema (`decoding.encode`,
`decoding.encodeText`, `json.toJson`) refuse a secret by default (spec §15,
"Encoding a secret"): `cannot-encode` at the secret, its value not shown,
also for a plain value built in code at a `Secret`'s place. With
`.reveal_secrets = true` they write it in full (a program that saves a
document with a secret in it again sets it).

**Values built in code.** Build them with the constructors of `haus.values`
(spec §7, §11): each checks what it is given (`invalid-number`, `cannot-encode`,
`invalid-tag`, `duplicate-key`) and the limits of §7 when the value is built:
each number on its normalized literal (`number-too-long`,
`exponent-too-large`), the depth (`nesting-too-deep`: 256 levels, a record
payload `Tag { … }` one level with its record) and the length, the characters
the value is written as (`text-too-long`: a container whose parts share each
other is refused where it is built). A `values.Built` carries its depth and
length next to the value, so building a container costs one step per part;
`values.of` measures a value that exists (a parsed one) to build from. A
`values.Builder` has limits of its own, for a document longer than the default
ones allow. `canonical`, `hash`, `equals`, `compare` and the writers never fail
on a value built so, but for the text limit of the pretty layout, and a reader
with the same limits reads its text back.

```zig
var d: haus.Diagnostic = .{};
const amount = try haus.values.number(arena, "19.90", &d);
const eur = try haus.values.variant(arena, "EUR", &.{}, &d);
const money = try haus.values.variant(arena, "Money", &.{ amount, eur }, &d);
const text = try haus.stringify(arena, money.value, .{});
```

`Value` itself is a plain union, so a value can still be made without the
constructors (a union literal). That is a programming error (spec §11, "Values
don't change"): the writers check such a value again, as a safety net, with the
constructors' codes, and allow 8 times the text limit of their options (a
parsed value can be written that much longer than its text), which also stops a
value that contains itself.

## Use

```zig
const haus = @import("haus");

var d: haus.Diagnostic = .{};
const parsed = haus.parseAll(gpa, text, .{ .diagnostic = &d }) catch |e| switch (e) {
    error.Haus => {
        std.debug.print("{s} at {d}:{d}: {s}\n", .{ d.code.name(), d.line, d.column, d.message() });
        return e;
    },
    else => return e,
};
defer parsed.deinit();
const h = try haus.hashAll(gpa, parsed.value, .{}); // 64 hex digits
const pretty = try haus.format(gpa, text, .{ .indent = 2, .width = 80 });
defer gpa.free(pretty);
```

With a schema and the packages it imports:

```zig
// @haus-fmt/money, @haus-fmt/geo and @haus-fmt/net are built in, std/time and std/uuid too;
// other packages are given as values (a library's bundle), directories or
// folders.
const build = try haus.packages.build(gpa, io, "order.schema.haus", .{ .values = &.{&acme.bundle} });
defer build.deinit();
const root = build.root.get("Root").?;
const order = try haus.decoding.decodeText(gpa, arena, root, text, .{ .diagnostic = &d });
const total = order.get("total").?; // a Decoded
```

Every function that allocates takes an allocator. Errors are `error.Haus` (a
mistake with a code of spec §17, described by the `Diagnostic` passed in the
options; a decoder's error has its place, `d.path()`, `$.lines[0].qty`) or
`error.OutOfMemory`. `Diagnostic.writeJson` writes an error's JSON form (spec
§17), with `type` where it applies.

## Rules

Every rule about values is written in the rule language
([`../spec/rules.md`](../spec/rules.md), a draft), in a schema file: the
application's own, a package's `schema.haus`, or a standard module's. A
schema file has `chars`, `pattern` and `fn` definitions, and after a variant
type `by … where … ok … bad …`. `schema.load` checks them in the order of
§8 (`rule-invalid`, `rule-too-large`, and `schema-syntax` for their syntax)
and compiles them (`haus.rulelang`); a type's compiled rule is
`Def.lang_rule`. A compile checks the examples against the type's shape and
doesn't run them (§10). Every decode path checks the rule on each value of
the type, after its shape and parts and before its codec, whatever codecs
are set: `decode`, `decodeText`, streams, the check-only mode and
schema-based JSON report `rule-rejected` at the value's place, with the
type's id (`Diagnostic.typeId()`) and the failing condition's message
(§9.3); encoding reports `cannot-encode`, and inside a `Secret` the error is
`invalid-secret`, with no type. No rule is written in Zig, and a program
can't turn one off or replace it (packages.md §6).

```zig
// Money(19.90, Bitcoin): rule-rejected at $[1], type @haus-fmt/money@1#Currency,
// "a currency is three capital letters A-Z, without payload".
```

The standard modules are built in, and a file that imports one loads it from
its schema, with its rules. std/time's types are built in as core §15 says:
another shape than the type's tag around one string is `type-mismatch` at the
value, and a string the type's rule rejects is `invalid-time` at the string
(`$[0]` for `Date("2026-02-30")`), not `rule-rejected`. std/uuid's `Uuid` is a
type with a rule like any other (`std/uuid#Uuid`).

Rule text is read and checked without recursion from one definition to
another, and operator chains of any length cost no stack. Patterns,
expressions and binders nest at most 128 levels (§7.6), else `rule-too-large`
where reading stops. A number of more than 1000 characters is
`number-too-long` while the file is read (§3.2); a `by` or `otherwise` text
with a control or bidirectional character, U+2028 or U+2029 is `rule-invalid`,
one of more than 512 characters `rule-too-large` (§4.1).

**Cost (core §14, rules.md §7).** What a schema compiles to is counted before
it is made: its type nodes, members and instances, the programs of its
conditions, and `N` entries and `P × (P + R)` for each use of a pattern. A
schema, all its files together, loads at most 2²⁴ (`schema.Cost`), else
`schema-too-large`. The conditions of a clause compile to one program in which
equal operations are one, so each is computed at most once for a value: at
most 96 operations for a value and 64 steps for each character. A pattern is
matched in one pass by its position automaton, kept as rows of bits (what may
follow each position, and who reads each class of characters), with a table
for ASCII; its captures are read off the places where the match went from one
part of the pattern to the next. `report.write` prints the compile report of
rules.md's Appendix B (`zig-out/bin/haus-rule-runner --report FILE…`).

## Packages

`packages.build` compiles a schema with the packages it is given
([`../spec/packages.md`](../spec/packages.md)). A package's rules are in its
`schema.haus` and come with it:

- The **official packages** (`@haus-fmt/money`, `@haus-fmt/geo`, `@haus-fmt/net`) are built
  in (`haus.official`, byte for byte the files of `../extensions`) and part
  of every build: a schema imports them by name. A package given with an
  official name (as a value, by its directory or in a folder) must be byte
  for byte the built-in one, else `duplicate-package`, whether a schema
  imports it or not. An import of `@haus-fmt/uuid`, which is no package any
  more, that no package given answers is `import-not-found` with the hint to
  import `std/uuid` (core §13.2).
- **Packages as values** (`Options.values`): `Package.make(manifest, schema)`
  from plain data (no file checks), or a library's **bundle**, a `Package`
  with the bundles of the packages it imports (`imports`). Two packages with
  one name and other texts are `duplicate-package`.
- **Packages from files** (`packages`, `folders`, `trees`): a package's
  directory, a folder of them, or a tree of files given in code.
- **The `rules` field** of packages 0.2 in a manifest is `package-manifest`
  at the import that reaches the package (a package in a folder that no
  import reaches is not checked).
- An error in a package's `schema.haus` (a rule that doesn't load,
  `rule-invalid`) names the package in its message; its line and column are
  in that file.

A schema loaded from text (`schema.load`) imports the standard modules only;
its rules are checked as a build's are.

## Codecs

A codec (spec §13.4) lets the application choose the Zig type of a named type
without arguments. It is selected by the type's **id**: `@haus-fmt/money@1#Money`
for a package's type, `std/time#Date`, `prelude#Decimal`, and, for a file
outside a package, `./` and its path from the build's root without
`.schema.haus`, the same in every binding (spec §13.3,
`packages.identity.file-prefix`): `./order#Order` for `order.schema.haus` at
the root, `./billing/order#Order` for `billing/order.schema.haus`. A schema
loaded from text has no file name: its ids are `./schema#Name`. The names on
the entry file's path from the root (its directories and its own name) must
be path names as an import spells them (a letter, digit, `_` or `-`, then
letters, digits, `_`, `-` or `.`): `My Schema.schema.haus` is
`import-not-found`, before it is read. A package's `schema.haus` given as the
entry file has the package's ids, and the package is one of the build's
(`packageList`): it counts as a package given by its directory, so it
replaces a copy of its name found in a folder, and a copy with other files
given by its directory or as a value is `duplicate-package`. Without a codec a value
decodes to its default host type, which keeps the value: a `Decimal` as its
exact text, a std/time value as its checked text.

```zig
const Amount = struct { cents: i128, currency: [3]u8 };

const cents = haus.Codec(Amount).init("@haus-fmt/money@1#Money", decodeAmount, encodeAmount);
// fn decodeAmount(arena: Allocator, d: Decoded, reason: *Reason) !Amount
// fn encodeAmount(arena: Allocator, a: Amount, reason: *Reason) !Decoded

var codecs = try build.makeCodecs(gpa, &.{ cents.erased(), haus.codecs.time.date.erased() }, &conf);
defer codecs.deinit(gpa);
const d = try haus.decoding.decodeText(gpa, arena, root, text, .{ .codecs = &codecs });
const amount: Amount = cents.get(d.get("total").?).?;
// Encoding: put host values back with `wrap`, then encode with the same codecs.
const total = try cents.wrap(arena, amount);
```

The contract, as this binding keeps it:

- A codec runs after the type's schema, its rule included, on what the
  schema decoded: it can reject more values, never fewer, and it carries no
  rule of its own (packages.md §7). A codec fails with
  an error of its own (`return error.NotTaken`, or
  `return reason.fail(error.NotTaken, "{s} is not taken", .{tag})` with a
  message; `reason.reject("…", .{})` fails with `error.Rejected`): that is
  `codec-rejected` at the type's place, with the message
  `<id> rejects the value: <reason>` (the error's name without one), the id as
  `Diagnostic.typeId()` and the codec's own error as `Diagnostic.cause`
  (§13.4: a Zig error value is what a Zig function fails with; any payload of
  its own the codec keeps itself). Inside a `Secret` it is `invalid-secret` at
  the secret, as every error there is, with no type or cause.
- Any named type without arguments can have one: the prelude's
  (`prelude#Decimal`, in every package's types too), std/time's, a
  package's, the application's own; and the type a value is decoded with
  (decoding `CHF` as a `Currency` runs the `Currency` codec).
- Codecs run from the inside out: a codec receives the host values of the
  codecs inside its type (a `Money` codec sees the `Currency` codec's value),
  and each host value keeps what the schema decoded (`Decoded.schemaValue()`).
  The first rejection, the innermost, is the error.
- A rule is no codec: it runs before the codecs of its type, on what the
  schema decoded (`Decoded.schemaView`), never on what an inner codec made of
  it. So `Money(19.90, Bitcoin)` is `rule-rejected` (type
  `@haus-fmt/money@1#Currency`) whatever codec is set for `Currency` or
  `Money`. The rule reads that only where it looks (its tag and binders),
  without copying the value, so nested ruled types cost the same with codecs
  as without.
- A codec applies wherever its type occurs: inside imported packages' types,
  for a record case's payload (`Shipped Address`), in typed streams. A decoded
  value always has a place of its own for a host value (`Decoded.host`), so
  `codec-unreachable` never happens here.
- `encode` writes a host value with its codec's `encode`, then checks the
  value written with the type and the codecs passed (`.codecs`): a value a
  codec rejects is `cannot-encode` at the codec's type's place (inside a
  `Secret`, `invalid-secret` at the secret, without the codec's reason), so
  decode, encode, decode is the same as decode.
- `Codecs.init` rejects two codecs for one id (`error.DuplicateCodec`);
  `Codecs.check` (and `Build.makeCodecs`, which makes and checks a set for a
  build) rejects a codec for a generic type or a `Stream`, which would never
  run (`error.Configuration`: `Log is a Stream: set the codec for Entry`).
- `decoding.unusedCodecs(arena, &codecs, schemas)` (or
  `build.unusedCodecs(arena, &codecs)`) gives the `unused-codec` warnings: a
  codec whose id no type has (`@haus-fmt/money@2#Money` with a schema that
  imports major 1) never runs. Once per id, at no place; decoding is
  unchanged.
- `json.toJson` takes host values (it encodes them first); `json.fromJson`
  gives the default host types: `decoding.applyCodecs` runs the codecs on its
  result.

### Codecs this binding ships (`haus.codecs`)

None is on unless the application lists it.

| Codec | Type | Zig type | Drops (spec §13.4) |
|---|---|---|---|
| `time.date` | `std/time#Date` | `Date` (year, `std.time.epoch.Month`, day; `epochDay`, `weekday`) | nothing |
| `time.year_month` | `std/time#YearMonth` | `YearMonth` | nothing |
| `time.time_of_day` | `std/time#Time` | `TimeOfDay` (nanoseconds) | trailing zeros of a fraction (`.250` is written `.25`) |
| `time.date_time` | `std/time#DateTime` | `DateTime` | the same |
| `time.instant` | `std/time#Instant` | `Instant` (with its offset; `timestamp()`) | the same, and `+00:00` is written `Z` |
| `time.instant_timestamp` | `std/time#Instant` | `std.Io.Timestamp` (UTC) | also the offset: written with `Z` |
| `time.duration` | `std/time#Duration` | `std.Io.Duration` | how the time is split (`PT90M` is written `PT1H30M`); rejects years, months, weeks and days, which have no fixed length |

Where a codec drops something, encoding writes a value that means the same but
isn't equal, with another canonical form and hash: hash and sign parsed values.

## C ABI

[`include/haus.h`](include/haus.h) documents every function. In short:

| | |
|---|---|
| Text in, text out | `haus_canonical`, `haus_hash_all`, `haus_format` (a layout, `HAUS_STREAM` or'ed in for a stream) |
| Docs and values | `haus_parse`, `haus_parse_all`, `haus_doc_count`, `haus_doc_value`; `haus_kind`, `haus_number` (the normalized literal), `haus_string`, `haus_bytes`, `haus_len`, `haus_array_get`, `haus_record_key`, `haus_record_value`, `haus_record_get`, `haus_variant_tag`, `haus_variant_arg`, `haus_secret_reveal`, `haus_number_int64`, `haus_number_double` |
| Building | `haus_doc_new`; `haus_new_number` (any spelling, `invalid-number`), `haus_new_string` (`cannot-encode`), `haus_new_bytes`, `haus_new_array`, `haus_new_record` (`duplicate-key`), `haus_new_variant` (`invalid-tag`); each checks the limits of §7 when the value is built (`nesting-too-deep`, `text-too-long`: a doc records the depth and length of what is built in it) |
| Writing, comparing | `haus_stringify` (layout, indent, width), `haus_stringify_doc` (`HAUS_STREAM` as for `haus_format`), `haus_value_canonical`, `haus_value_hash`, `haus_value_equals`, `haus_value_compare` |
| Writing in pieces | `haus_canonical_to`, `haus_format_to`, `haus_stringify_to`, `haus_stringify_doc_to`, `haus_value_canonical_to`: into a function of the program (`haus_write`), which can stop them (`HAUS_STOPPED`) |
| Limits (§7) | `haus_limits`, `haus_limits_default`; `haus_parse_all_limits`, `haus_doc_new_limits`, `haus_encode_limits`, and the streams take them |
| JSON | `haus_import_json`, `haus_to_haus_json`, `haus_from_haus_json`; with a type `haus_type_to_json`, `haus_type_from_json` |
| Schemas | `haus_schema_load` (text; it imports std/time and std/uuid), `haus_schema_build` (a file, with the official packages built in, packages as values (`haus_package_value`), by directory, folder or in-memory trees, and a root), `haus_schema_warning_count`/`_warning`/`_warnings_left_out`, `haus_schema_type`, `haus_type_id`, `haus_type_is_stream`; `haus_decode`, `haus_decode_text`, `haus_encode` (flags: `HAUS_REVEAL_SECRETS`), `haus_check_text` (the hints, at most `HAUS_CHECK_MAX_HINTS` (200), `haus_issues_hints_left_out` counting the others, and every error, at most `HAUS_CHECK_MAX_ERRORS` (200) in the whole check, `haus_issues_stopped` when it stopped there; a syntax or limit error has an empty path, and its line and column), `haus_check_text_first` (the hints before the first error, and that error), and the one-call `haus_check`, `haus_to_json`, `haus_from_json`; the encoders (`haus_encode`, `haus_type_to_json`, `haus_to_json`, `haus_from_json`) take `int flags` and refuse a `Secret` (`cannot-encode` at it) unless it has `HAUS_REVEAL_SECRETS` |
| Streams | `haus_stream_new`, `haus_typed_stream_new` (a `Stream` type), both strict or not and with limits, `haus_stream_push` (an error after some values comes from the next call), `haus_stream_end` |

**Statuses.** `HAUS_OK`, `HAUS_ERROR` (the `haus_error` has the code of §17,
line, column, message and, for a decoder, encoder or JSON reader, the place:
`$.lines[0].qty`; `haus_last_path` has a path longer than the struct holds), `HAUS_OUT_OF_MEMORY`, `HAUS_INVALID_ARGUMENT` (a NULL
pointer, a negative indent or width, an indent above 16, an unknown layout, a type that doesn't fit
the call, such as a `Stream` type for `haus_decode`), `HAUS_SCHEMA_ERROR`
(a mistake in a schema file or a build), `HAUS_STOPPED`. The error pointer may be NULL. A
`rule-rejected` error has the rule's message, its `path` and the type's
`type_id`, and `haus_error_json` writes an error's JSON form (spec §17). A
check's `haus_issue` has `type_id` too.

**Rules and codecs in C.** Rules are checked as in Zig, with nothing to set
up: they are in the schemas. The C ABI has no codecs: a codec chooses a host
type, and a C program reads `haus_value`s, so it converts them itself after
decoding, and a codec's extra rejections are checks it can make there.

**Ownership.** Text the library returns is freed with `haus_free(ptr, len)`.
Every handle has its own free function (`haus_doc_free`, `haus_schema_free`,
`haus_stream_free`, `haus_issues_free`; NULL is fine). A `haus_value` is
borrowed from the `haus_doc` that holds it: values are never freed one by one.
Builders share the values they are given, and `haus_decode`/`haus_encode` may
share parts of their input: keep those docs alive while the new value is used.
A `haus_type` is borrowed from its schema; docs that schema functions return
don't refer to the schema, but a typed stream does. Structs have reserved
members for later versions: set one that you fill to zero first.

**Threads.** Nothing is kept between calls but the last long path of each
thread (`haus_last_path`). Every function may run on several threads at
once; a schema, its types and a doc no longer built into may be read from
several threads; a doc being built into, and a stream, belong to one thread at
a time.

In what `haus_decode`, `haus_decode_text`, `haus_type_from_json` and typed
streams give, a `Secret` is a value of its own kind, `HAUS_SECRET` (spec §15):
the accessors see nothing in it, every writer, the canonical form, the hash,
equality and order reject it (`cannot-encode`, with the secret's place in
`path`: `$.pin`, `$[0].pin` for a doc's values; for equality and order the
message says which operand), and `haus_secret_reveal` is the one call that gives
out its value. `haus_encode` gives the data to write, in full, only with
`HAUS_REVEAL_SECRETS` (a HAUS_SECRET value or a built value at a `Secret`'s
place is refused without it). The C ABI is tested
from C, every function and status ([`test/c_api_test.c`](test/c_api_test.c)),
and from Zig.

## Examples

[`examples/`](examples): the same steps and files as the other bindings'
examples (`../examples`).

- [`quickstart.zig`](examples/quickstart.zig): a thread checked by its
  schema, a comment decoded, changed and encoded, an error with its place.
- [`order.zig`](examples/order.zig): an order with `@haus-fmt/money` and
  `@haus-fmt/geo` (built in), decoded plainly and with the application's
  codecs (cents, GeoJSON order, a `Date`), encoded back, `Currency`'s rule
  rejecting a currency and a codec rejecting an amount.
- [`c/quickstart.c`](examples/c/quickstart.c): the quickstart in C through
  `haus.h`, with the same output.

```sh
zig build quickstart        # or: order, quickstart-c
zig build examples          # all of them, their output checked against examples/*.out
```

## Build and test

```sh
zig build test      # unit tests, the C ABI's tests (Zig and C), the built-in texts and their rules' examples, the memory that values and schemas hold, the conformance suite
zig build suite     # the conformance suite alone, with a count per file kind
zig build examples  # the examples, their output checked
zig build fuzz-runner -Doptimize=ReleaseSafe -Dcpu=baseline   # zig-out/bin/zig-runner, for ../fuzz
zig build rule-runner -Doptimize=ReleaseSafe && node ../test-suite/rules/check.ts -- zig-out/bin/haus-rule-runner   # the rules suite (spec/rules.md, Appendix A)
zig build           # zig-out/lib/libhaus.a, zig-out/include/haus.h, zig-out/lib/pkgconfig/haus.pc
```

The suite runner (`test/suite.zig`) runs `valid/`, `invalid/`, `positions/`,
`equality/`, the schema and schema-based JSON cases encoded with and without
`reveal_secrets` (their `secrets`), the stream cases (whole, byte by byte, character by character, and
split at every position), the format suite with its idempotence and round-trip
checks, `schema/invalid/`, `schema/*.cases.haus` (also with every attribute
removed), `stream/typed.cases.haus`, `check/cases.haus`, `json/`,
`packages/cases.haus` and `packages/rules.haus` (every case, `official-…` ones
too, and the type ids of `ids`; again with their packages given as file trees; the `npm` and `cargo`
cases and, on Windows, the `os: "unix"` ones are skipped with a count).
`test/rules.zig` checks that the built-in official packages and standard
modules are byte for byte the files of `../extensions` and `../spec/std`, and
runs every example of their rules through decoding, encoding and the
check-only mode, with and without a codec for the type.

## Releases

A tag `zig-vX.Y.Z` (the version of `build.zig.zon`) runs
[`.github/workflows/zig-release.yml`](../.github/workflows/zig-release.yml): it
tests, packs `zig/` as `haus-zig-X.Y.Z.tar.gz` (Zig can't fetch a package from
a subdirectory of a repository) with its hash in the release notes, and attaches
`libhaus` for Linux (glibc, musl), macOS and Windows, static and shared,
built ReleaseSafe.

## Fuzzing

`zig-out/bin/zig-runner` speaks the protocol of [`../fuzz`](../fuzz): the parser,
the stream reader, the canonical form, the formatter (`--format`), the value
writers (`--write`; both with `--stream`, the stream option of spec §11, which
`--write` applies to its `"file"`), and the schema modes `--schema FILE`, `--schema-check FILE`,
`--time FILE` and `--json MODE FILE`, and the API modes `--build FILE` (the C
ABI's builders), `--build-value FILE` (Zig's constructors, `haus.values`),
`--imports FILE` and `--rule FILE` (the types of the built-in `@haus-fmt/money`,
`@haus-fmt/geo`, `@haus-fmt/net` and `std/uuid`, their rules in their schemas); `--time FILE`
checks std/time's strings with the rule engine. It is registered as `zig` and `zig-stream` in
`fuzz/src/runners.ts` and `fuzz/src/format.ts`, as `zig` in `schema.ts`,
`schema-check.ts`, `time.ts`, `json.ts`, `imports.ts` and `rules.ts`, and as
`zig` and `zig-value` in `build.ts`.
