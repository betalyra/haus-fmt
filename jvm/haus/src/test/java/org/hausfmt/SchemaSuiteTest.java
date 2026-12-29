package org.hausfmt;

import static org.junit.jupiter.api.Assertions.assertEquals;
import static org.junit.jupiter.api.Assertions.assertTrue;

import java.nio.charset.StandardCharsets;
import java.nio.file.Path;
import java.util.ArrayList;
import java.util.List;
import org.junit.jupiter.api.Test;

/**
 * The schema suites of test-suite/README.md: test-suite/schema (decoding and encoding, each schema
 * with and without its attributes), test-suite/schema/invalid, and the schema-based JSON cases of
 * test-suite/json.
 */
class SchemaSuiteTest {
  /** The suites write secrets back in full (spec §15, "Encoding a secret": the program's choice). */
  private static final DecodeOptions REVEAL = DecodeOptions.DEFAULT.withRevealSecrets(true);
  private static Value field(Value.Variant c, String key) {
    return c.payload().get(key);
  }

  private static String code(HausException e) {
    return e.code().code();
  }

  private static String path(HausException e) {
    return e.path() == null ? "$" : e.path();
  }

  @Test
  void schemaSuite() {
    Path dir = Suite.suite("schema");
    List<String> failures = new ArrayList<>();
    int count = 0;
    for (String name : Suite.names(dir, ".schema.haus")) {
      String text = Suite.text(dir.resolve(name + ".schema.haus"));
      List<Value.Variant> cases = Suite.cases(dir.resolve(name + ".cases.haus"));
      for (boolean without : new boolean[] {false, true}) {
        Schema s = Schema.compile(without ? Sources.of(text).withoutAttributes() : Sources.of(text));
        for (Value.Variant c : cases) {
          count++;
          String label = name + ": " + c.tag() + " " + Suite.str(c, "type") + " " + Haus.canonical(field(c, "input"))
              + (without ? " (without attributes)" : "");
          SchemaType t = s.type(Suite.str(c, "type"));
          Value input = field(c, "input");
          if (c.tag().equals("Ok")) {
            Value want = field(c, "output") != null ? field(c, "output") : input;
            try {
              // Secrets come back hidden (spec §15): revealed to compare, written in full by encode with revealSecrets.
              Value out = t.decode(input).reveal();
              if (!Haus.canonical(out).equals(Haus.canonical(want))) {
                failures.add(label + ": decoded as " + Haus.canonical(out));
                continue;
              }
              Value enc = t.encode(out, REVEAL);
              if (!Haus.canonical(enc).equals(Haus.canonical(out))) {
                failures.add(label + ": encoded as " + Haus.canonical(enc));
              }
              Haus.write(enc);
            } catch (HausException e) {
              failures.add(label + ": " + e.getMessage());
            }
          } else {
            String wantCode = Suite.str(c, "code");
            String wantPath = Suite.str(c, "path");
            HausException d = catching(() -> t.decode(input));
            if (d == null) {
              failures.add(label + ": decoded, expected " + wantCode);
              continue;
            }
            if (!code(d).equals(wantCode) || !path(d).equals(wantPath)) {
              failures.add(label + ": " + d.getMessage() + ", expected " + wantCode + " at " + wantPath);
            }
            HausException e = catching(() -> t.encode(input, REVEAL));
            String wantEncode = wantCode.equals("rule-rejected") ? "cannot-encode" : code(d);
            if (e == null || !code(e).equals(wantEncode) || !path(e).equals(path(d))) {
              failures.add(label + ": encoding fails with " + (e == null ? "nothing" : e.getMessage()));
            }
            for (HausException shows : e == null ? List.of(d) : List.of(d, e)) {
              if (!Suite.shown(c, shows).isEmpty()) {
                failures.add(label + ": shows " + Suite.shown(c, shows) + ": " + shows.getMessage());
              }
            }
          }
        }
      }
    }
    assertEquals(List.of(), failures, failures.size() + " of " + count + " cases failed");
    assertTrue(count > 100);
  }

  private static HausException catching(Runnable r) {
    try {
      r.run();
      return null;
    } catch (HausException e) {
      return e;
    }
  }

  @Test
  void invalidSchemas() {
    Path dir = Suite.suite("schema", "invalid");
    List<String> failures = new ArrayList<>();
    for (String name : Suite.names(dir, ".schema.haus")) {
      String want = Suite.text(dir.resolve(name + ".error")).trim();
      HausException e = catching(() -> Schema.parse(Suite.bytes(dir.resolve(name + ".schema.haus"))));
      if (e == null || !code(e).equals(want)) {
        failures.add(name + ": " + (e == null ? "accepted" : e.getMessage()) + ", expected " + want);
      }
    }
    assertEquals(List.of(), failures);
  }

  @Test
  void schemaBasedJson() {
    Path dir = Suite.suite("json");
    String text = Suite.text(dir.resolve("schema-based.schema.haus"));
    List<String> failures = new ArrayList<>();
    for (boolean without : new boolean[] {false, true}) {
      Schema s = Schema.compile(without ? Sources.of(text).withoutAttributes() : Sources.of(text));
      for (Value.Variant c : Suite.cases(dir.resolve("schema-based.cases.haus"))) {
        SchemaType t = s.type(Suite.str(c, "type"));
        if (field(c, "json") == null) {
          checkUnwritable(failures, t, c);
          continue;
        }
        String json = Suite.str(c, "json");
        String label = c.tag() + " " + t.name() + " " + (json.length() > 60 ? json.substring(0, 60) + "…" : json);
        Value got = null;
        HausException readError = null;
        try {
          got = t.fromJson(json).reveal();
        } catch (HausException e) {
          readError = e;
        }
        switch (c.tag()) {
          case "Ok": {
            try {
              String written = t.toJson(t.decode(field(c, "input")).reveal(), REVEAL);
              if (!HausJson.importJson(written).equals(HausJson.importJson(json))) {
                failures.add(label + ": wrote " + written);
              }
            } catch (HausException e) {
              failures.add(label + ": write: " + e.getMessage());
            }
            Value want = field(c, "output") != null ? field(c, "output") : field(c, "input");
            checkRead(failures, label, t, got, readError, want);
            break;
          }
          case "Read":
            checkRead(failures, label, t, got, readError, field(c, "output"));
            break;
          default: {
            String want = Suite.str(c, "code");
            if (readError == null || !code(readError).equals(want)) {
              failures.add(label + ": got " + (readError == null ? "a value" : readError.getMessage()) + ", want " + want);
            } else if (field(c, "path") != null && !path(readError).equals(Suite.str(c, "path"))) {
              failures.add(label + ": at " + path(readError) + ", want " + Suite.str(c, "path"));
            } else if (!Suite.shown(c, readError).isEmpty()) {
              failures.add(label + ": shows " + Suite.shown(c, readError) + ": " + readError.getMessage());
            }
          }
        }
      }
    }
    assertEquals(List.of(), failures);
  }

  /** An {@code Err} case with an {@code input}: it decodes, and can't be written as JSON. */
  private static void checkUnwritable(List<String> failures, SchemaType t, Value.Variant c) {
    String want = Suite.str(c, "code") + " " + Suite.str(c, "path");
    Value input = t.decode(field(c, "input")).reveal();
    HausException e = catching(() -> t.toJson(input, REVEAL));
    String got = e == null ? "written" : code(e) + " " + path(e);
    if (!got.equals(want)) {
      failures.add("Err " + t.name() + " " + Haus.canonical(field(c, "input")) + ": " + got + ", want " + want);
    }
  }

  private static void checkRead(List<String> failures, String label, SchemaType t, Value got, HausException error, Value want) {
    if (error != null) {
      failures.add(label + ": read: " + error.getMessage());
      return;
    }
    // The value read is a decoded value: encoding gives it back.
    Value encoded = t.encode(got, REVEAL);
    if (!encoded.equals(want)) {
      failures.add(label + ": read " + Haus.canonical(encoded) + ", want " + Haus.canonical(want));
    }
  }

  @Test
  void noJsonFormWarnings() {
    Schema s = Schema.parse("type Odd = < Odd { _tag: Int32 } | Fine { a: Int32 } >\n"
        + "type Rec = { _args: Int32 }\n"
        + "type Named = < N Rec >\n"
        + "type Nested = { items: Array (< In { _tag: String } >) }\n");
    List<String> got = new ArrayList<>();
    for (HausException w : s.warnings()) {
      if (w.code() == ErrorCode.NO_JSON_FORM) {
        got.add(w.getMessage());
      }
    }
    assertEquals(List.of(
        "1:14: Odd has a field named _tag, so it has no schema-based JSON form [no-json-form]",
        "3:16: N has a field named _args, so it has no schema-based JSON form [no-json-form]",
        "4:33: In has a field named _tag, so it has no schema-based JSON form [no-json-form]"), got);
    SchemaType odd = s.type("Odd");
    assertEquals(ErrorCode.NO_JSON_FORM, catching(() -> odd.toJson(Haus.parse("Odd { _tag: 1 }"))).code());
    assertEquals(ErrorCode.NO_JSON_FORM, catching(() -> odd.fromJson("{\"_tag\": \"Odd\"}")).code());
    assertEquals("Fine{a:1}", Haus.canonical(odd.fromJson("{\"_tag\": \"Fine\", \"a\": 1}").value()));
  }

  @Test
  void jsonPaths() {
    Schema s = Schema.parse("type Line = { sku: String, price: Decimal, key?: Secret String }\n"
        + "type Order = { items: Array Line, tags: Map Int32, maybe?: Maybe (Maybe Int32) }\n");
    SchemaType order = s.type("Order");
    String[][] tests = {
      {"{\"items\": [{\"sku\": \"a\", \"price\": \"1\"}, {\"sku\": \"b\", \"price\": 1}], \"tags\": {}}", "type-mismatch", "$.items[1].price"},
      {"{\"items\": [], \"tags\": {\"pt-BR\": \"x\"}}", "type-mismatch", "$.tags[\"pt-BR\"]"},
      {"{\"items\": [], \"tags\": {}, \"maybe\": {\"_tag\": \"Some\", \"value\": \"x\"}}", "type-mismatch", "$.maybe.value"},
      {"{\"items\": [{\"sku\": \"a\", \"price\": \"1\", \"key\": 7}], \"tags\": {}}", "invalid-secret", "$.items[0].key"},
    };
    for (String[] t : tests) {
      HausException e = catching(() -> order.fromJson(t[0]));
      assertEquals(t[1] + " " + t[2], e == null ? "none" : code(e) + " " + path(e), t[0]);
      assertTrue(!e.getMessage().contains("7") || !t[1].equals("invalid-secret"));
    }
  }

  /** The text limit counts the JSON as it is written (§16, "Limits"), before it is parsed: what an open record ignores too. */
  @Test
  void jsonTextLimit() {
    SchemaType r = Schema.parse("type R = { a: String }\n").type("R");
    String json = "{\"a\": \"\u00E9\", \"b\": 1}";
    for (int limit : new int[] {json.length(), json.length() - 1}) {
      DecodeOptions options = DecodeOptions.DEFAULT.withLimits(Limits.DEFAULT.withMaxTextLength(limit));
      HausException e = catching(() -> r.fromJson(json.getBytes(StandardCharsets.UTF_8), options));
      assertEquals(limit == json.length() ? "none" : "text-too-long 1:1", e == null ? "none" : code(e) + " " + e.line() + ":" + e.column());
    }
  }
}
