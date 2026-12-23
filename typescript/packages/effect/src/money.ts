/**
 * `@haus-fmt/money` with Effect: the official package, built into every
 * compile with its rules (in its schema: a currency is three capital
 * letters), and a codec for a host type.
 *
 *   import { currencyAsString } from "@haus-fmt/effect/money"
 *
 *   const order = yield* Haus.decode(schemas.Order, currencyAsString)(text)   // order.total.values: [string, string]
 *
 * The rules are checked whatever the codecs (a `Money(1, Eur)` fails with
 * `rule-rejected`); the codec only chooses the host type: a `Currency`,
 * `string | Haus.Unknown` without it, is its tag, a `string`, which the
 * rule makes every currency it accepts. It keeps the value (spec §13.4).
 */
import { CURRENCY_ID, money, MONEY_ID } from "@haus-fmt/haus/money"
import { codecs, CodecTypeId, type Codec } from "./codec.js"
import type { Decimal } from "./index.js"

export { CURRENCY_ID, money, MONEY_ID }

/** A currency: its tag, three letters A–Z. */
export type Currency = string

/** A `Money`: the amount as its exact text ("19.90") and the currency. */
export interface Money {
  readonly _tag: "Money"
  readonly values: readonly [amount: Decimal, currency: Currency]
}

const currency: Codec<{ readonly [CURRENCY_ID]: Currency }, typeof CURRENCY_ID> = {
  // Typed as its tag: the rule, checked before, rejects every currency that isn't one.
  [CodecTypeId]: [{ id: CURRENCY_ID, apply: (base) => base }],
}

/**
 * A codec group: every `Currency` (the `Money` of imported packages
 * included) as its tag, a `string`. A group: a schema without a `Currency`
 * takes it too.
 */
export const currencyAsString = codecs(currency)
