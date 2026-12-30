package schema

import (
	"fmt"
	"slices"
	"strings"
)

// The compile report (test-suite/rules/formats.md, Appendix B): what a schema costs to
// load and its rules to check, for comparing two implementations. It reads
// the numbers off the schema: nothing is counted again for it.

// CompileReport returns the lines of the schema's compile report, sorted: a
// testing interface (test-suite/rules/formats.md, Appendix B), whose format follows the
// specification's draft.
func (s *Schema) CompileReport() []string { return s.report() }

func report(g *graph, cost loadCost, rules []fileRules) []string {
	out := []string{fmt.Sprintf("cost %d %d %d", cost.total(), cost.entries, cost.pairs)}
	operations := map[int32]int64{}
	for u, f := range rules {
		if g.units[u].isStd {
			continue
		}
		for _, x := range f.certs {
			id := g.defs[x.def].id
			uses := 0
			for _, cc := range x.clauses {
				operations[x.def] = max(operations[x.def], cc.operations)
				for _, n := range cc.names {
					if cc.src.tag {
						out = append(out, fmt.Sprintf("argument %s - - %d", id, n.total))
					} else {
						out = append(out, fmt.Sprintf("argument %s %s %s %d", id, cc.src.binder.tag, cc.path(n), n.total))
					}
				}
				for _, use := range cc.uses {
					out = append(out, use.line(id, uses))
					uses++
				}
			}
		}
		for _, use := range f.patterns {
			out = append(out, use.line(g.units[u].id+"#"+use.of, 0))
		}
	}
	for d := range g.defs {
		if x := &g.defs[d]; !x.standard {
			out = append(out, fmt.Sprintf("type %s %d %d", x.id, x.entries, operations[int32(d)]))
		}
	}
	slices.Sort(out)
	return out
}

func (u patternUse) line(id string, k int) string {
	return fmt.Sprintf("use %s %d %d %d %d %d", id, k, u.nodes, u.positions, u.runs, u.width)
}

// path is where the argument of a name is, from the value.
func (cc *clauseCertificate) path(n nameSteps) string {
	steps := []int32{n.arg}
	for in := n.in; in > 0; in = cc.nests[in-1].in {
		steps = append(steps, cc.nests[in-1].arg)
	}
	var b strings.Builder
	b.WriteByte('$')
	for _, i := range slices.Backward(steps) {
		fmt.Fprintf(&b, "[%d]", i)
	}
	return b.String()
}
