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
import org.hausfmt.RuleAst.Op;
import org.hausfmt.RuleAst.Pat;
import org.hausfmt.RuleAst.Sub;
import org.hausfmt.SchemaSyntax.Fail;

/**
 * The parser of the rule language (spec/rules.md §3, grammar.ebnf), on the cursor of the schema
 * file it is part of. Patterns, expressions and binders are read with stacks of their own, never
 * by recursion, so text of any depth is read to its end (§7.7) and operator chains of any length
 * are one node each.
 */
final class RuleParser {
  /** The words of the rule language (§3.1). */
  static final Set<String> WORDS = Set.of("type", "fn", "pattern", "chars", "where", "is", "otherwise", "in", "by",
      "ok", "bad", "tag", "if", "then", "else", "and", "or", "not", "div", "mod", "has", "len");

  /** The built-in character sets (§5.1). */
  static final Set<String> BUILTIN_SETS = Set.of("digit", "upper", "lower", "alpha", "alnum");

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

  /** Reads a number of the rule language (§3.2): a natural number, of any size. */
  private BigInteger nat() {
    int start = c.pos;
    if (!SchemaSyntax.isDigit(ch(start))) {
      throw expected("a number");
    }
    int i = start + 1;
    if (ch(start) != '0') {
      while (true) {
        if (SchemaSyntax.isDigit(ch(i))) {
          i++;
        } else if (ch(i) == '_' && SchemaSyntax.isDigit(ch(i + 1))) {
          i += 2;
        } else {
          break;
        }
      }
    }
    char next = ch(i);
    if (SchemaSyntax.isDigit(next) || next == '_' || next == '.' && ch(i + 1) != '.') {
      throw new Fail(start, ErrorCode.SCHEMA_SYNTAX,
          "a number of the rule language is 0 or a digit 1-9 followed by digits, with single _ between them");
    }
    checkLength(start, i);
    BigInteger n = new BigInteger(s.substring(start, i).replace("_", ""));
    c.pos = i;
    lastEnd = i;
    c.ws();
    return n;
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
    Expr body = expr(false);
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

  /** A binder, read with a stack: {@code Tag} or {@code Tag(sub, …)}, nested to any depth. */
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
      String tag = c.upper("a tag").name();
      Binder done = null;
      if (ch(c.pos) == '(') {
        skip(1);
        stack.add(new Open(at, tag));
      } else {
        done = new Binder(at, tag, null);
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
      if (c.pos >= s.length() || (!w.isEmpty() && Character.isLowerCase(w.charAt(0)))) {
        throw new Fail(comma, ErrorCode.SCHEMA_SYNTAX, "a comma after an example's last value");
      }
      out.add(example(at, ok));
    }
  }

  /** One example's value at the cursor. */
  private Example example(int at, boolean ok) {
    int start = c.pos;
    String rest = s.substring(start);
    // Most values are short: read a piece first, and the whole rest only if the piece wasn't enough.
    int piece = Math.min(rest.length(), 4096);
    try {
      return readExample(at, ok, start, rest.substring(0, piece));
    } catch (Fail f) {
      if (piece == rest.length()) {
        throw f;
      }
      return readExample(at, ok, start, rest);
    }
  }

  private Example readExample(int at, boolean ok, int start, String text) {
    byte[] bytes = text.getBytes(StandardCharsets.UTF_8);
    Parser p = new Parser(new Source(bytes), Limits.DEFAULT, false, false);
    Value v;
    try {
      v = p.one();
    } catch (SyntaxError e) {
      throw new Fail(start + chars(bytes, e.pos), exampleCode(e.code), "in an example: " + e.reason);
    } catch (HausException e) {
      throw new Fail(start, exampleCode(e.code()), "in an example: " + e.reason());
    }
    int end = start + chars(bytes, p.position());
    if (end == start + text.length() && text.length() < s.length() - start) {
      // The value ran to the end of the piece read: read it again from the whole rest.
      throw new Fail(start, ErrorCode.SCHEMA_SYNTAX, "an example longer than the piece read");
    }
    c.pos = end;
    lastEnd = end;
    c.ws();
    return new Example(at, ok, v);
  }

  /**
   * The code of a data error in an example: those of comments, whitespace and strings as in data
   * (§3.3, §8.1), any other mistake {@code schema-syntax} (an example that is no haus value).
   */
  private static ErrorCode exampleCode(ErrorCode code) {
    return switch (code) {
      case LONE_CARRIAGE_RETURN, CONTROL_CHARACTER, BIDI_CONTROL, INVALID_UTF8, UNTERMINATED_STRING,
          STRING_LINE_BREAK, UNTERMINATED_COMMENT, INVALID_ESCAPE, STRAY_SLASH -> code;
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
    Expr e = expr(false);
    return new Cond(at, null, null, e, otherwise());
  }

  // ── Patterns (§5) ──

  /** A pattern being read: a group, a capture, or the whole. */
  private static final class PFrame {
    final int kind; // 0 the whole, 1 a group, 2 a capture
    final int pos;
    final String name;
    final List<Pat> alts = new ArrayList<>();
    List<Pat> seq = new ArrayList<>();
    int seqPos;
    int altPos;

    PFrame(int kind, int pos, String name, int start) {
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

  /** Reads a pattern, with a stack of its own. */
  Pat pattern() {
    List<PFrame> stack = new ArrayList<>();
    stack.add(new PFrame(0, c.pos, null, c.pos));
    while (true) {
      PFrame top = stack.get(stack.size() - 1);
      int at = c.pos;
      char x = ch(at);
      if (x == '"') {
        String a = string();
        Pat part;
        if (c.pos == lastEnd && s.startsWith("..", c.pos)) {
          part = new RuleAst.Range(at, a, rangeEnd());
        } else {
          part = new RuleAst.Lit(at, a.codePoints().toArray());
        }
        addPart(top, suffix(part));
        continue;
      }
      if (x == '(') {
        skip(1);
        stack.add(new PFrame(1, at, null, c.pos));
        continue;
      }
      if (x == '{') {
        skip(1);
        String name = name("a capture name");
        need(":");
        stack.add(new PFrame(2, at, name, c.pos));
        continue;
      }
      String w = word();
      if (isPname(w)) {
        skip(w.length());
        addPart(top, suffix(new RuleAst.Ref(at, w)));
        continue;
      }
      if (x == '|') {
        if (top.seq.isEmpty()) {
          throw expected("a part of a pattern before '|'");
        }
        top.alts.add(seqOf(top.seqPos, top.seq));
        skip(1);
        top.seq = new ArrayList<>();
        top.seqPos = c.pos;
        if (!atPart()) {
          throw expected("a part of a pattern after '|'");
        }
        continue;
      }
      // The pattern of this frame ends here.
      if (top.seq.isEmpty()) {
        throw expected("a pattern");
      }
      top.alts.add(seqOf(top.seqPos, top.seq));
      Pat p = top.alts.size() == 1 ? top.alts.get(0) : new RuleAst.Alt(top.altPos, List.copyOf(top.alts));
      stack.remove(stack.size() - 1);
      if (top.kind == 0) {
        return p;
      }
      Pat part;
      if (top.kind == 1) {
        need(")");
        part = new RuleAst.Group(top.pos, p);
      } else {
        Expr lo = null;
        Expr hi = null;
        if (isWord("in")) {
          skip(2);
          lo = expr(true);
          need("..");
          hi = expr(true);
        }
        need("}");
        part = new RuleAst.Cap(top.pos, top.name, p, lo, hi);
      }
      addPart(stack.get(stack.size() - 1), suffix(part));
    }
  }

  private static void addPart(PFrame f, Pat p) {
    f.seq.add(p);
  }

  private static Pat seqOf(int pos, List<Pat> parts) {
    return parts.size() == 1 ? parts.get(0) : new RuleAst.Seq(pos, List.copyOf(parts));
  }

  /** A part's suffix {@code ?} or {@code *…}, directly after it (§3.2). */
  private Pat suffix(Pat p) {
    if (c.pos != lastEnd) {
      return p;
    }
    char x = ch(c.pos);
    if (x == '?') {
      skip(1);
      return new RuleAst.Opt(p.pos(), p);
    }
    if (x != '*') {
      return p;
    }
    c.pos++;
    lastEnd = c.pos;
    if (!SchemaSyntax.isDigit(ch(c.pos))) {
      c.ws();
      return new RuleAst.Star(p.pos(), p);
    }
    BigInteger n = countNat();
    if (!s.startsWith("..", c.pos)) {
      c.ws();
      return new RuleAst.Count(p.pos(), p, n, n);
    }
    c.pos += 2;
    lastEnd = c.pos;
    if (!SchemaSyntax.isDigit(ch(c.pos))) {
      c.ws();
      return new RuleAst.Count(p.pos(), p, n, null);
    }
    BigInteger m = countNat();
    c.ws();
    return new RuleAst.Count(p.pos(), p, n, m);
  }

  /** A number inside a count token, with nothing after it but what may end the token (§3.2). */
  private BigInteger countNat() {
    int start = c.pos;
    int i = start + 1;
    if (ch(start) != '0') {
      while (true) {
        if (SchemaSyntax.isDigit(ch(i))) {
          i++;
        } else if (ch(i) == '_' && SchemaSyntax.isDigit(ch(i + 1))) {
          i += 2;
        } else {
          break;
        }
      }
    }
    char next = ch(i);
    if (SchemaSyntax.isDigit(next) || next == '_' || next == '.' && ch(i + 1) != '.') {
      throw new Fail(start, ErrorCode.SCHEMA_SYNTAX,
          "a count is 0 or a digit 1-9 followed by digits, with single _ between them");
    }
    checkLength(start, i);
    c.pos = i;
    lastEnd = i;
    return new BigInteger(s.substring(start, i).replace("_", ""));
  }

  /** The characters of a number of the rule language, {@code _} counted (§3.2), as a number literal of the core. */
  private static final int MAX_NUMBER = 1000;

  /** A number of more than 1000 characters is {@code number-too-long}, read with the syntax (§3.2, §8.1). */
  private static void checkLength(int start, int end) {
    if (end - start > MAX_NUMBER) {
      throw new Fail(start, ErrorCode.NUMBER_TOO_LONG, "a number of more than " + MAX_NUMBER + " characters");
    }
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

  /** An operator waiting on the stack of a context. */
  private record OpTok(int kind, Op op, int prec, int pos) {
    static final int BINARY = 0;
    static final int NOT = 1;
    static final int NEG = 2;
    static final int IN = 3; // a in, waiting for its range's '..'
    static final int RANGE = 4; // a in x.., waiting for its upper end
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
    final List<Expr> vals = new ArrayList<>();
    final List<OpTok> ops = new ArrayList<>();
    int expect;
    boolean done; // an operand was read last
    boolean closed; // after a comparison with a set only and, or or the end may follow; after an if, the end
    Expr lastCmp; // the comparison reduced last, which no comparison may follow
    // An argument's call; an if's parts.
    Call call;
    IfParts parts;

    Ctx(int kind, int pos, boolean sumOnly) {
      this.kind = kind;
      this.pos = pos;
      this.sumOnly = sumOnly;
      this.expect = sumOnly ? E_UNARY : E_EXPR;
    }
  }

  private static final class Call {
    final int pos;
    final String name; // a function, or len, has
    final List<Expr> args = new ArrayList<>();

    Call(int pos, String name) {
      this.pos = pos;
      this.name = name;
    }
  }

  private static final class IfParts {
    final int pos;
    Expr cond;
    Expr then;

    IfParts(int pos) {
      this.pos = pos;
    }
  }

  /**
   * Reads an expression ({@code expr} of the grammar), or a {@code sum} when {@code sumOnly} (the
   * ends of a capture's range), with a stack of its own.
   */
  Expr expr(boolean sumOnly) {
    List<Ctx> stack = new ArrayList<>();
    stack.add(new Ctx(Ctx.TOP, c.pos, sumOnly));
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
      Expr e = finish(x);
      stack.remove(stack.size() - 1);
      Ctx parent = stack.isEmpty() ? null : stack.get(stack.size() - 1);
      switch (x.kind) {
        case Ctx.TOP -> {
          return e;
        }
        case Ctx.PAREN -> {
          need(")");
          push(parent, new RuleAst.Paren(x.pos, e));
        }
        case Ctx.ARG -> {
          Call call = x.call;
          call.args.add(e);
          if (symbol(",")) {
            Ctx next = new Ctx(Ctx.ARG, c.pos, false);
            next.call = call;
            stack.add(next);
          } else {
            need(")");
            push(parent, callOf(call));
          }
        }
        case Ctx.IF_COND -> {
          needWord("then");
          x.parts.cond = e;
          Ctx next = new Ctx(Ctx.IF_THEN, c.pos, false);
          next.parts = x.parts;
          stack.add(next);
        }
        case Ctx.IF_THEN -> {
          needWord("else");
          x.parts.then = e;
          Ctx next = new Ctx(Ctx.IF_ELSE, c.pos, false);
          next.parts = x.parts;
          stack.add(next);
        }
        default -> push(parent, new RuleAst.If(x.parts.pos, x.parts.cond, x.parts.then, e));
      }
    }
  }

  private static void push(Ctx x, Expr e) {
    x.vals.add(e);
    x.done = true;
  }

  private static Expr callOf(Call call) {
    return switch (call.name) {
      case "len" -> new RuleAst.Len(call.pos, List.copyOf(call.args));
      case "has" -> new RuleAst.Has(call.pos, List.copyOf(call.args));
      default -> new RuleAst.Call(call.pos, call.name, List.copyOf(call.args));
    };
  }

  /** Reads what starts an operand of {@code x}; returns a context to read first, or null. */
  private Ctx operand(Ctx x) {
    int at = c.pos;
    char ch = ch(at);
    if (SchemaSyntax.isDigit(ch)) {
      push(x, new RuleAst.Num(at, nat()));
      return null;
    }
    if (ch == '"') {
      push(x, new RuleAst.Str(at, string()));
      return null;
    }
    if (ch == '(') {
      skip(1);
      return new Ctx(Ctx.PAREN, at, false);
    }
    if (ch == '-') {
      skip(1);
      x.ops.add(new OpTok(OpTok.NEG, null, P_NEG, at));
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
        Ctx cond = new Ctx(Ctx.IF_COND, at, false);
        cond.parts = new IfParts(at);
        x.closed = true;
        return cond;
      }
      case "not" -> {
        if (x.expect == E_UNARY) {
          throw expected("a value (not is written in parentheses here)");
        }
        skip(3);
        x.ops.add(new OpTok(OpTok.NOT, null, P_NOT, at));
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
      default -> {}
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
      push(x, new RuleAst.Default(at, w, literal()));
      return null;
    }
    push(x, new RuleAst.Name(at, w));
    return null;
  }

  private Ctx callStart(Ctx x, int at, String name) {
    skip(1);
    Call call = new Call(at, name);
    if (symbol(")")) {
      push(x, callOf(call));
      return null;
    }
    Ctx arg = new Ctx(Ctx.ARG, c.pos, false);
    arg.call = call;
    return arg;
  }

  /** A literal of a set or after {@code ??}: {@code -}? nat, with no blank after the minus, or a string. */
  private Literal literal() {
    int at = c.pos;
    if (ch(at) == '"') {
      return new Literal(at, null, string());
    }
    boolean minus = ch(at) == '-';
    if (minus) {
      c.pos++;
      if (!SchemaSyntax.isDigit(ch(c.pos))) {
        c.pos = at;
        throw expected("a number right after '-' (a negative literal is one token)");
      }
    }
    BigInteger n = nat();
    return new Literal(at, minus ? n.negate() : n, null);
  }

  /**
   * After an operand of {@code x}: reads an operator that continues it, and returns true, or
   * returns false where {@code x} ends.
   */
  private boolean operator(Ctx x) {
    int at = c.pos;
    if (x.closed) {
      // After a comparison with a set only and, or or the end; after an if, the end.
      if (x.vals.size() == 1 && x.vals.get(0) instanceof RuleAst.If) {
        return false;
      }
    }
    String w = word();
    Op op = null;
    int prec = 0;
    int len = 0;
    if (!x.sumOnly && w.equals("or")) {
      op = Op.OR;
      prec = P_OR;
      len = 2;
    } else if (!x.sumOnly && w.equals("and")) {
      op = Op.AND;
      prec = P_AND;
      len = 3;
    } else if (w.equals("div") || w.equals("mod")) {
      if (x.closed) {
        return false;
      }
      op = w.equals("div") ? Op.DIV : Op.MOD;
      prec = P_MUL;
      len = 3;
    } else if (!x.sumOnly && w.equals("in")) {
      if (x.closed) {
        return false;
      }
      return in(x, at);
    } else if (w.isEmpty()) {
      char ch = ch(at);
      String two = at + 1 < s.length() ? s.substring(at, at + 2) : "";
      if (!x.sumOnly && (two.equals("==") || two.equals("!=") || two.equals("<=") || two.equals(">="))) {
        op = switch (two) {
          case "==" -> Op.EQ;
          case "!=" -> Op.NE;
          case "<=" -> Op.LE;
          default -> Op.GE;
        };
        prec = P_CMP;
        len = 2;
      } else if (!x.sumOnly && (ch == '<' || ch == '>')) {
        op = ch == '<' ? Op.LT : Op.GT;
        prec = P_CMP;
        len = 1;
      } else if (ch == '+' || ch == '-') {
        op = ch == '+' ? Op.ADD : Op.SUB;
        prec = P_ADD;
        len = 1;
      } else if (ch == '*') {
        op = Op.MUL;
        prec = P_MUL;
        len = 1;
      } else if (two.equals("..") && !x.sumOnly) {
        return rangeDots(x, at);
      }
    }
    if (op == null) {
      return false;
    }
    if (x.closed && prec != P_OR && prec != P_AND) {
      return false;
    }
    reduce(x, prec);
    if (prec == P_CMP && lastWasComparison(x)) {
      throw new Fail(at, ErrorCode.SCHEMA_SYNTAX, "comparisons are not chained: write a < b and b < c");
    }
    if (prec <= P_AND) {
      x.closed = false;
    }
    skip(len);
    x.ops.add(new OpTok(OpTok.BINARY, op, prec, at));
    x.done = false;
    x.expect = prec <= P_AND ? E_NEG : E_UNARY;
    return true;
  }

  /** Whether the operand on top of {@code x} is a comparison of this level (not in parentheses). */
  private static boolean lastWasComparison(Ctx x) {
    return !x.vals.isEmpty() && x.vals.get(x.vals.size() - 1) == x.lastCmp;
  }

  /** {@code a in {…}} or the start of {@code a in x..y}. */
  private boolean in(Ctx x, int at) {
    reduce(x, P_CMP);
    if (lastWasComparison(x)) {
      throw new Fail(at, ErrorCode.SCHEMA_SYNTAX, "comparisons are not chained: write a < b and b < c");
    }
    skip(2);
    if (ch(c.pos) == '{') {
      skip(1);
      List<Literal> items = new ArrayList<>();
      do {
        items.add(literal());
      } while (symbol(","));
      need("}");
      Expr a = x.vals.remove(x.vals.size() - 1);
      Expr set = new RuleAst.InSet(at, a, List.copyOf(items));
      x.vals.add(set);
      x.lastCmp = set;
      x.closed = true;
      return true;
    }
    x.ops.add(new OpTok(OpTok.IN, null, P_CMP, at));
    x.done = false;
    x.expect = E_UNARY;
    return true;
  }

  /** The {@code ..} of {@code a in x..y}, if an {@code in} waits for it; else {@code x} ends. */
  private boolean rangeDots(Ctx x, int at) {
    int i = x.ops.size() - 1;
    while (i >= 0 && x.ops.get(i).prec() > P_CMP) {
      i--;
    }
    if (i < 0 || x.ops.get(i).kind() != OpTok.IN) {
      return false;
    }
    reduce(x, P_CMP + 1);
    OpTok in = x.ops.remove(x.ops.size() - 1);
    x.ops.add(new OpTok(OpTok.RANGE, null, P_CMP, in.pos()));
    skip(2);
    x.done = false;
    x.expect = E_UNARY;
    return true;
  }

  /** Reduces the operators of {@code x} that bind at least as tightly as {@code prec}. */
  private void reduce(Ctx x, int prec) {
    while (!x.ops.isEmpty() && x.ops.get(x.ops.size() - 1).prec() >= prec) {
      OpTok t = x.ops.remove(x.ops.size() - 1);
      switch (t.kind()) {
        case OpTok.NEG -> x.vals.add(new RuleAst.Neg(t.pos(), x.vals.remove(x.vals.size() - 1)));
        case OpTok.NOT -> x.vals.add(new RuleAst.Not(t.pos(), x.vals.remove(x.vals.size() - 1)));
        case OpTok.IN -> throw new Fail(c.pos, ErrorCode.SCHEMA_SYNTAX, "expected '..' in the range of in");
        case OpTok.RANGE -> {
          Expr hi = x.vals.remove(x.vals.size() - 1);
          Expr lo = x.vals.remove(x.vals.size() - 1);
          Expr a = x.vals.remove(x.vals.size() - 1);
          Expr r = new RuleAst.InRange(t.pos(), a, lo, hi);
          x.vals.add(r);
          x.lastCmp = r;
        }
        default -> {
          Expr b = x.vals.remove(x.vals.size() - 1);
          Expr a = x.vals.remove(x.vals.size() - 1);
          Expr r;
          if (t.prec() == P_CMP) {
            r = new RuleAst.Cmp(t.pos(), t.op(), a, b);
            x.lastCmp = r;
          } else if (a instanceof RuleAst.Chain ch && level(ch.ops().get(0)) == t.prec()) {
            // A chain read in this context (one in parentheses is a Paren): it grows to the left.
            ch.operands().add(b);
            ch.ops().add(t.op());
            r = ch;
          } else {
            List<Expr> operands = new ArrayList<>();
            operands.add(a);
            operands.add(b);
            List<Op> ops = new ArrayList<>();
            ops.add(t.op());
            r = new RuleAst.Chain(a.pos(), operands, ops);
          }
          x.vals.add(r);
        }
      }
    }
  }

  private static int level(Op op) {
    return switch (op) {
      case OR -> P_OR;
      case AND -> P_AND;
      case ADD, SUB -> P_ADD;
      case MUL, DIV, MOD -> P_MUL;
      default -> P_CMP;
    };
  }

  /** The expression of a context that ends. */
  private Expr finish(Ctx x) {
    reduce(x, 0);
    return x.vals.get(0);
  }
}
