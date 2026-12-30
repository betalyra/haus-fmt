# @haus-fmt/haus

The haus data format for TypeScript and JavaScript, barebones and without
dependencies: the text (parser, writer, formatter, canonical form, hash),
values checked when they are built, schemas from `.schema.haus` files with
packages, rules and codecs, typed decoding and encoding, Standard Schema
support. Every step that can fail gives a `Result`; the one
exception is a `maxDepth` over 512, a `RangeError` (`unsupported-depth`).

```sh
npm install @haus-fmt/haus
```

In Node it needs version 24 or later.

Most applications are better served by [`@haus-fmt/effect`](../effect), which
builds on this package. Use this one when you want nothing else, or to build
your own layer on it.

> ⚠️ haus is a draft. Everything may still change.

## Results

```ts
import { pipe, Result } from "@haus-fmt/haus"

Result.succeed(1)                                     // { _tag: "Success", success: 1 }
Result.fail(e)                                        // { _tag: "Failure", failure: e }
pipe(r, Result.map(f), Result.flatMap(g))             // data-last, or Result.map(r, f)
Result.match(r, { onSuccess: …, onFailure: … })
Result.isSuccess(r), Result.isFailure(r)
```

The shape and the names are Effect 4's, and stay as they are. The failure of
a fallible function is a `HausError`: `HausSyntaxError` (with
`HausSchemaFileError` for schema files: `line`, `column`), `HausDecodeError`,
`HausRuleRejectedError` and `HausCodecRejectedError`
(a `path`, `$.items[2].price`, and the `line` and `column` of the value when
it was read from text), `HausEncodeError` (a `path`), `HausPackageError` (the
package layer, no place) and `HausConfigError` (a mistake of your
configuration, without a code).

## Read and write haus

```ts
import { format, formatText, parse, parseAll, parsePlain, stringify, WriteOptions } from "@haus-fmt/haus"

const text = `{ id: 1042, total: 30.30, status: Shipped, note: None }`

parse(text)                          // Result<Value, HausSyntaxError>: the haus data model
parseAll(text)                       // every top-level value (a stream)
parsePlain(text)                     // plain JS values: { id: 1042n, total: "30.30", status: "Shipped", note: { _tag: "None" } }
stringify(value, { style: "compact" })        // Result<string, HausEncodeError>: only a pretty text can be too long
format(values, { stream: true })              // a file: a comma after each value, a single one too
formatText(text, { style: "pretty" })         // reformat text, comments kept: Result<string, HausSyntaxError | HausEncodeError>
const wide = WriteOptions.make({ indent: 4, width: 120 })   // checked when made: Result<WriteOptions, HausConfigError>
```

The plain view: strings, `bigint` for whole numbers (any size, so a field's
type never depends on its values), `string` for decimals (exact), `boolean`,
`Uint8Array` for bytes, string literals for tags without payload, `{ _tag, … }`
for other variants. `None` and `Some(x)` are tagged, `{ _tag: "None" }` and
`{ _tag: "Some", value: x }`, so `Some(None)` stays apart from `None`.

`parseWith(schema, text)` validates the plain view with any
[Standard Schema](https://standardschema.dev) (Zod, Valibot, ArkType, Effect
Schema), giving a Result; what the schema rejects is a `HausValidationError`.

## Values

```ts
import { canonical, compare, equals, hash, Value } from "@haus-fmt/haus"

const order = Value.record({ id: Value.number(7), status: Value.variant("Paid"), tags: Value.array([Value.string("new")]) })
// Result<HRecord, HausEncodeError>; a part may be a value or the Result of building one

Value.number("0xFF")       // Success: 255 (normalized as the parser normalizes it)
Value.number("01")         // Failure: invalid-number
Value.variant("paid")      // Failure: invalid-tag
Value.record([["a", x], ["a", y]])   // Failure: duplicate-key
```

A `Value` is always a valid haus value within the limits it was built with
(spec §7, §11). Constructors check what they are given, with the default
limits: 1000 characters and an exponent of 6144 per number on its normalized
literal (`number-too-long`, `exponent-too-large`), 256 levels
(`nesting-too-deep`), and a length of 16 Mi characters written out
(`text-too-long`). The length counts a part shared by two places twice, so a
value whose parts share each other too much (`x(n+1) = [x(n), x(n)]`) is
refused where it is built. A part parsed with larger limits keeps them.
`Value.withLimits({ maxTextLength: 64 * 1024 * 1024 })` gives the same
constructors with other limits, for readers that take them.

So what takes a value is total: `toHausJson`, `canonical`, `equals`, `compare`
give a result for every value, and `hash` and `hashAll` a Promise (Web Crypto)
that never rejects. `stringify` and `format` write every value on one line
(compact, minimised). Pretty indents each line by its depth, so a deep value can
become hundreds of times longer: beyond `maxTextLength` it is `text-too-long`.

Values are read-only: their types are readonly and the arrays inside them
frozen. Changing one anyway (a cast, a `Map`'s `set`) is a programming error;
the writers notice it from the recorded sizes and throw `value-changed`,
instead of hanging or writing something else.

## Schemas

Schemas come from `.schema.haus` files. Reading is separate from compiling,
and compiling reads no file. Reading takes the file access as an argument, so
this package never touches a file system itself and runs on the web, Bun and
Node:

```ts
import { Files, pipe, Result, Schema, Sources } from "@haus-fmt/haus"
import { nodeFiles } from "@haus-fmt/haus/node"

// From disk (Node, Bun): the entry file, the files it imports relatively, the packages given.
const sources = await Sources.read("order.schema.haus", nodeFiles, { packages: ["vendor/acme"], folders: ["schemas"], root: ".." })
// From memory (the web, tests, a database): the same read, the same checks.
const files = Files.fromMap({ "order.schema.haus": text, "common.schema.haus": common })
const fromMemory = Sources.readSync("order.schema.haus", files)
// Or the texts themselves.
const fromData = Sources.make("order.schema.haus", { "order.schema.haus": text, "common.schema.haus": common })

const schema = Result.flatMap(sources, Schema.compile)   // Result<Schema, HausError>
```

A `Files` is two methods that may answer at once or with a Promise: `read(path, limit)`
(a regular file's bytes, or `undefined`) and `list(dir, limit)` (a directory's names, for
the spelling checks of imports). `limit` is what the read takes at most: a longer file or
list may be cut one after it. A file system adds `kind` (`lstat`) and `realPath`. Over `fetch`:

```ts
const at = (path: string) => new URL(path.replace(/^\/+/, ""), "https://example.com/schemas/")
const remote: Files = {
  read: async (path) => { const r = await fetch(at(path)); return r.ok ? new Uint8Array(await r.arrayBuffer()) : undefined },
  list: async (dir) => { const r = await fetch(at(`${dir}/index.json`)); return r.ok ? await r.json() : undefined },
}
const fetched = await Sources.read("order.schema.haus", remote)
```

The read (spec §13.3) is written once, whatever the file access: relative imports
stay inside the build's root, each name is spelled as its directory lists it, a
package's files are `package.haus` and `schema.haus`, sizes are checked, and
messages show relative paths. A schema has at most 1 MiB, in a file or given as text
(`file-too-large`). One read takes at most 256 schema files, 16 MiB of
all its files together, 4096 entries of a folder of packages and 1,048,576 of the
other directories it lists; it stops there (`too-many-files`). `nodeFiles` adds what only a real file system
needs: no link followed at the last name, regular files only, the file opened
the one `lstat` saw, no blocking.

A schema's types have handles, which carry their TypeScript types.
[`@haus-fmt/import`](../import) declares them for a schema file
(`import { Order, schema } from "./order.schema.haus"`); the official
packages export theirs (`@haus-fmt/haus/money`); `Prelude` and `StdTime` have
the built-in ones; `Type.make<Const<A>>("./app#Order")` makes one by hand.

Without `@haus-fmt/import`, write the types to a file: `Schema.declarations`
gives a TypeScript module with each type of the schema and its handle.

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

From here on, `schema` is the `Schema` itself, taken out of its Result (or
imported with `@haus-fmt/import`):

```ts
import { Order } from "./order.types.ts"
Schema.decode(schema, Order)(text)          // Result<Order, HausError>, no cast
```

Use `@haus-fmt/import` where its loader fits (Node, tsx, Vite, `tsc` 7.1):
there is no file to keep in step with the schema. Use the script for any
other build, an older TypeScript, or types you want to see in the repository.

```ts
Schema.decode(schema, Order)(text)          // Result<Order, HausError>; also Schema.decode(schema, Order, text)
Schema.decodeValue(schema, Order)(value)    // from a parsed Value
Schema.encode(schema, Order)(order)         // Result<Value, HausError>
Schema.stringify(schema, Order)(order, { style: "compact" })
Schema.toJson(schema, Order)(order)         // schema-based JSON (spec §16.3); Schema.fromJson reads it back
Schema.decodeStream(schema, Log, response.body!)   // a Result per value as it arrives
Schema.standard(schema, Order)              // a Standard Schema of the type
```

Writing a `closed` record with a field its type doesn't list is
`unknown-field` at the field, as decoding one is (a property that is
`undefined` counts as missing); an open record leaves such a field out.

A stream type (`type Log = Stream Entry`) has a `StreamType` handle:
`Schema.decode(schema, Log)` gives its items, `Schema.stringify(schema, Log)`
writes them each followed by a comma.

Decoding follows the plain view above: `Int` is a `bigint`, `Int8` …
`UInt32` and floats numbers, `Decimal` its exact text, std/time types their
checked text (branded strings, built with `Decimal.make(text)`, `Date.make(text)`, …), `Maybe a` `{ _tag: "None" } | { _tag: "Some", value }`
(built with `Maybe.none`, `Maybe.some(x)`, `Maybe.fromNullable(x)`), `Map v` a
`ReadonlyMap`, `Any` the `Value`, `Secret a` a `Secret<A>`, variants tagged
unions (`{ _tag, …fields }`, `{ _tag, values: [...] }`, `{ _tag, value }`),
open variants with an `Unknown` for tags they don't list.

## Packages and rules

A schema imports packages by name: `import @haus-fmt/money (Money)`, and
standard modules by theirs: `import std/uuid (Uuid)`. Nothing is ever looked
for (no `node_modules` search): a compile has

- the **standard modules** (`std/time`, `std/uuid`), built in;
- the **official packages** (`@haus-fmt/money`, `@haus-fmt/geo`, `@haus-fmt/net`), built in.
  A copy given must be the built-in one byte for byte, else
  `duplicate-package`;
- packages given **as values**: `Sources.withPackage(pkg)`, a library's
  bundle (it carries the bundles it imports), or
  `Package.make({ manifest, schema })` from data;
- packages read from **directories** given to `Sources.read` (`packages`,
  `folders`), or with `readPackage(dir, files)` and `readPackages(folder, files)`.

Rules are written beside their types in the rule language (spec/rules.md),
in any schema file: yours, a package's `schema.haus`, a standard module's.
Every rule is checked, always: on every value of its type that is decoded
(`rule-rejected`) or encoded (`cannot-encode`), on the value the type's
schema decoded without any codec, whatever codecs are set for the type or
the types inside it (`BBox`'s rule sees its corners as decoded `LatLng`s,
whatever a `LatLng` codec makes of them). A rejection is a
`HausRuleRejectedError` with the type's id (`type`:
`@haus-fmt/money@1#Currency`) as a field and JSON member, and the rule's
message as its reason. A std/time string its type's rule rejects is
`invalid-time` at the string instead (the types are built in). Checking only
(`checkText(schema, "Order", text)`, from `@haus-fmt/haus/internal`) checks the same rules on the same values,
on by default (given a schema file alone, those of the file and what it
imports).

A rule that doesn't load fails the compile at its place (`rule-invalid`,
`rule-too-large`). A package whose manifest still has the field `rules` of
packages draft 0.2 is `package-manifest` at the import that reaches it, and
an import of the former package `@haus-fmt/uuid` that isn't found says to
import `std/uuid`.

## Codecs

A codec chooses the host type of a named type without parameters: yours, a
package's, `prelude#Decimal` or `std/time#Instant`. It is a typed pair:

```ts
import { Codec, Instant, Result, Schema, StdTime } from "@haus-fmt/haus"

const instantAsDate = Codec.make(StdTime.Instant, {
  decode: (s) => Result.succeed(new Date(s)),     // lossy: the offset as written is dropped
  encode: (d) => (Number.isNaN(d.getTime()) ? Result.fail("an invalid Date") : Instant.make(d.toISOString())),
})
const withDates = Schema.withCodec(schema, instantAsDate)   // a Result
// Result.flatMap(withDates, (s) => Schema.decode(s, Order)(text)): every Instant is a Date, in the types too
```

A codec runs after the type's schema, its rules included, and carries no rules
of its own: it chooses a host type, and can reject more values,
never fewer. What `decode` fails with is your own error, kept and typed:
decoding fails with a `HausCodecRejectedError<E>` (`codec-rejected`, at the
type's place), its `type` the codec's type id and its `cause` your error,
from which the message comes (the JSON form has no cause):

```ts
class UnsupportedCurrency extends Error {}
const shopCurrency = Codec.make(Currency, {
  decode: (c) =>     // a string, or an Unknown for a tag with a payload
    typeof c === "string" && SHOP.has(c)
      ? Result.succeed(c)
      : Result.fail(new UnsupportedCurrency(`${typeof c === "string" ? c : c.tag} is not sold here`)),
  encode: Result.succeed,
})
// with the Schema of Schema.withCodec(schema, shopCurrency) as withShop:
// Schema.decode(withShop, Order)(text): Result<Order, HausError<UnsupportedCurrency>>
// failure instanceof HausCodecRejectedError → failure.cause: UnsupportedCurrency
```

A value a rule rejects is the rule's (`rule-rejected`), never the
codec's. Inside a `Secret` either rejection is `invalid-secret`; a failing
`encode` is `cannot-encode`. When codecs nest (a `Currency` codec inside a
`Money` one), they run inside out, and the outer codec receives the inner
part's host value. Two codecs for one id, or one for a type that can't have
one (a generic type, a `Stream`), are a `HausConfigError`; a codec for an id
no type has adds the warning `unused-codec` to `schema.warnings`.

`schema.warnings` has the entry file's own warnings (a deprecated type used, a
type no value can have, …); `schema.file.files` has those of every file, the
entry file's first, at most 200 in all.

`Schema.optimize(schema, Order)` makes `decode` and `stringify` of a type
read and written very often use generated code (`new Function`, or code
`@haus-fmt/import` built ahead): about 5–25% faster for one type, or a few,
used over and over. Mark only the types you measured as hot: each type gets
code of its own, which the engine optimizes only once that type has been
used often, so marking hundreds of types that are each used a few times is
slower than the default (0.8× on GitHub's 444 API types).

## Secrets

`Secret a` decodes to a `Secret<A>`: printing, logging and `JSON.stringify`
show `<redacted>`, `expose()` gives the value. A `Value` can't hold one.
Encoding refuses one by default, `cannot-encode` at the secret, in an error
that doesn't show it; `revealSecrets: true` writes it in full, by your choice:

```ts
Schema.stringify(schema, Config)(config)                          // Failure: cannot-encode at $.apiKey
Schema.stringify(schema, Config)(config, { revealSecrets: true }) // the file, secret included
```

## JSON

```ts
importJson('{"total": 19.90, "ok": true}')   // any JSON as haus (spec §16.1): Result<Value, HausError>
toHausJson(value)                             // self-describing JSON (§16.2): total
fromHausJson(text)                            // and back, to an equal value
```

Schema-based JSON (§16.3) is `Schema.toJson` and `Schema.fromJson`.

## Limits

Readers and encoders take the limits of spec §7: `maxDepth` (256 by default),
`maxNumberLength` (1000), `maxExponent` (6144) and `maxTextLength` (16 Mi): the
characters of a text, of each value of a stream (from the comma before it to the
next), and of an encoded value written out. A longer one is `text-too-long`,
found before it is parsed; a long file of many values is read with
`parseStream`, or with a larger limit. The canonical form and hashing take none:
a value is within the limits it was built with. Writers take `maxTextLength`, for
the pretty layout and for text that is formatted.

A schema has one limit too, on what it costs to load (spec §14): a fixed budget,
the same in every binding (`schema-too-large`). `compileReport(schema.file)`
gives the cost and what it is made of, for tests.

`maxDepth` is at most `MAX_SUPPORTED_DEPTH`, 512: the parser, the schema
decoders and encoders and the JSON mappings recurse, and 512 levels fit
Node's default stack. The stack every path needs at 512 levels is
`STACK_NEEDED_MB`, 1.5 MiB as a worker's `resourceLimits.stackSizeMb`. A
worker with a smaller stack works to fewer levels: deeper input fails with
`nesting-too-deep`, never with the engine's `RangeError`.

## Errors

Every error but a `HausConfigError` has a `code` (spec §17), the same in every haus binding and
documented at `https://haus-fmt.org/docs/errors#<code>`, and a `hint`.
`errorJson(e)` (or `JSON.stringify(e)`) gives the JSON form, for tools and
agents:

```ts
Result.match(parse("Heartbeat\n{ at: 1 }"), {
  onSuccess: () => {},
  onFailure: (e) => errorJson(e),
  // { code: "payload-newline", message: "expected ',' between top-level values, found '{'",
  //   line: 2, column: 1, expected: "','", found: "'{'", hint: "…", docs: "…#payload-newline" }
})
```

An error of a value has its `path`. Read from text (`Schema.decode`,
`decodeStream`, `fromJson`), it also has the `line` and `column` where the
value stands in the whole text (a missing field: its record; a field that a
closed record doesn't list: its key). They are looked for only after a
failure, and are not in the message. A value given as a value
(`Schema.decodeValue`) has none.

## Modules

| | |
|---|---|
| `@haus-fmt/haus` | everything above |
| `@haus-fmt/haus/node` | `nodeFiles`: file access for Node and Bun (`node:fs`), the only module that imports `node:*` |
| `@haus-fmt/haus/money`, `/geo`, `/net`, `/uuid` | the official packages' values and handles, and std/uuid's handle |
| `@haus-fmt/haus/internal`, `/codegen` | the internals for first-party tools (Effect, the import tool, the editor); not a stable API |

Typed `.haus` imports: [`@haus-fmt/import`](../import). Effect: [`@haus-fmt/effect`](../effect).

## More details

- **Host types and Temporal.** `Decimal`, `Date`, `Time`, `DateTime`, `Instant`, `ZonedDateTime`, `Duration`, `YearMonth`, `TimeZone` and `Uuid` are branded strings with strict `.make(text)` (no normalizing) and `.is(u)` companions. `dateAsPlainDate` and `yearMonthAsPlainYearMonth` are opt-in lossless codecs for `Temporal.PlainDate` and `Temporal.PlainYearMonth`.

`Sources.read` is the only step that reads files, and it reads them through the file access you give it: `@haus-fmt/haus` itself never touches a file system, so it runs on the web, Bun and Node alike. `nodeFiles` (from `@haus-fmt/haus/node`, for Node and Bun) reads from disk with every check of a real file system: no link followed, regular files only (opened without blocking, so a FIFO or a device never holds a read up), the file opened the one looked at. On Windows Node has no open that refuses a link: there `lstat` must see a regular file and the opened file must be that one (device and inode), which stands in. Node can't open a file in a directory it holds open (no `openat`), so a file is opened by the path the read checked name by name: on Linux the opened file's real path is read back from `/proc/self/fd` and must be that path, so a directory on it swapped for a link after the check is caught. On macOS and Windows there is no such check: the directory's real path is checked again just before the open, and a directory swapped for a link in the moment between the two can still be followed (the file opened is still a regular file). Anything else is a `Files`, two methods (`read` and `list`) that may answer at once or with a Promise:

Checking only, as tools do (`checkText(schema, "Root", text)`, from `@haus-fmt/haus/internal`), checks the same rules on the same values, on by default: checking and decoding accept the same values and reject the others with the same code, at the same place. Given a schema file alone, it checks the rules of that file and of what it imports. A check reports at most `MAX_ERRORS` (200) errors, then stops (`stopped`), and at most `MAX_HINTS` (200) hints, counting the rest (`moreHints`); each issue's `path` is the place as a tool shows it, each key cut at 40 characters, and its `steps` are the place whole. `inferSchema` gives at most 100 problems and counts the rest (`more`). A schema has one load budget ([rules.md §7.1](https://haus-fmt.org/docs/spec/rules)), shared by every file it loads (the files it imports and the packages it reaches, each once; the standard modules cost nothing), each use of a pattern costing 32 × its nodes + positions × (positions + ranges): past it, [`schema-too-large`](https://haus-fmt.org/docs/errors#schema-too-large). Anything within it loads in well under a second.
