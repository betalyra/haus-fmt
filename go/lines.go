package haus

import (
	"slices"
	"sync"
)

// writeLines writes values in the compact or minimised layout (spec §11):
// each top-level value on a line of its own, followed by a comma in a stream
// of two or more, or of one with asStream ([FormatOptions.WithStream]).
// These layouts make no decisions about lines, so the values are written as
// they are walked, without building a syntax tree.
func writeLines(vs []Value, minimised, asStream bool) []byte {
	if len(vs) == 0 {
		return nil // an empty file
	}
	buf := lineBuffers.Get().(*[]byte)
	w := lineWriter{b: (*buf)[:0], minimised: minimised}
	stream := asStream || len(vs) > 1
	for _, v := range vs {
		w.value(v)
		if stream {
			w.b = append(w.b, ',')
		}
		w.b = append(w.b, '\n')
	}
	if cap(w.b) > maxPooledBuffer {
		return w.b // too large to keep: the caller's
	}
	text := slices.Clone(w.b)
	*buf = w.b[:0]
	lineBuffers.Put(buf)
	return text
}

// lineBuffers keeps the buffers writeLines writes into, so that a buffer
// grows only the first few times; the caller gets a copy of exactly the
// text's length.
var lineBuffers = sync.Pool{New: func() any { return new([]byte) }}

// maxPooledBuffer is the room of the largest buffer kept in lineBuffers.
const maxPooledBuffer = 4 << 20

// lineWriter writes values on one line, in the compact layout (a space
// after ':' and ',' and inside braces) or the minimised one (no spaces).
type lineWriter struct {
	b         []byte
	minimised bool
}

// appendLine appends v in the compact or minimised layout, as
// [FormatValue] writes it.
func appendLine(b []byte, v Value, minimised bool) []byte {
	w := lineWriter{b: b, minimised: minimised}
	w.value(v)
	return w.b
}

// separator writes the comma between two entries.
func (w *lineWriter) separator() {
	if w.minimised {
		w.b = append(w.b, ',')
	} else {
		w.b = append(w.b, ", "...)
	}
}

func (w *lineWriter) value(v Value) {
	switch v := v.(type) {
	case String:
		w.b = appendQuoted(w.b, v.s)
	case Number:
		w.b = append(w.b, v.String()...)
	case Bytes:
		w.b = appendBytesLiteral(w.b, v.s)
	case Array:
		w.items('[', ']', v.items)
	case Record:
		w.fields(v)
	case Variant:
		w.b = append(w.b, v.tag.name...)
		if len(v.args) == 0 {
			return
		}
		if r, ok := v.Payload(); ok {
			// Tag { … }
			if !w.minimised {
				w.b = append(w.b, ' ')
			}
			w.fields(r)
			return
		}
		w.items('(', ')', v.args)
	}
}

// items writes the elements of an array or the arguments of a payload.
func (w *lineWriter) items(open, closer byte, vs []Value) {
	w.b = append(w.b, open)
	for i, v := range vs {
		if i > 0 {
			w.separator()
		}
		w.value(v)
	}
	w.b = append(w.b, closer)
}

// fields writes the fields of a record (also a record payload).
func (w *lineWriter) fields(r Record) {
	if len(r.fields) == 0 {
		w.b = append(w.b, "{}"...)
		return
	}
	w.b = append(w.b, '{')
	if !w.minimised {
		w.b = append(w.b, ' ')
	}
	for i, f := range r.fields {
		if i > 0 {
			w.separator()
		}
		if isIdent(f.Key) {
			w.b = append(w.b, f.Key...)
		} else {
			w.b = appendQuoted(w.b, f.Key)
		}
		w.b = append(w.b, ':')
		if !w.minimised {
			w.b = append(w.b, ' ')
		}
		w.value(f.Value)
	}
	if !w.minimised {
		w.b = append(w.b, ' ')
	}
	w.b = append(w.b, '}')
}
