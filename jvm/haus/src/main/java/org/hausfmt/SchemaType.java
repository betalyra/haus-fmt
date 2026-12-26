package org.hausfmt;

import java.io.IOException;
import java.io.InputStream;
import java.util.ArrayList;
import java.util.Collections;
import java.util.List;
import java.util.Objects;
import java.util.stream.Stream;
import org.hausfmt.SchemaTypes.Instance;
import org.hausfmt.SchemaTypes.Kind;
import org.hausfmt.SchemaTypes.Typ;

/**
 * A named type of a {@link Schema}, without parameters: what a whole value (or, for a {@code
 * Stream} definition, each value of a stream) is decoded with (spec §15). Get one with {@link
 * Schema#type}. Immutable and safe for concurrent use.
 *
 * <p>{@link #decode} gives the value an encoder writes back: integers in decimal ({@code -0} as
 * {@code 0}), floats in their one spelling, the fields an open record doesn't list left out, and
 * everything else as it was. Errors are {@link HausException}s with a code (spec §17) and the path
 * of the failing value ({@code $.items[2].price}).
 */
public final class SchemaType {
  private final Typ t;
  private final String name;
  private final Codecs codecs;

  SchemaType(Instance inst, String name, Codecs codecs) {
    Typ ref = new Typ(Kind.REF);
    ref.inst = inst;
    this.t = ref;
    this.name = name;
    this.codecs = codecs;
  }

  Typ typ() {
    return t;
  }

  /** The codecs of the schema the type is from. */
  Codecs codecs() {
    return codecs;
  }

  /** The type's name in the schema. */
  public String name() {
    return name;
  }

  /**
   * The type's id (spec §13.3), the same in every binding: {@code @haus-fmt/money@1#Money} in a
   * package, {@code ./billing/order#Order} in a file (its path from the build's root), {@code
   * ./schema#Order} in a schema from text. What a codec for one of your own types takes: {@code
   * Codec.of(schema.type("Order").id(), Order.class, decode, encode)}.
   */
  public String id() {
    return t.inst.id;
  }

  /**
   * Whether the type is a {@code Stream} definition, {@code type Events = Stream Event}: it
   * describes a file, each of whose values {@link #decode} decodes as an {@code Event}.
   */
  public boolean isStream() {
    return t.inst.stream;
  }

  /**
   * Decodes {@code v} with the type, with the default limits, and returns the value an encoder
   * writes back (spec §15), its secrets hidden. An error inside a {@code Secret} is {@code
   * invalid-secret}, at the secret; where a value may be a secret (the type holds one, as {@code
   * Maybe (Secret String)} does), an error names only its kind. For a {@code Stream} definition,
   * {@code v} is one value of the stream.
   *
   * @throws HausException with the code and the path of the failing value
   */
  public Decoded decode(Value v) {
    return decode(v, DecodeOptions.DEFAULT);
  }

  /** {@link #decode(Value)} with options: limits. */
  public Decoded decode(Value v, DecodeOptions options) {
    return decode(v, options.limits(), "$");
  }

  private Decoded decode(Value v, Limits limits, String root) {
    return new Decoded(decodeValue(v, limits, root), t);
  }

  /** The decoded value with its secrets in it: for {@link HausCodec}, whose host types hide them. */
  Value decodeValue(Value v, Limits limits, String root) {
    return Decoder.decode(t, codecs, Objects.requireNonNull(v, "value"), limits, root);
  }

  /**
   * Checks a value built in code against the type and returns the value to write (spec §15): what
   * {@link #decode} gives for it, in full. Besides decode's errors, it detects numbers beyond the
   * limits, and a value longer than the text limit written out ({@code text-too-long}, at {@code
   * $}). A value where the type has a {@code Secret} is {@code cannot-encode}, at the secret, unless
   * the options have {@code revealSecrets} ({@link DecodeOptions#withRevealSecrets}, spec §15): then
   * it is written in full. A decoded value is written back with {@code
   * type.encode(decoded.reveal(), options)}.
   */
  public Value encode(Value v) {
    return encode(v, DecodeOptions.DEFAULT);
  }

  /** {@link #encode(Value)} with options. */
  public Value encode(Value v, DecodeOptions options) {
    return Decoder.encode(t, codecs, Objects.requireNonNull(v, "value"), options);
  }

  /**
   * Decodes the values of a file with the type: each on its own with the type a {@code Stream}
   * definition holds; any other type expects exactly one value ({@code not-one-value}). An error's
   * path starts with the value's index for a stream: {@code $[3].total}.
   */
  public List<Decoded> decodeAll(List<Value> values) {
    if (!isStream()) {
      if (values.size() != 1) {
        throw HausException.at("$", ErrorCode.NOT_ONE_VALUE,
            name + " is not a Stream: expected one value, found " + values.size());
      }
      return List.of(decode(values.get(0)));
    }
    List<Decoded> out = new ArrayList<>(values.size());
    for (int i = 0; i < values.size(); i++) {
      out.add(decode(values.get(i), Limits.DEFAULT, "$[" + i + "]"));
    }
    return Collections.unmodifiableList(out);
  }

  /**
   * Reads a stream from {@code in} and decodes each value with the type as it is read (spec §6,
   * §15). An error's path starts with the value's index: {@code $[3].total}. The stream throws
   * at the first error; close it to close the input.
   */
  public Stream<Decoded> decodeStream(InputStream in, StreamOptions options) {
    return decodeValues(in, options).map(v -> new Decoded(v, t));
  }

  /** {@link #decodeStream}, the values with their secrets in them, as {@link #decodeValue} gives them. */
  Stream<Value> decodeValues(InputStream in, StreamOptions options) {
    StreamReader reader = new StreamReader(in, options);
    int[] index = {0};
    return reader.stream().map(v -> decodeValue(v, options.limits(), "$[" + index[0]++ + "]"));
  }

  // ── Schema-based JSON (§16.3) ──

  /**
   * The type's schema-based JSON of {@code v} (spec §16.3), on one line without spaces. {@code v}
   * is checked and encoded as {@link #encode} does first, so it can be a value built in code; what
   * an open record doesn't list is left out. A value of a record case with a field named {@code
   * _tag} or {@code _args} has no schema-based form ({@code no-json-form}).
   */
  public String toJson(Value v) {
    return toJson(v, DecodeOptions.DEFAULT);
  }

  /** {@link #toJson(Value)} with options. */
  public String toJson(Value v, DecodeOptions options) {
    return Output.text(out -> json(out, v, options));
  }

  /**
   * {@link #toJson(Value, DecodeOptions)}, written to {@code out} in pieces.
   *
   * @throws IOException if {@code out} can't be written to
   */
  public void toJson(Value v, DecodeOptions options, Appendable out) throws IOException {
    Output.to(out, o -> json(o, v, options));
  }

  private void json(Output out, Value v, DecodeOptions options) {
    new SchemaJsonWriter(out).value(encode(v, options), t);
  }

  /**
   * Reads the type's schema-based JSON (spec §16.3) and returns the decoded value: what {@link
   * #decode} gives for the haus value the JSON stands for. Open records ignore members they don't
   * list; a tag an open variant doesn't list reads as an unknown value. Errors in the JSON text
   * have its position; errors in the value have the path of the JSON member.
   */
  public Decoded fromJson(String json) {
    return new Decoded(jsonValue(json, Limits.DEFAULT), t);
  }

  /** {@link #fromJson(String)} of UTF-8 bytes, with options. */
  public Decoded fromJson(byte[] json, DecodeOptions options) {
    return new Decoded(jsonValue(Source.of(json, options.limits()), options.limits(), true), t);
  }

  /** {@link #fromJson(String)}, the value with its secrets in it, as {@link #decodeValue} gives it. */
  Value jsonValue(String json, Limits limits) {
    return jsonValue(Source.of(json, limits), limits, true);
  }

  private Value jsonValue(Source src, Limits limits, boolean skipBom) {
    Value j = JsonReader.read(src, limits, JsonReader.Mode.SCHEMA, skipBom);
    return Decoder.readJson(t, codecs, j, limits);
  }

  /**
   * Writes values as JSON Lines (spec §16, "Streams"): the schema-based JSON of each, followed by
   * a line feed. An error's path starts with the value's index, {@code $[3].total}.
   */
  public String toJsonLines(Iterable<? extends Value> values) {
    return toJsonLines(values, DecodeOptions.DEFAULT);
  }

  /** {@link #toJsonLines(Iterable)} with options: limits, and {@code revealSecrets} to write secrets. */
  public String toJsonLines(Iterable<? extends Value> values, DecodeOptions options) {
    return Output.text(out -> jsonLines(out, values, options));
  }

  /**
   * {@link #toJsonLines(Iterable, DecodeOptions)}, written to {@code out} in pieces: it has the lines
   * before a value that can't be written, and may have a part of that one's.
   *
   * @throws IOException if {@code out} can't be written to
   */
  public void toJsonLines(Iterable<? extends Value> values, DecodeOptions options, Appendable out) throws IOException {
    Output.to(out, o -> jsonLines(o, values, options));
  }

  private void jsonLines(Output out, Iterable<? extends Value> values, DecodeOptions options) {
    int i = 0;
    for (Value v : values) {
      try {
        json(out, v, options);
      } catch (HausException e) {
        throw JsonLinesReader.inLine(e, i);
      }
      out.b.append('\n');
      i++;
    }
  }

  /** Reads a whole text of JSON Lines with the type: every value, or the first error. */
  public List<Decoded> fromJsonLines(String text) {
    return Collections.unmodifiableList(JsonLinesReader.readAll(text, Limits.DEFAULT, jsonLine(Limits.DEFAULT)));
  }

  /**
   * A reader of JSON Lines from {@code in}, each line the schema-based JSON of a value of the type,
   * holding one line at a time; the options' limits are those of each line and its value.
   */
  public JsonLinesReader<Decoded> jsonLinesReader(InputStream in, DecodeOptions options) {
    return new JsonLinesReader<>(in, options.limits(), jsonLine(options.limits()));
  }

  private JsonLinesReader.Converter<Decoded> jsonLine(Limits limits) {
    return (line, index) -> new Decoded(jsonValue(line, limits, index == 0), t);
  }

  @Override
  public String toString() {
    return "SchemaType(" + id() + ")";
  }
}
