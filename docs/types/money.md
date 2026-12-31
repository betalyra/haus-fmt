---
title: "@haus-fmt/money"
description: Exact amounts with their currency. An official package.
---

```haus-schema
import @haus-fmt/money (Money)

type Root = { total: Money }
```

```haus
{ total: Money(19.90, EUR) }
```

It is built in, so there is nothing to install. Only Rust (`cargo add haus-fmt-money`) and [Roc](/docs/languages/roc) need it added.

## Types

| Type | Accepts | Example |
|---|---|---|
| `Money` | an exact amount, then a currency | `Money(19.90, EUR)`, `Money(-5, USD)` |
| `Currency` | three capital letters | `EUR` |

The amount is a `Decimal`: `19.90` keeps both digits and is never rounded.

## Common mistakes

| Rejected | Why |
|---|---|
| `Money(19.90, Eur)` | a currency is three capital letters |
| `Money("19.90", EUR)` | the amount is a number, not a string |
| `Money(19.90, "EUR")` | the currency is a tag, without quotes |
| `Money(19.90)` | the currency is missing |

## What isn't checked

- **Whether the currency exists.** `Money(1, XYZ)` passes, and so does `BTC`. Lists of currencies change, and which ones you accept is up to you.
- **The number of decimals, sign or exponent.** Any valid `Decimal` passes — including `Money(19.901, EUR)`, `Money(-0, EUR)`, negative amounts, and scientific notation with large exponents such as `Money(1e6000, EUR)`. Check bounds and scale in your code before converting to fixed minor units.

To accept only some currencies, use your own type:

```haus-schema
type Currency = closed < EUR | USD | GBP >
type Price = closed < Price Decimal Currency >
```

The rules: [`schema.haus`](https://github.com/betalyra/haus-fmt/blob/main/extensions/money/schema.haus).
