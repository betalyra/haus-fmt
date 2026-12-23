---
title: What haus checks and what it doesn't
description: Which rules about values haus has, which belong to your application, and where each kind goes.
---

haus decides what a value is; your application decides whether it accepts it.

`Date("2026-02-30")` is no date: no one who knows the calendar would call it one, so haus rejects it. "At most 9 passengers" is different: another airline allows 12, and a booking for 10 is still a booking. That rule is your application's. When you are unsure where a check goes, ask: if two services disagreed about it, would they disagree about what the data is, or only about whether it is acceptable? The first is haus's; the second is yours. [Spec §13.1](/docs/spec#131-rules-about-values)

## One order, three checks

Take one order file with four different mistakes in it:

```haus
{
  id: 1042,
  qty: "2",                         // string instead of UInt32
  placed: Date("2026-02-30"),       // February 30 does not exist
  total: Money(19.90, Eur),         // currency must be 3 uppercase letters A-Z
  deliverTo: LatLng(91, 0),         // latitude stops at 90
  coupon: "WINTER",                 // expired yesterday in your database
}
```

And its schema:

```haus-schema
import std/time (Date)
import @haus-fmt/money (Money)
import @haus-fmt/geo (LatLng)

type Root = {
  id: UInt64,
  qty: UInt32,
  placed: Date,
  total: Money,
  deliverTo: LatLng,
  coupon?: String,
}
```

Here is what each layer catches on the exact same bytes:

| Layer | What runs | Result on this file |
|---|---|---|
| **1. Syntax only** | `parse` / `parseAll`, no schema | **Valid.** Every literal, key and tag follows the grammar. `Date("2026-02-30")`, `Money(19.90, Eur)` and `LatLng(91, 0)` are just variants with values. |
| **2. Schema shape** | A schema's structure (`{ … }`, `UInt32`, `Date`, …) | Rejects `qty: "2"` as [`type-mismatch`](/docs/errors#type-mismatch) at `$.qty`. (The shapes of `Date(String)`, `Money(Decimal, Currency)` and `LatLng(Float64, Float64)` all match.) |
| **3. Value rules** *(always on in every schema binding)* | Rules of `std/time`, `@haus-fmt/money`, `@haus-fmt/geo` and your schema | Also rejects `placed` as [`invalid-time`](/docs/errors#invalid-time) at `$.placed[0]`, `total` as [`rule-rejected`](/docs/errors#rule-rejected) at `$.total[1]` (`@haus-fmt/money@1#Currency`), and `deliverTo` as [`rule-rejected`](/docs/errors#rule-rejected) at `$.deliverTo` (`@haus-fmt/geo@1#LatLng`). |
| **4. Your application** | Business logic after decoding | Rejects `coupon: "WINTER"` (only your database and clock know it expired). |

`haus check --schema order.schema.haus order.haus` runs layers 1–3 together and reports all four schema and rule errors in one pass.

## What haus checks

| Who | Checks | When |
|---|---|---|
| A parser, without a schema | the syntax only: `Date("2026-02-30")` is just a tag with a string | always |
| A schema binding | the shape (fields, tags, the type of each value), the prelude's rules (`300` is no `UInt8`, a `Decimal` keeps its digits), and the rules of every schema it loads | always, in every language |

Rules about values beyond the prelude's are written in the [rule language](/docs/spec/rules), next to the type, in any schema file:

- the standard modules: `std/time` (a date that exists, a time without a leap second) and `std/uuid` (a UUID in its lowercase text form);
- a package's `schema.haus`: `@haus-fmt/money` (a currency is three letters A–Z), `@haus-fmt/geo` (latitudes and longitudes in range), `@haus-fmt/net` (an absolute URI, an email address, IP addresses);
- your own schema files.

A schema binding checks every rule with its rule engine, always. There is nothing to turn on or off: no rule to supply, no package to take for its shape only, no codec needed. The rule is checked on the value the schema decoded, after the value's parts and before any codec of the type runs. `Money(19.90, Eur)` is [`rule-rejected`](/docs/errors#rule-rejected), at the currency, with the type's id (`@haus-fmt/money@1#Currency`) and the rule's message, so your program can map it to a message of its own. A `std/time` value is [`invalid-time`](/docs/errors#invalid-time) instead, at the string. Inside a `Secret` it is `invalid-secret`, like every error there; encoding a value the rule rejects is `cannot-encode`.

A rule is checked wherever a binding decodes or encodes haus: text, a parsed value, schema-based JSON, and a check-only mode. A binding's host types, and any schema of a host framework it gives for them (an Effect Schema, say), describe the shape only: a value from elsewhere is checked when it is written as haus, or with the binding's own check. `haus check` and the editor check rules the same way. [Packages §6](/docs/spec/packages#6-packages-rules)

## Four rules for every check haus makes

Every rule about values in the prelude, in a standard module and in a schema package follows four rules:

1. **It defines the type.** Without it, the text is no value of the type: no such date, no such `Int8`, no such point on earth. It rests on the published definition of the thing (the calendar, the range of an 8-bit integer, the size of the earth), not on what a language's host type can hold, and not on a subset someone prefers.
2. **It needs only the one value.** No other field, no clock, database, locale or registry lookup. Relations inside one value count: a `BBox`'s south edge can't be north of its north edge.
3. **It is specified exactly.** Its text in the rule language is the definition, with `ok` and `bad` examples that test it. It runs in linear time, and every binding gives the same answer.
4. **One spelling per value where possible.** A rule never changes equality, the canonical form or the hash, so two spellings it accepts for one value stay two values. `std/time` leaves one spelling per value, with a few exceptions it lists.

The first rule sorts checks into three kinds:

| Kind of rule | Example | Where it goes |
|---|---|---|
| one definition everyone shares | `2026-02-30`, a latitude above 90, a UUID's 32 hex digits | the type's rule |
| several legitimate definitions | which codes are currencies: ISO 4217, your shop's list, crypto currencies | a type each, with its own rule; your application picks one by the type it imports |
| a preference | at most 9 passengers, UUIDs of version 7 only, email addresses of your own domain | your application |

Your own schema may hold rules too. A rule there is your application's decision and may state a preference (`where Passengers(n): n <= 9`). It belongs there, never in a package that others import.

## What haus doesn't check

These are your application's, whatever the type:

- **Bounds and relations that are a choice:** at most 100, not empty, a start before an end, a price above zero. Bounds that are part of what a value is stay haus's: a latitude above 90 is no latitude, so `@haus-fmt/geo`'s rule rejects it.
- **Lengths and patterns:** at most 80 characters, a pattern of your own.
- **Lists of allowed values** of your own: the currencies you sell in, the countries you ship to. A closed variant in the schema is often the better type.
- **Other values:** uniqueness across a list, ids that must exist, one field that depends on another.
- **The clock, a database, a locale:** a date in the future, a customer that exists, a postcode of the user's country.
- **Normalization:** trimming, case folding, Unicode normal forms. haus keeps a string exactly as written.
- **Defaults:** a missing field stays missing, and your application decides what it means.

## Where those checks go

- **A tighter type.** `UInt8` for 0 to 255, a closed variant instead of a string with allowed values, `Date` instead of a string with a date pattern.
- **A rule in your own schema,** where the rule language can say it: bounds, lengths, patterns, relations inside one value. Every binding checks it, as it checks every rule. It can't read another value, the clock or a database.
- **Your application,** after decoding, or the validation library you already use: refinements in Zod, filters in Effect Schema, validators in Pydantic.
- **A codec.** It runs after the schema, rules included, can reject more values but never fewer, and reports `codec-rejected` at the value's place, with the type's id, keeping your codec's own error as its cause. [§13.4](/docs/spec#134-codecs), [`codec-rejected`](/docs/errors#codec-rejected)
- **A comment** in the schema, for the people who read it: `// 1 to 9: the booking service checks it`.

Never an attribute. haus has no `@min`, `@max`, `@pattern` or `@default`, and won't get them: attributes never change which data is valid. [Why only one attribute?](/docs/design#why-only-one-attribute-deprecated)

## How the rules are made exact

The prelude's rules are in the spec. Every other rule is its text in the rule language: `std/time`'s in [`time.schema.haus`](https://github.com/betalyra/haus-fmt/blob/main/spec/std/time.schema.haus) (the reasons are in [the std/time page](/docs/spec/time)), `std/uuid`'s in [`uuid.schema.haus`](https://github.com/betalyra/haus-fmt/blob/main/spec/std/uuid.schema.haus), a package's in its `schema.haus`.

The language has no loops and no recursion, matches a pattern in one pass without backtracking, and bounds every size when the schema is loaded. So every check terminates, takes time linear in the value, and gives the same answer in every binding, and a schema with rules is safe to load from anyone. A rule's `ok` and `bad` examples test it: `haus package check`, `haus check`, the editor and the conformance suite run them.

The rule language has a model in Lean. Every binding's engine runs the rules conformance suite, which holds the schemas of `std/time`, `std/uuid` and the official packages. In CI, generated rules and values are fuzzed through the Lean model and the bindings' engines.

## Where a type goes

A type's rule is checked in one of three tiers: the prelude, a standard module or a schema package. Every schema binding checks all three, always. A rule of the prelude or a standard module never changes; a package's rule can change with a major version of the package. So a type goes into a standard module only when its rule has one definition, it is needed nearly everywhere, and it must never change. Today time and UUIDs pass. More in [Where types come from](/docs/types#why-three).
