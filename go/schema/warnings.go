package schema

import (
	"cmp"
	"slices"
	"strings"
	"unicode/utf8"

	haus "github.com/betalyra/haus-fmt/go"
)

// MaxWarnings is the most warnings a schema gives, all its files together
// (spec §14).
const MaxWarnings = 200

// notice is a warning about a schema file, at an offset of it.
type notice struct {
	unit, pos int
	code      haus.ErrorCode
	msg       string
}

func (a *notice) compare(b *notice) int {
	if c := cmp.Compare(a.unit, b.unit); c != 0 {
		return c
	}
	return cmp.Compare(a.pos, b.pos)
}

// notices are the warnings about a schema's files: the first MaxWarnings, by
// file and place. One past them is only counted, and nothing is made for it.
type notices struct {
	kept  []notice // sorted
	found int
}

func (n *notices) add(unit, pos int, code haus.ErrorCode, msg func() string) {
	n.found++
	w := notice{unit: unit, pos: pos, code: code}
	at, same := slices.BinarySearchFunc(n.kept, w, func(a, b notice) int { return a.compare(&b) })
	for same && at < len(n.kept) && n.kept[at].compare(&w) == 0 {
		at++
	}
	if at == MaxWarnings {
		return
	}
	w.msg = msg()
	if len(n.kept) == MaxWarnings {
		n.kept = n.kept[:MaxWarnings-1]
	}
	n.kept = slices.Insert(n.kept, at, w)
}

// of is the warnings about a file, with their places.
func (n *notices) of(unit int, text string) []*haus.Error {
	var out []*haus.Error
	p := placer{text: text, line: 1, col: 1}
	for _, w := range n.kept {
		if w.unit == unit {
			line, col := p.at(w.pos)
			out = append(out, &haus.Error{Code: w.code, Message: w.msg, Line: line, Column: col})
		}
	}
	return out
}

// placer gives the lines and columns of offsets that don't go back, reading
// the text once.
type placer struct {
	text      string
	pos       int
	line, col int
}

func (p *placer) at(pos int) (line, col int) {
	passed := p.text[p.pos:pos]
	if n := strings.Count(passed, "\n"); n > 0 {
		p.line += n
		p.col = 1
		passed = passed[strings.LastIndexByte(passed, '\n')+1:]
	}
	p.col += utf8.RuneCountInString(passed)
	p.pos = pos
	return p.line, p.col
}

// notes finds what to point out in the files once their types are made (spec
// §14, §16.3): a standard module's files are haus's own.
func (g *graph) notes(insts []*instance, defOf []int32) *fail {
	for u, unit := range g.units {
		if !unit.isStd {
			for _, a := range unit.file.unknown {
				g.notices.add(u, a.pos, haus.CodeUnknownAttribute, func() string {
					return "unknown attribute @" + quote(a.name) + ": this version of haus ignores it"
				})
			}
		}
	}
	warn := func(d int32, pos int, code haus.ErrorCode, msg func() string) {
		if x := &g.defs[d]; !x.standard {
			g.notices.add(x.unit, pos, code, msg)
		}
	}
	for n := range g.nodes {
		x := &g.nodes[n]
		if f := g.step(x.def, 1+int(x.last-x.first)); f != nil {
			return f
		}
		for _, m := range g.membersOf(x) {
			switch {
			case m.kind == mSpread:
				// A type with a rule, also through an alias of it.
				if head := g.nodes[g.ends[g.defs[m.ref].root].node].def; g.defs[head].src.rule != nil {
					warn(x.def, m.pos, haus.CodeSpreadDropsRule, func() string {
						return "the rule of " + quote(g.defs[head].src.name) + " doesn't apply to the tags copied here: " +
							"to keep it, use the type in a payload"
					})
				}
			case m.kind == mCase && len(m.args) == 1 && g.isRecord(m.args[0]):
				if field := g.shapes[g.ends[m.args[0]].node].reserved; field != "" {
					warn(x.def, m.pos, haus.CodeNoJSONForm, func() string {
						return quote(g.names.list[m.name].text) + " has a field named " + field + ", so it has no schema-based JSON form"
					})
				}
			}
		}
	}
	empty, f := uninhabited(g, insts, defOf)
	for _, d := range empty {
		warn(d, g.defs[d].src.pos, haus.CodeUninhabitedType, func() string {
			return "no finite value has the type " + quote(g.defs[d].src.name) + ": each holds another one of it"
		})
	}
	return f
}
