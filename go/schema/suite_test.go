package schema_test

import (
	"bytes"
	"errors"
	"os"
	"path/filepath"
	"slices"
	"strings"
	"testing"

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
