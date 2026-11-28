package schema_test

import (
	"os"
	"path/filepath"
	"testing"

	haus "github.com/betalyra/haus-fmt/go"
	"github.com/betalyra/haus-fmt/go/schema"
)

// withLayout is the default format options in a layout.
func withLayout(l haus.Layout) haus.FormatOptions { return l.Options() }

// revealed is the decoded value with its secrets, for tests that compare
// decoded values with the expected ones.
func revealed(d schema.Decoded) haus.Value { return d.Reveal() }

// mustParse parses one value of haus text.
func mustParse(t testing.TB, text string) haus.Value {
	t.Helper()
	v, err := haus.Parse([]byte(text))
	if err != nil {
		t.Fatalf("%s: %v", text, err)
	}
	return v
}

// mustSchema compiles a schema from text.
func mustSchema(t testing.TB, text string, opts ...schema.Option) *schema.Schema {
	t.Helper()
	s, err := schema.Parse([]byte(text), opts...)
	if err != nil {
		t.Fatalf("%s: %v", text, err)
	}
	return s
}

// mustType is the type name of a schema.
func mustType(t testing.TB, s *schema.Schema, name string) schema.Type {
	t.Helper()
	ty, err := s.Type(name)
	if err != nil {
		t.Fatal(err)
	}
	return ty
}

// write creates a file and its directories, for tests on every platform.
func write(t *testing.T, path, text string) {
	t.Helper()
	if err := os.MkdirAll(filepath.Dir(path), 0o755); err != nil {
		t.Fatal(err)
	}
	if err := os.WriteFile(path, []byte(text), 0o644); err != nil {
		t.Fatal(err)
	}
}
