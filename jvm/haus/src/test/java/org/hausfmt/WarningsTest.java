package org.hausfmt;

import static org.junit.jupiter.api.Assertions.assertEquals;

import java.util.List;
import java.util.Map;
import java.util.Set;
import java.util.stream.Collectors;
import java.util.stream.IntStream;
import org.junit.jupiter.api.Test;

/** The warnings about a schema's files (spec §14): which are kept, and where they are found. */
class WarningsTest {
  /** {@code n} types with an attribute that this version doesn't define, a warning each. */
  private static String since(String name, int n) {
    return IntStream.range(0, n).mapToObj(i -> "@since type " + name + i + " = Int\n").collect(Collectors.joining());
  }

  private static List<String> shown(List<HausException> warnings) {
    return warnings.stream().map(w -> w.line() + ":" + w.column() + " " + w.code()).toList();
  }

  @Test
  void eachFileHasItsOwn() {
    HausPackage acme = HausPackage.of("{ name: \"@acme/old\", version: \"1.0.0\" }", "@deprecated type Old = Int\ntype New = Old\n");
    Schema s = Schema.compile(Sources.of("main.schema.haus", Map.of(
        "main.schema.haus", "import ./a (A0)\nimport ./b (B)\ntype Root = { a: A0, @since b: B }\n",
        "a.schema.haus", "import @acme/old (Old)\n" + since("A", 1),
        "b.schema.haus", "import @acme/old (New)\ntype B = New\n")).withPackage(acme));
    assertEquals(List.of("3:22 unknown-attribute"), shown(s.warnings()));
    assertEquals(Set.of("./a", "@acme/old@1"), s.importedWarnings().keySet());
    assertEquals(List.of("2:1 unknown-attribute"), shown(s.importedWarnings().get("./a")));
    assertEquals(List.of("2:12 deprecated"), shown(s.importedWarnings().get("@acme/old@1")));
    assertEquals(0, s.warningsLeftOut());
  }

  @Test
  void theFirst200OfAllFilesAreKept() {
    Schema one = Schema.parse(since("T", 250));
    assertEquals(200, one.warnings().size());
    assertEquals(200, one.warnings().get(199).line());
    assertEquals(50, one.warningsLeftOut());

    Schema two = Schema.compile(Sources.of("main.schema.haus", Map.of(
        "main.schema.haus", "import ./a (A0)\n" + since("T", 150), "a.schema.haus", since("A", 150))));
    assertEquals(150, two.warnings().size());
    assertEquals(50, two.importedWarnings().get("./a").size());
    assertEquals(100, two.warningsLeftOut());
    // The warnings about codecs are the application's: they aren't counted.
    assertEquals(151, two.withCodec(Codec.of("./main#Gone", String.class, v -> "", s -> Value.variant(s))).warnings().size());
  }

  /** An alias of a type without a value has none either, but doesn't lead back to itself. */
  @Test
  void aTypeWithoutAValueLeadsBackToItself() {
    assertEquals(List.of("1:6 uninhabited-type", "3:6 uninhabited-type"), shown(Schema.parse("""
        type A = { a: A }
        type B = A
        type P a = { x: a, y: P a }
        type Q = P Int
        """).warnings()));
  }
}
