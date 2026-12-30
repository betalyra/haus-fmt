package org.hausfmt;

import static org.junit.jupiter.api.Assertions.assertDoesNotThrow;
import static org.junit.jupiter.api.Assertions.assertEquals;
import static org.junit.jupiter.api.Assertions.assertFalse;
import static org.junit.jupiter.api.Assertions.assertNotEquals;
import static org.junit.jupiter.api.Assertions.assertNull;
import static org.junit.jupiter.api.Assertions.assertSame;
import static org.junit.jupiter.api.Assertions.assertThrows;
import static org.junit.jupiter.api.Assertions.assertTimeoutPreemptively;
import static org.junit.jupiter.api.Assertions.assertTrue;

import java.math.BigDecimal;
import java.math.BigInteger;
import java.nio.charset.StandardCharsets;
import java.time.Duration;
import java.util.ArrayList;
import java.util.Arrays;
import java.util.Collections;
import java.util.LinkedHashMap;
import java.util.List;
import java.util.Map;
import java.util.concurrent.atomic.AtomicReference;
import org.junit.jupiter.api.Test;
import org.junit.jupiter.api.function.Executable;

class ApiTest {

  private static ErrorCode code(Executable e) {
    return assertThrows(HausException.class, e).code();
  }

  private static String repeat(String s, int n) {
    return String.join("", Collections.nCopies(n, s));
  }

  @Test
  void positions() {
    Object[][] cases = {
      {"[1 2]", 1, 4},
      {"\uFEFF[1 2]", 1, 5}, // a byte order mark is a character (spec §8)
      {"[\"😀\" 2]", 1, 6}, // an emoji is one column
      {"[\r\n  1 2]", 2, 5}, // CR LF is one line break
      {"[\"a\u2028\" 2]", 1, 4}, // raw U+2028 is an error at the character
      {"[\u2028]", 1, 2}, // and outside a string no token
      {"{\n  a: 1,\n  b: x }", 3, 6},
      {"// c\n\"a\u0001b\"", 2, 3},
      {"\"\"\"\n  ok\n bad\n  \"\"\"", 3, 1},
      {"\"\"\"\n  😀 a\u0001\n  \"\"\"", 2, 6}, // inside a block string: at the character
      {"\"\"\"", 1, 4}, // block-string-opening at the end of the input
      {"[1,\r\n\"\"\"  ", 2, 6},
      {"[ -1e6145 ]", 1, 3}, // every number error at the literal's first character
      {"[ 1_ ]", 1, 3},
    };
    for (Object[] c : cases) {
      HausException e = assertThrows(HausException.class, () -> Haus.parseAll((String) c[0]));
      assertEquals(c[1], e.line(), e.getMessage());
      assertEquals(c[2], e.column(), e.getMessage());
    }
    HausException e = assertThrows(HausException.class, () -> Haus.parseAll(new byte[] {'[', '1', ',', ' ', (byte) 0xFF, ']'}));
    assertEquals(ErrorCode.INVALID_UTF8, e.code());
    assertEquals(5, e.column());
    assertEquals(ErrorCode.INVALID_UTF8, code(() -> Haus.parseAll("\"a\uD800\"")));
  }

  @Test
  void unpairedSurrogatesInStrings() {
    // Checked over the whole text first: the first unpaired surrogate, in code points of its line.
    Object[][] cases = {
      {"\"x\uD800y\"", 1, 3},
      {"{ a: 1,\n  \"😀 x\uDC00\": 2 }", 2, 7},
      {"[1 2, \"\uD800\"]", 1, 8}, // before the syntax error
      {"// \uDBFF\n1", 1, 4},
    };
    for (Object[] c : cases) {
      HausException e = assertThrows(HausException.class, () -> Haus.parseAll((String) c[0]));
      assertEquals(ErrorCode.INVALID_UTF8, e.code(), e.getMessage());
      assertEquals(c[1], e.line(), e.getMessage());
      assertEquals(c[2], e.column(), e.getMessage());
    }
    assertEquals(ErrorCode.INVALID_UTF8, code(() -> Haus.parse("\"\uD800\"")));
    assertEquals(ErrorCode.INVALID_UTF8, code(() -> Haus.format("\"\uD800\"", FormatOptions.PRETTY)));
    assertEquals(ErrorCode.INVALID_UTF8, code(() -> HausJson.importJson("\"\uD800\"")));
    assertEquals(ErrorCode.INVALID_UTF8, code(() -> HausJson.fromHausJson("{\"_haus\": 1, \"_value\": \"\uD800\"}")));
    assertEquals(ErrorCode.INVALID_UTF8, code(() -> Schema.parse("// \uD800\ntype A = String")));
    // Values built in code: the constructors reject a string or key without a UTF-8 form (spec
    // §11), with no place.
    List<Executable> builds = List.of(
        () -> Value.string("x\uD800y"),
        () -> Value.string("\uD800\uD800"),
        () -> Value.string("\uDC00\uD800"),
        () -> Value.record(Value.field("k\uDC00", Value.number(1))),
        () -> Value.record(Map.of("\uD800", Value.number(1))));
    for (Executable build : builds) {
      HausException e = assertThrows(HausException.class, build);
      assertEquals(ErrorCode.CANNOT_ENCODE, e.code());
      assertNull(e.path());
    }
    // A pair is one character, which has a UTF-8 form.
    assertEquals("\"\uD83D\uDE00\"", Haus.canonical(Value.string("\uD83D\uDE00")));
  }

  /** The constructors check what they are given and apply the default limits (spec \u00A77, \u00A711). */
  @Test
  void valuesBuiltInCodeAreChecked() {
    assertEquals(ErrorCode.INVALID_NUMBER, code(() -> Value.number("01")));
    assertEquals(ErrorCode.INVALID_NUMBER, code(() -> Value.number("NaN")));
    assertEquals(ErrorCode.INVALID_NUMBER, code(() -> Value.number("")));
    assertEquals(ErrorCode.INVALID_TAG, code(() -> Value.variant("lower")));
    assertEquals(ErrorCode.DUPLICATE_KEY,
        code(() -> Value.record(Value.field("a", Value.number(1)), Value.field("a", Value.number(2)))));
    // A literal that isn't normalized is the value of its normalized literal (spec \u00A72).
    assertEquals("1e5", Value.number("1e+05").canonical());
    assertEquals(Value.number("1e5").hash(), Value.number("1E+05").hash());
    assertEquals("255", Haus.canonical(Value.number("0xFF")));
    assertEquals("1000", Haus.canonical(Value.number("1_000")));
    // The number limits, on the normalized literal.
    Value.number(repeat("9", 1000));
    assertEquals(ErrorCode.NUMBER_TOO_LONG, code(() -> Value.number(repeat("9", 1001))));
    assertEquals(ErrorCode.NUMBER_TOO_LONG, code(() -> Value.number(BigInteger.TEN.pow(1000))));
    assertEquals(ErrorCode.NUMBER_TOO_LONG, code(() -> Value.number("0x" + repeat("f", 840))));
    Value.number(String.join("_", Collections.nCopies(600, "1")));
    assertEquals(ErrorCode.EXPONENT_TOO_LARGE, code(() -> Value.number("1e6145")));
    assertEquals(ErrorCode.EXPONENT_TOO_LARGE, code(() -> Value.number(new BigDecimal("1E+99999"))));
    Value.number("1e6144");
    // The text limit: the canonical form, and two characters after it.
    int max = Limits.DEFAULT.maxTextLength() - 2;
    Value.string(repeat("\u00E9", max - 2));
    assertEquals(ErrorCode.TEXT_TOO_LONG, code(() -> Value.string(repeat("\u00E9", max - 1))));
    assertEquals(ErrorCode.TEXT_TOO_LONG, code(() -> Value.string(repeat("\n", max / 2))));
    Value.record(Value.field(repeat("k", max - 4), Value.number(1)));
    assertEquals(ErrorCode.TEXT_TOO_LONG, code(() -> Value.record(Value.field(repeat("k", max - 3), Value.number(1)))));
    Value.variant("T" + repeat("a", max - 1));
    assertEquals(ErrorCode.TEXT_TOO_LONG, code(() -> Value.variant("T" + repeat("a", max))));
    Value.bytes(new byte[(max - 3) / 2]);
    assertEquals(ErrorCode.TEXT_TOO_LONG, code(() -> Value.bytes(new byte[(max - 3) / 2 + 1])));
    // Other limits: a builder's.
    ValueBuilder build = new ValueBuilder(Limits.DEFAULT.withMaxTextLength(9));
    assertEquals("[1,2,3]", build.array(build.number(1), build.number(2), build.number(3)).canonical());
    assertEquals(ErrorCode.TEXT_TOO_LONG, code(() -> build.array(Value.number(1), Value.number(2), Value.number(34))));
    assertEquals(ErrorCode.TEXT_TOO_LONG, code(() -> build.number(12345678)));
    // The depth: 256 levels, a record payload counting one.
    Value deepest = nest(256);
    assertEquals(256, deepest.depth());
    assertEquals(ErrorCode.NESTING_TOO_DEEP, code(() -> Value.array(deepest)));
    assertEquals(ErrorCode.NESTING_TOO_DEEP, code(() -> Value.variant("T", Value.record(Value.field("a", deepest)))));
    // A value whose parts share one another counts each part at every place.
    assertEquals(ErrorCode.TEXT_TOO_LONG, code(() -> shared(60)));
  }

  /** The length of a value (spec §7.2) is that of its canonical form, also for the parts a parser read. */
  @Test
  void lengths() {
    for (String text : List.of("1", "-1_0.50e+3", "0xFF", "\"\"", "\"a\\\"\\\\\\n\\r\\t\\u{1}\\u{1F}\\u{9F}\\u{202E}é😀\"", "x\"0B 34\"",
        "[]", "[1, [2], \"x\"]", "{}", "{ a: 1, \"x-y\": 2, \"é\": None }", "None", "T {}", "T { a: 1 }", "T(1, [])", "T({ a: 1 })")) {
      Value v = Haus.parse(text);
      String canonical = v.canonical();
      assertEquals(canonical.codePointCount(0, canonical.length()), ValueBuilder.lengthOf(v), text);
    }
  }

  /** The forms that write to an Appendable give the same text, also where it is cut into pieces. */
  @Test
  void writingInPieces() throws java.io.IOException {
    String odd = repeat("a\"\\\n\u2028\uD83D\uDE00 ", 9000);
    Value v = Value.record(Value.field("s", Value.string(odd)), Value.field(repeat("k", 40000), Value.bytes(new byte[50000])),
        Value.field(odd, Value.array(Value.number(1), shared(9), Value.variant("T", Value.string(odd), Value.number(2)))));
    for (Layout l : Layout.values()) {
      FormatOptions o = FormatOptions.of(l);
      String text = Haus.write(v, o);
      StringBuilder out = new StringBuilder();
      Haus.write(v, o, out);
      assertEquals(text, out.toString());
      assertEquals(v, Haus.parse(text));
      assertEquals(text, Haus.format(text, o), "written as the formatter writes");
      out.setLength(0);
      Haus.format(text, o, out);
      assertEquals(text, out.toString());
      out.setLength(0);
      Haus.writeAll(List.of(v, v), o, out);
      assertEquals(Haus.writeAll(List.of(v, v), o), out.toString());
      java.io.IOException full = new java.io.IOException("full");
      assertSame(full, assertThrows(java.io.IOException.class, () -> Haus.write(v, o, new java.io.Writer() {
        @Override
        public void write(char[] b, int off, int len) throws java.io.IOException {
          throw full;
        }

        @Override
        public void flush() {}

        @Override
        public void close() {}
      })));
    }
    StringBuilder out = new StringBuilder();
    Haus.canonical(v, out);
    assertEquals(v.canonical(), out.toString());
    out.setLength(0);
    HausJson.toHausJson(v, out);
    assertEquals(HausJson.toHausJson(v), out.toString());
    assertEquals(v, HausJson.fromHausJson(out.toString()));
    SchemaType any = Schema.parse("type R = { s: String, b: Bytes }").type("R");
    Value r = Value.record(Value.field("s", Value.string(odd)), Value.field("b", Value.bytes(new byte[50000])));
    out.setLength(0);
    any.toJson(r, DecodeOptions.DEFAULT, out);
    assertEquals(any.toJson(r), out.toString());
    assertEquals(r, any.fromJson(out.toString()).value());
  }

  /** A sink has at most what the limit allows of the item that is too long, and the items before it whole. */
  @Test
  void theTextLimitOfWhatIsWritten() {
    FormatOptions o = FormatOptions.PRETTY.withStream(true).withLimits(Limits.DEFAULT.withMaxTextLength(100000));
    Value small = Value.string(repeat("a", 60000));
    Value large = Value.string(repeat("b", 99999));
    StringBuilder out = new StringBuilder();
    HausException e = assertThrows(HausException.class, () -> Haus.writeAll(List.of(small, small, large), o, out));
    assertEquals("text-too-long at $[2]", e.code() + " at " + e.path());
    String before = Haus.writeAll(List.of(small, small), o);
    assertTrue(out.length() <= before.length() + 100000 && out.toString().startsWith(before.substring(0, before.length() - 1)));
    e = assertThrows(HausException.class, () -> Haus.write(large, o));
    assertEquals("text-too-long at $", e.code() + " at " + e.path());
  }

  record Tree(List<Tree> kids) {}

  /** Host objects that share parts are written at each place, up to the text limit; one that contains itself is an error. */
  @Test
  void hostObjectsThatShareParts() {
    Schema s = Schema.parse("type Tree = { kids: Array Tree }");
    HausCodec<Tree> codec = s.codec("Tree", Tree.class);
    Tree t = new Tree(List.of());
    for (int i = 0; i < 100; i++) {
      t = new Tree(List.of(t, t));
    }
    Tree shared = t;
    HausException e = assertTimeoutPreemptively(java.time.Duration.ofSeconds(30),
        () -> assertThrows(HausException.class, () -> codec.toValue(shared)));
    assertEquals("text-too-long at $", e.code() + " at " + e.path());
    List<Tree> kids = new java.util.ArrayList<>();
    Tree cyclic = new Tree(kids);
    kids.add(cyclic);
    e = assertThrows(HausException.class, () -> codec.toValue(cyclic));
    assertEquals(ErrorCode.CYCLIC_VALUE, e.code(), e.getMessage());
    Tree deep = new Tree(List.of());
    for (int i = 0; i < 200; i++) {
      deep = new Tree(List.of(deep));
    }
    Tree tooDeep = deep;
    assertEquals(ErrorCode.NESTING_TOO_DEEP, assertThrows(HausException.class, () -> codec.toValue(tooDeep)).code());
  }

  /** The path in a message cuts long keys; the error's own path has them whole (spec §15). */
  @Test
  void pathsInMessages() {
    String key = repeat("k", 41);
    String odd = repeat("\u0001", 10);
    SchemaType t = Schema.parse("type T = Map (Map (Array Int))").type("T");
    HausException e = assertThrows(HausException.class, () -> t.decode(Value.record(Value.field(key,
        Value.record(Value.field(odd, Value.array(Value.string("x"))))))));
    assertEquals("$." + key + "[\"" + repeat("\\u{1}", 10) + "\"][0]", e.path());
    assertTrue(e.getMessage().startsWith("$." + repeat("k", 39) + "…[\"" + repeat("\\u{1}", 7) + "…\"][0]: "), e.getMessage());
    assertEquals("$[\"a.b[\\\"\"].c", Path.shown("$[\"a.b[\\\"\"].c"));
  }

  /**
   * A number far over the limit is refused before it is converted to decimal (spec §7, "Work"): 8 Mi
   * hex digits would take many minutes. Near the limit the decimal form decides, not the digits written.
   */
  @Test
  void longIntegersAreRefusedBeforeTheyAreConverted() {
    int n = 8 << 20;
    BigInteger huge = BigInteger.ONE.shiftLeft(4 * n);
    assertTimeoutPreemptively(Duration.ofSeconds(20), () -> {
      for (String literal : new String[] {"0x" + repeat("f", n), "-0b" + repeat("1", n), "0x1" + repeat("_0", n)}) {
        assertEquals(ErrorCode.NUMBER_TOO_LONG, code(() -> Value.number(literal)));
      }
      assertEquals(ErrorCode.NUMBER_TOO_LONG, code(() -> Value.number(huge)));
      assertEquals(ErrorCode.NUMBER_TOO_LONG, code(() -> Value.number(huge.negate())));
      assertEquals(ErrorCode.NUMBER_TOO_LONG, code(() -> Value.number(new BigDecimal(huge, 5))));
      assertEquals("-1", Value.number("-0x" + repeat("0", n) + "1").canonical());
      assertEquals("0", Value.number("0b" + repeat("0", n)).canonical());
    });
    for (int digits = 820; digits <= 1010; digits++) {
      for (String first : new String[] {"1", "7", "f"}) {
        String hex = first + repeat("0", digits - 1);
        BigInteger i = new BigInteger(hex, 16);
        for (String sign : new String[] {"", "-"}) {
          BigInteger signed = sign.isEmpty() ? i : i.negate();
          String want = signed.toString();
          for (Executable build : new Executable[] {
              () -> assertEquals(want, Value.number(sign + "0x" + hex).canonical()),
              () -> assertEquals(want, Value.number(sign + "0b" + i.toString(2)).canonical()),
              () -> assertEquals(want, Value.number(signed).canonical())}) {
            if (want.length() <= 1000) {
              assertDoesNotThrow(build, hex);
            } else {
              assertEquals(ErrorCode.NUMBER_TOO_LONG, code(build));
            }
          }
        }
      }
    }
  }

  /** {@code n} levels of arrays and record payloads, around 1. */
  private static Value nest(int n) {
    Value v = Value.number(1);
    for (int i = 0; i < n; i++) {
      v = i % 2 == 0 ? Value.array(v) : Value.variant("T", Value.record(Value.field("a", v)));
    }
    return v;
  }

  /** A value built in code whose arrays share one another: n levels of [x, x], 2^(n+1)\u22121 values. */
  private static Value shared(int n) {
    Value v = Value.number(1);
    for (int i = 0; i < n; i++) {
      v = Value.array(v, v);
    }
    return v;
  }

  /**
   * A value that exists is written, and has a canonical form, a hash and an order, without fail
   * (spec \u00A711, "Writers apply no limits"); a reader with the default limits reads every value built
   * by the constructors back.
   */
  @Test
  void writingIsTotal() {
    Value atTheLimits = Value.array(nest(255), Value.number(repeat("9", 1000)), Value.number("1e-6144"));
    for (Layout l : Layout.values()) {
      assertEquals(atTheLimits, Haus.parse(Haus.write(atTheLimits, FormatOptions.of(l))));
    }
    assertEquals(atTheLimits, Haus.parse(atTheLimits.canonical()));
    assertEquals(64, atTheLimits.hash().length());
    assertEquals(0, Haus.compare(atTheLimits, Haus.parse(atTheLimits.canonical())));
    assertEquals(atTheLimits, HausJson.fromHausJson(HausJson.toHausJson(atTheLimits)));
    // A value whose parts share one another, within the text limit, is written whole.
    Value dag = shared(10);
    assertEquals(dag, Haus.parse(Haus.write(dag, FormatOptions.MINIMISED)));
    assertEquals(64, Haus.hashAll(List.of(dag, dag)).length());
  }

  /** {@link Haus#check} checks a value against limits, as a reader with them would read it. */
  @Test
  void checkLimits() {
    Limits d = Limits.DEFAULT;
    Object[][] cases = {
      {Value.string("abc"), d.withMaxTextLength(6), ErrorCode.TEXT_TOO_LONG},
      {Value.string("\uD83D\uDE00\uD83D\uDE00"), d.withMaxTextLength(6), null},
      {Value.bytes(new byte[] {1, 2}), d.withMaxTextLength(8), ErrorCode.TEXT_TOO_LONG},
      {Value.record(Value.field("abc", Value.number(1))), d.withMaxTextLength(8), ErrorCode.TEXT_TOO_LONG},
      {Value.variant("Abc"), d.withMaxTextLength(5), null},
      {Value.number("123"), d.withMaxNumberLength(2), ErrorCode.NUMBER_TOO_LONG},
      {Value.number("1e100"), d.withMaxExponent(99), ErrorCode.EXPONENT_TOO_LARGE},
      {Value.array(Value.array()), d.withMaxDepth(1), ErrorCode.NESTING_TOO_DEEP},
      {shared(3), d.withMaxTextLength(shared(3).canonical().length() + 1), ErrorCode.TEXT_TOO_LONG},
      {shared(3), d.withMaxTextLength(shared(3).canonical().length() + 2), null},
    };
    for (Object[] c : cases) {
      Value v = (Value) c[0];
      Limits lim = (Limits) c[1];
      if (c[2] == null) {
        Haus.check(v, lim);
      } else {
        assertEquals(c[2], code(() -> Haus.check(v, lim)), v.toString());
      }
      // The writers apply no limits, but to the length of pretty text.
      for (Layout l : List.of(Layout.COMPACT, Layout.MINIMISED)) {
        Haus.write(v, FormatOptions.of(l).withLimits(lim));
      }
    }
  }

  @Test
  void formatOptionsAreTakenLiterally() {
    assertEquals("{\na: {\nb: [1],\n},\n}\n", Haus.format("{ a: { b: [1] } }", FormatOptions.PRETTY.withIndent(0)));
    assertEquals("[\n  1,\n  2,\n]\n", Haus.format("[1, 2]", FormatOptions.PRETTY.withWidth(0)));
    assertEquals("[]\n", Haus.format("[]", FormatOptions.PRETTY.withWidth(0)));
    assertEquals("Point(\n  1,\n  2,\n)\n", Haus.format("Point(1, 2)", FormatOptions.PRETTY.withWidth(0)));
    assertEquals("Point(\n1,\n2,\n)\n", Haus.format("Point(1, 2)", FormatOptions.PRETTY.withIndent(0).withWidth(0)));
    assertEquals("{\n  a: Point(\n    1,\n    2,\n  ),\n}\n", Haus.format("{ a: Point(1, 2) }", FormatOptions.PRETTY.withWidth(0)));
    assertThrows(IllegalArgumentException.class, () -> FormatOptions.PRETTY.withWidth(-1));
    assertThrows(IllegalArgumentException.class, () -> FormatOptions.PRETTY.withIndent(-1));
    assertThrows(IllegalArgumentException.class, () -> new FormatOptions(Layout.PRETTY, -2, 40, Limits.DEFAULT, false));
    FormatOptions.PRETTY.withIndent(16);
    assertThrows(IllegalArgumentException.class, () -> FormatOptions.PRETTY.withIndent(17));
  }

  @Test
  void quotedTokensInMessages() {
    // Escaped first, then at most 40 characters as shown between the quotes, a cut never inside
    // an escape (spec §9).
    assertEquals("\"" + repeat("a", 40) + "\"", Quoting.forMessage(repeat("a", 40)));
    assertEquals("\"" + repeat("a", 39) + "…\"", Quoting.forMessage(repeat("a", 41)));
    assertEquals("\"" + repeat("\\u{1}", 7) + "…\"", Quoting.forMessage(repeat("\u0001", 10)));
    assertEquals("\"" + repeat("a", 36) + "…\"", Quoting.forMessage(repeat("a", 36) + "\u0001bcd"));
    assertEquals("\"" + repeat("a", 35) + "\\u{1}\"", Quoting.forMessage(repeat("a", 35) + "\u0001"));
    HausException e = assertThrows(HausException.class, () -> Haus.parseAll("{ " + repeat("b", 100) + ": 1, "
        + repeat("b", 100) + ": 2 }"));
    assertEquals(ErrorCode.DUPLICATE_KEY, e.code());
    assertTrue(e.reason().contains("\"" + repeat("b", 39) + "…\""), e.reason());
    e = assertThrows(HausException.class, () -> Haus.parseAll(repeat("A", 100) + "\n{ a: 1 }"));
    assertEquals(ErrorCode.PAYLOAD_NEWLINE, e.code());
    assertTrue(e.reason().contains(repeat("A", 39) + "…"), e.reason());
    assertFalse(e.reason().contains(repeat("A", 40)), e.reason());
  }

  @Test
  void tildeEndsAFilePath() {
    // A file path has no `~` (grammar `path`): the module ends before it, a syntax error there.
    Object[][] cases = {
      {"import ./a~b (A)\ntype T = A", ErrorCode.SCHEMA_SYNTAX, 11},
      {"import ../x~y (A)\ntype T = A", ErrorCode.SCHEMA_SYNTAX, 12},
      {"import @a/b@1~x (A)\ntype T = A", ErrorCode.IMPORT_VERSION, 8},
    };
    for (Object[] c : cases) {
      HausException e = assertThrows(HausException.class, () -> Schema.parse((String) c[0]));
      assertEquals(c[1], e.code(), e.getMessage());
      if (c[1] == ErrorCode.SCHEMA_SYNTAX) {
        assertEquals(1, e.line(), e.getMessage());
        assertEquals(c[2], e.column(), e.getMessage());
      }
    }
  }

  @Test
  void jsonLinesHaveTheTextLimitEach() throws java.io.IOException {
    String line = "{\"_haus\": 1, \"_value\": \"" + repeat("a", 100) + "\"}";
    byte[] text = repeat(line + "\r\n", 3).getBytes(java.nio.charset.StandardCharsets.UTF_8);
    Limits fits = Limits.DEFAULT.withMaxTextLength(line.length());
    try (JsonLinesReader<Value> r = HausJson.hausJsonLinesReader(new java.io.ByteArrayInputStream(text), fits)) {
      for (int i = 0; i < 3; i++) {
        assertEquals(Value.string(repeat("a", 100)), r.read());
      }
      assertNull(r.read());
    }
    Limits small = Limits.DEFAULT.withMaxTextLength(line.length() - 1);
    try (JsonLinesReader<Value> r = HausJson.hausJsonLinesReader(new java.io.ByteArrayInputStream(text), small)) {
      assertEquals(ErrorCode.TEXT_TOO_LONG, assertThrows(HausException.class, r::read).code());
    }
  }

  /** A hex or binary literal is converted if the builder's own limits may allow its decimal form. */
  @Test
  void longHexLiteralsBuiltWithRaisedLimits() {
    String digits = repeat("F", 2000);
    String decimal = new java.math.BigInteger(digits, 16).toString();
    ValueBuilder raised = new ValueBuilder(Limits.DEFAULT.withMaxNumberLength(decimal.length()));
    assertEquals(decimal, raised.number("0x" + digits).toString());
    assertEquals("-" + decimal, new ValueBuilder(Limits.DEFAULT.withMaxNumberLength(5000)).number("-0x" + digits).toString());
    assertEquals(decimal, raised.number("0b" + repeat("1", 8000)).toString());
    assertEquals(ErrorCode.NUMBER_TOO_LONG, code(() -> raised.number("-0x" + digits)));
    assertEquals(ErrorCode.NUMBER_TOO_LONG, code(() -> raised.number("0x" + repeat("F", 100_000))));
    assertEquals(ErrorCode.NUMBER_TOO_LONG, code(() -> Value.number("0x" + digits)));
    // Lowered ones too.
    assertEquals(ErrorCode.NUMBER_TOO_LONG, code(() -> new ValueBuilder(Limits.DEFAULT.withMaxNumberLength(3)).number("0xFFF")));
  }

  /** The characters before a byte that isn't UTF-8 are counted, a carriage return too, which is no line end there. */
  @Test
  void jsonLinesCountTheCharactersBeforeAnInvalidByte() throws java.io.IOException {
    Limits three = Limits.DEFAULT.withMaxTextLength(3);
    Object[][] tests = {
      {"123", ErrorCode.INVALID_UTF8, 4}, {"1234", ErrorCode.TEXT_TOO_LONG, 1},
      {"12\r", ErrorCode.INVALID_UTF8, 4}, {"123\r", ErrorCode.TEXT_TOO_LONG, 1},
      {"\uFEFF123", ErrorCode.INVALID_UTF8, 5}, {"\uFEFF1234", ErrorCode.TEXT_TOO_LONG, 2},
    };
    for (Object[] t : tests) {
      byte[] text = (t[0] + "?\n").getBytes(java.nio.charset.StandardCharsets.UTF_8);
      text[text.length - 2] = (byte) 0xFF;
      try (JsonLinesReader<Value> r = HausJson.importJsonLinesReader(new java.io.ByteArrayInputStream(text), three)) {
        HausException e = assertThrows(HausException.class, r::read);
        assertEquals(t[1], e.code(), (String) t[0]);
        assertEquals(1, e.line());
        assertEquals(t[2], e.column(), (String) t[0]);
      }
    }
  }

  @Test
  void versionDirective() {
    assertEquals(ErrorCode.VERSION_DIRECTIVE, code(() -> Haus.parseAll("#haus 2\n{ a: 1 }")));
    assertEquals(ErrorCode.VERSION_DIRECTIVE, code(() -> Haus.parseAll("\uFEFF#haus 2\n{ a: 1 }")));
    assertEquals(ErrorCode.EXPECTED_VALUE, code(() -> Haus.parseAll("#hello")));
    assertEquals(ErrorCode.EXPECTED_VALUE, code(() -> Haus.parseAll(" #haus 2")));

    HausException s1 = assertThrows(HausException.class, () -> Schema.parse("#haus 2\ntype A = Int"));
    assertEquals(ErrorCode.VERSION_DIRECTIVE, s1.code());
    assertEquals(1, s1.line());
    assertEquals(1, s1.column());
    HausException s2 = assertThrows(HausException.class, () -> Schema.parse("\uFEFF#haus 2\ntype A = Int"));
    assertEquals(ErrorCode.VERSION_DIRECTIVE, s2.code());
    assertEquals(1, s2.line());
    assertEquals(2, s2.column());
    assertEquals(ErrorCode.VERSION_DIRECTIVE, code(() -> Schema.parse("#haus2\ntype A = Int")));
    assertEquals(ErrorCode.VERSION_DIRECTIVE, code(() -> Schema.parse("#hausfoo\ntype A = Int")));
    assertEquals(ErrorCode.SCHEMA_SYNTAX, code(() -> Schema.parse("#not-haus\ntype A = Int")));
    assertEquals(ErrorCode.SCHEMA_SYNTAX, code(() -> Schema.parse("\uFEFF#not-haus\ntype A = Int")));
    assertEquals(ErrorCode.SCHEMA_SYNTAX, code(() -> Schema.parse(" #haus 2\ntype A = Int")));
    assertEquals(ErrorCode.SCHEMA_SYNTAX, code(() -> Schema.parse("// comment\n#haus 2\ntype A = Int")));
    assertEquals(ErrorCode.EXPECTED_VALUE, code(() -> Schema.parse("@deprecated(#haus 2)\ntype A = Int")));
  }

  @Test
  void limits() {
    Limits d = Limits.DEFAULT;
    Object[][] cases = {
      {deep(256, "[", "]"), d, null},
      {deep(257, "[", "]"), d, ErrorCode.NESTING_TOO_DEEP},
      {deep(3, "A(", ")"), d.withMaxDepth(3), null},
      {deep(4, "A(", ")"), d.withMaxDepth(3), ErrorCode.NESTING_TOO_DEEP},
      {"Some { a: 1 }", d.withMaxDepth(1), null},
      {"Some({ a: 1 })", d.withMaxDepth(1), ErrorCode.NESTING_TOO_DEEP},
      // The whole text, whitespace and comments included, but not a byte order mark.
      {"\"ééé\"", d.withMaxTextLength(5), null},
      {"\uFEFF\"ééé\"", d.withMaxTextLength(5), null},
      {"\"éééé\"", d.withMaxTextLength(5), ErrorCode.TEXT_TOO_LONG},
      {"1,/**/", d.withMaxTextLength(5), ErrorCode.TEXT_TOO_LONG},
      {"[1,,2,3,4]", d.withMaxTextLength(5), ErrorCode.TEXT_TOO_LONG},
      {"12345\uD800", d.withMaxTextLength(5), ErrorCode.INVALID_UTF8},
      {"123456\uD800", d.withMaxTextLength(5), ErrorCode.TEXT_TOO_LONG},
      {"12345", d.withMaxNumberLength(5), null},
      {"-12345", d.withMaxNumberLength(5), ErrorCode.NUMBER_TOO_LONG},
      {"1_000", d.withMaxNumberLength(5), null},
      {"0xFFFF", d.withMaxNumberLength(6), null},
      {"0xFFFFF", d.withMaxNumberLength(7), ErrorCode.NUMBER_TOO_LONG},
      {"1e10", d.withMaxExponent(10), null},
      {"1e-11", d.withMaxExponent(10), ErrorCode.EXPONENT_TOO_LARGE},
      {"1e0000000000000000000010", d.withMaxExponent(10), null},
    };
    for (Object[] c : cases) {
      Executable parse = () -> Haus.parseAll((String) c[0], (Limits) c[1]);
      if (c[2] == null) {
        Haus.parseAll((String) c[0], (Limits) c[1]);
      } else {
        assertEquals(c[2], code(parse), (String) c[0]);
      }
    }
    assertEquals(ErrorCode.UNSUPPORTED_DEPTH, code(() -> d.withMaxDepth(Limits.MAX_SUPPORTED_DEPTH + 1)));
    assertEquals(ErrorCode.UNSUPPORTED_DEPTH, code(() -> d.withMaxDepth(-1)));
    // 0: only values without nesting.
    Limits flat = d.withMaxDepth(0);
    assertEquals(Value.number("1"), Haus.parse("1", flat));
    assertEquals(ErrorCode.NESTING_TOO_DEEP, code(() -> Haus.parse("[]", flat)));
    assertEquals(ErrorCode.NESTING_TOO_DEEP, code(() -> Haus.parse("A(1)", flat)));
    assertEquals(829, d.maxHexDigits());
    int[][] hex = {{1, 0}, {2, 0}, {3, 1}, {5, 3}, {6, 4}, {7, 4}, {1000, 829}};
    for (int[] h : hex) {
      assertEquals(h[1], d.withMaxNumberLength(h[0]).maxHexDigits(), "maxHexDigits " + h[0]);
    }
  }

  private static String deep(int n, String open, String closer) {
    return repeat(open, n) + "1" + repeat(closer, n);
  }

  /**
   * The deepest nesting supported, on the default stack of a thread: parsing, writing in every
   * layout, the canonical form, equality, hashing and JSON.
   */
  @Test
  void supportedDepth() {
    Limits deepest = Limits.DEFAULT.withMaxDepth(Limits.MAX_SUPPORTED_DEPTH);
    for (String[] brackets : new String[][] {{"[", "]"}, {"A(", ")"}, {"{ a: ", " }"}, {"T { a: ", " }"}}) {
      String text = deep(Limits.MAX_SUPPORTED_DEPTH, brackets[0], brackets[1]);
      Value v = Haus.parse(text, deepest);
      assertEquals(Limits.MAX_SUPPORTED_DEPTH, v.depth());
      assertEquals(v, Haus.parse(text, deepest));
      assertEquals(Haus.parse(text, deepest).hashCode(), v.hashCode());
      for (Layout l : Layout.values()) {
        FormatOptions o = FormatOptions.of(l).withLimits(deepest);
        assertEquals(v, Haus.parse(Haus.write(v, o), deepest));
        Haus.format(text, o);
      }
      assertEquals(v, Haus.parse(Haus.canonical(v), deepest));
      Haus.hash(v);
      assertEquals(v, HausJson.fromHausJson(HausJson.toHausJson(v), deepest));
      assertEquals(ErrorCode.NESTING_TOO_DEEP, code(() -> Haus.parse(deep(Limits.MAX_SUPPORTED_DEPTH + 1, brackets[0], brackets[1]), deepest)));
    }
    // A value built in code is no deeper than the default depth limit (spec §7); check() reports
    // a shallower limit, the writers write it whole.
    Value deepestValue = nest(Limits.MAX_SUPPORTED_DEPTH);
    assertEquals(ErrorCode.NESTING_TOO_DEEP, code(() -> Value.array(deepestValue)));
    assertEquals(ErrorCode.NESTING_TOO_DEEP,
        code(() -> Haus.check(deepestValue, Limits.DEFAULT.withMaxDepth(Limits.MAX_SUPPORTED_DEPTH - 1))));
    assertEquals(deepestValue, Haus.parse(Haus.write(deepestValue, FormatOptions.COMPACT)));
  }

  @Test
  void parseOne() {
    for (String text : new String[] {"", "// nothing", "1, 2", "1, 2,"}) {
      assertEquals(ErrorCode.NOT_ONE_VALUE, code(() -> Haus.parse(text)), text);
      // At the end of the input (spec §8).
      HausException e = assertThrows(HausException.class, () -> Haus.parse(text.getBytes(StandardCharsets.UTF_8)));
      assertEquals(1, e.line());
      assertEquals(text.length() + 1, e.column());
    }
    assertEquals(Value.number(1), Haus.parse("1,"));
  }

  @Test
  void numbers() {
    Map<String, String> normalized = new LinkedHashMap<>();
    normalized.put("1_000", "1000");
    normalized.put("0xFF", "255");
    normalized.put("-0x0", "-0");
    normalized.put("0b1010", "10");
    normalized.put("1E+05", "1e5");
    normalized.put("1e-07", "1e-7");
    normalized.put("1e-0", "1e0");
    normalized.put("19.90", "19.90");
    normalized.put("-0", "-0");
    normalized.put("1.5e00_1", "1.5e1");
    normalized.forEach((lit, want) -> assertEquals(want, Value.number(lit).literal(), lit));
    for (String bad : new String[] {"", "1 ", "+1", "007", "1.", "0X1", "1e", "1__0", "-"}) {
      assertThrows(HausException.class, () -> Value.number(bad), bad);
    }
    assertEquals("-42", Value.number(-42).literal());
    BigInteger big = new BigInteger("123456789012345678901234567890");
    assertEquals(big, Value.number(big).toBigInteger());
    assertEquals("19.90", Value.number(new BigDecimal("19.90")).literal());
    assertEquals("1e3", Value.number(new BigDecimal("1E+3")).literal());
    assertFalse(Value.number("1e2").isInteger());
    assertThrows(ArithmeticException.class, () -> Value.number("1e2").toBigInteger());
    assertEquals(BigInteger.valueOf(255), Value.number("0xFF").toBigInteger());
    assertEquals(new BigDecimal("1e5"), Value.number("1E+05").toBigDecimal());
  }

  @Test
  void records() {
    assertEquals(ErrorCode.DUPLICATE_KEY,
        code(() -> Value.record(Value.field("a", Value.string("x")), Value.field("a", Value.string("y")))));
    List<Value.Field> fields = new ArrayList<>();
    StringBuilder text = new StringBuilder("{");
    for (int i = 0; i < 40; i++) {
      String key = (char) ('a' + i % 26) + repeat("x", i / 26);
      fields.add(Value.field(key, Value.number(i)));
      text.append(key).append(": 1, ");
    }
    Value.Record r = Value.record(fields);
    assertEquals(Value.number(39), r.get("nx"));
    assertNull(r.get("zz"));
    assertEquals(40, r.size());
    Haus.parse(text + "}");
    assertEquals(ErrorCode.DUPLICATE_KEY, code(() -> Haus.parse(text + "kx: 2 }")));
    assertEquals(0, Value.record().size());
    // Keys whose String.hashCode collide ("Aa" and "BB"): the parser's table is seeded.
    List<String> colliding = new ArrayList<>(Collections.singletonList("k"));
    for (int k = 0; k < 10; k++) {
      List<String> next = new ArrayList<>();
      for (String s : colliding) {
        next.add(s + "Aa");
        next.add(s + "BB");
      }
      colliding = next;
    }
    StringBuilder crafted = new StringBuilder("{");
    for (String k : colliding) {
      crafted.append(k).append(": 1, ");
    }
    assertEquals(1024, ((Value.Record) Haus.parse(crafted + "}")).size());
    String repeated = crafted + colliding.get(512) + ": 2 }";
    assertEquals(ErrorCode.DUPLICATE_KEY, code(() -> Haus.parse(repeated)));
  }

  @Test
  void valuesAreImmutableAndCompareAsHaus() {
    List<Value> items = new ArrayList<>(Arrays.asList(Value.number(1), Value.string("a")));
    Value.Array a = Value.array(items);
    items.clear();
    assertEquals(2, a.size());
    assertThrows(UnsupportedOperationException.class, () -> a.items().add(Value.number(2)));
    byte[] raw = {1, 2};
    Value.Bytes b = Value.bytes(raw);
    raw[0] = 9;
    assertEquals("x\"0102\"", b.toString());
    assertEquals(ErrorCode.INVALID_TAG, code(() -> Value.variant("lower")));
    assertEquals("[1, \"a\"]", a.toString());
    assertEquals("Circle { r: 1 }", Value.variant("Circle", Value.record(Value.field("r", Value.number(1)))).toString());
  }

  @Test
  void canonical() {
    Map<String, String> cases = new LinkedHashMap<>();
    cases.put("Order { total: 19.90, id: 0xFF, \"x-y\": 1e+5, p: Point(1, 2) }", "Order{id:255,p:Point(1,2),total:19.90,\"x-y\":1e5}");
    cases.put("Tag({ b: 1, a: 2 })", "Tag{a:2,b:1}");
    cases.put("[\"\\u{41}\", x\"0B 34\", \"a\\tb\\u{1b}\\u{202E}\"]", "[\"A\",x\"0b34\",\"a\\tb\\u{1B}\\u{202E}\"]");
    // Keys sort by code point, not UTF-16 unit: U+FF61 before U+1F600.
    cases.put("{ \"😀\": 1, \"｡\": 2, \"Z\": 3, a: 4 }", "{\"Z\":3,a:4,\"｡\":2,\"😀\":1}");
    cases.forEach((text, want) -> assertEquals(want, Haus.canonical(Haus.parse(text)), text));
    assertEquals(Haus.hashAll(Haus.parseAll("1,\"a\",Order{id:255}")), Haus.hashAll(Haus.parseAll("1, \"a\", Order { id: 0xFF },")));
    assertEquals("e3b0c44298fc1c149afbf4c8996fb92427ae41e4649b934ca495991b7852b855", Haus.hashAll(Collections.emptyList()));
    Value v = Haus.parse("{ a: 1 }");
    assertEquals(Haus.hash(v), Haus.hashAll(Collections.singletonList(v)));
  }

  @Test
  void check() {
    Limits d = Limits.DEFAULT;
    Object[][] cases = {
      {Value.string("ok"), d, null, null},
      {Value.number("1e100"), d.withMaxExponent(99), ErrorCode.EXPONENT_TOO_LARGE, "$"},
      {Value.string("abc"), d.withMaxTextLength(6), ErrorCode.TEXT_TOO_LONG, "$"},
      {Value.array(Value.string("abc")), d.withMaxTextLength(8), ErrorCode.TEXT_TOO_LONG, "$"},
      {Value.record(Value.field("a-b", Value.array(Value.string("ok")))), d, null, null},
      {Value.variant("T", Value.array(Value.array())), d.withMaxDepth(1), ErrorCode.NESTING_TOO_DEEP, "$[0]"},
    };
    for (Object[] c : cases) {
      if (c[2] == null) {
        Haus.check((Value) c[0], (Limits) c[1]);
        continue;
      }
      HausException e = assertThrows(HausException.class, () -> Haus.check((Value) c[0], (Limits) c[1]));
      assertEquals(c[2], e.code());
      assertEquals(c[3], e.path());
    }
    // An empty record, array or record payload is a level, as when parsing (spec §7).
    Value.Record empty = Value.record();
    Limits one = d.withMaxDepth(1);
    Object[][] levels = {
      {Value.array(Value.array()), "$[0]"},
      {Value.record(Value.field("a", empty)), "$.a"},
      {Value.array(Value.variant("T", empty)), "$[0]"},
      {Value.variant("T", Value.array()), "$[0]"},
    };
    for (Object[] c : levels) {
      Value v = (Value) c[0];
      String text = Haus.canonical(v);
      assertEquals(2, v.depth(), text);
      assertEquals(ErrorCode.NESTING_TOO_DEEP, code(() -> Haus.parse(text, one)), text);
      HausException e = assertThrows(HausException.class, () -> Haus.check(v, one));
      assertEquals(c[1], e.path(), text);
      Haus.check(v, d.withMaxDepth(2));
    }
    for (Value v : new Value[] {Value.array(), empty, Value.variant("T", empty), Value.variant("T", Value.record(Value.field("a", Value.number(1))))}) {
      Haus.check(v, one);
    }
  }

  @Test
  void equalsAndCompare() {
    String[][] equal = {
      {"1_000", "1000"}, {"0xFF", "255"}, {"1E+05", "1e5"}, {"-0x0", "-0"},
      {"\"\\u{41}\"", "\"A\""}, {"x\"0B 34\"", "x\"0b34\""}, {"{ a: 1, b: 2 }", "{ b: 2, a: 1 }"},
      {"Tag({ a: 1 })", "Tag { a: 1 }"},
    };
    for (String[] c : equal) {
      Value a = Haus.parse(c[0]);
      Value b = Haus.parse(c[1]);
      assertEquals(a, b);
      assertEquals(a.hashCode(), b.hashCode());
      assertEquals(0, Haus.compare(a, b));
    }
    String[][] differ = {
      {"1.0", "1"}, {"1e2", "100"}, {"x\"41\"", "\"A\""}, {"x\"01\"", "[1]"}, {"{}", "{ x: None }"},
      {"A", "A(1)"}, {"[1]", "[1, 2]"}, {"{ a: 1 }", "{ b: 1 }"},
    };
    for (String[] c : differ) {
      Value a = Haus.parse(c[0]);
      Value b = Haus.parse(c[1]);
      assertNotEquals(a, b);
      assertNotEquals(0, Haus.compare(a, b));
    }
    assertTrue(Haus.compare(Haus.parse("10"), Haus.parse("9")) < 0);
    assertTrue(Haus.compare(Haus.parse("1"), Haus.parse("10")) < 0);
  }

  /** Where comments and blank lines land, as the other formatters put them (found by the differential fuzzer). */
  @Test
  void formatComments() {
    String[][] cases = {
      {"{b:T(/**/{/**/\n\n}//\n),/**/a:F}//", "{\n  b: T {\n    /**/\n    /**/\n\n    //\n  }, /**/\n  a: F,\n} //\n"},
      {"F,//\nF({a:0/**/\n\n}\n/**/)", "F, //\nF {\n  a: 0, /**/\n\n  /**/\n},\n"},
      {"T(/**/\n\n{}/*x*/)", "T {\n  /**/\n\n  /*x*/\n}\n"},
      {"E(//\n\n{}//a\n)", "E {\n  //\n\n  //a\n}\n"},
      {"N({a:0/*\n*/}//\n)", "N {\n  a: 0, /*\n*/\n  //\n}\n"},
      {"N(\"\"\"\n\"\"\")/*\n*///", "N(\"\") /*\n*/\n//\n"},
      {"[A(5)/*\n*/,//c\n\"\"]", "[\n  A(5), /*\n*/\n  //c\n  \"\",\n]\n"},
      {"\"\"//\n,\n\"\"//", "\"\", //\n\"\", //\n"},
      {"{b:{b:\"\"},\n\na://\n\"x\"}", "{\n  b: {\n    b: \"\",\n  },\n\n  //\n  a: \"x\",\n}\n"},
    };
    for (String[] c : cases) {
      assertEquals(c[1], Haus.format(c[0], FormatOptions.PRETTY), c[0]);
    }
  }

  @Test
  void writeValues() {
    Value.Record r = Value.record(
        Value.field("n", Value.number("0xFF")),
        Value.field("text", Value.string("a\nb ")),
        Value.field("bytes", Value.bytes(new byte[] {0x0b, 0x34})),
        Value.field("content-type", Value.string("x")),
        Value.field("shape", Value.variant("Circle", Value.record(Value.field("r", Value.number(1))))),
        Value.field("pair", Value.variant("Pair", Value.number(1), Value.string("two"))),
        Value.field("none", Value.variant("None")),
        Value.field("list", Value.array()));
    String pretty = "{\n"
        + "  n: 255,\n"
        + "  text: \"\"\"\n"
        + "    a\n"
        + "    b\\u{20}\n"
        + "    \"\"\",\n"
        + "  bytes: x\"0b34\",\n"
        + "  \"content-type\": \"x\",\n"
        + "  shape: Circle {\n"
        + "    r: 1,\n"
        + "  },\n"
        + "  pair: Pair(1, \"two\"),\n"
        + "  none: None,\n"
        + "  list: [],\n"
        + "}\n";
    assertEquals(pretty, Haus.write(r));
    assertEquals("{n:255,text:\"a\\nb \",bytes:x\"0b34\",\"content-type\":\"x\",shape:Circle{r:1},pair:Pair(1,\"two\"),none:None,list:[]},\n\"s\",\n",
        Haus.writeAll(Arrays.asList(r, Value.string("s")), FormatOptions.MINIMISED));
    for (Layout l : Layout.values()) {
      String out = Haus.write(r, FormatOptions.of(l));
      assertEquals(out, Haus.format(out, FormatOptions.of(l)));
      assertEquals(r, Haus.parse(out));
    }
    assertEquals(ErrorCode.NUMBER_TOO_LONG, code(() -> Value.number(BigInteger.TEN.pow(1000))));
    // The writers apply no limits: the limits of FormatOptions are those Haus.format reads with.
    Haus.write(Value.number("1e100"), FormatOptions.COMPACT.withLimits(Limits.DEFAULT.withMaxExponent(99)));
    Haus.write(Value.variant("Some", Value.record()), FormatOptions.PRETTY.withLimits(Limits.DEFAULT.withMaxDepth(1)));
    assertEquals("", Haus.writeAll(Collections.emptyList(), FormatOptions.COMPACT));
  }

  @Test
  void hasComments() {
    Map<String, Boolean> cases = new LinkedHashMap<>();
    cases.put("{ a: 1 }", false);
    cases.put("// c\n1", true);
    cases.put("[1 /* c */]", true);
    cases.put("1 // c", true);
    cases.put("\"// no\"", false);
    cases.put("[1, T { a: [2, { b: 3 }] }, U(4)]", false);
    cases.put("[1, T { a: [2, { // c\n b: 3 }] }]", true);
    cases.put("[1, T { a: [2, { b: 3 /* c */ }] }]", true);
    cases.put("[1, T { a: [2, { b: 3, /* c */ }] }]", true);
    cases.put("U([] /* c */)", true);
    cases.put("[[/* c */]]", true);
    cases.put("1,\n// c", true);
    cases.forEach((text, want) -> assertEquals(want, Haus.hasComments(text), text));
  }

  @Test
  void errorJson() {
    HausException e = assertThrows(HausException.class, () -> Haus.parseAll("Heartbeat\n{ at: 1 }"));
    assertEquals(ErrorCode.PAYLOAD_NEWLINE, e.code());
    assertEquals("{\"code\":\"payload-newline\",\"message\":\"the payload of Heartbeat must start on its line: expected ',', found '{'\","
        + "\"line\":2,\"column\":1,\"expected\":\"','\",\"found\":\"'{'\","
        + "\"hint\":\"Put the payload on the tag's line, or add a comma if they are two values.\","
        + "\"docs\":\"https://haus-fmt.org/docs/errors#payload-newline\"}", e.toJson());
    assertEquals("2:1: the payload of Heartbeat must start on its line: expected ',', found '{' [payload-newline]", e.getMessage());
  }
}
