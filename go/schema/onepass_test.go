package schema_test

import (
	"bytes"
	"errors"
	"os"
	"path/filepath"
	"reflect"
	"strings"
	"testing"

	haus "github.com/betalyra/haus-fmt/go"
	"github.com/betalyra/haus-fmt/go/schema"
)

// sameError reports whether two errors are the same: both nil, or two
// *haus.Error with the same fields.
func sameError(a, b error) bool {
	if a == nil || b == nil {
		return a == nil && b == nil
	}
	var x, y *haus.Error
	if !errors.As(a, &x) || !errors.As(b, &y) {
		return a.Error() == b.Error()
	}
	return reflect.DeepEqual(*x, *y)
}

// onePassLimits are the limits the one-pass paths are compared with: the
// defaults, and small ones that the values of the suite and of the fuzzer
// reach (a float's spelling longer than its literal, nesting, length).
var onePassLimits = []haus.Limits{{}, {MaxNumberLength: 6}, {MaxDepth: 3}, {MaxDepth: 1, MaxTextLength: 12}}

// checkFormat: Type.Format writes what Type.Encode followed by
// haus.FormatValue writes, or fails with the same error, in every layout.
func checkFormat(t *testing.T, label string, ty schema.Type, v haus.Value) {
	t.Helper()
	for _, lim := range onePassLimits {
		for _, layout := range []haus.Layout{haus.Minimised, haus.Compact, haus.Pretty} {
			for _, reveal := range []bool{false, true} {
				opts := []schema.ValueOption{schema.WithLimits(lim)}
				if reveal {
					opts = append(opts, schema.RevealSecrets())
				}
				var want []byte
				enc, werr := ty.Encode(v, opts...)
				if werr == nil {
					want, werr = haus.FormatValue(enc, withLayout(layout))
				}
				got, err := ty.Format(v, withLayout(layout), opts...)
				if !bytes.Equal(got, want) || !sameError(err, werr) {
					t.Fatalf("%s: Format (%s, %+v, reveal %v) gives %q (%v), Encode and FormatValue %q (%v)", label, layout, lim, reveal, got, err, want, werr)
				}
			}
		}
	}
}

// checkParse: Type.Parse reads what haus.Parse followed by Type.Decode
// reads, or fails with the same error.
func checkParse(t *testing.T, label string, ty schema.Type, src []byte) {
	t.Helper()
	for _, lim := range onePassLimits {
		opts := schema.WithLimits(lim)
		var want schema.Decoded
		v, werr := haus.ParseWith(src, lim)
		var e *haus.Error
		switch {
		case werr == nil:
			want, werr = ty.Decode(v, opts)
		case errors.As(werr, &e) && e.Code == haus.CodeNotOneValue:
			e.Path = "$" // with a type, the text is wrong as a value (spec §15)
		}
		got, err := ty.Parse(src, opts)
		if !sameError(err, werr) || err == nil && (!haus.Equals(revealed(got), revealed(want)) || got.String() != want.String()) {
			t.Fatalf("%s: Parse (%+v) of %q gives %v (%v), Parse and Decode %v (%v)", label, lim, src, got, err, want, werr)
		}
	}
}

// checkOnePass compares the one-pass paths with the two passes for a value
// and the texts it is written as.
func checkOnePass(t *testing.T, label string, ty schema.Type, v haus.Value) {
	t.Helper()
	checkFormat(t, label, ty, v)
	for _, layout := range []haus.Layout{haus.Minimised, haus.Pretty} {
		checkParse(t, label, ty, haus.Must(haus.FormatValue(v, withLayout(layout))))
	}
	if out, err := ty.Decode(v); err == nil {
		checkFormat(t, label+" (decoded)", ty, out.Reveal())
	}
}

// typesOf returns the types of a schema that can describe a whole value.
func typesOf(s *schema.Schema) []schema.Type {
	var out []schema.Type
	for _, d := range s.Definitions() {
		if ty, err := s.Type(d.Name); err == nil {
			out = append(out, ty)
		}
	}
	return out
}

// TestOnePassSuite: every input of test-suite/schema, with every type of its
// schema file, is written by Type.Format and read by Type.Parse as in two
// passes, errors included.
func TestOnePassSuite(t *testing.T) {
	files, _ := filepath.Glob(filepath.Join(suite, "*.schema.haus"))
	count := 0
	for _, file := range files {
		name := strings.TrimSuffix(filepath.Base(file), ".schema.haus")
		src, err := os.ReadFile(file)
		if err != nil {
			t.Fatal(err)
		}
		s, err := schema.Parse(src)
		if err != nil {
			t.Fatal(err)
		}
		types := typesOf(s)
		for _, c := range readCases(t, filepath.Join(suite, name+".cases.haus")) {
			for _, ty := range types {
				checkOnePass(t, name+": "+c.name+" as "+ty.Name(), ty, c.input)
				count++
			}
		}
	}
	if count == 0 {
		t.Fatal("no cases")
	}
	t.Logf("one pass: %d values and types", count)
}

// TestFormatOptions: Type.Format takes an indent and width of 0 literally;
// negative ones are refused when the options are made.
func TestFormatOptions(t *testing.T) {
	s := mustSchema(t, `type P = { a: Array Int }`)
	ty, _ := s.Type("P")
	v, _ := haus.Parse([]byte(`{ a: [1, 2] }`))
	got, err := ty.Format(v, haus.FormatOptions{})
	if want := "{\na: [\n1,\n2,\n],\n}\n"; err != nil || string(got) != want {
		t.Errorf("zero options: %q, %v; want %q", got, err, want)
	}
	for _, o := range [][2]int{{-1, 80}, {2, -1}} {
		_, err := haus.NewFormatOptions(haus.Pretty, o[0], o[1])
		var e *haus.Error
		if !errors.Is(err, haus.ErrInvalidOptions) || errors.As(err, &e) {
			t.Errorf("%v: %v, want ErrInvalidOptions without a code", o, err)
		}
	}
}

// FuzzOnePass: for any text and any type of the suite's schemas, Type.Parse
// gives what haus.Parse and Type.Decode give, and Type.Format of each value
// of the text what Type.Encode and haus.FormatValue give, errors included.
//
// An input is a text and the number of a type, which the fuzzer changes too:
// it goes through many more inputs than if it tried every type on each. The
// seeds have each input of the suite with a few types of other schemas:
// TestOnePassSuite tries all those of its own.
func FuzzOnePass(f *testing.F) {
	var types []schema.Type
	seedSchemas(f, func(src string) {
		if s, err := schema.Parse([]byte(src)); err == nil {
			types = append(types, typesOf(s)...)
		}
	})
	const typesPerSeed = 8
	files, _ := filepath.Glob(filepath.Join(suite, "*.cases.haus"))
	next := uint(0)
	for _, file := range files {
		b, _ := os.ReadFile(file)
		values, _ := haus.ParseAll(b)
		for _, v := range values {
			r := v.(haus.Variant).Arg(0).(haus.Record)
			if in, ok := r.Get("input"); ok {
				text := haus.Must(haus.FormatValue(in, haus.Minimised.Options()))
				for range typesPerSeed {
					f.Add(text, next%uint(len(types)))
					next += 7 // not a divisor of the types: each comes up
				}
			}
		}
	}
	f.Fuzz(func(t *testing.T, data []byte, number uint) {
		ty := types[number%uint(len(types))]
		checkParse(t, ty.Name(), ty, data)
		values, err := haus.ParseAll(data)
		if err != nil {
			return
		}
		for _, v := range values {
			checkFormat(t, ty.Name(), ty, v)
		}
	})
}
