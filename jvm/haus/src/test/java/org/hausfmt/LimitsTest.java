package org.hausfmt;

import static org.junit.jupiter.api.Assertions.assertDoesNotThrow;
import static org.junit.jupiter.api.Assertions.assertEquals;
import static org.junit.jupiter.api.Assertions.assertNull;
import static org.junit.jupiter.api.Assertions.assertThrows;
import static org.junit.jupiter.api.Assertions.assertTimeout;
import static org.junit.jupiter.api.Assertions.assertTrue;

import java.math.BigDecimal;
import java.math.BigInteger;
import java.nio.charset.StandardCharsets;
import java.time.Duration;
import org.junit.jupiter.api.Test;

/** Limits at the places that the shared suites don't reach. */
class LimitsTest {
  private static ErrorCode code(org.junit.jupiter.api.function.Executable f) {
    return assertThrows(HausException.class, f).code();
  }

  private static void json(SchemaType root, String x, DecodeOptions options) {
    root.fromJson(("{\"_tag\": \"B\", \"x\": " + x + "}").getBytes(StandardCharsets.UTF_8), options);
  }

  /** An empty array or record in the payload of a tag that an open variant doesn't list is a level (spec §7), as in haus text. */
  @Test
  void anEmptyContainerOfAnUnknownJsonTagIsALevel() {
    Limits two = Limits.DEFAULT.withMaxDepth(2);
    SchemaType root = Schema.parse("type Root = < A >\n").type("Root");
    DecodeOptions options = new DecodeOptions(two);
    // The record payload is one level, what it holds the next.
    assertDoesNotThrow(() -> json(root, "[]", options));
    assertDoesNotThrow(() -> json(root, "[1]", options));
    for (String deep : new String[] {"[[]]", "[{}]", "{\"y\": []}", "{\"y\": {}}", "[[1]]", "{\"y\": {\"z\": 1}}"}) {
      assertEquals(ErrorCode.NESTING_TOO_DEEP, code(() -> json(root, deep, options)), deep);
    }
    // As the same value in haus text.
    assertEquals(ErrorCode.NESTING_TOO_DEEP, code(() -> Haus.parse("B { x: [[]] }", two)));
    assertDoesNotThrow(() -> Haus.parse("B { x: [] }", two));
  }

  record Priced(BigDecimal n) {}

  /** Converting 12 million digits to decimal takes seconds: the number limit is checked before (spec §7). */
  @Test
  void aHugeBigDecimalIsRefusedBeforeItIsWrittenOut() {
    BigDecimal huge = new BigDecimal(BigInteger.ONE.shiftLeft(40_000_000));
    HausCodec<Priced> priced = Schema.parse("type R = { n: Decimal }\n").codec("R", Priced.class);
    assertTimeout(Duration.ofSeconds(2), () -> {
      assertEquals(ErrorCode.NUMBER_TOO_LONG, code(() -> Decimal.BIG_DECIMAL.encode(huge)));
      assertEquals(ErrorCode.NUMBER_TOO_LONG, code(() -> priced.toValue(new Priced(huge))));
    });
  }

  /** A path in a message has at most 256 characters as shown, cut to whole characters and escapes (spec §9, item 2). */
  @Test
  void aLongPathIsCut() {
    assertEquals("a".repeat(256), SchemaFiles.shown("a".repeat(256)));
    assertEquals("a".repeat(255) + "…", SchemaFiles.shown("a".repeat(257)));
    assertEquals("a".repeat(250) + "…", SchemaFiles.shown("a".repeat(250) + "\u202E/x"));
    assertEquals("a\\u{202E}b", SchemaFiles.shown("a\u202Eb"));
    assertEquals("😀".repeat(255) + "…", SchemaFiles.shown("😀".repeat(300)));
  }

  @Test
  void theRuleOfATimeCountsItsSteps() {
    long[] steps = {0};
    assertNull(StdTime.problem(new Value.Variant("Date", new Value[] {new Value.Text("2026-12-27")}), steps));
    assertTrue(steps[0] > 10, () -> steps[0] + " steps");
  }

  @Test
  void anExponentLimitCanHaveTenDigits() {
    Limits largest = Limits.DEFAULT.withMaxExponent(Integer.MAX_VALUE);
    assertEquals("1e2147483647", ((Value.Number) Haus.parse("1e2147483647", largest)).literal());
    assertEquals(ErrorCode.EXPONENT_TOO_LARGE, code(() -> Haus.parse("1e2147483648", largest)));
    assertEquals(ErrorCode.EXPONENT_TOO_LARGE, code(() -> Haus.parse("1e99999999999999999999", largest)));
  }

  /** Arithmetic on the length of a text beyond the default limit is exact, whatever its size (rules.md §6.5). */
  @Test
  void lengthsBeyondTheDefaultTextLimit() {
    int n = 16_777_217;
    ValueBuilder build = new ValueBuilder(Limits.DEFAULT.withMaxTextLength(20_000_000));
    Value v = build.variant("T", build.string("a".repeat(n)));
    String max = " * 9223372036854775807";
    for (String holds : new String[] {"(len(s) * 536870911) mod 2 == 1", "(((len(s) div " + n + ")" + max + ")" + max + ")" + max + " > 0"}) {
      TypeRule rule = Schema.parse("type T = closed < T String >\n  by \"x\"\n  where T(s): " + holds + "\n  ok T(\"a\")\n  bad T(\"\")\n")
          .type("T").typ().inst.typeRule;
      assertNull(rule.check(v), holds);
    }
  }

  /** An empty named record payload at {@code maxDepth} fails with {@code nesting-too-deep} before running its codec. */
  @Test
  void emptyNamedPayloadAtMaxDepthDoesNotRunCodec() {
    int[] calls = {0};
    Schema base = Schema.parse("type R = { a?: Int }\ntype S = < Named R >\ntype Root = { s: S }\n");
    Schema schema = base.withCodec(Codec.of(base.type("R").id(), Value.class, v -> {
      calls[0]++;
      return v;
    }, v -> v));
    SchemaType root = schema.type("Root");
    DecodeOptions one = new DecodeOptions(Limits.DEFAULT.withMaxDepth(1));
    Value v = Haus.parse("{ s: Named {} }");
    assertEquals(ErrorCode.NESTING_TOO_DEEP, code(() -> root.decode(v, one)));
    assertEquals(0, calls[0]);
    byte[] json = "{\"s\":{\"_tag\":\"Named\"}}".getBytes(StandardCharsets.UTF_8);
    assertEquals(ErrorCode.NESTING_TOO_DEEP, code(() -> root.fromJson(json, one)));
    assertEquals(0, calls[0]);
    // At maxDepth = 2 the same value is valid and the codec runs.
    DecodeOptions two = new DecodeOptions(Limits.DEFAULT.withMaxDepth(2));
    assertDoesNotThrow(() -> root.decode(v, two));
    assertEquals(1, calls[0]);
  }

  /** CVE-2026-18401 / 68494: 1-byte chunked streaming numbers respect maxTextLength and maxNumberLength. */
  @Test
  void chunkedStreamingNumbersRespectLimits() {
    Limits lim = Limits.DEFAULT.withMaxTextLength(32).withMaxNumberLength(10);
    int[] fed = {0};
    java.io.InputStream oneByteDigits = new java.io.InputStream() {
      @Override public int read() {
        if (fed[0] >= 500) {
          return -1;
        }
        fed[0]++;
        return '9';
      }
      @Override public int read(byte[] b, int off, int len) {
        int v = read();
        if (v < 0) {
          return -1;
        }
        b[off] = (byte) v;
        return 1;
      }
    };
    assertEquals(ErrorCode.TEXT_TOO_LONG, code(() -> {
      try (StreamReader r = new StreamReader(oneByteDigits, new StreamOptions(lim, false))) {
        while (r.hasNext()) {
          r.next();
        }
      }
    }));
    assertTrue(fed[0] <= 34, () -> "fed " + fed[0]);

    Limits numLim = Limits.DEFAULT.withMaxTextLength(1000).withMaxNumberLength(10);
    for (String text : new String[] {"99999999999,", "99999999999", "0xfffffffffff,"}) {
      byte[] bytes = text.getBytes(StandardCharsets.UTF_8);
      int[] pos = {0};
      java.io.InputStream oneByOne = new java.io.InputStream() {
        @Override public int read() { return pos[0] < bytes.length ? bytes[pos[0]++] & 0xff : -1; }
        @Override public int read(byte[] b, int off, int len) {
          int v = read();
          if (v < 0) {
            return -1;
          }
          b[off] = (byte) v;
          return 1;
        }
      };
      assertEquals(ErrorCode.NUMBER_TOO_LONG, code(() -> {
        try (StreamReader r = new StreamReader(oneByOne, new StreamOptions(numLim, false))) {
          while (r.hasNext()) {
            r.next();
          }
        }
      }), text);
    }
  }

  /** CVE-2026-89425 / CVE-2025-49128: huge invalid tokens keep error messages bounded and leak nothing inside Secret. */
  @Test
  void hugeInvalidTokenErrorIsBoundedAndRedacted() {
    String huge = "a".repeat(1_000_000);
    HausException dup = assertThrows(HausException.class, () -> Haus.parse("{ " + huge + ": 1, " + huge + ": 2 }"));
    assertEquals(ErrorCode.DUPLICATE_KEY, dup.code());
    assertTrue(dup.getMessage().length() < 512, () -> "len " + dup.getMessage().length());

    SchemaType root = Schema.parse("type R = { s: Secret Int }\n").type("R");
    Value bad = Haus.parse("{ s: SecretToken" + "x".repeat(100_000) + " }");
    HausException sec = assertThrows(HausException.class, () -> root.decode(bad));
    assertEquals(ErrorCode.INVALID_SECRET, sec.code());
    assertTrue(!sec.getMessage().contains("SecretToken") && sec.getMessage().length() < 512, sec.getMessage());
  }
}
