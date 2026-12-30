---
title: Writing a schema
description: Describe your data in a schema file, and choose between optional and Maybe, open and closed.
---

A schema describes what your data may look like. Put it next to the data: `order.schema.haus` describes `order.haus`.

```haus-schema title="order.schema.haus"
import std/time (Instant)

type Order = {
  id: UInt64,
  email: String,
  total: Decimal,
  items: Array Item,
  status: Status,
  note?: String,
}

type Item = { sku: String, qty: UInt32 }

type Status = < Pending | Shipped { at: Instant } | Cancelled String >

type Root = Order
```

```haus title="order.haus"
{
  id: 1042,
  email: "ada@example.com",
  total: 30.30,
  items: [{ sku: "TEA-01", qty: 2 }],
  status: Shipped { at: Instant("2026-11-08T09:12:00Z") },
}
```

Write imports first, then your types in any order. `Root` describes the whole file. `haus check .` checks both files.

## Start from your data

If you already have a file, let haus write the first draft: **haus: Infer Schema from This File** in VS Code, or **Infer a schema** in the [playground](/play). It only knows the data it saw, so go through the choices below.

## Pick a type

| For | Write | In the data |
|---|---|---|
| text | `String` | `"Ada"` |
| yes or no | `Bool` | `True` |
| a count, a small id | `UInt32`, `Int32`, … | `42` |
| a whole number of any size | `Int` | `9007199254740993` |
| an exact number, such as a price | `Decimal` | `19.90` |
| a measurement | `Float64` | `21.5` |
| a day, a moment | `Date`, `Instant` from [`std/time`](/docs/tours/time-money) | `Date("2026-11-08")` |
| an amount with its currency | `Money` from `@haus-fmt/money` | `Money(19.90, EUR)` |
| a list | `Array Item` | `[…, …]` |
| a lookup with any keys | `Map String` | `{ en: "Hi", "pt-BR": "Oi" }` |
| one of several cases | `< A \| B >` | `A` |
| a password or key, hidden in logs and errors | `Secret String` | `"hunter2"` |
| anything | `Any` | kept as written |

The full list: [Built-in types](/docs/types/built-in).

## What you write in the data

**Only tags. The names of types stay in the schema.**

| In the schema | In the data | |
|---|---|---|
| `port: UInt16` | `port: 8080` | no tag |
| `tags: Array String` | `tags: ["a", "b"]` | no tag |
| `key: Secret String` | `key: "sk-4f9a"` | no tag |
| `nick: Maybe String` | `nick: Some("Bo")` or `nick: None` | two cases, so two tags |
| `day: Date` | `day: Date("2026-11-08")` | one case; its tag is called `Date` too |

`Date` and `Money` can fool you: their tag has the same name as the type. You write it because it's the tag.

`Secret` has no tag, so you can mark a field as secret later without touching your files.

## Can it be missing?

JSON has `null` for this. In haus you say which kind of missing you mean:

```haus-schema
type User = {
  name: String,              // required
  bio?: String,              // may be left out
  nickname: Maybe String,    // always there: None or Some("Bo")
}
```

```haus
{ name: "Ada", nickname: None }
```

- **`bio?: String`** if the field may be left out. Start with this one.
- **`Maybe String`** if your data must say that there is none. You always write the field: `None` or `Some("Bo")`, never just `"Bo"`.
- **`nickname?: Maybe String`** for updates: leave it out to keep the old value, `None` to clear it, `Some(…)` to set it.

## One of several cases

Instead of a `type` field, or two flags that can't both be true, write a variant. Each case has its own data:

```haus-schema
type Payment = <
  | Card { last4: String }      // Card { last4: "4242" }
  | Transfer String             // Transfer("DE89…")
  | Cash                        // Cash
>
```

Write each case the way the schema does: `Card("4242")` is an error here, because `Card` takes a record.

## Open or closed?

Records and variants are **open** unless you say `closed`:

| | Open (default) | `closed` |
|---|---|---|
| A field the schema doesn't list | ignored, with a hint | an error |
| A tag the schema doesn't list | read as unknown, with a hint | an error |
| Adding one later | older readers keep working | breaks older readers |

- **Leave it open** if writers and readers update at different times, as with events and API messages.
- **Close it** for files you write by hand, so typos are caught, and where your program can't handle a case it doesn't know.

[Evolving your data](/docs/tours/evolving) shows both over time.

```haus-schema
type Config = closed { port: UInt16, logLevel: LogLevel }
type LogLevel = closed < Debug | Info | Warn | Error >
```

## Reuse

```haus-schema
import std/time (Instant)

type Page a = { items: Array a, next?: String }    // a type with a parameter
type UserPage = { users: Page User }

type Base = { id: UInt64, createdAt: Instant }
type User = { ...Base, name: String }              // the fields of Base, and one more

type Folder = { name: String, folders: Array Folder }   // types may contain themselves
```

To use types from your other files: `import ./common (Address)` reads `common.schema.haus`.

## A file with many entries

A log or an event stream is one value after another, each with a comma after it:

```haus-schema
import std/time (Instant)

type Event = < Login { user: String, at: Instant } | Logout { user: String } >

type Root = Stream Event
```

More: [Logs and streams](/docs/tours/streams).

## Say which values are valid

If severity goes from 1 to 5, say so with a **rule**. Every language checks it:

```haus-schema
type Severity = closed < Severity UInt8 >
  by "our on-call handbook"
  where Severity(n): n in 1..5  otherwise "severity goes from 1 to 5"
  ok  Severity(1), Severity(5)
  bad Severity(0), Severity(42)
```

[Your first rule](/docs/tours/rules) builds this step by step.

## Change it later

- You can always add an optional field or a new tag to an open type.
- To rename a field, add the new one and mark the old one `@deprecated("use displayName")`. Remove it in your next major version.
- Renaming, removing or closing something breaks your readers.

The full list: [Evolving your data](/docs/tours/evolving#cheat-sheet).

## Next

- [Your first rule](/docs/tours/rules)
- [From schema to code](/docs/tours/typed): typed data in your language.
- The exact definitions: [Schema files](/docs/spec#14-schema-files) in the specification.
