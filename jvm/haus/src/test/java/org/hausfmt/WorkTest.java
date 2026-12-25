package org.hausfmt;

import static org.junit.jupiter.api.Assertions.assertEquals;
import static org.junit.jupiter.api.Assertions.assertNotNull;
import static org.junit.jupiter.api.Assertions.assertThrows;
import static org.junit.jupiter.api.Assertions.assertTrue;

import java.io.IOException;
import java.io.InputStream;
import java.lang.management.ManagementFactory;
import java.util.Collections;
import java.util.Iterator;
import java.util.concurrent.atomic.AtomicInteger;
import org.junit.jupiter.api.Test;

/** What decoding, reading and writing don't do: hold memory that grows with the input, or look at a value again. */
class WorkTest {
  /** The bytes that {@code work} allocates on this thread. */
  private static long allocated(Runnable work) {
    com.sun.management.ThreadMXBean threads = (com.sun.management.ThreadMXBean) ManagementFactory.getThreadMXBean();
    long before = threads.getThreadAllocatedBytes(Thread.currentThread().getId());
    work.run();
    return threads.getThreadAllocatedBytes(Thread.currentThread().getId()) - before;
  }

  /** A program of its own, with a small heap: it matches a long text with a pattern of 20 captures of which many paths are live. */
  static final class ManyLiveCaptures {
    public static void main(String[] args) {
      StringBuilder p = new StringBuilder("{c0: c*} \"a\"");
      for (int i = 1; i < 20; i++) {
        p.append(" {c").append(i).append(": c}");
      }
      TypeRule rule = Schema.parse("chars c = \"a\" | \"b\"\ntype T = closed < T String >\n  by \"x\"\n  where T(s): s is " + p
          + "\n  ok T(\"a\")\n  bad T(\"a\")\n").type("T").typ().inst.typeRule;
      String why = rule.check(new Value.Variant("T", new Value[] {new Value.Text("ab".repeat(4_000_000))}));
      System.out.println(why == null ? "matches" : why);
    }
  }

  /** The matcher holds no memory for each character: 8 M characters in a heap of 48 MB (spec/rules.md §7.5). */
  @Test
  void manyLiveCaptures() throws Exception {
    Process run = new ProcessBuilder(ProcessHandle.current().info().command().orElseThrow(), "-Xmx48m",
        "-cp", System.getProperty("java.class.path"), ManyLiveCaptures.class.getName()).redirectErrorStream(true).start();
    String out = new String(run.getInputStream().readAllBytes(), java.nio.charset.StandardCharsets.UTF_8);
    assertEquals(0, run.waitFor(), out);
    assertTrue(out.contains("matches"), out);
  }

  /** The rules and codecs around a value see it decoded: it isn't decoded again for each of them. */
  @Test
  void aValueIsDecodedOnceForAllTheRulesAroundIt() {
    StringBuilder s = new StringBuilder("type L0 = closed < L0 Int >\n");
    StringBuilder v = new StringBuilder("L0(1)");
    for (int i = 1; i <= 50; i++) {
      String inside = "L" + i + "(" + v + ", ";
      s.append("type L").append(i).append(" = closed < L").append(i).append(" L").append(i - 1).append(" String >\n  by \"x\"\n  where L")
          .append(i).append("(_, t): len(t) > 0\n  ok ").append(inside).append("\"a\")\n  bad ").append(inside).append("\"\")\n");
      v = new StringBuilder(inside).append("\"a\")");
    }
    AtomicInteger decoded = new AtomicInteger();
    Schema plain = Schema.parse(s.toString());
    Schema counting = plain.withCodec(Codec.of(plain.type("L0").id(), Value.class, x -> {
      decoded.incrementAndGet();
      return x;
    }, x -> x));
    Value value = Haus.parse(v.toString());
    assertEquals(value, counting.type("L50").decode(value).value());
    assertEquals(1, decoded.get());
    Value wrong = Haus.parse(v.toString().replace("L0(1), \"a\"", "L0(1), \"\""));
    HausException e = assertThrows(HausException.class, () -> plain.type("L50").decode(wrong));
    assertEquals(ErrorCode.RULE_REJECTED, e.code());
    assertEquals("$" + "[0]".repeat(49), e.path());
  }

  /** An input of any length that gives {@code unit} again and again. */
  private static final class Endless extends InputStream {
    private final byte[] unit;
    private long left;
    private int at;

    Endless(String unit, long length) {
      this.unit = unit.getBytes(java.nio.charset.StandardCharsets.UTF_8);
      this.left = length;
    }

    @Override
    public int read() {
      if (left == 0) {
        return -1;
      }
      left--;
      at = at == unit.length ? 0 : at;
      return unit[at++] & 0xFF;
    }
  }

  /** A stream longer than the text limit is read in the memory of its longest value; one value over the limit isn't held. */
  @Test
  void streamsInBoundedMemory() throws IOException {
    Limits limits = Limits.DEFAULT.withMaxTextLength(1000);
    String item = "{ a: \"" + "é".repeat(300) + "\" },\n";
    int length = item.getBytes(java.nio.charset.StandardCharsets.UTF_8).length;
    try (StreamReader r = new StreamReader(new Endless(item, 5000L * length), StreamOptions.DEFAULT.withLimits(limits))) {
      int n = 0;
      for (; r.read() != null; n++) {
        assertTrue(r.buf.length <= 4 * 1000 + (128 << 10), r.buf.length + " bytes held");
      }
      assertEquals(5000, n);
    }
    for (String endless : new String[] {"[", "\"a", " ", "/*", "数"}) {
      try (StreamReader r = new StreamReader(new Endless(endless, Long.MAX_VALUE), StreamOptions.DEFAULT.withLimits(limits))) {
        assertNotNull(assertThrows(HausException.class, r::read));
        assertTrue(r.buf.length <= 4 * 1000 + (128 << 10), r.buf.length + " bytes held");
      }
    }
    try (JsonLinesReader<Value> r = HausJson.importJsonLinesReader(new Endless(" ", Long.MAX_VALUE), limits)) {
      assertEquals(ErrorCode.TEXT_TOO_LONG, assertThrows(HausException.class, r::read).code());
      assertTrue(r.buf.length <= 4 * 1000 + (128 << 10), r.buf.length + " bytes held");
    }
  }

  /** Written to a sink, values that come one by one are written without holding the text (spec §7.1). */
  @Test
  void writingHoldsNoText() {
    Value v = Haus.parse("{ a: [1, 2, 3], b: Some(\"text\"), c: { d: x\"0b\" } }");
    long[] written = {0};
    Appendable sink = new Appendable() {
      @Override
      public Appendable append(CharSequence s) {
        written[0] += s.length();
        return this;
      }

      @Override
      public Appendable append(CharSequence s, int start, int end) {
        written[0] += end - start;
        return this;
      }

      @Override
      public Appendable append(char c) {
        written[0]++;
        return this;
      }
    };
    Iterable<Value> values = () -> {
      Iterator<Value> all = Collections.nCopies(200_000, v).iterator();
      return all;
    };
    for (Layout l : Layout.values()) {
      written[0] = 0;
      long bytes = allocated(() -> {
        try {
          Haus.writeAll(values, FormatOptions.of(l).withStream(true), sink);
        } catch (IOException e) {
          throw new AssertionError(e);
        }
      });
      assertTrue(written[0] >= 200_000L * 40,l + ": " + written[0]);
      assertTrue(l == Layout.PRETTY || bytes < 10_000_000, l + ": " + bytes + " bytes allocated for " + written[0] + " characters");
    }
  }
}
