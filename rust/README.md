# haus for Rust

| Crate | What it is |
|---|---|
| [`haus-fmt`](haus) | Imported as `haus`. Parser, data model (`haus::Value`), `Decode`/`Encode`, the standard modules (`haus::time`, `haus::uuid`), the rule engine (`haus::rules`), codecs, compact writer, JSON (`haus::json`). Passes the [conformance suite](../test-suite), JSON suite included. |
| [`haus-fmt-schema`](haus-schema) | Imported as `haus_schema`. Schema files parsed, their imports resolved (std/time, std/uuid, schema packages, relative files) and checked (spec §14), their rules loaded (spec/rules.md); data decoded and checked against them at runtime (spec §15), rules included, with positions, hints for unknown and deprecated fields and tags, and `Secret`s never shown. What `haus check` uses. Passes the schema conformance suite and the rules suite. |
| [`haus-fmt-build`](haus-build) | Imported as `haus_build`. Rust types from `.schema.haus` files, generated in `build.rs`. Also `haus-gen`, which generates the Roc modules. Uses `haus-fmt-schema` for parsing and resolving schemas. |
| [`haus-build-tests`](haus-build-tests) | Tests of the generated code. |
| [`haus-fmt-money`, `haus-fmt-geo`, `haus-fmt-net`](../extensions) | Imported as `haus_money`, `haus_geo`, `haus_net`. The official schema packages, as crates: their types, whose rules (in their `schema.haus`) the generated code checks, and codecs (`haus_net` has none: its types are strings). |

## Examples

The same examples as in TypeScript, on the same files in [`../examples`](../examples).
Run them from this folder; each one's `build.rs` generates its Rust types from the schema first:

```sh
cargo run -p haus-example-quickstart   # thread.haus: typed data, decode, encode, errors
cargo run -p haus-example-order        # order.haus: schema packages and codecs
cargo run -p haus-example-logs         # logs.haus: read and write a stream, entry by entry
```

In VS Code, rust-analyzer needs the build scripts to have run. If it reports
`OUT_DIR not set`, run "rust-analyzer: Rebuild build dependencies".

## Checking data at runtime

Reading is apart from compiling (packages.md §2): `Sources::read` reads a
schema file and the files its relative imports reach, `Package::read` a
package's directory (`read_folder` a folder of them), and `Sources::make` /
`Package::make` make the same from data the program has from anywhere (a
database, a URL, memory). `Schema::compile` takes them and reads no file.

```rust
use haus_schema::{Package, Schema, Sources};

let sources = Sources::read("order.schema.haus")?
    .with_package(Package::make(haus_money::MANIFEST, haus_money::SCHEMA)?)?
    .with_package(Package::read("vendor/acme-ids")?)?;
let schema = Schema::compile(&sources)?;                          // every file's and package's rules loaded
for issue in schema.check_text("Root", &text) {                  // every problem, with positions and hints
    let at = issue.position.unwrap();
    println!("{}:{}: {} {}", at.line, at.column, issue.severity, issue);
}
let decoded = schema.decode("Root", &haus::parse(&text)?[0])?;   // spec §15: the value an encoder writes back
println!("{decoded}");                                           // its secrets as <redacted>
let value = decoded.reveal();                                    // a haus::Value, secrets and all
```

Every type's rule, in the rule language (spec/rules.md), is checked when
decoding and encoding, always, whether it is in your own files, a
package's `schema.haus` or a standard module: a compile loads every rule
the schema reaches (a rule that doesn't load is `rule-invalid` or
`rule-too-large`, at its place), and a value one rejects is `rule-rejected`,
whose message is the rule's, and `Issue::rejection()` names the type
(`Rejection::Rule { type_id: "@haus-fmt/money@1#Currency" }`, the member
`type` of its JSON form). std/time's rules give `invalid-time` at the string
instead (spec §15). `check_text` and `check_report` check them on the same
value (numbers in their decoded spelling, open records without the fields
they don't list), so checking and decoding accept the same values and reject
the others with the same error, at the same place. A package whose manifest
still has the field `rules` of packages.md 0.2 is `package-manifest` where
a schema reaches it. `run_examples()` runs the `ok` and `bad` examples of
the schema file's rules (`rule-example`, rules.md §10, up to 200), as `haus check`
does; a compile doesn't run them. `Schema::load` (the files and packages
read and compiled in one step, with a `Locator`) stays for tools.

`decode` gives a `haus_schema::Decoded`: the decoded value, in which every
`Secret` stays hidden (spec §15, "Secrets"). `Debug` and `Display` show a
secret as `<redacted>`, and the canonical form, the hash, `compare` and the
writers take a `haus::Value`, which can't hold one: `reveal()` makes the value
one, secrets and all, and only when the code asks. `as_value()` gives the
value of one without secrets. `schema.encode("Root", &decoded)` encodes with
the schema and refuses a secret (`cannot-encode`, at the secret);
`schema.encode_with("Root", &decoded, &EncodeOptions { reveal_secrets: true, .. })`
writes them in full, by the program's choice (spec §15, "Encoding a secret").

`check_text` reports every error (spec §14, "Every error") and the hints, up
to `MAX_ERRORS` (200) errors, hints not counted: each error once (a record
missing two fields has two), nothing below a value that failed at its own
level (a wrong kind or tag), and an error inside a `Secret` once at the
secret. A document with a syntax or limit error has that one error; a
`Stream` is checked item by item, so a syntax error ends the check after the
errors of the items before it (`Issue::syntax` tells it apart). The issues
are a multiset: their order is not part of the result. `check_text_report` (and
`check_report` for parsed values) takes `CheckOptions { first, limits }`,
`first` to stop at the first error with the hints before it, and returns a
`CheckReport` whose `stopped` says that the check stopped at the cap.
`check_bytes_report` checks a file's bytes, which may not be UTF-8: in a
`Stream`, invalid UTF-8 is an error of the item it is in, after the errors of
the items before it; a document's is its one error. `check_stream` checks a stream's values as they arrive, with one cap for all
of them (`haus check -`), and `decode_item` decodes one, at its index.

## Use

```rust
// build.rs
haus_build::Config::new()
    .codec("std/time#Date", "crate::codecs::JiffDate")   // optional: your Rust type for a haus type
    .compile("src/order.schema.haus")?;

// src/main.rs
mod order { haus::include_schema!("order"); }
let order: order::Root = haus::from_str(&text)?;          // checks every rule of the schema
let text = haus::to_string(&order)?;                      // back to haus (compact)
let json = haus::json::to_string(&order)?;                // schema-based JSON (spec §16.3)
let order: order::Root = haus::json::from_str(&json)?;
```

| haus | Rust |
|---|---|
| `{ a: T, b?: U }` | `struct { a: T, b: Option<U> }` |
| `< A \| B T \| C { … } >` | `enum { A, B(T), C { … }, Unknown(haus::Unknown) }` (open), without `Unknown` when closed |
| `closed < Tag T U >` | `struct Tag(T, U)` |
| `type T = < >` | `struct T(haus::AnyTag)`, with or without a rule; written inline, a `haus::AnyTag` |
| `Maybe a`, `Result e a`, `Array a`, `Map v` | `Option<A>`, `Result<A, E>`, `Vec<A>`, `BTreeMap<String, V>` |
| `Int`, `Decimal`, `Int8`…`UInt64`, `Float64` | `haus::Int`, `haus::Decimal` (exact text), `i8`…`u64`, `f64` |
| `Date`, `Instant`, … (std/time) | `haus::time::Date`, … (the text, checked by the type's rule; codecs map them to `jiff` and others) |
| `Uuid` (std/uuid) | `haus::uuid::Uuid` (the text, checked by its rule) |
| `Any` | `haus::Value`: any value, as parsed |
| `Secret a` | `haus::Secret<A>`: `Debug` and `Display` print `<redacted>`; `expose()` / `into_inner()` give the value |
| `@deprecated("why")` on a type, field or tag | `#[deprecated(note = "why")]` |

A definition that writes out a shape (`{ … }`, `< … >`, `< >`) is a Rust type
of its own; one that only gives another type a name (`type UserId = String`,
`type Tags = Array String`, `type Same = Label`) is an alias. A rule never
decides which: adding one to a schema changes no Rust type.

A key becomes a field in snake case, with every other character as `_`
(`deliverTo` → `deliver_to`, `x.y` → `x_y`, `+1` → `_1`, `type` →
`r#type`). Two keys of one record that become the same field fail the build
(`duplicate-field`), naming them: ``in Reactions, the keys "+1" and "-1"
both become the Rust field `_1` ``. Type such a record as a map (`Map Int64`).
A type name is the Rust type's and a tag its enum variant's, unchanged; a
type parameter is a Rust type parameter in Pascal case (`item` → `Item`).
`Self` is reserved in Rust, so a type `Self`, a parameter `self` or a
variant with the tag `Self` fails the build at the name, as does a parameter
whose Rust name is its type's, another parameter's, or that of a type the
definition uses (which it would hide): ``in Answer, the tag `Self` can't be a
Rust enum variant: `Self` is reserved in Rust``. A variant defined by name
can't have the tag `ID`, which would hide the type's id (`Answer::ID`). The
one tag of a `closed < Self … >` (a struct) is fine.

A `Secret` is refused when encoded (`cannot-encode`, at the secret, spec
§15): a secret leaves the program only by its choice,
`haus::to_string_with(&x, Encoder::default().reveal_secrets())`, which writes
it in full. A decode or encode error inside it names only its place and type
(`.password: not a valid Secret String (the value is hidden)`), never the value
or a key inside it.
The generated code allows its own use of deprecated items, so a crate gets
deprecation warnings only where it touches them. Attributes haus doesn't
define (`@since`) are accepted and reported as Cargo warnings, as are uses of
deprecated types in a schema and record cases with a field named `_tag` or
`_args`, which have no schema-based JSON form (`no-json-form`);
`Config::quiet()` turns them off.

**Rules** (spec/rules.md, packages.md §6). Every type with a rule in the
rule language, in your own files, a package's `schema.haus` or a standard
module, is checked by the generated code on every value the schema decodes
or encodes, before any codec, whatever codecs are set: the build compiles
each file's rules (a rule that doesn't load fails it, `rule-invalid`), and
the module of the file carries them (`__haus_rules`, each a `haus::Ruled`).
`Money(19.90, Bitcoin)` is `rule-rejected`, and encoding a value a rule
rejects is `cannot-encode` (inside a `Secret`, `invalid-secret`).
`DecodeError::rejection()` says who rejected a value the shape accepts:
`Rejection::Rule { type_id }` for a type's rule, `Rejection::Codec {
type_id, cause }` for an application's codec (`codec-rejected`). A codec for
a type inside it doesn't change what the rule sees: decoding builds the
value the schema decoded alongside the Rust value, from its parts' values
(a codec's part gives its base type's), and the rule is checked on that,
also in the application's copy of a package's type with a rule (`BBox`,
with a codec for `LatLng` inside). So a value with rules nested in it is
decoded, read from JSON and written once, however deep the rules nest
(spec §7). No rule can be turned off or replaced: a different
definition is a type of your own, with its own rule. A codec only chooses
the Rust type (and may reject more), and carries no rule; a codec for a type
that can't have one (a generic type, a `Stream` definition) fails the build
as a mistake of its configuration (`Log is a Stream: set the codec for
Entry`).

Encoding a Rust value can fail, so `haus::to_string` returns a `Result`;
writing a `haus::Value` can't (`haus::ser::write`, `write_minimised`,
`haus::to_haus_json`, below). `haus::to_string_minimised` writes the
minimised layout of spec §11 (`Person{name:"Ada",age:36}`) instead of the
compact one, for the wire and storage.
`Encode::encode_with` (and `ToJson::to_json_with`) take a `haus::Encoder`,
which carries the limits and counts the depth while the native value is
traversed: a value nested deeper than the limit fails there with the encoder's
error (`[0][0]…: nesting deeper than 256 levels`), however deep it goes. It
also counts the characters it writes, against the text limit
(`Limits::max_text_length`, 16 Mi): a value whose parts are shared, an `Rc`
reached many times (a DAG), fails with `text-too-long` instead of expanding
without bound (spec §7.2, §9.8). It checks the numbers it makes
(`number-too-long`, `exponent-too-large`), and a raw value
(an `Any`, an unknown variant's payload) for its depth where it is put: the
value keeps the lengths it was built with (spec §7). `Decode::decode_with`
takes a `haus::Decoder` in the same way. For a reader with other limits,
`haus::to_string_with(&x, Encoder::new(&limits))`: integers are written in
decimal, and one longer than its number limit is an `EncodeError`
(`number-too-long`).

### Values built in code

A `haus::Value` is always a haus value (spec §11, "Values built in code"):
its parts' constructors reject what isn't one with a `haus::ValueError` and
the code of the mistake, so nothing built can fail later for that reason.

```rust
use haus::{Number, Record, Tag, Value};

let mut order = Record::new();
order.insert("id", 255)?;                                  // integers, strings, bytes, arrays, bools: `From`
order.insert("total", Value::number("19.90")?)?;           // invalid-number: "01", "NaN", ""
order.insert("status", Value::variant("Paid", vec![])?)?;  // invalid-tag: "paid", "A-B"
order.insert("id", 1).unwrap_err();                        // duplicate-key
let order = Value::from(order);
Number::new("1E+05")?;                                     // normalized as the parser reads it: 1e5
Record::from_fields([("a", Value::from(1)), ("b", Value::from(Tag::new("None")?))])?;
```

`Number::new` normalizes the literal as the parser does (`1E+05` is `1e5`,
`0xFF` is `255`, `1_000` is `1000`). Every constructor checks the default
limits of spec §7 where the value is built (`text-too-long` for its length as
it is written out, `number-too-long` on the normalized literal,
`exponent-too-large`, `nesting-too-deep`; the `with_limits` constructors take
others), so a value that exists is read back by a reader with the default
limits, and the writers, `canonical`, `hash`, `hash_all`, `equals` and
`compare` have no error. A value's parts are reached by shared reference
only, so a value doesn't change once built (spec §11). `Record::insert` rejects a key the
record has already (`duplicate-key`, leaving the record as it was) rather
than replacing its value. It takes time linear in the key, also for records
with many keys. `Number` and `Tag` deref to their
text, and a `Tag` compares with a `&str` (`tag == "None"`). The JSON value
type is checked the same way: `haus::json::JsonNumber::new` takes only a JSON
number, and a `haus::json::JsonObject` (`Json::Object`) has each member name
once (`JsonObject::insert`, `JsonObject::from_members` and `Json::object`
reject a name twice with `duplicate-key`).

`haus::Int` is an integer of any size, kept as its digits and written back
unchanged. `to_i64()` / `to_i128()` give it as a native integer when it fits; the
`bigint` feature adds conversions to and from `num_bigint::BigInt`. For a native
integer that must fit, the schema says `Int64` (out of range is a decode error).

A schema can be split into files: `import ./common (Address)` reads
`common.schema.haus` next to it (spec §13.3). The files it imports, directly
or not, are generated into the same output, each as a module named after its
path from the schema's directory: `order::common::Address`,
`order::billing_common` for `billing/common.schema.haus`,
`order::up_shared_money` for `../shared/money.schema.haus`. Their ids are
their paths from the build's root (`./src/billing/common#Address`), so two
`common.schema.haus` in different folders are different files. Two schemas
compiled separately each get their own copy of a file both import.
Relative imports stay inside the build's root (spec §13.3): for
`Config::compile`, the crate's directory (`CARGO_MANIFEST_DIR`, for a schema
inside the crate; `Config::root` widens it, relative to the crate's
directory, such as `.root("..")` to share files with a sibling crate); for
`haus_schema::Schema` and `haus-gen`, the schema's real directory unless
`Sources::read_with_root`, `Options::root` or `--root` says otherwise (a relative one is relative to
the schema's real directory). The schema and the root are resolved to real
paths once, at the start. `..` names above the root are
`import-outside-root`, rejected before anything is looked at; a relative
import follows no symbolic link: each name of its path must be listed by
its directory with that spelling and must not be a link
(`import-not-found`, without saying where the link points), and a file in
a package's directory, looked for up to the root, is `package-path` (a
directory there that can't be listed is `import-not-found`). Messages show
paths relative to the root. Every schema
file is read as a regular file, opened by its real path without following
a link and without blocking. Packages are given explicitly or come from
Cargo: none is searched for, such as in `node_modules`.

Schema packages are ordinary dependencies: a crate with `package.haus` and
`schema.haus`, `links = "<its library name>"`, `haus_build::package()` in its
build script and `haus::include_schema!("schema")` in its `lib.rs`. A crate
that depends on it directly can `import @org/name (…)`; the types are the
package crate's own (`haus_money::Money`), so codecs written for them work in
every crate. haus-fmt-schema never prints (it backs tools whose output must stay
clean); haus-fmt-build tells Cargo to rerun when a package's files change,
from `Packages::files()`.

- Generated code names a package's crate by its `links`, so `links` must be
  the library name, and the crate's version must be the one in `package.haus`:
  `haus_build::package()` stops the package crate's own build otherwise, with
  a message that says what to change. `haus package check` finds the same
  mistakes without a build.
- **Don't rename schema package dependencies** (`money = { package =
  "haus-fmt-money", … }`): generated code refers to `::haus_money`, which a
  renamed dependency isn't, and rustc reports `E0433` inside the generated file.
- Imports are checked as everywhere (spec §13.3): `@org/name@2` with version
  1.4.0 installed is `import-version`, two packages with one name are
  `duplicate-package`. Cargo resolves the crates and checks their version
  ranges, and nothing is searched.
- A crate's own files import only the packages of its direct dependencies. A
  package that only a dependency depends on is `import-not-found`: add the
  crate that provides it to `[dependencies]`, as the message says. The
  official packages are the crates `haus-fmt-money`, `haus-fmt-geo` and
  `haus-fmt-net`.
- The packages a dependency's schema imports are found through it:
  `haus_build::package()` passes on the packages its schema reaches
  (`cargo::metadata=haus_graph=…`) and re-exports its dependencies' crates
  (`__haus_deps`, hidden), so generated code can name
  `::haus_orders::__haus_deps::haus_ledger::Note` without the crate
  depending on `haus_ledger`.
- A codec applies wherever its type occurs (spec §13.4), inside packages'
  types too: the packages' types that contain the codec's type, directly or
  not (`@acme/orders@1#Order` with a `@haus-fmt/money@1#Money` inside), are
  generated again in your crate, one module per package
  (`order::acme_orders::Order`), with the codec applied. The packages'
  other types stay their crates' own (`haus_orders::Customer`), so code
  that uses them works with every crate. Without codecs, nothing is copied,
  and a type with a codec of its own isn't either: its codec decodes the
  package's type.
- Every named type without parameters can have a codec: your own, a
  package's, std/time's, and the prelude's (`prelude#Decimal` applies to
  every `Decimal`, in packages' types too). One codec per id: a second
  `.codec(…)` for an id fails the build, as a mistake of its configuration
  (an error without a code: `Error::code()` is `None`), and one for an id the
  schema has no type for fails it with `unused-codec`.
- A codec gets the value as the schema decoded it (its `Base`), never what
  the codecs of its parts made of it, and the type's rule is checked before
  it, so a rule holds whatever codec you set for a type or a part.
- A codec rejects with its own error type, `Codec::Error`: any
  `std::error::Error + Send + Sync`, or just a `String` (`Infallible` for
  one that never rejects). The value is `codec-rejected`, with the type's id,
  and the error is its cause: `DecodeError::source()`, which you downcast
  (`e.source().and_then(|c| c.downcast_ref::<MyError>())`). The message is
  the cause's; the JSON form has the member `type`, not the cause.
- A codec for a type that can't have one (a generic type, `prelude#Maybe`, a
  `Stream` definition) fails the build as a mistake of its configuration,
  naming why: `Log is a Stream: set the codec for Entry`.
- A codec runs also when a whole value is decoded as its type (spec §13.4).
  The generated name of one of your types with a codec is the codec's host
  type, `pub type Money = haus::Coded<crate::Cents>`, so decoding as `Money`
  runs the codec; the type without the codec, the codec's `Base`, is
  `MoneyBase`. A package's types are its crate's: decode one through a codec
  as `haus::Coded<C>`: `haus::from_str::<haus::Coded<haus_money::MoneyCodec>>(text)`.

The official crates' generated code checks their packages' rules (in their
`schema.haus`) wherever the type is decoded or encoded, with or without
codecs. They also have codecs, which only choose a Rust type for the values
the rules accept and keep the value (spec §13.4):

| Crate | Codec | For | Rust type |
|---|---|---|---|
| `haus_money` | `MoneyCodec` | `@haus-fmt/money@1#Money` | `MoneyValue { amount: Decimal, currency: CurrencyCode }`: the exact amount, scale kept |
| `haus_money` | `CurrencyCodec` | `@haus-fmt/money@1#Currency` | `CurrencyCode`: three letters A–Z |
| `haus_geo` | `LatLngCodec` | `@haus-fmt/geo@1#LatLng` | `Point` (`lat()`, `lng()`): the floats as decoded, `-0` kept |
| `haus_geo` | `BBoxCodec` | `@haus-fmt/geo@1#BBox` | `Bounds` (`sw()`, `ne()`, `crosses_antimeridian()`) |

```rust
haus_build::Config::new()
    .codec("@haus-fmt/money@1#Money", "haus_money::MoneyCodec")
    .codec("@haus-fmt/money@1#Currency", "haus_money::CurrencyCodec")
    .codec("@haus-fmt/geo@1#LatLng", "haus_geo::LatLngCodec")
    .codec("@haus-fmt/geo@1#BBox", "haus_geo::BBoxCodec")
    .compile("app.schema.haus")?;
```

Each codec is optional: the rules are checked without them.

Streams (spec §6) are read as the values arrive: `haus::stream::decode::<T, _>(reader)`
is an iterator over any `std::io::Read`, and `haus::stream::encode` writes one value per
line (`encode_with` for other limits). `haus::stream::Reader` does no I/O itself (push byte chunks, split anywhere, get
the completed values), so an async adapter is a short loop around it.

Without a schema, `haus::parse` reads any haus text into `Value`s: a parser in
the sense of spec §13.1, which knows no types. `haus::parse_one` reads a
single document: exactly one value, or `not-one-value` at the end of the
input (spec §6).

## Error codes

Every error has a code from the catalogue of spec §17 ([`spec/errors.md`](../spec/errors.md)),
the same in every binding: `haus::ErrorCode`, an enum (`ErrorCode::PayloadNewline`)
whose `as_str()` is the code (`payload-newline`), with its `category()`, the
catalogue's fix as `hint()`, and `docs()`, `https://haus-fmt.org/docs/errors#<code>`.
`ErrorCode::from_name("payload-newline")` goes the other way.

| Error | Code | Also |
|---|---|---|
| `haus::SyntaxError` (haus text, JSON text) | `.code` | `line`, `column`, `expected()`, `found()`, `hint()` |
| `haus::DecodeError`, `haus::EncodeError` (typed values, JSON mappings) | `.code` | `path`, `place()` (`$.items[2].price`), `expected()`, `found()`, `hint()` |
| `haus::Error` (any of them, or I/O) | `code()`, None for I/O | |
| `haus_schema::Error`, `Warning` (schema files, imports) | `code()` | `position()`, `hint()` |
| `haus_schema::Issue` (checking data) | `.code` (`missing-field`; hints: `unlisted-field`, `deprecated`, …) | `position`, `path_string()` |

`hint()` is a fix for the case at hand where one is known (`Put the payload on
the same line as Heartbeat, …`), else the catalogue's. Each of them has
`to_json()`, the JSON form of §17, written with haus's own JSON writer:

```rust
let e = haus::parse("Heartbeat\n{ at: 1 }").unwrap_err();
assert_eq!(e.code, haus::ErrorCode::PayloadNewline);
println!("{}", e.to_json());
// {"code":"payload-newline","message":"expected ',' between top-level values, found '{'","line":2,"column":1,
//  "expected":"','","found":"'{'","hint":"Put the payload on the same line as Heartbeat, …","docs":"https://haus-fmt.org/docs/errors#payload-newline"}
```

`haus::ErrorJson { … }.write()` gives the same form for errors of your own.
The table of codes, `haus/src/error_codes.rs`, is generated from
`spec/errors.haus` by a test, which reads the catalogue with this crate's
parser and fails when the file is out of date; regenerate it with
`HAUS_WRITE_ERROR_CODES=1 cargo test -p haus-fmt --test error_codes`. The
conformance tests compare codes (`invalid/NAME.error`, `code` in `Err` cases),
and every example of the catalogue gives its code.

## Formatting

`haus::format(text, &options)` writes a file in one of the three layouts of spec §11,
byte for byte the same as the TypeScript formatter (both pass the
[format suite](../test-suite/format)):

```rust
let pretty = haus::format(&text, &haus::FormatOptions::default())?;   // keeps comments and blank lines
let compact = haus::format(&text, &haus::FormatOptions { style: haus::Style::Compact, ..Default::default() })?;
let minimised = haus::format(&text, &haus::FormatOptions { style: haus::Style::Minimised, ..Default::default() })?;
```

| `FormatOptions` field | Default | |
|---|---|---|
| `style` | `Style::Pretty` | `Pretty`: one entry per line in every non-empty record and array (a short array of scalars, `[1, 2]`, stays on one line), comments and blank lines (at most one) kept. `Compact`: every top-level item on one line, comments dropped. `Minimised`: compact without whitespace between tokens (`Person{name:"Ada",age:36}`), for the wire and storage. |
| `indent` | 2 | Spaces per level, at most 16 (`FormatOptions::MAX_INDENT`): `format` panics on more, `FormatOptions::check` tells without panicking. |
| `width` | 80 | Arrays of scalars and positional payloads like `Money(7.90, EUR)` stay inline up to this width, counted in code points and including the comma after the entry. |
| `stream` | `false` | The file is a stream, in every layout: a comma after every top-level item, a single one too, so that a log holding one item so far can be appended to (`haus fmt --stream`). Without it a single item has none; more than one, or none, are written the same either way. |
| `limits` | `Limits::default()` | The limits the text is parsed with. Its text limit is that of the formatted text too: of the whole, or of each item with `stream`. |

Numbers, single-line strings and byte strings keep their source spelling
(`0xFF` stays `0xFF`, `x"9f86 d081"` keeps its blank, also in minimised), and
formatting the output again changes nothing. Every layout escapes U+2028 and
U+2029 in strings, and no line of a pretty block string ends in a space or
tab (the last one is written `\u{20}` or `\t`), so an editor that trims
trailing whitespace can't change the value. A tool that rewrites a file in
place in compact or minimised should refuse when `haus::has_comments` is
true, unless asked to drop them (spec §11). A text
that doesn't parse gives the same `SyntaxError` as `haus::parse_with`, as a
`haus::Error`. Formatted text over the text limit is `text-too-long`: no
reader with that limit could read it back, and deep nesting can make pretty
text hundreds of times as long as it was. `haus::format_to` writes to a sink
in pieces, and stops there. The formatter uses no call stack per level of nesting: at
`haus::MAX_SUPPORTED_DEPTH` the parser that checks the text is the deepest
part, within a 2 MiB thread.

## Canonical form and hashing

The canonical form (spec §12) is one exact text per value, the same in every
binding; hashes are SHA-256 of it (the `hash` feature):

```rust
let v = haus::parse(r#"Order { total: 19.90, id: 0xFF }"#)?.remove(0);
haus::canonical(&v);                   // String: Order{id:255,total:19.90}
haus::hash(&v);                        // String: 64 lowercase hex digits
haus::hash_all(&values);               // a whole file: the forms joined by `,`
haus::equals(&a, &b);                  // bool
haus::compare(&a, &b);                 // Ordering, by the canonical bytes
```

Every value has a canonical form, also one built in code (its constructors
take only haus values, see above), and none of these fail: numbers are
written in decimal, an integer of any size with all its digits, also one
built in code or parsed with a larger `max_number_length`. A number built
from another spelling (`Number::new("1E+05")`) is normalized already, so it
hashes as the value parsed from it. No limit applies: a value deeper or
longer than a writer's limits still has a canonical form. The copies of a
value share its parts, so a value built of copies can be much longer than
the memory it takes; its length, checked where it is built, bounds what it
is written with.
`equals` compares the values themselves, records whatever the order of
their keys, without writing their canonical forms.

A `Value` or `haus::Json` built in code may nest any depth (spec §7): the
canonical form, `==` and dropping it take a stack on the heap, not one call
per level, as does `clone` of a `Json` (a clone of a `Value` shares its
parts), and `{:?}` shows the first `haus::DEBUG_DEPTH` (64) levels, then `…`
(the writers recurse, and stop at the depth limit). Tested with a million levels in a 512 KiB thread. As `Value` and `Json` implement
`Drop`, take their parts out with a reference
(`if let Value::Array(items) = &mut v { std::mem::take(items) }`) rather than
by moving them out of a `match`. Types that haus-fmt-build generates for a
recursive schema type (`Box<Tree>`) drop the way Rust drops them, one call
per level: a value built in code far deeper than the depth limit can
overflow the stack when dropped (decoding never builds one).

## Threads

Every type you share is `Send` and `Sync`, checked at compile time: values, `Limits`, `FormatOptions`, errors and a built `haus_schema::Schema`. Parsing, writing, formatting, the canonical form, hashing and equality keep their state in the call, so they can run on many threads at once (spec §9).

## Limits

Reading enforces the limits of spec §7, `haus::Limits`: by default a depth of
256, number literals of 1000 characters (hex literals of at most 829 hex
digits, `Limits::max_hex_digits()`, so that every integer fits in decimal),
exponents up to 6144, and the text limit, `max_text_length`: 16 Mi characters
of a text given whole, of one value of a stream or line of JSON Lines, and of
a value built in code as it is written out (spec §7.2). Strings, record keys
and tags have no limit of their own. Encoding a native value checks the same
limits, so one whose parts are shared (an `Rc` reached many times) and would
expand without bound ends with `text-too-long`. The canonical form and hashing
of a `Value` need no limit. A writer of several values (a stream,
`to_string_all`, JSON Lines) counts each on its own and reports an error in
value i at `$[i]`. Every reader and writer has a version that takes
other limits:

| | With limits |
|---|---|
| haus text | `haus::parse_with`, `haus::stream::Reader::new(Options { limits, .. })`, `stream::values_with` |
| decoding a `Value` | `Decode::decode_with(&value, Decoder::new(&limits))` |
| writing for such a reader | `haus::to_string_with`, `stream::encode_with`, `Encode::encode_with(Encoder::new(&limits))` |
| JSON | `json::parse_with`, `json::write_with`, `json::from_str_with`, `json::to_string_with`, `json::from_haus_json_with`, `json::import_json_with`, `json::from_self_describing`, `json::import`, `FromJson::from_json_with(json, Decoder::new(&limits))` |

`haus::MAX_SUPPORTED_DEPTH` is 256, the default: the parser, decoding,
encoding and the JSON mappings recurse once per level of nesting, so this
crate supports no deeper limit (lower ones are fine). Every function above
rejects a larger `max_depth` before reading or writing anything, with an
error that names the maximum: `max_depth 300 is more than the supported
maximum, 256`. The JSON reader and writer and the canonical form use no call
stack per level.

At 256 levels, the deepest paths, the parser and the self-describing JSON of
nested variants, take up to about 1.5 MiB of stack in a debug build and less
than 0.5 MiB in a release build (measured on aarch64 macOS): within the 2 MiB
stack of a spawned thread, a test thread or an async task, and the 8 MiB of a
main thread. In a release build every path also fits a 512 KiB thread (a
secondary thread's default on macOS), as spec §7 asks to test (`cargo test
--release` runs those tests; a debug build skips them, and 256 is the least
maximum the spec allows, so it can't be lowered to fit). Code that
haus-fmt-build generates for a recursive type takes stack in proportion to the
type's size: a record of 30 fields that holds itself in a `Maybe` takes about
18 KiB per record to encode in a debug build (7 KiB in a release build), so
128 of them, 256 levels, need more than 2 MiB in a debug build. Keep
recursive types small, or give the thread that reads them a larger stack.

## JSON

The three JSON forms of spec §16, with a strict reader (I-JSON: no duplicate
member names, no unpaired surrogates, the limits of §7, number text kept
exactly) and a writer, both in `haus::json`. No new dependencies. The caller
says which form it reads: the data never decides.

| | Function |
|---|---|
| Schema-based JSON, with a type (§16.3) | `haus::json::to_string(&x)`, `haus::json::from_str::<T>(text)` for any `T: ToJson` / `FromJson` |
| Self-describing JSON (§16.2) | `haus::to_haus_json(&value)`, `haus::from_haus_json(text)`: `{"_haus": 1, "_value": {"_tag": "Some", "_args": [{"_num": "19.90"}]}}` |
| JSON import, without a schema (§16.1) | `haus::import_json(text) -> Value` (`null` is `None`, `true` is `True`); it only reads |
| JSON Lines | `haus::json::to_string_all`, `from_str_all`, and `encode` / `decode` over `std::io`; `to_haus_json_lines`, `from_haus_json_lines` (an envelope per line) |
| The JSON tree | `haus::Json` (numbers as text), `haus::json::parse`, `haus::json::write` |

haus-fmt-build implements `ToJson` and `FromJson` for every generated type; the
prelude types implement them in `haus`. `Int`, `Int64` and `UInt64` are
strings (`"-12"`), `Decimal` a string with its scale (`"19.90"`), `Bytes`
base64, floats in the spelling of §15 (`"NaN"`, `"Infinity"`, `"-Infinity"`
as strings), a closed variant of tags without payload a string (`"Debug"`),
other variants objects with `"_tag"` (`{"_tag": "Circle", "r": 1.5}`,
`"value"`, `"values"`; a record case has its fields beside `"_tag"` however
the record is written, so `Circle Disc` with `type Disc = { r: Float64 }`,
which Rust keeps as `Circle(Disc)`, writes the same as `Circle { r: Float64 }`), unknown tags `{"_tag": …, "_args": […]}` with the
arguments' self-describing values, and `Any` its self-describing value, both
without the envelope. A `Maybe` is
`null` or the value when its inner JSON can't be `null`, and tagged otherwise:
each type says so in `ToJson::NULLABLE`. A `Secret` is refused
(`cannot-encode`, at its place in the haus value) unless the encoder reveals
secrets (`haus::json::to_string_with(&x, Encoder::default().reveal_secrets())`),
and a read error inside it names only its place and type. A record payload with a
field named `_tag` or `_args` has no schema-based form: writing or reading it
is an error. Writers escape DEL, C1 and bidi controls as well as what JSON
requires; the self-describing reader rejects them raw.

Schema-based JSON may nest 4·256 + 1 levels and self-describing JSON one more
for its envelope, so that the forms of a value at the depth limit are
readable; the import's JSON nests 256. Reading it with a type counts the levels of the haus
value as it goes (`FromJson::from_json_with` takes a `haus::Decoder`, as
`ToJson` takes an `Encoder`), so JSON nested deeper than the depth limit fails
there instead of recursing on; `json::from_str` then encodes the result to
check it (so it needs `T: Encode` too). The reader and writer use no call
stack per level.

```sh
cargo test                                                   # everything, with the conformance suite
cargo run -p haus-fmt --example errors -- ../test-suite/invalid/*.haus   # print each syntax error and its code
```

## More details

- **Type and tag names.** A type name is the Rust type's and a tag its enum variant's, unchanged; a type parameter becomes a Rust type parameter in Pascal case (`item` → `Item`). `Self` is reserved in Rust, the only keyword these names can be, so a type `Self`, a parameter `self`, or a variant with the tag `Self` fails the build, at the name or tag ([`duplicate-type`](https://haus-fmt.org/docs/errors#duplicate-type), [`invalid-parameter`](https://haus-fmt.org/docs/errors#invalid-parameter), [`duplicate-tag`](https://haus-fmt.org/docs/errors#duplicate-tag)). So does a parameter whose Rust name is its type's (`type A a`), another parameter's (`x_y` and `xY`), or a type's the definition uses, which it would hide (`item` in `type Box item = { x: item, y: Item }`); and the tag `ID` in a variant defined by name, whose variant would hide the type's id (`Answer::ID`). The one tag of a `closed < Self … >`, a struct named after the type, is fine, and so is `ID` in an inline variant, which has no id.
- **Types written inline.** A record or variant written inside another type is a type of its own, named after its place: `Order.status` is `OrderStatus`. A field or tag that a spread copies has the type generated where it is written, so with `type Draft = { ...Order }` a `Draft` has a `status: OrderStatus` too. The record a tag takes is part of the enum (`Event::Placed { id }`), unless it has more than 32 fields: then it is a struct, `Event::Placed(EventPlaced)`.
- **Very deep types.** A type that stands for more than about 100 generic types inside each other (arrays of arrays, `Secret`s of `Secret`s), also through names, is over the depth that rustc follows by default. It says so, and `#![recursion_limit = "1024"]` in your crate allows it.
- **Types of their own and aliases.** A definition that writes out a shape (`{ … }`, `< … >`, `< >`) is a Rust type of its own; one that only gives another type a name (`type UserId = String`, `type Tags = Array String`) is an alias. So `type Currency = < >` is `struct Currency(haus::AnyTag)`, whether it has a rule or not: adding a rule changes no Rust type. A `< >` written inline, in a field or an argument, is a `haus::AnyTag`.
- **Checking.** `Schema::check_bytes_report` checks a file's bytes, which may not be UTF-8: in a `Stream`, invalid UTF-8 is an error of the item it is in, after the errors of the items before it. `Schema::check_text_report` reports at most `MAX_ERRORS` (200) errors and, counted apart, `MAX_HINTS` (200) hints; `stopped` says it stopped at the errors' cap, and `hints_left_out` counts the hints past theirs, which don't stop the check. An issue's `path` is whole; `path_string()` cuts each key at 40 characters, as `haus check` shows it.
- **Files.** A relative import is walked on handles on Unix: each directory is opened in the one before it without following a link, and the file in the last one, so a directory swapped for a link while the schema loads is never followed. On Windows the walk is by path (each name checked for a reparse point) and Rust's standard library has no stable file identity: a file is compared with the one checked by its size, creation time and last write time, and a regular file swapped in between with all three the same isn't told apart.
- **Official packages.** A crate whose `package.haus` says `@haus-fmt/money`, `@haus-fmt/geo` or `@haus-fmt/net` must be the official package byte for byte (else [`duplicate-package`](https://haus-fmt.org/docs/errors#duplicate-package)), and any other name in the scope `@haus-fmt/` is [`package-manifest`](https://haus-fmt.org/docs/errors#package-manifest).

For a type of your own schema files, name the type instead of writing its id: `.codec_for("Money", "crate::Cents")` is the codec for the `Money` the schema compiled defines or imports, wherever its file is (a name it doesn't have fails the build).

```rust
haus_build::Config::new()
    .codec_for("Money", "crate::Cents")   // Money of src/shared/money.schema.haus: ./src/shared/money#Money
    .compile("src/order.schema.haus")?;
```

To compile one schema twice with different codecs, give the second a name: `.compile_as("src/order.schema.haus", "order_cents")` writes it to `order_cents.rs`, for `haus::include_schema!("order_cents")`.

Their ids start with `./`, then the file's path from the build's root (by default the crate's directory) without `.schema.haus`, the same in every language: `./src/order#Order` for `Order` in `src/order.schema.haus` (`Order::ID`). So a file's id is never a package's (`@haus-fmt/money@1#Money`) or a standard module's (`std/uuid#Uuid`): a file of yours called `src/std/uuid.schema.haus` defines `./src/std/uuid#Uuid`, and a codec for the standard `Uuid` never runs on it. With `haus_schema`, `schema.definition("Order")` gives a type of the file by name, with its `id`; a schema from text has the ids `./schema#Order`. The entry file's name and the directories from the root to it must be names an import could spell (letters, digits, `_`, `-`, `.`, not `.` first): `My Schema.schema.haus` is [`import-not-found`](https://haus-fmt.org/docs/errors#import-not-found). A package's `schema.haus` loaded as the entry file is that package: its types have the package's ids.
