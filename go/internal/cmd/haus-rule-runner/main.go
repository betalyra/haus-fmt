// Command haus-rule-runner is the Go binding's runner of the rule
// language's batch format (test-suite/rules/formats.md, Appendix A), for the conformance
// suite (test-suite/rules) and the differential fuzzer (fuzz/README.md, "Rules"):
//
//	haus-rule-runner DIR N
//
// reads DIR/00000.rules and DIR/00000.cases … for N batches and prints each
// batch's output. It exits with status 1 if it can't read its input, after
// printing what it read before. It is a testing tool, inside internal so it
// is no part of the module's API.
package main

import (
	"bufio"
	"fmt"
	"os"
	"path/filepath"
	"strconv"

	"github.com/betalyra/haus-fmt/go/internal/hooks"
	_ "github.com/betalyra/haus-fmt/go/schema" // sets hooks.RuleBatch
)

func main() {
	if len(os.Args) != 3 {
		fmt.Fprintln(os.Stderr, "usage: haus-rule-runner DIR N")
		os.Exit(2)
	}
	n, err := strconv.Atoi(os.Args[2])
	if err != nil || n < 0 {
		fmt.Fprintln(os.Stderr, "haus-rule-runner: N is a count of batches")
		os.Exit(2)
	}
	out := bufio.NewWriter(os.Stdout)
	err = run(os.Args[1], n, out)
	if ferr := out.Flush(); err == nil {
		err = ferr
	}
	if err != nil {
		fmt.Fprintln(os.Stderr, "haus-rule-runner:", err)
		os.Exit(1)
	}
}

func run(dir string, n int, out *bufio.Writer) error {
	batch := hooks.RuleBatch.(func(rules, cases []byte, k string) []string)
	for k := range n {
		key := fmt.Sprintf("%05d", k)
		rules, err := os.ReadFile(filepath.Join(dir, key+".rules"))
		if err != nil {
			return err
		}
		cases, err := os.ReadFile(filepath.Join(dir, key+".cases"))
		if err != nil {
			return err
		}
		for _, line := range batch(rules, cases, key) {
			if _, err := out.WriteString(line + "\n"); err != nil {
				return err
			}
		}
	}
	return nil
}
