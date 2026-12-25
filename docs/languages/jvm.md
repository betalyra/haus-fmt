---
title: Java and Kotlin
description: Parse haus on the JVM and Android, and decode it with a schema into records, sealed interfaces and Kotlin data classes.
---

Parse haus into `Value`s, or decode it with a schema straight into your Java records, sealed interfaces and enums, or Kotlin data classes. No annotation processor and no generated code. Java 17 or later, Android too; the Java library has no dependencies.

## Install

| Module | Package | For |
|---|---|---|
| `haus` | `org.hausfmt` | Java, and every JVM language |
| `haus-kotlin` | `org.hausfmt.kotlin` | Kotlin extensions over it |

Both are on Maven Central:

```kotlin
// build.gradle.kts
dependencies {
    implementation("org.haus-fmt:haus:0.1.0")
    implementation("org.haus-fmt:haus-kotlin:0.1.0")   // for Kotlin
}
```

```xml
<!-- pom.xml -->
<dependency>
  <groupId>org.haus-fmt</groupId>
  <artifactId>haus</artifactId>
  <version>0.1.0</version>
</dependency>
```

## Read and write

```java
import org.hausfmt.FormatOptions;
import org.hausfmt.Haus;
import org.hausfmt.Value;

Value order = Haus.parse("{ id: 7, total: 44.40, status: Shipped { tracking: \"DE-4711\" } }");
Value.Record r = (Value.Record) order;
if (r.get("status") instanceof Value.Variant status && status.tag().equals("Shipped")) {
    System.out.println(status.payload().get("tracking"));   // "DE-4711"
}
((Value.Number) r.get("total")).toBigDecimal();             // 44.40: exact, never a double
Haus.write(order, FormatOptions.COMPACT);                    // one line of haus
```

In Kotlin:

```kotlin
import org.hausfmt.kotlin.*

val order = """{ id: 7, total: 44.40, status: Shipped { tracking: "DE-4711" } }""".parseHaus()
println(order["id"]?.bigInteger)   // 7
println(order.toHaus())            // { id: 7, total: 44.40, status: Shipped { tracking: "DE-4711" } }
```

`Haus.parseAll` reads a file of several values (a stream).

## With a schema

A `HausCodec` maps a schema type onto your types, checked against each other once, when it is built:

```java
record Line(String sku, int qty) {}
sealed interface Status permits Pending, Shipped {}
record Pending() implements Status {}
record Shipped(String tracking) implements Status {}
record Order(long id, List<Line> lines, Status status) {}

Schema schema = Schema.compile(Sources.read("order.schema.haus"));   // reading is apart from compiling
HausCodec<Order> orders = schema.codec("Order", Order.class);

Order o = orders.decode(text);                          // parse, check with the schema, build the records
String back = orders.encode(o, FormatOptions.COMPACT);  // and back to haus
```

```kotlin
data class Line(val sku: String, val qty: Int)
sealed interface Status
data object Pending : Status
data class Shipped(val tracking: String) : Status
data class Order(val id: Long, val lines: List<Line>, val status: Status)

val orders = schema.codec<Order>("Order")   // needs javaParameters.set(true) in the Kotlin compiler options
```

A variant is a sealed interface with a record per tag, or an enum for tags without payload; `Maybe` is an `Optional` (or a nullable). A value that doesn't fit throws a `HausException` with its code and place:

```java
try {
    orders.decode("{ id: 7, lines: [{ sku: \"TEA-01\", qty: \"lots\" }], status: Pending }");
} catch (HausException e) {
    e.code();         // TYPE_MISMATCH, "type-mismatch"
    e.getMessage();   // names the place, $.lines[0].qty
}
```

All the mappings: [host types](/docs/types#host-types-in-each-language).

## What else you need to know

**Packages, rules and codecs.** A compile has the packages it is given and looks for none. The official packages (`@haus-fmt/money`, `geo`, `net`) and the standard modules (`std/time`, `std/uuid`) are built in. Others are values: `HausPackage.of(manifest, schema)` from plain data, or read with `HausPackage.read(dir)`, `readFolder(folder)` or `readResources(classLoader, prefix)` for a package in a jar. Packages go with the sources, codecs on the compiled schema:

```java
Schema plain = Schema.compile(Sources.read("order.schema.haus")
    .withPackage(HausPackage.read(Path.of("vendor/acme"))));
Schema schema = plain.withCodec(MoneyCodecs.MONEY)                // org.hausfmt.ext.money
    .withCodec(Codec.of(plain.type("Sku").id(), Sku.class, Sku::of, Sku::toValue));   // your own type, by name

schema.decode("Root", Haus.parse(text));   // Money(1, Eur): rule-rejected, with or without codecs
schema.warnings();                         // unused-codec for a codec whose id no type has
```

Rules are written in schema files, a package's `schema.haus` and the standard modules' too, in the rule language, and every one is checked on every value of its type, always, by the library's rule engine. A rule's rejection is `rule-rejected`, with the type's id in `e.type()` and the rule's message in `e.reason()`; std/time's types report `invalid-time` at the string instead. A manifest with the field `rules` of packages.md 0.2 is `package-manifest`, and `import @haus-fmt/uuid` says to import `std/uuid`. `Codec.of(id, Host.class, decode, encode)` chooses a host type; it runs after the rule and may reject more: `codec-rejected`, with the type id (`e.type()`) and your exception as `e.getCause()`. Your own files' types have ids that start with `./` and the file's path from the build's root, the same in every language (`./order#Order`, `./billing/order#Order`; `./schema#Order` for a schema from text), so a codec for a standard module's or a package's type never runs on one of yours; take such an id from the schema by name, `schema.type("Order").id()`, rather than writing it. Two codecs for one id, or one for a generic type or a `Stream`, throw `IllegalArgumentException`. [What haus checks](/docs/checks)

- **Values.** Values are checked when they are built: `Value.number`, `string`, `array`, `record` and `variant` apply the default limits (`number-too-long`, `nesting-too-deep` past 256 levels, `text-too-long`, …); `new ValueBuilder(limits)` applies others. They are immutable, so writing them, `value.canonical()`, `value.hash()`, `equals` and `Haus.compare` never fail.
- **Limits.** `Haus.parse(text, Limits.DEFAULT.withMaxDepth(64))`. One limit bounds every length, `maxTextLength` (16 Mi characters): of a text, of each value of a stream, of a value built in code as it is written out, and of formatted text.

- **Time.** `Date` and `YearMonth` bind to `java.time.LocalDate` and `YearMonth` by default (lossless, including year `0000`). The other six `std/time` types bind to validating records (`StdTime.Instant`, `StdTime.Time`, `StdTime.DateTime`, `StdTime.ZonedDateTime`, `StdTime.Duration`, `StdTime.TimeZone`) keeping the exact text; `java.time.Instant`, `OffsetDateTime`, `LocalTime`, `LocalDateTime`, `ZonedDateTime`, `Duration` and `ZoneId` work as opt-in lossy bindings or codecs (`StdTime.JAVA_INSTANT`, …).
- **Decimals.** `Decimal` binds to the validating `Decimal` record (or `Value.Number`) by default to keep exact spelling, `-0` and exponents; `BigDecimal` is available as an opt-in lossy binding or codec (`Decimal.BIG_DECIMAL`).
- **UUIDs.** `std/uuid#Uuid` binds to `java.util.UUID` by default (lossless); `UuidCodecs.TEXT` gives a `String`.
- **Streams.** `new StreamReader(in, StreamOptions.DEFAULT.withStrict(true))` reads one value at a time; it is an `Iterator<Value>` with `stream()`. In Kotlin, `input.hausValues()` is a `Sequence`. For a log that may hold one entry so far, `FormatOptions.withStream(true)` makes `Haus.format` and `Haus.writeAll` keep the comma after it (Kotlin: `stream = true`). [Logs and streams](/docs/tours/streams)
- **JSON.** `orders.toJson(o)` writes schema-based JSON; `HausJson.importJson` reads any JSON as haus. [Coming from JSON](/docs/from-json)
- **Secrets.** `Secret a` is a `Secret<A>` in a typed codec. A secret is no haus value, so `decode` gives a `Decoded`, which shows each one as `<redacted>`: `value()` gives the value when it holds none, and `reveal()` gives it in full. Encoding with the schema (`encode`, `toJson`, a typed codec) refuses a secret (`cannot-encode`, at the secret) unless the options have `DecodeOptions.DEFAULT.withRevealSecrets(true)`, when it is written in full, and errors inside never show the value. `Secret<A>` hides it from `toString` only: don't give it to a JSON library that reads fields by reflection. [Config and secrets](/docs/tours/secrets)
- **Threads.** Values, schemas and codecs are immutable and safe to share.
- **Errors.** `HausException` is unchecked, with `code()`, `hint()` and `toJson()` for tools. [Error codes](/docs/errors)

## More

- [README of the JVM modules](https://github.com/betalyra/haus-fmt/tree/main/jvm): schemas, limits, streams and JSON in full.
- [Examples](https://github.com/betalyra/haus-fmt/tree/main/jvm/examples), in Java and Kotlin: `./gradlew :examples:quickstart`, `:examples:order`, `:examples:quickstartKotlin`, `:examples:orderKotlin`.
- [A tour of haus](/docs/tour).
