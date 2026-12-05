package org.hausfmt;

import java.util.HashMap;
import java.util.List;
import java.util.Map;
import org.hausfmt.RuleAst.Expr;
import org.hausfmt.RuleAst.Op;

/**
 * Evaluates the constant expressions of capture ranges when a schema is loaded (spec/rules.md
 * §5.4): integers, texts and conditions, calls with their bodies. They passed the kind, size and
 * 64-bit checks, so the arithmetic is exact and the recursion at most 128 levels deep.
 */
final class RuleConst {
  private RuleConst() {}

  /** The value of {@code e}: a {@link Long}, a {@link String} or a {@link Boolean}. */
  static Object eval(Expr e, Map<String, Object> env, Map<String, RuleCheck.Fn> fns) {
    if (e instanceof RuleAst.Num n) {
      return n.value().longValueExact();
    }
    if (e instanceof RuleAst.Str s) {
      return s.value();
    }
    if (e instanceof RuleAst.Name n) {
      return env.get(n.name());
    }
    if (e instanceof RuleAst.Paren p) {
      return eval(p.e(), env, fns);
    }
    if (e instanceof RuleAst.Neg n) {
      return -(Long) eval(n.e(), env, fns);
    }
    if (e instanceof RuleAst.Not n) {
      return !(Boolean) eval(n.e(), env, fns);
    }
    if (e instanceof RuleAst.Chain c) {
      Op first = c.ops().get(0);
      if (first == Op.AND || first == Op.OR) {
        boolean acc = first == Op.AND;
        for (Expr x : c.operands()) {
          boolean v = (Boolean) eval(x, env, fns);
          acc = first == Op.AND ? acc && v : acc || v;
        }
        return acc;
      }
      long acc = (Long) eval(c.operands().get(0), env, fns);
      for (int i = 0; i < c.ops().size(); i++) {
        long b = (Long) eval(c.operands().get(i + 1), env, fns);
        acc = switch (c.ops().get(i)) {
          case ADD -> acc + b;
          case SUB -> acc - b;
          case MUL -> acc * b;
          case DIV -> Math.floorDiv(acc, b);
          default -> Math.floorMod(acc, b);
        };
      }
      return acc;
    }
    if (e instanceof RuleAst.Cmp c) {
      Object a = eval(c.a(), env, fns);
      Object b = eval(c.b(), env, fns);
      if (a instanceof String x) {
        return (c.op() == Op.EQ) == x.equals(b);
      }
      return compare(c.op(), Long.compare((Long) a, (Long) b));
    }
    if (e instanceof RuleAst.InRange r) {
      long a = (Long) eval(r.a(), env, fns);
      return (Long) eval(r.lo(), env, fns) <= a && a <= (Long) eval(r.hi(), env, fns);
    }
    if (e instanceof RuleAst.InSet s) {
      Object a = eval(s.a(), env, fns);
      for (RuleAst.Literal l : s.items()) {
        if (a instanceof String x ? x.equals(l.string()) : l.number() != null && l.number().bitLength() < 64
            && l.number().longValue() == (Long) a) {
          return true;
        }
      }
      return false;
    }
    if (e instanceof RuleAst.If i) {
      return (Boolean) eval(i.cond(), env, fns) ? eval(i.then(), env, fns) : eval(i.otherwise(), env, fns);
    }
    if (e instanceof RuleAst.Call c) {
      RuleCheck.Fn fn = fns.get(c.name());
      Map<String, Object> params = new HashMap<>();
      List<String> names = fn.def.params();
      for (int i = 0; i < names.size(); i++) {
        params.put(names.get(i), eval(c.args().get(i), env, fns));
      }
      return eval(fn.def.body(), params, fns);
    }
    RuleAst.Len l = (RuleAst.Len) e;
    String s = (String) eval(l.args().get(0), env, fns);
    return (long) s.codePointCount(0, s.length());
  }

  static boolean compare(Op op, int c) {
    return switch (op) {
      case EQ -> c == 0;
      case NE -> c != 0;
      case LT -> c < 0;
      case LE -> c <= 0;
      case GT -> c > 0;
      default -> c >= 0;
    };
  }
}
