package main

// The rule fuzzer (`rules.ts`): lines `TYPE HEX` (a value's haus text
// as hex UTF-8). The value is decoded with the type of its official package
// (@haus-fmt/money, @haus-fmt/geo, @haus-fmt/net) or standard module (std/uuid), built into
// package schema with its rules in the rule language, which the rule engine
// checks, and with the codecs of ext/money (MoneyCodec, CurrencyCodec) and
// ext/geo (LatLngCodec, BBoxCodec), which run after the rules; what was decoded is encoded
// again: `ok <canonical form>`, or `err <place> <code> <reason>`. Encoding
// what was decoded must work, so an encoding error is `crash …`.

import (
	"strings"

	haus "github.com/betalyra/haus-fmt/go"
	"github.com/betalyra/haus-fmt/go/ext/geo"
	"github.com/betalyra/haus-fmt/go/ext/money"
	"github.com/betalyra/haus-fmt/go/schema"
)

// ruleTypes compiles the types of each official package and of std/uuid,
// with the codecs there are.
func ruleTypes() (map[string]schema.Type, error) {
	out := map[string]schema.Type{}
	packages := []struct {
		name   string
		types  []string
		codecs []schema.Codec
	}{
		{"@haus-fmt/money", []string{"Money", "Currency"}, []schema.Codec{money.MoneyCodec, money.CurrencyCodec}},
		{"@haus-fmt/geo", []string{"LatLng", "BBox"}, []schema.Codec{geo.LatLngCodec, geo.BBoxCodec}},
		{"@haus-fmt/net", []string{"Url", "HttpUrl", "Email", "Ipv4", "Ipv6", "Ip"}, nil},
		{"std/uuid", []string{"Uuid"}, nil},
	}
	for _, p := range packages {
		module := p.name
		if strings.HasPrefix(module, "@") {
			module += "@1"
		}
		text := "import " + module + " (" + strings.Join(p.types, ", ") + ")"
		s, err := schema.Parse([]byte(text), schema.WithCodec(p.codecs...))
		if err != nil {
			return nil, err
		}
		for _, name := range p.types {
			ty, err := s.Type(name)
			if err != nil {
				return nil, err
			}
			out[name] = ty
		}
	}
	return out, nil
}

func ruleLines() (func(string) string, error) {
	types, err := ruleTypes()
	if err != nil {
		return nil, err
	}
	return func(line string) string {
		name, hexText, _ := strings.Cut(line, " ")
		t, ok := types[name]
		if !ok {
			return "crash no type " + name
		}
		v, bad := single(unhex(hexText))
		if bad != "" {
			return bad
		}
		return roundtrip(t, v)
	}, nil
}

// roundtrip decodes v with the type and encodes what it decoded, its
// secrets revealed: `ok <canonical form>`, `err …`, or `crash …` if
// encoding fails.
func roundtrip(t schema.Type, v haus.Value) string {
	decoded, err := t.Decode(v)
	if err != nil {
		return placed(err)
	}
	encoded, err := t.Encode(decoded.Reveal(), schema.RevealSecrets())
	if err != nil {
		return "crash encoding failed: " + err.Error()
	}
	return "ok " + haus.Canonical(encoded)
}
