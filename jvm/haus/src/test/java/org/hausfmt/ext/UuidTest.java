package org.hausfmt.ext;

import static org.junit.jupiter.api.Assertions.assertEquals;
import static org.junit.jupiter.api.Assertions.assertFalse;
import static org.junit.jupiter.api.Assertions.assertThrows;
import static org.junit.jupiter.api.Assertions.assertTrue;

import java.util.List;
import java.util.Locale;
import java.util.Map;
import java.util.UUID;
import java.util.stream.Stream;
import org.hausfmt.ErrorCode;
import org.hausfmt.Haus;
import org.hausfmt.HausCodec;
import org.hausfmt.HausException;
import org.hausfmt.Schema;
import org.hausfmt.SchemaType;
import org.hausfmt.Value;
import org.hausfmt.ext.uuid.UuidCodecs;
import org.junit.jupiter.api.DynamicTest;
import org.junit.jupiter.api.Test;
import org.junit.jupiter.api.TestFactory;

/** The standard module std/uuid: the rule in its schema, and its codecs. */
class UuidTest {
  private static final String ID = "0190c7a8-5b6e-7d3f-9a41-6c2e8f1b0d57";

  private static final Schema UUIDS = Schema.parse("import std/uuid (Uuid)\ntype User = { id: Uuid, friends: Array Uuid }");

  private static boolean valid(String s) {
    try {
      UUIDS.decode("Uuid", Value.variant("Uuid", Value.string(s)));
      return true;
    } catch (HausException e) {
      assertEquals(ErrorCode.RULE_REJECTED, e.code(), e.getMessage());
      return false;
    }
  }

  @Test
  void theLowercaseTextFormOfAnyVersion() {
    for (String s : List.of(ID, "00000000-0000-0000-0000-000000000000", "ffffffff-ffff-ffff-ffff-ffffffffffff")) {
      assertTrue(valid(s), s);
    }
    for (char v : "0123456789abcdef".toCharArray()) {
      assertTrue(valid("0190c7a8-5b6e-" + v + "d3f-" + v + "a41-6c2e8f1b0d57"));
    }
    for (String s :
        List.of(
            ID.toUpperCase(Locale.ROOT),
            "{" + ID + "}",
            "urn:uuid:" + ID,
            ID.replace("-", ""),
            ID.substring(1),
            ID + "0",
            " " + ID,
            ID + "\n",
            ID.substring(0, 35) + "٧",
            "",
            "0190c7a-85b6e-7d3f-9a41-6c2e8f1b0d57",
            ID.replaceFirst("-", "0"),
            ID.replaceFirst("d", "g"))) {
      assertFalse(valid(s), s);
    }
  }

  @Test
  void decodesToTheTextOrAUuid() {
    HausCodec<UUID> defaultUuid = UUIDS.codec("Uuid", UUID.class);
    HausCodec<String> text = UUIDS.withCodec(UuidCodecs.TEXT).codec("Uuid", String.class);
    HausCodec<UUID> uuid = UUIDS.withCodec(UuidCodecs.UUID).codec("Uuid", UUID.class);
    String v = "Uuid(\"" + ID + "\")";
    assertEquals(UUID.fromString(ID), defaultUuid.decode(v));
    assertEquals(v, Haus.canonical(defaultUuid.toValue(UUID.fromString(ID))));
    assertEquals(ID, text.decode(v));
    assertEquals(UUID.fromString(ID), uuid.decode(v));
    assertEquals(v, Haus.canonical(text.toValue(ID)));
    assertEquals("Uuid(\"ffffffff-ffff-ffff-ffff-ffffffffffff\")", Haus.canonical(uuid.toValue(new UUID(-1L, -1L))));
  }

  @Test
  void encodeChecksTheRule() {
    HausCodec<String> text = UUIDS.withCodec(UuidCodecs.TEXT).codec("Uuid", String.class);
    HausException e = assertThrows(HausException.class, () -> text.toValue(ID.toUpperCase(Locale.ROOT)));
    assertEquals(ErrorCode.CANNOT_ENCODE, e.code());
  }

  @Test
  void appliesInsideImportedTypesAtTheUuidsPlace() {
    SchemaType user = UUIDS.withCodec(UuidCodecs.TEXT).type("User");
    String upper = ID.toUpperCase(Locale.ROOT);
    HausException e = assertThrows(HausException.class,
        () -> user.decode(Haus.parse("{ id: Uuid(\"" + ID + "\"), friends: [Uuid(\"" + upper + "\")] }")));
    assertEquals(ErrorCode.RULE_REJECTED, e.code(), e.getMessage());
    assertEquals("$.friends[0]", e.path(), e.getMessage());
    assertEquals(UuidCodecs.UUID_ID, e.type(), e.getMessage());
    assertTrue(e.toJson().contains("\"type\":\"std/uuid#Uuid\""), e.toJson());
  }
}
