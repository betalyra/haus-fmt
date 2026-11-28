package schema

import (
	"fmt"
	"log/slog"
	"time"

	haus "github.com/betalyra/haus-fmt/go"
)

// Codec chooses the host type of a named type without arguments (spec
// §13.4), selected by the type's id. A codec runs after the type's schema
// and its package's rule: it can reject more values, never fewer; it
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

// codecFor returns the codec for a named type without arguments, or nil: a
// type of the schema's files and packages, of std/time, or of the prelude
// (a codec for prelude#Decimal applies to every Decimal, spec §13.4).
func codecFor(codecs map[string]Codec, t *typ) Codec {
	switch {
	case len(codecs) == 0:
		return nil
	case t.kind == kRef && len(t.inst.args) == 0:
		return codecs[t.inst.id]
	case t.kind == kTime:
		return codecs["std/time#"+t.name]
	}
	if id, ok := preludeIDs[t.kind]; ok {
		return codecs[id]
	}
	return nil
}

// preludeIDs are the ids of the prelude's types without parameters, by
// kind: prelude#Decimal.
var preludeIDs = func() map[kind]string {
	m := map[kind]string{}
	for name, k := range builtins {
		m[k] = "prelude#" + name
	}
	return m
}()

func (w *walker) applyCodec(codec Codec, v haus.Value, changed bool) (haus.Value, bool, error) {
	if w.writing {
		return nil, false, errTwoPasses
	}
	if _, err := codec.Decode(v); err != nil {
		if w.encoding { // spec §13.4, codecs.rules.encode-rejected
			return nil, false, w.fail(haus.CodeCannotEncode, "%s rejects the value: %s", codec.TypeID(), messageOf(err))
		}
		return nil, false, codecRejected(codec, err, pathString(w.path))
	}
	return v, changed, nil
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
		if id, ok := preludeIDs[body.kind]; ok {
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
// data is the same as for a.
type Secret[T any] struct {
	// A pointer, which fmt shows as an address where it can't call Format
	// (a secret inside a struct's unexported fields).
	hidden *T
}

// NewSecret wraps a value.
func NewSecret[T any](v T) Secret[T] { return Secret[T]{&v} }

// Reveal returns the value; the zero value of T for the zero Secret.
func (s Secret[T]) Reveal() T {
	if s.hidden == nil {
		var zero T
		return zero
	}
	return *s.hidden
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
