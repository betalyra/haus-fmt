package schema_test

import (
	"bytes"
	"errors"
	"fmt"
	"io"
	"iter"
	"os"
	"path/filepath"
	"slices"
	"strconv"
	"strings"
	"testing"
	"testing/iotest"

	haus "github.com/betalyra/haus-fmt/go"
	"github.com/betalyra/haus-fmt/go/schema"
)

const suite = "../../test-suite/schema"

func canonical(t *testing.T, v haus.Value) string {
	t.Helper()
	return haus.Canonical(v)
}

func get(r haus.Record, key string) haus.Value {
	v, _ := r.Get(key)
	return v
}

func str(v haus.Value) string {
	s, _ := v.(haus.String)
	return s.String()
}

// strs is the strings of an array.
func strs(v haus.Value) []string {
	a, _ := v.(haus.Array)
	out := make([]string, a.Len())
	for i, x := range a.All() {
		out[i] = str(x)
	}
	return out
}

// schemaCase is one case of a .cases.haus file.
type schemaCase struct {
	ok         bool
	typ        string
	input      haus.Value
	output     haus.Value
	code, path string
	name       string
	secrets    []string // the places of the secrets in the decoded value
	hides      []string // what the error doesn't show
}

func readCases(t *testing.T, path string) []schemaCase {
	t.Helper()
	src, err := os.ReadFile(path)
	if err != nil {
		t.Fatal(err)
	}
	values, err := haus.ParseAll(src)
	if err != nil {
		t.Fatalf("%s: %v", path, err)
	}
	var cases []schemaCase
	for _, v := range values {
		x, ok := v.(haus.Variant)
		r, isPayload := x.Payload()
		if !ok || x.Tag().String() != "Ok" && x.Tag().String() != "Err" || !isPayload {
			t.Fatalf("%s: not a case: %v", path, v)
		}
		c := schemaCase{ok: x.Tag().String() == "Ok", typ: str(get(r, "type")), input: get(r, "input"),
			code: str(get(r, "code")), path: str(get(r, "path")), secrets: strs(get(r, "secrets")), hides: strs(get(r, "hides"))}
		c.output = get(r, "output")
		if c.output == nil {
			c.output = c.input
		}
		c.name = x.Tag().String() + " " + c.typ + " " + canonical(t, c.input)
		cases = append(cases, c)
	}
	return cases
}

func codeAndPath(err error) (code haus.ErrorCode, path string) {
	var e *haus.Error
	if errors.As(err, &e) {
		return e.Code, e.Path
	}
	return "", ""
}

// TestSchemaSuite runs test-suite/schema: every case on each schema file as
// written and without its attributes, which must not change any result.
func TestSchemaSuite(t *testing.T) {
	files, _ := filepath.Glob(filepath.Join(suite, "*.schema.haus"))
	if len(files) == 0 {
		t.Fatal("no schema files")
	}
	count := 0
	for _, file := range files {
		name := strings.TrimSuffix(filepath.Base(file), ".schema.haus")
		src, err := os.ReadFile(file)
		if err != nil {
			t.Fatal(err)
		}
		cases := readCases(t, filepath.Join(suite, name+".cases.haus"))
		for _, without := range []bool{false, true} {
			var opts []schema.Option
			if without {
				opts = append(opts, schema.WithoutAttributes())
			}
			s, err := schema.Parse(src, opts...)
			if err != nil {
				t.Fatalf("%s (without attributes: %v): %v", name, without, err)
			}
			for _, c := range cases {
				count++
				label := name + ": " + c.name
				if without {
					label += " (without attributes)"
				}
				typ, err := s.Type(c.typ)
				if err != nil {
					t.Errorf("%s: %v", label, err)
					continue
				}
				out, err := typ.Decode(c.input)
				switch {
				case c.ok && err != nil:
					t.Errorf("%s: failed to decode: %v", label, err)
				case c.ok:
					if got, want := canonical(t, revealed(out)), canonical(t, c.output); got != want {
						t.Errorf("%s: decoded as %s, expected %s", label, got, want)
					}
					checkSecrets(t, label, typ, out, c.secrets)
				case err == nil:
					t.Errorf("%s: decoded as %s, expected %s", label, out, c.code)
				default:
					code, path := codeAndPath(err)
					if string(code) != c.code || path != c.path {
						t.Errorf("%s: failed with %s at %s (%v), expected %s at %s", label, code, path, err, c.code, c.path)
					}
					checkHides(t, label, err, c.hides)
					for _, is := range s.Check(c.typ, []haus.Value{c.input}) {
						checkHides(t, label+" (check)", is.Err(), c.hides)
					}
					// Encoding, with the secrets revealed, fails alike (rule-rejected becomes cannot-encode).
					wantEncode := code
					if code == haus.CodeRuleRejected {
						wantEncode = haus.CodeCannotEncode
					}
					if _, eerr := typ.Encode(c.input, schema.RevealSecrets()); eerr == nil {
						t.Errorf("%s: encodes", label)
					} else if ecode, epath := codeAndPath(eerr); ecode != wantEncode || epath != path {
						t.Errorf("%s: encoding fails with %s at %s, decoding with %s at %s", label, ecode, epath, code, path)
					}
				}
			}
		}
	}
	t.Logf("schema suite: %d cases (each schema with and without its attributes)", count)
}

// checkHides checks that nothing an error says has one of the texts it must
// not show (test-suite/README.md, `hides`).
func checkHides(t *testing.T, label string, err error, hides []string) {
	t.Helper()
	var e *haus.Error
	if !errors.As(err, &e) {
		return
	}
	j, _ := e.MarshalJSON()
	for _, h := range hides {
		if strings.Contains(e.Error()+e.Found+e.Hint+string(j), h) {
			t.Errorf("%s: %q shows in %s", label, h, j)
		}
	}
}

// checkSecrets checks a decoded value of an Ok case against the places of
// its secrets (test-suite/README.md): encoding it with RevealSecrets gives
// it back, and it can be written; without the option, encoding fails with
// cannot-encode at one of them, or, without secrets, succeeds alike.
func checkSecrets(t *testing.T, label string, typ schema.Type, out schema.Decoded, secrets []string) {
	t.Helper()
	enc, err := typ.Encode(out.Reveal(), schema.RevealSecrets())
	if err != nil {
		t.Errorf("%s: encoding the result: %v", label, err)
		return
	}
	if canonical(t, enc) != canonical(t, out.Reveal()) {
		t.Errorf("%s: encoded as %s", label, canonical(t, enc))
	}
	if len(haus.Must(haus.FormatValue(enc, haus.DefaultFormatOptions()))) == 0 {
		t.Errorf("%s: decoded and encoded, but written as nothing", label)
	}
	found := out.Secrets()
	slices.Sort(found)
	want := slices.Sorted(slices.Values(secrets))
	if !slices.Equal(found, want) {
		t.Errorf("%s: secrets at %v, expected %v", label, found, want)
	}
	plain, err := typ.Encode(out.Reveal())
	switch {
	case len(secrets) == 0 && err != nil:
		t.Errorf("%s: encoding without secrets: %v", label, err)
	case len(secrets) == 0:
		if canonical(t, plain) != canonical(t, enc) {
			t.Errorf("%s: encoded without the option as %s", label, canonical(t, plain))
		}
		if v, ok := out.Value(); !ok || canonical(t, v) != canonical(t, enc) {
			t.Errorf("%s: holds no secret, but has no value", label)
		}
	default:
		code, path := codeAndPath(err)
		if code != haus.CodeCannotEncode || !slices.Contains(secrets, path) {
			t.Errorf("%s: encoding a secret without the option: %v, want cannot-encode at one of %v", label, err, secrets)
		}
		if _, ok := out.Value(); ok {
			t.Errorf("%s: holds a secret, but gives a value", label)
		}
	}
}

// TestTypedStreamSuite runs test-suite/stream/typed.cases.haus (spec §15,
// "Streams"): a Stream type decodes with Type.DecodeStream, whose errors
// carry the item's index; any other type with Type.Parse, one document.
// The decoded values are encoded and compared with output.
func TestTypedStreamSuite(t *testing.T) {
	dir := filepath.Join(suite, "..", "stream")
	src, err := os.ReadFile(filepath.Join(dir, "typed.schema.haus"))
	if err != nil {
		t.Fatal(err)
	}
	s, err := schema.Parse(src)
	if err != nil {
		t.Fatal(err)
	}
	text, err := os.ReadFile(filepath.Join(dir, "typed.cases.haus"))
	if err != nil {
		t.Fatal(err)
	}
	values, err := haus.ParseAll(text)
	if err != nil {
		t.Fatal(err)
	}
	t.Logf("%d cases", len(values))
	if len(values) == 0 {
		t.Fatal("no cases")
	}
	for _, v := range values {
		x, ok := v.(haus.Variant)
		r, isPayload := x.Payload()
		if !ok || x.Tag().String() != "Ok" && x.Tag().String() != "Err" || !isPayload {
			t.Fatalf("not a case: %v", v)
		}
		data := caseData(get(r, "text"))
		want := "Err " + str(get(r, "code")) + " at " + str(get(r, "path"))
		if x.Tag().String() == "Ok" {
			want = "Ok " + canonical(t, get(r, "output"))
		}
		typ, err := s.Type(str(get(r, "type")))
		if err != nil {
			t.Fatal(err)
		}
		got, err := decodeText(t, typ, data)
		if got != want {
			t.Errorf("%s %q: got %s (%v), want %s", typ.Name(), data, got, err, want)
		}
	}
}

// decodeText decodes a text with the type and encodes the result: "Ok"
// and its canonical form (an array of the items for a stream), or "Err",
// the code and the path.
func decodeText(t *testing.T, typ schema.Type, data []byte) (string, error) {
	t.Helper()
	fail := func(err error) (string, error) {
		code, path := codeAndPath(err)
		return "Err " + string(code) + " at " + path, err
	}
	if !typ.IsStream() {
		v, err := typ.Parse(data)
		if err != nil {
			return fail(err)
		}
		enc, err := typ.Encode(v.Reveal(), schema.RevealSecrets())
		if err != nil {
			return fail(err)
		}
		return "Ok " + canonical(t, enc), nil
	}
	var out []haus.Value
	for v, err := range typ.DecodeStream(bytes.NewReader(data), haus.StreamOptions{}) {
		if err != nil {
			return fail(err)
		}
		enc, err := typ.Encode(v.Reveal(), schema.RevealSecrets())
		if err != nil {
			return fail(err)
		}
		out = append(out, enc)
	}
	return "Ok " + canonical(t, haus.Must(haus.NewArray(out...))), nil
}

// limitCase is a case of test-suite/limits/cases.haus, whose head says how
// one is written: what to do with the text, and limits of its own (spec §7).
type limitCase struct {
	do     string
	text   []byte
	limits haus.Limits
	want   string // as outcome gives it
	placed bool   // whether want has the error's line and column
}

// toLimitCase reads a case; an unknown field is an error, so that no case
// is left out silently.
func toLimitCase(v haus.Value) (limitCase, error) {
	r, ok := v.(haus.Record)
	if !ok {
		return limitCase{}, fmt.Errorf("not a case: %v", v)
	}
	var c limitCase
	var line, column int
	ints := map[string]*int{
		"maxDepth": &c.limits.MaxDepth, "maxNumberLength": &c.limits.MaxNumberLength,
		"maxExponent": &c.limits.MaxExponent, "maxTextLength": &c.limits.MaxTextLength,
		"line": &line, "column": &column,
	}
	for key, x := range r.All() {
		variant, _ := x.(haus.Variant)
		switch n := ints[key]; {
		case key == "do":
			c.do = variant.Tag().String()
		case key == "text":
			c.text = []byte(str(x))
		case key == "result":
			args := variant.Args()
			if len(args) != 1 {
				return c, fmt.Errorf("not a result: %v", v)
			}
			if values, ok := args[0].(haus.Array); ok && variant.Tag().String() == "Ok" {
				c.want = okOf(values.Items())
			} else if code, ok := args[0].(haus.String); ok && variant.Tag().String() == "Err" {
				c.want = "Err " + code.String()
			}
		case key == "maxDepth" && variant.Tag().String() == "Unsupported":
			*n = haus.MaxSupportedDepth + 1
		case n != nil:
			i, err := strconv.Atoi(haus.Canonical(x))
			if err != nil {
				return c, fmt.Errorf("%s isn't an integer: %v", key, v)
			}
			*n = i
		default:
			return c, fmt.Errorf("unknown field %s: %v", key, v)
		}
	}
	if c.want == "" || (line == 0) != (column == 0) {
		return c, fmt.Errorf("not a case: %v", v)
	}
	if line > 0 {
		c.placed = true
		c.want += fmt.Sprintf(" at %d:%d", line, column)
	}
	return c, nil
}

func okOf(values []haus.Value) string {
	forms := make([]string, len(values))
	for i, v := range values {
		forms[i] = haus.Canonical(v)
	}
	return "Ok " + strings.Join(forms, ", ")
}

// run does what the case says, a text that is read in pieces from r: the
// values, or the error's code, and its place if the case has one.
func (c limitCase) run(anything schema.Type, r io.Reader) (string, error) {
	var values []haus.Value
	var err error
	one := func(v haus.Value, e error) { values, err = []haus.Value{v}, e }
	each := func(items iter.Seq2[haus.Value, error]) {
		for v, e := range items {
			if e != nil {
				err = e
				return
			}
			values = append(values, v)
		}
	}
	switch c.do {
	case "Parse":
		one(haus.ParseWith(c.text, c.limits))
	case "Stream":
		each(haus.NewStreamReader(r, haus.StreamOptions{Limits: c.limits}).All())
	case "ReadJson":
		one(haus.FromHausJSONWith(c.text, c.limits))
	case "ImportJson":
		one(haus.ImportJSONWith(c.text, c.limits))
	case "ReadJsonLines":
		each(haus.ReadHausJSONLines(r, haus.JSONLinesOptions{Limits: c.limits}))
	case "Write":
		v, e := haus.Parse(c.text)
		if e != nil {
			return "", e
		}
		one(anything.Encode(v, schema.WithLimits(c.limits)))
	default:
		return "", fmt.Errorf("unknown do %q", c.do)
	}
	if err == nil {
		return okOf(values), nil
	}
	var e *haus.Error
	if !errors.As(err, &e) {
		return "", err
	}
	if c.placed {
		return fmt.Sprintf("Err %s at %d:%d", e.Code, e.Line, e.Column), nil
	}
	return "Err " + string(e.Code), nil
}

// TestLimitsSuite runs test-suite/limits/cases.haus, the texts of streams
// also one byte at a time and in two pieces split at every byte.
func TestLimitsSuite(t *testing.T) {
	src, err := os.ReadFile(filepath.Join(suite, "..", "limits", "cases.haus"))
	if err != nil {
		t.Fatal(err)
	}
	values, err := haus.ParseAll(src)
	if err != nil {
		t.Fatal(err)
	}
	t.Logf("%d cases", len(values))
	if len(values) == 0 {
		t.Fatal("no cases")
	}
	anything := mustType(t, mustSchema(t, "type A = Any"), "A")
	for _, v := range values {
		c, err := toLimitCase(v)
		if err != nil {
			t.Fatal(err)
		}
		readers := []io.Reader{bytes.NewReader(c.text), iotest.OneByteReader(bytes.NewReader(c.text))}
		for i := range c.text {
			readers = append(readers, io.MultiReader(bytes.NewReader(c.text[:i]), bytes.NewReader(c.text[i:])))
		}
		for i, r := range readers {
			got, err := c.run(anything, r)
			if err != nil {
				t.Fatal(err)
			}
			if got != c.want {
				t.Errorf("%v, reader %d: got %s, want %s", v, i, got, c.want)
			}
		}
	}
}

// TestLimitsSuiteUnknown: a case the runner doesn't know is an error.
func TestLimitsSuiteUnknown(t *testing.T) {
	if _, err := toLimitCase(mustParse(t, `{ do: Parse, maxDeep: 1, text: "1", result: Ok([1]) }`)); err == nil {
		t.Error("an unknown field is read")
	}
	c, err := toLimitCase(mustParse(t, `{ do: Other, text: "1", result: Ok([1]) }`))
	if err != nil {
		t.Fatal(err)
	}
	if got, err := c.run(schema.Type{}, nil); err == nil {
		t.Errorf("an unknown do gives %s", got)
	}
}

// TestInvalidSchemas: every schema in test-suite/schema/invalid is rejected
// with the code in its .error file.
func TestInvalidSchemas(t *testing.T) {
	files, _ := filepath.Glob(filepath.Join(suite, "invalid", "*.schema.haus"))
	if len(files) == 0 {
		t.Fatal("no invalid schemas")
	}
	for _, file := range files {
		want, err := os.ReadFile(strings.TrimSuffix(file, ".schema.haus") + ".error")
		if err != nil {
			t.Fatal(err)
		}
		src, _ := os.ReadFile(file)
		_, err = schema.Parse(src)
		code, _ := codeAndPath(err)
		if err == nil || string(code) != strings.TrimSpace(string(want)) {
			t.Errorf("%s: got %v, want %s", filepath.Base(file), err, strings.TrimSpace(string(want)))
		}
	}
	t.Logf("invalid schemas: %d", len(files))
}
