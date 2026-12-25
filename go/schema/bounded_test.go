package schema_test

import (
	"fmt"
	"slices"
	"strings"
	"testing"

	haus "github.com/betalyra/haus-fmt/go"
	"github.com/betalyra/haus-fmt/go/schema"
)

// Checking and decoding take linear time whatever the schema (spec §15,
// "The cost of decoding"), and what they report is bounded (§9).

// aliases is a chain of n names for the type the last one is.
func aliases(n int, first, last string) string {
	var b strings.Builder
	for i := range n {
		fmt.Fprintf(&b, "type %s%d = %s%d\n", first, i, first, i+1)
	}
	fmt.Fprintf(&b, "type %s%d = %s\n", first, n, last)
	return b.String()
}

func TestDecodingIsLinearInTheSchema(t *testing.T) {
	if testing.Short() {
		t.Skip("timing")
	}
	// The same data with schemas of n names, fields or Secrets: the time for
	// a schema may not grow with n.
	texts := func(item string) string { return "[" + strings.Repeat(item+", ", 20_000) + "]" }
	for _, c := range []struct {
		name   string
		n      int
		schema func(n int) string
		data   string
	}{
		{"names", 2_000, func(n int) string { return aliases(n, "A", "String") + "type Root = Array A0" }, texts(`"a"`)},
		{"names of a rule", 2_000, func(n int) string {
			return aliases(n, "A", "Short") + "type Short = closed < S String >\n  by \"a short text\"\n  where S(s):\n    len(s) < 9\n  ok S(\"a\")\n  bad S(\"123456789\")\ntype Root = Array A0"
		}, texts(`S("a")`)},
		{"optional fields", 5_000, func(n int) string {
			var b strings.Builder
			b.WriteString("type Root = Array {\n")
			for i := range n {
				fmt.Fprintf(&b, "  f%d?: Int,\n", i)
			}
			return b.String() + "}"
		}, texts(`{}`)},
	} {
		t.Run(c.name, func(t *testing.T) {
			v := mustParse(t, c.data)
			for how, run := range map[string]func(ty schema.Type, s *schema.Schema) func(){
				"decode": func(ty schema.Type, _ *schema.Schema) func() {
					return func() { must(t, ty, v) }
				},
				"check": func(_ schema.Type, s *schema.Schema) func() {
					return func() {
						if is := s.Check("Root", []haus.Value{v}); len(is) > 0 {
							t.Fatal(is[0])
						}
					}
				},
			} {
				var took [2]float64
				for i, n := range []int{10, c.n} {
					s := mustSchema(t, c.schema(n))
					took[i] = float64(fastest(run(mustType(t, s, "Root"), s)))
				}
				if took[1] > 3*took[0] {
					t.Errorf("%s: %.1f times as long with %d", how, took[1]/took[0], c.n)
				}
			}
		})
	}
}

func must(t *testing.T, ty schema.Type, v haus.Value) {
	if _, err := ty.Decode(v); err != nil {
		t.Fatal(err)
	}
}

// A rule at every level of nesting sees the value decoded there, which a
// check works out once: not again for each level around it.
func TestCheckOfNestedRulesIsLinear(t *testing.T) {
	if testing.Short() {
		t.Skip("timing")
	}
	const src = "type T = closed < T (Array T) (Array Float64) >\n  by \"few parts\"\n  where T(a, b):\n    len(a) < 9\n  ok T([], [])\n  bad T([T([],[]),T([],[]),T([],[]),T([],[]),T([],[]),T([],[]),T([],[]),T([],[]),T([],[])], [])"
	s := mustSchema(t, src)
	nested := func(depth int) haus.Value {
		return mustParse(t, strings.Repeat("T([", depth)+"T([], ["+strings.Repeat("1.50, ", 20_000)+"])"+strings.Repeat("], [])", depth))
	}
	run := func(v haus.Value) func() {
		return func() {
			if is := s.Check("T", []haus.Value{v}); len(is) > 0 {
				t.Fatal(is[0])
			}
		}
	}
	flat, deep := fastest(run(nested(1))), fastest(run(nested(100)))
	if deep > 4*flat {
		t.Errorf("%v at a depth of 100, %v at 1", deep, flat)
	}
}

// The dearest values that a schema allows are within the steps that the meter
// allows (spec §15): the most Secrets around a value, and a rule that reads
// every character as often as it may.
func TestDearestValuesAreWithinTheMeter(t *testing.T) {
	src := aliases(127, "S", "String")
	src = strings.ReplaceAll(src, " = S", " = Secret S") // 128 around the string
	src += `chars c = "a" | "b"
type T = closed < T String >
  by "a text with an a before its last 30 characters"
  where T(s): s is c* "a" c*30
  ok T("` + strings.Repeat("a", 31) + `")
  bad T("")
type Root = Array { s: S0, t: Secret T, d?: Secret Date }`
	s := mustSchema(t, "import std/time (Date)\n"+src)
	root := mustType(t, s, "Root")
	for _, n := range []int{1, 300} {
		text := strings.Repeat("a", max(n, 31))
		item := `{ s: "` + strings.Repeat("x", n) + `", t: T("` + text + `"), d: Date("2026-11-09") }, `
		v := mustParse(t, "["+strings.Repeat(item, 50)+"]")
		must(t, root, v)
		if is := s.Check("Root", []haus.Value{v}); len(is) > 0 {
			t.Error(is[0])
		}
		json, err := root.ToJSON(v, schema.RevealSecrets())
		if err != nil {
			t.Fatal(err)
		}
		if _, err := root.FromJSON(json); err != nil {
			t.Error(err)
		}
	}
}

// Past the caps nothing is made for an issue, and a message is of a bounded
// size, whatever the names and the data (spec §9, item 2).
func TestIssuesAreBounded(t *testing.T) {
	long := strings.Repeat("k", 10_000)
	s := mustSchema(t, "type Root = Array { "+long+": closed < "+strings.ToUpper(long)+" { "+long+": Int } >, price?: Int }\ntype M = Map (Map Int)")
	data := func(item string, n int) haus.Value { return mustParse(t, "["+strings.Repeat(item+", ", n)+"]") }
	for _, item := range []string{
		"{ " + long + "x: 1 }", "{ " + long + ": " + strings.ToUpper(long) + " }", "{ " + long + ": A" + long + " }",
		"{ " + long + ": \"" + long + "\" }", "{ prise: 1 }", "{}",
	} {
		r := s.CheckValues("Root", []haus.Value{data(item, 300)}, schema.CheckOptions{})
		if !r.Stopped || len(r.Issues) > schema.MaxIssues+schema.MaxHints {
			t.Errorf("%.20s…: %d issues, stopped %v", item, len(r.Issues), r.Stopped)
		}
		for _, is := range r.Issues {
			if n := len(is.String()) + len(is.Fix) + len(is.Path); n > 2_000 {
				t.Errorf("%.20s…: an issue of %d bytes: %.300s", item, n, is)
				break
			}
		}
	}
	// The path of the one error of a decode is whole, and cut in its text.
	nested := mustParse(t, "{ "+long+": { \"a b\": \"x\" } }")
	_, err := mustType(t, s, "M").Decode(nested)
	if _, path := codeAndPath(err); path != "$."+long+`["a b"]` {
		t.Errorf("path %.60s…", path)
	}
	want := `$["` + long[:39] + `…"]["a b"]`
	if !strings.HasPrefix(err.Error(), want+": ") {
		t.Errorf("error %.200s", err)
	}
	if is := s.Check("M", []haus.Value{nested}); len(is) != 1 || is[0].Path != want {
		t.Errorf("issues %v", is)
	}
}

// Many secrets deep in a value: what a decoded value keeps of them is linear
// in the value, and it hides each, read from haus or from JSON.
func TestSecretsAreHiddenWhereverTheyAre(t *testing.T) {
	s := mustSchema(t, `
type S = Secret String
type R e a = Result e a
type Root = {
  a: Maybe S,
  b: Maybe (Maybe S),
  c: < One S | Two Int S | Rec { x: Int, y: S } | Named N >,
  d: Array < One S | Two Int S | Rec { x: Int, y: S } | Named N >,
  e: R S (Array S),
  f: Map (Secret (Secret Int)),
}
type N = { old?: Int, y: S }
`)
	root := mustType(t, s, "Root")
	v := mustParse(t, `{
  a: Some("sk1"), b: Some(Some("sk2")), c: Two(1, "sk3"),
  d: [One("sk4"), Rec { more: 1, y: "sk5", x: 2 }, Named { more: 1, y: "sk6" }],
  e: Ok(["sk7", "sk8"]), f: { "a b": 9, c: 10 },
}`)
	const want = `{a:Some(<redacted>),b:Some(Some(<redacted>)),c:Two(1,<redacted>),` +
		`d:[One(<redacted>),Rec{y:<redacted>,x:2},Named{y:<redacted>}],e:Ok([<redacted>,<redacted>]),f:{"a b":<redacted>,c:<redacted>}}`
	places := []string{"$.a[0]", "$.b[0][0]", "$.c[1]", "$.d[0][0]", "$.d[1].y", "$.d[2].y", "$.e[0][0]", "$.e[0][1]", `$.f["a b"]`, "$.f.c"}
	json, err := root.ToJSON(v, schema.RevealSecrets())
	if err != nil {
		t.Fatal(err)
	}
	fromHaus, err1 := root.Decode(v)
	fromJSON, err2 := root.FromJSON(json)
	if err1 != nil || err2 != nil {
		t.Fatal(err1, err2)
	}
	for how, d := range map[string]schema.Decoded{"haus": fromHaus, "JSON": fromJSON} {
		if d.String() != want {
			t.Errorf("from %s: %s", how, d)
		}
		if got := d.Secrets(); !slices.Equal(got, places) {
			t.Errorf("from %s: secrets at %v", how, got)
		}
	}
	// What decoding allocates for a secret doesn't grow with its depth.
	perSecret := func(depth int) float64 {
		types := "type Root = " + "T0\n"
		for i := range depth - 1 {
			types += fmt.Sprintf("type T%d = Array T%d\n", i, i+1)
		}
		types += fmt.Sprintf("type T%d = Array (Secret Int)", depth-1)
		ty := mustType(t, mustSchema(t, types), "Root")
		v := mustParse(t, strings.Repeat("[", depth)+strings.Repeat("1,", 20_000)+strings.Repeat("]", depth))
		return float64(testing.Benchmark(func(b *testing.B) {
			for b.Loop() {
				must(t, ty, v)
			}
		}).AllocedBytesPerOp())
	}
	if flat, deep := perSecret(1), perSecret(200); deep > 2*flat {
		t.Errorf("%.0f bytes at a depth of 200, %.0f at 1", deep, flat)
	}
}

// The warnings of an imported file are those of its File (spec §14: a
// spread that drops a rule is pointed out for the whole schema).
func TestWarningsOfEveryFile(t *testing.T) {
	const code = "type Code = closed < Code String >\n  by \"a code\"\n  where Code(s):\n    len(s) == 3\n  ok Code(\"abc\")\n  bad Code(\"\")\n"
	sources, err := schema.NewSources("main.schema.haus", map[string][]byte{
		"main.schema.haus":         []byte("import ./shared/other (Both)\n@new\ntype Root = Both"),
		"shared/other.schema.haus": []byte(code + "type Both = closed < ...Code | None >"),
	})
	if err != nil {
		t.Fatal(err)
	}
	s, err := schema.Compile(sources)
	if err != nil {
		t.Fatal(err)
	}
	files := s.Files()
	if len(files) != 2 || files[0].ID != "./main" || files[1].ID != "./shared/other" {
		t.Fatalf("files %v", files)
	}
	if w := s.Warnings(); len(w) != 1 || w[0].Code != haus.CodeUnknownAttribute || len(files[0].Warnings) != 1 {
		t.Errorf("of the entry file: %v, %v", w, files[0].Warnings)
	}
	if w := files[1].Warnings; len(w) != 1 || w[0].Code != haus.CodeSpreadDropsRule || w[0].Line != 7 || w[0].File != "shared/other.schema.haus" {
		t.Errorf("of the imported file: %v", w)
	}
}
