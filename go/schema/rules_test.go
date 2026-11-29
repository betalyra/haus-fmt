package schema_test

import (
	"encoding/json"
	"errors"
	"os"
	"path/filepath"
	"slices"
	"strings"
	"testing"

	haus "github.com/betalyra/haus-fmt/go"
	"github.com/betalyra/haus-fmt/go/schema"
)

const (
	money    = "@haus-fmt/money@1#Money"
	currency = "@haus-fmt/money@1#Currency"
	latLng   = "@haus-fmt/geo@1#LatLng"
	bbox     = "@haus-fmt/geo@1#BBox"
)

// keep is a codec for the type id that keeps the value.
func keep(id string) schema.Codec {
	return schema.NewCodec(id,
		func(v haus.Value) (haus.Value, error) { return v, nil },
		func(v haus.Value) (haus.Value, error) { return v, nil })
}

const officialOrder = `import @haus-fmt/money (Money)
import @haus-fmt/geo (LatLng, BBox)
type Order = { total: Money, at?: Maybe LatLng, area: Array BBox }`

// TestOfficialRulesBuiltIn: the official packages are built in, and their
// rules are checked on by default (spec/packages.md §3, §6), whatever codecs
// are set: a looser codec doesn't make a value pass.
func TestOfficialRulesBuiltIn(t *testing.T) {
	for _, codecs := range [][]schema.Codec{nil, {keep(money), keep(currency), keep(latLng), keep(bbox)}} {
		s := mustSchema(t, officialOrder, schema.WithCodec(codecs...))
		order := mustType(t, s, "Order")
		ok := mustParse(t, "{ total: Money(19.90, EUR), at: Some(LatLng(38.7, -9.1)), area: [BBox(LatLng(1, 2), LatLng(3, 4))] }")
		if _, err := order.Decode(ok); err != nil {
			t.Errorf("%d codecs: %v", len(codecs), err)
		}
		for text, path := range map[string]string{
			"{ total: Money(1, Eur), area: [] }":                                   "$.total[1]",
			"{ total: Money(1, EUR), at: Some(LatLng(91, 0)), area: [] }":          "$.at[0]",
			"{ total: Money(1, EUR), area: [BBox(LatLng(3, 0), LatLng(1, 0))] }":   "$.area[0]",
			"{ total: Money(1, EUR), area: [BBox(LatLng(0, 0), LatLng(1, NaN))] }": "$.area[0][1]",
			"{ total: Money(1, EUR), at: Some(LatLng(NaN, Infinity)), area: [] }":  "$.at[0]",
		} {
			v := mustParse(t, text)
			_, err := order.Decode(v)
			if code, p := codeAndPath(err); code != haus.CodeRuleRejected || p != path {
				t.Errorf("%d codecs: %s: %v, want rule-rejected at %s", len(codecs), text, err, path)
			}
			// Encoding refuses it, at the same place (spec/packages.md §6).
			_, err = order.Encode(v)
			if code, p := codeAndPath(err); code != haus.CodeCannotEncode || p != path {
				t.Errorf("%d codecs: encode %s: %v, want cannot-encode at %s", len(codecs), text, err, path)
			}
			// The checker reports it too.
			if issues := s.Check("Order", []haus.Value{v}); len(issues) != 1 || issues[0].Code != haus.CodeRuleRejected {
				t.Errorf("%d codecs: check %s: %v", len(codecs), text, issues)
			}
		}
	}
	// Inside a Secret: invalid-secret at the secret, with no type or rule,
	// when decoding and checking.
	s := mustSchema(t, "import @haus-fmt/money (Currency)\ntype Root = { c: Secret Currency }")
	_, err := mustType(t, s, "Root").Decode(mustParse(t, "{ c: Eur }"))
	var e *haus.Error
	if !errors.As(err, &e) || e.Code != haus.CodeInvalidSecret || e.Path != "$.c" || e.Type != "" || e.Rule != "" || e.Cause != nil {
		t.Errorf("in a secret: %v", err)
	}
	if issues := s.Check("Root", []haus.Value{mustParse(t, "{ c: Eur }")}); len(issues) != 1 ||
		issues[0].Code != haus.CodeInvalidSecret || issues[0].Type != "" || issues[0].Rule != "" {
		t.Errorf("check in a secret: %v", issues)
	}
	// uuid's rule.
	s = mustSchema(t, "import @haus-fmt/uuid (Uuid)\ntype Root = Array Uuid")
	if _, err := mustType(t, s, "Root").Decode(mustParse(t, `[Uuid("0190c7a8-5b6e-7d3f-9a41-6c2e8f1b0d57")]`)); err != nil {
		t.Error(err)
	}
	if _, err := mustType(t, s, "Root").Decode(mustParse(t, `[Uuid("0190C7A8-5B6E-7D3F-9A41-6C2E8F1B0D57")]`)); !isCode(err, haus.CodeRuleRejected) {
		t.Errorf("uppercase uuid: %v", err)
	}
	// Schema.Packages names the official packages reached, with their versions.
	if ps := mustSchema(t, officialOrder).Packages(); len(ps) != 2 || ps[0].Name() != "@haus-fmt/geo" || ps[1].Version() != "1.0.1" {
		t.Errorf("packages: %v", ps)
	}
}

// TestRuleSeesDecodedValue (decision D14): a rule sees the value the schema
// decoded, without codecs: an inner type's codec never changes what an
// outer type's rule sees, a check gives it the same value as decoding, and
// a rejection names the rule.
func TestRuleSeesDecodedValue(t *testing.T) {
	// A LatLng codec with a host type of its own ([lng, lat], swapped) doesn't
	// break BBox's rule, which sees LatLng values.
	lngLat := schema.NewCodec(latLng, func(v haus.Value) ([2]float64, error) {
		x := v.(haus.Variant)
		lat, _ := x.Arg(0).(haus.Number).Float64()
		lng, _ := x.Arg(1).(haus.Number).Float64()
		return [2]float64{lng, lat}, nil
	}, func(p [2]float64) (haus.Value, error) {
		return haus.NewVariant(haus.MustTag("LatLng"), haus.FloatValue(p[1]), haus.FloatValue(p[0]))
	})
	s := mustSchema(t, officialOrder, schema.WithCodec(lngLat))
	order := mustType(t, s, "Order")
	if _, err := order.Decode(mustParse(t, "{ total: Money(1, EUR), area: [BBox(LatLng(1, 2), LatLng(3, 4))] }")); err != nil {
		t.Errorf("BBox with a LatLng codec: %v", err)
	}
	_, err := order.Decode(mustParse(t, "{ total: Money(1, EUR), area: [BBox(LatLng(3, 0), LatLng(1, 0))] }"))
	var e *haus.Error
	if !errors.As(err, &e) || e.Code != haus.CodeRuleRejected || e.Path != "$.area[0]" ||
		e.Type != bbox || e.Rule != "wgs84" || e.Cause != nil {
		t.Errorf("BBox south of north with a LatLng codec: %v", err)
	}
	// The issue of a check names the type and the rule too, and its message
	// is the rule's reason.
	issues := s.Check("Order", []haus.Value{mustParse(t, "{ total: Money(1, Eur), area: [] }")})
	if len(issues) != 1 || issues[0].Code != haus.CodeRuleRejected || issues[0].Type != currency || issues[0].Rule != "iso" ||
		issues[0].Err().Rule != "iso" || !strings.HasPrefix(issues[0].Message, "Eur is not a currency") {
		t.Errorf("check: %v", issues)
	}
	// No rule involved: no type or rule.
	_, err = order.Decode(mustParse(t, "{ total: 1, area: [] }"))
	if !errors.As(err, &e) || e.Type != "" || e.Rule != "" {
		t.Errorf("not a rule's: %v", err)
	}

	// A check gives a rule the same value as decoding: normalised (-0 is 0,
	// a Float64 in its one spelling).
	var seen []string
	record := func(v haus.Value) error {
		seen = append(seen, string(haus.FormatValue(v, haus.Compact.Options())))
		return nil
	}
	p, err := schema.NewPackage([]byte(`{ name: "@acme/pt", version: "1.0.0", rules: { "Pt": "any" } }`),
		[]byte("type Pt = { x: Float64, n: Int32, m?: Maybe Int32 }"))
	if err != nil {
		t.Fatal(err)
	}
	s = mustSchema(t, "import @acme/pt@1 (Pt)\ntype Root = Array Pt", schema.WithPackage(p.WithRule("Pt", record)))
	v := mustParse(t, "[{ x: 1.50, n: -0 }]")
	if _, err := mustType(t, s, "Root").Decode(v); err != nil {
		t.Fatal(err)
	}
	if issues := s.Check("Root", []haus.Value{v}); len(issues) != 0 {
		t.Fatal(issues)
	}
	if len(seen) != 2 || seen[0] != seen[1] || strings.Contains(seen[1], "-0") || strings.Contains(seen[1], "1.50") {
		t.Errorf("decode and check give the rule %q", seen)
	}
}

func isCode(err error, code haus.ErrorCode) bool {
	c, _ := codeAndPath(err)
	return c == code
}

// TestOfficialShapeOnly: an official package taken shape-only checks its
// values for their shape only (spec/packages.md §7).
func TestOfficialShapeOnly(t *testing.T) {
	m, ok := schema.Official("@haus-fmt/money")
	if !ok || m.Name() != "@haus-fmt/money" {
		t.Fatal("no official money")
	}
	s := mustSchema(t, officialOrder, schema.WithPackage(m.ShapeOnly()))
	if _, err := mustType(t, s, "Order").Decode(mustParse(t, "{ total: Money(1, Bitcoin), area: [] }")); err != nil {
		t.Errorf("shape only: %v", err)
	}
	if _, err := mustType(t, s, "Order").Decode(mustParse(t, "{ total: Money(1, EUR), at: Some(LatLng(91, 0)), area: [] }")); !isCode(err, haus.CodeRuleRejected) {
		t.Errorf("geo is not shape-only: %v", err)
	}
	// An official package's rules are built in: a program supplies none.
	if _, err := schema.Parse([]byte(officialOrder), schema.WithPackage(m.WithRule("Currency", func(haus.Value) error { return nil }))); err == nil || errors.As(err, new(*haus.Error)) {
		t.Errorf("a rule for an official type: %v", err)
	}
}

// acme is a package with a rule on Code, from plain data.
func acme(t *testing.T, manifest string) schema.Package {
	t.Helper()
	p, err := schema.NewPackage([]byte(manifest), []byte("type Code = < >\ntype Label = String\ntype Pair a = { a: a }\ntype Log = Stream Label"))
	if err != nil {
		t.Fatal(err)
	}
	return p
}

const acmeManifest = `{ name: "@acme/codes", version: "1.0.0", rules: { "Code": "iso" } }`

// TestMissingRule: a compile fails with missing-rule for a reached type
// whose package's rule the program doesn't implement, unless it takes the
// package shape-only or supplies the rule (spec/packages.md §7).
func TestMissingRule(t *testing.T) {
	app := "import @acme/codes@1 (Code)\ntype Root = { code: Code }"
	_, err := schema.Parse([]byte(app), schema.WithPackage(acme(t, acmeManifest)))
	var e *haus.Error
	if !errors.As(err, &e) || e.Code != haus.CodeMissingRule || e.Line != 0 || !strings.Contains(e.Message, "@acme/codes@1#Code") ||
		!strings.Contains(e.Message, "WithRule") || !strings.Contains(e.Message, "ShapeOnly") {
		t.Errorf("missing-rule: %v", err)
	}
	if want := []haus.MissingRule{{Type: "@acme/codes@1#Code", Rule: "iso"}}; e == nil || !slices.Equal(e.Missing, want) {
		t.Errorf("missing-rule's missing: %v", err)
	} else if j, _ := json.Marshal(e); !strings.Contains(string(j), `"missing":[{"type":"@acme/codes@1#Code","rule":"iso"}]`) {
		t.Errorf("missing-rule's JSON form: %s", j)
	}
	// A type the schema doesn't reach needs no implementation.
	if _, err := schema.Parse([]byte("import @acme/codes@1 (Label)\ntype Root = Label"), schema.WithPackage(acme(t, acmeManifest))); err != nil {
		t.Errorf("unreached: %v", err)
	}
	// Shape-only.
	s, err := schema.Parse([]byte(app), schema.WithPackage(acme(t, acmeManifest).ShapeOnly()))
	if err != nil {
		t.Fatal(err)
	}
	if _, err := mustType(t, s, "Root").Decode(mustParse(t, "{ code: Anything }")); err != nil {
		t.Errorf("shape only: %v", err)
	}
	// A rule supplied: it runs, on the value the schema decoded, before codecs.
	threeLetters := func(v haus.Value) error {
		if x, ok := v.(haus.Variant); !ok || len(x.Tag().String()) != 3 {
			return errors.New("three letters")
		}
		return nil
	}
	ran := false
	codec := schema.NewCodec("@acme/codes@1#Code", func(v haus.Value) (string, error) {
		ran = true
		return v.(haus.Variant).Tag().String(), nil
	}, func(s string) (haus.Value, error) { return haus.NewVariant(haus.MustTag(s)) })
	s, err = schema.Parse([]byte(app), schema.WithPackage(acme(t, acmeManifest).WithRule("Code", threeLetters)), schema.WithCodec(codec))
	if err != nil {
		t.Fatal(err)
	}
	root := mustType(t, s, "Root")
	if _, err := root.Decode(mustParse(t, "{ code: EUR }")); err != nil || !ran {
		t.Errorf("with the rule: %v (codec ran: %v)", err, ran)
	}
	ran = false
	if _, err := root.Decode(mustParse(t, "{ code: Euro }")); !errors.As(err, &e) || e.Code != haus.CodeRuleRejected ||
		e.Path != "$.code" || e.Type != "@acme/codes@1#Code" || e.Rule != "iso" || e.Message != "three letters" || ran {
		t.Errorf("rejected by the rule: %v (codec ran: %v)", err, ran)
	}
	code := mustType(t, s, "Code")
	if host, err := schema.DecodeAs[string](code, mustParse(t, "USD")); err != nil || host != "USD" {
		t.Errorf("DecodeAs: %q %v", host, err)
	}
	if host, err := schema.Decode[string](code, []byte("USD")); err != nil || host != "USD" {
		t.Errorf("Decode: %q %v", host, err)
	}
	if _, err := schema.Decode[string](code, []byte("Euro")); !isCode(err, haus.CodeRuleRejected) {
		t.Errorf("Decode Euro: %v", err)
	}
	if v, err := schema.EncodeFrom(code, "Euro"); !isCode(err, haus.CodeCannotEncode) {
		t.Errorf("EncodeFrom: %v %v", v, err)
	}
	// A rule for a type the manifest gives none: a mistake of the configuration, no code.
	_, err = schema.Parse([]byte(app), schema.WithPackage(acme(t, acmeManifest).WithRule("Code", threeLetters).WithRule("Label", threeLetters)))
	if err == nil || errors.As(err, new(*haus.Error)) {
		t.Errorf("a rule for Label: %v", err)
	}
}

// TestBundles: a package value with the packages its schema imports
// (spec/packages.md §3).
func TestBundles(t *testing.T) {
	codes := acme(t, acmeManifest).ShapeOnly()
	orders, err := schema.NewPackage([]byte(`{ name: "@acme/orders", version: "1.2.0" }`),
		[]byte("import @acme/codes@1 (Code)\nimport @haus-fmt/money@1 (Money)\ntype Order = { code: Code, total: Money }"))
	if err != nil {
		t.Fatal(err)
	}
	bundle := orders.WithDependencies(codes)
	s, err := schema.Parse([]byte("import @acme/orders@1 (Order)\ntype Root = Order"), schema.WithPackage(bundle))
	if err != nil {
		t.Fatal(err)
	}
	var names []string
	for _, p := range s.Packages() {
		names = append(names, p.Name()+"@"+p.Version())
	}
	if strings.Join(names, " ") != "@acme/codes@1.0.0 @acme/orders@1.2.0 @haus-fmt/money@1.0.1" {
		t.Errorf("packages: %v", names)
	}
	// Plain data is checked as a manifest read from a file.
	if _, err := schema.NewPackage([]byte(`{ name: "@Acme/x", version: "1" }`), nil); !isCode(err, haus.CodePackageManifest) {
		t.Errorf("bad manifest: %v", err)
	}
	if _, err := schema.NewPackage([]byte(acmeManifest), make([]byte, schema.MaxFile+1)); !isCode(err, haus.CodeFileTooLarge) {
		t.Errorf("large schema: %v", err)
	}
	// Two values with one name and other texts.
	other, _ := schema.NewPackage([]byte(`{ name: "@acme/codes", version: "1.1.0" }`), []byte("type Code = < >"))
	if _, err := schema.Parse([]byte("type Root = Int"), schema.WithPackage(codes, other)); !isCode(err, haus.CodeDuplicatePackage) {
		t.Errorf("two values: %v", err)
	}
	// A differing copy of an official package, given as a value.
	fake, _ := schema.NewPackage([]byte(`{ name: "@haus-fmt/money", version: "1.0.1" }`), []byte("type Money = Decimal"))
	if _, err := schema.Parse([]byte("type Root = Int"), schema.WithPackage(fake)); !isCode(err, haus.CodeDuplicatePackage) {
		t.Errorf("an official copy: %v", err)
	}
}

// TestOfficialFiles: the built-in official packages are byte for byte the
// files of extensions/ (spec/packages.md §3).
func TestOfficialFiles(t *testing.T) {
	for _, dir := range []string{"money", "geo", "uuid"} {
		p, err := schema.ReadPackage(filepath.Join("..", "..", "extensions", dir))
		if err != nil {
			t.Fatal(err)
		}
		built, ok := schema.Official(p.Name())
		if !ok {
			t.Fatalf("%s is not built in", p.Name())
		}
		if built.Version() != p.Version() {
			t.Errorf("%s: built in %s, extensions/ %s", p.Name(), built.Version(), p.Version())
		}
		for _, f := range []string{"package.haus", "schema.haus"} {
			want, _ := os.ReadFile(filepath.Join("..", "..", "extensions", dir, f))
			got, _ := os.ReadFile(filepath.Join("official", dir, f))
			if string(got) != string(want) {
				t.Errorf("official/%s/%s differs from extensions/", dir, f)
			}
		}
		// Given the same package, a compile uses the built-in one: no duplicate.
		if _, err := schema.Parse([]byte("type Root = Int"), schema.WithPackage(p)); err != nil {
			t.Errorf("%s given: %v", p.Name(), err)
		}
	}
}

// TestCodecConfiguration: two codecs for one id, and a codec for a type that
// can't have one, are mistakes of the configuration, without a code; a codec
// whose id no type has is the warning unused-codec (spec/packages.md §7).
func TestCodecConfiguration(t *testing.T) {
	text := "type Pair a = { a: a }\ntype Entry = { at: Int }\ntype Log = Stream Entry\ntype Root = Pair Int"
	for id, why := range map[string]string{
		"Log":           "Log is a Stream: set the codec for Entry",
		"Pair":          "Pair takes type parameters",
		"prelude#Maybe": "Maybe takes 1 type parameter",
	} {
		_, err := schema.Parse([]byte(text), schema.WithCodec(keep(id)))
		if err == nil || errors.As(err, new(*haus.Error)) || !strings.Contains(err.Error(), why) {
			t.Errorf("%s: %v", id, err)
		}
	}
	if _, err := schema.Parse([]byte(text), schema.WithCodec(keep("Entry"), keep("Entry"))); err == nil || errors.As(err, new(*haus.Error)) {
		t.Errorf("two codecs: %v", err)
	}
	s, err := schema.Parse([]byte(officialOrder), schema.WithCodec(keep("@haus-fmt/money@2#Money"), keep(money), keep("prelude#Decimal")))
	if err != nil {
		t.Fatal(err)
	}
	var unused []string
	for _, w := range s.Warnings() {
		if w.Code == haus.CodeUnusedCodec {
			if w.Line != 0 || w.Path != "" {
				t.Errorf("not at no place: %+v", w)
			}
			unused = append(unused, w.Message)
		}
	}
	if len(unused) != 1 || !strings.Contains(unused[0], "@haus-fmt/money@2#Money") {
		t.Errorf("unused: %v", unused)
	}
}
