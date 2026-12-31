---
title: Built-in types
description: The types every schema can use without an import, with an example of each.
---

You can use these in every schema, without an import.

## Text, numbers and more

| Type | For | Example |
|---|---|---|
| `String` | text | `"Ada"` |
| `Bool` | yes or no | `True`, `False` |
| `Int` | whole numbers of any size | `9007199254740993` |
| `Int8`, `Int16`, `Int32`, `Int64` | whole numbers in a range | `-42` |
| `UInt8`, `UInt16`, `UInt32`, `UInt64` | the same, from zero up | `42` |
| `Decimal` | exact numbers, such as prices | `19.90` |
| `Float32`, `Float64` | measurements, where rounding is fine | `21.5`, `NaN`, `Infinity` |
| `Bytes` | binary data | `x"0b34ff"` |

- A number outside its range is an error: `300` is no `UInt8`.
- `1.0` is no `Int`. Write `1`.
- `19.90` and `19.9` are two different `Decimal`s. haus keeps what you wrote.

## Lists, records and cases

| Type | For | Example |
|---|---|---|
| `Array String` | a list | `["a", "b"]` |
| `{ name: String, bio?: String }` | a record; `?` fields may be left out | `{ name: "Ada" }` |
| `Map Int` | a lookup with any keys | `{ en: 1, "pt-BR": 2 }` |
| `< Pending \| Shipped { at: Date } >` | one of several cases | `Shipped { at: Date("2026-11-08") }` |

How to choose between them, and when to write `closed`: [Writing a schema](/docs/schemas).

## Special ones

| Type | For | Example |
|---|---|---|
| `Maybe String` | a value that can be none, always written | `None`, `Some("Bo")` |
| `Result String Int` | an outcome: an error or a value | `Err("too slow")`, `Ok(42)` |
| `Secret String` | passwords and keys, hidden in logs and errors | `"hunter2"` |
| `Any` | anything, kept as written | |
| `Stream Event` | a whole file of values, only as a top-level type (usually `Root`) | `Login { … }, Logout, …` |

`Secret` is only in the schema. In the data you write the plain value, `"hunter2"`, never `Secret("hunter2")`. It tells your program to hide the value, so you can add it later without changing a file. More: [Config and secrets](/docs/tours/secrets).

You can't define a type of your own with one of these names. The exact definitions: [`prelude.schema.haus`](https://github.com/betalyra/haus-fmt/blob/main/spec/prelude.schema.haus) and [spec §15](/docs/spec#15-decoding-with-a-schema).
