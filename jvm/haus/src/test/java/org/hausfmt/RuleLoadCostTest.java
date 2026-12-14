package org.hausfmt;

import static org.junit.jupiter.api.Assertions.assertDoesNotThrow;
import static org.junit.jupiter.api.Assertions.assertEquals;
import static org.junit.jupiter.api.Assertions.assertThrows;
import static org.junit.jupiter.api.Assertions.assertTrue;

import java.util.ArrayList;
import java.util.Collections;
import java.util.List;
import java.util.Map;
import java.util.stream.Collectors;
import java.util.stream.IntStream;
import org.junit.jupiter.api.Test;
import org.junit.jupiter.api.function.Executable;

/**
 * The load cost of a schema (spec/rules.md §7.8, §9.6; security round 2, D11 and D12): {@code N + P × (P + R)} per
 * use, one budget of 2^24 for every file a schema loads, and loading within it fast.
 */
class RuleLoadCostTest {
  private static final int BUDGET = 1 << 24;
  /** 1024 literal characters: 2054 nodes, each use costs 2054 + 1024 × 2048. */
  private static final String BIG = "pattern big = \"a\"*255 \"b\"*255 \"c\"*255 \"d\"*255 \"e\"*4\n";
  private static final int BIG_USE = 2_099_206;

  private static String typed(String name, List<String> conditions) {
    return "type " + name + " = closed < " + name + " String >\n  by \"t\"\n  where " + name + "(s): "
        + String.join(", ", conditions) + "\n  ok " + name + "(\"a\")\n  bad " + name + "(\"b\")\n";
  }

  /** A type whose clause uses {@code big} {@code uses} times (the definition of {@code big} is one more use). */
  private static String usesOfBig(String name, int uses) {
    return typed(name, Collections.nCopies(uses, "s is big"));
  }

  /** A type whose uses have no positions and cost {@code cost} together: {@code (""*255)*a ""*b} has 3 + 256a + b nodes. */
  private static String filler(int cost) {
    int whole = cost / 65_536;
    int rest = cost % 65_536;
    if (rest > 0 && rest < 3) {
      whole--;
      rest += 65_536;
    }
    List<String> uses = new ArrayList<>(Collections.nCopies(whole, "s is (\"\"*255)*255 \"\"*253"));
    if (rest > 0) {
      uses.add("s is (\"\"*255)*" + (rest - 3) / 256 + " \"\"*" + (rest - 3) % 256);
    }
    return typed("F", uses);
  }

  private static HausPackage pkg(String name, String schema) {
    return HausPackage.of("{ name: \"" + name + "\", version: \"1.0.0\" }", schema);
  }

  private static HausException fails(ErrorCode code, Executable e) {
    HausException x = assertThrows(HausException.class, e);
    assertEquals(code, x.code(), x.getMessage());
    return x;
  }

  @Test
  void theBudgetIsTheSchemasEveryFileTogether() {
    // Each file alone is under the budget (5 uses: its definition and 4 is); together they pass it.
    String codes = BIG + usesOfBig("Code", 4);
    assertDoesNotThrow(() -> Schema.parse(codes));
    HausPackage acme = pkg("@acme/codes", codes);
    HausPackage other = pkg("@acme/other", "import @acme/codes (Code)\ntype Other = { code: Code }");
    fails(ErrorCode.RULE_TOO_LARGE, () -> Schema.compile(
        Sources.of("import @acme/codes (Code)\n" + BIG + usesOfBig("Tag", 4)).withPackage(acme)));
    // 3 uses here and 5 in @acme/codes: 8, over.
    fails(ErrorCode.RULE_TOO_LARGE, () -> Schema.compile(Sources.of(
        "import @acme/codes (Code)\nimport @acme/other (Other)\n" + BIG + usesOfBig("Tag", 2)).withPackage(acme, other)));
    // 2 uses here and 5 there: 7, under: @acme/codes counts once, though two files import it.
    assertDoesNotThrow(() -> Schema.compile(Sources.of(
        "import @acme/codes (Code)\nimport @acme/other (Other)\n" + BIG + usesOfBig("Tag", 1)).withPackage(acme, other)));
    // Files of the application, the same.
    fails(ErrorCode.RULE_TOO_LARGE, () -> Schema.compile(Sources.of("main.schema.haus", Map.of(
        "main.schema.haus", "import ./codes (Code)\n" + BIG + usesOfBig("Tag", 4),
        "codes.schema.haus", codes))));
  }

  @Test
  void stdTimeAndStdUuidCountOnce() {
    String own = BIG + usesOfBig("Tag", 6); // 7 uses
    String text = own + filler(BUDGET - 7 * BIG_USE - 75_543);
    assertDoesNotThrow(() -> Schema.parse(text));
    assertDoesNotThrow(() -> Schema.parse("import std/time (Date)\n" + text)); // exactly 2^24
    String over = own + filler(BUDGET - 7 * BIG_USE - 75_543 + 1);
    assertDoesNotThrow(() -> Schema.parse(over));
    // std/time is counted at the file that imports it, before its own uses: the last of them passes the budget.
    fails(ErrorCode.RULE_TOO_LARGE, () -> Schema.parse("import std/time (Date)\n" + over));
    // A file checked before fills the budget to 1000 below it: std/uuid's use, or std/time in a package checked after
    // it, passes the budget, reported at the import.
    String full = own + filler(BUDGET - 7 * BIG_USE - 1000);
    HausException uuid = fails(ErrorCode.RULE_TOO_LARGE, () -> Schema.parse("import std/uuid (Uuid)\n" + full));
    assertEquals(1, uuid.line());
    assertTrue(uuid.reason().startsWith("std/uuid ("), uuid.reason());
    HausPackage dates = pkg("@acme/dates", "import std/time (Date)\ntype D = { d: Date }");
    HausException late = fails(ErrorCode.RULE_TOO_LARGE,
        () -> Schema.compile(Sources.of("import @acme/dates (D)\n" + full).withPackage(dates)));
    assertEquals(1, late.line());
    assertTrue(late.reason().startsWith("@acme/dates (1:1): std/time"), late.reason());
  }

  private static String ch(int c) {
    return new String(Character.toChars(0x20000 + c));
  }

  private static String grid(int k) {
    List<String> defs = new ArrayList<>();
    for (int i = 0; i < k; i++) {
      defs.add("chars a" + i + " = \"" + ch(i * k) + "\"..\"" + ch(i * k + k - 1) + "\"");
    }
    for (int j = 0; j < k; j++) {
      int col = j;
      defs.add("chars b" + j + " = " + IntStream.range(0, k).mapToObj(i -> "\"" + ch(i * k + col) + "\"")
          .collect(Collectors.joining(" | ")));
    }
    String a = IntStream.range(0, k).mapToObj(i -> "a" + i).collect(Collectors.joining(" | "));
    String b = IntStream.range(0, k).mapToObj(j -> "b" + j).collect(Collectors.joining(" | "));
    return String.join("\n", defs) + "\n" + typed("T", List.of("s is (" + a + ")* \"!\" | (" + b + ")* \"?\""));
  }

  private static String trie(int d, String z, String o) {
    String sub = d == 1 ? "" : " " + trie(d - 1, z, o);
    return "(" + z + sub + " | " + o + sub + ")";
  }

  private static String tries(int depth, int leaves) {
    String defs = "chars sig = \"a\"..\"d\"\nchars z1 = \"a\"..\"b\"\nchars o1 = \"c\"..\"d\"\n"
        + "chars z2 = \"a\" | \"c\"\nchars o2 = \"b\" | \"d\"\n";
    String xs = IntStream.range(0, leaves).mapToObj(m -> "\"e\" \"" + ch(m) + "\"").collect(Collectors.joining(" | "));
    String ys = IntStream.range(0, leaves).mapToObj(m -> "\"e\" \"" + ch(leaves + m) + "\"")
        .collect(Collectors.joining(" | "));
    return defs + typed("T", List.of("s is sig* " + trie(depth, "z1", "o1") + " (" + xs + ") | sig* "
        + trie(depth, "z2", "o2") + " (" + ys + ")"));
  }

  /**
   * The families of the D2 revision proposal: within the budget, each took seconds to minutes with the old methods
   * (an unmasked pair search, last × first at each sequence and star); now O(N + P² + P × R) row operations a use.
   */
  @Test
  void theAnalysisFamiliesLoadFast() {
    String alternatives = IntStream.range(0, 1024).mapToObj(i -> "\"" + ch(i) + "\"").collect(Collectors.joining(" | "));
    Map<String, String> families = Map.of(
        "grid", grid(100),
        "tries", tries(6, 96),
        "nested stars", typed("T", List.of("s is " + "(".repeat(127) + alternatives + ")*".repeat(127))),
        "empty chain", typed("T", List.of("s is (" + alternatives + ")" + " \"\"".repeat(30_000))),
        "node-heavy uses", typed("T", Collections.nCopies(256, "s is (\"\"*255)*255 \"\"*253")));
    for (Map.Entry<String, String> f : families.entrySet()) {
      long start = System.nanoTime();
      assertDoesNotThrow(() -> Schema.parse(f.getValue()), f.getKey());
      long ms = (System.nanoTime() - start) / 1_000_000;
      assertTrue(ms < 3000, f.getKey() + ": " + ms + " ms");
    }
    String readings = IntStream.rangeClosed(1, 31).mapToObj(i -> "({c" + i + ": \"\"} | \"\")")
        .collect(Collectors.joining(" "));
    long start = System.nanoTime();
    fails(ErrorCode.RULE_INVALID, () -> Schema.parse(typed("T", List.of("s is " + readings + " \"a\""))));
    assertTrue((System.nanoTime() - start) / 1_000_000 < 3000);
  }

  @Test
  void theMaskedSearchKeepsTheVerdicts() {
    for (String ambiguous : List.of("s is (\"a\" | \"a\") \"b\"", "s is \"a\"* (\"a\" \"b\" | \"b\")",
        "s is (\"ab\" | \"a\") (\"c\" | \"bc\")", "s is (\"x\" | \"y\")* \"!\" (\"z\" | \"z\")",
        "s is ((\"a\")*)* (\"\" | {c: \"\"})")) {
      fails(ErrorCode.RULE_INVALID, () -> Schema.parse(typed("T", List.of(ambiguous))));
    }
    for (String unambiguous : List.of("s is (\"a\" | \"b\")* \"c\" (\"a\" | \"b\")*",
        "s is ((\"a\")*)* \"b\" | \"a\"* \"c\"")) {
      assertDoesNotThrow(() -> Schema.parse(typed("T", List.of(unambiguous))), unambiguous);
    }
    fails(ErrorCode.RULE_INVALID, () -> Schema.parse(grid(20).replace("\"!\"", "\"!\" (\"z\" | \"z\")")));
  }
}
