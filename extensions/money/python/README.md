# haus-fmt-money (deprecated)

`@haus-fmt/money` (`Money`, `Currency`) and its rule `iso` are built into
[`haus-fmt`](https://github.com/betalyra/haus-fmt/tree/main/python) (spec/packages.md §3): a schema imports
the package by name, and nothing gives it to the build. This package only re-exports what it used to give,
for programs written against it, and is not published as 1.0.1. Imported as `haus_money`.

```python
import haus

s = haus.compile(haus.read_sources("order.schema.haus"))  # import @haus-fmt/money (Money)
s.decode("Order", "{ total: Money(19.90, EUR) }")  # {'total': Tagged(tag='Money', payload=('19.90', Unknown(…)))}
s.decode("Order", "{ total: Money(19.90, Eur) }")  # HausDecodeError, rule-rejected: Eur is not a currency
```

What is left here, all thin:

- `haus_money.package`: the built-in package value (`haus_money.package.shape_only()` turns the rule off);
  `haus_money.PACKAGE`: its directory, byte for byte the same files.
- `haus_money.iso`: the codec giving a `Currency` as its tag, a `str` (`"EUR"`), for
  `schema.with_codec(*haus_money.iso)`. The rule itself is built in and runs before it.
- `haus_money.currency_rule` (`haus.schema.currency_rule`), `is_currency`, and the ids `MONEY` and `CURRENCY`.

The rule: [`rules/iso.md`](https://github.com/betalyra/haus-fmt/tree/main/extensions/money/rules/iso.md).
