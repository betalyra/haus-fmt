package org.hausfmt;

import static org.junit.jupiter.api.Assertions.assertEquals;
import static org.junit.jupiter.api.Assertions.assertThrows;

import java.util.concurrent.atomic.AtomicReference;
import org.junit.jupiter.api.Test;

/**
 * Rules nested deep as text (spec/rules.md §7.7), on a thread with a small stack, 512 KiB, as
 * {@link SmallStackTest}; the build runs this class a second time interpreted ({@code -Xint}). The
 * reader has no depth limit of its own: text of any depth is read to its end, operator chains of
 * any length are one node, and loading reports {@code rule-too-large} for what is over the nesting
 * limit of 128, or an earlier error. Rules at the limit load and evaluate.
 */
class RuleDepthTest {
  private static final int STACK = 512 << 10;

  private static void inSmallStack(Runnable r) throws InterruptedException {
    AtomicReference<Throwable> failed = new AtomicReference<>();
    Thread t = new Thread(null, () -> {
      try {
        r.run();
      } catch (Throwable e) {
        failed.set(e);
      }
    }, "small-stack", STACK);
    t.start();
    t.join();
    if (failed.get() != null) {
      throw new AssertionError(failed.get());
    }
  }

  private static String rule(String where) {
    return "type T = closed < T String >\n  by \"test\"\n  where " + where + "\n  ok  T(\"a\")\n  bad T(\"b\")\n";
  }

  private static void loads(ErrorCode code, String text) {
    HausException e = assertThrows(HausException.class, () -> Schema.parse(text));
    assertEquals(code, e.code(), e.getMessage());
  }

  private static final String BROKEN = "\npattern broken \"a\"\n";

  @Test
  void deepTextIsReadToItsEnd() throws InterruptedException {
    inSmallStack(() -> {
      for (int depth : new int[] {2000, 100_000}) {
        String parens = "(".repeat(depth) + "1" + ")".repeat(depth);
        loads(ErrorCode.RULE_TOO_LARGE, rule("T(s): len(s) == " + parens));
        loads(ErrorCode.SCHEMA_SYNTAX, rule("T(s): len(s) == " + parens) + BROKEN);
        loads(ErrorCode.RULE_INVALID, "chars c = \"ab\"\n" + rule("T(s): len(s) == " + parens));
        String groups = "(".repeat(depth) + "\"a\"" + ")".repeat(depth);
        loads(ErrorCode.RULE_TOO_LARGE, rule("T(s): s is " + groups));
        loads(ErrorCode.SCHEMA_SYNTAX, rule("T(s): s is " + groups) + BROKEN);
        // Captures bound twice (a step before the size).
        loads(ErrorCode.RULE_INVALID, rule("T(s): s is " + "{c: ".repeat(depth) + "\"a\"" + "}".repeat(depth)));
        loads(ErrorCode.RULE_TOO_LARGE, rule("T(s): " + "not ".repeat(depth) + "len(s) > 0"));
        loads(ErrorCode.RULE_TOO_LARGE, rule("T(s): len(s) > " + "-(".repeat(depth) + "1" + ")".repeat(depth)));
        loads(ErrorCode.RULE_INVALID, rule("T(s): " + "not ".repeat(depth) + "len(s)"));
        loads(ErrorCode.RULE_INVALID, rule("T(" + "A(".repeat(depth) + "x" + ")".repeat(depth) + "): 1 == 1"));
        loads(ErrorCode.RULE_TOO_LARGE, "fn f(x) = " + parens.replace("1", "x") + "\n" + rule("T(s): f(len(s)) > 0"));
      }
      String chain = "len(s)" + "+1".repeat(20_000) + " > 0";
      loads(ErrorCode.RULE_TOO_LARGE, rule("T(s): " + chain));
      loads(ErrorCode.SCHEMA_SYNTAX, rule("T(s): " + chain) + BROKEN);
      loads(ErrorCode.RULE_TOO_LARGE, rule("T(s): " + "len(s) > 0 or ".repeat(20_000) + "len(s) > 0"));
    });
  }

  /** {@code fn f1(x) = x} and {@code fn fi(x) = f(i-1)(x)} up to {@code fn}: a call of {@code fn} is n levels deep. */
  private static String chain(int n) {
    StringBuilder b = new StringBuilder("fn f1(x) = x\n");
    for (int i = 2; i <= n; i++) {
      b.append("fn f").append(i).append("(x) = f").append(i - 1).append("(x)\n");
    }
    return b.toString();
  }

  @Test
  void longChainsOfDefinitions() throws InterruptedException {
    inSmallStack(() -> {
      // Each call is checked once per kinds of its arguments, with a stack of the checker's own.
      loads(ErrorCode.RULE_TOO_LARGE, chain(5000) + rule("T(s): f5000(len(s)) > 0"));
      loads(ErrorCode.RULE_INVALID, chain(5000) + rule("T(s): f5000(s) > 0"));
      StringBuilder pats = new StringBuilder("pattern p1 = \"a\"\n");
      for (int i = 2; i <= 5000; i++) {
        pats.append("pattern p").append(i).append(" = p").append(i - 1).append('\n');
      }
      loads(ErrorCode.RULE_TOO_LARGE, pats + rule("T(s): s is p1"));
    });
  }

  @Test
  void rulesAtTheLimitEvaluate() throws InterruptedException {
    inSmallStack(() -> {
      // f128(len(s)) is 129 levels; f127(len(s)) is 128.
      loads(ErrorCode.RULE_TOO_LARGE, chain(128) + rule("T(s): f128(len(s)) == 1"));
      Schema calls = Schema.parse(chain(127) + rule("T(s): f127(len(s)) == 1 otherwise \"one\""));
      calls.decode("T", Haus.parse("T(\"a\")"));
      assertEquals("one", assertThrows(HausException.class, () -> calls.decode("T", Haus.parse("T(\"ab\")"))).reason());
      // A pattern 128 levels deep: 127 groups around a capture.
      Schema groups = Schema.parse(rule("T(s): s is " + "(".repeat(127) + "{c: \"a\"*1..3}" + ")".repeat(127)
          + ", len(c) == 2 otherwise \"two\""));
      groups.decode("T", Haus.parse("T(\"aa\")"));
      assertEquals("two", assertThrows(HausException.class, () -> groups.decode("T", Haus.parse("T(\"aaa\")"))).reason());
      // Conditions 128 levels deep: nots, parentheses, unary minus.
      Schema nots = Schema.parse(rule("T(s): " + "not ".repeat(127) + "len(s) > 1"));
      nots.decode("T", Haus.parse("T(\"a\")"));
      Schema minus = Schema.parse(rule("T(s): len(s) > " + "-(".repeat(63) + "-1" + ")".repeat(63)));
      minus.decode("T", Haus.parse("T(\"ab\")"));
    });
  }
}
