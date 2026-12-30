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
	// Limits apply to each value; MaxTextLength bounds how much of the
	// input is held at once. Zero fields take their defaults.
	Limits Limits
	// Strict requires a comma after the last value (spec §6), so that a
	// stream cut off after a complete-looking value is reported, with the
	// code stream-truncated, instead of read as valid.
	Strict bool
}

// StreamReader reads the top-level values of a file or stream (spec §6) one
// at a time from an [io.Reader]. Memory stays bounded by the text limit, not
// by the length of the stream: at most 4 bytes for each character of
// [Limits.MaxTextLength], and what the value being read takes.
//
// It gives the values and the first error in the order of the stream,
// whatever pieces the input comes in: a value as soon as the comma after it
// is read, and an error in a value no later than that. A line break in a "…"
// string, text after an opening """, a closing bracket that doesn't match and
// a #haus that starts the stream end a value where they are, without waiting
// for a comma. Errors carry the
// line and column in the whole input. Invalid UTF-8 ends the input where it
// is, and so does an error of the [io.Reader]: the values completed before it
// come first.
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
		case s.bad && s.scan.mode != openingReturn:
			for _, b := range s.held {
				s.move(b)
			}
			s.move(s.buf[s.start:])
			return nil, &Error{Code: CodeInvalidUTF8, Message: "invalid UTF-8", Line: s.line, Column: s.col}
		case s.fault != nil && !s.bad:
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

// check checks the input read since the last check. Invalid UTF-8 ends the
// input before it.
func (s *StreamReader) check(ended bool) {
	n, bad := validUTF8(s.buf[s.valid:], ended)
	s.valid += n
	if bad {
		s.buf = s.buf[:s.valid]
		s.eof, s.bad = true, true
	}
}

// validUTF8 returns how much of b, a piece of text, is UTF-8, and whether
// what follows is no character. The start of a character at the end of b, at
// most three bytes, waits for the rest, unless the text has ended.
func validUTF8(b []byte, ended bool) (n int, bad bool) {
	whole := b
	if !ended {
		for i := len(b) - 1; i >= 0 && i >= len(b)-utf8.UTFMax; i-- {
			if utf8.RuneStart(b[i]) {
				if !utf8.FullRune(b[i:]) {
					whole = b[:i]
				}
				break
			}
		}
	}
	if utf8.Valid(whole) {
		return len(whole), false
	}
	return invalidUTF8(whole), true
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
	s.scan = scanState{open: s.scan.open[:0], past: true}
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

// endsEarly returns the error of the current value, which ends at end in
// buf, after a character that no value goes on after (spec §6): that error,
// or one before it.
func (s *StreamReader) endsEarly(end int) error {
	line, col := s.line, s.col
	if _, err := s.parse(end); err != nil {
		return err
	}
	// The parser finds a mistake at every such character: not reached.
	return &Error{Code: CodeUnexpectedCloser, Message: "a value that can't go on", Line: line, Column: col}
}

// tooLong is the error of a value over the text limit, at the first
// character counted: after the previous comma, or the first of the stream,
// after a byte order mark (spec §7.2).
func (s *StreamReader) tooLong() error {
	col := s.col
	if s.first && s.bom {
		col++
	}
	return &Error{Code: CodeTextTooLong, Line: s.line, Column: col,
		Message: fmt.Sprintf("a top-level value of more than %d characters, the text limit", s.lim.MaxTextLength)}
}

// scanMode is what the scanner is inside of, or what it has just read when
// the next byte decides what that is.
type scanMode uint8

const (
	inCode         scanMode = iota
	afterSlash              // a '/', which may start a comment
	inLineComment           //
	inBlockComment          //
	afterQuote              // a '"', which starts a string
	afterQuotes             // two: an empty string, or the start of an opening """
	inString                //
	inStringEscape          // after a backslash
	inOpening               // on the line of an opening """
	openingReturn           // there, after a carriage return
	inBlockString           //
	inBlockEscape           // after a backslash
	inBytes                 //
)

// scanState is the state of the scanner that finds where the values of a
// stream end (spec §6). It knows where strings, comments and brackets are,
// as the parser takes them; the parser checks everything else.
type scanState struct {
	mode     scanMode
	word     bool   // in code: the previous byte is [A-Za-z0-9_]
	bytes    bool   // in code: the previous byte is an x that starts a word
	last     byte   // in a block comment: the previous byte, if '/' or '*' and not used
	comments int    // nesting of block comments
	quotes   int    // in a block string: the quotes just read
	past     bool   // the text doesn't start with directive, or isn't the first of the stream
	begun    int    // until past: the bytes of directive read
	open     []byte // the closers of the open brackets
}

// directive starts a stream of a later version (spec §6, §10), which may
// have no commas: its item ends here, whatever follows.
const directive = "#haus"

// scanStops marks, for the modes that have long runs, the bytes that may
// change something; the scanner goes past the others.
var scanStops = [...]*[256]bool{
	inCode:         ptr(byteTable(",{}[]()/\"x", false)),
	inLineComment:  ptr(byteTable("\n", false)),
	inBlockComment: ptr(byteTable("/*", false)),
	inString:       ptr(byteTable("\"\\\n", false)),
	inBlockString:  ptr(byteTable("\"\\", false)),
	inBytes:        ptr(byteTable("\"\n", false)),
}

func ptr[T any](v T) *T { return &v }

// findComma scans for the next top-level comma and returns its offset in
// buf, or -1 if more input is needed (or there is none). It fails when the
// value is over the text limit, or can't go on.
func (s *StreamReader) findComma() (int, error) {
	b := s.buf[:s.valid]
	st := &s.scan
	i := s.pos
	if s.first && i == 0 && s.held == nil && bytes.HasPrefix(b, []byte(bom)) {
		i, s.bom = len(bom), true // the byte order mark is not part of the first value
	}
	for !st.past && i < len(b) {
		if b[i] != directive[st.begun] {
			st.past = true
			break
		}
		st.begun++
		if st.begun == len(directive) {
			return -1, s.endsEarly(i + 1)
		}
		st.word = st.begun > 1
		s.chars++
		i++
		if s.chars > s.lim.MaxTextLength {
			return -1, s.tooLong()
		}
	}
	for i < len(b) {
		if stop := scanStops[st.mode]; stop != nil {
			from := i
			for i < len(b) && !stop[b[i]] {
				if b[i]&0xC0 != 0x80 {
					s.chars++
				}
				i++
			}
			if i > from {
				st.word, st.bytes, st.last, st.quotes = isWordChar(b[i-1]), false, 0, 0
				if s.chars > s.lim.MaxTextLength {
					return -1, s.tooLong()
				}
				continue
			}
		}
		c := b[i]
		switch st.mode {
		case inCode:
			word, x := false, false
			switch c {
			case ',':
				if len(st.open) == 0 {
					s.pos = i
					return i, nil
				}
			case '{':
				st.open = append(st.open, '}')
			case '[':
				st.open = append(st.open, ']')
			case '(':
				st.open = append(st.open, ')')
			case '}', ']', ')':
				last := len(st.open) - 1
				if last < 0 || st.open[last] != c {
					return -1, s.endsEarly(i + 1)
				}
				st.open = st.open[:last]
			case '/':
				st.mode = afterSlash
			case '"':
				if st.mode = afterQuote; st.bytes {
					st.mode = inBytes
				}
			case 'x':
				word, x = true, !st.word
			}
			st.word, st.bytes = word, x
		case afterSlash:
			switch c {
			case '/':
				st.mode = inLineComment
			case '*':
				st.mode, st.comments, st.last = inBlockComment, 1, 0
			default:
				st.mode = inCode
				continue
			}
		case inLineComment: // a line feed
			st.mode = inCode
		case inBlockComment:
			switch {
			case c == '*' && st.last == '/':
				st.comments++
				c = 0
			case c == '/' && st.last == '*':
				st.comments--
				c = 0
			}
			st.last = c
			if st.comments == 0 {
				st.mode = inCode
			}
		case afterQuote:
			if c != '"' {
				st.mode = inString
				continue
			}
			st.mode = afterQuotes
		case afterQuotes:
			if c != '"' {
				st.mode = inCode
				continue
			}
			st.mode = inOpening
		case inString, inStringEscape, inBytes:
			switch {
			case c == '\n':
				return -1, s.endsEarly(i + 1)
			case st.mode == inStringEscape:
				st.mode = inString
			case c == '\\':
				st.mode = inStringEscape
			default: // a quote
				st.mode = inCode
			}
		case inOpening:
			switch c {
			case ' ', '\t':
			case '\n':
				st.mode, st.quotes = inBlockString, 0
			case '\r':
				st.mode = openingReturn
			default:
				_, size := utf8.DecodeRune(b[i:])
				return -1, s.endsEarly(i + size)
			}
		case openingReturn:
			if c != '\n' {
				// The value ends at the carriage return, which is counted.
				if s.chars-1 > s.lim.MaxTextLength {
					return -1, s.tooLong()
				}
				return -1, s.endsEarly(i)
			}
			st.mode, st.quotes = inBlockString, 0
		case inBlockString:
			if c == '\\' {
				st.mode, st.quotes = inBlockEscape, 0
				break
			}
			st.quotes++
			if st.quotes == 3 {
				st.mode = inCode
			}
		case inBlockEscape:
			st.mode = inBlockString
		}
		if c&0xC0 != 0x80 {
			s.chars++
		}
		i++
		if s.chars > s.lim.MaxTextLength && st.mode != openingReturn {
			return -1, s.tooLong()
		}
	}
	s.pos = i
	return -1, nil
}
