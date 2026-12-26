package schema

import (
	"cmp"
	"slices"
	"strings"
)

// Resolved types: what a schema means once its names are looked up, its
// imports loaded and its generic types applied (spec §14, §15). Named types
// are instances, shared by every use; a reference to one is a typ of kind
// kRef, which decoding follows to the instance's resolved body in one step.

// kind is the kind of a resolved type.
type kind uint8

const (
	kString kind = iota + 1
	kBytes
	kBool
	kDecimal
	kInt
	kInt8
	kInt16
	kInt32
	kInt64
	kUInt8
	kUInt16
	kUInt32
	kUInt64
	kFloat32
	kFloat64
	kAny
	kTime    // a std/time type: name
	kArray   // elem
	kMap     // elem
	kMaybe   // elem
	kSecret  // elem
	kRecord  // rec
	kVariant // vrt (Result too, as closed < Err e | Ok a >)
	kRef     // inst: a named type
	kParam   // name: a type parameter, only in the template of a generic type
)

// builtins are the prelude's types without parameters.
var builtins = map[string]kind{
	"String": kString, "Bytes": kBytes, "Bool": kBool, "Decimal": kDecimal,
	"Int": kInt, "Int8": kInt8, "Int16": kInt16, "Int32": kInt32, "Int64": kInt64,
	"UInt8": kUInt8, "UInt16": kUInt16, "UInt32": kUInt32, "UInt64": kUInt64,
	"Float32": kFloat32, "Float64": kFloat64, "Any": kAny,
}

// builtinNames is the name of each builtin kind.
var builtinNames = func() map[kind]string {
	m := map[kind]string{}
	for name, k := range builtins {
		m[k] = name
	}
	return m
}()

// typ is a resolved type.
type typ struct {
	kind kind
	name string // kTime, kParam
	elem *typ   // kArray, kMap, kMaybe, kSecret
	rec  *recordType
	vrt  *variantType
	inst *instance // kRef
	id   int32     // its number, for the types that the schema makes (see maker)
	// jsonNull is set for a kMaybe whose schema-based JSON writes None as
	// null (spec §16.3); see markJSONNull.
	jsonNull bool
	// private is set for a type that is a Secret or has one below it, at any
	// depth and through names (spec §15, "Secrets"): a value it doesn't
	// accept may be that secret.
	private bool
}

// recordType is { … } or closed { … }.
type recordType struct {
	closed   bool
	fields   []fieldType
	lookup   lookup
	required []int32 // the indexes of the fields that aren't optional
}

// lookup finds a field or case among many by its name: the schema's names
// have numbers, so that a type that lists a name again, copied by a spread or
// an instance, reads and hashes nothing again.
type lookup struct {
	names  *names
	sorted []numbered // by number; nil for few names, which are compared in turn
}

// numbered is the number of a name, and its place among a type's.
type numbered struct{ name, at int32 }

// indexFrom is the number of fields or cases from which lookups go by number.
const indexFrom = 9

func newLookup(n int, names *names, name func(i int) int32) lookup {
	if n < indexFrom {
		return lookup{}
	}
	sorted := make([]numbered, n)
	for i := range sorted {
		sorted[i] = numbered{name(i), int32(i)}
	}
	slices.SortFunc(sorted, func(a, b numbered) int { return cmp.Compare(a.name, b.name) })
	return lookup{names, sorted}
}

// find is the place of name, or -1.
func (l *lookup) find(name string) int {
	number, ok := l.names.number[name]
	if !ok {
		return -1
	}
	i, ok := slices.BinarySearchFunc(l.sorted, number, func(x numbered, n int32) int { return cmp.Compare(x.name, n) })
	if !ok {
		return -1
	}
	return int(l.sorted[i].at)
}

// newRecord is a record whose fields' names are among names.
func newRecord(closed bool, fields []fieldType, names *names) *recordType {
	r := &recordType{closed: closed, fields: fields,
		lookup: newLookup(len(fields), names, func(i int) int32 { return fields[i].name })}
	for i := range fields {
		if !fields[i].optional {
			r.required = append(r.required, int32(i))
		}
	}
	return r
}

// field returns the field key, or nil.
func (r *recordType) field(key string) *fieldType {
	next := 0
	return r.fieldAt(key, &next)
}

// fieldsAhead is how many fields fieldAt looks at before it looks a key up.
const fieldsAhead = 6

// fieldAt is field for the fields of a value in turn: *next is the index
// after the last field found, from which on the next key is looked for first
// (values often have their fields in the schema's order, without some of
// the optional ones).
func (r *recordType) fieldAt(key string, next *int) *fieldType {
	for i := *next; i < min(*next+fieldsAhead, len(r.fields)); i++ {
		if r.fields[i].key == key {
			*next = i + 1
			return &r.fields[i]
		}
	}
	if r.lookup.sorted != nil {
		if i := r.lookup.find(key); i >= 0 {
			*next = i + 1
			return &r.fields[i]
		}
		return nil
	}
	for i := range r.fields {
		if r.fields[i].key == key {
			*next = i + 1
			return &r.fields[i]
		}
	}
	return nil
}

type fieldType struct {
	key        string
	written    string // the key as the writers write it: bare, or quoted
	typ        *typ
	deprecated *deprecated
	name       int32 // the key's number among the schema's names
	optional   bool
}

// deprecated is @deprecated or @deprecated("why") (spec §14).
type deprecated struct {
	why string
}

// variantType is < … > or closed < … >.
type variantType struct {
	open   bool
	cases  []caseType
	lookup lookup
	// enum is set for a closed variant whose tags have no payload: its
	// schema-based JSON is the tag as a string (spec §16.3).
	enum bool
}

// newVariant is a variant whose cases' tags are among names.
func newVariant(open bool, cases []caseType, names *names) *variantType {
	v := &variantType{open: open, cases: cases, enum: !open,
		lookup: newLookup(len(cases), names, func(i int) int32 { return cases[i].name })}
	for _, c := range cases {
		if c.payload != payloadNone {
			v.enum = false
		}
	}
	return v
}

// caseOf returns the case of tag, or nil: dispatch is one lookup (§9.8).
func (v *variantType) caseOf(tag string) *caseType {
	if v.lookup.sorted != nil {
		if i := v.lookup.find(tag); i >= 0 {
			return &v.cases[i]
		}
		return nil
	}
	for i := range v.cases {
		if v.cases[i].tag == tag {
			return &v.cases[i]
		}
	}
	return nil
}

// payloadKind is what a tag takes (spec §15, "Variants").
type payloadKind uint8

const (
	payloadNone       payloadKind = iota // Tag
	payloadRecord                        // Tag { … }: one record
	payloadNamed                         // Tag R, R a named type that is a record: a record case too
	payloadPositional                    // Tag A B: exactly these values
)

type caseType struct {
	tag        string
	name       int32 // the tag's number among the schema's names
	payload    payloadKind
	rec        *recordType // payloadRecord
	named      *typ        // payloadNamed
	items      []*typ      // payloadPositional
	deprecated *deprecated
}

// instance is a named type applied to arguments: its body with the
// parameters replaced.
type instance struct {
	name string
	id   string // the type's id (spec §13.3): @haus-fmt/money@1#Money
	args []*typ
	body *typ
	// resolved is where the names from body lead: never a kRef. last is the
	// instance whose body it is.
	resolved *typ
	last     *instance
	// stream is set for `type Events = Stream Event`: a file of bodies.
	stream bool
	idx    int // its index among the schema's instances
	// lang is the type's rule written in the rule language
	// (spec/rules.md), compiled; nil if it has none.
	lang *typeRule
	// codec is the application's codec for the type, and coded the next
	// instance with one among those that body leads to; nil if there is none.
	codec Codec
	coded *instance
}

// ruled is the instance among those that t leads to that has a rule, or nil.
// A rule is written with a variant, so only the last name can have one.
func ruled(t *typ) *instance {
	if t.kind == kRef && t.inst.last.lang != nil {
		return t.inst.last
	}
	return nil
}

// resolve follows references to the type they stand for.
func resolve(t *typ) *typ {
	if t.kind == kRef {
		return t.inst.resolved
	}
	return t
}

// describe is a short description of a type, as in a schema: Array Line,
// Maybe Int, one of A, B (for messages; bounded). Arguments nested deeper
// than a few levels are left out (P (P (P … …) …) …): they can be shared, so
// written in full they could double at every level.
func describe(t *typ) string { return describeAt(t, 0) }

func describeAt(t *typ, depth int) string {
	switch t.kind {
	case kTime, kParam:
		return quote(t.name)
	case kArray:
		return "Array " + atom(t.elem, depth)
	case kMap:
		return "Map " + atom(t.elem, depth)
	case kMaybe:
		return "Maybe " + atom(t.elem, depth)
	case kSecret:
		return "Secret " + atom(t.elem, depth)
	case kRecord:
		return "a record"
	case kVariant:
		return tags(t.vrt)
	case kRef:
		name := quote(t.inst.name)
		if len(t.inst.args) == 0 {
			return name
		}
		if depth > 2 {
			return name + " …"
		}
		args := make([]string, len(t.inst.args))
		for i, a := range t.inst.args {
			args[i] = "…"
			if depth < 2 {
				args[i] = atom(a, depth+1)
			}
		}
		s := name + " " + strings.Join(args, " ")
		if len(s) > 80 {
			return name + " …"
		}
		return s
	}
	return builtinNames[t.kind]
}

func atom(t *typ, depth int) string {
	d := describeAt(t, depth)
	if strings.Contains(d, " ") && !strings.HasPrefix(d, "one of") && d != "a record" && d != "any tag" {
		return "(" + d + ")"
	}
	return d
}

// tags lists the tags of a variant, for messages: one of A, B, or any tag
// for < >.
func tags(v *variantType) string {
	names := make([]string, 0, min(len(v.cases), 7))
	for i, c := range v.cases {
		if i == 6 {
			return "one of " + strings.Join(names, ", ") + ", …"
		}
		names = append(names, quote(c.tag))
	}
	if len(names) == 0 {
		return "any tag"
	}
	return "one of " + strings.Join(names, ", ")
}
