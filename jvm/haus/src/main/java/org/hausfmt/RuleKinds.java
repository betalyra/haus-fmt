package org.hausfmt;

import java.util.ArrayList;
import java.util.Arrays;
import java.util.HashMap;
import java.util.HashSet;
import java.util.List;
import java.util.Map;
import java.util.Set;
import org.hausfmt.RuleAst.Expr;
import org.hausfmt.RuleAst.Literal;
import org.hausfmt.RuleAst.Node;
import org.hausfmt.RuleAst.Op;
import org.hausfmt.SchemaSyntax.Fail;

/**
 * The functions of a schema file and the kinds of its expressions (spec/rules.md §6): each body is
 * checked once, at the function's first call, whatever calls it goes through, and nothing recurses.
 */
final class RuleKinds {
  /** The kinds of expressions (§6.1). */
  enum Kind {
    INTEGER("an integer"), FRACTION("a number with a fraction"), TEXT("a text"), BYTES("bytes"),
    COLLECTION("an array or a map"), CONDITION("a condition"), INT("an Int"), UINT64("a UInt64"),
    DECIMAL("a Decimal"), FLOAT32("a Float32"), FLOAT64("a Float64");

    final String text;

    Kind(String text) {
      this.text = text;
    }

    /** Whether it is a number that is only compared (§6.6). */
    boolean comparedOnly() {
      return ordinal() >= INT.ordinal();
    }

    boolean isFloat() {
      return this == FLOAT32 || this == FLOAT64;
    }
  }

  /** A name in scope: a binder's name, a capture, or a parameter; whether a capture may be absent (§5.4). */
  record Name(Kind kind, boolean capture, boolean absent) {}

  /** A function, and the kinds that its first call gives its parameters and its body (§6.4). */
  static final class Function {
    final RuleAst.FnDef def;
    /** What its body adds to the load cost for each distinct call (§7.2). */
    final long entries;
    private Kind[] kinds;
    private Kind result;
    private boolean called;

    Function(RuleAst.FnDef def) {
      this.def = def;
      this.entries = def.body().entries();
    }
  }

  private final Map<String, Function> functions = new HashMap<>();
  /** Counts the steps of loading. */
  final LoadMeter meter;

  RuleKinds(LoadMeter meter) {
    this.meter = meter;
  }

  /** How many operands, arguments or elements a pass over a node goes through, and the node. */
  static int turns(Node n) {
    return 1 + n.kids.length + (n.literals == null ? 0 : n.literals.size());
  }

  static Fail invalid(int pos, String msg) {
    return new Fail(pos, ErrorCode.RULE_INVALID, msg);
  }

  /** Adds a function whose name is new: its parameters, and its body, checked as far as it goes without a call. */
  void define(RuleAst.FnDef d) {
    Set<String> params = new HashSet<>();
    meter.step(d.params().size() + d.body().nodes().size());
    for (int i = 0; i < d.params().size(); i++) {
      if (!params.add(d.params().get(i))) {
        throw invalid(d.paramPos().get(i), "parameter " + SchemaText.quote(d.params().get(i)) + " appears twice");
      }
    }
    for (Node n : d.body().nodes()) {
      switch (n.op) {
        case NAME -> {
          if (!params.contains(n.name)) {
            throw invalid(n.pos, SchemaText.quote(n.name) + " is not a parameter of " + SchemaText.quote(d.name())
                + ": a body uses its parameters, len and functions defined before it");
          }
        }
        case CALL -> callee(n).called = true;
        case HAS, DEFAULT -> throw invalid(n.pos, "has and ?? apply to captures, which a function's body doesn't see");
        case LEN -> one(n);
        case MUL, DIV, MOD -> literals(n, d.body().nodes());
        default -> { }
      }
    }
    functions.put(d.name(), new Function(d));
  }

  /** The function a call calls: defined before, with as many arguments as it has parameters. */
  Function callee(Node call) {
    Function f = functions.get(call.name);
    if (f == null) {
      throw invalid(call.pos, SchemaText.quote(call.name) + " is not a function defined before");
    }
    if (f.def.params().size() != call.kids.length) {
      throw invalid(call.pos, SchemaText.quote(call.name) + " takes " + f.def.params().size() + " argument(s), found "
          + call.kids.length);
    }
    return f;
  }

  /** Reports the first function in source order that no definition calls (§6.4). */
  void uncalled(List<RuleAst.Def> defs) {
    for (RuleAst.Def d : defs) {
      if (d instanceof RuleAst.FnDef && !functions.get(d.name()).called) {
        throw invalid(d.namePos(), "the function " + SchemaText.quote(d.name()) + " is called by no definition of the file");
      }
    }
  }

  private static void one(Node len) {
    if (len.kids.length != 1) {
      throw invalid(len.pos, "len takes one argument");
    }
  }

  /** The literals that {@code *}, {@code div} and {@code mod} take (§6.2). */
  private static void literals(Node n, List<Node> nodes) {
    Node a = nodes.get(n.kids[0]);
    Node b = nodes.get(n.kids[1]);
    if (n.op == Op.MUL) {
      if (!a.isNumber() && !b.isNumber()) {
        throw invalid(b.pos, "* takes a number literal on one side (3, -3; (3) is no literal)");
      }
    } else if (!b.isNumber() || b.literal().minus() || b.literal().number().equals(ZERO)) {
      throw invalid(b.pos, n.op.text + " takes a positive number literal on its right");
    }
  }

  private static final ExactNumber ZERO = ExactNumber.of("0");

  /** An expression being checked: the kinds of its nodes so far. */
  private static final class Frame {
    final Expr e;
    final Map<String, Name> env;
    final Kind[] kinds;
    int next;
    /** The function whose body it is, and the call that is checked with it; null for the whole. */
    final Function function;
    final int call;

    Frame(Expr e, Map<String, Name> env, Function function, int call) {
      this.e = e;
      this.env = env;
      this.kinds = new Kind[e.nodes().size()];
      this.function = function;
      this.call = call;
    }

    Fail wrong(Node n, String msg) {
      return function == null ? invalid(n.pos, msg) : invalid(call, msg + " (in the body of the function called here)");
    }
  }

  /**
   * The kind of {@code root} in {@code env}, or a {@code rule-invalid} error. A function's parameters
   * take their kinds at its first call, arguments before the call, where its body is checked; every
   * later call passes the same kinds (§6.4).
   */
  Kind of(Expr root, Map<String, Name> env) {
    List<Frame> stack = new ArrayList<>();
    stack.add(new Frame(root, env, null, 0));
    while (true) {
      Frame f = stack.get(stack.size() - 1);
      if (f.next == f.kinds.length) {
        Kind k = f.kinds[f.next - 1];
        if (f.function == null) {
          return k;
        }
        f.function.result = k;
        stack.remove(stack.size() - 1);
        continue;
      }
      Node n = f.e.nodes().get(f.next);
      meter.step(turns(n));
      if (n.op != Op.CALL) {
        f.kinds[f.next++] = kind(n, f);
        continue;
      }
      Function callee = callee(n);
      Kind[] args = new Kind[n.kids.length];
      for (int i = 0; i < args.length; i++) {
        args[i] = f.kinds[n.kids[i]];
        if (args[i] == Kind.FRACTION) {
          throw f.wrong(f.e.nodes().get(n.kids[i]), "a number with a fraction is only compared with a Decimal");
        }
      }
      if (callee.kinds == null) {
        callee.kinds = args;
        callee.called = true;
        Map<String, Name> params = new HashMap<>();
        for (int i = 0; i < args.length; i++) {
          params.put(callee.def.params().get(i), new Name(args[i], false, false));
        }
        stack.add(new Frame(callee.def.body(), params, callee, f.function == null ? n.pos : f.call));
        continue;
      }
      if (!Arrays.equals(callee.kinds, args)) {
        throw f.wrong(n, SchemaText.quote(n.name) + " was first called with arguments of other kinds: a parameter has one kind");
      }
      f.kinds[f.next++] = callee.result;
    }
  }

  private static Kind kind(Node n, Frame f) {
    List<Node> nodes = f.e.nodes();
    Kind a = n.kids.length > 0 ? f.kinds[n.kids[0]] : null;
    Kind b = n.kids.length > 1 ? f.kinds[n.kids[1]] : null;
    switch (n.op) {
      case NUMBER:
        return n.literal().fraction() ? Kind.FRACTION : Kind.INTEGER;
      case TEXT:
        return Kind.TEXT;
      case NAME: {
        Name x = f.env.get(n.name);
        if (x == null) {
          throw f.wrong(n, SchemaText.quote(n.name) + " is not a name in scope here");
        }
        if (x.absent) {
          String name = SchemaText.quote(n.name);
          throw f.wrong(n, "the capture " + name + " may be absent: use has(" + name + ") or " + name + " ?? default");
        }
        return x.kind;
      }
      case HAS: {
        Name x = n.name == null ? null : f.env.get(n.name);
        if (x == null || !x.capture) {
          throw f.wrong(n, "has takes the name of a capture");
        }
        return Kind.CONDITION;
      }
      case DEFAULT: {
        Name x = f.env.get(n.name);
        if (x == null || !x.capture) {
          throw f.wrong(n, "?? applies to a capture");
        }
        Literal d = n.literal();
        if (x.kind == Kind.INTEGER ? d.number() == null || d.fraction() : d.string() == null) {
          throw f.wrong(n, "the default of a capture is " + (x.kind == Kind.INTEGER ? "an integer" : "a string") + " literal");
        }
        return x.kind;
      }
      case NEG:
        need(n, f, Kind.INTEGER, "integers");
        return Kind.INTEGER;
      case ADD, SUB, MUL, DIV, MOD:
        need(n, f, Kind.INTEGER, "integers");
        if (n.op != Op.ADD && n.op != Op.SUB) {
          literals(n, nodes);
        }
        return Kind.INTEGER;
      case NOT, AND, OR:
        need(n, f, Kind.CONDITION, "conditions");
        return Kind.CONDITION;
      case LEN:
        one(n);
        if (a != Kind.TEXT && a != Kind.BYTES && a != Kind.COLLECTION) {
          throw f.wrong(n, "len takes a text, bytes, an array or a map, found " + a.text);
        }
        return Kind.INTEGER;
      case IF:
        if (a != Kind.CONDITION) {
          throw f.wrong(n, "if takes a condition, found " + a.text);
        }
        if (b != f.kinds[n.kids[2]] || b != Kind.INTEGER && b != Kind.CONDITION) {
          throw f.wrong(n, "the branches of an if are two integers or two conditions");
        }
        return b;
      case IN_RANGE:
        for (int i = 1; i < 3; i++) {
          Node end = nodes.get(n.kids[i]);
          boolean integers = a == Kind.INTEGER && f.kinds[n.kids[i]] == Kind.INTEGER;
          if (!integers && !(a.comparedOnly() && end.isNumber() && fits(a, end.literal(), n, f))) {
            throw f.wrong(n, "in a..b takes an integer and integer ends, or a compared-only number and number literals");
          }
        }
        return Kind.CONDITION;
      case IN_SET:
        for (Literal l : n.literals) {
          boolean ok = a == Kind.TEXT ? l.string() != null
              : l.number() != null && (a == Kind.INTEGER ? !l.fraction() : a.comparedOnly() && fits(a, l, n, f));
          if (!ok) {
            throw f.wrong(n, "a set for " + a.text + " holds literals of its kind");
          }
        }
        return Kind.CONDITION;
      default: {
        boolean ordered = n.op != Op.EQ && n.op != Op.NE;
        Node x = nodes.get(n.kids[0]);
        Node y = nodes.get(n.kids[1]);
        boolean ok = a == b && (a == Kind.INTEGER || a == Kind.TEXT && !ordered || a.comparedOnly())
            || a.comparedOnly() && y.isNumber() && fits(a, y.literal(), n, f)
            || b.comparedOnly() && x.isNumber() && fits(b, x.literal(), n, f);
        if (!ok) {
          throw f.wrong(n, n.op.text + " can't compare " + a.text + " with " + b.text);
        }
        return Kind.CONDITION;
      }
    }
  }

  private static void need(Node n, Frame f, Kind want, String what) {
    for (int k : n.kids) {
      if (f.kinds[k] != want) {
        throw f.wrong(n, n.op.text + " takes " + what + ", found " + f.kinds[k].text);
      }
    }
  }

  private static final ExactNumber TWO_53 = ExactNumber.of("9007199254740992");
  private static final ExactNumber TWO_24 = ExactNumber.of("16777216");

  /**
   * Whether a literal can be compared with a compared-only number: one with a fraction only with a
   * Decimal, and with a float only one that the float type holds exactly (§6.6).
   */
  private static boolean fits(Kind k, Literal l, Node n, Frame f) {
    if (l.fraction() && k != Kind.DECIMAL) {
      return false;
    }
    ExactNumber max = k == Kind.FLOAT64 ? TWO_53 : k == Kind.FLOAT32 ? TWO_24 : null;
    if (max != null && (l.number().compareTo(max) > 0 || l.number().compareTo(max.negate()) < 0)) {
      throw f.wrong(n, "a literal compared with " + k.text + " is at most " + (k == Kind.FLOAT64 ? "2^53" : "2^24")
          + " in magnitude, so that the float holds it exactly");
    }
    return true;
  }
}
