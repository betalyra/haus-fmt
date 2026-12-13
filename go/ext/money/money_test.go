package money_test

import (
	"errors"
	"testing"

	haus "github.com/betalyra/haus-fmt/go"
	"github.com/betalyra/haus-fmt/go/ext/money"
	"github.com/betalyra/haus-fmt/go/schema"
)

// TestCodecs: the codecs give host values to what the schema decoded, and
// encode them back; a host value the rule rejects is cannot-encode, from the
// schema's check of the value the codec gives (spec §13.4).
func TestCodecs(t *testing.T) {
	s, err := schema.Parse([]byte("import @haus-fmt/money@1 (Money)"), schema.WithCodec(money.MoneyCodec, money.CurrencyCodec))
	if err != nil {
		t.Fatal(err)
	}
	m, _ := s.Type("Money")
	v, err := haus.Parse([]byte("Money(19.90, EUR)"))
	if err != nil {
		t.Fatal(err)
	}
	got, err := schema.DecodeAs[money.Money](m, v)
	if err != nil || got.Amount.String() != "19.90" || got.Currency != "EUR" {
		t.Fatalf("got %v, %v", got, err)
	}
	back, err := schema.EncodeFrom(m, got)
	if err != nil || !haus.Equals(back, v) {
		t.Fatalf("encoded %v, %v", back, err)
	}
	for _, c := range []money.Currency{"Eur", "eur", "EURO"} {
		_, err := schema.EncodeFrom(m, money.Money{Amount: haus.NumberFromInt(1), Currency: c})
		var e *haus.Error
		if !errors.As(err, &e) || e.Code != haus.CodeCannotEncode {
			t.Errorf("%s: got %v", c, err)
		}
	}
}

// TestRuleAtTheCurrency: the rule of Currency rejects a Money with a
// currency it doesn't accept at the currency's own place (spec/rules.md
// §9.1), whatever codecs are set, in a haus value and in schema-based JSON
// alike.
func TestRuleAtTheCurrency(t *testing.T) {
	text := []byte("import @haus-fmt/money@1 (Money)\ntype Order = { total: Money, lines: Array Money }")
	for _, codecs := range [][]schema.Codec{nil, {money.MoneyCodec}, {money.MoneyCodec, money.CurrencyCodec}} {
		s, err := schema.Parse(text, schema.WithCodec(codecs...))
		if err != nil {
			t.Fatal(err)
		}
		order, _ := s.Type("Order")
		m, _ := s.Type("Money")
		cases := []struct {
			ty           schema.Type
			text, json   string
			path, inJSON string
		}{
			{m, "Money(1, Eur)", `{"_tag": "Money", "values": ["1", {"_tag": "Eur"}]}`, "$[1]", "$.values[1]"},
			{order, "{ total: Money(1, EUR), lines: [Money(2, EUR), Money(3, Eur)] }",
				`{"total": {"_tag": "Money", "values": ["1", {"_tag": "EUR"}]}, "lines": [{"_tag": "Money", "values": ["2", {"_tag": "EUR"}]}, {"_tag": "Money", "values": ["3", {"_tag": "Eur"}]}]}`,
				"$.lines[1][1]", "$.lines[1].values[1]"},
		}
		for _, c := range cases {
			v, err := haus.Parse([]byte(c.text))
			if err != nil {
				t.Fatal(err)
			}
			_, err = c.ty.Decode(v)
			var e *haus.Error
			if !errors.As(err, &e) || e.Code != haus.CodeRuleRejected || e.Path != c.path || e.Type != money.CurrencyID {
				t.Errorf("%d codecs: decode %s: got %v, want the place %s", len(codecs), c.text, err, c.path)
			}
			_, err = c.ty.FromJSON([]byte(c.json))
			if !errors.As(err, &e) || e.Code != haus.CodeRuleRejected || e.Path != c.inJSON || e.Type != money.CurrencyID {
				t.Errorf("%d codecs: read %s: got %v, want the place %s", len(codecs), c.json, err, c.inJSON)
			}
		}
	}
}
