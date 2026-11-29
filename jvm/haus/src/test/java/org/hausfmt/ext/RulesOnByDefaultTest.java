package org.hausfmt.ext;

import static org.junit.jupiter.api.Assertions.assertEquals;
import static org.junit.jupiter.api.Assertions.assertThrows;

import java.util.List;
import org.hausfmt.ErrorCode;
import org.hausfmt.Haus;
import org.hausfmt.HausException;
import org.hausfmt.Schema;
import org.hausfmt.SchemaPackage;
import org.hausfmt.Sources;
import org.hausfmt.Value;
import org.hausfmt.ext.money.MoneyCodecs;
import org.junit.jupiter.api.Test;

/**
 * The official packages' rules are on by default (spec/packages.md §6): on every value of their
 * types, through other types and other packages, with or without codecs, and off only for a
 * package taken shape-only.
 */
class RulesOnByDefaultTest {
  private static final String ORDERS = "import @haus-fmt/money@1 (Money)\ntype Order = { total: Money, lines: Array Line }\n"
      + "type Line = { price: Maybe Money }";

  private static HausException rejected(Schema s, String text) {
    HausException e = assertThrows(HausException.class, () -> s.decode("Order", Haus.parse(text)));
    assertEquals(ErrorCode.RULE_REJECTED, e.code(), e.getMessage());
    assertEquals(MoneyCodecs.CURRENCY_ID, e.type(), e.getMessage());
    return e;
  }

  @Test
  void everywhereATypeIsReached() {
    Schema s = Schema.parse(ORDERS);
    assertEquals("$.lines[0].price[0][1]",
        rejected(s, "{ total: Money(1, EUR), lines: [{ price: Some(Money(1, Eur)) }] }").path());
    assertEquals("$.total[1]", rejected(s.withCodec(MoneyCodecs.MONEY), "{ total: Money(1, Eu), lines: [] }").path());
  }

  @Test
  void throughAnotherPackage() {
    SchemaPackage shop = SchemaPackage.of("{ name: \"@acme/shop\", version: \"1.0.0\" }",
        "import @haus-fmt/money@1 (Money)\ntype Price = { amount: Money }");
    Schema s = Schema.compile(Sources.of("import @acme/shop@1 (Price)\ntype Order = { p: Price }").withPackage(shop));
    HausException e = rejected(s, "{ p: { amount: Money(1, Bitcoin) } }");
    assertEquals("$.p.amount[1]", e.path());
    assertEquals(List.of("@acme/shop", "@haus-fmt/money"), s.packages().stream().map(SchemaPackage::name).toList());
  }

  @Test
  void offForAPackageTakenShapeOnly() {
    Schema s = Schema.compile(Sources.of(ORDERS).withPackage(SchemaPackage.official("@haus-fmt/money").orElseThrow().shapeOnly()));
    Value v = Haus.parse("{ total: Money(1, Bitcoin), lines: [] }");
    assertEquals(v, s.decode("Order", v));
  }
}
