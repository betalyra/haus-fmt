package org.hausfmt.ext.uuid;

import org.hausfmt.Codec;
import org.hausfmt.ErrorCode;
import org.hausfmt.HausException;
import org.hausfmt.Value;

/**
 * Codecs for the type {@code Uuid} of the official package {@code @haus-fmt/uuid}, and its id. Its
 * rule {@code rfc9562} (extensions/uuid/rules/rfc9562.md) is built in and checked before any codec.
 */
public final class UuidCodecs {
  private UuidCodecs() {}

  /** The id of the type {@code Uuid} (spec §13.3). */
  public static final String UUID_ID = "@haus-fmt/uuid@1#Uuid";

  /** {@code Uuid} as the host type {@link String}: the text, {@code 0190c7a8-5b6e-7d3f-9a41-6c2e8f1b0d57}. */
  public static final Codec<String> TEXT = Codec.of(UUID_ID, String.class, UuidCodecs::decodeText, UuidCodecs::encodeText);

  /**
   * {@code Uuid} as the host type {@link java.util.UUID}. It keeps the value: the text is the UUID's
   * one spelling, and {@link java.util.UUID#toString()} writes it.
   */
  public static final Codec<java.util.UUID> UUID = Codec.of(UUID_ID, java.util.UUID.class,
      v -> java.util.UUID.fromString(decodeText(v)), u -> encodeText(u.toString()));

  /**
   * Whether the rule {@code rfc9562} accepts {@code s}: 36 characters, hyphens at 8, 13, 18 and
   * 23, and 0–9, a–f everywhere else.
   */
  public static boolean isValid(String s) {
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

  private static String decodeText(Value v) {
    return ((Value.Text) ((Value.Variant) v).get(0)).value();
  }

  private static Value encodeText(String s) {
    // A host value can be any string; the rule is checked when it is encoded with the schema. A
    // string with no UTF-8 form can't be a value at all.
    try {
      return Value.variant("Uuid", Value.string(s));
    } catch (HausException e) {
      throw HausException.of(ErrorCode.CANNOT_ENCODE, e.reason());
    }
  }
}
