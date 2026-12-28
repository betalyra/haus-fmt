package org.hausfmt;

import java.math.BigInteger;
import java.util.ArrayList;
import java.util.Arrays;
import java.util.Base64;
import java.util.List;
import org.hausfmt.SchemaTypes.CaseType;
import org.hausfmt.SchemaTypes.FieldType;
import org.hausfmt.SchemaTypes.Kind;
import org.hausfmt.SchemaTypes.Payload;
import org.hausfmt.SchemaTypes.RecordType;
import org.hausfmt.SchemaTypes.Typ;
import org.hausfmt.SchemaTypes.VariantType;

/**
 * Decodes (or, encoding, checks) one value with a type (spec §15). The result is a haus value: the
 * one an encoder writes back, with floats in their one spelling, integers in decimal ({@code -0}
 * as {@code 0}), and the fields an open record ignores left out. Parts the type keeps as they are
 * are the input's own values, not copies.
 *
 * <p>Reading schema-based JSON (§16.3) is the same walk over the JSON read as the import reads it
 * (§16.1), so that every rule of decoding, the work budget and codecs apply alike.
 *
 * <p>The walk recurses once per level of the value, at most {@link Limits#MAX_SUPPORTED_DEPTH}
 * levels, and a few frames per level of JSON.
 */
final class Decoder {
  /**
   * The most steps of a decode for each value and for each character of its strings, numbers and
   * tags, and hex digit of its bytes (spec §15, "The cost of decoding"). A character is a UTF-16
   * unit here, in the steps and in what they allow.
   */
  private static final int STEPS_PER_VALUE = 101;

  private static final int STEPS_PER_CHARACTER = 65;

  /** Why encoding refuses a secret (spec §15): nothing of what was given, which may be the secret itself. */
  static final String SECRET_REFUSED = "a Secret is written only with revealSecrets (spec §15)";

  static final Value NONE = Value.Variant.NONE;
  private static final Value NAN = new Value.Variant("NaN", new Value[0]);
  private static final Value INFINITY = new Value.Variant("Infinity", new Value[0]);
  private static final Value NEG_INFINITY = new Value.Variant("NegInfinity", new Value[0]);
  private static final Value ZERO = new Value.Number("0");

  private final Limits lim;
  private final boolean encoding;
  /** Encoding: whether a {@code Secret} is written in full (spec §15, "Encoding a secret"); else cannot-encode. */
  private boolean reveal;
  private final boolean reading; // the value is JSON read as by the import: schema-based JSON (§16.3)
  private final Codecs codecs;
  /** Whether a scalar may be decoded without a step into it, see {@link #kept}. */
  private final boolean direct;
  /** Whether the types' rules are checked: not for the examples of a rule, decoded by their shape (spec/rules.md §4.4). */
  private final boolean rules;
  private final Path path;
  private int depth;
  /**
   * The outermost {@code Secret} the value is in: how many steps lead to it, or -1 outside one, and
   * its type inside. Any error in it is one at the secret ({@link #first}).
   */
  private int secretAt = -1;

  private Typ secretItem;
  /** The payload that a variant's method left to {@link #value}, returning null. */
  private Opened opened;
  /** The steps taken, to which the rules add theirs (spec §9, item 8). */
  private final long[] steps = new long[1];
  /** The most that the values met so far allow. */
  private long allowed;
  /**
   * The fields of the keys of the records being decoded, the innermost record's last: a record
   * looks up each key's field once, before its values are decoded.
   */
  private FieldType[] fieldStack = new FieldType[16];

  private int fieldTop;

  private Decoder(Limits lim, boolean encoding, boolean reading, Codecs codecs, String root, boolean rules) {
    this.lim = lim;
    this.encoding = encoding;
    this.reading = reading;
    this.codecs = codecs;
    this.direct = !reading && codecs.isEmpty();
    this.rules = rules;
    this.path = new Path(root);
  }

  /** Decodes {@code v} with {@code t}; error paths start at {@code root}. */
  static Value decode(Typ t, Codecs codecs, Value v, Limits lim, String root) {
    return new Decoder(lim, false, false, codecs, root, true).first(v, t);
  }

  /** Checks {@code v} for writing with {@code t}: the value to write, within the text limit (spec §7.2). */
  static Value encode(Typ t, Codecs codecs, Value v, DecodeOptions opts) {
    Decoder d = new Decoder(opts.limits(), true, false, codecs, "$", true);
    d.reveal = opts.revealSecrets();
    Value out = d.first(v, t);
    HausException e = ValueBuilder.overText(out, opts.limits());
    if (e != null) {
      throw e.withPath("$");
    }
    return out;
  }

  /**
   * Why {@code v} is not a value of the shape of {@code t}, decoded with the default limits, no
   * codecs and no rules (an example of a rule, spec/rules.md §4.4); or null.
   */
  static String shapeError(Typ t, Value v) {
    try {
      new Decoder(Limits.DEFAULT, false, false, Codecs.NONE, "$", false).first(v, t);
      return null;
    } catch (HausException e) {
      return e.getMessage();
    }
  }

  /** Reads JSON {@code j} (as the import reads it) with {@code t}. */
  static Value readJson(Typ t, Codecs codecs, Value j, Limits lim) {
    return new Decoder(lim, false, true, codecs, "$", true).first(j, t);
  }

  /**
   * A record that is the payload of {@code tag}, to decode at the variant's level (spec §7.3): with
   * {@code type}, or for a record case written inline with {@code fields} ({@code type} is null).
   */
  private record Opened(String tag, Value.Record record, Typ type, RecordType fields) {}

  /**
   * Decodes {@code v}, the whole value, with {@code t}. Any error inside a {@code Secret} is
   * replaced by one at the secret itself, with its type only (spec §15): messages quote values, keys
   * and tags of the data, and paths may name keys.
   */
  private Value first(Value v, Typ t) {
    try {
      count(v);
      return value(v, t);
    } catch (HausException e) {
      if (secretAt < 0) {
        throw e;
      }
      path.truncate(secretAt);
      throw fail(ErrorCode.INVALID_SECRET, invalidSecret(secretItem));
    }
  }

  /** Counts {@code v}, met for the first time: its steps, and what it allows. */
  private void count(Value v) {
    long characters = characters(v);
    allowed += STEPS_PER_VALUE + STEPS_PER_CHARACTER * characters;
    steps[0] += 1 + characters;
  }

  /** The characters of {@code v} itself, without its keys, which take one step each, and its parts. */
  private static long characters(Value v) {
    return v instanceof Value.Text s ? s.value().length()
        : v instanceof Value.Number n ? n.literal().length()
        : v instanceof Value.Bytes b ? 2L * b.size()
        : v instanceof Value.Variant x ? x.tag().length() : 0;
  }

  private HausException fail(ErrorCode code, String reason) {
    return path.error(code, reason);
  }

  // A value of 256 levels takes these at each: they call the next level's value() themselves, to
  // keep within a small stack (spec §7.3).

  private Value childAt(int index, Value v, Typ t) {
    if (kept(v, t)) {
      return v;
    }
    enter(v);
    path.index(index);
    Value out = value(v, t);
    depth--;
    path.pop();
    return out;
  }

  private Value childAt(String key, Value v, Typ t) {
    if (kept(v, t)) {
      return v;
    }
    enter(v);
    path.key(key);
    Value out = value(v, t);
    depth--;
    path.pop();
    return out;
  }

  /**
   * Leaves {@code v}, a record that is the only argument of {@code tag}, to {@link #value}: {@code
   * Tag { … }} is one level, so the record is at the variant's (spec §7.3).
   */
  private Value open(String tag, Value v, Typ t) {
    if (depth >= lim.maxDepth()) {
      throw tooDeep();
    }
    if (reading) {
      path.key("value");
    } else {
      path.index(0);
    }
    return openHere(tag, (Value.Record) v, t);
  }

  /** {@link #open} without a step in the path. */
  private Value openHere(String tag, Value.Record r, Typ t) {
    count(r);
    opened = new Opened(tag, r, t, null);
    return null;
  }

  /**
   * Decodes the payload a variant's method left. A value of 256 levels can have one at each, so this
   * calls the record's method itself, to keep within a small stack.
   */
  private Value payload(Opened o) {
    if (o.type == null) {
      return reading ? readRecord(o.record, o.fields, true) : record(o.record, o.fields);
    }
    Typ t = inside(o.type);
    Typ rt = t.resolve();
    if (rt.kind != Kind.RECORD && rt.kind != Kind.MAP) {
      return value(o.record, o.type);
    }
    budget();
    boolean secret = t != o.type && enterSecret(o.type);
    Value out = rt.kind == Kind.RECORD
        ? reading ? readRecord(o.record, rt.rec, false) : record(o.record, rt.rec)
        : reading ? readMap(o.record, rt.elem) : mapEntries(o.record, rt.elem);
    if (depth >= lim.maxDepth() && out.depth() > 0) {
      throw tooDeep();
    }
    finish(o.type, t, secret, out); // no rule: one stands only on a variant
    return out;
  }

  /**
   * Whether the JSON {@code j} read with {@code t} is a record, if it is valid: of a record type or
   * a Map, also in a Secret, or an Any's {@code {"_rec": …}}.
   */
  private static boolean givesRecord(Value j, Typ t) {
    if (!(j instanceof Value.Record r)) {
      return false;
    }
    Typ rt = t.resolve();
    while (rt.kind == Kind.SECRET) {
      rt = rt.elem.resolve();
    }
    return rt.kind == Kind.RECORD || rt.kind == Kind.MAP || rt.kind == Kind.ANY && r.containsKey("_rec");
  }

  /**
   * Whether {@code v}, a value one level deeper, is a scalar that {@code t} keeps as it is, for sure
   * and without a place: the most common values. Then it is counted, and done. All others, and what
   * may be an error, are {@link #value}'s.
   */
  private boolean kept(Value v, Typ t) {
    if (!direct || depth >= lim.maxDepth() || steps[0] > allowed
        || rules && t.kind == Kind.REF && t.inst.head.typeRule != null) {
      return false;
    }
    Typ rt = t.resolve();
    boolean kept;
    if (v instanceof Value.Text s) {
      kept = rt.kind == Kind.STRING && (!encoding || s.plain()) || rt.kind == Kind.ANY;
    } else if (v instanceof Value.Number n) {
      kept = n.literal().length() <= lim.maxNumberLength() && keptNumber(n.literal(), rt.kind);
    } else if (v instanceof Value.Variant x && x.size() == 0) {
      kept = switch (rt.kind) {
        case BOOL -> x.tag().equals("True") || x.tag().equals("False");
        case MAYBE -> x.tag().equals("None");
        case ANY -> true;
        case VARIANT -> {
          CaseType c = rt.vrt.caseOf(x.tag());
          yield c != null && c.payload == Payload.NONE;
        }
        default -> false;
      };
    } else {
      return false;
    }
    if (kept) {
      count(v);
    }
    return kept;
  }

  /** Whether {@code text}, a number within the limit of length, is one of {@code k} in its one spelling, without an exponent. */
  private static boolean keptNumber(String text, Kind k) {
    return k == Kind.FLOAT64 || k == Kind.FLOAT32 ? SchemaFloats.isOneSpelling(text, k == Kind.FLOAT32)
        : k == Kind.ANY ? text.indexOf('e') < 0
        : k.isInteger() && isDecimalInteger(text) && !text.equals("-0") && (k == Kind.INT || inRange(text, k));
  }

  /** Starts {@code v}, a value one level deeper. */
  private void enter(Value v) {
    if (depth >= lim.maxDepth()) {
      throw tooDeep();
    }
    depth++;
    count(v);
  }

  /** Fails for more steps than the values met so far allow. */
  private void budget() {
    if (steps[0] > allowed) {
      throw overBudget();
    }
  }

  private HausException overBudget() {
    return fail(ErrorCode.STEP_BUDGET,
        "decoding takes more than " + allowed + " steps, more than any schema needs for this value");
  }

  private HausException tooDeep() {
    return fail(ErrorCode.NESTING_TOO_DEEP, "nesting deeper than " + lim.maxDepth() + " levels");
  }

  /** Decodes {@code v} with {@code t}; the result is {@code v} itself when nothing changes. */
  private Value value(Value v, Typ t) {
    budget();
    Typ in = inside(t);
    boolean secret = in != t && enterSecret(t);
    Typ rt = in.resolve();
    int at = path.size();
    Value out = switch (rt.kind) {
      case MAYBE -> reading ? readMaybe(v, rt, in) : maybe(v, rt.elem, in);
      case VARIANT -> reading ? readVariant(v, rt.vrt, in) : variant(v, rt.vrt, in);
      default -> reading ? readJson(v, rt, in) : resolved(v, rt, in);
    };
    if (out == null) {
      Opened o = opened;
      Value y = payload(o);
      path.truncate(at);
      out = y == o.record && !reading ? v : new Value.Variant(o.tag, new Value[] {y});
    }
    if (depth >= lim.maxDepth() && out.depth() > 0) {
      // A level with nothing in it to nest is one too (spec §7.3): an empty record or array, or a
      // Date or Uuid, which JSON writes as a string.
      throw tooDeep();
    }
    // The type's rule (spec/rules.md §9.1), on the value the schema decoded, after its parts and
    // before any codec: the decoder's values are free of codecs, so an inner codec never changes
    // what a rule sees.
    // A rule stands only on a type written as a variant, so where the names lead.
    if (rules && in.kind == Kind.REF && in.inst.head.typeRule != null) {
      applyTypeRule(in.inst.head, out);
    }
    finish(t, in, secret, out);
    return out;
  }

  /** Runs the codecs of {@code t}: one applies wherever its type occurs, also behind other names. */
  private void applyCodecs(Typ t, Value v) {
    for (Codecs.Applying a = codecs.applyingTo(t); a != null; a = a.next()) {
      applyCodec(a.codec(), v);
    }
  }

  /**
   * Checks the rule of the type {@code inst} on {@code v} (spec/rules.md §9.5): a rejection is
   * {@code rule-rejected} at the place of the type, with its id and the failure's message, or
   * {@code cannot-encode} when encoding. Inside a {@code Secret} it becomes {@code invalid-secret}.
   */
  private void applyTypeRule(SchemaTypes.Instance inst, Value v) {
    String why = inst.typeRule.check(v, steps);
    if (why == null) {
      return;
    }
    if (encoding) {
      throw fail(ErrorCode.CANNOT_ENCODE, inst.id + " can't encode the value: " + why);
    }
    throw HausException.ruleRejected(inst.id, why).withPath(path.toString());
  }

  private void applyCodec(Codec<?> codec, Value v) {
    try {
      codec.decode(v);
    } catch (HausException e) {
      if (encoding && (e.code() == ErrorCode.RULE_REJECTED || e.code() == ErrorCode.CODEC_REJECTED)) {
        // When encoding, a rejection is cannot-encode (spec §13.4, packages.md §6).
        throw fail(ErrorCode.CANNOT_ENCODE, codec.typeId() + " can't encode the value: " + e.reason());
      }
      if (e.code() == ErrorCode.CODEC_REJECTED || e.code() == ErrorCode.RULE_REJECTED) {
        // An application's codec's rejection is codec-rejected, never rule-rejected (packages.md §6).
        throw HausException.codecRejected(path.toString(), codec.typeId(), e,
            codec.typeId() + " rejects the value: " + e.reason());
      }
      throw fail(e.code(), codec.typeId() + " rejects the value: " + e.reason());
    } catch (RuntimeException e) {
      if (encoding) {
        throw fail(ErrorCode.CANNOT_ENCODE, codec.typeId() + " can't encode the value: " + e.getMessage());
      }
      throw HausException.codecRejected(path.toString(), codec.typeId(), e,
          codec.typeId() + " rejects the value: " + e.getMessage());
    }
  }

  private Value resolved(Value v, Typ rt, Typ t) {
    switch (rt.kind) {
      case TIME:
        return time(v, rt.name, t);
      case ARRAY: {
        if (!(v instanceof Value.Array)) {
          throw mismatch(v, t);
        }
        Value[] a = ((Value.Array) v).unsafeItems();
        Value[] out = null;
        for (int i = 0; i < a.length; i++) {
          Value y = childAt(i, a[i], rt.elem);
          if (y != a[i] && out == null) {
            out = a.clone();
          }
          if (out != null) {
            out[i] = y;
          }
        }
        return out == null ? v : new Value.Array(out);
      }
      case MAP:
        if (!(v instanceof Value.Record)) {
          throw mismatch(v, t);
        }
        return mapEntries((Value.Record) v, rt.elem);
      case RECORD:
        if (!(v instanceof Value.Record)) {
          throw mismatch(v, t);
        }
        return record((Value.Record) v, rt.rec);
      case PARAM:
        return v;
      default:
        return builtin(v, rt.kind, t);
    }
  }

  private Value maybe(Value v, Typ elem, Typ t) {
    if (!(v instanceof Value.Variant x)) {
      throw notMaybe(v, t);
    }
    if (x.tag().equals("None") && x.size() == 0) {
      return v;
    }
    if (!x.tag().equals("Some") || x.size() != 1) {
      throw notMaybe(v, t);
    }
    Value a = x.get(0);
    if (a instanceof Value.Record) {
      return open("Some", a, elem);
    }
    Value y = childAt(0, a, elem);
    return y == a ? v : new Value.Variant("Some", new Value[] {y});
  }

  private HausException mismatch(Value v, Typ t) {
    return fail(ErrorCode.TYPE_MISMATCH, "expected " + SchemaTypes.describe(t) + ", found " + found(v, t));
  }

  // Errors are made in methods of their own: their strings would widen the frames of the walk.

  private HausException notMaybe(Value v, Typ t) {
    return fail(notCase(v, "None", "Some"),
        "expected None or Some(…) (" + SchemaTypes.describe(t) + "), found " + found(v, t));
  }

  /**
   * The code for a value that isn't one of the cases of a closed variant with the tags (Bool,
   * Maybe): a known tag with the wrong payload, an unknown tag, or not a variant at all.
   */
  private static ErrorCode notCase(Value v, String a, String b) {
    if (!(v instanceof Value.Variant)) {
      return ErrorCode.TYPE_MISMATCH;
    }
    String tag = ((Value.Variant) v).tag();
    return tag.equals(a) || tag.equals(b) ? ErrorCode.WRONG_PAYLOAD : ErrorCode.UNKNOWN_TAG;
  }

  /** What {@code t} is without the {@code Secret}s around it, at most 4 (spec §14); {@code t} itself if there is none. */
  private static Typ inside(Typ t) {
    Typ in = t;
    for (Typ rt = t.resolve(); rt.kind == Kind.SECRET; rt = in.resolve()) {
      in = rt.elem;
    }
    return in;
  }

  /**
   * Enters a value of {@code t}, a {@code Secret}: whether it is the outermost. {@link Decoded} hides
   * the value. Encoding refuses it ({@code cannot-encode}, at the secret,
   * "decode.secret.encode-refused") unless the program passes {@code revealSecrets}.
   */
  private boolean enterSecret(Typ t) {
    if (encoding && !reveal) {
      throw fail(ErrorCode.CANNOT_ENCODE, SECRET_REFUSED);
    }
    Typ item = t.resolve().elem;
    for (Typ rt = item.resolve(); rt.kind == Kind.SECRET; rt = rt.elem.resolve()) {
      steps[0]++;
    }
    if (secretAt >= 0) {
      return false;
    }
    secretAt = path.size();
    secretItem = item;
    return true;
  }

  /**
   * Runs the codecs of {@code t} on {@code out}, after those of the types in its {@code Secret}s, the
   * last {@code in}, and leaves the outermost {@code secret}.
   */
  private void finish(Typ t, Typ in, boolean secret, Value out) {
    if (in != t) {
      codecsInside(t.resolve().elem, out);
      if (secret) {
        secretAt = -1;
      }
    }
    applyCodecs(t, out);
  }

  private void codecsInside(Typ t, Value out) {
    Typ rt = t.resolve();
    if (rt.kind == Kind.SECRET) {
      codecsInside(rt.elem, out);
    }
    applyCodecs(t, out);
  }

  /** The reason of {@code invalid-secret} for a {@code Secret} of {@code item}: its type, and nothing of the value (spec §15). */
  static String invalidSecret(Typ item) {
    return "expected " + SchemaTypes.describe(item) + " (a Secret: the value is not shown)";
  }

  private void text(String s) {
    if (encoding && Quoting.hasLoneSurrogate(s)) {
      throw fail(ErrorCode.CANNOT_ENCODE, "a string that isn't valid UTF-8");
    }
  }

  private Value builtin(Value v, Kind k, Typ t) {
    switch (k) {
      case ANY:
        return raw(v);
      case STRING:
        if (v instanceof Value.Text) {
          text(((Value.Text) v).value());
          return v;
        }
        break;
      case BYTES:
        if (v instanceof Value.Bytes) {
          return v;
        }
        break;
      case BOOL:
        if (v instanceof Value.Variant) {
          Value.Variant x = (Value.Variant) v;
          boolean known = x.tag().equals("True") || x.tag().equals("False");
          if (known && x.size() == 0) {
            return v;
          }
          if (known) {
            throw fail(ErrorCode.WRONG_PAYLOAD,
                "expected " + SchemaTypes.describe(t) + ", found " + found(v, t) + " with a payload");
          }
          throw fail(ErrorCode.UNKNOWN_TAG, "expected " + SchemaTypes.describe(t) + " (True or False), found " + found(v, t));
        }
        break;
      case FLOAT32:
      case FLOAT64:
        if (v instanceof Value.Variant && ((Value.Variant) v).size() == 0 && isFloatTag(((Value.Variant) v).tag())) {
          return v;
        }
        if (v instanceof Value.Number) {
          return floatValue((Value.Number) v, k);
        }
        break;
      case DECIMAL:
        if (v instanceof Value.Number) {
          number((Value.Number) v);
          return v;
        }
        break;
      default: // the integer types
        if (v instanceof Value.Number) {
          return integer((Value.Number) v, k);
        }
    }
    throw mismatch(v, t);
  }

  private static boolean isFloatTag(String tag) {
    return tag.equals("NaN") || tag.equals("Infinity") || tag.equals("NegInfinity");
  }

  /** Checks a number built in code against the number limits. */
  private void number(Value.Number n) {
    if (encoding) {
      HausException e = Numbers.overLimits(n.literal(), lim);
      if (e != null) {
        throw fail(e.code(), e.reason());
      }
    }
  }

  private Value integer(Value.Number n, Kind k) {
    number(n);
    String text = n.literal();
    int start = text.startsWith("-") ? 1 : 0;
    boolean digits = text.length() > start;
    boolean zero = true;
    for (int i = start; i < text.length(); i++) {
      char c = text.charAt(i);
      digits &= c >= '0' && c <= '9';
      zero &= c == '0';
    }
    if (!digits) {
      throw fail(ErrorCode.NOT_AN_INTEGER, "expected a whole number (" + k.builtin + "), found " + shortNumber(text));
    }
    if (k != Kind.INT && !zero && !inRange(text, k)) {
      throw fail(ErrorCode.OUT_OF_RANGE,
          shortNumber(text) + " is out of range for " + k.builtin + " (" + low(k) + " to " + high(k) + ")");
    }
    if (zero && !text.equals("0")) {
      return ZERO; // -0 is 0 (spec §15)
    }
    return n;
  }

  /** The bits of a fixed-size integer type. */
  static int bits(Kind k) {
    switch (k) {
      case INT8:
      case UINT8:
        return 8;
      case INT16:
      case UINT16:
        return 16;
      case INT32:
      case UINT32:
        return 32;
      default:
        return 64;
    }
  }

  static boolean signed(Kind k) {
    return k == Kind.INT8 || k == Kind.INT16 || k == Kind.INT32 || k == Kind.INT64;
  }

  private static final BigInteger LONG_MAX = BigInteger.valueOf(Long.MAX_VALUE);

  static String low(Kind k) {
    return signed(k) ? Long.toString(-1L << (bits(k) - 1)) : "0";
  }

  static String high(Kind k) {
    if (signed(k)) {
      return Long.toString((1L << (bits(k) - 1)) - 1);
    }
    return bits(k) == 64 ? LONG_MAX.shiftLeft(1).add(BigInteger.ONE).toString() : Long.toString((1L << bits(k)) - 1);
  }

  /** Whether the decimal integer {@code text} (not -0) is within the range of {@code k}. */
  private static boolean inRange(String text, Kind k) {
    boolean negative = text.charAt(0) == '-';
    if (negative && !signed(k)) {
      return false;
    }
    int length = text.length() - (negative ? 1 : 0);
    if (length > 20) {
      return false;
    }
    if (length <= 18) {
      // Fits a long: every bound but UInt64's maximum does too.
      long n = Long.parseLong(text);
      int bits = bits(k);
      if (signed(k)) {
        return bits == 64 || n >= -1L << (bits - 1) && n <= (1L << (bits - 1)) - 1;
      }
      return bits == 64 || n <= (1L << bits) - 1;
    }
    BigInteger n = new BigInteger(text);
    return n.compareTo(new BigInteger(low(k))) >= 0 && n.compareTo(new BigInteger(high(k))) <= 0;
  }

  /**
   * Rounds a number to the nearest float of the type, directly from its exact decimal value, and
   * writes it in its one spelling (spec §15).
   */
  private Value floatValue(Value.Number n, Kind k) {
    number(n);
    boolean f32 = k == Kind.FLOAT32;
    String text = n.literal();
    if (SchemaFloats.isOneSpelling(text, f32)) {
      return n;
    }
    double f = SchemaFloats.parse(text, f32);
    if (Double.isInfinite(f)) {
      throw fail(ErrorCode.OUT_OF_RANGE, shortNumber(text) + " is too large for " + k.builtin);
    }
    String spelled = SchemaFloats.format(f, f32);
    return spelled.equals(text) ? n : new Value.Number(spelled);
  }

  /** A value kept as it is (an Any, an unknown tag): one a writer takes, within the limits (§9.8). */
  private Value raw(Value v) {
    ValueCheck.parts(v, lim, path, depth);
    return v;
  }

  private Value time(Value v, String name, Typ t) {
    if (!(v instanceof Value.Variant) || !((Value.Variant) v).tag().equals(name)) {
      throw mismatch(v, t);
    }
    Value.Variant x = (Value.Variant) v;
    if (x.size() != 1 || !(x.get(0) instanceof Value.Text)) {
      throw fail(ErrorCode.TYPE_MISMATCH, "write " + name + "(\"…\") with one string");
    }
    String s = ((Value.Text) x.get(0)).value();
    text(s);
    String why = StdTime.problem(x, steps);
    if (why != null) {
      path.index(0);
      throw fail(ErrorCode.INVALID_TIME, why);
    }
    return v;
  }

  private void key(String k) {
    if (encoding && Quoting.hasLoneSurrogate(k)) {
      throw fail(ErrorCode.CANNOT_ENCODE, "a key that isn't valid UTF-8");
    }
  }

  private Value mapEntries(Value.Record r, Typ elem) {
    String[] keys = r.unsafeKeys();
    Value[] values = r.unsafeValues();
    Value[] out = null;
    for (int i = 0; i < keys.length; i++) {
      key(keys[i]);
      Value y = childAt(keys[i], values[i], elem);
      if (y != values[i] && out == null) {
        out = values.clone();
      }
      if (out != null) {
        out[i] = y;
      }
    }
    return out == null ? r : new Value.Record(keys, out, Keys.of(keys, keys.length), r.bareKeys());
  }

  private void missingFields(Value.Record r, RecordType rt) {
    List<String> missing = new ArrayList<>(0);
    for (FieldType f : rt.required) {
      if (r.containsKey(f.key())) {
        continue;
      }
      if (missing.size() == 5) {
        missing.add("…");
        break;
      }
      missing.add(SchemaText.quoteKey(f.key()));
    }
    if (!missing.isEmpty()) {
      String s = missing.size() > 1 ? "s" : "";
      throw fail(ErrorCode.MISSING_FIELD, "missing field" + s + " " + String.join(", ", missing));
    }
  }

  private HausException unknownField(String k) {
    path.key(k);
    return fail(ErrorCode.UNKNOWN_FIELD, SchemaText.quoteKey(k) + " is not a field of this closed record");
  }

  /** Puts the field of each key of {@code r} on {@link #fieldStack}; fails where required ones are missing. */
  private void lookUp(Value.Record r, RecordType rt) {
    String[] keys = r.unsafeKeys();
    // Each key's field, looked up once; the keys are distinct, so all required fields are there
    // when as many keys name one. Missing fields are reported before anything else.
    int base = fieldTop;
    if (base + keys.length > fieldStack.length) {
      fieldStack = Arrays.copyOf(fieldStack, Math.max(2 * fieldStack.length, base + keys.length));
    }
    int required = 0;
    int place = -1;
    for (int i = 0; i < keys.length; i++) {
      place = rt.indexOf(keys[i], place + 1); // mostly in the schema's order
      FieldType f = place < 0 ? null : rt.fields[place];
      fieldStack[base + i] = f;
      if (f != null && !f.optional()) {
        required++;
      }
    }
    if (required < rt.required.length) {
      missingFields(r, rt);
    }
    fieldTop = base + keys.length;
  }

  private Value record(Value.Record r, RecordType rt) {
    String[] keys = r.unsafeKeys();
    Value[] values = r.unsafeValues();
    int base = fieldTop;
    lookUp(r, rt);
    // Unchanged until a field is dropped or a value changes; then the fields kept so far are copied.
    String[] outKeys = null;
    Value[] outValues = null;
    int n = 0;
    for (int i = 0; i < keys.length; i++) {
      String k = keys[i];
      FieldType f = fieldStack[base + i]; // the stack may have grown below: read the field
      if (f == null) {
        if (rt.closed) {
          throw unknownField(k);
        }
        if (outKeys == null) {
          outKeys = Arrays.copyOf(keys, keys.length);
          outValues = Arrays.copyOf(values, keys.length);
          n = i;
        }
        continue;
      }
      if (!r.bareKeys()) {
        key(k); // an identifier is ASCII
      }
      Value y = childAt(k, values[i], f.typ());
      if (y != values[i] && outKeys == null) {
        outKeys = Arrays.copyOf(keys, keys.length);
        outValues = Arrays.copyOf(values, keys.length);
        n = i;
      }
      if (outKeys != null) {
        outKeys[n] = k;
        outValues[n++] = y;
      }
    }
    fieldTop = base; // the schema's fields: nothing to let go of
    if (outKeys == null) {
      return r;
    }
    if (n == keys.length) {
      // The same keys in the same places: the record's index of them still holds.
      return new Value.Record(outKeys, outValues, r.index(), r.bareKeys());
    }
    return owned(outKeys, outValues, n, r.bareKeys());
  }

  /** A record of the first {@code n} fields, whose keys are distinct. */
  static Value.Record owned(String[] keys, Value[] values, int n) {
    return owned(keys, values, n, false);
  }

  /** {@link #owned(String[], Value[], int)}, and whether every key is known to be an identifier. */
  private static Value.Record owned(String[] keys, Value[] values, int n, boolean bareKeys) {
    if (n < keys.length) {
      keys = Arrays.copyOf(keys, n);
      values = Arrays.copyOf(values, n);
    }
    return new Value.Record(keys, values, Keys.of(keys, n), bareKeys);
  }

  private Value variant(Value v, VariantType vt, Typ t) {
    if (!(v instanceof Value.Variant)) {
      throw mismatch(v, t);
    }
    Value.Variant x = (Value.Variant) v;
    CaseType c = vt.caseOf(x.tag());
    if (c == null) {
      if (vt.open) {
        return raw(v);
      }
      throw unknownTag(x.tag(), vt, t);
    }
    Value[] args = x.unsafeArgs();
    switch (c.payload) {
      case NONE:
        if (args.length == 0) {
          return v;
        }
        throw wrongArguments(x, c, t);
      case RECORD:
      case NAMED: {
        Value.Record r = x.payload();
        if (r == null) {
          throw wrongArguments(x, c, t);
        }
        // Tag { … }: the record is at the variant's level and place.
        if (c.payload == Payload.NAMED) {
          return openHere(x.tag(), r, c.named);
        }
        opened = new Opened(x.tag(), r, null, c.rec);
        return null;
      }
      default:
        break;
    }
    if (c.items.length != args.length) {
      throw wrongArguments(x, c, t);
    }
    if (args.length == 1 && args[0] instanceof Value.Record) {
      return open(x.tag(), args[0], c.items[0]);
    }
    Value[] out = null;
    for (int i = 0; i < args.length; i++) {
      Value y = childAt(i, args[i], c.items[i]);
      if (y != args[i] && out == null) {
        out = args.clone();
      }
      if (out != null) {
        out[i] = y;
      }
    }
    return out == null ? v : new Value.Variant(x.tag(), out);
  }

  /** A tag that the closed variant {@code vt}, that of {@code t}, doesn't list. */
  private HausException unknownTag(String tag, VariantType vt, Typ t) {
    return fail(ErrorCode.UNKNOWN_TAG, t.holdsSecret()
        ? "expected " + SchemaTypes.tags(vt) + ", found a variant with another tag"
        : SchemaText.quote(tag) + " is not allowed here: expected " + SchemaTypes.tags(vt));
  }

  /** The case {@code c} with other arguments than it takes. */
  private HausException wrongArguments(Value.Variant x, CaseType c, Typ t) {
    Value[] args = x.unsafeArgs();
    String takes = SchemaText.quote(x.tag()) + " takes ";
    return wrongPayload(t, switch (c.payload) {
      case NONE -> takes + "no payload";
      case RECORD, NAMED -> takes + "one argument, a record; found " + foundArgs(args);
      default -> takes + c.items.length + " argument" + (c.items.length == 1 ? "" : "s")
          + " (" + SchemaTypes.describe(c.items) + "), found " + args.length;
    });
  }

  /** A listed tag with a payload its case doesn't take. */
  private HausException wrongPayload(Typ t, String reason) {
    return fail(ErrorCode.WRONG_PAYLOAD, t.holdsSecret()
        ? "expected " + SchemaTypes.describe(t) + ", found a variant with another payload" : reason);
  }

  private static String foundArgs(Value[] args) {
    switch (args.length) {
      case 0:
        return "no payload";
      case 1:
        return found(args[0], null);
      default:
        return args.length + " arguments";
    }
  }

  /** At most 30 characters of a number's text, for messages. */
  static String shortNumber(String text) {
    return text.codePointCount(0, text.length()) > 30 ? text.substring(0, 30) + "…" : text;
  }

  /**
   * A short description of a value found where {@code t} is expected (null for no type), for
   * messages: only its kind where the type holds a secret, which the value may be (spec §15).
   */
  static String found(Value v, Typ t) {
    boolean hidden = t != null && t.holdsSecret();
    switch (v.kind()) {
      case STRING: {
        String s = ((Value.Text) v).value();
        if (hidden || s.length() > 40 || s.codePointCount(0, s.length()) > 20) {
          return "a string";
        }
        return "the string " + SchemaText.quoted(s);
      }
      case NUMBER:
        return hidden ? "a number" : "the number " + shortNumber(((Value.Number) v).literal());
      case BYTES:
        return "bytes";
      case ARRAY:
        return "an array";
      case RECORD:
        return "a record";
      default:
        return hidden ? "a variant" : "the tag " + SchemaText.quote(((Value.Variant) v).tag());
    }
  }

  // ── Reading schema-based JSON (§16.3) ──

  /** Reads the JSON {@code j} (as the import reads it) with the type {@code t}, resolved {@code rt}. */
  private Value readJson(Value j, Typ rt, Typ t) {
    switch (rt.kind) {
      case STRING:
        if (j instanceof Value.Text) {
          return j;
        }
        throw jsonMismatch(j, t, "a string");
      case TIME: {
        if (!(j instanceof Value.Text)) {
          throw jsonMismatch(j, t, "a string");
        }
        Value.Variant v = new Value.Variant(rt.name, new Value[] {j});
        String why = StdTime.problem(v, steps);
        if (why != null) {
          throw fail(ErrorCode.INVALID_TIME, why);
        }
        return v;
      }
      case BYTES: {
        if (!(j instanceof Value.Text)) {
          throw jsonMismatch(j, t, "a string in base64 with padding");
        }
        byte[] b = fromBase64(((Value.Text) j).value());
        if (b == null) {
          throw fail(ErrorCode.INVALID_BASE64, "expected base64 with padding (RFC 4648 §4), found " + describeJson(j, t));
        }
        return new Value.Bytes(b);
      }
      case BOOL:
        if (j instanceof Value.Variant && !((Value.Variant) j).tag().equals("None")) {
          return j;
        }
        throw jsonMismatch(j, t, "true or false");
      case INT8:
      case INT16:
      case INT32:
      case UINT8:
      case UINT16:
      case UINT32:
        if (j instanceof Value.Number) {
          return integer((Value.Number) j, rt.kind);
        }
        throw jsonMismatch(j, t, "a number");
      case INT:
      case INT64:
      case UINT64:
        if (j instanceof Value.Text) {
          return intString(((Value.Text) j).value(), rt.kind);
        }
        throw jsonMismatch(j, t, "a string of a decimal integer");
      case FLOAT32:
      case FLOAT64:
        if (j instanceof Value.Number) {
          return floatValue((Value.Number) j, rt.kind);
        }
        if (j instanceof Value.Text) {
          switch (((Value.Text) j).value()) {
            case "NaN":
              return NAN;
            case "Infinity":
              return INFINITY;
            case "-Infinity":
              return NEG_INFINITY;
            default:
              break;
          }
        }
        throw jsonMismatch(j, t, "a number, \"NaN\", \"Infinity\" or \"-Infinity\"");
      case DECIMAL:
        if (j instanceof Value.Text) {
          return decimalString(((Value.Text) j).value());
        }
        throw jsonMismatch(j, t, "a string of a number");
      case ANY:
        return SelfDescribing.value(j, lim, depth, path);
      case ARRAY: {
        if (!(j instanceof Value.Array)) {
          throw jsonMismatch(j, t, "an array");
        }
        Value[] a = ((Value.Array) j).unsafeItems();
        Value[] out = new Value[a.length];
        for (int i = 0; i < a.length; i++) {
          out[i] = childAt(i, a[i], rt.elem);
        }
        return new Value.Array(out);
      }
      case MAP: {
        if (!(j instanceof Value.Record)) {
          throw jsonMismatch(j, t, "an object");
        }
        return readMap((Value.Record) j, rt.elem);
      }
      case RECORD:
        if (!(j instanceof Value.Record)) {
          throw jsonMismatch(j, t, "an object");
        }
        return readRecord((Value.Record) j, rt.rec, false);
      default:
        // A type parameter: only in the template of a generic type, which values aren't read with.
        imported(j, depth);
        return j;
    }
  }

  private Value readMap(Value.Record r, Typ elem) {
    String[] keys = r.unsafeKeys();
    Value[] values = r.unsafeValues();
    Value[] out = new Value[keys.length];
    for (int i = 0; i < keys.length; i++) {
      out[i] = childAt(keys[i], values[i], elem);
    }
    return new Value.Record(keys, out, Keys.of(keys, keys.length));
  }

  private HausException jsonMismatch(Value j, Typ t, String form) {
    return fail(ErrorCode.TYPE_MISMATCH, "expected " + SchemaTypes.describe(t) + " (" + form + "), found " + describeJson(j, t));
  }

  /** Reads Int, Int64 and UInt64, written as a string of a decimal integer: {@code -?(0|[1-9][0-9]*)}. */
  private Value intString(String s, Kind k) {
    if (!isDecimalInteger(s)) {
      ErrorCode code = isJsonNumber(s) ? ErrorCode.NOT_AN_INTEGER : ErrorCode.INVALID_NUMBER;
      throw fail(code, "expected a decimal integer in a string (" + k.builtin + "), found " + SchemaText.quote(s));
    }
    // A sized type checks its range: a number too long for the limit is out of range for it.
    if (k == Kind.INT && s.length() > lim.maxNumberLength()) {
      throw fail(ErrorCode.NUMBER_TOO_LONG,
          "a number of " + s.length() + " characters, more than the limit of " + lim.maxNumberLength());
    }
    return integer(new Value.Number(s), k);
  }

  /** Reads a Decimal: a JSON number literal in a string, normalized (spec §2). */
  private Value decimalString(String s) {
    if (!isJsonNumber(s)) {
      throw fail(ErrorCode.INVALID_NUMBER, "expected a number literal in a string (Decimal), found " + SchemaText.quote(s));
    }
    Value.Number n = new Value.Number(normalizeJsonNumber(s));
    HausException e = Numbers.overLimits(n.literal(), lim);
    if (e != null) {
      throw fail(e.code(), e.reason());
    }
    return n;
  }

  private Value readMaybe(Value j, Typ rt, Typ t) {
    if (rt.jsonNull) {
      if (isNull(j)) {
        return NONE;
      }
      // Some(x) is a level that the JSON doesn't show; a record x is at it.
      if (givesRecord(j, rt.elem)) {
        if (depth >= lim.maxDepth()) {
          throw tooDeep();
        }
        return openHere("Some", (Value.Record) j, rt.elem);
      }
      enter(j);
      Value item = value(j, rt.elem);
      depth--;
      return new Value.Variant("Some", new Value[] {item});
    }
    if (!(j instanceof Value.Record)) {
      throw jsonMismatch(j, t, "{\"_tag\": \"None\"} or {\"_tag\": \"Some\", \"value\": …}");
    }
    Value.Record r = (Value.Record) j;
    String tag = tagMember(r, t);
    switch (tag) {
      case "None":
        onlyMembers(r, null);
        return NONE;
      case "Some":
        break;
      default:
        throw fail(ErrorCode.UNKNOWN_TAG, t.holdsSecret() ? "expected None or Some, found another tag"
            : SchemaText.quote(tag) + " is not allowed here: expected None or Some");
    }
    Value x = member(r, "value", tag);
    return givesRecord(x, rt.elem) ? open(tag, x, rt.elem)
        : new Value.Variant(tag, new Value[] {childAt("value", x, rt.elem)});
  }

  /**
   * The {@code "_tag"} of an object read with {@code t}: missing-member without one, invalid-tag if
   * it isn't a tag, at the object.
   */
  private String tagMember(Value.Record r, Typ t) {
    Value j = r.get("_tag");
    if (j == null) {
      throw fail(ErrorCode.MISSING_MEMBER, "expected the member \"_tag\", found " + describeJson(r, t));
    }
    if (!(j instanceof Value.Text s) || !Scan.isTag(s.value())) {
      throw fail(ErrorCode.INVALID_TAG, "expected a tag ([A-Z][A-Za-z0-9_]*) in '_tag', found " + describeJson(j, t));
    }
    return s.value();
  }

  /** The member {@code name} of an object with {@code "_tag"} (and no other). */
  private Value member(Value.Record r, String name, String tag) {
    Value x = r.get(name);
    if (x == null) {
      throw fail(ErrorCode.MISSING_MEMBER, tag + " needs the member \"" + name + "\"");
    }
    onlyMembers(r, name);
    return x;
  }

  /** Checks that an object has no members besides {@code "_tag"} and {@code name} (if not null). */
  private void onlyMembers(Value.Record r, String name) {
    for (int i = 0; i < r.size(); i++) {
      String k = r.keyAt(i);
      if (!k.equals("_tag") && (name == null || !k.equals(name))) {
        path.key(k);
        throw fail(ErrorCode.UNEXPECTED_MEMBER, "unexpected member " + SchemaText.quote(k));
      }
    }
  }

  /** Reads an object with a record type; with {@code payload}, its {@code "_tag"} is the case's, not a field. */
  private Value readRecord(Value.Record r, RecordType rt, boolean payload) {
    missingFields(r, rt);
    String[] keys = new String[Math.min(r.size(), rt.fields.length)];
    Value[] values = new Value[keys.length];
    int n = 0;
    for (int i = 0; i < r.size(); i++) {
      String k = r.keyAt(i);
      if (payload && k.equals("_tag")) {
        continue;
      }
      FieldType f = rt.field(k);
      if (f == null) {
        if (rt.closed) {
          throw unknownField(k);
        }
        continue;
      }
      keys[n] = f.key();
      values[n++] = childAt(k, r.valueAt(i), f.typ());
    }
    return owned(keys, values, n);
  }

  private Value readVariant(Value j, VariantType vt, Typ t) {
    if (SchemaTypes.isStdUuid(t)) {
      if (!(j instanceof Value.Text)) {
        throw jsonMismatch(j, t, "a string");
      }
      return new Value.Variant("Uuid", new Value[] {j});
    }
    if (vt.enumLike) {
      return readTag(j, vt, t);
    }
    if (!(j instanceof Value.Record)) {
      throw jsonMismatch(j, t, "an object with \"_tag\"");
    }
    Value.Record r = (Value.Record) j;
    String tag = tagMember(r, t);
    CaseType c = vt.caseOf(tag);
    if (c == null) {
      if (!vt.open) {
        throw unknownTag(tag, vt, t);
      }
      return unknownJson(tag, r);
    }
    switch (c.payload) {
      case NONE:
        onlyMembers(r, null);
        return new Value.Variant(c.tag, new Value[0]);
      case RECORD:
      case NAMED: {
        reserved(c);
        // The record's fields beside "_tag", at the variant's level and place.
        if (c.payload == Payload.NAMED) {
          return openHere(c.tag, withoutTag(r), c.named);
        }
        opened = new Opened(c.tag, r, null, c.rec);
        return null;
      }
      default:
        break;
    }
    if (c.items.length == 1) {
      Value x = member(r, "value", tag);
      return givesRecord(x, c.items[0]) ? open(c.tag, x, c.items[0])
          : new Value.Variant(c.tag, new Value[] {childAt("value", x, c.items[0])});
    }
    return readArguments(r, c, t);
  }

  /** Reads the {@code "values"} of a case with several arguments. */
  private Value readArguments(Value.Record r, CaseType c, Typ t) {
    Value x = member(r, "values", c.tag);
    // A wrong payload is at the variant (§15), as in haus text.
    if (!(x instanceof Value.Array)) {
      throw wrongPayload(t, SchemaText.quote(c.tag) + " takes " + c.items.length + " arguments, as an array in \"values\"; found "
          + describeJson(x, t));
    }
    Value[] a = ((Value.Array) x).unsafeItems();
    if (a.length != c.items.length) {
      throw wrongPayload(t, SchemaText.quote(c.tag) + " takes " + c.items.length + " arguments, found " + a.length);
    }
    path.key("values");
    Value[] args = new Value[a.length];
    for (int i = 0; i < a.length; i++) {
      args[i] = childAt(i, a[i], c.items[i]);
    }
    path.pop();
    return new Value.Variant(c.tag, args);
  }

  /** Reads a value of a variant whose cases are tags alone, a string. */
  private Value readTag(Value j, VariantType vt, Typ t) {
    if (!(j instanceof Value.Text)) {
      throw jsonMismatch(j, t, "a string");
    }
    String s = ((Value.Text) j).value();
    if (!Scan.isTag(s)) {
      throw fail(ErrorCode.INVALID_TAG, "expected a tag ([A-Z][A-Za-z0-9_]*), one of " + SchemaTypes.tags(vt)
          + ", found " + SchemaText.quote(s));
    }
    CaseType c = vt.caseOf(s);
    if (c == null) {
      throw fail(ErrorCode.UNKNOWN_TAG, SchemaText.quote(s) + " is not allowed here: expected " + SchemaTypes.tags(vt));
    }
    return new Value.Variant(c.tag, new Value[0]);
  }

  /** The members of an object other than {@code "_tag"}, as a record. */
  private static Value.Record withoutTag(Value.Record r) {
    String[] keys = new String[r.size()];
    Value[] values = new Value[r.size()];
    int n = 0;
    for (int i = 0; i < r.size(); i++) {
      if (!r.keyAt(i).equals("_tag")) {
        keys[n] = r.keyAt(i);
        values[n++] = r.valueAt(i);
      }
    }
    return owned(keys, values, n);
  }

  /**
   * Reads a tag an open variant doesn't list (§16.3): the bare tag; with {@code "_args"} alone, its
   * arguments as self-describing values; otherwise its other members as a record payload, by the
   * import.
   */
  private Value unknownJson(String tag, Value.Record r) {
    if (r.size() == 1) {
      return new Value.Variant(tag, new Value[0]);
    }
    Value args = r.get("_args");
    if (args != null && r.size() == 2) {
      return SelfDescribing.args(tag, args, lim, depth, path);
    }
    Value.Record payload = withoutTag(r);
    imported(payload, depth);
    return new Value.Variant(tag, new Value[] {payload});
  }

  /**
   * Checks the nesting of a value the import gave (§16.1), for a value at {@code d} (a record
   * payload counts as the variant's level). An empty array or record is a level too (§7).
   */
  private void imported(Value v, int d) {
    switch (v.kind()) {
      case ARRAY: {
        Value[] a = ((Value.Array) v).unsafeItems();
        if (d >= lim.maxDepth()) {
          throw tooDeep();
        }
        for (int i = 0; i < a.length; i++) {
          path.index(i);
          imported(a[i], d + 1);
          path.pop();
        }
        break;
      }
      case RECORD: {
        Value.Record r = (Value.Record) v;
        if (d >= lim.maxDepth()) {
          throw tooDeep();
        }
        for (int i = 0; i < r.size(); i++) {
          path.key(r.keyAt(i));
          imported(r.valueAt(i), d + 1);
          path.pop();
        }
        break;
      }
      default:
        break;
    }
  }

  /** Fails for a record case with a field named {@code _tag} or {@code _args}, which has no JSON form. */
  private void reserved(CaseType c) {
    String f = SchemaLoader.reservedField(c);
    if (f != null) {
      throw fail(ErrorCode.NO_JSON_FORM, c.tag + " has a field named " + f + ", so it has no schema-based JSON form");
    }
  }

  static boolean isNull(Value j) {
    return j instanceof Value.Variant && ((Value.Variant) j).tag().equals("None");
  }

  /** Whether {@code s} is {@code -?(0|[1-9][0-9]*)}. */
  static boolean isDecimalInteger(String s) {
    int i = s.startsWith("-") ? 1 : 0;
    if (i == s.length() || s.charAt(i) == '0' && s.length() > i + 1) {
      return false;
    }
    for (; i < s.length(); i++) {
      if (s.charAt(i) < '0' || s.charAt(i) > '9') {
        return false;
      }
    }
    return true;
  }

  /** Whether {@code s} is a JSON number literal: {@code -?(0|[1-9][0-9]*)(\.[0-9]+)?([eE][+-]?[0-9]+)?}. */
  static boolean isJsonNumber(String s) {
    int[] i = {0};
    if (i[0] < s.length() && s.charAt(i[0]) == '-') {
      i[0]++;
    }
    if (i[0] < s.length() && s.charAt(i[0]) == '0') {
      i[0]++;
    } else if (digits(s, i) == 0) {
      return false;
    }
    if (i[0] < s.length() && s.charAt(i[0]) == '.') {
      i[0]++;
      if (digits(s, i) == 0) {
        return false;
      }
    }
    if (i[0] < s.length() && (s.charAt(i[0]) == 'e' || s.charAt(i[0]) == 'E')) {
      i[0]++;
      if (i[0] < s.length() && (s.charAt(i[0]) == '+' || s.charAt(i[0]) == '-')) {
        i[0]++;
      }
      if (digits(s, i) == 0) {
        return false;
      }
    }
    return i[0] == s.length();
  }

  private static int digits(String s, int[] i) {
    int start = i[0];
    while (i[0] < s.length() && s.charAt(i[0]) >= '0' && s.charAt(i[0]) <= '9') {
      i[0]++;
    }
    return i[0] - start;
  }

  /** A JSON number literal normalized (spec §2): the exponent as {@code e}, without {@code +} and leading zeros. */
  static String normalizeJsonNumber(String s) {
    int i = Math.max(s.indexOf('e'), s.indexOf('E'));
    if (i < 0) {
      return s;
    }
    String exp = s.substring(i + 1);
    boolean negative = exp.startsWith("-");
    int j = 0;
    while (j < exp.length() && (exp.charAt(j) == '+' || exp.charAt(j) == '-')) {
      j++;
    }
    while (j < exp.length() && exp.charAt(j) == '0') {
      j++;
    }
    exp = exp.substring(j);
    if (exp.isEmpty()) {
      return s.substring(0, i) + "e0";
    }
    return s.substring(0, i) + (negative ? "e-" : "e") + exp;
  }

  /** Canonical padded base64 (RFC 4648 §4) decoded, or null: no whitespace, no URL alphabet, zero pad bits. */
  static byte[] fromBase64(String s) {
    if (s.length() % 4 != 0) {
      return null;
    }
    byte[] b;
    try {
      b = Base64.getDecoder().decode(s);
    } catch (IllegalArgumentException e) {
      return null;
    }
    // The decoder ignores the pad bits: only the canonical text encodes back to itself.
    return Base64.getEncoder().encodeToString(b).equals(s) ? b : null;
  }

  /**
   * A short description of JSON (read as the import reads it) found where {@code t} is expected, for
   * messages: only its kind where the type holds a secret, which it may be (spec §15).
   */
  private static String describeJson(Value j, Typ t) {
    boolean hidden = t.holdsSecret();
    switch (j.kind()) {
      case STRING:
        return hidden ? "a string" : "the string " + SchemaText.quote(((Value.Text) j).value());
      case NUMBER:
        return hidden ? "a number" : "the number " + shortNumber(((Value.Number) j).literal());
      case ARRAY:
        return "an array";
      case RECORD:
        return ((Value.Record) j).size() == 0 ? "an empty object" : "an object";
      case VARIANT: {
        String tag = ((Value.Variant) j).tag();
        return tag.equals("True") ? "true" : tag.equals("False") ? "false" : "null";
      }
      default:
        return "nothing";
    }
  }
}
