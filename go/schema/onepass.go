package schema

import (
	"io"
	"slices"

	haus "github.com/betalyra/haus-fmt/go"
)

// Parse reads text that holds exactly one value and decodes it with the
// type: the value and the error of [haus.ParseWith] followed by
// [Type.Decode], the limits ([WithLimits]) those of both. Parts of the
// value an Any keeps are not checked again: values the parser returns are
// within the limits they were read with.
func (t Type) Parse(src []byte, opts ...ValueOption) (Decoded, error) {
	o := valueOptionsOf(opts)
	v, err := haus.ParseWith(src, o.limits)
	if err != nil {
		// A text that doesn't hold one value is wrong as a whole: the
		// error is at the value's root, $ (spec §15).
		if e, ok := err.(*haus.Error); ok && e.Code == haus.CodeNotOneValue && e.Path == "" {
			e.Path = "$"
		}
		return Decoded{}, err
	}
	if t.t == nil {
		return Decoded{}, newError(haus.CodeUnknownType, "a zero Type: get one with Schema.Type")
	}
	lim, err := resolveLimits(o.limits)
	if err != nil {
		return Decoded{}, err
	}
	w := newWalker(lim, v, nil)
	w.codecs = t.codecs()
	w.plain = len(w.codecs) == 0
	w.parsed = true
	out, _, err := w.value(v, t.t)
	secrets := w.inside
	w.release()
	if err != nil {
		return Decoded{}, err
	}
	return newDecoded(out, secrets), nil
}

// Format encodes v with the type and writes the result as a file holding
// it alone: the text and the error of [Type.Encode] followed by
// [haus.FormatValue]. In the compact and minimised layouts the value is
// written as it is checked, in one pass, without building the encoded
// value. A secret is written only with [RevealSecrets].
func (t Type) Format(v haus.Value, fo haus.FormatOptions, opts ...ValueOption) ([]byte, error) {
	o := valueOptionsOf(opts)
	if text, ok := t.formatOnePass(v, fo, o); ok {
		return text, nil
	}
	// The pretty layout, and every error: two passes, which say which
	// error comes first.
	out, err := t.run(v, o, true, nil)
	if err != nil {
		return nil, err
	}
	return haus.FormatValue(out, fo)
}

// FormatTo is [Type.Format], writing to w in pieces: the text is never held
// whole.
func (t Type) FormatTo(w io.Writer, v haus.Value, fo haus.FormatOptions, opts ...ValueOption) error {
	out, err := t.Encode(v, opts...)
	if err != nil {
		return err
	}
	return haus.FormatValueTo(w, out, fo)
}

// formatOnePass writes v as Format does, in one pass, for the compact and
// minimised layouts; false means it didn't (an error, or a check left to
// the two passes).
func (t Type) formatOnePass(v haus.Value, fo haus.FormatOptions, o valueOptions) ([]byte, bool) {
	if t.t == nil || v == nil || fo.Layout() != haus.Compact && fo.Layout() != haus.Minimised {
		return nil, false
	}
	lim, err := resolveLimits(o.limits)
	if err != nil {
		return nil, false
	}
	w := newWalker(lim, v, nil)
	defer w.release()
	w.encoding, w.writing, w.minimised, w.reveal = true, true, fo.Layout() == haus.Minimised, o.reveal
	w.codecs = t.codecs()
	if _, _, err := w.value(v, t.t); err != nil || len(w.b) > lim.MaxTextLength-2 {
		return nil, false // also where the text limit has to be counted
	}
	w.b = append(w.b, '\n')
	if cap(w.b) > maxPooledBuffer {
		text := w.b
		w.b = nil // too large to keep: the caller's
		return text, true
	}
	return slices.Clone(w.b), true
}
