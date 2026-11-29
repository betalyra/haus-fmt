---
title: Go
description: Parse haus into haus.Value, check and decode it with a schema at run time, and map types onto your own with codecs.
---

Parse haus into `haus.Value`s, and compile a schema at run time to decode and check them. Codecs turn a haus type into your own Go type. Standard library only, Go 1.26 or later.

## Install

```sh
go get github.com/betalyra/haus-fmt/go
```

Imported as `haus`; schemas are in the package `schema`, the codecs of the official packages in `ext/money`, `ext/geo` and `ext/uuid`. No version is tagged yet: until the first release, use the module from the [repository](https://github.com/betalyra/haus-fmt/tree/main/go) with a `replace` directive.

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

out := haus.FormatValue(v, haus.Compact.Options())
// { id: 7, total: 44.40, status: Shipped { tracking: "DE-4711" } }
```

A `haus.Value` is one of `Number`, `String`, `Bytes`, `Array`, `Record` and `Variant`: use a type switch. Values don't change: the constructors (`haus.NewRecord`, `haus.NewVariant`, …) check every limit when a value is built and return an error, and a changed value is a new one built from the parts. So writing a value, `haus.Canonical`, `haus.Hash` and `haus.Equals` (a `bool`) never fail. `haus.ParseAll` reads a file of several values (a stream).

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

The official packages (`@haus-fmt/money`, `@haus-fmt/geo`, `@haus-fmt/uuid`) are built in, with their rules on: `Money(44.40, Eur)` is rejected ([`rule-rejected`](/docs/errors#rule-rejected)), since `Eur` is not a currency of the rule iso. Nothing is looked for: every other package is given, as a value or a directory.

```go
acme, _ := schema.ReadPackage("vendor/acme-ids")
s, err := schema.Compile(sources, schema.WithPackage(acme.ShapeOnly()))   // its rules not checked
```

A package whose manifest gives a type a rule (`rules: { "Id": "ulid" }`) needs an implementation of it in your program, or compiling fails with [`missing-rule`](/docs/errors#missing-rule): supply it with `acme.WithRule("Id", ulid)` (a `func(haus.Value) error`), or take the package with `ShapeOnly()`. The error lists every type that lacks its rule in `Missing` (a `[]haus.MissingRule`, each `Type` and `Rule`, sorted by type id; `missing` in its JSON form). A rule sees the value the schema decoded, before any codec, the same in a check as when decoding; a rejection is `rule-rejected` at the type's place, the error's `Type` and `Rule` name the type's id and the rule (`@haus-fmt/money@1#Currency`, `iso`), and its message is the rule's reason. When encoding it is `cannot-encode`, inside a `Secret` `invalid-secret`.

A codec chooses the host type of a named type, by its id:

```go
instantAsTime := schema.NewCodec("std/time#Instant",
	func(v haus.Value) (time.Time, error) { … },
	func(t time.Time) (haus.Value, error) { … })
s, err := schema.Compile(sources, schema.WithCodec(instantAsTime, money.Iso, geo.Wgs84))

root, _ := s.Type("Root")
order, err := schema.Decode[Order](root, text) // with a codec for Root too
v, err := schema.EncodeFrom(root, order)
```

Codecs run after the type's schema and its package's rule, so they can reject more values, never fewer: `money.Iso` rejects what `@haus-fmt/money`'s rule does and gives a `money.Money`. A codec's own error is [`codec-rejected`](/docs/errors#codec-rejected), with the codec's type id in `Type` and your error as `Cause`, which `errors.As` and `errors.Is` reach:

```go
var e *haus.Error
var yours *MyError
if errors.As(err, &e) && e.Code == haus.CodeCodecRejected && errors.As(err, &yours) { … }
```

Two codecs for one type, or one for a type that can't have one (a generic type, a `Stream`), are mistakes of your configuration; a codec for an id no type has gives the warning [`unused-codec`](/docs/errors#unused-codec) (`s.Warnings()`). Codecs work for any named type, `prelude#Decimal` and `std/time#Instant` too. `schema.DecodeAs` gives the host value of a `haus.Value`. [What haus checks](/docs/checks)

## What else you need to know

- **Time.** std/time values stay checked `haus.Value`s; `schema.InstantTime` is an opt-in codec to `time.Time`, which keeps the instant and its offset but not the spelling.
- **Streams.** `haus.NewStreamReader(r, haus.StreamOptions{Strict: true})` reads one value at a time from an `io.Reader`; `range reader.All()` iterates. `Type.DecodeStream` decodes them. `FormatOptions.Stream` makes `Format` and `FormatValues` write a comma after a single value too, for a log that holds one value so far. [Logs and streams](/docs/tours/streams)
- **JSON.** `order.ToJSON(v)` writes schema-based JSON (`{"id":"7",…}`), `order.FromJSON` reads it back with the same checks. `haus.ImportJSON` reads any JSON as haus. [Coming from JSON](/docs/from-json)
- **Secrets.** A secret is not a `haus.Value`: a `schema.Decoded` hides each one, printing, logging and marshalling as `<redacted>`, and `Reveal()` gives the value; `schema.Secret[T]` is the host type for your own structs. Encoding refuses a secret (`cannot-encode`, at the secret) unless you pass `schema.RevealSecrets()`. [Config and secrets](/docs/tours/secrets)
- **Limits.** `haus.ParseAllWith(src, haus.Limits{MaxDepth: 64})`; fields left at zero keep the defaults.
- **Goroutines.** A compiled `*schema.Schema`, its types, packages and codecs don't change, so goroutines can share them.
- **Errors.** Every error is a `*haus.Error` with a `Code`; `json.Marshal(e)` gives the JSON form. [Error codes](/docs/errors)

## More

- [README of the Go module](https://github.com/betalyra/haus-fmt/tree/main/go): formatting, limits, JSON and checks in full.
- [Examples](https://github.com/betalyra/haus-fmt/tree/main/go/examples): `quickstart` and `order` (packages, rules and codecs onto your own structs). Run `go run ./examples/order` in `go/`.
- [A tour of haus](/docs/tour).
