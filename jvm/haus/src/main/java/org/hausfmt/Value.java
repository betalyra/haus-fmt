package org.hausfmt;

import java.math.BigDecimal;
import java.math.BigInteger;
import java.util.AbstractList;
import java.util.Arrays;
import java.util.Collections;
import java.util.Iterator;
import java.util.LinkedHashMap;
import java.util.List;
import java.util.Map;
import java.util.Objects;

/**
 * A haus value (spec §1): a {@link Number}, {@link Text}, {@link Bytes}, {@link Array}, {@link
 * Record} or {@link Variant}. The set is closed. A {@link Secret} is the one more kind a decoder
 * applying a schema gives: the hidden value of a {@code Secret} type, which is no haus value, so
 * that the writers, the canonical form and the hash refuse it ({@code cannot-encode}) unless a
 * writer is told to reveal secrets ({@link FormatOptions#revealSecrets}); its {@code toString} is
 * redacted.
 *
 * <p>{@code equals} is haus equality (spec §2): numbers by their normalized literals, strings by
 * code points, records by their sets of keys whatever the order, {@code Tag { … }} and {@code
 * Tag({ … })} alike. {@code toString} is the value in the compact layout, on one line.
 *
 * <p><b>Values are checked when they are built</b> (spec §7, §11), with the static methods,
 * {@code Value.record(Value.field("id", Value.number(7)))}, or read by {@link Haus#parse}. Building
 * is the one step that can fail: the constructors check what they are given and apply the default
 * limits of §7 ({@code number-too-long}, {@code exponent-too-large} on the normalized literal,
 * {@code string-too-long}, {@code key-too-long}, {@code tag-too-long}, {@code nesting-too-deep}
 * past 256 levels, {@code too-many-nodes} for a value written as more than 64 Mi values, its parts
 * shared). Each container records its depth and its size. A parsed value is within the limits it
 * was read with, and isn't checked against the node limit, which it can't break; a container built
 * from parsed parts counts their depth and size, and doesn't check their lengths again.
 *
 * <p><b>Values are immutable</b>: every kind is a final class whose parts are kept in arrays no
 * one else holds, and whose lists are unmodifiable. So no code can change a value after it is
 * built, and the safety net of spec §11 for changed values ({@code value-changed}) is not needed:
 * the writers, {@link Haus#canonical canonical}, {@link Haus#hash hash}, {@code equals} and {@link
 * Haus#compare compare} are total, with no error for a value that exists. {@code hashCode} is
 * computed once per container, without recursion; {@code toString} writes containers deeper than
 * {@link Limits#MAX_SUPPORTED_DEPTH} as {@code …}.
 */
public sealed interface Value
    permits Value.Number, Value.Text, Value.Bytes, Value.Array, Value.Record, Value.Variant, Value.Secret {

  /**
   * The six kinds of value, and {@link #SECRET}: no kind of the format, but the hidden value of a
   * {@code Secret} type that a decoder applying a schema gives ({@link Secret}).
   */
  enum Kind {
    NUMBER,
    STRING,
    BYTES,
    ARRAY,
    RECORD,
    VARIANT,
    SECRET
  }

  /** Which kind this value is. */
  Kind kind();

  /**
   * How deeply the value nests records, arrays and payloads, as spec §7 counts it for values: a
   * record payload, {@code Tag { … }}, is one level, an empty container too, a number or string
   * none.
   */
  int depth();

  /** The canonical form of the value (spec §12); see {@link Haus#canonical}. */
  default String canonical() {
    return Haus.canonical(this);
  }

  /** The SHA-256 digest of the value's canonical form, 64 lowercase hex digits (spec §12); see {@link Haus#hash}. */
  default String hash() {
    return Haus.hash(this);
  }

  // ── Building values ──

  /**
   * The number written {@code literal} in any spelling: {@code "19.90"}, {@code "0xFF"}, {@code
   * "1_000"}, {@code "1E+05"} (spec §3), normalized as the parser does ({@code 255} for {@code
   * "0xFF"}). The default number limits apply to the normalized literal (spec §11): {@code 0x}
   * and 840 {@code f}s is {@code number-too-long}, 600 digits with separators are not.
   *
   * @throws HausException if it isn't a number literal ({@code invalid-number}), or is beyond the
   *     number limits ({@code number-too-long}, {@code exponent-too-large})
   */
  static Number number(String literal) {
    return withinNumberLimits(Number.parse(literal));
  }

  /** The integer {@code n}. */
  static Number number(long n) {
    return new Number(Long.toString(n));
  }

  /**
   * The integer {@code n}.
   *
   * @throws HausException {@code number-too-long} for more than the default number limit
   */
  static Number number(BigInteger n) {
    checkLength(n);
    return withinNumberLimits(new Number(n.toString()));
  }

  /**
   * The exact decimal {@code n}, scale included: {@code 19.90} stays {@code 19.90}.
   *
   * @throws HausException {@code number-too-long} or {@code exponent-too-large} beyond the default
   *     number limits
   */
  static Number number(BigDecimal n) {
    checkLength(n.unscaledValue());
    return withinNumberLimits(Number.parse(n.toString()));
  }

  /** Refuses an integer far over the default number limit before it is converted to decimal. */
  private static void checkLength(BigInteger n) {
    HausException e = Numbers.overLimits(n, Limits.DEFAULT);
    if (e != null) {
      throw e;
    }
  }

  /** {@code n}, within the default number limits on its normalized literal (spec §11). */
  private static Number withinNumberLimits(Number n) {
    HausException e = Numbers.overLimits(n.literal(), Limits.DEFAULT);
    if (e != null) {
      throw e;
    }
    return n;
  }

  /**
   * A container built in code, within the default depth and node limits (spec §7, §11): {@code
   * nesting-too-deep} deeper than 256 levels (a record payload counting one), {@code
   * too-many-nodes} for one written as more than 64 Mi values (its parts shared many times).
   */
  private static <V extends Value> V built(V v) {
    if (v.depth() > Limits.DEFAULT.maxDepth()) {
      throw HausException.of(ErrorCode.NESTING_TOO_DEEP,
          "a value nested " + v.depth() + " levels deep, deeper than the limit of " + Limits.DEFAULT.maxDepth());
    }
    if (sizeOf(v) > Limits.DEFAULT.maxNodes()) {
      throw HausException.of(ErrorCode.TOO_MANY_NODES, "the value writes more than " + Limits.DEFAULT.maxNodes()
          + " values, the node limit: its parts share one another");
    }
    return v;
  }

  /** A string, key or tag within the default string limit, in code points (spec §7). */
  private static String withinLength(String s, ErrorCode code, String what) {
    int max = Limits.DEFAULT.maxStringLength();
    if (s.length() > max && s.codePointCount(0, s.length()) > max) {
      throw HausException.of(code, "a " + what + " of " + s.codePointCount(0, s.length())
          + " characters, more than the limit of " + max);
    }
    return s;
  }

  /**
   * The size of a value (spec §7, "Size"): the values it is written as, itself and every element,
   * field value and argument at any depth, each as often as it is written. Counted up to {@link
   * #MAX_SIZE}.
   */
  static long sizeOf(Value v) {
    if (v instanceof Array a) {
      return a.size;
    }
    if (v instanceof Record r) {
      return r.size;
    }
    if (v instanceof Variant x) {
      return x.size;
    }
    return 1;
  }

  /** Where sizes stop being counted: far above any node limit. */
  long MAX_SIZE = 1L << 60;

  /** The size of a container of {@code items}: one more than theirs, up to {@link #MAX_SIZE}. */
  private static long containerSize(Value[] items) {
    long n = 1;
    for (Value v : items) {
      n = Math.min(MAX_SIZE, n + sizeOf(v));
    }
    return n;
  }

  /**
   * The float {@code f} as the schema type {@code Float64} writes it (spec §15): a number in its
   * one spelling (the fewest digits that read back to {@code f}), or the tag {@code NaN}, {@code
   * Infinity} or {@code NegInfinity}.
   */
  static Value float64(double f) {
    return floatValue(f, false);
  }

  /** The float {@code f} as the schema type {@code Float32} writes it; see {@link #float64}. */
  static Value float32(float f) {
    return floatValue(f, true);
  }

  private static Value floatValue(double f, boolean float32) {
    if (Double.isNaN(f)) {
      return new Variant("NaN", new Value[0]);
    }
    if (Double.isInfinite(f)) {
      return new Variant(f > 0 ? "Infinity" : "NegInfinity", new Value[0]);
    }
    return new Number(SchemaFloats.format(f, float32));
  }

  /**
   * The string {@code s}.
   *
   * @throws HausException with the code {@code cannot-encode} if {@code s} has an unpaired
   *     surrogate, which has no UTF-8 form (spec §11)
   */
  static Text string(String s) {
    return new Text(withinLength(encodable(Objects.requireNonNull(s, "value"), "string"), ErrorCode.STRING_TOO_LONG, "string"));
  }

  /** {@code s}, if it has a UTF-8 form: else {@code cannot-encode}, with no place (spec §11). */
  private static String encodable(String s, String what) {
    if (Quoting.hasLoneSurrogate(s)) {
      throw HausException.of(
          ErrorCode.CANNOT_ENCODE, "a " + what + " with an unpaired surrogate, which has no UTF-8 form");
    }
    return s;
  }

  /**
   * The byte string holding a copy of {@code bytes}.
   *
   * @throws HausException {@code string-too-long} for more bytes than the default string limit
   *     holds, at two characters each
   */
  static Bytes bytes(byte[] bytes) {
    if (2L * bytes.length > Limits.DEFAULT.maxStringLength()) {
      throw HausException.of(ErrorCode.STRING_TOO_LONG, "a byte string of " + bytes.length
          + " bytes, more than the limit of " + Limits.DEFAULT.maxStringLength() + " characters");
    }
    return new Bytes(bytes.clone());
  }

  /**
   * The array of {@code items}.
   *
   * @throws HausException {@code nesting-too-deep} or {@code too-many-nodes} beyond the default
   *     limits (spec §7)
   */
  static Array array(Value... items) {
    return built(new Array(copyOf(items)));
  }

  /** The array of {@code items}. See {@link #array(Value...)}. */
  static Array array(List<? extends Value> items) {
    return built(new Array(copyOf(items.toArray(new Value[0]))));
  }

  /** A field of a record. */
  static Field field(String key, Value value) {
    return new Field(key, value);
  }

  /**
   * The record of {@code fields}, in order.
   *
   * @throws HausException with the code {@code duplicate-key} if two fields have the same key, or
   *     {@code cannot-encode} if a key has an unpaired surrogate
   */
  static Record record(Field... fields) {
    return record(Arrays.asList(fields));
  }

  /**
   * The record of {@code fields}, in order.
   *
   * @throws HausException with the code {@code duplicate-key} if two fields have the same key,
   *     {@code cannot-encode} if a key has an unpaired surrogate, {@code key-too-long}, {@code
   *     nesting-too-deep} or {@code too-many-nodes} beyond the default limits
   */
  static Record record(List<Field> fields) {
    int n = fields.size();
    String[] keys = new String[n];
    Value[] values = new Value[n];
    for (int i = 0; i < n; i++) {
      Field f = fields.get(i);
      keys[i] = withinLength(encodable(f.key(), "key"), ErrorCode.KEY_TOO_LONG, "key");
      values[i] = f.value();
    }
    return built(Record.withUniqueKeys(keys, values));
  }

  /**
   * The record of the entries of {@code fields}, in its order.
   *
   * @throws HausException with the code {@code cannot-encode} if a key has an unpaired surrogate,
   *     or a limit's code beyond the default limits; see {@link #record(List)}
   */
  static Record record(Map<String, ? extends Value> fields) {
    int n = fields.size();
    String[] keys = new String[n];
    Value[] values = new Value[n];
    int i = 0;
    for (Map.Entry<String, ? extends Value> e : fields.entrySet()) {
      keys[i] = withinLength(encodable(Objects.requireNonNull(e.getKey(), "key"), "key"), ErrorCode.KEY_TOO_LONG, "key");
      values[i] = Objects.requireNonNull(e.getValue(), "value");
      i++;
    }
    return built(new Record(keys, values, Keys.of(keys, n)));
  }

  /**
   * The variant {@code tag} with the arguments {@code args}: {@code None}, {@code Some(1)}, or
   * {@code Circle { r: 1 }} as a tag with one record argument.
   *
   * @throws HausException with the code {@code invalid-tag} if the tag isn't {@code
   *     [A-Z][A-Za-z0-9_]*}, {@code tag-too-long}, {@code nesting-too-deep} or {@code
   *     too-many-nodes} beyond the default limits
   */
  static Variant variant(String tag, Value... args) {
    return built(new Variant(withinLength(Variant.checkTag(tag), ErrorCode.TAG_TOO_LONG, "tag"), copyOf(args)));
  }

  /** The variant {@code tag} with the arguments {@code args}. See {@link #variant(String, Value...)}. */
  static Variant variant(String tag, List<? extends Value> args) {
    return built(new Variant(withinLength(Variant.checkTag(tag), ErrorCode.TAG_TOO_LONG, "tag"),
        copyOf(args.toArray(new Value[0]))));
  }

  /** The tag {@code True} or {@code False} of the prelude's {@code Bool}. */
  static Variant bool(boolean b) {
    return b ? Variant.TRUE : Variant.FALSE;
  }

  private static Value[] copyOf(Value[] items) {
    Value[] copy = items.clone();
    for (Value v : copy) {
      Objects.requireNonNull(v, "value");
    }
    return copy;
  }

  /** The depth of a container of {@code items}: one more than its deepest item. */
  private static int containerDepth(Value[] items) {
    int deepest = 0;
    for (Value v : items) {
      deepest = Math.max(deepest, v.depth());
    }
    return deepest + 1;
  }

  /** The hash code of a value whose containers below have theirs: a container's stored one. */
  private static int storedHash(Value v) {
    if (v instanceof Array a) {
      return a.hash;
    }
    if (v instanceof Record r) {
      return r.hash;
    }
    if (v instanceof Variant x) {
      return x.hash;
    }
    return v.hashCode();
  }

  /** The children of a container; empty for the other kinds. */
  private static Value[] children(Value v) {
    if (v instanceof Array a) {
      return a.unsafeItems();
    }
    if (v instanceof Record r) {
      return r.unsafeValues();
    }
    if (v instanceof Variant x) {
      return x.unsafeArgs();
    }
    return new Value[0];
  }

  /**
   * The hash code of a container whose children's hash codes are known: {@code Arrays.hashCode}
   * of an array's items, the sum of {@code key.hashCode() ^ value.hashCode()} over a record's
   * fields (whatever their order), {@code 31 * tag.hashCode()} plus the arguments' {@code
   * Arrays.hashCode} for a variant. 0 is taken as 1, so that 0 can mean "not computed yet".
   */
  private static int combine(Value v) {
    int h;
    if (v instanceof Record r) {
      h = 0;
      String[] keys = r.unsafeKeys();
      Value[] values = r.unsafeValues();
      for (int i = 0; i < keys.length; i++) {
        h += keys[i].hashCode() ^ storedHash(values[i]);
      }
    } else {
      h = 1;
      for (Value c : children(v)) {
        h = 31 * h + storedHash(c);
      }
      if (v instanceof Variant x) {
        h += 31 * x.tag().hashCode();
      }
    }
    return h == 0 ? 1 : h;
  }

  /**
   * The hash code of a container (spec §7, "host hooks"): computed once, from the children's, which
   * are computed first, with a stack on the heap instead of recursion, so that a value built in
   * code of any depth has one. It is kept in the container, as {@link String} keeps its own: a
   * race computes the same number twice.
   */
  private static int hashOf(Value root) {
    java.util.ArrayDeque<Value> stack = new java.util.ArrayDeque<>();
    stack.push(root);
    while (!stack.isEmpty()) {
      Value top = stack.peek();
      if (storedHash(top) != 0) {
        stack.pop();
        continue;
      }
      boolean ready = true;
      for (Value c : children(top)) {
        boolean container = c instanceof Array || c instanceof Record || c instanceof Variant;
        if (container && storedHash(c) == 0) {
          stack.push(c);
          ready = false;
        }
      }
      if (ready) {
        stack.pop();
        int h = combine(top);
        if (top instanceof Array a) {
          a.hash = h;
        } else if (top instanceof Record r) {
          r.hash = h;
        } else {
          ((Variant) top).hash = h;
        }
      }
    }
    return storedHash(root);
  }

  // ── The kinds ──

  /**
   * An exact decimal number (spec §3), kept as its normalized literal (spec §2): digit separators
   * removed, the exponent written {@code e} and its value, hex and binary literals in decimal.
   * Scale and notation are part of the value: {@code 1.0} and {@code 1} are different numbers, and
   * so are {@code 1e2} and {@code 100}.
   */
  final class Number implements Value {
    private final String literal;

    /** A number from its normalized literal. */
    Number(String literal) {
      this.literal = literal;
    }

    static Number parse(String literal) {
      byte[] bytes = Source.utf8(literal);
      try {
        Numbers.Scanned n = Numbers.scan(bytes, 0, bytes.length, null);
        if (n.end() != bytes.length) {
          throw new SyntaxError(
              n.end(), ErrorCode.INVALID_NUMBER, "not a number literal: " + Quoting.forMessage(literal));
        }
        return new Number(n.literal());
      } catch (SyntaxError e) {
        throw HausException.of(e.code, e.reason);
      }
    }

    @Override
    public Kind kind() {
      return Kind.NUMBER;
    }

    @Override
    public int depth() {
      return 0;
    }

    /** The normalized literal, as in the canonical form: {@code 255}, {@code 19.90}, {@code -0}, {@code 1e5}. */
    public String literal() {
      return literal;
    }

    /**
     * Whether the literal has neither a fraction nor an exponent. {@code 1e2} and {@code 1.0} are
     * not integers in this sense: notation is part of a haus number (spec §2).
     */
    public boolean isInteger() {
      return literal.indexOf('.') < 0 && literal.indexOf('e') < 0;
    }

    /**
     * The nearest double (ties to even), rounded directly from the exact decimal; {@code -0} is
     * negative zero, and a number too large for a double is infinite.
     */
    public double toDouble() {
      return Double.parseDouble(literal);
    }

    /** The exact value; {@code -0} is zero. */
    public BigDecimal toBigDecimal() {
      return new BigDecimal(literal);
    }

    /**
     * The value as an integer.
     *
     * @throws ArithmeticException if the number isn't an integer by its spelling ({@link
     *     #isInteger})
     */
    public BigInteger toBigInteger() {
      if (!isInteger()) {
        throw new ArithmeticException(literal + " is not an integer");
      }
      return new BigInteger(literal);
    }

    @Override
    public boolean equals(Object o) {
      return o instanceof Number && ((Number) o).literal.equals(literal);
    }

    @Override
    public int hashCode() {
      return literal.hashCode();
    }

    @Override
    public String toString() {
      return literal;
    }
  }

  /**
   * A string: a sequence of Unicode code points. {@link Value#string} rejects a string with an
   * unpaired surrogate ({@code cannot-encode}): it has no UTF-8 form.
   */
  final class Text implements Value {
    private final String value;

    Text(String value) {
      this.value = Objects.requireNonNull(value, "value");
    }

    @Override
    public Kind kind() {
      return Kind.STRING;
    }

    @Override
    public int depth() {
      return 0;
    }

    /** The string. */
    public String value() {
      return value;
    }

    @Override
    public boolean equals(Object o) {
      return o instanceof Text && ((Text) o).value.equals(value);
    }

    @Override
    public int hashCode() {
      return value.hashCode();
    }

    @Override
    public String toString() {
      StringBuilder b = new StringBuilder();
      Quoting.appendQuoted(b, value);
      return b.toString();
    }
  }

  /** A byte string, written {@code x"0b34ff"}. */
  final class Bytes implements Value {
    private final byte[] bytes;

    /** A byte string that keeps {@code bytes}, which nothing else changes. */
    Bytes(byte[] bytes) {
      this.bytes = bytes;
    }

    @Override
    public Kind kind() {
      return Kind.BYTES;
    }

    @Override
    public int depth() {
      return 0;
    }

    /** A copy of the bytes. */
    public byte[] toByteArray() {
      return bytes.clone();
    }

    /** The number of bytes. */
    public int size() {
      return bytes.length;
    }

    /** The byte at {@code i}. */
    public byte get(int i) {
      return bytes[i];
    }

    /** The bytes as lowercase hex, two digits per byte. */
    public String hex() {
      StringBuilder b = new StringBuilder(2 * bytes.length);
      WriteCheck.appendHex(b, bytes);
      return b.toString();
    }

    byte[] unsafeBytes() {
      return bytes;
    }

    @Override
    public boolean equals(Object o) {
      return o instanceof Bytes && Arrays.equals(((Bytes) o).bytes, bytes);
    }

    @Override
    public int hashCode() {
      return Arrays.hashCode(bytes);
    }

    @Override
    public String toString() {
      return "x\"" + hex() + "\"";
    }
  }

  /** An ordered sequence of values. */
  final class Array implements Value, Iterable<Value> {
    private final Value[] items;
    private final int depth;
    final long size;
    /** The hash code, once computed; 0 before. */
    int hash;

    /** An array that keeps {@code items}, which nothing else changes. */
    Array(Value[] items) {
      this(items, containerDepth(items));
    }

    /** {@link #Array(Value[])} of a depth known already: one more than its deepest item's. */
    Array(Value[] items, int depth) {
      this.items = items;
      this.depth = depth;
      this.size = containerSize(items);
    }

    @Override
    public Kind kind() {
      return Kind.ARRAY;
    }

    @Override
    public int depth() {
      return depth;
    }

    /** The items, as an unmodifiable list. */
    public List<Value> items() {
      return listOf(items);
    }

    /** The number of items. */
    public int size() {
      return items.length;
    }

    /** The item at {@code i}. */
    public Value get(int i) {
      return items[i];
    }

    @Override
    public Iterator<Value> iterator() {
      return items().iterator();
    }

    Value[] unsafeItems() {
      return items;
    }

    @Override
    public boolean equals(Object o) {
      return o instanceof Array && Canonical.equal(this, (Array) o);
    }

    @Override
    public int hashCode() {
      int h = hash;
      return h != 0 ? h : hashOf(this);
    }

    @Override
    public String toString() {
      return LineWriter.toText(this);
    }
  }

  /** One field of a {@link Record}: a key and its value. */
  record Field(String key, Value value) {
    /** A field; neither may be null. */
    public Field {
      Objects.requireNonNull(key, "key");
      Objects.requireNonNull(value, "value");
    }
  }

  /**
   * A set of fields with distinct string keys, in the order they were written. The order is kept
   * for writing, but doesn't take part in equality (spec §2).
   */
  final class Record implements Value, Iterable<Field> {
    private final String[] keys;
    private final Value[] values;
    /** The fields by key, for records of {@link Keys#FEW} fields or more; null for smaller ones. */
    private final Keys index;
    private final int depth;
    final long size;
    /**
     * Whether every key is known to be an identifier, written bare (the parser read each as one);
     * false where that isn't known, and each key is looked at when it is written.
     */
    private final boolean bareKeys;
    /** The hash code, once computed; 0 before. */
    int hash;

    /** A record that keeps its arrays, whose keys are distinct and which nothing else changes. */
    Record(String[] keys, Value[] values, Keys index) {
      this(keys, values, index, false);
    }

    /** {@link #Record(String[], Value[], Keys)}, and whether every key is known to be an identifier. */
    Record(String[] keys, Value[] values, Keys index, boolean bareKeys) {
      this(keys, values, index, bareKeys, containerDepth(values));
    }

    /** {@link #Record(String[], Value[], Keys, boolean)} of a depth known already: one more than its deepest value's. */
    Record(String[] keys, Value[] values, Keys index, boolean bareKeys, int depth) {
      this.keys = keys;
      this.values = values;
      this.index = index;
      this.depth = depth;
      this.size = containerSize(values);
      this.bareKeys = bareKeys;
    }

    /** Whether every key is known to be an identifier, which is written bare. */
    boolean bareKeys() {
      return bareKeys;
    }

    /** The index of the keys, or null for a small record. */
    Keys index() {
      return index;
    }

    /** A record of fields whose keys are checked to be distinct. */
    static Record withUniqueKeys(String[] keys, Value[] values) {
      int n = keys.length;
      Keys index = n < Keys.FEW ? null : new Keys(n);
      for (int i = 0; i < n; i++) {
        Objects.requireNonNull(keys[i], "key");
        Objects.requireNonNull(values[i], "value");
        boolean repeated = index != null ? !index.add(keys[i], i) : Keys.find(keys, 0, i, keys[i]) >= 0;
        if (repeated) {
          throw HausException.of(ErrorCode.DUPLICATE_KEY, "duplicate key " + Quoting.forMessage(keys[i]));
        }
      }
      return new Record(keys, values, index);
    }

    @Override
    public Kind kind() {
      return Kind.RECORD;
    }

    @Override
    public int depth() {
      return depth;
    }

    /** The number of fields. */
    public int size() {
      return keys.length;
    }

    /** Whether the record has a field with the key. */
    public boolean containsKey(String key) {
      return placeOf(key) >= 0;
    }

    /** The value of the field with the key, or null if there is none. */
    public Value get(String key) {
      int i = placeOf(key);
      return i < 0 ? null : values[i];
    }

    private int placeOf(String key) {
      return index != null ? index.placeOf(key) : Keys.find(keys, 0, keys.length, key);
    }

    /** The key of the field at {@code i}, in order. */
    public String keyAt(int i) {
      return keys[i];
    }

    /** The value of the field at {@code i}, in order. */
    public Value valueAt(int i) {
      return values[i];
    }

    /** The keys, in order, as an unmodifiable list. */
    public List<String> keys() {
      return listOf(keys);
    }

    /** The fields, in order, as an unmodifiable list. */
    public List<Field> fields() {
      return new AbstractList<>() {
        @Override
        public Field get(int i) {
          return new Field(keys[i], values[i]);
        }

        @Override
        public int size() {
          return keys.length;
        }
      };
    }

    /** The fields as an unmodifiable map, in order. */
    public Map<String, Value> toMap() {
      Map<String, Value> map = new LinkedHashMap<>();
      for (int i = 0; i < keys.length; i++) {
        map.put(keys[i], values[i]);
      }
      return Collections.unmodifiableMap(map);
    }

    @Override
    public Iterator<Field> iterator() {
      return fields().iterator();
    }

    String[] unsafeKeys() {
      return keys;
    }

    Value[] unsafeValues() {
      return values;
    }

    @Override
    public boolean equals(Object o) {
      return o instanceof Record && Canonical.equal(this, (Record) o);
    }

    @Override
    public int hashCode() {
      int h = hash;
      return h != 0 ? h : hashOf(this);
    }

    @Override
    public String toString() {
      return LineWriter.toText(this);
    }
  }

  /**
   * A tag with zero or more argument values: {@code None}, {@code Some(1)}, {@code Circle { r: 1
   * }}. A record payload, {@code Tag { … }}, is one record argument.
   */
  final class Variant implements Value {
    static final Variant TRUE = new Variant("True", new Value[0]);
    static final Variant FALSE = new Variant("False", new Value[0]);
    static final Variant NONE = new Variant("None", new Value[0]);

    private final String tag;
    private final Value[] args;
    private final int depth;
    final long size;
    /** The hash code, once computed; 0 before. */
    int hash;

    /** A variant that keeps {@code args}, which nothing else changes; the tag is valid. */
    Variant(String tag, Value[] args) {
      this(tag, args, depthOf(args));
    }

    /** {@link #Variant(String, Value[])} of a depth known already. */
    Variant(String tag, Value[] args, int depth) {
      this.tag = tag;
      this.args = args;
      this.depth = depth;
      this.size = containerSize(args);
    }

    private static int depthOf(Value[] args) {
      if (args.length == 0) {
        return 0;
      }
      if (args.length == 1 && args[0] instanceof Record) {
        return args[0].depth(); // Tag { … }: the record is the payload's one level
      }
      return containerDepth(args);
    }

    static String checkTag(String tag) {
      if (!Scan.isTag(tag)) {
        throw HausException.of(
            ErrorCode.INVALID_TAG, "the tag " + Quoting.forMessage(tag) + " isn't [A-Z][A-Za-z0-9_]*");
      }
      return tag;
    }

    @Override
    public Kind kind() {
      return Kind.VARIANT;
    }

    @Override
    public int depth() {
      return depth;
    }

    /** The tag. */
    public String tag() {
      return tag;
    }

    /** The arguments, as an unmodifiable list: empty for a tag without payload. */
    public List<Value> args() {
      return listOf(args);
    }

    /** The number of arguments. */
    public int size() {
      return args.length;
    }

    /** The argument at {@code i}. */
    public Value get(int i) {
      return args[i];
    }

    /** The record of a record payload, {@code Tag { … }}, or null if the payload is no one record. */
    public Record payload() {
      return args.length == 1 && args[0] instanceof Record ? (Record) args[0] : null;
    }

    Value[] unsafeArgs() {
      return args;
    }

    @Override
    public boolean equals(Object o) {
      return o instanceof Variant && Canonical.equal(this, (Variant) o);
    }

    @Override
    public int hashCode() {
      int h = hash;
      return h != 0 ? h : hashOf(this);
    }

    @Override
    public String toString() {
      return LineWriter.toText(this);
    }
  }

  /**
   * The value of a {@code Secret} type, hidden (spec §15): what {@link SchemaType#decode} gives
   * for a secret, never the parser. {@code toString} is {@code <redacted>}, also inside the
   * {@code toString} of the values that hold it, and {@link #reveal} gives the value out. The
   * writers that don't apply its schema ({@link Haus#write}, {@link Haus#canonical}, {@link
   * Haus#hash}, self-describing JSON) refuse it with {@code cannot-encode}, without showing it,
   * and it is equal to no value but itself. {@link SchemaType#encode} writes it in full, so that
   * decoding and encoding again keeps it.
   */
  final class Secret implements Value {
    private final Value value;

    /** A secret hiding {@code value}. */
    Secret(Value value) {
      this.value = value;
    }

    /** The hidden value. */
    public Value reveal() {
      return value;
    }

    @Override
    public Kind kind() {
      return Kind.SECRET;
    }

    @Override
    public int depth() {
      return value.depth();
    }

    @Override
    public String toString() {
      return "<redacted>";
    }
  }

  private static <T> List<T> listOf(T[] items) {
    return Collections.unmodifiableList(Arrays.asList(items));
  }
}
