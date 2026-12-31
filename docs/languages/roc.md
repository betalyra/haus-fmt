---
title: Roc
description: Read haus into Roc records and tag unions, generated from your schema.
---

Generate Roc types from your schema, or work with any haus as a `Value`. The package is pure. It needs Roc 0.1.0 and basic-cli 0.28.1.

## Install

There is no release yet. Point your app at the package in a checkout of the [repository](https://github.com/betalyra/haus-fmt/tree/main/roc):

```python
app [main!] {
	haus: "../haus-fmt/roc/package/main.roc",
	pf: platform "https://github.com/roc-lang/basic-cli/releases/download/0.28.1/7brgwR8YUqfeGrkdfF1V4GPPN7DnP7ftqub9KcrTEZtr.tar.zst",
}
```

## Read a file with a schema

Generate a module from the schema and keep it in your repository. `haus-gen` comes with the Rust crate `haus-fmt-build`:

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

If the data doesn't fit, you get a `Decode.Error` with a `code`, a `path` (`$.likes`) and a `detail`. Decoding stops at the first problem; [`haus check`](/docs/cli) lists them all.

## Read without a schema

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

`Value.parse_all(text)` reads a file. `v.view()` shows one level of a value to match on.

## What you get

| haus | Roc |
|---|---|
| a record | a record, its fields in snake case |
| a variant | a tag union; an open one has `Unknown(Str, List(Value))` too |
| `Maybe a` | `[None, Some(a)]` |
| an optional field | `[Missing, Present(a)]` |
| `Int`, `Decimal`, `Date`, … | types of their own with the exact text |

All types: [Host types](/docs/languages/host-types).

## Use packages and your own types

Name the packages when you generate:

```sh
haus-gen roc app.schema.haus --module App --out App.roc \
  --package ../extensions/money=money --package ../extensions/geo=geo
```

For your own type, write a Roc module with `Target`, `decode` and `encode`, and pass `--codec-for "Money=Cents"`.

## Also useful

- **Streams:** `Streaming.reader` takes chunks and gives each entry as it arrives. [Logs and streams](/docs/tours/streams)
- **JSON:** generate with `--json`; `JsonValue.import_json` reads any JSON.
- **Secrets:** a `Secret` shows as `<redacted>`; `.expose()` gives you the value. [Config and secrets](/docs/tours/secrets)
- **Equality:** compare values with `Encode.equals`. `==` also looks at the order of fields.
- **Layouts:** Roc writes compact and minimised haus, not the pretty layout.
- **Limits:** Roc enforces per-rule step bounds and schema limits, not the whole-decode step budget across an entire document (core §15). Lower the text limit for untrusted input.

## More

- [README of the Roc package](https://github.com/betalyra/haus-fmt/tree/main/roc): generated modules, limits and JSON in full.
- [Examples](https://github.com/betalyra/haus-fmt/tree/main/roc/examples)
