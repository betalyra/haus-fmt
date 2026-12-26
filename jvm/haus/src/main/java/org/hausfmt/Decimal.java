package org.hausfmt;

import java.math.BigDecimal;
import java.util.Objects;

/**
 * A haus {@code Decimal} value (spec §3), kept as its exact normalized literal (spec §2): {@code
 * 19.90} and {@code 19.9} are different values, as are {@code -0} and {@code 0}, and {@code 15e2}
 * and {@code 1.5e3}. Unlike {@link BigDecimal}, this type is lossless under haus equality.
 *
 * <p>The constructor validates that {@code text} is already an exact normalized haus number
 * literal, without normalizing: {@code "1E+05"}, {@code "1_000"} and {@code "0xFF"} are rejected.
 *
 * @param text the exact normalized haus number literal
 */
public record Decimal(String text) {
  /** The type id of {@code Decimal} (spec §13.3). */
  public static final String TYPE_ID = "prelude#Decimal";

  /**
   * Opt-in lossy codec for {@code Decimal} as {@link BigDecimal} (spec §13.4): keeps scale, but
   * drops {@code -0} (becomes {@code 0}) and merges notations ({@code 15e2} and {@code 1.5e3},
   * {@code 0.0000001} and {@code 1e-7}).
   */
  public static final Codec<BigDecimal> BIG_DECIMAL = Codec.of(
      TYPE_ID,
      BigDecimal.class,
      v -> ((Value.Number) v).toBigDecimal(),
      d -> Value.Number.parse(d.toString(), Limits.DEFAULT));

  /**
   * A decimal from its exact normalized haus literal.
   *
   * @throws NullPointerException if {@code text} is null
   * @throws HausException {@code invalid-number} if {@code text} is not an exact normalized haus
   *     number literal
   */
  public Decimal {
    Objects.requireNonNull(text, "text");
    if (!Numbers.isNormalized(text)) {
      throw HausException.of(
          ErrorCode.INVALID_NUMBER, Quoting.forMessage(text) + " is not a normalized haus Decimal");
    }
  }

  /** This decimal as a {@link Value.Number}, checked against the default number limits. */
  public Value.Number toValue() {
    return Value.number(text);
  }

  /** The normalized literal itself: {@code 19.90}. */
  @Override
  public String toString() {
    return text;
  }
}
