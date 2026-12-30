# @haus-fmt/effect

haus with [Effect](https://effect.website), the recommended way to use haus in
TypeScript: decode and encode with Effect schemas, streams of values, schemas
from `.schema.haus` files with their packages and rules, and codecs that map
haus types onto your own. Everything haus decides (parsing, schema files,
packages, rules, values and their limits) comes from
[`@haus-fmt/haus`](../haus), the dependency-free foundation; this package makes
Effect schemas, Effects and Streams of it.

```sh
npm install @haus-fmt/effect effect
```

> ⚠️ haus is a draft. Everything may still change.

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

const program = Effect.gen(function* () {
  const order = yield* Haus.decode(Order)(text)                    // HausParseError | HausSchemaError, with positions
  return yield* Haus.encode(Order, { style: "compact" })(order)    // haus text again
})
```

| haus | Effect |
|---|---|
| `Circle { radius: 5 }` | `TaggedStruct("Circle", { radius })` |
| `Point(1, 2)` | `Haus.Positional(TaggedStruct("Point", { x, y }))`: arguments fill fields in order |
| `True` / `False` | `Boolean` |
| `None` / `Some(x)` | `Option(X)`; a missing field is not `None` (`optionalKey` for `x?: T`) |
| `19.90` | `Haus.Decimal`: the exact text, `"19.90"`; or `Number` (Float64), `Haus.Float32`, `BigInt` |
| `Instant("…")`, `ZonedDateTime("…")` | `Haus.Instant`, `Haus.ZonedDateTime`: the text as written |
| `Date("…")` and the other std/time types | `Haus.Date`, …: the text as written |
| an unknown tag in `Haus.OpenUnion` | `{ _tag: "@unknown", tag, value }` |
| any value (`Any`) | `Haus.Any`: the parsed haus `Value`, unchanged |
| a secret (`Secret a`) | `Schema.Redacted(A)`: shows `<redacted>`; errors inside never show the value; written only with `revealSecrets: true` |

These keep the value: encoding what they decoded writes an equal haus value
(spec §13.4), apart from what §15 drops by design (the spelling of a float,
`-0` as an integer, fields an open record ignores).

### Lossy Effect types, by choice

Effect's `BigDecimal` and `DateTime` keep less than the haus value. They are
there when you ask for them: as schemas for hand-written schemas, and as
codecs for schema files. Encoding what they decoded can write a different
haus value, with another canonical form and hash. Hash and sign the parsed
values, not re-encoded ones.

| Schema | Codec | Type | What it drops |
|---|---|---|---|
| `Haus.DecimalAsBigDecimal` | `Haus.decimalAsBigDecimal` | `BigDecimal` | exponent notation and `-0`: it keeps the scale (`19.90` stays `19.90`), but `-0` is written `0`, `15e2` as `1.5e3`, `1.5e-3` as `0.0015` |
| `Haus.InstantAsDateTime` | `Haus.instantAsDateTime` | `DateTime.Utc` | digits below the millisecond, the offset and the fraction as written: `10:00:00.250999+01:00` is written `09:00:00.250Z` |
| `Haus.ZonedDateTimeAsDateTime` | `Haus.zonedDateTimeAsDateTime` | `DateTime.Zoned` | the same, and zone names are looked up with Intl: an unknown zone is an error (std/time accepts any well-formed name), and a name Intl canonicalises is written that way (`Etc/UTC` as `UTC`) |

```ts
const Payment = Schema.Struct({ amount: Haus.DecimalAsBigDecimal, at: Haus.InstantAsDateTime })
const order = yield* Haus.decode(schemas.Order!, Haus.decimalAsBigDecimal)(text)   // Decimals as BigDecimals
```

Every type of the prelude takes a codec too, by its id: `Haus.prelude("Int")`
is the target (`prelude#Int`), and the codec applies to every `Int` of the
schema, in packages' types too; the declarations type each through
`Haus.Lookup`. An outer codec (one for `Money`) receives the host values
of parts that have codecs of their own, as built inside out (spec §13.4).

A DateTime that std/time can't write (a year beyond 9999) is an encoding
error: the writer never emits an invalid value. `Schema.BigDecimal`,
`Schema.DateTimeUtc` and `Schema.DateTimeZoned` work directly too, with the
same losses.

## Streams

```ts
const events = Haus.decodeStream(Event)(response.body!)    // Stream<Event, HausError | HausSourceError>
const text = Haus.encodeStream(Event)(events)               // Stream<string>, one value per chunk
```

The source, an Effect `Stream` or a web `ReadableStream`, is closed when the
decoding ends, however it ends: at an error, when enough is taken, or when it
is interrupted while a client stalls.

A web stream or an async iterable that fails (a client gone, a connection
reset) is a `HausSourceError`, with the source's own error as its `cause`; it
has no `code`, since nothing is wrong with the data. An Effect `Stream` fails
with its own error type. Either comes after the values that were complete
before it; a value that was still open is dropped.

A stream may end without a comma after its last value, so one that is cut off
can look whole: `12` of `123`. For network streams, ask for the last comma (in
JSON Lines, the last line feed), and a cut stream fails with `stream-truncated`:

```ts
Haus.decodeStream(Event)(response.body!, { requireTerminator: true })
```

## JSON

The same schemas read and write schema-based JSON (spec §16.3), the JSON a
JSON consumer expects. The schema says what JSON can't: that a string is a date
or a decimal.

```ts
const json = yield* Haus.toJson(Order)(order)     // '{"id":"1042","total":"19.90","status":{"_tag":"Pending"},"note":null}'
const back = yield* Haus.fromJson(Order)(json)    // HausParseError (not I-JSON) | HausSchemaError (doesn't fit), with paths

const lines = Haus.encodeJsonLines(Event)(events)            // Stream<string>, one JSON text per line
const decoded = Haus.decodeJsonLines(Event)(response.body!)  // Stream<Event, HausError | HausSourceError>, as lines arrive
```

| Effect schema | JSON |
|---|---|
| `String`, `Haus.Date` & co. | a string, std/time as written |
| `Number`, `Haus.Float32` | a number in the one float spelling (spec §15); `"NaN"`, `"Infinity"`, `"-Infinity"` |
| integers of schema files (`Int8` … `UInt32`) | a number |
| `BigInt` (`Int`, `Int64`, `UInt64`) | a string, `"-12"`: many JSON parsers round integers beyond 2⁵³ |
| `Haus.Decimal`, `BigDecimal` | a string, `"19.90"` |
| `Boolean` | `true` / `false` |
| `Uint8Array` | a string, base64 with padding |
| `Option(X)` | `null` / the value; `{"_tag": "None"}` / `{"_tag": "Some", "value": …}` when X's JSON can be `null` |
| `optionalKey(X)` | a missing member (never `null`) |
| `Literals(["Debug", "Info"])` | a string, `"Debug"` |
| tagged structs | `{"_tag": "Circle", "r": 1.5}`; `{"_tag": "Wrap", "value": 3}` and `{"_tag": "Point", "values": [1, 2]}` for positional ones |
| an unknown tag in `Haus.OpenUnion` | `{"_tag": "Hexagon", "_args": […]}`, the arguments self-describing; read back from that form, or from a newer writer's `{"_tag": "Hexagon", "sides": 6}` as `Hexagon { sides: 6 }` |
| `Haus.Any` | the self-describing form without the envelope: `{"_num": "19.90"}`, `{"_rec": {…}}`, `{"_tag": "None"}`, … |
| `Redacted(X)` | as X; errors inside never show the value |

Numbers keep their exact text: the reader never rounds them through a float,
and rejects text that isn't I-JSON (duplicate members, unpaired surrogates).
A schema with no schema-based form (`Schema.Unknown`, a union that isn't
tagged, a tagged struct with a field `_args`) is a `HausSchemaError` naming
it. `Haus.toJsonValue` and `Haus.fromJsonValue` work on parsed JSON
(`JsonNumber`s for numbers).

Without a schema, on haus `Value`s: `Haus.toHausJson` / `Haus.fromHausJson`
write and read self-describing JSON (spec §16.2), every haus value exactly in
an envelope, `{"_haus":1,"_value":…}`, and `Haus.importJson` reads any JSON as
a haus `Value` (spec §16.1). The caller says which form it reads: only
`Haus.fromHausJson` looks for the envelope. `Haus.toHausJson` never fails: a
`Value` was checked against every limit when it was built or read.

## Limits

Decoders take limits (spec §7) with their input, encoders with their value.
They are the core's: `maxDepth` (256 by default), `maxNumberLength`,
`maxExponent`, and `maxTextLength`, the characters of a text, of one value of a
stream, and of an encoded value written out (16 Mi by default: `text-too-long`
beyond it).

```ts
const order = yield* Haus.decode(Order)(text, { maxDepth: 64 })
const events = Haus.decodeStream(Event)(response.body!, { maxDepth: 64 })
const back = yield* Haus.fromJson(Order)(json, { maxDepth: 64 })    // JSON may nest jsonDepth(64) levels
const text = yield* Haus.encode(Order)(order, { style: "compact", limits: { maxDepth: 64 } })
```

Encoders hold the value to `maxDepth` and `maxTextLength` too, so what they
write reads again with the same limits. `maxDepth` is at most `Haus.MAX_SUPPORTED_DEPTH`, 512:
the parser, the converters and Effect's own schema decoder recurse, and 512
levels fit Node's default stack with room to spare (Effect's decoder, the
shallowest path, overflows near 800). A larger `maxDepth` fails with a
`HausLimitsError` naming the maximum, in the error channel.

Effect's encoder runs before haus sees the value, and has no budget of its
own: it visits an object each time it is reached, so a value built in code
that shares objects (30 levels of `{ a: x, b: x }`) would cost it 2^30
visits, and a cycle or a very deep value overflows its stack. So the
encoders (and `Haus.convert`) first walk the value along the schema, as
Effect's encoder will, visiting each object once, and fail with a
`HausSchemaError` before Effect's encoder starts:

- `text-too-long`: more values than the text limit has characters, counting a
  shared object each time it is reached, as Effect's encoder would;
- `cyclic-value`: an object that contains itself along the schema;
- `nesting-too-deep`: more than 2 × `maxDepth` + 16 levels of objects (room
  for objects around values, like a `Redacted`); the encoded value is then
  held to `maxDepth` itself.

The walk follows struct fields and record entries, tuple and array elements,
union members by their tag, recursion, and the contents of classes,
`Option`s, `Redacted`s, `Map`s, `Set`s, `Chunk`s, `HashMap`s and `HashSet`s.
Properties outside the schema aren't walked, so an entity's back-reference to
its `parent`, or a cache, is no error. Where the schema doesn't say what
Effect reads, the walk goes through everything reachable (own enumerable
properties, `Map` and `Set` entries, a `Redacted`'s value, a haus value's
parts): below `Schema.Unknown`, `Schema.Any` (and `Haus.Any`) and
`Schema.ObjectKeyword`, which haus then converts just as fully, and in declarations
it doesn't know (`Exit`, `Cause`, your own `Schema.declare`). What a
transformation returns is made by its code while Effect encodes, so it is
checked only afterwards, by haus's own limits on the encoded value. Errors
inside a `Redacted` name the secret's place, never a path into it.

## Errors

The error channel holds `HausParseError` (text that isn't haus or JSON, with
`line` and `column`; invalid UTF-8 in a byte stream is `invalid-utf8`, without
them), `HausSchemaError` (a value that doesn't fit the schema,
or can't be encoded; with the `line` and `column` of the value from
`Haus.decode` and `Haus.fromJson`, which have the text) and `HausLimitsError`; reading and compiling a schema
fail with `HausCompileError` (with `line` and `column` for a schema file's
error) and, for a mistake in the program's configuration, `HausConfigError`
(without a code). A mistake with codecs, such as two for one type, throws a
`HausConfigError` when the decoder is built, before any data is read. Each but the last has a `code` (spec §17), the
same in every haus binding, a `hint` and a `docs` link
(`https://haus-fmt.org/docs/errors#<code>`). `Haus.errorJson(e)` (or
`JSON.stringify(e)`) is the core's JSON form, for tools and agents:

```ts
const Cart = Schema.Struct({ items: Schema.Array(Schema.Struct({ qty: Schema.BigInt })) })
const error = yield* Effect.flip(Haus.decode(Cart)(`{ items: [{ qty: 1.5 }] }`))
Haus.errorJson(error)
// { code: "not-an-integer", message: "expected a whole number, got the number 1.5",
//   line: 1, column: 18, path: "$.items[0].qty", hint: "Write the integer without a fraction or exponent.",
//   docs: "https://haus-fmt.org/docs/errors#not-an-integer" }
```

A `HausSchemaError` has the code the core gives the same value. For the issues
of Effect's own decoder, also in schemas you write by hand:

| | code |
|---|---|
| a value of another kind (`"2"` for a number, a record for a struct, a tag for a string) | `type-mismatch` |
| `Boolean`, `Option`, literals and tagged structs: a tag none of them takes / a known tag with another payload (`True(1)`, `Some`, `Point(1)`, `Circle(1.5)` for a record case), at the variant, with a hint that says what the tag takes | `unknown-tag` / `wrong-payload` |
| a number with a fraction or exponent for `BigInt` or an integer check (`Schema.Int`) | `not-an-integer` |
| a number outside a range check (`isBetween`, `isGreaterThan`, …), the ranges of `Int8` … `UInt64`, a float too large | `out-of-range` |
| a missing key / an unknown field of a closed record | `missing-field` / `unknown-field` |
| std/time text that the profile rejects (`Date("2026-02-30")`) | `invalid-time` |
| anything inside a `Schema.Redacted` (a `Secret`): the error names its type, never the value | `invalid-secret` |
| a rule rejecting a value its type's shape accepts (`Money(1, Eur)`): a `HausRuleRejected` with `type` | `rule-rejected` |
| a codec rejecting a value its type's schema and rule accept (`DateTime` for a zone `Intl` doesn't know): a `HausCodecRejected` with `type` and your error as `cause` | `codec-rejected` |
| any other check or transformation that fails | `type-mismatch` |
| encoding a value the schema can't write | `cannot-encode` |
| encoding a field that a closed record of a schema file doesn't list (a property that is `undefined` counts as missing; an open record leaves it out) | `unknown-field` |
| more than one value where one is expected | `not-one-value` |

`path` is where the error is in the decoded value (`["items", 0, "qty"]`, as
in Effect's messages); `place` is where it is in the haus value, as the core
writes it (`$.items[0].qty`; a variant's argument as `[i]`, the text of
`Date("…")` as `$.on[0]`), and the JSON form's `path`. A `HausLimitsError` is
`unsupported-depth`. Stream errors keep their `index`, and their `place`
starts with it (`$[3].price`); they have no `line` and `column`, since a
stream's text is not kept.

Encoding, `path` is where the error is in the value you gave the encoder,
wherever it is found (by Effect's encoder, by the conversion to haus after it,
or by a type's rule on the value written), and the message ends with it as a
place:

```ts
const Order = Schema.Struct({ items: Schema.Array(Schema.Struct({ price: Schema.Finite })), note: Schema.Option(Schema.Struct({ weight: Haus.Float32 })) })
const error = yield* Effect.flip(Haus.encode(Order)({ items: [{ price: 1 }, { price: "2" as never }], note: Option.none() }))
error.message   // 'Expected number\n  at $.items[1].price'
const big = yield* Effect.flip(Haus.encode(Order)({ items: [], note: Option.some({ weight: 1e39 }) }))
big.message     // '1e+39 is too large for Float32\n  at $.note.value.weight'
big.path        // ["note", "value", "weight"]
big.place       // "$.note[0].weight", the JSON form's path
```

An `Option`'s content is `value`, a payload's arguments `values[i]` (`{ _tag:
"Point", values: [1, 2] }`), a positional argument (`Haus.Positional`) its
field, as Effect names them; a stream item's place starts with `$[i]`. `place`
is the place in the haus value written, as every haus binding reports it
(spec §17): the same, but where the value you gave has a level haus doesn't
(`$.note[0].weight`, `$.point[1]`). Inside a codec's value, both are in the
form the codec writes. Encoding reports the first error it finds.

## Schema files, packages and rules

Read a schema with its imports, compile it, and decode with its Effect
schemas. Reading is the only step that touches files: an Effect that needs
Effect's own `FileSystem` (`effect/FileSystem`), which `NodeFileSystem.layer`
of `@effect/platform-node` (or Bun's) provides. The read is `@haus-fmt/haus`'s,
with the file rules of spec §13.3 and the checks of a real file system (no link
followed, regular files only, the file opened the one `lstat` saw). Compiling
reads nothing and needs no service.

```ts
import * as Haus from "@haus-fmt/effect"
import { NodeFileSystem } from "@effect/platform-node"
import { Effect } from "effect"

const program = Effect.gen(function* () {
  const sources = yield* Haus.readSources("order.schema.haus", { packages: ["vendor/acme"] })   // HausCompileError
  const { schemas } = yield* Haus.compile(sources)                                              // HausCompileError
  return yield* Haus.decode(schemas.Order!)(data)
}).pipe(Effect.provide(NodeFileSystem.layer))
```

`Haus.Sources.make(entry, { "order.schema.haus": text, … })` makes the same
sources from texts you have from anywhere, and `@haus-fmt/haus`'s
`Sources.read(path, files)` reads them through any `Files` (`Files.fromMap`,
one over `fetch`) for `Haus.compile`. `Haus.fromSchema` gives the Effect
schemas of a schema `@haus-fmt/haus` compiled. `schemas` has the types the
entry file defines, not those it imports.

**Packages.** The standard modules (`std/time`, `std/uuid`) and the official
packages (`@haus-fmt/money`, `@haus-fmt/geo`, `@haus-fmt/net`) are built in. Nothing is looked
for: any other package is given, as a directory (`Haus.readSources`'
`packages` and `folders`, `Haus.readPackage`) or as a value
(`Haus.Package.make({ manifest, schema })`, a library's bundle), with
`Haus.Sources.withPackage`.

**Rules, always checked.** Rules are written beside their types in the rule
language (spec/rules.md), in any schema file: yours, a package's
`schema.haus`, a standard module's. Every rule is checked, before any codec
and whatever the codecs: `Money(1, Eur)` fails with `rule-rejected` (a
`HausRuleRejected`, the type's id its `type`) at the currency. Every decoder
checks them, and so does `Haus.convert`, which gives a value decoded without
codecs (a typed import) its codecs: it fails on such a value as
`Haus.decode` would on its text. The checks run in the haus decoders, not in
the Effect schemas themselves: Effect's own `Schema.decodeUnknown` on a
compiled schema checks the shape only. A rule runs on the value as
`@haus-fmt/haus` decodes its type without codecs, on the haus value before
Effect decodes it: a codec for the type or a type inside it never changes
what the rule sees. A std/time string its type's rule rejects is a
`HausSchemaError` `invalid-time` instead (the types are built in).

```ts
const acme = yield* Haus.readPackage("vendor/acme")                   // its rules are in its schema.haus
const sources = Haus.Sources.withPackage(yield* Haus.readSources("order.schema.haus"), acme)
const { schemas } = yield* Haus.compile(sources)
```

Compile errors are `HausCompileError`s, with a `code`, and a `line` and
`column` for a schema file's: a rule that doesn't load (`rule-invalid`), a
package whose manifest still has the field `rules` of packages draft 0.2
(`package-manifest`, at the import that reaches it), an import of the former
package `@haus-fmt/uuid` (`import-not-found`, saying to import `std/uuid`).

`Int` → `bigint`, `Decimal` → a branded `string` (the exact text), `Maybe` → `Option`,
std/time types and `Uuid` → branded `string`s (the text as written), `Any` → `Haus.Value`,
`Secret a` → `Redacted<A>`. A variant case whose record payload has a field
named `_tag` (`< Odd { _tag: Int32 } >`) can't put its fields beside the tag:
it decodes nested, `{ _tag: "Odd", value: { _tag: 1 } }`, and has no plain
JSON form (spec §16.3). For `BigDecimal` and `DateTime`, pass the codecs
above. Attributes
don't change decoding; `schemaDeclarations` marks `@deprecated` types, fields
and tags with JSDoc `@deprecated`. With [`@haus-fmt/import`](../import) (target `"effect"`), you can
import schema files directly: `import { Order } from "./order.schema.haus"`.

## Codecs

A codec is your choice of type for a named haus type, an ordinary Effect
Schema transformation applied after the schema's own checks, its rules
included; it carries no rules of its own:

```ts
const cents = Haus.codec(schemas.Money!, (base) => base.pipe(Schema.decodeTo(Cents, toCents)))
const order = yield* Haus.decode(schemas.Order!, cents)(text)   // order.total: Cents
```

A value the schema accepts and the codec rejects is a `HausCodecRejected`
(`codec-rejected`) at the codec's type's place, with its `type` and, as
`cause`, Effect's issue. Written as a typed pair, the codec's error is your
own, typed in the error channel:

```ts
class UnsupportedCurrency extends Data.TaggedError("UnsupportedCurrency")<{ readonly currency: string }> {}
const shopCurrency = Haus.codec(schemas.Currency!, {
  decode: (c) => (SHOP.has(c) ? Result.succeed(c as "EUR" | "USD") : Result.fail(new UnsupportedCurrency({ currency: c }))),
  encode: Result.succeed,
})
Haus.decode(schemas.Order!, shopCurrency)(text)
// Effect<Order, HausParseError | HausSchemaError | HausLimitsError | HausRuleRejected | HausCodecRejected<UnsupportedCurrency>>
//   Effect.catchTags({ HausRuleRejected: (e) => … e.type …, HausCodecRejected: (e) => … e.cause.currency … })
```

A rule's rejection is a `HausRuleRejected`, never a codec's.
Inside a `Secret` either is a `HausSchemaError` `invalid-secret`; a failing
`encode` is `cannot-encode`. The JSON form (`Haus.errorJson`) has `type`,
never the cause.

See the [order example](../../examples/order) for complete ones, with
`@haus-fmt/haus`.

The rules of the official packages are checked without
codecs. Their modules export codecs that choose host types and carry no
rules, as groups (a schema that lacks some of their types takes them too),
and the packages' values:

```ts
import { currencyAsString, money } from "@haus-fmt/effect/money"   // a Currency as its tag, a string
import { geo, geoTypes } from "@haus-fmt/effect/geo"               // LatLng and BBox typed as such
import { netAsStrings } from "@haus-fmt/effect/net"               // Url, Email, Ipv4, Ipv6, Ip as their texts

const order = yield* Haus.decode(Order, currencyAsString, geoTypes, netAsStrings)(text)
```

They keep the value: a `Money` is still `{ _tag: "Money", values: ["19.90", "EUR"] }`,
its currency typed `string` (a tag, never a `Haus.Unknown`), and a `LatLng` its
two floats, `-0` included. std/uuid's `Uuid` needs none: it is a branded
`string` (`Haus.Uuid`), and `uuidAsString` is deprecated.

## Secrets

`Secret a` decodes to a `Redacted`: it shows `<redacted>`, and errors inside
never show the value. Encoding refuses one, a `HausSchemaError`
`cannot-encode` at the secret's place, unless the program says otherwise:

```ts
yield* Haus.encode(Config)(config)                           // fails: cannot-encode at $.key
yield* Haus.encode(Config)(config, { revealSecrets: true })  // writes the key in full
yield* Haus.toJson(Config)(config, { revealSecrets: true })
```

`Schema.RedactedFromValue(A)` in a schema of your own is not a haus `Secret`:
its encoded side is a plain value. Errors of decoding don't show it either, but
encoding writes it, without `revealSecrets`. For a secret, use `Schema.Redacted(A)`.

## More details

- **Temporal (lossless).** `Haus.DateAsPlainDate` / `Haus.dateAsPlainDate` map `std/time#Date` to `Temporal.PlainDate`, and `Haus.YearMonthAsPlainYearMonth` / `Haus.yearMonthAsPlainYearMonth` map `std/time#YearMonth` to `Temporal.PlainYearMonth` without losing anything.
- **Lossy types, by choice.** `Haus.DecimalAsBigDecimal` gives a `BigDecimal`, `Haus.InstantAsDateTime` a `DateTime.Utc`, and `Haus.ZonedDateTimeAsDateTime` a `DateTime.Zoned` (with schema-file codecs `Haus.decimalAsBigDecimal`, `Haus.instantAsDateTime` and `Haus.zonedDateTimeAsDateTime`). Encoding them back can write another value with another hash, so they are opt-in.

The read is `@haus-fmt/haus`'s, with every rule of spec §13.3 (the build's root, exact spelling, packages' files, sizes), and with the checks a real file system needs, made on `FileSystem`: no link followed at the last name, regular files only, the file opened the one `lstat` saw. A `FileSystem` that can't open without following a link reads nothing (on Windows, where Node can't refuse a link at open, the `lstat` check stands in). `FileSystem.open` has no non-blocking open, so a FIFO swapped in between the check and the open can still hang that read; `@haus-fmt/haus`'s own reader opens non-blocking. Nor does a `FileSystem` file give its descriptor, so the file opened isn't checked against the path the read checked (`@haus-fmt/haus`'s reader does, on Linux, through `/proc/self/fd`): a directory on the path swapped for a link in the moment between the read's last check of it and the open can still be followed, on every system. `Haus.Sources.make(entry, { "order.schema.haus": text, … })` makes sources from texts you have from anywhere; for files from memory or over `fetch`, read with `@haus-fmt/haus`'s `Sources.read(path, files)` and a `Files` ([TypeScript](https://haus-fmt.org/docs/languages/typescript#with-a-schema)), then `Haus.compile` the result. `schemas` has the types the entry file defines, not those it imports. Compile errors are a `HausCompileError`, at their line and column in a schema file.

A codec takes the type's schema by name (`schemas.Currency`, a type of your own files), never its id: `Haus.idOf(schemas.Currency!)` gives the id if you need it (`./order#Currency`, `./` and the file's path from the build's root without `.schema.haus`).
