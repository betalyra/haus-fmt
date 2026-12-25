package schema

import (
	"bytes"
	"fmt"
	"strings"
	"unicode/utf8"

	haus "github.com/betalyra/haus-fmt/go"
)

// Checking data against a schema, for tools such as haus check and editors:
// every problem of a data file, not only the first, with its place in the
// text, and hints that aren't errors: fields and tags an open type doesn't
// list (with a "did you mean"), and deprecated fields and tags the data
// uses (spec §14). A problem inside a Secret is one error at the secret,
// with its type only, and nothing inside a secret is shown (spec §15).
//
// The rules are those of decoding (§15), with the same codes and messages
// for the same mistakes; the work is bounded as decoding's is.

// MaxIssues is the most errors a check reports, for the whole file (a
// stream's every item together); hints don't count (spec §14, "Every
// error"). A check that finds more stops, and says so ([CheckResult]).
const MaxIssues = 200

// MaxHints is the most hints a check reports, for the whole file, counted
// apart from errors (spec §14, schema.check.hints-cap): the others are
// counted ([CheckResult.HintsLeftOut]), not reported, and never stop the
// check.
const MaxHints = 200

// Severity says how bad an [Issue] is.
type Severity uint8

const (
	// SeverityError is data that doesn't fit the schema.
	SeverityError Severity = iota
	// SeverityHint is allowed but maybe not meant: a field or tag an open
	// type doesn't list (a typo?), or a deprecated one.
	SeverityHint
)

// String returns "error" or "hint".
func (s Severity) String() string {
	if s == SeverityHint {
		return "hint"
	}
	return "error"
}

// Issue is a problem with data, or a hint about it.
type Issue struct {
	Severity Severity
	// Code is the mistake (spec §17): missing-field, or for a hint
	// unlisted-field, unlisted-tag or deprecated.
	Code haus.ErrorCode
	// Message is for people, without the place.
	Message string
	// Path is the place in the value (spec §15): $.items[2].price, or
	// $[3].price for the fourth value of a stream.
	Path string
	// Line and Column are where the issue starts in the data text (spec
	// §8), when checked from text; 0 otherwise.
	Line, Column int
	// Offset and End are the byte offsets of what the issue is about in
	// the text, End exclusive, when checked from text.
	Offset, End int
	// Fix is a concrete fix for this case, better than the catalogue's for
	// the code, or "".
	Fix string
	// Type is, for rule-rejected, the id of the type whose rule rejected
	// the value, as in [haus.Error]; "" for every other code. A check runs
	// no codecs.
	Type string
}

// Err returns the issue as an *haus.Error, whose JSON form is that of spec
// §17.
func (i Issue) Err() *haus.Error {
	return &haus.Error{Code: i.Code, Message: i.Message, Path: i.Path, Line: i.Line, Column: i.Column, Hint: i.Fix,
		Type: i.Type}
}

// String returns "line:column: path: message [code]", leaving out the parts
// it doesn't have.
func (i Issue) String() string { return i.Err().Error() }

// MarshalJSON writes the JSON form of spec §17.
func (i Issue) MarshalJSON() ([]byte, error) { return i.Err().MarshalJSON() }

// Check returns every problem of values, a file's top-level values, as the
// type name: a Stream definition checks each value, any other type expects
// exactly one. Errors and hints, without positions, at most [MaxIssues].
func (s *Schema) Check(name string, values []haus.Value) []Issue {
	return s.CheckValues(name, values, CheckOptions{}).Issues
}

// CheckText returns every problem of the data file text as the type name,
// with positions: its syntax error, or what [Schema.Check] finds.
func (s *Schema) CheckText(name string, text []byte) []Issue {
	return s.CheckTextWith(name, text, haus.Limits{})
}

// CheckTextWith is [Schema.CheckText], parsing and checking with limits.
func (s *Schema) CheckTextWith(name string, text []byte, limits haus.Limits) []Issue {
	return s.CheckTextResult(name, text, CheckOptions{Limits: limits}).Issues
}

// CheckOptions configure [Schema.CheckValues] and [Schema.CheckTextResult].
type CheckOptions struct {
	// First stops at the first error (haus check --first), with the hints
	// found before it. By default every error is reported (spec §14,
	// "Every error"), up to [MaxIssues] errors.
	First bool
	// Limits are the parser's limits, also the depth limit and the limits
	// raw values are checked against. Zero fields take their defaults.
	Limits haus.Limits
}

// CheckResult is what a check found: the issues, a set (which issues is
// specified, their order is not, spec §14), and whether it stopped at
// [MaxIssues] errors with more to report.
type CheckResult struct {
	Issues []Issue
	// Stopped is set when the check stopped at [MaxIssues] errors: there
	// are more.
	Stopped bool
	// HintsLeftOut is how many hints were found past [MaxHints]: counted,
	// not reported.
	HintsLeftOut int
}

// OK reports whether the result has no errors (hints don't count): the
// data decodes with the type.
func (r CheckResult) OK() bool {
	for _, i := range r.Issues {
		if i.Severity == SeverityError {
			return false
		}
	}
	return true
}

// CheckValues is [Schema.Check] with options: every error (spec §14,
// "Every error") or only the first, and whether it stopped at [MaxIssues].
func (s *Schema) CheckValues(name string, values []haus.Value, opts CheckOptions) CheckResult {
	return s.check(name, values, nil, opts)
}

// CheckTextResult is [Schema.CheckText] with options: every error (spec
// §14, "Every error") or only the first, and whether it stopped at
// [MaxIssues]. A syntax or limit error of the text is its only issue.
//
// A Stream type is checked item by item, as [Type.DecodeStream] reads it
// (spec §14, "Every error"): each item is parsed, then checked, before the
// next is read, so a syntax or limit error ends the check after the errors
// of the items before it.
func (s *Schema) CheckTextResult(name string, text []byte, opts CheckOptions) CheckResult {
	src := string(text)
	ls := newLines(src)
	var r CheckResult
	if t, err := s.Type(name); err == nil && t.stream {
		r = s.checkStreamText(name, text, ls, opts)
	} else {
		values, err := haus.ParseAllWith(text, opts.Limits)
		if err != nil {
			return CheckResult{Issues: []Issue{syntaxIssue(err, src, ls)}}
		}
		locs := locate(src)
		if len(locs) != len(values) {
			locs = nil
		}
		r = s.check(name, values, locs, opts)
	}
	for i := range r.Issues {
		is := &r.Issues[i]
		if is.Line != 0 { // a syntax error, at its place
			continue
		}
		if is.End == 0 { // no span: the start of the file
			is.Offset, is.End = 0, charLen(src, 0)
		}
		is.Line, is.Column = ls.position(is.Offset)
	}
	return r
}

// checkStreamText checks text item by item with the Stream type name.
func (s *Schema) checkStreamText(name string, text []byte, ls *lines, opts CheckOptions) CheckResult {
	c, t, failed := s.start(name, true, opts)
	if failed != nil {
		return *failed
	}
	src := string(text)
	sc := newScan(src)
	reader := haus.NewStreamReader(bytes.NewReader(text), haus.StreamOptions{Limits: opts.Limits})
	i := 0
	for v, err := range reader.All() {
		if err != nil {
			c.issues = append(c.issues, syntaxIssue(err, src, ls))
			break
		}
		c.item(i, v, t, sc.next())
		if c.stopped() {
			break
		}
		i++
	}
	return c.result()
}

// syntaxIssue is the issue of a syntax or limit error of the text.
func syntaxIssue(err error, src string, ls *lines) Issue {
	e, ok := err.(*haus.Error)
	if !ok {
		return Issue{Code: haus.CodeInvalidUTF8, Message: err.Error()}
	}
	at := ls.offset(e.Line, e.Column)
	return Issue{Code: e.Code, Message: e.Message, Line: e.Line, Column: e.Column,
		Offset: at, End: at + charLen(src, at), Fix: e.Hint}
}

// charLen is the length of the character at s[i], at least 1 within s.
func charLen(s string, i int) int {
	if i >= len(s) {
		return 0
	}
	_, n := utf8.DecodeRuneInString(s[i:])
	return n
}

// offset returns the byte offset of a line and column (spec §8).
func (l *lines) offset(line, col int) int {
	if line < 1 || line > len(l.starts) {
		return len(l.text)
	}
	i := l.starts[line-1]
	for c := 1; c < col && i < len(l.text); c++ {
		_, n := utf8.DecodeRuneInString(l.text[i:])
		i += n
	}
	return i
}

func (s *Schema) check(name string, values []haus.Value, locs []*loc, opts CheckOptions) CheckResult {
	at := func(i int) *loc {
		if i < len(locs) {
			return locs[i]
		}
		return nil
	}
	c, t, failed := s.start(name, locs != nil, opts)
	if failed != nil {
		return *failed
	}
	switch {
	case t.stream:
		for i, v := range values {
			c.item(i, v, t, at(i))
			if c.stopped() {
				break
			}
		}
	case len(values) != 1:
		c.w.path = c.w.path[:0]
		c.report(SeverityError, haus.CodeNotOneValue,
			fmt.Sprintf("expected one value (%s is not a Stream), found %d", name, len(values)), "", spanOf(at(1)))
	default:
		c.w.root = values[0]
		c.value(values[0], t.t, at(0))
	}
	return c.result()
}

// start returns a checker for the type name, or the result of a check that
// can't start: an unknown type, or limits out of range.
func (s *Schema) start(name string, located bool, opts CheckOptions) (*checker, Type, *CheckResult) {
	t, err := s.Type(name)
	if err == nil {
		var lim haus.Limits
		if lim, err = resolveLimits(opts.Limits); err == nil {
			c := &checker{located: located, first: opts.First}
			c.w = walker{lim: lim, budget: budgetStart, path: make([]step, 0, 16)}
			return c, t, nil
		}
	}
	e := err.(*haus.Error)
	return nil, t, &CheckResult{Issues: []Issue{{Code: e.Code, Message: e.Message}}}
}

// span is a part of the text; zero when there is none.
type span struct{ start, end int }

func spanOf(l *loc) span {
	if l == nil {
		return span{}
	}
	return span{l.start, l.end}
}

type checker struct {
	w       walker // its path is the checker's; it checks scalars as decoding does
	issues  []Issue
	errors  int // the errors among issues
	fatal   bool
	located bool
	first   bool // stop at the first error
	capped  bool // an issue past MaxIssues was found: nothing more is checked
	hints   int  // the hints among issues
	leftOut int  // the hints found past MaxHints: counted, not reported
	secret  bool // inside a Secret: hints are neither reported nor counted
}

// hintLeftOut reports whether a hint is not to be built or reported: one
// past MaxHints, which it counts, or one inside a Secret.
func (c *checker) hintLeftOut() bool {
	switch {
	case c.secret:
		return true
	case c.hints < MaxHints:
		return false
	}
	c.leftOut++
	return true
}

func (c *checker) stopped() bool { return c.fatal || c.capped || (c.first && c.errors > 0) }

// item checks the value of a stream at index i with the Stream type t.
func (c *checker) item(i int, v haus.Value, t Type, l *loc) {
	c.w.root = v
	c.w.path = append(c.w.path[:0], step{index: i})
	c.w.prefix = 1
	c.value(v, t.t, l)
}

func (c *checker) result() CheckResult {
	return CheckResult{Issues: c.issues, Stopped: c.capped, HintsLeftOut: c.leftOut}
}

// add adds an issue, unless it is an error past the first MaxIssues: then
// the check stops, and says so (spec §14, "Every error"); or a hint past the
// first MaxHints: then it is counted, and the check goes on. The two caps
// are counted apart.
func (c *checker) add(is Issue) {
	switch {
	case is.Severity == SeverityError && c.errors >= MaxIssues:
		c.capped = true
		return
	case is.Severity == SeverityError:
		c.errors++
	case c.hintLeftOut():
		return
	default:
		c.hints++
	}
	c.issues = append(c.issues, is)
}

func (c *checker) report(sev Severity, code haus.ErrorCode, msg, fix string, sp span) {
	if sev == SeverityHint && c.hintLeftOut() {
		return
	}
	c.add(c.issue(sev, code, msg, fix, sp))
}

func (c *checker) issue(sev Severity, code haus.ErrorCode, msg, fix string, sp span) Issue {
	if !c.located {
		sp = span{}
	}
	if sp.end <= sp.start && sp != (span{}) {
		sp.end = sp.start + 1
	}
	return Issue{Severity: sev, Code: code, Message: msg, Path: pathString(c.w.path),
		Offset: sp.start, End: sp.end, Fix: fix}
}

func (c *checker) errorAt(code haus.ErrorCode, msg string, l *loc) {
	c.report(SeverityError, code, msg, "", spanOf(l))
}

func (c *checker) fatalError(code haus.ErrorCode, msg string) {
	c.report(SeverityError, code, msg, "", span{})
	c.fatal = true
}

// child checks v with t one level deeper, at the step s.
func (c *checker) child(s step, v haus.Value, t *typ, l *loc) {
	c.w.path = append(c.w.path, s)
	if c.w.depth >= c.w.lim.MaxDepth {
		c.fatalError(haus.CodeNestingTooDeep, fmt.Sprintf("nesting deeper than %d levels", c.w.lim.MaxDepth))
	} else {
		c.w.budget += stepsPerValue
		c.w.depth++
		c.value(v, t, l)
		c.w.depth--
	}
	c.w.path = c.w.path[:len(c.w.path)-1]
}

func (c *checker) value(v haus.Value, t *typ, l *loc) {
	if c.stopped() {
		return
	}
	c.w.steps++
	if c.w.steps > c.w.budget {
		c.fatalError(haus.CodeStepBudget, fmt.Sprintf(
			"decode budget of %d steps exceeded (a schema doing more work than the input justifies)", c.w.budget))
		return
	}
	rt := resolve(t)
	before := c.errors
	defer c.rules(v, t, l, before)
	switch rt.kind {
	case kArray:
		a, ok := v.(haus.Array)
		if !ok {
			c.mismatch(v, t, l)
			return
		}
		for i, x := range a.All() {
			c.child(step{index: i}, x, rt.elem, l.item(i))
		}
	case kMap:
		r, ok := v.(haus.Record)
		if !ok {
			c.mismatch(v, t, l)
			return
		}
		i := 0
		for k, x := range r.All() {
			var at *loc
			if f := l.field(i); f != nil {
				at = f.val
			}
			c.child(step{key: k, index: -1}, x, rt.elem, at)
			i++
		}
	case kMaybe:
		x, ok := v.(haus.Variant)
		switch {
		case ok && x.Tag().String() == "None" && x.Len() == 0:
		case ok && x.Tag().String() == "Some" && x.Len() == 1:
			c.child(step{index: 0}, x.Arg(0), rt.elem, l.item(0))
		default:
			fix := ""
			if ok && x.Tag().String() == "None" {
				fix = payloadFix("None", &caseType{tag: "None"})
			} else if ok && x.Tag().String() == "Some" {
				fix = payloadFix("Some", &caseType{tag: "Some", payload: payloadPositional, items: []*typ{rt.elem}})
			}
			c.report(SeverityError, notCase(v, "None", "Some"),
				fmt.Sprintf("expected None or Some(…) (%s), found %s", describe(t), found(v)), fix, spanOf(l))
		}
	case kSecret:
		c.hidden(v, rt.elem, l)
	case kRecord:
		r, ok := v.(haus.Record)
		if !ok {
			c.mismatch(v, t, l)
			return
		}
		c.record(r, rt.rec, l)
	case kVariant:
		c.variant(v, rt.vrt, t, l)
	default:
		c.scalar(v, rt, t, l)
	}
}

// rules checks the rules of t and the names it stands for, as decoding
// does (spec/rules.md §9.1), when nothing inside v was an error (before is
// the count of errors before v was checked). A rule sees the value decoding
// gives it: v decoded with t, without codecs, so a check accepts and
// rejects what decoding does.
func (c *checker) rules(v haus.Value, t *typ, l *loc, before int) {
	if c.errors != before || c.stopped() || t.kind != kRef || !hasRule(t) {
		return
	}
	decoded := c.decoded(v, t)
	for x := t; x.kind == kRef; x = x.inst.body {
		if x.inst.lang != nil {
			if msg, bad := x.inst.lang.check(decoded); bad {
				is := c.issue(SeverityError, haus.CodeRuleRejected, msg, "", spanOf(l))
				is.Type = x.inst.id
				c.add(is)
				return
			}
		}
	}
}

// decoded returns v decoded with t (spec §15), as decoding gives it to a
// type's rule: normalised, with no codec run. v was checked with t
// without an error, so the decode doesn't fail; it runs on a walker of its
// own, which leaves the check's place and counts as they are.
func (c *checker) decoded(v haus.Value, t *typ) haus.Value {
	w := walker{lim: c.w.lim, parsed: c.w.parsed, budget: budgetStart, path: make([]step, 0, 8)}
	out, _, err := w.resolved(v, resolve(t), t)
	if err != nil {
		return v
	}
	return out
}

// scalar checks a value of a type without parts, as decoding does.
func (c *checker) scalar(v haus.Value, rt, t *typ, l *loc) {
	n := len(c.w.path)
	_, _, err := c.w.resolved(v, rt, t)
	c.w.path = c.w.path[:n]
	if err == nil {
		return
	}
	e, ok := err.(*haus.Error)
	if !ok {
		c.errorAt(haus.CodeTypeMismatch, err.Error(), l)
		return
	}
	at := l
	if e.Code == haus.CodeInvalidTime && l.item(0) != nil {
		at = l.item(0) // the string of Date("…")
	}
	sp := spanOf(at)
	if !c.located {
		sp = span{}
	}
	c.add(Issue{Code: e.Code, Message: e.Message, Path: e.Path, Offset: sp.start, End: sp.end})
}

func (c *checker) mismatch(v haus.Value, t *typ, l *loc) {
	c.errorAt(haus.CodeTypeMismatch, fmt.Sprintf("expected %s, found %s", describe(t), found(v)), l)
}

// hidden checks the value of a Secret up to its first error, with a checker
// of its own, so that nothing of what it finds shows in the result: messages
// quote values, keys and tags of the data, paths may name keys, and the
// counts of hints and errors would tell how many there are. An error inside
// is one error at the secret, with its type only.
func (c *checker) hidden(v haus.Value, item *typ, l *loc) {
	in := checker{w: c.w, first: true, secret: true}
	in.value(v, item, l)
	c.w.steps, c.w.budget = in.w.steps, in.w.budget
	if in.errors > 0 {
		c.errorAt(haus.CodeInvalidSecret, fmt.Sprintf("expected %s (a Secret: the value is not shown)", describe(item)), l)
	}
	c.fatal = in.fatal
}

func (c *checker) record(r haus.Record, rt *recordType, l *loc) {
	// Each missing field is an error of its own, at the record (spec §14).
	for i := range rt.fields {
		f := &rt.fields[i]
		if _, ok := r.Get(f.key); !ok && !f.optional {
			sp := spanOf(l)
			sp.end = sp.start + 1
			c.report(SeverityError, haus.CodeMissingField, "missing field "+quoteKey(f.key), "", sp)
			if c.stopped() {
				return
			}
		}
	}
	i := -1
	for k, x := range r.All() {
		i++
		if c.stopped() {
			return
		}
		var at *loc
		keySpan := spanOf(l)
		if f := l.field(i); f != nil {
			at, keySpan = f.val, span{f.keyStart, f.keyEnd}
		}
		f := rt.field(k)
		if f != nil {
			if f.deprecated != nil {
				c.w.path = append(c.w.path, step{key: k, index: -1})
				c.report(SeverityHint, haus.CodeDeprecated, f.deprecated.note(quoteKey(k)), "", keySpan)
				c.w.path = c.w.path[:len(c.w.path)-1]
			}
			c.child(step{key: k, index: -1}, x, f.typ, at)
			continue
		}
		// No suggestion is looked for when the hint is left out.
		if !rt.closed && c.hintLeftOut() {
			continue
		}
		var unused []string
		for _, g := range rt.fields {
			if _, ok := r.Get(g.key); !ok {
				unused = append(unused, g.key)
			}
		}
		hint := suggest(k, unused)
		c.w.path = append(c.w.path, step{key: k, index: -1})
		if rt.closed {
			c.report(SeverityError, haus.CodeUnknownField, fmt.Sprintf("%s is not a field of this closed record.%s", quoteKey(k), hint), "", keySpan)
		} else {
			c.report(SeverityHint, haus.CodeUnlistedField, fmt.Sprintf("%s is not in the schema; a reader ignores it.%s", quoteKey(k), hint), "", keySpan)
		}
		c.w.path = c.w.path[:len(c.w.path)-1]
	}
}

func (c *checker) variant(v haus.Value, vt *variantType, t *typ, l *loc) {
	x, ok := v.(haus.Variant)
	if !ok {
		c.mismatch(v, t, l)
		return
	}
	tagSpan := span{}
	if l != nil {
		tagSpan = span{l.start, l.tagEnd}
	}
	tag := x.Tag().String()
	cs := vt.caseOf(tag)
	if cs == nil {
		names := make([]string, len(vt.cases))
		for i, k := range vt.cases {
			names[i] = k.tag
		}
		hint := suggest(tag, names)
		if vt.open {
			// < > lists no tags: any tag is meant, so there is nothing to hint.
			if len(vt.cases) > 0 {
				c.report(SeverityHint, haus.CodeUnlistedTag,
					fmt.Sprintf("%s is not in the schema; a reader keeps it as an unknown value.%s", tag, hint), "", tagSpan)
			}
			c.scalar(v, &typ{kind: kAny}, t, l)
			return
		}
		c.report(SeverityError, haus.CodeUnknownTag, fmt.Sprintf("%s is not allowed here: expected %s.%s", quote(tag), tags(vt), hint), "", tagSpan)
		return
	}
	if cs.deprecated != nil {
		c.report(SeverityHint, haus.CodeDeprecated, cs.deprecated.note(tag), "", tagSpan)
	}
	switch cs.payload {
	case payloadNone:
		if x.Len() > 0 {
			c.report(SeverityError, haus.CodeWrongPayload, tag+" takes no payload", payloadFix(tag, cs), spanOf(l))
		}
	case payloadRecord, payloadNamed:
		r, ok := x.Payload()
		if !ok {
			c.report(SeverityError, haus.CodeWrongPayload,
				fmt.Sprintf("%s takes one argument, a record; found %s", tag, foundArgs(x)), payloadFix(tag, cs), spanOf(l))
			return
		}
		// Tag { … }: the record is at the variant's level and place.
		if cs.payload == payloadRecord {
			c.record(r, cs.rec, l.item(0))
		} else {
			c.value(r, cs.named, l.item(0))
		}
	default:
		if len(cs.items) != x.Len() {
			described := make([]string, len(cs.items))
			for i, it := range cs.items {
				described[i] = describe(it)
			}
			s := "s"
			if len(cs.items) == 1 {
				s = ""
			}
			c.report(SeverityError, haus.CodeWrongPayload, fmt.Sprintf("%s takes %d argument%s (%s), found %d",
				tag, len(cs.items), s, strings.Join(described, ", "), x.Len()), payloadFix(tag, cs), spanOf(l))
			return
		}
		for i, a := range x.All() {
			c.child(step{index: i}, a, cs.items[i], l.item(i))
		}
	}
}

// note is what tools say about a use of name: mail is deprecated: use email.
func (d *deprecated) note(name string) string {
	if d.why == "" {
		return name + " is deprecated"
	}
	return name + " is deprecated: " + d.why
}

// payloadFix says what a tag takes, as a fix: Point takes 2 arguments
// (Float64, Float64): write `Point(…, …)`.
func payloadFix(tag string, c *caseType) string {
	if r := caseRecord(c); r != nil {
		fields := make([]string, 0, min(len(r.fields), 7))
		for i, f := range r.fields {
			if i == 6 {
				fields = append(fields, "…")
				break
			}
			opt := ""
			if f.optional {
				opt = "?"
			}
			fields = append(fields, quoteKey(f.key)+opt+": "+describe(f.typ))
		}
		record := "{}"
		if len(fields) > 0 {
			record = "{ " + strings.Join(fields, ", ") + " }"
		}
		return fmt.Sprintf("%s takes one argument, a record %s: write `%s { … }`.", tag, record, tag)
	}
	items := c.items
	if c.payload == payloadNamed {
		items = []*typ{c.named}
	}
	if len(items) == 0 {
		return fmt.Sprintf("%s takes no payload: write %#q.", tag, tag)
	}
	described := make([]string, len(items))
	holes := make([]string, len(items))
	for i, it := range items {
		described[i], holes[i] = describe(it), "…"
	}
	s := "s"
	if len(items) == 1 {
		s = ""
	}
	return fmt.Sprintf("%s takes %d argument%s (%s): write `%s(%s)`.", tag, len(items), s,
		strings.Join(described, ", "), tag, strings.Join(holes, ", "))
}

// suggest is " Did you mean quantity?" for the closest candidate within two
// edits, or "". Its work on word is linear, whatever the candidates.
func suggest(word string, candidates []string) string {
	// The lengths first: a key of the data can have millions of characters.
	n := utf8.RuneCountInString(word)
	if n > maxSuggest {
		return ""
	}
	w := []rune(strings.ToLower(word))
	best, bestD := "", 3
	for _, cand := range candidates {
		if m := utf8.RuneCountInString(cand); m > maxSuggest || m-n > 2 || n-m > 2 {
			continue
		}
		if d := distance(w, []rune(strings.ToLower(cand))); d < bestD {
			best, bestD = cand, d
		}
	}
	if best == "" {
		return ""
	}
	return " Did you mean " + best + "?"
}

// maxSuggest is the longest name a suggestion is looked for, in characters.
const maxSuggest = 64

// distance is the edit distance.
func distance(ra, rb []rune) int {
	prev := make([]int, len(rb)+1)
	for j := range prev {
		prev[j] = j
	}
	for i := 1; i <= len(ra); i++ {
		cur := make([]int, len(rb)+1)
		cur[0] = i
		for j := 1; j <= len(rb); j++ {
			sub := 1
			if ra[i-1] == rb[j-1] {
				sub = 0
			}
			cur[j] = min(prev[j]+1, cur[j-1]+1, prev[j-1]+sub)
		}
		prev = cur
	}
	return prev[len(rb)]
}
