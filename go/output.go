package haus

import (
	"fmt"
	"io"
	"slices"
	"strconv"
	"strings"
	"unicode/utf8"
)

// pieceSize is how many bytes a writer collects before it counts them and
// passes them to its sink.
const pieceSize = 16 << 10

// output is where a writer puts its text: in memory, or in pieces into a
// sink (spec §7.1, "Memory of writers"). Writers append to b, and call sync
// after each part, which counts the characters against the text limit of
// formatted text (spec §11, "Sizes") and empties b into the sink. After an
// error nothing more is passed on, and writers stop at their next part.
type output struct {
	b    []byte
	sink io.Writer // nil to keep the text in b
	err  error

	limited bool // whether the text has a limit
	most    int  // the most characters: of each item in a stream, or of all
	left    int  // how many of them are left
	counted int  // b[:counted] is counted
	stream  bool // the limit is that of each item
	item    int  // the item being written
}

// limitedOutput is an output whose text has the limit and is read back as a
// stream, if stream, or as a whole.
func limitedOutput(sink io.Writer, limit int, stream bool) output {
	return output{sink: sink, limited: true, most: limit, left: limit, stream: stream}
}

// inPieces reports whether the text is counted or passed on in pieces.
func (o *output) inPieces() bool { return o.limited || o.sink != nil }

// sync counts and passes on the text, once there is a piece of it. It reports
// whether to go on.
func (o *output) sync() bool {
	if len(o.b)-o.counted >= pieceSize && o.inPieces() {
		o.pass()
	}
	return o.err == nil
}

// pass counts the text written since the last call, and empties b into the
// sink. Text over the limit is dropped: the sink gets what was counted.
func (o *output) pass() {
	if o.err != nil {
		o.b = o.b[:o.counted]
		return
	}
	if o.limited {
		n := utf8.RuneCount(o.b[o.counted:])
		if n > o.left {
			o.b = o.b[:o.counted]
			o.empty()
			if o.err == nil {
				o.err = o.tooLong()
			}
			return
		}
		o.left -= n
	}
	o.counted = len(o.b)
	if len(o.b) >= pieceSize {
		o.empty()
	}
}

// empty writes b to the sink, if there is one.
func (o *output) empty() {
	if o.sink == nil || len(o.b) == 0 || o.err != nil {
		return
	}
	_, o.err = o.sink.Write(o.b)
	o.b, o.counted = o.b[:0], 0
}

// comma writes the comma after a top-level item. In a stream it ends what
// is counted for the item, and isn't counted itself (spec §7.2).
func (o *output) comma() {
	if !o.limited || !o.stream {
		o.b = append(o.b, ',')
		return
	}
	o.pass()
	o.b = append(o.b, ',')
	o.counted = len(o.b)
	o.left = o.most
	o.item++
}

// end passes on the rest of the text. It returns the text, if there is no
// sink, or the error that stopped the writer.
func (o *output) end() ([]byte, error) {
	o.pass()
	o.empty()
	if o.err != nil {
		return nil, o.err
	}
	return o.b, nil
}

func (o *output) tooLong() error {
	path := "$"
	if o.stream {
		path = "$[" + strconv.Itoa(o.item) + "]"
	}
	return &Error{Code: CodeTextTooLong, Path: path,
		Message: fmt.Sprintf("the text written is longer than %d characters, the text limit", o.most)}
}

// text writes s as it is.
func (o *output) text(s string) {
	for len(s) > pieceSize && o.err == nil {
		n := pieceEnd(s)
		o.b = append(o.b, s[:n]...)
		o.sync()
		s = s[n:]
	}
	o.b = append(o.b, s...)
}

// quoted writes s as a "…" string with the fewest escapes.
func (o *output) quoted(s string) {
	o.b = append(o.b, '"')
	for len(s) > pieceSize && o.err == nil {
		n := pieceEnd(s)
		o.b, _ = appendEscaped(o.b, s[:n])
		o.sync()
		s = s[n:]
	}
	o.b, _ = appendEscaped(o.b, s)
	o.b = append(o.b, '"')
}

// pieceEnd is where the first piece of s, longer than a piece, ends: not
// within a character.
func pieceEnd(s string) int {
	n := pieceSize
	for n > pieceSize-utf8.UTFMax && !utf8.RuneStart(s[n]) {
		n--
	}
	return n
}

// hex writes the bytes of s as lowercase hex digits.
func (o *output) hex(s string) {
	for len(s) > pieceSize && o.err == nil {
		o.b = appendHex(o.b, s[:pieceSize])
		o.sync()
		s = s[pieceSize:]
	}
	o.b = appendHex(o.b, s)
}

// bytesLiteral writes a byte string literal, x"…" in lowercase hex.
func (o *output) bytesLiteral(s string) {
	o.b = append(o.b, `x"`...)
	o.hex(s)
	o.b = append(o.b, '"')
}

// key writes the key of a record: bare if it can be.
func (o *output) key(k string) {
	if isIdent(k) {
		o.text(k)
	} else {
		o.quoted(k)
	}
}

// spelling writes a scalar as written in the source, with raw U+2028 and
// U+2029 escaped, which no layout writes raw (spec §11).
func (o *output) spelling(text string) {
	for len(text) > pieceSize && o.err == nil {
		n := pieceEnd(text)
		o.b = appendSpelling(o.b, text[:n])
		o.sync()
		text = text[n:]
	}
	o.b = appendSpelling(o.b, text)
}

// spaces writes n spaces.
func (o *output) spaces(n int) {
	o.b = slices.Grow(o.b, n)
	for range n {
		o.b = append(o.b, ' ')
	}
}

// blockString writes a string with line feeds as a """ block string, its
// lines indented by indent spaces (spec §11).
func (o *output) blockString(s string, indent int) {
	o.b = append(o.b, `"""`...)
	o.b = append(o.b, '\n')
	for more := true; more && o.err == nil; {
		var line string
		line, s, more = strings.Cut(s, "\n")
		if line != "" {
			o.spaces(indent)
			o.blockLine(line)
		}
		o.b = append(o.b, '\n')
		o.sync()
	}
	o.spaces(indent)
	o.b = append(o.b, `"""`...)
}

// blockLine writes one content line of a block string: a quote followed by
// two more is escaped, a carriage return is \r, and the last character is
// escaped if it is a space or tab, so that no line ends in one.
func (o *output) blockLine(line string) {
	last := len(line) - 1
	for i := 0; i < len(line) && o.err == nil; {
		run := plainRun(line[:min(last, i+pieceSize)], i, &quoteStop)
		o.b = append(o.b, line[i:run]...)
		o.sync()
		i = run
		r, size := utf8.DecodeRuneInString(line[i:])
		switch {
		case r == '\\':
			o.b = append(o.b, `\\`...)
		case r == '"' && strings.HasPrefix(line[i:], `"""`):
			o.b = append(o.b, `\"`...)
		case r == ' ' && i == last:
			o.b = append(o.b, `\u{20}`...)
		case r == '\t' && i == last:
			o.b = append(o.b, `\t`...)
		case r == '\r':
			o.b = append(o.b, `\r`...)
		case r != '\t' && needsEscape(r):
			o.b = appendUnicodeEscape(o.b, r)
		default:
			o.b = append(o.b, line[i:i+size]...)
		}
		i += size
	}
}
