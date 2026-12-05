package schema

import (
	"math/rand/v2"
	"os"
	"testing"
)

// The programs conditions compile to (rulelang_prog.go) against the trees
// evalExpr evaluates: the same verdict on random values of the captures.

const progRules = `
fn leap(y)       = y mod 4 == 0 and (y mod 100 != 0 or y mod 400 == 0)
fn days_in(y, m) = if m == 2 then (if leap(y) then 29 else 28)
                   else if m in { 4, 6, 9, 11 } then 30 else 31
fn span(a, b)    = (a - b) * 3 div 2
fn wide(n)       = span(n + 1, n * 2) mod 7

pattern nums = {a: digit*1..3 in 0..999} "." {s: "+" | "-"}? {b: digit*1..2 in 0..99}? {w: alpha*0..3}
  where a in 1..days_in(a + 1900, b ?? 2)               otherwise "one",
        not has(s) or w == "+" or a - (b ?? 0) > -50    otherwise "two",
        wide(a) <= 5 or w != "ab" and len(w) < 3         otherwise "three",
        if has(b) then (b ?? 0) >= a mod 10 else w in { "", "x", "yz" } otherwise "four",
        -a < 0 or (b ?? 1) != 1 and span(b ?? 0, 3) < 100 otherwise "five"

type Nums = closed < Nums String >
  by "a test"
  where Nums(s): s is nums
  ok  Nums("31.")
  bad Nums("x")
`

func TestProgAsTree(t *testing.T) {
	src, err := os.ReadFile("../../spec/std/time.schema.haus")
	if err != nil {
		t.Fatal(err)
	}
	texts := []string{"", "+", "-", "Z", "z", "x", "yz", "ab", "abc", "Europe/Lisbon"}
	rng := rand.New(rand.NewPCG(3, 4))
	compiled := 0
	for _, rules := range [][]byte{[]byte(progRules), src} {
		for _, a := range automataOf(t, rules) {
			for _, tg := range a.tags {
				if tg.np == nil {
					continue
				}
				for _, cd := range tg.np.conds {
					if cd.prog == nil {
						continue
					}
					compiled++
					env := make([]rval, tg.np.nslot)
					for range 2000 {
						for j, cp := range tg.np.caps {
							switch {
							case cp.absent && rng.IntN(4) == 0:
								env[j] = rval{}
							case cp.integer:
								env[j] = rval{k: rInt, i: rng.Int64N(2100) - 50}
							default:
								env[j] = rval{k: rText, s: texts[rng.IntN(len(texts))]}
							}
						}
						if got, want := cd.prog.holds(env), evalExpr(cd.expr, env).truth(); got != want {
							t.Fatalf("on %v the program gives %v, the tree %v: %+v", env, got, want, cd.prog.code)
						}
					}
				}
			}
		}
	}
	if compiled < 10 {
		t.Fatalf("only %d conditions compiled to programs", compiled)
	}
}
