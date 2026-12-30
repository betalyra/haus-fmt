---
title: Rust
description: Parse haus into haus::Value, or into Rust structs and enums generated from your schema.
---

Parse haus into `haus::Value`, or into structs and enums that `build.rs` generates from your `.schema.haus` file. Decoding checks every rule of the schema; encoding checks what it writes.

## Install

```sh
cargo add haus-fmt                  # imported as haus
cargo add --build haus-fmt-build    # imported as haus_build: Rust types from schema files
```

`haus-fmt-schema` (imported as `haus_schema`) checks data against a schema at run time, without generated types. The crates need Rust 1.99 or newer.

## Read and write

```rust
let value = haus::parse_one(r#"{ id: 7, total: 44.40, status: Shipped { tracking: "DE-4711" } }"#)?;

let total = value.get("total").and_then(|v| v.as_number()).unwrap();
total.as_str();              // "44.40": exact, never a float
haus::ser::write(&value);    // { id: 7, total: 44.40, status: Shipped { tracking: "DE-4711" } }
haus::canonical(&value);     // {id:7,status:Shipped{tracking:"DE-4711"},total:44.40}
```

`haus::parse` reads a file of several values (a stream) into a `Vec<Value>`. A `Value` is always a valid haus value: its constructors (`Value::number`, `Value::record`, …) check it when it is built and return a `Result`, so the writers, `canonical`, `hash` (enabled with the `hash` feature: `cargo add haus-fmt -F hash`), `equals` and `compare` can't fail.

## With a schema

```haus-schema
// src/order.schema.haus
type Line = { sku: String, qty: UInt16 }
type Status = < Pending | Shipped { tracking: String } >
type Order = { id: Int, lines: Array Line, status: Status }
```

```rust
// build.rs
fn main() -> Result<(), haus_build::Error> {
    haus_build::Config::new().compile("src/order.schema.haus")
}
```

```rust
// src/main.rs
mod order { haus::include_schema!("order"); }

let order: order::Order = haus::from_str(text)?;
if let order::Status::Shipped { tracking } = &order.status {
    println!("shipped: {tracking}");
}
haus::to_string(&order)?;   // back to haus, in the compact layout
```

A record is a struct, a variant an enum (an open one gets an `Unknown` case), `Maybe` an `Option`. A value that doesn't fit is an error with its place and code:

```rust
haus::from_str::<order::Order>(r#"{ id: 7, lines: [{ sku: "TEA-01", qty: -1 }], status: Pending }"#)
// Err: .lines[0].qty: -1 is out of range for UInt16 (0 to 65535)   (code out-of-range)
```

To report every problem of a file with its position, as an editor does, use `haus_schema`:

```rust
use haus_schema::{Schema, Sources};

let schema = Schema::compile(&Sources::read("src/order.schema.haus")?)?;
for issue in schema.check_text("Order", &text) {
    println!("{issue}");   // missing field qty at $.lines[0]
}
```

Reading is apart from compiling: `Sources::read` reads the schema file and the files it imports, `Package::read` a package's directory, and `Sources::make` and `Package::make` take the same as text from anywhere (a database, a URL). `Schema::compile` reads no file.

What each haus type becomes: [host types](/docs/types#host-types-in-each-language).

## What else you need to know

**Packages** are crates. For the official ones, add `haus-fmt-money`, `haus-fmt-geo` or `haus-fmt-net` (`cargo add haus-fmt-money`), and `import @haus-fmt/money (Money)` works; don't rename the dependency. UUIDs are the standard module `std/uuid` (`import std/uuid (Uuid)`, `haus::uuid::Uuid`), no crate needed. **Rules** are written in the schemas, in the [rule language](/docs/checks), a package's in its `schema.haus`, and the generated code always checks them, on the value the schema decoded, before any codec: `Money(19.90, Bitcoin)` is [`rule-rejected`](/docs/errors#rule-rejected) whatever codecs you set, for the type or for a type inside it (your codec for `LatLng` doesn't change what `BBox`'s rule sees). No rule can be turned off or replaced: for another definition, write a type of your own with its own rule. The error's `rejection()` names the type (`Rejection::Rule { type_id: "@haus-fmt/money@1#Currency" }`), so you can map it to a message of your own; its message is the rule's. std/time's rules give [`invalid-time`](/docs/errors#invalid-time) at the string instead. `haus_schema`'s `check_text` checks them too, on the same value as decoding, so checking and decoding accept the same values.

**Codecs** choose your Rust type for a haus type, by its id (your own types by their names, below), in `build.rs`. A codec runs after the type's schema is checked, its rule included, and carries no rule: it may reject more, never less:

```rust
haus_build::Config::new()
    .codec("@haus-fmt/money@1#Money", "crate::codecs::Cents")   // your own, implementing haus::Codec
    .codec("@haus-fmt/geo@1#LatLng", "haus_geo::LatLngCodec")   // the crate's: a Point type
    .compile("src/order.schema.haus")?;
```

A codec rejects with its own error type (`type Error = MyError;`, any `std::error::Error + Send + Sync`, or simply `String`). The value is then [`codec-rejected`](/docs/errors#codec-rejected), and your error comes back as the cause: `e.source().and_then(|c| c.downcast_ref::<MyError>())`.

For a type of your own schema files, name the type instead of writing its id: `.codec_for("Money", "crate::Cents")` is the codec for the `Money` the schema compiled defines or imports, wherever its file is (a name it doesn't have fails the build).

```rust
haus_build::Config::new()
    .codec_for("Money", "crate::Cents")   // Money of src/shared/money.schema.haus: ./src/shared/money#Money
    .compile("src/order.schema.haus")?;
```

To compile one schema twice with different codecs, give the second a name: `.compile_as("src/order.schema.haus", "order_cents")` writes it to `order_cents.rs`, for `haus::include_schema!("order_cents")`.

Their ids start with `./`, then the file's path from the build's root (by default the crate's directory) without `.schema.haus`, the same in every language: `./src/order#Order` for `Order` in `src/order.schema.haus` (`Order::ID`). So a file's id is never a package's (`@haus-fmt/money@1#Money`) or a standard module's (`std/uuid#Uuid`): a file of yours called `src/std/uuid.schema.haus` defines `./src/std/uuid#Uuid`, and a codec for the standard `Uuid` never runs on it. With `haus_schema`, `schema.definition("Order")` gives a type of the file by name, with its `id`; a schema from text has the ids `./schema#Order`. The entry file's name and the directories from the root to it must be names an import could spell (letters, digits, `_`, `-`, `.`, not `.` first): `My Schema.schema.haus` is [`import-not-found`](/docs/errors#import-not-found). A package's `schema.haus` loaded as the entry file is that package: its types have the package's ids.

A rule that doesn't load (a third-party package's too) fails the build with [`rule-invalid`](/docs/errors#rule-invalid), at its place; a package whose manifest still has the field `rules` of packages 0.2 with [`package-manifest`](/docs/errors#package-manifest). A rule decides on the value the schema decoded: numbers in their decoded spelling (`1.50` as a `Float64` is `1.5`), also in `check_text`. A codec for a type that can't have one (a generic type, a `Stream`) fails the build too. [What haus checks](/docs/checks)

- **Streams.** `haus::stream::decode::<T, _>(reader)` iterates over any `std::io::Read`; `haus::stream::Reader` takes byte chunks and does no I/O, for async code. `haus::to_string_all` writes a list of values as a file; for one that more values may be appended to, which needs a comma after a single value too, call `haus::to_string_all_with` with `WriteOptions { stream: true, .. }`. To format such a file, set `FormatOptions { stream: true, .. }` (`haus fmt --stream`). Its text limit is then that of each item, as for reading. [Logs and streams](/docs/tours/streams)
- **JSON.** `haus::json::to_string(&order)` writes schema-based JSON (`{"id":"7",…}`), `haus::json::from_str` reads it. [Coming from JSON](/docs/from-json)
- **Field names.** A key becomes a field in snake case, every other character `_` (`deliverTo` → `deliver_to`, `+1` → `_1`, `type` → `r#type`). Two keys of one record that become the same field fail the build ([`duplicate-field`](/docs/errors#duplicate-field)): `{ "+1": Int64, "-1": Int64 }` would both be `_1`. Type such a record as a map (`Map Int64`).
- **Type and tag names.** A type name is the Rust type's and a tag its enum variant's, unchanged; a type parameter becomes a Rust type parameter in Pascal case (`item` → `Item`). `Self` is reserved in Rust, the only keyword these names can be, so a type `Self`, a parameter `self`, or a variant with the tag `Self` fails the build, at the name or tag ([`duplicate-type`](/docs/errors#duplicate-type), [`invalid-parameter`](/docs/errors#invalid-parameter), [`duplicate-tag`](/docs/errors#duplicate-tag)). So does a parameter whose Rust name is its type's (`type A a`), another parameter's (`x_y` and `xY`), or a type's the definition uses, which it would hide (`item` in `type Box item = { x: item, y: Item }`); and the tag `ID` in a variant defined by name, whose variant would hide the type's id (`Answer::ID`). The one tag of a `closed < Self … >`, a struct named after the type, is fine, and so is `ID` in an inline variant, which has no id.
- **Types written inline.** A record or variant written inside another type is a type of its own, named after its place: `Order.status` is `OrderStatus`. A field or tag that a spread copies has the type generated where it is written, so with `type Draft = { ...Order }` a `Draft` has a `status: OrderStatus` too. The record a tag takes is part of the enum (`Event::Placed { id }`), unless it has more than 32 fields: then it is a struct, `Event::Placed(EventPlaced)`.
- **Very deep types.** A type that stands for more than about 100 generic types inside each other (arrays of arrays, `Secret`s of `Secret`s), also through names, is over the depth that rustc follows by default. It says so, and `#![recursion_limit = "1024"]` in your crate allows it.
- **Types of their own and aliases.** A definition that writes out a shape (`{ … }`, `< … >`, `< >`) is a Rust type of its own; one that only gives another type a name (`type UserId = String`, `type Tags = Array String`) is an alias. So `type Currency = < >` is `struct Currency(haus::AnyTag)`, whether it has a rule or not: adding a rule changes no Rust type. A `< >` written inline, in a field or an argument, is a `haus::AnyTag`.
- **Integers.** `Int` is `haus::Int`, any size, kept as its digits; `to_i64()` and `to_i128()` convert it (and `num_bigint::BigInt` with the `bigint` feature). Use `Int64` in the schema for a native integer.
- **Decimals, time and UUIDs.** `haus::Decimal` (`Decimal::new` / `Decimal::parse`, `scaled` / `from_scaled`), the `std/time` wrappers (`haus::time::Date::new`, `Instant::new`, …, with no text `Ord`) and `haus::uuid::Uuid` (`Uuid::new`, private field) are distinct types validated on construction without normalizing.
- **Secrets.** `Secret a` is `haus::Secret<A>`: `Debug` and `Display` print `<redacted>`, `expose()` gives the value. Encoding refuses a secret (`cannot-encode`, at the secret) unless you ask for it: `haus::to_string_with(&config, haus::Encoder::default().reveal_secrets())`. Decoded at runtime with `haus_schema`, a value is a `Decoded` that hides its secrets the same way; `reveal()` makes it a `haus::Value`. [Config and secrets](/docs/tours/secrets)
- **Limits.** `haus::Limits` holds the spec's limits; the `_with` functions take other ones. The depth is at most 256.
- **Checking.** `Schema::check_bytes_report` checks a file's bytes, which may not be UTF-8: in a `Stream`, invalid UTF-8 is an error of the item it is in, after the errors of the items before it. `Schema::check_text_report` reports at most `MAX_ERRORS` (200) errors and, counted apart, `MAX_HINTS` (200) hints; `stopped` says it stopped at the errors' cap, and `hints_left_out` counts the hints past theirs, which don't stop the check. An issue's `path` is whole; `path_string()` cuts each key at 40 characters, as `haus check` shows it.
- **Files.** A relative import is walked on handles on Unix: each directory is opened in the one before it without following a link, and the file in the last one, so a directory swapped for a link while the schema loads is never followed. On Windows the walk is by path (each name checked for a reparse point) and Rust's standard library has no stable file identity: a file is compared with the one checked by its size, creation time and last write time, and a regular file swapped in between with all three the same isn't told apart.
- **Official packages.** A crate whose `package.haus` says `@haus-fmt/money`, `@haus-fmt/geo` or `@haus-fmt/net` must be the official package byte for byte (else [`duplicate-package`](/docs/errors#duplicate-package)), and any other name in the scope `@haus-fmt/` is [`package-manifest`](/docs/errors#package-manifest).
- **Errors.** Each has a `haus::ErrorCode` with `hint()` and `docs()`, and `to_json()` gives the JSON form. [Error codes](/docs/errors)

## More

- [README of the Rust crates](https://github.com/betalyra/haus-fmt/tree/main/rust): generated code, packages, limits and threads in full.
- [Examples](https://github.com/betalyra/haus-fmt/tree/main/rust/examples): `quickstart`, `order` (packages, rules and codecs) and `logs` (a stream). Run `cargo run -p haus-example-order` in `rust/`.
- The [`haus` command](/docs/cli) is built on these crates: `brew install betalyra/tap/haus` or `cargo install haus-fmt-cli`.
- [A tour of haus](/docs/tour) and [From schema to code](/docs/tours/typed).
