---
title: Go
description: Parse haus into haus.Value, check and decode it with a schema at run time, and map types onto your own with codecs.
---

Parse haus into `haus.Value`s, and compile a schema at run time to decode and check them. Codecs turn a haus type into your own Go type. Standard library only, Go 1.26 or later.

## Install

```sh
go get github.com/betalyra/haus-fmt/go
```

Imported as `haus`; schemas are in the package `schema`, the codecs of the official packages in `ext/money` and `ext/geo`. The tagged version, v0.1.0, is older than this page: until the next release, use the module from the [repository](https://github.com/betalyra/haus-fmt/tree/main/go) with a `replace` directive.

## Read and write

```go
import haus "github.com/betalyra/haus-fmt/go"

v, err := haus.Parse([]byte(`{ id: 7, total: 44.40, status: Shipped { tracking: "DE-4711" } }`))
if err != nil {
	log.Fatal(err) // a *haus.Error with Code, Line and Column
}
order := v.(haus.Record)
total, _ := order.Get("total")
fmt.Println(total.(haus.Number)) // 44.40: exact, never a float

out, err := haus.FormatValue(v, haus.Compact.Options())
// { id: 7, total: 44.40, status: Shipped { tracking: "DE-4711" } }
```

A `haus.Value` is one of `Number`, `String`, `Bytes`, `Array`, `Record` and `Variant`: use a type switch. Values don't change: the constructors (`haus.NewRecord`, `haus.NewVariant`, …) check every limit when a value is built and return an error, and a changed value is a new one built from the parts. So `haus.Canonical`, `haus.Hash` and `haus.Equals` (a `bool`) never fail, and writing a value fails only in the pretty layout, when its indented text is over the text limit ([`text-too-long`](/docs/errors#text-too-long)). `haus.ParseAll` reads a file of several values (a stream).

## With a schema

```go
import "github.com/betalyra/haus-fmt/go/schema"

sources, err := schema.ReadSources("order.schema.haus") // the file and what it imports
s, err := schema.Compile(sources)                       // reads no file
order, _ := s.Type("Order")

decoded, err := order.Parse([]byte(`{ id: 7, lines: [{ sku: "TEA-01", qty: -1 }] }`))
var e *haus.Error
if errors.As(err, &e) {
	fmt.Println(e.Code, e.Path) // out-of-range $.lines[0].qty
}
```

Reading is apart from compiling: `schema.ReadSources` reads the schema file and the files it imports, `schema.ReadPackage` a package's directory, and `schema.NewSources` and `schema.NewPackage` take the same as text from anywhere (a database, an embedded `fs.FS`). `schema.Compile` reads no file; `schema.Load` is the two in one call.

`Decode` and `Parse` give a `schema.Decoded`: the value an encoder writes back, with each secret hidden. A `Stream` file is checked item by item, and a check reports at most 200 errors (hints don't count). To report every problem of a file with its position, as an editor does:

```go
for _, issue := range s.CheckText("Order", text) {
	fmt.Println(issue) // 4:17: $.lines[1].qyt: qyt is not a field of this closed record. Did you mean qty? [unknown-field]
}
```

What each haus type becomes: [host types](/docs/types#host-types-in-each-language).

## Packages, rules and codecs

The standard modules (`std/time`, `std/uuid`) and the official packages (`@haus-fmt/money`, `@haus-fmt/geo`, `@haus-fmt/net`) are built in, with their rules: `Money(44.40, Eur)` is rejected ([`rule-rejected`](/docs/errors#rule-rejected)), since the rule of `Currency` takes three capital letters. Nothing is looked for: every other package is given, as a value or a directory.

```go
acme, _ := schema.ReadPackage("vendor/acme-ids")
s, err := schema.Compile(sources, schema.WithPackage(acme))
```

Rules are written in the rule language in the schemas, a package's `schema.haus` too, and every one is checked by the same rule engine, always: there is nothing to supply and nothing to turn off. A rule that doesn't load fails the compile ([`rule-invalid`](/docs/errors#rule-invalid)). A rule sees the value the schema decoded, before any codec, the same in a check as when decoding; a rejection is `rule-rejected` at the type's place, the error's `Type` names the type's id (`@haus-fmt/money@1#Currency`), and its message is the rule's. When encoding it is `cannot-encode`, inside a `Secret` `invalid-secret`; a std/time string its rule rejects is [`invalid-time`](/docs/errors#invalid-time).

A codec chooses the host type of a named type, by its id, or for a type of your own files by its name in the schema:

```go
instantAsTime := schema.NewCodec("std/time#Instant",
	func(v haus.Value) (time.Time, error) { … },
	func(t time.Time) (haus.Value, error) { … })
skus := schema.NewCodecFor("Sku", // the schema's own Sku: its id, ./order#Sku, is resolved by the compile
	func(v haus.Value) (Sku, error) { … },
	func(s Sku) (haus.Value, error) { … })
s, err := schema.Compile(sources, schema.WithCodec(instantAsTime, skus, money.MoneyCodec, geo.LatLngCodec))

root, _ := s.Type("Root")
order, err := schema.Decode[Order](root, text) // with a codec for Root too
v, err := schema.EncodeFrom(root, order)
```

Codecs run after the type's schema, its rule included, so they can reject more values, never fewer: `money.MoneyCodec` gives a `money.Money` for what `@haus-fmt/money`'s schema accepted. A codec's own error is [`codec-rejected`](/docs/errors#codec-rejected), with the codec's type id in `Type` and your error as `Cause`, which `errors.As` and `errors.Is` reach:

```go
var e *haus.Error
var yours *MyError
if errors.As(err, &e) && e.Code == haus.CodeCodecRejected && errors.As(err, &yours) { … }
```

Two codecs for one type, or one for a type that can't have one (a generic type, a `Stream`), are mistakes of your configuration; a codec for an id no type has gives the warning [`unused-codec`](/docs/errors#unused-codec) (`s.Warnings()`). Codecs work for any named type, `prelude#Decimal`, `std/time#Instant` and `std/uuid#Uuid` too. `schema.DecodeAs` gives the host value of a `haus.Value`. [What haus checks](/docs/checks)

## What else you need to know

- **Host types and time.** Without codecs, `Decimal`, `std/time` and `std/uuid` values stay checked `haus.Value`s. `schema` also provides distinct lossless wrapper structs (`schema.Decimal`, `schema.Date`…`schema.TimeZone`, `schema.UUID`) with strict `ParseDecimal` / `ParseDate` / `ParseUUID` constructors (no normalizing) and matching codecs (`schema.DecimalCodec`, `schema.DateCodec`…`schema.TimeZoneCodec`, `schema.UUIDCodec`). `schema.InstantTime` is an opt-in lossy codec to `time.Time`, which keeps the instant and its offset but not the spelling.
- **Streams.** `haus.NewStreamReader(r, haus.StreamOptions{Strict: true})` reads one value at a time from an `io.Reader`; `range reader.All()` iterates. `Type.DecodeStream` decodes them. `WithStream(true)` on the format options makes `Format` and `FormatValues` write a comma after a single value too, for a log that holds one value so far. [Logs and streams](/docs/tours/streams)
- **JSON.** `order.ToJSON(v)` writes schema-based JSON (`{"id":"7",…}`), `order.FromJSON` reads it back with the same checks. `haus.ImportJSON` reads any JSON as haus. [Coming from JSON](/docs/from-json)
- **Secrets.** A secret is not a `haus.Value`: a `schema.Decoded` hides each one, printing, logging and marshalling as `<redacted>`, and `Reveal()` gives the value; `schema.Secret[T]` is the host type for your own structs. Encoding refuses a secret (`cannot-encode`, at the secret) unless you pass `schema.RevealSecrets()`. [Config and secrets](/docs/tours/secrets)
- **Limits.** `haus.ParseAllWith(src, haus.Limits{MaxDepth: 64})`; fields left at zero keep the defaults. One limit bounds every length, `MaxTextLength` (16 Mi characters): of a text, of each value of a stream, of a value built in code as it is written out, and of formatted text. `haus.NewBuilder(limits)` builds values with other limits than the default ones.
- **Writing to an `io.Writer`.** `haus.FormatTo`, `haus.FormatValueTo`, `haus.CanonicalTo`, `haus.WriteHausJSON`, `Type.FormatTo` and `Type.JSONTo` write in pieces, without holding the whole text.
- **Warnings.** `s.Warnings()` is what to point out in the schema file; `s.Files()` gives the warnings of every file it imports too.
- **Type ids.** The types of your own schema files have ids that start with `./`, then the file's path from the build's root (by default the entry file's directory) without `.schema.haus`, the same in every language: `./order#Order`, `./billing/common#Iban` (`s.Definition("Iban")`, `Type.ID()`). A codec for one takes the type's name, `schema.NewCodecFor("Iban", …)`, so no path is written in code. A file's id is never a package's or a standard module's: a file of yours called `std/uuid.schema.haus` defines `./std/uuid#Uuid`, and a codec for the standard `std/uuid#Uuid` never runs on it. A schema from text (`schema.Parse`) has the ids `./schema#Order`. The entry file's name and the directories from the root to it must be names an import could spell (letters, digits, `_`, `-`, `.`, not `.` first): `My Schema.schema.haus` is [`import-not-found`](/docs/errors#import-not-found). A package's `schema.haus` read as the entry file is that package: its types have the package's ids, and a package given with its name and other files is [`duplicate-package`](/docs/errors#duplicate-package).
- **Checking.** `CheckTextResult` reports at most `schema.MaxIssues` (200) errors and, counted apart, `schema.MaxHints` (200) hints: `Stopped` says it stopped at the errors' cap, `HintsLeftOut` counts the hints past theirs, which don't stop the check.
- **Files.** On Unix a relative import is walked on handles (`os.Root`): each directory is opened in the one before it and must be the directory checked, and the file is opened in the last one without following a link, so a directory swapped for a link while the schema loads is never followed. On Windows the walk is by path, each name checked for a reparse point. A file tree (`fs.FS`) follows the same rules, and each directory is listed once. A build has at most `schema.MaxFiles` schema files (256), `schema.MaxTexts` bytes of all its files together (16 MiB), `schema.MaxFolderEntries` entries in a folder of packages (4096) and `schema.MaxEntries` in all other directories it lists (1,048,576); reading stops at the limit, [`too-many-files`](/docs/errors#too-many-files).
- **Official packages.** A package whose name is in the scope `@haus-fmt/` and isn't an official one built in (`@haus-fmt/money`, `@haus-fmt/geo`, `@haus-fmt/net`) is [`package-manifest`](/docs/errors#package-manifest); in a folder it is skipped.
- **Goroutines.** A compiled `*schema.Schema`, its types, packages and codecs don't change, so goroutines can share them.
- **Errors.** Every error is a `*haus.Error` with a `Code`; `json.Marshal(e)` gives the JSON form. [Error codes](/docs/errors)

## More

- [README of the Go module](https://github.com/betalyra/haus-fmt/tree/main/go): formatting, limits, JSON and checks in full.
- [Examples](https://github.com/betalyra/haus-fmt/tree/main/go/examples): `quickstart` and `order` (packages, rules and codecs onto your own structs). Run `go run ./examples/order` in `go/`.
- [A tour of haus](/docs/tour).
