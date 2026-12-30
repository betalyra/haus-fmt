package schema_test

import (
	"fmt"
	"runtime"
	"strings"
	"testing"

	haus "github.com/betalyra/haus-fmt/go"
	"github.com/betalyra/haus-fmt/go/schema"
)

// The memory that values and schemas hold (spec §7, "Memory"): the bytes on
// the heap that a collection leaves. The shapes are those of
// fuzz/src/plain/worst-cells.ts. The limits are at most twice what was measured. To
// measure again:
//
//	go test ./schema -run Hold -v

// heap is the bytes in use after a collection: two, as the first one only
// moves what a sync.Pool holds aside.
func heap() uint64 {
	runtime.GC()
	runtime.GC()
	var m runtime.MemStats
	runtime.ReadMemStats(&m)
	return m.HeapAlloc
}

// notShort skips a test in CI's run with the race detector, which has
// nothing to find here and takes ten times as long.
func notShort(t *testing.T) {
	t.Helper()
	if testing.Short() {
		t.Skip("memory is measured without -short")
	}
}

// assertHolds fails the test if what f gives holds more than limit bytes
// for each unit, of which there are size.
func assertHolds[T any](t *testing.T, what string, size int, unit string, limit float64, f func() (T, error)) {
	t.Helper()
	before := heap()
	result, err := f()
	held := float64(int64(heap()-before)) / float64(size)
	runtime.KeepAlive(result)
	if err != nil {
		t.Fatalf("%s: %v", what, err)
	}
	t.Logf("%-20s %8.3f bytes held for each %s, at most %v", what, held, unit, limit)
	if held > limit {
		t.Errorf("%s: %.3f bytes held for each %s, at most %v", what, held, unit, limit)
	}
}

// repeated is f of each number below n, by between them.
func repeated(n int, by string, f func(i int) string) string {
	parts := make([]string, n)
	for i := range parts {
		parts[i] = f(i)
	}
	return strings.Join(parts, by)
}

// For each character of a text of 1 Mi characters: its value, and what
// decoding it gives, the value itself dropped. The text that was parsed isn't
// counted, but the parser's copy is where a value refers to it.
func TestValuesHoldLittleForEachCharacter(t *testing.T) {
	notShort(t)
	const size = 1 << 20
	for _, c := range []struct {
		name, schema, piece string // the piece is repeated in an array
		parsed, decoded     float64
	}{
		{"ints", "type Root = Array Int", "1", 15, 15},
		{"any", "type Root = Array Any", "1", 15, 15},
		{"records", "type Root = Array { a: Int }", "{a:1}", 30, 30},
		{"absent", "type Root = Array { " + repeated(1000, ", ", func(i int) string { return fmt.Sprintf("f%d?: Int", i) }) + " }", "{}", 10, 10},
		{"variants", "type Root = Array < A | B >", "A", 15, 15},
		{"strings", "type Root = Array String", `"a"`, 15, 15},
		{"string", "type Root = Array String", `"` + strings.Repeat("a", size-16) + `"`, 2, 2},
		{"secrets", "type S = Secret (Secret (Secret (Secret Int)))\ntype Root = Array S", "1", 15, 20},
		{"operations", "type T = closed < T Int32 >\n  by \"worst\"\n  where T(a): " +
			repeated(48, ", ", func(i int) string { return fmt.Sprintf("a + %d < 1000", i) }) +
			"\n  ok T(1)\n  bad T(2000)\ntype Root = Array T", "T(1)", 30, 30},
	} {
		root := mustType(t, mustSchema(t, c.schema), "Root")
		text := []byte("[" + strings.Repeat(c.piece+",", (size-2)/(len(c.piece)+1)) + "]")
		parse := func() (haus.Value, error) { return haus.Parse(text) }
		assertHolds(t, c.name+", parsed", len(text), "character", c.parsed, parse)
		assertHolds(t, c.name+", decoded", len(text), "character", c.decoded, func() (schema.Decoded, error) {
			v, err := parse()
			if err != nil {
				return schema.Decoded{}, err
			}
			return root.Decode(v)
		})
		runtime.KeepAlive(text)
	}
}

// For each point of the load cost (spec §14) of a schema at about a quarter
// of the budget.
func TestSchemasHoldLittleForEachPointOfTheirCost(t *testing.T) {
	notShort(t)
	for _, c := range []struct {
		name, schema string
		cost         int
		limit        float64
	}{
		{"load-spreads", "type R0 = { f0: Int }\n" +
			repeated(509, "", func(i int) string { return fmt.Sprintf("type R%d = { ...R%d, f%d: Int }\n", i+1, i, i+1) }) +
			"type Root = R509", 4_202_432, 4},
		{"load-instances", "type G a = { " + repeated(500, ", ", func(i int) string { return fmt.Sprintf("f%d: a", i) }) + " }\n" +
			repeated(125, "", func(i int) string { return fmt.Sprintf("type A%d = { x%d: Int }\ntype U%d = G A%d\n", i, i, i, i) }) +
			"type Root = { " + repeated(125, ", ", func(i int) string { return fmt.Sprintf("u%d: U%d", i, i) }) + " }", 4_064_064, 2},
		{"load-ranges", "chars c = " + repeated(9000, " | ", func(i int) string { return fmt.Sprintf("\"%c\"", '一'+rune(2*i)) }) + "\n" +
			repeated(15, "", func(k int) string {
				return fmt.Sprintf("pattern p%d = ", k) +
					repeated(30, " ", func(i int) string { return fmt.Sprintf("\"%c\"..\"%c\"", rune(0x3000+i), rune(0x9fff0+i)) }) + " c\n"
			}) + "type Root = Int", 4_516_757, 0.4},
		{"load-calls", "fn f(x) = x" + strings.Repeat(" + 1", 50) + "\nfn pick(a, b) = a\ntype Root = closed < T String >\n  by \"worst\"\n" +
			"  where T(s): pick(len(s), " + repeated(1000, " + ", func(i int) string { return fmt.Sprintf("f(%d)", i) }) + ") < 9\n" +
			"  ok T(\"a\")\n  bad T(\"" + strings.Repeat("a", 20) + "\")", 3_328_256, 0.2},
	} {
		text := []byte(c.schema)
		assertHolds(t, c.name, c.cost, "point of load cost", c.limit, func() (*schema.Schema, error) { return schema.Parse(text) })
		runtime.KeepAlive(text)
	}
}
