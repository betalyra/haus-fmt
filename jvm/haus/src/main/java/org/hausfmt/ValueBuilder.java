package org.hausfmt;

import java.math.BigDecimal;
import java.math.BigInteger;
import java.util.Arrays;
import java.util.List;
import java.util.Map;
import java.util.Objects;

/**
 * Builds values within limits of its own (spec §7.2), for a program whose readers accept more than
 * the defaults, or less:
 *
 * <pre>{@code
 * ValueBuilder build = new ValueBuilder(Limits.DEFAULT.withMaxTextLength(1 << 28));
 * Value document = build.array(items);
 * }</pre>
 *
 * <p>Its methods are the static methods of {@link Value}, which use the default limits. A container
 * counts the length and the depth of a part whatever limits the part was built with, and checks
 * nothing else about it again. Immutable.
 */
public final class ValueBuilder {
  static final ValueBuilder DEFAULT = new ValueBuilder(Limits.DEFAULT);

  /** The comma and the line break that may follow a value in a file, which its length includes (spec §7.2). */
  private static final int AFTER_VALUE = 2;

  private final Limits lim;

  /** A builder with the limits. */
  public ValueBuilder(Limits limits) {
    this.lim = Objects.requireNonNull(limits, "limits");
  }

  /** See {@link Value#number(String)}. */
  public Value.Number number(String literal) {
    return within(Value.Number.parse(literal, lim));
  }

  /** See {@link Value#number(long)}. */
  public Value.Number number(long n) {
    return within(new Value.Number(Long.toString(n)));
  }

  /** See {@link Value#number(BigInteger)}. */
  public Value.Number number(BigInteger n) {
    checkLength(n);
    return within(new Value.Number(n.toString()));
  }

  /** See {@link Value#number(BigDecimal)}. */
  public Value.Number number(BigDecimal n) {
    checkLength(n.unscaledValue());
    return within(Value.Number.parse(n.toString(), lim));
  }

  /** Refuses an integer far over the number limit before it is converted to decimal. */
  private void checkLength(BigInteger n) {
    HausException e = Numbers.overLimits(n, lim);
    if (e != null) {
      throw e;
    }
  }

  /** {@code n}, within the number limits on its normalized literal (spec §11). */
  private Value.Number within(Value.Number n) {
    HausException e = Numbers.overLimits(n.literal(), lim);
    if (e != null) {
      throw e;
    }
    return checked(n);
  }

  /** See {@link Value#string}. */
  public Value.Text string(String s) {
    boolean plain = Quoting.isPlain(Objects.requireNonNull(s, "value"));
    return checked(new Value.Text(plain ? s : encodable(s, "string"), plain));
  }

  /** See {@link Value#bytes}. */
  public Value.Bytes bytes(byte[] bytes) {
    // Its length is checked before the bytes are copied.
    checked(new Value.Bytes(bytes));
    return new Value.Bytes(bytes.clone());
  }

  /** See {@link Value#array(Value...)}. */
  public Value.Array array(Value... items) {
    return checked(new Value.Array(copyOf(items)));
  }

  /** See {@link Value#array(List)}. */
  public Value.Array array(List<? extends Value> items) {
    return checked(new Value.Array(copyOf(items.toArray(new Value[0]))));
  }

  /** See {@link Value#record(Value.Field...)}. */
  public Value.Record record(Value.Field... fields) {
    return record(Arrays.asList(fields));
  }

  /** See {@link Value#record(List)}. */
  public Value.Record record(List<Value.Field> fields) {
    int n = fields.size();
    String[] keys = new String[n];
    Value[] values = new Value[n];
    for (int i = 0; i < n; i++) {
      Value.Field f = fields.get(i);
      keys[i] = encodable(f.key(), "key");
      values[i] = f.value();
    }
    return checked(Value.Record.withUniqueKeys(keys, values));
  }

  /** See {@link Value#record(Map)}. */
  public Value.Record record(Map<String, ? extends Value> fields) {
    int n = fields.size();
    String[] keys = new String[n];
    Value[] values = new Value[n];
    int i = 0;
    for (Map.Entry<String, ? extends Value> e : fields.entrySet()) {
      keys[i] = encodable(Objects.requireNonNull(e.getKey(), "key"), "key");
      values[i] = Objects.requireNonNull(e.getValue(), "value");
      i++;
    }
    return checked(new Value.Record(keys, values, Keys.of(keys, n)));
  }

  /** See {@link Value#variant(String, Value...)}. */
  public Value.Variant variant(String tag, Value... args) {
    return checked(new Value.Variant(Value.Variant.checkTag(tag), copyOf(args)));
  }

  /** See {@link Value#variant(String, List)}. */
  public Value.Variant variant(String tag, List<? extends Value> args) {
    return checked(new Value.Variant(Value.Variant.checkTag(tag), copyOf(args.toArray(new Value[0]))));
  }

  /** {@code v}, if it is within the depth limit and the text limit. */
  private <V extends Value> V checked(V v) {
    if (v.depth() > lim.maxDepth()) {
      throw HausException.of(ErrorCode.NESTING_TOO_DEEP,
          "a value nested " + v.depth() + " levels deep, deeper than the limit of " + lim.maxDepth());
    }
    HausException e = overText(v, lim);
    if (e != null) {
      throw e;
    }
    return v;
  }

  /** The error of a value that is written out over the text limit (spec §7.2), or null. */
  static HausException overText(Value v, Limits lim) {
    int most = lim.maxTextLength() - AFTER_VALUE;
    return lengthOf(v) <= most ? null : HausException.of(ErrorCode.TEXT_TOO_LONG,
        "a value of more than " + Math.max(0, most)
            + " characters written out, the text limit without the comma and the line break after it");
  }

  /**
   * The characters of the canonical form of a value (spec §7.2), a part that stands in several
   * places counted at each, up to {@link Integer#MAX_VALUE}. A string and a container keep theirs
   * once it is worked out: a race works out the same number twice.
   */
  static int lengthOf(Value v) {
    if (v instanceof Value.Text t) {
      if (t.length == 0) {
        t.length = Quoting.quotedLength(t.value());
      }
      return t.length;
    }
    if (v instanceof Value.Number n) {
      return n.literal().length();
    }
    if (v instanceof Value.Bytes b) {
      return saturated(3 + 2L * b.size());
    }
    if (v instanceof Value.Array a) {
      if (a.length == 0) {
        a.length = saturated(lengthOf(a.unsafeItems()));
      }
      return a.length;
    }
    if (v instanceof Value.Record r) {
      if (r.length == 0) {
        long n = lengthOf(r.unsafeValues()) + r.size();
        for (String key : r.unsafeKeys()) {
          n += r.bareKeys() ? key.length() : Quoting.keyLength(key);
        }
        r.length = saturated(n);
      }
      return r.length;
    }
    Value.Variant x = (Value.Variant) v;
    if (x.length == 0) {
      long payload = x.size() == 0 ? 0 : x.payload() != null ? lengthOf(x.payload()) : lengthOf(x.unsafeArgs());
      x.length = saturated(x.tag().length() + payload);
    }
    return x.length;
  }

  /** {@link #lengthOf} with the line break after it, if that was worked out before; else 0. */
  static int knownLength(Value v) {
    int length = v instanceof Value.Record r ? r.length : v instanceof Value.Array a ? a.length
        : v instanceof Value.Variant x ? x.length : 0;
    return length == 0 || length > Limits.DEFAULT.maxTextLength() ? 0 : length + 1;
  }

  /** The length of values in brackets, with commas between them. */
  private static long lengthOf(Value[] items) {
    long n = 2 + Math.max(0, items.length - 1);
    for (Value v : items) {
      n += lengthOf(v);
    }
    return n;
  }

  private static int saturated(long n) {
    return (int) Math.min(Integer.MAX_VALUE, n);
  }

  /** {@code s}, if it has a UTF-8 form: else {@code cannot-encode}, with no place (spec §11). */
  private static String encodable(String s, String what) {
    if (Quoting.hasLoneSurrogate(s)) {
      throw HausException.of(
          ErrorCode.CANNOT_ENCODE, "a " + what + " with an unpaired surrogate, which has no UTF-8 form");
    }
    return s;
  }

  private static Value[] copyOf(Value[] items) {
    Value[] copy = items.clone();
    for (Value v : copy) {
      Objects.requireNonNull(v, "value");
    }
    return copy;
  }
}
