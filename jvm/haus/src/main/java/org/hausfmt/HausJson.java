package org.hausfmt;

import java.io.IOException;
import java.io.InputStream;
import java.util.List;

/**
 * The two JSON forms that need no schema (spec §16): the JSON import (§16.1), which reads any
 * JSON as a haus value, and self-describing JSON (§16.2), which writes every haus value exactly
 * and reads it back. The caller says which form it reads; the data never decides.
 *
 * <pre>{@code
 * Value v = HausJson.importJson("{\"price\": 19.90, \"note\": null}");   // { price: 19.90, note: None }
 * String json = HausJson.toHausJson(v);   // {"_haus":1,"_value":{"_rec":{"price":{"_num":"19.90"},…}}}
 * Value back = HausJson.fromHausJson(json);   // equal to v
 * }</pre>
 *
 * <p>Readers accept JSON (RFC 8259) in UTF-8 without duplicate member names and unpaired
 * surrogates. Numbers keep their exact text, never a float. The text limit of spec §7.2 is that of
 * the JSON text, counted as it is written; the depth limit is that of the haus value.
 */
public final class HausJson {
  private HausJson() {}

  // ── The import (§16.1) ──

  /**
   * Reads any JSON text as a haus value, with the default limits: an object as a record, an array
   * as an array, a string as a string, a number as a number with its literal normalized ({@code
   * 1E+05} is {@code 1e5}, {@code 19.90} stays {@code 19.90}), {@code true} and {@code false} as
   * {@code True} and {@code False}, and {@code null} as {@code None}. Nothing in the data is
   * special: {@code {"_tag": "A"}} is a record. A leading byte order mark is ignored.
   */
  public static Value importJson(String json) {
    return importJson(json, Limits.DEFAULT);
  }

  /** {@link #importJson(String)} with limits: the depth limit is the JSON nesting. */
  public static Value importJson(String json, Limits limits) {
    return JsonReader.read(Source.of(json, limits), limits, JsonReader.Mode.IMPORT, true);
  }

  /** {@link #importJson(String)} of UTF-8 bytes. */
  public static Value importJson(byte[] json, Limits limits) {
    return JsonReader.read(Source.of(json, limits), limits, JsonReader.Mode.IMPORT, true);
  }

  // ── Self-describing JSON (§16.2) ──

  /**
   * Writes a value as self-describing JSON in its envelope, {@code {"_haus":1,"_value":…}}, on one
   * line without spaces. Strings are written with controls, DEL, C1 and bidi controls and U+2028
   * and U+2029 escaped. It applies no limits: the JSON of a long value can be longer than a reader's
   * text limit.
   */
  public static String toHausJson(Value value) {
    return Output.text(out -> JsonWriter.envelope(out, value));
  }

  /**
   * {@link #toHausJson(Value)}, written to {@code out} in pieces.
   *
   * @throws IOException if {@code out} can't be written to
   */
  public static void toHausJson(Value value, Appendable out) throws IOException {
    Output.to(out, o -> JsonWriter.envelope(o, value));
  }

  /**
   * Reads self-describing JSON with the default limits. The text must be an envelope {@code
   * {"_haus": 1, "_value": …}}, and the value exactly one of the forms of §16.2 ({@code
   * haus-json-form} otherwise): every accepted text is the form of exactly one value. Errors in
   * the JSON text have its position; errors in the form have the path of the JSON member, such as
   * {@code $._value._rec.price._num}.
   */
  public static Value fromHausJson(String json) {
    return fromHausJson(json, Limits.DEFAULT);
  }

  /** {@link #fromHausJson(String)} with limits; the JSON nesting is limited to 4·d + 2. */
  public static Value fromHausJson(String json, Limits limits) {
    return fromHausJson(Source.of(json, limits), limits, true);
  }

  /** {@link #fromHausJson(String)} of UTF-8 bytes. */
  public static Value fromHausJson(byte[] json, Limits limits) {
    return fromHausJson(Source.of(json, limits), limits, true);
  }

  private static Value fromHausJson(Source src, Limits limits, boolean skipBom) {
    Value j = JsonReader.read(src, limits, JsonReader.Mode.SELF_DESCRIBING, skipBom);
    return SelfDescribing.envelope(j, limits);
  }

  // ── JSON Lines (§16, "Streams") ──

  /**
   * Writes values as self-describing JSON Lines: an envelope per value, each followed by a line
   * feed.
   */
  public static String toHausJsonLines(Iterable<? extends Value> values) {
    return Output.text(out -> envelopes(out, values));
  }

  /**
   * {@link #toHausJsonLines(Iterable)}, written to {@code out} in pieces.
   *
   * @throws IOException if {@code out} can't be written to
   */
  public static void toHausJsonLines(Iterable<? extends Value> values, Appendable out) throws IOException {
    Output.to(out, o -> envelopes(o, values));
  }

  private static void envelopes(Output out, Iterable<? extends Value> values) {
    for (Value v : values) {
      JsonWriter.envelope(out, v);
      out.b.append('\n');
    }
  }

  /** Reads a whole text of self-describing JSON Lines: every value, or the first error. */
  public static List<Value> fromHausJsonLines(String text) {
    return JsonLinesReader.readAll(text, Limits.DEFAULT, hausJsonLine(Limits.DEFAULT));
  }

  /** Reads a whole text of JSON Lines with the JSON import. */
  public static List<Value> importJsonLines(String text) {
    return JsonLinesReader.readAll(text, Limits.DEFAULT, importLine(Limits.DEFAULT));
  }

  /**
   * A reader of self-describing JSON Lines from {@code in}, holding one line at a time; {@code
   * limits} are those of each line and its value.
   */
  public static JsonLinesReader<Value> hausJsonLinesReader(InputStream in, Limits limits) {
    return new JsonLinesReader<>(in, limits, hausJsonLine(limits));
  }

  /** A reader of JSON Lines from {@code in} with the JSON import, as {@link #hausJsonLinesReader}. */
  public static JsonLinesReader<Value> importJsonLinesReader(InputStream in, Limits limits) {
    return new JsonLinesReader<>(in, limits, importLine(limits));
  }

  private static JsonLinesReader.Converter<Value> hausJsonLine(Limits limits) {
    return (line, index) -> fromHausJson(line, limits, index == 0);
  }

  private static JsonLinesReader.Converter<Value> importLine(Limits limits) {
    return (line, index) -> JsonReader.read(line, limits, JsonReader.Mode.IMPORT, index == 0);
  }
}
