package haus

import (
	"bytes"
	"errors"
	"fmt"
	"io"
	"iter"
	"strings"
	"unicode/utf8"
)

// StreamOptions configure a [StreamReader].
type StreamOptions struct {
	// Limits apply to each value; MaxValueLength bounds how much of the
	// input is held at once. Zero fields take their defaults.
	Limits Limits
	// Strict requires a comma after the last value (spec §6), so that a
	// stream cut off after a complete-looking value is reported, with the
	// code stream-truncated, instead of read as valid.
	Strict bool
}

// StreamReader reads the top-level values of a file or stream (spec §6) one
// at a time from an [io.Reader]. Memory stays bounded by the largest value.
// Errors carry the line and column in the whole input, and have the same
// codes as when the whole input is parsed at once. Invalid UTF-8 ends the
// input where it is: the values before it come first, then invalid-utf8. An
// error of the [io.Reader] does the same: the values completed before it come
// first, then the error. A value is returned as soon as the comma after it is
// read.
//
//	r := haus.NewStreamReader(conn, haus.StreamOptions{Strict: true})
//	for v, err := range r.All() {
//		if err != nil { … }
//		…
//	}
type StreamReader struct {
	r     io.Reader
	opts  StreamOptions
	lim   Limits
	err   error    // sticky: returned by every later call
	held  [][]byte // the start of the current value, scanned, that no longer fits in buf
	buf   []byte
	start int   // where the current value (after held) starts in buf
	pos   int   // how far the scanner has read
	valid int   // how far buf is checked to be UTF-8
	eof   bool  // nothing more is read from r: it ended or failed, or bad is set
	bad   bool  // the input is invalid UTF-8 after buf, which ends it
	fault error // the error that r failed with
	first bool  // the current value is the first of the stream
	bom   bool  // the stream starts with a byte order mark
	chars int   // characters of the current value so far
	line  int   // position of the current value in the whole input
	col   int
	scan  scanState
}

// NewStreamReader returns a reader of the values in r.
func NewStreamReader(r io.Reader, opts StreamOptions) *StreamReader {
	s := &StreamReader{r: r, opts: opts, first: true, line: 1, col: 1}
	s.lim, s.err = opts.Limits.resolve()
	return s
}

// ParseStream returns an iterator over the values in r, with the default
// options. It stops after the first error.
func ParseStream(r io.Reader) iter.Seq2[Value, error] {
	return NewStreamReader(r, StreamOptions{}).All()
}

// All returns an iterator over the values that remain, which stops after
// the first error.
func (s *StreamReader) All() iter.Seq2[Value, error] {
	return func(yield func(Value, error) bool) {
		for {
			v, err := s.Next()
			if errors.Is(err, io.EOF) {
				return
			}
			if !yield(v, err) || err != nil {
				return
			}
		}
	}
}

// Next returns the next value, or [io.EOF] when there are no more. After
// an error, it returns that error again.
func (s *StreamReader) Next() (Value, error) {
	if s.err != nil {
		return nil, s.err
	}
	v, err := s.next()
	if err != nil {
		s.err = err
	}
	return v, err
}

const readSize = 64 << 10

func (s *StreamReader) next() (Value, error) {
	for {
		comma, err := s.findComma()
		if err != nil {
			return nil, err
		}
		if comma >= 0 {
			v, err := s.parse(comma + 1)
			if v == nil && err == nil {
				continue // only whitespace and comments: impossible before a comma, but harmless
			}
			return v, err
		}
		if !s.eof {
			s.fill()
			continue
		}
		// The rest of the input, after the last comma.
		switch {
		case s.bad:
			for _, b := range s.held {
				s.move(b)
			}
			s.move(s.buf[s.start:])
			return nil, &Error{Code: CodeInvalidUTF8, Message: "invalid UTF-8", Line: s.line, Column: s.col}
		case s.fault != nil:
			return nil, s.fault
		case s.held == nil && s.start == len(s.buf):
			return nil, io.EOF
		}
		v, err := s.parse(len(s.buf))
		switch {
		case err != nil:
			return nil, err
		case v == nil:
			return nil, io.EOF
		case s.opts.Strict:
			return nil, &Error{Code: CodeStreamTruncated, Line: s.line, Column: s.col,
				Message:  "the stream ends without a comma after its last value, which may be cut off",
				Expected: "','", Found: "end of input"}
		}
		return v, nil
	}
}

// fill reads more input, keeping the current value, and checks that it is
// UTF-8 before any of it is scanned (spec §4): the scanner counts
// characters, so only the bytes of a character may go uncounted. An error of
// the reader is kept until the values read with it, or before, are returned.
func (s *StreamReader) fill() {
	if cap(s.buf)-len(s.buf) < readSize/2 {
		s.makeRoom()
	}
	n, err := s.r.Read(s.buf[len(s.buf):cap(s.buf)])
	s.buf = s.buf[:len(s.buf)+n]
	s.eof = err != nil
	ended := errors.Is(err, io.EOF)
	if !ended {
		s.fault = err
	}
	s.check(ended)
}

// makeRoom makes room in buf for more input. A value longer than a buffer
// is held in the buffers it was read into, which are joined once, when it
// is complete: one growing buffer would take several times its size.
func (s *StreamReader) makeRoom() {
	keep := s.start
	next := s.buf[:0]
	if len(s.buf)-s.start > cap(s.buf)/4 || cap(s.buf) == 0 {
		if s.pos > s.start {
			s.held = append(s.held, s.buf[s.start:s.pos])
			keep = s.pos
		}
		next = make([]byte, 0, readSize)
	}
	s.buf = append(next, s.buf[keep:]...)
	s.start = 0
	s.pos -= keep
	s.valid -= keep
}

// check checks the input read since the last check. A character whose last
// bytes aren't read yet, at most three, waits for them, unless the input has
// ended. Invalid UTF-8 ends the input before it.
func (s *StreamReader) check(ended bool) {
	b := s.buf[s.valid:]
	if !ended {
		for i := len(b) - 1; i >= 0 && i >= len(b)-utf8.UTFMax; i-- {
			if utf8.RuneStart(b[i]) {
				if !utf8.FullRune(b[i:]) {
					b = b[:i]
				}
				break
			}
		}
	}
	if utf8.Valid(b) {
		s.valid += len(b)
		return
	}
	s.valid += invalidUTF8(string(b))
	s.buf = s.buf[:s.valid]
	s.eof, s.bad = true, true
}

// parse parses the current value, whose text ends at end in buf: whitespace
// and comments, at most one value, and the comma after it, if any. It moves
// past the text, and returns nil if there is no value.
func (s *StreamReader) parse(end int) (Value, error) {
	line, col, first := s.line, s.col, s.first
	p := newParser(s.take(end), s.lim, false)
	defer p.release()
	p.fileStart = first
	p.line, p.col = line, col
	vs, _, err := p.file()
	if err != nil {
		return nil, err
	}
	switch len(vs) {
	case 0:
		return nil, nil
	case 1:
		return vs[0], nil
	}
	// Two values: the scanner found no comma between them, so the parser
	// reported missing-comma already. Not reached.
	return nil, fmt.Errorf("haus: internal error: %d values between two commas", len(vs))
}

// take returns the text of the current value, which ends at end in buf, and
// moves past it, keeping the position.
func (s *StreamReader) take(end int) string {
	last := s.buf[s.start:end]
	var text string
	if s.held == nil {
		text = string(last)
	} else {
		text = s.join(last)
	}
	s.move(last)
	s.start = end
	s.pos = max(s.pos, end)
	s.first = false
	s.chars = 0
	s.scan = scanState{}
	return text
}

// join returns the text held and last after it, and moves past what was held.
func (s *StreamReader) join(last []byte) string {
	size := len(last)
	for _, b := range s.held {
		size += len(b)
	}
	var text strings.Builder
	text.Grow(size)
	for _, b := range s.held {
		s.move(b)
		text.Write(b)
	}
	text.Write(last)
	s.held = nil
	return text.String()
}

// move moves the position past text.
func (s *StreamReader) move(text []byte) {
	if i := bytes.LastIndexByte(text, '\n'); i >= 0 {
		s.line += bytes.Count(text, []byte{'\n'})
		s.col = 1
		text = text[i+1:]
	}
	s.col += utf8.RuneCount(text)
}

// scanMode is what the scanner is inside of.
type scanMode uint8

const (
	inCode scanMode = iota
	inLineComment
	inBlockComment
	inString
	inBlockString
	inBytes
)

// scanState is the state of the scanner that finds the top-level commas. It
// only needs to know where strings, comments and brackets are; the parser
// checks everything else. On valid input it agrees with the parser, and on
// invalid input it never ends a construct before the parser would, so the
// text it hands the parser holds the first error.
type scanState struct {
	mode     scanMode
	depth    int  // open brackets
	comments int  // nesting of block comments
	blanks   bool // in a block string: the line so far is spaces and tabs
	opening  bool // in a block string: still on the line of the opening """
	word     bool // the previous byte is [A-Za-z0-9_]
}

// waits reports whether b, the last one or two bytes read, may start a token
// that takes more bytes to tell. Everything else is scanned as it comes, so
// that a value is complete when its comma is read.
func (st *scanState) waits(b []byte) bool {
	switch c := b[0]; st.mode {
	case inCode:
		return len(b) == 1 && (c == '/' || c == '"' || c == 'x' && !st.word) || string(b) == `""`
	case inBlockComment:
		return len(b) == 1 && (c == '/' || c == '*')
	case inString:
		return len(b) == 1 && c == '\\'
	case inBlockString:
		return len(b) == 1 && (c == '\\' || c == '"' && st.blanks) || string(b) == `""` && st.blanks
	}
	return false
}

// findComma scans for the next top-level comma and returns its offset in
// buf, or -1 if more input is needed (or there is none).
func (s *StreamReader) findComma() (int, error) {
	b := s.buf[:s.valid]
	st := &s.scan
	limit := s.lim.MaxValueLength
	i := s.pos
	if s.first && i == 0 && s.held == nil && bytes.HasPrefix(b, []byte(bom)) {
		i, s.bom = len(bom), true // the byte order mark is not part of the first value
	}
	for ; i < len(b); i++ {
		c := b[i]
		if !s.eof && i+3 > len(b) && st.waits(b[i:]) {
			break
		}
		if c&0xC0 != 0x80 {
			s.chars++
		}
		next := byte(0)
		if i+1 < len(b) {
			next = b[i+1]
		}
		switch st.mode {
		case inCode:
			word := c >= 'a' && c <= 'z' || c >= 'A' && c <= 'Z' || c >= '0' && c <= '9' || c == '_'
			switch c {
			case ',':
				if st.depth == 0 {
					s.pos = i
					s.chars--
					return i, nil
				}
			case '{', '[', '(':
				st.depth++
			case '}', ']', ')':
				st.depth = max(st.depth-1, 0)
			case '/':
				switch next {
				case '/':
					st.mode = inLineComment
					i++
					s.chars++
				case '*':
					st.mode, st.comments = inBlockComment, 1
					i++
					s.chars++
				}
			case '"':
				if next == '"' && i+2 < len(b) && b[i+2] == '"' {
					st.mode, st.blanks, st.opening = inBlockString, false, true
					i += 2
					s.chars += 2
				} else {
					st.mode = inString
				}
			case 'x':
				if !st.word && next == '"' {
					st.mode = inBytes
					i++
					s.chars++
					word = false
				}
			}
			st.word = word
		case inLineComment:
			if c == '\n' {
				st.mode = inCode
			}
		case inBlockComment:
			switch {
			case c == '/' && next == '*':
				st.comments++
				i++
				s.chars++
			case c == '*' && next == '/':
				st.comments--
				i++
				s.chars++
				if st.comments == 0 {
					st.mode, st.word = inCode, false
				}
			}
		case inString:
			switch c {
			case '\\':
				if next == '"' || next == '\\' {
					i++
					s.chars++
				}
			case '"', '\n':
				st.mode, st.word = inCode, false
			}
		case inBlockString:
			switch {
			case c == '\n':
				st.blanks, st.opening = true, false
			case c == ' ' || c == '\t':
			case c == '\\':
				st.blanks = false
				if next == '"' || next == '\\' {
					i++
					s.chars++
				}
			case c == '"' && next == '"' && i+2 < len(b) && b[i+2] == '"' && st.blanks && !st.opening:
				st.mode, st.word = inCode, false
				i += 2
				s.chars += 2
			default:
				st.blanks = false
			}
		case inBytes:
			if c == '"' || c == '\n' {
				st.mode, st.word = inCode, false
			}
		}
		if s.chars > limit {
			// At the first character counted: after the previous comma, or
			// the first of the stream, after a byte order mark (spec §7).
			col := s.col
			if s.first && s.bom {
				col++
			}
			return -1, &Error{Code: CodeValueTooLong, Line: s.line, Column: col,
				Message: fmt.Sprintf("a top-level value of more than %d characters", limit)}
		}
	}
	s.pos = i
	return -1, nil
}
