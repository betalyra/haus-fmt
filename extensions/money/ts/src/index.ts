/**
 * Retired: `@haus-fmt/money` is built into `@haus-fmt/haus` (import
 * `@haus-fmt/haus/money`), its rules in its schema; with Effect,
 * `@haus-fmt/effect/money`. This module is no longer published.
 */
import { CURRENCY_ID, MONEY_ID } from "@haus-fmt/haus/money"

export { CURRENCY_ID, MONEY_ID }

/** A currency: its tag, three letters A–Z. */
export type Currency = string

/** A `Money`: the amount as its exact text ("19.90") and the currency. */
export interface Money {
  readonly _tag: "Money"
  readonly values: readonly [amount: string, currency: Currency]
}
