# haus-fmt-uuid (deprecated)

`@haus-fmt/uuid` (`Uuid`) and its rule `rfc9562` are built into
[`haus-fmt`](https://github.com/betalyra/haus-fmt/tree/main/python) (spec/packages.md §3): a schema imports
the package by name, and nothing gives it to the build. This package only re-exports what it used to give,
for programs written against it, and is not published as 1.0.1. Imported as `haus_uuid`.

```python
import haus
import haus_uuid

s = haus.compile(haus.read_sources("user.schema.haus")).with_codec(*haus_uuid.rfc9562_as_uuid)
s.decode("User", '{ id: Uuid("0190c7a8-5b6e-7d3f-9a41-6c2e8f1b0d57") }')  # {'id': UUID('0190c7a8-…')}
s.decode("User", '{ id: Uuid("0190C7A8-5B6E-7D3F-9A41-6C2E8F1B0D57") }')  # HausDecodeError, rule-rejected
```

What is left here, all thin:

- `haus_uuid.package`: the built-in package value (`haus_uuid.package.shape_only()` turns the rule off);
  `haus_uuid.PACKAGE`: its directory, byte for byte the same files.
- `haus_uuid.rfc9562` (the text as a `str`) and `rfc9562_as_uuid` (a `uuid.UUID`): codecs for
  `schema.with_codec(*…)`. The text is the UUID's one spelling, so both keep the value. The rule itself
  (32 digits `0`-`9`, `a`-`f` in groups 8-4-4-4-12, lowercase, any version) is built in and runs before them.
- `haus_uuid.uuid_rule` (`haus.schema.uuid_rule`), `is_uuid`, and the id `UUID`.

The rule: [`rules/rfc9562.md`](https://github.com/betalyra/haus-fmt/tree/main/extensions/uuid/rules/rfc9562.md).
