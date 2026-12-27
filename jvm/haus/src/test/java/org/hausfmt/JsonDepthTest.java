package org.hausfmt;

import static org.junit.jupiter.api.Assertions.assertEquals;
import static org.junit.jupiter.api.Assertions.assertFalse;
import static org.junit.jupiter.api.Assertions.assertThrows;

import java.nio.charset.StandardCharsets;
import java.util.LinkedHashMap;
import java.util.Map;
import java.util.concurrent.atomic.AtomicReference;
import java.util.function.Supplier;
import org.junit.jupiter.api.Test;

/**
 * The depth limit is that of the haus value (spec §7.3, §16 "Limits"), whichever way a value holds
 * another one, and however many brackets its JSON has. Reading JSON, decoding, encoding and writing
 * agree on it.
 */
class JsonDepthTest {
  private static final Schema SCHEMA = Schema.parse("""
      import std/time (Date)
      import std/uuid (Uuid)

      type Node = {
        int?: Int, date?: Date, uuid?: Uuid, any?: Any, record?: Node,
        maybe?: Maybe Node, twice?: Maybe (Maybe Node), array?: Array Node, map?: Map Node,
        maybeMap?: Maybe (Map Int), maybeAny?: Maybe Any, maybeArray?: Maybe (Array Int), box?: Maybe (Box Int),
        result?: Result Node Node, shape?: Shape, hidden?: Secret Node, maybeHidden?: Maybe (Secret Node),
      }
      type Box a = { value: a }
      type Shape = < Fields { node: Node } | Named Node | One (Map Int) | Two Int Node | Unit | ...More >
      type More = < Extra Int >
      type R = { s: Secret (Array Odd), o?: Odd }
      type Odd = < Odd { _tag: Int } | Even >
      """);

  /** Values of {@code Node}, each after its depth. */
  private static final String[] VALUES = """
      1 {}
      1 { int: 1 }
      2 { record: {} }
      2 { date: Date("2026-01-01") }
      2 { uuid: Uuid("01890a5d-ac96-774b-bcce-b302099a8057") }
      1 { maybe: None }
      2 { maybe: Some {} }
      2 { maybe: Some { int: 1 } }
      3 { maybe: Some { maybe: Some { int: 1 } } }
      2 { twice: Some(None) }
      3 { twice: Some(Some { int: 1 }) }
      2 { array: [] }
      3 { array: [{}] }
      2 { map: {} }
      3 { map: { k: {} } }
      2 { maybeMap: Some { k: 1 } }
      3 { maybeArray: Some([]) }
      2 { box: Some { value: 1 } }
      2 { result: Ok { int: 1 } }
      1 { shape: Unit }
      3 { shape: Fields { node: {} } }
      2 { shape: Named {} }
      2 { shape: Named { int: 1 } }
      2 { shape: One { k: 1 } }
      2 { shape: Extra(1) }
      3 { shape: Two(1, {}) }
      1 { shape: New }
      2 { shape: New { x: 1 } }
      3 { shape: New([]) }
      1 { any: 1 }
      1 { any: T }
      2 { any: [] }
      2 { any: {} }
      2 { any: T { a: 1 } }
      3 { any: T([]) }
      2 { maybeAny: Some { a: 1 } }
      3 { maybeAny: Some([]) }
      3 { maybeAny: Some(T { a: 1 }) }
      2 { hidden: { int: 1 } }
      2 { maybeHidden: Some { int: 1 } }
      """.split("\n");

  private static final DecodeOptions REVEAL = DecodeOptions.DEFAULT.withRevealSecrets(true);

  @Test
  void theLimitIsOfTheValue() {
    SchemaType type = SCHEMA.type("Node");
    for (int limit : new int[] {1, 2, 3, 8}) {
      DecodeOptions limited = REVEAL.withLimits(Limits.DEFAULT.withMaxDepth(limit));
      for (String line : VALUES) {
        String text = line.substring(2);
        int itsDepth = line.charAt(0) - '0';
        for (int depth = Math.max(limit, itsDepth); depth <= limit + 1; depth++) {
          int around = depth - itsDepth;
          Value v = Haus.parse("{ record: ".repeat(around) + text + " }".repeat(around));
          byte[] json = type.toJson(v, REVEAL).getBytes(StandardCharsets.UTF_8);
          Map<String, Supplier<Value>> runs = new LinkedHashMap<>();
          runs.put("fromJson", () -> type.fromJson(json, limited).reveal());
          runs.put("decode", () -> type.decode(v, limited).reveal());
          runs.put("encode", () -> type.encode(v, limited));
          runs.put("toJson", () -> type.toJson(v, limited).isEmpty() ? null : v);
          // The level too many of `hidden` is inside the secret.
          ErrorCode code = text.contains("hidden:") ? ErrorCode.INVALID_SECRET : ErrorCode.NESTING_TOO_DEEP;
          for (Map.Entry<String, Supplier<Value>> run : runs.entrySet()) {
            String what = run.getKey() + " " + text + " at " + limit;
            if (depth == limit) {
              assertEquals(v, run.getValue().get(), what);
            } else {
              assertEquals(code, assertThrows(HausException.class, run.getValue()::get, what).code(), what);
            }
          }
        }
      }
    }
  }

  /** {@code Some { … }} and the like nested to the supported depth, on a stack of 512 KiB. */
  @Test
  void recordPayloadsOnASmallStack() throws InterruptedException {
    SchemaType type = SCHEMA.type("Node");
    for (String link : new String[] {"maybe: Some", "result: Ok", "shape: Named", "maybeHidden: Some", "maybeAny: Some"}) {
      int n = Limits.MAX_SUPPORTED_DEPTH - 1;
      Value v = Haus.parse(("{ " + link + " ").repeat(n) + "{}" + " }".repeat(n));
      AtomicReference<Throwable> failed = new AtomicReference<>();
      Thread t = new Thread(null, () -> {
        try {
          assertEquals(v, type.decode(v).reveal());
          assertEquals(v, type.fromJson(type.toJson(v, REVEAL)).reveal());
        } catch (Throwable e) {
          failed.set(e);
        }
      }, "small-stack", 512 << 10);
      t.start();
      t.join();
      if (failed.get() != null) {
        throw new AssertionError(link, failed.get());
      }
    }
  }

  /**
   * What a secret holds may have no JSON form: then the error is at the secret and says nothing of
   * it (spec §15, §16.3).
   */
  @Test
  void secretWithoutJsonForm() {
    SchemaType type = SCHEMA.type("R");
    HausException inside = assertThrows(HausException.class,
        () -> type.toJson(Haus.parse("{ s: [Even, Odd { _tag: 42 }] }"), REVEAL));
    assertEquals(ErrorCode.INVALID_SECRET, inside.code());
    assertEquals("$.s", inside.path());
    assertFalse(inside.getMessage().contains("_tag"));
    HausException outside = assertThrows(HausException.class,
        () -> type.toJson(Haus.parse("{ s: [], o: Odd { _tag: 42 } }"), REVEAL));
    assertEquals(ErrorCode.NO_JSON_FORM, outside.code());
    assertEquals("$.o", outside.path());
  }
}
