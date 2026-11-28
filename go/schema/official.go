package schema

import (
	"embed"
	"fmt"
	"math"
	"path"

	haus "github.com/betalyra/haus-fmt/go"
)

// The official packages (spec/packages.md §3): @haus-fmt/money,
// @haus-fmt/geo and @haus-fmt/uuid, built into every compile with the
// implementations of their rules. Their texts are byte for byte the files
// of the repository's extensions/ at the version this library ships
// (official_test.go checks it).

//go:embed official/*/package.haus official/*/schema.haus
var officialFiles embed.FS

// official is the built-in packages, by name.
var official = func() map[string]*pkgData {
	rules := map[string]map[string]Rule{
		"money": {"Currency": isoCurrency},
		"geo":   {"LatLng": wgs84LatLng, "BBox": wgs84BBox},
		"uuid":  {"Uuid": rfc9562Uuid},
	}
	out := map[string]*pkgData{}
	for dir, rs := range rules {
		read := func(name string) string {
			b, err := officialFiles.ReadFile(path.Join("official", dir, name))
			if err != nil {
				panic(err)
			}
			return string(b)
		}
		manifest := read(ManifestFile)
		m, err := ParseManifest([]byte(manifest))
		if err != nil {
			panic(err)
		}
		out[m.Name] = &pkgData{manifest: m, manifestText: manifest, schemaText: read(SchemaFile),
			key: "official:" + m.Name + "/" + SchemaFile, rules: rs, official: true}
	}
	return out
}()

// Official returns the official package called name, built into this
// library ("@haus-fmt/money", "@haus-fmt/geo", "@haus-fmt/uuid"), and
// whether there is one. Every compile has them without being given them; a
// program gives one only to take it shape-only:
//
//	money, _ := schema.Official("@haus-fmt/money")
//	s, err := schema.Compile(sources, schema.WithPackage(money.ShapeOnly()))
func Official(name string) (Package, bool) {
	d, ok := official[name]
	if !ok {
		return Package{}, false
	}
	return Package{d}, true
}

// rejectedBy is a rule's reason for rejecting a value.
func rejectedBy(format string, args ...any) error {
	return fmt.Errorf(format, args...)
}

// isoCurrency is the rule iso of @haus-fmt/money's Currency
// (extensions/money/profiles/iso.md): a tag of three letters A–Z, the shape
// of an ISO 4217 code, without a payload. Whether the code is assigned is
// not checked. Money is covered through its Currency.
func isoCurrency(v haus.Value) error {
	x, ok := v.(haus.Variant)
	switch {
	case !ok:
		return rejectedBy("a currency is a tag")
	case x.Len() > 0:
		return rejectedBy("the currency %s has a payload; a currency is three letters A–Z (ISO 4217)", shortTag(x.Tag().String()))
	case !isISO(x.Tag().String()):
		return rejectedBy("%s is not a currency: three letters A–Z (ISO 4217)", shortTag(x.Tag().String()))
	}
	return nil
}

func isISO(s string) bool {
	upper := func(c byte) bool { return c >= 'A' && c <= 'Z' }
	return len(s) == 3 && upper(s[0]) && upper(s[1]) && upper(s[2])
}

// shortTag is at most 20 bytes of a tag (ASCII), for messages.
func shortTag(s string) string {
	if len(s) > 20 {
		return s[:20] + "…"
	}
	return s
}

// wgs84LatLng is the rule wgs84 of @haus-fmt/geo's LatLng
// (extensions/geo/profiles/wgs84.md): −90 ≤ lat ≤ 90 and −180 ≤ lng ≤ 180,
// on the decoded floats, so NaN and the infinities are rejected.
func wgs84LatLng(v haus.Value) error {
	lat, lng, ok := latLng(v)
	if !ok {
		return rejectedBy("expected LatLng(lat, lng) with two finite numbers")
	}
	return latLngProblem(lat, lng)
}

// wgs84BBox is the rule wgs84 of BBox: both corners are points of the
// rule, and the south-west corner is not north of the north-east one.
func wgs84BBox(v haus.Value) error {
	x, ok := v.(haus.Variant)
	if !ok || x.Tag().String() != "BBox" || x.Len() != 2 {
		return rejectedBy("expected BBox(sw, ne)")
	}
	swLat, swLng, ok1 := latLng(x.Arg(0))
	neLat, neLng, ok2 := latLng(x.Arg(1))
	if !ok1 || !ok2 {
		return rejectedBy("the corners of a BBox are LatLng(lat, lng) with finite numbers")
	}
	if err := latLngProblem(swLat, swLng); err != nil {
		return rejectedBy("south-west corner: %s", messageOf(err))
	}
	if err := latLngProblem(neLat, neLng); err != nil {
		return rejectedBy("north-east corner: %s", messageOf(err))
	}
	if swLat > neLat {
		return rejectedBy("the south-west corner (latitude %s) is north of the north-east one (%s)",
			haus.FormatFloat(swLat, 64), haus.FormatFloat(neLat, 64))
	}
	return nil
}

// latLng reads LatLng(lat, lng) with two numbers (the tags NaN, Infinity
// and NegInfinity are no numbers).
func latLng(v haus.Value) (lat, lng float64, ok bool) {
	x, isVariant := v.(haus.Variant)
	if !isVariant || x.Tag().String() != "LatLng" || x.Len() != 2 {
		return 0, 0, false
	}
	a, okA := x.Arg(0).(haus.Number)
	b, okB := x.Arg(1).(haus.Number)
	if !okA || !okB {
		return 0, 0, false
	}
	lat, okA = a.Float64()
	lng, okB = b.Float64()
	return lat, lng, okA && okB
}

func latLngProblem(lat, lng float64) error {
	switch {
	case math.IsNaN(lat) || lat < -90 || lat > 90:
		return rejectedBy("latitude %s is outside −90 to 90", haus.FormatFloat(lat, 64))
	case math.IsNaN(lng) || lng < -180 || lng > 180:
		return rejectedBy("longitude %s is outside −180 to 180", haus.FormatFloat(lng, 64))
	}
	return nil
}

// rfc9562Uuid is the rule rfc9562 of @haus-fmt/uuid's Uuid
// (extensions/uuid/profiles/rfc9562.md): the text form of RFC 9562 in
// lowercase, 32 digits 0–9, a–f in groups 8-4-4-4-12 joined by hyphens.
// Any version and variant, the nil and the max UUID too.
func rfc9562Uuid(v haus.Value) error {
	x, ok := v.(haus.Variant)
	if !ok || x.Tag().String() != "Uuid" || x.Len() != 1 {
		return rejectedBy("expected Uuid(text)")
	}
	text, ok := x.Arg(0).(haus.String)
	if !ok || !ValidUUID(text.String()) {
		// The text is not quoted: it can be anything.
		return rejectedBy("not a UUID of the rule rfc9562: 32 digits 0–9, a–f in groups of 8-4-4-4-12, joined by hyphens")
	}
	return nil
}

// ValidUUID reports whether the rule rfc9562 of @haus-fmt/uuid accepts s:
// 36 bytes, hyphens at 8, 13, 18 and 23, and 0–9, a–f everywhere else.
func ValidUUID(s string) bool {
	if len(s) != 36 {
		return false
	}
	for i := 0; i < len(s); i++ {
		c := s[i]
		switch i {
		case 8, 13, 18, 23:
			if c != '-' {
				return false
			}
		default:
			if (c < '0' || c > '9') && (c < 'a' || c > 'f') {
				return false
			}
		}
	}
	return true
}
