package schema_test

import (
	"strings"
	"testing"
	"time"

	haus "github.com/betalyra/haus-fmt/go"
)

// Reading, writing and comparing take time linear in the text however deep it
// is nested: the same payload takes about as long inside 200 levels as inside
// one or three. An operation that copies the rest of the value, or of the
// text, at each level takes many times as long, and only here: a document of
// ordinary depth hides it, and nesting without a payload has nothing to copy.

const (
	// depthRatio is how many times longer the deep value may take. The levels
	// themselves cost a little; copying the payload in each gives 15 and more.
	depthRatio = 8
	// depthFloor is the least time that counts for the shallow value: an
	// operation that shares its parts takes a few microseconds.
	depthFloor = 100 * time.Microsecond
	// depthTime is how long an operation is repeated for one timing: a clock can
	// have steps of a millisecond (Windows), longer than some operations take.
	depthTime = 5 * time.Millisecond
	// depthTries is how many times the two are timed, the best of each counting.
	depthTries = 8
)

// depthSchema has a type for depthRounds: arrays, records and payloads in turn.
const depthSchema = `type Deep = < L (Array Deep) | R { a: Deep } | Ones (Array Int) | Lines (Array String) >
type Raw = Any
`

// A nesting puts a payload inside levels of records, arrays and variants.
type nesting struct {
	name          string
	open, close   string
	shallow, deep int // how often open is repeated
	typ           string
	payload       string
	json          bool // the text is JSON too
}

func nestings() []nesting {
	ones := "[" + strings.Repeat("1,", 100_000) + "1]"
	// Long lines, so that the indentation of 200 levels is little beside them.
	// Copying their text costs more than reading it, as for ones copying the
	// items does.
	lines := "[" + strings.Repeat(`"`+strings.Repeat("x", 10_000)+`",`, 100) + `""]`
	return []nesting{
		{"ones in arrays", "[", "]", 1, 199, "Raw", ones, true},
		{"lines in arrays", "[", "]", 1, 199, "Raw", lines, true},
		{"ones in records", `{"a": `, "}", 1, 199, "Raw", ones, true},
		{"ones in all kinds", "L([R { a: ", " }])", 1, 66, "Deep", "Ones(" + ones + ")", false},
		{"lines in all kinds", "L([R { a: ", " }])", 1, 66, "Deep", "Lines(" + lines + ")", false},
	}
}

func (n nesting) text(levels int) []byte {
	return []byte(strings.Repeat(n.open, levels) + n.payload + strings.Repeat(n.close, levels))
}

// commented is the text with a comment at every level and in the payload.
func (n nesting) commented(levels int) []byte {
	open := strings.TrimSuffix(n.open, " ") + " // level\n"
	payload := strings.Replace(n.payload, "[", "[ // first\n", 1)
	return []byte(strings.Repeat(open, levels) + payload + strings.Repeat(n.close, levels))
}

// assertDepth checks that work on the deep value takes at most depthRatio
// times what it takes on the shallow one.
func assertDepth(t *testing.T, n nesting, work func(levels int) func()) {
	t.Helper()
	shallow, deep := work(n.shallow), work(n.deep)
	best := func(old time.Duration, f func()) time.Duration {
		start := time.Now()
		for runs := time.Duration(1); ; runs++ {
			f()
			if took := time.Since(start); took >= depthTime {
				return min(old, took/runs)
			}
		}
	}
	few, many := time.Hour, time.Hour
	var ratio float64
	for try := range depthTries {
		few, many = best(few, shallow), best(many, deep)
		ratio = float64(many) / float64(max(few, depthFloor))
		if try > 0 && ratio < depthRatio {
			t.Logf("%.2f (%v, %v)", ratio, few, many)
			return
		}
	}
	t.Errorf("at 200 levels it takes %.1f times as long (%v, %v)", ratio, few, many)
}

func TestDepthCostsNothingPerByte(t *testing.T) {
	if testing.Short() {
		t.Skip("timing")
	}
	s := mustSchema(t, depthSchema)
	for _, n := range nestings() {
		ty := mustType(t, s, n.typ)
		must := func(err error) {
			if err != nil {
				t.Helper()
				t.Fatal(err)
			}
		}
		value := func(levels int) haus.Value {
			v, err := haus.Parse(n.text(levels))
			must(err)
			return v
		}
		// onText and onValue time f on the text and the value of a depth.
		onText := func(name string, text func(levels int) []byte, f func(text []byte) error) {
			t.Run(n.name+"/"+name, func(t *testing.T) {
				assertDepth(t, n, func(levels int) func() {
					src := text(levels)
					return func() { must(f(src)) }
				})
			})
		}
		onValue := func(name string, f func(v haus.Value) error) {
			t.Run(n.name+"/"+name, func(t *testing.T) {
				assertDepth(t, n, func(levels int) func() {
					v := value(levels)
					return func() { must(f(v)) }
				})
			})
		}

		onText("parse", n.text, func(text []byte) error { _, err := haus.Parse(text); return err })
		onText("stream", func(levels int) []byte { return append(n.text(levels), ',') }, func(text []byte) error {
			r := haus.NewStreamReader(&chunks{text, 64}, haus.StreamOptions{})
			_, err := r.Next()
			return err
		})
		onText("typed parse", n.text, func(text []byte) error { _, err := ty.Parse(text); return err })
		onText("check", n.text, func(text []byte) error {
			for _, issue := range s.CheckText(n.typ, text) {
				return issue.Err()
			}
			return nil
		})
		for _, layout := range []haus.Layout{haus.Minimised, haus.Compact, haus.Pretty} {
			if layout == haus.Pretty && strings.HasPrefix(n.name, "ones") {
				continue // the indentation of 200 levels before each one is most of the text
			}
			opts := layout.Options()
			onText("format text "+layout.String(), n.commented, func(text []byte) error {
				_, err := haus.Format(text, opts)
				return err
			})
			onValue("write "+layout.String(), func(v haus.Value) error {
				_, err := haus.FormatValue(v, opts)
				return err
			})
			onValue("typed write "+layout.String(), func(v haus.Value) error {
				_, err := ty.Format(v, opts)
				return err
			})
		}
		onValue("canonical", func(v haus.Value) error { haus.Canonical(v); return nil })
		onValue("hash", func(v haus.Value) error { haus.Hash(v); return nil })
		onValue("decode", func(v haus.Value) error { _, err := ty.Decode(v); return err })
		onValue("encode", func(v haus.Value) error { _, err := ty.Encode(v); return err })
		onValue("write JSON", func(v haus.Value) error { _, err := ty.ToJSON(v); return err })
		onValue("write self-describing JSON", func(v haus.Value) error { haus.ToHausJSON(v); return nil })
		onText("read JSON", func(levels int) []byte {
			data, err := ty.ToJSON(value(levels))
			must(err)
			return data
		}, func(data []byte) error { _, err := ty.FromJSON(data); return err })
		onText("read self-describing JSON", func(levels int) []byte {
			return haus.ToHausJSON(value(levels))
		}, func(data []byte) error { _, err := haus.FromHausJSON(data); return err })
		if n.json {
			onText("import JSON", n.text, func(data []byte) error { _, err := haus.ImportJSON(data); return err })
		}
		// Two values of the same content: one compared with itself may be equal at once.
		t.Run(n.name+"/compare", func(t *testing.T) {
			assertDepth(t, n, func(levels int) func() {
				a, b := value(levels), value(levels)
				return func() {
					if !haus.Equals(a, b) || haus.Compare(a, b) != 0 {
						t.Fatal("not equal")
					}
				}
			})
		})
	}
}

// chunks reads text a few bytes at a time.
type chunks struct {
	text []byte
	size int
}

func (c *chunks) Read(p []byte) (int, error) {
	n := copy(p, c.text[:min(c.size, len(c.text))])
	c.text = c.text[n:]
	return n, nil
}
