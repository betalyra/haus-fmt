---
title: Rust
description: Read haus into Rust structs and enums, generated from your schema.
---

Turn your schema into Rust structs and enums at build time, or read any haus into a `haus::Value`. Rust 1.99 or later.

## Install

```sh
cargo add haus-fmt                  # imported as haus
cargo add --build haus-fmt-build    # imported as haus_build
```

## Read a file with a schema

Save this as `src/order.schema.haus`:

```haus-schema title="src/order.schema.haus"
type Order = { id: Int, lines: Array Line, status: Status }
type Line = { sku: String, qty: UInt16 }
type Status = < Pending | Shipped { tracking: String } >
```

```rust title="build.rs"
fn main() -> Result<(), haus_build::Error> {
    haus_build::Config::new().compile("src/order.schema.haus")
}
```

```rust title="src/main.rs"
mod order { haus::include_schema!("order"); }

let order: order::Order = haus::from_str(text)?;
if let order::Status::Shipped { tracking } = &order.status {
    println!("shipped: {tracking}");
}
```

If the data doesn't fit, the error has a code and the place:

```rust
haus::from_str::<order::Order>(r#"{ id: 7, lines: [{ sku: "TEA-01", qty: -1 }], status: Pending }"#)
// Err: .lines[0].qty: -1 is out of range for UInt16 (0 to 65535)
```

## Read without a schema

```rust
let value = haus::parse_one(r#"{ id: 7, total: 44.40, status: Shipped { tracking: "DE-4711" } }"#)?;

let total = value.get("total").and_then(|v| v.as_number()).unwrap();
total.as_str();   // "44.40"
```

## What you get

| haus | Rust |
|---|---|
| a record | a struct, its fields in snake case |
| a variant | an enum; an open one has an `Unknown` case too |
| `Maybe a`, an optional field | `Option` |
| `Int` | `haus::Int`, any size; `Int64` is `i64` |
| `Decimal`, `Date`, `Instant`, … | types of their own with the exact text |

All types: [Host types](/docs/languages/host-types).

## Write haus

```rust
haus::to_string(&order)?;         // haus text
haus::json::to_string(&order)?;   // JSON for others
```

## Use your own types

Choose a codec for a type in `build.rs`:

```rust
haus_build::Config::new()
    .codec("@haus-fmt/geo@1#LatLng", "haus_geo::LatLngCodec")   // from the crate haus-fmt-geo
    .codec_for("Money", "crate::Cents")                          // yours, implementing haus::Codec
    .compile("src/order.schema.haus")?;
```

## Check a schema when your program runs

The crate `haus-fmt-schema` needs no generated types and reports every problem of a file:

```rust
use haus_schema::{Schema, Sources};

let schema = Schema::compile(&Sources::read("src/order.schema.haus")?)?;
for issue in schema.check_text("Order", &text) {
    println!("{issue}");   // missing field qty at $.lines[0]
}
```

## Also useful

- **Streams:** `haus::stream::decode::<Event, _>(reader)` gives each entry as it arrives. [Logs and streams](/docs/tours/streams)
- **Secrets:** a `haus::Secret` prints as `<redacted>`; `expose()` gives you the value. [Config and secrets](/docs/tours/secrets)
- **Packages** are crates: `cargo add haus-fmt-money`, then `import @haus-fmt/money (Money)` in your schema. Don't rename the dependency.
- **Hashes:** `haus::hash` needs the feature `hash`.
- **Limits:** the functions ending in `_with` take a `haus::Limits`.

## More

- [README of the Rust crates](https://github.com/betalyra/haus-fmt/tree/main/rust): generated code, codecs and limits in full.
- [Examples](https://github.com/betalyra/haus-fmt/tree/main/rust/examples)
