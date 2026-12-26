package org.hausfmt;

import static org.junit.jupiter.api.Assertions.assertEquals;
import static org.junit.jupiter.api.Assertions.assertSame;

import java.nio.charset.StandardCharsets;
import java.util.ArrayList;
import java.util.Collections;
import java.util.List;
import java.util.Random;
import java.util.stream.IntStream;
import org.junit.jupiter.api.Test;

/** The parts of reading and writing that work on several bytes or keys at a time, against the plain way. */
class TextScanTest {
  @Test
  void theRunOfPlainBytesEndsAtTheFirstOther() {
    for (int c = 0; c < 256; c++) {
      boolean plain = c >= ' ' && c < 0x7F && c != '"' && c != '\\';
      for (int at = 0; at < 20; at++) {
        byte[] s = "abcdefghijklmnopqrst\"\"\"\"\"\"\"\"\"\"".getBytes(StandardCharsets.US_ASCII);
        s[at] = (byte) c;
        assertEquals(plain ? 20 : at, Scan.stringRun(s, 0, s.length), "byte " + c + " at " + at);
      }
    }
  }

  @Test
  void repeatedKeysAndTagsAreReadAsWritten() {
    // More different words than are remembered, some of them longer than any that is.
    StringBuilder b = new StringBuilder("[");
    List<String> words = new ArrayList<>();
    Random random = new Random(1);
    for (int i = 0; i < 20_000; i++) {
      String word = "k" + "x".repeat(random.nextInt(50)) + random.nextInt(2_000);
      words.add(word);
      b.append('{').append(word).append(":T").append(word).append(",").append("b:True},");
    }
    Value.Array read = (Value.Array) Haus.parse(b.append(']').toString());
    for (int i = 0; i < words.size(); i++) {
      Value.Record r = (Value.Record) read.get(i);
      assertEquals(words.get(i), r.keyAt(0));
      assertEquals(Value.variant("T" + words.get(i)), r.valueAt(0));
      assertEquals(Value.bool(true), r.valueAt(1));
    }
    assertSame(((Value.Record) read.get(0)).keyAt(1), ((Value.Record) read.get(1)).keyAt(1));
  }

  @Test
  void theCanonicalFormSortsAnyNumberOfKeys() {
    for (int n = 0; n < 70; n++) {
      for (String start : List.of("k", "\uE000", "\uD83D\uDE00")) {
        List<String> sorted = IntStream.range(0, n).mapToObj(i -> (i % 2 == 0 ? "k" : start) + (100 + i))
            .sorted(Scan::compareCodePoints).toList();
        List<String> keys = new ArrayList<>(sorted);
        Collections.shuffle(keys, new Random(n));
        String text = Haus.canonical(Value.record(keys.stream().map(k -> Value.field(k, Value.number(1))).toList()));
        assertEquals(sorted, ((Value.Record) Haus.parse(text)).keys());
      }
    }
  }
}
