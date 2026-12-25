---
title: Swift
description: Parse haus into HausValue, or decode it with a schema into your Codable structs and enums.
---

Parse haus into `HausValue`, an enum you can switch on, or decode it with a schema into your own `Codable` structs and enums. Swift 6, macOS 13, iOS 16 and Linux, no dependencies.

## Install

Add the repository with Swift Package Manager; its manifest is at the root:

```swift
// Package.swift
.package(url: "https://github.com/betalyra/haus-fmt", from: "0.1.0"),
// and in your target:
.product(name: "Haus", package: "haus-fmt"),
```

## Read and write

```swift
import Haus

let order = try parse(#"{ id: 7, total: 44.40, status: Shipped { tracking: "DE-4711" } }"#)

if case .string(let tracking)? = order["status"]?["tracking"] {
    print(tracking) // DE-4711
}
if case .number(let total)? = order["total"] {
    print(total) // 44.40: exact, never a float
}
print(try stringify(order, FormatOptions(layout: .compact)))
```

A `HausValue` is `.number`, `.string`, `.bytes`, `.array`, `.record` or `.variant`. `parseAll` reads a file of several values (a stream). Containers are checked against every limit when they are built, so `canonical`, `hash` and `toHausJSON` never fail, and `stringify` fails only in the pretty layout, when its indented text is over the text limit ([`text-too-long`](/docs/errors#text-too-long)).

Equality is haus equality: strings compare by their code points, so `"café"` in NFC and in NFD are two different values, though Swift's `==` on `String` calls them equal.

## With a schema

```swift
struct Line: Codable { let sku: String; let qty: UInt16 }
enum Status: Codable { case pending, shipped(tracking: String) }
struct Order: Codable { let id: Int; let lines: [Line]; let status: Status }

let schema = try HausSchema.compile(HausSources.read("order.schema.haus"))
let order = try schema.decode(Order.self, from: text)   // the type named like your Swift type

let orderType = try schema.type("Order")
print(try orderType.stringify(order, FormatOptions(layout: .compact)), terminator: "")
```

Reading the files is a step of its own (`HausSources.read`); compiling reads none. The schema checks the value first, then your types are filled. A record is a struct, a variant an enum whose cases are the tags with a lowercase first letter (`Shipped` is `shipped`), `Maybe` an `Optional`. Integers are any fixed-width integer; a value that doesn't fit is `out-of-range`. `Decimal` defaults to `HausNumber` (alias `HausDecimal`, strict `HausNumber.make(_:)` / `init?(rawValue:)`), `std/time` types to distinct `RawRepresentable` structs (`HausDate`, `HausTime`, `HausDateTime`, `HausInstant`, `HausZonedDateTime`, `HausDuration`, `HausYearMonth`, `HausTimeZone`), and `std/uuid`'s `Uuid` to `Foundation.UUID` (lossless, written lowercase). Errors carry their code and place:

```swift
do {
    _ = try orderType.decode(Order.self, fromText: #"{ id: 7, lines: [{ sku: "TEA-01", qty: -1 }], status: Pending }"#)
} catch {
    print(error.code, error) // the place is $.lines[0].qty
}
```

All the mappings: [host types](/docs/types#host-types-in-each-language).

Without Swift types, `orderType.decode(value)` gives a `DecodedValue`. Its `value` is the `HausValue`, or `nil` when it holds what the schema calls a `Secret`; `reveal()` gives it with its secrets in full.

## What else you need to know

- **Packages.** The official ones (`@haus-fmt/money`, `@haus-fmt/geo`, `@haus-fmt/net`) are built in: `import @haus-fmt/money (Money)` just works. UUIDs are the standard module `std/uuid`: `import std/uuid (Uuid)`. Give others as values with the sources: `HausSources.read("order.schema.haus").with(package: try HausPackage.read("vendor/acme"))`, `HausPackage.read(folder:)` for a folder of packages, `HausPackage.read(_:in: Bundle.module)` for packages a Swift package ships as resources, or `HausPackage(manifest:schema:)` from texts you have. Nothing is ever searched for.
- **Rules.** Rules are written in the rule language in the schemas, packages' and standard modules' included, and one engine checks them all, always, on the value the schema decoded, before any codec: `Money(19.90, Bitcoin)` is [`rule-rejected`](/docs/errors#rule-rejected) whatever codecs you set, and a codec for `LatLng` doesn't change what `BBox`'s rule sees. The error's `type` (`"@haus-fmt/money@1#Currency"`) lets you map it to a message of your own. A std/time string its rule rejects is [`invalid-time`](/docs/errors#invalid-time) at the string. Nothing turns a rule off: for another definition, write your own type with its own rule. `SchemaType.check` checks a value, rules included, without Swift types. [What haus checks](/docs/checks)
- **Codecs.** Set them on the compiled schema: `schema.with(codec: InstantAsDate())` or `schema.with(codec: DecimalAsDecimal())`, built-in opt-in lossy `SchemaCodec`s for Foundation's `Date` (`std/time#Instant`) and `Decimal` (`prelude#Decimal`), or a `SchemaCodec` of your own that maps a haus type by its id (e.g., integer cents for `@haus-fmt/money@1#Money`). Your own files' types have ids that start with `./` and their path from the build's root, the same in every language (`./order#Order`, `./billing/order#Order`; `./schema#Order` for a schema from text), so a codec for a standard module's or a package's type never runs on one of yours. Take such an id from the schema by name, `try schema.type("Order").id`, rather than writing it: `try plain.with(codec: OrderAsCents(typeID: plain.type("Order").id))`, with `let typeID: String` in your codec. A codec chooses a host type and carries no rules; it may reject more than the rules, never less; its rejection is [`codec-rejected`](/docs/errors#codec-rejected), with your error as `underlyingError`. Two codecs for one id, or one for a `Stream` or a generic type, throws a `HausConfigurationError`; one for an id no type has is the warning `unused-codec`.
- **Streams.** `StreamReader` takes chunks and gives values as they complete; `HausValues(chunks)` is the same as an `AsyncSequence`. For a log that may hold one entry so far, `FormatOptions(stream: true)` makes `format` and `stringifyAll` keep the comma after it. [Logs and streams](/docs/tours/streams)
- **JSON.** `orderType.toJSON(order)` writes schema-based JSON, `decode(_:fromJSON:)` reads it. `importJSON` reads any JSON as haus. [Coming from JSON](/docs/from-json)
- **Limits.** `parse(text, limits: Limits(maxDepth: 64))` sets them. One limit bounds every length, `maxTextLength` (16 Mi characters): of a text, of each value of a stream, of a value built in code as it is written out, and of formatted text. The constructors take `limits:` too: `try .array(rows, limits: large)`. `.string` and `.bytes` are cases that can't throw: a text over the limit is refused by the first container it is put in, or by an encoder.
- **Writing in pieces.** `format`, `stringify`, `canonical`, `toHausJSON` and `orderType.toJSON` take `to:`, a closure that gets the text a piece at a time: `try stringify(value) { try file.write(contentsOf: $0) }`.
- **Warnings.** `schema.warnings` is what to point out in the schema file; `schema.files` gives the warnings of every file it imports too.
- **Hashes.** `hash` uses CryptoKit, so it exists on Apple platforms; on Linux, hash `canonical(value)` with a SHA-256 of your choice.
- **Secrets.** `Secret<T>` holds a value that is never printed, and that only the schema's encoder writes, and only when you pass `revealSecrets: true` (else `cannot-encode`, at the secret; `JSONEncoder` fails on it). A `DecodedValue` prints a secret as `<redacted>` and gives it only with `reveal()`. [Config and secrets](/docs/tours/secrets)
- **Concurrency.** Values, schemas and their types are `Sendable`: tasks can share one schema.
- **Errors.** A `HausError` with a `code`, a `position` for text and `json` for the JSON form. [Error codes](/docs/errors)

## More

- [README of the Swift package](https://github.com/betalyra/haus-fmt/tree/main/swift): limits, streams, JSON and Codable in full.
- [Examples](https://github.com/betalyra/haus-fmt/tree/main/swift/Examples): `quickstart` and `order` (packages, rules and codecs). Run `swift run order` in `swift/`.
- [A tour of haus](/docs/tour).
