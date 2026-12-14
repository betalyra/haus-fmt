package schema_test

import (
	"errors"
	"fmt"
	"strings"
	"testing"
	"time"

	haus "github.com/betalyra/haus-fmt/go"
	"github.com/betalyra/haus-fmt/go/schema"
)

// The load cost of a schema (spec/rules.md §7.8): each use costs
// N + P × (P + R), and one budget of 2^24 is shared by every file a compile
// loads, the standard modules included.

const budget = 1 << 24

// fillers are patterns without positions whose costs add up to total: each
// `(""*255)*255 ""*253` costs its 65,536 nodes, `(""*255)*a ""*b` costs
// 3 + 256a + b (§7.2).
func fillers(total int) []string {
	var out []string
	for ; total >= 65536; total -= 65536 {
		out = append(out, `(""*255)*255 ""*253`)
	}
	switch {
	case total >= 3:
		out = append(out, fmt.Sprintf(`(""*255)*%d ""*%d`, (total-3)/256, (total-3)%256))
	case total > 0:
		for range total {
			out = append(out, `""`)
		}
	}
	return out
}

// costing is a type T with a rule whose uses cost total.
func costing(name string, total int) string {
	var conds []string
	for _, p := range fillers(total) {
		conds = append(conds, "s is "+p)
	}
	return fmt.Sprintf("type %s = closed < %s String >\n  by \"fill\"\n  where %s(s): %s\n  ok %s(\"\")\n  bad %s(\"b\")\n",
		name, name, name, strings.Join(conds, ", "), name, name)
}

func codeOf(err error) haus.ErrorCode {
	var he *haus.Error
	if errors.As(err, &he) {
		return he.Code
	}
	return ""
}

func TestLoadCostIsPerSchema(t *testing.T) {
	compile := func(a, b int) error {
		sources, err := schema.NewSources("a.schema.haus", map[string][]byte{
			"a.schema.haus": []byte("import ./b (B)\n\n" + costing("A", a)),
			"b.schema.haus": []byte(costing("B", b)),
		})
		if err != nil {
			t.Fatal(err)
		}
		_, err = schema.Compile(sources)
		return err
	}
	// Each file alone is far below the budget; together they fill it.
	if err := compile(budget/2, budget/2); err != nil {
		t.Fatalf("at the budget: %v", err)
	}
	if err := compile(budget/2, budget/2+1); codeOf(err) != haus.CodeRuleTooLarge {
		t.Fatalf("one over the budget, two files: %v", err)
	}
}

// TestLoadCostStdModuleAtItsImport: a standard module whose patterns pass
// the budget is reported at its import (spec/rules.md §7.8). Files load in
// import order: with ./b first, std/uuid's patterns (3790) come over by one,
// reported at a's import of std/uuid, at r's import of ./a; with ./a first,
// b's do, in b.
func TestLoadCostStdModuleAtItsImport(t *testing.T) {
	compile := func(order string, b int) error {
		sources, err := schema.NewSources("r.schema.haus", map[string][]byte{
			"r.schema.haus": []byte(order + "type R = { a: A, b: B }"),
			"a.schema.haus": []byte("import std/uuid (Uuid)\ntype A = { id: Uuid }"),
			"b.schema.haus": []byte(costing("B", b)),
		})
		if err != nil {
			t.Fatal(err)
		}
		_, err = schema.Compile(sources)
		return err
	}
	for order, at := range map[string]string{"import ./a (A)\nimport ./b (B)\n": "./b (", "import ./b (B)\nimport ./a (A)\n": "./a (1:1): std/uuid ("} {
		if err := compile(order, budget-3790); err != nil {
			t.Fatalf("at the budget: %v", err)
		}
		err := compile(order, budget-3789)
		var he *haus.Error
		if !errors.As(err, &he) || he.Code != haus.CodeRuleTooLarge || !strings.HasPrefix(he.Message, at) {
			t.Errorf("%q: %v, expected rule-too-large at %s", order, err, at)
		}
	}
}

// The families of the D2 revision's analysis (plans/security-round-2.md),
// each near the budget: loading takes O(N + P² + P × R) row operations
// (§9.6), so each loads in well under a second. The old pair search took
// seconds on grid(200) and tries(7, 128) (P⁴), the old edges on nested
// stars (P² per level) and on a sequence of many "" after many last
// positions (N × P).

const base = 0x20000 // CJK Extension B: one code point per position

func lit(c int) string { return `"` + string(rune(c)) + `"` }

func ruled(name, pat string) string {
	return fmt.Sprintf("type %s = closed < %s String >\n  by \"p\"\n  where %s(s): s is %s\n  ok %s(\"!\")\n  bad %s(\"x\")\n",
		name, name, name, pat, name, name)
}

// uses is n types, each with pat written inline: n uses.
func uses(n int, pat string) string {
	var b strings.Builder
	for i := range n {
		b.WriteString(ruled(fmt.Sprintf("T%d", i), pat))
	}
	return b.String()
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
	return strings.Join(defs, "\n") + "\n\n" + ruled("T", pat)
}

// tries is sig* TX ("e" F_m)_m | sig* TY ("e" G_m)_m over a b c d: TX a
// binary trie of depth l over the first bit, TY over the second, so every
// leaf of TX meets every leaf of TY; each leaf leads to k positions.
func tries(l, k, n int) string {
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
		`chars z2 = "a" | "c"` + "\n" + `chars o2 = "b" | "d"` + "\n\n" + uses(n, pat)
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
	var lean []string
	for i := 1; i <= 31; i++ {
		lean = append(lean, fmt.Sprintf(`({c%d: ""} | "")`, i))
	}
	cases := []struct {
		name, text string
		code       haus.ErrorCode
	}{
		{"grid(200)", grid(200, ""), ""},
		{"grid(200), ambiguous two levels down", grid(200, ` "!" ("z" | "z")`), haus.CodeRuleInvalid},
		{"tries(7, 128) x 7", tries(7, 128, 7), ""},
		{"nested stars x 7", uses(7, nested), ""},
		{"many \"\" after 1024 last positions x 7", uses(7, alternatives(1024)+" "+empties), ""},
		{"many \"\" before 1024 first positions x 7", uses(7, empties+" "+alternatives(1024)), ""},
		{"256 uses without positions", "pattern e = (\"\"*255)*255 \"\"*253\n\n" + uses(255, "e"), ""},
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

func TestStdTimeCost(t *testing.T) {
	// std/time's patterns cost 75,543 (§7.8), paid once by a schema that imports it.
	const stdTime = 75_543
	parse := func(rest int) error {
		_, err := schema.Parse([]byte("import std/time (Date)\n\n" + costing("T", rest)))
		return err
	}
	if err := parse(budget - stdTime); err != nil {
		t.Fatalf("at the budget with std/time: %v", err)
	}
	if err := parse(budget - stdTime + 1); codeOf(err) != haus.CodeRuleTooLarge {
		t.Fatalf("std/time pushes the file over: %v", err)
	}
	if _, err := schema.Parse([]byte(costing("T", budget-stdTime+1))); err != nil {
		t.Fatalf("the same file without std/time: %v", err)
	}
}
