package schema

import (
	"fmt"

	haus "github.com/betalyra/haus-fmt/go"
	"github.com/betalyra/haus-fmt/go/internal/hooks"
)

// The most steps of a decode (spec §15, "The cost of decoding"): for each
// value of the input, for each character of its strings, numbers, tags and
// keys and hex digit of its bytes, and once. Characters are counted as their
// bytes of UTF-8, in the steps and in what they allow.
const (
	stepsPerValue     = 101
	stepsPerCharacter = 65
	stepsOnce         = 1024
)

var lengthOf = hooks.Length.(func(haus.Value) int64)

// meter counts the steps of one decode, and ends one that takes more than
// any schema that loads can need: a mistake of this package, or of a codec
// that decodes a value twice, found before it grows with the input (spec §9,
// item 8).
//
// Counting the input takes a pass over it, so that is put off until the
// steps pass what is surely allowed: 8 for each character of the canonical
// form, whose length the value has (an escaped character, the longest, has 8
// and allows 65; what else a value is written with has at most 7, and it
// allows 101).
type meter struct {
	root    haus.Value
	steps   int64
	most    int64
	counted bool // most is what the input allows
}

func newMeter(root haus.Value) meter {
	return meter{root: root, most: stepsOnce + 8*lengthOf(root)}
}

// count adds n steps, and reports whether they are within the most.
func (m *meter) count(n int64) bool {
	m.steps += n
	return m.steps <= m.most || m.recount()
}

func (m *meter) recount() bool {
	if !m.counted {
		m.counted = true
		m.most = allowed(m.root)
	}
	return m.steps <= m.most
}

func (m *meter) exceeded() string {
	return fmt.Sprintf("decoding takes more than %d steps, more than any schema needs for this value", m.most)
}

// countTime counts the string of a std/time value and the most that its rule
// takes to check it; the next value says whether the steps are too many.
func (m *meter) countTime(text string) {
	m.steps += 1 + maxCaseOperations + (1+maxSteps)*int64(len(text))
}

// allowed is the most steps that decoding v may take.
func allowed(v haus.Value) int64 {
	n := int64(stepsOnce)
	pending := []haus.Value{v}
	for len(pending) > 0 {
		v := pending[len(pending)-1]
		pending = pending[:len(pending)-1]
		n += stepsPerValue + stepsPerCharacter*characters(v)
		switch v := v.(type) {
		case haus.Array:
			for _, x := range v.All() {
				pending = append(pending, x)
			}
		case haus.Record:
			for k, x := range v.All() {
				n += stepsPerCharacter * int64(len(k))
				pending = append(pending, x)
			}
		case haus.Variant:
			for _, x := range v.All() {
				pending = append(pending, x)
			}
		}
	}
	return n
}

// characters are those of v itself, without its keys and its parts.
func characters(v haus.Value) int64 {
	switch v := v.(type) {
	case haus.String:
		return int64(v.Len())
	case haus.Number:
		return int64(len(v.String()))
	case haus.Bytes:
		return 2 * int64(v.Len())
	case haus.Variant:
		return int64(len(v.Tag().String()))
	}
	return 0
}
