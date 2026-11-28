package haus

import (
	"fmt"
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
// §7, and fail with the code of the mistake. Once a value exists, writing
// it ([FormatValue], [ToHausJSON]), its canonical form, hash, equality and
// order ([Canonical], [Hash], [Equals], [Compare]) can't fail.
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

// shape is what a container records when it is built (spec §7): its size,
// the number of values it is written as (itself and every value inside it,
// each as often as it is written), and its depth, counted as for values built
// in code (a record payload Tag { … } is one level; an empty container is a
// level). Both saturate at the largest uint32. A zero shape is that of an
// empty container: size 1, depth 1 (0 for a variant without arguments).
type shape struct {
	size  uint32
	depth uint32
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
// bytes that aren't UTF-8), and with string-too-long if it has more code
// points than the default string limit (spec §7, 16 Mi).
func NewString(s string) (String, error) {
	if !utf8.ValidString(s) {
		return String{}, newError(CodeCannotEncode, "a string that isn't valid UTF-8")
	}
	if len(s) > DefaultMaxStringLength && utf8.RuneCountInString(s) > DefaultMaxStringLength {
		return String{}, newError(CodeStringTooLong, fmt.Sprintf("a string of more than %d characters, the string limit", DefaultMaxStringLength))
	}
	return String{s}, nil
}

// String returns the string's text.
func (s String) String() string { return s.s }

// Len returns the length of the string in bytes of UTF-8.
func (s String) Len() int { return len(s.s) }

// NewBytes returns a byte string holding a copy of b. It fails with
// string-too-long if b is written with more characters between its quotes
// (two per byte) than the default string limit (spec §7).
func NewBytes(b []byte) (Bytes, error) {
	if 2*len(b) > DefaultMaxStringLength {
		return Bytes{}, newError(CodeStringTooLong, fmt.Sprintf("a byte string of %d bytes, more than the string limit of %d characters", len(b), DefaultMaxStringLength))
	}
	return Bytes{string(b)}, nil
}

// Bytes returns a copy of the bytes.
func (b Bytes) Bytes() []byte { return []byte(b.s) }

// Len returns the number of bytes.
func (b Bytes) Len() int { return len(b.s) }

// At returns the i-th byte. It panics if i is out of range.
func (b Bytes) At(i int) byte { return b.s[i] }

// NewTag returns the tag name. It fails with the code invalid-tag if name
// doesn't match [A-Z][A-Za-z0-9_]* (also for bytes that aren't UTF-8: the
// tag rule is checked first), and with tag-too-long if it is longer than
// the default string limit (spec §7).
func NewTag(name string) (Tag, error) {
	if !isTag(name) {
		return Tag{}, newError(CodeInvalidTag, "the tag "+quoteForMessage(name)+" isn't [A-Z][A-Za-z0-9_]*")
	}
	if len(name) > DefaultMaxStringLength {
		return Tag{}, newError(CodeTagTooLong, fmt.Sprintf("a tag of %d characters, more than the string limit of %d", len(name), DefaultMaxStringLength))
	}
	return Tag{name: name}, nil
}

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
func ParseNumber(literal string) (Number, error) {
	end, norm, e := scanNumber(literal, 0, nil)
	if e != nil {
		return Number{}, newError(e.code, e.msg)
	}
	if end != len(literal) {
		return Number{}, newError(CodeInvalidNumber, "not a number literal: "+quoteForMessage(literal))
	}
	return checkedNumber(norm)
}

// checkedNumber is the normalized literal norm as a Number, within the
// default number limits.
func checkedNumber(norm string) (Number, error) {
	if code, msg := numberLimits(norm, DefaultLimits()); code != "" {
		return Number{}, newError(code, msg)
	}
	return Number{lit: norm}, nil
}

// NumberFromInt returns the integer n as a Number.
func NumberFromInt(n int64) Number {
	return Number{lit: big.NewInt(n).String()}
}

// NumberFromBigInt returns the integer n as a Number; a nil n is 0. It fails
// with number-too-long for an integer of more than 1000 characters (spec §7).
func NumberFromBigInt(n *big.Int) (Number, error) {
	if n == nil {
		return Number{}, nil
	}
	return checkedNumber(n.String())
}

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
// for values built in code), and too-many-nodes for one whose size (the
// values it is written as, each part as often as it occurs) is over the
// node limit (64 Mi): items that share parts can't make an array that would
// be exponentially larger written out.
func NewArray(items ...Value) (Array, error) {
	if err := checkParts(items); err != nil {
		return Array{}, err
	}
	a := mkArray(slices.Clone(items))
	return a, checkShape(a.shape, "an array")
}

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
// isn't valid UTF-8 or a nil value (or the zero [Variant]), key-too-long for
// a key longer than the default string limit, and, as [NewArray],
// nesting-too-deep and too-many-nodes.
func NewRecord(fields ...Field) (Record, error) {
	r := Record{fields: slices.Clone(fields)}
	if len(fields) >= indexFrom {
		r.index = make(map[string]int, len(fields))
	}
	for i, f := range r.fields {
		if !utf8.ValidString(f.Key) {
			return Record{}, newError(CodeCannotEncode, "a key that isn't valid UTF-8")
		}
		if len(f.Key) > DefaultMaxStringLength && utf8.RuneCountInString(f.Key) > DefaultMaxStringLength {
			return Record{}, newError(CodeKeyTooLong, fmt.Sprintf("a key of more than %d characters, the string limit", DefaultMaxStringLength))
		}
		if err := checkPart(f.Value); err != nil {
			return Record{}, err
		}
		if r.has(f.Key, i) {
			return Record{}, newError(CodeDuplicateKey, "duplicate key "+quoteForMessage(f.Key))
		}
		if r.index != nil {
			r.index[f.Key] = i
		}
	}
	r.shape = recordShape(r.fields)
	return r, checkShape(r.shape, "a record")
}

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
// zero Variant, and, as [NewArray], nesting-too-deep and too-many-nodes.
func NewVariant(tag Tag, args ...Value) (Variant, error) {
	if tag.IsZero() {
		return Variant{}, newError(CodeCannotEncode, "a variant needs a tag: the zero Tag holds none")
	}
	if err := checkParts(args); err != nil {
		return Variant{}, err
	}
	v := mkVariant(tag.name, slices.Clone(args))
	return v, checkShape(v.shape, "a variant")
}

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

// ── size and depth (spec §7) ─────────────────────────────────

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

// checkShape checks a container built in code against the default depth
// and node limits (spec §7).
func checkShape(s shape, what string) error {
	switch {
	case s.depth > DefaultMaxDepth:
		return newError(CodeNestingTooDeep, fmt.Sprintf("%s nested deeper than the limit of %d levels", what, DefaultMaxDepth))
	case s.size > DefaultMaxNodes:
		return newError(CodeTooManyNodes, fmt.Sprintf("%s written as more than %d values, the node limit: its parts share one another", what, DefaultMaxNodes))
	}
	return nil
}

// add is a + b, saturating at the largest uint32.
func add(a, b uint32) uint32 {
	if s := a + b; s >= a {
		return s
	}
	return math.MaxUint32
}

// sizeOf returns the size of a value (spec §7): 1 for a scalar.
func sizeOf(v Value) uint32 {
	switch v := v.(type) {
	case Array:
		return max(v.size, 1)
	case Record:
		return max(v.size, 1)
	case Variant:
		return max(v.size, 1)
	}
	return 1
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

// itemsShape is the shape of a container of the items: an array, or the
// arguments of a payload.
func itemsShape(items []Value) shape {
	s := shape{size: 1}
	var deepest uint32
	for _, x := range items {
		s.size = add(s.size, sizeOf(x))
		deepest = max(deepest, depthOf(x))
	}
	s.depth = add(deepest, 1)
	return s
}

func recordShape(fields []Field) shape {
	s := shape{size: 1}
	var deepest uint32
	for _, f := range fields {
		s.size = add(s.size, sizeOf(f.Value))
		deepest = max(deepest, depthOf(f.Value))
	}
	s.depth = add(deepest, 1)
	return s
}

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
	v := Variant{tag: Tag{name: tag}, args: args}
	switch {
	case len(args) == 0:
		v.shape = shape{size: 1}
	case len(args) == 1 && args[0].Kind() == KindRecord:
		// Tag { … }: the record is the payload's one level.
		r := args[0].(Record)
		v.shape = shape{size: add(1, sizeOf(r)), depth: depthOf(r)}
	default:
		v.shape = itemsShape(args)
	}
	return v
}

// mustBeValue panics for a nil value or the zero Variant, which the writers
// and the canonical form are given only by a program that made them without
// the constructors (see [Value]).
func mustBeValue(v Value) {
	if checkPart(v) != nil {
		panic("haus: a nil Value or the zero Variant, which is no haus value")
	}
}
