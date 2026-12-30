---
title: Blood
description: Read, check, format and hash haus in Blood, with no access to files or the network.
---

Read haus in [Blood](https://github.com/anomalyco/blood) `v0.0.23`. The library declares `caps: []`, so the compiler guarantees that it never touches files, the network or the clock: your program reads the files and passes in the text.

## Install

There is no published release yet. Point your workspace at the `blood/` package in a checkout of the [repository](https://github.com/betalyra/haus-fmt/tree/main/blood):

```rust
Package {
    name: "app"
    deps: [
        Dep { name: "haus", source: .Path { path: "../haus-fmt/blood" } }
    ]
}
```

Put a `workspace.blood` in the folder above both:

```rust
Workspace { members: ["app", "haus-fmt/blood"] }
```

## Read without a schema

```rust
let point = haus.parse("Point(1E+05, 0xFF)")?
assert haus.canonical(point) == "Point(1e5,255)"

let digest = haus.hash(point) // 64-char lowercase SHA-256 hex
```

`haus.parse_all` reads a file of several values.

## Read with a schema

| To | Use |
|---|---|
| load a schema | `haus.check_schema_bytes`, or `haus.compile_from_mem` with its imports |
| read data with it | `haus.decode_value_with`, which gives you a `Decoded` tree |
| list every problem of a file | `haus.check_data_text` |
| write it back | `haus.encode_decoded` |

What each type becomes: [Host types](/docs/languages/host-types).

## Also useful

- **Format:** `haus.format` keeps comments (`Pretty`, `Compact`, `Minimised`); `haus.stringify` writes a value.
- **Streams:** `haus.StreamReader` takes chunks with `push` and `finish`. [Logs and streams](/docs/tours/streams)
- **JSON:** `haus.import_json_bytes` reads any JSON; `haus.to_schema_json` and `haus.from_schema_json_bytes` use the schema.
- **Secrets:** `decoded.reveal_secret()` gives you the value of a secret. [Config and secrets](/docs/tours/secrets)
- **Packages:** `@haus-fmt/money`, `geo` and `net` are built in.

## More

- [README of the Blood package](https://github.com/betalyra/haus-fmt/tree/main/blood): modules, tests and fuzzing.
