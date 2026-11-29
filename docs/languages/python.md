---
title: Python
description: Parse haus into values you can match on, or decode it with a schema into dicts, tuples and tagged values.
---

Parse haus into frozen dataclasses you can `match` on, or decode it with a schema file into `dict`s, `tuple`s, `int`s and `Tagged` values. Pure Python, no dependencies, Python 3.11 or later.

## Install

```sh
pip install haus-fmt
```

## Read and write

```python
import haus
from haus import Record, Variant

order = haus.parse('{ id: 7, total: Money(44.40, EUR), status: Shipped { tracking: "DE-4711" } }')

match order:
    case Record({"status": Variant("Shipped", (Record(fields),))}):
        print(fields["tracking"])  # String(value='DE-4711')

haus.parse("19.90").to_decimal()  # Decimal('19.90'): numbers are exact, never floats
haus.stringify(order, style="compact")  # '{ id: 7, total: Money(44.40, EUR), status: Shipped { tracking: "DE-4711" } }'
```

`haus.parse_all` reads a file of several values (a stream); `haus.format` reformats text and keeps its comments. For a log that may hold one entry so far, `stream=True` (on `format` and `stringify_all`) keeps the comma after it.

Values are frozen dataclasses, checked when they are built: `haus.Number("1" * 1001)` raises `HausEncodeError` (`number-too-long`), as does anything past the default limits. Once a value exists, `haus.canonical`, `haus.hash`, `haus.equals` (a `bool`), `haus.compare` and the writers never fail.

## With a schema

```python
s = haus.compile(haus.read_sources("order.schema.haus"))   # read the files, then compile: it reads nothing

order = s.decode("Order", '{ id: 7, lines: [{ sku: "TEA-01", qty: 2 }], note: None }')
# {'id': 7, 'lines': ({'sku': 'TEA-01', 'qty': 2},), 'note': Nothing()}
haus.stringify(s.encode("Order", order), style="compact")  # back to haus text
```

`haus.read_sources` reads a schema file and the files it imports; `haus.compile` also takes a schema's text, or `haus.Sources.make(text, {"common.schema.haus": …})` for texts you already have. A value that doesn't fit raises `HausDecodeError` with its place and code:

```python
s.decode("Order", '{ id: 7, lines: [{ sku: "TEA-01", qty: -1 }] }')
# HausDecodeError: -1 is out of range for UInt16 (0 to 65535) at $.lines[0].qty   (e.code == "out-of-range")
```

`Maybe` is `Some(x)` or `Nothing()`, never Python's `None`: a missing optional field is a missing key, and `None` in the data is `Nothing()`. Variants are `Tagged("Shipped", {"tracking": …})`, and a tag an open variant doesn't list is `Unknown(raw)`. All of them: [host types](/docs/types#host-types-in-each-language).

## Packages, rules and codecs

The official packages (`@haus-fmt/money`, `@haus-fmt/geo`, `@haus-fmt/uuid`) are built into `haus`, with their rules on: `Money(44.40, Eur)` is rejected ([`rule-rejected`](/docs/errors#rule-rejected)), since `Eur` is not a currency of the rule iso. Nothing is looked for: every other package is given, as a value or a directory.

```python
acme = haus.read_package("vendor/acme-ids")              # or haus.Package.make(manifest=…, schema=…)
s = haus.compile(haus.read_sources("order.schema.haus").with_package(acme.shape_only()))  # its rules not checked
```

A package whose manifest gives a type a rule (`rules: { "Id": "ulid" }`) needs an implementation of it in your program, or compiling fails with [`missing-rule`](/docs/errors#missing-rule): supply it with `acme.with_rule("Id", ulid)`, a function of the decoded value to the reason it is rejected, or `None` (`haus.Rule`), or take the package with `shape_only()`. The error lists every type that lacks its rule in `missing` (a tuple of `haus.schema.MissingRule`, each `type` and `rule`, sorted by type id; also in `to_json()`). A rule sees the value the schema decoded, before any codec: the plain Python value, the same for every Python library. A rejection is `rule-rejected` at the type's place; the error's `type` and `rule` name the type's id and the rule (`@haus-fmt/money@1#Currency`, `iso`), and its message is the rule's reason. When encoding it is `cannot-encode`, inside a `Secret` `invalid-secret`.

A codec chooses the host type of a named type, by its id, on a compiled schema:

```python
instant_as_datetime = haus.Codec("std/time#Instant", decode, encode)   # schema.instant_as_datetime is built in
s = s.with_codec(instant_as_datetime)
order = s.decode("Order", text)
```

Codecs run after the type's schema and its package's rule, so they can reject more values, never fewer. An exception a codec raises is [`codec-rejected`](/docs/errors#codec-rejected), with the codec's type id as `type` and your exception as `__cause__`. Two codecs for one type, or one for a type that can't have one (a generic type, a `Stream`), are a `ValueError`; a codec for an id no type has gives the warning [`unused-codec`](/docs/errors#unused-codec) (`s.warnings`). [What haus checks](/docs/checks)

## What else you need to know

- **Other host types.** `schema.decimal_as_decimal` gives `decimal.Decimal`, `schema.date_as_date` `datetime.date`, `schema.instant_as_datetime` an aware `datetime`. They keep less than the haus value, so they are opt-in.
- **Streams.** `haus.parse_stream(f)` yields each value as its comma arrives; `s["Events"].parse_stream(f)` decodes them too. `haus.StreamReader` does no I/O, for sockets and event loops. [Logs and streams](/docs/tours/streams)
- **JSON.** `s["Order"].to_json(order)` gives `{"id":"7","lines":[…],"note":null}`; `from_json` reads it back with the same checks. `haus.import_json` reads any JSON as haus. [Coming from JSON](/docs/from-json)
- **Secrets.** `Secret a` decodes to a `Secret`: `str`, `repr` and logs show `<redacted>`, `expose()` gives the value. A secret is not a `haus.Value`: encoding refuses one (`cannot-encode`) unless you pass `reveal_secrets=True`. [Config and secrets](/docs/tours/secrets)
- **Threads.** `Sources`, `Package` and `Schema` are frozen values; threads share them.
- **Versions.** haus 1.0, packages 0.2.
- **Limits.** `haus.Limits(max_depth=…)` sets the spec's limits; the depth is at most 512.
- **Errors.** Every error is a `haus.HausError` (a `ValueError`) with `code`, `hint` and `to_json()`. [Error codes](/docs/errors)

## More

- [README of `haus-fmt`](https://github.com/betalyra/haus-fmt/tree/main/python): formatting, JSON, imports and packages in full.
- [Examples](https://github.com/betalyra/haus-fmt/tree/main/python/examples): `quickstart.py` and `order.py` (packages, rules and codecs onto your own dataclasses). Run `uv run python examples/order.py` in `python/`.
- [A tour of haus](/docs/tour).
