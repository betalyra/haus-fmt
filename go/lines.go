package haus

import (
	"io"
	"slices"
	"strings"
	"sync"
)

// writeLines writes values in the compact or minimised layout (spec §11):
// each top-level value on a line of its own, followed by a comma in a stream
// of two or more, or of one with asStream ([FormatOptions.WithStream]). It
// fails only with the error of the sink.
func writeLines(sink io.Writer, vs []Value, minimised, asStream bool) ([]byte, error) {
	if len(vs) == 0 {
		return nil, nil // an empty file
	}
	buf := lineBuffers.Get().(*[]byte)
	w := lineWriter{output: output{b: (*buf)[:0], sink: sink}, minimised: minimised}
	stream := asStream || len(vs) > 1
	for _, v := range vs {
		w.value(v)
		if stream {
			w.b = append(w.b, ',')
		}
		w.b = append(w.b, '\n')
	}
	text, err := w.end()
	if cap(w.b) > maxPooledBuffer {
		return text, err // too large to keep: the caller's
	}
	if sink == nil {
		text = slices.Clone(text)
	}
	*buf = w.b[:0]
	lineBuffers.Put(buf)
	return text, err
}

// lineBuffers keeps the buffers writeLines writes into, so that a buffer
// grows only the first few times; the caller gets a copy of exactly the
// text's length.
var lineBuffers = sync.Pool{New: func() any { return new([]byte) }}

// maxPooledBuffer is the room of the largest buffer kept in lineBuffers.
const maxPooledBuffer = 4 << 20

// lineWriter writes values on one line, in the compact layout (a space
// after ':' and ',' and inside braces) or the minimised one (no spaces), as
// it walks them.
type lineWriter struct {
	output
	minimised bool
}

// appendLine appends v in the compact or minimised layout, as
// [FormatValue] writes it.
func appendLine(b []byte, v Value, minimised bool) []byte {
	w := lineWriter{output: output{b: b}, minimised: minimised}
	w.value(v)
	return w.b
}

// value writes a value.
func (w *lineWriter) value(v Value) { w.b = w.append(w.b, v) }

// append appends a value to b, the text written so far, and returns it. The
// text stays with the caller, and goes to the output only for a piece to be
// passed on: most values are a few characters.
func (w *lineWriter) append(b []byte, v Value) []byte {
	if w.inPieces() {
		w.b = b
		if !w.sync() {
			return w.b
		}
		b = w.b
	}
	switch v := v.(type) {
	case String:
		return w.appendString(b, v.s)
	case Number:
		return append(b, v.String()...)
	case Bytes:
		w.b = b
		w.bytesLiteral(v.s)
		return w.b
	case Array:
		return w.appendItems(b, '[', ']', v.items)
	case Record:
		return w.appendFields(b, v)
	case Variant:
		b = w.appendWord(b, v.tag.name)
		if len(v.args) == 0 {
			return b
		}
		if r, ok := v.Payload(); ok {
			// Tag { … }
			if !w.minimised {
				b = append(b, ' ')
			}
			return w.appendFields(b, r)
		}
		return w.appendItems(b, '(', ')', v.args)
	}
	return b
}

// appendString appends s as a "…" string.
func (w *lineWriter) appendString(b []byte, s string) []byte {
	if len(s) > pieceSize {
		w.b = b
		w.quoted(s)
		return w.b
	}
	b, _ = appendEscaped(append(b, '"'), s)
	return append(b, '"')
}

// appendWord appends a tag or a bare key.
func (w *lineWriter) appendWord(b []byte, s string) []byte {
	if len(s) > pieceSize {
		w.b = b
		w.text(s)
		return w.b
	}
	return append(b, s...)
}

// appendSeparator appends the comma between two entries.
func (w *lineWriter) appendSeparator(b []byte) []byte {
	if w.minimised {
		return append(b, ',')
	}
	return append(b, ',', ' ')
}

// appendItems appends the elements of an array or the arguments of a payload.
func (w *lineWriter) appendItems(b []byte, open, closer byte, vs []Value) []byte {
	b = append(b, open)
	for i, v := range vs {
		if i > 0 {
			b = w.appendSeparator(b)
		}
		b = w.append(b, v)
	}
	return append(b, closer)
}

// appendFields appends the fields of a record (also a record payload).
func (w *lineWriter) appendFields(b []byte, r Record) []byte {
	if len(r.fields) == 0 {
		return append(b, '{', '}')
	}
	b = append(b, '{')
	if !w.minimised {
		b = append(b, ' ')
	}
	for i, f := range r.fields {
		if i > 0 {
			b = w.appendSeparator(b)
		}
		if isIdent(f.Key) {
			b = w.appendWord(b, f.Key)
		} else {
			b = w.appendString(b, f.Key)
		}
		b = append(b, ':')
		if !w.minimised {
			b = append(b, ' ')
		}
		b = w.append(b, f.Value)
	}
	if !w.minimised {
		b = append(b, ' ')
	}
	return append(b, '}')
}

// prettyWriter writes values in the pretty layout, as it walks them, with
// the lineWriter for what stays on one line: what [printer] writes for the
// text of the values, which has no comments and no spellings to keep.
type prettyWriter struct {
	lineWriter
	indent, width int
}

func writePretty(sink io.Writer, vs []Value, opts FormatOptions) ([]byte, error) {
	lim, err := opts.limits.resolve()
	if err != nil {
		return nil, err
	}
	w := prettyWriter{lineWriter: lineWriter{output: limitedOutput(sink, lim.MaxTextLength, opts.stream)},
		indent: opts.indent, width: opts.width}
	suffix := 0
	if opts.stream || len(vs) > 1 {
		suffix = 1
	}
	for i, v := range vs {
		multiline := w.pretty(v, 0, 0, suffix)
		if suffix > 0 {
			w.comma()
		}
		w.b = append(w.b, '\n')
		if multiline && i < len(vs)-1 {
			w.b = append(w.b, '\n')
		}
	}
	return w.end()
}

// pretty writes a value that starts at column col (in code points) of a line
// at level, with suffix characters to follow it on its last line. It reports
// whether the value took more than one line.
func (w *prettyWriter) pretty(v Value, level, col, suffix int) bool {
	switch v := v.(type) {
	case String:
		if strings.IndexByte(v.s, '\n') >= 0 {
			w.blockString(v.s, (level+1)*w.indent)
			return true
		}
	case Record:
		return w.lines(v, level)
	case Array:
		if len(v.items) > 0 && !w.fits(v, w.width-col-suffix) {
			w.entries('[', ']', v.items, level)
			return true
		}
	case Variant:
		if r, ok := v.Payload(); ok {
			w.text(v.tag.name)
			w.b = append(w.b, ' ')
			return w.lines(r, level)
		}
		if len(v.args) > 0 && !w.fits(v, w.width-col-suffix) {
			w.text(v.tag.name)
			w.entries('(', ')', v.args, level)
			return true
		}
	}
	w.value(v)
	return false
}

// lines writes a record with a field on each line.
func (w *prettyWriter) lines(r Record, level int) bool {
	if len(r.fields) == 0 {
		w.b = append(w.b, "{}"...)
		return false
	}
	w.b = append(w.b, "{\n"...)
	for _, f := range r.fields {
		if w.err != nil {
			break
		}
		w.spaces((level + 1) * w.indent)
		w.key(f.Key)
		w.b = append(w.b, ": "...)
		w.pretty(f.Value, level+1, (level+1)*w.indent+keyWidth(f.Key)+2, 1)
		w.b = append(w.b, ",\n"...)
		w.sync()
	}
	w.spaces(level * w.indent)
	w.b = append(w.b, '}')
	return true
}

// entries writes the elements of an array, or the arguments of a payload,
// one on each line.
func (w *prettyWriter) entries(open, closer byte, vs []Value, level int) {
	w.b = append(w.b, open, '\n')
	for _, v := range vs {
		if w.err != nil {
			break
		}
		w.spaces((level + 1) * w.indent)
		w.pretty(v, level+1, (level+1)*w.indent, 1)
		w.b = append(w.b, ",\n"...)
		w.sync()
	}
	w.spaces(level * w.indent)
	w.b = append(w.b, closer)
}

// fits reports whether v, an array or a positional payload, stays on one
// line, in at most width characters (spec §11). It looks at no more of v
// than fits: v is at least as wide as its canonical form.
func (w *prettyWriter) fits(v Value, width int) bool {
	return width >= 0 && uint64(lengthOf(v)) <= uint64(width) && inline(v, width, false) >= 0
}

// inline returns how many of left characters remain after v on one line, or
// less than 0 if there are too few or if it never stays on one line: it holds
// a record with fields, an array of anything but scalars, or a string with a
// line feed. In an array, and so with scalar, no array and no record stays on
// one line, not even an empty one.
func inline(v Value, left int, scalar bool) int {
	items := func(vs []Value, scalar bool) int {
		left -= 2 + 2*(len(vs)-1) // the brackets and the commas
		for _, v := range vs {
			if left < 0 {
				return -1
			}
			left = inline(v, left, scalar)
		}
		return left
	}
	switch v := v.(type) {
	case Number:
		return left - len(v.String())
	case String:
		if strings.IndexByte(v.s, '\n') >= 0 {
			return -1
		}
		return left - quotedLength(v.s)
	case Bytes:
		return left - bytesLength(v.s)
	case Array:
		switch {
		case scalar:
			return -1
		case len(v.items) == 0:
			return left - len("[]")
		}
		return items(v.items, true)
	case Record:
		if scalar || len(v.fields) > 0 {
			return -1
		}
		return left - len("{}")
	case Variant:
		left -= len(v.tag.name)
		if r, ok := v.Payload(); ok {
			if scalar || r.Len() > 0 {
				return -1
			}
			return left - len(" {}")
		}
		if len(v.args) == 0 {
			return left
		}
		return items(v.args, scalar)
	}
	return -1
}
