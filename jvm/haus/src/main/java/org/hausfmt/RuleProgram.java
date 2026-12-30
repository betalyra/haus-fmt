package org.hausfmt;

import java.util.ArrayList;
import java.util.Arrays;
import java.util.HashMap;
import java.util.IdentityHashMap;
import java.util.List;
import java.util.Map;
import org.hausfmt.RuleAst.Expr;
import org.hausfmt.RuleAst.Node;
import org.hausfmt.RuleAst.Op;
import org.hausfmt.RuleKinds.Function;
import org.hausfmt.RuleKinds.Kind;
import org.hausfmt.SchemaSyntax.Fail;
import org.hausfmt.TypeRule.Condition;
import org.hausfmt.TypeRule.Domain;
import org.hausfmt.TypeRule.Elements;
import org.hausfmt.TypeRule.Literal;
import org.hausfmt.TypeRule.Operation;

/**
 * The conditions of one clause as a program (spec/rules.md §7.2): the same operator on the same
 * operands is one operation, wherever it stands, and a function's body is compiled once for each
 * distinct call. Each part is paid for before it is made. Calls, however long a chain of functions
 * is, wait on a list.
 *
 * <p>The 64-bit check (§6.5) is made along with it, once for each operation; it is a later step of
 * loading than the size of the clause, so its first failure is kept in {@link #failure}.
 */
final class RuleProgram {
  /** The literals of a schema file, each value once, and its sets. */
  static final class Literals {
    private final Map<Object, Literal> all = new HashMap<>();
    /** Those looked up before: a long one is compared once where it is written, not at each call of its function. */
    private final Map<RuleAst.Literal, Literal> written = new IdentityHashMap<>();
    private final Map<List<Object>, Elements> sets = new HashMap<>();

    /** Numbers are equal when their values are, strings when their characters are. */
    Literal of(RuleAst.Literal l) {
      return written.computeIfAbsent(l, w -> l.string() == null
          ? all.computeIfAbsent(l.number(), k -> Literal.of(l.number()))
          : all.computeIfAbsent(l.string(), k -> Literal.of(l.string())));
    }

    /** The elements of a set, looked up in {@code domain}: one for the same elements in the same order. */
    Elements set(Domain domain, List<RuleAst.Literal> items) {
      List<Object> key = new ArrayList<>(items.size() + 1);
      key.add(domain);
      for (RuleAst.Literal l : items) {
        key.add(of(l));
      }
      return sets.computeIfAbsent(key, k -> {
        // An integer beyond 64 bits, beside one of kind integer, is an error reported later (IN_SET).
        Literal[] literals = items.stream().filter(l -> domain != Domain.INTEGER || l.number().asElement() != null)
            .map(this::of).toArray(Literal[]::new);
        return new Elements(domain, literals, items.size());
      });
    }
  }

  /** A value of the program: a literal, an argument, a capture, or the result of an operation. */
  static final class Val {
    /** Its number: those of its operands are smaller. */
    final int id;
    final Kind kind;
    /** What it is, if it is a literal or the result of an operation on literals alone. */
    Literal literal;
    // An operation, and its operands.
    Op op;
    Domain domain;
    Val[] operands = NONE;
    Elements set;
    /** Its operations (§7.4), and the steps for each character of the arguments it reads (§7.5). */
    int weight;
    int steps;
    /** An argument whose characters are counted, or a text capture of one, also through {@code ??}; -1 if none. */
    int argument = -1;
    /** Whether it is the argument itself. */
    boolean whole;
    /** An integer's interval (§6.5). */
    long lo;
    long hi;
    /** Whether a condition needs it. */
    private boolean needed;
    /** Its place in a check's frame; -1 until something reads it. */
    int place = -1;

    private Val(int id, Kind kind) {
      this.id = id;
      this.kind = kind;
    }

    Val interval(long lo, long hi) {
      this.lo = lo;
      this.hi = hi;
      return this;
    }

    Val argument(int argument, boolean whole) {
      this.argument = argument;
      this.whole = whole;
      return this;
    }
  }

  private static final Val[] NONE = new Val[0];

  /** An operation or a call on operands: the same one is made once. */
  private static final class Key {
    final Object of;
    final Object with;
    final Val[] operands;

    Key(Object of, Object with, Val... operands) {
      this.of = of;
      this.with = with;
      this.operands = operands;
    }

    /** Another one in each process, so that no schema can choose collisions. */
    @Override
    public int hashCode() {
      int h = 31 * of.hashCode() + System.identityHashCode(with);
      for (Val v : operands) {
        h = SchemaTypes.SEED * h + v.id;
      }
      return h;
    }

    @Override
    public boolean equals(Object o) {
      if (!(o instanceof Key k) || k.of != of || k.with != with || k.operands.length != operands.length) {
        return false;
      }
      for (int i = 0; i < operands.length; i++) {
        if (k.operands[i] != operands[i]) {
          return false;
        }
      }
      return true;
    }
  }

  /** Pays entries for what is at an offset of the file. */
  interface Payer {
    /** For what was paid with the use of the named pattern it belongs to. */
    Payer PAID = (entries, pos) -> { };

    void pay(long entries, int pos);
  }

  private final RuleKinds functions;
  private final Literals literals;
  private final Map<Key, Val> known = new HashMap<>();
  private int count;
  /** The first failure of the 64-bit check, in source order; null if there is none. */
  Fail failure;

  // What the conditions need.
  private final List<Literal> read = new ArrayList<>(); // the literals, by place
  private final Map<Literal, Integer> readPlaces = new HashMap<>();
  private int size;
  private long operations;
  private final Map<Integer, Long> steps = new HashMap<>(); // per argument

  RuleProgram(RuleKinds functions, Literals literals) {
    this.functions = functions;
    this.literals = literals;
  }

  /** A new value: an argument, or a capture. */
  Val value(Kind kind) {
    return new Val(count++, kind);
  }

  /** An expression being compiled: the values of its nodes so far. */
  private static final class Frame {
    final Expr e;
    final Map<String, Val> env;
    final Val[] done;
    int next;
    /** The call whose result it is; null for the whole. */
    final Key call;

    Frame(Expr e, Map<String, Val> env, Key call) {
      this.e = e;
      this.env = env;
      this.done = new Val[e.nodes().size()];
      this.call = call;
    }
  }

  /**
   * The value of {@code root}, whose kinds are checked; {@code calls} holds those made for the same
   * conditions, a clause's, those of a use of a named pattern, or an end of a range: a call among
   * them pays once.
   */
  Val compile(Expr root, Map<String, Val> env, Map<Object, Val> calls, Payer payer) {
    payer.pay(root.entries(), root.pos());
    List<Frame> stack = new ArrayList<>();
    stack.add(new Frame(root, env, null));
    while (true) {
      Frame f = stack.get(stack.size() - 1);
      if (f.next == f.done.length) {
        Val v = f.done[f.next - 1];
        if (f.call == null) {
          return v;
        }
        calls.put(f.call, v);
        stack.remove(stack.size() - 1);
        continue;
      }
      Node n = f.e.nodes().get(f.next);
      functions.meter.step(RuleKinds.turns(n));
      if (n.op != Op.CALL) {
        f.done[f.next++] = node(n, f, root.pos());
        continue;
      }
      Val[] args = operands(n, f);
      for (Val a : args) {
        integer(a, root.pos());
      }
      Function callee = functions.callee(n);
      Key call = new Key(callee, null, args);
      Val result = calls.get(call);
      if (result != null) {
        f.done[f.next++] = result;
        continue;
      }
      payer.pay(callee.entries, n.pos);
      Map<String, Val> params = new HashMap<>();
      for (int i = 0; i < args.length; i++) {
        params.put(callee.def.params().get(i), args[i]);
      }
      stack.add(new Frame(callee.def.body(), params, call));
    }
  }

  private static Val[] operands(Node n, Frame f) {
    Val[] out = new Val[n.kids.length];
    for (int i = 0; i < out.length; i++) {
      out[i] = f.done[n.kids[i]];
    }
    return out;
  }

  private Val literal(RuleAst.Literal l) {
    Literal lit = literals.of(l);
    return known.computeIfAbsent(new Key(Op.NUMBER, lit), k -> {
      Val v = value(l.string() == null ? Kind.INTEGER : Kind.TEXT);
      v.literal = lit;
      return v;
    });
  }

  /** Checks that an operand taken as an integer fits 64 bits: a literal of any size may be compared with others. */
  void integer(Val v, int pos) {
    if (v.kind == Kind.INTEGER && v.literal != null && v.literal.number != null) {
      Long n = v.literal.number.asLong();
      if (n == null) {
        fail(pos, "a literal beyond 64 bits (write -9223372036854775807 - 1 for the least)");
      } else {
        v.interval(n, n);
      }
    }
  }

  private void fail(int pos, String msg) {
    if (failure == null) {
      failure = RuleKinds.invalid(pos, msg);
    }
  }

  private static Domain domain(Kind k) {
    return switch (k) {
      case TEXT -> Domain.TEXT;
      case INT, UINT64, DECIMAL -> Domain.EXACT;
      case FLOAT32, FLOAT64 -> Domain.FLOAT;
      default -> Domain.INTEGER;
    };
  }

  /** The value of a node that is no call; {@code pos}: where a failure is reported. */
  private Val node(Node n, Frame f, int pos) {
    switch (n.op) {
      case NUMBER, TEXT:
        return literal(n.literal());
      case NAME:
        return f.env.get(n.name);
      case HAS:
        return operation(Op.HAS, null, 1, 0, Kind.CONDITION, pos, f.env.get(n.name));
      case DEFAULT: {
        Val capture = f.env.get(n.name);
        Val d = literal(n.literal());
        integer(d, pos);
        return operation(Op.DEFAULT, null, 1, 0, capture.kind, pos, capture, d);
      }
      case IN_SET: {
        Val a = f.done[n.kids[0]];
        integer(a, pos);
        if (domain(a.kind) == Domain.INTEGER && n.literals.stream().anyMatch(l -> l.number().asElement() == null)) {
          fail(pos, "a literal of a set beyond 64 bits, which no integer equals");
        }
        Elements set = literals.set(domain(a.kind), n.literals);
        return operation(Op.IN_SET, set, set.steps, set.steps, Kind.CONDITION, pos, a);
      }
      default: {
        Val[] on = operands(n, f);
        boolean compared = false;
        for (Val v : on) {
          compared |= v.kind.comparedOnly();
        }
        for (Val v : on) {
          if (!compared) {
            integer(v, pos);
          }
        }
        boolean reads = n.op.compares() || n.op == Op.IN_RANGE;
        Kind kind = n.op == Op.IF ? on[1].kind
            : n.op == Op.LEN || n.op.ordinal() >= Op.ADD.ordinal() && n.op.ordinal() <= Op.MOD.ordinal() || n.op == Op.NEG
                ? Kind.INTEGER : Kind.CONDITION;
        return operation(n.op, null, 1, reads || n.op == Op.LEN ? 1 : 0, kind, pos, on);
      }
    }
  }

  /** The operation on these operands: the one there is, or a new one. */
  private Val operation(Op op, Elements set, int weight, int steps, Kind kind, int pos, Val... on) {
    Key key = new Key(op, set, on);
    Val v = known.get(key);
    if (v != null) {
      return v;
    }
    v = value(kind);
    v.op = op;
    v.operands = on;
    v.set = set;
    v.weight = weight;
    v.steps = steps;
    v.domain = Domain.INTEGER;
    for (Val o : on) {
      v.domain = domain(o.kind) != Domain.INTEGER ? domain(o.kind) : v.domain;
    }
    if (op == Op.DEFAULT) {
      v.argument(on[0].argument, false);
    }
    if (kind == Kind.INTEGER) {
      try {
        interval(v);
      } catch (ArithmeticException e) {
        fail(pos, "an integer expression may lie beyond 64 bits (rules.md §6.5)");
      }
    }
    Literal[] all = new Literal[on.length];
    boolean constant = failure == null;
    for (int i = 0; i < on.length; i++) {
      all[i] = on[i].literal;
      constant &= all[i] != null;
    }
    if (constant) {
      v.literal = TypeRule.constant(new Operation(op, v.domain, ~0, ~Math.min(1, on.length - 1), ~Math.min(2, on.length - 1),
          0, set, new int[0], 0), all);
    }
    known.put(key, v);
    return v;
  }

  /** The interval of an integer operation (§6.5): no tighter one is made. */
  private static void interval(Val v) {
    Val a = v.operands[0];
    Val b = v.operands[Math.min(1, v.operands.length - 1)];
    switch (v.op) {
      case LEN -> v.interval(0, TypeRule.LEN_MAX);
      case NEG -> v.interval(Math.negateExact(a.hi), Math.negateExact(a.lo));
      case ADD -> v.interval(Math.addExact(a.lo, b.lo), Math.addExact(a.hi, b.hi));
      case SUB -> v.interval(Math.subtractExact(a.lo, b.hi), Math.subtractExact(a.hi, b.lo));
      case MUL -> {
        long[] ends = {Math.multiplyExact(a.lo, b.lo), Math.multiplyExact(a.lo, b.hi), Math.multiplyExact(a.hi, b.lo),
            Math.multiplyExact(a.hi, b.hi)};
        Arrays.sort(ends);
        v.interval(ends[0], ends[3]);
      }
      case DIV -> v.interval(Math.floorDiv(a.lo, Math.max(b.lo, 1)), Math.floorDiv(a.hi, Math.max(b.lo, 1)));
      case MOD -> v.interval(0, Math.max(b.lo, 1) - 1);
      case IF -> v.interval(Math.min(b.lo, v.operands[2].lo), Math.max(b.hi, v.operands[2].hi));
      default -> v.interval(Math.min(a.lo, b.lo), Math.max(a.hi, b.hi)); // ??
    }
  }

  // ── What the conditions need ──

  /** Adds operations that no expression stands for (§7.4): an {@code is}, a capture, a nested binder. */
  void operations(long n) {
    operations += n;
  }

  /** The operations so far: each that a condition needs once, and those added. */
  long operations() {
    return operations;
  }

  /** Adds steps for each character of an argument (§7.5). */
  void steps(int argument, long n) {
    steps.merge(argument, n, Long::sum);
  }

  /** The steps for each character of an argument. */
  long steps(int argument) {
    return steps.getOrDefault(argument, 0L);
  }

  /** The places of a check's frame. */
  int size() {
    return size;
  }

  Literal[] literals() {
    return read.toArray(Literal[]::new);
  }

  /** The place of a value in a check's frame, a new one if it has none; below 0 for a literal. */
  int place(Val v) {
    if (v.literal != null) {
      Integer at = readPlaces.putIfAbsent(v.literal, read.size());
      if (at == null) {
        read.add(v.literal);
        return -read.size();
      }
      return ~at;
    }
    if (v.place < 0) {
      v.place = size++;
    }
    return v.place;
  }

  /**
   * Counts the operations that the result {@code v} of a condition needs and no condition before it
   * did, stopping above {@code most}: they are, in order, the operations of the condition.
   */
  List<Val> need(Val v, long most) {
    List<Val> out = new ArrayList<>();
    List<Val> work = new ArrayList<>(List.of(v));
    while (!work.isEmpty() && operations <= most) {
      Val x = work.remove(work.size() - 1);
      if (x.op == null || x.needed) {
        continue;
      }
      x.needed = true;
      operations += x.weight;
      int before = -1;
      for (Val o : x.operands) {
        work.add(o);
        // Once for an argument, also when several operands come from it; `len` of a capture reads nothing.
        if (o.argument >= 0 && o.argument != before && x.steps > 0 && (x.op != Op.LEN || o.whole)
            && (o.kind != Kind.UINT64 || x.op == Op.IN_SET)) {
          steps(o.argument, x.steps);
          before = o.argument;
        }
      }
      out.add(x);
    }
    out.sort((a, b) -> Integer.compare(a.id, b.id));
    return out;
  }

  /** The condition whose result is {@code v} and whose operations are {@code needed}; {@code floats}: those named in it. */
  Condition condition(Val v, List<Val> needed, String message, List<Val> floats) {
    functions.meter.step(1 + needed.size() + floats.size());
    List<Operation> run = new ArrayList<>();
    for (Val x : needed) {
      if (x.literal != null) {
        continue; // worked out already
      }
      int[] on = new int[3];
      for (int i = 0; i < on.length; i++) {
        on[i] = place(x.operands[Math.min(i, x.operands.length - 1)]);
      }
      int[] reads = x.steps == 0 || x.op == Op.LEN ? new int[0] : Arrays.stream(x.operands)
          .filter(o -> o.argument >= 0 && (o.kind != Kind.UINT64 || x.op == Op.IN_SET)).mapToInt(this::place).distinct().toArray();
      run.add(new Operation(x.op, x.domain, on[0], on[1], on[2], place(x), x.set, reads, x.steps));
    }
    return new Condition(run.toArray(Operation[]::new), place(v), message, floats.stream().mapToInt(this::place).toArray(), null);
  }
}
