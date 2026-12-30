---
title: Zig and C
description: Read and check haus in Zig, and from C or any language that can call C.
---

Read haus into a `Value`, or check it with a schema and get a `Decoded` tree. Zig 0.17, no libc. The same library gives you `libhaus` and `haus.h` for C.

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

## Read a file with a schema

Save this as `order.schema.haus`:

```haus-schema title="order.schema.haus"
type Order = { id: Int, lines: Array Line, status: Status }
type Line = { sku: String, qty: UInt16 }
type Status = < Pending | Shipped { tracking: String } >

type Root = Order
```

```zig
const haus = @import("haus");

var d: haus.Diagnostic = .{};
const build = try haus.packages.build(gpa, io, "order.schema.haus", .{});
defer build.deinit();
const root = build.root.get("Order").?;

const order = try haus.decoding.decodeText(gpa, arena, root, text, .{ .diagnostic = &d });
const status = order.get("status").?;   // a Decoded: .variant, tag "Shipped"
```

If the data doesn't fit, you get `error.Haus`, and the `Diagnostic` you passed says what is wrong: `d.path()` is `$.lines[0].qty`, `d.message()` the message.

## Read without a schema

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

## What you get

A `Decoded` is a tagged union that keeps every value exactly: integers and decimals as their text, dates and times as their checked text. For Zig types, list the codecs you want: `haus.codecs.time` for calendar and timestamp values, `haus.host.codecs` for types with the exact text, or `haus.Codec(T).init(id, decode, encode)` for your own. All types: [Host types](/docs/languages/host-types).

## Also useful

- **Write haus:** `decoding.encode` turns a `Decoded` back into a `Value` for `haus.stringify`.
- **Every problem at once:** `decoding.check`, or `haus_check_text` in C.
- **Streams:** `StreamReader` takes chunks and gives each entry as it arrives; `TypedStreamReader` checks them too. [Logs and streams](/docs/tours/streams)
- **Secrets:** a `Secret` prints as `<redacted>`; `reveal()` gives you the value. [Config and secrets](/docs/tours/secrets)
- **JSON:** `json.toJson`, `json.fromJson`, and `json.importJson` for any JSON.
- **Packages:** `@haus-fmt/money`, `geo` and `net` are built in. Give others to `packages.build`.
- **Limits:** `haus.Limits`, `haus_limits` in C.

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

Free a `haus_doc` and you free its values with it. Free text the library gives you with `haus_free`. Set structs you fill to zero first (`= {0}`). Threads can share a schema.

## More

- [README of the Zig binding](https://github.com/betalyra/haus-fmt/tree/main/zig): codecs, rules and the C API in full.
- [`haus.h`](https://github.com/betalyra/haus-fmt/blob/main/zig/include/haus.h) documents every C function.
- [Examples](https://github.com/betalyra/haus-fmt/tree/main/zig/examples)
