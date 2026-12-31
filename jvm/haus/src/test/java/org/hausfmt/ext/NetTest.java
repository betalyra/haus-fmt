package org.hausfmt.ext;

import static org.junit.jupiter.api.Assertions.assertEquals;
import static org.junit.jupiter.api.Assertions.assertThrows;
import static org.junit.jupiter.api.Assertions.assertTrue;

import java.util.List;
import java.util.Map;
import org.hausfmt.ErrorCode;
import org.hausfmt.Haus;
import org.hausfmt.HausException;
import org.hausfmt.HausPackage;
import org.hausfmt.Schema;
import org.hausfmt.Value;
import org.junit.jupiter.api.Test;

/** The official package @haus-fmt/net: built in, each of its types checking the rule in its schema. */
class NetTest {
  private static final Schema NET =
      Schema.parse("import @haus-fmt/net (Url, HttpUrl, Email, Ipv4, Ipv6, Ip)\ntype User = { home: HttpUrl, at: Ip }");

  @Test
  void builtIn() {
    assertTrue(HausPackage.official("@haus-fmt/net").isPresent());
    assertEquals(List.of("@haus-fmt/money", "@haus-fmt/geo", "@haus-fmt/net"),
        HausPackage.official().stream().map(HausPackage::name).toList());
  }

  @Test
  void eachTypeChecksItsRule() {
    Value ok = Haus.parse("{ home: HttpUrl(\"https://example.org/a?b#c\"), at: Ip(\"2001:db8::1\") }");
    assertEquals(ok, NET.decode("User", ok).value());
    Map<String, String> bad = Map.of(
        "Url", "example.org", "HttpUrl", "http:bla", "Email", "jan.@example.org", "Ipv4", "01.2.3.4", "Ipv6", "fe80::1%eth0", "Ip", "localhost");
    bad.forEach((type, text) -> {
      Value value = Value.variant(type, Value.string(text));
      HausException decoding = assertThrows(HausException.class, () -> NET.decode(type, value));
      assertEquals(ErrorCode.RULE_REJECTED, decoding.code(), decoding.getMessage());
      assertEquals("@haus-fmt/net@1#" + type, decoding.type());
      HausException encoding = assertThrows(HausException.class, () -> NET.type(type).encode(value));
      assertEquals(ErrorCode.CANNOT_ENCODE, encoding.code(), encoding.getMessage());
    });
  }
}
