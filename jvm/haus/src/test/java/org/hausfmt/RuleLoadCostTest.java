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
 * The load cost of the rules of a schema (spec §14, spec/rules.md §7.3, §9.6): {@code 32 × N + P × (P + R)} for
 * each use of a pattern, one budget of 2^24 for every file a schema loads, and loading within it fast.
 */
class RuleLoadCostTest {
  /** 1024 literal characters: 2054 nodes, each use costs 32 × 2054 + 1024 × 2048. */
  private static final String BIG = "pattern big = \"a\"*255 \"b\"*255 \"c\"*255 \"d\"*255 \"e\"*4\n";
  private static final int BIG_USE = 2_162_880;

  private static String typed(String name, List<String> conditions) {
    return "type " + name + " = closed < " + name + " String >\n  by \"t\"\n  where " + name + "(s): "
        + String.join(", ", conditions) + "\n  ok " + name + "(\"a\")\n  bad " + name + "(\"b\")\n";
  }

  /** A type whose clause uses {@code big} {@code uses} times (the definition of {@code big} is one more use). */
  private static String usesOfBig(String name, int uses) {
    return typed(name, Collections.nCopies(uses, "s is big"));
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
    fails(ErrorCode.SCHEMA_TOO_LARGE, () -> Schema.compile(
        Sources.of("import @acme/codes (Code)\n" + BIG + usesOfBig("Tag", 4)).withPackage(acme)));
    // 3 uses here and 5 in @acme/codes: 8, over.
    fails(ErrorCode.SCHEMA_TOO_LARGE, () -> Schema.compile(Sources.of(
        "import @acme/codes (Code)\nimport @acme/other (Other)\n" + BIG + usesOfBig("Tag", 2)).withPackage(acme, other)));
    // 2 uses here and 5 there: 7, under: @acme/codes counts once, though two files import it.
    assertDoesNotThrow(() -> Schema.compile(Sources.of(
        "import @acme/codes (Code)\nimport @acme/other (Other)\n" + BIG + usesOfBig("Tag", 1)).withPackage(acme, other)));
    // Files of the application, the same.
    fails(ErrorCode.SCHEMA_TOO_LARGE, () -> Schema.compile(Sources.of("main.schema.haus", Map.of(
        "main.schema.haus", "import ./codes (Code)\n" + BIG + usesOfBig("Tag", 4),
        "codes.schema.haus", codes))));
  }

  @Test
  void theStandardModulesCountNothing() {
    // The type's variant, case and String, and an entry for each `is`, beside the uses, the definition one of them.
    String cost = "cost " + (7 * BIG_USE + 32 * (3 + 6)) + " " + (7 * 2054 + 3 + 6) + " " + 7 * 1024 * 2048;
    String text = BIG + usesOfBig("Tag", 6);
    assertTrue(Schema.parse(text).compileReport().contains(cost));
    assertTrue(Schema.parse("import std/time (Date)\nimport std/uuid (Uuid)\n" + text).compileReport().contains(cost));
    fails(ErrorCode.SCHEMA_TOO_LARGE, () -> Schema.parse(BIG + usesOfBig("Tag", 7)));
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

  /** Patterns that an unmasked pair search, or last × first at each sequence and star, takes seconds to minutes for. */
  @Test
  void theAnalysisFamiliesLoadFast() {
    String alternatives = IntStream.range(0, 1024).mapToObj(i -> "\"" + ch(i) + "\"").collect(Collectors.joining(" | "));
    Map<String, String> families = Map.of(
        "nested stars", typed("T", List.of("s is " + "(".repeat(127) + alternatives + ")*".repeat(127))),
        "empty chain", typed("T", List.of("s is (" + alternatives + ")" + " \"\"".repeat(30_000))),
        "node-heavy uses", typed("T", Collections.nCopies(7, "s is (\"\"*255)*255 \"\"*253")));
    for (Map.Entry<String, String> f : families.entrySet()) {
      long start = System.nanoTime();
      assertDoesNotThrow(() -> Schema.parse(f.getValue()), f.getKey());
      long ms = (System.nanoTime() - start) / 1_000_000;
      assertTrue(ms < 3000, f.getKey() + ": " + ms + " ms");
    }
    String readings = IntStream.rangeClosed(1, 31).mapToObj(i -> "({c" + i + ": \"\"} | \"\")")
        .collect(Collectors.joining(" "));
    long start = System.nanoTime();
    // Their width is known once they are found unambiguous.
    fails(ErrorCode.RULE_TOO_LARGE, () -> Schema.parse(grid(100)));
    fails(ErrorCode.RULE_TOO_LARGE, () -> Schema.parse(tries(6, 96)));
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

  /** The messages say what costs too much, and what cost the most before it. */
  @Test
  void theMessagesNameWhatCostsTooMuch() {
    String wide = "chars c = \"a\" | \"b\"\n";
    String inner = "type In = closed < In String >\n  by \"t\"\n  where In(s): s is c* \"a\" c*20\n  ok In(\"\")\n  bad In(\"\")\n";
    String outer = "type T = closed < Of In >\n  by \"t\"\n  where Of(In(s)): s is c* \"a\" c*20\n  ok Of(In(\"\"))\n  bad Of(In(\"\"))\n";
    String captures = IntStream.range(0, 32).mapToObj(i -> "{c" + i + ": \"A\"}").collect(Collectors.joining(" "));
    String records = "type R0 = { f0: Int }\n" + IntStream.rangeClosed(1, 1021)
        .mapToObj(i -> "type R" + i + " = { ...R" + (i - 1) + ", f" + i + ": Int }").collect(Collectors.joining("\n"));
    String instances = "type B = { " + IntStream.range(0, 1000).mapToObj(i -> "b" + i + ": Int").collect(Collectors.joining(", "))
        + " }\ntype G a = { ...B, x: a }\n" + IntStream.range(0, 600).mapToObj(i -> "type A" + i + " = {}\ntype U" + i + " = G A" + i)
        .collect(Collectors.joining("\n"));
    says(ErrorCode.RULE_TOO_LARGE,
        "the clause of T takes more than 96 operations for one value (rules.md §7.4)",
        typed("T", List.of("len(s)" + " + 1".repeat(95) + " > 0")));
    says(ErrorCode.RULE_TOO_LARGE,
        "the tag clause of T takes more than 32 operations for one value (rules.md §7.4)",
        typed("T", List.of("len(s) > 0")).replace("  where", "  where tag is " + captures + "\n  where"));
    says(ErrorCode.RULE_TOO_LARGE,
        "the tag clause of T takes 66 steps for each character of the tag, at most 64 (rules.md §7.5)",
        "type T = < >\n  by \"t\"\n  where tag is upper* \"A\" upper*31\n  ok T\n  bad U");
    says(ErrorCode.RULE_TOO_LARGE,
        "the clause of T takes 66 steps"
        + " for each character of an argument, at most 64 (rules.md §7.5)",
        wide + typed("T", List.of("s is c* \"a\" c*31")));
    says(ErrorCode.RULE_TOO_LARGE,
        "the clause of Of and those of the types inside take 88 steps"
        + " for each character of an argument, at most 64 (rules.md §7.5)",
        wide + inner + outer);
    says(ErrorCode.SCHEMA_TOO_LARGE,
        "the schema costs too much to load: 17,303,360 with Tag"
        + ", at most 16,777,216 (spec §14). The dearest so far: big (2,162,880)",
        BIG + usesOfBig("Tag", 7));
    says(ErrorCode.SCHEMA_TOO_LARGE,
        "the schema costs too much to load: 16,793,504 with R1021"
        + ", at most 16,777,216 (spec §14). The dearest so far: R1020 (32,736), R1019 (32,704), R1018 (32,672)",
        records);
    says(ErrorCode.SCHEMA_TOO_LARGE,
        "the schema costs too much to load: 16,779,456 with G"
        + ", at most 16,777,216 (spec §14). The dearest so far: B (64,032), U0 (64), U1 (64)",
        instances);
    says(ErrorCode.SCHEMA_TOO_LARGE,
        "the schema costs too much to load: 18,923,584 with T, at most 16,777,216 (spec §14)",
        typed("T", List.of("s is (\"a\"*255)*12")));
  }

  private static void says(ErrorCode code, String message, String schema) {
    HausException e = fails(code, () -> Schema.parse(schema));
    assertEquals(message, e.reason());
  }
}
