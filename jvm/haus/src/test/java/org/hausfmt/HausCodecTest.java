package org.hausfmt;

import static org.junit.jupiter.api.Assertions.assertEquals;
import static org.junit.jupiter.api.Assertions.assertFalse;
import static org.junit.jupiter.api.Assertions.assertThrows;
import static org.junit.jupiter.api.Assertions.assertTrue;

import java.lang.reflect.Type;
import java.math.BigDecimal;
import java.math.BigInteger;
import java.time.Duration;
import java.time.Instant;
import java.time.LocalDate;
import java.time.LocalDateTime;
import java.time.LocalTime;
import java.time.OffsetDateTime;
import java.time.YearMonth;
import java.time.ZoneId;
import java.time.ZoneOffset;
import java.time.ZonedDateTime;
import java.util.List;
import java.util.Map;
import java.util.Optional;
import java.util.UUID;
import org.junit.jupiter.api.Test;
import org.junit.jupiter.api.function.Executable;

/** Typed codecs: records, sealed interfaces and enums, decoded and encoded with a schema. */
class HausCodecTest {
  private static final Schema SCHEMA = Schema.parse(String.join("\n",
      "import std/time (Date, Instant)",
      "type Order = {",
      "  id: Int64,",
      "  big: Int,",
      "  placed: Date,",
      "  at: Instant,",
      "  lines: Array Line,",
      "  status: Status,",
      "  level: Level,",
      "  note?: String,",
      "  gift?: Maybe String,",
      "  coupon: Maybe String,",
      "  labels: Map String,",
      "  key: Secret String,",
      "  extra: Any,",
      "  \"pt-BR\"?: String,",
      "}",
      "type Line = { sku: String, price: Decimal, qty: Int32, weight: Float64 }",
      "type Status = < Pending | Shipped { tracking: String } | Moved String Int32 >",
      "type Level = closed < Low | High >",
      "type Tree = { label: String, kids: Array Tree }",
      "type Envelope e = { id: String, event: e }",
      "type Ping = { n: Int8 }",
      "type Pings = Envelope Ping",
      "type Small = { n: Int }",
      ""));

  record Line(String sku, Decimal price, int qty, double weight) {}

  sealed interface Status permits Pending, Shipped, Moved, Other {}

  record Pending() implements Status {}

  record Shipped(String tracking) implements Status {}

  record Moved(String to, int floor) implements Status {}

  record Other(Value.Variant value) implements Status {}

  enum Level { Low, High }

  record Order(
      long id,
      BigInteger big,
      LocalDate placed,
      StdTime.Instant at,
      List<Line> lines,
      Status status,
      Level level,
      String note,
      Optional<String> gift,
      String coupon,
      Map<String, String> labels,
      Secret<String> key,
      Value extra,
      @HausName("pt-BR") String ptBr) {}

  private static final String ORDER = "{ id: 7, big: 123456789012345678901234567890, placed: Date(\"2026-11-09\"),"
      + " at: Instant(\"2026-11-09T10:00:00.250+01:00\"), lines: [{ sku: \"a\", price: 19.90, qty: 2, weight: 0.10 }],"
      + " status: Shipped { tracking: \"DE-4711\" }, level: High, gift: None, coupon: Some(\"X\"),"
      + " labels: { en: \"hi\" }, key: \"sk-1\", extra: [1, Tag(2)], unlisted: 1 }";

  @Test
  void decodesAndEncodesRecords() {
    HausCodec<Order> codec = SCHEMA.codec("Order", Order.class);
    Order o = codec.decode(ORDER);
    assertEquals(7, o.id());
    assertEquals(new BigInteger("123456789012345678901234567890"), o.big());
    assertEquals(LocalDate.of(2026, 11, 9), o.placed());
    assertEquals(new StdTime.Instant("2026-11-09T10:00:00.250+01:00"), o.at());
    assertEquals(List.of(new Line("a", new Decimal("19.90"), 2, 0.1)), o.lines());
    assertEquals(new Shipped("DE-4711"), o.status());
    assertEquals(Level.High, o.level());
    assertEquals(null, o.note());
    assertEquals(Optional.empty(), o.gift());
    assertEquals("X", o.coupon());
    assertEquals(Map.of("en", "hi"), o.labels());
    assertEquals("<redacted>", o.key().toString());
    assertEquals("sk-1", o.key().reveal());
    assertEquals(Haus.parse("[1, Tag(2)]"), o.extra());
    // The secret is refused when encoding (spec §15), at the secret, unless the program reveals secrets.
    for (Executable w : List.<Executable>of(() -> codec.toValue(o), () -> codec.encode(o), () -> codec.toJson(o))) {
      HausException e = assertThrows(HausException.class, w);
      assertEquals(ErrorCode.CANNOT_ENCODE, e.code());
      assertEquals("$.key", e.path());
      assertFalse(e.getMessage().contains("sk-1"), e.getMessage());
    }
    // Revealed, encoding gives the decoded value back: the unlisted field is gone, 0.10 is 0.1.
    HausCodec<Order> revealing = HausCodec.of(SCHEMA.type("Order"), Order.class,
        DecodeOptions.DEFAULT.withRevealSecrets(true));
    Value back = revealing.toValue(o);
    assertEquals(Suite.revealed(SCHEMA.type("Order").decode(Haus.parse(ORDER))), back);
    assertEquals(o, codec.decode(revealing.encode(o, FormatOptions.COMPACT)));
    assertEquals(o, codec.decode(codec.encode(o, FormatOptions.COMPACT.withRevealSecrets(true))));
    assertEquals(o, codec.fromJson(revealing.toJson(o)));
  }

  @Test
  void variantsAndUnknownTags() {
    record Holder(Status status) {}
    Schema s = Schema.parse("type Status = < Pending | Shipped { tracking: String } | Moved String Int32 >\n"
        + "type Holder = { status: Status }");
    HausCodec<Holder> c = HausCodec.of(s.type("Holder"), Holder.class);
    assertEquals(new Holder(new Pending()), c.decode("{ status: Pending }"));
    assertEquals(new Holder(new Moved("up", 3)), c.decode("{ status: Moved(\"up\", 3) }"));
    Holder unknown = c.decode("{ status: Lost { at: 1 } }");
    assertEquals(new Holder(new Other((Value.Variant) Haus.parse("Lost { at: 1 }"))), unknown);
    assertEquals(Haus.parse("{ status: Lost { at: 1 } }"), c.toValue(unknown));
  }

  @Test
  void errorsHaveCodesAndPaths() {
    HausCodec<Order> codec = SCHEMA.codec("Order", Order.class);
    HausException e = assertThrows(HausException.class, () -> codec.decode(ORDER.replace("qty: 2", "qty: \"2\"")));
    assertEquals(ErrorCode.TYPE_MISMATCH, e.code());
    assertEquals("$.lines[0].qty", e.path());
    record Small(long n) {}
    HausCodec<Small> small = SCHEMA.codec("Small", Small.class);
    e = assertThrows(HausException.class, () -> small.decode("{ n: 9223372036854775808 }"));
    assertEquals(ErrorCode.OUT_OF_RANGE, e.code());
    assertEquals("$.n", e.path());
    assertEquals(new Small(-9223372036854775808L), small.decode("{ n: -9223372036854775808 }"));
    // Encoding checks the value: a null where a field is required.
    Order o = codec.decode(ORDER);
    Order bad = new Order(o.id(), o.big(), o.placed(), o.at(), o.lines(), o.status(), o.level(), o.note(), o.gift(),
        o.coupon(), o.labels(), o.key(), null, o.ptBr());
    e = assertThrows(HausException.class, () -> codec.toValue(bad));
    assertEquals(ErrorCode.CANNOT_ENCODE, e.code());
    assertEquals("$.extra", e.path());
    Order badDate = new Order(o.id(), o.big(), LocalDate.of(10000, 1, 1), o.at(), o.lines(), o.status(), o.level(),
        o.note(), o.gift(), o.coupon(), o.labels(), o.key(), o.extra(), o.ptBr());
    e = assertThrows(HausException.class, () -> codec.toValue(badDate));
    assertEquals(ErrorCode.INVALID_TIME, e.code());
  }

  @Test
  void hostTypesThatDontFit() {
    record WrongName(long id) {}
    IllegalArgumentException e = assertThrows(IllegalArgumentException.class, () -> SCHEMA.codec("Small", WrongName.class));
    assertTrue(e.getMessage().contains("component id"), e.getMessage());
    record Narrow(String n) {}
    e = assertThrows(IllegalArgumentException.class, () -> SCHEMA.codec("Small", Narrow.class));
    assertTrue(e.getMessage().contains("(Small).n: java.lang.String"), e.getMessage());
  }

  record Tree(String label, List<Tree> kids) {}

  record Envelope<E>(String id, E event) {}

  record Ping(byte n) {}

  @Test
  void recursiveAndGenericTypes() {
    HausCodec<Tree> trees = SCHEMA.codec("Tree", Tree.class);
    Tree t = trees.decode("{ label: \"a\", kids: [{ label: \"b\", kids: [] }] }");
    assertEquals(new Tree("a", List.of(new Tree("b", List.of()))), t);
    Type envelope = new Object() {
      @SuppressWarnings("unused")
      Envelope<Ping> field;
    }.getClass().getDeclaredFields()[0].getGenericType();
    HausCodec<Object> pings = HausCodec.of(SCHEMA.type("Pings"), envelope, DecodeOptions.DEFAULT);
    assertEquals(new Envelope<>("x", new Ping((byte) 5)), pings.decode("{ id: \"x\", event: { n: 5 } }"));
  }

  record Amount(BigInteger cents, String currency) {}

  record Price(Amount total) {}

  @Test
  void codecsGiveHostTypes() {
    Schema s = Schema.compile(Sources.of("type Money = < Money Decimal String >\ntype Price = { total: Money }"));
    // The app's own type by its name: its id is ./schema#Money, a schema from text (spec §13.3).
    Codec<Amount> cents = Codec.of(s.type("Money").id(), Amount.class,
        v -> {
          Value.Variant m = (Value.Variant) v;
          return new Amount(((Value.Number) m.get(0)).toBigDecimal().movePointRight(2).toBigIntegerExact(),
              ((Value.Text) m.get(1)).value());
        },
        a -> Value.variant("Money", Value.number(new BigDecimal(a.cents(), 2)), Value.string(a.currency())));
    HausCodec<Price> c = s.withCodec(cents).codec("Price", Price.class);
    Price p = c.decode("{ total: Money(44.40, \"EUR\") }");
    assertEquals(new Price(new Amount(BigInteger.valueOf(4440), "EUR")), p);
    assertEquals("{ total: Money(44.40, \"EUR\") }\n", c.encode(p, FormatOptions.COMPACT));
    HausException e = assertThrows(HausException.class, () -> c.decode("{ total: Money(44.405, \"EUR\") }"));
    assertEquals("$.total", e.path());
    // A codec's rejection that isn't a HausException is codec-rejected (spec §13.4), with the
    // codec's type id (a member of the JSON form) and the exception it failed with as its cause
    // (not one).
    assertEquals(ErrorCode.CODEC_REJECTED, e.code(), e.getMessage());
    assertEquals("./schema#Money", e.type(), e.getMessage());
    assertEquals(ArithmeticException.class, e.getCause().getClass(), e.getMessage());
    assertTrue(e.toJson().contains("\"type\":\"./schema#Money\""), e.toJson());
    assertFalse(e.toJson().contains("\"rule\""), e.toJson());
  }

  record Zone(java.time.ZoneId zone) {}

  @Test
  void hostTypeThatCantHoldAValueIsCodecRejected() {
    Schema s = Schema.parse("import std/time (TimeZone)\ntype Zone = { zone: TimeZone }");
    HausCodec<Zone> c = s.codec("Zone", Zone.class);
    assertEquals(new Zone(java.time.ZoneId.of("Europe/Lisbon")), c.decode("{ zone: TimeZone(\"Europe/Lisbon\") }"));
    HausException e = assertThrows(HausException.class, () -> c.decode("{ zone: TimeZone(\"Europe/Atlantis\") }"));
    assertEquals(ErrorCode.CODEC_REJECTED, e.code(), e.getMessage());
    assertEquals("std/time#TimeZone", e.type(), e.getMessage());
    assertTrue(e.getCause() instanceof java.time.DateTimeException, e.getMessage());
  }

  record Point(long x, long y) {}

  @Test
  void typedSingleDocumentNotOneValueAtTheRoot() {
    Schema s = Schema.parse("type Point = { x: Int32, y: Int32 }");
    HausCodec<Point> c = s.codec("Point", Point.class);
    for (String text : new String[] {"", "{ x: 1, y: 2 }, { x: 1, y: 2 }"}) {
      HausException e = assertThrows(HausException.class, () -> c.decode(text));
      assertEquals(ErrorCode.NOT_ONE_VALUE, e.code(), e.getMessage());
      assertEquals("$", e.path(), e.getMessage());
    }
    HausException e = assertThrows(HausException.class, () -> s.type("Point").decodeAll(List.of()));
    assertEquals("$", e.path(), e.getMessage());
    // Untyped text has no path.
    assertEquals(null, assertThrows(HausException.class, () -> Haus.parse("")).path());
  }

  record Times(Instant at) {}

  @Test
  void javaTimeTypes() {
    Schema s = Schema.parse("import std/time (Instant)\ntype Times = { at: Instant }");
    HausCodec<Times> c = s.codec("Times", Times.class);
    Times t = c.decode("{ at: Instant(\"2026-11-09T10:00:00.250+01:00\") }");
    assertEquals(Instant.parse("2026-11-09T09:00:00.250Z"), t.at());
    assertEquals("{ at: Instant(\"2026-11-09T09:00:00.250Z\") }\n", c.encode(t, FormatOptions.COMPACT));
  }

  @Test
  void decimalRecordValidatesExactHausSpelling() {
    // Valid exact normalized haus spellings.
    for (String valid : List.of("0", "-0", "19.90", "19.9", "15e2", "1.5e3", "1e0", "1e-7", "0.0000001", "-123.45e-6")) {
      Decimal d = new Decimal(valid);
      assertEquals(valid, d.text());
      assertEquals(valid, d.toString());
      assertEquals(Value.number(valid), d.toValue());
    }
    // Distinct spellings are distinct values under haus equality.
    assertFalse(new Decimal("19.90").equals(new Decimal("19.9")));
    assertFalse(new Decimal("-0").equals(new Decimal("0")));
    assertFalse(new Decimal("15e2").equals(new Decimal("1.5e3")));
    assertFalse(new Decimal("1e-7").equals(new Decimal("0.0000001")));
    // Non-normalized or invalid spellings are rejected without normalizing.
    for (String bad : List.of("", "1E+05", "1e+5", "1e-0", "1e05", "1_000", "0xFF", "0b101", "01", "+1", ".5", "1.", "NaN", " 1", "1 ")) {
      HausException e = assertThrows(HausException.class, () -> new Decimal(bad), bad);
      assertEquals(ErrorCode.INVALID_NUMBER, e.code(), bad);
    }
    assertThrows(NullPointerException.class, () -> new Decimal(null));
  }

  record DecimalBox(Decimal d) {}

  record BigDecimalBox(BigDecimal d) {}

  @Test
  void decimalDefaultsLosslessAndBigDecimalOptIn() {
    Schema s = Schema.parse("type Box = { d: Decimal }");
    HausCodec<DecimalBox> lossless = s.codec("Box", DecimalBox.class);
    for (String lit : List.of("19.90", "-0", "15e2", "1.5e3", "0.0000001", "1e-7")) {
      DecimalBox b = lossless.decode("{ d: " + lit + " }");
      assertEquals(new Decimal(lit), b.d());
      assertEquals("{ d: " + lit + " }\n", lossless.encode(b, FormatOptions.COMPACT));
    }
    // Explicit component binding and opt-in codec for BigDecimal both work.
    HausCodec<BigDecimalBox> byComponent = s.codec("Box", BigDecimalBox.class);
    assertEquals(new BigDecimal("19.90"), byComponent.decode("{ d: 19.90 }").d());
    HausCodec<BigDecimalBox> byCodec = s.withCodec(Decimal.BIG_DECIMAL).codec("Box", BigDecimalBox.class);
    assertEquals(new BigDecimal("19.90"), byCodec.decode("{ d: 19.90 }").d());
    assertEquals("{ d: 19.90 }\n", byCodec.encode(new BigDecimalBox(new BigDecimal("19.90")), FormatOptions.COMPACT));
  }

  record AllDefaultTimes(
      LocalDate date,
      YearMonth yearMonth,
      StdTime.Time time,
      StdTime.DateTime dateTime,
      StdTime.Instant instant,
      StdTime.ZonedDateTime zonedDateTime,
      StdTime.Duration duration,
      StdTime.TimeZone timeZone) {}

  @Test
  void stdTimeLosslessDefaults() {
    Schema s = Schema.parse(
        "import std/time (Date, YearMonth, Time, DateTime, Instant, ZonedDateTime, Duration, TimeZone)\n"
            + "type All = { date: Date, yearMonth: YearMonth, time: Time, dateTime: DateTime, "
            + "instant: Instant, zonedDateTime: ZonedDateTime, duration: Duration, timeZone: TimeZone }");
    HausCodec<AllDefaultTimes> c = s.codec("All", AllDefaultTimes.class);
    String doc = "{ date: Date(\"0000-02-29\"), yearMonth: YearMonth(\"0000-01\"), "
        + "time: Time(\"14:30:00.250\"), dateTime: DateTime(\"2026-11-09T14:30:00.250\"), "
        + "instant: Instant(\"2026-11-09T10:00:00.250+00:00\"), "
        + "zonedDateTime: ZonedDateTime(\"2027-03-29T10:00:00+05:00[Europe/Atlantis]\"), "
        + "duration: Duration(\"PT0.000S\"), timeZone: TimeZone(\"Foo/Bar\") }";
    AllDefaultTimes v = c.decode(doc);
    assertEquals(LocalDate.of(0, 2, 29), v.date());
    assertEquals(YearMonth.of(0, 1), v.yearMonth());
    assertEquals(new StdTime.Time("14:30:00.250"), v.time());
    assertEquals(new StdTime.DateTime("2026-11-09T14:30:00.250"), v.dateTime());
    assertEquals(new StdTime.Instant("2026-11-09T10:00:00.250+00:00"), v.instant());
    assertEquals(new StdTime.ZonedDateTime("2027-03-29T10:00:00+05:00[Europe/Atlantis]"), v.zonedDateTime());
    assertEquals(new StdTime.Duration("PT0.000S"), v.duration());
    assertEquals(new StdTime.TimeZone("Foo/Bar"), v.timeZone());
    assertEquals(doc + "\n", c.encode(v, FormatOptions.COMPACT));
  }

  @Test
  void stdTimeRejectsPlainStringWithoutCodec() {
    Schema s = Schema.parse("import std/time (Instant)\ntype T = { at: Instant }");
    record PlainString(String at) {}
    assertThrows(IllegalArgumentException.class, () -> s.codec("T", PlainString.class));
  }

  record AllLossyJavaTimes(
      LocalTime time,
      LocalDateTime dateTime,
      OffsetDateTime offsetDateTime,
      ZonedDateTime zonedDateTime,
      Duration duration,
      ZoneId timeZone) {}

  @Test
  void stdTimeLossyJavaTimeBindingsAndCodecs() {
    Schema s = Schema.parse(
        "import std/time (Time, DateTime, Instant, ZonedDateTime, Duration, TimeZone)\n"
            + "type All = { time: Time, dateTime: DateTime, offsetDateTime: Instant, "
            + "zonedDateTime: ZonedDateTime, duration: Duration, timeZone: TimeZone }");
    String doc = "{ time: Time(\"14:30:00.250\"), dateTime: DateTime(\"2026-11-09T14:30:00.25\"), "
        + "offsetDateTime: Instant(\"2026-11-09T10:00:00+01:00\"), "
        + "zonedDateTime: ZonedDateTime(\"2027-03-29T10:00:00+01:00[Europe/Lisbon]\"), "
        + "duration: Duration(\"-PT1H30M\"), timeZone: TimeZone(\"Europe/Lisbon\") }";
    for (Schema candidate : List.of(
        s,
        s.withCodec(StdTime.LOCAL_TIME, StdTime.LOCAL_DATE_TIME, StdTime.OFFSET_DATE_TIME,
            StdTime.JAVA_ZONED_DATE_TIME, StdTime.JAVA_DURATION, StdTime.ZONE_ID))) {
      HausCodec<AllLossyJavaTimes> c = candidate.codec("All", AllLossyJavaTimes.class);
      AllLossyJavaTimes v = c.decode(doc);
      assertEquals(LocalTime.of(14, 30, 0, 250_000_000), v.time());
      assertEquals(LocalDateTime.of(2026, 11, 9, 14, 30, 0, 250_000_000), v.dateTime());
      assertEquals(OffsetDateTime.parse("2026-11-09T10:00:00+01:00"), v.offsetDateTime());
      assertEquals(ZonedDateTime.parse("2027-03-29T10:00:00+01:00[Europe/Lisbon]"), v.zonedDateTime());
      assertEquals(Duration.ofMinutes(-90), v.duration());
      assertEquals(ZoneId.of("Europe/Lisbon"), v.timeZone());
      // Round-trip encode produces valid std/time values (incl. negative duration "-PT1H30M").
      AllLossyJavaTimes back = c.decode(c.encode(v, FormatOptions.COMPACT));
      assertEquals(v, back);
    }
    // ZonedDateTime with ZoneOffset encodes with [offset] (never [Z]).
    Schema zs = Schema.parse("import std/time (ZonedDateTime)\ntype Z = { z: ZonedDateTime }");
    record ZBox(ZonedDateTime z) {}
    HausCodec<ZBox> zc = zs.codec("Z", ZBox.class);
    ZBox utc = new ZBox(ZonedDateTime.of(2026, 11, 9, 14, 30, 0, 0, ZoneOffset.UTC));
    assertEquals("{ z: ZonedDateTime(\"2026-11-09T14:30:00Z[+00:00]\") }\n", zc.encode(utc, FormatOptions.COMPACT));
    // Duration with calendar units is codec-rejected by java.time.Duration.
    Schema ds = Schema.parse("import std/time (Duration)\ntype D = { d: Duration }");
    record DBox(Duration d) {}
    HausException e = assertThrows(HausException.class, () -> ds.codec("D", DBox.class).decode("{ d: Duration(\"P1Y\") }"));
    assertEquals(ErrorCode.CODEC_REJECTED, e.code());
    assertEquals("std/time#Duration", e.type());
  }

  record UuidUser(UUID id, UUID alias) {}

  @Test
  void uuidDefaultsToJavaUtilUuidWithoutCodec() {
    Schema s = Schema.parse("import std/uuid (Uuid)\ntype UserId = Uuid\ntype User = { id: Uuid, alias: UserId }");
    HausCodec<UuidUser> c = s.codec("User", UuidUser.class);
    String id = "0190c7a8-5b6e-7d3f-9a41-6c2e8f1b0d57";
    String doc = "{ id: Uuid(\"" + id + "\"), alias: Uuid(\"" + id + "\") }";
    UuidUser u = c.decode(doc);
    assertEquals(UUID.fromString(id), u.id());
    assertEquals(UUID.fromString(id), u.alias());
    assertEquals(doc + "\n", c.encode(u, FormatOptions.COMPACT));
    // Plain String is rejected without UuidCodecs.TEXT.
    record StringUser(String id, String alias) {}
    assertThrows(IllegalArgumentException.class, () -> s.codec("User", StringUser.class));
  }

  record SecretText(Secret<String> s) {}

  record SecretMaybe(Secret<Optional<String>> s) {}

  record OptionalText(Optional<String> s) {}

  record OptionalTwice(Optional<Optional<String>> s) {}

  record PrimitiveInt(int s) {}

  record BoxedInt(Integer s) {}

  record Texts(List<String> s) {}

  record TextMap(Map<String, String> s) {}

  record SecretLink(Secret<SecretLink> s) {}

  record Link(int v, Link next) {}

  private static HausCodec<?> field(String type, Class<?> host) {
    return Schema.parse("type Text = Maybe String\ntype Root = { s: " + type + " }").codec("Root", host);
  }

  /** None as null (Maybe a as A) is refused, when the codec is made, in what can't hold a null. */
  @Test
  void noneIsNullOnlyWhereNullFits() {
    Map<HausCodecCase, String> misfits = Map.of(
        new HausCodecCase("Secret (Maybe String)", SecretText.class), "use Secret<Optional<java.lang.String>>",
        new HausCodecCase("Secret Text", SecretText.class), "use Secret<Optional<java.lang.String>>",
        new HausCodecCase("Maybe (Secret Text)", SecretText.class), "use Secret<Optional<java.lang.String>>",
        new HausCodecCase("Maybe (Maybe String)", OptionalText.class), "use Optional<Optional<java.lang.String>>",
        new HausCodecCase("Maybe Text", OptionalText.class), "use Optional<Optional<java.lang.String>>",
        new HausCodecCase("Maybe Int32", PrimitiveInt.class), "use a boxed type or Optional<…>");
    misfits.forEach((c, why) -> {
      IllegalArgumentException e = assertThrows(IllegalArgumentException.class, () -> field(c.type(), c.host()), c.type());
      assertTrue(e.getMessage().startsWith("$") && e.getMessage().contains(".s") && e.getMessage().endsWith(why), e.getMessage());
    });
    // A type that refers to itself, whose bind isn't there yet when the secret's is made.
    Schema links = Schema.parse("type T = Maybe { s: Secret T }");
    assertThrows(IllegalArgumentException.class, () -> links.codec("T", SecretLink.class));

    assertEquals(new SecretMaybe(Secret.of(Optional.empty())), field("Secret Text", SecretMaybe.class).decode("{ s: None }"));
    assertEquals(new OptionalTwice(Optional.of(Optional.empty())), field("Maybe Text", OptionalTwice.class).decode("{ s: Some(None) }"));
    assertEquals(new BoxedInt(null), field("Maybe Int32", BoxedInt.class).decode("{ s: None }"));
    assertEquals(new SecretText(null), field("Maybe (Secret String)", SecretText.class).decode("{ s: None }"));
    // Lists and maps hold nulls.
    assertEquals(new Texts(java.util.Arrays.asList(null, "a")), field("Array Text", Texts.class).decode("{ s: [None, Some(\"a\")] }"));
    assertEquals(new TextMap(java.util.Collections.singletonMap("k", null)), field("Map Text", TextMap.class).decode("{ s: { k: None } }"));
  }

  private record HausCodecCase(String type, Class<?> host) {}

  @Test
  void aRecursiveMaybeIsNullForNone() {
    HausCodec<Link> codec = Schema.parse("type Link = Maybe { v: Int32, next: Link }").codec("Link", Link.class);
    Link two = new Link(1, new Link(2, null));
    assertEquals(two, codec.decode(codec.encode(two)));
  }
}
