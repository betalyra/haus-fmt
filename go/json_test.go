package haus

import (
	"bytes"
	"errors"
	"io"
	"math"
	"strings"
	"testing"
	"testing/iotest"
)

func TestJSONErrorsHavePositions(t *testing.T) {
	tests := []struct {
		json      string
		code      ErrorCode
		line, col int
	}{
		{"[1,\n  2,\n  x]", CodeJSONSyntax, 3, 3},
		{`{"a": 1, "a": 2}`, CodeDuplicateKey, 1, 10},
		{"\"a\tb\"", CodeControlCharacter, 1, 3},
		{`"\x"`, CodeInvalidEscape, 1, 2},
		{`"\u12g4"`, CodeInvalidUnicodeEscape, 1, 2},
		{`"abc`, CodeUnterminatedString, 1, 1},
		{"\"\xff\"", CodeInvalidUTF8, 1, 2},
		{"01", CodeJSONSyntax, 1, 2},
		{"1.", CodeJSONSyntax, 1, 1},
		{"-", CodeJSONSyntax, 1, 1},
		{"", CodeJSONSyntax, 1, 1},
		{"[1] [2]", CodeJSONSyntax, 1, 5},
		{"1e7000", CodeExponentTooLarge, 1, 1},
	}
	for _, tt := range tests {
		_, err := ImportJSON([]byte(tt.json))
		var e *Error
		if !errors.As(err, &e) || e.Code != tt.code || e.Line != tt.line || e.Column != tt.col {
			t.Errorf("%q: got %v, want %s at %d:%d", tt.json, err, tt.code, tt.line, tt.col)
		}
	}
}

// The text limit is that of the JSON text, and the depth limit that of the
// haus value (spec §16, "Limits").
func TestJSONLimits(t *testing.T) {
	lim := Limits{MaxTextLength: 10, MaxDepth: 2}
	for j, code := range map[string]ErrorCode{
		`"éééééééé"`:           "",
		`"ééééééééé"`:          CodeTextTooLong,
		"\uFEFF" + `[[1,2,3]]`: "",
		`  [[1]]    `:          CodeTextTooLong,
		`[[[]]]`:               CodeNestingTooDeep,
	} {
		if _, err := ImportJSONWith([]byte(j), lim); errorCode(err) != code {
			t.Errorf("import %s: got %v, want %q", j, err, code)
		}
	}
	// A record payload is one level of self-describing JSON.
	sd := map[string]ErrorCode{
		`{"_haus":1,"_value":{"_tag":"A","_args":[{"_rec":{"a":[{"_num":"1"}]}}]}}`:   "",
		`{"_haus":1,"_value":{"_tag":"A","_args":[{"_rec":{"a":[[{"_num":"1"}]]}}]}}`: CodeNestingTooDeep,
		`{"_haus":1,"_value":{"_tag":"A","_args":[[{"_num":"1"}]]}}`:                  "",
		`{"_haus":1,"_value":{"_tag":"A","_args":[[[{"_num":"1"}]]]}}`:                CodeNestingTooDeep,
	}
	for j, code := range sd {
		if _, err := FromHausJSONWith([]byte(j), Limits{MaxTextLength: 80, MaxDepth: 2}); errorCode(err) != code {
			t.Errorf("read %s: got %v, want %q", j, err, code)
		}
	}
}

func TestSelfDescribingErrorPaths(t *testing.T) {
	_, err := FromHausJSON([]byte(`{"_haus":1,"_value":{"_rec":{"items":[{"_num":"1"},{"_num":"01"}]}}}`))
	var e *Error
	if !errors.As(err, &e) || e.Code != CodeHausJSONNumber || e.Path != "$._value._rec.items[1]._num" {
		t.Errorf("got %v", err)
	}
}

func TestToHausJSONEscapes(t *testing.T) {
	got := ToHausJSON(arr(str("a\"\\\n\x01\u007f\u0085\u2028\u202e\u2066é😀"), Must(NewBytes([]byte{0xab})), vrt("A")))
	want := `{"_haus":1,"_value":["a\"\\\n\u0001\u007f\u0085\u2028\u202e\u2066é😀",{"_bytes":"ab"},{"_tag":"A"}]}`
	if string(got) != want {
		t.Errorf("got  %s\nwant %s", got, want)
	}
}

// JSON takes the line and paragraph separators raw, which haus text doesn't
// (spec §4, §16).
func TestJSONRawLineSeparators(t *testing.T) {
	held := "a\u2028b\u2029"
	v, err := FromHausJSON([]byte(`{"_haus":1,"_value":"` + held + `"}`))
	if err != nil || !Equals(v, str(held)) {
		t.Errorf("self-describing: %v, %v", v, err)
	}
	v, err = ImportJSON([]byte(`"` + held + `"`))
	if err != nil || !Equals(v, str(held)) {
		t.Errorf("import: %v, %v", v, err)
	}
	if _, err := Parse([]byte(`"` + held + `"`)); errorCode(err) != CodeControlCharacter {
		t.Errorf("haus text: %v", err)
	}
}

func TestJSONLines(t *testing.T) {
	text := "\uFEFF{\"_haus\":1,\"_value\":\"a\"}\r\n{\"_haus\":1,\"_value\":[]}\n{\"_haus\":1,\"_value\":{\"_tag\":\"B\"}}"
	got, err := FromHausJSONLines([]byte(text))
	if err != nil || len(got) != 3 {
		t.Fatalf("got %v, %v", got, err)
	}
	// Read in chunks of one byte, the same.
	var streamed []Value
	for v, err := range ReadHausJSONLines(iotest.OneByteReader(strings.NewReader(text)), JSONLinesOptions{}) {
		if err != nil {
			t.Fatal(err)
		}
		streamed = append(streamed, v)
	}
	if len(streamed) != 3 || !Equals(mkArray(streamed), mkArray(got)) {
		t.Errorf("streamed %v", streamed)
	}
	if v, err := FromHausJSONLines(nil); err != nil || len(v) != 0 {
		t.Errorf("empty: %v %v", v, err)
	}
	tests := []struct {
		text string
		code ErrorCode
		line int
		path string
	}{
		{"{\"_haus\":1,\"_value\":\"a\"}\n\n{\"_haus\":1,\"_value\":\"a\"}\n", CodeJSONSyntax, 2, ""},
		{"{\"_haus\":1,\"_value\":\"a\"}\n\uFEFF{\"_haus\":1,\"_value\":\"a\"}\n", CodeJSONSyntax, 2, ""},
		{"{\"_haus\":1,\"_value\":\"a\"}\n{\"_haus\":1,\"_value\":[1]}\n", CodeHausJSONForm, 0, "$[1]._value[0]"},
		{"{\"_haus\":1,\"_value\":\"a\"}\n[1,\n", CodeJSONSyntax, 2, ""},
	}
	for _, tt := range tests {
		_, err := FromHausJSONLines([]byte(tt.text))
		var e *Error
		if !errors.As(err, &e) || e.Code != tt.code || e.Line != tt.line || e.Path != tt.path {
			t.Errorf("%q: got %v (line %d, path %q)", tt.text, err, e.Line, e.Path)
		}
	}
	for _, text := range []string{"1\n\n2\n", "1\n\uFEFF2\n", "1\r\n\r\n"} {
		_, err := ImportJSONLines([]byte(text))
		var e *Error
		if !errors.As(err, &e) || e.Code != CodeJSONSyntax || e.Line != 2 {
			t.Errorf("import %q: got %v", text, err)
		}
	}
	values, err := ImportJSONLines([]byte("1\n{\"a\":null}\n"))
	if err != nil || len(values) != 2 {
		t.Errorf("import lines: %v %v", values, err)
	}
	out := ToHausJSONLines([]Value{str("a"), Number{lit: "1"}})
	if !bytes.Equal(out, []byte("{\"_haus\":1,\"_value\":\"a\"}\n{\"_haus\":1,\"_value\":{\"_num\":\"1\"}}\n")) {
		t.Errorf("write lines: %s", out)
	}
}

func TestFloatSpelling(t *testing.T) {
	tests := map[float64]string{0.1: "0.1", 1e21: "1e21", 1.5e-7: "1.5e-7", 100: "100", 123456.75: "123456.75", 0.000001: "0.000001"}
	for f, want := range tests {
		if got := FormatFloat(f, 64); got != want {
			t.Errorf("%v: got %s, want %s", f, got, want)
		}
	}
	if got := Float32Value(2097152.25); got.(Number).String() != "2097152.2" {
		t.Errorf("float32: %v", got)
	}
	if got := FloatValue(math.Copysign(0, -1)); got.(Number).String() != "-0" {
		t.Errorf("zero: %v", got)
	}
	if f, ok := (Number{lit: "1e400"}).Float64(); ok {
		t.Errorf("1e400: %v", f)
	}
}

// TestJSONLinesTextLimit: each line has the text limit, without its line end
// and the byte order mark at the start of the stream (spec §16, "Streams"),
// however the input is cut.
func TestJSONLinesTextLimit(t *testing.T) {
	for _, c := range []struct {
		text      string
		n         int // values before the error
		code      ErrorCode
		line, col int
	}{
		{"123\n456\r\n789\r", 3, "", 0, 0},
		{"\uFEFF123\n4\n", 2, "", 0, 0},
		{"\uFEFF", 0, "", 0, 0},
		{"1\n1234\n?", 1, CodeTextTooLong, 2, 1},
		{"1\n123 \r\n", 1, CodeTextTooLong, 2, 1},
		{"\uFEFF1234\n", 0, CodeTextTooLong, 1, 2},
		{"1\n123\xff\n", 1, CodeInvalidUTF8, 2, 4},
		{"1\n1234\xff\n", 1, CodeTextTooLong, 2, 1},
		// Before a byte that isn't UTF-8, a carriage return is no line end.
		{"1\n12\r\xff\n", 1, CodeInvalidUTF8, 2, 4},
		{"1\n123\r\xff\n", 1, CodeTextTooLong, 2, 1},
		{"\uFEFF123\xff\n", 0, CodeInvalidUTF8, 1, 5},
		{"\uFEFF1234\xff\n", 0, CodeTextTooLong, 1, 2},
	} {
		for how, r := range map[string]io.Reader{"whole": strings.NewReader(c.text), "by byte": iotest.OneByteReader(strings.NewReader(c.text))} {
			n := 0
			var e *Error
			for _, err := range ReadImportJSONLines(r, JSONLinesOptions{Limits: Limits{MaxTextLength: 3}}) {
				if err != nil {
					if !errors.As(err, &e) {
						t.Fatalf("%q (%s): %v", c.text, how, err)
					}
					break
				}
				n++
			}
			if e == nil {
				e = &Error{}
			}
			if n != c.n || e.Code != c.code || e.Line != c.line || e.Column != c.col {
				t.Errorf("%q (%s): got %d values, then %q at %d:%d, want %d, then %q at %d:%d", c.text, how, n, e.Code, e.Line, e.Column, c.n, c.code, c.line, c.col)
			}
		}
	}
}
