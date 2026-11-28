package schema_test

import (
	"bytes"
	"encoding/json"
	"errors"
	"os"
	"reflect"
	"slices"
	"strings"
	"testing"

	haus "github.com/betalyra/haus-fmt/go"
	"github.com/betalyra/haus-fmt/go/schema"
)

const jsonSuite = "../../test-suite/json"

// bom is a byte order mark.
var bom = string(rune(0xFEFF))

// sameJSON compares two JSON texts as data: member order and whitespace
// don't matter, numbers compare by their text.
func sameJSON(t *testing.T, got []byte, want string) bool {
	t.Helper()
	decode := func(b []byte) any {
		d := json.NewDecoder(bytes.NewReader(b))
		d.UseNumber()
		var x any
		if err := d.Decode(&x); err != nil {
			t.Fatalf("not JSON: %s: %v", b, err)
		}
		return x
	}
	return reflect.DeepEqual(decode(got), decode([]byte(want)))
}

func loadJSONSuite(t *testing.T, opts ...schema.Option) *schema.Schema {
	t.Helper()
	s, err := schema.Load(jsonSuite+"/schema-based.schema.haus", opts...)
	if err != nil {
		t.Fatal(err)
	}
	return s
}

// TestSchemaJSONSuite runs test-suite/json/schema-based.cases.haus, on the
// schema as written and without its attributes. Writing and encoding reveal
// secrets; writing again without the option fails at one of the case's
// secrets, or, without secrets, gives the same JSON.
func TestSchemaJSONSuite(t *testing.T) {
	src, err := os.ReadFile(jsonSuite + "/schema-based.cases.haus")
	if err != nil {
		t.Fatal(err)
	}
	cases, err := haus.ParseAll(src)
	if err != nil {
		t.Fatal(err)
	}
	for _, without := range []bool{false, true} {
		var opts []schema.Option
		if without {
			opts = append(opts, schema.WithoutAttributes())
		}
		s := loadJSONSuite(t, opts...)
		counts := map[string]int{}
		for _, v := range cases {
			x := v.(haus.Variant)
			r := x.Arg(0).(haus.Record)
			ty, err := s.Type(str(get(r, "type")))
			if err != nil {
				t.Fatal(err)
			}
			text := str(get(r, "json"))
			tag := x.Tag().String()
			name := tag + " " + ty.Name() + " " + shortCase(text)
			counts[tag]++
			got, readErr := ty.FromJSON([]byte(text))
			switch tag {
			case "Ok":
				input := get(r, "input")
				decoded, err := ty.Decode(input)
				if err != nil {
					t.Errorf("%s: decode input: %v", name, err)
					continue
				}
				written, err := ty.ToJSON(decoded.Reveal(), schema.RevealSecrets())
				if err != nil {
					t.Errorf("%s: write: %v", name, err)
				} else if !sameJSON(t, written, text) {
					t.Errorf("%s: wrote %s", name, written)
				}
				secrets := strs(get(r, "secrets"))
				plain, err := ty.ToJSON(decoded.Reveal())
				switch code, path := codeAndPath(err); {
				case len(secrets) == 0 && (err != nil || !sameJSON(t, plain, text)):
					t.Errorf("%s: written without revealing: %s %v", name, plain, err)
				case len(secrets) > 0 && (code != haus.CodeCannotEncode || !slices.Contains(secrets, path)):
					t.Errorf("%s: written without revealing: %v, want cannot-encode at one of %v", name, err, secrets)
				}
				want := get(r, "output")
				if want == nil {
					want = input
				}
				checkRead(t, name, ty, got, readErr, want)
			case "Read":
				checkRead(t, name, ty, got, readErr, get(r, "output"))
			case "Err":
				code, path := codeAndPath(readErr)
				if string(code) != str(get(r, "code")) {
					t.Errorf("%s: got %v, want %s", name, readErr, str(get(r, "code")))
				} else if want := get(r, "path"); want != nil && path != str(want) {
					t.Errorf("%s: got the place %q, want %q (%v)", name, path, str(want), readErr)
				}
			default:
				t.Fatalf("unknown case %s", tag)
			}
		}
		if !without {
			t.Logf("schema-based JSON: %d Ok, %d Read, %d Err", counts["Ok"], counts["Read"], counts["Err"])
		}
	}
}

func checkRead(t *testing.T, name string, ty schema.Type, got schema.Decoded, err error, want haus.Value) {
	t.Helper()
	if err != nil {
		t.Errorf("%s: read: %v", name, err)
		return
	}
	// The value read is a decoded value: encoding gives it back.
	encoded, err := ty.Encode(got.Reveal(), schema.RevealSecrets())
	if err != nil {
		t.Errorf("%s: encode what was read: %v", name, err)
		return
	}
	if !haus.Equals(encoded, want) {
		t.Errorf("%s: read %s, want %s", name, canonical(t, encoded), canonical(t, want))
	}
}

func shortCase(s string) string {
	if len(s) > 60 {
		return s[:60] + "…"
	}
	return s
}

func TestNoJSONFormWarning(t *testing.T) {
	s := mustSchema(t, `type Odd = < Odd { _tag: Int32 } | Fine { a: Int32 } >
type Rec = { _args: Int32 }
type Named = < N Rec >
type Nested = { items: Array (< In { _tag: String } >) }
`)
	var got []string
	for _, w := range s.Warnings() {
		if w.Code == haus.CodeNoJSONForm {
			got = append(got, w.Error())
		}
	}
	want := []string{
		"1:14: Odd has a field named _tag, so it has no schema-based JSON form [no-json-form]",
		"3:16: N has a field named _args, so it has no schema-based JSON form [no-json-form]",
		"4:33: In has a field named _tag, so it has no schema-based JSON form [no-json-form]",
	}
	if strings.Join(got, "\n") != strings.Join(want, "\n") {
		t.Errorf("got\n%s\nwant\n%s", strings.Join(got, "\n"), strings.Join(want, "\n"))
	}
	// The schema is valid; converters fail on values of the case only.
	odd, _ := s.Type("Odd")
	if _, err := odd.ToJSON(mustParse(t, `Odd { _tag: 1 }`)); errCode(err) != haus.CodeNoJSONForm {
		t.Errorf("write: %v", err)
	}
	if _, err := odd.FromJSON([]byte(`{"_tag": "Odd"}`)); errCode(err) != haus.CodeNoJSONForm {
		t.Errorf("read: %v", err)
	}
	fine, err := odd.FromJSON([]byte(`{"_tag": "Fine", "a": 1}`))
	if err != nil || fine.String() != "Fine{a:1}" {
		t.Errorf("Fine: %v %v", fine, err)
	}
}

func errCode(err error) haus.ErrorCode {
	code, _ := codeAndPath(err)
	return code
}

func TestSchemaJSONPathsAndLines(t *testing.T) {
	s := mustSchema(t, `
type Line = { sku: String, price: Decimal, key?: Secret String }
type Order = { items: Array Line, tags: Map Int32, maybe?: Maybe (Maybe Int32) }
type Event = < Log { msg: String } | Tick Int32 >
type Events = Stream Event
`)
	order, _ := s.Type("Order")
	tests := []struct {
		json, code, path string
	}{
		{`{"items": [{"sku": "a", "price": "1"}, {"sku": "b", "price": 1}], "tags": {}}`, "type-mismatch", "$.items[1].price"},
		{`{"items": [], "tags": {"pt-BR": "x"}}`, "type-mismatch", `$.tags["pt-BR"]`},
		{`{"items": [], "tags": {}, "maybe": {"_tag": "Some", "value": "x"}}`, "type-mismatch", "$.maybe.value"},
		{`{"items": [{"sku": "a", "price": "1", "key": 7}], "tags": {}}`, "invalid-secret", "$.items[0].key"},
	}
	for _, tt := range tests {
		_, err := order.FromJSON([]byte(tt.json))
		var e *haus.Error
		if !errors.As(err, &e) || string(e.Code) != tt.code || e.Path != tt.path {
			t.Errorf("%s: got %v", tt.json, err)
		}
		if tt.code == "invalid-secret" && strings.Contains(e.Message, "7") {
			t.Errorf("the secret shows in %q", e.Message)
		}
	}
	// A secret read from JSON is hidden.
	read, err := order.FromJSON([]byte(`{"items": [{"sku": "a", "price": "1", "key": "sk-9"}], "tags": {}}`))
	if err != nil || strings.Contains(read.String(), "sk-9") || !slices.Equal(read.Secrets(), []string{"$.items[0].key"}) {
		t.Errorf("read a secret: %v %v %v", read, read.Secrets(), err)
	}
	events, _ := s.Type("Events")
	values, err := events.FromJSONLines([]byte("{\"_tag\":\"Log\",\"msg\":\"hi\"}\r\n{\"_tag\":\"Tick\",\"value\":3}\n"))
	if err != nil || len(values) != 2 || values[1].String() != "Tick(3)" {
		t.Fatalf("lines: %v %v", values, err)
	}
	out, err := events.ToJSONLines([]haus.Value{values[0].Reveal(), values[1].Reveal()})
	if err != nil || string(out) != "{\"_tag\":\"Log\",\"msg\":\"hi\"}\n{\"_tag\":\"Tick\",\"value\":3}\n" {
		t.Errorf("write lines: %s %v", out, err)
	}
	_, err = events.FromJSONLines([]byte("{\"_tag\":\"Log\",\"msg\":\"hi\"}\n{\"_tag\":\"Tick\",\"value\":\"3\"}\n"))
	if code, path := codeAndPath(err); code != haus.CodeTypeMismatch || path != "$[1].value" {
		t.Errorf("line error: %v", err)
	}
	// An empty line, and a byte order mark after the first line, are
	// json-syntax, at the line (spec §16, "Streams").
	for _, text := range []string{
		"{\"_tag\":\"Tick\",\"value\":1}\n\n{\"_tag\":\"Tick\",\"value\":2}\n",
		"{\"_tag\":\"Tick\",\"value\":1}\r\n\r\n",
		"{\"_tag\":\"Tick\",\"value\":1}\n" + bom + "{\"_tag\":\"Tick\",\"value\":2}\n",
	} {
		_, err := events.FromJSONLines([]byte(text))
		var e *haus.Error
		if !errors.As(err, &e) || e.Code != haus.CodeJSONSyntax || e.Line != 2 {
			t.Errorf("%q: got %v", text, err)
		}
	}
	if v, err := events.FromJSONLines([]byte(bom + "{\"_tag\":\"Tick\",\"value\":1}\n")); err != nil || len(v) != 1 {
		t.Errorf("a byte order mark at the start: %v %v", v, err)
	}
}

func TestSchemaJSONLimits(t *testing.T) {
	s := mustSchema(t, `
type Deep = Maybe (Array (Maybe (Array Int32)))
type Text = { s: String, b: Bytes }
type Open = < A >
`)
	deep, _ := s.Type("Deep")
	// [[1]] is four haus levels: Some([Some([1])]).
	three := schema.WithLimits(haus.Limits{MaxDepth: 3})
	if _, err := deep.FromJSON([]byte(`[[1]]`), three); errCode(err) != haus.CodeNestingTooDeep {
		t.Errorf("deep: %v", err)
	}
	if _, err := deep.FromJSON([]byte(`[null]`), three); err != nil {
		t.Errorf("shallow: %v", err)
	}
	text, _ := s.Type("Text")
	small := schema.WithLimits(haus.Limits{MaxStringLength: 4})
	if _, err := text.FromJSON([]byte(`{"s": "éééé", "b": "AAE="}`), small); err != nil {
		t.Errorf("within limits: %v", err)
	}
	if _, err := text.FromJSON([]byte(`{"s": "", "b": "AAEC"}`), small); errCode(err) != haus.CodeStringTooLong {
		t.Errorf("3 bytes are 6 characters: %v", err)
	}
	open, _ := s.Type("Open")
	v, err := open.FromJSON([]byte(`{"_tag": "B", "x": {"y": [1, null]}}`))
	if err != nil || v.String() != "B{x:{y:[1,None]}}" {
		t.Errorf("unknown: %v %v", v, err)
	}
	if _, err := open.FromJSON([]byte(`{"_tag": "B", "x": {"y": [1]}}`), schema.WithLimits(haus.Limits{MaxDepth: 2})); errCode(err) != haus.CodeNestingTooDeep {
		t.Errorf("unknown, deep: %v", err)
	}
}

// TestSchemaJSONLengthsOnTheValue: lengths count on the value read (§16,
// "Limits"): a map's member names and a listed field's are keys, a "_tag"
// (listed or not) and an enum's string are tags; an ignored member of an
// open record isn't in the value and doesn't count.
func TestSchemaJSONLengthsOnTheValue(t *testing.T) {
	s := mustSchema(t, `
type M = Map String
type Open = < A >
type Known = < Abcdefg | Abcdef >
type Enum = closed < A | Abcdefg | Abcdef >
type R = { a: String }
type Long = { abcdefg: String }
`)
	six := schema.WithLimits(haus.Limits{MaxStringLength: 6})
	for _, c := range []struct {
		ty, json string
		code     haus.ErrorCode
	}{
		{"M", `{"abcdefg": "x"}`, haus.CodeKeyTooLong},
		{"M", `{"abcdef": "abcdefg"}`, haus.CodeStringTooLong},
		{"Open", `{"_tag": "Abcdefg"}`, haus.CodeTagTooLong},
		{"Known", `{"_tag": "Abcdefg"}`, haus.CodeTagTooLong},
		{"Enum", `"Abcdefg"`, haus.CodeTagTooLong},
		{"Long", `{"abcdefg": "x"}`, haus.CodeKeyTooLong},
		{"M", `{"abcdef": "x"}`, ""},
		{"Open", `{"_tag": "Abcdef"}`, ""},
		{"Known", `{"_tag": "Abcdef"}`, ""},
		{"Enum", `"Abcdef"`, ""},
		{"R", `{"a": "x", "abcdefg": 1}`, ""},
		{"R", `{"a": "x", "b": "abcdefg"}`, ""},
	} {
		_, err := mustType(t, s, c.ty).FromJSON([]byte(c.json), six)
		if got := errCode(err); got != c.code {
			t.Errorf("%s %s: got %q (%v), want %q", c.ty, c.json, got, err, c.code)
		}
	}
}

// TestEmptyContainersAreLevels: an empty record, array or record payload is
// a level of nesting (spec §7), when parsing, decoding, reading JSON,
// checking and encoding a value built in code alike.
func TestEmptyContainersAreLevels(t *testing.T) {
	s := mustSchema(t, `
type A = Array (Array Int32)
type R = { a: Array Int32, r?: { } }
type V = < P { } | Q (Array Int32) | S { a: Array Int32 } >
type M = Map (Array Int32)
type W = { p: V }
`)
	one := schema.WithLimits(haus.Limits{MaxDepth: 1})
	for _, c := range []struct {
		ty, text, json string
		deep           bool
	}{
		{"A", "[[]]", "[[]]", true},
		{"A", "[]", "[]", false},
		{"R", "{a: []}", `{"a": []}`, true},
		{"R", "{a: [1], r: {}}", `{"a": [1], "r": {}}`, true},
		{"V", "Q([])", `{"_tag": "Q", "value": []}`, true},
		{"V", "P {}", `{"_tag": "P"}`, false},
		{"V", "S {a: []}", `{"_tag": "S", "a": []}`, true},
		{"M", "{a: []}", `{"a": []}`, true},
		{"W", "{p: P {}}", `{"p": {"_tag": "P"}}`, true},
	} {
		ty, _ := s.Type(c.ty)
		_, parseErr := haus.ParseWith([]byte(c.text), haus.Limits{MaxDepth: 1})
		v := mustParse(t, c.text)
		decoded, err := ty.Decode(v)
		if err != nil {
			t.Fatal(err)
		}
		_, decodeErr := ty.Decode(v, one)
		_, jsonErr := ty.FromJSON([]byte(c.json), one)
		_, encodeErr := ty.Encode(decoded.Reveal(), one)
		checkErr := haus.CheckValue(v, haus.Limits{MaxDepth: 1})
		for name, err := range map[string]error{"parse": parseErr, "decode": decodeErr, "read JSON": jsonErr, "encode": encodeErr, "check": checkErr} {
			if c.deep && errCode(err) != haus.CodeNestingTooDeep || !c.deep && err != nil {
				t.Errorf("%s %s: %s: %v", c.ty, c.text, name, err)
			}
		}
	}
}
