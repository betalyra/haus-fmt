package org.hausfmt;

/**
 * The resource limits of spec §7, enforced while parsing and when values are built. {@link
 * #DEFAULT} holds the defaults; the {@code with…} methods change one limit:
 *
 * <pre>{@code Limits limits = Limits.DEFAULT.withMaxDepth(64);}</pre>
 *
 * @param maxDepth the deepest nesting of records, arrays and payloads, counted on the text as
 *     written (spec §7). Default 256; 0 for values without nesting only, at most {@link #MAX_SUPPORTED_DEPTH}.
 * @param maxNumberLength the most characters in one number literal, sign, separators and exponent
 *     included. Default 1000. It also limits hex literals to the most hex digits whose value fits
 *     the limit in decimal ({@link #maxHexDigits()}).
 * @param maxExponent the largest absolute exponent of a number. Default 6144.
 * @param maxTextLength the text limit: the most characters (code points) of a text given whole, of
 *     one value of a stream or one line of JSON Lines, of a value built in code as it is written
 *     out (its canonical form, and two more), and of formatted text (spec §7.2, §11). Beyond it:
 *     {@code text-too-long}. Default 16 Mi (16,777,216).
 */
public record Limits(int maxDepth, int maxNumberLength, int maxExponent, int maxTextLength) {

  /**
   * The deepest nesting this binding supports (spec §7.3). The parser, the writers, the checks and
   * the schema codecs recurse once per level of nesting, so the depth limit is bounded to keep
   * them within a thread's stack (256 levels fit in 512 KiB, which the tests check); a larger
   * {@link #maxDepth} is rejected with the code {@code unsupported-depth}. So no value is nested
   * deeper.
   */
  public static final int MAX_SUPPORTED_DEPTH = 256;

  /** The default limits of spec §7. */
  public static final Limits DEFAULT = new Limits(256, 1000, 6144, 16 << 20);

  /**
   * Checks the limits.
   *
   * @throws HausException with the code {@code unsupported-depth} if {@code maxDepth} isn't between
   *     0 and {@link #MAX_SUPPORTED_DEPTH}
   * @throws IllegalArgumentException if another limit isn't positive
   */
  public Limits {
    if (maxDepth < 0 || maxDepth > MAX_SUPPORTED_DEPTH) {
      throw HausException.of(
          ErrorCode.UNSUPPORTED_DEPTH,
          "maxDepth "
              + maxDepth
              + " is outside the supported range, 0 to "
              + MAX_SUPPORTED_DEPTH);
    }
    if (maxNumberLength < 1 || maxExponent < 0 || maxTextLength < 1) {
      throw new IllegalArgumentException("limits must be positive: maxNumberLength " + maxNumberLength
          + ", maxExponent " + maxExponent + ", maxTextLength " + maxTextLength);
    }
  }

  /** These limits with another depth limit. */
  public Limits withMaxDepth(int value) {
    return new Limits(value, maxNumberLength, maxExponent, maxTextLength);
  }

  /** These limits with another number length limit. */
  public Limits withMaxNumberLength(int value) {
    return new Limits(maxDepth, value, maxExponent, maxTextLength);
  }

  /** These limits with another exponent limit. */
  public Limits withMaxExponent(int value) {
    return new Limits(maxDepth, maxNumberLength, value, maxTextLength);
  }

  /** These limits with another text limit. */
  public Limits withMaxTextLength(int value) {
    return new Limits(maxDepth, maxNumberLength, maxExponent, value);
  }

  /**
   * The most hex digits (leading zeros counted, {@code _} not) in one hex literal: the largest h
   * with 16^h ≤ 10^(n−1) for the number limit n, so that every integer's decimal form, sign
   * included, fits in n characters (spec §7). 829 for the default 1000.
   */
  public int maxHexDigits() {
    // 16^h ≤ 10^(n−1) ⇔ h·log10(16) ≤ n−1; the float is corrected at the boundary.
    double log16 = Math.log10(16);
    int h = (int) ((maxNumberLength - 1) / log16);
    while (h > 0 && h * log16 > maxNumberLength - 1 + 1e-9) {
      h--;
    }
    while ((h + 1) * log16 <= maxNumberLength - 1 - 1e-9) {
      h++;
    }
    return h;
  }
}
