package org.hausfmt.ext.money;

import org.hausfmt.Codec;
import org.hausfmt.ErrorCode;
import org.hausfmt.HausException;
import org.hausfmt.Value;

/**
 * Codecs for the official package {@code @haus-fmt/money} to host types of this library, and the
 * ids of its types. The package's rule {@code iso} of {@code Currency} (extensions/money/rules/iso.md)
 * is built in and checked by the schema before any codec, on by default: these codecs only choose
 * the host types.
 *
 * <pre>{@code
 * Schema schema = Schema.compile(Sources.read(path)).withCodec(MoneyCodecs.MONEY);
 * }</pre>
 */
public final class MoneyCodecs {
  private MoneyCodecs() {}

  /** The id of the type {@code Money} (spec §13.3). */
  public static final String MONEY_ID = "@haus-fmt/money@1#Money";

  /** The id of the type {@code Currency} (spec §13.3). */
  public static final String CURRENCY_ID = "@haus-fmt/money@1#Currency";

  /** {@code Money} as the host type {@link Money}: its amount and its currency. */
  public static final Codec<Money> MONEY = Codec.of(MONEY_ID, Money.class, MoneyCodecs::decodeMoney, MoneyCodecs::encodeMoney);

  /** {@code Currency} as the host type {@link Currency}: the tag's code. */
  public static final Codec<Currency> CURRENCY =
      Codec.of(CURRENCY_ID, Currency.class, MoneyCodecs::decodeCurrency, MoneyCodecs::encodeCurrency);

  private static Money decodeMoney(Value v) {
    Value.Variant x = (Value.Variant) v;
    return new Money((Value.Number) x.get(0), decodeCurrency(x.get(1)));
  }

  private static Value encodeMoney(Money m) {
    return Value.variant("Money", m.amount(), encodeCurrency(m.currency()));
  }

  private static Currency decodeCurrency(Value v) {
    return new Currency(((Value.Variant) v).tag());
  }

  private static Value encodeCurrency(Currency c) {
    // A host value can be built from any string: one that is no tag can't be encoded. The rule is
    // checked when the value is encoded with the schema.
    try {
      return Value.variant(c.code());
    } catch (HausException e) {
      throw HausException.of(ErrorCode.CANNOT_ENCODE, "a currency is a tag: " + e.reason());
    }
  }
}
