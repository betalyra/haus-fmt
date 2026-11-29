package org.hausfmt.ext;

import static org.junit.jupiter.api.Assertions.assertEquals;
import static org.junit.jupiter.api.Assertions.assertThrows;
import static org.junit.jupiter.api.Assertions.assertTrue;
import static org.junit.jupiter.api.DynamicTest.dynamicTest;

import java.io.IOException;
import java.io.UncheckedIOException;
import java.nio.file.Files;
import java.nio.file.Path;
import java.nio.file.Paths;
import java.util.ArrayList;
import java.util.List;
import java.util.Map;
import java.util.stream.Stream;
import org.hausfmt.Codec;
import org.hausfmt.ErrorCode;
import org.hausfmt.FormatOptions;
import org.hausfmt.Haus;
import org.hausfmt.HausCodec;
import org.hausfmt.HausException;
import org.hausfmt.Schema;
import org.hausfmt.SchemaPackage;
import org.hausfmt.SchemaType;
import org.hausfmt.Sources;
import org.hausfmt.Value;
import org.junit.jupiter.api.DynamicTest;

/**
 * The test vectors of a rule (spec/packages.md §6, test-suite/README.md "Rule vectors"):
 * extensions/*\/rules/*.vectors.haus, run against the rule built into this library.
 */
final class Vectors {
  private Vectors() {}

  /** The directory of an official extension, from the repository the build names. */
  static Path extension(String name) {
    String root = System.getProperty("haus.root");
    if (root == null) {
      throw new IllegalStateException("haus.root is not set: run the tests with Gradle");
    }
    return Paths.get(root, "extensions", name);
  }

  /** A host value of another form than the binding's: a wrapper of the runner's. */
  record Wrapped(Value value) {}

  /**
   * A test for each vector of the rule {@code rule} of the official package {@code @haus-fmt/NAME},
   * with the binding's codec of each of its types (by name). Each vector is decoded as a {@link
   * Value} (the check: no host values) and with its type's codec, rules on by default:
   *
   * <ul>
   *   <li>{@code Accept}: accepted, and encoding what was decoded writes exactly {@code output}, or
   *       {@code value}; with {@code reshaped: [U, …]}, also with a codec for each U that decodes
   *       to a {@link Wrapped} host value and encodes it back;
   *   <li>{@code Reject}: valid for the schema of its type (the package taken shape-only accepts
   *       it), and rejected with {@code rule-rejected}, the rule's name and a type of the package;
   *       with {@code looser: [U, …]}, also with a codec for each U that accepts every value of
   *       its schema, with the same error at the same place.
   * </ul>
   */
  static Stream<DynamicTest> run(String extension, String rule, Map<String, Codec<?>> codecs) {
    String imports = "import @haus-fmt/" + extension + "@1 (" + String.join(", ", codecs.keySet()) + ")";
    Schema schema = Schema.parse(imports);
    Schema shape = Schema.compile(Sources.of(imports)
        .withPackage(SchemaPackage.official("@haus-fmt/" + extension).orElseThrow().shapeOnly()));
    byte[] file;
    try {
      file = Files.readAllBytes(extension(extension).resolve("rules").resolve(rule + ".vectors.haus"));
    } catch (IOException e) {
      throw new UncheckedIOException(e);
    }
    return Haus.parseAll(file).stream().map(v -> {
      Value.Variant x = (Value.Variant) v;
      Value.Record r = (Value.Record) x.get(0);
      String name = text(r, "type");
      String value = text(r, "value");
      String output = r.containsKey("output") ? text(r, "output") : value;
      return dynamicTest(x.tag() + " " + value, () -> {
        Codec<?> codec = codecs.get(name);
        assertTrue(codec != null && codec.typeId().equals(schema.type(name).id()), "no codec for " + name);
        Value parsed = Haus.parse(value);
        switch (x.tag()) {
          case "Accept" -> {
            assertEquals(output, written(schema.type(name), parsed));
            assertEquals(output, typed(schema.withCodec(codec), name, codec.hostType(), value));
            if (r.containsKey("reshaped")) {
              Schema reshaped = schema.withCodecs(reshaping(schema, r.get("reshaped")));
              assertEquals(output, written(reshaped.type(name), parsed));
              if (reshaped.codecs().containsKey(codec.typeId())) {
                assertEquals(output, typed(reshaped, name, Wrapped.class, value));
              }
            }
          }
          case "Reject" -> {
            shape.type(name).decode(parsed);
            HausException e = assertThrows(HausException.class, () -> schema.type(name).decode(parsed));
            assertRuleRejected(extension, rule, e);
            HausException typed = assertThrows(HausException.class,
                () -> schema.withCodec(codec).codec(name, codec.hostType()).decode(value));
            assertSame(e, typed);
            if (r.containsKey("looser")) {
              List<Codec<?>> loose = new ArrayList<>();
              for (Value n : ((Value.Array) r.get("looser")).items()) {
                loose.add(Codec.of(schema.type(((Value.Text) n).value()).id(), Value.class, part -> part, part -> part));
              }
              Schema looser = schema.withCodecs(loose);
              assertSame(e, assertThrows(HausException.class, () -> looser.type(name).decode(parsed)));
            }
          }
          default -> throw new AssertionError("unknown vector " + x.tag());
        }
      });
    });
  }

  /** Codecs for the types named that decode every value of their schema to a {@link Wrapped}. */
  private static List<Codec<?>> reshaping(Schema schema, Value names) {
    List<Codec<?>> out = new ArrayList<>();
    for (Value n : ((Value.Array) names).items()) {
      out.add(Codec.of(schema.type(((Value.Text) n).value()).id(), Wrapped.class, Wrapped::new, Wrapped::value));
    }
    return out;
  }

  /** The same error: code, place, type and rule. */
  private static void assertSame(HausException want, HausException got) {
    assertEquals(want.code(), got.code(), got.getMessage());
    assertEquals(want.path(), got.path(), got.getMessage());
    assertEquals(want.type(), got.type(), got.getMessage());
    assertEquals(want.rule(), got.rule(), got.getMessage());
  }

  /**
   * {@code e} is {@code rule-rejected} (packages.md §6), by the vectors' rule, for a type of the
   * extension's package.
   */
  private static void assertRuleRejected(String extension, String rule, HausException e) {
    assertEquals(ErrorCode.RULE_REJECTED, e.code(), e.getMessage());
    assertEquals(rule, e.rule(), e.getMessage());
    assertTrue(e.type() != null && e.type().startsWith("@haus-fmt/" + extension + "@1#"), e.getMessage());
  }

  /** Decodes with the type, encodes the value back, and writes it on its line. */
  private static String written(SchemaType ty, Value v) {
    return line(Haus.write(ty.encode(ty.decode(v)), FormatOptions.COMPACT));
  }

  /** Decodes the text to the host type with the schema's codecs, and encodes it back on its line. */
  private static <T> String typed(Schema schema, String name, Class<T> host, String text) {
    HausCodec<T> c = schema.codec(name, host);
    return line(c.encode(c.decode(text), FormatOptions.COMPACT));
  }

  private static String line(String out) {
    return out.endsWith("\n") ? out.substring(0, out.length() - 1) : out;
  }

  private static String text(Value.Record r, String key) {
    return ((Value.Text) r.get(key)).value();
  }
}
