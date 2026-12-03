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
draft 0.2): haus 1.0, packages 0.2. For the shape of its public API, it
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
zig build -Doptimize=ReleaseFast                       # zig-out/lib/libhaus.a, zig-out/include/haus.h
zig build -Doptimize=ReleaseFast -Dlinkage=dynamic     # libhaus.so / .dylib / haus.dll
cc app.c $(PKG_CONFIG_PATH=zig-out/lib/pkgconfig pkg-config --cflags --libs haus)
```

The static library carries Zig's compiler runtime, so any C toolchain links
it; it needs no libc.

## What is implemented

| | |
|---|---|
| Values, equality, order (§1, §2) | `Value`, `equals`, `compare` (by canonical bytes) |
| Numbers (§3) | exact: the normalized literal; hex and binary to decimal of any size |
| Strings (§4) | UTF-8, escapes, block strings, control and bidi characters |
| Parser (§1–§8, §17) | `parseAll` (a file), `parse` (one document, `not-one-value`), `parseDocument` (with positions and comments); every error with its code, line and column |
| Streams (§6, §7) | `StreamReader`: chunks of bytes in, values out once their comma arrives; the value limit and strict mode; the same results for every way of cutting the input |
| Limits (§7) | `Limits`, the spec's defaults, all configurable; the depth this binding supports is 256 (`unsupported-depth` above): the parser, writers, formatter, decoder and JSON readers recurse once per level, and at 256 all of them run on a thread with a 512 KiB stack in ReleaseSafe and ReleaseFast (tested; decoding with codecs needs 1 MiB there, also tested); ReleaseSmall needs more than 512 KiB, and a Debug build about 2 MiB. `canonical`, `hash`, `equals` and `compare` take any depth |
| Layouts (§11) | `format` (a document's text, spellings as written, comments in pretty), `stringify`, `stringifyAll` (values); pretty with `indent` and `width`, compact, minimised; `.stream = true` for `format` and `stringifyAll`: the file is a stream, so a single item has a comma after it too (a file of none or several is written as without it) |
| Canonical form and hashes (§12) | `canonical`, `hash`, `hashAll` (SHA-256 of `std.crypto`) |
| std/time (§13.2) | `time.check(kind, text)`: the std/time rule |
| Schema files (§14) | `schema.load`: the grammar, names, arities, parameters, spreads, `Stream`, attributes, guarded and growing recursion; warnings (`unknown-attribute`, `deprecated`, `no-json-form`) with their line and column; every type's id (`Def.id`, §13.3 "Identity") |
| Decoding (§15) | `decoding.decode` to a `Decoded` (a `Secret` is hidden, below), `decoding.encode`, `decoding.decodeText`, `TypedStreamReader` (`$[i]` places; items are read one at a time, so an item's error comes before a syntax error in a later item), `decoding.check` / `checkWith` / `checkReport` (as a checker reports them, §14 "Every error": the hints and every error, each once (two missing fields are two `missing-field` at the record); a document with a syntax or limit error has that one error; a `Stream` is checked item by item, the items' errors before the syntax error that ends it, which has a line and column and no path; nothing below a value that failed at its own level, any error inside a `Secret` one `invalid-secret` at it; `.first = true` stops at the first error, with the hints found before it; at most `max_errors` errors in the whole check, hints not counted, 200 by default, and `CheckReport.stopped` says when it stopped). Decoding still ends at the first error |
| Codecs (§13.4) | `Codec(T)`, `Codecs` by type id (`Build.makeCodecs` checks them against a build); std/time as Zig values in `codecs` (below) |
| Packages' rules (packages.md §6, §7) | `Rule`; the official packages' rules built in (`rules`: `iso`, `wgs84`, `rfc9562`), on by default (below) |
| JSON (§16) | `json.importJson` (§16.1), `json.toHausJson` / `fromHausJson` / `fromHausJsonLines` (§16.2), `json.toJson` / `fromJson` (§16.3) |
| Packages (§13.3, packages.md) | `packages.build(gpa, io, entry, options)`: the official packages built in (`official`), packages given as values (`Package`: plain data or a library's bundle), by directory, by folder, or as file trees in code (`packages.Tree`: files embedded with `@embedFile`, or a directory handle); the build's root (`import-outside-root`); no links followed in relative imports; regular files only, checked on the open handle; names spelled as their directory lists them; manifests (their `rules` field too), the version check, duplicates, cycles and the limits; `missing-rule`, shape-only packages and supplied rules; messages show paths relative to the root. This binding belongs to no package manager's ecosystem: it never reads `node_modules` |
| Values built in code (§7, §11) | `values`: `number`, `string`, `bytes`, `array`, `record`, `variant` check what they are given and the default limits when a value is built (below) |
| Errors (§17) | `Diagnostic`: code, line and column, message, `path()`, `typeId()`, `ruleName()`, `cause`, `missing()`; `writeJson` gives the JSON form |
| C ABI | `include/haus.h`, `src/c_api.zig` (below) |

A decoded `Secret` (`Decoded.secret`, a `Decoded.Hidden`) shows nothing of its
value (spec §15, "Hiding"): `{f}` prints `<redacted>`, `{any}` an opaque
pointer, `std.json` `"<redacted>"`, and `decoding.toValue` (the value without
its schema, for the canonical form, the hash, the writers, `equals` and
`compare`, which take `Value`s only) refuses it with `cannot-encode` at the
secret's place. `reveal()` and `decoding.toValueRevealed` are the explicit
calls that give it out; `decoding.encode` and `json.toJson` write it in full,
with its schema.

**Values built in code.** Build them with the constructors of `haus.values`
(spec §7, §11): each checks what it is given (`invalid-number`, `cannot-encode`,
`invalid-tag`, `duplicate-key`) and the default limits of §7 when the value is
built: the length of each string, byte string, key and tag (`string-too-long`,
`key-too-long`, `tag-too-long`), each number on its normalized literal
(`number-too-long`, `exponent-too-large`), the depth (`nesting-too-deep`: 256
levels, a record payload `Tag { … }` one level with its record) and the size,
the values it is written as (`too-many-nodes`, 64 Mi: a container whose parts
share each other is refused where it is built). A `values.Built` carries its
depth and size next to the value, so building a container costs one step per
part; `values.of` measures a value that exists (a parsed one) to build from.
The writers, `canonical`, `hash`, `equals` and `compare` never fail on a value
built so, and a reader with the default limits reads its text back.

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
constructors' codes, and apply the limits of their options (the writers every
limit of §7, the canonical form, `hash`, `equals` and `compare` the node
limit, which also stops a value that contains itself).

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
// @haus-fmt/money, @haus-fmt/geo and @haus-fmt/uuid are built in; other
// packages are given as values (a library's bundle), directories or folders.
const build = try haus.packages.build(gpa, io, "order.schema.haus", .{ .values = &.{&acme.bundle} });
defer build.deinit();
const root = build.root.get("Root").?;
const order = try haus.decoding.decodeText(gpa, arena, root, text, .{ .diagnostic = &d });
const total = order.get("total").?; // a Decoded
```

Every function that allocates takes an allocator. Errors are `error.Haus` (a
mistake with a code of spec §17, described by the `Diagnostic` passed in the
options; a decoder's error has its place, `d.path()`, `$.lines[0].qty`) or
`error.OutOfMemory`; `packages.build` also fails with `error.Configuration`, a
mistake of the program's configuration (no code; its message in
`Options.configuration`). `Diagnostic.writeJson` writes an error's JSON form
(spec §17), with `type`, `rule` and `missing` where they apply.

## Rules in schema files

A schema file may write rules in the rule language
([`../spec/rules.md`](../spec/rules.md), a draft): `chars`, `pattern` and
`fn` definitions, and after a variant type `by … where … ok … bad …`.
`schema.load` checks them in the order of §8 (`rule-invalid`,
`rule-too-large`, and `schema-syntax` for their syntax) and compiles them
(`haus.rulelang`); a type's compiled rule is `Def.lang_rule`. Every decode
path checks it on each value of the type, after its shape and parts and
before its codec: `decode`, `decodeText`, streams, the check-only mode and
schema-based JSON report `rule-rejected` at the value's place, with the
type's id and the failure's message (§9.5); encoding reports
`cannot-encode`, and inside a `Secret` the error is `invalid-secret`. The C
ABI reports these codes as any other.

Rule text is read and checked without recursion: text nested to any depth
and operator chains of any length cost no stack (§7.7), and a function's
body is analysed once per combination of its arguments' kinds (§6.4).

## Packages and their rules

`packages.build` compiles a schema with the packages it is given
([`../spec/packages.md`](../spec/packages.md)):

- The **official packages** (`@haus-fmt/money`, `@haus-fmt/geo`,
  `@haus-fmt/uuid`) are built in (`haus.official`, byte for byte the files of
  `../extensions`) with their rules, and part of every build: a schema
  imports them by name. A package given with an official name (as a value, by
  its directory or in a folder) must be byte for byte the built-in one, else
  `duplicate-package`, whether a schema imports it or not.
- **Packages as values** (`Options.values`): `Package.make(manifest, schema)`
  from plain data (no rules, no file checks), or a library's **bundle**, a
  `Package` with the implementations of its rules (`rules`) and the bundles of
  the packages it imports (`imports`). Two packages with one name and other
  texts are `duplicate-package`.
- **Packages from files** (`packages`, `folders`, `trees`): as before, and the
  rules' documents: each rule a manifest's `rules` field names must have
  `rules/<name>.md`, a regular file (a tree of files names it
  `rules/<name>.md`).
- **The `rules` field** of every package the schema reaches is checked
  (`package-manifest`): a record from a type's name to its rule's name, each
  type defined in the package's schema without parameters and not a `Stream`,
  each name `[a-z][a-z0-9-]*`. A package no import reaches is not checked.
- **Rules are on by default.** Each type a reached package's field names gets
  its rule: the built-in one of an official package, the one the program
  supplies (`Options.rules`, `withRule`) or the one its bundle carries. A rule
  is checked on every value of its type that is decoded, encoded, checked
  (`decoding.check*`) or read from schema-based JSON, before any codec of the
  type and whatever codecs are set, on the value the schema decoded
  (`Decoded.schemaView`: no host values). A rejection is `rule-rejected`, at
  the type's place, with `typeId()` and `ruleName()`; when encoding,
  `cannot-encode`; inside a `Secret`, `invalid-secret`. `Money` has no rule:
  its `Currency` is checked by `iso` (`Money(19.90, Bitcoin)` is
  `rule-rejected` at `$[1]`, type `@haus-fmt/money@1#Currency`).
- **`missing-rule`.** A reached type whose package gives it a rule the program
  has no implementation of fails the build once, at no place, listing every
  such type (`Diagnostic.missing()`, sorted by type id): add the rule
  (`Options.rules`), or take the package **shape-only**
  (`Options.shape_only`, by name, official packages too): its rules are not
  checked. The types reached are those the application's schema files name,
  directly or through other types, in any package.
- A rule supplied for a type its package's field gives no rule (or by another
  name), or for an official package's type, is `error.Configuration`.

```zig
const ulid: haus.Rule = .{ .type_id = "@acme/ids@1#Id", .name = "ulid", .check = checkUlid };
fn checkUlid(d: haus.Decoded, reason: *haus.decoding.Reason) error{Rejected}!void {
    if (d.variant.args[0].string.len != 26) return reason.reject("an id has 26 characters", .{});
}
const b = try haus.packages.build(gpa, io, entry, .{
    .packages = &.{"vendor/ids"},
    .rules = &.{&ulid},                   // or: .shape_only = &.{"@acme/ids"}
});
```

A schema loaded from text (`schema.load`) with an official package's module
(`.module = "@haus-fmt/money@1"`) has its built-in rules too: a rule belongs to
its type id.

## Codecs

A codec (spec §13.4) lets the application choose the Zig type of a named type
without arguments. It is selected by the type's **id**: `@haus-fmt/money@1#Money`
for a package's type, `std/time#Date`, `prelude#Decimal`, and, for a file
outside a package, `local#Name` (a schema loaded from text) or
`./path/from/root.schema.haus#Name` (a file of a build). Without a codec a value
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

- A codec runs after the type's schema and its package's rule, on what the
  schema decoded: it can reject more values, never fewer. A codec fails with
  an error of its own (`return error.NotTaken`, or
  `return reason.fail(error.NotTaken, "{s} is not taken", .{tag})` with a
  message; `reason.reject("…", .{})` fails with `error.Rejected`): that is
  `codec-rejected` at the type's place, with the message
  `<id> rejects the value: <reason>` (the error's name without one), the id as
  `Diagnostic.typeId()` and the codec's own error as `Diagnostic.cause`
  (§13.4: a Zig error value is what a Zig function fails with; any payload of
  its own the codec keeps itself). Inside a `Secret` it is `invalid-secret` at
  the secret, as every error there is, with no type, rule or cause.
- Any named type without arguments can have one: the prelude's
  (`prelude#Decimal`, in every package's types too), std/time's, a
  package's, the application's own; and the type a value is decoded with
  (decoding `CHF` as a `Currency` runs the `Currency` codec).
- Codecs run from the inside out: a codec receives the host values of the
  codecs inside its type (a `Money` codec sees the `Currency` codec's value),
  and each host value keeps what the schema decoded (`Decoded.schemaValue()`).
  The first rejection, the innermost, is the error.
- A package's rule is no codec: it runs before the codecs of its type, on what
  the schema decoded, never on what an inner codec made of it. So
  `Money(19.90, Bitcoin)` is `rule-rejected` (type
  `@haus-fmt/money@1#Currency`, rule `iso`) whatever codec is set for
  `Currency` or `Money`.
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

### The official packages' rules (`haus.rules`)

Built in, on by default; no codecs. Each passes its vectors
(`../extensions/*/rules/*.vectors.haus`, also with `looser` and `reshaped`
codecs and in the check-only mode, run by `zig build test`).

| Rule | Type | |
|---|---|---|
| `money.iso` | `@haus-fmt/money@1#Currency` | three letters A–Z, no payload; a `Money` is checked through its currency |
| `geo.wgs84_lat_lng`, `geo.wgs84_bbox` | `@haus-fmt/geo@1#LatLng`, `#BBox` | latitude −90…90, longitude −180…180; a box's south-west corner not north of its north-east one |
| `uuid.rfc9562` | `@haus-fmt/uuid@1#Uuid` | the lowercase text form of RFC 9562 (8-4-4-4-12 hex digits) |

A rule is handed the value its type's schema decoded, as a `Decoded` with no
host values (`.variant`, `.unknown`, `.float64`, …): the representation every
Zig library on this binding hands a rule. `rules.geo.point` reads a decoded
`LatLng`.

## C ABI

[`include/haus.h`](include/haus.h) documents every function. In short:

| | |
|---|---|
| Text in, text out | `haus_canonical`, `haus_hash_all`, `haus_format` (a layout, `HAUS_STREAM` or'ed in for a stream) |
| Docs and values | `haus_parse`, `haus_parse_all`, `haus_doc_count`, `haus_doc_value`; `haus_kind`, `haus_number` (the normalized literal), `haus_string`, `haus_bytes`, `haus_len`, `haus_array_get`, `haus_record_key`, `haus_record_value`, `haus_record_get`, `haus_variant_tag`, `haus_variant_arg`, `haus_secret_reveal`, `haus_number_int64`, `haus_number_double` |
| Building | `haus_doc_new`; `haus_new_number` (any spelling, `invalid-number`), `haus_new_string` (`cannot-encode`), `haus_new_bytes`, `haus_new_array`, `haus_new_record` (`duplicate-key`), `haus_new_variant` (`invalid-tag`); each checks the default limits of §7 when the value is built (the lengths, `nesting-too-deep`, `too-many-nodes`: a doc records the depth and size of what is built in it), so writing a built value never fails |
| Writing, comparing | `haus_stringify` (layout, indent, width), `haus_stringify_doc` (`HAUS_STREAM` as for `haus_format`), `haus_value_canonical`, `haus_value_hash`, `haus_value_equals`, `haus_value_compare` |
| JSON | `haus_import_json`, `haus_to_haus_json`, `haus_from_haus_json`; with a type `haus_type_to_json`, `haus_type_from_json` |
| Schemas | `haus_schema_load` (text), `haus_schema_build` (a file, with the official packages built in, packages as values (`haus_package_value`), by directory, folder or in-memory trees, packages taken shape-only, rules supplied as callbacks (`haus_rule`), and a root; the packages' rules on by default), `haus_schema_warning_count`/`_warning`, `haus_schema_type`, `haus_type_id`, `haus_type_is_stream`; `haus_decode`, `haus_decode_text`, `haus_encode`, `haus_check_text` (all hints and every error, at most `HAUS_CHECK_MAX_ERRORS` (200) in the whole check, `haus_issues_stopped` when it stopped there; a syntax or limit error has an empty path, and its line and column), `haus_check_text_first` (the hints before the first error, and that error), and the one-call `haus_check`, `haus_to_json`, `haus_from_json` |
| Streams | `haus_stream_new` (strict or not), `haus_typed_stream_new` (a `Stream` type), `haus_stream_push`, `haus_stream_end` |

**Statuses.** `HAUS_OK`, `HAUS_ERROR` (the `haus_error` has the code of §17,
line, column, message and, for a decoder, encoder or JSON reader, the place:
`$.lines[0].qty`), `HAUS_OUT_OF_MEMORY`, `HAUS_INVALID_ARGUMENT` (a NULL
pointer, a negative indent or width, an unknown layout, a type that doesn't fit
the call, such as a `Stream` type for `haus_decode`), `HAUS_SCHEMA_ERROR`
(a mistake in a schema file or a build) and `HAUS_CONFIGURATION_ERROR` (a
mistake of the program's configuration, packages.md §7: no code, a message).
The error pointer may be NULL. A `haus_error` also has `type_id` and `rule`
(`codec-rejected`, `rule-rejected`) and `missing` (`missing-rule`: a line
`TYPE RULE` per type, sorted), and `haus_error_json` writes its JSON form
(spec §17). A check's `haus_issue` has `type_id` and `rule` too.

**Rules and codecs in C.** The C ABI exposes what a C program needs to use a
schema with packages: the built-in rules (nothing to do), shape-only packages,
packages as plain data, and rules of its own as callbacks, which see the value
the schema decoded as a `haus_value`. It has no codecs: a codec chooses a host
type, and a C program reads `haus_value`s, so it converts them itself after
decoding, and a codec's extra rejections are checks it can make there.

**Ownership.** Text the library returns is freed with `haus_free(ptr, len)`.
Every handle has its own free function (`haus_doc_free`, `haus_schema_free`,
`haus_stream_free`, `haus_issues_free`; NULL is fine). A `haus_value` is
borrowed from the `haus_doc` that holds it: values are never freed one by one.
Builders share the values they are given, and `haus_decode`/`haus_encode` may
share parts of their input: keep those docs alive while the new value is used.
A `haus_type` is borrowed from its schema; docs that schema functions return
don't refer to the schema.

**Threads.** No global state. Every function may run on several threads at
once; a schema, its types and a doc no longer built into may be read from
several threads; a doc being built into, and a stream, belong to one thread at
a time. A `haus_rule`'s callback may be called from every thread that
decodes with the schema.

In what `haus_decode`, `haus_decode_text`, `haus_type_from_json` and typed
streams give, a `Secret` is a value of its own kind, `HAUS_SECRET` (spec §15):
the accessors see nothing in it, every writer, the canonical form, the hash,
equality and order reject it (`cannot-encode`, with the secret's place in
`path`: `$.pin`, `$[0].pin` for a doc's values; for equality and order the
message says which operand), and `haus_secret_reveal` is the one call that gives
out its value. `haus_encode` gives the data to write, in full. The C ABI is tested
from C, every function and status ([`test/c_api_test.c`](test/c_api_test.c)),
and from Zig.

## Examples

[`examples/`](examples): the same steps and files as the other bindings'
examples (`../examples`).

- [`quickstart.zig`](examples/quickstart.zig): a thread checked by its
  schema, a comment decoded, changed and encoded, an error with its place.
- [`order.zig`](examples/order.zig): an order with `@haus-fmt/money` and
  `@haus-fmt/geo` (built in), decoded plainly and with the application's
  codecs (cents, GeoJSON order, a `Date`), encoded back, the rule `iso`
  rejecting a currency and a codec rejecting an amount.
- [`c/quickstart.c`](examples/c/quickstart.c): the quickstart in C through
  `haus.h`, with the same output.

```sh
zig build quickstart        # or: order, quickstart-c
zig build examples          # all of them, their output checked against examples/*.out
```

## Build and test

```sh
zig build test      # unit tests, the C ABI's tests (Zig and C), the rules' vectors, the conformance suite
zig build suite     # the conformance suite alone, with a count per file kind
zig build examples  # the examples, their output checked
zig build fuzz-runner -Doptimize=ReleaseSafe -Dcpu=baseline   # zig-out/bin/zig-runner, for ../fuzz
zig build rule-runner && node ../test-suite/rules/check.ts -- zig-out/bin/haus-rule-runner   # the rules suite (spec/rules.md, Appendix A)
zig build           # zig-out/lib/libhaus.a, zig-out/include/haus.h, zig-out/lib/pkgconfig/haus.pc
```

The suite runner (`test/suite.zig`) runs `valid/`, `invalid/`, `positions/`,
`equality/`, the stream cases (whole, byte by byte, character by character, and
split at every position), the format suite with its idempotence and round-trip
checks, `schema/invalid/`, `schema/*.cases.haus` (also with every attribute
removed), `stream/typed.cases.haus`, `check/cases.haus`, `json/`,
`packages/cases.haus` and `packages/rules.haus` (every case, `official-…` ones
too, with `shapeOnly`, `withRule` and `missing` compared in order; again with
their packages given as file trees; the `npm` and `cargo` cases and, on
Windows, the `os: "unix"` ones are skipped with a count). The rules' vectors
(`test/rules.zig`) also check that the built-in official packages are byte for
byte the files of `../extensions`.

## Releases

A tag `zig-vX.Y.Z` (the version of `build.zig.zon`) runs
[`.github/workflows/zig-release.yml`](../.github/workflows/zig-release.yml): it
tests, packs `zig/` as `haus-zig-X.Y.Z.tar.gz` (Zig can't fetch a package from
a subdirectory of a repository) with its hash in the release notes, and attaches
`libhaus` for Linux (glibc, musl), macOS and Windows, static and shared.

## Fuzzing

`zig-out/bin/zig-runner` speaks the protocol of [`../fuzz`](../fuzz): the parser,
the stream reader, the canonical form, the formatter (`--format`), the value
writers (`--write`; both with `--stream`, the stream option of spec §11, which
`--write` applies to its `"file"`), and the schema modes `--schema FILE`, `--schema-check FILE`,
`--time FILE` and `--json MODE FILE`, and the API modes `--build FILE` (the C
ABI's builders), `--build-value FILE` (Zig's constructors, `haus.values`),
`--imports FILE` and `--rule FILE` (the built-in rules `iso`, `wgs84`,
`rfc9562`). It is registered as `zig` and `zig-stream` in
`fuzz/src/runners.ts` and `fuzz/src/format.ts`, as `zig` in `schema.ts`,
`schema-check.ts`, `time.ts`, `json.ts`, `imports.ts` and `rules.ts`, and as
`zig` and `zig-value` in `build.ts`.
