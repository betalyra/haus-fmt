package org.hausfmt.ext.geo;

import org.hausfmt.Codec;
import org.hausfmt.Value;

/**
 * Codecs for the types of the official package {@code @haus-fmt/geo}, and their ids. Its rule
 * {@code wgs84} of {@code LatLng} and {@code BBox} (extensions/geo/rules/wgs84.md) is built in and
 * checked before any codec, on the values the schema decoded.
 */
public final class GeoCodecs {
  private GeoCodecs() {}

  /** The id of the type {@code LatLng} (spec §13.3). */
  public static final String LATLNG_ID = "@haus-fmt/geo@1#LatLng";

  /** The id of the type {@code BBox} (spec §13.3). */
  public static final String BBOX_ID = "@haus-fmt/geo@1#BBox";

  /** {@code LatLng} as the host type {@link LatLng}. */
  public static final Codec<LatLng> LATLNG = Codec.of(LATLNG_ID, LatLng.class, GeoCodecs::decodeLatLng, GeoCodecs::encodeLatLng);

  /** {@code BBox} as the host type {@link BBox}. */
  public static final Codec<BBox> BBOX = Codec.of(BBOX_ID, BBox.class, GeoCodecs::decodeBBox, GeoCodecs::encodeBBox);

  private static LatLng decodeLatLng(Value v) {
    Value.Variant x = (Value.Variant) v;
    return new LatLng(decodedFloat(x.get(0)), decodedFloat(x.get(1)));
  }

  private static Value encodeLatLng(LatLng p) {
    return Value.variant("LatLng", Value.float64(p.lat()), Value.float64(p.lng()));
  }

  private static BBox decodeBBox(Value v) {
    Value.Variant x = (Value.Variant) v;
    return new BBox(decodeLatLng(x.get(0)), decodeLatLng(x.get(1)));
  }

  private static Value encodeBBox(BBox b) {
    return Value.variant("BBox", encodeLatLng(b.sw()), encodeLatLng(b.ne()));
  }

  /** A decoded {@code Float64}: a number in its one spelling, or the tag NaN, Infinity or NegInfinity. */
  private static double decodedFloat(Value v) {
    if (v instanceof Value.Number n) {
      return Double.parseDouble(n.literal());
    }
    return switch (((Value.Variant) v).tag()) {
      case "Infinity" -> Double.POSITIVE_INFINITY;
      case "NegInfinity" -> Double.NEGATIVE_INFINITY;
      default -> Double.NaN;
    };
  }
}
