package org.hausfmt;

import java.math.BigInteger;
import java.util.Arrays;
import java.util.Collections;
import java.util.IdentityHashMap;
import java.util.Map;
import java.util.Set;
import org.hausfmt.RuleAst.Op;

/**
 * A type's rule, compiled when its schema is loaded (spec/rules.md §9): it checks a value the
 * type's shape decoded and gives the message of the first failure, or null. Immutable and safe for
 * concurrent use; each check has a frame of its own.
 *
 * <p>The conditions of a clause are one list of operations (§7.2), each on literals, arguments,
 * captures and the results of operations before it, run at most once each: a loop over at most 96 of
 * them (§7.4), however deep a condition nests. Integers are exact: the load's 64-bit check (§6.5)
 * bounds them for every text within the default limits, and beyond those they are big integers.
 */
final class TypeRule {
  static final String DOES_NOT_MATCH = "does not match";
  static final String OUT_OF_RANGE = "a capture is out of its range";
  static final String DOES_NOT_HOLD = "a condition does not hold";

  /** The largest {@code len} that the 64-bit check of a loaded rule allows for (§6.5). */
  static final long LEN_MAX = 16_777_216;

  /** The tag clause, whose one argument is the tag; or null. */
  private final Clause tag;
  /** The case clauses by tag. */
  private final Map<String, Clause> cases;

  TypeRule(Clause tag, Map<String, Clause> cases) {
    this.tag = tag;
    this.cases = cases;
  }

  /** The message of the first failure of {@code v}, a value the type's shape decoded, or null (§9.1). */
  String check(Value v) {
    return check(v, new long[1]);
  }

  /** {@link #check(Value)}, the steps taken (§7.4, §7.5) added to {@code meter[0]}. */
  String check(Value v, long[] meter) {
    if (!(v instanceof Value.Variant x)) {
      return null;
    }
    if (tag != null) {
      String why = x.size() != 0 ? tag.rejects() : checkTag(x.tag(), meter);
      if (why != null) {
        return why;
      }
    }
    Clause c = cases.get(x.tag());
    return c == null ? null : c.check(x, null, meter);
  }

  /** The tag clause alone on a tag without payload, as an {@code @TYPE} line of a rules runner checks it (Appendix A). */
  String checkTag(String text, long[] meter) {
    return tag == null ? null : tag.check(null, text, meter);
  }

  // ── Literals ──

  /** A literal of the schema file: equal ones are one, so that two are compared by which they are (§7.2). */
  static final class Literal {
    final ExactNumber number;
    /** The number as an integer, where an operation takes one; as a float. */
    final long integer;
    final double real;
    final String text;
    /** The characters of the text. */
    final int characters;

    private Literal(ExactNumber number, long integer, double real, String text, int characters) {
      this.number = number;
      this.integer = integer;
      this.real = real;
      this.text = text;
      this.characters = characters;
    }

    static Literal of(ExactNumber n) {
      Long integer = n.asElement();
      return new Literal(n, integer == null ? 0 : integer, n.asDouble(), null, 0);
    }

    static Literal of(String text) {
      return new Literal(null, 0, 0, text, text.codePointCount(0, text.length()));
    }

    /** The result of an operation on literals: an integer, or a condition as 0 or 1. */
    static Literal of(long n) {
      return new Literal(null, n, 0, null, 0);
    }
  }

  /** The kinds of values that a comparison, a range or a set takes (§6.1). */
  enum Domain {
    INTEGER, TEXT, EXACT, FLOAT
  }

  /**
   * The elements of {@code in { … }}, sorted: a value is looked up by halving them (§7.4). Texts are
   * in order of their lengths first, so that a step mostly compares two numbers.
   */
  static final class Elements {
    private final Literal[] sorted;
    private final Set<Literal> all = Collections.newSetFromMap(new IdentityHashMap<>());
    private final Domain domain;
    /** The steps for each character of a text looked up (§7.5): one more than the times it is halved. */
    final int steps;

    /** {@code count}: the elements as they are written, equal ones too. */
    Elements(Domain domain, Literal[] items, int count) {
      this.domain = domain;
      this.steps = operations(count);
      this.sorted = Arrays.copyOf(items, items.length);
      Arrays.sort(sorted, switch (domain) {
        case INTEGER -> (a, b) -> Long.compare(a.integer, b.integer);
        case FLOAT -> (a, b) -> Double.compare(a.real + 0.0, b.real + 0.0);
        case EXACT -> (a, b) -> a.number.compareTo(b.number);
        case TEXT -> (a, b) -> a.text.length() != b.text.length() ? a.text.length() - b.text.length() : a.text.compareTo(b.text);
      });
      if (domain == Domain.TEXT) {
        all.addAll(Arrays.asList(items));
      }
    }

    /** The operations of looking a value up among {@code count} elements (§7.4). */
    static int operations(int count) {
      return 1 + (32 - Integer.numberOfLeadingZeros(count - 1));
    }

    private boolean holds(Frame f, int x) {
      if (domain == Domain.TEXT && f.object(x) instanceof Literal l) {
        return all.contains(l);
      }
      int lo = 0;
      int hi = sorted.length - 1;
      while (lo <= hi) {
        int mid = (lo + hi) >>> 1;
        Literal l = sorted[mid];
        int c = switch (domain) {
          case INTEGER -> Long.compare(l.integer, f.integer(x));
          case FLOAT -> Double.compare(l.real + 0.0, f.real(x) + 0.0);
          case EXACT -> l.number.compareTo(f.exact(x));
          case TEXT -> f.compare(l.text, x);
        };
        if (c == 0) {
          return true;
        }
        if (c < 0) {
          lo = mid + 1;
        } else {
          hi = mid - 1;
        }
      }
      return false;
    }
  }

  // ── A check ──

  /**
   * The values of one check. An operand is a place here or, below 0, a literal: {@code ~i} is the
   * i-th. An integer, or a condition as 0 or 1, is in {@code numbers}; a float there by its bits. A
   * text is a string in {@code objects}, or a {@link Literal}, and in {@code numbers} the region of
   * it that is meant; {@code lengths} has its characters, -1 if they aren't counted.
   */
  private static final class Frame {
    final Literal[] literals;
    final long[] numbers;
    final Object[] objects;
    final int[] lengths;
    final long[] meter;
    /** Whether an integer beyond 64 bits was put into {@code objects}. */
    private boolean beyond;

    Frame(Literal[] literals, int size, long[] meter) {
      this.literals = literals;
      this.numbers = new long[size];
      this.objects = new Object[size];
      this.lengths = new int[size];
      this.meter = meter;
    }

    long integer(int x) {
      return x < 0 ? literals[~x].integer : numbers[x];
    }

    /** Whether the integer at {@code x} lies beyond 64 bits. */
    boolean isWide(int x) {
      return beyond && object(x) instanceof BigInteger;
    }

    /** Puts an integer that may lie beyond 64 bits. */
    void wide(int to, BigInteger n) {
      objects[to] = n;
      numbers[to] = n.longValue();
      beyond = true;
    }

    /** The integer, also one beyond 64 bits. */
    BigInteger wide(int x) {
      return x >= 0 && objects[x] instanceof BigInteger n ? n : BigInteger.valueOf(integer(x));
    }

    double real(int x) {
      return x < 0 ? literals[~x].real : Double.longBitsToDouble(numbers[x]);
    }

    ExactNumber exact(int x) {
      return x < 0 ? literals[~x].number : (ExactNumber) objects[x];
    }

    Object object(int x) {
      return x < 0 ? literals[~x] : objects[x];
    }

    /** Puts the text of {@code s} between two places of a match, whose characters are known. */
    void text(int to, String s, long from, long end) {
      objects[to] = s;
      numbers[to] = from >>> 32 << 32 | end >>> 32;
      lengths[to] = (int) end - (int) from;
    }

    void copy(int x, int to) {
      if (x < 0) {
        objects[to] = literals[~x].text == null ? null : literals[~x];
        numbers[to] = literals[~x].integer;
      } else {
        objects[to] = objects[x];
        numbers[to] = numbers[x];
        lengths[to] = lengths[x];
      }
    }

    /** Compares a literal's text with the text at {@code x}, a region: by their lengths first. */
    int compare(String literal, int x) {
      String s = (String) objects[x];
      int from = (int) (numbers[x] >>> 32);
      int to = (int) numbers[x];
      return literal.length() != to - from ? literal.length() - (to - from) : literal.compareTo(s.substring(from, to));
    }

    /** Whether two texts are equal: two literals are if they are the same one. */
    boolean same(int a, int b) {
      Object x = object(a);
      Object y = object(b);
      if (x instanceof Literal l) {
        return y instanceof Literal m ? l == m : compare(l.text, b) == 0;
      }
      if (y instanceof Literal m) {
        return compare(m.text, a) == 0;
      }
      int from = (int) (numbers[a] >>> 32);
      int other = (int) (numbers[b] >>> 32);
      int length = (int) numbers[a] - from;
      return length == (int) numbers[b] - other && ((String) x).regionMatches(from, (String) y, other, length);
    }

    /** The characters of the text at {@code x}, counted where that isn't known. */
    long characters(int x) {
      if (object(x) instanceof Literal l) {
        return l.characters;
      }
      if (lengths[x] < 0) {
        String s = (String) objects[x];
        lengths[x] = s.codePointCount(0, s.length());
        meter[0] += lengths[x];
      }
      return lengths[x];
    }
  }

  // ── Operations ──

  /** One operation (§7.4), on operands of a frame; its result goes to the place {@code to}. */
  static final class Operation {
    private final Op op;
    /** What a comparison, a range or a set compares; of LEN, whether it is a text. */
    private final Domain domain;
    private final int a;
    private final int b;
    private final int c;
    private final int to;
    private final Elements set;
    /** The operands whose characters it reads (§7.5), and how many steps for each of them. */
    private final int[] read;
    private final int steps;

    Operation(Op op, Domain domain, int a, int b, int c, int to, Elements set, int[] read, int steps) {
      this.op = op;
      this.domain = domain;
      this.a = a;
      this.b = b;
      this.c = c;
      this.to = to;
      this.set = set;
      this.read = read;
      this.steps = steps;
    }

    private void run(Frame f) {
      switch (op) {
        case ADD, SUB, MUL, DIV, MOD, NEG -> integer(f);
        case LEN -> {
          // Of bytes, an array or a map, the number is the length already.
          long n = domain == Domain.TEXT ? f.characters(a) : f.numbers[a];
          f.numbers[to] = n;
          if (n > LEN_MAX) {
            f.wide(to, BigInteger.valueOf(n));
          }
        }
        case HAS -> f.numbers[to] = f.objects[a] == ABSENT ? 0 : 1;
        case DEFAULT -> f.copy(f.objects[a] == ABSENT ? b : a, to);
        case NOT -> f.numbers[to] = 1 - f.integer(a);
        case AND -> f.numbers[to] = f.integer(a) & f.integer(b);
        case OR -> f.numbers[to] = f.integer(a) | f.integer(b);
        case IF -> f.copy(f.integer(a) != 0 ? b : c, to);
        case IN_RANGE -> {
          meter(f);
          f.numbers[to] = compare(f, b, a) <= 0 && compare(f, a, c) <= 0 ? 1 : 0;
        }
        case IN_SET -> {
          meter(f);
          // An integer beyond 64 bits is no element.
          boolean wide = domain == Domain.INTEGER && f.isWide(a) && f.wide(a).bitLength() > 63;
          f.numbers[to] = !wide && set.holds(f, a) ? 1 : 0;
        }
        default -> {
          meter(f);
          f.numbers[to] = holds(f) ? 1 : 0;
        }
      }
    }

    /** Adds the characters of what it reads, which are digits or the bytes of a text's literal. */
    private void meter(Frame f) {
      for (int x : read) {
        Object o = f.object(x);
        if (o instanceof String) {
          f.meter[0] += steps * ((f.numbers[x] & 0xffffffffL) - (f.numbers[x] >>> 32));
        } else if (o instanceof ExactNumber n) {
          f.meter[0] += (long) steps * n.length();
        }
      }
    }

    private int compare(Frame f, int x, int y) {
      return switch (domain) {
        case INTEGER -> f.isWide(x) || f.isWide(y)
            ? f.wide(x).compareTo(f.wide(y)) : Long.compare(f.integer(x), f.integer(y));
        // No NaN gets here: it fails the condition first (§6.6); and -0 equals 0.
        case FLOAT -> Double.compare(f.real(x) + 0.0, f.real(y) + 0.0);
        case EXACT -> f.exact(x).compareTo(f.exact(y));
        case TEXT -> f.same(x, y) ? 0 : 1; // texts have no order (§6.2)
      };
    }

    private boolean holds(Frame f) {
      int o = compare(f, a, b);
      return switch (op) {
        case EQ -> o == 0;
        case NE -> o != 0;
        case LT -> o < 0;
        case LE -> o <= 0;
        case GT -> o > 0;
        default -> o >= 0;
      };
    }

    private void integer(Frame f) {
      if (!f.isWide(a) && !f.isWide(b)) {
        long x = f.integer(a);
        long y = f.integer(b);
        try {
          f.numbers[to] = switch (op) {
            case ADD -> Math.addExact(x, y);
            case SUB -> Math.subtractExact(x, y);
            case MUL -> Math.multiplyExact(x, y);
            case DIV -> Math.floorDiv(x, y);
            case MOD -> Math.floorMod(x, y);
            default -> Math.negateExact(x);
          };
          return;
        } catch (ArithmeticException e) {
          // Beyond 64 bits, which only a length over the default text limit can lead to.
        }
      }
      BigInteger x = f.wide(a);
      BigInteger y = f.wide(b);
      f.wide(to, switch (op) {
        case ADD -> x.add(y);
        case SUB -> x.subtract(y);
        case MUL -> x.multiply(y);
        case DIV -> x.subtract(x.mod(y)).divide(y);
        case MOD -> x.mod(y);
        default -> x.negate();
      });
    }
  }

  /** What stands in a frame's objects for a capture that took no part in the match. */
  private static final Object ABSENT = new Object();

  /** The value of an operation on literals alone: a literal too, so that no check computes it (§7.2). */
  static Literal constant(Operation o, Literal[] literals) {
    Frame f = new Frame(literals, 1, new long[1]);
    o.run(f);
    return Literal.of(f.numbers[0]);
  }

  // ── Clauses ──

  /** The kinds of values a binder name can have (§6.1). */
  enum Kind {
    INTEGER, TEXT, COUNT, EXACT, FLOAT32, FLOAT64
  }

  /** How a value inside the case's value is reached: argument {@code index} of the one at {@code from}, 0 being the case's own. */
  record Step(int from, int index) {}

  /** An argument that the clause reads: the value reached last by {@code step}, its kind, and its place in the frame. */
  record Argument(Step step, Kind kind, int to) {}

  /**
   * A condition: the operations it needs that none before it did, its result, and its message; the
   * floats named in it, whose NaN fails it (§6.6). An {@code is}: see {@link Match}.
   */
  record Condition(Operation[] operations, int result, String message, int[] floats, Match match) {
    /** An {@code is}. */
    static Condition of(Match match) {
      return new Condition(null, 0, null, null, match);
    }
  }

  /** {@code s is p}: the text, the bound of length first (-1 if none), the match, and the checks after it (§9.2). */
  record Match(int text, long bound, RuleAutomaton automaton, After[] after, String otherwise) {}

  /**
   * A check after a match, of the capture or the use of a named pattern with this slot, if it took
   * part: a capture's value goes to {@code to} (-1 if nothing reads it) and, if it is an integer, is
   * in {@code lo..hi}; a use's conditions hold, whose messages are null without {@code otherwise}.
   */
  record After(int slot, int to, boolean integer, long lo, long hi, Condition[] conditions) {}

  /** A clause, compiled. */
  static final class Clause {
    private final Step[] steps;
    private final Argument[] arguments;
    private final Condition[] conditions;
    private final Literal[] literals;
    private final int size;
    /** The operations it takes for a value (§7.4), which are metered at once. */
    private final int operations;
    /** The places of the largest match. */
    private final int places;

    /** {@code size}: the places of its frame. */
    Clause(Step[] steps, Argument[] arguments, Condition[] conditions, Literal[] literals, int size, int operations) {
      this.steps = steps;
      this.arguments = arguments;
      this.conditions = conditions;
      this.literals = literals;
      this.size = size;
      this.operations = operations;
      this.places = Arrays.stream(conditions).filter(c -> c.match != null).mapToInt(c -> 2 * c.match.automaton.slots).max().orElse(0);
    }

    /** The message for a value with a payload, which a tag clause rejects (§4.3). */
    private String rejects() {
      String otherwise = conditions[0].match.otherwise;
      return otherwise != null ? otherwise : DOES_NOT_MATCH;
    }

    /**
     * What a clause that names nothing of a value says of all of them: the message, or null. It is
     * worked out once, when the schema is loaded (§7.4).
     */
    Clause settled() {
      String why = check(new Value.Variant("T", new Value[0]), null, new long[1]);
      Condition[] fixed = why == null ? new Condition[0]
          : new Condition[] {new Condition(new Operation[0], ~0, why, new int[0], null)};
      return new Clause(new Step[0], new Argument[0], fixed, new Literal[] {Literal.of(0L)}, 0, 0);
    }

    /** The message of the first failure of {@code v}, or null; {@code tag} is the text of a tag clause instead. */
    private String check(Value.Variant v, String tag, long[] meter) {
      if (conditions.length == 0) {
        return null;
      }
      meter[0] += operations;
      Frame f = new Frame(literals, size, meter);
      if (tag != null) {
        put(f, new Value.Text(tag), arguments[0]);
      } else {
        Value[] reached = new Value[steps.length + 1];
        reached[0] = v;
        for (int i = 0; i < steps.length; i++) {
          reached[i + 1] = ((Value.Variant) reached[steps[i].from]).get(steps[i].index);
        }
        for (Argument a : arguments) {
          put(f, ((Value.Variant) reached[a.step.from]).get(a.step.index), a);
        }
      }
      long[] at = new long[places];
      for (Condition c : conditions) {
        String why = c.match == null ? holds(f, c) ? null : c.message : match(f, c.match, at);
        if (why != null) {
          return why;
        }
      }
      return null;
    }

    private static void put(Frame f, Value x, Argument a) {
      int to = a.to;
      switch (a.kind) {
        case TEXT -> {
          String s = ((Value.Text) x).value();
          f.objects[to] = s;
          f.numbers[to] = s.length();
          f.lengths[to] = -1;
        }
        case COUNT -> f.numbers[to] = switch (x.kind()) {
          case BYTES -> ((Value.Bytes) x).size();
          case ARRAY -> ((Value.Array) x).size();
          default -> ((Value.Record) x).size();
        };
        case INTEGER -> f.numbers[to] = Long.parseLong(((Value.Number) x).literal());
        case EXACT -> f.objects[to] = ExactNumber.of(((Value.Number) x).literal());
        default -> f.numbers[to] = Double.doubleToRawLongBits(real(x, a.kind == Kind.FLOAT32));
      }
    }

    /** The float a decoded {@code Float32} or {@code Float64} is (§2.3): a number, or NaN and the infinities. */
    private static double real(Value x, boolean single) {
      if (x instanceof Value.Variant t) {
        return switch (t.tag()) {
          case "NaN" -> Double.NaN;
          case "Infinity" -> Double.POSITIVE_INFINITY;
          default -> Double.NEGATIVE_INFINITY;
        };
      }
      String literal = ((Value.Number) x).literal();
      return single ? Float.parseFloat(literal) : Double.parseDouble(literal);
    }

    private static boolean holds(Frame f, Condition c) {
      for (int x : c.floats) {
        if (Double.isNaN(f.real(x))) {
          return false;
        }
      }
      for (Operation o : c.operations) {
        o.run(f);
      }
      return f.integer(c.result) != 0;
    }

    private static String match(Frame f, Match m, long[] places) {
      String s = (String) f.objects[m.text];
      if (m.bound >= 0 && s.length() > m.bound && longer(s, m.bound)) {
        return "longer than " + m.bound + " characters";
      }
      if (!m.automaton.match(s, places, 0, f.meter)) {
        return m.otherwise != null ? m.otherwise : DOES_NOT_MATCH;
      }
      for (After a : m.after) {
        long from = places[2 * a.slot];
        long to = places[2 * a.slot + 1];
        if (from < 0) {
          if (a.to >= 0) {
            f.objects[a.to] = ABSENT;
          }
          continue;
        }
        if (a.conditions != null) {
          for (Condition c : a.conditions) {
            if (!holds(f, c)) {
              return c.message != null ? c.message : m.otherwise != null ? m.otherwise : DOES_NOT_HOLD;
            }
          }
        } else if (a.integer) {
          long n = digits(s, (int) (from >>> 32), (int) (to >>> 32));
          if (n < a.lo || n > a.hi) {
            return m.otherwise != null ? m.otherwise : OUT_OF_RANGE;
          }
          if (a.to >= 0) {
            f.numbers[a.to] = n;
          }
        } else if (a.to >= 0) {
          f.text(a.to, s, from, to);
        }
      }
      return null;
    }

    /** Whether a text of more chars than {@code bound} has more characters, counted no further than that. */
    private static boolean longer(String s, long bound) {
      return s.length() > 2 * bound || s.codePointCount(0, s.length()) > bound;
    }

    /** The number that at most 18 digits spell (§5.4). */
    private static long digits(String s, int from, int to) {
      long n = 0;
      for (int i = from; i < to; i++) {
        n = 10 * n + s.charAt(i) - '0';
      }
      return n;
    }
  }
}
