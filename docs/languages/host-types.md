---
title: Host types
description: What each haus type becomes in your language, and which other types you can choose.
---

Find your language in the first column. By default nothing is lost: writing back what you read gives an equal value. A type marked *lossy* keeps less, and you only get it if you choose it.

## The prelude

| | `Int` | `Int8` … `UInt64` | `Decimal` | `Bytes` | `Maybe a` |
|---|---|---|---|---|---|
| TypeScript | `bigint` | `number`; `bigint` for `Int64`, `UInt64` | `Decimal` (branded string, exact literal) | `Uint8Array` | `Maybe<A>`: `{ _tag: "None" }` or `{ _tag: "Some", value }` |
| Effect | `bigint` | `number`; `bigint` for `Int64`, `UInt64` | `Decimal` (branded string, exact literal); `BigDecimal` with `Haus.DecimalAsBigDecimal` (lossy) | `Uint8Array` | `Option<A>` |
| Rust | `haus::Int` | `i8` … `u64` | `haus::Decimal`, the exact literal | `haus::Bytes` | `Option<A>` |
| Python | `int` | `int` | `Decimal` (`NewType` over `str`, exact literal); `decimal.Decimal` with `decimal_as_decimal` (lossy) | `bytes` | `Some(x)`, `Nothing()` |
| Go | `haus.Number`, the literal (`BigInt()` for a `*big.Int`) | `haus.Number` | `haus.Number` / `schema.Decimal` struct, exact literal | `haus.Bytes` | the `haus.Variant` |
| Swift | `HausNumber`, or a fixed-width integer | `Int8` … `UInt64`, or any fixed-width integer | `HausNumber` (`HausDecimal`), exact literal; `Foundation.Decimal` with `DecimalAsDecimal` (lossy) | `[UInt8]` | `Optional` |
| JVM | `BigInteger`, `long`, `int`, … | `long`, `int`, `short`, `byte`, `BigInteger` | `Decimal` record or `Value.Number`, exact literal; `BigDecimal` opt-in (lossy) | `byte[]` | `Optional<A>`, or `null` |
| Roc | `Int`, the exact digits | `I8` … `U64` | `Decimal` (opaque over `Str`, exact literal) | `List(U8)` | `[None, Some(a)]` |
| Zig | `Decoded` | `Decoded` | `Decoded` / `haus.Decimal` struct | `Decoded` | `Decoded` |
| Blood | `Decoded.Int(str)` | `Decoded.Int(str)` | `Decoded.Dec(str)`, exact literal | `Decoded.Byt(Vec<u8>)` | `Decoded.Case` (`None` / `Some`) |

Go decodes to checked `haus.Value`s (`schema.DecodeAs` gives a codec's host type), and Zig to its own `Decoded`, which keeps every value. In Swift and on the JVM, you choose among the listed types when you write your `Codable` types or records; a value that doesn't fit is `out-of-range`.

## std/time and the official packages

| | std/time | std/time, other host types | `@haus-fmt/money`, `@haus-fmt/geo`, `@haus-fmt/net` |
|---|---|---|---|
| TypeScript | branded string per type (`Date`, `Instant`, …) | `dateAsPlainDate`, `yearMonthAsPlainYearMonth` (Temporal, lossless); or `Codec.make(StdTime.Instant, …)` to `Date` (lossy) | built in, rules always checked: the same values, checked |
| Effect | branded string per type (`Date`, `Instant`, …) | `dateAsPlainDate`, `yearMonthAsPlainYearMonth` (Temporal, lossless); `Haus.InstantAsDateTime`, `Haus.ZonedDateTimeAsDateTime` (lossy) | built in, rules always checked; `currencyAsString` (`@haus-fmt/effect/money`) → `string`, `geoTypes` (`@haus-fmt/effect/geo`) → `LatLng`, `BBox`, `netAsStrings` (`@haus-fmt/effect/net`) → `string` |
| Rust | `haus::time::Date`, …: checked text (no text `Ord`) | a codec of your own (to `jiff`, say) | `MoneyCodec` → `MoneyValue`, `CurrencyCodec` → `CurrencyCode`, `LatLngCodec` → `Point`, `BBoxCodec` → `Bounds`; `haus_net::Url`, …: checked text |
| Python | `Date`, `Instant`, … (`NewType` over `str`, checked text) | `schema.date_as_date` → `datetime.date`, `schema.instant_as_datetime` → `datetime.datetime` (lossy) | built into `haus`, rules always checked: the same values, checked |
| Go | `schema.Date`, `schema.Instant`, … structs (or checked `haus.Value`) | `schema.InstantTime` → `time.Time` (lossy) | `money.MoneyCodec` → `money.Money`, `money.CurrencyCodec` → `money.Currency`, `geo.LatLngCodec` → `geo.LatLng`, `geo.BBoxCodec` → `geo.BBox`; net's, the checked `haus.Value` |
| Swift | `HausDate`, `HausInstant`, … (`RawRepresentable` structs) | `InstantAsDate` → `Foundation.Date` (lossy), or a `SchemaCodec` of your own | built in, rules always checked: the same values, checked |
| JVM | `java.time.LocalDate` and `YearMonth` (lossless); `StdTime.Instant`, … validating records for the other six | `StdTime.LOCAL_TIME`, `JAVA_INSTANT`, `OFFSET_DATE_TIME`, `JAVA_ZONED_DATE_TIME`, `JAVA_DURATION`, `ZONE_ID` (lossy) | built in, rules always checked; `MoneyCodecs.MONEY` → `Money`, `GeoCodecs.LATLNG` → `LatLng`, `BBOX` → `BBox` |
| Roc | `StdTime.Date`, `StdTime.Instant`, … (opaque over `Str`) | a codec module of your own | the generated modules `HausFmtMoney`, `HausFmtGeo`, `HausFmtNet`, rules always checked: `Money(Decimal, Currency)`, `LatLng(F64, F64)`, `BBox(LatLng, LatLng)`, `Url(Str)`, …; other host types with a codec module of your own |
| Zig | `Decoded` / `haus.Date`, `haus.Instant`, … structs | `haus.codecs.time`: `date`, `year_month`, `time_of_day`, `date_time`, `instant`; `instant_timestamp` → `std.Io.Timestamp` and `duration` → `std.Io.Duration` (lossy) | built in, rules always checked (`haus.rulelang`): the same values, checked |
| Blood | `Decoded.Time { tag, text }`, rules always checked | none | built in (`official_packages()`), rules always checked: the same values, checked |

| | `std/uuid` |
|---|---|
| TypeScript | built in: `Uuid` (branded lowercase string) |
| Effect | built in: `Uuid` (branded lowercase string) |
| Rust | built in: `haus::uuid::Uuid` (private field, validating `Uuid::new`) |
| Python | built into `haus`: `uuid.UUID` (lossless stdlib default) |
| Go | built into `schema`: `schema.UUID` struct (wrapped until Go 1.28) |
| Swift | built in: `Foundation.UUID` (lossless stdlib default, encoded lowercase) |
| JVM | built in: `java.util.UUID` (lossless stdlib default); `UuidCodecs.TEXT` for `String` |
| Roc | built in: `StdUuid.Uuid` (`Uuid(Str)`), nominal |
| Zig | built in: `Decoded` / `haus.Uuid` struct |
| Blood | built in: `Decoded.Case` (`Uuid(str)`), RFC 9562 rule always checked |

Python's `uuid.UUID` and Java's `java.util.UUID` keep the value too: the rule allows one spelling per UUID, and that is the one they write.

Without a codec, a package's type decodes like any type of its schema: a `Money` is a variant with a `Decimal` and a tag, and its currency is checked by the rule of `Currency`, as every rule is: `Money(1, XYZ)` passes the rule, `Money(1, Bitcoin)` is `rule-rejected`. Lossless JavaScript `Temporal` codecs exist for `Date` and `YearMonth` (`dateAsPlainDate`, `yearMonthAsPlainYearMonth`); additional `Temporal` codecs are planned after 1.0.
