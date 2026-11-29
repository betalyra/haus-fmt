package org.hausfmt;

import static org.junit.jupiter.api.Assertions.assertEquals;
import static org.junit.jupiter.api.Assertions.assertFalse;
import static org.junit.jupiter.api.Assertions.assertThrows;

import java.math.BigDecimal;
import java.util.ArrayList;
import java.util.List;
import java.util.concurrent.atomic.AtomicInteger;
import org.hausfmt.ext.geo.GeoCodecs;
import org.hausfmt.ext.money.MoneyCodecs;
import org.junit.jupiter.api.Test;

/** The rules of codecs (spec §13.4): which types they apply to, and how they fail. */
class CodecRulesTest {

  /** A codec for {@code id} that keeps the value, counting its runs. */
  private static Codec<Value> counting(String id, AtomicInteger runs) {
    return Codec.of(id, Value.class, v -> {
      runs.incrementAndGet();
      return v;
    }, v -> v);
  }

  /** A codec for {@code id} that rejects every value, and every host value it is given to encode. */
  private static Codec<Value> rejecting(String id) {
    return Codec.of(id, Value.class, v -> {
      throw new IllegalArgumentException("not this one");
    }, v -> {
      throw new IllegalArgumentException("can't write this one");
    });
  }

  private static HausException fails(Runnable r, ErrorCode code, String path) {
    HausException e = assertThrows(HausException.class, r::run);
    assertEquals(code, e.code(), e.getMessage());
    assertEquals(path, e.path(), e.getMessage());
    return e;
  }

  @Test
  void preludeAndStdCodecsApplyEverywhere() {
    Schema s = Schema.parse("import @haus-fmt/money@1 (Money)\nimport std/time (Instant)\n"
        + "type Root = { price: Decimal, total: Money, at: Instant }");
    AtomicInteger decimals = new AtomicInteger();
    AtomicInteger instants = new AtomicInteger();
    Schema c = s.withCodec(counting("prelude#Decimal", decimals), counting("std/time#Instant", instants));
    Value v = Haus.parse("{ price: 1.5, total: Money(2.50, EUR), at: Instant(\"2026-11-25T10:00:00Z\") }");
    c.type("Root").decode(v);
    assertEquals(2, decimals.get(), "price and Money's amount");
    assertEquals(1, instants.get());
    assertEquals(List.of(), c.warnings());
    fails(() -> s.withCodec(rejecting("prelude#Decimal")).type("Root").decode(v),
        ErrorCode.CODEC_REJECTED, "$.price");
  }

  @Test
  void theCodecOfTheDecodedTypeRuns() {
    Schema s = Schema.parse("import @haus-fmt/money@1 (Currency)\ntype Root = Currency")
        .withCodec(rejecting(MoneyCodecs.CURRENCY_ID));
    HausException e = fails(() -> s.type("Currency").decode(Haus.parse("CHF")), ErrorCode.CODEC_REJECTED, "$");
    assertEquals(MoneyCodecs.CURRENCY_ID, e.type());
    assertEquals(IllegalArgumentException.class, e.getCause().getClass());
  }

  @Test
  void oneCodecPerId() {
    AtomicInteger runs = new AtomicInteger();
    Schema s = Schema.parse("type A = Int");
    assertThrows(IllegalArgumentException.class, () -> s.withCodec(counting("prelude#Int", runs), counting("prelude#Int", runs)));
  }

  @Test
  void aRejectionInsideASecretIsInvalidSecret() {
    Schema s = Schema.parse("import @haus-fmt/money@1 (Currency)\ntype Root = { key: Secret Currency }");
    HausException e = fails(() -> s.withCodec(rejecting(MoneyCodecs.CURRENCY_ID)).type("Root").decode(Haus.parse("{ key: CHF }")),
        ErrorCode.INVALID_SECRET, "$.key");
    assertFalse(e.getMessage().contains("CHF"), e.getMessage());
    assertEquals(null, e.type(), e.getMessage());
    // A package's rule's rejection too, with no type or rule.
    e = fails(() -> s.type("Root").decode(Haus.parse("{ key: Chf }")), ErrorCode.INVALID_SECRET, "$.key");
    assertEquals(null, e.type(), e.getMessage());
    assertEquals(null, e.rule(), e.getMessage());
  }

  /**
   * A package's rule sees the values the schema decoded, never what an inner codec made of them
   * (spec/packages.md §6): with a codec for LatLng that makes its host value another shape, the
   * rule of BBox still accepts a box, and still rejects one whose corners are the wrong way round.
   */
  @Test
  void anInnerCodecNeverChangesWhatARuleSees() {
    record Point(double y, double x) {}
    record BBox(Point sw, Point ne) {}
    Codec<Point> flipped = Codec.of(GeoCodecs.LATLNG_ID, Point.class,
        v -> new Point(((Value.Number) ((Value.Variant) v).get(0)).toDouble() + 1000,
            ((Value.Number) ((Value.Variant) v).get(1)).toDouble()),
        p -> Value.variant("LatLng", Value.float64(p.y() - 1000), Value.float64(p.x())));
    Schema s = Schema.parse("import @haus-fmt/geo@1 (BBox)\ntype Area = BBox").withCodec(flipped);
    HausCodec<BBox> boxes = s.codec("BBox", BBox.class);
    BBox box = boxes.decode("BBox(LatLng(1, 2), LatLng(3, 4))");
    assertEquals(1001.0, box.sw().y());
    assertEquals("BBox(LatLng(1, 2), LatLng(3, 4))\n", boxes.encode(box, FormatOptions.COMPACT));
    assertEquals(Haus.parse("BBox(LatLng(1, 2), LatLng(3, 4))"), s.decode("Area", Haus.parse("BBox(LatLng(1, 2), LatLng(3, 4))")));
    HausException e = fails(() -> boxes.decode("BBox(LatLng(3, 2), LatLng(1, 4))"), ErrorCode.RULE_REJECTED, "$");
    assertEquals(GeoCodecs.BBOX_ID, e.type());
    assertEquals("wgs84", e.rule());
    fails(() -> boxes.encode(new BBox(new Point(1003, 2), new Point(1001, 4))), ErrorCode.CANNOT_ENCODE, "$");
  }

  record Bill(BigDecimal total) {}

  @Test
  void anEncodeRejectionIsCannotEncode() {
    Codec<BigDecimal> strict = Codec.of("prelude#Decimal", BigDecimal.class,
        v -> ((Value.Number) v).toBigDecimal(), x -> {
          throw new IllegalArgumentException("not this one");
        });
    HausCodec<Bill> bills = Schema.parse("type Bill = { total: Decimal }").withCodec(strict).codec("Bill", Bill.class);
    assertEquals(new Bill(new BigDecimal("1.5")), bills.decode("{ total: 1.5 }"));
    fails(() -> bills.encode(new Bill(BigDecimal.ONE)), ErrorCode.CANNOT_ENCODE, "$.total");
  }

  @Test
  void unusedCodecs() {
    Schema s = Schema.parse("import @haus-fmt/money@1 (Currency)\ntype Root = { c: Currency }");
    AtomicInteger runs = new AtomicInteger();
    Schema c = s.withCodec(
        counting("@haus-fmt/money@2#Money", runs),
        counting(MoneyCodecs.MONEY_ID, runs), // a type of an imported package, though not imported by name
        counting(MoneyCodecs.CURRENCY_ID, runs),
        counting("prelude#Int", runs),
        counting("std/time#Date", runs),
        counting("prelude#Price", runs));
    List<String> warned = new ArrayList<>();
    for (HausException w : c.warnings()) {
      assertEquals(ErrorCode.UNUSED_CODEC, w.code());
      assertEquals(null, w.path());
      warned.add(w.reason());
    }
    assertEquals(2, warned.size(), warned.toString());
    assertEquals(true, warned.get(0).contains("@haus-fmt/money@2#Money"), warned.toString());
    assertEquals(true, warned.get(1).contains("prelude#Price"), warned.toString());
  }
}

