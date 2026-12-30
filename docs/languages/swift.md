---
title: Swift
description: Read haus into your own Codable structs and enums, checked with a schema.
---

Read haus into your `Codable` types with a schema, or into a `HausValue` you can switch on without one. Swift 6 on macOS 13, iOS 16 or later and Linux, no dependencies.

## Install

```swift title="Package.swift"
.package(url: "https://github.com/betalyra/haus-fmt", from: "0.1.0"),
// and in your target:
.product(name: "Haus", package: "haus-fmt"),
```

## Read a file with a schema

Save this as `order.schema.haus`:

```haus-schema title="order.schema.haus"
type Order = { id: Int, lines: Array Line, status: Status }
type Line = { sku: String, qty: UInt16 }
type Status = < Pending | Shipped { tracking: String } >

type Root = Order
```

```swift
import Haus

struct Line: Codable { let sku: String; let qty: UInt16 }
enum Status: Codable { case pending, shipped(tracking: String) }
struct Order: Codable { let id: Int; let lines: [Line]; let status: Status }

let schema = try HausSchema.compile(HausSources.read("order.schema.haus"))
let order = try schema.decode(Order.self, from: text)   // the schema's type with the same name
```

If the data doesn't fit, you get a `HausError` with a code and the place:

```swift
let orderType = try schema.type("Order")
do {
    _ = try orderType.decode(Order.self, fromText: #"{ id: 7, lines: [{ sku: "TEA-01", qty: -1 }], status: Pending }"#)
} catch {
    print(error.code, error)   // the place is $.lines[0].qty
}
```

## Read without a schema

```swift
let order = try parse(#"{ id: 7, total: 44.40, status: Shipped { tracking: "DE-4711" } }"#)

if case .string(let tracking)? = order["status"]?["tracking"] {
    print(tracking)   // DE-4711
}
if case .number(let total)? = order["total"] {
    print(total)      // 44.40
}
```

## What you get

| haus | Swift |
|---|---|
| a record | your struct |
| a variant | your enum: `Shipped` is the case `shipped` |
| `Maybe a`, an optional field | an optional |
| `Int`, `Int64`, … | any integer type; a value too big for it is an error |
| `Decimal`, `Date`, `Instant`, … | `HausNumber`, `HausDate`, `HausInstant`, … with the exact text |

All types: [Host types](/docs/languages/host-types).

## Write haus

```swift
try orderType.stringify(order, FormatOptions(layout: .compact))   // haus text
try orderType.toJSON(order)                                       // JSON for others
```

## Use your own types

A codec turns a haus type into yours. Two for Foundation are ready to use:

```swift
let withDates = try schema.with(codec: InstantAsDate())        // Date
let withDecimals = try schema.with(codec: DecimalAsDecimal())  // Decimal
```

For your own, write a `SchemaCodec`: [README](https://github.com/betalyra/haus-fmt/tree/main/swift).

## Also useful

- **Streams:** `HausValues(chunks)` is an `AsyncSequence` of entries. [Logs and streams](/docs/tours/streams)
- **Secrets:** a `Secret<T>` prints as `<redacted>`; `reveal()` gives you the value. [Config and secrets](/docs/tours/secrets)
- **JSON:** `importJSON` reads any JSON as haus.
- **Packages:** `@haus-fmt/money`, `geo` and `net` are built in. Add others with `sources.with(package:)`.
- **Hashes:** `hash` needs CryptoKit, so on Linux you hash `canonical(value)` yourself.
- **Limits:** `parse(text, limits: Limits(maxTextLength: 100_000))`.
- **Tasks** can share a schema.

## More

- [README of the Swift package](https://github.com/betalyra/haus-fmt/tree/main/swift): the whole API.
- [Examples](https://github.com/betalyra/haus-fmt/tree/main/swift/Examples)
