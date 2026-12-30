package org.hausfmt;

import static org.junit.jupiter.api.Assertions.assertTrue;
import static org.junit.jupiter.api.DynamicTest.dynamicTest;

import java.util.function.IntFunction;
import java.util.function.Supplier;
import java.util.stream.Collectors;
import java.util.stream.IntStream;
import java.util.stream.Stream;
import org.junit.jupiter.api.DynamicTest;
import org.junit.jupiter.api.TestFactory;

/**
 * The memory that values and schemas hold: the heap in use after a collection, less what was in use
 * before. The input text isn't counted, a copy of it that the result keeps is. The shapes are those
 * of fuzz/src/plain/worst-cells.ts.
 *
 * <p>The limits are at most twice what was measured. To measure again, run {@code ./gradlew
 * :haus:test --tests '*MemoryTest' -i}: each cell prints what it holds.
 */
class MemoryTest {
  private static final int CHARACTERS = 1_000_000;

  /**
   * A text of {@code piece}s in an array, and the most bytes for each of its characters, parsed or
   * decoded: decoding keeps the parsed value.
   */
  private record Data(String name, String schema, String piece, double most) {}

  private static final Data[] DATA = {
    new Data("ints", "type Root = Array Int\n", "1", 4),
    new Data("any", "type Root = Array Any\n", "1", 4),
    new Data("records", "type Root = Array { a: Int }\n", "{a:1}", 30),
    new Data("absent", "type Root = Array { " + join(1000, ", ", i -> "f" + i + "?: Int") + " }\n",
        "{}", 50),
    new Data("variants", "type Root = Array < A | B >\n", "A", 4),
    new Data("strings", "type Root = Array String\n", "\"a\"", 40),
    new Data("string", "type Root = Array String\n", "\"" + "a".repeat(CHARACTERS - 5) + "\"", 2),
    new Data("secrets", "type S = Secret (Secret (Secret (Secret Int)))\ntype Root = Array S\n", "1", 4),
    new Data("operations", "type T = closed < T Int32 >\n  by \"worst\"\n  where T(a): "
        + join(48, ", ", i -> "a + " + i + " < 1000") + "\n  ok T(1)\n  bad T(2000)\ntype Root = Array T\n", "T(1)", 25),
  };

  /**
   * A schema at about a quarter of the load budget, its cost (spec §14, in its compile report), and
   * the most bytes for each point of that. Patterns and calls that no value needs aren't held: their
   * limit, some 400 KB in all, leaves room for what the JVM itself allocates meanwhile.
   */
  private record Load(String name, String schema, int cost, double most) {}

  private static final Load[] LOAD = {
    new Load("load-spreads", "type R0 = { f0: Int }\n"
        + join(509, "", i -> "type R" + (i + 1) + " = { ...R" + i + ", f" + (i + 1) + ": Int }\n") + "type Root = R509\n", 4_202_432, 2),
    new Load("load-instances", "type G a = { " + join(1000, ", ", i -> "f" + i + ": a") + " }\n"
        + join(62, "", i -> "type A" + i + " = { x" + i + ": Int }\ntype U" + i + " = G A" + i + "\n")
        + "type Root = { " + join(62, ", ", i -> "u" + i + ": U" + i) + " }\n", 4_047_936, 2),
    new Load("load-ranges", "chars c = " + join(9000, " | ", i -> "\"" + (char) (0x4e00 + 2 * i) + "\"") + "\n"
        + join(14, "", k -> "pattern p" + k + " = "
            + join(30, " ", i -> "\"" + (char) (0x3000 + i) + "\"..\"" + Character.toString(0x9fff0 + i) + "\"") + " c\n")
        + "type Root = Int\n", 4_234_842, 0.1),
    new Load("load-calls", "fn f(x) = x" + " + 1".repeat(50) + "\nfn pick(a, b) = a\ntype Root = closed < T String >\n"
        + "  by \"worst\"\n  where T(s): pick(len(s), "
        + join(1000, " + ", i -> "f(" + i + ")") + ") < 9\n  ok T(\"a\")\n  bad T(\"" + "a".repeat(20) + "\")\n", 3_328_256, 0.1),
  };

  private static String join(int n, String by, IntFunction<String> piece) {
    return IntStream.range(0, n).mapToObj(piece).collect(Collectors.joining(by));
  }

  /** The bytes of the heap in use: the least after several collections. */
  private static long inUse() {
    Runtime r = Runtime.getRuntime();
    long least = Long.MAX_VALUE;
    for (int i = 0; i < 4; i++) {
      System.gc();
      least = Math.min(least, r.totalMemory() - r.freeMemory());
    }
    return least;
  }

  private static void check(String what, long bytes, int size, double most) {
    double each = (double) bytes / size;
    System.out.printf("%s: %.4f bytes, at most %s%n", what, each, most);
    assertTrue(each <= most, () -> String.format("%s holds %.4f bytes for each, at most %s", what, each, most));
  }

  @TestFactory
  Stream<DynamicTest> data() {
    return Stream.of(DATA).map(d -> dynamicTest(d.name, () -> {
      String text = "[" + (d.piece + ",").repeat((CHARACTERS - 2) / (d.piece.length() + 1)) + "]";
      SchemaType type = Schema.parse(d.schema).type("Root");
      type.decode(Haus.parse("[" + d.piece + "]")); // what is made once
      long before = inUse();
      Value value = Haus.parse(text);
      long parsed = inUse() - before;
      Decoded decoded = type.decode(value);
      value = null; // the decoded value may hold it
      long held = inUse() - before;
      assertTrue(decoded.reveal() instanceof Value.Array);
      check(d.name + " parsed", parsed, text.length(), d.most);
      check(d.name + " decoded", held, text.length(), d.most);
    }));
  }

  @TestFactory
  Stream<DynamicTest> schemas() {
    return Stream.of(LOAD).map(l -> dynamicTest(l.name, () -> {
      Schema.parse(l.schema); // what is made once
      long before = inUse();
      Schema schema = Schema.parse(l.schema);
      long held = inUse() - before;
      assertTrue(schema.type("Root") != null);
      check(l.name, held, l.cost, l.most);
    }));
  }
}
