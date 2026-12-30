package org.hausfmt;

import java.math.BigInteger;
import java.nio.charset.StandardCharsets;
import java.util.ArrayList;
import java.util.List;
import java.util.Set;
import org.hausfmt.RuleAst.Binder;
import org.hausfmt.RuleAst.CItem;
import org.hausfmt.RuleAst.Clause;
import org.hausfmt.RuleAst.Cond;
import org.hausfmt.RuleAst.Example;
import org.hausfmt.RuleAst.Expr;
import org.hausfmt.RuleAst.Literal;
import org.hausfmt.RuleAst.Node;
import org.hausfmt.RuleAst.Op;
import org.hausfmt.RuleAst.P;
import org.hausfmt.RuleAst.Pat;
import org.hausfmt.RuleAst.PatNode;
import org.hausfmt.RuleAst.Sub;
import org.hausfmt.SchemaSyntax.Fail;

/**
 * The parser of the rule language (spec/rules.md §3, grammar.ebnf), on the cursor of the schema
 * file it is part of. Patterns, expressions and binders are read with stacks of their own, never
 * by recursion, and nest at most 128 levels deep (§7.6); a chain of operators or parts may have any
 * length.
 */
final class RuleParser {
  /** The words of the rule language (§3.1). */
  static final Set<String> WORDS = Set.of("type", "fn", "pattern", "chars", "where", "is", "otherwise", "in", "by",
      "ok", "bad", "tag", "if", "then", "else", "and", "or", "not", "div", "mod", "has", "len");

  /** The built-in character sets (§5.1). */
  static final Set<String> BUILTIN_SETS = Set.of("digit", "upper", "lower", "alpha", "alnum");

  /** The deepest nesting of a pattern, an expression or a binder, as written (§7.6). */
  private static final int NESTING = 128;

  /** The characters of a number of the rule language, {@code _} and {@code .} counted (§3.2). */
  private static final int MAX_NUMBER = 1000;

  private final SchemaSyntax.Cursor c;
  private final String s;
  /** The end of the last token read, before the blanks after it. */
  private int lastEnd;

  RuleParser(SchemaSyntax.Cursor c) {
    this.c = c;
    this.s = c.s;
  }

  /** Whether {@code w} is a word or a built-in character set: never a type parameter (§3.1). */
  static boolean isReserved(String w) {
    return WORDS.contains(w) || BUILTIN_SETS.contains(w);
  }

  /** Whether {@code w} can be a name of the rule language (§3.1). */
  static boolean isName(String w) {
    return isPname(w) && !BUILTIN_SETS.contains(w);
  }

  /** Whether {@code w} can name a character set or named pattern in a pattern ({@code pname}). */
  static boolean isPname(String w) {
    if (w.isEmpty() || !(SchemaSyntax.isLower(w.charAt(0)) || w.charAt(0) == '_')) {
      return false;
    }
    return !w.equals("_") && !WORDS.contains(w) && !w.equals("import");
  }

  // ── Tokens ──

  private char ch(int i) {
    return i < s.length() ? s.charAt(i) : 0;
  }

  private String word() {
    return c.peekWord();
  }

  /** Moves past {@code n} chars of a token, and the blanks after it. */
  private void skip(int n) {
    c.pos += n;
    lastEnd = c.pos;
    c.ws();
  }

  private Fail expected(String what) {
    return c.expected(what);
  }

  private boolean isWord(String w) {
    return word().equals(w);
  }

  private void needWord(String w) {
    if (!isWord(w)) {
      throw expected("'" + w + "'");
    }
    skip(w.length());
  }

  private boolean symbol(String sym) {
    if (!s.startsWith(sym, c.pos)) {
      return false;
    }
    skip(sym.length());
    return true;
  }

  private void need(String sym) {
    if (!symbol(sym)) {
      throw expected("'" + sym + "'");
    }
  }

  /** Reads a name (§3.1): a word, {@code import} or a built-in character set name there is {@code schema-syntax}. */
  private String name(String what) {
    String w = word();
    if (!isName(w)) {
      if (!w.isEmpty() && (SchemaSyntax.isLower(w.charAt(0)) || w.charAt(0) == '_')) {
        throw new Fail(c.pos, ErrorCode.SCHEMA_SYNTAX, "expected " + what + ", found '" + w + "', which can't be a name"
            + " (the words of the rule language, import, _ and the built-in character sets are no names)");
      }
      throw expected(what);
    }
    skip(w.length());
    return w;
  }

  /** Reads a basic string (the core's, never a block string, §3.2) and returns its value. */
  private String string() {
    int start = c.pos;
    if (s.startsWith("\"\"\"", start)) {
      // `"""` is "" and a '"' after it (§3.2).
      skip(2);
      return "";
    }
    int i = start + 1;
    while (i < s.length() && s.charAt(i) != '"' && s.charAt(i) != '\n') {
      if (s.charAt(i) == '\\') {
        i++;
      }
      i++;
    }
    Value v;
    try {
      v = Haus.parse(s.substring(start, Math.min(i + 1, s.length())));
    } catch (HausException e) {
      throw c.dataError(e, start, "in a string");
    }
    c.pos = i + 1;
    lastEnd = c.pos;
    c.ws();
    return v instanceof Value.Text t ? t.value() : "";
  }

  /** The end of the digits, with single {@code _} between them, from {@code i} on. */
  private int digits(int i) {
    while (true) {
      if (SchemaSyntax.isDigit(ch(i))) {
        i++;
      } else if (ch(i) == '_' && SchemaSyntax.isDigit(ch(i + 1)) && SchemaSyntax.isDigit(ch(i - 1))) {
        i += 2;
      } else {
        return i;
      }
    }
  }

  /**
   * Reads a number of the rule language (§3.2), a digit being at the cursor, and gives its text
   * without {@code _}; the blanks after it are left. {@code fraction}: it may have one.
   */
  private String number(boolean fraction) {
    int start = c.pos;
    int i = ch(start) == '0' ? start + 1 : digits(start);
    if (fraction && ch(i) == '.' && SchemaSyntax.isDigit(ch(i + 1))) {
      i = digits(i + 1);
    }
    char next = ch(i);
    if (SchemaSyntax.isWord(next) || next == '.' && ch(i + 1) != '.') {
      throw new Fail(start, ErrorCode.SCHEMA_SYNTAX, "a number of the rule language is 0 or a digit 1-9 followed by digits,"
          + " with single _ between them" + (fraction ? ", and perhaps a fraction (0.25)" : "") + ", and a blank before a word");
    }
    if (i - start > MAX_NUMBER) {
      throw new Fail(start, ErrorCode.NUMBER_TOO_LONG, "a number of more than " + MAX_NUMBER + " characters");
    }
    c.pos = i;
    lastEnd = i;
    return s.substring(start, i).replace("_", "");
  }

  private static Fail tooDeep(int pos, String what) {
    return new Fail(pos, ErrorCode.RULE_TOO_LARGE, what + " nests at most " + NESTING + " levels");
  }

  private String otherwise() {
    if (!isWord("otherwise")) {
      return null;
    }
    skip("otherwise".length());
    if (ch(c.pos) != '"') {
      throw expected("a string after otherwise");
    }
    return string();
  }

  // ── Definitions ──

  /** {@code chars name = item | …}. */
  RuleAst.CharsDef charsDef() {
    int at = c.pos;
    skip("chars".length());
    int namePos = c.pos;
    String name = name("a name for the character set");
    need("=");
    List<CItem> items = new ArrayList<>();
    do {
      int p = c.pos;
      if (ch(p) == '"') {
        String from = string();
        String to = null;
        if (c.pos == lastEnd && s.startsWith("..", c.pos)) {
          to = rangeEnd();
        }
        items.add(new CItem(p, from, to, null));
      } else if (isPname(word())) {
        String w = word();
        skip(w.length());
        items.add(new CItem(p, null, null, w));
      } else {
        throw expected("a character, a range \"a\"..\"f\" or a character set");
      }
    } while (symbol("|"));
    return new RuleAst.CharsDef(at, name, namePos, items);
  }

  /** After a string: {@code .."b"}, with no blank inside (§3.2). */
  private String rangeEnd() {
    c.pos += 2;
    if (ch(c.pos) != '"') {
      throw expected("a string right after '..' (a range of characters is one token: \"a\"..\"f\")");
    }
    return string();
  }

  /** {@code fn name(params) = expr}. */
  RuleAst.FnDef fnDef() {
    int at = c.pos;
    skip("fn".length());
    int namePos = c.pos;
    String name = name("a name for the function");
    need("(");
    List<String> params = new ArrayList<>();
    List<Integer> paramPos = new ArrayList<>();
    if (!symbol(")")) {
      do {
        paramPos.add(c.pos);
        params.add(name("a parameter name"));
      } while (symbol(","));
      need(")");
    }
    need("=");
    Expr body = expr(false, 0);
    return new RuleAst.FnDef(at, name, namePos, params, paramPos, body);
  }

  /** {@code pattern name = pattern [where cond, …]}. */
  RuleAst.PatDef patDef() {
    int at = c.pos;
    skip("pattern".length());
    int namePos = c.pos;
    String name = name("a name for the pattern");
    need("=");
    Pat body = pattern();
    List<Cond> conds = new ArrayList<>();
    if (isWord("where")) {
      skip("where".length());
      conds.add(cond());
      while (symbol(",")) {
        if (endsDefinition()) {
          break;
        }
        conds.add(cond());
      }
    }
    return new RuleAst.PatDef(at, name, namePos, body, conds);
  }

  /** Whether what follows ends a named pattern's conditions after a comma (§3.3). */
  private boolean endsDefinition() {
    if (c.pos >= s.length() || ch(c.pos) == '@') {
      return true;
    }
    String w = word();
    return w.equals("type") || w.equals("fn") || w.equals("pattern") || w.equals("chars") || w.equals("import");
  }

  /** A type's rule: {@code by "…"}, its clauses, its examples (§3.3). */
  RuleAst.Rule rule() {
    int at = c.pos;
    skip("by".length());
    if (ch(c.pos) != '"') {
      throw expected("a string after by: the definition the rule rests on");
    }
    String by = string();
    List<Clause> clauses = new ArrayList<>();
    while (isWord("where")) {
      clauses.add(clause());
    }
    List<Example> examples = new ArrayList<>();
    while (isWord("ok") || isWord("bad")) {
      examples(examples);
    }
    if (examples.isEmpty()) {
      throw expected(clauses.isEmpty() ? "a clause (where …) or an example (ok …, bad …)" : "an example (ok …, bad …)");
    }
    return new RuleAst.Rule(at, by, clauses, examples);
  }

  private Clause clause() {
    int at = c.pos;
    skip("where".length());
    if (isWord("tag")) {
      skip("tag".length());
      needWord("is");
      Pat p = pattern();
      return new Clause(at, null, List.of(), p, otherwise());
    }
    Binder b = binder();
    need(":");
    List<Cond> conds = new ArrayList<>();
    conds.add(cond());
    while (symbol(",")) {
      if (isWord("where") || isWord("ok") || isWord("bad")) {
        break;
      }
      conds.add(cond());
    }
    return new Clause(at, b, conds, null, null);
  }

  /** A binder, read with a stack: {@code Tag} or {@code Tag(sub, …)}. */
  private Binder binder() {
    final class Open {
      final int pos;
      final String tag;
      final List<Sub> subs = new ArrayList<>();

      Open(int pos, String tag) {
        this.pos = pos;
        this.tag = tag;
      }
    }
    List<Open> stack = new ArrayList<>();
    heads:
    while (true) {
      int at = c.pos;
      if (stack.size() > NESTING) {
        throw tooDeep(at, "a binder");
      }
      String tag = c.upper("a tag").name();
      Binder done = null;
      if (ch(c.pos) == '(') {
        skip(1);
        stack.add(new Open(at, tag));
      } else {
        done = new Binder(at, tag, List.of());
      }
      while (true) {
        if (done != null) {
          if (stack.isEmpty()) {
            return done;
          }
          stack.get(stack.size() - 1).subs.add(new Sub(done.pos(), null, done));
          done = null;
          if (symbol(")")) {
            Open t = stack.remove(stack.size() - 1);
            done = new Binder(t.pos, t.tag, List.copyOf(t.subs));
            continue;
          }
          if (!symbol(",")) {
            throw expected("',' or ')'");
          }
        }
        int subPos = c.pos;
        String w = word();
        if (!w.isEmpty() && SchemaSyntax.isUpper(w.charAt(0))) {
          continue heads;
        }
        Open top = stack.get(stack.size() - 1);
        if (w.equals("_")) {
          skip(1);
          top.subs.add(new Sub(subPos, "_", null));
        } else {
          top.subs.add(new Sub(subPos, name("a name, _ or a binder"), null));
        }
        if (symbol(")")) {
          Open t = stack.remove(stack.size() - 1);
          done = new Binder(t.pos, t.tag, List.copyOf(t.subs));
        } else if (!symbol(",")) {
          throw expected("',' or ')'");
        }
      }
    }
  }

  /**
   * Examples: {@code ok VALUE, VALUE…} or {@code bad …}, each value one example, read by the data
   * parser (§3.3, §4.4).
   */
  private void examples(List<Example> out) {
    int at = c.pos;
    boolean ok = isWord("ok");
    skip(ok ? 2 : 3);
    out.add(example(at, ok));
    while (ch(c.pos) == ',') {
      int comma = c.pos;
      skip(1);
      String w = word();
      boolean bytes = w.equals("x") && ch(c.pos + 1) == '"';
      if (c.pos >= s.length() || !bytes && !w.isEmpty() && SchemaSyntax.isLower(w.charAt(0))) {
        throw new Fail(comma, ErrorCode.SCHEMA_SYNTAX, "a comma after an example's last value");
      }
      out.add(example(at, ok));
    }
  }

  /**
   * One example's value at the cursor. Most are short, so a piece of the text is read first, then a
   * larger one where the value isn't known to end in it: each is read a few times at most.
   */
  private Example example(int at, boolean ok) {
    int start = c.pos;
    for (long piece = 64; ; piece *= 4) {
      int end = (int) Math.min(start + piece, s.length());
      try {
        c.pos = start + value(start, s.substring(start, end));
        lastEnd = c.pos;
        c.ws();
      } catch (Fail f) {
        if (end == s.length()) {
          throw f;
        }
        continue;
      }
      if (c.pos < end || end == s.length()) {
        return new Example(at, ok, read);
      }
    }
  }

  /** The value of the last example read. */
  private Value read;

  /** Reads the value that {@code text}, from {@code start} on, starts with: how many chars it has. */
  private int value(int start, String text) {
    byte[] bytes = text.getBytes(StandardCharsets.UTF_8);
    Parser p = new Parser(new Source(bytes), Limits.DEFAULT, false, false);
    try {
      read = p.one();
    } catch (SyntaxError e) {
      throw new Fail(start + chars(bytes, e.pos), exampleCode(e.code), "in an example: " + e.reason);
    } catch (HausException e) {
      throw new Fail(start, exampleCode(e.code()), "in an example: " + e.reason());
    }
    return chars(bytes, p.position());
  }

  /**
   * The code of a data error in an example: those of comments, whitespace, strings and limits as in
   * data (§8.1), any other mistake {@code schema-syntax} (an example that is no haus value).
   */
  private static ErrorCode exampleCode(ErrorCode code) {
    return switch (code) {
      case LONE_CARRIAGE_RETURN, CONTROL_CHARACTER, BIDI_CONTROL, STRAY_SLASH, UNTERMINATED_COMMENT, INVALID_UTF8,
          UNTERMINATED_STRING, STRING_LINE_BREAK, INVALID_ESCAPE, INVALID_UNICODE_ESCAPE, BLOCK_STRING_OPENING,
          BLOCK_STRING_CLOSING, BLOCK_STRING_INDENT, UNTERMINATED_BLOCK_STRING, NUMBER_TOO_LONG, EXPONENT_TOO_LARGE,
          NESTING_TOO_DEEP -> code;
      default -> ErrorCode.SCHEMA_SYNTAX;
    };
  }

  /** The number of chars of the UTF-8 bytes {@code b[0..n)}. */
  private static int chars(byte[] b, int n) {
    int chars = 0;
    for (int i = 0; i < n && i < b.length; ) {
      int x = b[i] & 0xff;
      int len = x < 0x80 ? 1 : x < 0xe0 ? 2 : x < 0xf0 ? 3 : 4;
      chars += len == 4 ? 2 : 1;
      i += len;
    }
    return chars;
  }

  /** A condition: {@code name is pattern} or an expression, and its {@code otherwise} (§3.3). */
  private Cond cond() {
    int at = c.pos;
    String w = word();
    if (isName(w)) {
      int save = c.pos;
      int saveEnd = lastEnd;
      skip(w.length());
      if (isWord("is")) {
        skip(2);
        Pat p = pattern();
        return new Cond(at, w, p, null, otherwise());
      }
      c.pos = save;
      lastEnd = saveEnd;
    }
    Expr e = expr(false, 0);
    return new Cond(at, null, null, e, otherwise());
  }

  // ── Patterns (§5) ──

  /** A pattern being read: the whole, a group, or a capture. */
  private static final class PFrame {
    final P kind; // null for the whole, SEQ for a group, CAPTURE
    final int pos;
    final String name;
    final List<Integer> alts = new ArrayList<>();
    final List<Integer> seq = new ArrayList<>();
    /** Where the sequence being read starts, and the first one. */
    int seqPos;
    final int altPos;

    PFrame(P kind, int pos, String name, int start) {
      this.kind = kind;
      this.pos = pos;
      this.name = name;
      this.seqPos = start;
      this.altPos = start;
    }
  }

  /** Whether a part of a pattern starts at the cursor (§3.3: a string, '(', '{' or a pname). */
  private boolean atPart() {
    char x = ch(c.pos);
    return x == '"' || x == '(' || x == '{' || isPname(word());
  }

  private static int add(List<PatNode> nodes, PatNode n) {
    nodes.add(n);
    return nodes.size() - 1;
  }

  private static int[] ints(List<Integer> list) {
    return list.stream().mapToInt(Integer::intValue).toArray();
  }

  /** Reads a pattern, with a stack of its own. */
  Pat pattern() {
    int start = c.pos;
    List<PatNode> nodes = new ArrayList<>();
    List<PFrame> stack = new ArrayList<>();
    stack.add(new PFrame(null, start, null, start));
    while (true) {
      PFrame top = stack.get(stack.size() - 1);
      int at = c.pos;
      char x = ch(at);
      if (at == lastEnd && !top.seq.isEmpty() && atPart()) {
        throw new Fail(at, ErrorCode.SCHEMA_SYNTAX, "a blank stands between the parts of a pattern");
      }
      if (x == '"') {
        String a = string();
        boolean range = c.pos == lastEnd && s.startsWith("..", c.pos);
        top.seq.add(suffix(nodes, add(nodes, range ? PatNode.range(at, a, rangeEnd()) : PatNode.literal(at, a))));
        continue;
      }
      if (x == '(' || x == '{') {
        if (stack.size() > NESTING) {
          throw tooDeep(at, "a pattern");
        }
        skip(1);
        String name = null;
        if (x == '{') {
          name = name("a capture name");
          need(":");
        }
        stack.add(new PFrame(x == '(' ? P.SEQ : P.CAPTURE, at, name, c.pos));
        continue;
      }
      String w = word();
      if (isPname(w)) {
        skip(w.length());
        top.seq.add(suffix(nodes, add(nodes, PatNode.ref(at, w))));
        continue;
      }
      if (top.seq.isEmpty()) {
        throw expected(x == '|' ? "a part of a pattern before '|'" : "a pattern");
      }
      // A sequence ends here.
      top.alts.add(top.seq.size() == 1 ? top.seq.get(0) : add(nodes, PatNode.of(P.SEQ, top.seqPos, ints(top.seq))));
      if (x == '|') {
        skip(1);
        top.seq.clear();
        top.seqPos = c.pos;
        if (!atPart()) {
          throw expected("a part of a pattern after '|'");
        }
        continue;
      }
      // The pattern of this frame ends here.
      int p = top.alts.size() == 1 ? top.alts.get(0) : add(nodes, PatNode.of(P.ALT, top.altPos, ints(top.alts)));
      stack.remove(stack.size() - 1);
      if (top.kind == null) {
        return new Pat(start, nodes);
      }
      if (top.kind == P.SEQ) {
        need(")");
        nodes.get(p).parens = true;
      } else {
        Expr lo = null;
        Expr hi = null;
        if (isWord("in")) {
          skip(2);
          lo = expr(true, stack.size());
          need("..");
          hi = expr(true, stack.size());
        }
        need("}");
        p = add(nodes, PatNode.capture(top.pos, top.name, p, lo, hi));
      }
      stack.get(stack.size() - 1).seq.add(suffix(nodes, p));
    }
  }

  /** The part {@code p} with its suffix {@code ?} or {@code *…}, directly after it (§3.2). */
  private int suffix(List<PatNode> nodes, int p) {
    int pos = nodes.get(p).pos;
    if (c.pos != lastEnd) {
      return p;
    }
    char x = ch(c.pos);
    if (x == '?') {
      skip(1);
      return add(nodes, PatNode.of(P.OPT, pos, p));
    }
    if (x != '*') {
      return p;
    }
    c.pos++;
    lastEnd = c.pos;
    PatNode n;
    if (!SchemaSyntax.isDigit(ch(c.pos))) {
      n = PatNode.of(P.STAR, pos, p);
    } else {
      BigInteger least = new BigInteger(number(false));
      BigInteger most = least;
      if (s.startsWith("..", c.pos)) {
        c.pos += 2;
        lastEnd = c.pos;
        most = SchemaSyntax.isDigit(ch(c.pos)) ? new BigInteger(number(false)) : null;
      }
      n = PatNode.count(pos, p, least, most);
    }
    c.ws();
    return add(nodes, n);
  }

  // ── Expressions (§6) ──

  // Precedences, from loosest: or, and, not (prefix), comparisons and in, + -, * div mod, unary -.
  private static final int P_OR = 1;
  private static final int P_AND = 2;
  private static final int P_NOT = 3;
  private static final int P_CMP = 4;
  private static final int P_ADD = 5;
  private static final int P_MUL = 6;
  private static final int P_NEG = 7;

  // What may start where an operand is expected.
  private static final int E_EXPR = 0; // if, not, -, a primary
  private static final int E_NEG = 1; // not, -, a primary
  private static final int E_UNARY = 2; // -, a primary

  /** An operator waiting on the stack of a context; {@code level}: a level of nesting (§7.6). */
  private record OpTok(int kind, Op op, int prec, int pos, boolean level) {
    static final int BINARY = 0;
    static final int PREFIX = 1; // not, or a minus
    static final int IN = 2; // a in, waiting for its range's '..'
    static final int RANGE = 3; // a in x.., waiting for its upper end
  }

  /** One expression being read: the whole, a group, an argument, a part of an if. */
  private static final class Ctx {
    static final int TOP = 0;
    static final int PAREN = 1;
    static final int ARG = 2;
    static final int IF_COND = 3;
    static final int IF_THEN = 4;
    static final int IF_ELSE = 5;

    final int kind;
    final int pos;
    final boolean sumOnly;
    /** The levels around it, and those of the operators waiting in it. */
    final int depth;
    int levels;
    /** Its operands, by their places in the expression's list. */
    final List<Integer> vals = new ArrayList<>();
    final List<OpTok> ops = new ArrayList<>();
    int expect;
    boolean done; // an operand was read last
    boolean closed; // after a comparison with a set only and, or or the end may follow
    boolean isIf; // it is an if, which nothing may follow
    int lastCmp = -1; // the comparison reduced last, which no comparison may follow
    /** What it is a part of: a call, or an if, with the parts read. */
    Parts parts;

    Ctx(int kind, int pos, boolean sumOnly, int depth) {
      this.kind = kind;
      this.pos = pos;
      this.sumOnly = sumOnly;
      this.depth = depth;
      this.expect = sumOnly ? E_UNARY : E_EXPR;
    }
  }

  /** A call (its function, or len or has) or an if ({@code name} null) being read. */
  private static final class Parts {
    final int pos;
    final String name;
    final List<Integer> all = new ArrayList<>();

    Parts(int pos, String name) {
      this.pos = pos;
      this.name = name;
    }
  }

  /** The nodes of the expression being read, each after its operands. */
  private List<Node> nodes;

  /**
   * Reads an expression ({@code expr} of the grammar), or a {@code sum} when {@code sumOnly} (the
   * ends of a capture's range), with a stack of its own; it is {@code depth} levels deep.
   */
  Expr expr(boolean sumOnly, int depth) {
    nodes = new ArrayList<>();
    List<Ctx> stack = new ArrayList<>();
    stack.add(new Ctx(Ctx.TOP, c.pos, sumOnly, depth));
    while (true) {
      Ctx x = stack.get(stack.size() - 1);
      if (!x.done) {
        Ctx inner = operand(x);
        if (inner != null) {
          stack.add(inner);
        }
        continue;
      }
      if (operator(x)) {
        continue;
      }
      // The context ends here.
      reduce(x, 0);
      int e = x.vals.get(0);
      stack.remove(stack.size() - 1);
      if (x.kind == Ctx.TOP) {
        return new Expr(x.pos, nodes);
      }
      Ctx parent = stack.get(stack.size() - 1);
      if (x.kind == Ctx.PAREN) {
        need(")");
        nodes.get(e).parens = true;
        operand(parent, e);
        continue;
      }
      x.parts.all.add(e);
      if (x.kind == Ctx.ARG ? symbol(",") : x.kind != Ctx.IF_ELSE) {
        if (x.kind != Ctx.ARG) {
          needWord(x.kind == Ctx.IF_COND ? "then" : "else");
        }
        Ctx next = new Ctx(x.kind == Ctx.ARG ? Ctx.ARG : x.kind + 1, c.pos, false, x.depth);
        next.parts = x.parts;
        stack.add(next);
      } else if (x.kind == Ctx.ARG) {
        need(")");
        call(parent, x.parts);
      } else {
        push(parent, new Node(Op.IF, x.parts.pos, null, List.of(), ints(x.parts.all)));
      }
    }
  }

  /** Adds a node, which is an operand of {@code x}. */
  private void push(Ctx x, Node n) {
    nodes.add(n);
    operand(x, nodes.size() - 1);
  }

  private static void operand(Ctx x, int e) {
    x.vals.add(e);
    x.done = true;
  }

  private void call(Ctx x, Parts call) {
    int[] args = ints(call.all);
    if (call.name.equals("len")) {
      push(x, new Node(Op.LEN, call.pos, null, List.of(), args));
    } else if (call.name.equals("has")) {
      // Its argument is no operand: the name of a capture, or a mistake.
      Node of = args.length == 1 ? nodes.get(args[0]) : null;
      if (of == null || of.op != Op.NAME || of.parens) {
        push(x, new Node(Op.HAS, call.pos, null, List.of(), args));
      } else {
        nodes.remove(nodes.size() - 1);
        push(x, new Node(Op.HAS, call.pos, of.name, List.of()));
      }
    } else {
      push(x, new Node(Op.CALL, call.pos, call.name, List.of(), args));
    }
  }

  /** The depth of what a level that {@code x} opens at {@code pos} holds (§7.6). */
  private static int deeper(Ctx x, int pos) {
    int depth = x.depth + x.levels + 1;
    if (depth > NESTING) {
      throw tooDeep(pos, "an expression");
    }
    return depth;
  }

  /** Reads what starts an operand of {@code x}; returns a context to read first, or null. */
  private Ctx operand(Ctx x) {
    int at = c.pos;
    char ch = ch(at);
    if (SchemaSyntax.isDigit(ch)) {
      push(x, new Node(Op.NUMBER, at, null, List.of(literal())));
      return null;
    }
    if (ch == '"') {
      push(x, new Node(Op.TEXT, at, null, List.of(literal())));
      return null;
    }
    if (ch == '(') {
      skip(1);
      return new Ctx(Ctx.PAREN, at, false, deeper(x, at));
    }
    if (ch == '-') {
      skip(1);
      if (SchemaSyntax.isDigit(ch(c.pos))) {
        // A negative literal: blanks may stand after its minus (§6.2).
        push(x, new Node(Op.NUMBER, at, null, List.of(literal().negated(at))));
        return null;
      }
      deeper(x, at);
      x.levels++;
      x.ops.add(new OpTok(OpTok.PREFIX, Op.NEG, P_NEG, at, true));
      x.expect = E_UNARY;
      return null;
    }
    String w = word();
    switch (w) {
      case "if" -> {
        if (x.expect != E_EXPR || !x.vals.isEmpty() || !x.ops.isEmpty()) {
          throw expected("a value (an if inside an operand is written in parentheses)");
        }
        skip(2);
        // The if is the whole of x: x ends with it, at the end of its else part.
        x.isIf = true;
        Ctx cond = new Ctx(Ctx.IF_COND, at, false, deeper(x, at));
        cond.parts = new Parts(at, null);
        return cond;
      }
      case "not" -> {
        if (x.expect == E_UNARY) {
          throw expected("a value (not is written in parentheses here)");
        }
        skip(3);
        deeper(x, at);
        x.levels++;
        x.ops.add(new OpTok(OpTok.PREFIX, Op.NOT, P_NOT, at, true));
        x.expect = E_NEG;
        return null;
      }
      case "len", "has" -> {
        skip(3);
        if (ch(c.pos) != '(') {
          throw expected("'(' after " + w + " (it stands only as a call: " + w + "(x))");
        }
        return callStart(x, at, w);
      }
      default -> { }
    }
    if (!isName(w)) {
      throw expected("a value");
    }
    skip(w.length());
    if (ch(c.pos) == '(') {
      return callStart(x, at, w);
    }
    if (s.startsWith("??", c.pos)) {
      skip(2);
      push(x, new Node(Op.DEFAULT, at, w, List.of(signedLiteral())));
      return null;
    }
    push(x, new Node(Op.NAME, at, w, List.of()));
    return null;
  }

  private Ctx callStart(Ctx x, int at, String name) {
    int depth = deeper(x, at);
    skip(1);
    Parts call = new Parts(at, name);
    if (symbol(")")) {
      call(x, call);
      return null;
    }
    Ctx arg = new Ctx(Ctx.ARG, c.pos, false, depth);
    arg.parts = call;
    return arg;
  }

  /** A number, a digit being at the cursor, or a string. */
  private Literal literal() {
    int at = c.pos;
    if (ch(at) == '"') {
      return new Literal(at, null, false, false, string());
    }
    if (!SchemaSyntax.isDigit(ch(at))) {
      throw expected("a number or a string");
    }
    String n = number(true);
    c.ws();
    return new Literal(at, ExactNumber.of(n), false, n.indexOf('.') >= 0, null);
  }

  /** A literal of a set or after {@code ??}: {@code -}? decnum, with no blank after the minus, or a string. */
  private Literal signedLiteral() {
    int at = c.pos;
    if (ch(at) != '-') {
      return literal();
    }
    c.pos++;
    if (!SchemaSyntax.isDigit(ch(c.pos))) {
      c.pos = at;
      throw expected("a number right after '-' (a negative literal is one token)");
    }
    return literal().negated(at);
  }

  /** The binary operator at the cursor, which may follow an operand of {@code x}; null if none is there. */
  private Op binary(Ctx x) {
    String w = word();
    char ch = ch(c.pos);
    if (!w.isEmpty()) {
      return switch (w) {
        case "or" -> x.sumOnly ? null : Op.OR;
        case "and" -> x.sumOnly ? null : Op.AND;
        case "div" -> Op.DIV;
        case "mod" -> Op.MOD;
        default -> null;
      };
    }
    boolean equals = ch(c.pos + 1) == '=';
    return switch (ch) {
      case '+' -> Op.ADD;
      case '-' -> Op.SUB;
      case '*' -> Op.MUL;
      case '=' -> equals && !x.sumOnly ? Op.EQ : null;
      case '!' -> equals && !x.sumOnly ? Op.NE : null;
      case '<' -> x.sumOnly ? null : equals ? Op.LE : Op.LT;
      case '>' -> x.sumOnly ? null : equals ? Op.GE : Op.GT;
      default -> null;
    };
  }

  /**
   * After an operand of {@code x}: reads an operator that continues it, and returns true, or
   * returns false where {@code x} ends.
   */
  private boolean operator(Ctx x) {
    int at = c.pos;
    if (x.isIf) {
      return false;
    }
    if (!x.sumOnly && !x.closed && isWord("in")) {
      return in(x, at);
    }
    if (!x.sumOnly && s.startsWith("..", at)) {
      return rangeDots(x);
    }
    Op op = binary(x);
    int prec = op == null ? 0 : precedence(op);
    if (op == null || x.closed && prec > P_AND) {
      return false;
    }
    reduce(x, prec);
    if (prec == P_CMP) {
      notChained(x, at);
    }
    if (prec <= P_AND) {
      x.closed = false;
    }
    skip(op.text.length());
    x.ops.add(new OpTok(OpTok.BINARY, op, prec, at, false));
    x.done = false;
    x.expect = prec <= P_AND ? E_NEG : E_UNARY;
    return true;
  }

  /** Checks that the operand on top of {@code x} is no comparison of this level (not in parentheses). */
  private void notChained(Ctx x, int at) {
    if (x.vals.get(x.vals.size() - 1) == x.lastCmp) {
      throw new Fail(at, ErrorCode.SCHEMA_SYNTAX, "comparisons are not chained: write a < b and b < c");
    }
  }

  /** {@code a in {…}} or the start of {@code a in x..y}. */
  private boolean in(Ctx x, int at) {
    reduce(x, P_CMP);
    notChained(x, at);
    skip(2);
    if (ch(c.pos) == '{') {
      skip(1);
      List<Literal> items = new ArrayList<>();
      do {
        items.add(signedLiteral());
      } while (symbol(","));
      need("}");
      comparison(x, new Node(Op.IN_SET, at, null, items, pop(x)));
      x.closed = true;
      return true;
    }
    x.ops.add(new OpTok(OpTok.IN, Op.IN_RANGE, P_CMP, at, false));
    x.done = false;
    x.expect = E_UNARY;
    return true;
  }

  /** The {@code ..} of {@code a in x..y}, if an {@code in} waits for it; else {@code x} ends. */
  private boolean rangeDots(Ctx x) {
    int i = x.ops.size() - 1;
    while (i >= 0 && x.ops.get(i).prec() > P_CMP) {
      i--;
    }
    if (i < 0 || x.ops.get(i).kind() != OpTok.IN) {
      return false;
    }
    reduce(x, P_CMP + 1);
    OpTok in = x.ops.remove(x.ops.size() - 1);
    x.ops.add(new OpTok(OpTok.RANGE, Op.IN_RANGE, P_CMP, in.pos(), false));
    skip(2);
    x.done = false;
    x.expect = E_UNARY;
    return true;
  }

  private static int pop(Ctx x) {
    return x.vals.remove(x.vals.size() - 1);
  }

  private void comparison(Ctx x, Node n) {
    push(x, n);
    x.lastCmp = nodes.size() - 1;
  }

  /** Reduces the operators of {@code x} that bind at least as tightly as {@code prec}. */
  private void reduce(Ctx x, int prec) {
    while (!x.ops.isEmpty() && x.ops.get(x.ops.size() - 1).prec() >= prec) {
      OpTok t = x.ops.remove(x.ops.size() - 1);
      x.levels -= t.level() ? 1 : 0;
      int b = pop(x);
      switch (t.kind()) {
        case OpTok.PREFIX -> push(x, new Node(t.op(), t.pos(), null, List.of(), b));
        case OpTok.IN -> throw new Fail(c.pos, ErrorCode.SCHEMA_SYNTAX, "expected '..' in the range of in");
        case OpTok.RANGE -> {
          int lo = pop(x);
          comparison(x, new Node(Op.IN_RANGE, t.pos(), null, List.of(), pop(x), lo, b));
        }
        default -> {
          Node n = new Node(t.op(), t.pos(), null, List.of(), pop(x), b);
          if (t.op().compares()) {
            comparison(x, n);
          } else {
            push(x, n);
          }
        }
      }
    }
  }

  private static int precedence(Op op) {
    return switch (op) {
      case OR -> P_OR;
      case AND -> P_AND;
      case ADD, SUB -> P_ADD;
      case MUL, DIV, MOD -> P_MUL;
      default -> P_CMP;
    };
  }
}
