package org.hausfmt;

import static org.junit.jupiter.api.Assertions.assertEquals;
import static org.junit.jupiter.api.Assertions.assertFalse;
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
 * Secrets stay hidden (spec §15, "Hiding"): the untyped decoder gives a {@link Decoded}, which shows
 * {@code <redacted>}, is no {@link Value}, and gives its value in full by an explicit call only.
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
    HausCodec<Big> revealing = HausCodec.of(schema.type("Root"), Big.class, DecodeOptions.DEFAULT.withRevealSecrets(true));
    fails(ErrorCode.INVALID_SECRET, "$.map", "hunter", () -> revealing.encode(big));
  }

  /** A revealed secret without a schema-based JSON form: neither its keys nor its tag are in the error. */
  @Test
  void theJsonWriterHidesSecretsItCantWrite() {
    SchemaType t = Schema.parse("type Root = { s: Secret (Map < Hunter { _tag: Int } >) }").type("Root");
    Value v = t.decode(Haus.parse("{ s: { hunter2: Hunter { _tag: 5 } } }")).reveal();
    fails(ErrorCode.INVALID_SECRET, "$.s", "hunter2",
        () -> t.toJson(v, DecodeOptions.DEFAULT.withRevealSecrets(true)));
  }

  /**
   * What stands where the type has a {@code Secret} is one, though the encoders take plain values:
   * each refuses it, at the outermost {@code Secret}, and shows no part of it.
   */
  @Test
  void aPlainValueAtASecretIsRefused() {
    Schema s = Schema.parse("""
        type Field = { n: Int, k: Secret String }
        type List = Array (Secret String)
        type Keys = Map (Secret String)
        type Perhaps = Maybe (Secret String)
        type Args = < Pair Int (Secret String) | Login { k: Secret String } >
        type Box a = { value: a }
        type Generic = Box (Secret String)
        type Tree = { k?: Secret String, kids: Array Tree }
        type Name = Secret String
        type Named = { k: Name }
        type Twice = Secret Name
        type Inner = { i: Secret (Map (Secret String)) }
        type Wrong = { k: Secret Int }
        """);
    String[][] tests = {
      {"Field", "{ n: 1, k: \"hunter2\" }", "$.k"},
      {"List", "[\"hunter2\"]", "$[0]"},
      {"Keys", "{ a: \"hunter2\" }", "$.a"},
      {"Perhaps", "Some(\"hunter2\")", "$[0]"},
      {"Args", "Pair(1, \"hunter2\")", "$[1]"},
      {"Args", "Login { k: \"hunter2\" }", "$.k"},
      {"Generic", "{ value: \"hunter2\" }", "$.value"},
      {"Tree", "{ kids: [{ kids: [] }, { k: \"hunter2\", kids: [] }] }", "$.kids[1].k"},
      {"Named", "{ k: \"hunter2\" }", "$.k"},
      {"Twice", "\"hunter2\"", "$"},
      {"Inner", "{ i: { hunter2: \"hunter2\" } }", "$.i"},
      {"Wrong", "{ k: \"hunter2\" }", "$.k"},
    };
    DecodeOptions options = DecodeOptions.DEFAULT;
    for (String[] t : tests) {
      SchemaType type = s.type(t[0]);
      Value v = Haus.parse(t[1]);
      String line = "$[0]" + t[2].substring(1);
      StringBuilder out = new StringBuilder();
      fails(ErrorCode.CANNOT_ENCODE, t[2], "hunter", () -> type.encode(v));
      fails(ErrorCode.CANNOT_ENCODE, t[2], "hunter", () -> type.toJson(v));
      fails(ErrorCode.CANNOT_ENCODE, t[2], "hunter", () -> type.toJson(v, options, out));
      fails(ErrorCode.CANNOT_ENCODE, line, "hunter", () -> type.toJsonLines(List.of(v)));
      fails(ErrorCode.CANNOT_ENCODE, line, "hunter", () -> type.toJsonLines(List.of(v), options, out));
      assertFalse(out.toString().contains("hunter"), out.toString());
      if (t[0].equals("Wrong")) {
        continue;
      }
      HausCodec<Decoded> codec = HausCodec.of(type, Decoded.class, options);
      Decoded d = type.decode(v);
      fails(ErrorCode.CANNOT_ENCODE, t[2], "hunter", () -> codec.toValue(d));
      fails(ErrorCode.CANNOT_ENCODE, t[2], "hunter", () -> codec.encode(d));
      fails(ErrorCode.CANNOT_ENCODE, t[2], "hunter", () -> codec.toJson(d));
    }
  }

  /** Inside {@code Some} and other tags too, read from haus text or from JSON. */
  @Test
  void printingHidesSecretsInsideTags() {
    Schema s = Schema.parse("""
        type M = { m: Maybe (Secret String), n: Maybe (Maybe (Secret String)) }
        type T = < Key (Secret String) | Pair Int32 (Secret String) >
        type R = Result (Secret String) (Array (Secret String))
        """);
    String[][] tests = {
      {"M", "{ m: Some(\"hunter2\"), n: Some(Some(\"hunter2\")) }", "{\"m\": \"hunter2\", \"n\": {\"_tag\": \"Some\", \"value\": \"hunter2\"}}"},
      {"T", "Key(\"hunter2\")", "{\"_tag\": \"Key\", \"value\": \"hunter2\"}"},
      {"T", "Pair(1, \"hunter2\")", "{\"_tag\": \"Pair\", \"values\": [1, \"hunter2\"]}"},
      {"R", "Err(\"hunter2\")", "{\"_tag\": \"Err\", \"value\": \"hunter2\"}"},
      {"R", "Ok([\"hunter2\"])", "{\"_tag\": \"Ok\", \"value\": [\"hunter2\"]}"},
    };
    for (String[] t : tests) {
      SchemaType type = s.type(t[0]);
      for (Decoded v : List.of(type.decode(Haus.parse(t[1])), type.fromJson(t[2]))) {
        assertEquals(t[1].replace("\"hunter2\"", "<redacted>"), v.toString());
        assertTrue(v.holdsSecrets());
        assertFalse(assertThrows(IllegalStateException.class, v::value).getMessage().contains("hunter"));
        assertEquals(Haus.parse(t[1]), type.encode(v.reveal(), DecodeOptions.DEFAULT.withRevealSecrets(true)));
      }
    }
  }

  /** With secrets revealed too, a wrong tag, number or key inside one is an error at the secret that quotes nothing. */
  @Test
  void errorsInsideARevealedSecret() {
    SchemaType t = Schema.parse("type R = { t?: Secret (closed < A | B Int8 >), n?: Secret Int8, r?: Secret (closed { a: Int }) }").type("R");
    DecodeOptions reveal = DecodeOptions.DEFAULT.withRevealSecrets(true);
    for (String[] c : new String[][] {{"t: Hunter2", "$.t"}, {"t: B(99999)", "$.t"}, {"n: 99999", "$.n"}, {"r: { a: 1, hunter2: 1 }", "$.r"}}) {
      Value v = Haus.parse("{ " + c[0] + " }");
      for (Executable run : List.<Executable>of(() -> t.encode(v, reveal), () -> t.toJson(v, reveal), () -> t.decode(v))) {
        HausException e = fails(ErrorCode.INVALID_SECRET, c[1], "unter2", run);
        assertFalse(e.getMessage().contains("99999"), e.getMessage());
      }
    }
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
    List<Decoded> decoded = List.of(
        CONFIG.decode(Haus.parse(text)),
        CONFIG.fromJson("{\"name\": \"a\", \"key\": \"hunter2\"}"),
        CONFIG.fromJsonLines("{\"name\": \"a\", \"key\": \"hunter2\"}").get(0));
    for (Decoded d : decoded) {
      assertEquals("{ name: \"a\", key: <redacted> }", d.toString());
      assertEquals(List.of("$.key"), d.secrets());
      assertEquals(CONFIG.decode(Haus.parse(text)), d);
      Decoded other = CONFIG.decode(Haus.parse("{ name: \"a\", key: \"other\" }"));
      assertNotEquals(other, d);
      assertEquals(other.hashCode(), d.hashCode());
      Value v = d.reveal();
      assertEquals(Haus.parse(text), v);
      // With the schema, a secret is refused, at the secret, unless the program reveals secrets (spec §15).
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
      assertTrue(CONFIG.decode(encoded).holdsSecrets());
    }
  }

  /** Where the secrets are, also behind names, in maps and in payloads, and nothing where the data has none. */
  @Test
  void thePlacesOfSecrets() {
    SchemaType t = Schema.parse("""
        type Root = { vault: Map Key, c?: C, plain?: Tree, m?: Maybe Key }
        type Key = Secret String
        type C = < Login { user: String, pass: Key } | Pair Key Int | Open >
        type Tree = { kids: Array Tree }
        """).type("Root");
    Decoded d = t.decode(Haus.parse("{ vault: { a: \"x\", \"b c\": \"y\" }, c: Login { user: \"u\", pass: \"z\" }, plain: { kids: [] }, extra: 1 }"));
    assertEquals(List.of("$.vault.a", "$.vault[\"b c\"]", "$.c.pass"), d.secrets());
    assertEquals("{ vault: { a: <redacted>, \"b c\": <redacted> }, c: Login { user: \"u\", pass: <redacted> }, plain: { kids: [] } }",
        d.toString());
    assertEquals(List.of("$.c[0]", "$.m[0]"), t.decode(Haus.parse("{ vault: {}, c: Pair(\"p\", 1), m: Some(\"q\") }")).secrets());
    Decoded none = t.decode(Haus.parse("{ vault: {}, c: Unknown(\"p\"), m: None }"));
    assertFalse(none.holdsSecrets());
    assertEquals(none.reveal(), none.value());
  }

  /** As a host type, a type that holds a secret is a Decoded, never a Value. */
  @Test
  void hostTypesHideSecrets() {
    HausCodec<Decoded> codec = HausCodec.of(CONFIG, Decoded.class);
    Decoded d = codec.decode("{ name: \"a\", key: \"hunter2\" }");
    assertEquals("{ name: \"a\", key: <redacted> }", d.toString());
    fails(ErrorCode.CANNOT_ENCODE, "$.key", "hunter", () -> codec.encode(d));
    assertThrows(IllegalArgumentException.class, () -> HausCodec.of(CONFIG, Value.class));
    assertThrows(IllegalArgumentException.class, () -> HausCodec.of(CONFIG, Value.Record.class));
  }

  /** Secrets directly around one another, at each level of the deepest value, don't take the stack. */
  @Test
  void manySecretsAtEachLevel() throws Exception {
    SchemaType t = Schema.parse("type T = " + "Secret (".repeat(127) + "Array T" + ")".repeat(127)).type("T");
    Value v = Haus.parse("[".repeat(256) + "]".repeat(256));
    DecodeOptions reveal = DecodeOptions.DEFAULT.withRevealSecrets(true);
    Throwable[] failure = new Throwable[1];
    Thread small = new Thread(null, () -> {
      assertEquals(v, t.decode(v).reveal());
      assertEquals(v, t.encode(v, reveal));
      assertEquals(v, t.fromJson(t.toJson(v, reveal)).reveal());
      assertEquals("<redacted>", t.decode(v).toString());
    }, "small", 512 << 10);
    small.setUncaughtExceptionHandler((thread, e) -> failure[0] = e);
    small.start();
    small.join();
    assertNull(failure[0]);
  }
}
