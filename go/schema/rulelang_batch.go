package schema

import (
	"encoding/hex"
	"errors"
	"strconv"
	"strings"
	"unicode/utf8"

	haus "github.com/betalyra/haus-fmt/go"
	"github.com/betalyra/haus-fmt/go/internal/hooks"
)

// The batch format of the rule language's differential runners
// (test-suite/rules/formats.md, Appendix A), run by go/internal/cmd/haus-rule-runner and
// by the conformance tests.

func init() { hooks.RuleBatch = ruleBatch }

// ruleBatch is the output of one batch, k: a rules file and its cases.
func ruleBatch(rules, cases []byte, k string) []string {
	if !utf8.Valid(rules) {
		return []string{k + " load err invalid-utf8"}
	}
	rf, code := loadRuleBatch(string(rules))
	if code != "" {
		return []string{k + " load err " + code}
	}
	out := []string{k + " load ok"}
	i := 0
	for line := range strings.SplitSeq(string(cases), "\n") {
		line = strings.TrimSuffix(line, "\r")
		if strings.TrimSpace(line) == "" {
			continue
		}
		fields := strings.Split(line, " ")
		h := ""
		if len(fields) > 1 {
			h = fields[1]
		}
		out = append(out, k+" "+strconv.Itoa(i)+" "+rf.line(fields[0], h))
		i++
	}
	return out
}

// batchFile is a rules file loaded as a runner loads it.
type batchFile struct {
	l     *loader
	f     *file
	core  *fail // the first error of core §14, for = lines
	rules map[int]*typeRule
}

// loadRuleBatch loads a rules file as a package's schema.haus with
// spec/rules.md, leaving out core §14 (Appendix A, "What a runner leaves
// out"): the code of its first error, or "".
func loadRuleBatch(src string) (bf *batchFile, code string) {
	f, serr := parseText(src)
	if serr != nil {
		c := serr.code
		// A number of the rule language over 1000 characters is
		// number-too-long (§3.2); comments, whitespace and strings are
		// schema-syntax.
		if c != haus.CodeRuleTooLarge && c != haus.CodeInvalidUTF8 && c != haus.CodeNumberTooLong {
			c = haus.CodeSchemaSyntax
		}
		return nil, string(c)
	}
	l := newLoader(&config{steps: stepsToLoad}, nil, nil)
	u := &unit{text: src, file: f, own: map[string]int{}, scope: map[string]defRef{}, std: map[string]string{}}
	l.units = []*unit{u}
	leave := unresolved{out: map[int]bool{}, any: map[int]bool{}}
	for d, def := range f.types {
		if _, twice := u.own[def.name]; twice {
			leave.out[d] = true
			continue
		}
		u.own[def.name] = d
		u.scope[def.name] = defRef{0, d}
	}
	bf = &batchFile{l: l, f: f}
	if err := check(f); err != nil {
		bf.core = &fail{pos: err.pos, code: err.code, msg: err.msg}
	}
	core, end := l.makeLeaving(leave)
	if end != nil {
		return nil, string(end.code)
	}
	if bf.core == nil {
		bf.core = core
	}
	c := newRuleChecker(0, f, unitRules{l, 0, &leave}, l.budget, false)
	if fl := c.run(); fl != nil {
		return nil, string(fl.code)
	}
	for d, r := range c.rules {
		l.template(0, d).lang = r
	}
	if fl := l.sumSteps([]fileRules{{c.certs, c.uses}}); fl != nil {
		return nil, string(fl.code)
	}
	bf.rules = c.rules
	return bf, ""
}

var notAType = hex.EncodeToString([]byte("not a type of these rules"))

// line answers one line of a cases file: TYPE HEX, @TYPE HEX or =TYPE HEX.
func (bf *batchFile) line(typeField, hexField string) string {
	name, mode := typeField, byte(0)
	if name != "" && (name[0] == '@' || name[0] == '=') {
		name, mode = name[1:], name[0]
	}
	b, err := hex.DecodeString(hexField)
	if err != nil || strings.ToLower(hexField) != hexField {
		return "err bad-hex"
	}
	if !utf8.Valid(b) {
		return "err invalid-utf8"
	}
	d := bf.f.typeNamed(name)
	if d < 0 {
		return "no " + notAType
	}
	r := bf.rules[d]
	switch mode {
	case '@':
		if r == nil || r.tag == nil {
			return "ok"
		}
		return verdict(r.tag.test(string(b)))
	case '=':
		return bf.whole(d, b)
	}
	if r == nil {
		return "ok"
	}
	msg, bad, _ := r.check(variantOwned(name, []haus.Value{stringOf(string(b))}), new([]int64))
	return verdict(msg, bad)
}

func verdict(msg string, bad bool) string {
	if bad {
		return "no " + hex.EncodeToString([]byte(msg))
	}
	return "ok"
}

// whole decodes haus text with type d as a schema binding does (Appendix
// A, "Whole values").
func (bf *batchFile) whole(d int, text []byte) string {
	if bf.core != nil {
		return "err " + string(bf.core.code)
	}
	if len(bf.f.types[d].params) > 0 {
		return "err unknown-type"
	}
	inst := bf.l.template(0, d)
	values, err := haus.ParseAll(text)
	if err != nil {
		return "err " + string(codeOf(err))
	}
	if len(values) != 1 {
		return "err not-one-value"
	}
	_, err = Type{t: &typ{kind: kRef, inst: inst}, name: inst.name}.Decode(values[0])
	var e *haus.Error
	switch {
	case err == nil:
		return "ok"
	case !errors.As(err, &e):
		return "err " + string(codeOf(err))
	case e.Code != haus.CodeRuleRejected:
		return "err " + string(e.Code)
	case e.Path == "$" && e.Type == inst.id:
		return "no " + hex.EncodeToString([]byte(e.Message))
	}
	return "at " + e.Path + " " + hex.EncodeToString([]byte(e.Message))
}
