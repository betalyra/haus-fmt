package schema_test

import (
	"encoding/json"
	"errors"
	"fmt"
	"path/filepath"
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

// TestFileIDNotAStdModule: a file std/uuid.schema.haus imported as
// ./std/uuid defines ./std/uuid#Uuid, never std/uuid#Uuid (spec §13.3,
// packages.identity.file-prefix), so the application's codec for the
// standard Uuid never runs on it.
func TestFileIDNotAStdModule(t *testing.T) {
	dir := t.TempDir()
	write(t, filepath.Join(dir, "app.schema.haus"), "import ./std/uuid (Uuid)\ntype Root = { id: Uuid }")
	write(t, filepath.Join(dir, "std", "uuid.schema.haus"), "type Uuid = closed < Uuid Int >")
	var runs int
	s, err := schema.Load(filepath.Join(dir, "app.schema.haus"), schema.WithCodec(counting("std/uuid#Uuid", &runs)))
	if err != nil {
		t.Fatal(err)
	}
	for _, d := range s.Imported() {
		if d.Name == "Uuid" && d.ID != "./std/uuid#Uuid" {
			t.Errorf("id %s", d.ID)
		}
	}
	if _, err := decodeHaus(t, mustType(t, s, "Root"), `{ id: Uuid(7) }`); err != nil {
		t.Fatal(err)
	}
	if runs != 0 {
		t.Errorf("the codec for std/uuid#Uuid ran %d times on a file's type", runs)
	}
}

// TestCodecForATypeByName: a codec for a type of the application's own files
// given by the type's name (NewCodecFor), its id resolved by the compile:
// ./shared/money#Money, the path from the root (spec §13.3), never written.
func TestCodecForATypeByName(t *testing.T) {
	dir := t.TempDir()
	write(t, filepath.Join(dir, "app.schema.haus"), "import ./shared/money (Money)\ntype Root = { total: Money }")
	write(t, filepath.Join(dir, "shared", "money.schema.haus"), "type Money = { cents: Int }")
	noMoney := schema.NewCodecFor("Money",
		func(haus.Value) (haus.Value, error) { return nil, errors.New("no money here") },
		func(v haus.Value) (haus.Value, error) { return v, nil })
	s, err := schema.Load(filepath.Join(dir, "app.schema.haus"), schema.WithCodec(noMoney))
	if err != nil {
		t.Fatal(err)
	}
	if d, ok := s.Definition("Money"); !ok || d.ID != "./shared/money#Money" {
		t.Errorf("Money: %v %v", d.ID, ok)
	}
	_, err = decodeHaus(t, mustType(t, s, "Root"), `{ total: { cents: 5 } }`)
	failsWith(t, err, haus.CodeCodecRejected, "$.total")
	if e := (*haus.Error)(nil); errors.As(err, &e) && e.Type != "./shared/money#Money" {
		t.Errorf("type %s", e.Type)
	}
	// A name the schema doesn't have: a mistake of the configuration, without a code.
	_, err = schema.Load(filepath.Join(dir, "app.schema.haus"), schema.WithCodec(schema.NewCodecFor("Mony",
		func(v haus.Value) (haus.Value, error) { return v, nil }, func(v haus.Value) (haus.Value, error) { return v, nil })))
	if e := (*haus.Error)(nil); err == nil || errors.As(err, &e) || !strings.Contains(err.Error(), "Mony") {
		t.Errorf("got %v", err)
	}
}

// TestEntryPackageAndAFolderCopy: a package's schema.haus as the entry file
// is that package, given as by its directory: a copy with other files in a
// folder given is replaced, one given by its directory is a second package,
// duplicate-package (spec §13.3, packages.identity.entry-package).
func TestEntryPackageAndAFolderCopy(t *testing.T) {
	dir := t.TempDir()
	pkg := func(at, version string) {
		write(t, filepath.Join(dir, at, "package.haus"), fmt.Sprintf(`{ name: "@acme/orders", version: %q }`, version))
		write(t, filepath.Join(dir, at, "schema.haus"), "type Order = { id: Int }")
	}
	pkg("vendor/orders", "1.0.0")
	pkg("schemas/orders", "1.1.0")
	sources, err := schema.ReadSources(filepath.Join(dir, "vendor", "orders", "schema.haus"))
	if err != nil {
		t.Fatal(err)
	}
	folder, err := schema.ReadPackages(filepath.Join(dir, "schemas"))
	if err != nil {
		t.Fatal(err)
	}
	s, err := schema.Compile(sources, schema.WithPackage(folder...))
	if err != nil {
		t.Fatal(err)
	}
	if d, ok := s.Definition("Order"); !ok || d.ID != "@acme/orders@1#Order" || len(s.Packages()) != 1 || s.Packages()[0].Version() != "1.0.0" {
		t.Errorf("Order: %v, packages %v", d.ID, s.Packages())
	}
	given, err := schema.ReadPackage(filepath.Join(dir, "schemas", "orders"))
	if err != nil {
		t.Fatal(err)
	}
	_, err = schema.Compile(sources, schema.WithPackage(given))
	failsWith(t, err, haus.CodeDuplicatePackage, "")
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

// yearError is an application's own error type, which a codec rejects with.
type yearError struct{ year int }

func (e *yearError) Error() string { return fmt.Sprintf("no year %04d here", e.year) }

var errNoYear = errors.New("no such year")

// TestCodecRejectedCause (decision D15): a codec's rejection is
// codec-rejected with the codec's type id and the codec's own error as its
// cause, which errors.As and errors.Is reach; the message is the cause's, and
// the JSON form has the member type (spec §13.4, §17). Encoding is
// cannot-encode, with neither.
func TestCodecRejectedCause(t *testing.T) {
	const instant = "std/time#Instant"
	codec := schema.NewCodec(instant,
		func(haus.Value) (haus.Value, error) { return nil, fmt.Errorf("%w: %w", &yearError{0}, errNoYear) },
		func(v haus.Value) (haus.Value, error) { return v, nil })
	s := mustSchema(t, "import std/time (Instant)\ntype At = Instant\ntype Root = { at: At }", schema.WithCodec(codec))
	root := mustType(t, s, "Root")
	value := `{ at: Instant("0000-01-01T00:00:00Z") }`
	_, err := decodeHaus(t, root, value)
	var e *haus.Error
	var cause *yearError
	switch {
	case !errors.As(err, &e) || e.Code != haus.CodeCodecRejected || e.Path != "$.at" || e.Type != instant:
		t.Errorf("got %v, want codec-rejected at $.at, type %s", err, instant)
	case e.Cause == nil || e.Message != e.Cause.Error():
		t.Errorf("cause %v, message %q", e.Cause, e.Message)
	case !errors.As(err, &cause) || !errors.Is(err, errNoYear):
		t.Errorf("the codec's error is not reachable: %v", err)
	case err.Error() != "$.at: type std/time#Instant: no year 0000 here: no such year [codec-rejected]":
		t.Errorf("text: %s", err)
	}
	j, _ := json.Marshal(e)
	var members map[string]any
	if err := json.Unmarshal(j, &members); err != nil || members["type"] != instant || members["cause"] != nil {
		t.Errorf("JSON form: %s", j)
	}
	// With the typed API, at the place of the codec's type.
	_, err = schema.DecodeAs[haus.Value](mustType(t, s, "At"), mustParse(t, `Instant("0000-01-01T00:00:00Z")`))
	if !errors.As(err, &e) || e.Code != haus.CodeCodecRejected || e.Path != "$" || e.Type != instant || !errors.Is(err, errNoYear) {
		t.Errorf("DecodeAs: %v", err)
	}
	// Encoding: cannot-encode, with no type, rule or cause.
	_, err = root.Encode(mustParse(t, value))
	if !errors.As(err, &e) || e.Code != haus.CodeCannotEncode || e.Path != "$.at" || e.Type != "" || e.Cause != nil || errors.Is(err, errNoYear) {
		t.Errorf("encode: %v", err)
	}
	// Inside a Secret: invalid-secret, with nothing of the codec's error.
	s = mustSchema(t, "import std/time (Instant)\ntype Root = { at: Secret Instant }", schema.WithCodec(codec))
	_, err = decodeHaus(t, mustType(t, s, "Root"), value)
	if !errors.As(err, &e) || e.Code != haus.CodeInvalidSecret || e.Type != "" || e.Cause != nil || errors.Is(err, errNoYear) {
		t.Errorf("in a secret: %v", err)
	}
}

// TestRuleRejectedJSON: a rule's rejection has the member type in its JSON
// form (spec §17), and its message is the rule's.
func TestRuleRejectedJSON(t *testing.T) {
	s := mustSchema(t, "import @haus-fmt/money (Money)\ntype Root = { total: Money }")
	_, err := decodeHaus(t, mustType(t, s, "Root"), "{ total: Money(1, US) }")
	var e *haus.Error
	if !errors.As(err, &e) || e.Code != haus.CodeRuleRejected || e.Path != "$.total[1]" || e.Cause != nil || errors.Unwrap(err) != nil {
		t.Fatalf("got %v", err)
	}
	j, _ := json.Marshal(e)
	var members map[string]any
	if err := json.Unmarshal(j, &members); err != nil || members["type"] != currency || members["rule"] != nil ||
		members["message"] != e.Message || strings.Contains(e.Message, currency) {
		t.Errorf("JSON form: %s", j)
	}
	if !strings.HasPrefix(err.Error(), "$.total[1]: type "+currency+": ") {
		t.Errorf("text: %s", err)
	}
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
