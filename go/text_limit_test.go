package haus

import (
	"bytes"
	"errors"
	"fmt"
	"io"
	"math/rand/v2"
	"strings"
	"testing"
	"testing/iotest"
	"unicode/utf8"
)

// randomText is n pieces of haus text, most of it not valid.
func randomText(r *rand.Rand, pieces []string, n int) string {
	var b strings.Builder
	for range n {
		b.WriteString(pieces[r.IntN(len(pieces))])
	}
	return b.String()
}

// The length recorded in a value is that of its canonical form (spec §7.2).
func TestLengthIsThatOfTheCanonicalForm(t *testing.T) {
	r := rand.New(rand.NewPCG(1, 2))
	chars := []string{"a", "abcdefghij", "\"", "\\", "\n", "\r", "\t", "\x01", "\x1b", "\x7f", "\u0085", "\u00a0", "é", "€",
		"\u202a", "\u2069", "\u2028", "\u2027", "\u2070", "😀", " "}
	str := func() string { return randomText(r, chars, r.IntN(12)) }
	var value func(depth int) Value
	value = func(depth int) Value {
		n := r.IntN(4)
		switch k := r.IntN(6); {
		case k == 0 || depth == 0:
			return Must(NewString(str()))
		case k == 1:
			return NumberFromInt(r.Int64())
		case k == 2:
			return Must(NewBytes([]byte(str())))
		case k == 3:
			items := make([]Value, n)
			for i := range items {
				items[i] = value(depth - 1)
			}
			return Must(NewArray(items...))
		case k == 4:
			fields := make([]Field, n)
			for i := range fields {
				fields[i] = Field{fmt.Sprint(str(), i), value(depth - 1)}
			}
			record := Must(NewRecord(fields...))
			if r.IntN(2) == 0 {
				return Must(NewVariant(MustTag("Record"), record))
			}
			return record
		}
		args := make([]Value, n)
		for i := range args {
			args[i] = value(depth - 1)
		}
		return Must(NewVariant(MustTag("Tag"), args...))
	}
	for range 3000 {
		v := value(4)
		text := Canonical(v)
		if got, want := int(lengthOf(v)), utf8.RuneCountInString(text); got != want {
			t.Fatalf("length %d, want %d: %s", got, want, text)
		}
		parsed := Must(Parse([]byte(text)))
		if lengthOf(parsed) != lengthOf(v) || depthOf(parsed) != depthOf(v) {
			t.Fatalf("parsed: length %d, depth %d: %s", lengthOf(parsed), depthOf(parsed), text)
		}
		// What pretty writes of the value is what it writes of its text, at
		// any width.
		opts := Must(NewFormatOptions(Pretty, r.IntN(4), r.IntN(40)))
		if got, want := Must(FormatValue(v, opts)), Must(Format(Must(FormatValue(v, Minimised.Options())), opts)); !bytes.Equal(got, want) {
			t.Fatalf("%+v: got\n%s\nwant\n%s", opts, got, want)
		}
	}
}

// Every writer gives a sink the text it gives as a whole, and stops at the
// sink's error.
func TestWritersToASink(t *testing.T) {
	long := strings.Repeat("a\n\"é\u2028 ", 20_000)
	v := Must(NewRecord(
		Field{"text", str(long)},
		Field{long, Must(NewBytes([]byte(long)))},
		Field{"many", arr(Must(shared(12)), vrt("T", str(strings.Repeat(" ", 50_000))))},
	))
	source := append([]byte("// "+strings.Repeat("é", 50_000)+"\n"), Must(FormatValue(v, Pretty.Options()))...)
	for name, w := range map[string]struct {
		whole func() ([]byte, error)
		to    func(io.Writer) error
	}{
		"canonical": {func() ([]byte, error) { return AppendCanonical(nil, v), nil },
			func(w io.Writer) error { return CanonicalTo(w, v) }},
		"json": {func() ([]byte, error) { return ToHausJSON(v), nil },
			func(w io.Writer) error { return WriteHausJSON(w, v) }},
		"json lines": {func() ([]byte, error) { return ToHausJSONLines([]Value{v, v}), nil },
			func(w io.Writer) error { return WriteHausJSONLines(w, []Value{v, v}) }},
		"pretty value": {func() ([]byte, error) { return FormatValue(v, Pretty.Options()) },
			func(w io.Writer) error { return FormatValueTo(w, v, Pretty.Options()) }},
		"compact values": {func() ([]byte, error) { return FormatValues([]Value{v, v}, Compact.Options()) },
			func(w io.Writer) error { return FormatValuesTo(w, []Value{v, v}, Compact.Options()) }},
		"pretty text": {func() ([]byte, error) { return Format(source, Pretty.Options()) },
			func(w io.Writer) error { return FormatTo(w, source, Pretty.Options()) }},
		"minimised text": {func() ([]byte, error) { return Format(source, Minimised.Options()) },
			func(w io.Writer) error { return FormatTo(w, source, Minimised.Options()) }},
	} {
		want, err := w.whole()
		if err != nil {
			t.Fatalf("%s: %v", name, err)
		}
		sink := &pieces{}
		if err := w.to(sink); err != nil || !bytes.Equal(sink.all, want) {
			t.Errorf("%s: %v, %d bytes, want %d", name, err, len(sink.all), len(want))
		}
		if sink.longest > 8*pieceSize {
			t.Errorf("%s: a piece of %d bytes", name, sink.longest)
		}
		full := errors.New("the disk is full")
		sink = &pieces{err: full}
		if err := w.to(sink); err != full || sink.calls != 1 {
			t.Errorf("%s: %v after %d writes", name, err, sink.calls)
		}
	}
}

// pieces is a sink that keeps what it is given, or fails with err.
type pieces struct {
	all            []byte
	calls, longest int
	err            error
}

func (p *pieces) Write(b []byte) (int, error) {
	p.calls++
	p.longest = max(p.longest, len(b))
	if p.err != nil {
		return 0, p.err
	}
	p.all = append(p.all, b...)
	return len(b), nil
}

// Formatted text has the text limit, of the whole or of each item of a
// stream (spec §11, "Sizes").
func TestFormattedTextLimit(t *testing.T) {
	limited := func(l Layout, stream bool, n int) FormatOptions {
		return l.Options().WithStream(stream).WithLimits(Limits{MaxTextLength: n})
	}
	for _, c := range []struct {
		src    string
		opts   FormatOptions
		path   string // "" when it is within the limit
		before string // what a sink has got
	}{
		{"[1,2]", limited(Pretty, false, 7), "", "[1, 2]\n"},
		{"[1,2]", limited(Pretty, false, 6), "$", ""},
		{"[1,2]", limited(Compact, false, 6), "$", ""},
		{"[1,2]", limited(Minimised, false, 6), "", "[1,2]\n"},
		{"1,2,3", limited(Minimised, false, 8), "$", ""},
		// Each item from the comma before it: "\n[1, 2]".
		{"[1,2],[3,4],", limited(Compact, true, 7), "", "[1, 2],\n[3, 4],\n"},
		{"1,2,[3,4]", limited(Compact, true, 6), "$[2]", "1,\n2,"},
		{"1,2,{a:1},4", limited(Pretty, true, 9), "$[2]", "1,\n2,"},
	} {
		var sink bytes.Buffer
		text, err := Format([]byte(c.src), c.opts)
		errTo := FormatTo(&sink, []byte(c.src), c.opts)
		for how, err := range map[string]error{"whole": err, "to a sink": errTo} {
			var e *Error
			switch {
			case c.path == "" && err != nil:
				t.Errorf("%q %s: %v", c.src, how, err)
			case c.path != "" && (!errors.As(err, &e) || e.Code != CodeTextTooLong || e.Path != c.path):
				t.Errorf("%q %s: %v, want text-too-long at %s", c.src, how, err, c.path)
			}
		}
		if sink.String() != c.before || c.path == "" && string(text) != c.before {
			t.Errorf("%q: got %q, want %q", c.src, sink.String(), c.before)
		}
		// The writers of values: only pretty has the limit.
		values := Must(ParseAll([]byte(c.src)))
		_, err = FormatValues(values, c.opts)
		if failed := errorCode(err) == CodeTextTooLong; failed != (c.path != "" && c.opts.Layout() == Pretty) {
			t.Errorf("%q: FormatValues: %v", c.src, err)
		}
	}
	// A stream longer than the limit, whose items are within it.
	long := strings.Repeat("[1, 2],\n", 10)
	if got, err := Format([]byte(long), limited(Pretty, true, 7)); err != nil || string(got) != long {
		t.Errorf("a long stream: %q, %v", got, err)
	}
	if _, err := Format([]byte(long), limited(Pretty, false, 7)); errorCode(err) != CodeTextTooLong {
		t.Errorf("a long text: %v", err)
	}
	// Indentation stops at the limit, whatever it would come to.
	deep := strings.Repeat("[", 255) + strings.Repeat("{ a: 1 }, ", 5_000) + strings.Repeat("]", 255)
	if _, err := Format([]byte(deep), Must(NewFormatOptions(Pretty, MaxIndent, 80))); errorCode(err) != CodeTextTooLong {
		t.Errorf("a deep text: %v", err)
	}
}

// A builder's limits are its own; a part keeps those it was built with
// (spec §7.2, limits.built.other-limits).
func TestBuilder(t *testing.T) {
	small := Must(NewBuilder(Limits{MaxTextLength: 7, MaxDepth: 1, MaxNumberLength: 3}))
	large := Must(NewBuilder(Limits{MaxTextLength: 1 << 30, MaxDepth: 300, MaxNumberLength: 2000}))
	code := func(_ any, err error) ErrorCode { return errorCode(err) }
	one := NumberFromInt(1)
	for name, c := range map[string][2]ErrorCode{
		"a string":          {code(small.NewString("ab1")), ""},
		"a longer one":      {code(small.NewString("ab12")), CodeTextTooLong},
		"escapes count":     {code(small.NewString("a\n1")), CodeTextTooLong},
		"bytes":             {code(small.NewBytes([]byte{1})), ""},
		"two bytes":         {code(small.NewBytes([]byte{1, 2})), CodeTextTooLong},
		"a tag":             {code(small.NewTag("Seven")), ""},
		"a longer tag":      {code(small.NewTag("Longer")), CodeTextTooLong},
		"an array":          {code(small.NewArray(one, one)), ""},
		"a longer array":    {code(small.NewArray(one, one, one)), CodeTextTooLong},
		"a deeper array":    {code(small.NewArray(arr())), CodeNestingTooDeep},
		"a record":          {code(small.NewRecord(Field{"a", one})), ""},
		"a longer record":   {code(small.NewRecord(Field{"a b", one})), CodeTextTooLong},
		"a longer variant":  {code(small.NewVariant(MustTag("Abc"), one)), CodeTextTooLong},
		"a number":          {code(small.ParseNumber("1000")), CodeNumberTooLong},
		"a large number":    {code(large.ParseNumber(strings.Repeat("1", 2000))), ""},
		"a large string":    {code(large.NewString(strings.Repeat("a", DefaultMaxTextLength))), ""},
		"the zero builder":  {code(Builder{}.NewString(strings.Repeat("a", DefaultMaxTextLength))), CodeTextTooLong},
		"too deep a limit":  {code(NewBuilder(Limits{MaxDepth: MaxSupportedDepth + 1})), CodeUnsupportedDepth},
		"a part of another": {code(NewArray(Must(large.ParseNumber(strings.Repeat("1", 2000))))), ""},
	} {
		if c[0] != c[1] {
			t.Errorf("%s: %q, want %q", name, c[0], c[1])
		}
	}
}

// streamPieces are what random streams are made of: every token, and the
// starts and ends of the ones that can go wrong.
var streamPieces = []string{"\"", "\"\"\"", "\\", "\n", "\r", "\r\n", ",", ", ", "1", "x", "x\"", "X", "[", "]", "{", "}", "(", ")",
	"/", "*", "//", "/*", "*/", " ", "\t", "a: ", "é", "\xff", "\xc3", "ab", "T", "\"a\"", "[1]", "1,", "\"\"\"\n  a\n  \"\"\"", "\uFEFF"}

// A stream reader gives the same values and the same error however its
// input is cut (spec §6, streams.reader.any-pieces), and what parsing its
// items one by one gives.
func TestStreamAnyPieces(t *testing.T) {
	r := rand.New(rand.NewPCG(3, 4))
	for range 60_000 {
		text := randomText(r, streamPieces, 1+r.IntN(12))
		opts := StreamOptions{Limits: Limits{MaxTextLength: 1 + r.IntN(20)}, Strict: r.IntN(2) == 0}
		want, wantErr := readStream([]byte(text), opts, func(r io.Reader) io.Reader { return r })
		for how, reader := range map[string]io.Reader{
			"by byte":  iotest.OneByteReader(strings.NewReader(text)),
			"by half":  iotest.HalfReader(strings.NewReader(text)),
			"data+err": iotest.DataErrReader(strings.NewReader(text)),
		} {
			got, err := readStream(nil, opts, func(io.Reader) io.Reader { return reader })
			if fmt.Sprint(err) != fmt.Sprint(wantErr) || !sameValueList(got, want) {
				t.Fatalf("%q %+v %s: %v %v, want %v %v", text, opts, how, got, err, want, wantErr)
			}
		}
		// Within the limits, a text without an error is read as a whole; and
		// one that is read as a stream has none as a whole.
		opts.Limits, opts.Strict = Limits{}, false
		values, err := readStream([]byte(text), opts, func(r io.Reader) io.Reader { return r })
		whole, wholeErr := ParseAll([]byte(text))
		if (err == nil) != (wholeErr == nil) || err == nil && !sameValueList(values, whole) {
			t.Fatalf("%q: %v %v, as a whole %v %v", text, values, err, whole, wholeErr)
		}
		if err != nil && errorCode(wholeErr) != CodeInvalidUTF8 && err.Error() != wholeErr.Error() {
			t.Fatalf("%q: %v, as a whole %v", text, err, wholeErr)
		}
	}
}

// Keys in a path are cut where a message shows it, and whole in the path
// itself (spec §15, decode.path.keys-cut).
func TestCutPath(t *testing.T) {
	long, escapes := strings.Repeat("k", 41), strings.Repeat("a", 38)+"\u2028b"
	for path, want := range map[string]string{
		"$":                                 "$",
		"$" + pathKey(long[:40]) + ".x[12]": "$." + long[:40] + ".x[12]",
		"$" + pathKey(long) + "[3].b":       `$["` + long[:39] + `…"][3].b`,
		"$.a" + pathKey(long+"-\"") + ".b":  `$.a["` + long[:39] + `…"].b`,
		"$" + pathKey(escapes) + "[1]":      `$["` + escapes[:38] + `…"][1]`,
		"$" + pathKey("a.b[\"0\"]\\") + strings.Repeat("[1]", 12): `$["a.b[\"0\"]\\"]` + strings.Repeat("[1]", 12),
	} {
		if got := cutPath(path); got != want {
			t.Errorf("%s: got %s, want %s", path, got, want)
		}
	}
	for _, key := range []string{"a", "", "a b", long[:40], long, escapes, "\n" + long, strings.Repeat("\"", 21), strings.Repeat("é", 40), strings.Repeat("é", 41)} {
		if got, want := pathKeyForMessage(key), cutPath("$" + pathKey(key) + strings.Repeat("[1]", 14))[1:]; !strings.HasPrefix(want, got+"[1]") {
			t.Errorf("%q: %s, in a path %s", key, got, want)
		}
	}
	e := &Error{Code: CodeTypeMismatch, Path: "$." + long, Message: "m"}
	if got := e.Error(); strings.Contains(got, long) {
		t.Error(got)
	}
	if b := Must(e.MarshalJSON()); !bytes.Contains(b, []byte(long)) {
		t.Errorf("the JSON form: %s", b)
	}
}

// A text over the limit is refused without a copy of it.
func TestTextLimitTakesNoCopy(t *testing.T) {
	src := []byte(strings.Repeat("é", 100_000) + "\xff" + strings.Repeat("a", 100_000))
	if n := testing.AllocsPerRun(10, func() {
		if err := checkTextLength(src, 100_000, true); err != nil {
			t.Fatal(err)
		}
	}); n != 0 {
		t.Errorf("%v allocations", n)
	}
	if err := checkTextLength(src, 99_999, true); codeOf(err) != CodeTextTooLong {
		t.Error(err)
	}
}
