package org.hausfmt;

import static org.junit.jupiter.api.Assertions.assertEquals;

import java.io.IOException;
import java.nio.file.Files;
import java.nio.file.Path;
import java.util.List;
import java.util.Map;
import org.junit.jupiter.api.Test;

/**
 * The compile report (test-suite/rules/formats.md, Appendix B), and the tables of the spec that it gives. As a
 * program, {@code CompileReportTest FILE…} prints the report of each file's text after a line {@code
 * == FILE}, for comparing implementations.
 */
class CompileReportTest {
  public static void main(String[] files) throws IOException {
    for (String f : files) {
      System.out.println("== " + f);
      report(Sources.of(Files.readAllBytes(Path.of(f)))).forEach(System.out::println);
    }
  }

  private static List<String> report(Sources sources) {
    try {
      return Schema.compile(sources).compileReport();
    } catch (HausException e) {
      return List.of("error " + e.code().code());
    }
  }

  @Test
  void ofStdUuid() {
    assertEquals(List.of(
        "argument ./schema#Uuid Uuid $[0] 2",
        "cost 5408 52 3744",
        "type ./schema#Uuid 3 1",
        "use ./schema#Uuid 0 46 36 68 1"), report(Sources.of(StdModules.text("uuid"))));
  }

  /** The costs of the official schemas (spec/rules.md §7.3). */
  @Test
  void ofTheOfficialSchemas() {
    Map.of(
        StdModules.text("time"), "cost 125160 1584 74472",
        Suite.text(Suite.root().resolve("extensions/money/schema.haus")), "cost 306 9 18",
        Suite.text(Suite.root().resolve("extensions/geo/schema.haus")), "cost 608 19 0",
        Suite.text(Suite.root().resolve("extensions/net/schema.haus")), "cost 1866329 3960 1739609")
        .forEach((text, cost) -> assertEquals(cost,
            report(Sources.of(text)).stream().filter(l -> l.startsWith("cost ")).findFirst().orElse(null)));
  }

  @Test
  void ofFilesAndNestedBinders() {
    Schema s = Schema.compile(Sources.of("main.schema.haus", Map.of(
        "main.schema.haus", """
            import ./inner (In)
            type Out = closed < Out Int (In) | None >
              by "test"
              where Out(_, In(s)): len(s) > 1
              where None: 1 < 2
              ok Out(1, In("ab"))
              bad Out(1, In("a"))
            """,
        "inner.schema.haus", """
            pattern p = {n: digit*2 in 1..12} where n > 1 + 1
            type In = closed < In String >
              by "test"
              where In(s): s is p | lower*, s in {"a", "b"}
              ok In("ab")
              bad In("1")
            """)));
    assertEquals(List.of(
        "argument ./inner#In In $[0] 4",
        "argument ./main#Out Out $[1][0] 5",
        "cost 1466 45 26",
        "type ./inner#In 3 8",
        "type ./main#Out 5 3",
        "use ./inner#In 0 7 3 3 1",
        "use ./inner#p 0 4 2 2 1"), s.compileReport());
  }
}
