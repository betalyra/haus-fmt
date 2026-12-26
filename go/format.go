package haus

import (
	"bytes"
	"errors"
	"fmt"
	"io"
	"strings"
	"unicode/utf8"
)

// Layout is one of the three standard layouts of spec §11.
type Layout int

const (
	// Pretty is for people who edit: one entry per line, comments and blank
	// lines kept. The default.
	Pretty Layout = iota
	// Compact writes each top-level item on one line, with spaces, and drops
	// comments: for logs and streams people look at.
	Compact
	// Minimised is compact without whitespace between tokens: for the wire
	// and storage.
	Minimised
)

// String returns the layout's name: "pretty", "compact" or "minimised".
func (l Layout) String() string {
	switch l {
	case Pretty:
		return "pretty"
	case Compact:
		return "compact"
	case Minimised:
		return "minimised"
	}
	return fmt.Sprintf("Layout(%d)", int(l))
}

// FormatOptions configure [Format], [FormatValue] and [FormatValues]: a
// layout, its indent and width, whether the file is a stream, and the limits
// of the text read and written. They are checked when they are made (spec §11,
// "format.options.checked-when-made"), so writing a value with them can't
// fail: get them from [DefaultFormatOptions], [Layout.Options] or
// [NewFormatOptions].
//
// The zero FormatOptions are the pretty layout with no indentation and a
// width of 0, where nothing fits on one line (spec §11 takes 0 literally).
type FormatOptions struct {
	layout        Layout
	indent, width int
	stream        bool
	limits        Limits
}

// MaxIndent is the largest indent of the pretty layout (spec §11).
const MaxIndent = 16

// DefaultFormatOptions returns the default options: the pretty layout with
// an indent of 2, a width of 80 and the default limits.
func DefaultFormatOptions() FormatOptions {
	return Pretty.Options()
}

// Options returns the default options of the layout: an indent of 2 and a
// width of 80 (which only the pretty layout uses), not a stream, and the
// default limits. A Layout other than the three is the pretty one.
func (l Layout) Options() FormatOptions {
	if l != Compact && l != Minimised {
		l = Pretty
	}
	return FormatOptions{layout: l, indent: 2, width: 80}
}

// NewFormatOptions returns the options of a layout with an indent and a
// width, taken literally (spec §11): with an indent of 0 no line is
// indented, and with a width of 0 nothing fits on one line, so every
// non-empty array and positional payload is written one entry per line. The
// compact and minimised layouts ignore both. It fails with an error wrapping
// [ErrInvalidOptions] for a negative indent or width, an indent above
// [MaxIndent], or a layout other than the three.
func NewFormatOptions(layout Layout, indent, width int) (FormatOptions, error) {
	switch {
	case layout != Pretty && layout != Compact && layout != Minimised:
		return FormatOptions{}, fmt.Errorf("%w: %v is no layout", ErrInvalidOptions, layout)
	case indent < 0:
		return FormatOptions{}, fmt.Errorf("%w: indent %d is negative", ErrInvalidOptions, indent)
	case indent > MaxIndent:
		return FormatOptions{}, fmt.Errorf("%w: indent %d is more than %d", ErrInvalidOptions, indent, MaxIndent)
	case width < 0:
		return FormatOptions{}, fmt.Errorf("%w: width %d is negative", ErrInvalidOptions, width)
	}
	return FormatOptions{layout: layout, indent: indent, width: width}, nil
}

// WithStream returns the options, saying whether the file is a stream (spec
// §11), in every layout: [Format] and [FormatValues] write a comma after
// every top-level value, a single one too, so that the next can be
// appended. Without it (the default) a single value has no comma; more than
// one, or none, are written the same either way. [FormatValue] writes one
// value and ignores it.
func (o FormatOptions) WithStream(stream bool) FormatOptions {
	o.stream = stream
	return o
}

// WithLimits returns the options with the limits of the text that [Format]
// reads, and of the text it writes and the pretty layout of a value takes
// ([Limits.MaxTextLength], spec §11, "Sizes"); zero fields take their
// defaults. Otherwise the writers of values apply no limits: a value is
// within the limits it was built with.
func (o FormatOptions) WithLimits(limits Limits) FormatOptions {
	o.limits = limits
	return o
}

// Layout returns the layout.
func (o FormatOptions) Layout() Layout { return o.layout }

// Indent returns the number of spaces per level in the pretty layout.
func (o FormatOptions) Indent() int { return o.indent }

// Width returns the line width in code points of the pretty layout.
func (o FormatOptions) Width() int { return o.width }

// Stream reports whether the file is written as a stream.
func (o FormatOptions) Stream() bool { return o.stream }

// Limits returns the limits of the text read and written.
func (o FormatOptions) Limits() Limits { return o.limits }

// ErrInvalidOptions is the error, wrapped with the detail, of options no
// layout takes: a negative indent or width, or an indent above [MaxIndent]
// ([NewFormatOptions]). It is a
// mistake in the calling program, not in the text or the values, so it isn't
// an [*Error] and has no code (spec §17).
var ErrInvalidOptions = errors.New("haus: invalid format options")

// Format reformats haus text in a standard layout (spec §11). Numbers, byte
// strings and "…" strings keep their spelling. The pretty layout keeps
// comments and blank lines; compact and minimised drop them (see
// [HasComments] for tools that rewrite files in place).
//
// It fails on text that isn't haus within the limits of the options, and
// with text-too-long when the formatted text would be longer than their text
// limit: pretty indents each line by its depth, so it can be many times
// longer than the text. With [FormatOptions.WithStream] the limit is that of
// each item, in the text read and in the text written.
func Format(src []byte, opts FormatOptions) ([]byte, error) {
	return format(nil, src, opts)
}

// FormatTo is [Format], writing to w in pieces: the formatted text is never
// held whole. When it is over the limit, w has the text up to there.
func FormatTo(w io.Writer, src []byte, opts FormatOptions) error {
	_, err := format(w, src, opts)
	return err
}

func format(sink io.Writer, src []byte, opts FormatOptions) ([]byte, error) {
	f, lim, err := parseTree(src, opts.limits, opts.stream)
	if err != nil {
		return nil, err
	}
	pr := &printer{output: limitedOutput(sink, lim.MaxTextLength, opts.stream),
		indent: opts.indent, width: opts.width, layout: opts.layout}
	pr.file(f, opts.stream)
	return pr.end()
}

// parseTree parses a file into the syntax tree of the formatter, and returns
// the limits with their defaults. The text limit is that of each item in a
// stream, and otherwise that of the text.
func parseTree(src []byte, limits Limits, stream bool) (*fileNode, Limits, error) {
	lim, err := limits.resolve()
	if err != nil {
		return nil, lim, err
	}
	if long := checkTextLength(src, lim.MaxTextLength, true); long != nil {
		if !stream {
			return nil, lim, long
		}
		// As a stream it can be longer than the limit: each item is counted.
		for _, err := range NewStreamReader(bytes.NewReader(src), StreamOptions{Limits: lim}).All() {
			if err != nil {
				return nil, lim, err
			}
		}
	}
	p := newParser(string(src), lim, true)
	defer p.release()
	_, f, err := p.file()
	return f, lim, err
}

// HasComments reports whether haus text has comments, which the compact and
// minimised layouts drop (spec §11: a tool that rewrites a file in place in
// those layouts refuses when it has comments, unless asked to drop them).
func HasComments(src []byte) (bool, error) {
	return HasCommentsWith(src, Limits{})
}

// HasCommentsWith is [HasComments] with the given limits.
func HasCommentsWith(src []byte, limits Limits) (bool, error) {
	f, _, err := parseTree(src, limits, false)
	if err != nil {
		return false, err
	}
	if len(f.dangling) > 0 {
		return true, nil
	}
	for _, it := range f.items {
		if it.hasComments() {
			return true, nil
		}
	}
	return false, nil
}

func (it *item) hasComments() bool {
	return len(it.leading) > 0 || len(it.trailing) > 0 || it.val.hasComments()
}

func (n *node) hasComments() bool {
	if len(n.dangling) > 0 {
		return true
	}
	for _, it := range n.items {
		if it.hasComments() {
			return true
		}
	}
	return false
}

// FormatValue writes one value in a layout, as a file holding it alone. With
// no source text, numbers are written normalized and in decimal, byte strings
// in lowercase hex without spaces, and strings with the fewest escapes.
//
// It fails only in the pretty layout, with text-too-long: indentation can
// make its text many times longer than the value, and longer than the text
// limit of the options no reader with that limit reads it back (spec §11,
// "Sizes"). The options' stream setting doesn't apply to it.
func FormatValue(v Value, opts FormatOptions) ([]byte, error) {
	opts.stream = false // one value, not a file of them
	return formatValues(nil, []Value{v}, opts)
}

// FormatValueTo is [FormatValue], writing to w in pieces: besides the value,
// it holds memory only for the open brackets and one line of the width.
func FormatValueTo(w io.Writer, v Value, opts FormatOptions) error {
	opts.stream = false
	_, err := formatValues(w, []Value{v}, opts)
	return err
}

// FormatValues writes values as a file (spec §6): one value alone, two or
// more as a stream with a comma after each; with [FormatOptions.WithStream],
// a single value with a comma too. See [FormatValue].
func FormatValues(vs []Value, opts FormatOptions) ([]byte, error) {
	return formatValues(nil, vs, opts)
}

// FormatValuesTo is [FormatValues], writing to w in pieces, as
// [FormatValueTo] does.
func FormatValuesTo(w io.Writer, vs []Value, opts FormatOptions) error {
	_, err := formatValues(w, vs, opts)
	return err
}

func formatValues(sink io.Writer, vs []Value, opts FormatOptions) ([]byte, error) {
	for _, v := range vs {
		mustBeValue(v)
	}
	if opts.layout == Compact || opts.layout == Minimised {
		return writeLines(sink, vs, opts.layout == Minimised, opts.stream)
	}
	return writePretty(sink, vs, opts)
}

// pathKey writes a key as a step of a path (spec §15): .name or ["pt-BR"].
func pathKey(key string) string {
	if isIdent(key) {
		return "." + key
	}
	return "[" + string(appendQuoted(nil, key)) + "]"
}

// isIdent reports whether s can be a bare key: [a-z_][A-Za-z0-9_]*.
func isIdent(s string) bool {
	return s != "" && (s[0] >= 'a' && s[0] <= 'z' || s[0] == '_') && isWordTail(s[1:])
}

// isTag reports whether s is a tag: [A-Z][A-Za-z0-9_]*.
func isTag(s string) bool {
	return s != "" && s[0] >= 'A' && s[0] <= 'Z' && isWordTail(s[1:])
}

func isWordTail(s string) bool {
	for i := 0; i < len(s); i++ {
		if !isWordChar(s[i]) {
			return false
		}
	}
	return true
}

// printer writes a syntax tree in a layout.
type printer struct {
	output
	indent int
	width  int
	layout Layout
}

// file writes a file, as a stream if stream or if it has several items.
func (pr *printer) file(f *fileNode, stream bool) {
	stream = stream || len(f.items) > 1
	if pr.layout == Compact || pr.layout == Minimised {
		for _, it := range f.items {
			pr.compact(it.val)
			if stream {
				pr.comma()
			}
			pr.b = append(pr.b, '\n')
		}
		return
	}
	first := true
	multiline := false
	for i, it := range f.items {
		pr.leading(it, 0, &first, i > 0 && multiline)
		multiline = pr.entry(it, 0, stream)
	}
	pr.comments(f.dangling, 0, &first)
}

// blankLine writes a blank line if one is wanted and this isn't the first
// thing in its container.
func (pr *printer) blankLine(blank bool, first *bool) {
	if blank && !*first {
		pr.b = append(pr.b, '\n')
	}
	*first = false
}

// writeIndent writes the indent of a line at level.
func (pr *printer) writeIndent(level int) { pr.spaces(level * pr.indent) }

// comments writes comments on lines of their own.
func (pr *printer) comments(cs []comment, level int, first *bool) {
	for _, c := range cs {
		pr.blankLine(c.blank(), first)
		pr.writeIndent(level)
		pr.text(c.text)
		pr.b = append(pr.b, '\n')
		pr.sync()
	}
}

// leading writes the comments above an item and the blank line before it.
// force asks for a blank line before whatever comes first.
func (pr *printer) leading(it *item, level int, first *bool, force bool) {
	for i, c := range it.leading {
		pr.blankLine(c.blank() || force && i == 0, first)
		pr.writeIndent(level)
		pr.text(c.text)
		pr.b = append(pr.b, '\n')
		pr.sync()
	}
	pr.blankLine(it.blank || force && len(it.leading) == 0, first)
}

// entry writes an item on its line(s) in the pretty layout, and reports
// whether its value took more than one line. The items of the file are at
// level 0.
func (pr *printer) entry(it *item, level int, comma bool) bool {
	pr.writeIndent(level)
	col := level * pr.indent
	if it.keyed {
		pr.key(it.key)
		pr.b = append(pr.b, ": "...)
		col += keyWidth(it.key) + 2
	}
	suffix := 0
	if comma {
		suffix = 1
	}
	multiline := pr.value(it.val, level, col, suffix)
	switch {
	case comma && level == 0:
		pr.comma()
	case comma:
		pr.b = append(pr.b, ',')
	}
	for _, c := range it.trailing {
		pr.b = append(pr.b, ' ')
		pr.text(c.text)
	}
	pr.b = append(pr.b, '\n')
	pr.sync()
	return multiline
}

// value writes a value in the pretty layout, starting at column col (in code
// points), with suffix characters to follow it on its last line. It reports
// whether it took more than one line.
func (pr *printer) value(n *node, level, col, suffix int) bool {
	switch v := n.val.(type) {
	case String:
		if strings.IndexByte(v.s, '\n') >= 0 {
			pr.blockString(v.s, (level+1)*pr.indent)
			return true
		}
		pr.scalar(n)
	case Record:
		return pr.container('{', '}', n, level)
	case Array:
		if len(n.items) > 0 {
			if w := pr.inlineWidth(n); w >= 0 && col+w+suffix <= pr.width {
				pr.compact(n)
				return false
			}
		}
		return pr.container('[', ']', n, level)
	case Variant:
		switch n.form {
		case formBare:
			pr.text(v.tag.name)
		case formBraces:
			pr.text(v.tag.name)
			pr.b = append(pr.b, ' ')
			return pr.container('{', '}', n, level)
		case formParens:
			if w := pr.inlineWidth(n); w >= 0 && col+w+suffix <= pr.width {
				pr.compact(n)
				return false
			}
			pr.text(v.tag.name)
			return pr.container('(', ')', n, level)
		}
	default:
		pr.scalar(n)
	}
	return false
}

// container writes a record, array or payload one entry per line, and
// reports whether it has any.
func (pr *printer) container(open, closer byte, n *node, level int) bool {
	if len(n.items) == 0 && len(n.dangling) == 0 {
		pr.b = append(pr.b, open, closer)
		return false
	}
	pr.b = append(pr.b, open, '\n')
	first := true
	for _, it := range n.items {
		if pr.err != nil {
			break
		}
		pr.leading(it, level+1, &first, false)
		pr.entry(it, level+1, true)
	}
	pr.comments(n.dangling, level+1, &first)
	pr.writeIndent(level)
	pr.b = append(pr.b, closer)
	return true
}

// inlineWidth returns the width of a value written on one line in the
// compact layout, or -1 if the pretty layout never writes it on one line: it
// holds a non-empty record, a non-scalar array, a multi-line string or a
// comment.
func (pr *printer) inlineWidth(n *node) int {
	if n.iw != 0 {
		return max(n.iw-1, -1)
	}
	w := pr.measure(n, false)
	if w < 0 {
		n.iw = -1
	} else {
		n.iw = w + 1
	}
	return w
}

// scalarWidth returns the width of a scalar value written on one line in the
// compact layout, or -1 if it isn't allowed as an element of an inline array:
// any array or record (even empty), a record variant, a positional variant
// with a non-scalar argument, a multi-line string or a comment.
func (pr *printer) scalarWidth(n *node) int {
	if n.sw != 0 {
		return max(n.sw-1, -1)
	}
	w := pr.measure(n, true)
	if w < 0 {
		n.sw = -1
	} else {
		n.sw = w + 1
	}
	return w
}

func (pr *printer) measure(n *node, scalar bool) int {
	switch v := n.val.(type) {
	case String:
		if strings.IndexByte(v.s, '\n') >= 0 {
			return -1
		}
		if n.text != "" {
			return spellingWidth(n.text)
		}
		return quotedLength(v.s)
	case Record:
		if !scalar && len(n.items) == 0 && len(n.dangling) == 0 {
			return 2
		}
		return -1
	case Array:
		if scalar || len(n.dangling) > 0 {
			return -1
		}
		if len(n.items) == 0 {
			return 2
		}
		w := 2 + 2*(len(n.items)-1)
		for _, it := range n.items {
			if len(it.leading) > 0 || len(it.trailing) > 0 {
				return -1
			}
			a := pr.scalarWidth(it.val)
			if a < 0 {
				return -1
			}
			w += a
		}
		return w
	case Variant:
		switch n.form {
		case formBare:
			return len(v.tag.name)
		case formBraces:
			if !scalar && len(n.items) == 0 && len(n.dangling) == 0 {
				return len(v.tag.name) + 3
			}
			return -1
		}
		if len(n.dangling) > 0 {
			return -1
		}
		w := len(v.tag.name) + 2 + 2*(len(n.items)-1)
		for _, it := range n.items {
			if len(it.leading) > 0 || len(it.trailing) > 0 {
				return -1
			}
			var a int
			if scalar {
				a = pr.scalarWidth(it.val)
			} else {
				a = pr.inlineWidth(it.val)
			}
			if a < 0 {
				return -1
			}
			w += a
		}
		return w
	}
	return utf8.RuneCountInString(n.text)
}

// scalar writes a number, byte string or single-line string.
func (pr *printer) scalar(n *node) {
	if s, ok := n.val.(String); ok && n.text == "" {
		pr.quoted(s.s)
		return
	}
	pr.spelling(n.text)
}

// compact writes a value on one line, in the compact or minimised layout.
func (pr *printer) compact(n *node) {
	if !pr.sync() {
		return
	}
	minimised := pr.layout == Minimised
	switch v := n.val.(type) {
	case Record:
		pr.compactFields('{', '}', n, minimised)
	case Array:
		pr.compactItems('[', ']', n, minimised)
	case Variant:
		pr.text(v.tag.name)
		switch n.form {
		case formBraces:
			if !minimised {
				pr.b = append(pr.b, ' ')
			}
			pr.compactFields('{', '}', n, minimised)
		case formParens:
			pr.compactItems('(', ')', n, minimised)
		}
	default:
		pr.scalar(n)
	}
}

func (pr *printer) compactItems(open, closer byte, n *node, minimised bool) {
	pr.b = append(pr.b, open)
	for i, it := range n.items {
		if i > 0 {
			pr.b = append(pr.b, ',')
			if !minimised {
				pr.b = append(pr.b, ' ')
			}
		}
		pr.compact(it.val)
	}
	pr.b = append(pr.b, closer)
}

func (pr *printer) compactFields(open, closer byte, n *node, minimised bool) {
	if len(n.items) == 0 {
		pr.b = append(pr.b, open, closer)
		return
	}
	pr.b = append(pr.b, open)
	if !minimised {
		pr.b = append(pr.b, ' ')
	}
	for i, it := range n.items {
		if i > 0 {
			pr.b = append(pr.b, ',')
			if !minimised {
				pr.b = append(pr.b, ' ')
			}
		}
		pr.key(it.key)
		pr.b = append(pr.b, ':')
		if !minimised {
			pr.b = append(pr.b, ' ')
		}
		pr.compact(it.val)
	}
	if !minimised {
		pr.b = append(pr.b, ' ')
	}
	pr.b = append(pr.b, closer)
}

const hexDigits = "0123456789ABCDEF"

// appendUnicodeEscape appends \u{…} with uppercase hex digits and no leading
// zeros.
func appendUnicodeEscape(b []byte, r rune) []byte {
	b = append(b, `\u{`...)
	started := false
	for shift := 20; shift >= 0; shift -= 4 {
		d := (r >> shift) & 0xF
		if d != 0 || started || shift == 0 {
			b = append(b, hexDigits[d])
			started = true
		}
	}
	return append(b, '}')
}

// appendQuoted appends s as a "…" string with the fewest escapes (the same
// as the canonical form).
func appendQuoted(b []byte, s string) []byte {
	b, _ = appendQuotedValid(b, s)
	return b
}

// appendQuotedValid is appendQuoted, and reports whether s is valid UTF-8
// (bytes that aren't are written as they are).
func appendQuotedValid(b []byte, s string) ([]byte, bool) {
	b, valid := appendEscaped(append(b, '"'), s)
	return append(b, '"'), valid
}

// appendEscaped appends s as it is written between the quotes of a "…"
// string, and reports whether it is valid UTF-8.
func appendEscaped(b []byte, s string) ([]byte, bool) {
	valid := true
	plain := 0
	for i := 0; ; {
		if i = plainRun(s, skipPlainASCII(s, i), &quoteStop); i == len(s) {
			break
		}
		c := s[i]
		r, size := rune(c), 1
		if c >= utf8.RuneSelf {
			r, size = utf8.DecodeRuneInString(s[i:])
			if r == utf8.RuneError && size == 1 {
				valid = false
			}
			if !needsEscape(r) {
				i += size
				continue
			}
		}
		b = append(b, s[plain:i]...)
		switch r {
		case '"':
			b = append(b, `\"`...)
		case '\\':
			b = append(b, `\\`...)
		case '\n':
			b = append(b, `\n`...)
		case '\r':
			b = append(b, `\r`...)
		case '\t':
			b = append(b, `\t`...)
		default:
			b = appendUnicodeEscape(b, r)
		}
		i += size
		plain = i
	}
	return append(b, s[plain:]...), valid
}

// appendSpelling appends a scalar as written in the source, with raw U+2028
// and U+2029 escaped, which no layout writes raw (spec §11).
func appendSpelling(b []byte, text string) []byte {
	for {
		i := strings.Index(text, "\u2028")
		j := strings.Index(text, "\u2029")
		if i < 0 || j >= 0 && j < i {
			i = j
		}
		if i < 0 {
			return append(b, text...)
		}
		b = append(b, text[:i]...)
		r, n := utf8.DecodeRuneInString(text[i:])
		b = appendUnicodeEscape(b, r)
		text = text[i+n:]
	}
}

// spellingWidth is the width of what appendSpelling appends.
func spellingWidth(text string) int {
	separators := strings.Count(text, "\u2028") + strings.Count(text, "\u2029")
	return utf8.RuneCountInString(text) + separators*(len(`\u{2028}`)-1)
}

// keyWidth is the width of a key as it is written.
func keyWidth(key string) int {
	if isIdent(key) {
		return len(key)
	}
	return quotedLength(key)
}
