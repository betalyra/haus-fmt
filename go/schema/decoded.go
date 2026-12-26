package schema

import (
	"encoding/json"
	"fmt"
	"log/slog"

	haus "github.com/betalyra/haus-fmt/go"
)

// Decoded is a value decoded with a schema (spec §15): the value an encoder
// writes back, in which every value of a Secret type stays hidden. A secret
// is not a haus value (spec §15, "decode.secret.not-a-value"): a
// [haus.Value] can't hold one, so the canonical form, the hash, comparing and
// the writers of package haus take the value only when it holds no secret
// ([Decoded.Value]), or when the program reveals its secrets
// ([Decoded.Reveal]).
//
// Printed, formatted, logged or converted to JSON with encoding/json, a
// Decoded is compact haus text, as the canonical form writes each part, with
// the fields in order and each secret as <redacted>:
//
//	{user:"ada",key:<redacted>}
//
// To write it back, encode its revealed value with the option that says so:
// t.Encode(d.Reveal(), schema.RevealSecrets()).
//
// In an unexported field of another struct, which fmt prints without calling
// its methods, a Decoded shows as an address ({0x1023c5a40}), with or without
// a secret inside, never as its value. [reflect.DeepEqual] can't see the value
// either, and is false for any two that aren't the zero Decoded.
//
// The zero Decoded holds nothing.
type Decoded struct {
	hidden func() decoded // a function hides what it holds, as in Secret
}

type decoded struct {
	v       haus.Value
	secrets *secretsIn // nil if v has none
}

func newDecoded(v haus.Value, secrets *secretsIn) Decoded {
	return Decoded{func() decoded { return decoded{v, secrets} }}
}

// secretsIn says where the secrets of a decoded value are: it is one itself,
// or they are in its parts, at the places at (of an array's items, a
// record's fields or a variant's arguments), in order. in has the secrets of
// each of these parts; it is nil while all of them are secrets themselves.
type secretsIn struct {
	itself bool
	at     []int32
	in     []*secretsIn
}

// isSecret is a value of a Secret type.
var isSecret = &secretsIn{itself: true}

// with is s (nil for none yet) and the secrets in, of the part at the place i.
func (s *secretsIn) with(i int, in *secretsIn) *secretsIn {
	if s == nil {
		s = &secretsIn{}
	}
	if s.in == nil && !in.itself {
		s.in = make([]*secretsIn, len(s.at), len(s.at)+1)
		for j := range s.in {
			s.in[j] = isSecret
		}
	}
	if s.at = append(s.at, int32(i)); s.in != nil {
		s.in = append(s.in, in)
	}
	return s
}

// part is the secrets of the part at the place at[n].
func (s *secretsIn) part(n int) *secretsIn {
	if s.in == nil {
		return isSecret
	}
	return s.in[n]
}

// below is the secrets of a value whose part at the place i has the secrets
// s; nil if it has none.
func (s *secretsIn) below(i int) *secretsIn {
	if s == nil {
		return nil
	}
	return (*secretsIn)(nil).with(i, s)
}

// next is the secrets of the part at the place i, nil if it has none, for
// parts asked for in order: asked is how many were found.
func (s *secretsIn) next(i int, asked *int) *secretsIn {
	if *asked < len(s.at) && int(s.at[*asked]) == i {
		*asked++
		return s.part(*asked - 1)
	}
	return nil
}

// held is what d holds: nothing for the zero Decoded.
func (d Decoded) held() decoded {
	if d.hidden == nil {
		return decoded{}
	}
	return d.hidden()
}

// NewDecoded returns v as a value that holds no secret, for code that takes
// Decoded values.
func NewDecoded(v haus.Value) Decoded { return newDecoded(v, nil) }

// Value returns the value and true when it holds no secret; nil and false
// when it does, or for the zero Decoded.
func (d Decoded) Value() (haus.Value, bool) {
	h := d.held()
	if h.secrets != nil || h.v == nil {
		return nil, false
	}
	return h.v, true
}

// HasSecrets reports whether a secret is inside.
func (d Decoded) HasSecrets() bool { return d.held().secrets != nil }

// Secrets returns the places of the secrets inside (spec §15 paths: $.key,
// $.vault["a"]), in the order decoding found them. They name the secrets,
// and show nothing of them.
func (d Decoded) Secrets() []string {
	h := d.held()
	var (
		out  = []string{}
		path []step
		walk func(v haus.Value, s *secretsIn)
	)
	walk = func(v haus.Value, s *secretsIn) {
		if s.itself {
			out = append(out, pathString(path))
			return
		}
		for i, at := range s.at {
			var part haus.Value
			next := step{index: int(at)}
			switch v := v.(type) {
			case haus.Array:
				part = v.At(int(at))
			case haus.Record:
				f := v.At(int(at))
				part, next = f.Value, step{key: f.Key, index: -1}
			case haus.Variant:
				part = v.Arg(int(at))
				if _, ok := v.Payload(); ok { // Tag { … }: its fields are the variant's
					walk(part, s.part(i))
					continue
				}
			}
			path = append(path, next)
			walk(part, s.part(i))
			path = path[:len(path)-1]
		}
	}
	if h.secrets != nil {
		walk(h.v, h.secrets)
	}
	return out
}

// Reveal returns the value with every secret in it, in full: what the
// canonical form, the hash and the writers take. Call it only where the
// secrets may be seen.
func (d Decoded) Reveal() haus.Value { return d.held().v }

// String returns compact haus text with each secret as <redacted>.
func (d Decoded) String() string {
	h := d.held()
	if h.v == nil {
		return ""
	}
	return string(appendRedacted(nil, h.v, h.secrets))
}

// GoString returns the text of [Decoded.String], for %#v.
func (d Decoded) GoString() string { return d.String() }

// Format writes the text of [Decoded.String] for every verb.
func (d Decoded) Format(f fmt.State, _ rune) { _, _ = f.Write([]byte(d.String())) }

// MarshalJSON writes the text of [Decoded.String] as a JSON string.
func (d Decoded) MarshalJSON() ([]byte, error) { return json.Marshal(d.String()) }

// MarshalText writes the text of [Decoded.String].
func (d Decoded) MarshalText() ([]byte, error) { return []byte(d.String()), nil }

// LogValue logs the text of [Decoded.String] with log/slog.
func (d Decoded) LogValue() slog.Value { return slog.StringValue(d.String()) }

// appendRedacted appends the canonical form of v, the fields in order, with
// the secrets in it as <redacted>.
func appendRedacted(b []byte, v haus.Value, secrets *secretsIn) []byte {
	switch {
	case secrets == nil:
		return haus.AppendCanonical(b, v)
	case secrets.itself:
		return append(b, redacted...)
	}
	asked := 0
	switch v := v.(type) {
	case haus.Array:
		b = append(b, '[')
		for i, x := range v.All() {
			if i > 0 {
				b = append(b, ',')
			}
			b = appendRedacted(b, x, secrets.next(i, &asked))
		}
		return append(b, ']')
	case haus.Record:
		b = append(b, '{')
		i := 0
		for k, x := range v.All() {
			if i > 0 {
				b = append(b, ',')
			}
			if isIdent(k) {
				b = append(b, k...)
			} else {
				b = appendQuoted(b, k)
			}
			b = append(b, ':')
			b = appendRedacted(b, x, secrets.next(i, &asked))
			i++
		}
		return append(b, '}')
	case haus.Variant:
		b = append(b, v.Tag().String()...)
		if _, ok := v.Payload(); ok {
			return appendRedacted(b, v.Arg(0), secrets.next(0, &asked))
		}
		b = append(b, '(')
		for i, x := range v.All() {
			if i > 0 {
				b = append(b, ',')
			}
			b = appendRedacted(b, x, secrets.next(i, &asked))
		}
		b = append(b, ')')
	}
	return b
}
