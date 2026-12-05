package org.hausfmt;

import java.math.BigDecimal;
import java.math.BigInteger;
import java.util.Map;

/**
 * A type's rule, compiled when its schema is loaded (spec/rules.md §9): it checks a value the
 * type's shape decoded and gives the message of the first failure, or null. Immutable and safe for
 * concurrent use; each check has a frame of its own.
 *
 * <p>Expressions are trees of nodes with the functions inlined (their size is bounded by the
 * condition limit, §7.4) and evaluate in 64-bit integers, exact by the load's 64-bit check (§6.5).
 * Their depth is at most 128 levels after inlining (§7.5), so evaluation recurses safely.
 */
final class TypeRule {
  static final String DOES_NOT_MATCH = "does not match";
  static final String OUT_OF_RANGE = "a capture is out of its range";
  static final String DOES_NOT_HOLD = "a condition does not hold";

  /** The tag clause, or null. */
  final Pattern tagClause;
  /** The message of the tag clause: its otherwise, or null. */
  final String tagOtherwise;
  /** The case clauses by tag. */
  final Map<String, CaseClause> cases;
  /** The same, as arrays: a type has few clauses, found by comparing tags. */
  private final String[] caseTags;
  private final CaseClause[] caseClauses;

  TypeRule(Pattern tagClause, String tagOtherwise, Map<String, CaseClause> cases) {
    this.tagClause = tagClause;
    this.tagOtherwise = tagOtherwise;
    this.cases = cases;
    this.caseTags = cases.keySet().toArray(new String[0]);
    this.caseClauses = new CaseClause[caseTags.length];
    for (int i = 0; i < caseTags.length; i++) {
      caseClauses[i] = cases.get(caseTags[i]);
    }
  }

  /** The clause of the case {@code tag}, or null. */
  private CaseClause clause(String tag) {
    if (caseTags.length > 8) {
      return cases.get(tag);
    }
    for (int i = 0; i < caseTags.length; i++) {
      if (caseTags[i].equals(tag)) {
        return caseClauses[i];
      }
    }
    return null;
  }

  /** The message of the first failure of {@code v}, a value the type's shape decoded, or null (§9.1). */
  String check(Value v) {
    if (!(v instanceof Value.Variant x)) {
      return null;
    }
    if (tagClause != null) {
      String m = checkTag(x);
      if (m != null) {
        return m;
      }
    }
    CaseClause c = clause(x.tag());
    return c == null ? null : c.check(x);
  }

  /** The tag clause on {@code v}: a value without payload whose tag the pattern accepts (§4.3). */
  private String checkTag(Value.Variant v) {
    if (v.size() != 0) {
      return tagOtherwise != null ? tagOtherwise : DOES_NOT_MATCH;
    }
    return checkTagText(v.tag());
  }

  /** The tag clause on a tag, as an {@code @TYPE} line of a rules runner checks it (Appendix A). */
  String checkTagText(String tag) {
    if (tagClause == null) {
      return null;
    }
    return tagClause.check(tag, tagOtherwise, new Frame(tagClause.slots));
  }

  /** The clause of a case, as a {@code TYPE} line of a rules runner checks it: the case's one {@code String}. */
  String checkCaseText(String tag, String s) {
    Value.Variant v = new Value.Variant(tag, new Value[] {new Value.Text(s)});
    if (tagClause != null) {
      String m = checkTag(v);
      if (m != null) {
        return m;
      }
    }
    CaseClause c = cases.get(tag);
    return c == null ? null : c.check(v);
  }

  // ── Frames ──

  /**
   * The values of one check: integers, other values, and whether a capture took part. A text is
   * a region of a string: the string in {@code objs}, its start and end in {@code ints} ({@link
   * #region}), so that a capture is read in place.
   */
  static final class Frame {
    final long[] ints;
    final Object[] objs;
    final boolean[] present;

    Frame(int slots) {
      ints = new long[slots];
      objs = new Object[slots];
      present = new boolean[slots];
    }

    /** The region {@code [from, to)} as one long. */
    static long region(int from, int to) {
      return (long) from << 32 | to & 0xffffffffL;
    }

    void text(int slot, String s, int from, int to) {
      objs[slot] = s;
      ints[slot] = region(from, to);
      present[slot] = true;
    }
  }

  // ── Clauses ──

  /** How a binder name gets its value: the path of argument indexes into the case's value, and its kind. */
  record Bound(int[] path, Kind kind, int slot) {}

  /** The kinds of values a binder name can have (§6.1). */
  enum Kind {
    INT, TEXT, BYTES, BIG_INT, UINT64, DECIMAL, FLOAT32, FLOAT64
  }

  /** One step of a clause: an {@code s is p} or a condition. */
  abstract static class Step {
    /** The message of this step's failure, or null; it may set slots of {@code f}. */
    abstract String run(Frame f);
  }

  static final class CaseClause {
    final Bound[] bound;
    final Step[] steps;
    final int slots;

    CaseClause(Bound[] bound, Step[] steps, int slots) {
      this.bound = bound;
      this.steps = steps;
      this.slots = slots;
    }

    String check(Value.Variant v) {
      Frame f = new Frame(slots);
      for (Bound b : bound) {
        Value x = v;
        for (int i : b.path) {
          x = ((Value.Variant) x).get(i);
        }
        put(f, b, x);
      }
      for (Step s : steps) {
        String m = s.run(f);
        if (m != null) {
          return m;
        }
      }
      return null;
    }

    private static void put(Frame f, Bound b, Value x) {
      int slot = b.slot;
      switch (b.kind) {
        case TEXT -> {
          String s = ((Value.Text) x).value();
          f.objs[slot] = s;
          f.ints[slot] = s.length();
        }
        case BYTES -> f.ints[slot] = ((Value.Bytes) x).size();
        case INT -> f.ints[slot] = Long.parseLong(((Value.Number) x).literal());
        case BIG_INT, UINT64 -> f.objs[slot] = new BigInteger(((Value.Number) x).literal());
        case DECIMAL -> f.objs[slot] = new BigDecimal(((Value.Number) x).literal());
        case FLOAT32, FLOAT64 -> f.objs[slot] = floatOf(x, b.kind == Kind.FLOAT32);
      }
      f.present[slot] = true;
    }

    /** The float a decoded {@code Float32} or {@code Float64} is (§2.3): a number, or NaN and the infinities. */
    private static Double floatOf(Value x, boolean single) {
      if (x instanceof Value.Variant t) {
        return switch (t.tag()) {
          case "NaN" -> Double.NaN;
          case "Infinity" -> Double.POSITIVE_INFINITY;
          default -> Double.NEGATIVE_INFINITY;
        };
      }
      String lit = ((Value.Number) x).literal();
      return single ? (double) Float.parseFloat(lit) : Double.parseDouble(lit);
    }
  }

  /** {@code s is p}: length first, the match, the post-order checks; the captures go to the frame (§9.2). */
  static final class Match extends Step {
    final int textSlot;
    final Pattern pattern;
    final String otherwise;
    /** The bound N of length first, or -1. */
    final long bound;

    Match(int textSlot, Pattern pattern, String otherwise, long bound) {
      this.textSlot = textSlot;
      this.pattern = pattern;
      this.otherwise = otherwise;
      this.bound = bound;
    }

    @Override
    String run(Frame f) {
      String s = (String) f.objs[textSlot];
      if (bound >= 0 && s.length() > bound && s.codePointCount(0, s.length()) > bound) {
        return "longer than " + bound + " characters";
      }
      return pattern.check(s, otherwise, f);
    }
  }

  /** A condition: its message (never null), and the slots of the floats named in it, whose NaN fails it (§6.6). */
  static final class Condition extends Step {
    final Node.Cond expr;
    final String message;
    final int[] floatSlots;

    Condition(Node.Cond expr, String message, int[] floatSlots) {
      this.expr = expr;
      this.message = message;
      this.floatSlots = floatSlots;
    }

    @Override
    String run(Frame f) {
      for (int s : floatSlots) {
        if (((Double) f.objs[s]).isNaN()) {
          return message;
        }
      }
      return expr.eval(f) ? null : message;
    }
  }

  // ── Patterns ──

  /** A capture or a use of a named pattern with conditions in a pattern, in post-order (§9.2). */
  static final class Tag {
    final boolean marker;
    final boolean integer;
    final long lo;
    final long hi;
    /** A capture's slot in the frame, where the clause or a named pattern's conditions read it; -1 if no one does. */
    final int slot;
    /** A marker's conditions, on the frame, and their own messages (null without otherwise). */
    final Node.Cond[] conds;
    final String[] condMessages;

    Tag(boolean marker, boolean integer, long lo, long hi, int slot, Node.Cond[] conds, String[] condMessages) {
      this.marker = marker;
      this.integer = integer;
      this.lo = lo;
      this.hi = hi;
      this.slot = slot;
      this.conds = conds;
      this.condMessages = condMessages;
    }
  }

  /** A pattern with its automaton and its tags. */
  static final class Pattern {
    final RuleAutomaton.Matcher matcher;
    final Tag[] tags;
    /** The slots its tags take: a tag clause's frame. */
    final int slots;

    Pattern(RuleAutomaton.Matcher matcher, Tag[] tags, int slots) {
      this.matcher = matcher;
      this.tags = tags;
      this.slots = slots;
    }

    /**
     * Matches {@code s} and runs the checks of its tags in post-order, innermost first and left to
     * right: a capture's range, a named pattern's conditions after its body's (§9.2). The captures
     * that have a slot go to {@code f}. {@code otherwise} is the message of the {@code is} or tag
     * clause.
     */
    String check(String s, String otherwise, Frame f) {
      int[] at = matcher.match(s);
      if (at == null) {
        return otherwise != null ? otherwise : DOES_NOT_MATCH;
      }
      for (int t = 0; t < tags.length; t++) {
        int from = at[2 * t];
        if (from < 0) {
          continue;
        }
        Tag tag = tags[t];
        if (tag.marker) {
          Node.Cond[] conds = tag.conds;
          for (int i = 0; i < conds.length; i++) {
            if (!conds[i].eval(f)) {
              String own = tag.condMessages[i];
              return own != null ? own : otherwise != null ? otherwise : DOES_NOT_HOLD;
            }
          }
          continue;
        }
        int slot = tag.slot;
        if (tag.integer) {
          long v = digits(s, from, at[2 * t + 1]);
          if (v < tag.lo || v > tag.hi) {
            return otherwise != null ? otherwise : OUT_OF_RANGE;
          }
          if (slot >= 0) {
            f.ints[slot] = v;
            f.present[slot] = true;
          }
        } else if (slot >= 0) {
          f.text(slot, s, from, at[2 * t + 1]);
        }
      }
      return null;
    }

    private static long digits(String s, int from, int to) {
      long v = 0;
      for (int i = from; i < to; i++) {
        v = v * 10 + (s.charAt(i) - '0');
      }
      return v;
    }
  }

  // ── Expressions ──

  /** The nodes of compiled expressions, by kind (§6.1). */
  static final class Node {
    private Node() {}

    abstract static class Int {
      abstract long eval(Frame f);
    }

    abstract static class Cond {
      abstract boolean eval(Frame f);
    }

    abstract static class Text {
      abstract String eval(Frame f);

      /** Its length in code points. */
      long length(Frame f) {
        String s = eval(f);
        return s.codePointCount(0, s.length());
      }

      /** Whether it is the text {@code lit}. */
      boolean is(Frame f, String lit) {
        return eval(f).equals(lit);
      }
    }

    /** A {@code Bytes} binder name: only its length is read. */
    static final class Bytes {
      final int slot;

      Bytes(int slot) {
        this.slot = slot;
      }
    }

    /** A compared-only number: a binder name of {@code Int}, {@code UInt64}, {@code Decimal} or a float (§6.6). */
    static final class Num {
      final Kind kind;
      final int slot;

      Num(Kind kind, int slot) {
        this.kind = kind;
        this.slot = slot;
      }
    }
  }
}
