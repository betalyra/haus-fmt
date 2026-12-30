---
title: Effect
description: Decode and encode haus with Effect schemas, as Effects and Streams.
---

Decode haus with the Effect schemas you already have, or with a `.schema.haus` file. Decoding is an `Effect`, a file of many values a `Stream`, and errors are typed.

## Install

```sh
npm install @haus-fmt/effect effect
```

## Decode and encode

```ts
import * as Haus from "@haus-fmt/effect"
import { Effect, Schema } from "effect"

const Order = Schema.Struct({
  id: Schema.BigInt,
  total: Haus.Decimal,
  status: Haus.OpenUnion([Schema.TaggedStruct("Pending", {}), Schema.TaggedStruct("Shipped", { tracking: Schema.String })]),
  note: Schema.Option(Schema.String),
})

const text = `{ id: 7, total: 44.40, status: Shipped { tracking: "DE-4711" }, note: None }`

const program = Effect.gen(function* () {
  const order = yield* Haus.decode(Order)(text)
  // { id: 7n, total: "44.40", status: { _tag: "Shipped", tracking: "DE-4711" }, note: Option.none() }
  return yield* Haus.encode(Order, { style: "compact" })(order)
})
```

`Haus.OpenUnion` keeps a tag it doesn't know as `{ _tag: "@unknown", tag, value }`, so newer data still decodes.

## Use a schema file

With [`@haus-fmt/import`](https://github.com/betalyra/haus-fmt/tree/main/typescript/packages/import) and its target `"effect"`, import the types of a schema file as Effect schemas:

```ts
import { Order } from "./order.schema.haus"

const order = yield* Haus.decode(Order)(text)
```

Or read the file when your program runs:

```ts
import { NodeFileSystem } from "@effect/platform-node"

const program = Effect.gen(function* () {
  const sources = yield* Haus.readSources("order.schema.haus")
  const { schemas } = yield* Haus.compile(sources)
  return yield* Haus.decode(schemas.Order!)(text)
}).pipe(Effect.provide(NodeFileSystem.layer))
```

## Handle errors

| Error | When |
|---|---|
| `HausParseError` | the text isn't haus |
| `HausSchemaError` | a value doesn't fit the schema |
| `HausRuleRejected` | a rule rejected a value; `e.type` says which type's |
| `HausCodecRejected` | your codec rejected a value; `e.cause` is your own error |

Tell them apart with `Effect.catchTags`. `Haus.errorJson(error)` gives you the code, the place and a hint:

```ts
const Cart = Schema.Struct({ lines: Schema.Array(Schema.Struct({ qty: Schema.BigInt })) })
const error = yield* Effect.flip(Haus.decode(Cart)(`{ lines: [{ qty: 1.5 }] }`))
Haus.errorJson(error)
// { code: "not-an-integer", message: "expected a whole number, got the number 1.5",
//   line: 1, column: 18, path: "$.lines[0].qty", … }
```

## Use your own types

Pass codecs to `decode`. Some are ready to use: `Haus.instantAsDateTime`, `Haus.decimalAsBigDecimal`, `Haus.dateAsPlainDate`, and `currencyAsString` from `@haus-fmt/effect/money`.

```ts
const order = yield* Haus.decode(Order, Haus.instantAsDateTime)(text)   // Order from a schema file
```

Write your own with `Haus.codec`: [README](https://github.com/betalyra/haus-fmt/tree/main/typescript/packages/effect). What each type becomes: [Host types](/docs/languages/host-types).

## Also useful

- **Streams:** `Haus.decodeStream(Event)(response.body!)` is a `Stream` of events. [Logs and streams](/docs/tours/streams)
- **Secrets:** a `Secret` is a `Redacted`. [Config and secrets](/docs/tours/secrets)
- **JSON:** `Haus.toJson(Order)(order)` and `Haus.fromJson(Order)(json)`.
- **Packages:** `@haus-fmt/money`, `geo` and `net` are built in. Give others with `Haus.readSources(path, { packages })`.
- **Limits:** `Haus.decode(Order)(text, { maxTextLength: 100_000 })`.

## More

- [README of `@haus-fmt/effect`](https://github.com/betalyra/haus-fmt/tree/main/typescript/packages/effect): the whole API.
- [Examples](https://github.com/betalyra/haus-fmt/tree/main/typescript/examples)
