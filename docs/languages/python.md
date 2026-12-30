---
title: Python
description: Parse haus into values you can match on, or decode it with a schema into dicts, tuples and tagged values.
---

Parse haus into frozen dataclasses you can `match` on, or decode it with a schema file into `dict`s, `tuple`s, `int`s and `Tagged` values. No dependencies, Python 3.11 or later; a native core compiled from Rust where there is a wheel for the platform, pure Python everywhere else.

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

`Maybe` is `Some(x)` or `Nothing()`, never Python's `None`: a missing optional field is a missing key, and `None` in the data is `Nothing()`. Variants are `Tagged("Shipped", {"tracking": …})`, and a tag an open variant doesn't list is `Unknown(raw)`. `Decimal` and the eight `std/time` types (`Date`, `Time`, `DateTime`, `Instant`, `ZonedDateTime`, `Duration`, `YearMonth`, `TimeZone`) are distinct `NewType`s over `str` in `haus.schema` with strict constructors (`make_decimal`, `make_date`, `make_instant`, …, no normalizing), and `std/uuid`'s `Uuid` decodes to `uuid.UUID` (lossless, encoded lowercase). All of them: [host types](/docs/types#host-types-in-each-language).

## Packages, rules and codecs

The standard modules (`std/time`, `std/uuid`) and the official packages (`@haus-fmt/money`, `@haus-fmt/geo`, `@haus-fmt/net`) are built into `haus`, with their rules: `Money(44.40, Eur)` is rejected ([`rule-rejected`](/docs/errors#rule-rejected)) by `Currency`'s rule. Nothing is looked for: every other package is given, as a value or a directory.

```python
acme = haus.read_package("vendor/acme-ids")              # or haus.Package.make(manifest=…, schema=…)
s = haus.compile(haus.read_sources("order.schema.haus").with_package(acme))
```

Rules are written in the rule language, beside their types, in any schema file: yours, a package's `schema.haus`, a standard module's ([spec/rules.md](https://github.com/betalyra/haus-fmt/tree/main/spec/rules.md)). One rule engine checks every rule, always, on the value the schema decoded, before any codec: the plain Python value, the same for every Python library. A program can't turn a rule off or replace it, and a package's manifest has no `rules` field (one that still has it is [`package-manifest`](/docs/errors#package-manifest)). A rejection is `rule-rejected` at the type's place; the error's `type` names the type's id (`@haus-fmt/money@1#Currency`), and its message is the rule's. When encoding it is `cannot-encode`, inside a `Secret` `invalid-secret`. std/time's types are built in: a string their rule rejects is [`invalid-time`](/docs/errors#invalid-time) at the string. `import @haus-fmt/uuid` is `import-not-found`, with a hint to import `std/uuid`.

A codec chooses the host type of a named type, by its id, on a compiled schema:

```python
instant_as_datetime = haus.Codec("std/time#Instant", decode, encode)   # schema.instant_as_datetime is built in
as_order = haus.Codec(s["Order"].id, to_order, from_order)              # your own type, by its name
s = s.with_codec(instant_as_datetime, as_order)
order = s.decode("Order", text)                                         # an Order dataclass
```

`s["Order"].id` is a type's id: for your own files' types, `./` and the file's path from the build's root without `.schema.haus` (`./order#Order`, `./billing/order#Order`; a schema from text is `./schema`), the same in every language. Take it from the schema rather than writing the path. A codec for a standard module's or a package's type never runs on a type of your files: `std/uuid.schema.haus` imported as `./std/uuid` defines `./std/uuid#Uuid`, not `std/uuid#Uuid`. Codecs run after the type's schema is checked, its rule included, so they can reject more values, never fewer; a codec chooses a host type and carries no rules. An exception a codec raises is [`codec-rejected`](/docs/errors#codec-rejected), with the codec's type id as `type` and your exception as `__cause__`. Two codecs for one type, or one for a type that can't have one (a generic type, a `Stream`), are a `ValueError`; a codec for an id no type has gives the warning [`unused-codec`](/docs/errors#unused-codec) (`s.warnings`). [What haus checks](/docs/checks)

## What else you need to know

- **Other host types.** `schema.decimal_as_decimal` gives `decimal.Decimal`, `schema.date_as_date` `datetime.date` (rejects year `0000`), `schema.instant_as_datetime` an aware `datetime`. They drop spelling details or year `0000`, so they are opt-in.
- **Streams.** `haus.parse_stream(f)` yields each value as its comma arrives; `s["Events"].parse_stream(f)` decodes them too. `haus.StreamReader` does no I/O, for sockets and event loops. [Logs and streams](/docs/tours/streams)
- **JSON.** `s["Order"].to_json(order)` gives `{"id":"7","lines":[…],"note":null}`; `from_json` reads it back with the same checks. `haus.import_json` reads any JSON as haus. [Coming from JSON](/docs/from-json)
- **Secrets.** `Secret a` decodes to a `Secret`: `str`, `repr` and logs show `<redacted>`, `expose()` gives the value. A secret is not a `haus.Value`: encoding refuses one (`cannot-encode`) unless you pass `reveal_secrets=True`. [Config and secrets](/docs/tours/secrets)
- **Native core.** The wheels for Linux (x86_64, aarch64), macOS (arm64, x86_64) and Windows (x64) parse, format, write, give the canonical form and decode with a schema (`parse`, `decode`) in Rust; encoding with a schema, compiling schemas, the rule engine (which the native decoder calls), codecs and JSON stay Python. Every other platform and interpreter (PyPy, free-threaded CPython) installs the pure wheel. Values, errors (code, message, position) and text written, and values decoded with a schema, are the same either way: an error is always the pure code's. `haus.NATIVE` says whether the native core is in use; `HAUS_PURE=1`, set before `import haus`, switches it off. A depth limit above 256 is read by the pure code.
- **Threads.** `Sources`, `Package` and `Schema` are frozen values; threads share them.
- **Versions.** haus 1.0, packages 0.4.
- **Limits.** `haus.Limits(max_text_length=…, max_depth=…)` sets the spec's limits, for reading, building and writing: a text, a value of a stream or a value built in code has at most 16 Mi characters by default, and the depth is at most 512. The functions that apply them take `limits=`.
- **Large files.** `haus.write_all(values, f)`, `haus.write_formatted(text, f)` and `haus.write_canonical(value, f)` write to a file in pieces. Compile a schema once and keep it: one written to use the whole load budget takes about a second.
- **Errors.** Every error is a `haus.HausError` (a `ValueError`) with `code`, `hint` and `to_json()`. [Error codes](/docs/errors)

## More

- [README of `haus-fmt`](https://github.com/betalyra/haus-fmt/tree/main/python): formatting, JSON, imports and packages in full.
- [Examples](https://github.com/betalyra/haus-fmt/tree/main/python/examples): `quickstart.py` and `order.py` (packages, rules and codecs onto your own dataclasses). Run `uv run python examples/order.py` in `python/`.
- [A tour of haus](/docs/tour).
