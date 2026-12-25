package schema

import (
	"encoding/json"
	"fmt"
	"log/slog"
	"strings"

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
	secrets [][]step // the places of the secrets in v, as decoding found them
}

func newDecoded(v haus.Value, secrets [][]step) Decoded {
	return Decoded{func() decoded { return decoded{v, secrets} }}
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
	if len(h.secrets) > 0 || h.v == nil {
		return nil, false
	}
	return h.v, true
}

// HasSecrets reports whether a secret is inside.
func (d Decoded) HasSecrets() bool { return len(d.held().secrets) > 0 }

// Secrets returns the places of the secrets inside (spec §15 paths: $.key,
// $.vault["a"]), in the order decoding found them. They name the secrets,
// and show nothing of them.
func (d Decoded) Secrets() []string {
	secrets := d.held().secrets
	out := make([]string, len(secrets))
	for i, s := range secrets {
		out[i] = pathString(s)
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
	var b strings.Builder
	writeRedacted(&b, h.v, secretTrie(h.secrets), false)
	return b.String()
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

// trie is the places of the secrets, by step.
type trie struct {
	here bool
	next map[step]*trie
}

func secretTrie(paths [][]step) *trie {
	root := &trie{}
	for _, p := range paths {
		t := root
		for _, s := range p {
			if t.next == nil {
				t.next = map[step]*trie{}
			}
			n, ok := t.next[s]
			if !ok {
				n = &trie{}
				t.next[s] = n
			}
			t = n
		}
		t.here = true
	}
	return root
}

func (t *trie) at(s step) *trie {
	if t == nil {
		return nil
	}
	return t.next[s]
}

// writeRedacted writes v with the secrets at t as <redacted>. payload is set
// for the record of Tag { … }, whose fields are at the variant's level.
func writeRedacted(b *strings.Builder, v haus.Value, t *trie, payload bool) {
	if t != nil && t.here && !payload {
		b.WriteString(redacted)
		return
	}
	if t == nil || len(t.next) == 0 {
		b.WriteString(haus.Canonical(v))
		return
	}
	switch v := v.(type) {
	case haus.Array:
		b.WriteByte('[')
		for i, x := range v.All() {
			if i > 0 {
				b.WriteByte(',')
			}
			writeRedacted(b, x, t.at(step{index: i}), false)
		}
		b.WriteByte(']')
	case haus.Record:
		b.WriteByte('{')
		i := 0
		for k, x := range v.All() {
			if i > 0 {
				b.WriteByte(',')
			}
			i++
			if isIdent(k) {
				b.WriteString(k)
			} else {
				b.Write(appendQuoted(nil, k))
			}
			b.WriteByte(':')
			writeRedacted(b, x, t.at(step{key: k, index: -1}), false)
		}
		b.WriteByte('}')
	case haus.Variant:
		b.WriteString(v.Tag().String())
		if r, ok := v.Payload(); ok {
			writeRedacted(b, r, t, true)
			return
		}
		if v.Len() == 0 {
			return
		}
		b.WriteByte('(')
		for i, x := range v.All() {
			if i > 0 {
				b.WriteByte(',')
			}
			writeRedacted(b, x, t.at(step{index: i}), false)
		}
		b.WriteByte(')')
	default:
		b.WriteString(haus.Canonical(v))
	}
}
