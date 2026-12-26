package haus

import (
	"iter"
	"math"
	"math/big"
	"slices"
	"unicode/utf8"
)

// Kind is the kind of a [Value] (spec §1).
type Kind int

// The six kinds of value.
const (
	KindNumber Kind = iota + 1
	KindString
	KindBytes
	KindArray
	KindRecord
	KindVariant
)

// String returns the kind's name in lowercase, such as "record".
func (k Kind) String() string {
	switch k {
	case KindNumber:
		return "number"
	case KindString:
		return "string"
	case KindBytes:
		return "bytes"
	case KindArray:
		return "array"
	case KindRecord:
		return "record"
	case KindVariant:
		return "variant"
	}
	return "invalid"
}

// Value is a haus value (spec §1): a [Number], [String], [Bytes], [Array],
// [Record] or [Variant]. The set is closed: no other type implements Value.
//
// A Value is always a valid haus value, within limits (spec §7, §11):
// building one is the only step that can fail. [Parse] and the other
// readers build valid values as they read; the constructors ([NewString],
// [NewBytes], [ParseNumber], [NewTag], [NewArray], [NewRecord],
// [NewVariant]) check what they are given, with the default limits of spec
// §7, or those of a [Builder], and fail with the code of the mistake. Once a
// value exists, writing it ([FormatValue], [ToHausJSON]), its canonical form,
// hash, equality and order ([Canonical], [Hash], [Equals], [Compare]) can't
// fail; only the pretty layout can be too long ([FormatValue]).
//
// Values are immutable: their fields are unexported, constructors copy the
// slices they are given, and accessors give copies or iterators. So a
// value can't be changed after it is built, and can't contain itself.
//
// The zero values of the types are values (0, "", x"", [], {}), but for the
// zero [Variant], which has no tag: like a nil Value, it is no haus value,
// and the functions of this package panic when given one. Constructors
// reject both inside the values they build (cannot-encode).
//
// Use a type switch to tell the kinds apart:
//
//	switch v := v.(type) {
//	case haus.Record:
//		name, ok := v.Get("name")
//	case haus.Variant:
//		fmt.Println(v.Tag(), v.Len())
//	}
type Value interface {
	// Kind reports which of the six kinds the value is.
	Kind() Kind
	isValue()
}

// String is a string value: a sequence of Unicode code points, held as
// valid UTF-8. The zero String is the empty string.
type String struct {
	s string
}

// Bytes is a byte string, written x"0b34ff". The zero Bytes is the empty
// byte string.
type Bytes struct {
	s string
}

// Array is an ordered sequence of values. The zero Array is the empty
// array.
type Array struct {
	items []Value
	shape
}

// Field is one entry of a [Record]: what [NewRecord] takes, and what
// [Record.Fields] gives.
type Field struct {
	Key   string
	Value Value
}

// Record is a set of fields with distinct string keys, in the order they were
// written. Field order is kept for formatting but doesn't take part in
// equality (spec §2). The zero Record is the empty record.
type Record struct {
	fields []Field
	index  map[string]int // nil for small records, which are searched in order
	shape
}

// indexFrom is the number of fields from which a Record keeps a hash index;
// smaller records are searched in order. Go maps are seeded at random, as
// spec §7 asks of duplicate-key checks.
const indexFrom = 17

// Number is an exact decimal number (spec §3), kept as its normalized literal
// (spec §2): digit separators removed, the exponent written e and its value,
// and hex and binary literals converted to decimal. Scale and notation are
// part of the value: 1.0 and 1 are different numbers, and so are 1e2 and 100.
//
// The zero Number is 0.
type Number struct {
	lit string
}

// Variant is a tag with zero or more argument values: None, Some(1),
// Circle { r: 1 }. A record payload, Tag { … }, is one [Record] argument.
// Build one with [NewVariant]:
//
//	some, err := haus.NewVariant(haus.MustTag("Some"), haus.NumberFromInt(1))
//
// The zero Variant has no tag, and is no value (see [Value]).
type Variant struct {
	tag  Tag
	args []Value
	shape
}

// Tag is the tag of a [Variant]: a name that matches [A-Z][A-Za-z0-9_]*
// (spec §4), such as None or EUR. [NewTag] checks the name, so a Tag always
// holds a tag. Only the zero Tag holds none.
//
// Tags are comparable: v.Tag() == haus.MustTag("None").
type Tag struct {
	name string
}

// shape is what a container records when it is built (spec §7.2): its length,
// the characters of its canonical form, each part as often as it is written,
// and its depth, counted as for values built in code (a record payload
// Tag { … } is one level; an empty container is a level). The length stops at
// the largest uint32. A zero shape is that of an empty container.
type shape struct {
	length uint32
	depth  uint32
}

// Must returns v, and panics if err isn't nil. It is for values known when
// the program is written:
//
//	name := haus.Must(haus.NewString("Ada"))
func Must[V any](v V, err error) V {
	if err != nil {
		panic("haus: " + err.Error())
	}
	return v
}

// ── scalars ──────────────────────────────────────────────────

// NewString returns s as a string value. It fails with cannot-encode if s
// isn't valid UTF-8 (spec §11: a string with an unpaired surrogate or other
// bytes that aren't UTF-8), and with text-too-long if it is longer than the
// text limit written out (see [Limits.MaxTextLength]).
func NewString(s string) (String, error) { return Builder{}.NewString(s) }

// String returns the string's text.
func (s String) String() string { return s.s }

// Len returns the length of the string in bytes of UTF-8.
func (s String) Len() int { return len(s.s) }

// NewBytes returns a byte string holding a copy of b. It fails with
// text-too-long if it is longer than the text limit written out: two
// characters for each byte.
func NewBytes(b []byte) (Bytes, error) { return Builder{}.NewBytes(b) }

// Bytes returns a copy of the bytes.
func (b Bytes) Bytes() []byte { return []byte(b.s) }

// Len returns the number of bytes.
func (b Bytes) Len() int { return len(b.s) }

// At returns the i-th byte. It panics if i is out of range.
func (b Bytes) At(i int) byte { return b.s[i] }

// NewTag returns the tag name. It fails with the code invalid-tag if name
// doesn't match [A-Z][A-Za-z0-9_]* (also for bytes that aren't UTF-8: the
// tag rule is checked first), and with text-too-long if it is longer than
// the text limit written out.
func NewTag(name string) (Tag, error) { return Builder{}.NewTag(name) }

// MustTag is like [NewTag] but panics if name isn't a tag. It is for tags
// known when the program is written, such as MustTag("Some").
func MustTag(name string) Tag {
	t, err := NewTag(name)
	if err != nil {
		panic("haus.MustTag: " + err.Error())
	}
	return t
}

// String returns the tag's name, such as "Some"; "" for the zero Tag.
func (t Tag) String() string { return t.name }

// IsZero reports whether t is the zero Tag, which holds no tag.
func (t Tag) IsZero() bool { return t.name == "" }

// ParseNumber reads a number literal (spec §3), such as "19.90", "-1e10",
// "0xFF" or "1_000", normalized as the parser does ("255" for "0xFF"). It
// fails with invalid-number for text that isn't a number literal, and with
// number-too-long or exponent-too-large for a number beyond the default
// number limits (spec §7), measured on its normalized literal: "0x" with 840
// "f"s has more than 1000 decimal digits.
func ParseNumber(literal string) (Number, error) { return Builder{}.ParseNumber(literal) }

// NumberFromInt returns the integer n as a Number.
func NumberFromInt(n int64) Number {
	return Number{lit: big.NewInt(n).String()}
}

// NumberFromBigInt returns the integer n as a Number; a nil n is 0. It fails
// with number-too-long for an integer of more than 1000 characters (spec §7).
func NumberFromBigInt(n *big.Int) (Number, error) { return Builder{}.NumberFromBigInt(n) }

// String returns the normalized literal, as in the canonical form: "255",
// "19.90", "-0", "1e5".
func (n Number) String() string {
	if n.lit == "" {
		return "0"
	}
	return n.lit
}

// IsInteger reports whether the literal has neither a fraction nor an
// exponent. 1e2 and 1.0 are not integers in this sense: notation is part of a
// haus number (spec §2), and whether 1.0 is an integer is up to a schema.
func (n Number) IsInteger() bool {
	for i := 0; i < len(n.lit); i++ {
		if c := n.lit[i]; c == '.' || c == 'e' {
			return false
		}
	}
	return true
}

// BigInt returns the number as a big.Int when [Number.IsInteger] holds.
func (n Number) BigInt() (*big.Int, bool) {
	if !n.IsInteger() {
		return nil, false
	}
	return new(big.Int).SetString(n.String(), 10)
}

// ── containers ───────────────────────────────────────────────

// NewArray returns an array of copies of the items, in order. It fails with
// cannot-encode for a nil item or the zero [Variant], nesting-too-deep for
// an array deeper than the default depth limit (spec §7, 256, counted as
// for values built in code), and text-too-long for one that is longer than
// the text limit written out: items that share parts can't make an array
// that would be exponentially larger than it is in memory.
func NewArray(items ...Value) (Array, error) { return Builder{}.NewArray(items...) }

// Len returns the number of items.
func (a Array) Len() int { return len(a.items) }

// At returns the i-th item. It panics if i is out of range.
func (a Array) At(i int) Value { return a.items[i] }

// All iterates over the items with their indexes.
func (a Array) All() iter.Seq2[int, Value] { return slices.All(a.items) }

// Values iterates over the items.
func (a Array) Values() iter.Seq[Value] { return slices.Values(a.items) }

// Items returns a copy of the items.
func (a Array) Items() []Value { return slices.Clone(a.items) }

// NewRecord builds a record from fields, in order. It fails with the code
// duplicate-key if two fields have the same key, cannot-encode for a key that
// isn't valid UTF-8 or a nil value (or the zero [Variant]), and, as
// [NewArray], nesting-too-deep and text-too-long.
func NewRecord(fields ...Field) (Record, error) { return Builder{}.NewRecord(fields...) }

// has reports whether one of the first n fields has the key.
func (r Record) has(key string, n int) bool {
	if r.index != nil {
		_, ok := r.index[key]
		return ok
	}
	for _, f := range r.fields[:n] {
		if f.Key == key {
			return true
		}
	}
	return false
}

// Len returns the number of fields.
func (r Record) Len() int { return len(r.fields) }

// Get returns the value of the field with the key, and whether there is one.
func (r Record) Get(key string) (Value, bool) {
	if r.index != nil {
		i, ok := r.index[key]
		if !ok {
			return nil, false
		}
		return r.fields[i].Value, true
	}
	for _, f := range r.fields {
		if f.Key == key {
			return f.Value, true
		}
	}
	return nil, false
}

// At returns the i-th field, in order. It panics if i is out of range.
func (r Record) At(i int) Field { return r.fields[i] }

// Fields returns a copy of the fields, in order.
func (r Record) Fields() []Field { return slices.Clone(r.fields) }

// All iterates over the fields in order.
func (r Record) All() iter.Seq2[string, Value] {
	return func(yield func(string, Value) bool) {
		for _, f := range r.fields {
			if !yield(f.Key, f.Value) {
				return
			}
		}
	}
}

// NewVariant returns the variant tag(args…): a tag alone without
// arguments, and a record payload, Tag { … }, with one [Record] argument.
// It fails with cannot-encode for the zero [Tag], a nil argument or the
// zero Variant, and, as [NewArray], nesting-too-deep and text-too-long.
func NewVariant(tag Tag, args ...Value) (Variant, error) { return Builder{}.NewVariant(tag, args...) }

// Tag returns the variant's tag.
func (v Variant) Tag() Tag { return v.tag }

// Len returns the number of arguments: 0 for a tag alone, 1 for a record
// payload.
func (v Variant) Len() int { return len(v.args) }

// Arg returns the i-th argument. It panics if i is out of range.
func (v Variant) Arg(i int) Value { return v.args[i] }

// Args returns a copy of the arguments.
func (v Variant) Args() []Value { return slices.Clone(v.args) }

// All iterates over the arguments with their indexes.
func (v Variant) All() iter.Seq2[int, Value] { return slices.All(v.args) }

// Payload returns the record of a record payload, Tag { … }, and whether
// the variant has one: a single [Record] argument.
func (v Variant) Payload() (Record, bool) {
	if len(v.args) != 1 {
		return Record{}, false
	}
	r, ok := v.args[0].(Record)
	return r, ok
}

// Kind returns KindString.
func (String) Kind() Kind { return KindString }

// Kind returns KindBytes.
func (Bytes) Kind() Kind { return KindBytes }

// Kind returns KindArray.
func (Array) Kind() Kind { return KindArray }

// Kind returns KindNumber.
func (Number) Kind() Kind { return KindNumber }

// Kind returns KindRecord.
func (Record) Kind() Kind { return KindRecord }

// Kind returns KindVariant.
func (Variant) Kind() Kind { return KindVariant }

func (String) isValue()  {}
func (Bytes) isValue()   {}
func (Array) isValue()   {}
func (Number) isValue()  {}
func (Record) isValue()  {}
func (Variant) isValue() {}

// ── length and depth (spec §7) ───────────────────────────────

// add is a + b, stopping at the largest uint32.
func add(a, b uint32) uint32 {
	if s := a + b; s >= a {
		return s
	}
	return math.MaxUint32
}

// lengthOfInt is n as the length of a value.
func lengthOfInt(n int) uint32 { return uint32(min(uint64(n), math.MaxUint32)) }

// lengthOf returns the length of a value: the characters of its canonical
// form (spec §7.2, §12).
func lengthOf(v Value) uint32 {
	switch v := v.(type) {
	case Number:
		return lengthOfInt(max(len(v.lit), 1))
	case String:
		return lengthOfInt(quotedLength(v.s))
	case Bytes:
		return lengthOfInt(bytesLength(v.s))
	case Array:
		return max(v.length, 2)
	case Record:
		return max(v.length, 2)
	case Variant:
		return v.length
	}
	return 0
}

// bytesLength is the characters of a byte string literal, x"…".
func bytesLength(s string) int { return len(`x""`) + 2*len(s) }

// quotedLength is the characters of s as a "…" string with the fewest
// escapes.
func quotedLength(s string) int {
	n := 2
	for i := 0; ; {
		run := skipPlainASCII(s, i)
		n += run - i
		if i = run; i == len(s) {
			return n
		}
		for end := min(i+8, len(s)); i < end; i++ {
			switch c := s[i]; {
			case c&0xC0 == 0x80: // within a character
			case !quoteStop[c]:
				n++
			case c == '"' || c == '\\' || c == '\n' || c == '\r' || c == '\t':
				n += 2
			case c < 0x10:
				n += len(`\u{1}`)
			case c < 0x20 || c == del:
				n += len(`\u{1B}`)
			case c == c1Lead || c == bidiLead:
				r, _ := utf8.DecodeRuneInString(s[i:])
				switch {
				case !needsEscape(r):
					n++
				case c == c1Lead:
					n += len(`\u{9B}`)
				default:
					n += len(`\u{2028}`)
				}
			default:
				n++
			}
		}
	}
}

// depthOf returns the depth of a value, counted as for values built in code
// (spec §7): 0 for a scalar and a tag alone, one more than the deepest part
// for a container, 1 for an empty one; a record payload is one level.
func depthOf(v Value) uint32 {
	switch v := v.(type) {
	case Array:
		return max(v.depth, 1)
	case Record:
		return max(v.depth, 1)
	case Variant:
		return v.depth
	}
	return 0
}

// shapeOf returns the length and the depth of a value.
func shapeOf(v Value) shape { return shape{length: lengthOf(v), depth: depthOf(v)} }

// hold counts a part in s, the length of a container's parts together and the
// depth of the deepest.
func (s *shape) hold(part shape) {
	s.length = add(s.length, part.length)
	s.depth = max(s.depth, part.depth)
}

// holdKey counts a key, written with width characters, and its colon.
func (s *shape) holdKey(width int) { s.length = add(s.length, lengthOfInt(width+1)) }

// around is the shape of a container with n parts, s together.
func (s shape) around(n int) shape {
	return shape{length: add(s.length, brackets(n)), depth: add(s.depth, 1)}
}

// itemsShape is the shape of a container of the items: an array, or the
// arguments of a payload.
func itemsShape(items []Value) shape {
	var parts shape
	for _, x := range items {
		parts.hold(shapeOf(x))
	}
	return parts.around(len(items))
}

func recordShape(fields []Field) shape {
	var parts shape
	for _, f := range fields {
		parts.holdKey(keyWidth(f.Key))
		parts.hold(shapeOf(f.Value))
	}
	return parts.around(len(fields))
}

// brackets is the length of a container's brackets and the commas between
// its n entries.
func brackets(n int) uint32 { return lengthOfInt(2 + max(n-1, 0)) }

// mkArray is an array of the items, which it keeps: they must be values.
func mkArray(items []Value) Array {
	return Array{items: items, shape: itemsShape(items)}
}

// mkRecord is a record of fields with distinct keys and values, which it
// keeps, with their index (nil to build one if needed).
func mkRecord(fields []Field, index map[string]int) Record {
	if index == nil && len(fields) >= indexFrom {
		index = make(map[string]int, len(fields))
		for i, f := range fields {
			index[f.Key] = i
		}
	}
	return Record{fields: fields, index: index, shape: recordShape(fields)}
}

// mkVariant is the variant tag(args…), which it keeps: tag must be a tag,
// and args values.
func mkVariant(tag string, args []Value) Variant {
	if len(args) == 0 {
		return variantOf(tag, nil, shape{})
	}
	return variantOf(tag, args, payloadShape(args, itemsShape(args)))
}

// payloadShape is the shape of a payload, which has the shape inParens as
// (args…): a single record is written Tag { … }, the payload's one level.
func payloadShape(args []Value, inParens shape) shape {
	if len(args) == 1 && args[0].Kind() == KindRecord {
		return shapeOf(args[0])
	}
	return inParens
}

// variantOf is mkVariant for a payload of the shape given.
func variantOf(tag string, args []Value, payload shape) Variant {
	payload.length = add(payload.length, lengthOfInt(len(tag)))
	return Variant{tag: Tag{name: tag}, args: args, shape: payload}
}

// mustBeValue panics for a nil value or the zero Variant, which the writers
// and the canonical form are given only by a program that made them without
// the constructors (see [Value]).
func mustBeValue(v Value) {
	if checkPart(v) != nil {
		panic("haus: a nil Value or the zero Variant, which is no haus value")
	}
}
