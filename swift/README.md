# haus for Swift

**A data format for humans: friendly to write, pleasant to read, and at home in your code.**

> **Highly experimental.** This package has the parser, the formatter, the stream reader, the canonical form and hashing, the three JSON forms, schemas with their packages, and typed decoding into Swift types with Codable.

It follows the [specification](../spec/README.md): exact numbers, limits enforced while parsing, error positions in code points, and an error code from the catalogue on every error. It needs Swift 6.0 or later, runs on macOS 13, iOS 16 and Linux, and has no dependencies.

```swift
import Haus

let order = try parse(#"{ id: 7, total: Money(44.40, EUR), status: Shipped { tracking: "DE-4711" } }"#)
if case .variant("Shipped", _)? = order["status"], case .string(let tracking)? = order["status"]?["tracking"] {
    print("shipped:", tracking) // DE-4711
}

if case .number(let n) = try parse("19.90") {
    print(n) // 19.90: exact, never a float
}

let values = try parseAll("Log { a: 1 },\nHeartbeat,\n") // a stream: every top-level value
```

Values are a `HausValue`, an enum of the six kinds of spec §1: `.number(HausNumber)`, `.string(String)`, `.bytes([UInt8])`, `.array(HausArray)`, `.record(HausRecord)` and `.variant(HausTag, HausArguments)`. `HausArray` and `HausArguments` are collections of values, whose `elements` are a Swift array. A `HausNumber` keeps its normalized literal (`0xFF` is `255`, `1E+05` is `1e5`, `19.90` stays `19.90`); `integer(as:)` gives an integer that fits a Swift integer type, and converting to a float is up to you. A `HausRecord` keeps its fields in source order, and is a collection of `(key, value)` pairs with a `subscript(key:)`. `Tag { … }` is a variant whose one argument is a record, the same value as `Tag({ … })`; `value["key"]` reads a field of a record or of such a payload. String and integer literals are values; the containers are built with `try .record(["id": 7, "tags": .array(["a"]), "status": .tag("Shipped")])` (below).

Values are checked when they are built (spec §11), so every `HausValue` is a haus value: `try HausTag(name)` fails with `invalid-tag` unless `name` is `[A-Z][A-Za-z0-9_]*`, `try HausNumber("01")` with `invalid-number`, and `try HausRecord(fields)` with `duplicate-key`. A string literal is a tag too (`.tag("Shipped")`, `case .variant("Shipped", _)`), checked when it is made: a literal that isn't a tag stops the program, as a mistake in the code; use `HausTag(_:)` for tags from data.

Values built in code are within the default limits (below) too: a container more than 256 levels deep is `nesting-too-deep`, and one of more than 16 Mi characters written out `text-too-long`, where it is built. Swift's arrays share their storage, so `x = [x, x]` repeated is small in memory and doubles written out: a part counts as often as it is written. A number over its limits is refused as well (`HausNumber("1e99999")` is `exponent-too-large`). The constructors throw, and one `try` covers a whole expression:

```swift
let items = try HausValue.array(rows)                                               // rows: [HausValue]
let reply = try HausValue.record(["id": 7, "tags": .array(["a", "b"]), "data": data])  // or HausRecord(fields)
let point = try HausValue.tag("Point", 1, 2)                                        // or .variant("Point", args)
```

There are no array or dictionary literals of values: a literal can't throw, and `data` read from a request may be 256 levels deep already.

Two cases of the enum can't throw either: `.string(text)` and `.bytes(data)` make a value of a text of any length. One over the text limit is refused by the first container it is put in, by an encoder with a schema and by `checkValue`; `try .string(text, limits: Limits())` checks it where it is built. Every constructor takes `limits:`, for a program whose readers accept more than the defaults, or less; a part keeps the limits it was built with, and a container counts its length and depth.

## Equality: code points, not canonical equivalence

`HausValue` is `Equatable` and `Hashable` by haus equality (spec §2): field order doesn't matter, `1.0` and `1` differ, and strings and record keys compare by their **code points**. Swift's own `String ==` compares by canonical equivalence, so `"café"` written with a precomposed `é` (NFC) and with `e` and a combining accent (NFD) are equal Swift strings, but different haus values and different record keys, with different canonical forms and hashes (spec §4):

```swift
let nfc = "caf\u{E9}", nfd = "cafe\u{301}"
nfc == nfd                                   // true: Swift strings
HausValue.string(nfc) == .string(nfd)        // false: haus values
try parse(#"{ "\#(nfc)": 1, "\#(nfd)": 2 }"#) // two keys, not a duplicate
```

Compare the canonical forms of values by their bytes (`canonical(a).utf8.elementsEqual(canonical(b).utf8)`), or compare the values themselves.

## Errors

Every error is a `HausError` with a `code` (spec §17), a `message`, and for an error in text a `position`: a 1-based line and column, counted in code points. The functions throw it as a typed error:

```swift
do {
    _ = try parse("{ ok: true }")
} catch {
    print(error.code, error.position!) // booleanLiteral 1:7
}
```

`HausError.Code` is generated from the catalogue, [`spec/errors.haus`](../spec/errors.haus); its raw value is the code's name (`boolean-literal`), `hint` the usual fix and `error.docs` its documentation. `error.json` is the JSON form of spec §17:

```json
{"code":"payload-newline","message":"the payload of Heartbeat must start on its line: expected ',', found '{'",
 "line":2,"column":1,"expected":"','","found":"'{'",
 "hint":"Put the payload on the tag's line, or add a comma if they are two values.",
 "docs":"https://haus-fmt.org/docs/errors#payload-newline"}
```

## Limits

`parseAll(text, limits: Limits(maxDepth: 64))` sets limits (spec §7); the defaults are the spec's: depth 256, 1000 characters per number literal (and so 829 hex digits), exponents up to ±6144, and the text limit, `maxTextLength`, 16 Mi characters. That one limit bounds every length (`text-too-long`): of a text given whole, haus or JSON, of each value of a stream and each line of JSON Lines, of a value built in code as it is written out, and of formatted text. A string, key, tag or byte string has no limit of its own. A text is counted before it is parsed.

`maxDepth` can be at most `Limits.maxSupportedDepth`, 256, the spec's minimum and the default; a larger or a negative limit is rejected with the code `unsupported-depth`. The parser, the JSON reader, the one-line writers (compact, minimised, canonical form, self-describing JSON), the value checker and equality don't recurse. The pretty writer, decoding with a schema, the Codable coders and releasing a value recurse once per level, and each handles the deepest value within 512 KiB of stack, the size of the threads of Swift's concurrency pool, in a debug build too (self-describing JSON takes up to 4·d + 2 JSON levels for d levels, spec §16). A value built in code is no deeper than 256 levels either, so releasing one, which Swift does recursively, one call per level, fits any stack. `description` (and so `print` and interpolation), hashing and `==` don't recurse.

A value that exists is written, whatever limits it was built with (spec §11): `canonical`, `hash`, `hashAll`, `toHausJSON`, `toHausJSONLines` and the compact and minimised layouts have no errors, and `stringify` fails only in the pretty layout, when its indented text is over the text limit of the options. `checkValue(value, limits:)` says whether a reader with other limits reads the value back.

Duplicate keys are found in linear time whatever the keys: the keys of a small record are compared only when a cheap sketch of them (length, first and last byte) matches, those of a larger one are chained by a cheap hash of their length and first and last eight bytes, and a chain that grows long, as only keys made to collide do, switches the record to Swift's `Hasher`, which is seeded at random per process (unless `SWIFT_DETERMINISTIC_HASHING` is set).

## Streams

A `StreamReader` reads the values of a file or stream from chunks of UTF-8 (spec §6), holding one value at a time:

```swift
var reader = StreamReader(strict: true)
for try await chunk in socket {
    reader.push(chunk)
    while let value = try reader.next() { handle(value) }
}
reader.finish()
while let value = try reader.next() { handle(value) } // stream-truncated if the last value has no comma
```

`HausValues(chunks, strict: true)` is the same as an `AsyncSequence` over an `AsyncSequence` of byte chunks. Whatever the chunks, the reader gives the same values and the same first error, with positions in the whole input. A value is given as soon as the comma after it is read, and an error after the values before it, an error of the source of the chunks too. A line break in a `"…"` string, text after an opening `"""` and a bracket that doesn't match end a value where they are, without waiting for its comma. UTF-8 is checked as each chunk arrives, and `maxTextLength` bounds each value, so a reader called as above never holds more than the text of one value and one chunk. `push` after `finish` is a mistake in the program and stops it. `strict` requires a comma after the last value, so that a stream cut off after a complete-looking value is an error.

## Formatting

`format(text, FormatOptions(layout: .pretty))` rewrites text in one of the three layouts of spec §11: `.pretty` keeps comments and blank lines, `.compact` writes one item per line, and `.minimised` drops the whitespace between tokens. Numbers, byte strings and `"…"` strings keep their spelling. `indent` (default 2, at most 16) and `width` (default 80) are the options of the pretty layout. The result has the text limit of the options, with `stream` each item of it: a deeply nested text can be many times longer indented. `stream` (default `false`) says the file is a stream, in every layout: a single item gets a comma after it too, so a log with one entry so far keeps the comma the next one is appended after; a file of several items, or of none, is written the same either way. `hasComments(text)` tells a tool that rewrites files in place in the compact or minimised layout whether it would drop comments.

`stringify(value, options)` and `stringifyAll(values, options)` write values built in code: numbers normalized, byte strings in lowercase hex, strings with the fewest escapes. `stringifyAll` writes a file: one value alone, more as a stream with a comma after every value, and with `FormatOptions(stream: true)` a comma after a single value too (`stringify` writes one value and ignores the option). A value's `description` is its compact layout.

Every writer has a form that writes in pieces of UTF-8, without holding the whole text: `format`, `stringify`, `stringifyAll`, `canonical`, `toHausJSON`, `toHausJSONLines` and `SchemaType.toJSON` with `to:`, a closure that takes `[UInt8]`:

```swift
try stringifyAll(values, FormatOptions(layout: .compact)) { try file.write(contentsOf: $0) }  // file: a FileHandle
```

## JSON

The three JSON forms of spec §16, with numbers kept exact:

```swift
let v = try importJSON(#"{"total": 19.90, "paid": true}"#)  // { total: 19.90, paid: True }: any JSON (§16.1)
let text = toHausJSON(v)                                     // {"_haus":1,"_value":{"_rec":{…}}}: every haus value (§16.2)
let back = try fromHausJSON(text)                            // the same value
```

Readers take I-JSON: duplicate member names are `duplicate-key`, unpaired surrogates `unpaired-surrogate`, and errors in the text have their position, errors in the form their place (`$._value._rec.price._num`). `toHausJSONLines`, `fromHausJSONLines` and `importJSONLines` do JSON Lines, and a `JSONLinesReader(.selfDescribing)` reads it from chunks, one line at a time. Schema-based JSON, the JSON a JSON consumer expects, goes with a type: `type.toJSON(value)` and `type.fromJSON(text)` (below).

## Schemas

Reading files and compiling are two steps (spec/packages.md §2). `HausSources.read(path, root:)` reads a schema file (spec §14) and the files its relative imports reach; `HausSchema.compile(sources)` resolves its imports, the standard modules `std/time` and `std/uuid`, those files and schema packages (§13.3), and reads no file. Every rule of §13.3 and §14 is checked when it compiles, so a type decodes in time linear in the input, whatever the schema (spec §15, "The cost of decoding"). `HausSchema(parsing:)` compiles a schema given as text.

Loading is bounded too (spec §14, "The compiled schema and its cost"): each type is made once, and what a schema costs to load is counted before the work is done. Past 2²⁴ for all its files it is `schema-too-large`, and a rule that takes too much for one value, or for one character, is `rule-too-large`. `HausSchema.compileReport(sources)` gives the costs, a line each, for comparing implementations. `schema.warnings` are those of the entry file, at most 200 for all files together (`warningsLeftOut` counts the others); `schema.files` has every file the schema is made of, imported ones too, with its own warnings.

Packages are values (`HausPackage`), given with the sources: `sources.with(package:)`. The official packages, `@haus-fmt/money`, `@haus-fmt/geo` and `@haus-fmt/net`, are built in (`HausPackage.money`, `.geo`, `.net`), their rules in their schemas, and part of every compile; a package given with an official name must be byte for byte the built-in one (`duplicate-package`). Others come from wherever the program has them: `HausPackage.read(dir)` reads a package's directory, `HausPackage.read(folder:)` a folder of packages (a subdirectory whose manifest can't be read is skipped, and named when an import isn't found), `read(_:in:)` and `read(folder:in:)` a read-only file tree, such as a SwiftPM resource bundle (`Bundle.module`, so a Swift package can publish schema packages as resources), and `HausPackage(manifest:schema:)` takes the two texts from anywhere. A tree follows no links. A package given by its directory is used instead of one with its name found in a folder; any other two packages with one name and other texts are `duplicate-package`. `with(dependencies:)` makes a bundle: a package with the packages its schema imports. Nothing is ever searched for: not where a package manager installs, not in a global place, not the network.

Relative imports stay inside the build's root (`import-outside-root`): by default the directory of the schema file, or the `root` given to `HausSources.read`, a directory that contains it, such as a repository's schema folder (a relative one is from the schema file's directory). The schema file and the root are resolved to real paths once, and may be reached through links; a relative import follows none: each name on its path is listed by its directory with that spelling, also on file systems that ignore case, and a link anywhere on it is `import-not-found`. The walk is made on handles (spec §13.3, packages.files.walk-by-handle): each directory is opened in the one before it with `O_DIRECTORY | O_NOFOLLOW` and listed through its handle, and the file is opened in the last one (`openat`), so a directory swapped for a link after it was looked at is never followed. A file outside packages has the id `./` and its path from the root file's directory (`./billing/common#Address`), so never a package's, a standard module's or the prelude's: `std/uuid.schema.haus` imported as `./std/uuid` defines `./std/uuid#Uuid`, and a codec for the standard `Uuid` never runs on it. Every file read is a regular file, opened without following a link at its last name and without blocking, and checked on the opened file. Reading stops at the limits of spec §13.3 (`SchemaFileLimits`), `too-many-files`: 256 schema files, 16 MiB of all files together, 4096 entries in a folder of packages, and 1,048,576 in the other directories it lists. Messages show paths relative to the root.

```swift
let acme = try HausPackage.read("schemas/acme", in: Bundle.module)
let schema = try HausSchema.compile(HausSources.read("order.schema.haus", root: ".").with(package: acme))
let order = try schema.type("Order")
let decoded = try order.decode(parse(text))  // a DecodedValue: what an encoder writes back (§15), secrets hidden
let value = decoded.value                    // its HausValue, if it holds no secret
let json = try order.toJSON(decoded)         // schema-based JSON (§16.3)
```

### Rules

Types have rules, written in the rule language beside them in their schema files (spec/rules.md): an application's own files, a package's `schema.haus`, the official packages and the standard modules. One engine checks them all, always: on every value of the type that is decoded, checked (`SchemaType.check`) or encoded, in schema-based JSON too, on the value the schema decoded, before any codec, so no codec makes a value pass a rule or fail one. `Money(19.90, Bitcoin)` is `rule-rejected` at `$[1]`, with the error's `type` `@haus-fmt/money@1#Currency` and the rule's message, and a `BBox` whose `LatLng`s a codec reshapes is still checked on the decoded `LatLng`s. Encoding a value a rule rejects is `cannot-encode`; inside a `Secret` either is `invalid-secret`. A program can't turn a rule off or replace it: for another definition, write a type of your own with its own rule. A package whose manifest still has the `rules` field of draft 0.2 is `package-manifest` where an import reaches it.

std/time's types are built in (spec §15): their strings are checked with the rules of `spec/std/time.schema.haus`, and one a rule rejects is `invalid-time` at the string (`$.on[0]`), not `rule-rejected`. `std/uuid` (`import std/uuid (Uuid)`) is a standard module like any schema: lowercase RFC 9562 text, `rule-rejected` with the type `std/uuid#Uuid`. The former package `@haus-fmt/uuid` is gone; importing it, with no package of that name given, is `import-not-found` with a message that says to import `std/uuid`.

Errors have a code and the place of the failing value, `$.items[2].price`. A message cuts a key longer than 40 characters; `error.path` has it whole. `checkTime("Date", "2026-02-30")` checks a std/time text by its rule.

### Secrets

A `Secret` is no haus value (spec §15), so what a schema decodes is a `DecodedValue`: it prints each secret as `<redacted>`, gives its `HausValue` only when it holds none (`value`) or when you ask for it with the secrets (`reveal()`), and names their places (`secretPaths`). `decoded["key"]` and `decoded[0]` are its parts, hidden the same way. In Swift types, `Secret<T>` holds a value that is never printed.

`SchemaType.encode`, `toJSON`, `toJSONLines` and `stringify` refuse a secret (`cannot-encode`, at the secret) unless you pass `revealSecrets: true`, when they write it in full. Foundation's `JSONEncoder` fails on one. An error inside a `Secret` is `invalid-secret`, at the secret, and shows nothing of it; where a type that holds a secret is expected, the message for another value names only its kind, as the value may be the secret without its wrapper.

### Swift types

Types that are `Codable` decode with a schema type and encode back; the schema checks the value first, so its errors keep their codes and places:

```swift
struct UserId: Codable { let id: String }                  // UserId("usr_ada"): one argument, one field
enum Status: Codable { case pending, shipped(tracking: String), cancelled }
struct Order: Codable { let id: Int; let customer: UserId; let status: Status }

let order = try schema.decode(Order.self, from: text)     // the type named like the Swift type
let value = try schema.type("Order").encode(order)       // a HausValue the type accepts
```

Records are structs (or `[String: V]` for a `Map`), variants enums whose cases are the tags with a lowercase first letter (`Shipped` is `shipped`, `HTTPError` `httpError`), with the fields of a record case as labelled values and positional arguments as `_0`, `_1`. A payload-less closed variant can also be a `String` raw-value enum. `Maybe` is an `Optional`, integers any fixed-width integer (range checked, `out-of-range`), `Float64` a `Double`, `Decimal` a `HausNumber` (exact; alias `HausDecimal`), `Bytes` `[UInt8]`, `std/uuid#Uuid` a Foundation `UUID` (lossless, written lowercase), `std/time` values their distinct `RawRepresentable` structs (`HausDate`, `HausTime`, `HausDateTime`, `HausInstant`, `HausZonedDateTime`, `HausDuration`, `HausYearMonth`, `HausTimeZone`), `Any` a `HausValue`. A `DecodedValue` takes any type as it is, secrets hidden; a `HausValue` takes only one without a secret. An enum with a case `unknown(HausValue)` keeps the tags an open variant doesn't list; without it, they are `unknown-tag`.

**Codecs** (§13.4, spec/packages.md §7) choose another Swift type for a named type, by its id, and are set on the compiled schema, which returns a new one. The library ships opt-in, documented-lossy codecs for Foundation's `Decimal` (`DecimalAsDecimal`) and `Date` (`InstantAsDate`):

```swift
let schema = try HausSchema.compile(HausSources.read("log.schema.haus"))
    .with(codec: InstantAsDate())        // lossy: UTC only, Double precision
    .with(codec: DecimalAsDecimal())     // lossy: drops scale, -0, notation
let entry = try schema.decode(Entry.self, from: text)    // Entry's `at: Date` field goes through the codec
```

A codec for one of your own types takes its id from the schema, by name, rather than writing it: `try schema.type("Order").id` (`SchemaType.id`; `schema.definitions` and `schema.imported` list every definition with its `id`, generic ones too). Ids are the same in every binding (spec §13.3): `@haus-fmt/money@1#Money` in a package; for your files `./` and the file's path from the build's root without `.schema.haus` (`./order#Order`, `./billing/order#Order`; an entry file not named `*.schema.haus` keeps its whole name, `./app.haus#Root`); `./schema#Order` for a schema from text (`HausSchema(parsing:)`).

```swift
struct OrderAsCents: SchemaCodec {
    let typeID: String                                     // the id, given when it is made
    func decode(_ value: HausValue) throws -> Cents { … }
    func encode(_ cents: Cents) throws -> HausValue { … }
}
let plain = try HausSchema.compile(HausSources.read("order.schema.haus"))
let schema = try plain.with(codec: OrderAsCents(typeID: plain.type("Order").id))   // ./order#Order
```

The names from the build's root to the entry file (its directories and its own name) must be names an import can spell (`[A-Za-z0-9_-][A-Za-z0-9_.-]*`): `My Schema.schema.haus` is `import-not-found`, naming it, before it is read. A package's `schema.haus` read as the entry file is that package: its manifest is checked, its types have the package's ids, it imports no files (`package-path`), it is among `schema.packages`, and a package given with its name and other files is `duplicate-package`.

A codec runs where a `Codable` type has a field of its `Host` type at a value of its type (or of a type defined as it, `type At = Instant`). It is handed the value the schema decoded, after the type's rule; a codec of a type inside it doesn't change it. A codec chooses a host type and carries no rules. Its error is `codec-rejected` at the value's place, with the id as `type` and the error as `underlyingError` (`HausError`'s equality and hash leave that out); when encoding, `cannot-encode`. A `Host` the coders read themselves (`String`, `Int`, `Double`, `Bool`) isn't routed through a codec. Two codecs for one id, or one for a generic type or a `Stream` definition (`Log is a Stream: set the codec for Entry`), throw a `HausConfigurationError`; one for an id no type has adds the warning `unused-codec` to `schema.warnings`. A Swift type can also be its own codec, whatever the schema: a `HausCodec` converts itself from a `HausBase`, the type's value as another `Codable` type.

[`Examples/quickstart`](Examples/quickstart/main.swift) and [`Examples/order`](Examples/order/main.swift) do the same as the other bindings' examples, on the same files: `swift run quickstart`, `swift run order`.

## Canonical form and hashing

```swift
let v = try parse(#"Order { total: 19.90, id: 0xFF, "x-y": 1e+5 }"#)
let text = canonical(v) // Order{id:255,total:19.90,"x-y":1e5}
let digest = hash(v)    // SHA-256 of the canonical form, 64 hex digits
```

`hashAll(values)` hashes a whole file; the items of a stream are hashed one by one with `hash`. The hash is unkeyed: don't publish the hash of a document with private content (spec §9). Every value has a canonical form, however long: the three never fail.

`hash` and `hashAll` use CryptoKit, so they exist where CryptoKit does (Apple platforms). On Linux, `canonical` gives the bytes to hash with a SHA-256 of your choice.

## Concurrency

The package builds in the Swift 6 language mode, and the types you share are `Sendable`: values, decoded ones too, `Limits`, `FormatOptions`, `HausError`, `HausSchema` and `SchemaType`. A schema doesn't change once built, so tasks can share one; a `StreamReader` is a value, one per stream.

## Development

```sh
swift test                                                   # the conformance suite (../test-suite) and the package's tests
HAUS_WRITE_ERROR_CODES=1 swift test --filter ErrorCodeTests  # Sources/Haus/ErrorCodes.swift from spec/errors.haus
swift build -c release && (cd .. && node test-suite/rules/check.ts -- swift/.build/release/haus-rule-runner)  # the rules suite
swift format -i --configuration .swift-format -r Sources Tests ../fuzz/swift-runner
```

The rules suite (`../test-suite/rules`) runs the batch runner of the rule language, `haus-rule-runner` (test-suite/rules/formats.md, Appendix A), on every rule file and case. The differential fuzzers (`../fuzz`) run the Swift parser, stream reader, canonical form and formatters against the other bindings and the Lean reference parser, through [`../fuzz/swift-runner`](../fuzz/swift-runner).

Byte scanning lives in [`Sources/Haus/Scan.swift`](Sources/Haus/Scan.swift), shared by the parser and the writers: the classes of bytes, the characters a string can't hold raw (named code-point ranges and the UTF-8 lead bytes they start with), plain ASCII skipped eight bytes at a time, and the sketch, cheap hash and comparison of record keys. The writers of one-line text (compact, minimised, canonical form, self-describing JSON) share one walk without recursion, [`Sources/Haus/Walk.swift`](Sources/Haus/Walk.swift), each with its own spelling, and every writer puts its text into an `Output` ([`Sources/Haus/Output.swift`](Sources/Haus/Output.swift)), in memory or in pieces into a sink, which counts the text limit.
