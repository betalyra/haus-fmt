package org.hausfmt;

import java.math.BigInteger;
import java.util.List;

/**
 * The syntax tree of the rule language (spec/rules.md §3): character sets, named patterns,
 * functions and the rules written after a type. Positions are char offsets into the schema file.
 *
 * <p>Trees are as written, of any depth (the reader reads text of any depth, spec/rules.md §7.7),
 * so the passes that read them before the size limits are checked walk them with stacks of their
 * own ({@link RuleWalk}), never the thread's. Operator chains ({@code a + b + c}, {@code a or b or c})
 * are one node each, however long.
 */
final class RuleAst {
  private RuleAst() {}

  // ── Patterns (§5) ──

  /** A pattern as written. */
  sealed interface Pat permits Lit, Range, Ref, Seq, Alt, Opt, Star, Count, Group, Cap {
    int pos();
  }

  /** {@code "text"}: its code points. */
  record Lit(int pos, int[] cps) implements Pat {}

  /** {@code "a".."f"}: the two strings as written (each must be one code point, checked at load). */
  record Range(int pos, String from, String to) implements Pat {}

  /** A character set (built-in or defined) or a named pattern. */
  record Ref(int pos, String name) implements Pat {}

  /** {@code p q …}, two or more. */
  record Seq(int pos, List<Pat> parts) implements Pat {}

  /** {@code p | q | …}, two or more. */
  record Alt(int pos, List<Pat> alts) implements Pat {}

  /** {@code p?}. */
  record Opt(int pos, Pat p) implements Pat {}

  /** {@code p*}. */
  record Star(int pos, Pat p) implements Pat {}

  /** {@code p*n}, {@code p*n..m}, {@code p*n..} ({@code m} null): counts as written, of any size. */
  record Count(int pos, Pat p, BigInteger n, BigInteger m) implements Pat {}

  /** {@code ( p )}. */
  record Group(int pos, Pat p) implements Pat {}

  /** {@code {name: p}}, or {@code {name: p in lo..hi}}, an integer capture. */
  record Cap(int pos, String name, Pat p, Expr lo, Expr hi) implements Pat {
    boolean integer() {
      return lo != null;
    }
  }

  // ── Expressions (§6) ──

  enum Op {
    ADD("+"), SUB("-"), MUL("*"), DIV("div"), MOD("mod"), AND("and"), OR("or"),
    EQ("=="), NE("!="), LT("<"), LE("<="), GT(">"), GE(">=");

    final String text;

    Op(String text) {
      this.text = text;
    }
  }

  /** An expression as written. */
  sealed interface Expr permits Num, Str, Name, Paren, Neg, Not, Chain, Cmp, InRange, InSet, If, Call, Len, Has, Default {
    int pos();
  }

  /** A number literal (without sign), of any size: the 64-bit check is a load step. */
  record Num(int pos, BigInteger value) implements Expr {}

  /** A string literal, after its escapes. */
  record Str(int pos, String value) implements Expr {}

  record Name(int pos, String name) implements Expr {}

  record Paren(int pos, Expr e) implements Expr {}

  /** A unary minus; a negative literal when its operand is a {@link Num} itself. */
  record Neg(int pos, Expr e) implements Expr {}

  record Not(int pos, Expr e) implements Expr {}

  /**
   * A chain of one precedence level, grouping to the left: {@code + -}, {@code * div mod},
   * {@code and}, {@code or}. {@code ops.get(i)} stands between {@code operands.get(i)} and
   * {@code operands.get(i + 1)}.
   */
  record Chain(int pos, List<Expr> operands, List<Op> ops) implements Expr {}

  /** A comparison {@code a op b}. */
  record Cmp(int pos, Op op, Expr a, Expr b) implements Expr {}

  /** {@code a in lo..hi}. */
  record InRange(int pos, Expr a, Expr lo, Expr hi) implements Expr {}

  /** {@code a in { l, … }}. */
  record InSet(int pos, Expr a, List<Literal> items) implements Expr {}

  record If(int pos, Expr cond, Expr then, Expr otherwise) implements Expr {}

  /** A call of a function {@code f(a, …)}. */
  record Call(int pos, String name, List<Expr> args) implements Expr {}

  /** {@code len(…)}: its arguments as written (one is valid). */
  record Len(int pos, List<Expr> args) implements Expr {}

  /** {@code has(…)}: its arguments as written (one capture name is valid). */
  record Has(int pos, List<Expr> args) implements Expr {}

  /** {@code name ?? literal}. */
  record Default(int pos, String name, Literal value) implements Expr {}

  /** A literal of a set or after {@code ??}: a number with its sign, or a string. */
  record Literal(int pos, BigInteger number, String string) {}

  // ── Conditions, rules and definitions ──

  /**
   * A condition: {@code name is pattern} ({@code isName} set) or an expression, with its
   * {@code otherwise} message or null.
   */
  record Cond(int pos, String isName, Pat pat, Expr expr, String otherwise) {
    boolean isMatch() {
      return isName != null;
    }
  }

  /** A binder {@code Tag} or {@code Tag(sub, …)} ({@code subs} null without parentheses). */
  record Binder(int pos, String tag, List<Sub> subs) {}

  /** {@code _}, a name, or a nested binder. */
  record Sub(int pos, String name, Binder nested) {
    boolean skip() {
      return "_".equals(name);
    }
  }

  /**
   * A clause: a case clause ({@code binder} set, its conditions) or a tag clause ({@code tagPat}
   * and {@code tagOtherwise}).
   */
  record Clause(int pos, Binder binder, List<Cond> conds, Pat tagPat, String tagOtherwise) {
    boolean isTag() {
      return binder == null;
    }
  }

  /** {@code ok VALUE} or {@code bad VALUE}. */
  record Example(int pos, boolean ok, Value value) {}

  /** A type's rule: {@code by}, its clauses and its examples. */
  record Rule(int pos, String by, List<Clause> clauses, List<Example> examples) {}

  /** A definition of the rule language at the top level of a file. */
  sealed interface Def permits CharsDef, FnDef, PatDef {
    int pos();

    String name();

    int namePos();
  }

  /** An item of a character set: one string, a range, or a set's name. */
  record CItem(int pos, String from, String to, String ref) {}

  record CharsDef(int pos, String name, int namePos, List<CItem> items) implements Def {}

  record FnDef(int pos, String name, int namePos, List<String> params, List<Integer> paramPos, Expr body)
      implements Def {}

  record PatDef(int pos, String name, int namePos, Pat body, List<Cond> conds) implements Def {}
}
