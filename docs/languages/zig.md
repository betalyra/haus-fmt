---
title: Zig and C
description: Parse, check and decode haus in Zig 0.17, and from C or any language that calls C through libhaus and haus.h.
---

Parse haus into a `Value`, decode it with a schema into a `Decoded` tree that keeps every value exactly, and pick Zig types for haus types with codecs. The same library builds `libhaus` with a C header, `haus.h`, for C and every language that can call C. It needs no libc.

The Zig binding is the newest. It was written from the specification and the conformance suite alone, without reading another binding's code, to check that the specification says enough. It implements haus 1.0 and packages 0.4, and passes the conformance suite and the rules suite. Rules, std/time's included, are checked by its rule engine, which is fuzzed against the Lean reference.

## Install

There is no Zig package registry: each release is a tarball on GitHub. Add it to your project with:

```sh
zig fetch --save=haus https://github.com/betalyra/haus-fmt/releases/download/zig-v0.1.0/haus-zig-0.1.0.tar.gz
```

```zig
// build.zig
const haus = b.dependency("haus", .{ .target = target, .optimize = optimize });
exe.root_module.addImport("haus", haus.module("haus"));
```

For C, build the library from [`zig/`](https://github.com/betalyra/haus-fmt/tree/main/zig) in the repository:

```sh
zig build -Doptimize=ReleaseSafe    # zig-out/lib/libhaus.a, zig-out/include/haus.h, a pkg-config file
cc app.c $(PKG_CONFIG_PATH=zig-out/lib/pkgconfig pkg-config --cflags --libs haus)
```

## Read and write

```zig
const haus = @import("haus");

var d: haus.Diagnostic = .{};
const parsed = haus.parse(gpa, text, .{ .diagnostic = &d }) catch |e| switch (e) {
    error.Haus => {
        std.debug.print("{s} at {d}:{d}: {s}\n", .{ d.code.name(), d.line, d.column, d.message() });
        return e;
    },
    else => return e,
};
defer parsed.deinit();

const compact = try haus.stringify(arena, parsed.value, .{ .layout = .compact });
const hash = try haus.hash(arena, parsed.value, .{});   // SHA-256 of the canonical form
```

Every function that allocates takes an allocator. Errors are `error.Haus`, described by the `Diagnostic` you pass (`boolean-literal at 1:7: …`), or `error.OutOfMemory`; the writers also give `error.Configuration` for an indent above 16. `haus.parseAll` reads a file of several values (a stream).

## With a schema

```zig
// @haus-fmt/money, @haus-fmt/geo and @haus-fmt/net are built in, std/time and std/uuid too.
const build = try haus.packages.build(gpa, io, "order.schema.haus", .{});
defer build.deinit();
const root = build.root.get("Root").?;

const order = try haus.decoding.decodeText(gpa, arena, root, text, .{ .diagnostic = &d });
const total = order.get("total").?;   // a Decoded: .variant, tag "Money", args[0].decimal "44.40"
```

A `Decoded` is a tagged union that keeps every value: an integer as its decimal text, a `Decimal` as its literal, a std/time value as its checked text. `haus` also exports distinct lossless wrapper structs (`haus.Decimal`, `haus.Date`…`haus.TimeZone`, `haus.Uuid`), each with a zero-allocation strict `make` constructor (no normalizing) and `eql`. A decoding error has its place: `d.path()` is `$.lines[0].qty`. `decoding.encode` turns a `Decoded` back into a `Value` for the writers. All the mappings: [host types](/docs/types#host-types-in-each-language).

## What else you need to know

**Rules are always checked.** A type's rule is written in its schema file, in the [rule language](https://github.com/betalyra/haus-fmt/blob/main/spec/rules.md): in your own schemas, in a package's `schema.haus`, in std/time and std/uuid. It is checked on every value decoded, encoded or checked, and in schema-based JSON, before any codec:

```zig
_ = try haus.decoding.decodeText(gpa, arena, root, text, .{ .diagnostic = &d });
// Money(44.40, Eur): $.total[1]: a currency is three capital letters A-Z, without payload [rule-rejected]
// d.typeId() is "@haus-fmt/money@1#Currency"
```

std/time's types are built in: `Date("2026-02-30")` is [`invalid-time`](/docs/errors#invalid-time) at the string (`$[0]`), not `rule-rejected`. Other packages come as values (`.values`: `haus.Package.make(manifest, schema)`, or a library's bundle), directories or folders; their rules come with their schemas.

**Codecs** pick Zig types for haus types by their id. None is on unless you list it. `haus.host.codecs` (`decimal`, `date`, …, `instant`, `uuid`) decodes into the lossless wrapper structs above; `haus.codecs.time` turns std/time values into Zig calendar and timestamp values (`time.date`, `time.year_month`, `time.time_of_day`, `time.date_time`, `time.instant`; `time.instant_timestamp` gives a `std.Io.Timestamp` and `time.duration` a `std.Io.Duration`, both lossy). `haus.Codec(T).init(id, decode, encode)` writes your own, for any named type, `prelude#Decimal` included; `build.makeCodecs` makes a set and checks it. A codec runs after the rule, so a looser codec of your own for `Currency` doesn't let `Money(19.90, Bitcoin)` through. `decoding.unusedCodecs` (or `build.unusedCodecs`) gives the [`unused-codec`](/docs/errors#unused-codec) warning for a codec whose id no type has. A rejection of a codec of your own is `codec-rejected`, with its type id in `d.typeId()` and your error in `d.cause`. `d.writeJson(w)` writes an error's JSON form. [What haus checks](/docs/checks)

**Values built in code** come from the constructors of `haus.values` (`number`, `string`, `array`, `record`, `variant`, …), which check the limits when a value is built (depth 256, the number limits, and the text limit for what it is written as), so writing it never fails for its limits. Only the pretty layout, which indents, can still go over the text limit (`text-too-long`).

- **Streams.** `StreamReader` takes chunks of bytes and gives values once their comma arrives; `TypedStreamReader` decodes them one at a time, with `$[i]` places, so an item's error comes before a syntax error in a later item. `format` and `stringifyAll` take `.stream = true` for a file that is a stream, so that a single item keeps its comma (`HAUS_STREAM` in C). [Logs and streams](/docs/tours/streams)
- **JSON.** `json.toJson` and `json.fromJson` with a type, `json.importJson` for any JSON. [Coming from JSON](/docs/from-json)
- **Checking.** `decoding.check` gives the hints and every error of a value, with positions (`.first = true` stops at the first); a stream is checked item by item, and at most 200 errors and 200 hints are reported in all, each cap counted on its own (`decoding.checkReport` says how many hints it left out). `haus_check_text` does the same in C.
- **Secrets.** A `Secret` prints as `<redacted>`, also with `{any}` and `std.json`, and the writers without a schema refuse it (`cannot-encode`); `reveal()` gives it out. The encoders with a schema (`decoding.encode`, `json.toJson`) refuse it too unless you pass `.reveal_secrets = true`; set it to save a document with a secret in it again. [Config and secrets](/docs/tours/secrets)
- **Type ids.** A type of your own files has the id `./`, its path from the build's root without `.schema.haus`, and its name, as in every binding: `./order#Order` for `order.schema.haus` at the root, `./billing/order#Order` for `billing/order.schema.haus`, and `./schema#Order` in a schema loaded from text. The names on the entry file's path from the root are path names as an import spells them, so `My Schema.schema.haus` is [`import-not-found`](/docs/errors#import-not-found). A package's `schema.haus` given as the entry file has the package's ids (`@acme/orders@1#Order`), and replaces a copy of its package found in a folder.
- **Limits.** `haus.Limits` holds the spec's limits (`haus_limits` in C); the depth is at most 256. `max_text_length`, 16 Mi characters by default, is the one limit for length: of a text, of each value of a stream, and of formatted output.

## From C

```c
#include "haus.h"

haus_error err;
haus_schema *schema = NULL;
if (haus_schema_build("thread.schema.haus", NULL, &schema, &err) != HAUS_OK) { /* err.code, err.message */ }
const haus_type *comment = haus_schema_type(schema, "Comment");

haus_doc *doc = NULL;
const haus_value *value = NULL;
if (haus_decode_text(comment, text, len, &doc, &value, &err) == HAUS_ERROR) {
    printf("%s: %s [%s]\n", err.path, err.message, err.code);   // $.likes: … [type-mismatch]
}
haus_doc_free(doc);
haus_schema_free(schema);
```

A `haus_value` is borrowed from its `haus_doc` and freed with it; text the library returns is freed with `haus_free`. Every function can be called from several threads, and they can share a schema. Set the structs you fill, such as `haus_build_options`, to zero first (`= {0}`): later versions may give their reserved members a meaning. In the C ABI, a decoded `Secret` is a value of its own kind that every writer, equality and order reject (`cannot-encode`, at the secret's place); `haus_secret_reveal` is the one call that gives it out. The encoders (`haus_encode`, `haus_type_to_json`, `haus_to_json`, `haus_from_json`) take `int flags` and refuse a secret unless it has `HAUS_REVEAL_SECRETS`. `haus_schema_build` has the official packages built in, and its options take packages as values; `haus_schema_load` imports std/time and std/uuid. Rules are checked as in Zig: a `rule-rejected` error carries the rule's message, its `path` and the type's `type_id`, and `haus_error_json` gives its JSON form. Codecs are in the Zig API only. The builders (`haus_new_array`, …) check the limits of their doc when a value is built: the default ones, or those given to `haus_doc_new_limits`.

## More

- [README of the Zig binding](https://github.com/betalyra/haus-fmt/tree/main/zig): what is implemented, codecs and the C ABI in full.
- [`haus.h`](https://github.com/betalyra/haus-fmt/blob/main/zig/include/haus.h), which documents every C function.
- [Examples](https://github.com/betalyra/haus-fmt/tree/main/zig/examples): `quickstart.zig`, `order.zig` (rules and codecs) and `c/quickstart.c`. Run `zig build examples` in `zig/`.
- [A tour of haus](/docs/tour).
