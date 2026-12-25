package org.hausfmt.examples;

import java.math.BigDecimal;
import java.math.BigInteger;
import java.time.LocalDate;
import java.time.format.TextStyle;
import java.util.Locale;
import org.hausfmt.Codec;
import org.hausfmt.FormatOptions;
import org.hausfmt.Haus;
import org.hausfmt.HausCodec;
import org.hausfmt.HausException;
import org.hausfmt.Schema;
import org.hausfmt.SchemaType;
import org.hausfmt.Sources;
import org.hausfmt.Value;
import org.hausfmt.ext.geo.GeoCodecs;
import org.hausfmt.ext.money.MoneyCodecs;

/**
 * The order: the steps of go/examples/order and rust/examples/order, on the same file. The order
 * is decoded with examples/order.schema.haus, first with the schema's own types, then into the
 * app's records with codecs that choose host types for named types (spec §13.4): integer cents for
 * {@code Money}, GeoJSON order for {@code LatLng}. Each codec takes the value the schema decoded,
 * after the schema and its rules, and encodes back to it, so the haus text never changes.
 * Run: {@code ./gradlew :examples:order} (from jvm/).
 */
public final class Order {
  private Order() {}

  /** Integer cents, as payment APIs want them, and an ISO 4217 currency. */
  record Amount(BigInteger cents, String currency) {}

  /** A point in GeoJSON order. */
  record LngLat(double lng, double lat) {
    @Override
    public String toString() {
      return "[" + lng + ", " + lat + "]";
    }
  }

  /** The schema's {@code closed < UserId String >}. */
  record UserId(String id) {}

  /** One of Pending, Shipped and Cancelled. */
  sealed interface Status permits Pending, Shipped, Cancelled {}

  record Pending() implements Status {}

  record Shipped(String tracking) implements Status {}

  record Cancelled() implements Status {}

  /** The app's type for the schema's {@code Root}, with the codecs' types. */
  record AppOrder(BigInteger id, UserId customer, LocalDate placed, Amount total, LngLat deliverTo, Status status) {}

  /**
   * Money(44.40, EUR) ↔ Amount(4440, "EUR"). The rule of Currency has checked the currency
   * before the codec runs; the codec adds a rule of its own: at most 2 decimal places.
   */
  static final Codec<Amount> CENTS = Codec.of(MoneyCodecs.MONEY_ID, Amount.class,
      v -> {
        Value.Variant m = (Value.Variant) v;
        Value.Number amount = (Value.Number) m.get(0);
        BigDecimal cents = amount.toBigDecimal().movePointRight(2);
        if (cents.stripTrailingZeros().scale() > 0) {
          throw new IllegalArgumentException(amount.literal() + " has more than 2 decimal places");
        }
        return new Amount(cents.toBigIntegerExact(), ((Value.Variant) m.get(1)).tag());
      },
      a -> Value.variant("Money", Value.number(new BigDecimal(a.cents(), 2)), Value.variant(a.currency())));

  /** LatLng(38.7223, -9.1393) ↔ [-9.1393, 38.7223]: the swap happens here, once; the rule of LatLng has checked the point. */
  static final Codec<LngLat> GEOJSON = Codec.of(GeoCodecs.LATLNG_ID, LngLat.class,
      v -> {
        Value.Variant p = (Value.Variant) v;
        return new LngLat(((Value.Number) p.get(1)).toDouble(), ((Value.Number) p.get(0)).toDouble());
      },
      p -> Value.variant("LatLng", Value.float64(p.lat()), Value.float64(p.lng())));

  public static void main(String[] args) {
    // The schema imports @haus-fmt/money and @haus-fmt/geo: official packages, built into the
    // library with their rules, so nothing gives them. Reading is apart from compiling.
    Schema plain = Schema.compile(Sources.read(SharedFiles.path("order.schema.haus")));
    SchemaType root = plain.type("Root");
    String order = new String(SharedFiles.read("order.haus"), java.nio.charset.StandardCharsets.UTF_8);

    // Without codecs: Money is Money(Decimal, Currency), the Decimal as its exact text.
    Value.Record value = (Value.Record) root.decode(Haus.parse(order)).value();
    Value.Variant total = (Value.Variant) value.get("total");
    String customer = ((Value.Text) ((Value.Variant) value.get("customer")).get(0)).value();
    System.out.printf("plain:  %s pays %s %s%n", customer, total.get(0), ((Value.Variant) total.get(1)).tag());

    // With codecs, set on the compiled schema: the fields have the codecs' types.
    Schema schema = plain.withCodec(CENTS, GEOJSON);
    HausCodec<AppOrder> orders = schema.codec("Root", AppOrder.class);
    AppOrder typed = orders.decode(order);
    System.out.printf("typed:  %s pays %s cents, deliver to [lng, lat] %s%n", typed.customer().id(), typed.total().cents(), typed.deliverTo());
    System.out.printf("placed: %s, a %s%n", typed.placed(), typed.placed().getDayOfWeek().getDisplayName(TextStyle.FULL, Locale.ENGLISH));

    // Variants are a sealed interface.
    if (typed.status() instanceof Shipped shipped) {
      System.out.printf("status: shipped, tracking %s%n", shipped.tracking());
    } else {
      System.out.println("status: not on its way");
    }

    // Encoding with the same codecs gives back the same haus text.
    System.out.print(orders.encode(typed, FormatOptions.COMPACT));

    // The packages' rules, in their schemas, are always checked: Eur is a valid tag, but not
    // ISO-shaped, with codecs or without. Codecs add rules of their own.
    String eur = order.replaceFirst("EUR", "Eur");
    try {
      root.decode(Haus.parse(eur));
    } catch (HausException e) {
      System.out.println("Eur without codecs: " + e.getMessage());
    }
    try {
      orders.decode(order.replaceFirst("44\\.40", "44.405"));
    } catch (HausException e) {
      System.out.println("44.405 with codecs: " + e.getMessage());
    }
  }
}

