package org.hausfmt;

import static org.junit.jupiter.api.Assertions.assertEquals;
import static org.junit.jupiter.api.Assertions.assertTrue;
import static org.junit.jupiter.api.Assertions.fail;
import static org.junit.jupiter.api.DynamicTest.dynamicTest;

import java.io.ByteArrayInputStream;
import java.io.InputStream;
import java.nio.charset.StandardCharsets;
import java.util.ArrayList;
import java.util.List;
import java.util.function.Consumer;
import java.util.function.IntFunction;
import java.util.stream.Stream;
import org.junit.jupiter.api.DynamicTest;
import org.junit.jupiter.api.TestFactory;

/**
 * Reading, writing and comparing take time linear in the text however deep it is nested (spec §7,
 * §9.8): the same payload takes about as long inside 200 levels as inside one or three. An
 * operation that copies the rest of the value, or of the text, at each level takes many times as
 * long, and only here: a document of ordinary depth hides it, and nesting without a payload
 * (LinearTest) has nothing to copy.
 */
class DeepPayloadTest {
  /**
   * How many times longer the deep value may take. The levels themselves cost a little; copying the
   * payload in each gives 15 and more.
   */
  private static final double RATIO = 8;

  /** How many times the two are timed; the best of each counts. */
  private static final int TRIES = 12;

  /**
   * The least time that counts for the shallow value, in nanoseconds: an operation that shares its
   * parts takes a few microseconds.
   */
  private static final long FLOOR = 100_000;

  private static final Schema SCHEMA = Schema.parse(
      "type Nested = < L (Array Nested) | R { a: Nested } | Ones (Array Int) | Lines (Array String) >\ntype Raw = Any");

  private static final String ONES = "[" + "1,".repeat(100_000) + "1]";

  /**
   * Long lines, so that the indentation of 200 levels is little beside them. Copying their text
   * costs more than reading it, as for ones copying the items does.
   */
  private static final String LINES = "[" + ("\"" + "x".repeat(10_000) + "\",").repeat(100) + "\"\"]";

  /** A payload inside levels of records, arrays and variants: open is repeated once, or deep times. */
  private record Nesting(String name, String open, String close, int deep, String payload, SchemaType type) {
    byte[] text(int levels) {
      return (open.repeat(levels) + payload + close.repeat(levels)).getBytes(StandardCharsets.UTF_8);
    }

    /** The text with a comment at every level and in the payload. */
    byte[] commented(int levels) {
      String opened = (open.stripTrailing() + " // level\n").repeat(levels);
      return (opened + payload.replaceFirst("\\[", "[ // first\n") + close.repeat(levels)).getBytes(StandardCharsets.UTF_8);
    }

    Value value(int levels) {
      return Haus.parse(text(levels));
    }

    boolean isJson() {
      return payload.startsWith("[");
    }

    /** work on make(deep) takes at most RATIO times what it takes on make(1). */
    <T> DynamicTest test(String what, IntFunction<T> make, Consumer<T> work) {
      return dynamicTest(name + ", " + what, () -> {
        T shallow = make.apply(1);
        T nested = make.apply(deep);
        for (int i = 0; i < 3; i++) { // warm up
          work.accept(shallow);
          work.accept(nested);
        }
        long few = Long.MAX_VALUE;
        long many = Long.MAX_VALUE;
        double ratio = 0;
        for (int i = 0; i < TRIES; i++) {
          few = Math.min(few, nanos(work, shallow));
          many = Math.min(many, nanos(work, nested));
          ratio = (double) many / Math.max(few, FLOOR);
          if (i > 0 && ratio < RATIO) {
            return;
          }
        }
        fail(String.format("at 200 levels it takes %.1f times as long (%d µs, %d µs)", ratio, few / 1000, many / 1000));
      });
    }
  }

  private static <T> long nanos(Consumer<T> work, T input) {
    long start = System.nanoTime();
    work.accept(input);
    return System.nanoTime() - start;
  }

  /** Gives a text a few bytes at a time. */
  private static InputStream inChunks(byte[] text) {
    return new ByteArrayInputStream(text) {
      @Override
      public synchronized int read(byte[] b, int off, int len) {
        return super.read(b, off, Math.min(len, 64));
      }
    };
  }

  @TestFactory
  Stream<DynamicTest> depthCostsNothingPerByte() {
    SchemaType raw = SCHEMA.type("Raw");
    SchemaType nested = SCHEMA.type("Nested");
    return Stream.of(
        new Nesting("ones in arrays", "[", "]", 199, ONES, raw),
        new Nesting("lines in arrays", "[", "]", 199, LINES, raw),
        new Nesting("ones in records", "{\"a\": ", "}", 199, ONES, raw),
        new Nesting("ones in all kinds", "L([R { a: ", " }])", 66, "Ones(" + ONES + ")", nested),
        new Nesting("lines in all kinds", "L([R { a: ", " }])", 66, "Lines(" + LINES + ")", nested))
        .flatMap(n -> tests(n).stream());
  }

  private static List<DynamicTest> tests(Nesting n) {
    SchemaType type = n.type();
    List<DynamicTest> tests = new ArrayList<>();
    tests.add(n.test("parse", n::text, text -> Haus.parse(text)));
    tests.add(n.test("stream", levels -> (new String(n.text(levels), StandardCharsets.UTF_8) + ",").getBytes(StandardCharsets.UTF_8),
        text -> assertEquals(1, new StreamReader(inChunks(text)).stream().count())));
    for (Layout layout : Layout.values()) {
      if (layout == Layout.PRETTY && n.payload().contains("1,1")) {
        continue; // the indentation of 200 levels before each one is most of the text
      }
      FormatOptions options = FormatOptions.of(layout);
      tests.add(n.test("format " + layout, n::commented, text -> Haus.format(text, options)));
      tests.add(n.test("write " + layout, n::value, v -> Haus.write(v, options)));
    }
    tests.add(n.test("canonical", n::value, Haus::canonical));
    tests.add(n.test("hash", n::value, Haus::hash));
    // Two values of the same content: one compared with itself may be equal at once.
    IntFunction<List<Value>> pair = levels -> List.of(n.value(levels), n.value(levels));
    tests.add(n.test("equals", pair, two -> assertTrue(two.get(0).equals(two.get(1)))));
    tests.add(n.test("compare", pair, two -> assertEquals(0, Haus.compare(two.get(0), two.get(1)))));
    tests.add(n.test("write self-describing JSON", n::value, HausJson::toHausJson));
    tests.add(n.test("read self-describing JSON", levels -> HausJson.toHausJson(n.value(levels)), HausJson::fromHausJson));
    if (n.isJson()) {
      tests.add(n.test("import JSON", levels -> new String(n.text(levels), StandardCharsets.UTF_8), HausJson::importJson));
    }
    tests.add(n.test("decode", n::value, type::decode));
    tests.add(n.test("encode", n::value, type::encode));
    tests.add(n.test("write JSON", n::value, type::toJson));
    tests.add(n.test("read JSON", levels -> type.toJson(n.value(levels)), type::fromJson));
    return tests;
  }
}
