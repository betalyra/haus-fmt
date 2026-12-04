# Official extensions

Ordinary haus schemas, maintained with haus (spec §13). Each one is a
language-neutral package:

| File | What it is |
|---|---|
| `package.haus` | The manifest: name and version. They make the identity of its types, the same in every language: `@haus-fmt/money@1#Money`. |
| `schema.haus` | The schema, the package's one schema file: its types and their rules, in the rule language (spec/rules.md), with `ok` and `bad` examples. Every binding checks the rules, always (spec/packages.md §6). |

The manifest's version is the package's version. `package.json`,
`Cargo.toml` and `python/pyproject.toml` carry the same version:
`typescript/scripts/sync-versions.mts` copies the one in `package.json` into
the others (and `package.haus`).

The official packages are built into every binding's library, rules
included, and can't be replaced (spec/packages.md §3): a copy given to a compile
must be byte for byte the built-in one. Rust is the exception: there they are
crates, as Cargo finds them without a search. Zig doesn't have them built in
yet: there they are given as packages. The `Cargo.toml` makes each one
a crate (its build script generates the Rust types), and `roc/` is a Roc
package with the module generated from it (`roc/examples/gen.sh`). The npm
packages (`package.json`, `ts/`) and the Python packages (`python/`) were the
earlier form; they are deprecated and not published again.

Codecs for host types:

| Language | Package | Codecs |
|---|---|---|
| TypeScript | built into `@haus-fmt/haus`, rules on by default (`Schema.compile`); handles, package values and rules in `@haus-fmt/haus/money`, `/geo`, `/uuid`; the npm packages `@haus-fmt/money`, `@haus-fmt/geo`, `@haus-fmt/uuid` (`ts/`) are no longer published | none needed: the values stay plain values; a codec of your own with `Codec.make(Currency, …)`, set with `Schema.withCodec` ([typescript/packages/haus/README.md](../typescript/packages/haus/README.md)) |
| TypeScript, Effect | built into `@haus-fmt/effect`, rules on by default (`Haus.compile`) | host-type codecs from `@haus-fmt/effect/money`, `/geo`, `/uuid`: `Haus.decode(Order, currencyAsString, wgs84Types, uuidAsString)` |
| Python | built into `haus`, rules on by default (`haus.compile(haus.read_sources(path))`); `haus_money`, `haus_geo`, `haus_uuid` (`python/`) are deprecated | none needed: the values stay plain Python values ([python/README.md](../python/README.md)) |
| Rust | the crates `haus-fmt-money`, `haus-fmt-geo`, `haus-fmt-uuid` (`src/`), imported as `haus_money`, `haus_geo`, `haus_uuid` | in `build.rs`: `.codec("@haus-fmt/money@1#Money", "haus_money::Iso")`, `haus_money::IsoCurrency`, `haus_geo::Wgs84`, `haus_geo::Wgs84BBox`, `haus_uuid::Rfc9562` ([rust/README.md](../rust/README.md)) |
| Roc | the Roc packages (`roc/`) | modules `Iso`, `IsoCurrency`, `Wgs84`, `Wgs84BBox`, `Rfc9562`: `haus-gen roc … --codec "@haus-fmt/money@1#Money=money.Iso"` ([roc/README.md](../roc/README.md)) |
| Go | `github.com/betalyra/haus-fmt/go/ext/money`, `…/ext/geo`, `…/ext/uuid` (in the Go module, `go/ext/`) | `schema.WithCodec(money.Iso, money.IsoCurrency, geo.Wgs84, geo.Wgs84BBox, uuid.Rfc9562)`, given to `schema.Compile` ([go/README.md](../go/README.md)); the packages and their rules are built into `schema` |
| JVM | built into the `haus` library, rules on by default; host-type codecs in `org.hausfmt.ext.*` | `schema.withCodec(MoneyCodecs.MONEY, MoneyCodecs.CURRENCY, GeoCodecs.LATLNG, GeoCodecs.BBOX, UuidCodecs.UUID)` ([jvm/README.md](../jvm/README.md)) |
| Zig | in the Zig package (`zig/src/codecs.zig`) | `haus.Codecs.init(gpa, &(haus.codecs.money.iso ++ haus.codecs.geo.wgs84))`, passed as `.codecs = &codecs` ([zig/README.md](../zig/README.md)); the schemas are given as packages (`packages.Options.folders`, or embedded as a `packages.Tree`); none for `@haus-fmt/uuid` yet |

There is no haus registry (spec/packages.md §5). Anyone can publish a
schema package as an ordinary dependency: to npm, crates.io, PyPI or a private
registry, as a git dependency, or as a copy in the project. Nothing looks for
it: a program gives it to a build, as a library's bundle (its package value)
or by its directory. Name it after
something you own (`@your-domain/…`, `@your-github-org/…`), give it no install
scripts, publish every language from one source, and check it with
`haus package check` before each release ([PUBLISHING.md](../PUBLISHING.md#a-schema-package-of-your-own)).

| Package | Types | Rules |
|---|---|---|
| [`@haus-fmt/money`](money) | `Money`, `Currency` | a currency is three letters A–Z, the form of an ISO 4217 code |
| [`@haus-fmt/geo`](geo) | `LatLng`, `BBox` | latitude and longitude in range; a box's south edge not north of its north edge |

`@haus-fmt/uuid` is no longer an official package: `Uuid` is in the standard
module `std/uuid` (`import std/uuid (Uuid)`, spec §13.2). Its folder goes
away with the bindings' switch to it.
