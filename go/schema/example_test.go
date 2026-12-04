package schema_test

import (
	"errors"
	"fmt"

	haus "github.com/betalyra/haus-fmt/go"
	"github.com/betalyra/haus-fmt/go/schema"
)

func ExampleType_Decode() {
	s, err := schema.Parse([]byte(`
import std/time (Date)
type Order = { id: Int, total: Decimal, items: Array { sku: String, price: Float64 }, due?: Date }`))
	if err != nil {
		panic(err)
	}
	order, _ := s.Type("Order")

	v, _ := haus.Parse([]byte(`{ id: 0x10, total: 19.90, items: [{ sku: "A1", price: 0.10 }], note: "ignored" }`))
	decoded, _ := order.Decode(v)
	if value, ok := decoded.Value(); ok { // it holds no secret
		fmt.Println(haus.Canonical(value))
	}

	v, _ = haus.Parse([]byte(`{ id: 1, total: 1, items: [{ sku: "A1", price: "0.10" }], due: Date("2026-02-30") }`))
	_, err = order.Decode(v)
	var e *haus.Error
	if errors.As(err, &e) {
		fmt.Println(e.Code, e.Path)
	}
	// Output:
	// {id:16,items:[{price:0.1,sku:"A1"}],total:19.90}
	// type-mismatch $.items[0].price
}

func ExampleType_Format() {
	s, err := schema.Parse([]byte(`type Order = { id: Int, total: Decimal, items: Array { sku: String, price: Float64 } }`))
	if err != nil {
		panic(err)
	}
	order, _ := s.Type("Order")

	decoded, _ := order.Parse([]byte(`{ id: 0x10, total: 19.90, items: [{ sku: "A1", price: 0.10 }], note: "ignored" }`))
	text, _ := order.Format(decoded.Reveal(), haus.Minimised.Options())
	fmt.Print(string(text))

	_, err = order.Format(haus.Must(haus.NewArray()), haus.Minimised.Options())
	fmt.Println(err)
	// Output:
	// {id:16,total:19.90,items:[{sku:"A1",price:0.1}]}
	// $: expected Order, found an array [type-mismatch]
}

func ExampleDecoded() {
	s, _ := schema.Parse([]byte(`type Login = { user: String, key: Secret String }`))
	login, _ := s.Type("Login")
	v, _ := haus.Parse([]byte(`{ user: "ada", key: "sk-123" }`))
	decoded, _ := login.Decode(v)
	fmt.Println(decoded)

	// Encoding refuses a secret, unless the program reveals it.
	_, err := login.Encode(decoded.Reveal())
	fmt.Println(err)
	text, _ := login.Format(decoded.Reveal(), haus.Minimised.Options(), schema.RevealSecrets())
	fmt.Print(string(text))
	// Output:
	// {user:"ada",key:<redacted>}
	// $.key: a value of a Secret type (String), which is written only when secrets are revealed (RevealSecrets): the value is not shown [cannot-encode]
	// {user:"ada",key:"sk-123"}
}

func ExampleCompile() {
	// Packages as values (a Go module's bundle, or texts from anywhere),
	// and sources as plain data: the compile reads no file. A package's
	// rules are in its schema, and every compile checks them.
	codes, _ := schema.NewPackage(
		[]byte(`{ name: "@acme/codes", version: "1.0.0" }`),
		[]byte("type Code = < >\n  by \"three capital letters\"\n  where tag is upper*3 otherwise \"not three capital letters\"\n  ok  ABC\n  bad Abc"))
	sources, _ := schema.NewSources("order.schema.haus", map[string][]byte{
		"order.schema.haus": []byte("import @acme/codes@1 (Code)\nimport @haus-fmt/money@1 (Money)\ntype Order = { code: Code, total: Money }"),
	})
	s, _ := schema.Compile(sources, schema.WithPackage(codes))
	order, _ := s.Type("Order")
	_, err := order.Decode(haus.Must(haus.Parse([]byte("{ code: Abc, total: Money(1, EUR) }"))))
	fmt.Println(err)
	_, err = order.Decode(haus.Must(haus.Parse([]byte("{ code: ABC, total: Money(1, Eur) }"))))
	fmt.Println(err)
	// Output:
	// $.code: type @acme/codes@1#Code: not three capital letters [rule-rejected]
	// $.total[1]: type @haus-fmt/money@1#Currency: a currency is three capital letters A-Z, without payload [rule-rejected]
}
