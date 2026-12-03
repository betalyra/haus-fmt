# Rules suite: the standard modules and official packages

The schemas of `std/time`, `std/uuid`, `@haus-fmt/money` and `@haus-fmt/geo`
with their rules written inline, in the rule language of
[`spec/rules.md`](../../spec/rules.md), and test cases for them. They are inputs
of the rules conformance suite.

No binding reads these files yet. At the end of phase B of the rule-language
integration, when the bindings parse rule syntax, they replace the live files:

| Here | Replaces |
|---|---|
| `schemas/std-time.schema.haus` | `spec/std/time.schema.haus`, and the rule tables of `spec/std/time.md` |
| `schemas/std-uuid.schema.haus` | `extensions/uuid/schema.haus` and `rules/rfc9562.md` (`Uuid` becomes `std/uuid`, spec §13.2) |
| `schemas/money.schema.haus` | `extensions/money/schema.haus` and `rules/iso.md` |
| `schemas/geo.schema.haus` | `extensions/geo/schema.haus` and `rules/wgs84.md` |

The cases replace the old vectors (`extensions/*/rules/*.vectors.haus`) and
cover the rule rows of `test-suite/schema/time.cases.haus`.

## Files

For each schema `NAME.schema.haus`:

- `NAME.cases`: test lines in the batch format of `spec/rules.md` Appendix A.
  `TYPE HEX` tests the value `TYPE("…")`; `@TYPE HEX` tests the value without
  payload whose tag is the decoded text, against the type's tag clause.
- `NAME.expected`: one line per counted line of `NAME.cases`, in order. The
  first field is the verdict, `ok` (the rule accepts the value) or `no` (it
  rejects it). The rest of the line, after a space, says where the case comes
  from, and is not part of the verdict.

To run a file with a batch runner, copy `NAME.schema.haus` to `DIR/00000.rules`
and `NAME.cases` to `DIR/00000.cases`, and run `RUNNER DIR 1`. A line `00000 i
ok` matches `ok`, and a line `00000 i no HEX` matches `no`. Messages are not
part of the expected results.

## Where the cases come from

- `std-time`: every `Ok` case and every `Err` case with `invalid-time` in
  `test-suite/schema/time.cases.haus` and `builtins.cases.haus`, written with
  the type's own name (`Day` is `Date`). Cases that fail the shape
  (`type-mismatch`) are left out. Then every case of the TypeScript tests
  (`typescript/packages/haus/test/std-time.test.ts`), the rules' own `ok` and
  `bad` examples, and boundary cases judged by the Lean model of `time.md`
  (`haus-ref --time-batch`). Every verdict agrees with `haus-ref`.
- `std-uuid`: every vector of `extensions/uuid/rules/rfc9562.vectors.haus`,
  with its escapes decoded (`\u{2d}` is `-`), the examples, and a few extra
  cases.
- `money`: every vector of `extensions/money/rules/iso.vectors.haus`. A vector
  `Money(19.99, Eur)` becomes `@Currency` with the tag `Eur`: `Money` has no
  rule of its own, and a value's parts are checked first. The batch format
  can't write `CHF(1)`. A value with a payload is tested by the line
  `Currency 31`, the value `Currency("1")`.
- `geo`: there are no cases. The batch format tests `String` arguments only,
  and `LatLng` and `BBox` take `Float64`s. The vectors of
  `rules/wgs84.vectors.haus` are the rules' `ok` and `bad` examples, which
  tools run (`spec/rules.md` §10). One vector is not an example:
  `BBox(LatLng(0, 0), LatLng(91, 1))` fails at `$[1]`, by `LatLng`'s rule, and
  a `bad` example must fail at `$` (§10). `LatLng(91, 0)` covers that case.

## `Currency` and the old `iso` profile

`iso` was a rule option on `Currency`, on by default. Here it is the rule of
`Currency` itself: `where tag is upper*3`, the form of an ISO 4217 code. It
doesn't check that the code is assigned, so `BTC` is accepted. This keeps the
set of values the package accepts today, so it is not a major version. `Money`
keeps one definition, and its currency is checked as a `Currency`. An
application that takes other codes (`Bitcoin`) defines a type of its own, as
`iso.md` already says.

The alternative was an unrestricted `type Currency = < >` beside
`type IsoCurrency = < >` with the rule. `Money` would then need a second
definition (`IsoMoney`), or a parameter (`type Money c = closed < Money
Decimal c >`). The type that most applications want would carry the longer
name. An unrestricted `Currency` also accepts `Eur` beside `EUR`, two
spellings of one code.

The rule doesn't need the ISO list. If a package ever checks the list, it fits
the limits of §7 as a flat pattern of alternatives: the 179 codes of the
current list (`"AED" | "AFN" | … | "ZWG"`) take 537 positions (the limit is
1024, since a tag clause has no capture) and 717 nodes. Both runners load it.
