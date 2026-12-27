package schema_test

import (
	"bytes"
	"errors"
	"runtime/debug"
	"strconv"
	"strings"
	"testing"
	"time"

	haus "github.com/betalyra/haus-fmt/go"
	"github.com/betalyra/haus-fmt/go/schema"
)

// The rule language (spec/rules.md) on the binding's own paths: decoding
// text, values, streams and schema-based JSON, encoding, checking, codecs,
// secrets and imports. The language itself is tested by the conformance
// suite (rulelang_suite_test.go).

const geoRules = `
type LatLng = closed < LatLng Float64 Float64 >
  by "WGS 84, degrees, latitude first"
  where LatLng(lat, lng):
    lat in -90..90                            otherwise "the latitude is out of range",
    lng in -180..180                          otherwise "the longitude is out of range"
  ok  LatLng(38.7223, -9.1393)
  bad LatLng(91, 0)

type BBox = closed < BBox LatLng LatLng >
  by "RFC 7946, section 5"
  where BBox(LatLng(south, _), LatLng(north, _)):
    south <= north                            otherwise "the south edge is north of the north edge"
  ok  BBox(LatLng(0, 170), LatLng(10, -170))
  bad BBox(LatLng(10, 0), LatLng(0, 0))

type Place = { name: String, at: LatLng, box: Maybe BBox, key: Maybe (Secret LatLng) }
type Places = Stream Place
`

// wantRejected checks that err is rule-rejected at path, with the type and
// the message.
func wantRejected(t *testing.T, err error, path, typ, msg string) {
	t.Helper()
	var e *haus.Error
	if !errors.As(err, &e) {
		t.Fatalf("got %v, want rule-rejected at %s", err, path)
	}
	if e.Code != haus.CodeRuleRejected || e.Path != path || e.Type != typ || e.Message != msg {
		t.Fatalf("got %s at %s, type %q: %q; want rule-rejected at %s, type %q: %q", e.Code, e.Path, e.Type, e.Message, path, typ, msg)
	}
}

func wantCodeAt(t *testing.T, err error, code haus.ErrorCode, path string) {
	t.Helper()
	var e *haus.Error
	if !errors.As(err, &e) || e.Code != code || e.Path != path {
		t.Fatalf("got %v, want %s at %s", err, code, path)
	}
}

func TestRuleOnDecodePaths(t *testing.T) {
	s := mustSchema(t, geoRules)
	place := mustType(t, s, "Place")
	good := `{ name: "Lisbon", at: LatLng(38.7223, -9.1393), box: None, key: None }`
	bad := `{ name: "North", at: LatLng(91, 0), box: None, key: None }`

	if _, err := place.Parse([]byte(good)); err != nil {
		t.Fatal(err)
	}
	_, err := place.Parse([]byte(bad))
	wantRejected(t, err, "$.at", "./schema#LatLng", "the latitude is out of range")

	_, err = place.Decode(mustParse(t, bad))
	wantRejected(t, err, "$.at", "./schema#LatLng", "the latitude is out of range")

	// A part's rule comes first: BBox's rule never sees a bad LatLng.
	_, err = place.Parse([]byte(`{ name: "x", at: LatLng(0, 0), box: Some(BBox(LatLng(10, 0), LatLng(91, 0))), key: None }`))
	wantRejected(t, err, "$.box[0][1]", "./schema#LatLng", "the latitude is out of range")
	_, err = place.Parse([]byte(`{ name: "x", at: LatLng(0, 0), box: Some(BBox(LatLng(10, 0), LatLng(0, 0))), key: None }`))
	wantRejected(t, err, "$.box[0]", "./schema#BBox", "the south edge is north of the north edge")

	// Inside a Secret: invalid-secret, at the secret.
	_, err = place.Parse([]byte(`{ name: "x", at: LatLng(0, 0), box: None, key: Some(LatLng(0, 200)) }`))
	wantCodeAt(t, err, haus.CodeInvalidSecret, "$.key[0]")

	// Schema-based JSON: the place in the JSON.
	j, err := place.ToJSON(mustParse(t, good))
	if err != nil || !bytes.Contains(j, []byte("38.7223")) {
		t.Fatalf("ToJSON: %s, %v", j, err)
	}
	_, err = place.FromJSON(bytes.Replace(j, []byte("38.7223"), []byte("91"), 1))
	wantRejected(t, err, "$.at", "./schema#LatLng", "the latitude is out of range")
	places := mustType(t, s, "Places")
	lines, err := places.ToJSONLines([]haus.Value{mustParse(t, good), mustParse(t, good)})
	if err != nil {
		t.Fatal(err)
	}
	at := bytes.LastIndex(lines, []byte("38.7223"))
	_, err = places.FromJSONLines(append(append(lines[:at:at], "91"...), lines[at+len("38.7223"):]...))
	wantRejected(t, err, "$[1].at", "./schema#LatLng", "the latitude is out of range")

	// Streams: the value's index first.
	var last error
	for _, err := range places.DecodeStream(strings.NewReader(good+",\n"+bad+"\n"), haus.StreamOptions{}) {
		last = err
	}
	wantRejected(t, last, "$[1].at", "./schema#LatLng", "the latitude is out of range")
	_, err = places.DecodeAll([]haus.Value{mustParse(t, good), mustParse(t, bad)})
	wantRejected(t, err, "$[1].at", "./schema#LatLng", "the latitude is out of range")

	// Encoding: cannot-encode at the place of the type.
	_, err = place.Encode(mustParse(t, bad))
	wantCodeAt(t, err, haus.CodeCannotEncode, "$.at")
	if _, err := place.Format(mustParse(t, bad), withLayout(haus.Compact)); err == nil {
		t.Fatal("Format wrote a value its rule rejects")
	}
	text, err := place.Format(mustParse(t, good), withLayout(haus.Minimised))
	if err != nil || !bytes.Contains(text, []byte("LatLng(38.7223,-9.1393)")) {
		t.Fatalf("Format: %s, %v", text, err)
	}

	// Checking reports what decoding does.
	issues := s.CheckText("Place", []byte(bad))
	if len(issues) != 1 || issues[0].Code != haus.CodeRuleRejected || issues[0].Path != "$.at" ||
		issues[0].Type != "./schema#LatLng" || issues[0].Message != "the latitude is out of range" {
		t.Fatalf("CheckText: %+v", issues)
	}
	if issues := s.CheckText("Place", []byte(good)); len(issues) != 0 {
		t.Fatalf("CheckText of a good value: %+v", issues)
	}
}

func TestRuleBeforeCodec(t *testing.T) {
	seen := 0
	codec := schema.NewCodecFor("LatLng",
		func(v haus.Value) (haus.Value, error) { seen++; return v, nil },
		func(v haus.Value) (haus.Value, error) { return v, nil })
	s := mustSchema(t, geoRules, schema.WithCodec(codec))
	ll := mustType(t, s, "LatLng")
	_, err := ll.Parse([]byte(`LatLng(-91, 0)`))
	wantRejected(t, err, "$", "./schema#LatLng", "the latitude is out of range")
	if seen != 0 {
		t.Fatal("the codec ran on a value the rule rejects")
	}
	if _, err := ll.Parse([]byte(`LatLng(-90, 180)`)); err != nil || seen != 1 {
		t.Fatalf("err %v, codec ran %d times", err, seen)
	}
}

func TestRuleInImportedFile(t *testing.T) {
	sources, err := schema.NewSources("app.schema.haus", map[string][]byte{
		"app.schema.haus": []byte(`import ./geo (LatLng)
type Trip = { from: LatLng, to: LatLng }`),
		"geo.schema.haus": []byte(geoRules),
	})
	if err != nil {
		t.Fatal(err)
	}
	s, err := schema.Compile(sources)
	if err != nil {
		t.Fatal(err)
	}
	_, err = mustType(t, s, "Trip").Parse([]byte(`{ from: LatLng(0, 0), to: LatLng(0, 181) }`))
	wantRejected(t, err, "$.to", "./geo#LatLng", "the longitude is out of range")
}

func TestRuleLoadErrors(t *testing.T) {
	for _, c := range []struct {
		text string
		code haus.ErrorCode
	}{
		{`type T = closed < T String > by "x" where T(s): s is "a"* "a"* ok T("a") bad T("b")`, haus.CodeRuleInvalid},
		{`type T = closed < T String > by "x" where T(s): s is "a"*256 ok T("a") bad T("b")`, ""},
		{`type T = closed < T String > by "x" where T(s): s is "a" ok T("a")`, haus.CodeRuleInvalid},
		{`type T = closed < T String > by "x" ok T("a") bad T("b")`, haus.CodeRuleInvalid},
		{`type T = closed < T String > where T(s): s is "a" ok T("a") bad T("b")`, haus.CodeSchemaSyntax},
		{`fn f() = 1
type T = closed < T String >`, haus.CodeRuleInvalid},
		{`type T = closed < T String > by "x" where T(s): s is "a" bad T("b") ok T("a`, haus.CodeUnterminatedString},
		{`type T = closed < T String > by "x" where T(s): s is "a"*9999999999999999999..9999999999999999998 ok T("a") bad T("b")`, haus.CodeRuleInvalid},
		{`type T = closed < T String > by "x" where T(s): s is "a"*9..10000000000000000000 ok T("a") bad T("b")`, haus.CodeSchemaTooLarge},
		{`type T in = closed < T String >`, haus.CodeSchemaSyntax},
	} {
		_, err := schema.Parse([]byte(c.text))
		if codeOf(err) != c.code {
			t.Errorf("%s: got %v, want %s", c.text, err, c.code)
		}
	}
}

// TestEmptyReadingsAreBounded: ({c1: ""} | "") … ({c31: ""} | "") "a" has
// 2^31 readings of its empty prefix, each a different tag sequence; Go kept
// every one while building the automaton (exponential: ~45 minutes at 31).
// Two are already the ambiguity (§5.5): it is rejected at once.
func TestEmptyReadingsAreBounded(t *testing.T) {
	var parts []string
	for i := 1; i <= 31; i++ {
		parts = append(parts, `({c`+strconv.Itoa(i)+`: ""} | "")`)
	}
	text := `type T = closed < T String > by "x" where T(s): s is ` + strings.Join(parts, " ") + ` "a" ok T("a") bad T("b")`
	start := time.Now()
	_, err := schema.Parse([]byte(text))
	var e *haus.Error
	if !errors.As(err, &e) || e.Code != haus.CodeRuleInvalid {
		t.Errorf("got %v, want rule-invalid", err)
	}
	if d := time.Since(start); d > 2*time.Second {
		t.Errorf("took %v", d)
	}
}

// TestRuleKindsOnce loads the chain of clean-rooms [36] (spec/rules.md §6.4):
// each f_i calls f_(i-1) with its nine arguments, of three kinds, reordered
// two ways. Checked once per combination of argument kinds, that took
// exponential time; with the kinds fixed at a function's first call, the
// second call of f1 is a kind error, found at once.
func TestRuleKindsOnce(t *testing.T) {
	params := make([]string, 9)
	for i := range params {
		params[i] = "a" + strconv.Itoa(i+1)
	}
	list := func(ps ...string) string { return strings.Join(ps, ", ") }
	swapped := list(append([]string{params[1], params[0]}, params[2:]...)...)
	rotated := list(append(append([]string{}, params[1:]...), params[0])...)
	var b strings.Builder
	b.WriteString("fn f1(" + list(params...) + ") = 1 > 0\n")
	for i := 2; i <= 40; i++ {
		g := "f" + strconv.Itoa(i-1)
		b.WriteString("fn f" + strconv.Itoa(i) + "(" + list(params...) + ") = " + g + "(" + swapped + ") and " + g + "(" + rotated + ")\n")
	}
	b.WriteString("type T = closed < T String Float64 >\n  by \"test\"\n" +
		"  where T(s, x): f40(s, len(s), x, s, len(s), x, s, len(s), x)\n  ok T(\"a\", 1.0)\n  bad T(\"\", 1.0)\n")
	start := time.Now()
	_, err := schema.Parse([]byte(b.String()))
	if took := time.Since(start); took > 500*time.Millisecond {
		t.Errorf("took %v", took)
	}
	var e *haus.Error
	if !errors.As(err, &e) || e.Code != haus.CodeRuleInvalid {
		t.Fatalf("got %v, want rule-invalid", err)
	}
}

// TestRuleDeepText reads rule text nested deeper than 128 levels as written
// (spec/rules.md §7.6), however deep, without reading it by recursion to its
// end.
func TestRuleDeepText(t *testing.T) {
	old := debug.SetMaxStack(16 << 20)
	defer debug.SetMaxStack(old)
	nest := func(n int, open, inner, closing string) string {
		return strings.Repeat(open, n) + inner + strings.Repeat(closing, n)
	}
	captures := func(n int) string {
		var b strings.Builder
		for i := range n {
			b.WriteString("{x" + strconv.Itoa(i) + ": ")
		}
		return b.String() + `"a"` + strings.Repeat("}", n)
	}
	for _, n := range []int{129, 2000, 40_000} { // under 1 MiB of text
		for _, rule := range []string{
			`where T(s): len(s) > ` + nest(n, "(", "1", ")"),
			`where T(s): ` + nest(n, "not ", "len(s) > 1", ""),
			`where T(s): len(s) > ` + nest(n, "-", "len(s)", ""),
			`where T(s): len(s) > ` + nest(n, "f(", "1", ")"),
			`where T(s): len(s) > ` + nest(n, "len(", "s", ")"),
			`where T(s): ` + nest(n, "if 1 > 0 then ", "1 > 0", " else 1 > 0"),
			`where T(s): s is ` + nest(n, "(", `"a"`, ")"),
			`where T(s): s is ` + captures(n),
			`where tag is ` + nest(n, "(", `"A"`, ")"),
			`where ` + nest(n+1, "A(", "s", ")") + `: len(s) > 1`,
		} {
			text := "fn f(x) = x\ntype T = closed < T String >\n  by \"t\"\n  " + rule + "\n  ok T(\"a\")\n  bad T(\"b\")\n"
			done := make(chan error)
			go func() {
				_, err := schema.Parse([]byte(text))
				done <- err
			}()
			err := <-done
			var e *haus.Error
			ok := errors.As(err, &e) && e.Code == haus.CodeRuleTooLarge
			if !ok {
				t.Errorf("%d levels: %.60s…: got %v", n, rule, err)
			}
		}
	}
}

// TestRuleChain reads and evaluates an operator chain of the most operations
// a clause may have (§7.4), and reads a longer one, too large, without
// recursing per operator.
func TestRuleChain(t *testing.T) {
	chain := func(terms int) string {
		return "type T = closed < T String >\n  by \"t\"\n  where T(s): len(s)" + strings.Repeat(" + -1", terms) +
			" > 0 otherwise \"m\"\n  ok T(\"a\")\n  bad T(\"b\")\n"
	}
	s := mustSchema(t, chain(94))
	ty := mustType(t, s, "T")
	if _, err := ty.Parse([]byte(`T("` + strings.Repeat("a", 95) + `")`)); err != nil {
		t.Fatal(err)
	}
	_, err := ty.Parse([]byte(`T("` + strings.Repeat("a", 94) + `")`))
	wantRejected(t, err, "$", "./schema#T", "m")
	_, err = schema.Parse([]byte(chain(20_000)))
	var e *haus.Error
	if !errors.As(err, &e) || e.Code != haus.CodeRuleTooLarge {
		t.Fatalf("got %v, want rule-too-large", err)
	}
}

// TestRuleEmptyAlternative: of an alternative, only the captures of the part
// that read the empty text took part.
func TestRuleEmptyAlternative(t *testing.T) {
	s := mustSchema(t, `type T = closed < T String >
  by "a test"
  where T(s):
    s is {a: "ab"} | {b: {c: ""}},
    has(b) and not has(a) otherwise "a took part"
  ok  T("")
  bad T("ab")
`)
	ty := mustType(t, s, "T")
	if _, err := ty.Parse([]byte(`T("")`)); err != nil {
		t.Error(err)
	}
	_, err := ty.Parse([]byte(`T("ab")`))
	wantRejected(t, err, "$", "./schema#T", "a took part")
}
