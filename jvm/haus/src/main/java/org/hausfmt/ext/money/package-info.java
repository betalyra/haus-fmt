/**
 * Codecs for the types of the official package {@code @haus-fmt/money} (extensions/money): {@link
 * org.hausfmt.ext.money.Money}, an exact amount with a currency, and {@link
 * org.hausfmt.ext.money.Currency}, a bare tag.
 *
 * <p>The package is built into this library, with its rule {@code iso}: a currency is three
 * capital letters A–Z, the shape of an ISO 4217 code (extensions/money/rules/iso.md); whether the
 * code is assigned is not checked. Every schema that imports the package checks the rule, before
 * any codec, whatever codecs are set; these codecs only choose the host types.
 *
 * <pre>{@code
 * Schema schema = Schema.load(Path.of("order.schema.haus")).withCodec(MoneyCodecs.MONEY);
 * Value order = schema.type("Order").decode(value);
 * }</pre>
 */
package org.hausfmt.ext.money;
