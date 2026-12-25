package org.hausfmt;

import static org.junit.jupiter.api.Assertions.assertEquals;
import static org.junit.jupiter.api.Assertions.assertFalse;
import static org.junit.jupiter.api.Assertions.assertInstanceOf;
import static org.junit.jupiter.api.Assertions.assertNotEquals;
import static org.junit.jupiter.api.Assertions.assertNull;
import static org.junit.jupiter.api.Assertions.assertThrows;
import static org.junit.jupiter.api.Assertions.assertTrue;

import java.math.BigInteger;
import java.time.ZoneId;
import java.util.List;
import java.util.Map;
import java.util.function.Supplier;
import org.junit.jupiter.api.Test;
import org.junit.jupiter.api.function.Executable;

/**
 * Secrets stay hidden (spec §15, "Hiding"): the untyped decoder gives a {@link Value.Secret},
 * which shows {@code <redacted>}, which the writers that don't apply its schema refuse, and which
 * encoding with the schema writes in full.
 */
class SecretTest {
  private static final SchemaType CONFIG =
      Schema.parse("type Config = { name: String, key: Secret String }").type("Config");

  private static final Schema HOSTS = Schema.parse(String.join("\n",
      "import std/time (TimeZone)",
      "type Root = {",
      "  pin?: Secret Int,",
      "  map?: Secret (Map Int),",
      "  own?: Secret Own,",
      "  tag?: Secret < Known | Other >,",
      "  zone?: Secret TimeZone,",
      "  nested?: Array (Secret (Array (Secret Int))),",
      "}",
      "type Own = { word: String }",
      ""));

  record Own(String word) {
    Own {
      if (word.startsWith("hunter")) {
        throw new IllegalArgumentException("not a word: " + word);
      }
    }
  }

  sealed interface Tag permits Known, Other {}

  record Known() implements Tag {}

  record Other() implements Tag {}

  record Root(Secret<Integer> pin, Secret<Map<String, Integer>> map, Secret<Own> own, Secret<Tag> tag,
      Secret<ZoneId> zone, List<Secret<List<Secret<Integer>>>> nested) {}

  private static HausException fails(ErrorCode code, String path, String hidden, Executable run) {
    HausException e = assertThrows(HausException.class, run);
    assertEquals(code, e.code(), e.getMessage());
    assertEquals(path, e.path());
    for (String shown : new String[] {e.getMessage(), e.toString(), e.toJson()}) {
      assertFalse(shown.contains(hidden), shown);
    }
    assertNull(e.getCause());
    assertNull(e.type());
    assertEquals(0, e.getSuppressed().length);
    return e;
  }

  /** What the schema accepts and the host type can't hold is an error at the secret, with nothing of the value. */
  @Test
  void theTypedDecoderHidesSecretsItCantHold() {
    HausCodec<Root> codec = HOSTS.codec("Root", Root.class);
    assertEquals(7, codec.decode("{ pin: 7 }").pin().reveal());
    fails(ErrorCode.INVALID_SECRET, "$.pin", "99999", () -> codec.decode("{ pin: 9999999999 }"));
    fails(ErrorCode.INVALID_SECRET, "$.pin", "99999", () -> codec.fromJson("{\"pin\": \"9999999999\"}"));
    fails(ErrorCode.INVALID_SECRET, "$.map", "hunter", () -> codec.decode("{ map: { hunter2: 9999999999 } }"));
    fails(ErrorCode.INVALID_SECRET, "$.own", "hunter", () -> codec.decode("{ own: { word: \"hunter2\" } }"));
    fails(ErrorCode.INVALID_SECRET, "$.tag", "Hunter", () -> codec.decode("{ tag: Hunter2 }"));
    fails(ErrorCode.INVALID_SECRET, "$.zone", "Hunter", () -> codec.decode("{ zone: TimeZone(\"Hunter/Two\") }"));
    fails(ErrorCode.INVALID_SECRET, "$.nested[1]", "99999", () -> codec.decode("{ nested: [[1], [2, 9999999999]] }"));
    // The same as the decoder's own error at a secret.
    String reason = fails(ErrorCode.INVALID_SECRET, "$.pin", "hunter", () -> codec.decode("{ pin: \"hunter2\" }")).reason();
    assertEquals(reason, assertThrows(HausException.class, () -> codec.decode("{ pin: 9999999999 }")).reason());
    // Outside a secret the message may show the value.
    Schema plain = Schema.parse("type Root = { pin: Int }");
    record Plain(int pin) {}
    HausException e = assertThrows(HausException.class,
        () -> plain.codec("Root", Plain.class).decode("{ pin: 9999999999 }"));
    assertEquals(ErrorCode.OUT_OF_RANGE, e.code());
    assertEquals("$.pin", e.path());
  }

  /** A secret whose content can't be written is refused as any other, and invalid-secret where secrets are revealed. */
  @Test
  void theTypedEncoderHidesSecretsItCantWrite() {
    Schema schema = Schema.parse("type Root = { map: Secret (Map Int) }");
    record Big(Secret<Map<String, BigInteger>> map) {}
    Big big = new Big(Secret.of(Map.of("hunter2", BigInteger.TEN.pow(1000))));
    HausCodec<Big> codec = schema.codec("Root", Big.class);
    fails(ErrorCode.CANNOT_ENCODE, "$.map", "hunter", () -> codec.toValue(big));
    fails(ErrorCode.CANNOT_ENCODE, "$.map", "hunter", () -> codec.encode(big));
    fails(ErrorCode.CANNOT_ENCODE, "$.map", "hunter", () -> codec.toJson(big));
    fails(ErrorCode.INVALID_SECRET, "$.map", "hunter",
        () -> codec.encode(big, FormatOptions.PRETTY.withRevealSecrets(true)));
  }

  /** A revealed secret without a schema-based JSON form: neither its keys nor its tag are in the error. */
  @Test
  void theJsonWriterHidesSecretsItCantWrite() {
    SchemaType t = Schema.parse("type Root = { s: Secret (Map < Hunter { _tag: Int } >) }").type("Root");
    Value v = t.decode(Haus.parse("{ s: { hunter2: Hunter { _tag: 5 } } }"));
    fails(ErrorCode.INVALID_SECRET, "$.s", "hunter2",
        () -> t.toJson(v, DecodeOptions.DEFAULT.withRevealSecrets(true)));
  }

  @Test
  void hashCodesTellNothing() {
    assertEquals(Secret.of("a"), Secret.of("a"));
    assertNotEquals(Secret.of("a"), Secret.of("b"));
    assertEquals(Secret.of("a").hashCode(), Secret.of("a").hashCode());
    assertEquals(Secret.of("a").hashCode(), Secret.of("b").hashCode());
  }

  @Test
  void theUntypedDecoderHidesSecrets() {
    String text = "{ name: \"a\", key: \"hunter2\" }";
    List<Value> decoded = List.of(
        CONFIG.decode(Haus.parse(text)),
        CONFIG.fromJson("{\"name\": \"a\", \"key\": \"hunter2\"}"));
    for (Value v : decoded) {
      Value key = ((Value.Record) v).get("key");
      Value.Secret secret = assertInstanceOf(Value.Secret.class, key);
      assertEquals(Value.string("hunter2"), secret.reveal());
      assertEquals(Value.Kind.SECRET, key.kind());
      assertEquals("<redacted>", key.toString());
      assertFalse(v.toString().contains("hunter2"), v.toString());
      List<Supplier<String>> writers = List.of(
          () -> Haus.write(v), () -> Haus.canonical(v), () -> Haus.hash(v), () -> HausJson.toHausJson(v));
      for (Supplier<String> w : writers) {
        HausException e = assertThrows(HausException.class, w::get);
        assertEquals(ErrorCode.CANNOT_ENCODE, e.code(), e.getMessage());
        assertFalse(e.getMessage().contains("hunter2"), e.getMessage());
      }
      assertNotEquals(v, CONFIG.decode(Haus.parse(text)));
      // With the schema too, a secret is refused, at the secret, unless the program reveals secrets (spec §15).
      for (Supplier<Object> w : List.<Supplier<Object>>of(() -> CONFIG.encode(v), () -> CONFIG.toJson(v),
          () -> CONFIG.toJsonLines(List.of(v)), () -> CONFIG.encode(Haus.parse(text)))) {
        HausException e = assertThrows(HausException.class, w::get);
        assertEquals(ErrorCode.CANNOT_ENCODE, e.code(), e.getMessage());
        assertTrue(e.path().endsWith(".key"), e.path());
        assertFalse(e.getMessage().contains("hunter2"), e.getMessage());
      }
      // Revealed, it is written in full, and decodes again.
      DecodeOptions reveal = DecodeOptions.DEFAULT.withRevealSecrets(true);
      Value encoded = CONFIG.encode(v, reveal);
      assertTrue(Haus.write(encoded).contains("\"hunter2\""));
      assertTrue(CONFIG.toJson(v, reveal).contains("\"hunter2\""));
      assertTrue(CONFIG.toJsonLines(List.of(v), reveal).contains("\"hunter2\""));
      assertInstanceOf(Value.Secret.class, ((Value.Record) CONFIG.decode(encoded)).get("key"));
    }
  }
}
