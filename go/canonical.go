package haus

import (
	"bytes"
	"crypto/sha256"
	"encoding/hex"
	"io"
	"slices"
	"strings"
)

// Canonical returns the canonical form of a value (spec §12): one exact text,
// so that two values are equal exactly when their canonical forms are
// identical. Records are sorted by key, numbers normalized and in decimal,
// and there is no whitespace outside strings.
//
// It is total: every value has a canonical form, and no limit applies (spec
// §12). A value that exists is within the text limit it was built with (spec
// §7.2), and any depth works: the value is walked with a stack of its
// own, not the call stack, so the depth is bounded only by memory.
func Canonical(v Value) string {
	return string(AppendCanonical(nil, v))
}

// AppendCanonical appends the canonical form of a value to b. See [Canonical].
func AppendCanonical(b []byte, v Value) []byte {
	w := canonicalWriter{output: output{b: b}}
	w.value(v)
	return w.b
}

// CanonicalTo writes the canonical form of a value to w, in pieces: besides
// the value, it holds memory only for the open brackets and the order of the
// keys of the open records. It fails only with w's error.
func CanonicalTo(w io.Writer, v Value) error {
	c := canonicalWriter{output: output{sink: w}}
	c.value(v)
	_, err := c.end()
	return err
}

// Equals reports whether two values are equal (spec §2): numbers by their
// normalized literals, strings by code points, records by their sets of keys
// whatever the order, variants by tag and arguments. It gives the answer the
// canonical forms give (spec §12), computed on the values themselves: parts
// that are the same in memory are equal without looking at them.
//
// Any depth works: the values are walked with a stack of their own, not the
// call stack, so the depth is bounded only by memory.
func Equals(a, b Value) bool {
	mustBeValue(a)
	mustBeValue(b)
	var stack []equalsFrame
	for {
		var f equalsFrame
		switch x := a.(type) {
		case Number:
			y, ok := b.(Number)
			if !ok || x.String() != y.String() {
				return false
			}
		case String:
			if y, ok := b.(String); !ok || x.s != y.s {
				return false
			}
		case Bytes:
			if y, ok := b.(Bytes); !ok || x.s != y.s {
				return false
			}
		case Array:
			y, ok := b.(Array)
			if !ok || len(x.items) != len(y.items) || lengthOf(x) != lengthOf(y) {
				return false
			}
			if !sameItems(x.items, y.items) {
				f = equalsFrame{as: x.items, bs: y.items}
			}
		case Record:
			y, ok := b.(Record)
			if !ok || x.Len() != y.Len() || lengthOf(x) != lengthOf(y) {
				return false
			}
			f = equalsFrame{ra: x, rb: y, record: true}
		case Variant:
			y, ok := b.(Variant)
			if !ok || x.tag != y.tag || len(x.args) != len(y.args) || lengthOf(x) != lengthOf(y) {
				return false
			}
			if !sameItems(x.args, y.args) {
				f = equalsFrame{as: x.args, bs: y.args}
			}
		}
		if f.len() > 0 {
			stack = append(stack, f)
		}
		// The next pair to compare: the next item of the innermost container
		// not done.
		for {
			if len(stack) == 0 {
				return true
			}
			top := &stack[len(stack)-1]
			if top.i < top.len() {
				if top.record {
					field := top.ra.fields[top.i]
					w, ok := top.rb.Get(field.Key)
					if !ok {
						return false
					}
					a, b = field.Value, w
				} else {
					a, b = top.as[top.i], top.bs[top.i]
				}
				top.i++
				break
			}
			stack = stack[:len(stack)-1]
		}
	}
}

// equalsFrame is a pair of containers being compared by [Equals], and the
// index of the next item to compare.
type equalsFrame struct {
	as, bs []Value // arrays or arguments
	ra, rb Record  // records, if record
	record bool
	i      int
}

func (f *equalsFrame) len() int {
	if f.record {
		return f.ra.Len()
	}
	return len(f.as)
}

// sameItems reports whether two slices are the same items in memory, and so
// equal without looking at them.
func sameItems(a, b []Value) bool {
	return len(a) > 0 && len(a) == len(b) && &a[0] == &b[0]
}

// Compare orders values by the bytes of their canonical forms, shorter first
// when one is a prefix of the other (spec §12). It is a total order
// consistent with [Equals], for sorting; it is not numeric order (10 sorts
// before 9). It returns -1, 0 or +1.
func Compare(a, b Value) int {
	if Equals(a, b) {
		return 0
	}
	return bytes.Compare(AppendCanonical(nil, a), AppendCanonical(nil, b))
}

// Hash returns the SHA-256 digest of the canonical form of a value, as 64
// lowercase hex digits (spec §12).
func Hash(v Value) string {
	return HashAll([]Value{v})
}

// HashAll returns the hash of a list of values, such as a whole file (spec
// §12): the SHA-256 digest of their canonical forms joined by ",". A list of
// one value hashes like the value, and the empty list to the digest of the
// empty text. The items of a stream are hashed one by one with [Hash].
func HashAll(vs []Value) string {
	sum := sha256.New()
	w := canonicalWriter{output: output{sink: sum}}
	for i, v := range vs {
		if i > 0 {
			w.b = append(w.b, ',')
		}
		w.value(v)
	}
	_, _ = w.end() // a hash takes all it is given
	return hex.EncodeToString(sum.Sum(nil))
}

// canonicalWriter writes the canonical form.
type canonicalWriter struct {
	output
	stack []canonicalFrame // the containers being written, kept for the next value
}

// canonicalFrame is a container being written: its items (or its fields,
// sorted by key), the next one to write, and its closing bracket.
type canonicalFrame struct {
	items  []Value
	fields []Field
	i      int
	close  byte
}

func (f *canonicalFrame) len() int { return len(f.items) + len(f.fields) }

// value writes v with a stack of its own rather than recursion, so that any
// depth works (spec §12): the depth is bounded only by memory.
func (w *canonicalWriter) value(v Value) {
	mustBeValue(v)
	stack := w.stack[:0]
	defer func() { w.stack = stack[:0] }()
	for {
		if !w.sync() {
			return
		}
		var f canonicalFrame
		switch x := v.(type) {
		case Number:
			w.b = append(w.b, x.String()...)
		case String:
			w.quoted(x.s)
		case Bytes:
			w.bytesLiteral(x.s)
		case Array:
			w.b = append(w.b, '[')
			f = canonicalFrame{items: x.items, close: ']'}
		case Record:
			f = w.openRecord(x)
		case Variant:
			w.text(x.tag.name)
			switch {
			case len(x.args) == 0:
			case len(x.args) == 1 && x.args[0].Kind() == KindRecord:
				f = w.openRecord(x.args[0].(Record))
			default:
				w.b = append(w.b, '(')
				f = canonicalFrame{items: x.args, close: ')'}
			}
		}
		switch {
		case f.close == 0:
		case f.len() == 0:
			w.b = append(w.b, f.close)
		default:
			stack = append(stack, f)
		}
		// The next value to write: the next item of the innermost container
		// not done, after its closing brackets.
		for {
			if len(stack) == 0 {
				return
			}
			top := &stack[len(stack)-1]
			if top.i < top.len() {
				if top.i > 0 {
					w.b = append(w.b, ',')
				}
				if top.fields != nil {
					field := top.fields[top.i]
					w.key(field.Key)
					w.b = append(w.b, ':')
					v = field.Value
				} else {
					v = top.items[top.i]
				}
				top.i++
				break
			}
			w.b = append(w.b, top.close)
			stack = stack[:len(stack)-1]
		}
	}
}

// appendHex appends the bytes of s as lowercase hex digits.
func appendHex(b []byte, s string) []byte {
	const digits = "0123456789abcdef"
	for i := 0; i < len(s); i++ {
		b = append(b, digits[s[i]>>4], digits[s[i]&0xF])
	}
	return b
}

// openRecord writes the { of a record and returns its frame, with its
// fields sorted by key.
func (w *canonicalWriter) openRecord(r Record) canonicalFrame {
	fields := r.fields
	if !slices.IsSortedFunc(fields, compareKeys) {
		fields = slices.Clone(fields)
		slices.SortFunc(fields, compareKeys)
	}
	w.b = append(w.b, '{')
	if fields == nil {
		fields = []Field{}
	}
	return canonicalFrame{fields: fields, close: '}'}
}

// compareKeys orders keys by their UTF-8 bytes, which is code point order.
func compareKeys(a, b Field) int { return strings.Compare(a.Key, b.Key) }
