package schema_test

import (
	"errors"
	"fmt"
	"os"
	"runtime/debug"
	"slices"
	"strings"
	"testing"
	"time"

	haus "github.com/betalyra/haus-fmt/go"
	"github.com/betalyra/haus-fmt/go/schema"
)

// The load cost of a schema (spec §14, "The load cost"; spec/rules.md §7):
// 32 for each entry and P × (P + R) for each use of a pattern, one budget of
// 2^24 for every file but the standard modules.

const budgetEntries = 1 << 19

// costing is a named pattern without positions that costs entries entries: a
// character and an option have one node each, `""*n` 1 + n.
func costing(name string, entries int) string {
	return fmt.Sprintf("pattern %s = \"\"*%d\n", name, entries-1)
}

func codeOf(err error) haus.ErrorCode {
	var he *haus.Error
	if errors.As(err, &he) {
		return he.Code
	}
	return ""
}

func compileFiles(t *testing.T, files map[string]string) error {
	t.Helper()
	texts := map[string][]byte{}
	for name, text := range files {
		texts[name] = []byte(text)
	}
	sources, err := schema.NewSources("a.schema.haus", texts)
	if err != nil {
		t.Fatal(err)
	}
	_, err = schema.Compile(sources)
	return err
}

func TestLoadCostIsPerSchema(t *testing.T) {
	compile := func(a, b int) error {
		return compileFiles(t, map[string]string{
			"a.schema.haus": "import ./b (B)\ntype A = B\n" + costing("p", a-1),
			"b.schema.haus": "type B = Int\n" + costing("p", b-1),
		})
	}
	// Each file alone is far below the budget; together they fill it.
	if err := compile(budgetEntries/2, budgetEntries/2); err != nil {
		t.Fatalf("at the budget: %v", err)
	}
	if err := compile(budgetEntries/2, budgetEntries/2+1); codeOf(err) != haus.CodeSchemaTooLarge {
		t.Fatalf("one over the budget, two files: %v", err)
	}
}

func TestStandardModulesCostNothing(t *testing.T) {
	const imports = "import std/time (Date)\nimport std/uuid (Uuid)\n"
	const types = "type A = { d: Date, u: Uuid }\n" // 5 entries
	for _, over := range []int{0, 1} {
		_, err := schema.Parse([]byte(imports + types + costing("p", budgetEntries-5+over)))
		if want := map[int]haus.ErrorCode{0: "", 1: haus.CodeSchemaTooLarge}[over]; codeOf(err) != want {
			t.Errorf("%d over the budget: got %v, want %q", over, err, want)
		}
	}
}

func TestCompileReport(t *testing.T) {
	src, err := os.ReadFile("../../spec/std/uuid.schema.haus")
	if err != nil {
		t.Fatal(err)
	}
	want := []string{
		"argument ./schema#Uuid Uuid $[0] 2",
		"cost 5408 52 3744",
		"type ./schema#Uuid 3 1",
		"use ./schema#Uuid 0 46 36 68 1",
	}
	if got := mustSchema(t, string(src)).CompileReport(); !slices.Equal(got, want) {
		t.Errorf("got %q", got)
	}
}

// numbered is text for each i below n, one after the other.
func numbered(n int, text func(i int) string) string {
	var b strings.Builder
	for i := range n {
		b.WriteString(text(i))
	}
	return b.String()
}

func listed(n int, text func(i int) string) string {
	return strings.TrimSuffix(numbered(n, func(i int) string { return text(i) + ", " }), ", ")
}

// TestHostileSchemas loads schemas whose text stands for much more, or whose
// parts refer to one another in long chains, on goroutines whose stacks may
// not grow past 2 MiB: each takes time in proportion to its text and its load
// cost, and none follows references on the call stack (spec §14, "The work
// of loading").
func TestHostileSchemas(t *testing.T) {
	old := debug.SetMaxStack(2 << 20)
	defer debug.SetMaxStack(old)
	const n = 20_000
	on := func(conds string) string {
		return "type T = closed < T String >\n by \"x\"\n where T(s): " + conds + "\n ok T(\"\")\n bad T(\"\")\n"
	}
	cases := []struct {
		name, text string
		code       haus.ErrorCode
	}{
		{"aliases", "type A0 = Int\n" + numbered(n, func(i int) string { return fmt.Sprintf("type A%d = A%d\n", i+1, i) }), ""},
		{"aliases, the first used first", numbered(n, func(i int) string { return fmt.Sprintf("type A%d = A%d\n", i, i+1) }) +
			fmt.Sprintf("type A%d = Int\n", n), ""},
		{"records in records", "type N0 = Int\n" + numbered(n, func(i int) string { return fmt.Sprintf("type N%d = { x: N%d }\n", i+1, i) }), ""},
		{"a ring of records", numbered(n, func(i int) string { return fmt.Sprintf("type N%d = { x: N%d }\n", i, (i+1)%n) }), ""},
		{"Maybe in Maybe", "type M0 = Maybe Int\n" + numbered(n, func(i int) string { return fmt.Sprintf("type M%d = Maybe M%d\n", i+1, i) }), ""},
		{"two spreads at each level", "type R0 = { x: Int }\n" + numbered(n, func(i int) string {
			return fmt.Sprintf("type R%d = { a: { ...R%d }, b: { ...R%d } }\n", i+1, i, i)
		}), ""},
		{"instances that double as written out", "type P a b = { x: a, y: b }\ntype F0 a = { z: a }\n" + numbered(n, func(i int) string {
			return fmt.Sprintf("type F%d a = F%d (P a a)\n", i+1, i)
		}) + fmt.Sprintf("type Root = F%d Int\n", n), ""},
		{"growing spreads at the budget", "type R0 = { f0: Int }\n" + numbered(1020, func(i int) string {
			return fmt.Sprintf("type R%d = { ...R%d, f%d: Int }\n", i+1, i, i+1)
		}), ""},
		{"growing spreads over it", "type R0 = { f0: Int }\n" + numbered(1021, func(i int) string {
			return fmt.Sprintf("type R%d = { ...R%d, f%d: Int }\n", i+1, i, i+1)
		}), haus.CodeSchemaTooLarge},
		{"many fields and spreads of one record", numbered(n, func(i int) string { return fmt.Sprintf("type S%d = { s%d: Int }\n", i, i) }) +
			"type R = { " + listed(n, func(i int) string { return fmt.Sprintf("...S%d, f%d: Int", i, i) }) + " }", ""},
		{"a long name copied", "type R0 = { \"" + strings.Repeat("k", 500_000) + "\": Int }\n" +
			numbered(n, func(i int) string { return fmt.Sprintf("type S%d = { ...R0 }\n", i) }), ""},
		{"functions", "fn f0(x) = x\n" + numbered(n, func(i int) string { return fmt.Sprintf("fn f%d(x) = f%d(x)\n", i+1, i) }) +
			on(fmt.Sprintf("f%d(len(s)) > 0", n)), ""},
		{"functions that call twice", "fn f0(x) = x mod 2\n" + numbered(n, func(i int) string {
			return fmt.Sprintf("fn f%d(x) = (f%d(x) + f%d(x)) mod 2\n", i+1, i, i)
		}) + on(fmt.Sprintf("f%d(len(s)) > 0", n)), haus.CodeRuleTooLarge},
		{"functions and conditions", numbered(n, func(i int) string { return fmt.Sprintf("fn f%d(x) = x + %d\n", i, i) }) +
			on(listed(n, func(i int) string { return fmt.Sprintf("f%d(1) > 0", i) })), haus.CodeRuleTooLarge},
		{"named patterns", "pattern p0 = \"a\"\n" + numbered(n, func(i int) string { return fmt.Sprintf("pattern p%d = p%d\n", i+1, i) }) +
			on(fmt.Sprintf("s is p%d", n)), ""},
		{"captures and conditions", "pattern p = " + numbered(n, func(i int) string { return fmt.Sprintf("{c%d: \"\"} ", i) }) + "where " +
			listed(n, func(i int) string { return fmt.Sprintf("len(c%d) == 0", i) }), ""},
		{"is conditions with a length", on(listed(n, func(i int) string { return fmt.Sprintf("s is {c%d: lower}, len(s) <= %d", i, i) })),
			haus.CodeRuleTooLarge},
		{"one condition many times", on(listed(n, func(int) string { return "len(s) > 0" })), ""},
		{"names of a binder", "type T = closed < T" + strings.Repeat(" Int8", n) + " >\n by \"x\"\n where T(" +
			listed(n, func(i int) string { return fmt.Sprintf("n%d", i) }) + "): n0 > 0\n ok T(" + listed(n, func(int) string { return "1" }) +
			")\n bad T(" + listed(n, func(int) string { return "0" }) + ")", ""},
		{"clauses", "type T = < " + numbered(n, func(i int) string { return fmt.Sprintf("| C%d Int8 ", i) }) + ">\n by \"x\"\n" +
			numbered(n, func(i int) string { return fmt.Sprintf(" where C%d(n): n > %d\n", i, i%100) }) + " ok C0(1)\n bad C1(1)\n", ""},
	}
	for _, c := range cases {
		start := time.Now()
		done := make(chan error)
		go func() {
			_, err := schema.Parse([]byte(c.text))
			done <- err
		}()
		if err := <-done; codeOf(err) != c.code {
			t.Errorf("%s: got %.300v, want %q", c.name, err, c.code)
		}
		// Timed in the plain run only: -short is CI's -race run, several times slower.
		if took := time.Since(start); !testing.Short() && took > 2*time.Second {
			t.Errorf("%s: took %v", c.name, took)
		}
	}
}

// Patterns near the budget whose automata are the most work: loading takes
// O(N + P² + P × R) row operations (spec/rules.md §9.6), so each loads in
// about a second.

const base = 0x20000 // CJK Extension B: one code point per position

func lit(c int) string { return `"` + string(rune(c)) + `"` }

func ruled(name, pat string) string {
	return fmt.Sprintf("type %s = closed < %s String >\n  by \"p\"\n  where %s(s): s is %s\n  ok %s(\"!\")\n  bad %s(\"x\")\n",
		name, name, name, pat, name, name)
}

// grid is (A1 | … | Ak)* "!" tail | (B1 | … | Bk)* "?": A_i row i of a k × k
// block of code points (one run), B_j column j (k runs). Every A_i meets
// every B_j.
func grid(k int, tail string) string {
	var defs, as, bs []string
	for i := range k {
		lo := base + i*k
		defs = append(defs, fmt.Sprintf("chars a%d = %s..%s", i, lit(lo), lit(lo+k-1)))
		as = append(as, fmt.Sprintf("a%d", i))
	}
	for j := range k {
		var items []string
		for i := range k {
			items = append(items, lit(base+i*k+j))
		}
		defs = append(defs, fmt.Sprintf("chars b%d = %s", j, strings.Join(items, " | ")))
		bs = append(bs, fmt.Sprintf("b%d", j))
	}
	pat := "(" + strings.Join(as, " | ") + `)* "!"` + tail + " | (" + strings.Join(bs, " | ") + `)* "?"`
	return strings.Join(defs, "\n") + "\n\npattern p = " + pat + "\n"
}

// tries is sig* TX ("e" F_m)_m | sig* TY ("e" G_m)_m over a b c d: TX a
// binary trie of depth l over the first bit, TY over the second, so every
// leaf of TX meets every leaf of TY; each leaf leads to k positions.
func tries(l, k int) string {
	var trie func(d int, z, o string) string
	trie = func(d int, z, o string) string {
		if d == 1 {
			return "(" + z + " | " + o + ")"
		}
		sub := trie(d-1, z, o)
		return "(" + z + " " + sub + " | " + o + " " + sub + ")"
	}
	tail := func(from int) string {
		var items []string
		for m := range k {
			items = append(items, `"e" `+lit(from+m))
		}
		return "(" + strings.Join(items, " | ") + ")"
	}
	pat := "sig* " + trie(l, "z1", "o1") + " " + tail(base) + " | sig* " + trie(l, "z2", "o2") + " " + tail(base+k)
	return `chars sig = "a".."d"` + "\n" + `chars z1 = "a".."b"` + "\n" + `chars o1 = "c".."d"` + "\n" +
		`chars z2 = "a" | "c"` + "\n" + `chars o2 = "b" | "d"` + "\n\npattern p = " + pat + "\n"
}

func alternatives(n int) string {
	var items []string
	for i := range n {
		items = append(items, lit(base+i))
	}
	return "(" + strings.Join(items, " | ") + ")"
}

func TestAnalysisFamiliesLoadFast(t *testing.T) {
	nested := alternatives(1024)
	for range 127 {
		nested = "(" + nested + ")*"
	}
	empties := strings.TrimSpace(strings.Repeat(`"" `, 62000))
	definition := func(pattern string) string { return "pattern p = " + pattern + "\n" }
	var lean []string
	for i := 1; i <= 31; i++ {
		lean = append(lean, fmt.Sprintf(`({c%d: ""} | "")`, i))
	}
	cases := []struct {
		name, text string
		code       haus.ErrorCode
	}{
		{"grid(120)", grid(120, ""), ""},
		{"grid(120), ambiguous two levels down", grid(120, ` "!" ("z" | "z")`), haus.CodeRuleInvalid},
		{"tries(7, 128)", tries(7, 128), ""},
		{"nested stars", definition(nested), ""},
		{"many \"\" after 1024 last positions", definition(alternatives(1024) + " " + empties), ""},
		{"many \"\" before 1024 first positions", definition(empties + " " + alternatives(1024)), ""},
		{"2880 positions", definition(alternatives(2880) + "*"), ""},
		{"every pair of positions", "chars c = \"a\" | \"b\"\npattern p = c* \"a\" c*1800\n", ""},
		{"empty readings", ruled("T", strings.Join(lean, " ")+` "a"`), haus.CodeRuleInvalid},
	}
	for _, c := range cases {
		start := time.Now()
		_, err := schema.Parse([]byte(c.text))
		took := time.Since(start)
		if codeOf(err) != c.code {
			t.Errorf("%s: got %v, want %q", c.name, err, c.code)
		}
		// Timed in the plain run only: -short is CI's -race run, several times slower.
		if !testing.Short() && took > 3*time.Second {
			t.Errorf("%s: took %v", c.name, took)
		}
		t.Logf("%s: %v", c.name, took)
	}
}

// What is written and has no effect costs its text at most, and no more for
// each type that uses it.
func TestWhatHasNoEffectCostsItsText(t *testing.T) {
	parse := func(text string) func() {
		return func() {
			if _, err := schema.Parse([]byte(text)); err != nil {
				t.Fatal(err)
			}
		}
	}
	for _, x := range []struct{ empty, open, spread, end string }{{"{}", "{ ", "...E, ", "}"}, {"< >", "< ", "| ...E ", ">"}} {
		assertLinear(t, 3_000, func(n int) func() {
			var types strings.Builder
			for i := range n {
				fmt.Fprintf(&types, "type A%d = {}\ntype B%d = T A%d\n", i, i, i)
			}
			return parse("type E = " + x.empty + "\ntype T a = " + x.open + strings.Repeat(x.spread, 5*n) + x.end + "\n" + types.String())
		})
	}
	rule := func(head, conditions string) string {
		return head + "type T = closed < T String > by \"t\" where T(s): " + conditions + " ok T(\"x\") bad T(\"y\")"
	}
	const big = "pattern big = (\"a\"*255)*4\n"
	parse(rule(big, `s is {c: "x"} big*0 (big "y")*0`))()
	// Over the budget: refused before it is built.
	for _, pattern := range []string{`("a"*0..99999999999)*0`, `(""*99999999999999999999)*0`, strings.Repeat(" big*0", 100_000)} {
		_, err := schema.Parse([]byte(rule(big, `s is "x" `+pattern)))
		if codeOf(err) != haus.CodeSchemaTooLarge {
			t.Errorf("%.30s: %v, not schema-too-large", pattern, err)
		}
	}
}

// TestTooLargeMessages: what is too large, how much it takes and the limit.
func TestTooLargeMessages(t *testing.T) {
	rule := func(cond string) string {
		return "chars c = \"a\" | \"b\"\ntype T = closed < T String >\n  by \"t\"\n  where T(s): " + cond + "\n  ok T(\"a\")\n  bad T(\"\")\n"
	}
	tagRule := func(pattern string) string {
		return "chars c = \"A\" | \"B\"\ntype T = < A | B >\n  by \"t\"\n  where tag is " + pattern + "\n  ok A\n  bad B\n"
	}
	reads := func(n int) string { return strings.Repeat("s is \"a\", ", n-1) + "s is \"a\"" }
	nested := "type O = closed < O I >\n  by \"o\"\n  where O(I(s)): " + reads(17) + "\n  ok O(I(\"a\"))\n  bad O(I(\"b\"))\n" +
		"type I = closed < I String >\n  by \"i\"\n  where I(s): " + reads(16) + "\n  ok I(\"a\")\n  bad I(\"b\")\n"
	chain := "type R0 = { f0: Int }\n"
	for i := 1; i <= 1021; i++ {
		chain += fmt.Sprintf("type R%d = { ...R%d, f%d: Int }\n", i, i-1, i)
	}
	// A type once, its rule and its instances added; a long name cut; equal
	// ones in the order they are loaded.
	dear := func(small string) string {
		return "type G a = { x: a }\ntype T = closed < T String (G Int) (G String) >\n  by \"t\"\n" +
			"  where T(s, _, _): s is digit*1000\n  ok T(\"1\", { x: 1 }, { x: \"\" })\n  bad T(\"\", { x: 1 }, { x: \"\" })\n" +
			"pattern " + strings.Repeat("q", 60) + " = digit*2000\n" + small + "pattern z = digit*2000\n"
	}
	dearest := "The dearest so far: " + strings.Repeat("q", 39) + "… (8,064,032), T (2,032,288)"
	for _, c := range []struct{ name, text, want string }{
		{"operations", rule("len(s)" + strings.Repeat(" + 1", 110) + " > 0"),
			"the clause of T takes 112 operations for one value, at most 96 (rules.md §7.4)"},
		{"operations that aren't all counted", rule("s is " + strings.Repeat("\"\" ", 3) + captures(97)),
			"the clause of T takes more than 96 operations for one value (rules.md §7.4)"},
		{"operations of a tag clause", tagRule(captures(39)),
			"the tag clause of T takes more than 32 operations for one value (rules.md §7.4)"},
		{"steps", rule("s is c* \"a\" c*31"),
			"the clause of T takes 66 steps for each character of an argument, at most 64 (rules.md §7.5)"},
		{"steps of a tag clause", tagRule("c* \"A\" c*31"),
			"the tag clause of T takes 66 steps for each character of the tag, at most 64 (rules.md §7.5)"},
		{"steps with a type inside", nested,
			"the clause of O and those of the types inside take 66 steps for each character of an argument, at most 64 (rules.md §7.5)"},
		{"one definition", "pattern p = digit*2889\n",
			"the schema costs too much to load: 16,785,122 with p, at most 16,777,216 (spec §14)"},
		{"a chain", chain, "the schema costs too much to load: 16,793,504 with R1021, at most 16,777,216 (spec §14). " +
			"The dearest so far: R1020 (32,736), R1019 (32,704), R1018 (32,672)"},
		{"a rule and instances", dear(""),
			"the schema costs too much to load: 18,160,640 with z, at most 16,777,216 (spec §14). " + dearest + ", G (288)"},
		{"equal costs", dear("pattern a = digit*10\npattern b = digit*10\n"),
			"the schema costs too much to load: 18,161,744 with z, at most 16,777,216 (spec §14). " + dearest + ", a (552)"},
	} {
		_, err := schema.Parse([]byte(c.text))
		var e *haus.Error
		if !errors.As(err, &e) || e.Message != c.want {
			t.Errorf("%s:\n got %v\nwant %s", c.name, err, c.want)
		}
	}
}

// captures is a pattern of n captures.
func captures(n int) string {
	var b strings.Builder
	for i := range n {
		fmt.Fprintf(&b, "{c%d: \"A\"} ", i)
	}
	return b.String()
}
