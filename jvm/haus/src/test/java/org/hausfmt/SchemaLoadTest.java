package org.hausfmt;

import static org.junit.jupiter.api.Assertions.assertEquals;
import static org.junit.jupiter.api.Assertions.assertNull;
import static org.junit.jupiter.api.Assertions.assertThrows;

import java.util.Map;
import java.util.concurrent.atomic.AtomicReference;
import java.util.function.IntFunction;
import java.util.stream.Collectors;
import java.util.stream.IntStream;
import org.junit.jupiter.api.Test;

/** Loading schemas of many definitions, and of generic types (spec §14, "The compiled schema and its cost"). */
class SchemaLoadTest {
  private static String lines(int from, int to, IntFunction<String> line) {
    return IntStream.range(from, to).mapToObj(i -> line.apply(i) + "\n").collect(Collectors.joining());
  }

  private static void loads(String text, ErrorCode want) {
    if (want == null) {
      Schema.parse(text);
    } else {
      HausException e = assertThrows(HausException.class, () -> Schema.parse(text));
      assertEquals(want, e.code(), e.getMessage());
    }
  }

  /** References between definitions take no stack: loaded and used on a thread with 512 KiB. */
  @Test
  void chainsOfDefinitions() throws InterruptedException {
    int n = 20_000;
    Map<String, String> chains = Map.of(
        "aliases", "type A0 = Int\n" + lines(1, n, i -> "type A" + i + " = A" + (i - 1)) + "type Root = { a: A" + (n - 1) + " }",
        "aliases, the first on top", "type Root = { a: A0 }\n" + lines(0, n, i -> "type A" + i + " = A" + (i + 1)) + "type A" + n + " = Int",
        "records", "type R0 = { a: Int }\n" + lines(1, n, i -> "type R" + i + " = { r: R" + (i - 1) + " }") + "type Root = R0",
        "generic aliases", "type G0 a = { a: a }\n" + lines(1, n, i -> "type G" + i + " a = G" + (i - 1) + " a") + "type Root = G" + (n - 1) + " Int",
        "spreads", "type S0 = { a: Int }\n" + lines(1, n, i -> "type S" + i + " = { ...S" + (i - 1) + " }") + "type Root = S" + (n - 1));
    AtomicReference<Throwable> failed = new AtomicReference<>();
    Thread t = new Thread(null, () -> chains.forEach((name, text) -> {
      Schema s = Schema.parse(text);
      s.decode("Root", Haus.parse("{ a: 1 }"));
      assertEquals(ErrorCode.TYPE_MISMATCH,
          assertThrows(HausException.class, () -> s.decode("Root", Haus.parse("{ a: \"1\" }")), name).code());
    }), "small-stack", 512 << 10);
    t.setUncaughtExceptionHandler((thread, e) -> failed.set(e));
    t.start();
    t.join();
    assertNull(failed.get());
  }

  /** A parameter means the same after a record or variant argument that holds it. */
  @Test
  void aParameterAfterAnArgumentThatHoldsIt() {
    Schema s = Schema.parse("""
        type L b = { v: b }
        type P a c = { x: L { y: a, w: c }, z: a, u: L (< T a | N >), q: c }
        type Root = { i: P Int String, s: P String Int }
        """);
    String i = "{ x: { v: { y: 1, w: \"a\" } }, z: 2, u: { v: T(3) }, q: \"b\" }";
    String t = "{ x: { v: { y: \"a\", w: 1 } }, z: \"b\", u: { v: T(\"c\") }, q: 2 }";
    s.decode("Root", Haus.parse("{ i: " + i + ", s: " + t + " }"));
    for (String[] wrong : new String[][] {{"y: 1", "y: \"1\"", "$.i.x.v.y"}, {"z: 2", "z: \"2\"", "$.i.z"}, {"T(3)", "T(\"3\")", "$.i.u.v[0]"},
        {"q: \"b\"", "q: 4", "$.i.q"}}) {
      HausException e = assertThrows(HausException.class,
          () -> s.decode("Root", Haus.parse("{ i: " + i.replace(wrong[0], wrong[1]) + ", s: " + t + " }")));
      assertEquals(wrong[2], e.path());
    }
  }

  /** At most 128 Secrets directly around one another, also where generic types double them at each name. */
  @Test
  void secretsAroundSecrets() {
    String doubled = "type S0 a = Secret a\n" + lines(1, 60, i -> "type S" + i + " a = S" + (i - 1) + " (S" + (i - 1) + " a)");
    loads(doubled, null); // not in a generic definition by itself
    loads(doubled + "type R = S7 Int", null);
    loads(doubled + "type R = S7 (Secret Int)", ErrorCode.TYPE_TOO_DEEP);
    loads(doubled + "type R = S59 Int", ErrorCode.TYPE_TOO_DEEP);
    loads(doubled + "type R = S7 (Array (S7 Int))", null); // an element between them starts the count again
  }

  /** The cost is checked before anything is copied (spec §14, "The load cost"). */
  @Test
  void theBudgetIsCheckedBeforeTheWork() {
    IntFunction<String> spreads = n -> "type R0 = { f0: Int }\n"
        + lines(1, n + 1, i -> "type R" + i + " = { ...R" + (i - 1) + ", f" + i + ": Int }");
    loads(spreads.apply(1020), null);
    loads(spreads.apply(1021), ErrorCode.SCHEMA_TOO_LARGE);
    loads(spreads.apply(20_000), ErrorCode.SCHEMA_TOO_LARGE);
    // Instances that double at each name.
    loads("type T0 a = { x: a }\n" + lines(1, 60, i -> "type T" + i + " a = { l: T" + (i - 1) + " (Array a), r: T" + (i - 1) + " (Map a) }")
        + "type R = T59 Int", ErrorCode.SCHEMA_TOO_LARGE);
  }
}
