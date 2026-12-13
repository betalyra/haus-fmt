// Package money has codecs that give the types of the official package
// @haus-fmt/money (extensions/money) Go host types: Money, an exact amount
// with a currency, and Currency, a bare tag.
//
// The package itself is built into package schema (spec/packages.md §3),
// its rules with it: a schema imports it by name, and every compile checks
// the rule of Currency in its schema.haus, that a currency is three capital
// letters A–Z, the shape of an ISO 4217 code, whatever codecs are set. These
// codecs only choose the host type. They run after the schema's check, rules
// included, and encoding checks the value a codec gives against the schema,
// so a host value the rule rejects is cannot-encode ([schema.EncodeFrom]):
//
//	s, err := schema.Load("order.schema.haus", schema.WithCodec(money.MoneyCodec, money.CurrencyCodec))
//	total, err := schema.DecodeAs[money.Money](moneyType, v)
package money

import (
	"errors"

	haus "github.com/betalyra/haus-fmt/go"
	"github.com/betalyra/haus-fmt/go/schema"
)

// The ids of the package's types (spec §13.3).
const (
	MoneyID    = "@haus-fmt/money@1#Money"
	CurrencyID = "@haus-fmt/money@1#Currency"
)

// Money is a value of the type Money: Money(19.90, EUR). Amount keeps its
// scale (19.90 is not 19.9).
type Money struct {
	Amount   haus.Number
	Currency Currency
}

// Currency is an ISO-shaped currency code: EUR.
type Currency string

// MoneyCodec is the codec for Money with the host type [Money].
var MoneyCodec = schema.NewCodec(MoneyID, decodeMoney, encodeMoney)

// CurrencyCodec is the codec for Currency with the host type [Currency].
var CurrencyCodec = schema.NewCodec(CurrencyID, decodeCurrency, encodeCurrency)

// errShape is for a value of another shape than the type's, which the
// schema's check never gives a codec.
var errShape = errors.New("not a value of the type")

func decodeMoney(v haus.Value) (Money, error) {
	x, ok := v.(haus.Variant)
	if !ok || x.Len() != 2 {
		return Money{}, errShape
	}
	amount, ok := x.Arg(0).(haus.Number)
	if !ok {
		return Money{}, errShape
	}
	c, err := decodeCurrency(x.Arg(1))
	if err != nil {
		return Money{}, err
	}
	return Money{amount, c}, nil
}

func encodeMoney(m Money) (haus.Value, error) {
	c, err := encodeCurrency(m.Currency)
	if err != nil {
		return nil, err
	}
	return haus.NewVariant(haus.MustTag("Money"), m.Amount, c)
}

func decodeCurrency(v haus.Value) (Currency, error) {
	x, ok := v.(haus.Variant)
	if !ok {
		return "", errShape
	}
	return Currency(x.Tag().String()), nil
}

func encodeCurrency(c Currency) (haus.Value, error) {
	tag, err := haus.NewTag(string(c))
	if err != nil {
		return nil, err
	}
	return haus.NewVariant(tag)
}
