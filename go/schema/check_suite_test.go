package schema_test

import (
	"fmt"
	"os"
	"path/filepath"
	"slices"
	"strings"
	"testing"

	haus "github.com/betalyra/haus-fmt/go"
	"github.com/betalyra/haus-fmt/go/schema"
)

// showEntry writes Tag(a, b, …) as "Tag a b …", strings and numbers as
// their text.
func showEntry(t *testing.T, v haus.Value) string {
	t.Helper()
	x, ok := v.(haus.Variant)
	if !ok {
		t.Fatalf("not an entry: %v", v)
	}
	parts := []string{x.Tag().String()}
	for _, a := range x.All() {
		switch a := a.(type) {
		case haus.String:
			parts = append(parts, a.String())
		case haus.Number:
			parts = append(parts, a.String())
		default:
			parts = append(parts, canonical(t, a))
		}
	}
	return strings.Join(parts, " ")
}

func showEntries(t *testing.T, v haus.Value) []string {
	t.Helper()
	a, ok := v.(haus.Array)
	if !ok {
		t.Fatalf("not an array: %v", v)
	}
	out := []string{}
	for e := range a.Values() {
		out = append(out, showEntry(t, e))
	}
	return out
}

// caseData is the data of a case: a string, or a byte string for a text
// that isn't UTF-8.
func caseData(v haus.Value) []byte {
	if b, ok := v.(haus.Bytes); ok {
		return b.Bytes()
	}
	return []byte(str(v))
}

// compared is the entries with their places, but invalid-utf8 by its code
// only: its place is informative (spec §8).
func compared(entries []string) []string {
	out := make([]string, len(entries))
	for i, e := range entries {
		if strings.HasPrefix(e, "Syntax invalid-utf8 ") {
			e = "Syntax invalid-utf8"
		}
		out[i] = e
	}
	return out
}

// TestCheckSuite runs test-suite/check/cases.haus (spec §14, §15, §16): the
// warnings of schema files (Schema.Warnings), and the hints and errors of
// checking data text (Schema.CheckTextResult, every error or the first),
// each compared as a multiset of (code, place).
func TestCheckSuite(t *testing.T) {
	src, err := os.ReadFile(filepath.Join(suite, "..", "check", "cases.haus"))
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
	for _, v := range values {
		x, ok := v.(haus.Variant)
		r, isPayload := x.Payload()
		if !ok || x.Tag().String() != "Schema" && x.Tag().String() != "Data" || !isPayload {
			t.Fatalf("not a case: %v", v)
		}
		text := str(get(r, "schema"))
		s, err := schema.Parse([]byte(text))
		if err != nil {
			t.Errorf("%q: %v", text, err)
			continue
		}
		var got, want []string
		var name string
		switch x.Tag().String() {
		case "Schema":
			name = fmt.Sprintf("schema %q", text)
			want = showEntries(t, get(r, "warnings"))
			got = []string{}
			for _, w := range s.Warnings() {
				got = append(got, fmt.Sprintf("Warning %s %d %d", w.Code, w.Line, w.Column))
			}
		case "Data":
			typ, data := str(get(r, "type")), caseData(get(r, "data"))
			name = fmt.Sprintf("data %q as %s of %q", data, typ, text)
			want = showEntries(t, get(r, "issues"))
			first := false
			if f, ok := r.Get("first"); ok {
				first = f.(haus.Variant).Tag().String() == "True"
				name += " (first)"
			}
			result := s.CheckTextResult(typ, data, schema.CheckOptions{First: first})
			got = []string{}
			for _, i := range result.Issues {
				switch {
				case i.Path == "": // a syntax or limit error of the text
					got = append(got, fmt.Sprintf("Syntax %s %d %d", i.Code, i.Line, i.Column))
				case i.Severity == schema.SeverityHint:
					got = append(got, fmt.Sprintf("Hint %s %s", i.Code, i.Path))
				default:
					got = append(got, fmt.Sprintf("Error %s %s", i.Code, i.Path))
				}
			}
		}
		// Multisets of (code, place): no order (spec §14), each as often as listed.
		got, want = compared(got), compared(want)
		slices.Sort(got)
		slices.Sort(want)
		if !slices.Equal(got, want) {
			t.Errorf("%s:\n got %q\nwant %q", name, got, want)
		}
	}
}
