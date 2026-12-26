# haus for the JVM

**A data format for humans: friendly to write, pleasant to read, and at home in your code.**

> **Highly experimental.** The parser, the formatter, the stream reader, the canonical form and hashing, the three JSON forms, schemas (with the standard modules, schema packages and the rule language), and typed codecs for records, sealed interfaces and Kotlin data classes, with a benchmark against Jackson.

Two modules, for the JVM and Android:

| Module | | Depends on |
|---|---|---|
| `haus` | the Java library, package `org.hausfmt`; codecs for the official packages' types in `org.hausfmt.ext.money` and `org.hausfmt.ext.geo`, and for std/uuid's in `org.hausfmt.ext.uuid` | nothing |
| `haus-kotlin` | Kotlin extensions over it, package `org.hausfmt.kotlin` | `haus`, `kotlin-stdlib` |

They follow the [specification](../spec): exact numbers, limits enforced while parsing, error positions in code points, and an error code from the catalogue on every error. The code is Java 17 (bytecode and APIs), built and tested with JDK 17 and 25; the Kotlin wrapper targets JVM 17 and calls the Java code, so it is as fast.

## Java

```java
import org.hausfmt.FormatOptions;
import org.hausfmt.Haus;
import org.hausfmt.Value;

Value order = Haus.parse("{ id: 7, total: Money(44.40, EUR), status: Shipped { tracking: \"DE-4711\" } }");
Value.Record r = (Value.Record) order;
if (r.get("status") instanceof Value.Variant status && status.tag().equals("Shipped")) {
    System.out.println("shipped: " + status.payload().get("tracking"));   // shipped: "DE-4711"
}

Value.Number total = (Value.Number) ((Value.Variant) r.get("total")).get(0);
total.literal();        // "44.40": exact, never a float
total.toBigDecimal();   // 44.40

List<Value> values = Haus.parseAll("Log { a: 1 },\nHeartbeat,\n");   // a stream: every top-level value
String text = Haus.write(order, FormatOptions.COMPACT);               // one line, with a line break
```

Values are `Value.Number`, `Value.Text`, `Value.Bytes`, `Value.Array`, `Value.Record` and `Value.Variant`, the six kinds of spec §1, behind the sealed interface `Value`; `kind()` gives the kind for a `switch`. Values are immutable. A `Number` keeps its normalized literal (`0xFF` is `255`, `1E+05` is `1e5`, `19.90` stays `19.90`); `toBigInteger()` and `toBigDecimal()` convert it, and converting to a float is up to you. A `Record` keeps its fields in source order, with `get` (null for a missing key), `size`, `keys`, `fields` and `toMap`. `equals` is equality as in spec §2: field order doesn't matter, `1.0` and `1` differ, and `Tag { … }` equals `Tag({ … })`. `toString()` is the value in the compact layout.

Build values with `Value.number(…)`, `Value.string(…)`, `Value.bytes(…)`, `Value.array(…)`, `Value.record(Value.field(k, v), …)` and `Value.variant(tag, args…)`. A repeated key is `duplicate-key`, a tag that isn't `[A-Z][A-Za-z0-9_]*` is `invalid-tag`, and `Value.number("01")` is `invalid-number`. The constructors apply the default limits (see [Limits](#limits)): `Value.number` normalizes its literal as the parser does and measures that, and refuses an integer far over the limit before it converts it.

## Kotlin

```kotlin
import org.hausfmt.Value
import org.hausfmt.kotlin.*

val order = """{ id: 7, total: Money(44.40, EUR), status: Shipped { tracking: "DE-4711" } }""".parseHaus()
val (tag, args) = order["total"] as Value.Variant     // "Money", [44.40, EUR]
println(order["id"]?.bigInteger)                       // 7

when (val status = order["status"]) {                  // exhaustive over the sealed Value
    is Value.Variant -> println(status.tag())
    else -> println("not a variant")
}

val built = hausRecord("id" to 7.haus, "tags" to hausArray("a".haus, "b".haus), "paid" to true.haus)
println(built.toHaus())                                // { id: 7, tags: ["a", "b"], paid: True }

File("events.haus").inputStream().use { input ->
    input.hausValues(strict = true).forEach { println(it) }   // a Sequence, one value at a time
}
```

Typed codecs take data classes and sealed interfaces (`data object` for a tag without payload), with `schema.codec<Order>("Order")`; the Kotlin compiler must keep parameter names (`kotlin { compilerOptions { javaParameters.set(true) } }`), which the codec maps data classes by. `"…".decodeHaus(type)` decodes text with a schema type.

`parseHaus`, `parseHausAll`, `formatHaus`, `toHaus`, `hashAll`, `toHausJson`, `fromHausJson` and `importJson` are extensions over strings, byte arrays and values (a value's canonical form and hash are its members, `value.canonical()` and `value.hash()`); `value["key"]` and `value[0]` look into records, arrays and payloads (null where there is nothing), and variants and fields destructure.

## Schemas

```java
Schema schema = Schema.compile(Sources.read("order.schema.haus")
        .withPackage(acme))                     // packages go with the sources
    .withCodec(instantAsJavaTime);              // codecs on the compiled schema
SchemaType root = schema.type("Root");
Decoded order = root.decode(Haus.parse(text)); // what an encoder writes back, its secrets hidden
Value checked = root.encode(builtInCode);      // checks a value built in code, the same way
String h = order.value().hash();
```

Reading is apart from compiling (spec/packages.md §2). `Sources.read(path)` reads a schema file (spec §14) and the files its relative imports reach (`import ./common (Address)`), under every file rule of §13.3; `Sources.of(text)` takes schema text alone, and `Sources.of(entry, files)` schema files of plain data by their paths. `Schema.compile(sources)` reads nothing: it resolves the imports, checks every rule of §13.3 and §14, so the schema's types decode in time linear in the input, and checks and compiles the rules of every file it loads; an error in an imported file is reported at the import, with its place in that file. `Schema.load(path)` and `Schema.parse(text)` are the two in one call.

A compile has the packages it is given and looks for none, on the classpath or anywhere else (packages.md §2). The official packages, `@haus-fmt/money`, `@haus-fmt/geo` and `@haus-fmt/net`, are built into the library, their rules in their schemas: every schema can import them, and one given with an official package's name must be byte for byte the built-in one (`duplicate-package`). Other packages are values, `HausPackage`, given with `sources.withPackage(…)`: `HausPackage.of(manifest, schema)` from plain data (a library's bundle, with `withDependencies` for the packages its schema imports), `HausPackage.read(dir)` for a package's directory, `readFolder(dir)` for a folder of them (a subdirectory that isn't a package is in the list, `skipped()`, and named when an import isn't found) and `readResources(classLoader, "schemas/orders")` for a package published as classpath resources (its `package.haus` and `schema.haus` in a jar, under that prefix). A package given by its directory is used instead of one with its name found in a folder.

A package's rules are written in its `schema.haus`, in the rule language, like any file's (packages.md §6), and checked always: nothing turns them off or replaces them, and codecs carry none. A manifest that still has the field `rules` of packages.md 0.2 is `package-manifest` where a compile reaches the package. The standard modules are built in too, from the files of `spec/std/`: `std/time`, whose types stay built in (`invalid-time` at the string, §15), and `std/uuid` (`Uuid`, ids `std/uuid#Uuid`). An import of the former package `@haus-fmt/uuid` is `import-not-found`, whose message says to import `std/uuid`.

The rule language ([`spec/rules.md`](../spec/rules.md), a draft) is read in every schema file: `chars`, `pattern` and `fn` definitions, and a rule after a type (`by "…"`, `where` clauses, `ok` and `bad` examples). A compile checks the rules of every file it loads as §8 says, in its order (`schema-syntax`, `rule-invalid`, `rule-too-large`), and compiles them; the decoder checks each type's rule on every value of the type, on every path (haus text, values, streams, schema-based JSON and JSON Lines), after the value's shape and parts and before codecs: `rule-rejected` at the value's place with the type's id as `type()` and the failure's message as `reason()`, `cannot-encode` when encoding, `invalid-secret` inside a `Secret`. Patterns run on position automata checked unambiguous when loading (the masked pair search of §9.6; a use costs `N + P × (P + R)`, and the uses of every file a schema loads, std/time's and the packages' included, cost at most 2^24 together, §7.8), integers are 64-bit and proven at load not to overflow, and the reader and the checks before the size limits use stacks of their own, so text of any depth loads on a small stack. The examples are checked against the type's shape, not run. Its batch runner (Appendix A) is `jvm/scripts/rule-runner.sh DIR N`, after `./gradlew :haus:testClasses`; the tests run the rules suite in process (`RulesSuiteTest`), and `RuleSpeed` (in the test classes: `RuleSpeed [SECONDS [TYPE,…]]`) measures the engine on std/time's rules, valid and invalid strings. Every rule, std/time's and std/uuid's included, goes through the engine; there is no code of its own for particular types (§9.6).

Relative imports stay inside the build's root (§13.3): by default the directory of the schema file's real path, or `Sources.read(file, root)`, a directory that contains it (such as a repository's schema directory whose folders share files; a relative one is from the schema file's directory). The schema file and the root are resolved to real paths once, and may be reached through links; a relative import follows none (reading stops at 256 files, before one more is opened, and lists each directory once): a symbolic link anywhere on its path is `import-not-found`, and the message doesn't say where it points. An import whose `..` goes above the root is `import-outside-root`, and nothing outside is looked at. A path in an import is `./` or `../…` followed by names that start with a letter, digit, `_` or `-` (no `.` or empty names, no `..` after a name, no `/` at the end). Every file read is a regular file opened without following a link at its last name, and the names the build looks up (`package.haus`, `schema.haus`, `package.json`, each name of a relative import) must be spelled as their directory lists them, also on file systems that ignore case. Java can't open a file without blocking or ask an open channel for its type, so the type is checked just before the open: a file swapped for a FIFO in between can still block the load, which only someone who may write to the schema's directories can do. Messages show paths relative to the root (`../vendor/orders` for a package outside it), never absolute ones; a package's errors when it is given (`HausPackage.read`, `readFolder`) show its directory relative to the working directory. A file's id is `./` and its path from the build's root without `.schema.haus` (`./billing/common#Address`; an entry file not named `*.schema.haus` keeps its whole name, `./app.haus#Root`), the same in every binding, and `Sources.of(text)` gives `./schema#Name`. The names from the root to the entry file (its directories and its own name) must be names an import can spell (`[A-Za-z0-9_-][A-Za-z0-9_.-]*`): `My Schema.schema.haus` is `import-not-found`, naming it, before it is read. A package's `schema.haus` read as the entry file is that package: its manifest is checked, its types have the package's ids, it imports no files (`package-path`), it is among `packages()`, and a package given with its name and other files is `duplicate-package`. So a file's id never has the form of a package's (`@org/name@N`), a standard module's or the prelude's: `std/uuid.schema.haus` imported as `./std/uuid` defines `./std/uuid#Uuid`, and a codec for the standard `Uuid` never runs on it. Where the platform gives a `SecureDirectoryStream` (Linux, macOS), a relative import is walked on handles (§13.3, packages.files.walk-by-handle): each directory opened in the one before it without following a link and listed through its handle, the file opened in the last one; on Windows each name is checked by its path and `fileKey()` is null, so a directory swapped for a junction between the check and the open could still be followed. `schema.warnings()` lists unknown attributes, uses of deprecated types and record cases without a schema-based JSON form; `definitions()`, `imported()` and `packages()` describe the schema.

`SchemaType.decode` follows §15: integers in decimal (`-0` is `0`), floats rounded from the exact decimal and written in their one spelling, the fields an open record doesn't list left out, the tags an open variant doesn't list kept as they are. Errors are `HausException`s with the code (spec §17) and the path of the failing value, `$.items[2].price`; an error inside a `Secret` is at the secret and never shows the value, and where a value may be a secret (a string for a `Maybe (Secret String)`), an error names only its kind. A secret is no haus value, so `decode` gives a `Decoded`: `toString` shows each secret as `<redacted>`, `secrets()` lists their places, `value()` gives the value when it holds none, and `reveal()` gives it in full. `SchemaType.encode`, `toJson`, `toJsonLines` and a `HausCodec` refuse a secret (`cannot-encode`, at the secret, spec §15) unless their options say `DecodeOptions.DEFAULT.withRevealSecrets(true)`, when they write it in full: `root.encode(decoded.reveal(), options)`. The typed `Secret<T>` hides its value from `toString`, and its `hashCode` is the same for every secret; a JSON library that serializes fields by reflection (Gson) would write it. A value its schema accepts and the host type can't hold (a `Secret<Integer>` for a larger `Int`) is `invalid-secret` at the secret too. `decodeAll` and `decodeStream` read files and streams of a `Stream` definition, with the item's index in the path (`$[3].total`). std/time's types are checked by their rule in `spec/std/time.schema.haus`, through the rule engine, also on their own: `StdTime.check("Date", "2026-02-30")` throws `invalid-time`, `"2026-02-30" is not a Date: the month has no such day`.

Codecs (§13.4) choose host types for named types, selected by the type's id: `Codec.of("@haus-fmt/money@1#Money", Amount.class, decode, encode)`, set on the compiled schema with `schema.withCodec(…)`, which returns a new schema whose types, typed codecs and decodes use them. A codec runs after the schema and the type's rule, gets the value the schema decoded (free of codecs: an outer codec never sees what an inner one made of a part), and may reject more values: `codec-rejected`, with the codec's type id as `type()` and the exception as `getCause()`, never `rule-rejected`; its error when encoding is `cannot-encode`. Any named type without parameters can have one: of your files (take its id from the schema by name, `Codec.of(schema.type("Order").id(), Order.class, …)`, rather than writing `./order#Order`), of a package, of a standard module (`std/time#Instant`, `std/uuid#Uuid`) or of the prelude (`prelude#Decimal`, which then applies to every `Decimal`). Two codecs for one id, or one for a generic type or a `Stream` definition (`Log is a Stream: set the codec for Entry`), are an `IllegalArgumentException`; a codec whose id no type has (a typo, or `@haus-fmt/money@2#Money` with a schema importing major 1) never runs, and `schema.warnings()` lists an `unused-codec` for it. The library ships codecs for the official packages' types, `MoneyCodecs.MONEY` and `CURRENCY`, `GeoCodecs.LATLNG` and `BBOX`, and for std/uuid's, `UuidCodecs.TEXT` (a `String`) and `UUID` (a `java.util.UUID`, which keeps the value: the rule allows one spelling, the one `toString()` writes).


Schema-based JSON (§16.3): `root.toJson(value)` and `root.fromJson(json)`, and JSON Lines with `toJsonLines`, `fromJsonLines` and `jsonLinesReader`.

## Typed codecs

A `HausCodec<T>` decodes and encodes a schema type as the application's own types, checked against each other once, when the codec is built:

```java
record Line(String sku, BigDecimal price, int qty) {}
record Order(long id, List<Line> lines, Optional<String> note, Status status) {}
sealed interface Status permits Pending, Shipped {}
record Pending() implements Status {}
record Shipped(String tracking) implements Status {}

HausCodec<Order> orders = schema.codec("Order", Order.class);
Order o = orders.decode(text);                          // parse, check with the schema, build the records
String back = orders.encode(o, FormatOptions.COMPACT);  // build the value, check it, write it
String json = orders.toJson(o);                         // schema-based JSON
```

A record is a Java record (or a Kotlin data class) whose components are its fields, by name (`@HausName("pt-BR")` where the key isn't a Java name). A variant is a sealed interface with a record per tag, named like the tag, or an enum for a closed variant of tags without payload; in an open variant, a record with one `Value.Variant` component keeps the tags the schema doesn't list. `Maybe a` is `Optional<A>`, or `A` with null for `None` where a null fits (not in a `Secret` or another `Optional`, nor as a primitive: `Secret (Maybe String)` is a `Secret<Optional<String>>`); an optional field (`note?: String`) is null when it is missing. Integers are `long`, `int`, `short`, `byte` or `BigInteger` (a value the host type can't hold is `out-of-range`), floats `double` or `float`, `Decimal` a `Decimal` record or `Value.Number` (exact literal; `BigDecimal` opt-in, lossy), `Secret a` a `Secret<A>`, `Any` a `Value`, `std/uuid#Uuid` a `java.util.UUID` (lossless; `UuidCodecs.TEXT` for `String`). For `std/time`, `Date` and `YearMonth` default to lossless `java.time.LocalDate` and `java.time.YearMonth`, while the other six default to lossless validating records (`StdTime.Instant`, `StdTime.Time`, …); opt-in lossy codecs (`StdTime.LOCAL_TIME`, `JAVA_INSTANT`, `OFFSET_DATE_TIME`, `JAVA_ZONED_DATE_TIME`, `JAVA_DURATION`, `ZONE_ID`) map to `java.time.*`, and a value they can't hold (`ZoneId` of a zone name the JDK doesn't know) is `codec-rejected`. Generic types take a parameterized `Type` (`HausCodec.of(type, Envelope<Event>'s Type, options)`), recursive types work, and a component of a codec's host type uses the codec.

The codec is built by reflection, once; decoding runs the schema's decoder and then builds the objects, so every rule, error code and path is the decoder's. No annotation processor or generated code is needed: a record is all a codec needs.

## Errors

Every error is a `HausException` (unchecked) with a `code()` (spec §17), a `reason()`, and for an error in text a 1-based `line()` and `column()`, counted in code points:

```java
try {
    Haus.parse("{ ok: true }");
} catch (HausException e) {
    e.code();        // BOOLEAN_LITERAL, whose code() is "boolean-literal"
    e.getMessage();  // 1:7: true is not a value: booleans are the tags True and False [boolean-literal]
    e.toJson();      // the JSON form of spec §17, with the hint and the docs URL
}
```

`ErrorCode` is generated from the catalogue, [`spec/errors.haus`](../spec/errors.haus), by `node spec/scripts/errors.ts`; `hint()` is the usual fix and `docs()` its documentation.

## Limits

`Haus.parse(text, Limits.DEFAULT.withMaxDepth(64))` sets limits (spec §7): depth 256, 1000 characters per number literal (and so 829 hex digits), exponents up to ±6144, and one limit for every length, `maxTextLength`, 16 Mi characters (`text-too-long`): of a text given whole, of each value of a stream and each line of JSON Lines, of a value built in code as it is written out, and of formatted text. So a long file of many values is read with a `StreamReader`. Values built in code are checked when they are built (spec §7, §11): `Value.number`, `string`, `bytes`, `array`, `record` and `variant` apply the default limits (`number-too-long` and `exponent-too-large` on the normalized literal, `nesting-too-deep` past 256 levels, a record payload counting one, and `text-too-long` for the length of the canonical form and two characters more, each part counted at every place it stands). `new ValueBuilder(limits)` has the same methods with other limits. A parsed value is within the limits it was read with. Values are immutable (final classes over arrays no one else holds, unmodifiable lists), so none changes after it is built, and writing a value, its canonical form, its hash, `equals` and `compare` never fail; only the pretty layout, whose indentation can make a text many times longer, has the text limit of its `FormatOptions`. A reader with the default limits reads back every value the constructors built. `Haus.check(value, limits)` checks a value against other limits. `maxDepth` can be at most `Limits.MAX_SUPPORTED_DEPTH`, 256 (the default, as in Rust): the parser, the writers, the checks and the schema codecs recurse once per level, and 256 levels fit in a thread with a 512 KiB stack, which the tests check, also interpreted (`-Xint`, `smallStackTest`). A larger or a negative limit is rejected with the code `unsupported-depth`. The JSON readers keep their nesting on the heap (self-describing JSON nests up to 4·256+2 levels). `hashCode` is computed once per container and kept, without recursion. Duplicate keys are found in linear time also for keys made to collide: large records use a table with a hash seeded at random per process.

## Streams

`StreamReader` reads the values of an `InputStream` one at a time (spec §6), holding at most one value's text in memory:

```java
try (StreamReader reader = new StreamReader(in, StreamOptions.DEFAULT.withStrict(true))) {
    for (Value v; (v = reader.read()) != null; ) {
        handle(v);   // stream-truncated if the last value has no comma after it
    }
}
```

It is also an `Iterator<Value>`, and `stream()` gives a `java.util.stream.Stream`. Errors have the same codes and positions as when the whole input is parsed at once, except that the reader returns the values before an error first, invalid UTF-8 included, which it finds as it reads each chunk. A value is returned as soon as its comma is read.

## Formatting

`Haus.format(text, FormatOptions.PRETTY)` rewrites text in one of the three layouts of spec §11: `PRETTY` keeps comments and blank lines, `COMPACT` writes one item per line, and `MINIMISED` drops the whitespace between tokens. Numbers, byte strings and `"…"` strings keep their spelling. Indent (default 2, at most 16) and width (default 80) are the options of the pretty layout: `FormatOptions.PRETTY.withIndent(4)`. `Haus.format`, `write`, `writeAll`, `canonical` and the JSON writers also take an `Appendable` (a `Writer`, for an `OutputStream` an `OutputStreamWriter` in UTF-8) and write to it in pieces, without holding the text. `withStream(true)` (default false) says the file is a stream, in every layout: a single item gets a comma after it too, so a log with one entry so far keeps the comma the next one is appended after; a file of several items, or of none, is written the same either way. `Haus.hasComments` tells a tool that rewrites files in place whether compact or minimised would drop comments.

`Haus.write(value, options)` and `Haus.writeAll(values, options)` write values built in code: numbers normalized, byte strings in lowercase hex, strings with the fewest escapes. `writeAll` writes a file: one value alone, more as a stream with a comma after every value, and with `withStream(true)` a comma after a single value too (`write` writes one value and ignores the option; in Kotlin, `values.toHaus(stream = true)` and `text.formatHaus(stream = true)`).

## Canonical form and hashing

```java
Value v = Haus.parse("Order { total: 19.90, id: 0xFF, \"x-y\": 1e+5 }");
Haus.canonical(v);   // Order{id:255,total:19.90,"x-y":1e5}
Haus.hash(v);        // SHA-256 of the canonical form (java.security.MessageDigest), 64 hex digits
```

`Haus.hashAll(values)` hashes a whole file; `Haus.compare` orders values by their canonical forms. They are total (spec §12): no limit applies, and no value that exists fails; `value.canonical()` and `value.hash()` are the same as members. The hash is unkeyed: don't publish the hash of a document with private content (spec §9).

## Threads

Values, `Limits`, the options, `Sources`, `HausPackage`, `Schema`, `SchemaType` and `HausCodec` are immutable and safe for concurrent use, and parsing, writing, formatting, the canonical form, hashing and JSON keep their state in the call. A `StreamReader` or `JsonLinesReader` belongs to one stream. The Kotlin functions hold no state.

## JSON

```java
Value v = HausJson.importJson("{\"price\": 19.90, \"tags\": [\"a\"], \"note\": null}");   // { price: 19.90, tags: ["a"], note: None }
String json = HausJson.toHausJson(v);   // {"_haus":1,"_value":{"_rec":{"price":{"_num":"19.90"},…}}}
Value back = HausJson.fromHausJson(json);   // equal to v
```

The JSON import (§16.1) reads any JSON; self-describing JSON (§16.2) writes every haus value exactly and reads it back. Numbers keep their exact text, readers refuse duplicate member names and unpaired surrogates, and the text limit is that of the JSON text. JSON Lines: `toHausJsonLines`, `fromHausJsonLines`, `importJsonLines`, and `hausJsonLinesReader(in, limits)`, which holds one line at a time. Schema-based JSON (§16.3) is on `SchemaType` (see [Schemas](#schemas)).

## Examples

[`examples`](examples) has the `quickstart` and `order` examples of the other bindings, in Java and Kotlin, on the shared files in [`../examples`](../examples): `./gradlew :examples:quickstart`, `:examples:order`, `:examples:quickstartKotlin`, `:examples:orderKotlin`. They check the files with their schemas, decode them into records and data classes, with codecs for `Money` and `LatLng` on top of the packages' rules, and their output is compared with Go's line for line in `ExamplesTest`.

## Speed

Measured against Jackson's `JsonNode` tree in [`bench/speed/jvm`](../bench/speed/jvm) (JMH; see [`bench/README.md`](../bench/README.md#jvm)): on the seven corpora, parsing takes 0.8–1.6× Jackson's time and writing 0.6–1.5×; decoding with a schema 1.4–2.4× Jackson's untyped parse. The writers quote and check a string in one pass, the parser checks UTF-8 only in strings and comments (the whole text again only after an error, so the error is the same), and large records find repeated keys with `String.hashCode` until crafted keys collide, then with a hash seeded per process; `LinearTest` checks that parsing, writing, the canonical form and decoding stay linear in the input, also for keys made to collide.

## Building

```sh
./gradlew build   # compile, the conformance suite, the linearity tests, the Kotlin tests and the examples
```

The tests run the shared conformance suite in [`../test-suite`](../test-suite): the valid and invalid files, the format suite, the stream suite, the JSON suite (all three forms), the schema suite (each schema with and without its attributes), the invalid schemas and the package suite (its `core` cases, each also with its packages given as classpath resources where it gives no folders; the `npm` cases are for implementations of the npm ecosystem), byte for byte, and the rules suite (`test-suite/rules`), in process and through `scripts/rule-runner.sh`. The differential fuzzers run the JVM binding through [`../fuzz/jvm`](../fuzz/jvm) (`jvm-runner`), built by `fuzz/build.sh`: the parser, formatters, std/time, the rules, schema decoding, schema files and all JSON modes, against the Lean reference.
