package schema

import (
	"slices"

	haus "github.com/betalyra/haus-fmt/go"
)

// The rules of a schema's files, checked and compiled when the schema is
// compiled (spec/rules.md §8), after its types are resolved: each type's
// compiled rule goes on its instance, where decoding finds it.

// stdTimeCost is the load cost of std/time's patterns (spec/rules.md §7.8):
// its types are built in, their rules compiled apart, and a schema that
// imports std/time pays for them once, at its first import
// (TestStdTimeCost checks the number).
const stdTimeCost = 75_543

// compileRules checks the rules of every file the schema loaded. One load
// budget (§7.8) is shared by all of them, each file counted once: the
// entry, the files it imports, the standard modules and the packages.
func (l *loader) compileRules() *fail {
	budget := int64(0)
	timeCharged := false
	for u, unit := range l.units {
		for _, imp := range unit.file.imports {
			if imp.module != "std/time" || timeCharged {
				continue
			}
			timeCharged = true
			if budget = sadd(budget, stdTimeCost); budget > maxLoadCost {
				return failIn(u, imp.pos, haus.CodeRuleTooLarge, "std/time brings the schema's patterns above a load "+
					"cost of %d (§7.8)", maxLoadCost)
			}
		}
		if !hasRules(unit.file) {
			continue
		}
		env := unitRules{l, u}
		c := newRuleChecker(u, unit.file, env, &budget)
		if f := c.run(); f != nil {
			return f
		}
		for d, r := range c.rules {
			if inst := env.template(d); inst != nil {
				inst.lang = r
			}
		}
	}
	return nil
}

// unitRules is the loader as the ruleEnv of one of its files.
type unitRules struct {
	l *loader
	u int
}

// template is the instance of definition d of the file, if it was made.
func (e unitRules) template(d int) *instance {
	def := e.l.units[e.u].file.types[d]
	id, ok := e.l.byKey[templateKey(e.u, d, def.params)]
	if !ok {
		return nil
	}
	return e.l.instances[id]
}

func (e unitRules) ruleVariant(d int) *variantType {
	inst := e.template(d)
	if inst == nil || inst.body.kind != kVariant {
		return nil
	}
	return inst.body.vrt
}

func (e unitRules) oneCase(t *typ) *caseType {
	if t.kind != kRef || len(t.inst.args) > 0 {
		return nil
	}
	at := e.l.defOf[t.inst.idx]
	def := e.l.units[at.u].file.types[at.d]
	b := t.inst.body
	if def.ty.kind != tyVariant || !def.ty.closed || def.ty.paren || b.kind != kVariant || len(b.vrt.cases) != 1 {
		return nil
	}
	return &b.vrt.cases[0]
}

// undefinedIn also finds a parameter a type the shape reaches doesn't have
// (`closed < T tring >`), which a batch runner counts as a type the file
// doesn't define (spec/rules.md Appendix A). A schema binding never gets
// that far: resolving the file reports unknown-parameter first.
func (e unitRules) undefinedIn(d int) (name string, pos int, found bool) {
	unit := e.l.units[e.u]
	// A part of a shape, with the parameters of the definition it is in.
	type part struct {
		t      *ty
		params []string
	}
	seen := map[int]bool{d: true}
	stack := []part{{unit.file.types[d].ty, unit.file.types[d].params}}
	defined := func(name string) bool {
		_, own := unit.scope[name]
		_, std := unit.std[name]
		_, pre := prelude[name]
		return own || std || pre
	}
	follow := func(name string) {
		if at, ok := unit.scope[name]; ok && at.u == e.u && !seen[at.d] {
			seen[at.d] = true
			def := unit.file.types[at.d]
			stack = append(stack, part{def.ty, def.params})
		}
	}
	for len(stack) > 0 {
		p := stack[len(stack)-1]
		t := p.t
		stack = stack[:len(stack)-1]
		push := func(ts ...*ty) {
			for _, x := range ts {
				stack = append(stack, part{x, p.params})
			}
		}
		for _, s := range t.spreads {
			if !defined(s.name) {
				return s.name, s.pos, true
			}
			follow(s.name)
		}
		switch t.kind {
		case tyName:
			if !defined(t.name) {
				return t.name, t.pos, true
			}
			follow(t.name)
			push(t.args...)
		case tyParam:
			if !slices.Contains(p.params, t.name) {
				return t.name, t.pos, true
			}
		case tyRecord:
			for _, f := range t.fields {
				push(f.ty)
			}
		case tyVariant:
			for _, c := range t.cases {
				push(c.payload...)
			}
		}
	}
	return "", 0, false
}

func (e unitRules) fitsShape(d int, v haus.Value) error {
	inst := e.template(d)
	if inst == nil {
		return newError(haus.CodeUnknownType, "the type doesn't resolve")
	}
	w := newWalker(haus.DefaultLimits(), v, nil)
	defer w.release()
	w.noRules = true
	_, _, err := w.value(v, &typ{kind: kRef, inst: inst})
	return err
}

// evaluateLenient is evaluateAll for a batch runner (spec/rules.md,
// Appendix A): it goes on past errors, so that the types that resolve can
// be used, and returns the first error.
func (l *loader) evaluateLenient() *fail {
	var first *fail
	note := func(f *fail) {
		if first == nil {
			first = f
		}
	}
	for u, unit := range l.units {
		for d, def := range unit.file.types {
			args := make([]*typ, len(def.params))
			for i, p := range def.params {
				args[i] = &typ{kind: kParam, name: p}
			}
			if _, f := l.instance(u, d, args, u, def.pos); f != nil {
				note(f)
				continue
			}
			for len(l.queue) > 0 {
				id := l.queue[0]
				l.queue = l.queue[1:]
				if f := l.evaluateInstance(id); f != nil {
					note(f)
				}
			}
		}
	}
	for _, r := range l.refs {
		if r.inst.stream {
			note(failIn(r.unit, r.pos, haus.CodeMisplacedStream, "%s is a Stream; a stream can only be the whole file", r.inst.name))
		}
	}
	for start, inst := range l.instances {
		seen := map[*instance]bool{}
		t := inst.body
		for t.kind == kRef || t.kind == kSecret {
			if t.kind == kSecret {
				t = t.elem
				continue
			}
			if seen[t.inst] {
				at := l.defOf[start]
				note(failIn(at.u, l.units[at.u].file.types[at.d].pos, haus.CodeUnguardedRecursion,
					"type %s refers to itself without a record, array or variant in between", inst.name))
				break
			}
			seen[t.inst] = true
			t = t.inst.body
		}
	}
	for _, inst := range l.instances {
		seen := map[*instance]bool{}
		t := inst.body
		for t.kind == kRef && !seen[t.inst] {
			seen[t.inst] = true
			t = t.inst.body
		}
		if t.kind == kRef {
			t = &typ{kind: kAny}
		}
		inst.resolved = t
	}
	return first
}
