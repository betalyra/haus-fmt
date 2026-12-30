package main

// The schema fuzzer (fuzz/README.md, "Schema decoding"): lines `SUITE TYPE HEX` (a value's
// haus text as hex UTF-8). The value is decoded with the type of the schema
// file SUITE (test-suite/schema or fuzz/schema) by package schema, and what
// was decoded is encoded again: `ok <canonical form>` (the value an encoder
// writes back, spec §15), or `err <place> <code> <reason>`, the place as
// `$.items[2].price` and the code of spec §17 (`-` for none).

import (
	"encoding/json"
	"os"
	"path/filepath"
	"strings"

	"github.com/betalyra/haus-fmt/go/schema"
)

// loaded is a schema file of the fuzzers, or why schema.Parse rejects it.
type loaded struct {
	schema *schema.Schema
	err    error
}

// schemas reads every schema file of the directories (relative to the
// checkout), by suite name: the file's name without .schema.haus.
func schemas(dirs ...string) (map[string]loaded, error) {
	out := map[string]loaded{}
	for _, dir := range dirs {
		entries, err := os.ReadDir(filepath.Join(root, dir))
		if err != nil {
			return nil, err
		}
		for _, e := range entries {
			name, ok := strings.CutSuffix(e.Name(), ".schema.haus")
			if !ok {
				continue
			}
			text, err := os.ReadFile(filepath.Join(root, dir, e.Name()))
			if err != nil {
				return nil, err
			}
			s, err := schema.Parse(text)
			out[name] = loaded{s, err}
		}
	}
	return out, nil
}

// suiteOf is the schema file a line names. A SUITE with a slash is a path
// from test-suite/schema, read when it is first used (the timing suite's
// matrix, fuzz/README.md, "The scaling matrix").
func suiteOf(suites map[string]loaded, suite string) (loaded, bool) {
	if l, ok := suites[suite]; ok || !strings.Contains(suite, "/") {
		return l, ok
	}
	text, err := os.ReadFile(filepath.Join(root, "test-suite/schema", suite+".schema.haus"))
	if err != nil {
		return loaded{}, false
	}
	s, err := schema.Parse(text)
	suites[suite] = loaded{s, err}
	return suites[suite], true
}

// typeOf is the type a line names, or the line to print instead.
func typeOf(suites map[string]loaded, suite, name string) (schema.Type, string) {
	l, ok := suiteOf(suites, suite)
	switch {
	case !ok:
		return schema.Type{}, "crash no schema " + suite
	case l.err != nil:
		return schema.Type{}, "err $ - the schema is rejected: " + l.err.Error()
	}
	t, err := l.schema.Type(name)
	if err != nil {
		return schema.Type{}, "crash no type " + suite + "." + name
	}
	return t, ""
}

func schemaLines() (func(string) string, error) {
	suites, err := schemas("test-suite/schema", "fuzz/schema")
	if err != nil {
		return nil, err
	}
	return func(line string) string {
		parts := strings.Split(line, " ")
		if len(parts) != 3 {
			return "err $ - bad line"
		}
		t, bad := typeOf(suites, parts[0], parts[1])
		if bad != "" {
			return bad
		}
		v, bad := single(unhex(parts[2]))
		if bad != "" {
			return bad
		}
		return roundtrip(t, v)
	}, nil
}

type allErrorsIssue struct {
	Kind   string `json:"kind"`
	Code   string `json:"code"`
	Place  string `json:"place"`
	Line   int    `json:"line"`
	Column int    `json:"column"`
}

func allErrorsLines() (func(string) string, error) {
	suites := map[string]loaded{}
	for _, dir := range []string{"test-suite/schema", "fuzz/schema", "test-suite/stream", "test-suite/rules/schemas"} {
		entries, err := os.ReadDir(filepath.Join(root, dir))
		if err != nil {
			return nil, err
		}
		for _, e := range entries {
			name, ok := strings.CutSuffix(e.Name(), ".schema.haus")
			if !ok || name == "many-types" {
				continue
			}
			text, err := os.ReadFile(filepath.Join(root, dir, e.Name()))
			if err != nil {
				return nil, err
			}
			s, err := schema.Parse(text)
			suites[name] = loaded{s, err}
		}
	}
	return func(line string) string {
		parts := strings.Split(line, " ")
		if len(parts) != 4 {
			return "crash bad line"
		}
		l, ok := suiteOf(suites, parts[0])
		switch {
		case !ok:
			return "crash no schema " + parts[0]
		case l.err != nil:
			return "crash schema rejected: " + l.err.Error()
		}
		if _, err := l.schema.Type(parts[1]); err != nil {
			return "crash no type " + parts[0] + "." + parts[1]
		}
		var first bool
		switch parts[2] {
		case "all":
			first = false
		case "first":
			first = true
		default:
			return "crash bad mode " + parts[2]
		}
		result := l.schema.CheckTextResult(parts[1], unhex(parts[3]), schema.CheckOptions{First: first})
		out := make([]allErrorsIssue, 0, len(result.Issues))
		for _, i := range result.Issues {
			switch {
			case i.Path == "":
				out = append(out, allErrorsIssue{Kind: "syntax", Code: string(i.Code), Place: "", Line: i.Line, Column: i.Column})
			case i.Severity == schema.SeverityHint:
				out = append(out, allErrorsIssue{Kind: "hint", Code: string(i.Code), Place: i.Path})
			default:
				out = append(out, allErrorsIssue{Kind: "error", Code: string(i.Code), Place: i.Path})
			}
		}
		b, err := json.Marshal(out)
		if err != nil {
			return "crash marshal: " + err.Error()
		}
		return "ok " + string(b)
	}, nil
}
