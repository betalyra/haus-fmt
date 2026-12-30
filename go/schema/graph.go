package schema

import (
	"fmt"
	"strings"

	haus "github.com/betalyra/haus-fmt/go"
)

// The types of a schema's files as they are written (spec §14, "The
// compiled schema"): each type expression a node, and what follows from the
// nodes alone, before any instance is made: where names lead, recursion that
// consumes no input (§9.9) or grows (§9.10), types that spread themselves,
// and the entries of each definition.
//
// The nodes of all files are in one list, each after those inside it, so the
// nodes of a definition are one run of it. A written type nests at most 128
// levels deep, and only that is read by recursion: references between
// definitions are followed with lists, each once (§14, "The work of
// loading").

// nodeKind is the kind of a type expression.
type nodeKind uint8

const (
	nBuiltin nodeKind = iota // a prelude type without parameters: typ
	nTime                    // a type of std/time: name
	nParam                   // a parameter of the definition: ref, its index
	nWrap                    // Array, Map, Maybe or Secret (typ) of args[0]
	nResult                  // Result args[0] args[1]
	nNamed                   // a definition (ref) applied to args
	nRecord                  // its members
	nVariant                 // its members
	nStream                  // Stream, the whole type of a definition; nothing refers to it
)

type node struct {
	kind   nodeKind
	typ    kind
	closed bool
	def    int32 // the definition it is in
	ref    int32
	first  int32 // nRecord, nVariant: its members, first … last−1
	last   int32
	name   string
	args   []int32
	pos    int
}

type memberKind uint8

const (
	mField memberKind = iota
	mCase
	mSpread
)

// memberNode is a field, a case or a spread of a record or variant, as written.
type memberNode struct {
	kind       memberKind
	optional   bool
	name       int32 // the field's key or the case's tag: its number
	ref        int32 // mSpread: the definition
	args       []int32
	deprecated *deprecated
	pos        int
}

// def is a type definition.
type def struct {
	unit, place int
	src         *typeDef
	id          string
	standard    bool  // of a standard module: it adds nothing to the load cost, and can't be spread
	first, last int32 // its nodes
	root        int32 // the node of its type; of a Stream, of an item
	entries     int64 // its nodes, and the members of its records and variants after their spreads
	paid        int64 // the entries paid for it and its instances so far
}

func (d *def) stream() bool {
	return d.src.ty.kind == tyName && d.src.ty.name == "Stream"
}

// graph is the types of a schema's files.
type graph struct {
	units   []*unit
	firstOf []int // per file, the number of its first definition
	defs    []def
	nodes   []node
	members []memberNode
	names   *names
	// ends is where the names from each node lead; secrets the same through
	// Secrets, which are counted.
	ends, secrets []end
	shapes        []shape // per record and variant node: what it has after its spreads
	budget        *loadBudget
	leave         unresolved
	notices       notices
}

// names are the keys and tags of a schema, each with a number: a name is
// hashed once, where it is written.
type names struct {
	number map[string]int32
	list   []fieldName
}

// fieldName is a key or tag, and a key as the writers write it: bare, or
// quoted.
type fieldName struct{ text, written string }

func (n *names) add(name string) int32 {
	if i, ok := n.number[name]; ok {
		return i
	}
	written := name
	if !isIdent(name) {
		written = string(appendQuoted(nil, name))
	}
	i := int32(len(n.list))
	n.number[name] = i
	n.list = append(n.list, fieldName{name, written})
	return i
}

// end is where the names from a node lead: a node that is no name, or a
// parameter of the definition the node is in (-1 for none), with the Secrets
// passed on the way.
type end struct{ node, param, secrets int32 }

// shape is what a record or variant has after its spreads.
type shape struct {
	members int64
	// filled is how many of the members written bring one or more: these
	// stand first, and the spreads of types without members after them.
	filled   int32
	reserved string // its first field that schema-based JSON has another use for (spec §16.3)
}

// unresolved is the definitions of the first file that the batch format of
// test-suite/rules/formats.md, Appendix A leaves out or takes for Any, by their places.
type unresolved struct{ out, any map[int]bool }

// newGraph reads the types of the files, with every rule of spec §14 that
// needs no instance checked, and gives the order in which types are made:
// each definition after those it spreads and those its names stand for.
func newGraph(units []*unit, leave unresolved, budget *loadBudget) (*graph, []int32, *fail) {
	g := &graph{units: units, leave: leave, budget: budget, names: &names{number: map[string]int32{}}}
	for u, unit := range units {
		g.firstOf = append(g.firstOf, len(g.defs))
		for place, src := range unit.file.types {
			g.defs = append(g.defs, def{unit: u, place: place, src: src, id: unit.id + "#" + src.name, standard: unit.isStd})
		}
	}
	for d := range g.defs {
		if f := g.read(int32(d)); f != nil {
			return nil, nil, f
		}
		if f := g.step(int32(d), 1+len(g.defs[d].src.params)+int(g.defs[d].last-g.defs[d].first)); f != nil {
			return nil, nil, f
		}
	}
	var f *fail
	if g.secrets, f = g.follow(true); f != nil {
		return nil, nil, f
	}
	if g.ends, f = g.follow(false); f != nil {
		return nil, nil, f
	}
	if f := g.growth(); f != nil {
		return nil, nil, f
	}
	order, f := g.order()
	if f != nil {
		return nil, nil, f
	}
	f = g.sizes(order)
	return g, order, f
}

func (g *graph) fail(d int32, pos int, code haus.ErrorCode, format string, args ...any) *fail {
	f := failIn(g.defs[d].unit, pos, code, format, args...)
	f.def = &g.defs[d]
	return f
}

// step counts n steps of loading the definition d.
func (g *graph) step(d int32, n int) *fail {
	if g.budget.step(n) {
		return nil
	}
	return g.budget.exceeded(g.defs[d].unit, g.defs[d].src.pos)
}

// generic reports whether a definition has parameters.
func (g *graph) generic(d int32) bool { return len(g.defs[d].src.params) > 0 }

func (g *graph) membersOf(n *node) []memberNode { return g.members[n.first:n.last] }

// filled are the members of the record or variant n that bring one or more.
func (g *graph) filled(n int32) []memberNode {
	return g.membersOf(&g.nodes[n])[:g.shapes[n].filled]
}

// ── reading ──────────────────────────────────────────────────

// read makes the nodes of a definition.
func (g *graph) read(d int32) *fail {
	x := &g.defs[d]
	x.first = int32(len(g.nodes))
	x.last = x.first
	if x.unit == 0 && g.leave.out[x.place] {
		return nil
	}
	r := reader{g: g, def: d, params: make(map[string]int32, len(x.src.params))}
	for i, p := range x.src.params {
		r.params[p] = int32(i)
	}
	t := x.src.ty
	switch {
	case x.unit == 0 && g.leave.any[x.place]:
		x.root = r.node(node{kind: nBuiltin, typ: kAny, pos: x.src.pos})
	case x.stream():
		if f := r.arity(t, 1); f != nil {
			return f
		}
		root, f := r.ty(t.args[0])
		if f != nil {
			return f
		}
		x.root = root
		r.node(node{kind: nStream, pos: t.pos})
	default:
		root, f := r.ty(t)
		if f != nil {
			return f
		}
		x.root = root
	}
	x.last = int32(len(g.nodes))
	return nil
}

type reader struct {
	g      *graph
	def    int32
	params map[string]int32
}

func (r *reader) unit() *unit { return r.g.units[r.g.defs[r.def].unit] }

func (r *reader) node(n node) int32 {
	n.def = r.def
	r.g.nodes = append(r.g.nodes, n)
	return int32(len(r.g.nodes) - 1)
}

func (r *reader) arity(t *ty, takes int) *fail {
	if len(t.args) == takes {
		return nil
	}
	return r.g.fail(r.def, t.pos, haus.CodeWrongArity, "%s takes %d argument(s), found %d", quote(t.name), takes, len(t.args))
}

// find is the definition that name stands for in the file.
func (r *reader) find(name string) (int32, bool) {
	at, ok := r.unit().scope[name]
	if !ok || at.u == 0 && r.g.leave.out[at.d] {
		return 0, false
	}
	return int32(r.g.firstOf[at.u] + at.d), true
}

// ty makes the node of a type expression, after those inside it.
func (r *reader) ty(t *ty) (int32, *fail) {
	switch t.kind {
	case tyParam:
		p, ok := r.params[t.name]
		if !ok {
			return 0, r.g.fail(r.def, t.pos, haus.CodeUnknownParameter, "unknown type parameter %s", quote(t.name))
		}
		return r.node(node{kind: nParam, ref: p, pos: t.pos}), nil
	case tyRecord:
		own := make([]memberNode, len(t.fields))
		for i, f := range t.fields {
			x, err := r.ty(f.ty)
			if err != nil {
				return 0, err
			}
			own[i] = memberNode{kind: mField, optional: f.optional, name: r.g.names.add(f.key), args: []int32{x},
				deprecated: deprecatedOf(f.attrs), pos: f.pos}
		}
		return r.shape(t, nRecord, own)
	case tyVariant:
		own := make([]memberNode, len(t.cases))
		for i, c := range t.cases {
			args, err := r.all(c.payload)
			if err != nil {
				return 0, err
			}
			own[i] = memberNode{kind: mCase, name: r.g.names.add(c.tag), args: args, deprecated: deprecatedOf(c.attrs), pos: c.pos}
		}
		return r.shape(t, nVariant, own)
	}
	return r.named(t)
}

func (r *reader) all(ts []*ty) ([]int32, *fail) {
	if len(ts) == 0 {
		return nil, nil
	}
	out := make([]int32, len(ts))
	for i, t := range ts {
		x, f := r.ty(t)
		if f != nil {
			return nil, f
		}
		out[i] = x
	}
	return out, nil
}

// shape makes the node of a record or variant, its spreads at their places
// among its own members.
func (r *reader) shape(t *ty, kind nodeKind, own []memberNode) (int32, *fail) {
	first := int32(len(r.g.members))
	want := "record"
	if kind == nVariant {
		want = "variant"
	}
	next := 0
	for _, s := range t.spreads { // in source order, so their places don't go back
		r.g.members = append(r.g.members, own[next:s.at]...)
		next = s.at
		d, f := r.spread(s, want)
		if f != nil {
			return 0, f
		}
		r.g.members = append(r.g.members, memberNode{kind: mSpread, ref: d, pos: s.pos})
	}
	r.g.members = append(r.g.members, own[next:]...)
	return r.node(node{kind: kind, closed: t.closed, first: first, last: int32(len(r.g.members)), pos: t.pos}), nil
}

func (r *reader) spread(s spreadDef, want string) (int32, *fail) {
	invalid := func(format string, args ...any) (int32, *fail) {
		return 0, r.g.fail(r.def, s.pos, haus.CodeInvalidSpread, format, args...)
	}
	name := quote(s.name)
	d, ok := r.find(s.name)
	if !ok {
		_, std := r.unit().std[s.name]
		if _, pre := prelude[s.name]; std || pre {
			return invalid("%s is not a %s, so it can't be spread here", name, want)
		}
		return 0, r.g.fail(r.def, s.pos, haus.CodeUnknownType, "%s", unknownType(s.name))
	}
	x := &r.g.defs[d]
	switch {
	case x.standard:
		return invalid("%s is a type of a standard module, which can't be spread", name)
	case r.g.generic(d):
		return invalid("%s has parameters; only a type without parameters can be spread", name)
	case x.stream():
		return invalid("%s is a Stream and can't be spread", name)
	}
	r.used(d, s.pos)
	return d, nil
}

var wrappers = map[string]kind{"Array": kArray, "Map": kMap, "Maybe": kMaybe, "Secret": kSecret}

func (r *reader) named(t *ty) (int32, *fail) {
	if n, ok := generic[t.name]; ok {
		// Arity first, then where it is: `{ e: Stream }` is wrong-arity.
		if f := r.arity(t, n); f != nil {
			return 0, f
		}
		if t.name == "Stream" {
			return 0, r.g.fail(r.def, t.pos, haus.CodeMisplacedStream, "Stream is only allowed as the whole type of a definition")
		}
		args, f := r.all(t.args)
		if f != nil {
			return 0, f
		}
		if t.name == "Result" {
			return r.node(node{kind: nResult, args: args, pos: t.pos}), nil
		}
		return r.node(node{kind: nWrap, typ: wrappers[t.name], args: args, pos: t.pos}), nil
	}
	if d, ok := r.find(t.name); ok {
		x := &r.g.defs[d]
		if f := r.arity(t, len(x.src.params)); f != nil {
			return 0, f
		}
		if x.stream() {
			return 0, r.g.fail(r.def, t.pos, haus.CodeMisplacedStream,
				"%s is a Stream; a stream can only be the whole file, not part of a type", quote(t.name))
		}
		args, f := r.all(t.args)
		if f != nil {
			return 0, f
		}
		r.used(d, t.pos)
		return r.node(node{kind: nNamed, ref: d, args: args, pos: t.pos}), nil
	}
	n := node{kind: nTime, name: t.name, pos: t.pos}
	if _, ok := r.unit().std[t.name]; !ok {
		k, ok := builtins[t.name]
		if !ok {
			return 0, r.g.fail(r.def, t.pos, haus.CodeUnknownType, "%s", unknownType(t.name))
		}
		n = node{kind: nBuiltin, typ: k, pos: t.pos}
	}
	if f := r.arity(t, 0); f != nil {
		return 0, f
	}
	return r.node(n), nil
}

// used warns about a use of a deprecated definition, outside deprecated
// types (spec §14).
func (r *reader) used(d int32, pos int) {
	user, used := &r.g.defs[r.def], &r.g.defs[d]
	if user.standard || !isDeprecated(used.src.attrs) || isDeprecated(user.src.attrs) {
		return
	}
	r.g.notices.add(user.unit, pos, haus.CodeDeprecated, func() string {
		if why, _ := deprecation(used.src.attrs); why != "" {
			return quote(used.src.name) + " is deprecated: " + why
		}
		return quote(used.src.name) + " is deprecated"
	})
}

func deprecatedOf(attrs []attribute) *deprecated {
	if !isDeprecated(attrs) {
		return nil
	}
	why, _ := deprecation(attrs)
	return &deprecated{why: why}
}

// ── where names lead ─────────────────────────────────────────

// follow finds the end of the names from each node (through Secrets too, if
// secrets). A name's is that of its definition's type or, where that is a
// parameter, that of the argument given for it. A node that leads back to
// itself is recursion that consumes no input (§9.9): `type Q a = Q a`, used
// or not. Each node is looked at once, whatever chain it is in.
func (g *graph) follow(secrets bool) ([]end, *fail) {
	const (
		isNew uint8 = iota
		busy
		done
	)
	out := make([]end, len(g.nodes))
	state := make([]uint8, len(g.nodes))
	var stack []int32
	for start := range g.nodes {
		if state[start] == isNew {
			stack = append(stack, int32(start))
			state[start] = busy
		}
		for len(stack) > 0 {
			n := stack[len(stack)-1]
			x := &g.nodes[n]
			if f := g.step(x.def, 1); f != nil {
				return nil, f
			}
			e := end{node: n, param: -1}
			first := int32(-1) // the node it needs first
			switch {
			case x.kind == nParam:
				e.param = x.ref
			case x.kind == nNamed:
				root := g.defs[x.ref].root
				if state[root] != done {
					first = root
					break
				}
				e = out[root]
				if e.param >= 0 {
					arg := x.args[e.param]
					if state[arg] != done {
						first = arg
						break
					}
					passed := e.secrets
					e = out[arg]
					e.secrets += min(passed, maxSecrets+1)
				}
			case x.kind == nWrap && x.typ == kSecret && secrets:
				if state[x.args[0]] != done {
					first = x.args[0]
					break
				}
				e = out[x.args[0]]
				e.secrets = min(e.secrets+1, maxSecrets+1)
			}
			switch {
			case first < 0:
				e.secrets = min(e.secrets, maxSecrets+1)
				out[n] = e
				state[n] = done
				stack = stack[:len(stack)-1]
			case state[first] == busy:
				d := g.nodes[first].def
				return nil, g.fail(d, g.defs[d].src.pos, haus.CodeUnguardedRecursion,
					"type %s refers to itself without a record, array or variant in between", quote(g.defs[d].src.name))
			default:
				state[first] = busy
				stack = append(stack, first)
			}
		}
	}
	return out, nil
}

// isRecord reports whether n, the one argument of a case, makes it a record
// case (spec §15), decided where it is written: names are followed to what
// they stand for, and a parameter of the definition is no record.
func (g *graph) isRecord(n int32) bool {
	e := g.ends[n]
	return e.param < 0 && g.nodes[e.node].kind == nRecord
}

// ── recursion that grows ─────────────────────────────────────

// growth checks §9.10, the expansive-cycle rule: draw an edge from each
// parameter a of a definition A that occurs in the argument tᵢ of a
// reference B t₁ … tₙ in A's body to the i-th parameter of B, expanding
// unless tᵢ is a itself; an expanding edge on a cycle could make instances
// that grow without bound (type T a = < X (T (Pair a a)) >).
//
// Drawn in linear time: an argument in which several parameters occur gets a
// vertex of its own that they lead to, and its edge stands for the edges of
// all of them. Paths between parameters, and so cycles, are the same.
func (g *graph) growth() *fail {
	first := make([]int32, len(g.defs)) // the vertex of each definition's first parameter
	var owner []int32
	for d := range g.defs {
		first[d] = int32(len(owner))
		for range g.defs[d].src.params {
			owner = append(owner, int32(d))
		}
	}
	if len(owner) == 0 {
		return nil
	}
	edges := make([][]int32, len(owner))
	edge := func(from, to int32) { edges[from] = append(edges[from], to) }
	type pass struct{ from, to, node int32 } // an argument that isn't a parameter itself
	var passes []pass
	vertex := make([]int32, len(g.nodes)) // where the parameters in each node lead; -1 for none
	for n := range g.nodes {
		x := &g.nodes[n]
		v := int32(-1)
		joined := false
		turns := 1 + len(x.args)
		join := func(k int32) {
			w := vertex[k]
			switch {
			case w < 0 || w == v:
			case v < 0:
				v = w
			case joined:
				edge(w, v)
			default:
				both := int32(len(edges))
				edges = append(edges, nil)
				edge(v, both)
				edge(w, both)
				v, joined = both, true
			}
		}
		if x.kind == nParam {
			v = first[x.def] + x.ref
		}
		for i, a := range x.args {
			join(a)
			if x.kind == nNamed && vertex[a] >= 0 {
				to := first[x.ref] + int32(i)
				edge(vertex[a], to)
				if g.nodes[a].kind != nParam {
					passes = append(passes, pass{vertex[a], to, int32(n)})
				}
			}
		}
		for i := x.first; i < x.last; i++ {
			turns += 1 + len(g.members[i].args)
			for _, a := range g.members[i].args {
				join(a)
			}
		}
		if f := g.step(x.def, turns); f != nil {
			return f
		}
		vertex[n] = v
	}
	if f := g.step(0, edgesOf(edges)); f != nil {
		return f
	}
	component := components(edges)
	for _, p := range passes {
		if component[p.from] == component[p.to] {
			x := &g.nodes[p.node]
			return g.fail(x.def, x.pos, haus.CodeGrowingRecursion, "%s", g.growing(edges, component, owner, first, p.from, p.to))
		}
	}
	return nil
}

// growing is the message for a parameter that leads to the vertex from and is
// passed on, inside a bigger type, to the parameter with the vertex to.
func (g *graph) growing(edges [][]int32, component, owner, first []int32, from, to int32) string {
	way := shortest(edges, component, to, from)
	// The last parameter on the way is the one passed on: from it, from is reached in one step.
	var params []int32
	for _, v := range way {
		if int(v) < len(owner) {
			params = append(params, v)
		}
	}
	a := params[len(params)-1]
	name := func(v int32) string { return quote(g.defs[owner[v]].src.name) }
	param := quote(g.defs[owner[a]].src.params[a-first[owner[a]]])
	if a == to {
		return fmt.Sprintf("%s passes its parameter %s to itself inside a bigger type: instances could grow without bound", name(a), param)
	}
	target := name(to)
	if owner[a] == owner[to] {
		target = "itself"
	}
	shown := []string{name(a)}
	for i, v := range params {
		if i == 6 && len(params) > 8 {
			shown = append(shown, "…", name(a))
			break
		}
		shown = append(shown, name(v))
	}
	return fmt.Sprintf("%s passes its parameter %s to %s inside a bigger type, and it comes back (%s): instances could grow without bound",
		name(a), param, target, strings.Join(shown, " → "))
}

// shortest is a shortest way from the vertex from to to, both of one
// component: the vertices on it, both ends included.
func shortest(edges [][]int32, component []int32, from, to int32) []int32 {
	before := map[int32]int32{from: -1}
	queue := []int32{from}
	for i := 0; i < len(queue) && queue[i] != to; i++ {
		for _, w := range edges[queue[i]] {
			if _, seen := before[w]; !seen && component[w] == component[from] {
				before[w] = queue[i]
				queue = append(queue, w)
			}
		}
	}
	var way []int32
	for v := to; v >= 0; v = before[v] {
		way = append(way, v)
	}
	for i, j := 0, len(way)-1; i < j; i, j = i+1, j-1 {
		way[i], way[j] = way[j], way[i]
	}
	return way
}

// edgesOf is how many vertices and edges a graph has, the edges of vertex v
// in edges[v].
func edgesOf(edges [][]int32) int {
	n := len(edges)
	for _, e := range edges {
		n += len(e)
	}
	return n
}

// components returns the strongly connected component of each vertex of a
// graph, the edges of vertex v in edges[v] (Tarjan's algorithm, with a stack
// of its own rather than recursion). An edge between two components leads to
// the smaller number.
func components(edges [][]int32) []int32 {
	n := len(edges)
	index, low, component := make([]int32, n), make([]int32, n), make([]int32, n)
	for i := range n {
		index[i], component[i] = -1, -1
	}
	type frame struct {
		node int32
		next int
	}
	var stack []int32
	var work []frame
	visited, count := int32(0), int32(0)
	visit := func(v int32) {
		index[v], low[v] = visited, visited
		visited++
		stack = append(stack, v)
		work = append(work, frame{v, 0})
	}
	for start := range n {
		if index[start] >= 0 {
			continue
		}
		visit(int32(start))
		for len(work) > 0 {
			top := &work[len(work)-1]
			v := top.node
			if top.next < len(edges[v]) {
				w := edges[v][top.next]
				top.next++
				if index[w] < 0 {
					visit(w)
				} else if component[w] < 0 {
					low[v] = min(low[v], index[w])
				}
				continue
			}
			work = work[:len(work)-1]
			if len(work) > 0 {
				parent := work[len(work)-1].node
				low[parent] = min(low[parent], low[v])
			}
			if low[v] == index[v] {
				for {
					w := stack[len(stack)-1]
					stack = stack[:len(stack)-1]
					component[w] = count
					if w == v {
						break
					}
				}
				count++
			}
		}
	}
	return component
}

// ── the order, and what spreads copy ─────────────────────────

// order is the definitions, each after those it spreads and those its names
// stand for. One that spreads itself, at any depth and through any names, is
// spread-cycle.
func (g *graph) order() ([]int32, *fail) {
	edges := make([][]int32, len(g.defs))
	for d := range g.defs {
		x := &g.defs[d]
		if x.first == x.last {
			continue // left out
		}
		for n := x.first; n < x.last; n++ {
			for _, m := range g.membersOf(&g.nodes[n]) {
				if m.kind == mSpread {
					edges[d] = append(edges[d], m.ref)
				}
			}
		}
		// The names it stands for: that of its type, then those of the
		// argument that one passes through.
		for n := x.root; g.nodes[n].kind == nNamed; {
			edges[d] = append(edges[d], g.nodes[n].ref)
			p := g.ends[g.defs[g.nodes[n].ref].root].param
			if p < 0 {
				break
			}
			n = g.nodes[n].args[p]
		}
	}
	if f := g.step(0, edgesOf(edges)); f != nil {
		return nil, f
	}
	component := components(edges)
	size := make([]int32, len(g.defs))
	for _, c := range component {
		size[c]++
	}
	order := make([]int32, len(g.defs))
	for d, c := range component {
		cyclic := size[c] > 1
		for _, e := range edges[d] {
			cyclic = cyclic || e == int32(d)
		}
		if cyclic {
			return nil, g.fail(int32(d), g.defs[d].src.pos, haus.CodeSpreadCycle,
				"type %s spreads itself (directly or through another type)", quote(g.defs[d].src.name))
		}
		order[c] = int32(d)
	}
	return order, nil
}

// sizes counts the members of each record and variant after its spreads, and
// the entries of each definition.
func (g *graph) sizes(order []int32) *fail {
	g.shapes = make([]shape, len(g.nodes))
	for _, d := range order {
		x := &g.defs[d]
		x.entries = int64(x.last - x.first)
		for n := x.first; n < x.last; n++ {
			node := &g.nodes[n]
			if node.kind != nRecord && node.kind != nVariant {
				continue
			}
			s := &g.shapes[n]
			members := g.membersOf(node)
			if f := g.step(d, 1+len(members)); f != nil {
				return f
			}
			for i, m := range members {
				reserved := ""
				switch m.kind {
				case mSpread:
					e := g.ends[g.defs[m.ref].root].node
					if g.nodes[e].kind != node.kind || g.defs[g.nodes[e].def].standard {
						want := "record"
						if node.kind == nVariant {
							want = "variant"
						}
						return g.fail(d, m.pos, haus.CodeInvalidSpread, "%s is not a %s, so it can't be spread here",
							quote(g.defs[m.ref].src.name), want)
					}
					if g.shapes[e].members == 0 {
						continue
					}
					s.members = sadd(s.members, g.shapes[e].members)
					reserved = g.shapes[e].reserved
				default:
					s.members = sadd(s.members, 1)
					if key := g.names.list[m.name].text; m.kind == mField && (key == "_tag" || key == "_args") {
						reserved = key
					}
				}
				if s.reserved == "" {
					s.reserved = reserved
				}
				members[i], members[s.filled] = members[s.filled], members[i]
				s.filled++
			}
			x.entries = sadd(x.entries, s.members)
		}
	}
	return nil
}
