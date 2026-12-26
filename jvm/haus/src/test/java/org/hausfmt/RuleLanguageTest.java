package org.hausfmt;

import static org.junit.jupiter.api.Assertions.assertEquals;
import static org.junit.jupiter.api.Assertions.assertFalse;
import static org.junit.jupiter.api.Assertions.assertNull;
import static org.junit.jupiter.api.Assertions.assertThrows;
import static org.junit.jupiter.api.Assertions.assertTrue;

import java.io.ByteArrayInputStream;
import java.nio.charset.StandardCharsets;
import java.util.List;
import java.util.Map;
import java.util.stream.Collectors;
import org.junit.jupiter.api.Test;
import org.junit.jupiter.api.function.Executable;

/**
 * The rules of a schema file (spec/rules.md) on every path a value takes: decoding haus text,
 * values, streams, schema-based JSON and JSON Lines, encoding, inside a {@code Secret}, around
 * codecs, and in an imported file; and their load errors.
 */
class RuleLanguageTest {
  private static final String POS = """
      type Pos = closed < Pos Int32 >
        by "test"
        where Pos(n): n >= 0 otherwise "negative"
        ok  Pos(1)
        bad Pos(-1)
      """;

  private static final Schema SCHEMA = Schema.parse(POS + """
      type Doc = { at: Pos, key?: Secret Pos }
      type Log = Stream Pos
      type Alias = Pos
      """);

  private static HausException fails(ErrorCode code, Executable e) {
    HausException x = assertThrows(HausException.class, e);
    assertEquals(code, x.code(), x.getMessage());
    return x;
  }

  private static void rejected(String path, Executable e) {
    HausException x = fails(ErrorCode.RULE_REJECTED, e);
    assertEquals(path, x.path());
    assertEquals("negative", x.reason());
    assertEquals(SCHEMA.type("Pos").id(), x.type());
  }

  @Test
  void decodingText() {
    SchemaType doc = SCHEMA.type("Doc");
    assertEquals(Haus.parse("{ at: Pos(1) }"), doc.decode(Haus.parse("{ at: Pos(1) }")).value());
    rejected("$.at", () -> doc.decode(Haus.parse("{ at: Pos(-1) }")));
    rejected("$", () -> SCHEMA.decode("Pos", Haus.parse("Pos(-1)")));
    // The rule of another type, at $: an alias has no rule of its own.
    rejected("$", () -> SCHEMA.decode("Alias", Haus.parse("Pos(-1)")));
    // The shape first: a shape error is reported, not the rule.
    fails(ErrorCode.OUT_OF_RANGE, () -> SCHEMA.decode("Pos", Haus.parse("Pos(2147483648)")));
  }

  @Test
  void theErrorsJson() {
    HausException x = assertThrows(HausException.class, () -> SCHEMA.decode("Doc", Haus.parse("{ at: Pos(-1) }")));
    String json = x.toJson();
    assertTrue(json.contains("\"code\":\"rule-rejected\""), json);
    assertTrue(json.contains("\"path\":\"$.at\""), json);
    assertTrue(json.contains("\"type\":\"./schema#Pos\""), json);  // the id of a type of a schema from text
    assertTrue(json.contains("\"message\":\"negative\""), json);
    assertFalse(json.contains("\"rule\""), json);
  }

  @Test
  void streams() {
    SchemaType log = SCHEMA.type("Log");
    rejected("$[1]", () -> log.decodeAll(List.of(Haus.parse("Pos(1)"), Haus.parse("Pos(-1)"))));
    byte[] text = "Pos(1),\nPos(-1),\n".getBytes(StandardCharsets.UTF_8);
    rejected("$[1]", () -> log.decodeStream(new ByteArrayInputStream(text), StreamOptions.DEFAULT)
        .collect(Collectors.toList()));
  }

  @Test
  void schemaBasedJson() {
    SchemaType doc = SCHEMA.type("Doc");
    assertEquals(Haus.parse("{ at: Pos(2) }"), doc.fromJson("{\"at\":{\"_tag\":\"Pos\",\"value\":2}}").value());
    rejected("$.at", () -> doc.fromJson("{\"at\":{\"_tag\":\"Pos\",\"value\":-1}}"));
    rejected("$[1]", () -> SCHEMA.type("Log").fromJsonLines("{\"_tag\":\"Pos\",\"value\":1}\n{\"_tag\":\"Pos\",\"value\":-3}\n"));
  }

  @Test
  void encoding() {
    SchemaType pos = SCHEMA.type("Pos");
    Value bad = Value.variant("Pos", Value.number(-1));
    HausException x = fails(ErrorCode.CANNOT_ENCODE, () -> pos.encode(bad));
    assertEquals("$", x.path());
    fails(ErrorCode.CANNOT_ENCODE, () -> pos.toJson(bad));
    assertEquals("{\"_tag\":\"Pos\",\"value\":1}", pos.toJson(Value.variant("Pos", Value.number(1))));
  }

  @Test
  void insideASecret() {
    HausException x = fails(ErrorCode.INVALID_SECRET,
        () -> SCHEMA.decode("Doc", Haus.parse("{ at: Pos(1), key: Pos(-1) }")));
    assertEquals("$.key", x.path());
    assertNull(x.type());
    assertFalse(x.getMessage().contains("negative"), x.getMessage());
  }

  @Test
  void codecsComeAfterTheRule() {
    Codec<Integer> codec = Codec.of(SCHEMA.type("Pos").id(), Integer.class, v -> {
      int n = Integer.parseInt(((Value.Number) ((Value.Variant) v).get(0)).literal());
      if (n == 5) {
        throw new IllegalArgumentException("five");
      }
      return n;
    }, n -> Value.variant("Pos", Value.number(n)));
    Schema withCodec = SCHEMA.withCodec(codec);
    rejected("$.at", () -> withCodec.decode("Doc", Haus.parse("{ at: Pos(-1) }")));
    fails(ErrorCode.CODEC_REJECTED, () -> withCodec.decode("Doc", Haus.parse("{ at: Pos(5) }")));
    assertEquals(Haus.parse("{ at: Pos(4) }"), withCodec.decode("Doc", Haus.parse("{ at: Pos(4) }")).value());
  }

  @Test
  void anImportedFilesRules() {
    Schema s = Schema.compile(Sources.of("main.schema.haus", Map.of(
        "main.schema.haus", "import ./types (Pos)\ntype Doc = { at: Pos }",
        "types.schema.haus", POS)));
    HausException x = fails(ErrorCode.RULE_REJECTED, () -> s.decode("Doc", Haus.parse("{ at: Pos(-2) }")));
    assertEquals("$.at", x.path());
    assertEquals("negative", x.reason());
    // A rule's error in an imported file is reported at the import, with its place there.
    HausException load = fails(ErrorCode.RULE_INVALID, () -> Schema.compile(Sources.of("main.schema.haus", Map.of(
        "main.schema.haus", "import ./types (Pos)\ntype Doc = { at: Pos }",
        "types.schema.haus", POS.replace("n >= 0", "n >= \"0\"")))));
    assertEquals(1, load.line());
  }

  @Test
  void loadErrors() {
    HausException x = fails(ErrorCode.RULE_INVALID, () -> Schema.parse(POS.replace("Pos(n)", "Pos(s, t)")));
    assertEquals(3, x.line());
    fails(ErrorCode.SCHEMA_SYNTAX, () -> Schema.parse(POS.replace("by \"test\"", "")));
    fails(ErrorCode.RULE_TOO_LARGE, () -> Schema.parse(POS.replace("n >= 0", "n >= " + "(".repeat(129) + "0"
        + ")".repeat(129))));
    fails(ErrorCode.RULE_INVALID, () -> Schema.parse("fn unused() = 1\n" + POS));
    // A word can't be a type parameter.
    fails(ErrorCode.SCHEMA_SYNTAX, () -> Schema.parse("type T in = < A in >"));
  }

  @Test
  void stringsByCodePoints() {
    Schema s = Schema.parse("""
        type Word = closed < Word String >
          by "test"
          where Word(w): len(w) <= 2 otherwise "long", w is alpha* | "😀"*0..2
          ok  Word("ab")
          bad Word("abc")
        """);
    assertEquals(Haus.parse("Word(\"😀😀\")"), s.decode("Word", Haus.parse("Word(\"😀😀\")")).value());
    fails(ErrorCode.RULE_REJECTED, () -> s.decode("Word", Haus.parse("Word(\"😀😀😀\")")));
  }

  @Test
  void aChainOf96OperationsLoadsAndEvaluates() {
    // len(s) + -1 + … > 0 with t terms takes t + 2 operations (rules.md §7.4).
    String terms = " + -1".repeat(94);
    Schema s = Schema.parse("type T = closed < T String >\n  by \"test\"\n  where T(s): len(s)" + terms
        + " > 0 otherwise \"short\"\n  ok T(\"a\")\n  bad T(\"b\")\n");
    assertEquals(Haus.parse("T(\"" + "a".repeat(95) + "\")"), s.decode("T", Haus.parse("T(\"" + "a".repeat(95) + "\")")).value());
    HausException x = fails(ErrorCode.RULE_REJECTED, () -> s.decode("T", Haus.parse("T(\"" + "a".repeat(94) + "\")")));
    assertEquals("short", x.reason());
    fails(ErrorCode.RULE_TOO_LARGE, () -> Schema.parse("type T = closed < T String >\n  by \"test\"\n  where T(s): len(s)"
        + terms + " + -1 > 0\n  ok T(\"a\")\n  bad T(\"b\")\n"));
  }

  @Test
  void schemasWithoutRulesAreUnchanged() {
    Schema s = Schema.parse("type P = closed < P Int32 >\ntype D = { at: P }");
    assertEquals(Haus.parse("{ at: P(-1) }"), s.decode("D", Haus.parse("{ at: P(-1) }")).value());
    assertNull(s.type("P").typ().inst.typeRule);
  }
}
