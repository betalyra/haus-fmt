package org.hausfmt;

import java.util.Map;
import java.util.Optional;

/**
 * The rules of the official packages, built in (spec/packages.md §3, §6): {@code iso} of
 * {@code @haus-fmt/money}'s {@code Currency} (extensions/money/rules/iso.md), {@code wgs84} of
 * {@code @haus-fmt/geo}'s {@code LatLng} and {@code BBox} (extensions/geo/rules/wgs84.md), and
 * {@code rfc9562} of {@code @haus-fmt/uuid}'s {@code Uuid} (extensions/uuid/rules/rfc9562.md).
 * Each is handed the value the type's schema decoded, and rejects any value it doesn't expect, so
 * that a modified copy of a package can't slip a value past it (§6, "A package's rule belongs to
 * its type").
 */
final class OfficialRules {
  private OfficialRules() {}

  /** The built-in rules of the official package {@code name}, by type name. */
  static Map<String, Rule> of(String name) {
    return switch (name) {
      case "@haus-fmt/money" -> Map.of("Currency", OfficialRules::iso);
      case "@haus-fmt/geo" -> Map.of("LatLng", OfficialRules::latLng, "BBox", OfficialRules::bbox);
      case "@haus-fmt/uuid" -> Map.of("Uuid", OfficialRules::uuid);
      default -> Map.of();
    };
  }

  /** {@code iso}: a currency is a tag of three letters A–Z, without a payload. */
  static Optional<String> iso(Value v) {
    if (!(v instanceof Value.Variant x)) {
      return Optional.of("a currency is a tag");
    }
    if (x.size() > 0) {
      return Optional.of("the currency " + shortened(x.tag()) + " has a payload; a currency is three letters A–Z (ISO 4217)");
    }
    String s = x.tag();
    if (s.length() != 3 || !upper(s.charAt(0)) || !upper(s.charAt(1)) || !upper(s.charAt(2))) {
      return Optional.of(shortened(s) + " is not a currency: three letters A–Z (ISO 4217)");
    }
    return Optional.empty();
  }

  private static boolean upper(char c) {
    return c >= 'A' && c <= 'Z';
  }

  /** At most 20 code points of a tag, for messages. */
  private static String shortened(String s) {
    return s.codePointCount(0, s.length()) <= 20 ? s : s.substring(0, s.offsetByCodePoints(0, 20)) + "…";
  }

  /** {@code wgs84} of {@code LatLng}: a latitude from −90 to 90 and a longitude from −180 to 180, finite. */
  static Optional<String> latLng(Value v) {
    return Optional.ofNullable(latLngProblem(v));
  }

  private static String latLngProblem(Value v) {
    if (!(v instanceof Value.Variant x) || !x.tag().equals("LatLng") || x.size() != 2) {
      return "expected LatLng(lat, lng)";
    }
    Double lat = finite(x.get(0));
    Double lng = finite(x.get(1));
    if (lat == null || lng == null) {
      return "a latitude and a longitude are finite numbers";
    }
    if (!(lat >= -90 && lat <= 90)) {
      return "latitude " + floatText(lat) + " is outside −90 to 90";
    }
    if (!(lng >= -180 && lng <= 180)) {
      return "longitude " + floatText(lng) + " is outside −180 to 180";
    }
    return null;
  }

  /**
   * {@code wgs84} of {@code BBox}: two corners that {@code LatLng}'s rule accepts, the south-west
   * one not north of the north-east one.
   */
  static Optional<String> bbox(Value v) {
    if (!(v instanceof Value.Variant x) || !x.tag().equals("BBox") || x.size() != 2) {
      return Optional.of("expected BBox(sw, ne)");
    }
    String corner = latLngProblem(x.get(0));
    if (corner != null) {
      return Optional.of("south-west corner: " + corner);
    }
    corner = latLngProblem(x.get(1));
    if (corner != null) {
      return Optional.of("north-east corner: " + corner);
    }
    double sw = finite(((Value.Variant) x.get(0)).get(0));
    double ne = finite(((Value.Variant) x.get(1)).get(0));
    if (sw > ne) {
      return Optional.of("the south-west corner (latitude " + floatText(sw) + ") is north of the north-east one ("
          + floatText(ne) + ")");
    }
    return Optional.empty();
  }

  /**
   * A decoded {@code Float64}: a number in its one spelling, which reads back to the same float.
   * NaN and the infinities are tags, so they are null here.
   */
  private static Double finite(Value v) {
    if (!(v instanceof Value.Number n)) {
      return null;
    }
    double f = Double.parseDouble(n.literal());
    return Double.isInfinite(f) ? null : f;
  }

  /** A float's one spelling, for messages: {@code 90}, {@code -0}. */
  private static String floatText(double f) {
    return ((Value.Number) Value.float64(f)).literal();
  }

  /**
   * {@code rfc9562}: the text of a {@code Uuid} is 36 characters, hyphens at 8, 13, 18 and 23, and
   * 0–9, a–f everywhere else: any version, lowercase only.
   */
  static Optional<String> uuid(Value v) {
    if (!(v instanceof Value.Variant x) || !x.tag().equals("Uuid") || x.size() != 1) {
      return Optional.of("expected Uuid(text)");
    }
    if (!(x.get(0) instanceof Value.Text t) || !isUuid(t.value())) {
      return Optional.of("not a UUID of the rule rfc9562: 32 digits 0–9, a–f in groups of 8-4-4-4-12, joined by hyphens");
    }
    return Optional.empty();
  }

  /** Whether {@code s} is a UUID's text as the rule {@code rfc9562} accepts it. */
  static boolean isUuid(String s) {
    if (s.length() != 36) {
      return false;
    }
    for (int i = 0; i < 36; i++) {
      char c = s.charAt(i);
      boolean hyphen = i == 8 || i == 13 || i == 18 || i == 23;
      boolean ok = hyphen ? c == '-' : (c >= '0' && c <= '9') || (c >= 'a' && c <= 'f');
      if (!ok) {
        return false;
      }
    }
    return true;
  }
}
