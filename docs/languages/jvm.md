---
title: Java and Kotlin
description: Read haus into your records, sealed interfaces and Kotlin data classes, checked with a schema.
---

Read haus into Java records, sealed interfaces and enums, or Kotlin data classes. No generated code and no annotation processor. Java 17 or later, and Android.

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

## Read a file with a schema

Save this as `order.schema.haus`:

```haus-schema title="order.schema.haus"
type Order = { id: Int, lines: Array Line, status: Status }
type Line = { sku: String, qty: UInt16 }
type Status = < Pending | Shipped { tracking: String } >

type Root = Order
```

```java
record Line(String sku, int qty) {}
sealed interface Status permits Pending, Shipped {}
record Pending() implements Status {}
record Shipped(String tracking) implements Status {}
record Order(long id, List<Line> lines, Status status) {}

Schema schema = Schema.compile(Sources.read("order.schema.haus"));
HausCodec<Order> orders = schema.codec("Order", Order.class);

Order order = orders.decode(text);
```

In Kotlin:

```kotlin
data class Line(val sku: String, val qty: Int)
sealed interface Status
data object Pending : Status
data class Shipped(val tracking: String) : Status
data class Order(val id: Long, val lines: List<Line>, val status: Status)

val orders = schema.codec<Order>("Order")   // needs javaParameters.set(true) in the Kotlin compiler options
```

If the data doesn't fit, you get a `HausException` with a code and the place:

```java
try {
    orders.decode("{ id: 7, lines: [{ sku: \"TEA-01\", qty: \"lots\" }], status: Pending }");
} catch (HausException e) {
    e.code();         // TYPE_MISMATCH, "type-mismatch"
    e.getMessage();   // names the place, $.lines[0].qty
}
```

## Read without a schema

```java
Value order = Haus.parse("{ id: 7, total: 44.40, status: Shipped { tracking: \"DE-4711\" } }");
Value.Record r = (Value.Record) order;
if (r.get("status") instanceof Value.Variant status && status.tag().equals("Shipped")) {
    System.out.println(status.payload().get("tracking"));   // "DE-4711"
}
((Value.Number) r.get("total")).toBigDecimal();             // 44.40
```

```kotlin
import org.hausfmt.kotlin.*

val order = """{ id: 7, total: 44.40, status: Shipped { tracking: "DE-4711" } }""".parseHaus()
println(order["id"]?.bigInteger)   // 7
```

## What you get

| haus | Java and Kotlin |
|---|---|
| a record | your record or data class |
| a variant | a sealed interface with a record per tag, or an enum |
| `Maybe a`, an optional field | `Optional`, or a nullable |
| `Date`, `YearMonth` | `java.time.LocalDate`, `YearMonth` |
| `Instant` and the other time types, `Decimal` | types of their own with the exact text |
| `Uuid` | `java.util.UUID` |

All types: [Host types](/docs/languages/host-types).

## Write haus

```java
orders.encode(order, FormatOptions.COMPACT);   // haus text
orders.toJson(order);                          // JSON for others
```

## Use your own types

A codec turns a haus type into yours. Some are ready to use, such as `StdTime.JAVA_INSTANT` and those of the official packages:

```java
Schema withMoney = schema.withCodec(MoneyCodecs.MONEY);   // org.hausfmt.ext.money
```

For your own: `Codec.of(schema.type("Sku").id(), Sku.class, Sku::of, Sku::toValue)`.

## Also useful

- **Streams:** `new StreamReader(in, StreamOptions.DEFAULT.withStrict(true))` reads one entry at a time; in Kotlin, `input.hausValues()`. [Logs and streams](/docs/tours/streams)
- **Secrets:** a `Secret<A>` prints as `<redacted>`; `reveal()` gives you the value. Don't hand one to a JSON library that reads fields by reflection. [Config and secrets](/docs/tours/secrets)
- **JSON:** `HausJson.importJson` reads any JSON as haus.
- **Packages:** `@haus-fmt/money`, `geo` and `net` are built in. Add others with `sources.withPackage(HausPackage.read(dir))`.
- **Limits:** `Haus.parse(text, Limits.DEFAULT.withMaxDepth(64))`.
- **Threads** can share schemas, codecs and values.

## More

- [README of the JVM modules](https://github.com/betalyra/haus-fmt/tree/main/jvm): the whole API.
- [Examples](https://github.com/betalyra/haus-fmt/tree/main/jvm/examples), in Java and Kotlin
