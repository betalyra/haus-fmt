package schema

import (
	"fmt"
	"log/slog"
	"slices"
	"strings"
	"time"

	haus "github.com/betalyra/haus-fmt/go"
)

// Codec chooses the host type of a named type without arguments (spec
// §13.4), selected by the type's id. A codec runs after the type's schema,
// its rule included, and carries no rules: it can reject more values, never
// fewer; it
// encodes back to the type's values, so that decode, encode, decode is the
// same as decode; and it never changes what a value means. Codecs are part
// of the application, not of the schema: a compile is given them
// ([WithCodec]).
type Codec interface {
	// TypeID is the id of the type the codec is for (spec §13.3):
	// std/time#Instant, @haus-fmt/money@1#Money.
	TypeID() string
	// Decode turns a value the type's schema decoded into the host value,
	// or rejects it with an error of the application's own: decoding
	// reports codec-rejected, with the type's id in [haus.Error.Type] and
	// that error as its [haus.Error.Cause] (errors.As and errors.Is reach
	// it), and the cause's message as its own.
	Decode(v haus.Value) (any, error)
	// Encode turns a host value back into a value of the type.
	Encode(x any) (haus.Value, error)
}

// NewCodec makes a [Codec] for the type with the id from two functions on
// the host type T.
func NewCodec[T any](id string, decode func(haus.Value) (T, error), encode func(T) (haus.Value, error)) Codec {
	return funcCodec[T]{id, decode, encode}
}

// NewCodecFor makes a [Codec] for the type called name in the schema it is
// compiled with (one its entry file defines or imports), whatever the
// type's id: for the types of your own files, so that no file path is
// written in code. A compile resolves the name to the type's id
// (./shared/money#Money), which its errors then carry; a name the schema
// doesn't have is a mistake of the program's configuration (an error
// without a code). Before a compile, TypeID returns the name.
//
//	cents := schema.NewCodecFor("Money", toCents, fromCents)
//	s, err := schema.Compile(sources, schema.WithCodec(cents))
func NewCodecFor[T any](name string, decode func(haus.Value) (T, error), encode func(T) (haus.Value, error)) Codec {
	return namedCodec{funcCodec[T]{name, decode, encode}, name}
}

// namedCodec is a codec for a type by its name in the schema compiled.
type namedCodec struct {
	Codec
	name string
}

// resolvedCodec is a codec given by a type's name, with the type's id.
type resolvedCodec struct {
	Codec
	id string
}

func (c resolvedCodec) TypeID() string { return c.id }

// byName resolves the codecs given by a type's name (NewCodecFor) to the
// types of s's entry file.
func byName(codecs []Codec, s *Schema) ([]Codec, error) {
	out := slices.Clone(codecs)
	for i, c := range out {
		n, ok := c.(namedCodec)
		if !ok {
			continue
		}
		d, ok := s.Definition(n.name)
		if !ok {
			return nil, fmt.Errorf("schema: a codec for the type %s, but the schema has no type of that name (it neither defines nor imports one)", n.name)
		}
		out[i] = resolvedCodec{n.Codec, d.ID}
	}
	return out, nil
}

type funcCodec[T any] struct {
	id     string
	decode func(haus.Value) (T, error)
	encode func(T) (haus.Value, error)
}

func (c funcCodec[T]) TypeID() string { return c.id }

func (c funcCodec[T]) Decode(v haus.Value) (any, error) { return c.decode(v) }

func (c funcCodec[T]) Encode(x any) (haus.Value, error) {
	t, ok := x.(T)
	if !ok {
		return nil, newError(haus.CodeCannotEncode, "%s takes a %T, not a %T", c.id, t, x)
	}
	return c.encode(t)
}

// builtinCodec returns the codec for a type of std/time or of the prelude
// without parameters, or nil (a codec for prelude#Decimal applies to every
// Decimal, spec §13.4).
func builtinCodec(codecs map[string]Codec, t *typ) Codec {
	if t.kind == kTime {
		return codecs["std/time#"+t.name]
	}
	if id := preludeIDs[t.kind]; id != "" {
		return codecs[id]
	}
	return nil
}

// preludeIDs are the ids of the prelude's types without parameters, by
// kind: prelude#Decimal; "" for other kinds.
var preludeIDs = func() (ids [kParam + 1]string) {
	for name, k := range builtins {
		ids[k] = "prelude#" + name
	}
	return ids
}()

// placeCodecs puts each codec on the instances of its type, and on every
// instance the next one that its body leads to, so that a value goes only to
// types that have one.
func (l *loader) placeCodecs(codecs map[string]Codec) {
	if len(codecs) == 0 {
		return
	}
	for _, inst := range l.insts {
		if len(inst.args) == 0 {
			inst.codec = codecs[inst.id]
		}
	}
	// Each instance once: a chain of names from its end.
	done := make([]bool, len(l.insts))
	for _, inst := range l.insts {
		var way []*instance
		for at := inst; !done[at.idx]; at = at.body.inst {
			done[at.idx] = true
			way = append(way, at)
			if at == at.last {
				break
			}
		}
		for _, at := range slices.Backward(way) {
			if at != at.last {
				at.coded = at.body.inst.withCodec()
			}
		}
	}
}

// withCodec is the instance, or the next one its body leads to, with a codec.
func (inst *instance) withCodec() *instance {
	if inst.codec != nil {
		return inst
	}
	return inst.coded
}

// applyCodecs runs the codecs of t, whose resolved form is rt, on the
// decoded value v: those of its names, and then that of the type they lead to.
func (w *walker) applyCodecs(v haus.Value, rt, t *typ) error {
	if t.kind == kRef {
		for inst := t.inst.withCodec(); inst != nil; inst = inst.coded {
			if err := w.applyCodec(inst.codec, v); err != nil {
				return err
			}
		}
	}
	if codec := builtinCodec(w.codecs, rt); codec != nil {
		return w.applyCodec(codec, v)
	}
	return nil
}

func (w *walker) applyCodec(codec Codec, v haus.Value) error {
	if w.writing {
		return errTwoPasses
	}
	if _, err := codec.Decode(v); err != nil {
		if w.encoding { // spec §13.4, codecs.rules.encode-rejected
			return w.fail(haus.CodeCannotEncode, "%s rejects the value: %s", codec.TypeID(), messageOf(err))
		}
		return codecRejected(codec, err, pathString(w.path))
	}
	return nil
}

// codecRejected is the error for a value the application's codec rejected
// with err (spec §13.4): codec-rejected at path, with the codec's type id,
// and err as its cause, whose message the error's is.
func codecRejected(codec Codec, err error, path string) *haus.Error {
	return &haus.Error{Code: haus.CodeCodecRejected, Message: messageOf(err), Path: path,
		Type: codec.TypeID(), Cause: err}
}

// ID returns the type's id (spec §13.3): @haus-fmt/money@1#Money, or
// std/time#Instant for a name that stands for a std/time type.
func (t Type) ID() string {
	if t.t == nil {
		return ""
	}
	return t.t.inst.id
}

// codec returns the codec of the schema for the type itself, or for the
// std/time or prelude type it stands for.
func (t Type) codec() (Codec, error) {
	codecs := t.codecs()
	if c, ok := codecs[t.ID()]; ok {
		return c, nil
	}
	if c, ok := codecs[hostID(t)]; ok {
		return c, nil
	}
	return nil, fmt.Errorf("schema: no codec is set for %s (WithCodec)", hostID(t))
}

// DecodeAs decodes v with the type and then with the type's codec, which
// the schema was compiled with ([WithCodec]): the codec for the type
// itself, or for the std/time or prelude type it stands for. It returns the
// host value. A value of a Secret type inside is given to the codec in full.
func DecodeAs[T any](t Type, v haus.Value, opts ...ValueOption) (T, error) {
	return decodeHost[T](t, func() (Decoded, error) { return t.Decode(v, opts...) })
}

// Decode reads a value of the type from its haus text, as [Type.Parse]
// does, and gives the host value of the type's codec, as [DecodeAs] does:
//
//	order, err := schema.Decode[Order](root, text)
func Decode[T any](t Type, text []byte, opts ...ValueOption) (T, error) {
	return decodeHost[T](t, func() (Decoded, error) { return t.Parse(text, opts...) })
}

// decodeHost decodes with the type, then with the type's codec.
func decodeHost[T any](t Type, decode func() (Decoded, error)) (T, error) {
	var zero T
	codec, err := t.codec()
	if err != nil {
		return zero, err
	}
	out, err := decode()
	if err != nil {
		return zero, err
	}
	x, err := codec.Decode(out.Reveal())
	if err != nil {
		return zero, codecRejected(codec, err, "$")
	}
	host, ok := x.(T)
	if !ok {
		return zero, fmt.Errorf("schema: the codec for %s gives a %T, not a %T", codec.TypeID(), x, zero)
	}
	return host, nil
}

// EncodeFrom encodes a host value with the type's codec and checks the
// result against the type, as [Type.Encode] does. A codec that can't write
// the host value, or doesn't accept it, fails with cannot-encode at the
// type's place, $ (spec §13.4).
func EncodeFrom[T any](t Type, x T, opts ...ValueOption) (haus.Value, error) {
	codec, err := t.codec()
	if err != nil {
		return nil, err
	}
	v, err := codec.Encode(x)
	if err != nil {
		return nil, &haus.Error{Code: haus.CodeCannotEncode, Path: "$",
			Message: fmt.Sprintf("%s can't encode the value: %s", codec.TypeID(), messageOf(err))}
	}
	return t.Encode(v, opts...)
}

// hostID is the id a codec for the type is selected by.
func hostID(t Type) string {
	if t.t == nil {
		return ""
	}
	body := t.t.inst.resolved
	if t.t.inst.body.kind != kRef {
		if body.kind == kTime {
			return "std/time#" + body.name
		}
		if id := preludeIDs[body.kind]; id != "" {
			return id
		}
	}
	return t.t.inst.id
}

// InstantTime is an opt-in codec from std/time's Instant to time.Time,
// which holds the whole range of the type. It keeps the instant and its
// offset, and drops the spelling (spec §13.4): Z and +00:00 both encode
// as Z, and trailing zeros of a fraction are dropped, so encoding gives a
// value that means the same but is not equal (§2), with another hash.
var InstantTime = NewCodec("std/time#Instant",
	func(v haus.Value) (time.Time, error) {
		x, _ := v.(haus.Variant)
		text, _ := x.Arg(0).(haus.String)
		return time.Parse(time.RFC3339Nano, text.String())
	},
	func(t time.Time) (haus.Value, error) {
		if y := t.Year(); y < 0 || y > 9999 {
			return nil, newError(haus.CodeCannotEncode, "the year %d is outside 0000–9999", y)
		}
		return haus.NewVariant(haus.MustTag("Instant"), stringOf(t.Format(time.RFC3339Nano)))
	})

// Secret holds a value that must not end up in logs (spec §15), such as an
// API key: printed, formatted, logged or converted to JSON it shows
// <redacted>, and [Secret.Reveal] gives it out. It is the host type of
// Secret a for typed decoding (a codec's host type, a struct's field); the
// data is the same as for a. In an unexported field of another struct, which
// fmt prints without calling its methods, it shows as an address. Two secrets
// are equal (==, [reflect.DeepEqual]) only if one is a copy of the other.
type Secret[T any] struct {
	// Where fmt can't call Format (in a struct's unexported fields), it shows
	// a function as its address for every verb. A pointer to the value alone
	// it follows for a verb pointers don't have, such as %s.
	hidden *func() T
}

// NewSecret wraps a value.
func NewSecret[T any](v T) Secret[T] {
	hidden := func() T { return v }
	return Secret[T]{&hidden}
}

// Reveal returns the value; the zero value of T for the zero Secret.
func (s Secret[T]) Reveal() T {
	if s.hidden == nil {
		var zero T
		return zero
	}
	return (*s.hidden)()
}

const redacted = "<redacted>"

// String returns <redacted>.
func (Secret[T]) String() string { return redacted }

// GoString returns <redacted>, for %#v.
func (Secret[T]) GoString() string { return redacted }

// Format writes <redacted> for every verb.
func (Secret[T]) Format(f fmt.State, _ rune) { _, _ = f.Write([]byte(redacted)) }

// MarshalJSON writes "<redacted>".
func (Secret[T]) MarshalJSON() ([]byte, error) { return []byte(`"` + redacted + `"`), nil }

// MarshalText writes <redacted>.
func (Secret[T]) MarshalText() ([]byte, error) { return []byte(redacted), nil }

// LogValue logs <redacted> with log/slog.
func (Secret[T]) LogValue() slog.Value { return slog.StringValue(redacted) }

// ── checking the codecs of a compile ─────────────────────────

// checkCodecs checks the codecs a compile is given (spec/packages.md §7):
// one per id, and none for a type that can't have one (a generic type, a
// Stream definition), each a mistake of the program's configuration with no
// code; and returns them by id, with the unused-codec warning for each whose
// id no type of the schema has.
func (l *loader) checkCodecs(codecs []Codec, ids map[string]bool) (map[string]Codec, []*haus.Error, error) {
	byID := map[string]Codec{}
	for _, c := range codecs {
		id := c.TypeID()
		if _, dup := byID[id]; dup {
			return nil, nil, fmt.Errorf("schema: two codecs for the type %s", id)
		}
		byID[id] = c
	}
	// Types that can't have a codec.
	cannot := map[string]string{}
	for name, n := range generic {
		cannot["prelude#"+name] = fmt.Sprintf("%s takes %d type parameter%s: a codec is for a named type without parameters", name, n, plural(n))
	}
	for u, unit := range l.units {
		for d, def := range unit.file.types {
			id := l.defID(u, d)
			if len(def.params) > 0 {
				cannot[id] = fmt.Sprintf("%s takes type parameters: a codec is for a named type without parameters", def.name)
				continue
			}
			inst := l.template(u, d)
			if inst.stream {
				item := "its items' type"
				if inst.body != nil && inst.body.kind == kRef {
					item = inst.body.inst.name
				}
				cannot[id] = fmt.Sprintf("%s is a Stream: set the codec for %s", def.name, item)
			}
		}
	}
	var warnings []*haus.Error
	for _, id := range slices.Sorted(func(yield func(string) bool) {
		for id := range byID {
			if !yield(id) {
				return
			}
		}
	}) {
		if why, ok := cannot[id]; ok {
			return nil, nil, fmt.Errorf("schema: a codec for %s never runs: %s", id, why)
		}
		if !ids[id] && !standardID(id) {
			warnings = append(warnings, &haus.Error{Code: haus.CodeUnusedCodec, Message: fmt.Sprintf(
				"a codec is set for %s, but no type has that id: it never runs, and its values are checked for their shape only", id)})
		}
	}
	return byID, warnings, nil
}

func plural(n int) string {
	if n == 1 {
		return ""
	}
	return "s"
}

// standardID reports whether id is the id of a type of the prelude or of
// a standard module.
func standardID(id string) bool {
	if name, ok := strings.CutPrefix(id, "prelude#"); ok {
		_, builtin := builtins[name]
		return builtin
	}
	if name, ok := strings.CutPrefix(id, "std/time#"); ok {
		return stdTime[name]
	}
	module, name, ok := strings.Cut(strings.TrimPrefix(id, "std/"), "#")
	return ok && strings.HasPrefix(id, "std/") && slices.Contains(stdTypes()[module], name)
}
