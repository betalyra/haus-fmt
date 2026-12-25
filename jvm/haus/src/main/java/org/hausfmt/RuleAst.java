package org.hausfmt;

import java.math.BigInteger;
import java.util.List;

/**
 * The syntax tree of the rule language (spec/rules.md §3): character sets, named patterns,
 * functions and the rules written after a type. Positions are char offsets into the schema file.
 *
 * <p>Expressions and patterns are lists of their nodes, each after its parts and the whole last, as
 * the parser reads them: a pass over one is a loop, whatever its length and depth.
 */
final class RuleAst {
  private RuleAst() {}

  private static final int[] NONE = new int[0];

  // ── Patterns (§5) ──

  enum P {
    LITERAL, // "text"
    RANGE, // "a".."f"
    REF, // a character set, built-in or defined, or a named pattern
    SEQ, // p q …, two or more
    ALT, // p | q | …, two or more
    OPT, // p?
    STAR, // p*
    COUNT, // p*n, p*n..m, p*n..
    CAPTURE // {name: p}, {name: p in lo..hi}
  }

  /** A node of a pattern, its parts by their places in the pattern's list. */
  static final class PatNode {
    final P kind;
    final int pos;
    final int[] parts;
    /** A reference's or a capture's name. */
    final String name;
    /** The literal; the ends of a range as written (each must be one code point, checked at load). */
    final String text;
    final String to;
    /** The counts as written, of any size; {@code most} null for {@code p*n..}. */
    final BigInteger least;
    final BigInteger most;
    /** The ends of an integer capture's range, else null. */
    final Expr lo;
    final Expr hi;
    /** Whether it is written in parentheses, {@code ( p )}. */
    boolean parens;

    private PatNode(P kind, int pos, int[] parts, String name, String text, String to, BigInteger least, BigInteger most,
        Expr lo, Expr hi) {
      this.kind = kind;
      this.pos = pos;
      this.parts = parts;
      this.name = name;
      this.text = text;
      this.to = to;
      this.least = least;
      this.most = most;
      this.lo = lo;
      this.hi = hi;
    }

    static PatNode literal(int pos, String text) {
      return new PatNode(P.LITERAL, pos, NONE, null, text, null, null, null, null, null);
    }

    static PatNode range(int pos, String from, String to) {
      return new PatNode(P.RANGE, pos, NONE, null, from, to, null, null, null, null);
    }

    static PatNode ref(int pos, String name) {
      return new PatNode(P.REF, pos, NONE, name, null, null, null, null, null, null);
    }

    /** A sequence, an alternative, an option or a star. */
    static PatNode of(P kind, int pos, int... parts) {
      return new PatNode(kind, pos, parts, null, null, null, null, null, null, null);
    }

    static PatNode count(int pos, int part, BigInteger least, BigInteger most) {
      return new PatNode(P.COUNT, pos, new int[] {part}, null, null, null, least, most, null, null);
    }

    static PatNode capture(int pos, String name, int part, Expr lo, Expr hi) {
      return new PatNode(P.CAPTURE, pos, new int[] {part}, name, null, null, null, null, lo, hi);
    }

    boolean integer() {
      return lo != null;
    }
  }

  /** A pattern: its nodes, the whole last. */
  record Pat(int pos, List<PatNode> nodes) {
    PatNode root() {
      return nodes.get(nodes.size() - 1);
    }
  }

  // ── Expressions (§6) ──

  enum Op {
    NUMBER, TEXT, NAME, HAS, DEFAULT, CALL, LEN("len"), NEG("-"), NOT("not"), IF("if"), IN_RANGE("in"), IN_SET("in"),
    ADD("+"), SUB("-"), MUL("*"), DIV("div"), MOD("mod"), AND("and"), OR("or"),
    EQ("=="), NE("!="), LT("<"), LE("<="), GT(">"), GE(">=");

    final String text;

    Op() {
      this("");
    }

    Op(String text) {
      this.text = text;
    }

    boolean compares() {
      return ordinal() >= EQ.ordinal();
    }

    /** The same comparison with its sides exchanged. */
    Op flipped() {
      return switch (this) {
        case LT -> GT;
        case LE -> GE;
        case GT -> LT;
        case GE -> LE;
        default -> this;
      };
    }
  }

  /** A literal: a number, written with a minus or a fraction or not, or a string after its escapes. */
  record Literal(int pos, ExactNumber number, boolean minus, boolean fraction, String string) {
    Literal negated(int minusPos) {
      return new Literal(minusPos, number.negate(), true, fraction, null);
    }
  }

  /** A node of an expression, its operands by their places in the expression's list. */
  static final class Node {
    final Op op;
    final int pos;
    final int[] kids;
    /** The name of NAME, HAS, DEFAULT and CALL. */
    final String name;
    /** The literal of NUMBER, TEXT and DEFAULT; the elements of IN_SET. */
    final List<Literal> literals;
    /** Whether it is written in parentheses: {@code (3)} is no literal (§6.2). */
    boolean parens;

    Node(Op op, int pos, String name, List<Literal> literals, int... kids) {
      this.op = op;
      this.pos = pos;
      this.kids = kids;
      this.name = name;
      this.literals = literals;
    }

    /** A number literal as an operand that must be one (§6.2): not in parentheses. */
    boolean isNumber() {
      return op == Op.NUMBER && !parens;
    }

    Literal literal() {
      return literals.get(0);
    }
  }

  /** An expression: its nodes, the whole last. */
  record Expr(int pos, List<Node> nodes) {
    /** Its nodes as §7.2 counts them: one for each operator, name and literal, those of sets too. */
    long entries() {
      return nodes.size() + nodes.stream().filter(n -> n.op == Op.IN_SET).mapToLong(n -> n.literals.size()).sum();
    }
  }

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

  /** A binder {@code Tag} or {@code Tag(sub, …)} ({@code subs} empty without parentheses). */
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
