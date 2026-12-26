package haus

import (
	"bufio"
	"bytes"
	"errors"
	"fmt"
	"io"
	"iter"
	"strconv"
	"unicode/utf8"
)

// JSON Lines (spec §16, "Streams"): one JSON text per value, each followed
// by a line feed. Readers accept a missing line feed after the last value
// and CR LF line ends; an empty line is an error. A byte order mark is
// ignored only at the start of the stream. A line has at most the characters
// of the text limit, its end not counted.

// jsonLines reads the lines of r and converts each with convert(line,
// index); lim is resolved. Errors in a line's text get the line's number;
// errors with a path get the index of the line's value first, $[3].
func jsonLines(r io.Reader, lim Limits, convert func(line string, i int) (Value, error)) iter.Seq2[Value, error] {
	return func(yield func(Value, error) bool) {
		l := lineReader{r: bufio.NewReaderSize(r, 64<<10), limit: lim.MaxTextLength}
		for n := 0; ; n++ {
			line, last, err := l.next(n)
			switch {
			case err != nil:
				yield(nil, err)
				return
			case last && line == nil:
				return
			case len(line) == 0:
				yield(nil, &Error{Code: CodeJSONSyntax, Message: "an empty line in JSON Lines", Line: n + 1, Column: 1,
					Expected: "a JSON value", Found: "end of line"})
				return
			}
			v, err := convert(string(line), n)
			if err != nil {
				yield(nil, inLine(err, n))
				return
			}
			if !yield(v, nil) || last {
				return
			}
		}
	}
}

// lineReader reads lines within the text limit. What it reads is checked to
// be UTF-8 as it comes, before its characters are counted, so the bytes it
// holds are bounded by the limit (spec §7.1).
type lineReader struct {
	r     *bufio.Reader
	limit int
	buf   []byte
}

// next returns line n (0-based), without its end, until the next call, and
// whether it is the last. After the last line end there is a last line that
// is nil.
func (l *lineReader) next(n int) (line []byte, last bool, err error) {
	l.buf = l.buf[:0]
	valid := 0 // how much of buf is checked to be UTF-8
	chars := 0 // its characters
	for {
		piece, err := l.r.ReadSlice('\n')
		l.buf = append(l.buf, piece...)
		whole := err == nil
		last := errors.Is(err, io.EOF)
		checked, bad := validUTF8(l.buf[valid:], whole || last)
		chars += utf8.RuneCount(l.buf[valid : valid+checked])
		valid += checked
		line := l.buf
		if whole {
			line = line[:len(line)-1]
		}
		if len(line) > 0 && line[len(line)-1] == '\r' {
			line = line[:len(line)-1] // of the line's end, or perhaps: the next byte says
		}
		counted, column := chars, 1
		if !bad {
			counted -= len(l.buf) - len(line)
		}
		if n == 0 && bytes.HasPrefix(l.buf, []byte(bom)) {
			counted, column = counted-1, 2
		}
		switch {
		case counted > l.limit:
			return nil, false, &Error{Code: CodeTextTooLong, Line: n + 1, Column: column,
				Message: fmt.Sprintf("a line of more than %d characters, the text limit", l.limit)}
		case bad:
			_, column := position(string(l.buf[:valid]), valid)
			return nil, false, &Error{Code: CodeInvalidUTF8, Message: "invalid UTF-8", Line: n + 1, Column: column}
		case last && (len(l.buf) == 0 || n == 0 && string(l.buf) == bom):
			return nil, true, nil // a byte order mark alone is no line
		case whole || last:
			return line, last, nil
		case !errors.Is(err, bufio.ErrBufferFull):
			return nil, false, err
		}
	}
}

// inLine places an error of line n (0-based) in the whole stream.
func inLine(err error, n int) error {
	var e *Error
	if !errors.As(err, &e) {
		return err
	}
	c := *e
	switch {
	case c.Line > 0:
		c.Line += n
	case c.Path != "":
		c.Path = "$[" + strconv.Itoa(n) + "]" + c.Path[1:]
	default:
		c.Path = "$[" + strconv.Itoa(n) + "]"
	}
	return &c
}

// JSONLinesOptions configure the readers of JSON Lines.
type JSONLinesOptions struct {
	// Limits apply to each value, MaxTextLength to its line. Zero fields take
	// their defaults.
	Limits Limits
}

// ReadHausJSONLines reads self-describing JSON Lines from r (spec §16): an
// envelope per line. It holds one line at a time. The iteration stops
// after the first error.
func ReadHausJSONLines(r io.Reader, opts JSONLinesOptions) iter.Seq2[Value, error] {
	return readJSONLines(r, opts, func(lim Limits, line string, i int) (Value, error) {
		return fromHausJSON(line, lim, i == 0, "")
	})
}

// ReadImportJSONLines reads JSON Lines from r with the JSON import (spec
// §16.1), as [ReadHausJSONLines] reads self-describing JSON.
func ReadImportJSONLines(r io.Reader, opts JSONLinesOptions) iter.Seq2[Value, error] {
	return readJSONLines(r, opts, func(lim Limits, line string, i int) (Value, error) {
		return parseJSON(line, lim, jsonImport, i == 0)
	})
}

func readJSONLines(r io.Reader, opts JSONLinesOptions, read func(Limits, string, int) (Value, error)) iter.Seq2[Value, error] {
	lim, err := opts.Limits.resolve()
	if err != nil {
		return func(yield func(Value, error) bool) { yield(nil, err) }
	}
	return jsonLines(r, lim, func(line string, i int) (Value, error) { return read(lim, line, i) })
}

// collect reads all values of seq, or the first error.
func collect(seq iter.Seq2[Value, error]) ([]Value, error) {
	var out []Value
	for v, err := range seq {
		if err != nil {
			return nil, err
		}
		out = append(out, v)
	}
	return out, nil
}

// FromHausJSONLines reads a whole text of self-describing JSON Lines (spec
// §16): every value, or the first error. The text limit is that of
// each line (spec §16).
func FromHausJSONLines(data []byte) ([]Value, error) {
	return collect(readJSONLines(bytes.NewReader(data), JSONLinesOptions{}, func(lim Limits, line string, i int) (Value, error) {
		return fromHausJSON(line, lim, i == 0, "")
	}))
}

// ImportJSONLines reads a whole text of JSON Lines with the JSON import
// (spec §16.1).
func ImportJSONLines(data []byte) ([]Value, error) {
	return collect(readJSONLines(bytes.NewReader(data), JSONLinesOptions{}, func(lim Limits, line string, i int) (Value, error) {
		return parseJSON(line, lim, jsonImport, i == 0)
	}))
}

// ToHausJSONLines writes values as self-describing JSON Lines (spec §16):
// an envelope per value, each followed by a line feed. It is total, as
// [ToHausJSON] is.
func ToHausJSONLines(values []Value) []byte {
	w := jsonWriter{}
	w.lines(values)
	return w.b
}

// WriteHausJSONLines writes what [ToHausJSONLines] gives to w, in pieces. It
// fails only with w's error.
func WriteHausJSONLines(w io.Writer, values []Value) error {
	j := jsonWriter{output{sink: w}}
	j.lines(values)
	_, err := j.end()
	return err
}

func (w *jsonWriter) lines(values []Value) {
	for _, v := range values {
		w.envelope(v)
		w.b = append(w.b, '\n')
	}
}
