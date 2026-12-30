package org.hausfmt.fuzz;

import java.io.IOException;
import java.util.ArrayList;
import java.util.List;
import java.util.function.Function;
import org.hausfmt.DecodeOptions;
import org.hausfmt.Haus;
import org.hausfmt.HausException;
import org.hausfmt.HausJson;
import org.hausfmt.Limits;
import org.hausfmt.Schema;
import org.hausfmt.SchemaType;
import org.hausfmt.StreamOptions;
import org.hausfmt.StreamReader;
import org.hausfmt.Value;
import org.hausfmt.ValueReader;

/**
 * The limits fuzzer's mode (fuzz/README.md, "Limits"), {@code --limits FILE}: a case a line, {@code DEPTH
 * NUMBERLENGTH EXPONENT TEXTLENGTH KIND HEX}, each with limits of its own (spec §7). KIND says what
 * is done with the bytes: {@code parse} (one value), {@code stream} (in pieces), {@code json-read}
 * and {@code json-lines} (self-describing JSON), {@code json-import}, or {@code write}: parsed with
 * the default limits, then encoded as an {@code Any} with the case's.
 *
 * <p>It prints {@code ok} and the canonical forms, a comma between two; {@code err PLACE CODE
 * REASON}, PLACE being LINE:COLUMN for haus text, else the path, and after it {@code :LINE:COLUMN}
 * where the error has one; or {@code skip …} for limits {@link Limits} can't hold.
 */
final class LimitsMode {
  private LimitsMode() {}

  static Function<String, String> lines() {
    SchemaType any = Schema.parse("type A = Any").type("A");
    int[] next = {0};
    return line -> line(line, next[0]++, any);
  }

  private static String line(String line, int i, SchemaType any) {
    String[] parts = line.split(" ", -1);
    String kind = parts[4];
    byte[] data = Runner.unhex(parts[5]);
    boolean text = kind.equals("parse") || kind.equals("stream");
    try {
      Limits limits;
      try {
        limits = new Limits(
            Integer.parseInt(parts[0]), Integer.parseInt(parts[1]), Integer.parseInt(parts[2]), Integer.parseInt(parts[3]));
      } catch (IllegalArgumentException e) {
        return "skip " + e.getMessage();
      }
      StringBuilder out = new StringBuilder("ok ");
      String comma = "";
      for (Value v : values(kind, data, i, limits, any)) {
        out.append(comma).append(Haus.canonical(v));
        comma = ",";
      }
      return out.toString();
    } catch (HausException e) {
      String at = e.line() + ":" + e.column();
      String path = e.path() == null ? "$" : e.path();
      return "err " + (text ? at : e.line() > 0 ? path + ":" + at : path) + " " + e.code() + " " + e.reason();
    }
  }

  private static List<Value> values(String kind, byte[] data, int i, Limits limits, SchemaType any) {
    switch (kind) {
      case "parse":
        return List.of(Haus.parse(data, limits));
      case "stream":
        return all(new StreamReader(Runner.pieces(data, i), new StreamOptions(limits, false)));
      case "json-read":
        return List.of(HausJson.fromHausJson(data, limits));
      case "json-import":
        return List.of(HausJson.importJson(data, limits));
      case "json-lines":
        return all(HausJson.hausJsonLinesReader(Runner.pieces(data, i), limits));
      case "write":
        return List.of(any.encode(Haus.parse(data), new DecodeOptions(limits)));
      default:
        throw new IllegalArgumentException("unknown kind " + kind);
    }
  }

  private static List<Value> all(ValueReader<Value> reader) {
    List<Value> values = new ArrayList<>();
    try (reader) {
      for (Value v; (v = reader.read()) != null; ) {
        values.add(v);
      }
    } catch (IOException e) {
      throw new IllegalStateException(e);
    }
    return values;
  }
}
