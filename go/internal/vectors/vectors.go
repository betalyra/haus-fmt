// Package vectors runs the test vectors of an official package's rule
// (spec/packages.md §6): extensions/*/profiles/*.vectors.haus.
package vectors

import (
	"errors"
	"fmt"
	"maps"
	"os"
	"path/filepath"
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
//     codec decoded writes exactly output, or value when there is none; with
//     reshaped: ["T", …], also with a codec for each type T that accepts
//     every value of its schema and decodes it to a host value of another
//     form (a wrapper).
//   - Reject: value is valid for the schema of type (the package taken
//     shape-only), and the rule rejects it with rule-rejected, naming the
//     rule (the file's name) and a type of the package, with the codecs and
//     without; with looser: ["T", …], also with a codec for each type T that
//     accepts every value of its schema, with the same error (place, type
//     and rule).
//
// Every vector is also checked with [schema.Schema.CheckValues], which
// accepts what decoding accepts and rejects the rest with the same code,
// place, type and rule. A key a vector doesn't know is an error. It returns the
// number of Accept and Reject vectors.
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
	// The rule's name is the vectors file's: wgs84.vectors.haus.
	rule := strings.TrimSuffix(filepath.Base(file), ".vectors.haus")
	// decode decodes value as typeName with s, and checks it with s too
	// (spec/packages.md §6): the check accepts what decoding accepts and
	// rejects the rest with the same code, at the same place.
	decode := func(s *schema.Schema, what, typeName, text string, value haus.Value) error {
		_, err := typeOf(s, typeName).Decode(value)
		res := s.CheckValues(typeName, []haus.Value{value}, schema.CheckOptions{First: true})
		var issue *schema.Issue
		for i := range res.Issues {
			if res.Issues[i].Severity == schema.SeverityError {
				issue = &res.Issues[i]
				break
			}
		}
		var e *haus.Error
		switch {
		case err == nil && issue != nil:
			t.Errorf("%s: %s, decoding accepts it, the check gives %v", text, what, issue)
		case err != nil && issue == nil:
			t.Errorf("%s: %s, decoding gives %v, the check accepts it", text, what, err)
		case errors.As(err, &e) && (issue.Code != e.Code || issue.Path != e.Path || issue.Type != e.Type || issue.Rule != e.Rule):
			t.Errorf("%s: %s, decoding gives %v, the check %v", text, what, e, issue)
		}
		return err
	}
	// rejectedBy checks that err is the rule's rule-rejected, naming the
	// vectors' rule and a type of the package, and, when first is not the
	// zero rejection, the same as first: the same place, type and rule.
	rejectedBy := func(err error, what, text string, first rejection) rejection {
		var e *haus.Error
		if !errors.As(err, &e) || e.Code != haus.CodeRuleRejected {
			t.Errorf("%s: %s, got %v, want rule-rejected", text, what, err)
			return rejection{}
		}
		got := rejection{e.Path, e.Type, e.Rule}
		switch {
		case e.Rule != rule || !strings.HasPrefix(e.Type, name+"@1#"):
			t.Errorf("%s: %s, rejected by type %q rule %q, want %s of %s", text, what, e.Type, e.Rule, rule, name)
		case e.Cause != nil:
			t.Errorf("%s: %s, rule-rejected with a cause: %v", text, what, e.Cause)
		case first != (rejection{}) && got != first:
			t.Errorf("%s: %s, got %v, want the same error as without codecs: %+v", text, what, e, first)
		}
		return got
	}
	// application's makes a codec of the application's for each type of
	// the array of names l, with decode and encode.
	application := func(l haus.Value, decode func(haus.Value) (any, error), encode func(any) (haus.Value, error)) map[string]schema.Codec {
		m := map[string]schema.Codec{}
		for n := range l.(haus.Array).Values() {
			n := n.(haus.String).String()
			m[n] = schema.NewCodec(typeOf(plain, n).ID(), decode, encode)
		}
		return m
	}
	for _, v := range vectors {
		x := v.(haus.Variant)
		r := x.Arg(0).(haus.Record)
		known := map[string][]string{
			"Accept": {"type", "value", "output", "reshaped", "note"},
			"Reject": {"type", "value", "looser", "note"},
		}[x.Tag().String()]
		if known == nil {
			t.Fatalf("unknown vector %s", x.Tag().String())
		}
		for k := range r.All() {
			if !slices.Contains(known, k) {
				t.Fatalf("%s: unknown key %s of %s", haus.Canonical(r), k, x.Tag().String())
			}
		}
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
			if err := decode(plain, "without codecs", typeName, text, value); err != nil {
				t.Errorf("%s: rejected by the rule: %v", text, err)
			}
			if err := decode(withCodecs, "with the codecs", typeName, text, value); err != nil {
				t.Errorf("%s: rejected: %v", text, err)
			}
			want := get("output")
			if want == "" {
				want = text
			}
			roundTrip := func(what string, s *schema.Schema, codec schema.Codec) {
				ty := typeOf(s, typeName)
				host, err := schema.DecodeAs[any](ty, value)
				if err != nil {
					t.Errorf("%s: %s, rejected: %v", text, what, err)
					return
				}
				encoded, err := codec.Encode(host)
				if err != nil {
					t.Errorf("%s: %s, encode: %v", text, what, err)
					return
				}
				encoded, err = ty.Encode(encoded)
				if err != nil {
					t.Errorf("%s: %s, encode: %v", text, what, err)
					return
				}
				out := haus.FormatValue(encoded, haus.DefaultFormatOptions())
				if got := strings.TrimSuffix(string(out), "\n"); got != want {
					t.Errorf("%s: %s, encodes to %s, want %s", text, what, got, want)
				}
			}
			roundTrip("with the codecs", withCodecs, codec)
			// With codecs of the application's for the types named that
			// give host values of another form, it is still accepted and
			// written back the same: a rule sees the values the schema
			// decoded, never what an inner codec made of them
			// (spec/packages.md §6).
			if l, ok := r.Get("reshaped"); ok {
				all := maps.Clone(codecs)
				maps.Copy(all, application(l,
					func(v haus.Value) (any, error) { return reshapedHost{v}, nil },
					func(x any) (haus.Value, error) {
						h, ok := x.(reshapedHost)
						if !ok {
							return nil, &haus.Error{Code: haus.CodeCannotEncode, Message: fmt.Sprintf("takes a reshaped host value, not a %T", x)}
						}
						return h.v, nil
					}))
				reshaped := compile(schema.WithCodec(slices.Collect(maps.Values(all))...))
				if err := decode(reshaped, "with reshaping codecs", typeName, text, value); err != nil {
					t.Errorf("%s: with reshaping codecs, rejected: %v", text, err)
				}
				roundTrip("with reshaping codecs", reshaped, all[typeName])
			}
		case "Reject":
			rejected++
			if err := decode(shapeOnly, "shape-only", typeName, text, value); err != nil {
				t.Errorf("%s: not valid for the schema: %v", text, err)
			}
			first := rejectedBy(decode(plain, "without codecs", typeName, text, value), "without codecs", text, rejection{})
			rejectedBy(decode(withCodecs, "with the codecs", typeName, text, value), "with the codecs", text, first)
			// With looser codecs of the application's for the types named,
			// the rule still rejects it: it is checked on the values the
			// schema decoded (spec/packages.md §6).
			if l, ok := r.Get("looser"); ok {
				loose := application(l,
					func(v haus.Value) (any, error) { return v, nil },
					func(x any) (haus.Value, error) { return x.(haus.Value), nil })
				looser := compile(schema.WithCodec(slices.Collect(maps.Values(loose))...))
				rejectedBy(decode(looser, "with looser codecs", typeName, text, value), "with looser codecs", text, first)
			}
		}
	}
	return accepted, rejected
}

// rejection is where a rule rejected a value, the type and the rule.
type rejection struct{ path, typeID, rule string }

// reshapedHost is the host value of a reshaping codec: the value in a
// wrapper, another form than a codec's default one.
type reshapedHost struct{ v haus.Value }
