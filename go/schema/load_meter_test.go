package schema

import (
	"errors"
	"fmt"
	"strings"
	"testing"

	haus "github.com/betalyra/haus-fmt/go"
)

// The meter of loading (spec §14, "A meter for loading").

// loadWithin loads a schema with so many steps for each byte and each unit
// of its cost, and gives the code of its error.
func loadWithin(text string, steps int64) haus.ErrorCode {
	_, err := Parse([]byte(text), func(c *config) { c.steps = steps })
	var he *haus.Error
	errors.As(err, &he)
	if he == nil {
		return ""
	}
	return he.Code
}

func times(n int, line func(i int) string) string {
	var out strings.Builder
	for i := range n {
		out.WriteString(line(i))
	}
	return out.String()
}

func ruleOf(conditions string) string {
	return fmt.Sprintf("type T = closed < T String > by \"t\" where T(s): %s ok T(\"x\") bad T(\"y\")\n", conditions)
}

// oneOf is n positions that any of them may follow.
func oneOf(n int) string {
	return "pattern p = (" + times(n, func(i int) string { return fmt.Sprintf("\"%c\" | ", '一'+rune(i)) }) + "\"a\")*\n"
}

// Without any steps for the text and the cost, large schemas stop at the
// meter, whichever part of loading takes the steps.
func TestEveryPartOfLoadingIsMetered(t *testing.T) {
	const others = "\ntype U = Int"
	for name, text := range map[string]string{
		"types":   times(20_000, func(i int) string { return fmt.Sprintf("type T%d = { a: Int }\n", i) }),
		"spreads": "type E = {}\ntype T = { " + strings.Repeat("...E, ", 70_000) + "}",
		"members copied": "type R = { " + times(500, func(i int) string { return fmt.Sprintf("f%d: Int, ", i) }) + "}\n" +
			times(200, func(i int) string { return fmt.Sprintf("type T%d = { ...R }\n", i) }),
		"instances": "type G a = { " + times(500, func(i int) string { return fmt.Sprintf("f%d: a, ", i) }) + "}\n" +
			times(100, func(i int) string { return fmt.Sprintf("type A%d = {}\ntype B%d = G A%d\n", i, i, i) }),
		"character sets": "chars c = " + strings.Repeat("\"a\" | ", 70_000) + "\"a\"" + others,
		"positions":      oneOf(400) + others,
		// Arguments that nothing needs.
		"an expression": "fn f(a) = 1 < 2\n" + ruleOf("f("+strings.Repeat("1 + ", 20_000)+"1)"),
		"calls": "fn f(a) = 1 < 2\nfn g(a) = a + 1\n" +
			ruleOf("f("+times(5_000, func(i int) string { return fmt.Sprintf("g(%d) + ", i) })+"1)"),
		"examples": ruleOf("s == \"x\"") + strings.Repeat("  ok T(\"x\")\n", 70_000),
	} {
		if code := loadWithin(text, 0); code != haus.CodeStepBudget {
			t.Errorf("%s: %q, not step-budget", name, code)
		}
		if code := loadWithin(text, stepsToLoad); code != "" {
			t.Errorf("%s: %s", name, code)
		}
	}
}

// The shapes with the most steps for their text and cost take less than half
// of what they may.
func TestNoSchemaThatLoadsExceedsTheMeter(t *testing.T) {
	for name, text := range map[string]string{
		"large DFAs": times(200, func(i int) string {
			rule := ruleOf("s is {x: (\"x\" | \"b\")*} \"x\" {y: (\"x\" | \"b\")*7}, len(x) + len(y) > 0")
			return strings.ReplaceAll(rule, "T", fmt.Sprintf("T%d", i))
		}),
		"captures of the empty text": ruleOf("s is " + times(95, func(i int) string {
			return fmt.Sprintf("{c%d: \"%c\"?} \"%c\"? ", i, '一'+rune(2*i), '一'+rune(2*i+1))
		})),
		"positions":   oneOf(1_500),
		"a long loop": "pattern p = (\"a\" | \"b\")*1300 \"a\"\n",
	} {
		if code := loadWithin(text+"type U = Int", stepsToLoad/2); code != "" {
			t.Errorf("%s: %s", name, code)
		}
	}
}
