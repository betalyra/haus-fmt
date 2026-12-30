package schema

import (
	"slices"

	haus "github.com/betalyra/haus-fmt/go"
)

// The rules of a schema's files, checked and compiled when the schema is
// compiled (spec/rules.md §8), after its types are made: each type's
// compiled rule goes on its instance, where decoding finds it. The steps
// that several clauses take together for one argument are summed last, when
// all files are read (§8.1).

// certificate is what a type's rule takes to check, by its clauses.
type certificate struct {
	def     int32 // the type's definition; its place in the file until all are read
	clauses []clauseCertificate
}

type clauseCertificate struct {
	src        *clause
	operations int64
	names      []nameSteps
	nests      []binderNest
	uses       []patternUse
	// at finds a name or nest by where it is, for the sums: kept for a
	// clause that a nested binder can lead into, and made when one does.
	at map[[2]int32]binderPart
}

// nameSteps is a name of a binder, and what its clause takes for each
// character of its argument (§7.5): by itself, and with the clauses of the
// types inside.
type nameSteps struct {
	in, arg    int32
	own, total int64
}

// binderPart is what stands at a place of a binder: a nested binder (its
// number), or a name and its steps.
type binderPart struct {
	nest  int32
	steps int64
}

// patternUse is a use of a pattern: N, P, R and its width (§7.3, §7.5).
type patternUse struct {
	of                            string // a named pattern: its name
	nodes, positions, runs, width int64
}

func certify(d int, clauses []*clauseCheck) *certificate {
	out := &certificate{def: int32(d)}
	for _, cl := range clauses {
		cc := clauseCertificate{src: cl.src, operations: cl.ops, nests: cl.nests}
		for i, n := range cl.names {
			if cl.steps[i] > 0 {
				cc.names = append(cc.names, nameSteps{n.in, n.arg, cl.steps[i], cl.steps[i]})
			}
		}
		for i := range cl.conds {
			if x := &cl.conds[i]; x.pat != nil {
				cc.uses = append(cc.uses, patternUse{nodes: x.sum.nodes, positions: x.sum.positions, runs: x.sum.runs,
					width: cl.widths[len(cc.uses)]})
			}
		}
		out.clauses = append(out.clauses, cc)
	}
	return out
}

// fileRules is what the rules of a file cost to check.
type fileRules struct {
	certs    []*certificate
	patterns []patternUse
}

// compileRules checks the rules of every file the schema loaded, and gives
// what each file's cost to check.
func (l *loader) compileRules() ([]fileRules, *fail) {
	out := make([]fileRules, len(l.units))
	for u, unit := range l.units {
		if !hasRules(unit.file) {
			continue
		}
		c := newRuleChecker(u, unit.file, unitRules{l, u, nil}, l.budget, unit.isStd)
		if f := c.run(); f != nil {
			return nil, f
		}
		for d, r := range c.rules {
			l.template(u, d).lang = r
		}
		for _, x := range c.certs {
			x.def += int32(l.graph.firstOf[u])
		}
		out[u] = fileRules{c.certs, c.uses}
	}
	return out, l.sumSteps(out)
}

// follower is a clause of a type inside the one looked at, and the nest of
// its binder that is at the same place.
type follower struct {
	clause *clauseCertificate
	nest   int32
}

// sumSteps adds to the steps of each argument those of the clauses of the
// types inside that read it too (§7.5, "Every reader counts").
func (l *loader) sumSteps(files []fileRules) *fail {
	certs := map[int32]*certificate{}
	for _, f := range files {
		for _, x := range f.certs {
			certs[x.def] = x
		}
	}
	for u, f := range files {
		for _, x := range f.certs {
			for i := range x.clauses {
				cc := &x.clauses[i]
				if len(cc.nests) == 0 {
					continue
				}
				// By nest, the clauses inside that reach it: one more at each
				// level, and binders nest at most 128 levels.
				followers := make([][]follower, len(cc.nests)+1)
				for n, nest := range cc.nests {
					if !l.budget.step(1 + len(followers[nest.in])) {
						return l.budget.exceeded(u, cc.src.pos)
					}
					var at []follower
					for _, y := range followers[nest.in] {
						if p, ok := y.clause.part(y.nest, nest.arg); ok && p.nest > 0 {
							at = append(at, follower{y.clause, p.nest})
						}
					}
					if inner := certs[nest.def]; inner != nil {
						for j := range inner.clauses {
							if !inner.clauses[j].src.tag { // of its one case
								at = append(at, follower{&inner.clauses[j], 0})
							}
						}
					}
					followers[n+1] = at
				}
				for j := range cc.names {
					n := &cc.names[j]
					if !l.budget.step(1 + len(followers[n.in])) {
						return l.budget.exceeded(u, cc.src.pos)
					}
					for _, y := range followers[n.in] {
						p, _ := y.clause.part(y.nest, n.arg)
						n.total = sadd(n.total, p.steps)
					}
					if n.total > maxSteps {
						takes := "the clause of " + quote(cc.src.binder.tag) + " and those of the types inside take"
						return tooManyStepsIn(u, cc.src.pos, takes, n.total, "an argument")
					}
				}
			}
		}
	}
	return nil
}

// part is what the clause's binder has at the argument arg of the nest in.
func (cc *clauseCertificate) part(in, arg int32) (binderPart, bool) {
	if cc.at == nil {
		cc.at = make(map[[2]int32]binderPart, len(cc.nests)+len(cc.names))
		for i, n := range cc.nests {
			cc.at[[2]int32{n.in, n.arg}] = binderPart{nest: int32(i + 1)}
		}
		for _, n := range cc.names {
			cc.at[[2]int32{n.in, n.arg}] = binderPart{steps: n.own}
		}
	}
	p, ok := cc.at[[2]int32{in, arg}]
	return p, ok
}

// unitRules is the loader as the ruleEnv of one of its files. leave is set
// for the batch format of test-suite/rules/formats.md, Appendix A, which reads files whose
// types don't resolve.
type unitRules struct {
	l     *loader
	u     int
	leave *unresolved
}

func (e unitRules) ruleVariant(d int) *variantType {
	if b := e.l.template(e.u, d).body; b.kind == kVariant {
		return b.vrt
	}
	return nil
}

func (e unitRules) paid(d int) int64 { return e.l.graph.defs[e.l.graph.firstOf[e.u]+d].paid }

func (e unitRules) oneCase(t *typ) (ct *caseType, def int32) {
	if t.kind != kRef || t.inst.idx >= len(e.l.graph.defs) {
		return nil, 0
	}
	src, b := e.l.graph.defs[t.inst.idx].src, t.inst.body
	if src.ty.kind != tyVariant || !src.ty.closed || src.ty.paren || b.kind != kVariant || len(b.vrt.cases) != 1 {
		return nil, 0
	}
	return &b.vrt.cases[0], int32(t.inst.idx)
}

func (e unitRules) undefined(d int) (name string, pos int, found bool) {
	if e.leave == nil || !e.leave.out[d] {
		return "", 0, false // resolving the file's types reports it first
	}
	def := e.l.units[e.u].file.types[d]
	return "a type", def.pos, true
}

func (e unitRules) fitsShape(d int, v haus.Value) error {
	w := newWalker(haus.DefaultLimits(), v, nil)
	defer w.release()
	w.noRules = true
	_, _, err := w.value(v, &typ{kind: kRef, inst: e.l.template(e.u, d)})
	return err
}

// makeLeaving makes the types of a file as the batch format of test-suite/rules/formats.md,
// Appendix A sees them: a type that reaches one the file doesn't define is
// left out, one with another mistake is Any. It gives the first error; one
// that no type is to blame for ends it.
func (l *loader) makeLeaving(leave unresolved) (core, end *fail) {
	for {
		l.budget = l.newBudget()
		g, order, f := newGraph(l.units, leave, l.budget)
		if f == nil {
			l.graph = g
			l.insts, l.defOf, f = makeTypes(g, order)
		}
		if f == nil {
			return core, nil
		}
		if core == nil {
			core = f
		}
		switch {
		case f.def == nil || f.code == haus.CodeSchemaTooLarge || f.code == haus.CodeStepBudget:
			return core, f
		case f.code == haus.CodeUnknownType || f.code == haus.CodeUnknownParameter:
			leave.out[f.def.place] = true
		case leave.any[f.def.place]: // it can't be helped
			leave.out[f.def.place] = true
		default:
			leave.any[f.def.place] = true
		}
	}
}

// typeNamed is the first type called name in a file, or -1.
func (f *file) typeNamed(name string) int {
	return slices.IndexFunc(f.types, func(d *typeDef) bool { return d.name == name })
}
