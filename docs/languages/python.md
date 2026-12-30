---
title: Python
description: Read haus into dicts, tuples and tagged values, checked with a schema.
---

Read haus into plain Python values with a schema, or into values you can `match` on without one. Python 3.11 or later, no dependencies.

## Install

```sh
pip install haus-fmt
```

## Read a file with a schema

Save this as `order.schema.haus`:

```haus-schema title="order.schema.haus"
type Order = { id: Int, lines: Array Line, status: Status }
type Line = { sku: String, qty: UInt16 }
type Status = < Pending | Shipped { tracking: String } >

type Root = Order
```

```python
import haus

schema = haus.compile(haus.read_sources("order.schema.haus"))

order = schema.decode("Order", open("order.haus").read())
# {'id': 7, 'lines': ({'sku': 'TEA-01', 'qty': 2},),
#  'status': Tagged(tag='Shipped', payload={'tracking': 'DE-4711'})}
```

If the data doesn't fit, you get a `HausError` with a code and the place:

```python
try:
    schema.decode("Order", '{ id: 7, lines: [{ sku: "TEA-01", qty: -1 }], status: Pending }')
except haus.HausError as e:
    print(e.code, e)
    # out-of-range -1 is out of range for UInt16 (0 to 65535) at $.lines[0].qty
```

## Read without a schema

```python
import haus
from haus import Record, Variant

order = haus.parse('{ id: 7, total: 44.40, status: Shipped { tracking: "DE-4711" } }')

match order:
    case Record({"status": Variant("Shipped", (Record(fields),))}):
        print(fields["tracking"])  # String(value='DE-4711')

haus.parse("19.90").to_decimal()  # Decimal('19.90')
```

## What you get

| haus | Python |
|---|---|
| integers | `int` |
| `Decimal`, `Date`, `Instant`, … | a `str` with the exact text |
| `Shipped { tracking: "…" }` | `Tagged("Shipped", {"tracking": "…"})` |
| `None`, `Some(x)` | `Nothing()`, `Some(x)` |
| an optional field that isn't there | no key |

All types: [Host types](/docs/languages/host-types).

## Write haus

```python
haus.stringify(schema.encode("Order", order), style="compact")
# '{ id: 7, lines: [{ sku: "TEA-01", qty: 2 }], status: Shipped { tracking: "DE-4711" } }'
schema["Order"].to_json(order)  # JSON for others
```

## Use your own types

A codec turns a haus type into yours. Two are ready for dates:

```python
schema = schema.with_codec(haus.schema.date_as_date, haus.schema.instant_as_datetime)
```

For your own class, pass its two functions: `haus.Codec(schema["Order"].id, to_order, from_order)`.

## Also useful

- **Streams:** `haus.parse_stream(f)` gives each entry as it arrives; `schema["Events"].parse_stream(f)` checks them too. [Logs and streams](/docs/tours/streams)
- **Secrets:** a `Secret` prints as `<redacted>`; `secret.expose()` gives you the value. [Config and secrets](/docs/tours/secrets)
- **JSON:** `haus.import_json(text)` reads any JSON as haus.
- **Packages:** `@haus-fmt/money`, `geo` and `net` are built in. Add others with `sources.with_package(haus.read_package("vendor/acme-ids"))`.
- **Limits:** `haus.parse(text, limits=haus.Limits(max_text_length=100_000))`.
- **Speed:** compile a schema once and keep it. Wheels for Linux, macOS and Windows come with a core written in Rust.

## More

- [README of `haus-fmt`](https://github.com/betalyra/haus-fmt/tree/main/python): the whole API.
- [Examples](https://github.com/betalyra/haus-fmt/tree/main/python/examples)
