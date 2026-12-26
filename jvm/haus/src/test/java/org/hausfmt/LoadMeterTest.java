package org.hausfmt;

import static org.junit.jupiter.api.Assertions.assertEquals;
import static org.junit.jupiter.api.Assertions.assertTrue;

import java.time.Duration;
import java.util.ArrayList;
import java.util.LinkedHashMap;
import java.util.List;
import java.util.Map;
import java.util.function.IntFunction;
import java.util.stream.Collectors;
import java.util.stream.IntStream;
import org.junit.jupiter.api.Assertions;
import org.junit.jupiter.api.Test;

/** The meter of loading (spec §14, "A meter for loading"), and what is written without an effect. */
class LoadMeterTest {
  private static String lines(int n, IntFunction<String> line) {
    return IntStream.range(0, n).mapToObj(line).collect(Collectors.joining());
  }

  private static String rule(String conditions) {
    return "type T = closed < T String > by \"t\" where T(s): " + conditions + " ok T(\"x\") bad T(\"y\")\n";
  }

  /** {@code n} positions that any of them may follow. */
  private static String oneOf(int n) {
    return "pattern p = (" + lines(n, i -> "\"" + (char) ('一' + i) + "\" | ") + "\"a\")*\n";
  }

  /** The code of the error that loading ends with, given {@code steps} for each character and each unit of the cost; or null. */
  private static ErrorCode load(String text, long steps) {
    try {
      SchemaLoader.alone(text, SchemaSyntax.parseFile(text), new LoadMeter(steps));
      return null;
    } catch (SchemaSyntax.Fail e) {
      return e.code;
    }
  }

  @Test
  void everyPartOfLoadingIsMetered() {
    Map<String, String> texts = new LinkedHashMap<>();
    texts.put("types", lines(20_000, i -> "type T" + i + " = { a: Int }\n"));
    texts.put("spreads", "type E = {}\ntype T = { " + "...E, ".repeat(70_000) + "}");
    texts.put("members copied", "type R = { " + lines(500, i -> "f" + i + ": Int, ") + "}\n"
        + lines(200, i -> "type T" + i + " = { ...R }\n"));
    texts.put("instances", "type G a = { " + lines(500, i -> "f" + i + ": a, ") + "}\n"
        + lines(100, i -> "type A" + i + " = {}\ntype B" + i + " = G A" + i + "\n"));
    texts.put("character sets", "chars c = " + "\"a\" | ".repeat(70_000) + "\"a\"\ntype T = Int");
    texts.put("copies of a pattern", "pattern p = (" + "\"\" ".repeat(500) + "\"a\")*200\ntype T = Int");
    texts.put("positions", oneOf(400) + "type T = Int");
    // Arguments that nothing needs.
    texts.put("an expression", "fn f(a) = 1 < 2\n" + rule("f(" + "1 + ".repeat(20_000) + "1)"));
    texts.put("calls", "fn f(a) = 1 < 2\nfn g(a) = a + 1\n" + rule("f(" + lines(5_000, i -> "g(" + i + ") + ") + "1)"));
    texts.put("examples", rule("s == \"x\"") + "  ok T(\"x\")\n".repeat(70_000));
    texts.forEach((name, text) -> {
      // Without any steps for the text and the cost, whichever part of loading takes the steps.
      assertEquals(ErrorCode.STEP_BUDGET, load(text, 0), name);
      assertEquals(null, load(text, LoadMeter.STEPS), name);
    });
  }

  /** The shapes with the most steps for their text and cost take less than half of what they may. */
  @Test
  void noSchemaThatLoadsExceedsTheMeter() {
    String empty = lines(95, i -> "{c" + i + ": \"" + (char) ('一' + 2 * i) + "\"?} \"" + (char) ('一' + 2 * i + 1) + "\"? ");
    String clauses = lines(20, i -> rule("s is " + empty).replace("T", "T" + i));
    // A set of many runs, read by one position in each of many patterns.
    String sets = "chars c = " + lines(2_000, i -> "\"" + (char) ('一' + 2 * i) + "\" | ") + "\"a\"\n"
        + lines(200, i -> "pattern p" + i + " = c\n");
    for (String text : new String[] {clauses, sets, oneOf(1_500), "pattern p = (\"a\" | \"b\")*1300 \"a\"\n"}) {
      assertEquals(null, load(text + "type U = Int", LoadMeter.STEPS / 2));
    }
  }

  /** The tags that edges cross are shared: written out, those of 95 captures that may be empty would be over a million. */
  @Test
  void sequencesOfTagsAreShared() throws Exception {
    LoadMeter meter = new LoadMeter(LoadMeter.STEPS);
    meter.allow(LoadCost.BUDGET);
    RuleExpansion x = new RuleExpansion(meter);
    List<int[]> sets = new ArrayList<>();
    for (int i = 0; i < 95; i++) {
      for (int k = 0; k < 2; k++) { // {c: "…"?} "…"?
        int start = x.end();
        x.set(sets.size());
        sets.add(new int[] {'一' + sets.size(), '一' + sets.size()});
        x.opt(start);
        if (k == 0) {
          x.tag(start);
        }
      }
    }
    x.seq(190, 0);
    int tags = x.automaton(sets, true).automaton().tags.tag().length;
    assertTrue(tags < 100_000, () -> tags + " tags");
  }

  @Test
  void whatHasNoEffectCostsItsText() {
    String instances = lines(10_000, i -> "type A" + i + " = {}\ntype B" + i + " = T A" + i + "\n");
    // Ten thousand instances that go through 60,000 spreads each would take minutes.
    Assertions.assertTimeoutPreemptively(Duration.ofSeconds(10), () -> {
      Schema.parse("type E = {}\ntype T a = { " + "...E, ".repeat(60_000) + "}\n" + instances);
      Schema.parse("type E = < >\ntype T a = < " + "| ...E ".repeat(60_000) + ">\n" + instances);
    });
    String big = "pattern big = (\"a\"*255)*4\n";
    Schema.parse(big + rule("s is {c: \"x\"} big*0 (big \"y\")*0"));
    // Over the budget, also beyond the numbers of 64 bits: refused before it is built.
    for (String pattern : new String[] {"(\"a\"*0..99999999999)*0", "(\"\"*99999999999999999999)*0", " big*0".repeat(100_000)}) {
      HausException e = Assertions.assertThrows(HausException.class, () -> Schema.parse(big + rule("s is \"x\" " + pattern)));
      assertEquals(ErrorCode.SCHEMA_TOO_LARGE, e.code());
    }
  }
}
