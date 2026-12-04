package org.hausfmt;

import java.util.ArrayList;
import java.util.List;
import java.util.function.Consumer;
import java.util.function.Function;
import org.hausfmt.RuleAst.Expr;
import org.hausfmt.RuleAst.Pat;

/**
 * Walks the trees of the rule language with stacks of their own, so that text nested as deep as
 * the reader allows ({@link RuleParser#MAX_DEPTH}) never uses the thread's stack (spec/rules.md
 * §7.7).
 */
final class RuleWalk {
  private RuleWalk() {}

  /** The parts of a pattern (not the expressions of a capture's range). */
  static List<Pat> kids(Pat p) {
    if (p instanceof RuleAst.Seq s) {
      return s.parts();
    }
    if (p instanceof RuleAst.Alt a) {
      return a.alts();
    }
    if (p instanceof RuleAst.Opt o) {
      return List.of(o.p());
    }
    if (p instanceof RuleAst.Star s) {
      return List.of(s.p());
    }
    if (p instanceof RuleAst.Count c) {
      return List.of(c.p());
    }
    if (p instanceof RuleAst.Group g) {
      return List.of(g.p());
    }
    if (p instanceof RuleAst.Cap c) {
      return List.of(c.p());
    }
    return List.of();
  }

  /** The operands of an expression. */
  static List<Expr> kids(Expr e) {
    if (e instanceof RuleAst.Paren p) {
      return List.of(p.e());
    }
    if (e instanceof RuleAst.Neg n) {
      return List.of(n.e());
    }
    if (e instanceof RuleAst.Not n) {
      return List.of(n.e());
    }
    if (e instanceof RuleAst.Chain c) {
      return c.operands();
    }
    if (e instanceof RuleAst.Cmp c) {
      return List.of(c.a(), c.b());
    }
    if (e instanceof RuleAst.InRange r) {
      return List.of(r.a(), r.lo(), r.hi());
    }
    if (e instanceof RuleAst.InSet s) {
      return List.of(s.a());
    }
    if (e instanceof RuleAst.If i) {
      return List.of(i.cond(), i.then(), i.otherwise());
    }
    if (e instanceof RuleAst.Call c) {
      return c.args();
    }
    if (e instanceof RuleAst.Len l) {
      return l.args();
    }
    if (e instanceof RuleAst.Has h) {
      return h.args();
    }
    return List.of();
  }

  /** Calls {@code f} on every node of {@code root}, parents before their parts, in source order. */
  static <N> void each(N root, Function<N, List<N>> kids, Consumer<N> f) {
    List<N> stack = new ArrayList<>();
    stack.add(root);
    while (!stack.isEmpty()) {
      N n = stack.remove(stack.size() - 1);
      f.accept(n);
      List<N> k = kids.apply(n);
      for (int i = k.size() - 1; i >= 0; i--) {
        stack.add(k.get(i));
      }
    }
  }

  static void eachPat(Pat root, Consumer<Pat> f) {
    each(root, RuleWalk::kids, f);
  }

  static void eachExpr(Expr root, Consumer<Expr> f) {
    each(root, RuleWalk::kids, f);
  }

  /** A fold over a tree: a context passed down to each part, a result passed up. */
  interface Fold<N, C, R> {
    /** The context of the part {@code i} of {@code parent}. */
    C down(N parent, C ctx, int i, N part);

    /** The result of {@code n}, from the results of its parts. */
    R up(N n, C ctx, List<R> parts);
  }

  private static final class Frame<N, C, R> {
    final N node;
    final C ctx;
    final List<N> kids;
    final List<R> results;

    Frame(N node, C ctx, List<N> kids) {
      this.node = node;
      this.ctx = ctx;
      this.kids = kids;
      this.results = new ArrayList<>(kids.size());
    }
  }

  /** Folds {@code root}, the parts of each node in order, with a stack of its own. */
  static <N, C, R> R fold(N root, C ctx, Function<N, List<N>> kids, Fold<N, C, R> f) {
    List<Frame<N, C, R>> stack = new ArrayList<>();
    stack.add(new Frame<>(root, ctx, kids.apply(root)));
    while (true) {
      Frame<N, C, R> top = stack.get(stack.size() - 1);
      int i = top.results.size();
      if (i < top.kids.size()) {
        N part = top.kids.get(i);
        C c = f.down(top.node, top.ctx, i, part);
        stack.add(new Frame<>(part, c, kids.apply(part)));
        continue;
      }
      R r = f.up(top.node, top.ctx, top.results);
      stack.remove(stack.size() - 1);
      if (stack.isEmpty()) {
        return r;
      }
      stack.get(stack.size() - 1).results.add(r);
    }
  }
}
