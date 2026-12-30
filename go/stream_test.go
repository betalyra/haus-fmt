package haus

import (
	"bytes"
	"errors"
	"fmt"
	"io"
	"runtime"
	"strings"
	"testing"
	"testing/iotest"
	"time"
)

// readStream reads all values of src with a StreamReader over r(src).
func readStream(src []byte, opts StreamOptions, r func(io.Reader) io.Reader) ([]Value, error) {
	var vs []Value
	for v, err := range NewStreamReader(r(bytes.NewReader(src)), opts).All() {
		if err != nil {
			return vs, err
		}
		vs = append(vs, v)
	}
	return vs, nil
}

var readers = map[string]func(io.Reader) io.Reader{
	"whole":    func(r io.Reader) io.Reader { return r },
	"one byte": iotest.OneByteReader,
}

func TestStreamValidSuite(t *testing.T) {
	for _, name := range suiteFiles(t, "valid", ".haus") {
		src := readSuite(t, "valid", name+".haus")
		want, err := ParseAll(src)
		if err != nil {
			t.Fatal(err)
		}
		for rn, r := range readers {
			got, err := readStream(src, StreamOptions{}, r)
			if err != nil {
				t.Errorf("%s (%s): %v", name, rn, err)
				continue
			}
			if !Equals(mkArray(got), mkArray(want)) {
				t.Errorf("%s (%s): got %d values, want %d", name, rn, len(got), len(want))
			}
		}
	}
}

// TestStreamInvalidSuite: a stream reader rejects each invalid file with
// the same code, at the same place, as when the whole input is parsed.
func TestStreamInvalidSuite(t *testing.T) {
	for _, name := range suiteFiles(t, "invalid", ".haus") {
		src := readSuite(t, "invalid", name+".haus")
		_, whole := ParseAll(src)
		for rn, r := range readers {
			_, err := readStream(src, StreamOptions{}, r)
			var e, w *Error
			if !errors.As(err, &e) || !errors.As(whole, &w) {
				t.Errorf("%s (%s): got %v, want %v", name, rn, err, whole)
				continue
			}
			if e.Code != w.Code || e.Line != w.Line || e.Column != w.Column {
				t.Errorf("%s (%s): got %v, want %v", name, rn, e, w)
			}
		}
	}
}

func TestStreamStrict(t *testing.T) {
	cases := []struct {
		src  string
		n    int
		code ErrorCode
	}{
		{"", 0, ""},
		{"// only a comment\n", 0, ""},
		{"1,", 1, ""},
		{"1, 2,\n// after the last\n", 2, ""},
		{"1, 2", 1, CodeStreamTruncated},
		{"1, 2 // no comma\n", 1, CodeStreamTruncated},
		{"{ a: 1 }", 0, CodeStreamTruncated},
	}
	for _, c := range cases {
		vs, err := readStream([]byte(c.src), StreamOptions{Strict: true}, readers["whole"])
		var e *Error
		switch {
		case c.code == "" && err != nil:
			t.Errorf("%q: %v", c.src, err)
		case c.code != "" && (!errors.As(err, &e) || e.Code != c.code):
			t.Errorf("%q: got %v, want %s", c.src, err, c.code)
		case len(vs) != c.n:
			t.Errorf("%q: got %d values, want %d", c.src, len(vs), c.n)
		}
	}
	// Without strict mode, the last value needs no comma.
	vs, err := readStream([]byte("1, 2"), StreamOptions{}, readers["whole"])
	if err != nil || len(vs) != 2 {
		t.Errorf("1, 2: %v %v", vs, err)
	}
}

func TestStreamValueLength(t *testing.T) {
	lim := Limits{MaxTextLength: 10}
	ok := "1234567890,  12345678," // the second value is 10 characters with its spaces
	if _, err := readStream([]byte(ok), StreamOptions{Limits: lim}, readers["one byte"]); err != nil {
		t.Errorf("%q: %v", ok, err)
	}
	if _, err := ParseAllWith([]byte(ok), lim); errorCode(err) != CodeTextTooLong {
		t.Errorf("%q (whole): %v, want text-too-long", ok, err)
	}
	// Characters, not bytes: ten é are ten characters.
	text := `"` + strings.Repeat("é", 8) + `",`
	if _, err := readStream([]byte(text), StreamOptions{Limits: lim}, readers["one byte"]); err != nil {
		t.Errorf("%q: %v", text, err)
	}
	for _, bad := range []string{"1, 12345678901,", "1, [1,2,3,4,5]", "1, /* a long comment */ 2"} {
		_, err := readStream([]byte(bad), StreamOptions{Limits: lim}, readers["one byte"])
		var e *Error
		if !errors.As(err, &e) || e.Code != CodeTextTooLong {
			t.Errorf("%q: got %v, want text-too-long", bad, err)
		}
	}
}

// TestStreamErrorSticky: after an error, Next keeps returning it.
func TestStreamErrorSticky(t *testing.T) {
	r := NewStreamReader(strings.NewReader("1, ]"), StreamOptions{})
	if _, err := r.Next(); err != nil {
		t.Fatal(err)
	}
	_, err1 := r.Next()
	_, err2 := r.Next()
	if err1 == nil || err1 != err2 {
		t.Errorf("%v, %v", err1, err2)
	}
	if _, err := NewStreamReader(strings.NewReader("1"), StreamOptions{Limits: Limits{MaxDepth: MaxSupportedDepth + 1}}).Next(); err == nil {
		t.Error("an unsupported depth is accepted")
	}
}

// endless is a reader of start, then of unit, for 32 MiB: far more than a
// test's reader should read; read counts the bytes it gave.
type endless struct {
	start, unit string
	read        int
}

func (e *endless) Read(b []byte) (int, error) {
	if e.read >= 32<<20 {
		return 0, io.EOF
	}
	n := copy(b, e.start)
	e.start = e.start[n:]
	for n < len(b) {
		n += copy(b[n:], e.unit)
	}
	e.read += n
	return n, nil
}

// TestStreamInvalidUTF8Ends: invalid UTF-8 ends the stream in the chunk it
// arrives in, after the values before it, wherever it is: continuation bytes
// aren't characters, so the text limit never stops a run of them (spec §4,
// strings.utf8.checked-first; §7, limits.memory.stream-reader).
func TestStreamInvalidUTF8Ends(t *testing.T) {
	cases := []struct {
		start        string
		n, line, col int
	}{
		{"", 0, 1, 1},
		{`"`, 0, 1, 2},
		{"1, \"a,\",\n// é", 2, 2, 5},
		{"1,\n[1 2] /*", 1, 2, 9}, // before a syntax error of the same value
		{"\uFEFF", 0, 1, 2},
	}
	for _, c := range cases {
		for rn, reader := range readers {
			src := &endless{start: c.start, unit: "\x80"}
			var n int
			var err error
			for _, e := range NewStreamReader(reader(src), StreamOptions{}).All() {
				if e != nil {
					err = e
					break
				}
				n++
			}
			var e *Error
			if !errors.As(err, &e) || e.Code != CodeInvalidUTF8 || e.Line != c.line || e.Column != c.col || n != c.n {
				t.Errorf("%q (%s): got %v after %d values, want invalid-utf8 at %d:%d after %d", c.start, rn, err, n, c.line, c.col, c.n)
			}
			if src.read > readSize {
				t.Errorf("%q (%s): read %d bytes", c.start, rn, src.read)
			}
		}
	}
}

// TestStreamSplitCharacters: a character split between reads is read whole,
// and one that is cut off or wrong is invalid-utf8 at its first byte, as when
// the text is parsed whole.
func TestStreamSplitCharacters(t *testing.T) {
	for _, src := range []string{
		"\"é€😀\", 'x", "\"é€😀\", \"é\",",
		"\"\xc3", "\"\xe2\x82", "\"\xf0\x9f\x98", "\"\xe2\x82\",", "\"\xf0\x9f\x98a\",", // cut off
		"\"\xc0\xaf\",", "\"\xed\xa0\x80\",", "\"\xf4\x90\x80\x80\",", "\"\xff\",", // never valid
	} {
		_, want := ParseAll([]byte(src))
		for cut := range len(src) {
			r := io.MultiReader(strings.NewReader(src[:cut]), strings.NewReader(src[cut:]))
			_, err := readStream(nil, StreamOptions{}, func(io.Reader) io.Reader { return r })
			if (err == nil) != (want == nil) || err != nil && err.Error() != want.Error() {
				t.Errorf("%q cut at %d: got %v, want %v", src, cut, err, want)
			}
		}
	}
}

// TestStreamLongValues: values longer than the reader's buffer, and values
// at every place in it, are read as when the text is parsed whole.
func TestStreamLongValues(t *testing.T) {
	var src strings.Builder
	for i := range 40 {
		fmt.Fprintf(&src, "\"%s\", [%d,\n/* , */ \"é,\"], ", strings.Repeat("é", i*i*50+i), i)
	}
	want, err := ParseAll([]byte(src.String()))
	if err != nil {
		t.Fatal(err)
	}
	bad := src.String() + "1 2"
	_, wantErr := ParseAll([]byte(bad))
	for rn, r := range readers {
		got, err := readStream([]byte(src.String()), StreamOptions{Strict: true}, r)
		if err != nil || !Equals(mkArray(got), mkArray(want)) {
			t.Errorf("%s: %d values, %v", rn, len(got), err)
		}
		if _, err := readStream([]byte(bad), StreamOptions{}, r); err == nil || err.Error() != wantErr.Error() {
			t.Errorf("%s: got %v, want %v", rn, err, wantErr)
		}
	}
}

// TestStreamMemory: what a reader allocates for a value it refuses is close
// to the text limit, not a multiple of it.
func TestStreamMemory(t *testing.T) {
	const limit = 8 << 20
	var before, after runtime.MemStats
	runtime.ReadMemStats(&before)
	r := NewStreamReader(&endless{start: `"`, unit: "a"}, StreamOptions{Limits: Limits{MaxTextLength: limit}})
	_, err := r.Next()
	runtime.ReadMemStats(&after)
	if errorCode(err) != CodeTextTooLong {
		t.Fatalf("got %v, want text-too-long", err)
	}
	if got := after.TotalAlloc - before.TotalAlloc; got > limit+limit/4 {
		t.Errorf("%d bytes allocated for a limit of %d", got, limit)
	}
}

// tokenValues is one value per string, each with every kind of token whose end
// takes a look at the bytes after it.
var tokenValues = []string{
	"\uFEFF1,", "\n2,", ` "",`, ` "a\\",`, ` "\",\"",`, ` x"00ff",`, ` Ax("",x"")/*,*/,`, " // , \"\n[/**/],",
	" /* /* , */ *,/ **/3,", "\n\"\"\"\n  \"\", \\\"\"\", \\\\\n  \"\"\",", ` {x:"",xx:/*x*/"é€😀"},`, ` "",`, `4,`,
}

// TestStreamReturnsAtTheComma: a value is returned when its comma is read,
// with no byte after it, and a stream cut anywhere gives the same values.
func TestStreamReturnsAtTheComma(t *testing.T) {
	text := strings.Join(tokenValues, "")
	want, err := ParseAll([]byte(text))
	if err != nil || len(want) != len(tokenValues) {
		t.Fatalf("%d values, %v", len(want), err)
	}
	left := strings.NewReader(text)
	r := NewStreamReader(iotest.OneByteReader(left), StreamOptions{Strict: true})
	end := 0
	for i, s := range tokenValues {
		end += len(s)
		v, err := r.Next()
		if err != nil || !Equals(v, want[i]) {
			t.Fatalf("%q: got %v, %v", s, v, err)
		}
		if read := len(text) - left.Len(); read != end {
			t.Errorf("%q: returned after %d bytes, its comma is byte %d", s, read, end)
		}
	}
	for i := range len(text) {
		for j := i; j < len(text); j++ {
			cut := chunks{text[:i], text[i:j], text[j:]}
			got, err := readStream(nil, StreamOptions{Strict: true}, func(io.Reader) io.Reader { return &cut })
			if err != nil || !Equals(mkArray(got), mkArray(want)) {
				t.Fatalf("cut at %d and %d: %d values, %v", i, j, len(got), err)
			}
		}
	}
}

// TestStreamOverAPipe: a peer that sends a value and then waits for an
// answer gets one.
func TestStreamOverAPipe(t *testing.T) {
	for _, text := range []string{"1,", "1,\n", "\uFEFF1,", `"",`} {
		pr, pw := io.Pipe()
		done := make(chan error, 1)
		go func() {
			_, err := NewStreamReader(pr, StreamOptions{Strict: true}).Next()
			done <- err
		}()
		go func() { _, _ = io.WriteString(pw, text) }()
		select {
		case err := <-done:
			if err != nil {
				t.Errorf("%q: %v", text, err)
			}
		case <-time.After(10 * time.Second):
			t.Errorf("%q: no value while the pipe is open", text)
		}
		_ = pw.Close()
	}
}

// TestStreamDirective: a stream of a later version is refused at the s of
// #haus, with no byte after it read (spec §6).
func TestStreamDirective(t *testing.T) {
	for _, start := range []string{"#haus", "\uFEFF#haus"} {
		left := strings.NewReader(start + " 2 aaaa")
		_, err := NewStreamReader(iotest.OneByteReader(left), StreamOptions{Limits: Limits{MaxTextLength: 4}}).Next()
		if errorCode(err) != CodeVersionDirective {
			t.Errorf("%q: %v", start, err)
		}
		if left.Len() != len(" 2 aaaa") {
			t.Errorf("%q: %d bytes left", start, left.Len())
		}
	}
	// What only starts like it goes on as any text: x"" after a letter is no byte string.
	for _, text := range []string{"#h, 1", "#haux\"zz\", 1", "#x\"zz\", 1", "1, #haus"} {
		if _, err := readStream([]byte(text), StreamOptions{}, iotest.OneByteReader); errorCode(err) != CodeExpectedValue {
			t.Errorf("%q: %v", text, err)
		}
	}
}

// TestStreamReadError: the values completed in the input read before an
// error of the reader, or with it, come first; then the error, every time.
func TestStreamReadError(t *testing.T) {
	broken := errors.New("connection reset")
	for _, c := range []struct {
		text string
		n    int
		code ErrorCode // of an error in the text, which comes before the reader's
	}{
		{"", 0, ""},
		{"1, 2,", 2, ""},
		{"1, 2, 3", 2, ""},
		{"1, [2 3", 1, ""},       // cut off: not a mistake of the text
		{"1, \"\xe2\x82", 1, ""}, // nor is half a character
		{"1, \"\xff", 1, CodeInvalidUTF8},
		{"1, [2 3], 4,", 1, CodeMissingComma},
	} {
		for how, r := range map[string]io.Reader{
			"with the data":  iotest.DataErrReader(io.MultiReader(strings.NewReader(c.text), iotest.ErrReader(broken))),
			"after the data": io.MultiReader(strings.NewReader(c.text), iotest.ErrReader(broken)),
		} {
			s := NewStreamReader(r, StreamOptions{})
			n := 0
			var err error
			for _, e := range s.All() {
				if err = e; e == nil {
					n++
				}
			}
			if n != c.n || errorCode(err) != c.code || c.code == "" && err != broken {
				t.Errorf("%q, error %s: %d values, then %v", c.text, how, n, err)
			}
			if _, again := s.Next(); again != err {
				t.Errorf("%q, error %s: then %v, later %v", c.text, how, err, again)
			}
		}
	}
}
