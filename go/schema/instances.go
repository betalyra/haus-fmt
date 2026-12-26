package schema

import (
	"encoding/binary"

	haus "github.com/betalyra/haus-fmt/go"
)

// From the types as they are written (graph) to the types of the schema: the
// instances of every definition, their members after spreads, and where
// names lead (spec §14, "The compiled schema").
//
// An instance has the nodes of its definition again, the arguments in place
// of the parameters, and pays for them before it is made. Its types refer to
// those of its arguments, and a member copied by a spread to the types it has
// where it is written: nothing else is copied. Two arguments are the same
// type when they are the same typ: a type written in an argument is looked up
// among those there are, by the numbers of its parts.

// maxSecrets is how many Secrets may stand directly around one another (spec
// §14).
const maxSecrets = 4

// term is what a type in an argument is, by the numbers of its parts: two
// that are equal are one type.
type term struct {
	kind  nodeKind
	typ   kind
	ref   int32  // nNamed: the definition; nRecord, nVariant: the node, where it is written
	parts string // the numbers of its arguments, or of what the parameters that occur in it stand for
}

type maker struct {
	g *graph
	// The instances: that of definition d is the d-th (for a generic one its
	// template, of which only the errors matter); those of generic types come
	// after.
	insts []*instance
	defOf []int32
	made  []bool
	terms map[term]*typ
	ofGen map[term]*instance
	// The prelude's types without parameters and std/time's, one of each.
	builtins map[kind]*typ
	times    map[string]*typ
	refs     []*typ // per instance, the type that refers to it
	types    int32
	maybes   []*typ
	// inArgument is, per node, whether it stands in an argument of a
	// definition, not below a record or variant there; occurs, for a record
	// or variant that does, the parameters that occur in it.
	inArgument []bool
	occurs     map[int32][]int32
	secrets    map[*typ]int32 // per type in an argument, the Secrets directly around one another at its top
	seen       []int32        // per key or tag, the record or variant it was last seen in
	shapes     int32
	buf        []byte
}

// makeTypes makes the types of the schema g, whose definitions come in the
// order given. Every definition pays for its entries before anything is
// made, and every instance before it is.
func makeTypes(g *graph, order []int32) ([]*instance, []int32, *fail) {
	m := &maker{g: g, terms: map[term]*typ{}, ofGen: map[term]*instance{},
		builtins: map[kind]*typ{}, times: map[string]*typ{}, secrets: map[*typ]int32{}, seen: make([]int32, len(g.names.list))}
	for d := range g.defs {
		if f := m.pay(int32(d), int32(d), g.defs[d].src.pos); f != nil {
			return nil, nil, f
		}
	}
	if f := m.facts(); f != nil {
		return nil, nil, f
	}
	for d := range g.defs {
		var args []*typ
		for _, p := range g.defs[d].src.params {
			args = append(args, m.typ(typ{kind: kParam, name: p}))
		}
		m.instance(int32(d), args)
	}
	// Each after the types it spreads, whose members it copies.
	for _, d := range order {
		if f := m.make(d); f != nil {
			return nil, nil, f
		}
		if !g.generic(d) {
			if f := m.lead(d); f != nil {
				return nil, nil, f
			}
		}
	}
	for i := len(g.defs); i < len(m.insts); i++ {
		if f := m.make(int32(i)); f != nil {
			return nil, nil, f
		}
	}
	for i := range m.insts {
		if f := m.lead(int32(i)); f != nil {
			return nil, nil, f
		}
	}
	markJSONNull(m.maybes)
	return m.insts, m.defOf, nil
}

// pay pays the entries of the definition d, used in the definition at.
func (m *maker) pay(d, at int32, pos int) *fail {
	x := &m.g.defs[d]
	if !x.standard {
		m.g.budget.turn(x.unit, x.src.name, x.paid)
		x.paid = sadd(x.paid, x.entries)
	}
	if !m.g.budget.pay(x.standard, x.entries, 0) {
		return m.g.fail(at, pos, haus.CodeSchemaTooLarge, "%s", m.g.budget.tooCostly())
	}
	return nil
}

// facts finds what the instances need of the nodes.
func (m *maker) facts() *fail {
	nodes := m.g.nodes
	m.inArgument = make([]bool, len(nodes))
	// From the whole to its parts, which come before it.
	for n := len(nodes) - 1; n >= 0; n-- {
		x := &nodes[n]
		if x.kind == nNamed || m.inArgument[n] && (x.kind == nWrap || x.kind == nResult) {
			for _, a := range x.args {
				m.inArgument[a] = true
			}
		}
	}
	// Where the nodes of each expression start: they are one run.
	first := make([]int32, len(nodes))
	m.occurs = map[int32][]int32{}
	lastIn := map[int32]int32{} // per parameter, the node it was last found in, plus 1
	for n := range nodes {
		x := &nodes[n]
		first[n] = int32(n)
		for _, a := range x.args {
			first[n] = min(first[n], first[a])
		}
		for i := x.first; i < x.last; i++ {
			for _, a := range m.g.members[i].args {
				first[n] = min(first[n], first[a])
			}
		}
		if m.inArgument[n] && (x.kind == nRecord || x.kind == nVariant) && m.g.generic(x.def) {
			if f := m.g.step(x.def, n-int(first[n])); f != nil {
				return f
			}
			var occurs []int32
			for k := first[n]; k < int32(n); k++ {
				if p := nodes[k].ref; nodes[k].kind == nParam && lastIn[p] != int32(n)+1 {
					lastIn[p] = int32(n) + 1
					occurs = append(occurs, p)
				}
			}
			m.occurs[int32(n)] = occurs
		}
	}
	return nil
}

// typ makes a type, with a number of its own.
func (m *maker) typ(t typ) *typ {
	m.types++
	t.id = m.types
	if t.kind == kMaybe {
		m.maybes = append(m.maybes, &t)
	}
	return &t
}

// parts is the numbers of types, as a key.
func (m *maker) parts(ts ...*typ) string {
	m.buf = m.buf[:0]
	for _, t := range ts {
		m.buf = binary.LittleEndian.AppendUint32(m.buf, uint32(t.id))
	}
	return string(m.buf)
}

// instance adds an instance of the definition d, whose body is made later.
func (m *maker) instance(d int32, args []*typ) *instance {
	x := &m.g.defs[d]
	inst := &instance{name: x.src.name, id: x.id, args: args, stream: x.stream(), idx: len(m.insts)}
	inst.body = m.typ(typ{kind: kRef, inst: inst}) // until its body is made
	m.insts = append(m.insts, inst)
	m.defOf = append(m.defOf, d)
	m.made = append(m.made, false)
	m.refs = append(m.refs, inst.body)
	return inst
}

// apply is the definition d applied to args: the instance there is, or a new
// one, whose entries are paid first.
func (m *maker) apply(d int32, args []*typ, at int32, pos int) (*instance, *fail) {
	k := term{kind: nNamed, ref: d, parts: m.parts(args...)}
	if inst, ok := m.ofGen[k]; ok {
		return inst, nil
	}
	if f := m.pay(d, at, pos); f != nil {
		return nil, f
	}
	inst := m.instance(d, args)
	m.ofGen[k] = inst
	return inst, nil
}

// anyType stands for a generic type applied in a template, whose body
// nothing reads.
var anyType = &typ{kind: kAny}

// make makes the body of the instance i: a type for each node of its
// definition, in order. The instances it applies are made later.
func (m *maker) make(i int32) *fail {
	if m.made[i] {
		return nil
	}
	m.made[i] = true
	g, d, inst := m.g, m.defOf[i], m.insts[i]
	x := &g.defs[d]
	template := int(i) < len(g.defs) && g.generic(d)
	if f := g.step(d, 1+len(inst.args)); f != nil {
		return f
	}
	base := x.first
	types := make([]*typ, 0, x.last-x.first)
	all := func(nodes []int32) []*typ {
		out := make([]*typ, len(nodes))
		for j, n := range nodes {
			out[j] = types[n-base]
		}
		return out
	}
	for n := x.first; n < x.last; n++ {
		node := &g.nodes[n]
		if f := g.step(d, 1+len(node.args)+len(m.occurs[n])); f != nil {
			return f
		}
		var t *typ
		// In an argument, equal types are one.
		shared := m.inArgument[n] && !template
		var key term
		switch node.kind {
		case nParam:
			t = inst.args[node.ref]
		case nBuiltin:
			if t = m.builtins[node.typ]; t == nil {
				t = m.typ(typ{kind: node.typ})
				m.builtins[node.typ] = t
			}
		case nTime:
			if t = m.times[node.name]; t == nil {
				t = m.typ(typ{kind: kTime, name: node.name})
				m.times[node.name] = t
			}
		case nStream:
			t = m.refs[i]
		case nNamed:
			switch {
			case !g.generic(node.ref):
				t = m.refs[node.ref]
			case template:
				t = anyType
			default:
				applied, f := m.apply(node.ref, all(node.args), d, node.pos)
				if f != nil {
					return f
				}
				t = m.refs[applied.idx]
			}
		case nWrap, nResult:
			parts := all(node.args)
			if shared {
				key = term{kind: node.kind, typ: node.typ, parts: m.parts(parts...)}
				t = m.terms[key]
			}
			switch {
			case t != nil:
			case node.kind == nWrap:
				t = m.typ(typ{kind: node.typ, elem: parts[0]})
			default:
				t = m.typ(typ{kind: kVariant, vrt: resultOf(parts)})
			}
		case nRecord, nVariant:
			if shared {
				of := make([]*typ, len(m.occurs[n]))
				for j, p := range m.occurs[n] {
					of[j] = inst.args[p]
				}
				key = term{kind: node.kind, ref: n, parts: m.parts(of...)}
				t = m.terms[key]
			}
			if t == nil {
				f := g.step(d, m.turns(n))
				if f != nil {
					return f
				}
				if t, f = m.shape(n, d, types, base); f != nil {
					return f
				}
			}
		}
		if shared && (key.parts != "" || key.kind == nRecord || key.kind == nVariant) {
			m.terms[key] = t
		}
		if !template {
			if f := m.countSecrets(n, d, inst.args, t); f != nil {
				return f
			}
		}
		types = append(types, t)
	}
	if len(types) > 0 { // else it is left out, and keeps its reference to itself
		inst.body = types[x.root-base]
	}
	return nil
}

// countSecrets allows at most maxSecrets Secrets directly around one another,
// from the node n, whose type is t, through names and the argument that a
// parameter stands for.
func (m *maker) countSecrets(n, d int32, args []*typ, t *typ) *fail {
	e := m.g.secrets[n]
	secrets := e.secrets
	if e.param >= 0 {
		secrets += m.secrets[args[e.param]]
	}
	if secrets > maxSecrets {
		return m.g.fail(d, m.g.defs[d].src.pos, haus.CodeTypeTooDeep, "more than %d Secrets directly around one another", maxSecrets)
	}
	if secrets > 0 && m.inArgument[n] {
		m.secrets[t] = secrets
	}
	return nil
}

// resultOf is Result e a: closed < Err e | Ok a >.
func resultOf(args []*typ) *variantType {
	return newVariant(false, []caseType{
		{tag: "Err", name: -1, payload: payloadPositional, items: args[:1:1]},
		{tag: "Ok", name: -1, payload: payloadPositional, items: args[1:2:2]},
	}, nil)
}

// spreadOf is the record or variant that a spread of the definition d copies,
// made already: it comes before in the order.
func (m *maker) spreadOf(d int32) *typ { return m.insts[d].resolved }

// turns is how many members making the record or variant n goes through:
// those written, those copied in, and the arguments of its cases.
func (m *maker) turns(n int32) int {
	written := m.g.filled(n)
	turns := len(written) + int(m.g.shapes[n].members)
	for i := range written {
		turns += len(written[i].args)
	}
	return turns
}

// shape makes the record or variant at the node n, its spreads copied in;
// types are those of the nodes from base on. A key or tag that is there
// twice, also one copied in, is an error.
func (m *maker) shape(n, d int32, types []*typ, base int32) (*typ, *fail) {
	g := m.g
	node := &g.nodes[n]
	m.shapes++
	twice := func(name int32) bool {
		before := m.seen[name]
		m.seen[name] = m.shapes
		return before == m.shapes
	}
	count := g.shapes[n].members
	if node.kind == nRecord {
		fields := make([]fieldType, 0, count)
		for _, x := range g.filled(n) {
			from := len(fields)
			if x.kind == mSpread {
				fields = append(fields, m.spreadOf(x.ref).rec.fields...)
			} else {
				name := g.names.list[x.name]
				fields = append(fields, fieldType{key: name.text, written: name.written, name: x.name, optional: x.optional,
					typ: types[x.args[0]-base], deprecated: x.deprecated})
			}
			for _, f := range fields[from:] {
				if twice(f.name) {
					return nil, g.fail(d, x.pos, haus.CodeDuplicateField, "duplicate field %s", quoteKey(f.key))
				}
			}
		}
		return m.typ(typ{kind: kRecord, rec: newRecord(node.closed, fields, g.names)}), nil
	}
	cases := make([]caseType, 0, count)
	for _, x := range g.filled(n) {
		from := len(cases)
		if x.kind == mSpread {
			cases = append(cases, m.spreadOf(x.ref).vrt.cases...)
		} else {
			c := caseType{tag: g.names.list[x.name].text, name: x.name, deprecated: x.deprecated}
			switch {
			case len(x.args) == 0:
			case len(x.args) == 1 && g.nodes[x.args[0]].kind == nRecord:
				c.payload, c.rec = payloadRecord, types[x.args[0]-base].rec
			case len(x.args) == 1 && g.isRecord(x.args[0]):
				c.payload, c.named = payloadNamed, types[x.args[0]-base]
			default:
				c.payload, c.items = payloadPositional, make([]*typ, len(x.args))
				for j, a := range x.args {
					c.items[j] = types[a-base]
				}
			}
			cases = append(cases, c)
		}
		for _, c := range cases[from:] {
			if twice(c.name) {
				return nil, g.fail(d, x.pos, haus.CodeDuplicateTag, "duplicate tag %s", quote(c.tag))
			}
		}
	}
	return m.typ(typ{kind: kVariant, vrt: newVariant(!node.closed, cases, g.names)}), nil
}

// lead finds where the names of the instance i lead: each hop taken once,
// whatever chains it is in, and an instance on the way made if it isn't yet.
func (m *maker) lead(i int32) *fail {
	var way []*instance
	at := m.insts[i]
	for at.resolved == nil {
		if f := m.g.step(m.defOf[at.idx], 1); f != nil {
			return f
		}
		if f := m.make(int32(at.idx)); f != nil {
			return f
		}
		way = append(way, at)
		if b := at.body; b.kind != kRef || b.inst == at {
			at.resolved, at.last = b, at
			break
		}
		at = at.body.inst
	}
	for _, inst := range way {
		inst.resolved, inst.last = at.resolved, at.last
	}
	return nil
}

// ── types without a value ────────────────────────────────────

// uninhabited is the definitions without a value that lead back to themselves
// (spec §14, "Types without a value"), looked at in the definitions without
// parameters and the instances, each once. It also marks the types that have a
// Secret below them (typ.private), since it goes from each to its parts.
//
// A least fixed point: each type waits for as many others as it needs a value
// of, and has one when the last of them does. A payload that spreads copied
// is looked at once.
func uninhabited(g *graph, insts []*instance, defOf []int32) ([]int32, *fail) {
	var (
		vertex   = map[any]int32{} // of a *typ, or of the first argument of a payload (a **typ)
		types    []*typ
		waits    []int32
		waiting  [][]int32
		leads    [][]int32
		have     []int32
		pending  []int32
		addPlain = func(k any, t *typ) (int32, bool) {
			if v, ok := vertex[k]; ok {
				return v, false
			}
			v := int32(len(types))
			vertex[k] = v
			types, waits = append(types, t), append(waits, 1)
			waiting, leads = append(waiting, nil), append(leads, nil)
			return v, true
		}
	)
	of := func(t *typ) int32 {
		v, isNew := addPlain(t, t)
		if isNew {
			pending = append(pending, v)
		}
		return v
	}
	needs := func(v int32, t *typ) {
		w := of(t)
		waits[v]++
		waiting[w] = append(waiting[w], v)
		leads[v] = append(leads[v], w)
	}
	records := map[*recordType]*typ{} // the types that stand for the payloads written as records
	for i, inst := range insts {
		if i >= len(g.defs) || !g.generic(int32(i)) {
			of(inst.body)
		}
	}
	for len(pending) > 0 {
		v := pending[len(pending)-1]
		pending = pending[:len(pending)-1]
		t := types[v]
		waits[v] = 0
		turns := 1
		switch t.kind {
		case kRecord:
			turns += len(t.rec.fields)
		case kVariant:
			turns += len(t.vrt.cases)
		}
		if f := g.step(0, turns); f != nil {
			return nil, f
		}
		switch t.kind {
		case kRef:
			needs(v, t.inst.body)
		case kSecret:
			needs(v, t.elem)
		case kArray, kMap, kMaybe:
			leads[v] = append(leads[v], of(t.elem))
		case kRecord:
			for j := range t.rec.fields {
				if f := &t.rec.fields[j]; f.optional {
					leads[v] = append(leads[v], of(f.typ))
				} else {
					needs(v, f.typ)
				}
			}
		case kVariant:
			// Of any case.
			waits[v] = 1
			valued := t.vrt.open // some case needs no value of another type
			for j := range t.vrt.cases {
				c := &t.vrt.cases[j]
				var payload int32
				switch c.payload {
				case payloadNone:
					valued = true
					continue
				case payloadRecord:
					r := records[c.rec]
					if r == nil {
						r = &typ{kind: kRecord, rec: c.rec}
						records[c.rec] = r
					}
					payload = of(r)
				case payloadNamed:
					payload = of(c.named)
				default:
					p, isNew := addPlain(&c.items[0], nil)
					if isNew {
						waits[p] = 0
						for _, a := range c.items {
							needs(p, a)
						}
					}
					payload = p
				}
				waiting[payload] = append(waiting[payload], v)
				leads[v] = append(leads[v], payload)
			}
			if valued {
				have = append(have, v)
			}
			continue
		}
		if waits[v] == 0 {
			have = append(have, v)
		}
	}
	if f := g.step(0, edgesOf(leads)+edgesOf(waiting)); f != nil {
		return nil, f
	}
	markPrivate(types, leads)
	has := make([]bool, len(types))
	for len(have) > 0 {
		v := have[len(have)-1]
		have = have[:len(have)-1]
		if has[v] {
			continue
		}
		has[v] = true
		for _, w := range waiting[v] {
			waits[w]--
			if waits[w] == 0 {
				have = append(have, w)
			}
		}
	}
	var empty []int
	for i, inst := range insts {
		if v, ok := vertex[inst.body]; ok && !has[v] && (i >= len(g.defs) || !g.generic(int32(i))) {
			empty = append(empty, i)
		}
	}
	if len(empty) == 0 {
		return nil, nil
	}
	component := components(leads)
	size := make([]int32, len(types))
	for _, c := range component {
		size[c]++
	}
	told := map[int32]bool{}
	var out []int32
	for _, i := range empty {
		v, d := vertex[insts[i].body], defOf[i]
		back := size[component[v]] > 1
		for _, w := range leads[v] {
			back = back || w == v
		}
		if back && !told[d] {
			told[d] = true
			out = append(out, d)
		}
	}
	return out, nil
}

// markPrivate marks the types with a Secret below them, going up from each
// Secret; leads are the parts of each type. A payload has no type (nil).
func markPrivate(types []*typ, leads [][]int32) {
	var up []int32
	for v, t := range types {
		if t != nil && t.kind == kSecret {
			up = append(up, int32(v))
		}
	}
	if len(up) == 0 {
		return
	}
	above := make([][]int32, len(types))
	for v, parts := range leads {
		for _, w := range parts {
			above[w] = append(above[w], int32(v))
		}
	}
	marked := make([]bool, len(types))
	for len(up) > 0 {
		v := up[len(up)-1]
		up = up[:len(up)-1]
		if marked[v] {
			continue
		}
		marked[v] = true
		if types[v] != nil {
			types[v].private = true
		}
		up = append(up, above[v]...)
	}
}
