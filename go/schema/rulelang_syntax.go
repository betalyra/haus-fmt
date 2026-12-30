package schema

import (
	"strconv"
	"strings"

	haus "github.com/betalyra/haus-fmt/go"
	"github.com/betalyra/haus-fmt/go/internal/hooks"
)

// The syntax of the rule language (spec/rules.md §3): character sets,
// named patterns and functions at the top level of a schema file, and a
// rule after a type's definition. The parser is the schema file's: these
// methods read with its cursor and blanks. Nesting is read by recursion, at
// most maxRuleNesting levels (§7.6); operator chains are read in loops and
// kept as one node, so no chain costs a level.

// parseValueAt reads one haus value of the text at an offset, for a rule's
// examples (§4.4), and returns where it ends.
var parseValueAt = hooks.ParseValueAt.(func(string, int) (haus.Value, int, error))

// ruleWords are the words of the rule language (§3.1).
var ruleWords = map[string]bool{
	"type": true, "fn": true, "pattern": true, "chars": true, "where": true, "is": true,
	"otherwise": true, "in": true, "by": true, "ok": true, "bad": true, "tag": true,
	"if": true, "then": true, "else": true, "and": true, "or": true, "not": true,
	"div": true, "mod": true, "has": true, "len": true,
}

// builtinSets are the built-in character sets (§5.1).
var builtinSets = map[string]bool{"digit": true, "upper": true, "lower": true, "alpha": true, "alnum": true}

// maxRuleNesting is how deep patterns, expressions and binders nest, in
// levels as written (§7.6): deeper text is rule-too-large.
const maxRuleNesting = 128

// ── the syntax tree ──────────────────────────────────────────

// defKind is the kind of a top-level definition.
type defKind uint8

const (
	defType defKind = iota
	defFn
	defPattern
	defChars
)

// topDef is a definition of a file, in source order: an index into the
// file's types, fns, pats or charsets.
type topDef struct {
	kind defKind
	idx  int
}

// ruleSpec is a type's rule: by, its clauses and its examples (§4).
type ruleSpec struct {
	pos      int
	by       string
	clauses  []*clause
	examples []example
}

// clause is `where Tag(…): conditions`, or a tag clause `where tag is p`.
type clause struct {
	pos    int
	tag    bool
	binder *binder // a case clause
	conds  []*cond // a case clause's conditions
	pat    *pat    // a tag clause's pattern
	other  *string // a tag clause's otherwise
}

// binder is Tag or Tag(sub, …) (§4.2).
type binder struct {
	tag    string
	pos    int
	parens bool
	subs   []*sub
}

// sub is one argument of a binder: _, a name, or a nested binder.
type sub struct {
	pos    int
	skip   bool
	name   string
	nested *binder
}

// cond is a condition: `name is pattern` or an expression, with its message.
type cond struct {
	pos     int
	subject string // `name is pattern`: the name; "" for an expression
	pat     *pat
	expr    *expr
	other   *string // otherwise "…"
}

type example struct {
	ok    bool
	pos   int
	value haus.Value
}

// fnDef is `fn name(params) = body` (§6.4).
type fnDef struct {
	name   string
	pos    int
	params []nameAt
	body   *expr
}

// patDef is `pattern name = body where conds` (§5.3).
type patDef struct {
	name  string
	pos   int
	body  *pat
	conds []*cond
}

// charsDef is `chars name = item | …` (§5.2).
type charsDef struct {
	name  string
	pos   int
	items []citem
}

// citem is an item of a character set: a character, a range, or a set's name.
type citem struct {
	pos     int
	name    string // a set's name
	lo, hi  string // a character, or a range lo..hi
	isRange bool
}

// patKind is the kind of a pattern node.
type patKind uint8

const (
	pLit     patKind = iota // "text"
	pRange                  // "a".."f"
	pName                   // a character set or a named pattern
	pSeq                    // p q …
	pAlt                    // p | q | …
	pOpt                    // p?
	pStar                   // p*
	pCount                  // p*n, p*n..m, p*n..
	pGroup                  // ( p )
	pCapture                // {name: p} or {name: p in lo..hi}
)

type pat struct {
	kind   patKind
	pos    int
	text   string // pLit; pRange: its first end
	hi     string // pRange: its last end
	name   string // pName, pCapture
	kids   []*pat
	n, m   int64    // pCount, saturated: m < 0 for p*n..
	below  bool     // pCount: m is below n, compared before they saturate
	lo, up *expr    // pCapture: the range of an integer capture
	cap    *capInfo // pCapture: what loading knows of it
}

func (p *pat) integer() bool { return p.kind == pCapture && p.lo != nil }

// exprKind is the kind of an expression node.
type exprKind uint8

const (
	eNum     exprKind = iota // a number literal, or a negative literal (neg)
	eStr                     // a string literal
	eName                    // a name
	eParen                   // ( e )
	eNeg                     // -e, a unary minus
	eNot                     // not e
	eSum                     // a + b - c …: kids, ops
	eTerm                    // a * b div k …: kids, ops
	eAnd                     // a and b and …
	eOr                      // a or b or …
	eCmp                     // a op b
	eRange                   // a in lo..hi
	eSet                     // a in { literals }
	eIf                      // if c then a else b
	eLen                     // len(args)
	eHas                     // has(args)
	eDefault                 // name ?? literal
	eCall                    // name(args)
)

type expr struct {
	kind exprKind
	pos  int
	neg  bool   // eNum: a negative literal -n
	num  string // eNum: its digits, with a '.' if it has a fraction, without separators or the minus
	str  string // eStr
	name string // eName, eDefault, eCall
	op   string // eCmp: == != < <= > >=
	ops  []byte // eSum, eTerm: '+' '-' '*' 'd' (div) 'm' (mod), between kids
	kids []*expr
}

// ── names and tokens ─────────────────────────────────────────

// nameProblem says why w can't be a name (§3.1), or "".
func nameProblem(w string) string {
	switch {
	case w == "_":
		return "_ skips an argument and is no name"
	case ruleWords[w]:
		return "it is a word of the rule language"
	case w == "import":
		return "it is a word of schema files"
	case builtinSets[w]:
		return "it is a built-in character set"
	}
	return ""
}

// isPname reports whether w can name a character set or a named pattern.
func isPname(w string) bool {
	return w != "" && (isLower(w[0]) || w[0] == '_') && w != "_" && !ruleWords[w] && w != "import"
}

func (p *parser) at(c byte) bool { return p.pos < len(p.src) && p.src[p.pos] == c }

func (p *parser) atStr(s string) bool { return strings.HasPrefix(p.src[p.pos:], s) }

func (p *parser) ruleError(pos int, format string, args ...any) *synErr {
	return failAt(pos, haus.CodeSchemaSyntax, format, args...)
}

// enterRule starts a level of nesting as written (§7.6).
func (p *parser) enterRule(pos int) *synErr {
	p.rdepth++
	if p.rdepth > maxRuleNesting {
		return failAt(pos, haus.CodeRuleTooLarge, "nested deeper than %d levels", maxRuleNesting)
	}
	return nil
}

func (p *parser) leaveRule() { p.rdepth-- }

// ruleName reads a name, without the blanks after it, and notes where it is
// used as a capture, parameter or binder name (use), for the check that
// no definition of the file has its name.
func (p *parser) ruleName(what string, use bool) (name string, pos int, err *synErr) {
	pos = p.pos
	if p.pos >= len(p.src) || !isLower(p.src[p.pos]) && p.src[p.pos] != '_' {
		return "", pos, p.expected(what)
	}
	w := p.peekWord()
	if why := nameProblem(w); why != "" {
		return "", pos, p.ruleError(pos, "%s can't be %s: %s", quote(w), what, why)
	}
	p.pos += len(w)
	if use {
		p.uses = append(p.uses, nameAt{w, pos})
	}
	return w, pos, nil
}

// ruleNat reads a number of the rule language without a fraction (§3.2, nat),
// without the blanks after it, and gives its digits.
func (p *parser) ruleNat() (string, *synErr) {
	start := p.pos
	digits, err := p.ruleNum()
	if err != nil {
		return "", err
	}
	if strings.IndexByte(digits, '.') >= 0 {
		return "", p.ruleError(start, "a count has no fraction")
	}
	return digits, nil
}

// ruleNum reads a number literal without its minus (§3.2, decnum), without
// the blanks after it: its digits, without separators.
func (p *parser) ruleNum() (string, *synErr) {
	s := p.src
	start := p.pos
	if !p.atDigit() {
		return "", p.expected("a number")
	}
	// At most 1000 characters, _ and . counted, as a number literal of the core (§3.2).
	end := start
	for end < len(s) && (isDigit(s[end]) || s[end] == '_' || s[end] == '.' && end+1 < len(s) && isDigit(s[end+1])) {
		end++
	}
	if end-start > maxRuleNumber {
		return "", failAt(start, haus.CodeNumberTooLong, "a number of more than %d characters", maxRuleNumber)
	}
	// digits is where the digits end that go on at i, with single _ between them.
	digits := func(i int) int {
		for i < len(s) && (isDigit(s[i]) || s[i] == '_' && i+1 < len(s) && isDigit(s[i+1])) {
			i++
		}
		return i
	}
	i := start + 1
	if s[start] != '0' {
		i = digits(i)
	}
	if i+1 < len(s) && s[i] == '.' && isDigit(s[i+1]) {
		i = digits(i + 2)
	}
	switch {
	case i < len(s) && (isDigit(s[i]) || s[i] == '_'):
		return "", p.ruleError(i, "a number is 0, or digits that don't start with 0, with single _ between digits")
	case i < len(s) && s[i] == '.' && !strings.HasPrefix(s[i:], ".."):
		return "", p.ruleError(i, "a '.' in a number stands between two digits")
	case i < len(s) && isWord(s[i]):
		return "", p.ruleError(i, "a number and the word after it are written apart")
	}
	p.pos = i
	return strings.ReplaceAll(s[start:i], "_", ""), nil
}

// maxRuleNumber is the most characters of a number of the rule language,
// its _ and . counted (§3.2).
const maxRuleNumber = 1000

func (p *parser) atDigit() bool { return p.pos < len(p.src) && isDigit(p.src[p.pos]) }

// saturated is the value of decimal digits, at most satMax.
func saturated(digits string) int64 {
	v, err := strconv.ParseInt(digits, 10, 64)
	if err != nil || v > satMax {
		return satMax
	}
	return v
}

// ruleString reads a basic string (§3.2), without the blanks after it: it
// ends at its first unescaped quote, so `"""` is "" followed by a quote.
func (p *parser) ruleString() (string, *synErr) {
	s := p.src
	start := p.pos
	if !p.at('"') {
		return "", p.expected("a string")
	}
	i := start + 1
	for i < len(s) && s[i] != '"' && s[i] != '\n' {
		if s[i] == '\\' {
			i++
		}
		i++
	}
	v, err := haus.Parse([]byte(s[start:min(i+1, len(s))]))
	if err != nil {
		return "", p.dataError(err, start, "in a string")
	}
	str, _ := v.(haus.String)
	p.pos = i + 1
	return str.String(), nil
}

// wordIs reports whether the word w is next, and reads it and the blanks
// after it.
func (p *parser) wordIs(w string) (bool, *synErr) {
	if p.peekWord() != w {
		return false, nil
	}
	p.pos += len(w)
	return true, p.ws()
}

func (p *parser) needWord(w string) *synErr {
	ok, err := p.wordIs(w)
	if err == nil && !ok {
		return p.expected("'" + w + "'")
	}
	return err
}

// ── definitions ──────────────────────────────────────────────

// fnDef reads `fn name(params) = body`.
func (p *parser) fnDef() (*fnDef, *synErr) {
	if err := p.needWord("fn"); err != nil {
		return nil, err
	}
	d := &fnDef{}
	var err *synErr
	if d.name, d.pos, err = p.ruleName("a function's name", false); err != nil {
		return nil, err
	}
	if err := p.ws(); err != nil {
		return nil, err
	}
	if err := p.need("("); err != nil {
		return nil, err
	}
	if !p.at(')') {
		for {
			name, pos, err := p.ruleName("a parameter's name", true)
			if err != nil {
				return nil, err
			}
			d.params = append(d.params, nameAt{name, pos})
			if err := p.ws(); err != nil {
				return nil, err
			}
			ok, err := p.sym(",")
			if err != nil {
				return nil, err
			}
			if !ok {
				break
			}
		}
	}
	if err := p.need(")"); err != nil {
		return nil, err
	}
	if err := p.need("="); err != nil {
		return nil, err
	}
	d.body, err = p.expr()
	return d, err
}

// patDef reads `pattern name = body [where conds]`.
func (p *parser) patDef() (*patDef, *synErr) {
	if err := p.needWord("pattern"); err != nil {
		return nil, err
	}
	d := &patDef{}
	var err *synErr
	if d.name, d.pos, err = p.ruleName("a pattern's name", false); err != nil {
		return nil, err
	}
	if err := p.ws(); err != nil {
		return nil, err
	}
	if err := p.need("="); err != nil {
		return nil, err
	}
	if d.body, err = p.pattern(); err != nil {
		return nil, err
	}
	ok, err := p.wordIs("where")
	if err != nil || !ok {
		return d, err
	}
	d.conds, err = p.conds(func() bool {
		switch p.peekWord() {
		case "type", "fn", "pattern", "chars", "import":
			return true
		}
		return p.pos >= len(p.src) || p.at('@')
	})
	return d, err
}

// charsDef reads `chars name = item | …`.
func (p *parser) charsDef() (*charsDef, *synErr) {
	if err := p.needWord("chars"); err != nil {
		return nil, err
	}
	d := &charsDef{}
	var err *synErr
	if d.name, d.pos, err = p.ruleName("a character set's name", false); err != nil {
		return nil, err
	}
	if err := p.ws(); err != nil {
		return nil, err
	}
	if err := p.need("="); err != nil {
		return nil, err
	}
	for {
		it := citem{pos: p.pos}
		switch {
		case p.at('"'):
			if it.lo, err = p.ruleString(); err != nil {
				return nil, err
			}
			if p.atStr("..") {
				p.pos += 2
				if !p.at('"') {
					return nil, p.ruleError(p.pos, `a range of characters is written "a".."f", with nothing between`)
				}
				if it.hi, err = p.ruleString(); err != nil {
					return nil, err
				}
				it.isRange = true
			}
		case p.pos < len(p.src) && (isLower(p.src[p.pos]) || p.src[p.pos] == '_') && isPname(p.peekWord()):
			it.name = p.peekWord()
			p.pos += len(it.name)
		default:
			return nil, p.expected("a character, a range of characters or a character set")
		}
		d.items = append(d.items, it)
		if err := p.ws(); err != nil {
			return nil, err
		}
		if !p.at('|') {
			return d, nil
		}
		p.pos++
		if err := p.ws(); err != nil {
			return nil, err
		}
	}
}

// ruleSpec reads a type's rule, from `by` (§3.3, rule).
func (p *parser) ruleSpec() (*ruleSpec, *synErr) {
	r := &ruleSpec{pos: p.pos}
	if err := p.needWord("by"); err != nil {
		return nil, err
	}
	var err *synErr
	if r.by, err = p.ruleString(); err != nil {
		return nil, err
	}
	if err := p.ws(); err != nil {
		return nil, err
	}
	for p.peekWord() == "where" {
		c, err := p.clause()
		if err != nil {
			return nil, err
		}
		r.clauses = append(r.clauses, c)
	}
	for {
		w := p.peekWord()
		if w != "ok" && w != "bad" {
			break
		}
		ex := example{ok: w == "ok", pos: p.pos}
		p.pos += len(w)
		if err := p.ws(); err != nil {
			return nil, err
		}
		if ex.value, err = p.exampleValue(); err != nil {
			return nil, err
		}
		r.examples = append(r.examples, ex)
		// `ok A, B`: each value one example, no comma after the last (§3.3, §4.4).
		for p.pos < len(p.src) && p.src[p.pos] == ',' {
			p.pos++
			if err := p.ws(); err != nil {
				return nil, err
			}
			if w := p.peekWord(); p.pos == len(p.src) || p.src[p.pos] == ',' || p.src[p.pos] == '@' || ruleWords[w] || w == "import" {
				return nil, p.expected("an example value after the comma (no comma after an example's last value)")
			}
			next := example{ok: ex.ok, pos: p.pos}
			if next.value, err = p.exampleValue(); err != nil {
				return nil, err
			}
			r.examples = append(r.examples, next)
		}
	}
	if len(r.examples) == 0 {
		return nil, p.expected("a clause (where …) or an example (ok …, bad …)")
	}
	return r, nil
}

// exampleValue reads an example's value with the data parser, within the
// default limits (§3.3).
func (p *parser) exampleValue() (haus.Value, *synErr) {
	start := p.pos
	v, end, err := parseValueAt(p.src, start)
	if err != nil {
		e := p.dataError(err, 0, "in an example")
		if !textCodes[e.code] {
			e.code = haus.CodeSchemaSyntax
		}
		e.pos = max(e.pos, start)
		return nil, e
	}
	p.pos = end
	return v, p.ws()
}

// textCodes are the codes that a mistake in an example keeps (§8.1): those of
// comments, whitespace and strings, and of the default limits. Any other
// error of an example's value is schema-syntax.
var textCodes = map[haus.ErrorCode]bool{
	haus.CodeStraySlash: true, haus.CodeUnterminatedComment: true, haus.CodeLoneCarriageReturn: true,
	haus.CodeControlCharacter: true, haus.CodeBidiControl: true,
	haus.CodeUnterminatedString: true, haus.CodeStringLineBreak: true,
	haus.CodeInvalidEscape: true, haus.CodeInvalidUnicodeEscape: true,
	haus.CodeBlockStringOpening: true, haus.CodeBlockStringClosing: true, haus.CodeBlockStringIndent: true,
	haus.CodeUnterminatedBlockString: true,
	haus.CodeNumberTooLong:           true, haus.CodeExponentTooLarge: true, haus.CodeNestingTooDeep: true,
	haus.CodeInvalidUTF8: true,
}

// clause reads `where …`.
func (p *parser) clause() (*clause, *synErr) {
	c := &clause{pos: p.pos}
	if err := p.needWord("where"); err != nil {
		return nil, err
	}
	if p.peekWord() == "tag" {
		c.tag = true
		p.pos += 3
		if err := p.ws(); err != nil {
			return nil, err
		}
		if err := p.needWord("is"); err != nil {
			return nil, err
		}
		var err *synErr
		if c.pat, err = p.pattern(); err != nil {
			return nil, err
		}
		c.other, err = p.otherwise()
		return c, err
	}
	var err *synErr
	if c.binder, err = p.binder(); err != nil {
		return nil, err
	}
	if err := p.need(":"); err != nil {
		return nil, err
	}
	c.conds, err = p.conds(func() bool {
		w := p.peekWord()
		return w == "where" || w == "ok" || w == "bad"
	})
	return c, err
}

// binder reads Tag or Tag(sub, …), and the blanks after it.
func (p *parser) binder() (*binder, *synErr) {
	b := &binder{pos: p.pos}
	var err *synErr
	if b.tag, _, err = p.upper("a tag"); err != nil {
		return nil, err
	}
	if !p.at('(') {
		return b, nil
	}
	b.parens = true
	p.pos++
	if err := p.ws(); err != nil {
		return nil, err
	}
	for {
		s := &sub{pos: p.pos}
		switch {
		case p.peekWord() == "_":
			s.skip = true
			p.pos++
			if err := p.ws(); err != nil {
				return nil, err
			}
		case p.pos < len(p.src) && isUpper(p.src[p.pos]):
			if err := p.enterRule(p.pos); err != nil {
				return nil, err
			}
			if s.nested, err = p.binder(); err != nil {
				return nil, err
			}
			p.leaveRule()
		default:
			if s.name, _, err = p.ruleName("a name, _ or a binder", true); err != nil {
				return nil, err
			}
			if err := p.ws(); err != nil {
				return nil, err
			}
		}
		b.subs = append(b.subs, s)
		ok, err := p.sym(",")
		if err != nil {
			return nil, err
		}
		if !ok {
			break
		}
	}
	return b, p.need(")")
}

// conds reads conditions separated by commas, with an optional comma after
// the last, which end must recognise (§3.3).
func (p *parser) conds(end func() bool) ([]*cond, *synErr) {
	var out []*cond
	for {
		c, err := p.cond()
		if err != nil {
			return nil, err
		}
		out = append(out, c)
		ok, err := p.sym(",")
		if err != nil {
			return nil, err
		}
		if !ok || end() {
			return out, nil
		}
	}
}

// cond reads `name is pattern` or an expression, and its otherwise.
func (p *parser) cond() (*cond, *synErr) {
	c := &cond{pos: p.pos}
	var err *synErr
	if p.pos < len(p.src) && (isLower(p.src[p.pos]) || p.src[p.pos] == '_') && nameProblem(p.peekWord()) == "" {
		save := p.pos
		w := p.peekWord()
		p.pos += len(w)
		if err := p.ws(); err != nil {
			return nil, err
		}
		if p.peekWord() == "is" {
			c.subject = w
			p.pos += 2
			if err := p.ws(); err != nil {
				return nil, err
			}
			if c.pat, err = p.pattern(); err != nil {
				return nil, err
			}
			c.other, err = p.otherwise()
			return c, err
		}
		p.pos = save
	}
	if c.expr, err = p.expr(); err != nil {
		return nil, err
	}
	c.other, err = p.otherwise()
	return c, err
}

// otherwise reads `otherwise "message"`, if it is next.
func (p *parser) otherwise() (*string, *synErr) {
	ok, err := p.wordIs("otherwise")
	if err != nil || !ok {
		return nil, err
	}
	s, err := p.ruleString()
	if err != nil {
		return nil, err
	}
	return &s, p.ws()
}

// ── patterns ─────────────────────────────────────────────────

// pattern reads a pattern and the blanks after it (§3.3, pattern).
func (p *parser) pattern() (*pat, *synErr) {
	start := p.pos
	first, err := p.patSeq()
	if err != nil {
		return nil, err
	}
	if !p.at('|') {
		return first, nil
	}
	alt := &pat{kind: pAlt, pos: start, kids: []*pat{first}}
	for p.at('|') {
		p.pos++
		if err := p.ws(); err != nil {
			return nil, err
		}
		q, err := p.patSeq()
		if err != nil {
			return nil, err
		}
		alt.kids = append(alt.kids, q)
	}
	return alt, nil
}

// startsPart reports whether a part of a pattern starts at p.pos: a string,
// (, {, or a character set's or named pattern's name.
func (p *parser) startsPart() bool {
	if p.pos >= len(p.src) {
		return false
	}
	switch c := p.src[p.pos]; {
	case c == '"' || c == '(' || c == '{':
		return true
	case isLower(c) || c == '_':
		return isPname(p.peekWord())
	}
	return false
}

func (p *parser) patSeq() (*pat, *synErr) {
	start := p.pos
	first, err := p.patRep()
	if err != nil {
		return nil, err
	}
	if !p.startsPart() {
		return first, nil
	}
	seq := &pat{kind: pSeq, pos: start, kids: []*pat{first}}
	for p.startsPart() {
		if p.pos == p.partEnd {
			return nil, p.ruleError(p.pos, "a blank stands between two parts of a pattern: \"a\" \"b\"")
		}
		q, err := p.patRep()
		if err != nil {
			return nil, err
		}
		seq.kids = append(seq.kids, q)
	}
	return seq, nil
}

// patRep reads a part with its suffix, which follows it directly, and the
// blanks after them.
func (p *parser) patRep() (*pat, *synErr) {
	start := p.pos
	prim, err := p.patPrim()
	if err != nil {
		return nil, err
	}
	switch {
	case p.at('?'):
		p.pos++
		prim = &pat{kind: pOpt, pos: start, kids: []*pat{prim}}
	case p.at('*'):
		p.pos++
		if !p.atDigit() {
			prim = &pat{kind: pStar, pos: start, kids: []*pat{prim}}
			break
		}
		first, err := p.ruleNat()
		if err != nil {
			return nil, err
		}
		n := saturated(first)
		c := &pat{kind: pCount, pos: start, kids: []*pat{prim}, n: n, m: n}
		if p.atStr("..") {
			p.pos += 2
			c.m = -1
			if p.atDigit() {
				last, err := p.ruleNat()
				if err != nil {
					return nil, err
				}
				// Neither has a leading zero.
				c.m = saturated(last)
				c.below = len(last) < len(first) || len(last) == len(first) && last < first
			}
		}
		prim = c
	}
	p.partEnd = p.pos
	return prim, p.ws()
}

// patPrim reads a part without its suffix and the blanks after it.
func (p *parser) patPrim() (*pat, *synErr) {
	start := p.pos
	switch {
	case p.at('"'):
		text, err := p.ruleString()
		if err != nil {
			return nil, err
		}
		if !p.atStr("..") {
			return &pat{kind: pLit, pos: start, text: text}, nil
		}
		p.pos += 2
		if !p.at('"') {
			return nil, p.ruleError(p.pos, `a range of characters is written "a".."f", with nothing between`)
		}
		hi, err := p.ruleString()
		if err != nil {
			return nil, err
		}
		return &pat{kind: pRange, pos: start, text: text, hi: hi}, nil
	case p.at('('):
		if err := p.enterRule(start); err != nil {
			return nil, err
		}
		defer p.leaveRule()
		p.pos++
		if err := p.ws(); err != nil {
			return nil, err
		}
		inner, err := p.pattern()
		if err != nil {
			return nil, err
		}
		if !p.at(')') {
			return nil, p.expected("')' or a part of a pattern")
		}
		p.pos++
		return &pat{kind: pGroup, pos: start, kids: []*pat{inner}}, nil
	case p.at('{'):
		if err := p.enterRule(start); err != nil {
			return nil, err
		}
		defer p.leaveRule()
		p.pos++
		if err := p.ws(); err != nil {
			return nil, err
		}
		c := &pat{kind: pCapture, pos: start}
		var err *synErr
		if c.name, _, err = p.ruleName("a capture's name", true); err != nil {
			return nil, err
		}
		if err := p.ws(); err != nil {
			return nil, err
		}
		if err := p.need(":"); err != nil {
			return nil, err
		}
		inner, err := p.pattern()
		if err != nil {
			return nil, err
		}
		c.kids = []*pat{inner}
		if ok, err := p.wordIs("in"); err != nil {
			return nil, err
		} else if ok {
			if c.lo, err = p.sum(); err != nil {
				return nil, err
			}
			if err := p.need(".."); err != nil {
				return nil, err
			}
			if c.up, err = p.sum(); err != nil {
				return nil, err
			}
		}
		if !p.at('}') {
			return nil, p.expected("'}' or a part of a pattern")
		}
		p.pos++
		return c, nil
	case p.startsPart():
		w := p.peekWord()
		p.pos += len(w)
		return &pat{kind: pName, pos: start, name: w}, nil
	}
	return nil, p.expected("a pattern")
}

// ── expressions ──────────────────────────────────────────────

// expr reads an expression and the blanks after it (§3.3, expr).
func (p *parser) expr() (*expr, *synErr) {
	start := p.pos
	if p.peekWord() != "if" {
		return p.chain(eOr, "or", p.conj)
	}
	if err := p.enterRule(start); err != nil {
		return nil, err
	}
	defer p.leaveRule()
	p.pos += 2
	if err := p.ws(); err != nil {
		return nil, err
	}
	e := &expr{kind: eIf, pos: start}
	for i, w := range []string{"then", "else", ""} {
		x, err := p.expr()
		if err != nil {
			return nil, err
		}
		e.kids = append(e.kids, x)
		if i < 2 {
			if err := p.needWord(w); err != nil {
				return nil, err
			}
		}
	}
	return e, nil
}

// chain reads operands separated by the word w, as one node of kind k.
func (p *parser) chain(k exprKind, w string, operand func() (*expr, *synErr)) (*expr, *synErr) {
	start := p.pos
	first, err := operand()
	if err != nil || p.peekWord() != w {
		return first, err
	}
	e := &expr{kind: k, pos: start, kids: []*expr{first}}
	for p.peekWord() == w {
		p.pos += len(w)
		if err := p.ws(); err != nil {
			return nil, err
		}
		x, err := operand()
		if err != nil {
			return nil, err
		}
		e.kids = append(e.kids, x)
	}
	return e, nil
}

func (p *parser) conj() (*expr, *synErr) { return p.chain(eAnd, "and", p.neg) }

func (p *parser) neg() (*expr, *synErr) {
	start := p.pos
	if p.peekWord() != "not" {
		return p.cmp()
	}
	if err := p.enterRule(start); err != nil {
		return nil, err
	}
	defer p.leaveRule()
	p.pos += 3
	if err := p.ws(); err != nil {
		return nil, err
	}
	x, err := p.neg()
	if err != nil {
		return nil, err
	}
	return &expr{kind: eNot, pos: start, kids: []*expr{x}}, nil
}

// cmpOp returns the comparison operator at p.pos, or "".
func (p *parser) cmpOp() string {
	for _, op := range []string{"==", "!=", "<=", ">=", "<", ">"} {
		if p.atStr(op) {
			return op
		}
	}
	return ""
}

func (p *parser) cmp() (*expr, *synErr) {
	start := p.pos
	a, err := p.sum()
	if err != nil {
		return nil, err
	}
	var e *expr
	if op := p.cmpOp(); op != "" {
		p.pos += len(op)
		if err := p.ws(); err != nil {
			return nil, err
		}
		b, err := p.sum()
		if err != nil {
			return nil, err
		}
		e = &expr{kind: eCmp, pos: start, op: op, kids: []*expr{a, b}}
	} else if p.peekWord() == "in" {
		p.pos += 2
		if err := p.ws(); err != nil {
			return nil, err
		}
		if p.at('{') {
			if e, err = p.set(start, a); err != nil {
				return nil, err
			}
		} else {
			lo, err := p.sum()
			if err != nil {
				return nil, err
			}
			if err := p.need(".."); err != nil {
				return nil, err
			}
			hi, err := p.sum()
			if err != nil {
				return nil, err
			}
			e = &expr{kind: eRange, pos: start, kids: []*expr{a, lo, hi}}
		}
	} else {
		return a, nil
	}
	if p.cmpOp() != "" || p.peekWord() == "in" {
		return nil, p.ruleError(p.pos, "comparisons don't chain: write a < b and b < c")
	}
	return e, nil
}

// set reads `{ literal, … }` after `a in`.
func (p *parser) set(start int, a *expr) (*expr, *synErr) {
	e := &expr{kind: eSet, pos: start, kids: []*expr{a}}
	p.pos++
	if err := p.ws(); err != nil {
		return nil, err
	}
	for {
		l, err := p.literal()
		if err != nil {
			return nil, err
		}
		e.kids = append(e.kids, l)
		ok, err := p.sym(",")
		if err != nil {
			return nil, err
		}
		if !ok {
			break
		}
	}
	return e, p.need("}")
}

// literal reads `-n`, `n` or a string, and the blanks after it: no blank
// after the minus (§6.2).
func (p *parser) literal() (*expr, *synErr) {
	start := p.pos
	switch {
	case p.at('"'):
		s, err := p.ruleString()
		if err != nil {
			return nil, err
		}
		return &expr{kind: eStr, pos: start, str: s}, p.ws()
	case p.at('-') && p.pos+1 < len(p.src) && isDigit(p.src[p.pos+1]), p.atDigit():
		neg := p.at('-')
		if neg {
			p.pos++
		}
		digits, err := p.ruleNum()
		if err != nil {
			return nil, err
		}
		return &expr{kind: eNum, pos: start, neg: neg, num: digits}, p.ws()
	}
	return nil, p.expected("a number or a string")
}

func (p *parser) sum() (*expr, *synErr) {
	return p.ops(eSum, p.term, func() (byte, int) {
		if p.at('+') || p.at('-') {
			return p.src[p.pos], 1
		}
		return 0, 0
	})
}

func (p *parser) term() (*expr, *synErr) {
	return p.ops(eTerm, p.unary, func() (byte, int) {
		switch {
		case p.at('*'):
			return '*', 1
		case p.peekWord() == "div":
			return 'd', 3
		case p.peekWord() == "mod":
			return 'm', 3
		}
		return 0, 0
	})
}

// ops reads operands separated by binary operators, as one node of kind k.
func (p *parser) ops(k exprKind, operand func() (*expr, *synErr), op func() (byte, int)) (*expr, *synErr) {
	start := p.pos
	first, err := operand()
	if err != nil {
		return nil, err
	}
	o, n := op()
	if n == 0 {
		return first, nil
	}
	e := &expr{kind: k, pos: start, kids: []*expr{first}}
	for n > 0 {
		p.pos += n
		if err := p.ws(); err != nil {
			return nil, err
		}
		x, err := operand()
		if err != nil {
			return nil, err
		}
		e.ops = append(e.ops, o)
		e.kids = append(e.kids, x)
		o, n = op()
	}
	return e, nil
}

func (p *parser) unary() (*expr, *synErr) {
	start := p.pos
	switch {
	case p.at('-'):
		p.pos++
		if err := p.ws(); err != nil {
			return nil, err
		}
		if p.atDigit() {
			digits, err := p.ruleNum()
			if err != nil {
				return nil, err
			}
			return &expr{kind: eNum, pos: start, neg: true, num: digits}, p.ws()
		}
		if err := p.enterRule(start); err != nil {
			return nil, err
		}
		defer p.leaveRule()
		x, err := p.unary()
		if err != nil {
			return nil, err
		}
		return &expr{kind: eNeg, pos: start, kids: []*expr{x}}, nil
	case p.atDigit():
		digits, err := p.ruleNum()
		if err != nil {
			return nil, err
		}
		return &expr{kind: eNum, pos: start, num: digits}, p.ws()
	case p.at('"'):
		s, err := p.ruleString()
		if err != nil {
			return nil, err
		}
		return &expr{kind: eStr, pos: start, str: s}, p.ws()
	case p.at('('):
		if err := p.enterRule(start); err != nil {
			return nil, err
		}
		defer p.leaveRule()
		p.pos++
		if err := p.ws(); err != nil {
			return nil, err
		}
		x, err := p.expr()
		if err != nil {
			return nil, err
		}
		return &expr{kind: eParen, pos: start, kids: []*expr{x}}, p.need(")")
	}
	switch w := p.peekWord(); {
	case w == "len" || w == "has":
		p.pos += len(w)
		if err := p.ws(); err != nil {
			return nil, err
		}
		if !p.at('(') {
			return nil, p.ruleError(p.pos, "%s stands only as a call: %s(x)", w, w)
		}
		k := eLen
		if w == "has" {
			k = eHas
		}
		return p.call(&expr{kind: k, pos: start, name: w})
	case p.pos < len(p.src) && (isLower(p.src[p.pos]) || p.src[p.pos] == '_'):
		name, _, err := p.ruleName("a name", false)
		if err != nil {
			return nil, err
		}
		if err := p.ws(); err != nil {
			return nil, err
		}
		switch {
		case p.at('('):
			return p.call(&expr{kind: eCall, pos: start, name: name})
		case p.atStr("??"):
			p.pos += 2
			if err := p.ws(); err != nil {
				return nil, err
			}
			l, err := p.literal()
			if err != nil {
				return nil, err
			}
			return &expr{kind: eDefault, pos: start, name: name, kids: []*expr{l}}, nil
		}
		return &expr{kind: eName, pos: start, name: name}, nil
	}
	return nil, p.expected("an expression")
}

// call reads the arguments of e, (args), and the blanks after them.
func (p *parser) call(e *expr) (*expr, *synErr) {
	if err := p.enterRule(p.pos); err != nil {
		return nil, err
	}
	defer p.leaveRule()
	p.pos++
	if err := p.ws(); err != nil {
		return nil, err
	}
	if !p.at(')') {
		for {
			x, err := p.expr()
			if err != nil {
				return nil, err
			}
			e.kids = append(e.kids, x)
			ok, err := p.sym(",")
			if err != nil {
				return nil, err
			}
			if !ok {
				break
			}
		}
	}
	return e, p.need(")")
}
