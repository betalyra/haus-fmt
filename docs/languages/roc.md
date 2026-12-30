---
title: Roc
description: Decode haus into Roc types generated from your schema, with tag unions, records and exact numbers.
---

Decode haus into Roc tag unions and records that `haus-gen` generates from your schema, or work with any value as a `Value`. The package is pure: no effects and no mutable state.

The binding is built against Roc 0.1.0 and basic-cli 0.28.1.

## Install

There is no release yet. Point your app at the package in a checkout of the [repository](https://github.com/betalyra/haus-fmt/tree/main/roc):

```python
app [main!] {
	haus: "../haus-fmt/roc/package/main.roc",
	pf: platform "https://github.com/roc-lang/basic-cli/releases/download/0.28.1/7brgwR8YUqfeGrkdfF1V4GPPN7DnP7ftqub9KcrTEZtr.tar.zst",
}
```

## Read and write

```python
import haus.Value
import haus.Encode

point = Value.tag("Point", [Value.num("1E+05")?, Value.num("0xFF")?])?
Encode.canonical(point)   # "Point(1e5,255)"

match point.view() {
	Tag(name, args) => "${name} with ${args.len().to_str()} arguments"
	_ => "something else"
}
```

`Value.parse_all(text)` reads a file of values. `v.view()` shows one level of a value to match on: `Num`, `Text`, `Bytes`, `Arr`, `Rec` or `Tag`.

## With a schema

Roc has no build scripts, so you generate a module from the schema and check it in. `haus-gen` is part of the Rust crate `haus-fmt-build`:

```sh
haus-gen roc thread.schema.haus --module Thread --out Thread.roc
```

```python
import haus.Decode
import haus.Encode
import haus.Int
import Thread

thread = Decode.one(text, Thread.decode_root)?   # a Comment, whose replies are Comments

liked = match thread {
	Comment(c) => Comment({ ..c, likes: Int.from_i128((c.likes.to_i128() ?? 0) + 1) })
}
encoded = Encode.value(liked, Thread.encode_comment).map_err(|e| Encode(e))?
Encode.to_str(encoded)   # Comment { author: "ada", … }
```

A record is a Roc record, a variant a tag union (an open one gets `Unknown(Str, List(Value))`), `Maybe` is `[None, Some(a)]`, and an optional field is `[Missing, Present(a)]`. `Int` is the package's integer of any size; `Decimal` is the opaque nominal type `haus.Decimal` (`Decimal.from_str` / `Decimal.make`, `.to_str()`, exact normalized literal); `std/time` values are opaque nominal types in `haus.StdTime` (`StdTime.Date`, `StdTime.Instant`, …, each with `from_str` / `make` and `.to_str()`, checked by its rules); and `std/uuid`'s `Uuid` is `StdUuid.Uuid`. A value that doesn't fit is a `Decode.Error` with a `code`, a `path` (`$.likes`) and a `detail`. All the mappings: [host types](/docs/types#host-types-in-each-language).

## What else you need to know

**Rules** are checked by the generated code, always: every type's rule in the rule language, in your schema, in the packages it imports and in the standard modules. `haus-gen` compiles the rules when it generates a module (a rule that doesn't load is its error), and the module checks them with `haus.Rules`. The official packages are Roc packages in `extensions/money/roc`, `extensions/geo/roc` and `extensions/net/roc`, whose generated modules carry their rules:

```sh
haus-gen roc app.schema.haus --module App --out App.roc \
  --package ../extensions/money=money --package ../extensions/geo=geo
```

**Codecs** are Roc modules with a `Target` type, `decode` and `encode`, chosen when you generate (`--codec "@haus-fmt/money@1#Money=Cents"`; for a type of your own files by its name, `--codec-for "Money=Cents"`, so no path is written: its id is `./` and its file's path from the root, `./shared/money#Money`). A codec runs after the type's schema is checked, its rule included, and carries no rule. A rule's rejection is [`rule-rejected`](/docs/errors#rule-rejected), your codec's [`codec-rejected`](/docs/errors#codec-rejected), also when reading JSON. The error's `detail` says which: `Rule({ type })` with the type id, `Codec({ type })` with the type id (the codec's own `Str` error is the `reason`), `None` for every other error and inside a `Secret`. [What haus checks](/docs/checks)

- **No checker.** Roc decodes and stops at the first error; there is no call that lists every problem of a file. Use [`haus check`](/docs/cli) for that.
- **Streams.** `Streaming.reader` takes chunks of bytes and gives each value as its comma arrives; it does no I/O. [Logs and streams](/docs/tours/streams)
- **JSON.** Generate with `haus-gen roc --json` for `to_json_<name>` and `from_json_<name>`; `JsonValue.import_json` reads any JSON as a `Value`. JSON is opt-in for now. [Coming from JSON](/docs/from-json)
- **Field names.** A key becomes a field in snake case (`deliverTo` → `deliver_to`, `+1` → `f1`, `if` → `if_`). Two keys of one record that become the same field are an error of `haus-gen` ([`duplicate-field`](/docs/errors#duplicate-field)): `{ "+1": Int64, "-1": Int64 }` would both be `f1`. Type such a record as a map (`Map Int64`).
- **Layouts.** `Encode.to_str` writes the compact layout, `Encode.minimised` the minimised one. There is no pretty writer.
- **Equality.** `==` on `Value`s is structural, so field order matters; `Encode.equals` is haus equality.
- **Secrets.** `Secret a` is `Secret(a)`: `Str.inspect` and `dbg` show `<redacted>`, `.expose()` gives the value. Encoders refuse a secret (`cannot-encode`) unless you wrap them: `Encode.reveal_secrets(App.encode_config)`. [Config and secrets](/docs/tours/secrets)
- **Errors.** Each error record has a `code`; `ErrorCode.hint(code)` gives the fix. [Error codes](/docs/errors)

## More

- [README of the Roc package](https://github.com/betalyra/haus-fmt/tree/main/roc): generated modules, limits and JSON in full.
- [Examples](https://github.com/betalyra/haus-fmt/tree/main/roc/examples): `quickstart`, `order` (codecs), `logs` (a stream) and `shop` (Roc's structural types). Run `roc main.roc` in an example's folder (`roc run.roc` for `shop`).
- [A tour of haus](/docs/tour).
