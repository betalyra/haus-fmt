# haus-fmt-money (deprecated)

`@haus-fmt/money` (`Money`, `Currency`) is built into
[`haus-fmt`](https://github.com/betalyra/haus-fmt/tree/main/python) (spec/packages.md §3), with its rule: a
schema imports the package by name, and nothing gives it to the build. `Currency`'s rule is written in the
package's [`schema.haus`](https://github.com/betalyra/haus-fmt/tree/main/extensions/money/schema.haus), in
the rule language, and `haus` checks it on every value. This package only gives what is left for programs
written against it, and is no longer published. Imported as `haus_money`.

```python
import haus

s = haus.compile(haus.read_sources("order.schema.haus"))  # import @haus-fmt/money (Money)
s.decode("Order", "{ total: Money(19.90, EUR) }")  # {'total': Tagged(tag='Money', payload=('19.90', Unknown(…)))}
s.decode("Order", "{ total: Money(19.90, Eur) }")  # HausDecodeError, rule-rejected (Currency's rule)
```

What is left here, all thin:

- `haus_money.package`: the built-in package value; `haus_money.PACKAGE`: its directory, byte for byte the
  same files.
- `haus_money.iso`: a codec giving a `Currency` as its tag, a `str` (`"EUR"`), for
  `schema.with_codec(*haus_money.iso)`. It chooses a host type and carries no rule: `Currency`'s rule runs
  before it, and checks what it encodes.
- The ids `MONEY` and `CURRENCY`.
