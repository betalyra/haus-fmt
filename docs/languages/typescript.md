---
title: TypeScript
description: Read and write haus in TypeScript and JavaScript, as plain values or typed by a schema.
---

`@haus-fmt/haus` is the barebones foundation: the haus text, values, and schemas from `.schema.haus` files with packages, rules and codecs. It has no dependencies, and every step that can fail gives a `Result` instead of throwing. Most applications are better served by [Effect](/docs/languages/effect), which builds on it; use this package directly when you want nothing else, or to build your own layer.

## With Effect (recommended)

[`@haus-fmt/effect`](/docs/languages/effect) is the full-featured way: the same schemas, packages and rules, as Effect schemas. A compiled schema's types are Effect schemas, every rule checked, always, before any codec, on the value as `@haus-fmt/haus` decodes it; codecs are ordinary Effect Schema transformations, secrets `Redacted`, errors Effect's, files of values `Stream`s. Reading files is an `Effect` that needs Effect's `FileSystem`; compiling needs nothing.

```ts
import * as Haus from "@haus-fmt/effect"
import { NodeFileSystem } from "@effect/platform-node"
import { Effect } from "effect"

const program = Effect.gen(function* () {
  const { schemas } = yield* Haus.readSources("order.schema.haus").pipe(Effect.flatMap(Haus.compile))
  return yield* Haus.decode(schemas.Order!)(text)   // HausParseError | HausSchemaError | HausRuleRejected (Money(1, Eur): Currency's rule)
}).pipe(Effect.provide(NodeFileSystem.layer))
```

It never decides anything about haus itself: parsing, schema files, packages, rules, values and their limits are this package's. The rest of this page is the barebones API.

## Install

```sh
npm install @haus-fmt/haus
```

In Node it needs version 24 or later.

## Read and write

```ts
import { parse, parsePlain, Result, stringify } from "@haus-fmt/haus"

const text = `{ id: 7, total: 44.40, status: Shipped { tracking: "DE-4711" }, note: None }`

parsePlain(text)
// Success: { id: 7n, total: "44.40", status: { _tag: "Shipped", tracking: "DE-4711" }, note: { _tag: "None" } }

const value = parse(text)                                     // Result<Value, HausSyntaxError>
Result.flatMap(value, (v) => stringify(v, { style: "compact" }))  // Success: "{ id: 7, total: 44.40, … }"
```

Integers are `bigint` of any size, so a field's type never depends on its values. `None` is `{ _tag: "None" }`, not `null`, so `Some(None)` and `None` stay apart. `parse` takes one value; `parseAll` reads a file of several (a stream).

`Result` has the shape and names of Effect's: `Result.succeed`, `fail`, `void`, `map`, `flatMap`, `match`, `isSuccess`, `isFailure`, data-first or data-last with `pipe`.

## Values

A `Value` is always a valid haus value within the limits it was built with. Building one is the only step that can fail; what takes one is total:

```ts
import { canonical, hash, Value } from "@haus-fmt/haus"

const order = Value.record({ id: Value.number(7), status: Value.variant("Paid") })   // Result<HRecord, HausEncodeError>
Value.variant("paid")                                                               // Failure: invalid-tag

if (Result.isSuccess(order)) {
  canonical(order.success)         // "{id:7,status:Paid}"
  await hash(order.success)        // a Promise that never rejects
}
```

Constructors check tags, numbers, Unicode, duplicate keys and every limit of the spec (1000 characters per number, 256 levels, 16 Mi characters for the whole value written out, where a part used twice counts twice). Values are read-only: changing one after it was built (a cast, a `Map`'s `set`) is a programming error, which the writers report as `value-changed` rather than hang. Writer options are checked when made: `WriteOptions.make({ indent: 4 })`.

## With a schema

Schemas come from `.schema.haus` files. Read them with their imports, compile, and decode with a type handle:

```ts
import { pipe, Result, Schema, Sources } from "@haus-fmt/haus"
import { nodeFiles } from "@haus-fmt/haus/node"
import { Root } from "./order.schema.haus"      // with @haus-fmt/import: types and handles

const schema = Result.flatMap(await Sources.read("order.schema.haus", nodeFiles), Schema.compile)
const order = Result.flatMap(schema, (s) => Schema.decode(s, Root)(text))   // Result<Root, HausError>
```

The examples below that decode with `schema` mean the `Schema` itself, taken out of this Result.

`Sources.read` is the only step that reads files, and it reads them through the file access you give it: `@haus-fmt/haus` itself never touches a file system, so it runs on the web, Bun and Node alike. `nodeFiles` (from `@haus-fmt/haus/node`, for Node and Bun) reads from disk with every check of a real file system: no link followed, regular files only (opened without blocking, so a FIFO or a device never holds a read up), the file opened the one looked at. On Windows Node has no open that refuses a link: there `lstat` must see a regular file and the opened file must be that one (device and inode), which stands in. Node can't open a file in a directory it holds open (no `openat`), so a file is opened by the path the read checked name by name: on Linux the opened file's real path is read back from `/proc/self/fd` and must be that path, so a directory on it swapped for a link after the check is caught. On macOS and Windows there is no such check: the directory's real path is checked again just before the open, and a directory swapped for a link in the moment between the two can still be followed (the file opened is still a regular file). Anything else is a `Files`, two methods (`read` and `list`) that may answer at once or with a Promise:

```ts
import { Files, Sources } from "@haus-fmt/haus"

// From memory: the web, tests, a database.
const files = Files.fromMap({ "order.schema.haus": order, "shared/address.schema.haus": address })
const sources = Sources.readSync("order.schema.haus", files)   // Files.fromMap answers at once

// Over fetch: paths from https://example.com/schemas/, each directory's names in its index.json.
const at = (path: string) => new URL(path.replace(/^\/+/, ""), "https://example.com/schemas/")
const remote: Files = {
  read: async (path) => { const r = await fetch(at(path)); return r.ok ? new Uint8Array(await r.arrayBuffer()) : undefined },
  list: async (dir) => { const r = await fetch(at(`${dir}/index.json`)); return r.ok ? await r.json() : undefined },
}
const fetched = await Sources.read("order.schema.haus", remote)
```

Whatever the file access, the read is the same (spec §13.3): relative imports stay inside the build's root, each name is listed by its directory with that spelling, a file inside a package is imported by the package's name, and sizes are checked: at most 1 MiB for a schema (also one given as text: [`file-too-large`](/docs/errors#file-too-large)), 256 schema files, 16 MiB of all files together, 4096 entries in a folder of packages and 1,048,576 in the other directories it lists, where reading stops ([`too-many-files`](/docs/errors#too-many-files)). `Sources.make(entry, { "order.schema.haus": text, … })` makes sources from texts you already have. The compiled schema has a handle for each type of the entry file by name (`schema.types.Root`, `schema.streams.Log`), each with its id (`schema.types.Root.id`, `./order#Root`). The entry file's name and the directories from the root to it must be names an import could spell (letters, digits, `_`, `-`, `.`): `My Schema.schema.haus` is [`import-not-found`](/docs/errors#import-not-found). A package's `schema.haus` given as the entry file is that package: its types have the package's ids (`@acme/orders@1#Order`) and it is among `schema.packages`. With [`@haus-fmt/import`](https://github.com/betalyra/haus-fmt/tree/main/typescript/packages/import), a schema file is a module that exports its compiled `schema` and a handle per type, and a data file is a module, typed and checked by the schema next to it. It works with Node, tsx, Vite and `tsc` 7.1.

Without it, a script writes the same types and handles to a file:

```ts
// scripts/order-types.ts: run it when the schema changes
import { Result, Schema, Sources } from "@haus-fmt/haus"
import { nodeFiles } from "@haus-fmt/haus/node"
import { writeFileSync } from "node:fs"

const schema = Result.flatMap(await Sources.read("order.schema.haus", nodeFiles), Schema.compile)
Result.match(Result.flatMap(schema, (s) => Schema.declarations(s)), {
  onSuccess: (text) => writeFileSync("order.types.ts", text),
  onFailure: (e) => { throw e },
})
```

```ts
import { Order } from "./order.types.ts"
Schema.decode(schema, Order)(text)          // Result<Order, HausError>, no cast
```

Use `@haus-fmt/import` where its loader fits: there is no file to keep in step with the schema. Use the script for any other build, an older TypeScript, or types you want to see in the repository.

A value that doesn't fit is a `Failure` with its place and a code:

```ts
Schema.decode(schema, Root)(text.replace("id: 7", `id: "7"`))
// Failure: HausDecodeError: expected Int, found string "7" at $.id   (code "type-mismatch", line 1, column 7)
```

The error's `line` and `column` are where the value stands in the text, of a stream in the whole text. They are looked for only after a failure; a value given as a value (`Schema.decodeValue`) has none.

`Schema.encode`, `Schema.stringify`, `Schema.toJson` and `Schema.fromJson` work the same way (writing a `closed` record with a field its type doesn't list is [`unknown-field`](/docs/errors#unknown-field), as decoding one is; an open record leaves it out), and `Schema.standard(schema, Root)` is a [Standard Schema](https://standardschema.dev). `Decimal`, the `std/time` types and `Uuid` decode to zero-cost branded strings (distinct at compile time, exact text at runtime), each exported with strict `.make(text)` and `.is(u)` companions; what every haus type becomes: [host types](/docs/types#host-types-in-each-language).

## Packages and rules

The standard modules (`std/time`, `std/uuid`) and the official packages (`@haus-fmt/money`, `@haus-fmt/geo`, `@haus-fmt/net`) are built in. Nothing is looked for: every other package is given, as a library's value or a directory. Two different packages with one name given to a compile fail it when it starts ([`duplicate-package`](/docs/errors#duplicate-package)), whether a schema imports the name or not, and a package whose name is in the scope `@haus-fmt/` but isn't built in is [`package-manifest`](/docs/errors#package-manifest) (in a folder, it is skipped).

```ts
import { Package, readPackage, Sources } from "@haus-fmt/haus"
import { nodeFiles } from "@haus-fmt/haus/node"

const sources = await Sources.read("order.schema.haus", nodeFiles, { packages: ["vendor/acme"], folders: ["schemas"] })
const acme = await readPackage("vendor/acme", nodeFiles)                         // a package value
const ids = Package.make({ manifest, schema })                                  // or one from plain data: a Result
```

`readPackage` and `Package.make` give a `Result`: take the `Package` out before `Sources.withPackage(pkg)`. Anything that isn't a `Package` given to `withPackage` throws a `TypeError` right away, as other misuse does.

Every rule is checked, always: the rules of your schema files, of the standard modules and of every package, each written beside its type in the [rule language](/docs/spec/rules). A package's rules are in its `schema.haus`, so they come with it; there is nothing to supply and nothing to switch off. `Money(44.40, Eur)` is rejected (`rule-rejected`), since `Eur` is not three capital letters. A rule that doesn't load fails the compile at its place (`rule-invalid`); a package whose manifest still has the field `rules` of packages draft 0.2 is [`package-manifest`](/docs/errors#package-manifest) at the import that reaches it. An import of the former package `@haus-fmt/uuid` fails with a hint to import `std/uuid`.

A rule is handed the value its type's schema decoded without any codec, also when you set codecs for the type or for types inside it: `BBox`'s rule sees its corners as decoded `LatLng`s, whatever your codec for `LatLng` makes of them. A value it rejects is [`rule-rejected`](/docs/errors#rule-rejected) at the type's place (inside a `Secret`, [`invalid-secret`](/docs/errors#invalid-secret)): a `HausRuleRejectedError` with the type's id as `type` (`@haus-fmt/money@1#Currency`, `std/uuid#Uuid`; a type of your own files `./order#Order`, `./` and its path from the build's root, so it never looks like a package's or a standard module's), so you can map it to text of your own, and the rule's message as the reason. Encoding it is `cannot-encode`. A std/time string that its type's rule rejects is [`invalid-time`](/docs/errors#invalid-time) at the string instead (the types are built in).

```ts
const r = Schema.decode(schema, Root)(text.replace("EUR", "Eur"))
if (Result.isFailure(r) && r.failure instanceof HausRuleRejectedError) {
  r.failure.type     // "@haus-fmt/money@1#Currency"
  r.failure.reason   // "a currency is three capital letters A-Z, without payload"
  r.failure.path     // ["total", 1]
}
```

Checking only, as tools do (`checkText(schema, "Root", text)`, from `@haus-fmt/haus/internal`), checks the same rules on the same values, on by default: checking and decoding accept the same values and reject the others with the same code, at the same place. Given a schema file alone, it checks the rules of that file and of what it imports. A check reports at most `MAX_ERRORS` (200) errors, then stops (`stopped`), and at most `MAX_HINTS` (200) hints, counting the rest (`moreHints`); each issue's `path` is the place as a tool shows it, each key cut at 40 characters, and its `steps` are the place whole. `inferSchema` gives at most 100 problems and counts the rest (`more`). A schema has one load budget ([rules.md §7.1](/docs/spec/rules)), shared by every file it loads (the files it imports and the packages it reaches, each once; the standard modules cost nothing), each use of a pattern costing 32 × its nodes + positions × (positions + ranges): past it, [`schema-too-large`](/docs/errors#schema-too-large). Anything within it loads in well under a second.

## Codecs

A codec chooses the host type of a named type, as a typed pair:

```ts
import { Codec, Instant, StdTime } from "@haus-fmt/haus"

const instantAsDate = Codec.make(StdTime.Instant, {
  decode: (s) => Result.succeed(new Date(s)),     // keeps the instant, drops the offset as written
  encode: (d) => (Number.isNaN(d.getTime()) ? Result.fail("an invalid Date") : Instant.make(d.toISOString())),
})
const withDates = Schema.withCodec(schema, instantAsDate)   // a Result
// Result.flatMap(withDates, (s) => Schema.decode(s, Root)(text)): every Instant is a Date, in the types too
```

Codecs run after the type's schema, its rules included, and carry no rules of their own: they choose host types, and can reject more values, never fewer. What `decode` fails with is your own error, kept and typed: decoding with the codec fails with a [`codec-rejected`](/docs/errors#codec-rejected) `HausCodecRejectedError<E>`, its `type` the codec's type id and its `cause` your error, from which its message comes.

```ts
class UnsupportedCurrency extends Error {}
const shopCurrency = Codec.make(Currency, {
  decode: (c) =>
    typeof c === "string" && SHOP.has(c)
      ? Result.succeed(c as "EUR" | "USD")
      : Result.fail(new UnsupportedCurrency(`${typeof c === "string" ? c : c.tag} is not sold here`)),
  encode: Result.succeed,
})
const r = Result.flatMap(Schema.withCodec(schema, shopCurrency), (s) => Schema.decode(s, Root)(text))   // Result<Root, HausError<UnsupportedCurrency>>
if (Result.isFailure(r) && r.failure instanceof HausCodecRejectedError) r.failure.cause   // UnsupportedCurrency
```

A codec for a type of your own files takes its handle by name from the compiled schema, so you never write its id: `schema.types.Sku` (its `id` is `./order#Sku`, `./` and the file's path from the build's root without `.schema.haus`), the stream types in `schema.streams`. With `@haus-fmt/import` the module's exports are the same handles, typed.

```ts
const withSkus = Schema.withCodec(schema, Codec.make(schema.types.Sku!, {      // schema.types.Sku.id: "./order#Sku"
  decode: (code) => Result.succeed(new Sku(code as string)),
  encode: (sku) => Result.succeed(sku.code),
}))
```

A value a rule rejects is the rule's (`rule-rejected`), never a codec's. Inside a `Secret` either is `invalid-secret`; a failing `encode` is `cannot-encode`. The JSON form (`errorJson`) has `type`, never the cause. Two for one type, or one for a type that can't have one (a generic type, a `Stream`), are mistakes of your configuration; a codec for an id no type has gives the warning [`unused-codec`](/docs/errors#unused-codec).

## What else you need to know

- **Host types and Temporal.** `Decimal`, `Date`, `Time`, `DateTime`, `Instant`, `ZonedDateTime`, `Duration`, `YearMonth`, `TimeZone` and `Uuid` are branded strings with strict `.make(text)` (no normalizing) and `.is(u)` companions. `dateAsPlainDate` and `yearMonthAsPlainYearMonth` are opt-in lossless codecs for `Temporal.PlainDate` and `Temporal.PlainYearMonth`.
- **Checking data.** Decoding reports the first error; the editor tools report them all with their places.
- **Streams.** `parseStream(source)` and `Schema.decodeStream(schema, Log, source)` yield a Result per value as it arrives. `format(values, { stream: true })` writes a comma after a single value too, so the next can be appended. [Logs and streams](/docs/tours/streams)
- **JSON.** `Schema.toJson(schema, Root)(order)` gives the JSON a JSON consumer expects; `importJson` reads any JSON as haus; `toHausJson` and `fromHausJson` carry any value through JSON. [Coming from JSON](/docs/from-json)
- **Secrets.** `Secret a` decodes to a `Secret<A>`: it prints `<redacted>`, and `expose()` gives the value. A `Value` can't hold one, and encoding refuses one (`cannot-encode`) unless you pass `revealSecrets: true`. [Config and secrets](/docs/tours/secrets)
- **Limits.** Every reader takes the limits of the spec: `parse(text, { maxDepth: 64 })`. The depth is at most 512. `maxTextLength` (16 Mi) counts the characters of a text, or of each value of a stream; it is checked before anything is parsed.
- **Errors.** Each has a `code` and a `hint`; `errorJson(e)` gives the JSON form for tools and agents. [Error codes](/docs/errors)

## More

- [README of `@haus-fmt/haus`](https://github.com/betalyra/haus-fmt/tree/main/typescript/packages/haus): the whole API.
- [Examples](https://github.com/betalyra/haus-fmt/tree/main/typescript/examples): `quickstart` and `order` with `@haus-fmt/haus`, `logs` with Effect, on the shared [example files](https://github.com/betalyra/haus-fmt/tree/main/examples).
- [A tour of haus](/docs/tour) and [From schema to code](/docs/tours/typed).
