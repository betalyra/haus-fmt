package schema

import (
	"fmt"
	"math"
	"math/big"
	"math/rand/v2"
	"strconv"
	"strings"
	"testing"
	"unicode/utf8"

	haus "github.com/betalyra/haus-fmt/go"
)

// The programs that clauses compile to, against conditions evaluated as they
// are written: random conditions on arguments and captures, through functions,
// give the same verdict on random values.

const progFunctions = `
fn leap(y) = y mod 4 == 0 and (y mod 100 != 0 or y mod 400 == 0)
fn span(a, b) = (a - b) * 3 div 2
fn twice(a) = span(a, 1) + span(a, 1) + 10
fn unused(a, b) = b + 1
fn pick(c, a, b) = if c then a else b
fn same(a, b) = a == b
`

// ruleGen writes random expressions over the names of progValues.
type ruleGen struct{ *rand.Rand }

func (g ruleGen) one(of ...string) string { return of[g.IntN(len(of))] }

func (g ruleGen) integer(depth int) string {
	if depth == 0 || g.IntN(4) == 0 {
		return g.one("n", "m", "k", "(j ?? 7)", "len(s)", "len(w)", "len(v ?? \"abc\")", "len(b)", "len(a)", "3", "-2", "0", "100", "len(\"é\")")
	}
	a, b := g.integer(depth-1), g.integer(depth-1)
	switch g.IntN(10) {
	case 0:
		return "(" + a + " + " + b + ")"
	case 1:
		return "(" + a + " - " + b + ")"
	case 2:
		return "(" + a + ") * " + g.one("3", "-1", "0")
	case 3:
		return "((" + a + ") div " + g.one("1", "7", "60") + ")"
	case 4:
		return "((" + a + ") mod " + g.one("1", "7", "60") + ")"
	case 5:
		return "-(" + a + ")"
	case 6:
		return "twice(" + a + ")"
	case 7:
		return "unused(" + a + ", " + b + ")"
	case 8:
		return "pick(" + g.condition(depth-1) + ", " + a + ", " + b + ")"
	}
	return "(if " + g.condition(depth-1) + " then " + a + " else " + b + ")"
}

func (g ruleGen) text() string {
	return g.one("s", "w", `(v ?? "ab")`, `(v ?? "")`, `"ab"`, `""`, `"é"`)
}

func (g ruleGen) condition(depth int) string {
	op := g.one("==", "!=", "<", "<=", ">", ">=")
	if depth == 0 || g.IntN(3) == 0 {
		switch g.IntN(9) {
		case 0:
			return g.text() + " " + g.one("==", "!=") + " " + g.text()
		case 1:
			return g.text() + ` in {"ab", "", "é", "abc"}`
		case 2:
			return "d " + op + " " + g.one("0.5", "1", "-3", "1.0", "19.90")
		case 3:
			return g.one("0.5", "1", "-3", "d", "19.90") + " " + op + " d"
		case 4:
			return g.one("d in {0.5, 1, 19.9}", "d in -3..1.0", "f in {-3, 0, 1}", "f in -3..1")
		case 5:
			return "f " + op + " " + g.one("1", "0", "-3", "f")
		case 6:
			return g.one("has(j)", "has(v)", "has(k)")
		case 7:
			return "same(" + g.text() + ", " + g.text() + ")"
		}
		return g.integer(1) + " in {1, 2, 3, -4, 99999999999999999999}"
	}
	a, b := g.condition(depth-1), g.condition(depth-1)
	switch g.IntN(7) {
	case 0:
		return "(" + a + " and " + b + ")"
	case 1:
		return "(" + a + " or " + b + ")"
	case 2:
		return "(not " + a + ")"
	case 3:
		return "leap(" + g.integer(depth-1) + ")"
	case 4:
		return g.integer(depth-1) + " in " + g.integer(depth-1) + ".." + g.integer(depth-1)
	case 5:
		return "(if " + a + " then " + b + " else " + g.condition(depth-1) + ")"
	}
	return g.integer(depth-1) + " " + op + " " + g.integer(depth-1)
}

// written evaluates an expression as it is written: integers and numbers are
// *big.Rat, texts string, conditions bool; an absent capture is nil.
type written struct {
	fns map[string]*fnDef
	nan bool // it names a NaN, which fails the condition
}

func (w *written) eval(e *expr, env map[string]any) any {
	arg := func(i int) any { return w.eval(e.kids[i], env) }
	number := func(i int) *big.Rat { return arg(i).(*big.Rat) }
	switch e.kind {
	case eNum:
		r, _ := new(big.Rat).SetString(e.num)
		if e.neg {
			r.Neg(r)
		}
		return r
	case eStr:
		return e.str
	case eName:
		v := env[e.name]
		if v == "NaN" {
			w.nan = true
			return new(big.Rat)
		}
		return v
	case eParen:
		return arg(0)
	case eNeg:
		return new(big.Rat).Neg(number(0))
	case eNot:
		return !arg(0).(bool)
	case eSum, eTerm:
		acc := new(big.Rat).Set(number(0))
		for i, op := range e.ops {
			b := number(i + 1)
			switch op {
			case '+':
				acc.Add(acc, b)
			case '-':
				acc.Sub(acc, b)
			case '*':
				acc.Mul(acc, b)
			default:
				q, m := new(big.Int).DivMod(acc.Num(), b.Num(), new(big.Int))
				if op == 'm' {
					q = m
				}
				acc = new(big.Rat).SetInt(q)
			}
		}
		return acc
	case eAnd, eOr:
		out := e.kind == eAnd
		for i := range e.kids {
			if v := arg(i).(bool); e.kind == eAnd {
				out = out && v
			} else {
				out = out || v
			}
		}
		return out
	case eCmp:
		if a, ok := arg(0).(string); ok {
			return (a == arg(1).(string)) == (e.op == "==")
		}
		return holdsFor(comparisons[e.op], number(0).Cmp(number(1)))
	case eRange:
		return number(1).Cmp(number(0)) <= 0 && number(0).Cmp(number(2)) <= 0
	case eSet:
		out := false
		for i := range e.kids[1:] {
			if a, ok := arg(0).(string); ok {
				out = out || a == arg(i+1).(string)
			} else {
				out = out || number(0).Cmp(number(i+1)) == 0
			}
		}
		return out
	case eIf:
		c, a, b := arg(0).(bool), arg(1), arg(2)
		if c {
			return a
		}
		return b
	case eLen:
		switch v := arg(0).(type) {
		case string:
			return big.NewRat(int64(utf8.RuneCountInString(v)), 1)
		default:
			return v // of bytes and of an array, the length is given
		}
	case eHas:
		return env[e.kids[0].name] != nil
	case eDefault:
		if v := env[e.name]; v != nil {
			return v
		}
		return arg(0)
	}
	fn := w.fns[e.name]
	inner := map[string]any{}
	for i, p := range fn.params {
		inner[p.name] = arg(i)
	}
	return w.eval(fn.body, inner)
}

func TestProgramAsWritten(t *testing.T) {
	g := ruleGen{rand.New(rand.NewPCG(3, 4))}
	loaded, held := 0, 0
	for range 1500 {
		var conds []string
		for range 1 + g.IntN(3) {
			conds = append(conds, g.condition(3))
		}
		text := progFunctions + `type T = closed < T String Int8 Int32 Decimal Float64 Bytes (Array Int) >
  by "a test"
  where T(s, n, m, d, f, b, a):
    s is {w: lower*} {k: digit*1..3 in 0..999} ("+" {j: digit in 0..9})? ("-" {v: upper*})?,
    ` + strings.Join(conds, ",\n    ") + `,
    leap(1) or twice(1) > 0 or unused(1, 1) > 0 or pick(1 > 0, 1, 1) > 0 or same("", "")
  ok  T("1", 1, 1, 1, 1, x"", [])
  bad T("1", 1, 1, 1, 1, x"", [])
`
		s, err := Parse([]byte(text))
		if err != nil {
			if c := codeOf(err); c != haus.CodeRuleInvalid && c != haus.CodeRuleTooLarge {
				t.Fatalf("%v:\n%s", err, text)
			}
			continue
		}
		loaded++
		ty, err := s.Type("T")
		if err != nil {
			t.Fatal(err)
		}
		f, _ := parseText(text)
		w := &written{fns: map[string]*fnDef{}}
		for _, fn := range f.fns {
			w.fns[fn.name] = fn
		}
		conditions := f.types[0].rule.clauses[0].conds[1:]
		for range 20 {
			env := map[string]any{}
			word, k := g.one("", "ab", "abc", "x"), g.one("0", "7", "012", "999")
			env["w"] = word
			env["k"], _ = new(big.Rat).SetString(k)
			text := word + k
			if g.IntN(2) == 0 {
				j := strconv.Itoa(g.IntN(10))
				env["j"], _ = new(big.Rat).SetString(j)
				text += "+" + j
			}
			if g.IntN(2) == 0 {
				v := g.one("", "AB")
				env["v"] = v
				text += "-" + v
			}
			env["s"] = text
			n, m := g.one("0", "1", "-128", "127", "4"), g.one("0", "2147483647", "-2147483648", "400")
			d, x := g.one("0", "0.50", "1", "1.0", "19.9", "-3", "2e3"), g.one("0", "-0", "1", "-3", "0.5", "NaN")
			b, a := g.IntN(3), g.IntN(5)
			for name, v := range map[string]string{"n": n, "m": m, "d": d, "f": x} {
				if v == "NaN" {
					env[name] = v
					continue
				}
				env[name], _ = new(big.Rat).SetString(v)
			}
			env["b"], env["a"] = big.NewRat(int64(b), 1), big.NewRat(int64(a), 1)
			value := fmt.Sprintf(`T(%q, %s, %s, %s, %s, x%q, [%s])`, text, n, m, d, x, strings.Repeat("00", b), strings.Repeat("1,", a))
			want := true
			for _, c := range conditions {
				w.nan = false
				holds := w.eval(c.expr, env).(bool)
				want = want && holds && !w.nan
			}
			_, err := ty.Parse([]byte(value))
			if got := err == nil; got != want {
				t.Fatalf("%s: %v, want %v\n%s", value, err, want, strings.Join(conds, ",\n"))
			}
			if want {
				held++
			}
		}
	}
	if loaded < 300 || held < 300 {
		t.Errorf("only %d rules loaded, and %d values passed", loaded, held)
	}
}

// TestRuleLongLengths measures what is longer than the default text limit,
// which only a larger one allows: integers stay exact beyond 64 bits
// (spec/rules.md §6.5).
func TestRuleLongLengths(t *testing.T) {
	if testing.Short() {
		t.Skip("needs a large text")
	}
	s, err := Parse([]byte(`type T = closed < T String Bytes >
  by "a test"
  where T(s, b):
    len(s) * 549755813887 > 9223372036854775807 - 549755813887 otherwise "exact",
    len(s) * 549755813887 - len(s) * 549755813887 == 0 otherwise "zero",
    (len(s) * 549755813887) mod 7 == 0 otherwise "mod",
    (len(s) * 536870911) mod 2 == 1 or s == "" otherwise "odd",
    ((len(s) div 16777217) * 9223372036854775807) * 9223372036854775807 * 9223372036854775807 > 0 or s == "" otherwise "wide",
    (if s == "" then 1 else ((len(s) div 16777217) * 9223372036854775807) * 9223372036854775807) mod 9223372036854775807 == 0 or s == "" otherwise "if",
    len(b) == 0
  ok  T("", x"")
  bad T("a", x"")
`))
	if err != nil {
		t.Fatal(err)
	}
	ty, _ := s.Type("T")
	rule := ty.t.inst.lang
	none, _ := haus.NewBytes(nil)
	if msg, bad, _ := rule.check(variantOwned("T", []haus.Value{stringOf(strings.Repeat("a", 1<<24+9)), none}), new([]int64)); bad {
		t.Error(msg)
	}
	if msg, bad, _ := rule.check(variantOwned("T", []haus.Value{stringOf("a"), none}), new([]int64)); !bad || msg != "exact" {
		t.Error(msg, bad)
	}
}

// A number too small for its float type is a zero, and one too large no value of it.
func TestFloatOfItsNumber(t *testing.T) {
	for _, c := range []struct {
		text string
		kind kindT
		want float64
		ok   bool
	}{
		{"1e-400", kdCFloat64, 0, true},
		{"1e-60", kdCFloat32, 0, true},
		{"1e400", kdCFloat64, math.Inf(1), false},
		{"0.5", kdCFloat32, 0.5, true},
	} {
		n, err := haus.ParseNumber(c.text)
		if err != nil {
			t.Fatal(err)
		}
		if x, ok := floatOf(n, c.kind); x != c.want || ok != c.ok {
			t.Errorf("%s: %v, %v", c.text, x, ok)
		}
	}
}
