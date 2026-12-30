---
title: Go
description: Read haus in Go, check it with a schema, and turn it into your own types.
---

Read haus into `haus.Value`s and check it with a schema when your program runs. Only the standard library, Go 1.26 or later.

## Install

```sh
go get github.com/betalyra/haus-fmt/go
```

The tagged version, v0.1.0, is older than this page. Until the next release, use the module from the [repository](https://github.com/betalyra/haus-fmt/tree/main/go) with a `replace` directive.

## Read a file with a schema

Save this as `order.schema.haus`:

```haus-schema title="order.schema.haus"
type Order = { id: Int, lines: Array Line, status: Status }
type Line = { sku: String, qty: UInt16 }
type Status = < Pending | Shipped { tracking: String } >

type Root = Order
```

```go
import (
	haus "github.com/betalyra/haus-fmt/go"
	"github.com/betalyra/haus-fmt/go/schema"
)

s, err := schema.Load("order.schema.haus")
orders, _ := s.Type("Order")

text, _ := os.ReadFile("order.haus")
order, err := orders.Parse(text) // checked against the schema

v, _ := order.Value()
id, _ := v.(haus.Record).Get("id")
fmt.Println(id) // 7
```

If the data doesn't fit, you get a `*haus.Error` with a code and the place:

```go
_, err = orders.Parse([]byte(`{ id: 7, lines: [{ sku: "TEA-01", qty: -1 }], status: Pending }`))

var e *haus.Error
if errors.As(err, &e) {
	fmt.Println(e.Code, e.Path) // out-of-range $.lines[0].qty
}
```

To get every problem of a file at once, use `s.CheckText("Order", text)`.

## Read without a schema

```go
v, err := haus.Parse([]byte(`{ id: 7, total: 44.40, status: Shipped { tracking: "DE-4711" } }`))

order := v.(haus.Record)
total, _ := order.Get("total")
fmt.Println(total.(haus.Number)) // 44.40
```

A `haus.Value` is a `Number`, `String`, `Bytes`, `Array`, `Record` or `Variant`: use a type switch.

## Write haus

```go
out, err := haus.FormatValue(v, haus.Compact.Options())
// { id: 7, total: 44.40, status: Shipped { tracking: "DE-4711" } }
json, err := orders.ToJSON(v) // JSON for others
```

## Use your own types

A codec turns a haus type into yours. The official packages come with some:

```go
import "github.com/betalyra/haus-fmt/go/ext/money"

sources, err := schema.ReadSources("order.schema.haus")
s, err := schema.Compile(sources, schema.WithCodec(money.MoneyCodec, schema.InstantTime))
```

`schema.InstantTime` gives you a `time.Time`. For your own struct, write `schema.NewCodecFor("Order", decode, encode)` and read it with `schema.Decode[Order](root, text)`. The [`order` example](https://github.com/betalyra/haus-fmt/tree/main/go/examples/order) shows it in full.

What each type becomes: [Host types](/docs/languages/host-types).

## Also useful

- **Streams:** `haus.NewStreamReader(r, haus.StreamOptions{Strict: true})` reads one entry at a time; range over `reader.All()`. [Logs and streams](/docs/tours/streams)
- **Secrets:** a secret prints as `<redacted>`; `Reveal()` gives you the value. [Config and secrets](/docs/tours/secrets)
- **JSON:** `haus.ImportJSON` reads any JSON as haus.
- **Packages:** `@haus-fmt/money`, `geo` and `net` are built in. Add others with `schema.WithPackage`.
- **Limits:** `haus.ParseAllWith(src, haus.Limits{MaxTextLength: 100_000})`.
- **Goroutines:** they can share a compiled schema.

## More

- [README of the Go module](https://github.com/betalyra/haus-fmt/tree/main/go): the whole API.
- [Examples](https://github.com/betalyra/haus-fmt/tree/main/go/examples)
