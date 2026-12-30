---
title: TypeScript
description: Import haus files with their types, or read haus text and check it with a schema.
---

`@haus-fmt/haus` has no dependencies and runs in Node 24 or later, Bun and the browser. If you use Effect, take [`@haus-fmt/effect`](/docs/languages/effect) instead.

## Install

```sh
npm install @haus-fmt/haus @haus-fmt/import
```

`@haus-fmt/import` lets you import `.haus` files. You only need it for that.

## Import a file

```ts title="main.ts"
import order from "./order.haus"

console.log(order.id)   // 7n
```

```sh
node --import @haus-fmt/import/register main.ts
```

If `order.schema.haus` is next to `order.haus`, the import checks the file and gives you its types. Without a schema, the types come from the data. How to set up your editor and Vite: [`@haus-fmt/import`](https://github.com/betalyra/haus-fmt/tree/main/typescript/packages/import).

## Read text with a schema

For data you receive, such as a request body.

Save this as `order.schema.haus`:

```haus-schema title="order.schema.haus"
type Order = { id: Int, lines: Array Line, status: Status }
type Line = { sku: String, qty: UInt16 }
type Status = < Pending | Shipped { tracking: String } >

type Root = Order
```

```ts
import { Result, Schema } from "@haus-fmt/haus"
import { Order, schema } from "./order.schema.haus"

const order = Schema.decode(schema, Order)(text)

Result.match(order, {
  onSuccess: (o) => console.log(o.id, o.status),   // 7n { _tag: "Shipped", tracking: "DE-4711" }
  onFailure: (e) => console.error(e.code, e.message),
})
// for qty: -1: out-of-range -1 is out of range for UInt16 (0 to 65535) at $.lines[0].qty
```

Reading gives you a `Result`: `{ _tag: "Success", success }` or `{ _tag: "Failure", failure }`.

Not using the import? Read the schema with `Sources.read` and `Schema.compile`: [README](https://github.com/betalyra/haus-fmt/tree/main/typescript/packages/haus#schemas).

## Read text without a schema

```ts
import { parsePlain } from "@haus-fmt/haus"

parsePlain(`{ id: 7, total: 44.40, note: None }`)
// Success: { id: 7n, total: "44.40", note: { _tag: "None" } }
```

Already have Zod, Valibot or ArkType schemas? `parseWith(YourSchema, text)` checks the text with them.

## What you get

| haus | TypeScript |
|---|---|
| `Int`, `Int64`, `UInt64` | `bigint` |
| smaller integers, floats | `number` |
| `Decimal`, `Date`, `Instant`, … | a string with its exact text, as a type of its own |
| `Shipped { tracking: "…" }` | `{ _tag: "Shipped", tracking: "…" }` |
| `None`, `Some(x)` | `{ _tag: "None" }`, `{ _tag: "Some", value: x }` |

All types: [Host types](/docs/languages/host-types).

## Write haus

```ts
Schema.stringify(schema, Order)(order, { style: "compact" })   // haus text, checked with the schema
Schema.toJson(schema, Order)(order)                            // JSON for others
```

Without a schema, build values with `Value.record({ … })` and write them with `stringify`.

## Use your own types

A codec turns a haus type into yours:

```ts
import { Codec, Instant, Result, Schema, StdTime } from "@haus-fmt/haus"

const instantAsDate = Codec.make(StdTime.Instant, {
  decode: (s) => Result.succeed(new Date(s)),
  encode: (d) => Instant.make(d.toISOString()),
})
const withDates = Schema.withCodec(schema, instantAsDate)   // a Result: every Instant is now a Date
```

## Also useful

- **Streams:** `parseStream(response.body)` and `Schema.decodeStream(schema, Log, response.body)` give each entry as it arrives. [Logs and streams](/docs/tours/streams)
- **Secrets:** a `Secret` prints as `<redacted>`; `secret.expose()` gives you the value. [Config and secrets](/docs/tours/secrets)
- **JSON:** `importJson(text)` reads any JSON as haus.
- **Packages:** `@haus-fmt/money`, `geo` and `net` are built in. Give others to `Sources.read` with `packages`.
- **Limits:** `parse(text, { maxTextLength: 100_000 })`.

## More

- [README of `@haus-fmt/haus`](https://github.com/betalyra/haus-fmt/tree/main/typescript/packages/haus): the whole API.
- [Examples](https://github.com/betalyra/haus-fmt/tree/main/typescript/examples)
