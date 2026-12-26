package schema_test

import (
	"bytes"
	"encoding/json"
	"fmt"
	"log/slog"
	"slices"
	"strings"
	"testing"

	haus "github.com/betalyra/haus-fmt/go"
	"github.com/betalyra/haus-fmt/go/schema"
)

// TestGenericDecoderHidesSecrets: every decoder that applies a schema,
// without a host type, gives a decoded value that hides its secrets (spec
// §15, "decode.secret.generic-decoders", "decode.secret.not-a-value"):
// printing, logging and encoding/json show <redacted>; it gives a haus value
// only revealed; encoding with the schema refuses the secret unless the
// program reveals it, and then writes it in full.
func TestGenericDecoderHidesSecrets(t *testing.T) {
	s := mustSchema(t, "type Config = { name: String, key: Secret String }")
	ty, _ := s.Type("Config")
	text := `{ name: "a", key: "hunter2" }`
	decoded := map[string]schema.Decoded{}
	var err error
	if decoded["Parse"], err = ty.Parse([]byte(text)); err != nil {
		t.Fatal(err)
	}
	if decoded["Decode"], err = ty.Decode(mustParse(t, text)); err != nil {
		t.Fatal(err)
	}
	if decoded["FromJSON"], err = ty.FromJSON([]byte(`{"name": "a", "key": "hunter2"}`)); err != nil {
		t.Fatal(err)
	}
	for how, out := range decoded {
		if _, ok := out.Value(); ok || !slices.Equal(out.Secrets(), []string{"$.key"}) {
			t.Fatalf("%s: the secret is not hidden: %v", how, out.Secrets())
		}
		var logged bytes.Buffer
		slog.New(slog.NewTextHandler(&logged, nil)).Info("config", "config", out)
		j, _ := json.Marshal(out)
		shown := []string{out.String(), fmt.Sprintf("%v %+v %#v %s %q", out, out, out, out, out), logged.String(), string(j)}
		for _, s := range shown {
			if strings.Contains(s, "hunter2") {
				t.Errorf("%s: the secret shows: %s", how, s)
			}
		}
		// Encoding refuses it, without showing it.
		for _, err := range []error{
			func() error { _, err := ty.Encode(out.Reveal()); return err }(),
			func() error { _, err := ty.Format(out.Reveal(), haus.DefaultFormatOptions()); return err }(),
			func() error { _, err := ty.ToJSON(out.Reveal()); return err }(),
		} {
			if code, path := codeAndPath(err); code != haus.CodeCannotEncode || path != "$.key" || strings.Contains(err.Error(), "hunter2") {
				t.Errorf("%s: encoding gives %v, want cannot-encode at $.key", how, err)
			}
		}
		// Revealed, it is written in full: decode, encode, decode.
		enc, err := ty.Encode(out.Reveal(), schema.RevealSecrets())
		if err != nil {
			t.Fatal(err)
		}
		written := haus.Must(haus.FormatValue(enc, haus.DefaultFormatOptions()))
		if !strings.Contains(string(written), `"hunter2"`) {
			t.Errorf("%s: encoded as %s", how, written)
		}
		if formatted, err := ty.Format(out.Reveal(), haus.DefaultFormatOptions(), schema.RevealSecrets()); err != nil || string(formatted) != string(written) {
			t.Errorf("%s: Format gives %s (%v)", how, formatted, err)
		}
		if j, err := ty.ToJSON(out.Reveal(), schema.RevealSecrets()); err != nil || !strings.Contains(string(j), `"hunter2"`) {
			t.Errorf("%s: ToJSON gives %s (%v)", how, j, err)
		}
	}
}

// TestSecretsInStreams: a stream decoder hides secrets too.
func TestSecretsInStreams(t *testing.T) {
	ty := mustType(t, mustSchema(t, "type Keys = Stream (Secret String)"), "Keys")
	for v, err := range ty.DecodeStream(strings.NewReader(`"a", "b",`), haus.StreamOptions{}) {
		if err != nil {
			t.Fatal(err)
		}
		if v.String() != "<redacted>" || !slices.Equal(v.Secrets(), []string{"$"}) {
			t.Errorf("got %v at %v", v, v.Secrets())
		}
	}
}

// TestSecretsInUnexportedFields: fmt can't call the methods of a value in an
// unexported field; it shows a Decoded and a Secret there as an address, for
// every verb and whatever holds them.
func TestSecretsInUnexportedFields(t *testing.T) {
	ty := mustType(t, mustSchema(t, "type Config = { name: String, key: Secret String }"), "Config")
	d, err := ty.Parse([]byte(`{ name: "a", key: "hunter2" }`))
	if err != nil {
		t.Fatal(err)
	}
	type field struct{ d schema.Decoded }
	type embedded struct{ field }
	type defined schema.Decoded // without its methods
	for _, holder := range []any{
		field{d}, &field{d}, embedded{field{d}}, []field{{d}}, map[string]field{"a": {d}}, defined(d),
		struct{ p *schema.Decoded }{&d},
		struct{ any any }{d},
		struct{ list []schema.Decoded }{[]schema.Decoded{d}},
		struct{ byName map[string]schema.Decoded }{map[string]schema.Decoded{"a": d}},
		struct{ s schema.Secret[string] }{schema.NewSecret("hunter2")},
		struct{ s schema.Secret[[]string] }{schema.NewSecret([]string{"hunter2"})},
		struct {
			s schema.Secret[struct{ Key string }]
		}{schema.NewSecret(struct{ Key string }{"hunter2"})},
		struct{ s *schema.Secret[haus.Value] }{new(schema.NewSecret(d.Reveal()))},
	} {
		for _, verb := range []string{"%v", "%+v", "%#v", "%s", "%q", "%x", "%d"} {
			if s := fmt.Sprintf(verb, holder); strings.Contains(s, "hunter2") || strings.Contains(s, fmt.Sprintf("%x", "hunter2")) {
				t.Errorf("%T, %s: the secret shows: %s", holder, verb, s)
			}
		}
	}
}

// TestCheckCountsNothingInSecrets: what a check finds inside a secret counts
// against no cap (spec §14, schema.check.no-hints-in-secret): neither the
// hints left out, nor whether it stopped, nor the hints and errors reported
// after it tell how much is inside.
func TestCheckCountsNothingInSecrets(t *testing.T) {
	s := mustSchema(t, `type Root = { hints: Secret { a?: Int }, errors: Secret (Array Int), after: { a?: Int }, last: Int }`)
	for _, n := range []int{1, schema.MaxHints + 1, 3 * schema.MaxHints} {
		var hints strings.Builder
		for i := range n {
			fmt.Fprintf(&hints, "k%d: 1, ", i)
		}
		text := fmt.Sprintf(`{ hints: { %s }, errors: [%s], after: { b: 1 }, last: "x" }`, &hints, strings.Repeat(`"x", `, n))
		r := s.CheckTextResult("Root", []byte(text), schema.CheckOptions{})
		var got []string
		for _, i := range r.Issues {
			got = append(got, i.Path+" "+string(i.Code))
		}
		slices.Sort(got)
		want := []string{"$.after.b unlisted-field", "$.errors invalid-secret", "$.last type-mismatch"}
		if !slices.Equal(got, want) || r.HintsLeftOut != 0 || r.Stopped {
			t.Errorf("%d inside: %v, %d hints left out, stopped %v", n, got, r.HintsLeftOut, r.Stopped)
		}
	}
}

// TestPlainValueAtASecretIsRefused: every encoder takes plain values, so
// what stands where the type has a Secret is one, wherever that is: it is
// cannot-encode at the outermost Secret, and no part of the error shows it.
func TestPlainValueAtASecretIsRefused(t *testing.T) {
	s := mustSchema(t, `type Field = { n: Int, k: Secret String }
type List = Array (Secret String)
type Keys = Map (Secret String)
type Perhaps = Maybe (Secret String)
type Args = < Pair Int (Secret String) | Login { k: Secret String } >
type Box a = { value: a }
type Generic = Box (Secret String)
type Tree = { k?: Secret String, kids: Array Tree }
type Name = Secret String
type Named = { k: Name }
type Twice = Secret Name
type Open = { inner: Secret { hunter2: Secret String } }
type Wrong = { k: Secret Int }`)
	layouts := []haus.FormatOptions{haus.Pretty.Options(), haus.Compact.Options(), haus.Minimised.Options()}
	for _, c := range []struct{ name, text, path string }{
		{"Field", `{ n: 1, k: "hunter2" }`, "$.k"},
		{"List", `["hunter2"]`, "$[0]"},
		{"Keys", `{ a: "hunter2" }`, "$.a"},
		{"Perhaps", `Some("hunter2")`, "$[0]"},
		{"Args", `Pair(1, "hunter2")`, "$[1]"},
		{"Args", `Login { k: "hunter2" }`, "$.k"},
		{"Generic", `{ value: "hunter2" }`, "$.value"},
		{"Tree", `{ kids: [{ kids: [] }, { k: "hunter2", kids: [] }] }`, "$.kids[1].k"},
		{"Named", `{ k: "hunter2" }`, "$.k"},
		{"Twice", `"hunter2"`, "$"},
		{"Open", `{ inner: { hunter2: "hunter2" } }`, "$.inner"},
		{"Wrong", `{ k: "hunter2" }`, "$.k"},
	} {
		ty, v := mustType(t, s, c.name), mustParse(t, c.text)
		var out bytes.Buffer
		refused := func(how string, err error) {
			path := c.path
			if strings.Contains(how, "Lines") {
				path = "$[0]" + path[1:]
			}
			if code, at := codeAndPath(err); code != haus.CodeCannotEncode || at != path || strings.Contains(fmt.Sprintf("%+v", err), "hunter2") {
				t.Errorf("%s, %s: got %v, want cannot-encode at %s", c.name, how, err, path)
			}
		}
		_, err := ty.Encode(v)
		refused("Encode", err)
		for _, layout := range layouts {
			_, err = ty.Format(v, layout)
			refused("Format", err)
			refused("FormatTo", ty.FormatTo(&out, v, layout))
		}
		_, err = ty.ToJSON(v)
		refused("ToJSON", err)
		_, err = ty.AppendJSON(nil, v)
		refused("AppendJSON", err)
		refused("JSONTo", ty.JSONTo(&out, v))
		_, err = ty.ToJSONLines([]haus.Value{v})
		refused("ToJSONLines", err)
		refused("JSONLinesTo", ty.JSONLinesTo(&out, []haus.Value{v}))
		if strings.Contains(out.String(), "hunter2") {
			t.Errorf("%s: written: %s", c.name, &out)
		}
	}
	// A codec gives a plain value.
	id := schema.NewCodecFor("Field",
		func(v haus.Value) (haus.Value, error) { return v, nil },
		func(v haus.Value) (haus.Value, error) { return v, nil })
	s, err := schema.Parse([]byte("type Field = { k: Secret String }"), schema.WithCodec(id))
	if err != nil {
		t.Fatal(err)
	}
	_, err = schema.EncodeFrom(mustType(t, s, "Field"), mustParse(t, `{ k: "hunter2" }`))
	if code, at := codeAndPath(err); code != haus.CodeCannotEncode || at != "$.k" || strings.Contains(err.Error(), "hunter2") {
		t.Errorf("EncodeFrom: got %v, want cannot-encode at $.k", err)
	}
}
