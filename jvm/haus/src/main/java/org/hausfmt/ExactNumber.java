package org.hausfmt;

/**
 * The exact value of a decimal literal ({@code -12.50}, {@code 3e40}), taken apart once: its sign,
 * the place of its first digit that isn't zero, and its significant digits, which stay in the text.
 * Two are compared by reading at most their digits, however far their exponents are apart
 * (spec/rules.md §9.6).
 */
final class ExactNumber implements Comparable<ExactNumber> {
  private final boolean negative;
  private final String text;
  /** The significant digits in the text, a point among them perhaps; none for zero. */
  private final int from;
  private final int to;
  /** The place of the first of them: the number is 0.d₁d₂… × 10^place. */
  private final long place;

  private ExactNumber(boolean negative, String text, int from, int to, long place) {
    this.negative = negative;
    this.text = text;
    this.from = from;
    this.to = to;
    this.place = place;
  }

  /** The value of a decimal literal as haus writes it, normalized or not; no hex. */
  static ExactNumber of(String text) {
    int start = text.startsWith("-") || text.startsWith("+") ? 1 : 0;
    int point = -1;
    int first = -1;
    int last = -1;
    int end = start;
    for (; end < text.length(); end++) {
      char c = text.charAt(end);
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
      return new ExactNumber(false, text, 0, 0, 0);
    }
    long exponent = 0;
    if (end < text.length()) {
      String e = text.substring(end + 1);
      // One beyond 18 digits can't be told from another: no text within the limits has it.
      exponent = e.length() > 18 ? (e.startsWith("-") ? -1L : 1L) << 60 : Long.parseLong(e);
    }
    int whole = point < 0 ? end : point;
    long place = first < whole ? whole - first : whole + 1 - first;
    return new ExactNumber(text.charAt(0) == '-', text, first, last + 1, exponent + place);
  }

  ExactNumber negate() {
    return zero() ? this : new ExactNumber(!negative, text, from, to, place);
  }

  /** The characters of the literal it was read from. */
  int length() {
    return text.length();
  }

  private boolean zero() {
    return to == 0;
  }

  /** How many significant digits it has. */
  private int digits() {
    int point = text.indexOf('.', from);
    return to - from - (point >= 0 && point < to ? 1 : 0);
  }

  /** Whether it has no fraction. */
  boolean whole() {
    return zero() || digits() <= place;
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
      for (int i = from, d = 0; d < place; i++) {
        if (i < to && text.charAt(i) == '.') {
          continue;
        }
        n = Math.addExact(Math.multiplyExact(n, 10L), i < to ? text.charAt(i) - '0' : 0);
        d++;
      }
    } catch (ArithmeticException e) {
      return null;
    }
    return negative ? -n : n;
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
    int i = from;
    int j = o.from;
    while (i < to && j < o.to) {
      char a = text.charAt(i);
      char b = o.text.charAt(j);
      if (a == '.' || b == '.') {
        i += a == '.' ? 1 : 0;
        j += b == '.' ? 1 : 0;
        continue;
      }
      if (a != b) {
        return Character.compare(a, b);
      }
      i++;
      j++;
    }
    // Neither ends in a zero, so the one with more digits is larger.
    return Integer.compare(to - i, o.to - j);
  }

  @Override
  public boolean equals(Object o) {
    return o instanceof ExactNumber n && compareTo(n) == 0;
  }

  @Override
  public int hashCode() {
    int h = Long.hashCode(place) * 31 + sign();
    for (int i = from; i < to; i++) {
      if (text.charAt(i) != '.') {
        h = 31 * h + text.charAt(i);
      }
    }
    return h;
  }

  @Override
  public String toString() {
    return (negative ? "-" : "") + unsigned();
  }
}
