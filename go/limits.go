package haus

import (
	"fmt"
	"math"
)

// MaxSupportedDepth is the deepest nesting this binding supports (spec §7).
// The parser and the formatter recurse once per level of nesting (the
// canonical form, hashing, [Equals] and [Compare] don't: they work at any
// depth); Go stacks grow on demand, so this is far above the default of 256,
// but bounded so that a configured limit can't make hostile input use
// unbounded stack. A larger [Limits.MaxDepth] is rejected with the code
// unsupported-depth.
const MaxSupportedDepth = 10000

// Limits are the resource limits of spec §7, enforced while parsing, by
// encoders with a schema and by the constructors of values: the functions of
// this package that build one apply the defaults, a [Builder] its own. A
// field that is zero (or negative) takes its default, so Limits{MaxDepth:
// 64} only lowers the depth limit. A negative MaxDepth is rejected with the
// code unsupported-depth, as one above [MaxSupportedDepth] is.
// [DefaultLimits] returns the defaults.
type Limits struct {
	// MaxDepth is the deepest nesting of records, arrays and payloads, counted
	// on the text as written (spec §7). Default 256; at most
	// [MaxSupportedDepth]. A limit of 0, for values without nesting only, can't
	// be set.
	MaxDepth int
	// MaxNumberLength is the most characters in one number literal, sign,
	// separators and exponent included. Default 1000. It also limits hex
	// literals to the most hex digits whose value fits the limit in decimal
	// (829 for 1000, see [Limits.MaxHexDigits]).
	MaxNumberLength int
	// MaxExponent is the largest absolute exponent of a number. Default 6144.
	MaxExponent int
	// MaxTextLength is the text limit: the most characters (code points) of a
	// text given whole, of one value of a stream (counted from the previous
	// top-level comma up to the next one) and of a line of JSON Lines, and the
	// most a value built in code has when it is written out (spec §7.2: the
	// characters of its canonical form, and two for the comma and the line
	// break after it). Formatted text has it too (spec §11, "Sizes"). Strings,
	// keys, tags and byte strings have no limit of their own. Default 16 Mi.
	//
	// A value built in code has at most 4 Gi characters, also with a larger
	// limit.
	MaxTextLength int
}

// The default limits of spec §7.
const (
	DefaultMaxDepth        = 256
	DefaultMaxNumberLength = 1000
	DefaultMaxExponent     = 6144
	DefaultMaxTextLength   = 16 << 20
)

// DefaultLimits returns the default limits of spec §7.
func DefaultLimits() Limits {
	return Limits{
		MaxDepth:        DefaultMaxDepth,
		MaxNumberLength: DefaultMaxNumberLength,
		MaxExponent:     DefaultMaxExponent,
		MaxTextLength:   DefaultMaxTextLength,
	}
}

// resolve fills in the defaults and checks the depth limit.
func (l Limits) resolve() (Limits, error) {
	d := DefaultLimits()
	pick := func(v, def int) int {
		if v <= 0 {
			return def
		}
		return v
	}
	r := Limits{
		MaxDepth:        pick(l.MaxDepth, d.MaxDepth),
		MaxNumberLength: pick(l.MaxNumberLength, d.MaxNumberLength),
		MaxExponent:     pick(l.MaxExponent, d.MaxExponent),
		MaxTextLength:   pick(l.MaxTextLength, d.MaxTextLength),
	}
	if l.MaxDepth < 0 || r.MaxDepth > MaxSupportedDepth {
		return r, newError(CodeUnsupportedDepth,
			fmt.Sprintf("MaxDepth %d is outside the supported range, 0 (the default) to %d", l.MaxDepth, MaxSupportedDepth))
	}
	return r, nil
}

// MaxHexDigits returns the most hex digits (leading zeros counted, _ not) in
// one hex literal: the largest h with 16^h ≤ 10^(n−1) for the number limit n,
// so that every integer's decimal form, sign included, fits in n characters
// (spec §7). 829 for the default 1000.
func (l Limits) MaxHexDigits() int {
	n := l.MaxNumberLength
	if n <= 0 {
		n = DefaultMaxNumberLength
	}
	return maxHexDigits(n)
}

func maxHexDigits(n int) int {
	if n <= 1 {
		return 0
	}
	// h = floor((n-1) / log10(16)), corrected for rounding at the boundary.
	h := int(float64(n-1) / math.Log10(16))
	for h > 0 && float64(h)*math.Log10(16) > float64(n-1)+1e-9 {
		h--
	}
	for float64(h+1)*math.Log10(16) <= float64(n-1)-1e-9 {
		h++
	}
	return h
}
