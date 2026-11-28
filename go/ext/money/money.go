// Package money has codecs that give the types of the official package
// @haus-fmt/money (extensions/money) Go host types: Money, an exact amount
// with a currency, and Currency, a bare tag.
//
// The package itself and its rule are built into package schema
// (spec/packages.md §3, §6): a schema imports it by name, and every compile
// checks the rule iso, that a currency is three capital letters A–Z, the
// shape of an ISO 4217 code (extensions/money/profiles/iso.md), whatever
// codecs are set. These codecs only choose the host type, and check the rule
// again when they encode a host value:
//
//	s, err := schema.Load("order.schema.haus", schema.WithCodec(money.Iso, money.IsoCurrency))
//	total, err := schema.DecodeAs[money.Money](moneyType, v)
package money

import (
	"errors"
	"fmt"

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

// Iso is the codec for Money with the host type [Money].
var Iso = schema.NewCodec(MoneyID, decodeMoney, encodeMoney)

// IsoCurrency is the codec for Currency with the host type [Currency].
var IsoCurrency = schema.NewCodec(CurrencyID, decodeCurrency, encodeCurrency)

func decodeMoney(v haus.Value) (Money, error) {
	x, ok := v.(haus.Variant)
	if !ok || x.Tag().String() != "Money" || x.Len() != 2 {
		return Money{}, rejected("expected Money(amount, currency)")
	}
	amount, ok := x.Arg(0).(haus.Number)
	if !ok {
		return Money{}, rejected("expected a Decimal amount")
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
	switch {
	case !ok:
		return "", rejected("a currency is a tag")
	case x.Len() > 0 || !isISO(x.Tag().String()):
		return "", rejected(fmt.Sprintf("%s is not a currency: three letters A–Z (ISO 4217)", short(x.Tag().String())))
	}
	return Currency(x.Tag().String()), nil
}

func encodeCurrency(c Currency) (haus.Value, error) {
	if !isISO(string(c)) {
		return nil, &haus.Error{Code: haus.CodeCannotEncode,
			Message: fmt.Sprintf("%q is not a currency: three letters A–Z (ISO 4217)", short(string(c)))}
	}
	return haus.NewVariant(haus.MustTag(string(c)))
}

// isISO reports whether s is three capital letters A–Z.
func isISO(s string) bool {
	return len(s) == 3 && upper(s[0]) && upper(s[1]) && upper(s[2])
}

func upper(c byte) bool { return c >= 'A' && c <= 'Z' }

// short is at most 20 bytes of a tag, for messages.
func short(s string) string {
	if len(s) > 20 {
		return s[:20] + "…"
	}
	return s
}

// rejected is the codec's own error for a value it rejects: decoding reports
// it as codec-rejected, with this error as the cause.
func rejected(msg string) error {
	return errors.New(msg)
}
