package org.hausfmt;

import java.math.BigInteger;
import java.util.ArrayList;
import java.util.HashMap;
import java.util.HashSet;
import java.util.IdentityHashMap;
import java.util.LinkedHashMap;
import java.util.List;
import java.util.Map;
import java.util.Set;
import org.hausfmt.RuleAst.Binder;
import org.hausfmt.RuleAst.Clause;
import org.hausfmt.RuleAst.Cond;
import org.hausfmt.RuleAst.Expr;
import org.hausfmt.RuleAst.Op;
import org.hausfmt.RuleAst.Pat;
import org.hausfmt.RuleAst.Sub;
import org.hausfmt.SchemaSyntax.Fail;
import org.hausfmt.SchemaSyntax.TypeDef;
import org.hausfmt.SchemaTypes.CaseType;
import org.hausfmt.SchemaTypes.Typ;

/**
 * Loads the rules of one schema file (spec/rules.md §8): its definitions in source order, the
 * steps of each in order, then the functions that no definition calls; the first error is thrown
 * as a {@link Fail} at its place. What passes is compiled: a {@link TypeRule} per type with a
 * rule.
 *
 * <p>Steps 2 and 3 read trees as deep as the text (the reader has no depth limit) with stacks of
 * their own ({@link RuleWalk}, and the kind checker's frames); the later steps, the compiler and
 * the rules themselves recurse, on trees the size step has bounded to 128 levels after inlining.
 */
final class RuleCheck {
  /** What a file's rules need of its types, which the schema loader resolved. */
  interface Shapes {
    /** The type of a definition: its body, or null where it can't be resolved (a rules runner, Appendix A). */
    Typ body(TypeDef def);

    /** Why {@code v} is not a value of the definition's shape, decoded without rules (§4.4), or null. */
    String example(TypeDef def, Value v);

    /** Whether the file is read by a rules runner, which reports a type defined twice as {@code rule-invalid}. */
    boolean runner();
  }

  // ── Limits (§7) ──

  static final int POSITIONS = 1024;
  static final int TAGGED_POSITIONS = 256;
  static final int COUNT = 255;
  static final int PATTERN_NODES = 65_536;
  static final int CAPTURES = 32;
  static final int DIGITS = 18;
  static final int CONDITION_NODES = 4096;
  static final int IS_PER_CLAUSE = 256;
  static final int FN_PARAMS = 32;
  static final int CHARS_RUNS = 4096;
  static final int NESTING = 128;
  static final int EXAMPLES = 64;

  private static int binderDepth(RuleAst.Binder b) {
    int best = 0;
    java.util.ArrayDeque<RuleAst.Binder> bq = new java.util.ArrayDeque<>();
    java.util.ArrayDeque<Integer> dq = new java.util.ArrayDeque<>();
    bq.push(b);
    dq.push(0);
    while (!bq.isEmpty()) {
      RuleAst.Binder cur = bq.pop();
      int d = dq.pop();
      if (d > best) best = d;
      for (RuleAst.Sub s : cur.subs()) {
        if (s.nested() != null) {
          bq.push(s.nested());
          dq.push(d + 1);
        }
      }
    }
    return best;
  }
  /**
   * The load cost of one schema's patterns (§7.8): the sum of N + P × (P + R) over the uses of every file it loads
   * (the entry file, its imports, the standard modules and the packages it reaches, each once).
   */
  static final long LOAD_COST = 1L << 24;
  /** The characters of a text ({@code by}, {@code otherwise}), code points after escapes (§4.1). */
  static final int TEXT = 512;
  /** The string limit of core §7, the interval of {@code len} (§6.5). */
  static final long STRING_LIMIT = 16_777_216;

  /** Counts saturate here, far beyond every limit (§7.1). */
  private static final long CAP = 1L << 40;

  static long add(long a, long b) {
    return Math.min(CAP, a + b);
  }

  static long mul(long a, long b) {
    if (a == 0 || b == 0) {
      return 0;
    }
    return a > CAP / b ? CAP : Math.min(CAP, a * b);
  }

  private static long sat(BigInteger n) {
    return n.compareTo(BigInteger.valueOf(CAP)) >= 0 ? CAP : n.longValue();
  }

  // ── Kinds (§6.1) ──

  enum Kind {
    INT("an integer"), TEXT("a text"), BYTES("bytes"), COND("a condition"), N_INT("an Int"), N_UINT64("a UInt64"),
    N_DECIMAL("a Decimal"), N_F32("a Float32"), N_F64("a Float64");

    final String text;

    Kind(String text) {
      this.text = text;
    }

    boolean comparedOnly() {
      return ordinal() >= N_INT.ordinal();
    }

    boolean isFloat() {
      return this == N_F32 || this == N_F64;
    }
  }

  static final int BINDER = 0;
  static final int CAPTURE = 1;
  static final int PARAM = 2;

  /** A name in scope: a binder's name, a capture or a parameter. */
  static final class Name {
    final Kind kind;
    final int role;
    final boolean absent;
    /** An integer binder name's or capture's interval (§6.5). */
    long lo;
    long hi;
    /** A binder name: its path into the case's value; a capture: its node. */
    int[] path;
    RuleAst.Cap cap;
    int slot = -1;

    Name(Kind kind, int role, boolean absent) {
      this.kind = kind;
      this.role = role;
      this.absent = absent;
    }
  }

  /** A function: its definition, and its node and depth counts as linear forms of its arguments' (§7.4, §7.5). */
  static final class Fn {
    final RuleAst.FnDef def;
    final Map<String, Integer> index = new HashMap<>();
    /** {@code [base, c₀, c₁, …]}: nodes of a call are base + Σ max(cⱼ, 1)·nodes(aⱼ) (cⱼ = 0: counted once). */
    long[] nodes;
    /** {@code [D, d₀, d₁, …]}: depth of the body, and the deepest level of each parameter, -1 if unused. */
    long[] depth;
    /** Its parameters' kinds, fixed at its first call, and its body's kind; null before (§6.4). */
    Kind[] kinds;
    Kind result;

    Fn(RuleAst.FnDef def) {
      this.def = def;
      for (int i = 0; i < def.params().size(); i++) {
        index.put(def.params().get(i), i);
      }
    }
  }

  /** What a pattern is, after its named patterns are inlined. */
  record PInfo(boolean nullable, boolean digits, long longest, long bound, long positions, long nodes, long captures,
      long depth, long condNodes) {}

  /** A capture written in a pattern (not one of its named patterns'). */
  record Capture(String name, RuleAst.Cap cap, boolean absent) {}

  /** A named pattern, checked. */
  static final class NamedPat {
    final RuleAst.PatDef def;
    final PInfo body;
    final List<Capture> captures;
    /** Its captures and the marker of its conditions: what a use counts (§7.3). */
    final long tags;
    final long bound;
    final long condNodes;
    final Map<String, Name> env;

    NamedPat(RuleAst.PatDef def, PInfo body, List<Capture> captures, long bound, long condNodes, Map<String, Name> env) {
      this.def = def;
      this.body = body;
      this.captures = captures;
      this.tags = add(body.captures(), def.conds().isEmpty() ? 0 : 1);
      this.bound = bound;
      this.condNodes = condNodes;
      this.env = env;
    }

    boolean marker() {
      return !def.conds().isEmpty();
    }
  }

  private final Shapes shapes;
  private final Map<String, int[]> sets = new HashMap<>();
  final Map<String, NamedPat> patterns = new HashMap<>();
  final Map<String, Fn> fns = new HashMap<>();
  private final Set<String> defined = new HashSet<>();
  private final Set<String> typeNames = new HashSet<>();
  /** The evaluated range of each integer capture (§5.4). */
  final Map<RuleAst.Cap, long[]> ranges = new IdentityHashMap<>();
  /** The runs of each named pattern's body (§7.8's R), named patterns inlined. */
  private final Map<String, Long> patternRuns = new HashMap<>();
  /** The schema's load cost so far (§7.8), this file's uses added, saturating just above the limit: one cell. */
  private final long[] cost;

  private RuleCheck(Shapes shapes, long[] cost) {
    this.shapes = shapes;
    this.cost = cost;
    sets.put("digit", new int[] {'0', '9'});
    sets.put("upper", new int[] {'A', 'Z'});
    sets.put("lower", new int[] {'a', 'z'});
    sets.put("alpha", new int[] {'A', 'Z', 'a', 'z'});
    sets.put("alnum", new int[] {'0', '9', 'A', 'Z', 'a', 'z'});
  }

  /** Checks the rules of a file and compiles them: the rule of each type that has one; the file has a budget alone. */
  static Map<TypeDef, TypeRule> check(SchemaSyntax.File f, Shapes shapes) {
    return check(f, shapes, new long[1]);
  }

  /**
   * Checks the rules of a file and compiles them: the rule of each type that has one. {@code cost[0]} is the load
   * cost of the schema's files checked before this one (§7.8: one budget per schema); this file's uses are added.
   */
  static Map<TypeDef, TypeRule> check(SchemaSyntax.File f, Shapes shapes, long[] cost) {
    RuleCheck c = new RuleCheck(shapes, cost);
    Map<TypeDef, TypeRule> out = new LinkedHashMap<>();
    for (Object o : f.order) {
      if (o instanceof RuleAst.CharsDef d) {
        c.chars(d);
      } else if (o instanceof RuleAst.FnDef d) {
        c.fn(d);
      } else if (o instanceof RuleAst.PatDef d) {
        c.pattern(d);
      } else {
        TypeDef d = (TypeDef) o;
        if (shapes.runner() && !c.typeNames.add(d.name)) {
          throw invalid(d.pos, "type " + d.name + " is defined twice");
        }
        if (d.rule != null) {
          out.put(d, c.type(d));
        }
      }
    }
    c.uncalled(f);
    return out;
  }

  static Fail invalid(int pos, String msg) {
    return new Fail(pos, ErrorCode.RULE_INVALID, msg);
  }

  static Fail tooLarge(int pos, String msg) {
    return new Fail(pos, ErrorCode.RULE_TOO_LARGE, msg);
  }

  private void define(RuleAst.Def d) {
    if (!defined.add(d.name())) {
      throw invalid(d.namePos(), d.name() + " is defined twice (character sets, patterns and functions share one namespace)");
    }
  }

  // ── Character sets (§5.2) ──

  private void chars(RuleAst.CharsDef d) {
    define(d);
    List<int[]> parts = new ArrayList<>();
    int runs = 0;
    for (RuleAst.CItem item : d.items()) {
      if (item.ref() != null) {
        int[] set = sets.get(item.ref());
        if (set == null) {
          throw invalid(item.pos(), item.ref() + " is not a character set defined before");
        }
        runs += set.length / 2;
        if (runs > CHARS_RUNS) {
          throw tooLarge(d.pos(), "character set " + d.name() + " expands to more than " + CHARS_RUNS + " runs");
        }
        parts.add(set);
      } else if (item.to() != null) {
        int[] r = range(item.pos(), item.from(), item.to());
        runs += 1;
        if (runs > CHARS_RUNS) {
          throw tooLarge(d.pos(), "character set " + d.name() + " expands to more than " + CHARS_RUNS + " runs");
        }
        parts.add(r);
      } else {
        if (item.from().codePointCount(0, item.from().length()) != 1) {
          throw invalid(item.pos(), "an item of a character set is one character");
        }
        runs += 1;
        if (runs > CHARS_RUNS) {
          throw tooLarge(d.pos(), "character set " + d.name() + " expands to more than " + CHARS_RUNS + " runs");
        }
        int cp = item.from().codePointAt(0);
        parts.add(new int[] {cp, cp});
      }
    }
    sets.put(d.name(), union(parts));
  }

  /** A range of characters {@code "a".."f"} (§5.1). */
  private static int[] range(int pos, String from, String to) {
    if (from.codePointCount(0, from.length()) != 1 || to.codePointCount(0, to.length()) != 1) {
      throw invalid(pos, "each end of a range of characters is one character");
    }
    int a = from.codePointAt(0);
    int b = to.codePointAt(0);
    boolean same = a >= '0' && a <= '9' && b >= '0' && b <= '9' || a >= 'a' && a <= 'z' && b >= 'a' && b <= 'z'
        || a >= 'A' && a <= 'Z' && b >= 'A' && b <= 'Z' || a >= 0x80 && b >= 0x80;
    if (!same) {
      throw invalid(pos, "the ends of a range of characters are both digits, both lowercase or both uppercase ASCII"
          + " letters, or both beyond ASCII");
    }
    if (a > b) {
      throw invalid(pos, "a range of characters runs from the smaller end to the larger");
    }
    return new int[] {a, b};
  }

  /** The union of sets of ranges, sorted and merged. */
  private static int[] union(List<int[]> parts) {
    List<int[]> rs = new ArrayList<>();
    for (int[] p : parts) {
      for (int i = 0; i < p.length; i += 2) {
        rs.add(new int[] {p[i], p[i + 1]});
      }
    }
    rs.sort((x, y) -> Integer.compare(x[0], y[0]));
    List<Integer> out = new ArrayList<>();
    for (int[] r : rs) {
      int n = out.size();
      if (n > 0 && r[0] <= out.get(n - 1) + 1) {
        out.set(n - 1, Math.max(out.get(n - 1), r[1]));
      } else {
        out.add(r[0]);
        out.add(r[1]);
      }
    }
    return out.stream().mapToInt(Integer::intValue).toArray();
  }

  private static boolean digitsOnly(int[] set) {
    for (int i = 0; i < set.length; i += 2) {
      if (set[i] < '0' || set[i + 1] > '9') {
        return false;
      }
    }
    return true;
  }

  // ── Functions (§6.4) ──

  private void fn(RuleAst.FnDef d) {
    define(d);
    Set<String> params = new HashSet<>();
    for (int i = 0; i < d.params().size(); i++) {
      if (!params.add(d.params().get(i))) {
        throw invalid(d.paramPos().get(i), "parameter " + d.params().get(i) + " appears twice");
      }
    }
    RuleWalk.eachExpr(d.body(), e -> {
      if (e instanceof RuleAst.Name n && !params.contains(n.name())) {
        throw invalid(n.pos(), n.name() + " is not a parameter of " + d.name() + ": a body uses its parameters, len and"
            + " functions defined before it");
      }
      if (e instanceof RuleAst.Call c) {
        callee(c);
      }
      if (e instanceof RuleAst.Len l && l.args().size() != 1) {
        throw invalid(l.pos(), "len takes one argument");
      }
      if (e instanceof RuleAst.Has || e instanceof RuleAst.Default) {
        throw invalid(e.pos(), "has and ?? apply to captures, which a function's body doesn't see");
      }
      if (e instanceof RuleAst.Chain c) {
        literals(c);
      }
    });
    if (d.params().size() > FN_PARAMS) {
      throw tooLarge(d.pos(), "function " + d.name() + " has more than " + FN_PARAMS + " parameters");
    }
    Fn fn = new Fn(d);
    fn.nodes = nodesForm(d.body(), fn.index);
    fn.depth = depthForm(d.body(), fn.index);
    fns.put(d.name(), fn);
  }

  /** The function a call calls: defined before, with as many arguments as it has parameters. */
  private Fn callee(RuleAst.Call c) {
    Fn fn = fns.get(c.name());
    if (fn == null) {
      throw invalid(c.pos(), c.name() + " is not a function defined before");
    }
    if (fn.def.params().size() != c.args().size()) {
      throw invalid(c.pos(), c.name() + " takes " + fn.def.params().size() + " argument(s), found " + c.args().size());
    }
    return fn;
  }

  /** Whether {@code e} is a number literal, possibly negated (§6.2): {@code 3}, {@code -3}, not {@code (3)}. */
  static boolean isNumLit(Expr e) {
    return e instanceof RuleAst.Num || e instanceof RuleAst.Neg n && n.e() instanceof RuleAst.Num;
  }

  static BigInteger numLit(Expr e) {
    return e instanceof RuleAst.Num n ? n.value() : ((RuleAst.Num) ((RuleAst.Neg) e).e()).value().negate();
  }

  /** The literals of {@code *}, {@code div} and {@code mod} in a chain, grouped to the left (§6.2). */
  private static void literals(RuleAst.Chain c) {
    Op first = c.ops().get(0);
    if (first != Op.MUL && first != Op.DIV && first != Op.MOD) {
      return;
    }
    boolean accLiteral = isNumLit(c.operands().get(0));
    for (int i = 0; i < c.ops().size(); i++) {
      Expr right = c.operands().get(i + 1);
      if (c.ops().get(i) == Op.MUL) {
        if (!accLiteral && !isNumLit(right)) {
          throw invalid(right.pos(), "* takes a number literal on one side (3, -3; (3) is no literal)");
        }
      } else if (!(right instanceof RuleAst.Num k) || k.value().signum() <= 0) {
        throw invalid(right.pos(), c.ops().get(i).text + " takes a positive number literal on its right");
      }
      accLiteral = false;
    }
  }

  // ── Kinds (§6) ──

  private static final class KFrame {
    final Expr e;
    final Map<String, Name> env;
    final int site;
    final List<Expr> kids;
    final List<Kind> got = new ArrayList<>();
    /** A call whose function's body is being checked, at its first call. */
    boolean awaiting;
    /** Set for a function's body: the function its kind is for. */
    Fn forFn;

    KFrame(Expr e, Map<String, Name> env, int site) {
      this.e = e;
      this.env = env;
      this.site = site;
      this.kids = e instanceof RuleAst.Has || e instanceof RuleAst.Default ? List.of()
          : e instanceof RuleAst.InSet s ? List.of(s.a()) : RuleWalk.kids(e);
    }
  }

  /**
   * The kind of {@code root} in {@code env}, or a {@code rule-invalid} error, with a stack of its
   * own. A function's parameters take their kinds at its first call, arguments before the call,
   * where its body is checked, once; every later call passes the same kinds (§6.4).
   */
  Kind kindOf(Expr root, Map<String, Name> env) {
    List<KFrame> stack = new ArrayList<>();
    stack.add(new KFrame(root, env, -1));
    while (true) {
      KFrame f = stack.get(stack.size() - 1);
      if (f.got.size() < f.kids.size()) {
        stack.add(new KFrame(f.kids.get(f.got.size()), f.env, f.site));
        continue;
      }
      Kind k;
      if (f.e instanceof RuleAst.Call c) {
        Fn fn = callee(c);
        if (!f.awaiting) {
          Kind[] args = f.got.toArray(new Kind[0]);
          if (fn.kinds == null) {
            // The first call: it fixes the parameters' kinds, and the body is checked with them.
            fn.kinds = args;
            f.awaiting = true;
            Map<String, Name> params = new HashMap<>();
            for (int i = 0; i < args.length; i++) {
              params.put(fn.def.params().get(i), new Name(args[i], PARAM, false));
            }
            KFrame body = new KFrame(fn.def.body(), params, f.site < 0 ? c.pos() : f.site);
            body.forFn = fn;
            stack.add(body);
            continue;
          }
          if (!java.util.Arrays.equals(fn.kinds, args)) {
            throw kindError(f, c.name() + " was first called with arguments of the kinds " + kinds(fn.kinds)
                + ", here with " + kinds(args) + ": a parameter has one kind");
          }
        }
        k = fn.result;
      } else {
        k = local(f);
      }
      stack.remove(stack.size() - 1);
      if (f.forFn != null) {
        f.forFn.result = k;
        continue;
      }
      if (stack.isEmpty()) {
        return k;
      }
      stack.get(stack.size() - 1).got.add(k);
    }
  }

  private static String kinds(Kind[] ks) {
    List<String> out = new ArrayList<>();
    for (Kind k : ks) {
      out.add(k.text);
    }
    return "(" + String.join(", ", out) + ")";
  }

  private static Fail kindError(KFrame f, String msg) {
    int pos = f.site >= 0 ? f.site : f.e.pos();
    return invalid(pos, msg + (f.site >= 0 ? " (in the body of the function called here)" : ""));
  }

  private Kind local(KFrame f) {
    Expr e = f.e;
    List<Kind> k = f.got;
    if (e instanceof RuleAst.Num) {
      return Kind.INT;
    }
    if (e instanceof RuleAst.Str) {
      return Kind.TEXT;
    }
    if (e instanceof RuleAst.Name n) {
      Name b = f.env.get(n.name());
      if (b == null) {
        throw kindError(f, n.name() + " is not a name in scope here");
      }
      if (b.absent) {
        throw kindError(f, "the capture " + n.name() + " may be absent: use has(" + n.name() + ") or " + n.name()
            + " ?? default");
      }
      return b.kind;
    }
    if (e instanceof RuleAst.Paren) {
      return k.get(0);
    }
    if (e instanceof RuleAst.Neg) {
      need(f, k.get(0), Kind.INT, "- takes an integer");
      return Kind.INT;
    }
    if (e instanceof RuleAst.Not) {
      need(f, k.get(0), Kind.COND, "not takes a condition");
      return Kind.COND;
    }
    if (e instanceof RuleAst.Chain c) {
      Op op = c.ops().get(0);
      boolean cond = op == Op.AND || op == Op.OR;
      for (Kind x : k) {
        need(f, x, cond ? Kind.COND : Kind.INT, op.text + " takes " + (cond ? "conditions" : "integers"));
      }
      if (!cond) {
        literals(c);
      }
      return cond ? Kind.COND : Kind.INT;
    }
    if (e instanceof RuleAst.Cmp c) {
      Kind a = k.get(0);
      Kind b = k.get(1);
      boolean ordered = c.op() != Op.EQ && c.op() != Op.NE;
      boolean ok = a == Kind.INT && b == Kind.INT || a == Kind.TEXT && b == Kind.TEXT && !ordered
          || a.comparedOnly() && a == b;
      if (!ok && a.comparedOnly() && b == Kind.INT && isNumLit(c.b())) {
        floatLiteral(f, a, numLit(c.b()));
        ok = true;
      }
      if (!ok && b.comparedOnly() && a == Kind.INT && isNumLit(c.a())) {
        floatLiteral(f, b, numLit(c.a()));
        ok = true;
      }
      if (!ok) {
        throw kindError(f, c.op().text + " can't compare " + a.text + " with " + b.text);
      }
      return Kind.COND;
    }
    if (e instanceof RuleAst.InRange r) {
      Kind a = k.get(0);
      if (a == Kind.INT && k.get(1) == Kind.INT && k.get(2) == Kind.INT) {
        return Kind.COND;
      }
      if (a.comparedOnly() && isNumLit(r.lo()) && isNumLit(r.hi())) {
        floatLiteral(f, a, numLit(r.lo()));
        floatLiteral(f, a, numLit(r.hi()));
        return Kind.COND;
      }
      throw kindError(f, "in a..b takes an integer and integer ends, or a compared-only number and number literals");
    }
    if (e instanceof RuleAst.InSet s) {
      Kind a = k.get(0);
      for (RuleAst.Literal l : s.items()) {
        boolean ok = a == Kind.TEXT ? l.string() != null : (a == Kind.INT || a.comparedOnly()) && l.number() != null;
        if (!ok) {
          throw kindError(f, "a set for " + a.text + " holds " + (a == Kind.TEXT ? "string" : "number") + " literals");
        }
        if (a.comparedOnly()) {
          floatLiteral(f, a, l.number());
        }
      }
      return Kind.COND;
    }
    if (e instanceof RuleAst.If) {
      need(f, k.get(0), Kind.COND, "if takes a condition");
      if (k.get(1) != k.get(2) || k.get(1) != Kind.INT && k.get(1) != Kind.COND) {
        throw kindError(f, "the branches of an if are two integers or two conditions");
      }
      return k.get(1);
    }
    if (e instanceof RuleAst.Len l) {
      if (l.args().size() != 1) {
        throw kindError(f, "len takes one argument");
      }
      if (k.get(0) != Kind.TEXT && k.get(0) != Kind.BYTES) {
        throw kindError(f, "len takes a text or bytes");
      }
      return Kind.INT;
    }
    if (e instanceof RuleAst.Has h) {
      if (h.args().size() != 1 || !(h.args().get(0) instanceof RuleAst.Name n) || !isCapture(f.env, n.name())) {
        throw kindError(f, "has takes the name of a capture");
      }
      return Kind.COND;
    }
    RuleAst.Default d = (RuleAst.Default) e;
    Name b = f.env.get(d.name());
    if (b == null || b.role != CAPTURE) {
      throw kindError(f, "?? applies to a capture");
    }
    if (b.kind == Kind.INT ? d.value().number() == null : d.value().string() == null) {
      throw kindError(f, "the default of " + d.name() + " is " + (b.kind == Kind.INT ? "a number" : "a string") + " literal");
    }
    return b.kind;
  }

  private static boolean isCapture(Map<String, Name> env, String name) {
    Name b = env.get(name);
    return b != null && b.role == CAPTURE;
  }

  private static void need(KFrame f, Kind got, Kind want, String msg) {
    if (got != want) {
      throw kindError(f, msg + ", found " + got.text);
    }
  }

  private static final BigInteger TWO_53 = BigInteger.ONE.shiftLeft(53);
  private static final BigInteger TWO_24 = BigInteger.ONE.shiftLeft(24);

  /** A literal compared with a float is one the float type holds exactly (§6.6). */
  private static void floatLiteral(KFrame f, Kind k, BigInteger n) {
    BigInteger max = k == Kind.N_F64 ? TWO_53 : k == Kind.N_F32 ? TWO_24 : null;
    if (max != null && n.abs().compareTo(max) > 0) {
      throw kindError(f, "a literal compared with " + k.text + " is at most " + (k == Kind.N_F64 ? "2^53" : "2^24")
          + " in magnitude, so that the float holds it exactly");
    }
  }

  // ── Nodes and depth of expressions (§7.4, §7.5) ──

  private static long eff(long c) {
    return c == 0 ? 1 : c;
  }

  /** The nodes of {@code e}, after inlining, as {@code [base, c₀, …]} over the parameters {@code params}. */
  long[] nodesForm(Expr e, Map<String, Integer> params) {
    int np = params.size();
    return RuleWalk.fold(e, null, RuleWalk::kids, new RuleWalk.Fold<Expr, Object, long[]>() {
      @Override
      public Object down(Expr parent, Object ctx, int i, Expr part) {
        return null;
      }

      @Override
      public long[] up(Expr n, Object ctx, List<long[]> parts) {
        long[] r = new long[np + 1];
        if (n instanceof RuleAst.Name name && params.containsKey(name.name())) {
          r[1 + params.get(name.name())] = 1;
          return r;
        }
        if (n instanceof RuleAst.Num || n instanceof RuleAst.Str || n instanceof RuleAst.Name || n instanceof RuleAst.Has
            || n instanceof RuleAst.Default || isNumLit(n)) {
          r[0] = 1;
          return r;
        }
        if (n instanceof RuleAst.Paren) {
          return parts.get(0);
        }
        if (n instanceof RuleAst.Call c) {
          Fn fn = fns.get(c.name());
          r[0] = fn.nodes[0];
          for (int k = 0; k < parts.size(); k++) {
            long times = eff(fn.nodes[1 + k]);
            long[] a = parts.get(k);
            for (int j = 0; j <= np; j++) {
              r[j] = add(r[j], mul(times, a[j]));
            }
          }
          return r;
        }
        long own;
        if (n instanceof RuleAst.Chain c) {
          own = c.ops().size();
        } else if (n instanceof RuleAst.InSet s) {
          own = 1 + s.items().size();
        } else {
          own = 1;
        }
        r[0] = own;
        for (long[] a : parts) {
          for (int j = 0; j <= np; j++) {
            r[j] = add(r[j], a[j]);
          }
        }
        return r;
      }
    });
  }

  /** The nodes of an expression of a clause or a capture's range: no parameters. */
  long nodes(Expr e) {
    return nodesForm(e, Map.of())[0];
  }

  /** The depth of {@code e}, after inlining, as {@code [D, d₀, …]} over the parameters (-1 for one unused). */
  long[] depthForm(Expr e, Map<String, Integer> params) {
    int np = params.size();
    return RuleWalk.fold(e, null, RuleWalk::kids, new RuleWalk.Fold<Expr, Object, long[]>() {
      @Override
      public Object down(Expr parent, Object ctx, int i, Expr part) {
        return null;
      }

      @Override
      public long[] up(Expr n, Object ctx, List<long[]> parts) {
        long[] r = new long[np + 1];
        java.util.Arrays.fill(r, 1, np + 1, -1);
        if (n instanceof RuleAst.Name name) {
          Integer j = params.get(name.name());
          if (j != null) {
            r[1 + j] = 0;
          }
          return r;
        }
        if (n instanceof RuleAst.Num || n instanceof RuleAst.Str || n instanceof RuleAst.Has
            || n instanceof RuleAst.Default || isNumLit(n)) {
          return r;
        }
        if (n instanceof RuleAst.Call c) {
          Fn fn = fns.get(c.name());
          long d = fn.depth[0];
          for (int k = 0; k < parts.size(); k++) {
            long at = Math.max(fn.depth[1 + k], 0);
            long[] a = parts.get(k);
            d = Math.max(d, add(at, a[0]));
            for (int j = 1; j <= np; j++) {
              if (a[j] >= 0) {
                r[j] = Math.max(r[j], add(add(1, at), a[j]));
              }
            }
          }
          r[0] = add(1, d);
          return r;
        }
        boolean level = n instanceof RuleAst.Paren || n instanceof RuleAst.Not || n instanceof RuleAst.Neg
            || n instanceof RuleAst.Len || n instanceof RuleAst.If;
        long d = 0;
        for (long[] a : parts) {
          d = Math.max(d, a[0]);
          for (int j = 1; j <= np; j++) {
            if (a[j] >= 0) {
              r[j] = Math.max(r[j], level ? add(1, a[j]) : a[j]);
            }
          }
        }
        r[0] = level ? add(1, d) : d;
        return r;
      }
    });
  }

  long depth(Expr e) {
    return depthForm(e, Map.of())[0];
  }

  // ── Patterns: scope, kinds and what they are (§5, §7.2, §7.3) ──

  private record PCtx(boolean rep, boolean absent) {}

  /** Step 2 over one pattern as written, and its sizes; collects its captures. */
  final class PatScope implements RuleWalk.Fold<Pat, PCtx, PInfo> {
    final Set<String> taken;
    final List<Capture> captures = new ArrayList<>();
    final Set<String> mine = new HashSet<>();
    boolean countTooLarge;
    boolean digitsTooLarge;
    int sizePos = -1;

    PatScope(Set<String> taken) {
      this.taken = taken;
    }

    PInfo run(Pat p) {
      return RuleWalk.fold(p, new PCtx(false, false), RuleWalk::kids, this);
    }

    @Override
    public PCtx down(Pat parent, PCtx ctx, int i, Pat part) {
      if (parent instanceof RuleAst.Opt || parent instanceof RuleAst.Alt) {
        return new PCtx(ctx.rep, true);
      }
      if (parent instanceof RuleAst.Star || parent instanceof RuleAst.Count) {
        return new PCtx(true, ctx.absent);
      }
      return ctx;
    }

    @Override
    public PInfo up(Pat p, PCtx ctx, List<PInfo> parts) {
      if (p instanceof RuleAst.Lit l) {
        int n = l.cps().length;
        boolean digits = true;
        for (int cp : l.cps()) {
          digits &= cp >= '0' && cp <= '9';
        }
        return new PInfo(n == 0, digits, n, n, n, 1 + n, 0, 0, 0);
      }
      if (p instanceof RuleAst.Range r) {
        int[] set = range(r.pos(), r.from(), r.to());
        return new PInfo(false, digitsOnly(set), 1, 1, 1, 1, 0, 0, 0);
      }
      if (p instanceof RuleAst.Ref r) {
        int[] set = sets.get(r.name());
        if (set != null) {
          return new PInfo(false, digitsOnly(set), 1, 1, 1, 1, 0, 0, 0);
        }
        NamedPat np = patterns.get(r.name());
        if (np == null) {
          throw invalid(r.pos(), r.name() + " is not a character set or pattern defined before");
        }
        if (ctx.rep && np.tags > 0) {
          throw invalid(r.pos(), "the pattern " + r.name() + " has captures or conditions, so it can't stand in a repetition");
        }
        PInfo b = np.body;
        return new PInfo(b.nullable(), b.digits(), b.longest(), np.bound, b.positions(), b.nodes(), np.tags,
            add(1, b.depth()), np.condNodes);
      }
      if (p instanceof RuleAst.Seq || p instanceof RuleAst.Alt) {
        boolean seq = p instanceof RuleAst.Seq;
        boolean nullable = seq;
        boolean digits = true;
        long longest = 0;
        long bound = 0;
        long positions = 0;
        long nodes = 1;
        long captures = 0;
        long depth = 0;
        long condNodes = 0;
        for (PInfo x : parts) {
          nullable = seq ? nullable && x.nullable() : nullable || x.nullable();
          digits &= x.digits();
          longest = combine(seq, longest, x.longest());
          bound = combine(seq, bound, x.bound());
          positions = add(positions, x.positions());
          nodes = add(nodes, x.nodes());
          captures = add(captures, x.captures());
          depth = Math.max(depth, x.depth());
          condNodes = add(condNodes, x.condNodes());
        }
        return new PInfo(nullable, digits, longest, bound, positions, nodes, captures, depth, condNodes);
      }
      PInfo x = parts.isEmpty() ? null : parts.get(0);
      if (p instanceof RuleAst.Opt) {
        return new PInfo(true, x.digits(), x.longest(), x.bound(), x.positions(), add(1, x.nodes()), x.captures(),
            x.depth(), x.condNodes());
      }
      if (p instanceof RuleAst.Star) {
        long l = x.longest() == 0 ? 0 : -1;
        long b = x.longest() == 0 ? 0 : -1;
        return new PInfo(true, x.digits(), l, b, x.positions(), add(1, x.nodes()), x.captures(), x.depth(), x.condNodes());
      }
      if (p instanceof RuleAst.Count c) {
        if (c.m() != null && c.m().compareTo(c.n()) < 0) {
          throw invalid(c.pos(), "a count runs from the smaller number to the larger");
        }
        BigInteger limit = BigInteger.valueOf(COUNT);
        if (c.n().compareTo(limit) > 0 || c.m() != null && c.m().compareTo(limit) > 0) {
          countTooLarge = true;
          sizePos = c.pos();
        }
        long n = sat(c.n());
        boolean open = c.m() == null;
        long m = open ? n : sat(c.m());
        boolean nullable = n == 0 || x.nullable();
        long longest;
        long bound;
        if (open) {
          longest = x.longest() == 0 ? 0 : -1;
          bound = x.longest() == 0 ? 0 : -1;
        } else {
          longest = m == 0 ? 0 : x.longest() < 0 ? -1 : mul(m, x.longest());
          bound = m == 0 ? 0 : x.bound() < 0 ? -1 : mul(m, x.bound());
        }
        long positions = open ? mul(add(n, 1), x.positions()) : mul(m, x.positions());
        long nodes = open ? add(add(add(1, mul(n, x.nodes())), 1), x.nodes()) : add(add(1, mul(m, x.nodes())), m - n);
        long captures = open ? mul(add(n, 1), x.captures()) : mul(m, x.captures());
        return new PInfo(nullable, x.digits(), longest, bound, positions, nodes, captures, x.depth(), x.condNodes());
      }
      if (p instanceof RuleAst.Group) {
        return new PInfo(x.nullable(), x.digits(), x.longest(), x.bound(), x.positions(), x.nodes(), x.captures(),
            add(1, x.depth()), x.condNodes());
      }
      RuleAst.Cap cap = (RuleAst.Cap) p;
      if (ctx.rep) {
        throw invalid(cap.pos(), "a capture can't stand in a repetition (write p for p*1, p? for p*0..1)");
      }
      if (taken.contains(cap.name()) || !mine.add(cap.name())) {
        throw invalid(cap.pos(), "the name " + cap.name() + " is bound twice");
      }
      long depth = add(1, x.depth());
      long condNodes = x.condNodes();
      if (cap.integer()) {
        if (!x.digits()) {
          throw invalid(cap.pos(), "an integer capture reads digits only (0-9), as written");
        }
        if (x.nullable()) {
          throw invalid(cap.pos(), "an integer capture doesn't accept the empty text");
        }
        for (Expr end : List.of(cap.lo(), cap.hi())) {
          Kind k = kindOf(end, Map.of());
          if (k != Kind.INT) {
            throw invalid(end.pos(), "the ends of a capture's range are constant integer expressions");
          }
          depth = Math.max(depth, add(1, depth(end)));
          condNodes = add(condNodes, nodes(end));
        }
        if (x.longest() < 0 || x.longest() > DIGITS) {
          digitsTooLarge = true;
          sizePos = cap.pos();
        }
      }
      captures.add(new Capture(cap.name(), cap, ctx.absent));
      return new PInfo(x.nullable(), x.digits(), x.longest(), x.bound(), x.positions(), add(1, x.nodes()),
          add(1, x.captures()), depth, condNodes);
    }
  }

  /** The longest text (or bound) of a sequence (sum) or an alternative (larger); -1 for none. */
  private static long combine(boolean seq, long acc, long x) {
    if (acc < 0 || x < 0) {
      return -1;
    }
    return seq ? add(acc, x) : Math.max(acc, x);
  }

  /** The names of a pattern's captures, for the conditions after it. */
  private static Map<String, Name> captureNames(List<Capture> caps) {
    Map<String, Name> env = new LinkedHashMap<>();
    for (Capture c : caps) {
      Name n = new Name(c.cap().integer() ? Kind.INT : Kind.TEXT, CAPTURE, c.absent());
      n.cap = c.cap();
      env.put(c.name(), n);
    }
    return env;
  }

  /** The limits of one pattern where it is written (§7.6): positions, nodes, captures, counts, digits, nesting. */
  private static void sizes(Pat p, PatScope scope, PInfo info, long ownMarker) {
    long tags = add(info.captures(), ownMarker);
    long maxPositions = tags > 0 ? TAGGED_POSITIONS : POSITIONS;
    if (info.positions() > maxPositions) {
      throw tooLarge(p.pos(), "a pattern" + (tags > 0 ? " with captures or conditions" : "") + " has at most "
          + maxPositions + " positions, this one " + info.positions());
    }
    if (info.nodes() > PATTERN_NODES) {
      throw tooLarge(p.pos(), "a pattern has at most " + PATTERN_NODES + " nodes, this one " + info.nodes());
    }
    if (tags > CAPTURES) {
      throw tooLarge(p.pos(), "a pattern has at most " + CAPTURES + " captures, uses of patterns with conditions included");
    }
    if (scope.countTooLarge) {
      throw tooLarge(scope.sizePos, "a count is at most " + COUNT);
    }
    if (scope.digitsTooLarge) {
      throw tooLarge(scope.sizePos, "an integer capture reads at most " + DIGITS + " digits");
    }
    if (info.depth() > NESTING) {
      throw tooLarge(p.pos(), "a pattern nests at most " + NESTING + " levels, after inlining");
    }
  }

  /**
   * Adds one use's cost {@code N + P × (P + R)} to the schema's load cost (§7.8), in the size step, before its
   * automaton is built; the use that brings it above 2^24 is {@code rule-too-large}. Called after {@link #sizes}, so
   * the pattern nests at most 128 levels.
   */
  private void loadCost(Pat p, PInfo info) {
    long positions = info.positions();
    long use = add(info.nodes(), mul(positions, add(positions, runs(p))));
    cost[0] = Math.min(add(cost[0], use), LOAD_COST + 1);
    if (cost[0] > LOAD_COST) {
      throw tooLarge(p.pos(), "the schema's patterns cost more than " + LOAD_COST + " to load (rules.md §7.8)");
    }
  }

  /**
   * The runs of a pattern's positions' sets, summed, as positions are counted (§7.8's R): a literal's character or a
   * range is one run, a character set its maximal runs of code points (its ranges, merged by {@link #union}).
   */
  private long runs(Pat p) {
    if (p instanceof RuleAst.Lit l) {
      return l.cps().length;
    }
    if (p instanceof RuleAst.Range) {
      return 1;
    }
    if (p instanceof RuleAst.Ref r) {
      int[] set = sets.get(r.name());
      return set != null ? set.length / 2 : patternRuns.get(r.name());
    }
    if (p instanceof RuleAst.Seq || p instanceof RuleAst.Alt) {
      long n = 0;
      for (Pat q : p instanceof RuleAst.Seq s ? s.parts() : ((RuleAst.Alt) p).alts()) {
        n = add(n, runs(q));
      }
      return n;
    }
    if (p instanceof RuleAst.Opt o) {
      return runs(o.p());
    }
    if (p instanceof RuleAst.Star s) {
      return runs(s.p());
    }
    if (p instanceof RuleAst.Group g) {
      return runs(g.p());
    }
    if (p instanceof RuleAst.Count c) {
      long r = runs(c.p());
      return c.m() == null ? mul(add(sat(c.n()), 1), r) : mul(sat(c.m()), r);
    }
    return runs(((RuleAst.Cap) p).p());
  }

  /** The characters of a text, a {@code by} or an {@code otherwise} (§4.1), in the kinds step. */
  private static void textKinds(String s, int pos) {
    if (s == null) {
      return;
    }
    for (int i = 0; i < s.length(); ) {
      int c = s.codePointAt(i);
      if (c <= 0x1f || c >= 0x7f && c <= 0x9f || c >= 0x202a && c <= 0x202e || c >= 0x2066 && c <= 0x2069
          || c == 0x2028 || c == 0x2029) {
        throw invalid(pos, String.format("a text of a rule (by, otherwise) holds U+%04X, a control character", c));
      }
      i += Character.charCount(c);
    }
  }

  /** The length of a text (§4.1), in the size step: at most 512 code points. */
  private static void textSize(String s, int pos) {
    if (s != null && s.length() > TEXT && s.codePointCount(0, s.length()) > TEXT) {
      throw tooLarge(pos, "a text of a rule (by, otherwise) has at most " + TEXT + " characters");
    }
  }

  private void condSize(Expr e) {
    if (depth(e) > NESTING) {
      throw tooLarge(e.pos(), "a condition nests at most " + NESTING + " levels, after inlining");
    }
  }

  /** The len bound of conditions on a capture spanning the whole text: {@code len(c) <= n}, the smallest (§9.2). */
  static long lenBound(Pat p, List<Cond> conds) {
    if (!(p instanceof RuleAst.Cap cap)) {
      return -1;
    }
    long best = -1;
    for (Cond c : conds) {
      if (c.expr() instanceof RuleAst.Cmp cmp && cmp.op() == Op.LE && cmp.a() instanceof RuleAst.Len len
          && len.args().size() == 1 && len.args().get(0) instanceof RuleAst.Name n && n.name().equals(cap.name())
          && cmp.b() instanceof RuleAst.Num k) {
        long v = sat(k.value());
        best = best < 0 ? v : Math.min(best, v);
      }
    }
    return best;
  }

  private static long minBound(long a, long b) {
    if (a < 0) {
      return b;
    }
    return b < 0 ? a : Math.min(a, b);
  }

  // ── Named patterns (§5.3, §8.2) ──

  private void pattern(RuleAst.PatDef d) {
    define(d);
    // Step 2.
    PatScope scope = new PatScope(Set.of());
    PInfo info = scope.run(d.body());
    Map<String, Name> env = captureNames(scope.captures);
    for (Cond c : d.conds()) {
      textKinds(c.otherwise(), c.pos());
      if (c.isMatch()) {
        throw invalid(c.pos(), "the conditions of a named pattern are expressions: is can't stand there");
      }
      Kind k = kindOf(c.expr(), env);
      if (k != Kind.COND) {
        throw invalid(c.pos(), "a condition is of kind condition, found " + k.text);
      }
    }
    // Step 3, as if the pattern were used alone (§7.6).
    long ownMarker = d.conds().isEmpty() ? 0 : 1;
    sizes(d.body(), scope, info, ownMarker);
    loadCost(d.body(), info);
    long condNodes = info.condNodes();
    for (Cond c : d.conds()) {
      condSize(c.expr());
      textSize(c.otherwise(), c.pos());
      condNodes = add(condNodes, nodes(c.expr()));
    }
    if (condNodes > CONDITION_NODES) {
      throw tooLarge(d.pos(), "the conditions of a pattern have at most " + CONDITION_NODES + " nodes, after inlining");
    }
    // Step 4.
    evaluateRanges(scope.captures);
    Map<String, Object> ienv = intervalEnv(env);
    for (Cond c : d.conds()) {
      interval(c.expr(), ienv);
    }
    long bound = minBound(info.bound(), lenBound(d.body(), d.conds()));
    NamedPat np = new NamedPat(d, info, scope.captures, bound, condNodes, env);
    // Step 5.
    if (automaton(d.body()).ambiguous()) {
      throw invalid(d.pos(), "the pattern " + d.name() + " is ambiguous: some text has two readings");
    }
    patternRuns.put(d.name(), runs(d.body()));
    patterns.put(d.name(), np);
  }

  /** The automaton of a pattern, with this file's character sets and named patterns. */
  RuleAutomaton.Built automaton(Pat p) {
    return RuleAutomaton.build(p, new RuleAutomaton.Names() {
      @Override
      public int[] set(String name) {
        return sets.get(name);
      }

      @Override
      public Pat body(String name) {
        return patterns.get(name).def.body();
      }

      @Override
      public boolean marker(String name) {
        return patterns.get(name).marker();
      }
    });
  }

  // ── Intervals (§6.5) ──

  private static final BigInteger LONG_MAX = BigInteger.valueOf(Long.MAX_VALUE);
  private static final long[] LEN = {0, STRING_LIMIT};

  /** The ranges of a pattern's integer captures, evaluated: within 64 bits, not empty (§5.4). */
  private void evaluateRanges(List<Capture> caps) {
    for (Capture c : caps) {
      RuleAst.Cap cap = c.cap();
      if (!cap.integer()) {
        continue;
      }
      interval(cap.lo(), Map.of());
      interval(cap.hi(), Map.of());
      long lo = (Long) RuleConst.eval(cap.lo(), Map.of(), fns);
      long hi = (Long) RuleConst.eval(cap.hi(), Map.of(), fns);
      if (lo > hi) {
        throw invalid(cap.pos(), "the range " + lo + ".." + hi + " of " + cap.name() + " is empty");
      }
      ranges.put(cap, new long[] {lo, hi});
    }
  }

  /** The intervals of names: an integer's interval, or another name's kind. */
  private Map<String, Object> intervalEnv(Map<String, Name> env) {
    Map<String, Object> out = new HashMap<>();
    for (Map.Entry<String, Name> e : env.entrySet()) {
      Name n = e.getValue();
      if (n.kind != Kind.INT) {
        out.put(e.getKey(), n.kind);
      } else if (n.cap != null) {
        out.put(e.getKey(), ranges.get(n.cap));
      } else {
        out.put(e.getKey(), new long[] {n.lo, n.hi});
      }
    }
    return out;
  }

  /**
   * The interval of an integer expression (a {@code long[2]}), or another expression's kind; every
   * integer expression in it, at every place it is evaluated, within 64 bits (§6.5).
   */
  Object interval(Expr e, Map<String, Object> env) {
    try {
      return iv(e, env);
    } catch (ArithmeticException x) {
      throw invalid(e.pos(), "an integer expression may lie beyond 64 bits (rules.md §6.5)");
    }
  }

  private Object iv(Expr e, Map<String, Object> env) {
    if (e instanceof RuleAst.Num n) {
      long v = fit(n.pos(), n.value());
      return new long[] {v, v};
    }
    if (e instanceof RuleAst.Str) {
      return Kind.TEXT;
    }
    if (e instanceof RuleAst.Name n) {
      return env.get(n.name());
    }
    if (e instanceof RuleAst.Paren p) {
      return iv(p.e(), env);
    }
    if (e instanceof RuleAst.Neg n) {
      long[] a = (long[]) iv(n.e(), env);
      return new long[] {Math.negateExact(a[1]), Math.negateExact(a[0])};
    }
    if (e instanceof RuleAst.Not n) {
      iv(n.e(), env);
      return Kind.COND;
    }
    if (e instanceof RuleAst.Chain c) {
      List<Object> xs = new ArrayList<>();
      for (Expr x : c.operands()) {
        xs.add(iv(x, env));
      }
      Op first = c.ops().get(0);
      if (first == Op.AND || first == Op.OR) {
        return Kind.COND;
      }
      long[] acc = (long[]) xs.get(0);
      for (int i = 0; i < c.ops().size(); i++) {
        long[] b = (long[]) xs.get(i + 1);
        acc = switch (c.ops().get(i)) {
          case ADD -> new long[] {Math.addExact(acc[0], b[0]), Math.addExact(acc[1], b[1])};
          case SUB -> new long[] {Math.subtractExact(acc[0], b[1]), Math.subtractExact(acc[1], b[0])};
          case MUL -> times(acc, b);
          case DIV -> new long[] {Math.floorDiv(acc[0], b[0]), Math.floorDiv(acc[1], b[0])};
          default -> new long[] {0, b[0] - 1};
        };
      }
      return acc;
    }
    if (e instanceof RuleAst.Cmp c) {
      iv(c.a(), env);
      iv(c.b(), env);
      return Kind.COND;
    }
    if (e instanceof RuleAst.InRange r) {
      iv(r.a(), env);
      iv(r.lo(), env);
      iv(r.hi(), env);
      return Kind.COND;
    }
    if (e instanceof RuleAst.InSet s) {
      iv(s.a(), env);
      return Kind.COND;
    }
    if (e instanceof RuleAst.If i) {
      iv(i.cond(), env);
      Object a = iv(i.then(), env);
      Object b = iv(i.otherwise(), env);
      if (a instanceof long[] x && b instanceof long[] y) {
        return new long[] {Math.min(x[0], y[0]), Math.max(x[1], y[1])};
      }
      return a;
    }
    if (e instanceof RuleAst.Call c) {
      Fn fn = fns.get(c.name());
      Map<String, Object> params = new HashMap<>();
      for (int i = 0; i < c.args().size(); i++) {
        params.put(fn.def.params().get(i), iv(c.args().get(i), env));
      }
      return iv(fn.def.body(), params);
    }
    if (e instanceof RuleAst.Len l) {
      iv(l.args().get(0), env);
      return LEN;
    }
    if (e instanceof RuleAst.Has) {
      return Kind.COND;
    }
    RuleAst.Default d = (RuleAst.Default) e;
    Object b = env.get(d.name());
    if (b instanceof long[] r) {
      long v = fit(d.pos(), d.value().number().abs());
      if (d.value().number().signum() < 0) {
        v = -v;
      }
      return new long[] {Math.min(r[0], v), Math.max(r[1], v)};
    }
    return b;
  }

  private static long[] times(long[] a, long[] b) {
    long p1 = Math.multiplyExact(a[0], b[0]);
    long p2 = Math.multiplyExact(a[0], b[1]);
    long p3 = Math.multiplyExact(a[1], b[0]);
    long p4 = Math.multiplyExact(a[1], b[1]);
    return new long[] {Math.min(Math.min(p1, p2), Math.min(p3, p4)), Math.max(Math.max(p1, p2), Math.max(p3, p4))};
  }

  /** A number literal within 64 bits, before any minus (§6.5). */
  private static long fit(int pos, BigInteger n) {
    if (n.compareTo(LONG_MAX) > 0) {
      throw invalid(pos, "the literal " + n + " is beyond 64 bits (write -9223372036854775807 - 1 for the least)");
    }
    return n.longValue();
  }

  // ── Types with rules (§4, §8.2) ──

  /** A case clause being checked: its binder's names, and per condition the names in scope there. */
  static final class CaseCheck {
    final Clause clause;
    final CaseType kase;
    final Map<String, Name> binder;
    final List<Map<String, Name>> envs = new ArrayList<>();
    final List<PatScope> scopes = new ArrayList<>();
    final List<PInfo> infos = new ArrayList<>();

    CaseCheck(Clause clause, CaseType kase, Map<String, Name> binder) {
      this.clause = clause;
      this.kase = kase;
      this.binder = binder;
    }
  }

  private TypeRule type(TypeDef d) {
    RuleAst.Rule rule = d.rule;
    // Step 1: the place.
    Typ body = shapes.body(d);
    if (body == null) {
      throw invalid(d.pos, "the shape of " + d.name + " reaches a type this file doesn't define");
    }
    if (d.ty.kind != SchemaSyntax.TyKind.VARIANT || d.wrapped || body.kind != SchemaTypes.Kind.VARIANT) {
      throw invalid(d.pos, "a rule stands only on a variant written directly as the type's definition");
    }
    if (!d.params.isEmpty()) {
      throw invalid(d.pos, "a rule stands only on a type without parameters");
    }
    if (rule.clauses().isEmpty()) {
      throw invalid(rule.pos(), "by without a clause");
    }
    boolean ok = false;
    boolean bad = false;
    for (RuleAst.Example x : rule.examples()) {
      ok |= x.ok();
      bad |= !x.ok();
    }
    if (!ok || !bad) {
      throw invalid(rule.pos(), "a rule has at least one ok and one bad example");
    }
    Set<String> own = new HashSet<>();
    for (SchemaSyntax.CaseDef c : d.ty.cases) {
      own.add(c.tag);
    }
    Set<String> clauseTags = new HashSet<>();
    boolean tagClause = false;
    List<Object> checks = new ArrayList<>();
    for (Clause c : rule.clauses()) {
      if (c.isTag()) {
        if (tagClause) {
          throw invalid(c.pos(), "a type has at most one tag clause");
        }
        tagClause = true;
        checks.add(c);
        continue;
      }
      String tag = c.binder().tag();
      if (!clauseTags.add(tag)) {
        throw invalid(c.pos(), "two clauses for the case " + tag);
      }
      if (!own.contains(tag)) {
        throw invalid(c.binder().pos(), tag + " is not a case written in the variant " + d.name);
      }
      CaseType kase = body.vrt.caseOf(tag);
      checks.add(new CaseCheck(c, kase, bind(c.binder(), kase)));
    }
    // Step 2: scope and kinds.
    textKinds(rule.by(), rule.pos());
    PatScope tagScope = null;
    PInfo tagInfo = null;
    for (Object o : checks) {
      if (o instanceof Clause c) {
        tagScope = new PatScope(Set.of());
        tagInfo = tagScope.run(c.tagPat());
        textKinds(c.tagOtherwise(), c.pos());
        continue;
      }
      CaseCheck cc = (CaseCheck) o;
      Map<String, Name> env = new LinkedHashMap<>(cc.binder);
      for (Cond c : cc.clause.conds()) {
        textKinds(c.otherwise(), c.pos());
        cc.envs.add(env);
        if (c.isMatch()) {
          Name s = env.get(c.isName());
          if (s == null || s.role != BINDER || s.kind != Kind.TEXT) {
            throw invalid(c.pos(), "is stands on a binder's name of a String; " + c.isName() + " is none");
          }
          PatScope scope = new PatScope(env.keySet());
          PInfo info = scope.run(c.pat());
          cc.scopes.add(scope);
          cc.infos.add(info);
          env = new LinkedHashMap<>(env);
          env.putAll(captureNames(scope.captures));
        } else {
          cc.scopes.add(null);
          cc.infos.add(null);
          Kind k = kindOf(c.expr(), env);
          if (k != Kind.COND) {
            throw invalid(c.pos(), "a condition is of kind condition, found " + k.text);
          }
        }
      }
    }
    // Step 3: size.
    textSize(rule.by(), rule.pos());
    for (Object o : checks) {
      if (o instanceof Clause c) {
        sizes(c.tagPat(), tagScope, tagInfo, 0);
        loadCost(c.tagPat(), tagInfo);
        textSize(c.tagOtherwise(), c.pos());
        if (tagInfo.condNodes() > CONDITION_NODES) {
          throw tooLarge(c.pos(), "a clause's conditions have at most " + CONDITION_NODES + " nodes, after inlining");
        }
        continue;
      }
      CaseCheck cc = (CaseCheck) o;
      if (binderDepth(cc.clause.binder()) > NESTING) {
        throw tooLarge(cc.clause.pos(), "binder nested deeper than " + NESTING + " levels");
      }
      long nodes = 0;
      int isCount = 0;
      for (int i = 0; i < cc.clause.conds().size(); i++) {
        Cond c = cc.clause.conds().get(i);
        if (c.isMatch()) {
          isCount++;
          if (isCount > IS_PER_CLAUSE) {
            throw tooLarge(c.pos(), "more than " + IS_PER_CLAUSE + " 'is' conditions in one clause");
          }
          sizes(c.pat(), cc.scopes.get(i), cc.infos.get(i), 0);
          loadCost(c.pat(), cc.infos.get(i));
          nodes = add(nodes, cc.infos.get(i).condNodes());
        } else {
          condSize(c.expr());
          nodes = add(nodes, nodes(c.expr()));
        }
        textSize(c.otherwise(), c.pos());
      }
      if (nodes > CONDITION_NODES) {
        throw tooLarge(cc.clause.pos(), "a clause's conditions have at most " + CONDITION_NODES + " nodes, after inlining");
      }
    }
    int oks = 0;
    int bads = 0;
    for (RuleAst.Example x : rule.examples()) {
      if (x.ok()) {
        oks++;
      } else {
        bads++;
      }
    }
    if (oks > EXAMPLES || bads > EXAMPLES) {
      throw tooLarge(rule.pos(), "a rule has at most " + EXAMPLES + " examples of each kind");
    }
    // Step 4: intervals.
    for (Object o : checks) {
      if (o instanceof Clause) {
        evaluateRanges(tagScope.captures);
        continue;
      }
      CaseCheck cc = (CaseCheck) o;
      for (int i = 0; i < cc.clause.conds().size(); i++) {
        Cond c = cc.clause.conds().get(i);
        if (c.isMatch()) {
          evaluateRanges(cc.scopes.get(i).captures);
        } else {
          interval(c.expr(), intervalEnv(cc.envs.get(i)));
        }
      }
    }
    // Step 5: patterns.
    Map<Pat, RuleAutomaton.Built> built = new IdentityHashMap<>();
    for (Object o : checks) {
      if (o instanceof Clause c) {
        RuleAutomaton.Built b = automaton(c.tagPat());
        if (b.ambiguous()) {
          throw invalid(c.pos(), "the tag pattern is ambiguous: some text has two readings");
        }
        if (!b.matcher().onlyTags()) {
          throw invalid(c.pos(), "a tag clause's pattern accepts only tags: [A-Z][A-Za-z0-9_]*, never the empty text");
        }
        built.put(c.tagPat(), b);
        continue;
      }
      for (Cond c : ((CaseCheck) o).clause.conds()) {
        if (c.isMatch()) {
          RuleAutomaton.Built b = automaton(c.pat());
          if (b.ambiguous()) {
            throw invalid(c.pos(), "the pattern is ambiguous: some text has two readings");
          }
          built.put(c.pat(), b);
        }
      }
    }
    // Step 6: examples, values of the shape (not run).
    for (RuleAst.Example x : rule.examples()) {
      String why = shapes.example(d, x.value());
      if (why != null) {
        throw invalid(x.pos(), "the example is not a value of " + d.name + ": " + why);
      }
    }
    return new RuleCompile(this, built).type(checks);
  }

  /** The kind of a binder's name for an argument of type {@code t} (§4.2), or null if it can only be skipped. */
  private static Kind nameKind(Typ t) {
    return switch (t.kind) {
      case STRING -> Kind.TEXT;
      case BYTES -> Kind.BYTES;
      case INT8, INT16, INT32, INT64, UINT8, UINT16, UINT32 -> Kind.INT;
      case INT -> Kind.N_INT;
      case UINT64 -> Kind.N_UINT64;
      case DECIMAL -> Kind.N_DECIMAL;
      case FLOAT32 -> Kind.N_F32;
      case FLOAT64 -> Kind.N_F64;
      default -> null;
    };
  }

  /** The interval of an integer binder name (§6.5). */
  private static long[] typeRange(SchemaTypes.Kind k) {
    return switch (k) {
      case INT8 -> new long[] {Byte.MIN_VALUE, Byte.MAX_VALUE};
      case INT16 -> new long[] {Short.MIN_VALUE, Short.MAX_VALUE};
      case INT32 -> new long[] {Integer.MIN_VALUE, Integer.MAX_VALUE};
      case UINT8 -> new long[] {0, 255};
      case UINT16 -> new long[] {0, 65535};
      case UINT32 -> new long[] {0, 4294967295L};
      default -> new long[] {Long.MIN_VALUE, Long.MAX_VALUE};
    };
  }

  /** The names a binder binds, with their kinds and paths; a binder that doesn't fit its case is {@code rule-invalid} (§4.2). */
  private static Map<String, Name> bind(Binder top, CaseType topCase) {
    record Work(Binder b, CaseType c, int[] path) {}
    Map<String, Name> names = new LinkedHashMap<>();
    List<Work> stack = new ArrayList<>();
    stack.add(new Work(top, topCase, new int[0]));
    while (!stack.isEmpty()) {
      Work w = stack.remove(stack.size() - 1);
      Binder b = w.b();
      CaseType c = w.c();
      int args = switch (c.payload) {
        case NONE -> 0;
        case RECORD, NAMED -> 1;
        default -> c.items.length;
      };
      int subs = b.subs() == null ? 0 : b.subs().size();
      if (subs != args) {
        throw invalid(b.pos(), "the binder of " + b.tag() + " has " + subs + " name(s), and the case " + args
            + " argument(s)");
      }
      for (int i = 0; i < subs; i++) {
        Sub s = b.subs().get(i);
        if (s.skip()) {
          continue;
        }
        Typ t = c.payload == SchemaTypes.Payload.POSITIONAL ? c.items[i] : null;
        int[] path = java.util.Arrays.copyOf(w.path(), w.path().length + 1);
        path[path.length - 1] = i;
        if (s.nested() != null) {
          CaseType inner = t == null ? null : oneCase(t, s.nested().tag());
          if (inner == null) {
            throw invalid(s.pos(), "a nested binder stands for a type defined as a closed variant with one case, "
                + s.nested().tag());
          }
          stack.add(new Work(s.nested(), inner, path));
          continue;
        }
        Kind k = t == null ? null : nameKind(t);
        if (k == null) {
          throw invalid(s.pos(), s.name() + " names an argument of a type that can only be skipped (_)");
        }
        if (names.containsKey(s.name())) {
          throw invalid(s.pos(), "the binder binds " + s.name() + " twice");
        }
        Name n = new Name(k, BINDER, false);
        n.path = path;
        if (k == Kind.INT) {
          long[] r = typeRange(t.kind);
          n.lo = r[0];
          n.hi = r[1];
        }
        names.put(s.name(), n);
      }
    }
    return names;
  }

  /**
   * The one case {@code tag} of a type name defined directly as a closed variant with one case,
   * without parentheses around it (§4.2), or null.
   */
  private static CaseType oneCase(Typ t, String tag) {
    if (t.kind != SchemaTypes.Kind.REF || !t.inst.args.isEmpty() || t.inst.wrapped
        || t.inst.body.kind != SchemaTypes.Kind.VARIANT) {
      return null;
    }
    SchemaTypes.VariantType v = t.inst.body.vrt;
    if (v.open || v.cases.length != 1 || !v.cases[0].tag.equals(tag)) {
      return null;
    }
    return v.cases[0];
  }

  // ── Functions no definition calls (§6.4) ──

  private void uncalled(SchemaSyntax.File f) {
    Set<String> called = new HashSet<>();
    java.util.function.Consumer<Expr> calls = e -> RuleWalk.eachExpr(e, x -> {
      if (x instanceof RuleAst.Call c) {
        called.add(c.name());
      }
    });
    java.util.function.Consumer<Pat> inPattern = p -> RuleWalk.eachPat(p, x -> {
      if (x instanceof RuleAst.Cap c && c.integer()) {
        calls.accept(c.lo());
        calls.accept(c.hi());
      }
    });
    java.util.function.Consumer<List<Cond>> inConds = cs -> {
      for (Cond c : cs) {
        if (c.isMatch()) {
          inPattern.accept(c.pat());
        } else {
          calls.accept(c.expr());
        }
      }
    };
    for (Object o : f.order) {
      if (o instanceof RuleAst.FnDef d) {
        calls.accept(d.body());
      } else if (o instanceof RuleAst.PatDef d) {
        inPattern.accept(d.body());
        inConds.accept(d.conds());
      } else if (o instanceof TypeDef d && d.rule != null) {
        for (Clause c : d.rule.clauses()) {
          if (c.isTag()) {
            inPattern.accept(c.tagPat());
          } else {
            inConds.accept(c.conds());
          }
        }
      }
    }
    for (Object o : f.order) {
      if (o instanceof RuleAst.FnDef d && !called.contains(d.name())) {
        throw invalid(d.namePos(), "the function " + d.name() + " is called by no definition of the file");
      }
    }
  }
}
