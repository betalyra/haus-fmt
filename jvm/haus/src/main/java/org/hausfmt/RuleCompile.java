package org.hausfmt;

import java.math.BigDecimal;
import java.math.BigInteger;
import java.util.ArrayList;
import java.util.HashMap;
import java.util.HashSet;
import java.util.List;
import java.util.Map;
import java.util.Set;
import org.hausfmt.RuleAst.Cond;
import org.hausfmt.RuleAst.Expr;
import org.hausfmt.RuleAst.Op;
import org.hausfmt.RuleAst.Pat;
import org.hausfmt.RuleCheck.Kind;
import org.hausfmt.TypeRule.Frame;
import org.hausfmt.TypeRule.Node;

/**
 * Compiles a checked rule into a {@link TypeRule}: slots for the binder's names and the captures,
 * the patterns' automata and tags, and the conditions as trees of nodes with the functions
 * inlined (spec/rules.md §9.4: a call is its body with its parameters bound to its arguments).
 */
final class RuleCompile {
  private final RuleCheck check;
  private final Map<Pat, RuleAutomaton.Built> built;

  RuleCompile(RuleCheck check, Map<Pat, RuleAutomaton.Built> built) {
    this.check = check;
    this.built = built;
  }

  /** A name's slot in a frame, and its kind. */
  private record Slot(Kind kind, int slot) {}

  TypeRule type(List<Object> checks) {
    TypeRule.Pattern tag = null;
    String tagOtherwise = null;
    Map<String, TypeRule.CaseClause> cases = new HashMap<>();
    for (Object o : checks) {
      if (o instanceof RuleAst.Clause c) {
        int[] slots = {0};
        tag = pattern(built.get(c.tagPat()), Map.of(), slots);
        tag = new TypeRule.Pattern(tag.matcher, tag.tags, slots[0]);
        tagOtherwise = c.tagOtherwise();
        continue;
      }
      RuleCheck.CaseCheck cc = (RuleCheck.CaseCheck) o;
      cases.put(cc.clause.binder().tag(), caseClause(cc));
    }
    return new TypeRule(tag, tagOtherwise, cases);
  }

  private TypeRule.CaseClause caseClause(RuleCheck.CaseCheck cc) {
    Map<String, Object> env = new HashMap<>();
    List<TypeRule.Bound> bound = new ArrayList<>();
    int slots = 0;
    for (Map.Entry<String, RuleCheck.Name> e : cc.binder.entrySet()) {
      RuleCheck.Name n = e.getValue();
      int slot = slots++;
      bound.add(new TypeRule.Bound(n.path, valueKind(n.kind), slot));
      env.put(e.getKey(), new Slot(n.kind, slot));
    }
    List<TypeRule.Step> steps = new ArrayList<>();
    int[] next = {slots};
    List<Cond> conds = cc.clause.conds();
    for (int i = 0; i < conds.size(); i++) {
      Cond c = conds.get(i);
      if (!c.isMatch()) {
        Node.Cond node = (Node.Cond) compile(c.expr(), env);
        String message = c.otherwise() != null ? c.otherwise() : TypeRule.DOES_NOT_HOLD;
        steps.add(new TypeRule.Condition(node, message, floatSlots(c.expr(), env)));
        continue;
      }
      RuleAutomaton.Built b = built.get(c.pat());
      int textSlot = ((Slot) env.get(c.isName())).slot();
      Map<String, Integer> slotOf = new HashMap<>();
      for (RuleCheck.Capture cap : cc.scopes.get(i).captures) {
        int slot = next[0]++;
        slotOf.put(cap.name(), slot);
        env.put(cap.name(), new Slot(cap.cap().integer() ? Kind.INT : Kind.TEXT, slot));
      }
      long n = RuleCheck.lenBound(c.pat(), conds);
      long bnd = cc.infos.get(i).bound();
      long limit = n < 0 ? bnd : bnd < 0 ? n : Math.min(n, bnd);
      steps.add(new TypeRule.Match(textSlot, pattern(b, slotOf, next), c.otherwise(), limit));
    }
    return new TypeRule.CaseClause(bound.toArray(new TypeRule.Bound[0]), steps.toArray(new TypeRule.Step[0]), next[0]);
  }

  private static TypeRule.Kind valueKind(Kind k) {
    return switch (k) {
      case INT -> TypeRule.Kind.INT;
      case TEXT -> TypeRule.Kind.TEXT;
      case BYTES -> TypeRule.Kind.BYTES;
      case N_INT -> TypeRule.Kind.BIG_INT;
      case N_UINT64 -> TypeRule.Kind.UINT64;
      case N_DECIMAL -> TypeRule.Kind.DECIMAL;
      case N_F32 -> TypeRule.Kind.FLOAT32;
      default -> TypeRule.Kind.FLOAT64;
    };
  }

  /** The slots of the floats whose names are written in a condition (§6.6). */
  private static int[] floatSlots(Expr e, Map<String, Object> env) {
    Set<Integer> out = new HashSet<>();
    RuleWalk.eachExpr(e, x -> {
      if (x instanceof RuleAst.Name n && env.get(n.name()) instanceof Slot s && s.kind().isFloat()) {
        out.add(s.slot());
      }
    });
    return out.stream().mapToInt(Integer::intValue).sorted().toArray();
  }

  /**
   * A pattern's matcher and its tags in post-order: captures' ranges, markers' conditions. The
   * captures the clause sees take the slots {@code top} gives by name; those of a use of a named
   * pattern with conditions take new slots from {@code next}, where its conditions read them.
   */
  TypeRule.Pattern pattern(RuleAutomaton.Built b, Map<String, Integer> top, int[] next) {
    List<RuleAutomaton.TagSite> sites = b.tags();
    int[] slotOf = new int[sites.size()];
    for (int t = 0; t < slotOf.length; t++) {
      RuleAutomaton.TagSite site = sites.get(t);
      if (site.marker() || site.owner() == RuleAutomaton.NOBODY) {
        slotOf[t] = -1;
      } else if (site.owner() == RuleAutomaton.TOP) {
        Integer slot = top.get(site.cap().name());
        slotOf[t] = slot == null ? -1 : slot;
      } else {
        slotOf[t] = next[0]++;
      }
    }
    TypeRule.Tag[] tags = new TypeRule.Tag[sites.size()];
    for (int i = 0; i < tags.length; i++) {
      RuleAutomaton.TagSite site = sites.get(i);
      if (!site.marker()) {
        long[] r = check.ranges.get(site.cap());
        tags[i] = new TypeRule.Tag(false, site.cap().integer(), r == null ? 0 : r[0], r == null ? 0 : r[1], slotOf[i],
            null, null);
        continue;
      }
      // A use of a named pattern with conditions: they read the captures it owns.
      Map<String, Object> env = new HashMap<>();
      for (int t = 0; t < i; t++) {
        RuleAutomaton.TagSite s = sites.get(t);
        if (!s.marker() && s.owner() == i) {
          env.put(s.cap().name(), new Slot(s.cap().integer() ? Kind.INT : Kind.TEXT, slotOf[t]));
        }
      }
      List<Cond> conds = check.patterns.get(site.pattern()).def.conds();
      Node.Cond[] nodes = new Node.Cond[conds.size()];
      String[] messages = new String[conds.size()];
      for (int k = 0; k < nodes.length; k++) {
        nodes[k] = (Node.Cond) compile(conds.get(k).expr(), env);
        messages[k] = conds.get(k).otherwise();
      }
      tags[i] = new TypeRule.Tag(true, false, 0, 0, -1, nodes, messages);
    }
    return new TypeRule.Pattern(b.matcher(), tags, next[0]);
  }

  // ── Expressions ──

  /** Compiles {@code e}: names are slots or, in a function's body, the compiled arguments. */
  Object compile(Expr e, Map<String, Object> env) {
    if (e instanceof RuleAst.Num n) {
      return new IntConst(n.value().longValueExact());
    }
    if (e instanceof RuleAst.Str s) {
      return new TextConst(s.value());
    }
    if (e instanceof RuleAst.Name n) {
      Object v = env.get(n.name());
      return v instanceof Slot s ? read(s) : v;
    }
    if (e instanceof RuleAst.Paren p) {
      return compile(p.e(), env);
    }
    if (e instanceof RuleAst.Neg n) {
      if (n.e() instanceof RuleAst.Num lit) {
        return new IntConst(-lit.value().longValueExact());
      }
      return new IntNeg((Node.Int) compile(n.e(), env));
    }
    if (e instanceof RuleAst.Not n) {
      return new CondNot((Node.Cond) compile(n.e(), env));
    }
    if (e instanceof RuleAst.Chain c) {
      return chain(c, env);
    }
    if (e instanceof RuleAst.Cmp c) {
      return comparison(c, env);
    }
    if (e instanceof RuleAst.InRange r) {
      Object a = compile(r.a(), env);
      if (a instanceof Node.Int x) {
        Node.Int lo = (Node.Int) compile(r.lo(), env);
        Node.Int hi = (Node.Int) compile(r.hi(), env);
        if (x instanceof IntSlot slot) {
          return new SlotInRange(slot.slot, lo, hi);
        }
        return new InRangeInt(x, lo, hi);
      }
      Node.Num x = (Node.Num) a;
      return new InRangeNum(x, literal(x.kind, RuleCheck.numLit(r.lo())), literal(x.kind, RuleCheck.numLit(r.hi())));
    }
    if (e instanceof RuleAst.InSet s) {
      Object a = compile(s.a(), env);
      if (a instanceof Node.Text t) {
        Set<String> items = new HashSet<>();
        for (RuleAst.Literal l : s.items()) {
          items.add(l.string());
        }
        return new InSetText(t, items);
      }
      if (a instanceof Node.Int x) {
        List<Long> items = new ArrayList<>();
        for (RuleAst.Literal l : s.items()) {
          if (l.number().bitLength() < 64) {
            items.add(l.number().longValue());
          }
        }
        long[] values = items.stream().mapToLong(Long::longValue).toArray();
        return x instanceof IntSlot slot ? new SlotInSet(slot.slot, values) : new InSetInt(x, values);
      }
      Node.Num x = (Node.Num) a;
      Object[] items = new Object[s.items().size()];
      for (int i = 0; i < items.length; i++) {
        items[i] = literal(x.kind, s.items().get(i).number());
      }
      return new InSetNum(x, items);
    }
    if (e instanceof RuleAst.If i) {
      Node.Cond c = (Node.Cond) compile(i.cond(), env);
      Object a = compile(i.then(), env);
      Object b = compile(i.otherwise(), env);
      if (a instanceof Node.Int x) {
        return new IntIf(c, x, (Node.Int) b);
      }
      return new CondIf(c, (Node.Cond) a, (Node.Cond) b);
    }
    if (e instanceof RuleAst.Call c) {
      RuleCheck.Fn fn = check.fns.get(c.name());
      Map<String, Object> params = new HashMap<>();
      for (int k = 0; k < c.args().size(); k++) {
        params.put(fn.def.params().get(k), compile(c.args().get(k), env));
      }
      return compile(fn.def.body(), params);
    }
    if (e instanceof RuleAst.Len l) {
      Object a = compile(l.args().get(0), env);
      return a instanceof Node.Bytes b ? new LenBytes(b.slot) : new LenText((Node.Text) a);
    }
    if (e instanceof RuleAst.Has h) {
      return new Has(((Slot) env.get(((RuleAst.Name) h.args().get(0)).name())).slot());
    }
    RuleAst.Default d = (RuleAst.Default) e;
    Slot s = (Slot) env.get(d.name());
    if (s.kind() == Kind.INT) {
      return new IntDefault(s.slot(), d.value().number().longValueExact());
    }
    return new TextDefault(s.slot(), d.value().string());
  }

  private static Object read(Slot s) {
    return switch (s.kind()) {
      case INT -> new IntSlot(s.slot());
      case TEXT -> new TextSlot(s.slot());
      case BYTES -> new Node.Bytes(s.slot());
      default -> new Node.Num(valueKind(s.kind()), s.slot());
    };
  }

  private Object chain(RuleAst.Chain c, Map<String, Object> env) {
    Op first = c.ops().get(0);
    List<Object> xs = new ArrayList<>();
    for (Expr x : c.operands()) {
      xs.add(compile(x, env));
    }
    if (first == Op.AND || first == Op.OR) {
      Node.Cond[] cs = xs.toArray(new Node.Cond[0]);
      return first == Op.AND ? new And(cs) : new Or(cs);
    }
    if (first == Op.ADD || first == Op.SUB) {
      Node.Int[] terms = xs.toArray(new Node.Int[0]);
      boolean[] minus = new boolean[terms.length];
      for (int i = 0; i < c.ops().size(); i++) {
        minus[i + 1] = c.ops().get(i) == Op.SUB;
      }
      return new Sum(terms, minus);
    }
    Node.Int acc = (Node.Int) xs.get(0);
    for (int i = 0; i < c.ops().size(); i++) {
      Expr rightExpr = c.operands().get(i + 1);
      Node.Int right = (Node.Int) xs.get(i + 1);
      switch (c.ops().get(i)) {
        case MUL -> {
          // One side is a literal (§6.2): the right one, or else the first operand.
          if (RuleCheck.isNumLit(rightExpr)) {
            acc = new Times(acc, RuleCheck.numLit(rightExpr).longValueExact());
          } else {
            acc = new Times(right, RuleCheck.numLit(c.operands().get(0)).longValueExact());
          }
        }
        case DIV -> acc = new Div(acc, RuleCheck.numLit(rightExpr).longValueExact());
        default -> {
          long k = RuleCheck.numLit(rightExpr).longValueExact();
          acc = acc instanceof IntSlot slot ? new SlotMod(slot.slot, k) : new Mod(acc, k);
        }
      }
    }
    return acc;
  }

  private Object comparison(RuleAst.Cmp c, Map<String, Object> env) {
    Object a = compile(c.a(), env);
    Object b = compile(c.b(), env);
    if (a instanceof Node.Text x) {
      return new TextEq(c.op() == Op.EQ, x, (Node.Text) b);
    }
    if (a instanceof Node.Num x && b instanceof Node.Num y) {
      return new NumCmp(c.op(), x, y);
    }
    if (a instanceof Node.Num x) {
      return new NumLit(c.op(), x, literal(x.kind, RuleCheck.numLit(c.b())));
    }
    if (b instanceof Node.Num y) {
      return new NumLit(flip(c.op()), y, literal(y.kind, RuleCheck.numLit(c.a())));
    }
    Node.Int x = (Node.Int) a;
    Node.Int y = (Node.Int) b;
    if (y instanceof IntConst k) {
      return x instanceof IntSlot slot ? new SlotCmpConst(c.op(), slot.slot, k.v) : new IntCmpConst(c.op(), x, k.v);
    }
    if (x instanceof IntConst k) {
      return y instanceof IntSlot slot ? new SlotCmpConst(flip(c.op()), slot.slot, k.v)
          : new IntCmpConst(flip(c.op()), y, k.v);
    }
    return new IntCmp(c.op(), x, y);
  }

  static boolean compare(Op op, long x, long y) {
    return switch (op) {
      case EQ -> x == y;
      case NE -> x != y;
      case LT -> x < y;
      case LE -> x <= y;
      case GT -> x > y;
      default -> x >= y;
    };
  }

  private static Op flip(Op op) {
    return switch (op) {
      case LT -> Op.GT;
      case LE -> Op.GE;
      case GT -> Op.LT;
      case GE -> Op.LE;
      default -> op;
    };
  }

  /** A number literal as the values of a compared-only kind are: a double, a BigInteger or a BigDecimal. */
  private static Object literal(TypeRule.Kind k, BigInteger n) {
    return switch (k) {
      case FLOAT32, FLOAT64 -> n.doubleValue();
      case DECIMAL -> new BigDecimal(n);
      default -> n;
    };
  }

  /** Compares two compared-only values of one kind, or one with a literal of its kind. */
  static boolean compareNum(Op op, Object a, Object b) {
    if (a instanceof Double x) {
      double p = x;
      double q = (Double) b;
      return switch (op) {
        case EQ -> p == q;
        case NE -> p != q;
        case LT -> p < q;
        case LE -> p <= q;
        case GT -> p > q;
        default -> p >= q;
      };
    }
    int c = a instanceof BigDecimal x ? x.compareTo((BigDecimal) b) : ((BigInteger) a).compareTo((BigInteger) b);
    return RuleConst.compare(op, c);
  }

  // ── Nodes ──

  static final class IntConst extends Node.Int {
    final long v;

    IntConst(long v) {
      this.v = v;
    }

    @Override
    long eval(Frame f) {
      return v;
    }
  }

  static final class IntSlot extends Node.Int {
    final int slot;

    IntSlot(int slot) {
      this.slot = slot;
    }

    @Override
    long eval(Frame f) {
      return f.ints[slot];
    }
  }

  static final class IntDefault extends Node.Int {
    final int slot;
    final long d;

    IntDefault(int slot, long d) {
      this.slot = slot;
      this.d = d;
    }

    @Override
    long eval(Frame f) {
      return f.present[slot] ? f.ints[slot] : d;
    }
  }

  static final class IntNeg extends Node.Int {
    final Node.Int a;

    IntNeg(Node.Int a) {
      this.a = a;
    }

    @Override
    long eval(Frame f) {
      return -a.eval(f);
    }
  }

  static final class Sum extends Node.Int {
    final Node.Int[] terms;
    final boolean[] minus;

    Sum(Node.Int[] terms, boolean[] minus) {
      this.terms = terms;
      this.minus = minus;
    }

    @Override
    long eval(Frame f) {
      long acc = 0;
      for (int i = 0; i < terms.length; i++) {
        long v = terms[i].eval(f);
        acc = minus[i] ? acc - v : acc + v;
      }
      return acc;
    }
  }

  static final class Times extends Node.Int {
    final Node.Int a;
    final long k;

    Times(Node.Int a, long k) {
      this.a = a;
      this.k = k;
    }

    @Override
    long eval(Frame f) {
      return a.eval(f) * k;
    }
  }

  static final class Div extends Node.Int {
    final Node.Int a;
    final long k;

    Div(Node.Int a, long k) {
      this.a = a;
      this.k = k;
    }

    @Override
    long eval(Frame f) {
      return Math.floorDiv(a.eval(f), k);
    }
  }

  static final class Mod extends Node.Int {
    final Node.Int a;
    final long k;

    Mod(Node.Int a, long k) {
      this.a = a;
      this.k = k;
    }

    @Override
    long eval(Frame f) {
      return Math.floorMod(a.eval(f), k);
    }
  }

  static final class IntIf extends Node.Int {
    final Node.Cond c;
    final Node.Int a;
    final Node.Int b;

    IntIf(Node.Cond c, Node.Int a, Node.Int b) {
      this.c = c;
      this.a = a;
      this.b = b;
    }

    @Override
    long eval(Frame f) {
      return c.eval(f) ? a.eval(f) : b.eval(f);
    }
  }

  static final class LenText extends Node.Int {
    final Node.Text a;

    LenText(Node.Text a) {
      this.a = a;
    }

    @Override
    long eval(Frame f) {
      return a.length(f);
    }
  }

  static final class LenBytes extends Node.Int {
    final int slot;

    LenBytes(int slot) {
      this.slot = slot;
    }

    @Override
    long eval(Frame f) {
      return f.ints[slot];
    }
  }

  static final class TextConst extends Node.Text {
    final String v;

    TextConst(String v) {
      this.v = v;
    }

    @Override
    String eval(Frame f) {
      return v;
    }
  }

  static final class TextSlot extends Node.Text {
    final int slot;

    TextSlot(int slot) {
      this.slot = slot;
    }

    @Override
    String eval(Frame f) {
      return TextSlot.read(f, slot);
    }

    @Override
    long length(Frame f) {
      return TextSlot.length(f, slot);
    }

    @Override
    boolean is(Frame f, String lit) {
      return TextSlot.is(f, slot, lit);
    }

    static String read(Frame f, int slot) {
      String s = (String) f.objs[slot];
      long r = f.ints[slot];
      int from = (int) (r >>> 32);
      int to = (int) r;
      return from == 0 && to == s.length() ? s : s.substring(from, to);
    }

    static long length(Frame f, int slot) {
      long r = f.ints[slot];
      return ((String) f.objs[slot]).codePointCount((int) (r >>> 32), (int) r);
    }

    static boolean is(Frame f, int slot, String lit) {
      long r = f.ints[slot];
      int from = (int) (r >>> 32);
      return (int) r - from == lit.length() && ((String) f.objs[slot]).regionMatches(from, lit, 0, lit.length());
    }
  }

  static final class TextDefault extends Node.Text {
    final int slot;
    final String d;

    TextDefault(int slot, String d) {
      this.slot = slot;
      this.d = d;
    }

    @Override
    String eval(Frame f) {
      return f.present[slot] ? TextSlot.read(f, slot) : d;
    }

    @Override
    long length(Frame f) {
      return f.present[slot] ? TextSlot.length(f, slot) : d.codePointCount(0, d.length());
    }

    @Override
    boolean is(Frame f, String lit) {
      return f.present[slot] ? TextSlot.is(f, slot, lit) : d.equals(lit);
    }
  }

  static final class Has extends Node.Cond {
    final int slot;

    Has(int slot) {
      this.slot = slot;
    }

    @Override
    boolean eval(Frame f) {
      return f.present[slot];
    }
  }

  static final class CondNot extends Node.Cond {
    final Node.Cond a;

    CondNot(Node.Cond a) {
      this.a = a;
    }

    @Override
    boolean eval(Frame f) {
      return !a.eval(f);
    }
  }

  static final class And extends Node.Cond {
    final Node.Cond[] cs;

    And(Node.Cond[] cs) {
      this.cs = cs;
    }

    @Override
    boolean eval(Frame f) {
      for (Node.Cond c : cs) {
        if (!c.eval(f)) {
          return false;
        }
      }
      return true;
    }
  }

  static final class Or extends Node.Cond {
    final Node.Cond[] cs;

    Or(Node.Cond[] cs) {
      this.cs = cs;
    }

    @Override
    boolean eval(Frame f) {
      for (Node.Cond c : cs) {
        if (c.eval(f)) {
          return true;
        }
      }
      return false;
    }
  }

  static final class CondIf extends Node.Cond {
    final Node.Cond c;
    final Node.Cond a;
    final Node.Cond b;

    CondIf(Node.Cond c, Node.Cond a, Node.Cond b) {
      this.c = c;
      this.a = a;
      this.b = b;
    }

    @Override
    boolean eval(Frame f) {
      return c.eval(f) ? a.eval(f) : b.eval(f);
    }
  }

  static final class IntCmp extends Node.Cond {
    final Op op;
    final Node.Int a;
    final Node.Int b;

    IntCmp(Op op, Node.Int a, Node.Int b) {
      this.op = op;
      this.a = a;
      this.b = b;
    }

    @Override
    boolean eval(Frame f) {
      long x = a.eval(f);
      long y = b.eval(f);
      return switch (op) {
        case EQ -> x == y;
        case NE -> x != y;
        case LT -> x < y;
        case LE -> x <= y;
        case GT -> x > y;
        default -> x >= y;
      };
    }
  }

  static final class IntCmpConst extends Node.Cond {
    final Op op;
    final Node.Int a;
    final long k;

    IntCmpConst(Op op, Node.Int a, long k) {
      this.op = op;
      this.a = a;
      this.k = k;
    }

    @Override
    boolean eval(Frame f) {
      return compare(op, a.eval(f), k);
    }
  }

  static final class SlotCmpConst extends Node.Cond {
    final Op op;
    final int slot;
    final long k;

    SlotCmpConst(Op op, int slot, long k) {
      this.op = op;
      this.slot = slot;
      this.k = k;
    }

    @Override
    boolean eval(Frame f) {
      return compare(op, f.ints[slot], k);
    }
  }

  static final class SlotInRange extends Node.Cond {
    final int slot;
    final Node.Int lo;
    final Node.Int hi;

    SlotInRange(int slot, Node.Int lo, Node.Int hi) {
      this.slot = slot;
      this.lo = lo;
      this.hi = hi;
    }

    @Override
    boolean eval(Frame f) {
      long x = f.ints[slot];
      return lo.eval(f) <= x && x <= hi.eval(f);
    }
  }

  static final class SlotInSet extends Node.Cond {
    final int slot;
    final long[] items;

    SlotInSet(int slot, long[] items) {
      this.slot = slot;
      this.items = items;
    }

    @Override
    boolean eval(Frame f) {
      long x = f.ints[slot];
      for (long i : items) {
        if (i == x) {
          return true;
        }
      }
      return false;
    }
  }

  static final class SlotMod extends Node.Int {
    final int slot;
    final long k;

    SlotMod(int slot, long k) {
      this.slot = slot;
      this.k = k;
    }

    @Override
    long eval(Frame f) {
      return Math.floorMod(f.ints[slot], k);
    }
  }

  static final class TextEq extends Node.Cond {
    final boolean eq;
    final Node.Text a;
    final Node.Text b;

    TextEq(boolean eq, Node.Text a, Node.Text b) {
      this.eq = eq;
      this.a = a;
      this.b = b;
    }

    @Override
    boolean eval(Frame f) {
      boolean same;
      if (b instanceof TextConst lit) {
        same = a.is(f, lit.v);
      } else if (a instanceof TextConst lit) {
        same = b.is(f, lit.v);
      } else {
        same = a.eval(f).equals(b.eval(f));
      }
      return same == eq;
    }
  }

  static final class NumCmp extends Node.Cond {
    final Op op;
    final Node.Num a;
    final Node.Num b;

    NumCmp(Op op, Node.Num a, Node.Num b) {
      this.op = op;
      this.a = a;
      this.b = b;
    }

    @Override
    boolean eval(Frame f) {
      return compareNum(op, f.objs[a.slot], f.objs[b.slot]);
    }
  }

  static final class NumLit extends Node.Cond {
    final Op op;
    final Node.Num a;
    final Object lit;

    NumLit(Op op, Node.Num a, Object lit) {
      this.op = op;
      this.a = a;
      this.lit = lit;
    }

    @Override
    boolean eval(Frame f) {
      return compareNum(op, f.objs[a.slot], lit);
    }
  }

  static final class InRangeInt extends Node.Cond {
    final Node.Int a;
    final Node.Int lo;
    final Node.Int hi;

    InRangeInt(Node.Int a, Node.Int lo, Node.Int hi) {
      this.a = a;
      this.lo = lo;
      this.hi = hi;
    }

    @Override
    boolean eval(Frame f) {
      long x = a.eval(f);
      return lo.eval(f) <= x && x <= hi.eval(f);
    }
  }

  static final class InRangeNum extends Node.Cond {
    final Node.Num a;
    final Object lo;
    final Object hi;

    InRangeNum(Node.Num a, Object lo, Object hi) {
      this.a = a;
      this.lo = lo;
      this.hi = hi;
    }

    @Override
    boolean eval(Frame f) {
      Object x = f.objs[a.slot];
      return compareNum(Op.GE, x, lo) && compareNum(Op.LE, x, hi);
    }
  }

  static final class InSetInt extends Node.Cond {
    final Node.Int a;
    final long[] items;

    InSetInt(Node.Int a, long[] items) {
      this.a = a;
      this.items = items;
    }

    @Override
    boolean eval(Frame f) {
      long x = a.eval(f);
      for (long i : items) {
        if (i == x) {
          return true;
        }
      }
      return false;
    }
  }

  static final class InSetText extends Node.Cond {
    final Node.Text a;
    final Set<String> items;

    private final String[] few;

    InSetText(Node.Text a, Set<String> items) {
      this.a = a;
      this.items = items;
      this.few = items.size() <= 8 ? items.toArray(new String[0]) : null;
    }

    @Override
    boolean eval(Frame f) {
      if (few == null) {
        return items.contains(a.eval(f));
      }
      for (String s : few) {
        if (a.is(f, s)) {
          return true;
        }
      }
      return false;
    }
  }

  static final class InSetNum extends Node.Cond {
    final Node.Num a;
    final Object[] items;

    InSetNum(Node.Num a, Object[] items) {
      this.a = a;
      this.items = items;
    }

    @Override
    boolean eval(Frame f) {
      Object x = f.objs[a.slot];
      for (Object i : items) {
        if (compareNum(Op.EQ, x, i)) {
          return true;
        }
      }
      return false;
    }
  }
}
