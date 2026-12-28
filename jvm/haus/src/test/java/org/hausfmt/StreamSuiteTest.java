package org.hausfmt;

import static org.junit.jupiter.api.Assertions.assertEquals;
import static org.junit.jupiter.api.Assertions.assertThrows;
import static org.junit.jupiter.api.Assertions.assertTrue;
import static org.junit.jupiter.api.DynamicTest.dynamicTest;

import java.io.ByteArrayInputStream;
import java.io.IOException;
import java.io.InputStream;
import java.nio.charset.StandardCharsets;
import java.util.ArrayList;
import java.util.Arrays;
import java.util.LinkedHashMap;
import java.util.List;
import java.util.Map;
import java.util.Set;
import java.util.stream.Collectors;
import java.util.stream.Stream;
import org.junit.jupiter.api.DynamicTest;
import org.junit.jupiter.api.Test;
import org.junit.jupiter.api.TestFactory;

/**
 * The stream suite (test-suite/README.md, "Stream suite"): each case of limits.cases.haus whole,
 * one character at a time, and in two pieces split at every byte, and parsed whole where it gives
 * {@code whole}; single documents (document.cases.haus); and streams decoded with a type
 * (typed.schema.haus, typed.cases.haus). And the limits suite, limits/cases.haus.
 */
class StreamSuiteTest {

  /** Gives its pieces one per read. */
  static final class Pieces extends InputStream {
    private final List<byte[]> pieces;
    private int piece;
    private int at;

    Pieces(List<byte[]> pieces) {
      this.pieces = pieces;
    }

    @Override
    public int read() {
      byte[] b = new byte[1];
      return read(b, 0, 1) < 0 ? -1 : b[0] & 0xFF;
    }

    @Override
    public int read(byte[] b, int off, int len) {
      while (piece < pieces.size() && at == pieces.get(piece).length) {
        piece++;
        at = 0;
      }
      if (piece == pieces.size()) {
        return -1;
      }
      int n = Math.min(len, pieces.get(piece).length - at);
      System.arraycopy(pieces.get(piece), at, b, off, n);
      at += n;
      return n;
    }
  }

  /** The values read, or the code of the error, as a string to compare. */
  static String read(List<byte[]> pieces, StreamOptions options) {
    return read(pieces, options, false);
  }

  /** The values read, or the code of the error and, with {@code place}, where it is. */
  static String read(List<byte[]> pieces, StreamOptions options, boolean place) {
    return read(pieces, options, place, false);
  }

  /** {@link #read(List, StreamOptions, boolean)}, and with {@code before} the values read before an error. */
  static String read(List<byte[]> pieces, StreamOptions options, boolean place, boolean before) {
    List<Value> values = new ArrayList<>();
    try (StreamReader r = new StreamReader(new Pieces(pieces), options)) {
      for (Value v; (v = r.read()) != null; ) {
        values.add(v);
      }
    } catch (HausException e) {
      return "Err(" + e.code() + ")" + (place ? " at " + e.line() + ":" + e.column() : "") + (before ? " after " + values : "");
    } catch (IOException e) {
      throw new AssertionError(e);
    }
    return "Ok(" + values + ")";
  }

  private static Map<String, List<byte[]>> splits(byte[] text) {
    Map<String, List<byte[]>> out = new LinkedHashMap<>();
    out.put("whole", List.of(text));
    List<byte[]> bytes = new ArrayList<>();
    for (byte b : text) {
      bytes.add(new byte[] {b});
    }
    out.put("by byte", bytes);
    List<byte[]> chars = new ArrayList<>();
    String s = new String(text, StandardCharsets.UTF_8);
    if (Arrays.equals(s.getBytes(StandardCharsets.UTF_8), text)) {
      s.codePoints().forEach(cp -> chars.add(new String(Character.toChars(cp)).getBytes(StandardCharsets.UTF_8)));
      out.put("by character", chars);
    }
    for (int i = 0; i <= text.length; i++) {
      out.put("split at byte " + i, List.of(Arrays.copyOfRange(text, 0, i), Arrays.copyOfRange(text, i, text.length)));
    }
    return out;
  }

  @TestFactory
  Stream<DynamicTest> limits() {
    List<Value> cases = Haus.parseAll(Suite.bytes(Suite.suite("stream", "limits.cases.haus")));
    assertTrue(cases.size() >= 32, cases.size() + " cases");
    assertTrue(cases.stream().anyMatch(c -> ((Value.Record) c).get("line") != null), "no cases with a place");
    return cases.stream().map(c -> {
      Value.Record r = (Value.Record) c;
      byte[] text = Suite.textBytes(r.get("text"));
      Value before = r.get("before");
      int max = ((Value.Number) r.get("maxValueLength")).toBigInteger().intValueExact();
      boolean strict = Value.bool(true).equals(r.get("strict"));
      Value.Variant result = (Value.Variant) r.get("result");
      // An error case may give its line and column (both or neither): the error is there for every split.
      Value line = r.get("line");
      Value column = r.get("column");
      assertEquals(line == null, column == null, "line and column, both or neither");
      boolean place = line != null;
      String want = result.tag().equals("Ok")
          ? "Ok(" + ((Value.Array) result.get(0)).items() + ")"
          : "Err(" + ((Value.Text) result.get(0)).value() + ")"
              + (place ? " at " + ((Value.Number) line).toBigInteger() + ":" + ((Value.Number) column).toBigInteger()
                  : "")
              + (before == null ? "" : " after " + ((Value.Array) before).items());
      StreamOptions options = new StreamOptions(Limits.DEFAULT.withMaxTextLength(max), strict);
      return dynamicTest(c.toString(), () -> splits(text)
          .forEach((how, pieces) -> assertEquals(want, read(pieces, options, place, before != null), how)));
    });
  }

  /** The canonical form of the values as an array (spec §12). */
  private static String canonical(List<Value> values) {
    return values.stream().map(Haus::canonical).collect(Collectors.joining(",", "[", "]"));
  }

  /**
   * The cases of limits.cases.haus with {@code whole}: the value limit is a stream reader's, so
   * parsing the whole text (default limits) gives the values.
   */
  @TestFactory
  Stream<DynamicTest> parsedWhole() {
    List<Value.Record> cases = Haus.parseAll(Suite.bytes(Suite.suite("stream", "limits.cases.haus"))).stream()
        .map(c -> (Value.Record) c)
        .filter(c -> c.get("whole") != null)
        .collect(Collectors.toList());
    assertTrue(cases.size() > 0, "no cases with whole");
    return cases.stream().map(r -> {
      byte[] text = Suite.textBytes(r.get("text"));
      Value.Variant whole = (Value.Variant) r.get("whole");
      String want = whole.tag().equals("Ok") ? "Ok(" + canonical(((Value.Array) whole.get(0)).items()) + ")"
          : "Err(" + ((Value.Text) whole.get(0)).value() + ")";
      return dynamicTest(r.toString(), () -> {
        String got;
        try {
          got = "Ok(" + canonical(Haus.parseAll(text)) + ")";
        } catch (HausException e) {
          got = "Err(" + e.code().code() + ")";
        }
        assertEquals(want, got);
      });
    });
  }

  /** document.cases.haus: text that must hold exactly one value (spec §6), read with {@link Haus#parse}. */
  @TestFactory
  Stream<DynamicTest> documents() {
    List<Value> cases = Haus.parseAll(Suite.bytes(Suite.suite("stream", "document.cases.haus")));
    assertTrue(cases.size() > 0, "no cases");
    return cases.stream().map(c -> {
      Value.Record r = (Value.Record) c;
      byte[] text = Suite.textBytes(r.get("text"));
      Value.Variant result = (Value.Variant) r.get("result");
      String want = result.tag().equals("Ok")
          ? "Ok(" + Haus.canonical(result.get(0)) + ")"
          : "Err(" + ((Value.Text) result.get(0)).value() + ")";
      return dynamicTest(c.toString(), () -> {
        String got;
        try {
          got = "Ok(" + Haus.canonical(Haus.parse(text)) + ")";
        } catch (HausException e) {
          got = "Err(" + e.code().code() + ")";
        }
        assertEquals(want, got);
      });
    });
  }

  /**
   * typed.cases.haus: a {@code Stream} type decodes with the binding's {@link
   * SchemaType#decodeStream}, so the index in an error's path is the binding's; any other type with
   * a codec's single-document {@link HausCodec#decode(String)}. The decoded values are encoded with
   * the type and compared with {@code output}.
   */
  @TestFactory
  Stream<DynamicTest> typed() {
    Schema schema = Schema.parse(Suite.text(Suite.suite("stream", "typed.schema.haus")));
    List<Value.Variant> cases = Suite.cases(Suite.suite("stream", "typed.cases.haus"));
    assertTrue(cases.size() > 0, "no cases");
    return cases.stream().map(c -> {
      SchemaType t = schema.type(Suite.str(c, "type"));
      byte[] text = Suite.textBytes(c.payload().get("text"));
      String want = c.tag().equals("Ok")
          ? "Ok(" + Haus.canonical(c.payload().get("output")) + ")"
          : "Err(" + Suite.str(c, "code") + " at " + Suite.str(c, "path") + ")";
      return dynamicTest(c.toString(), () -> {
        String got;
        try {
          if (t.isStream()) {
            InputStream in = new ByteArrayInputStream(text);
            try (Stream<Decoded> items = t.decodeStream(in, StreamOptions.DEFAULT)) {
              got = "Ok(" + canonical(items.map(d -> t.encode(d.value())).collect(Collectors.toList())) + ")";
            }
          } else {
            got = "Ok(" + Haus.canonical(t.encode(schema.codec(t.name(), Value.class).decode(text))) + ")";
          }
        } catch (HausException e) {
          got = "Err(" + e.code().code() + " at " + (e.path() == null ? "(no path)" : e.path()) + ")";
        }
        assertEquals(want, got);
      });
    });
  }

  private static final Set<String> LIMIT_FIELDS = Set.of(
      "do", "text", "result", "line", "column", "maxDepth", "maxNumberLength", "maxExponent", "maxTextLength");

  /** A limit of a case, or {@code otherwise}; {@code Unsupported} is one more than the binding supports. */
  private static int limit(Value.Record c, String key, int otherwise) {
    Value v = c.get(key);
    if (v == null) {
      return otherwise;
    }
    return v instanceof Value.Variant x && x.tag().equals("Unsupported") ? Limits.MAX_SUPPORTED_DEPTH + 1
        : ((Value.Number) v).toBigInteger().intValueExact();
  }

  private static List<Value> all(ValueReader<Value> reader) {
    List<Value> values = new ArrayList<>();
    try (reader) {
      for (Value v; (v = reader.read()) != null; ) {
        values.add(v);
      }
    } catch (IOException e) {
      throw new AssertionError(e);
    }
    return values;
  }

  /** What the {@code do} of a limits case gives, a text that is read in pieces from {@code pieces}. */
  private static List<Value> limited(String action, byte[] text, List<byte[]> pieces, Limits limits) {
    switch (action) {
      case "Parse":
        return List.of(Haus.parse(text, limits));
      case "Stream":
        return all(new StreamReader(new Pieces(pieces), new StreamOptions(limits, false)));
      case "ReadJson":
        return List.of(HausJson.fromHausJson(text, limits));
      case "ImportJson":
        return List.of(HausJson.importJson(text, limits));
      case "ReadJsonLines":
        return all(HausJson.hausJsonLinesReader(new Pieces(pieces), limits));
      case "Write":
        return List.of(Schema.parse("type A = Any").type("A").encode(Haus.parse(text), new DecodeOptions(limits)));
      default:
        throw new AssertionError("unknown do " + action);
    }
  }

  /** Runs a case of limits/cases.haus, whose head says how one is written: limits of its own (spec §7). */
  private static void limitsCase(Value.Record c) {
    for (Value.Field field : c.fields()) {
      assertTrue(LIMIT_FIELDS.contains(field.key()), "unknown field " + field.key());
    }
    Value line = c.get("line");
    Value column = c.get("column");
    assertEquals(line == null, column == null, "line and column, both or neither");
    Value.Variant result = (Value.Variant) c.get("result");
    String want = result.tag().equals("Ok") ? "Ok(" + canonical(((Value.Array) result.get(0)).items()) + ")"
        : "Err(" + ((Value.Text) result.get(0)).value() + ")" + (line == null ? "" : " at " + line + ":" + column);
    byte[] text = Suite.textBytes(c.get("text"));
    splits(text).forEach((how, pieces) -> {
      String got;
      try {
        Limits limits = new Limits(limit(c, "maxDepth", 256), limit(c, "maxNumberLength", 1000),
            limit(c, "maxExponent", 6144), limit(c, "maxTextLength", 16 * 1024 * 1024));
        got = "Ok(" + canonical(limited(((Value.Variant) c.get("do")).tag(), text, pieces, limits)) + ")";
      } catch (HausException e) {
        got = "Err(" + e.code().code() + ")" + (line == null ? "" : " at " + e.line() + ":" + e.column());
      }
      assertEquals(want, got, how);
    });
  }

  @TestFactory
  Stream<DynamicTest> limitsSuite() {
    List<Value> cases = Haus.parseAll(Suite.bytes(Suite.suite("limits", "cases.haus")));
    assertTrue(cases.size() > 0, "no cases");
    return cases.stream().map(c -> dynamicTest(c.toString(), () -> limitsCase((Value.Record) c)));
  }

  @Test
  void limitsSuiteRefusesWhatItDoesNotKnow() {
    for (String c : List.of("{ do: Other, text: \"1\", result: Ok([1]) }",
        "{ do: Parse, maxDeep: 1, text: \"1\", result: Ok([1]) }")) {
      AssertionError e = assertThrows(AssertionError.class, () -> limitsCase((Value.Record) Haus.parse(c)));
      assertTrue(e.getMessage().startsWith("unknown "), e.getMessage());
    }
  }
}
