package haus

import (
	"fmt"
	"math"
	"math/big"
	"slices"
	"unicode/utf8"
)

// Builder builds values within limits of its own (spec §7.2), for a program
// whose readers accept more than the defaults, or less:
//
//	b, err := haus.NewBuilder(haus.Limits{MaxTextLength: 1 << 30})
//	…
//	doc, err := b.NewArray(items...)
//
// Its methods are the constructors of this package, which use the default
// limits, as the zero Builder does. A container counts the length and the depth of a part whatever limits it was
// built with, and checks nothing else about it again.
type Builder struct {
	lim Limits // resolved; zero for the defaults
}

// NewBuilder returns a builder with the limits; zero fields take their
// defaults. It fails with unsupported-depth for a depth limit above
// [MaxSupportedDepth].
func NewBuilder(limits Limits) (Builder, error) {
	lim, err := limits.resolve()
	return Builder{lim: lim}, err
}

// limits returns the limits, with the defaults for the zero Builder.
func (b Builder) limits() Limits {
	if b.lim.MaxTextLength == 0 {
		return DefaultLimits()
	}
	return b.lim
}

// NewString is [NewString] with the builder's limits.
func (b Builder) NewString(s string) (String, error) {
	if !utf8.ValidString(s) {
		return String{}, newError(CodeCannotEncode, "a string that isn't valid UTF-8")
	}
	v := String{s}
	return checked(b, v, shape{length: lengthOf(v)})
}

// NewBytes is [NewBytes] with the builder's limits.
func (b Builder) NewBytes(bytes []byte) (Bytes, error) {
	// Its length is checked before the bytes are copied.
	if _, err := checked(b, Bytes{}, shape{length: lengthOfInt(3 + 2*len(bytes))}); err != nil {
		return Bytes{}, err
	}
	return Bytes{string(bytes)}, nil
}

// NewTag is [NewTag] with the builder's limits.
func (b Builder) NewTag(name string) (Tag, error) {
	if !isTag(name) {
		return Tag{}, newError(CodeInvalidTag, "the tag "+quoteForMessage(name)+" isn't [A-Z][A-Za-z0-9_]*")
	}
	return checked(b, Tag{name: name}, shape{length: lengthOfInt(len(name))})
}

// ParseNumber is [ParseNumber] with the builder's limits.
func (b Builder) ParseNumber(literal string) (Number, error) {
	end, norm, e := scanNumber(literal, 0, nil)
	if e != nil {
		return Number{}, newError(e.code, e.msg)
	}
	if end != len(literal) {
		return Number{}, newError(CodeInvalidNumber, "not a number literal: "+quoteForMessage(literal))
	}
	return b.normalized(norm)
}

// NumberFromBigInt is [NumberFromBigInt] with the builder's limits.
func (b Builder) NumberFromBigInt(n *big.Int) (Number, error) {
	if n == nil {
		return Number{}, nil
	}
	return b.normalized(n.String())
}

// normalized is the normalized literal norm as a Number.
func (b Builder) normalized(norm string) (Number, error) {
	if code, msg := numberLimits(norm, b.limits()); code != "" {
		return Number{}, newError(code, msg)
	}
	return checked(b, Number{lit: norm}, shape{length: lengthOfInt(len(norm))})
}

// NewArray is [NewArray] with the builder's limits.
func (b Builder) NewArray(items ...Value) (Array, error) {
	if err := checkParts(items); err != nil {
		return Array{}, err
	}
	a := mkArray(slices.Clone(items))
	return checked(b, a, a.shape)
}

// NewRecord is [NewRecord] with the builder's limits.
func (b Builder) NewRecord(fields ...Field) (Record, error) {
	r := Record{fields: slices.Clone(fields)}
	for i, f := range r.fields {
		if !utf8.ValidString(f.Key) {
			return Record{}, newError(CodeCannotEncode, "a key that isn't valid UTF-8")
		}
		if err := checkPart(f.Value); err != nil {
			return Record{}, err
		}
		at, slot := r.index.find(r.fields[:i], f.Key)
		if at >= 0 {
			return Record{}, newError(CodeDuplicateKey, "duplicate key "+quoteForMessage(f.Key))
		}
		r.index = r.index.add(r.fields[:i+1], slot)
	}
	r.shape = recordShape(r.fields)
	return checked(b, r, r.shape)
}

// NewVariant is [NewVariant] with the builder's limits.
func (b Builder) NewVariant(tag Tag, args ...Value) (Variant, error) {
	if tag.IsZero() {
		return Variant{}, newError(CodeCannotEncode, "a variant needs a tag: the zero Tag holds none")
	}
	if err := checkParts(args); err != nil {
		return Variant{}, err
	}
	v := mkVariant(tag.name, slices.Clone(args))
	return checked(b, v, v.shape)
}

// checked returns v, a value (or a tag) of the shape s, or its zero value
// and the error if the shape is over the depth limit or the text limit.
func checked[V any](b Builder, v V, s shape) (V, error) {
	var none V
	lim := b.limits()
	if int64(s.depth) > int64(lim.MaxDepth) {
		return none, newError(CodeNestingTooDeep, fmt.Sprintf("a value nested deeper than the limit of %d levels", lim.MaxDepth))
	}
	if overText(s.length, lim) {
		return none, newError(CodeTextTooLong, overTextMessage(lim))
	}
	return v, nil
}

// afterValue is the comma and the line break that may follow a value in a
// file, which its length includes (spec §7.2).
const afterValue = 2

// overText reports whether a value whose canonical form has length characters
// is over the text limit.
func overText(length uint32, lim Limits) bool {
	return length == math.MaxUint32 || uint64(length)+afterValue > uint64(lim.MaxTextLength)
}

func overTextMessage(lim Limits) string {
	return fmt.Sprintf("a value of more than %d characters written out, the text limit without the comma and the line break after it", max(lim.MaxTextLength-afterValue, 0))
}

// checkParts checks the parts given to a constructor: no nil value and no
// zero Variant.
func checkParts(vs []Value) error {
	for _, v := range vs {
		if err := checkPart(v); err != nil {
			return err
		}
	}
	return nil
}

func checkPart(v Value) error {
	switch v := v.(type) {
	case nil:
		return newError(CodeCannotEncode, "a nil value, which is no haus value")
	case Variant:
		if v.tag.IsZero() {
			return newError(CodeCannotEncode, "the zero Variant, which has no tag and is no haus value")
		}
	}
	return nil
}
