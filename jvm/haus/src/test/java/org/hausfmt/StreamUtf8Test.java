package org.hausfmt;

import static org.junit.jupiter.api.Assertions.assertEquals;
import static org.junit.jupiter.api.Assertions.assertNull;
import static org.junit.jupiter.api.Assertions.assertThrows;
import static org.junit.jupiter.api.Assertions.assertTrue;

import java.io.ByteArrayInputStream;
import java.io.IOException;
import java.io.InputStream;
import java.nio.charset.StandardCharsets;
import java.util.ArrayList;
import java.util.Arrays;
import java.util.HexFormat;
import java.util.List;
import java.util.stream.Stream;
import org.junit.jupiter.api.Test;

/**
 * What the stream suite can't say, as its cases are haus strings: how a {@link StreamReader} reads
 * invalid UTF-8 (spec §4, {@code strings.utf8.checked-first}; §7, {@code
 * limits.memory.stream-reader}), and that it returns a value without waiting for what follows its
 * comma.
 */
class StreamUtf8Test {
  private static final String ERROR = "invalid-utf8 at ";

  private static byte[] utf8(String s) {
    return s.getBytes(StandardCharsets.UTF_8);
  }

  /** {@code before}, the bytes in hex, and {@code after}. */
  private static byte[] text(String before, String hex, String after) {
    byte[] a = utf8(before);
    byte[] b = HexFormat.of().parseHex(hex);
    byte[] c = utf8(after);
    byte[] out = Arrays.copyOf(a, a.length + b.length + c.length);
    System.arraycopy(b, 0, out, a.length, b.length);
    System.arraycopy(c, 0, out, a.length + b.length, c.length);
    return out;
  }

  /** The values read before the end or the error, then the error's code and place. */
  private static List<String> read(List<byte[]> pieces) throws IOException {
    List<String> out = new ArrayList<>();
    try (StreamReader r = new StreamReader(new StreamSuiteTest.Pieces(pieces))) {
      for (Value v; (v = r.read()) != null; ) {
        out.add(Haus.canonical(v));
      }
    } catch (HausException e) {
      out.add(e.code().code() + " at " + e.line() + ":" + e.column());
    }
    return out;
  }

  /** The text whole, a byte at a time, and in two pieces split at every byte. */
  private static List<List<byte[]>> splits(byte[] text) {
    List<List<byte[]>> out = new ArrayList<>();
    out.add(List.of(text));
    List<byte[]> single = new ArrayList<>();
    for (int i = 0; i < text.length; i++) {
      single.add(new byte[] {text[i]});
      out.add(List.of(Arrays.copyOfRange(text, 0, i), Arrays.copyOfRange(text, i, text.length)));
    }
    out.add(single);
    return out;
  }

  private static void assertReads(List<String> want, byte[] text) throws IOException {
    for (List<byte[]> pieces : splits(text)) {
      assertEquals(want, read(pieces), () -> HexFormat.of().formatHex(text) + " in " + pieces.size() + " pieces, the first of "
          + pieces.get(0).length + " bytes");
    }
  }

  /** An endless stream: {@code head}, then {@code fill} for ever; counts the bytes given. */
  private static final class Endless extends InputStream {
    private final byte[] head;
    private final byte fill;
    private long given;

    Endless(byte[] head, int fill) {
      this.head = head;
      this.fill = (byte) fill;
    }

    @Override
    public int read() {
      return (given < head.length ? head[(int) given++] : fill) & 0xFF;
    }

    @Override
    public int read(byte[] b, int off, int len) {
      if (given > 1 << 30) {
        throw new AssertionError("a GiB read, and no error");
      }
      for (int i = 0; i < len; i++, given++) {
        b[off + i] = given < head.length ? head[(int) given] : fill;
      }
      return len;
    }
  }

  @Test
  void invalidBytesAreNotBuffered() throws IOException {
    for (int fill : new int[] {0x80, 0xBF, 0xFF, 0xC3, 0xF0}) {
      for (String head : new String[] {"", "1,", "1, \"", "1, /* "}) {
        Endless in = new Endless(utf8(head), fill);
        try (StreamReader r = new StreamReader(in)) {
          if (!head.isEmpty()) {
            assertEquals(Value.number(1), r.read());
          }
          HausException e = assertThrows(HausException.class, r::read);
          assertEquals(ErrorCode.INVALID_UTF8, e.code());
          assertEquals(head.length() + 1, e.column());
          assertTrue(in.given <= 1 << 20, in.given + " bytes read");
          assertEquals(e, assertThrows(HausException.class, r::read), "the error again");
        }
      }
    }
  }

  /** The values before the first invalid byte come first, then the error at that byte, wherever the chunks are cut. */
  @Test
  void valuesBeforeInvalidUtf8AreReadFirst() throws IOException {
    String[] invalid = {
      "80", "bf", "ff", "f5808080", // no first byte
      "c080", "e08080", "e09fbf", "f0808080", "f08fbfbf", // too long
      "eda080", "edbfbf", "f4908080", // surrogates, and above U+10FFFF
      "c3", "e282", "f09f98", // cut off
    };
    for (String bad : invalid) {
      assertReads(List.of("1", "\"ok\"", ERROR + "3:2"), text("1,\n\"ok\",\n\"", bad, "\","));
      assertReads(List.of("1", ERROR + "1:3"), text("1,", bad, ""));
      assertReads(List.of("1", ERROR + "1:7"), text("1, // ", bad, "\n2,"));
      assertReads(List.of(ERROR + "1:3"), text("\"ü", bad, ""));
      assertReads(List.of(ERROR + "1:2"), text("\uFEFF", bad, ""));
    }
  }

  /** Every kind of valid sequence, cut anywhere. */
  @Test
  void charactersAreReadWhereverTheyAreCut() throws IOException {
    int[] edges = {
      0xA0, 0x7FF, 0x800, 0xFFF, 0x1000, 0xCFFF, 0xD000, 0xD7FF, 0xE000, 0xFFFD, 0xFFFF,
      0x10000, 0x3FFFF, 0x40000, 0xFFFFF, 0x100000, 0x10FFFF,
    };
    for (int cp : edges) {
      String s = "\"" + Character.toString(cp) + "\"";
      assertReads(List.of(s, s), utf8("\uFEFF" + s + "," + s));
    }
  }

  /**
   * An error of a value read before the invalid bytes comes first, as it would if they arrived
   * later; in the value that holds them, they come first.
   */
  @Test
  void syntaxErrorsBeforeInvalidUtf8() throws IOException {
    assertReads(List.of("1", "missing-comma at 1:7"), text("1, [2 3], ", "ff", ""));
    assertEquals(List.of("1", ERROR + "1:8"), read(List.of(text("1, [2 3", "ff", "],"))));
  }

  /**
   * The place after a value, kept while it is scanned for its comma: an error in the next value is
   * where parsing the whole text has it, whatever the values before it hold and wherever they are cut.
   */
  @Test
  void placesAfterValues() throws IOException {
    String[] values = {
      "1", "\n1", "1\n", "\r\n1\r\n", "\n\n  \"é😀\"", "\"数学\" // コメント\r\n", "/* é\n é */ 1", "/*\n/* 😀 */\n*/ 1 /* é */",
      "\"\"\"\r\n  é\r\n  \\\"\"\"\n  \"\" é\r\n  \"\"\"", "\"\"\"\n\"\"\"", "{\n  \"ключ\": [1,\n 2],\n}", "x\"00 ff\"", "Fx", "[x\"00\", \"x\"]",
      "\"\\\\\"", "\"\\\"\"", "\"\"", "T(\"é\")", "x\"\" // \"é\n",
    };
    for (String start : new String[] {"", "\uFEFF"}) {
      for (String a : values) {
        for (String b : values) {
          byte[] text = utf8(start + a + "," + b + ", é");
          HausException whole = assertThrows(HausException.class, () -> Haus.parseAll(text));
          List<String> want = new ArrayList<>(List.of(Haus.canonical(Haus.parse(a)), Haus.canonical(Haus.parse(b)),
              whole.code().code() + " at " + whole.line() + ":" + whole.column()));
          assertReads(want, text);
        }
      }
    }
  }

  /** The value limit counts characters, not bytes, wherever the value is cut. */
  @Test
  void theValueLimitCountsCharacters() throws IOException {
    StreamOptions ten = StreamOptions.DEFAULT.withLimits(Limits.DEFAULT.withMaxTextLength(10));
    for (String start : new String[] {"", "\uFEFF", "\"😀\",", "\n\"é\","}) {
      for (String unit : new String[] {"a", "é", "数", "😀"}) {
        for (List<byte[]> pieces : splits(utf8(start + "\"" + unit.repeat(8) + "\","))) {
          assertTrue(StreamSuiteTest.read(pieces, ten).startsWith("Ok("), unit);
        }
        HausException place = assertThrows(HausException.class, () -> Haus.parseAll(start + "?"));
        for (List<byte[]> pieces : splits(utf8(start + "\"" + unit.repeat(9) + "\","))) {
          assertEquals("Err(text-too-long) at " + place.line() + ":" + place.column(), StreamSuiteTest.read(pieces, ten, true));
        }
      }
    }
  }

  /** Spec §14, schema.check.all-errors-stream-utf8: the items before it are decoded, and fail, first. */
  @Test
  void typedStreams() {
    SchemaType strings = Schema.parse("type Root = Stream String").type("Root");
    byte[] text = text("1,\n\"ok\",\n\"", "ff", "\"");
    try (Stream<Decoded> items = strings.decodeStream(new ByteArrayInputStream(text), StreamOptions.DEFAULT)) {
      HausException e = assertThrows(HausException.class, items::toList);
      assertEquals("type-mismatch at $[0]", e.code().code() + " at " + e.path());
    }
    List<Value> read = new ArrayList<>();
    try (Stream<Decoded> items = strings.decodeStream(
        new ByteArrayInputStream(Arrays.copyOfRange(text, 3, text.length)), StreamOptions.DEFAULT)) {
      HausException e = assertThrows(HausException.class, () -> items.forEach(d -> read.add(d.value())));
      assertEquals(ErrorCode.INVALID_UTF8, e.code());
      assertEquals(List.of(Value.string("ok")), read);
    }
  }

  /** A peer that waits for an answer sends nothing after the comma, or only a line break. */
  @Test
  void aValueIsReturnedOnceItsCommaIsRead() throws IOException {
    String[] values = {
      "1", "F", "Fx", "x\"00\"", "x\"\"", "\"\"", "\"a\"", "\"ü\"", "\"\\\\\"", "\"\\\"\"", "\"\"\"\n\"\"\"",
      "\"\"\"\n  \\\"\"\"\n  \"\"\"", "[1, 2]", "T(\"\")", "1 /* a */", "1 /**/", "/* /* */ */ 1", "1 // a\n", "\uFEFF1",
    };
    for (String value : values) {
      for (String after : new String[] {"", "\n", " ", "/", "x", "\"", "\"\"", "/*", "2"}) {
        byte[] sent = utf8(value + "," + after);
        InputStream in = new InputStream() {
          private int at;

          @Override
          public int read() {
            if (at == sent.length) {
              throw new AssertionError("waits for more after " + value + "," + after);
            }
            return sent[at++] & 0xFF;
          }

          @Override
          public int read(byte[] b, int off, int len) {
            b[off] = (byte) read();
            return 1;
          }
        };
        try (StreamReader r = new StreamReader(in)) {
          assertEquals(Haus.parse(value), r.read());
        }
        // And all of it in one read.
        InputStream whole = new InputStream() {
          private boolean given;

          @Override
          public int read() {
            throw new AssertionError("reads a byte");
          }

          @Override
          public int read(byte[] b, int off, int len) {
            if (given) {
              throw new AssertionError("waits for more after " + value + "," + after);
            }
            given = true;
            System.arraycopy(sent, 0, b, off, sent.length);
            return sent.length;
          }
        };
        try (StreamReader r = new StreamReader(whole)) {
          assertEquals(Haus.parse(value), r.read());
        }
      }
    }
    try (StreamReader r = new StreamReader(new ByteArrayInputStream(new byte[0]))) {
      assertNull(r.read());
    }
  }
}
