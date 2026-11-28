package schema_test

import (
	"errors"
	"strings"
	"testing"

	haus "github.com/betalyra/haus-fmt/go"
	"github.com/betalyra/haus-fmt/go/schema"
)

// counting returns a codec for id that keeps the value, and counts its runs.
func counting(id string, runs *int) schema.Codec {
	return schema.NewCodec(id,
		func(v haus.Value) (haus.Value, error) { *runs++; return v, nil },
		func(v haus.Value) (haus.Value, error) { return v, nil })
}

// rejecting returns a codec for id that rejects every value, and every host
// value it is given to encode.
func rejecting(id string) schema.Codec {
	return schema.NewCodec(id,
		func(haus.Value) (haus.Value, error) { return nil, errors.New("not this one") },
		func(haus.Value) (haus.Value, error) { return nil, errors.New("can't write this one") })
}

// decodeHaus decodes haus text with the type.
func decodeHaus(t *testing.T, ty schema.Type, text string) (schema.Decoded, error) {
	t.Helper()
	return ty.Decode(mustParse(t, text))
}

func failsWith(t *testing.T, err error, code haus.ErrorCode, path string) {
	t.Helper()
	var e *haus.Error
	if !errors.As(err, &e) || e.Code != code || e.Path != path {
		t.Errorf("got %v, want %s at %s", err, code, path)
	}
}

// TestPreludeAndStdCodecs: a codec for a type of the prelude or of std/time
// runs wherever the type occurs, in a package's types too (spec §13.4).
func TestPreludeAndStdCodecs(t *testing.T) {
	text := "import @haus-fmt/money (Money)\nimport std/time (Instant)\ntype Root = { price: Decimal, total: Money, at: Instant }"
	var decimals, instants int
	s := mustSchema(t, text, schema.WithCodec(counting("prelude#Decimal", &decimals), counting("std/time#Instant", &instants)))
	root := mustType(t, s, "Root")
	if _, err := decodeHaus(t, root, `{ price: 1.5, total: Money(2.50, EUR), at: Instant("2026-11-25T10:00:00Z") }`); err != nil {
		t.Fatal(err)
	}
	if decimals != 2 || instants != 1 {
		t.Errorf("the Decimal codec ran %d times (want 2: price and Money's amount), the Instant codec %d (want 1)", decimals, instants)
	}
	for _, w := range s.Warnings() {
		if w.Code == haus.CodeUnusedCodec {
			t.Errorf("unused: %v", w)
		}
	}
	// A rejection is at the place of the codec's type.
	s = mustSchema(t, text, schema.WithCodec(rejecting("prelude#Decimal")))
	_, err := decodeHaus(t, mustType(t, s, "Root"), `{ price: 1.5, total: Money(2.50, EUR), at: Instant("2026-11-25T10:00:00Z") }`)
	failsWith(t, err, haus.CodeCodecRejected, "$.price")
}

// TestCodecOfTheDecodedType: decoding a value as Currency runs the codec
// for Currency (spec §13.4).
func TestCodecOfTheDecodedType(t *testing.T) {
	s := mustSchema(t, "import @haus-fmt/money (Currency)\ntype Root = Currency", schema.WithCodec(rejecting(currency)))
	_, err := decodeHaus(t, mustType(t, s, "Currency"), "CHF")
	failsWith(t, err, haus.CodeCodecRejected, "$")
}

// TestCodecRejectingInsideASecret: invalid-secret at the secret (spec §13.4).
func TestCodecRejectingInsideASecret(t *testing.T) {
	s := mustSchema(t, "import @haus-fmt/money (Currency)\ntype Root = { key: Secret Currency }", schema.WithCodec(rejecting(currency)))
	_, err := decodeHaus(t, mustType(t, s, "Root"), "{ key: CHF }")
	failsWith(t, err, haus.CodeInvalidSecret, "$.key")
	if strings.Contains(err.Error(), "CHF") {
		t.Errorf("the error shows the secret: %v", err)
	}
}

// TestCodecEncodeRejection: a codec that can't write a host value fails
// with cannot-encode at the codec's type's place (spec §13.4).
func TestCodecEncodeRejection(t *testing.T) {
	s := mustSchema(t, "import @haus-fmt/money (Currency)\ntype Root = Currency", schema.WithCodec(rejecting(currency)))
	_, err := schema.EncodeFrom[haus.Value](mustType(t, s, "Currency"), mustParse(t, "CHF"))
	failsWith(t, err, haus.CodeCannotEncode, "$")
}

// TestUnusedCodecs: a codec whose id no type has is pointed out, once per
// id, at no place, among the schema's warnings (spec/packages.md §7).
func TestUnusedCodecs(t *testing.T) {
	var runs int
	s := mustSchema(t, "import @haus-fmt/money (Currency)\ntype Root = { c: Currency }", schema.WithCodec(
		counting("@haus-fmt/money@2#Money", &runs),
		counting(money, &runs), // a type of an imported package, though not imported by name
		counting(currency, &runs),
		counting("prelude#Int", &runs),
		counting("std/time#Date", &runs),
		counting("prelude#Price", &runs),
	))
	var got []string
	for _, w := range s.Warnings() {
		if w.Code != haus.CodeUnusedCodec || w.Line != 0 || w.Path != "" {
			t.Errorf("not an unused-codec warning at no place: %+v", w)
		}
		got = append(got, w.Message)
	}
	want := []string{"@haus-fmt/money@2#Money", "prelude#Price"}
	if len(got) != len(want) {
		t.Fatalf("got %q, want warnings for %v", got, want)
	}
	for i := range want {
		if !strings.Contains(got[i], want[i]) {
			t.Errorf("got %q, want a warning for %s", got[i], want[i])
		}
	}
}
