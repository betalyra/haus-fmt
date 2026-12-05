package org.hausfmt.ext;

import static org.junit.jupiter.api.Assertions.assertEquals;
import static org.junit.jupiter.api.Assertions.assertThrows;
import static org.junit.jupiter.api.DynamicTest.dynamicTest;

import java.nio.charset.StandardCharsets;
import java.util.stream.Stream;
import org.hausfmt.DecodeOptions;
import org.hausfmt.ErrorCode;
import org.hausfmt.Haus;
import org.hausfmt.HausCodec;
import org.hausfmt.HausException;
import org.hausfmt.Schema;
import org.hausfmt.SchemaType;
import org.hausfmt.Value;
import org.hausfmt.ext.money.Currency;
import org.hausfmt.ext.money.Money;
import org.hausfmt.ext.money.MoneyCodecs;
import org.junit.jupiter.api.DynamicTest;
import org.junit.jupiter.api.Test;
import org.junit.jupiter.api.TestFactory;

/** The official package @haus-fmt/money: the rule in its schema and its codecs. */
class MoneyTest {
  private static final Schema MONEY = Schema.parse("import @haus-fmt/money@1 (Money, Currency)");

  @Test
  void decodesToTheHostTypeKeepingTheScale() {
    HausCodec<Money> money = MONEY.withCodec(MoneyCodecs.MONEY).codec("Money", Money.class);
    Money m = money.decode("Money(19.90, EUR)");
    assertEquals("19.90", m.amount().literal());
    assertEquals(new Currency("EUR"), m.currency());
    assertEquals("Money(19.90,EUR)", Haus.canonical(money.toValue(m)));
  }

  @Test
  void encodeChecksTheRule() {
    HausCodec<Money> money = MONEY.withCodec(MoneyCodecs.MONEY).codec("Money", Money.class);
    HausException e = assertThrows(HausException.class, () -> money.toValue(new Money(Value.number(1), new Currency("EURO"))));
    assertEquals(ErrorCode.CANNOT_ENCODE, e.code(), e.getMessage());
    assertEquals("$[1]", e.path(), e.getMessage());
    e = assertThrows(HausException.class, () -> money.toValue(new Money(Value.number(1), new Currency("Eur"))));
    assertEquals(ErrorCode.CANNOT_ENCODE, e.code(), e.getMessage());
  }

  @Test
  void rejectionsSayWhy() {
    HausException e = assertThrows(HausException.class, () -> MONEY.decode("Money", Haus.parse("Money(1, Eur)")));
    assertEquals("a currency is three capital letters A-Z, without payload", e.reason());
  }

  /**
   * The rule of Currency rejects at the currency's own place (rules.md §9.5), whatever codecs are
   * set, in a haus value and in schema-based JSON alike.
   */
  @TestFactory
  Stream<DynamicTest> theRuleRejectsAtTheTypesPlace() {
    Schema s = Schema.parse("import @haus-fmt/money@1 (Money)\ntype Order = { total: Money, lines: Array Money }");
    record Case(String type, Schema schema, String text, String json, String path, String inJson) {}
    String money = "{\"_tag\": \"Money\", \"values\": [\"1\", {\"_tag\": \"Eur\"}]}";
    Stream<Case> cases = Stream.of(
        new Case("Money", s, "Money(1, Eur)", money, "$[1]", "$.values[1]"),
        new Case("Money", s.withCodec(MoneyCodecs.MONEY), "Money(1, Eur)", money, "$[1]", "$.values[1]"),
        new Case("Money", s.withCodec(MoneyCodecs.MONEY, MoneyCodecs.CURRENCY), "Money(1, Eur)", money, "$[1]", "$.values[1]"),
        new Case("Order", s.withCodec(MoneyCodecs.MONEY), "{ total: Money(1, EUR), lines: [Money(2, EUR), Money(3, Eur)] }",
            "{\"total\": {\"_tag\": \"Money\", \"values\": [\"1\", {\"_tag\": \"EUR\"}]}, \"lines\": [{\"_tag\": \"Money\", "
                + "\"values\": [\"2\", {\"_tag\": \"EUR\"}]}, {\"_tag\": \"Money\", \"values\": [\"3\", {\"_tag\": \"Eur\"}]}]}",
            "$.lines[1][1]", "$.lines[1].values[1]"));
    return cases.map(c -> dynamicTest(c.text + " with " + c.schema.codecs().keySet(), () -> {
      SchemaType ty = c.schema.type(c.type);
      HausException e = assertThrows(HausException.class, () -> ty.decode(Haus.parse(c.text)));
      assertEquals(ErrorCode.RULE_REJECTED, e.code(), e.getMessage());
      assertEquals(c.path, e.path(), e.getMessage());
      assertEquals(MoneyCodecs.CURRENCY_ID, e.type(), e.getMessage());
      e = assertThrows(HausException.class, () -> ty.fromJson(c.json.getBytes(StandardCharsets.UTF_8), DecodeOptions.DEFAULT));
      assertEquals(ErrorCode.RULE_REJECTED, e.code(), e.getMessage());
      assertEquals(c.inJson, e.path(), e.getMessage());
    }));
  }
}
