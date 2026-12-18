package schema_test

import (
	"errors"
	"os"
	"path/filepath"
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
	// Inside a Secret: invalid-secret at the secret, with no type, when
	// decoding and checking.
	s := mustSchema(t, "import @haus-fmt/money (Currency)\ntype Root = { c: Secret Currency }")
	_, err := mustType(t, s, "Root").Decode(mustParse(t, "{ c: Eur }"))
	var e *haus.Error
	if !errors.As(err, &e) || e.Code != haus.CodeInvalidSecret || e.Path != "$.c" || e.Type != "" || e.Cause != nil {
		t.Errorf("in a secret: %v", err)
	}
	if issues := s.Check("Root", []haus.Value{mustParse(t, "{ c: Eur }")}); len(issues) != 1 ||
		issues[0].Code != haus.CodeInvalidSecret || issues[0].Type != "" {
		t.Errorf("check in a secret: %v", issues)
	}
	// Schema.Packages names the official packages reached, with their versions.
	if ps := mustSchema(t, officialOrder).Packages(); len(ps) != 2 || ps[0].Name() != "@haus-fmt/geo" || ps[1].Version() != "1.0.2" {
		t.Errorf("packages: %v", ps)
	}
}

// TestRuleSeesDecodedValue (decision D14): a rule sees the value the schema
// decoded, without codecs: an inner type's codec never changes what an
// outer type's rule sees, and a rejection names the type.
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
		e.Type != bbox || e.Message != "the south edge is north of the north edge" || e.Cause != nil {
		t.Errorf("BBox south of north with a LatLng codec: %v", err)
	}
	// The issue of a check names the type too, and its message is the
	// rule's.
	issues := s.Check("Order", []haus.Value{mustParse(t, "{ total: Money(1, Eur), area: [] }")})
	if len(issues) != 1 || issues[0].Code != haus.CodeRuleRejected || issues[0].Type != currency || issues[0].Err().Type != currency ||
		issues[0].Message != "a currency is three capital letters A-Z, without payload" {
		t.Errorf("check: %v", issues)
	}
	// No rule involved: no type.
	_, err = order.Decode(mustParse(t, "{ total: 1, area: [] }"))
	if !errors.As(err, &e) || e.Type != "" {
		t.Errorf("not a rule's: %v", err)
	}
}

func isCode(err error, code haus.ErrorCode) bool {
	c, _ := codeAndPath(err)
	return c == code
}

// codes is a package with a rule in its schema.haus, from plain data.
func codes(t *testing.T, manifest string) schema.Package {
	t.Helper()
	p, err := schema.NewPackage([]byte(manifest), []byte(`type Code = < >
  by "three capital letters"
  where tag is upper*3 otherwise "three capital letters"
  ok  ABC
  bad Abc
type Label = String`))
	if err != nil {
		t.Fatal(err)
	}
	return p
}

const codesManifest = `{ name: "@acme/codes", version: "1.0.0" }`

// TestPackageRule: a package's rule, written in its schema.haus, is
// checked on the value the schema decoded, before codecs (spec/packages.md
// §6), and with the typed API.
func TestPackageRule(t *testing.T) {
	app := "import @acme/codes@1 (Code)\ntype Root = { code: Code }"
	ran := false
	codec := schema.NewCodec("@acme/codes@1#Code", func(v haus.Value) (string, error) {
		ran = true
		return v.(haus.Variant).Tag().String(), nil
	}, func(s string) (haus.Value, error) { return haus.NewVariant(haus.MustTag(s)) })
	s, err := schema.Parse([]byte(app), schema.WithPackage(codes(t, codesManifest)), schema.WithCodec(codec))
	if err != nil {
		t.Fatal(err)
	}
	root := mustType(t, s, "Root")
	if _, err := root.Decode(mustParse(t, "{ code: EUR }")); err != nil || !ran {
		t.Errorf("accepted: %v (codec ran: %v)", err, ran)
	}
	ran = false
	var e *haus.Error
	if _, err := root.Decode(mustParse(t, "{ code: Euro }")); !errors.As(err, &e) || e.Code != haus.CodeRuleRejected ||
		e.Path != "$.code" || e.Type != "@acme/codes@1#Code" || e.Message != "three capital letters" || ran {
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
}

// TestRulesField: a manifest with the rules field of packages.md 0.2 is
// package-manifest when a compile reaches the package (spec/packages.md §4).
func TestRulesField(t *testing.T) {
	old := codes(t, `{ name: "@acme/codes", version: "1.0.0", rules: { "Code": "iso" } }`)
	_, err := schema.Parse([]byte("import @acme/codes@1 (Code)\ntype Root = Code"), schema.WithPackage(old))
	if !isCode(err, haus.CodePackageManifest) || !strings.Contains(err.Error(), "rules") {
		t.Errorf("reached: %v", err)
	}
	if _, err := schema.Parse([]byte("type Root = Int"), schema.WithPackage(old)); err != nil {
		t.Errorf("not reached: %v", err)
	}
}

// TestStdUuid: std/uuid is a standard module (spec §13.2), whose rule is
// checked as any schema's: rule-rejected with the type std/uuid#Uuid. A
// codec for its type is no unused-codec, as for std/time's.
func TestStdUuid(t *testing.T) {
	s := mustSchema(t, "import std/uuid (Uuid)\ntype Root = Array Uuid")
	root := mustType(t, s, "Root")
	if _, err := root.Decode(mustParse(t, `[Uuid("0190c7a8-5b6e-7d3f-9a41-6c2e8f1b0d57")]`)); err != nil {
		t.Error(err)
	}
	_, err := root.Decode(mustParse(t, `[Uuid("0190C7A8-5B6E-7D3F-9A41-6C2E8F1B0D57")]`))
	var e *haus.Error
	if !errors.As(err, &e) || e.Code != haus.CodeRuleRejected || e.Path != "$[0]" || e.Type != "std/uuid#Uuid" ||
		e.Message != "not a UUID: 8-4-4-4-12 lowercase hexadecimal digits" {
		t.Errorf("uppercase: %v", err)
	}
	if d := mustType(t, s, "Uuid"); d.ID() != "std/uuid#Uuid" {
		t.Errorf("id %s", d.ID())
	}
	if s := mustSchema(t, "type Root = Int", schema.WithCodec(keep("std/uuid#Uuid"), keep("std/time#Date"))); len(s.Warnings()) != 0 {
		t.Errorf("warnings: %v", s.Warnings())
	}
	for text, code := range map[string]haus.ErrorCode{
		"import std/uuid (Nope)\ntype Root = Nope":       haus.CodeUnknownImport,
		"import std/uuid (Uuid)\nimport std/uuid (Uuid)": haus.CodeDuplicateImport,
		"import std/ulid (Ulid)\ntype Root = Ulid":       haus.CodeUnknownModule,
		"import std/uuid (Uuid)\ntype Uuid = String":     haus.CodeDuplicateType,
		"type Root = Uuid":                               haus.CodeUnknownType,
	} {
		_, err := schema.Parse([]byte(text))
		if !isCode(err, code) {
			t.Errorf("%q: %v, want %s", text, err, code)
		}
	}
	_, err = schema.Parse([]byte("type Root = Uuid"))
	if err == nil || !strings.Contains(err.Error(), "import std/uuid (Uuid)") {
		t.Errorf("a hint to import std/uuid: %v", err)
	}
}

// TestUuidMoved: an import of the former package @haus-fmt/uuid, which no
// package given has, is import-not-found with a hint to import std/uuid
// (spec §13.2).
func TestUuidMoved(t *testing.T) {
	_, err := schema.Parse([]byte("import @haus-fmt/uuid@1 (Uuid)\ntype Root = Uuid"))
	if !isCode(err, haus.CodeImportNotFound) || !strings.Contains(err.Error(), "import std/uuid (Uuid)") {
		t.Errorf("got %v", err)
	}
}

// TestBundles: a package value with the packages its schema imports
// (spec/packages.md §3).
func TestBundles(t *testing.T) {
	codes := codes(t, codesManifest)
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
	if strings.Join(names, " ") != "@acme/codes@1.0.0 @acme/orders@1.2.0 @haus-fmt/money@1.0.2" {
		t.Errorf("packages: %v", names)
	}
	// Plain data is checked as a manifest read from a file.
	if _, err := schema.NewPackage([]byte(`{ name: "@Acme/x", version: "1" }`), nil); !isCode(err, haus.CodePackageManifest) {
		t.Errorf("bad manifest: %v", err)
	}
	if _, err := schema.NewPackage([]byte(codesManifest), make([]byte, schema.MaxFile+1)); !isCode(err, haus.CodeFileTooLarge) {
		t.Errorf("large schema: %v", err)
	}
	// Two values with one name and other texts.
	other, _ := schema.NewPackage([]byte(`{ name: "@acme/codes", version: "1.1.0" }`), []byte("type Code = < >"))
	if _, err := schema.Parse([]byte("type Root = Int"), schema.WithPackage(codes, other)); !isCode(err, haus.CodeDuplicatePackage) {
		t.Errorf("two values: %v", err)
	}
	// A differing copy of an official package, given as a value.
	fake, _ := schema.NewPackage([]byte(`{ name: "@haus-fmt/money", version: "1.0.2" }`), []byte("type Money = Decimal"))
	if _, err := schema.Parse([]byte("type Root = Int"), schema.WithPackage(fake)); !isCode(err, haus.CodeDuplicatePackage) {
		t.Errorf("an official copy: %v", err)
	}
}

// TestOfficialFiles: the built-in official packages are byte for byte the
// files of extensions/ (spec/packages.md §3), and the standard modules
// those of spec/std/ (spec §13.2).
func TestOfficialFiles(t *testing.T) {
	for _, module := range []string{"time", "uuid"} {
		want, _ := os.ReadFile(filepath.Join("..", "..", "spec", "std", module+".schema.haus"))
		got, _ := os.ReadFile(filepath.Join("std", module+".schema.haus"))
		if len(want) == 0 || string(got) != string(want) {
			t.Errorf("std/%s.schema.haus differs from spec/std/", module)
		}
	}
	for _, dir := range []string{"money", "geo", "net"} {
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
		"./schema#Log":  "Log is a Stream: set the codec for Entry",
		"./schema#Pair": "Pair takes type parameters",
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

// TestNetBuiltIn: @haus-fmt/net is built in (spec/packages.md §3), and each
// of its types checks its rule, decoding and encoding, at its place.
func TestNetBuiltIn(t *testing.T) {
	s := mustSchema(t, "import @haus-fmt/net (Url, Email, Ipv4, Ipv6, Ip)\ntype User = { home: Url, mail: Email, v4: Ipv4, v6: Ipv6, at: Ip }")
	user := mustType(t, s, "User")
	ok := `{ home: Url("https://example.org/a?b#c"), mail: Email("jan@example.org"), v4: Ipv4("192.0.2.1"), v6: Ipv6("2001:db8::1"), at: Ip("::1") }`
	if _, err := user.Decode(mustParse(t, ok)); err != nil {
		t.Fatal(err)
	}
	for _, c := range []struct{ from, to, path, id string }{
		{"https://", "//", "$.home", "@haus-fmt/net@1#Url"},
		{"jan@", "jan.@", "$.mail", "@haus-fmt/net@1#Email"},
		{"192.0.2.1", "192.0.2.01", "$.v4", "@haus-fmt/net@1#Ipv4"},
		{"2001:db8::1", "2001:db8::1%eth0", "$.v6", "@haus-fmt/net@1#Ipv6"},
		{`Ip("::1")`, `Ip("localhost")`, "$.at", "@haus-fmt/net@1#Ip"},
	} {
		v := mustParse(t, strings.Replace(ok, c.from, c.to, 1))
		_, err := user.Decode(v)
		var e *haus.Error
		if code, p := codeAndPath(err); code != haus.CodeRuleRejected || p != c.path || !errors.As(err, &e) || e.Type != c.id {
			t.Errorf("%s: %v, want rule-rejected at %s by %s", c.to, err, c.path, c.id)
		}
		if _, err := user.Encode(v); err == nil {
			t.Errorf("%s: encoded", c.to)
		} else if code, p := codeAndPath(err); code != haus.CodeCannotEncode || p != c.path {
			t.Errorf("encode %s: %v, want cannot-encode at %s", c.to, err, c.path)
		}
	}
}
