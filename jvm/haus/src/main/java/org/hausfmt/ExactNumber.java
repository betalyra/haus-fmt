package org.hausfmt;

import java.nio.charset.StandardCharsets;
import java.util.Arrays;

/**
 * The exact value of a decimal literal ({@code -12.50}, {@code 3e40}), taken apart once: its sign,
 * the place of its first digit that isn't zero, and its significant digits.
 * Two are compared by reading at most their digits, however far their exponents are apart
 * (spec/rules.md §9.6).
 */
final class ExactNumber implements Comparable<ExactNumber> {
  private static final ExactNumber LEAST = of("-9223372036854775808");

  private final boolean negative;
  private final String text;
  /** The significant digits, as characters, from here on, without a point; none for zero. */
  private final byte[] digits;
  private final int from;
  private final int to;
  /** The place of the first of them: the number is 0.d₁d₂… × 10^place. */
  private final long place;

  private ExactNumber(boolean negative, String text, byte[] digits, int from, int to, long place) {
    this.negative = negative;
    this.text = text;
    this.digits = digits;
    this.from = from;
    this.to = to;
    this.place = place;
  }

  /** The value of a decimal literal as haus writes it, normalized or not; no hex. */
  static ExactNumber of(String text) {
    byte[] digits = text.getBytes(StandardCharsets.ISO_8859_1);
    int start = text.startsWith("-") || text.startsWith("+") ? 1 : 0;
    int point = -1;
    int first = -1;
    int last = -1;
    int end = start;
    for (; end < digits.length; end++) {
      byte c = digits[end];
      if (c == 'e' || c == 'E') {
        break;
      }
      if (c == '.') {
        point = end;
      } else if (c != '0') {
        first = first < 0 ? end : first;
        last = end;
      }
    }
    if (first < 0) {
      return new ExactNumber(false, text, digits, 0, 0, 0);
    }
    long exponent = 0;
    if (end < text.length()) {
      String e = text.substring(end + 1);
      // One beyond 18 digits can't be told from another: no text within the limits has it.
      exponent = e.length() > 18 ? (e.startsWith("-") ? -1L : 1L) << 60 : Long.parseLong(e);
    }
    int whole = point < 0 ? end : point;
    long place = first < whole ? whole - first : whole + 1 - first;
    if (first < point && point < last) {
      System.arraycopy(digits, point + 1, digits, point, last - point); // over the point
      last--;
    }
    return new ExactNumber(text.charAt(0) == '-', text, digits, first, last + 1, exponent + place);
  }

  ExactNumber negate() {
    return zero() ? this : new ExactNumber(!negative, text, digits, from, to, place);
  }

  /** The characters of the literal it was read from. */
  int length() {
    return text.length();
  }

  private boolean zero() {
    return to == 0;
  }

  /** Whether it has no fraction. */
  boolean whole() {
    return zero() || to - from <= place;
  }

  /** Its value, if it is a whole number whose digits, without the sign, fit 64 bits; else null. */
  Long asLong() {
    if (zero()) {
      return 0L;
    }
    if (!whole() || place > 19) {
      return null;
    }
    long n = 0;
    try {
      for (int i = 0; i < place; i++) {
        n = Math.addExact(Math.multiplyExact(n, 10L), from + i < to ? digits[from + i] - '0' : 0);
      }
    } catch (ArithmeticException e) {
      return null;
    }
    return negative ? -n : n;
  }

  /** Its value as an element of a set of integers, if it has 64 bits: also -2^63, whose digits don't fit (§6.5); else null. */
  Long asElement() {
    return negative && compareTo(LEAST) == 0 ? Long.valueOf(Long.MIN_VALUE) : asLong();
  }

  double asDouble() {
    double d = Double.parseDouble(unsigned());
    return negative ? -d : d;
  }

  private String unsigned() {
    return text.startsWith("-") ? text.substring(1) : text;
  }

  @Override
  public int compareTo(ExactNumber o) {
    int sign = sign();
    if (sign != o.sign()) {
      return Integer.compare(sign, o.sign());
    }
    return sign >= 0 ? magnitude(o) : -magnitude(o);
  }

  private int sign() {
    return zero() ? 0 : negative ? -1 : 1;
  }

  private int magnitude(ExactNumber o) {
    if (place != o.place) {
      return Long.compare(place, o.place);
    }
    // Neither ends in a zero, so of two that start alike the one with more digits is larger.
    return Arrays.compare(digits, from, to, o.digits, o.from, o.to);
  }

  @Override
  public boolean equals(Object o) {
    return o instanceof ExactNumber n && compareTo(n) == 0;
  }

  @Override
  public int hashCode() {
    int h = Long.hashCode(place) * 31 + sign();
    for (int i = from; i < to; i++) {
      h = 31 * h + digits[i];
    }
    return h;
  }

  @Override
  public String toString() {
    return (negative ? "-" : "") + unsigned();
  }
}
