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
the others (and `package.haus`). A package without a `package.json`
(`@haus-fmt/net`, which never had an npm or a Python package) keeps its
version in `package.haus`, and the script copies it into `Cargo.toml`.

The official packages are built into every binding's library, rules
included, and can't be replaced (spec/packages.md §3): a copy given to a compile
must be byte for byte the built-in one. Rust and Roc are the exceptions: Rust
uses crates (as Cargo finds them without a search) and Roc uses generated
packages (`extensions/*/roc/`). Zig has them built in too, as
byte-checked copies (`zig/src/official/`). The `Cargo.toml` makes each one
a crate (its build script generates the Rust types), and `roc/` is a Roc
package with the module generated from it (`roc/examples/gen.sh`). The npm
packages (`package.json`, `ts/`) and the Python packages (`python/`) were the
earlier form; they are deprecated and not published again.

Codecs for host types:

| Language | Package | Codecs |
|---|---|---|
| TypeScript | built into `@haus-fmt/haus`, their rules always checked (`Schema.compile`); handles and package values in `@haus-fmt/haus/money`, `/geo`, `/net`, `/uuid` (`std/uuid`); the npm packages `@haus-fmt/money`, `@haus-fmt/geo` (`ts/`) are no longer published | none needed: the values stay plain values; a codec of your own with `Codec.make(Currency, …)`, set with `Schema.withCodec` ([typescript/packages/haus/README.md](../typescript/packages/haus/README.md)) |
| TypeScript, Effect | built into `@haus-fmt/effect`, their rules always checked (`Haus.compile`) | host-type codecs from `@haus-fmt/effect/money`, `/geo`, `/net`: `Haus.decode(Order, currencyAsString, geoTypes, netAsStrings)` |
| Python | built into `haus`, their rules always checked (`haus.compile(haus.read_sources(path))`); `haus_money`, `haus_geo` (`python/`) are deprecated | none needed: the values stay plain Python values ([python/README.md](../python/README.md)) |
| Rust | the crates `haus-fmt-money`, `haus-fmt-geo`, `haus-fmt-net` (`src/`), imported as `haus_money`, `haus_geo`, `haus_net`; their rules (in `schema.haus`) checked by the generated code | in `build.rs`: `.codec("@haus-fmt/money@1#Money", "haus_money::MoneyCodec")`, `haus_money::CurrencyCodec`, `haus_geo::LatLngCodec`, `haus_geo::BBoxCodec`; `haus_net` has none, its types are strings ([rust/README.md](../rust/README.md)) |
| Roc | the Roc packages (`roc/`); `haus-gen` copies their types into the generated module, their rules checked by the Roc rule engine | none needed; a codec module of your own: `haus-gen roc … --codec "@haus-fmt/money@1#Money=Cents"` ([roc/README.md](../roc/README.md)) |
| Go | `github.com/betalyra/haus-fmt/go/ext/money`, `…/ext/geo` (in the Go module, `go/ext/`); `@haus-fmt/net` needs none | `schema.WithCodec(money.MoneyCodec, money.CurrencyCodec, geo.LatLngCodec, geo.BBoxCodec)`, given to `schema.Compile` ([go/README.md](../go/README.md)); the packages and their rules are built into `schema` |
| JVM | built into the `haus` library, their rules always checked; host-type codecs in `org.hausfmt.ext.*` | `schema.withCodec(MoneyCodecs.MONEY, MoneyCodecs.CURRENCY, GeoCodecs.LATLNG, GeoCodecs.BBOX, UuidCodecs.UUID)` ([jvm/README.md](../jvm/README.md)) |
| Swift | built into the `Haus` library, their rules always checked | none needed: the values stay checked values; a codec of your own with `SchemaCodec` ([swift/README.md](../swift/README.md)) |
| Zig | built into the Zig package (`haus.official`, `zig/src/official.zig`), their rules always checked | none needed: the values stay `Decoded` values; a codec of your own with `haus.Codec(T).init("@haus-fmt/money@1#Money", …)`, listed in a `haus.decoding.Codecs` and passed as `.codecs = &codecs` ([zig/README.md](../zig/README.md)) |
| Blood | built into the Blood package (`blood/official.blood`), their rules always checked | none needed: the values stay `Decoded` values ([blood/README.md](../blood/README.md)) |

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
| [`@haus-fmt/net`](net) | `HttpUrl`, `Url`, `Email`, `Ipv4`, `Ipv6`, `Ip` | an `http` or `https` URL (RFC 9110, non-empty host, no userinfo); an absolute URI (RFC 3986); an email address (WHATWG HTML, the local part a dot-atom, RFC 5321's lengths); IPv4 without leading zeros, IPv6 in RFC 4291's text forms without a zone id |

`@haus-fmt/uuid` is no longer an official package: `Uuid` is in the standard
module `std/uuid` (`import std/uuid (Uuid)`, spec §13.2).
