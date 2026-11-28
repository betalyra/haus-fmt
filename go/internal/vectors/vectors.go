// Package vectors runs the test vectors of an official package's rule
// (spec/packages.md §6): extensions/*/profiles/*.vectors.haus.
package vectors

import (
	"errors"
	"maps"
	"os"
	"slices"
	"strings"
	"testing"

	haus "github.com/betalyra/haus-fmt/go"
	"github.com/betalyra/haus-fmt/go/schema"
)

// Run checks every vector of file with the official package called name,
// built into package schema, and its rule, which every compile checks, and
// with codecs, by type name:
//
//   - Accept: value (haus text of type) is accepted, and encoding what the
//     codec decoded writes exactly output, or value when there is none.
//   - Reject: value is valid for the schema of type (the package taken
//     shape-only), and the rule rejects it with codec-rejected, with the
//     codecs and without; with looser: ["T", …], also with a codec for each
//     type T that accepts every value of its schema.
//
// It returns the number of Accept and Reject vectors.
func Run(t *testing.T, name, file string, codecs map[string]schema.Codec) (accepted, rejected int) {
	t.Helper()
	names := slices.Sorted(maps.Keys(codecs))
	text := []byte("import " + name + "@1 (" + strings.Join(names, ", ") + ")")
	compile := func(opts ...schema.Option) *schema.Schema {
		s, err := schema.Parse(text, opts...)
		if err != nil {
			t.Fatal(err)
		}
		return s
	}
	official, ok := schema.Official(name)
	if !ok {
		t.Fatalf("%s is not built in", name)
	}
	plain := compile()
	shapeOnly := compile(schema.WithPackage(official.ShapeOnly()))
	withCodecs := compile(schema.WithCodec(slices.Collect(maps.Values(codecs))...))
	src, err := os.ReadFile(file)
	if err != nil {
		t.Fatal(err)
	}
	vectors, err := haus.ParseAll(src)
	if err != nil {
		t.Fatal(err)
	}
	typeOf := func(s *schema.Schema, n string) schema.Type {
		ty, err := s.Type(n)
		if err != nil {
			t.Fatal(err)
		}
		return ty
	}
	for _, v := range vectors {
		x := v.(haus.Variant)
		r := x.Arg(0).(haus.Record)
		get := func(k string) string {
			s, _ := r.Get(k)
			text, _ := s.(haus.String)
			return text.String()
		}
		typeName, text := get("type"), get("value")
		codec := codecs[typeName]
		ty := typeOf(withCodecs, typeName)
		if codec == nil || codec.TypeID() != ty.ID() {
			t.Fatalf("no codec for %s (%s)", typeName, ty.ID())
		}
		value, err := haus.Parse([]byte(text))
		if err != nil {
			t.Fatalf("%s: %v", text, err)
		}
		switch x.Tag().String() {
		case "Accept":
			accepted++
			if _, err := typeOf(plain, typeName).Decode(value); err != nil {
				t.Errorf("%s: rejected by the rule: %v", text, err)
			}
			host, err := schema.DecodeAs[any](ty, value)
			if err != nil {
				t.Errorf("%s: rejected: %v", text, err)
				continue
			}
			encoded, err := codec.Encode(host)
			if err != nil {
				t.Errorf("%s: encode: %v", text, err)
				continue
			}
			encoded, err = ty.Encode(encoded)
			if err != nil {
				t.Errorf("%s: encode: %v", text, err)
				continue
			}
			want := get("output")
			if want == "" {
				want = text
			}
			out := haus.FormatValue(encoded, haus.DefaultFormatOptions())
			if got := strings.TrimSuffix(string(out), "\n"); got != want {
				t.Errorf("%s: encodes to %s, want %s", text, got, want)
			}
		case "Reject":
			rejected++
			if _, err := typeOf(shapeOnly, typeName).Decode(value); err != nil {
				t.Errorf("%s: not valid for the schema: %v", text, err)
			}
			if _, err := typeOf(plain, typeName).Decode(value); !isRejected(err) {
				t.Errorf("%s: without codecs, got %v, want codec-rejected", text, err)
			}
			if _, err := ty.Decode(value); !isRejected(err) {
				t.Errorf("%s: with the codecs, got %v, want codec-rejected", text, err)
			}
			// With looser codecs of the application's for the types named,
			// the rule still rejects it: it is checked on the values the
			// schema decoded (spec/packages.md §6).
			if l, ok := r.Get("looser"); ok {
				var loose []schema.Codec
				for n := range l.(haus.Array).Values() {
					loose = append(loose, schema.NewCodec(typeOf(plain, n.(haus.String).String()).ID(),
						func(v haus.Value) (haus.Value, error) { return v, nil },
						func(v haus.Value) (haus.Value, error) { return v, nil }))
				}
				looser := compile(schema.WithCodec(loose...))
				if _, err := typeOf(looser, typeName).Decode(value); !isRejected(err) {
					t.Errorf("%s: with looser codecs, got %v, want codec-rejected", text, err)
				}
			}
		default:
			t.Fatalf("unknown vector %s", x.Tag().String())
		}
	}
	return accepted, rejected
}

// isRejected reports whether err is codec-rejected.
func isRejected(err error) bool {
	var e *haus.Error
	return errors.As(err, &e) && e.Code == haus.CodeCodecRejected
}
