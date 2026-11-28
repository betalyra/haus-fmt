package money_test

import (
	"errors"
	"testing"

	haus "github.com/betalyra/haus-fmt/go"
	"github.com/betalyra/haus-fmt/go/ext/money"
	"github.com/betalyra/haus-fmt/go/internal/vectors"
	"github.com/betalyra/haus-fmt/go/schema"
)

const dir = "../../../extensions/money"

func TestIsoVectors(t *testing.T) {
	accepted, rejected := vectors.Run(t, "@haus-fmt/money", dir+"/profiles/iso.vectors.haus",
		map[string]schema.Codec{"Money": money.Iso, "Currency": money.IsoCurrency})
	t.Logf("iso: %d Accept, %d Reject", accepted, rejected)
}

func TestIsoEncodeChecksTheRule(t *testing.T) {
	_, err := money.Iso.Encode(money.Money{Amount: haus.NumberFromInt(1), Currency: "Eur"})
	var e *haus.Error
	if !errors.As(err, &e) || e.Code != haus.CodeCannotEncode {
		t.Errorf("got %v", err)
	}
}

// TestRuleAtTheCurrency: the rule of Currency rejects a Money with a
// currency it doesn't accept at the currency's own place (spec/packages.md
// §6), whatever codecs are set, in a haus value and in schema-based JSON
// alike.
func TestRuleAtTheCurrency(t *testing.T) {
	text := []byte("import @haus-fmt/money@1 (Money)\ntype Order = { total: Money, lines: Array Money }")
	for _, codecs := range [][]schema.Codec{nil, {money.Iso}, {money.Iso, money.IsoCurrency}} {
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
			if !errors.As(err, &e) || e.Code != haus.CodeRuleRejected || e.Path != c.path || e.Type != money.CurrencyID || e.Rule != "iso" {
				t.Errorf("%d codecs: decode %s: got %v, want the place %s", len(codecs), c.text, err, c.path)
			}
			_, err = c.ty.FromJSON([]byte(c.json))
			if !errors.As(err, &e) || e.Code != haus.CodeRuleRejected || e.Path != c.inJSON || e.Type != money.CurrencyID || e.Rule != "iso" {
				t.Errorf("%d codecs: read %s: got %v, want the place %s", len(codecs), c.json, err, c.inJSON)
			}
		}
	}
}
