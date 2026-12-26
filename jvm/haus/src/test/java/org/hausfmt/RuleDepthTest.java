package org.hausfmt;

import static org.junit.jupiter.api.Assertions.assertEquals;
import static org.junit.jupiter.api.Assertions.assertThrows;

import java.util.concurrent.atomic.AtomicReference;
import org.junit.jupiter.api.Test;

/**
 * Rules nested deep as text (spec/rules.md §7.6), on a thread with a small stack, 512 KiB, as
 * {@link SmallStackTest}; the build runs this class a second time interpreted ({@code -Xint}). What
 * nests more than 128 levels is {@code rule-too-large} where it is read; chains of operators and of
 * definitions have any length. Rules at the limit load and evaluate.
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
  void deepTextIsRefusedWhereItIsRead() throws InterruptedException {
    inSmallStack(() -> {
      for (int depth : new int[] {129, 100_000}) {
        String parens = "(".repeat(depth) + "1" + ")".repeat(depth);
        loads(ErrorCode.RULE_TOO_LARGE, rule("T(s): len(s) == " + parens));
        // Before a syntax error after it, and the errors of definitions.
        loads(ErrorCode.RULE_TOO_LARGE, rule("T(s): len(s) == " + parens) + BROKEN);
        loads(ErrorCode.RULE_TOO_LARGE, "chars c = \"ab\"\n" + rule("T(s): len(s) == " + parens));
        String groups = "(".repeat(depth) + "\"a\"" + ")".repeat(depth);
        loads(ErrorCode.RULE_TOO_LARGE, rule("T(s): s is " + groups));
        loads(ErrorCode.RULE_TOO_LARGE, rule("T(s): s is " + "{c: ".repeat(depth) + "\"a\"" + "}".repeat(depth)));
        loads(ErrorCode.RULE_TOO_LARGE, rule("T(s): " + "not ".repeat(depth) + "len(s) > 0"));
        loads(ErrorCode.RULE_TOO_LARGE, rule("T(s): len(s) > " + "-(".repeat(depth) + "1" + ")".repeat(depth)));
        loads(ErrorCode.RULE_TOO_LARGE, rule("T(" + "A(".repeat(depth) + "x" + ")".repeat(depth) + "): 1 == 1"));
        loads(ErrorCode.RULE_TOO_LARGE, "fn f(x) = " + parens.replace("1", "x") + "\n" + rule("T(s): f(len(s)) > 0"));
      }
      String chain = "len(s)" + "+1".repeat(20_000) + " > 0";
      loads(ErrorCode.RULE_TOO_LARGE, rule("T(s): " + chain));
      loads(ErrorCode.SCHEMA_SYNTAX, rule("T(s): " + chain) + BROKEN);
      loads(ErrorCode.RULE_TOO_LARGE, rule("T(s): " + "len(s) > 0 or ".repeat(20_000) + "len(s) > 0"));
    });
  }

  /** {@code fn f1(x) = x} and {@code fn fi(x) = f(i-1)(x)} up to {@code fn}. */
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
      only("a", Schema.parse(chain(20_000) + rule("T(s): f20000(len(s)) == 1 otherwise \"one\"")), "ab", "one");
      loads(ErrorCode.RULE_INVALID, chain(20_000) + rule("T(s): f20000(s) > 0"));
      StringBuilder pats = new StringBuilder("pattern p1 = \"a\"\n");
      for (int i = 2; i <= 20_000; i++) {
        pats.append("pattern p").append(i).append(" = p").append(i - 1).append('\n');
      }
      only("a", Schema.parse(pats + rule("T(s): s is p20000")), "b", "does not match");
    });
  }

  /** {@code T} accepts the one text, and rejects the other with {@code why}. */
  private static void only(String text, Schema s, String other, String why) {
    s.decode("T", Haus.parse("T(\"" + text + "\")"));
    assertEquals(why, assertThrows(HausException.class, () -> s.decode("T", Haus.parse("T(\"" + other + "\")"))).reason());
  }

  @Test
  void rulesAtTheLimitEvaluate() throws InterruptedException {
    inSmallStack(() -> {
      // A pattern 128 levels deep: 127 groups around a capture.
      only("aa", Schema.parse(rule("T(s): s is " + "(".repeat(127) + "{c: \"a\"*1..3}" + ")".repeat(127)
          + ", len(c) == 2 otherwise \"two\"")), "aaa", "two");
      // An expression 128 levels deep, 96 operations inside one another, and 64 of two levels each.
      only("a", Schema.parse(rule("T(s): " + "(".repeat(127) + "len(s) == 1" + ")".repeat(127) + " otherwise \"one\"")), "ab", "one");
      only("aa", Schema.parse(rule("T(s): " + "not ".repeat(94) + "len(s) > 1")), "a", "a condition does not hold");
      only("aa", Schema.parse(rule("T(s): len(s) > " + "-(".repeat(62) + "1" + ")".repeat(62))), "a", "a condition does not hold");
    });
  }
}
