---
title: Effect
description: Decode and encode haus with Effect schemas, as Effects and Streams.
---

The recommended way to use haus in TypeScript. Decode haus with the Effect schemas you already write, or with schemas from `.schema.haus` files with their packages and rules. Decoding is an `Effect`, a file of values is a `Stream`, and errors land in the error channel with their place and code.

## Install

```sh
npm install @haus-fmt/effect effect
```

It builds on [`@haus-fmt/haus`](/docs/languages/typescript), which decides everything about haus (parsing, schema files, packages, rules, values and their limits); this package gives you Effect schemas, Effects and Streams of it.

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
  // { id: 7, total: 44.40, status: Shipped { tracking: "DE-4711" }, note: None }
})
```

`Shipped { tracking: … }` is a `TaggedStruct`, `None` and `Some(x)` an `Option`, and `Haus.Decimal` a branded string keeping the exact decimal text. `Haus.OpenUnion` keeps tags it doesn't list as `{ _tag: "@unknown", tag, value }`, so data from a newer sender still decodes.

## Errors

A value that doesn't fit fails with a `HausSchemaError`. `Haus.errorJson` gives its code, its position in the text, its place in the haus value and a hint:

```ts
const Cart = Schema.Struct({ lines: Schema.Array(Schema.Struct({ qty: Schema.BigInt })) })
const error = yield* Effect.flip(Haus.decode(Cart)(`{ lines: [{ qty: 1.5 }] }`))
Haus.errorJson(error)
// { code: "not-an-integer", message: "expected a whole number, got the number 1.5",
//   line: 1, column: 18, path: "$.lines[0].qty", hint: "Write the integer without a fraction or exponent.", … }
```

Text that isn't haus is a `HausParseError`, with a line and column. A value a rule rejects is a `HausRuleRejected`, and one your codec rejects a `HausCodecRejected` (below), so `Effect.catchTags` tells them apart.

A value that can't be encoded is a `HausSchemaError` too (`cannot-encode`, or the limit it is beyond), with its `path` in the value you gave the encoder, which its message ends with. A field that a `closed` record of a schema file doesn't list is `unknown-field`:

```ts
const Order = Schema.Struct({ items: Schema.Array(Schema.Struct({ price: Schema.Finite })), note: Schema.Option(Schema.Struct({ weight: Haus.Float32 })) })
const error = yield* Effect.flip(Haus.encode(Order)({ items: [{ price: 1 }, { price: "2" as never }], note: Option.none() }))
error.message   // "Expected number\n  at $.items[1].price"
```

An `Option`'s content is `.value` there (`$.note.value.weight`), a payload's arguments `.values[1]`, a positional argument its field, as Effect names them. `place`, and the JSON form's `path`, is the place in the haus value written, as every binding reports it: `$.note[0].weight`.

## Schema files

Reading is an `Effect` that needs Effect's own `FileSystem` (`effect/FileSystem`): provide `NodeFileSystem.layer` from `@effect/platform-node`, `BunFileSystem.layer` from `@effect/platform-bun`, or a layer of your own. Compiling reads nothing:

```ts
import { NodeFileSystem } from "@effect/platform-node"

const program = Effect.gen(function* () {
  const sources = yield* Haus.readSources("order.schema.haus")
  const { schemas } = yield* Haus.compile(sources)
  return yield* Haus.decode(schemas.Order!)(data)
}).pipe(Effect.provide(NodeFileSystem.layer))
```

The read is `@haus-fmt/haus`'s, with every rule of spec §13.3 (the build's root, exact spelling, packages' files, sizes), and with the checks a real file system needs, made on `FileSystem`: no link followed at the last name, regular files only, the file opened the one `lstat` saw. A `FileSystem` that can't open without following a link reads nothing (on Windows, where Node can't refuse a link at open, the `lstat` check stands in). `FileSystem.open` has no non-blocking open, so a FIFO swapped in between the check and the open can still hang that read; `@haus-fmt/haus`'s own reader opens non-blocking. Nor does a `FileSystem` file give its descriptor, so the file opened isn't checked against the path the read checked (`@haus-fmt/haus`'s reader does, on Linux, through `/proc/self/fd`): a directory on the path swapped for a link in the moment between the read's last check of it and the open can still be followed, on every system. `Haus.Sources.make(entry, { "order.schema.haus": text, … })` makes sources from texts you have from anywhere; for files from memory or over `fetch`, read with `@haus-fmt/haus`'s `Sources.read(path, files)` and a `Files` ([TypeScript](/docs/languages/typescript#with-a-schema)), then `Haus.compile` the result. `schemas` has the types the entry file defines, not those it imports. Compile errors are a `HausCompileError`, at their line and column in a schema file.

Or import them: with [`@haus-fmt/import`](https://github.com/betalyra/haus-fmt/tree/main/typescript/packages/import) and the target `"effect"`, `import { Order } from "./order.schema.haus"` gives Effect schemas, and `import order from "./order.haus"` the decoded data. `Int` is a `bigint`, `Decimal`, the `std/time` types and `Uuid` branded strings keeping their exact text, `Maybe` an `Option`. All of them: [host types](/docs/types#host-types-in-each-language).

## Packages and rules

The standard modules (`std/time`, `std/uuid`) and the official packages (`@haus-fmt/money`, `@haus-fmt/geo`, `@haus-fmt/net`) are built in. Nothing is looked for: every other package is given, as a directory (`Haus.readSources(path, { packages, folders })`, `Haus.readPackage`) or a value (`Haus.Package.make({ manifest, schema })`), with `Haus.Sources.withPackage`. Two different packages with one name fail the compile ([`duplicate-package`](/docs/errors#duplicate-package)), imported or not; a name in the scope `@haus-fmt/` that isn't built in is [`package-manifest`](/docs/errors#package-manifest).

```ts
const acme = yield* Haus.readPackage("vendor/acme")
const { schemas } = yield* Haus.compile(Haus.Sources.withPackage(sources, acme))
```

Every rule is checked, always: the rules of your schema files, of the standard modules and of every package, each written beside its type in the [rule language](/docs/spec/rules). A package's rules are in its `schema.haus`, so they come with it; there is nothing to supply and nothing to switch off. `Money(1, Eur)` and `LatLng(91, 0)` fail with `rule-rejected`, whatever codecs you pass. A rule that doesn't load is a `HausCompileError` (`rule-invalid`) at its place; a package whose manifest still has the field `rules` of packages draft 0.2 is a `HausCompileError` [`package-manifest`](/docs/errors#package-manifest) at the import that reaches it. An import of the former package `@haus-fmt/uuid` fails with a hint to import `std/uuid`.

A rule runs on the haus value before Effect decodes it, on the value as `@haus-fmt/haus` decodes its type without codecs, so a codec for the type or for a type inside it never changes what it sees. A value it rejects is a `HausRuleRejected` (`rule-rejected`) at the type's place, with `type` (the type's id, `@haus-fmt/money@1#Currency`; a type of your own files `./order#Order`) and the rule's message as its message; inside a `Secret` it is a `HausSchemaError` `invalid-secret`; encoding it, `cannot-encode`. A std/time string that its type's rule rejects is a `HausSchemaError` [`invalid-time`](/docs/errors#invalid-time) at the string instead (the types are built in). [What haus checks](/docs/checks)

## Codecs

A codec maps a haus type onto your own type, after the schema's checks, its rules included; it carries no rules of its own. Written as a typed pair, its error is yours, typed, in the error channel:

```ts
import { Data, Effect, Result } from "effect"

class UnsupportedCurrency extends Data.TaggedError("UnsupportedCurrency")<{ readonly currency: string }> {}
const shopCurrency = Haus.codec(schemas.Currency!, {
  decode: (c) => (SHOP.has(c) ? Result.succeed(c as "EUR" | "USD") : Result.fail(new UnsupportedCurrency({ currency: c }))),
  encode: Result.succeed,
})

Haus.decode(schemas.Order!, shopCurrency)(text).pipe(
  // Effect<Order, HausParseError | HausSchemaError | HausLimitsError | HausRuleRejected | HausCodecRejected<UnsupportedCurrency>>
  Effect.catchTags({
    HausRuleRejected: (e) => …,   // e.type: the type whose rule rejected it
    HausCodecRejected: (e) => …,  // e.type, e.cause: your UnsupportedCurrency
  }),
)
```

A codec takes the type's schema by name (`schemas.Currency`, a type of your own files), never its id: `Haus.idOf(schemas.Currency!)` gives the id if you need it (`./order#Currency`, `./` and the file's path from the build's root without `.schema.haus`).

A `HausCodecRejected` is at the codec's type's place, with its `type` and your error as `cause`, from which its message comes; its JSON form has no cause. Inside a `Secret` it is a `HausSchemaError` `invalid-secret`; a failing `encode` is `cannot-encode`. A codec can also be an ordinary Effect Schema transformation of the base schema, `Haus.codec(schemas.Money!, (base) => base.pipe(Schema.decodeTo(Cents, toCents)))`: what it rejects is a `HausCodecRejected<unknown>`, Effect's issue as the cause.

## What else you need to know

**Codecs** go with the decoder: `Haus.decode(schemas.Order!, cents)(text)`. The modules `@haus-fmt/effect/money`, `/geo` and `/net` export the official packages and host-type codecs, which carry no rules: `currencyAsString`, `geoTypes`, `netAsStrings`. `std/uuid`'s `Uuid` is already a branded lowercase string (`Haus.Uuid`, also in `@haus-fmt/effect/uuid`) by default (`uuidAsString` is deprecated and only widens its static type to `string`).

- **Temporal (lossless).** `Haus.DateAsPlainDate` / `Haus.dateAsPlainDate` map `std/time#Date` to `Temporal.PlainDate`, and `Haus.YearMonthAsPlainYearMonth` / `Haus.yearMonthAsPlainYearMonth` map `std/time#YearMonth` to `Temporal.PlainYearMonth` without losing anything.
- **Lossy types, by choice.** `Haus.DecimalAsBigDecimal` gives a `BigDecimal`, `Haus.InstantAsDateTime` a `DateTime.Utc`, and `Haus.ZonedDateTimeAsDateTime` a `DateTime.Zoned` (with schema-file codecs `Haus.decimalAsBigDecimal`, `Haus.instantAsDateTime` and `Haus.zonedDateTimeAsDateTime`). Encoding them back can write another value with another hash, so they are opt-in.
- **Streams.** `Haus.decodeStream(Event)(response.body!)` is a `Stream<Event, HausError | HausSourceError>`: the values complete so far come before a source's own error, such as a lost connection. With `{ requireTerminator: true }` a last value that was cut off (`12` of `123`) is an error too. `Haus.encodeStream(Event)(events)` writes one value per chunk. [Logs and streams](/docs/tours/streams)
- **JSON.** `Haus.toJson(Order)(order)` and `Haus.fromJson(Order)(json)` read and write schema-based JSON; `encodeJsonLines` and `decodeJsonLines` do JSON Lines. [Coming from JSON](/docs/from-json)
- **Secrets.** `Secret a` is a `Redacted`: it shows `<redacted>`, and errors inside never show the value. Encoding refuses one (`cannot-encode`) unless you pass `revealSecrets: true`. [Config and secrets](/docs/tours/secrets)
- **Limits.** Decoders take them with their input: `Haus.decode(Order)(text, { maxDepth: 64 })`. The depth is at most 512.

## More

- [README of `@haus-fmt/effect`](https://github.com/betalyra/haus-fmt/tree/main/typescript/packages/effect): the type mapping, JSON and limits in full.
- [Examples](https://github.com/betalyra/haus-fmt/tree/main/typescript/examples): `logs` (a `Stream`) with Effect; `quickstart` and `order` with the barebones `@haus-fmt/haus`.
- [A tour of haus](/docs/tour) and [From schema to code](/docs/tours/typed).
