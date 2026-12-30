package schema

import (
	"encoding/hex"
	"fmt"
	"os"
	"path/filepath"
	"strings"
	"testing"
)

// TestRulesSuite runs the rule language's conformance suite
// (test-suite/rules, test-suite/rules/formats.md, Appendix A) in process: each section of
// each file of cases/ through the batch runner's code, its output compared
// with the expected output. node test-suite/rules/check.ts runs the same
// files through go/internal/cmd/haus-rule-runner.
func TestRulesSuite(t *testing.T) {
	suite := filepath.Join("..", "..", "test-suite", "rules")
	files, err := filepath.Glob(filepath.Join(suite, "cases", "*.batch"))
	if err != nil || len(files) == 0 {
		t.Skipf("no suite at %s", suite)
	}
	for _, file := range files {
		t.Run(strings.TrimSuffix(filepath.Base(file), ".batch"), func(t *testing.T) {
			sections := readBatch(t, suite, file)
			for k, s := range sections {
				key := fmt.Sprintf("%05d", k)
				got := ruleBatch(s.rules, []byte(s.cases), key)
				if strings.Join(got, "\n") != strings.Join(s.expected, "\n") {
					t.Errorf("%s (%s):\n got: %.400s\nwant: %.400s", key, s.title, strings.Join(got, "\n"), strings.Join(s.expected, "\n"))
				}
			}
		})
	}
}

type batchSection struct {
	title    string
	rules    []byte
	cases    string
	expected []string
}

// readBatch reads a .batch file (test-suite/rules/README.md).
func readBatch(t *testing.T, suite, file string) []batchSection {
	data, err := os.ReadFile(file)
	if err != nil {
		t.Fatal(err)
	}
	type raw struct {
		kind, arg              string
		rules, cases, expected []string
	}
	var sections []*raw
	part := ""
	for line := range strings.SplitSeq(strings.ReplaceAll(string(data), "\r\n", "\n"), "\n") {
		if rest, ok := strings.CutPrefix(line, "=== "); ok {
			kind, arg, _ := strings.Cut(rest, " ")
			switch kind {
			case "rules", "rules-file", "rules-hex":
				sections = append(sections, &raw{kind: kind, arg: arg})
				part = "rules"
			default:
				part = kind
			}
			continue
		}
		if len(sections) == 0 {
			continue
		}
		s := sections[len(sections)-1]
		switch part {
		case "rules":
			s.rules = append(s.rules, line)
		case "cases":
			s.cases = append(s.cases, line)
		case "expected":
			if strings.TrimSpace(line) != "" {
				s.expected = append(s.expected, line)
			}
		}
	}
	body := func(lines []string) string {
		end := len(lines)
		for end > 0 && strings.TrimSpace(lines[end-1]) == "" {
			end--
		}
		var b strings.Builder
		for _, l := range lines[:end] {
			b.WriteString(l + "\n")
		}
		return b.String()
	}
	out := make([]batchSection, len(sections))
	for i, s := range sections {
		out[i] = batchSection{title: s.arg, cases: body(s.cases), expected: s.expected}
		switch s.kind {
		case "rules":
			out[i].rules = []byte(body(s.rules))
		case "rules-file":
			if out[i].rules, err = os.ReadFile(filepath.Join(suite, s.arg)); err != nil {
				t.Fatal(err)
			}
		default:
			if out[i].rules, err = hex.DecodeString(strings.Join(strings.Fields(strings.Join(s.rules, "")), "")); err != nil {
				t.Fatal(err)
			}
		}
	}
	return out
}
