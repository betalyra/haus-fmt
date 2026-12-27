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
	// $[3].price for the fourth value of a stream. Long keys in it are cut.
	Path string
	// Line and Column are where the issue starts in the data text (spec
	// §8), when checked from text; 0 otherwise.
	Line, Column int
	// Offset and End are the byte offsets of what the issue is about in
	// the text, End exclusive, when checked from text.
	Offset, End int
	// Private is set when what the issue is about may be a value of a Secret
	// type, or hold one (a secret without the Maybe around it): a tool that
	// shows the data text doesn't show that place (spec §15, "Secrets").
	Private bool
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
		c.error(haus.CodeNotOneValue, spot{span: spanOf(at(1))}, func() (string, string) {
			return fmt.Sprintf("expected one value (%s is not a Stream), found %d", quote(name), len(values)), ""
		})
	default:
		c.w.meter = newMeter(values[0])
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
			c.w = walker{lim: withoutText(lim), issues: true, path: make([]step, 0, 16)}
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

// spot is what an issue is about: its span, and whether that may be a
// secret, or hold one.
type spot struct {
	span
	private bool
}

// checker checks data as the walker decodes it, but goes on after an error.
type checker struct {
	w       walker // its path is the checker's; it checks scalars as decoding does
	issues  []Issue
	errors  int // the errors found: among issues, or, in a Secret, not told
	fatal   bool
	located bool
	first   bool // stop at the first error
	capped  bool // an error past MaxIssues was found: nothing more is checked
	hints   int  // the hints among issues
	leftOut int  // the hints found past MaxHints: counted, not reported
}

func (c *checker) stopped() bool { return c.fatal || c.capped || (c.first && c.errors > 0) }

// item checks the value of a stream at index i with the Stream type t.
func (c *checker) item(i int, v haus.Value, t Type, l *loc) {
	c.w.meter = newMeter(v)
	c.w.path = append(c.w.path[:0], step{index: i})
	c.value(v, t.t, l)
}

func (c *checker) result() CheckResult {
	return CheckResult{Issues: c.issues, Stopped: c.capped, HintsLeftOut: c.leftOut}
}

// error reports an error at the path of the walk; say gives its message and
// a fix, or "". An error past the first MaxIssues stops the check, which says
// so (spec §14, "Every error"): nothing is made for it, nor for one inside a
// Secret.
func (c *checker) error(code haus.ErrorCode, at spot, say func() (msg, fix string)) {
	switch {
	case c.w.hiding > 0:
		c.errors++
	case c.errors >= MaxIssues:
		c.capped = true
	default:
		c.errors++
		c.add(SeverityError, code, at, say)
	}
}

// hint reports a hint, unless it is inside a Secret. One past the first
// MaxHints is counted, and the check goes on.
func (c *checker) hint(code haus.ErrorCode, at spot, say func() (msg, fix string)) {
	switch {
	case c.w.hiding > 0:
	case c.hints >= MaxHints:
		c.leftOut++
	default:
		c.hints++
		c.add(SeverityHint, code, at, say)
	}
}

func (c *checker) add(sev Severity, code haus.ErrorCode, at spot, say func() (msg, fix string)) {
	if !c.located {
		at.span = span{}
	}
	if at.end <= at.start && at.span != (span{}) {
		at.end = at.start + 1
	}
	msg, fix := say()
	c.issues = append(c.issues, Issue{Severity: sev, Code: code, Message: msg, Path: c.w.place(),
		Offset: at.start, End: at.end, Private: at.private, Fix: fix})
}

// fatalError is an error that ends the check.
func (c *checker) fatalError(code haus.ErrorCode, format string, args ...any) {
	c.error(code, spot{}, func() (string, string) { return fmt.Sprintf(format, args...), "" })
	c.fatal = true
}

// child checks v with t one level deeper, at the step s, as value does.
func (c *checker) child(s step, v haus.Value, t *typ, l *loc) (out haus.Value, changed bool) {
	return c.part(s, v, t, l, 1)
}

// argument checks the i-th argument of x with t. A record that is the only
// one is at the variant's level (see walker.only).
func (c *checker) argument(x haus.Variant, i int, t *typ, l *loc) (haus.Value, bool) {
	levels := 1
	if x.Len() == 1 && isRecord(x.Arg(0)) {
		levels = 0
	}
	return c.part(step{index: i}, x.Arg(i), t, l, levels)
}

// part checks v with t at the step s, levels deeper.
func (c *checker) part(s step, v haus.Value, t *typ, l *loc, levels int) (out haus.Value, changed bool) {
	if c.w.depth >= c.w.lim.MaxDepth {
		c.fatalError(haus.CodeNestingTooDeep, "nesting deeper than %d levels", c.w.lim.MaxDepth)
		return nil, false
	}
	c.w.path = append(c.w.path, s)
	c.w.depth += levels
	out, changed = c.value(v, t, l)
	c.w.depth -= levels
	c.w.path = c.w.path[:len(c.w.path)-1]
	return out, changed
}

// value checks v with t, and returns it as decoding gives it (without
// codecs), which the rule of a type around it may look at: nil if there is
// an error in it. changed is false when it is v itself.
func (c *checker) value(v haus.Value, t *typ, l *loc) (out haus.Value, changed bool) {
	if c.stopped() {
		return nil, false
	}
	if !c.w.count(1 + characters(v)) {
		c.fatalError(haus.CodeStepBudget, "%s", c.w.exceeded())
		return nil, false
	}
	out, changed = c.shape(v, resolve(t), t, l)
	if out != nil && c.w.depth >= c.w.lim.MaxDepth && depthOf(out) > 0 {
		c.fatalError(haus.CodeNestingTooDeep, "nesting deeper than %d levels", c.w.lim.MaxDepth)
		return nil, false
	}
	inst := ruled(t)
	if out == nil || inst == nil {
		return out, changed
	}
	msg, bad, steps := inst.lang.check(out, &c.w.slots)
	c.w.steps += steps
	if bad {
		before := len(c.issues)
		c.error(haus.CodeRuleRejected, spot{span: spanOf(l)}, func() (string, string) { return msg, "" })
		if len(c.issues) > before {
			c.issues[before].Type = inst.id
		}
		return nil, false
	}
	return out, changed
}

// shape is value for the type itself, rt, that t stands for.
func (c *checker) shape(v haus.Value, rt, t *typ, l *loc) (haus.Value, bool) {
	switch rt.kind {
	case kArray:
		a, ok := v.(haus.Array)
		if !ok {
			return c.mismatch(v, t, l)
		}
		return c.items(v, a.Len(), a.At, func(i int) (haus.Value, bool) { return c.child(step{index: i}, a.At(i), rt.elem, l.item(i)) },
			func(values []haus.Value) haus.Value { return arrayOwned(values) })
	case kMap:
		r, ok := v.(haus.Record)
		if !ok {
			return c.mismatch(v, t, l)
		}
		var out entries
		failed := false
		fields := recordFields(r)
		for i, f := range fields {
			c.w.steps += int64(len(f.Key))
			var at *loc
			if fl := l.field(i); fl != nil {
				at = fl.val
			}
			y, changed := c.child(step{key: f.Key, index: -1}, f.Value, rt.elem, at)
			failed = failed || y == nil
			if changed {
				out.start(fields, i)
			}
			out.add(f.Key, y)
		}
		return out.decoded(v, failed)
	case kMaybe:
		x, ok := v.(haus.Variant)
		switch {
		case ok && x.Tag().String() == "None" && x.Len() == 0:
			return v, false
		case ok && x.Tag().String() == "Some" && x.Len() == 1:
			y, changed := c.argument(x, 0, rt.elem, l.item(0))
			if y != nil && changed {
				return variantOwned("Some", []haus.Value{y}), true
			}
			if y == nil {
				return nil, false
			}
			return v, false
		}
		c.error(notCase(v, "None", "Some"), about(l, rt), func() (string, string) {
			fix := ""
			if ok && x.Tag().String() == "None" {
				fix = payloadFix(&caseType{tag: "None"})
			} else if ok && x.Tag().String() == "Some" {
				fix = payloadFix(&caseType{tag: "Some", payload: payloadPositional, items: []*typ{rt.elem}})
			}
			return fmt.Sprintf("expected None or Some(…) (%s), found %s", describe(t), foundFor(v, rt)), fix
		})
		return nil, false
	case kSecret:
		return c.hidden(v, rt.elem, l)
	case kRecord:
		r, ok := v.(haus.Record)
		if !ok {
			return c.mismatch(v, t, l)
		}
		return c.record(r, rt.rec, l)
	case kVariant:
		return c.variant(v, rt, t, l)
	}
	return c.scalar(v, rt, t, l)
}

// items checks the n values of v that at gives, an array's items or a
// variant's arguments, and gives v with what they decode to (again makes it).
func (c *checker) items(v haus.Value, n int, at func(int) haus.Value,
	check func(int) (haus.Value, bool),
	again func([]haus.Value) haus.Value) (haus.Value, bool) {
	var out items
	failed := false
	for i := range n {
		y, changed := check(i)
		failed = failed || y == nil
		if changed {
			out.start(n, i, at)
		}
		out.set(i, y)
	}
	switch {
	case failed:
		return nil, false
	case out.values == nil:
		return v, false
	}
	return again(out.values), true
}

// decoded is the record v as decoded, nil if a field failed.
func (x *entries) decoded(v haus.Value, failed bool) (haus.Value, bool) {
	switch {
	case failed:
		return nil, false
	case x.fields == nil:
		return v, false
	}
	return recordOwned(x.fields), true
}

// scalar checks a value of a type without parts, as decoding does.
func (c *checker) scalar(v haus.Value, rt, t *typ, l *loc) (haus.Value, bool) {
	n := len(c.w.path)
	out, changed, err := c.w.resolved(v, rt, t)
	c.w.path = c.w.path[:n]
	if err == nil {
		return out, changed
	}
	code, at := codeOf(err), l
	if code == haus.CodeInvalidTime && l.item(0) != nil {
		at = l.item(0) // the string of Date("…")
	}
	before := len(c.issues)
	c.error(code, about(at, rt), func() (string, string) { return messageOf(err), "" })
	if e, ok := err.(*haus.Error); ok && len(c.issues) > before {
		c.issues[before].Path = e.Path // it may be inside v
	}
	return nil, false
}

// about is the place of a value that isn't one of t: it may be the secret
// that t has below it, given without what is around it.
func about(l *loc, t *typ) spot { return spot{spanOf(l), resolve(t).private} }

func (c *checker) mismatch(v haus.Value, t *typ, l *loc) (haus.Value, bool) {
	c.error(haus.CodeTypeMismatch, about(l, t), func() (string, string) {
		return fmt.Sprintf("expected %s, found %s", describe(t), foundFor(v, t)), ""
	})
	return nil, false
}

// hidden checks the value of a Secret up to its first error, with a checker
// of its own, so that nothing of what it finds shows in the result: messages
// quote values, keys and tags of the data, paths may name keys, and the
// counts of hints and errors would tell how many there are. An error inside
// is one error at the secret, with its type only.
func (c *checker) hidden(v haus.Value, item *typ, l *loc) (haus.Value, bool) {
	in := checker{w: c.w, first: true}
	in.w.hiding++
	in.w.steps -= characters(v) // read once, however many Secrets are around it
	out, changed := in.value(v, item, l)
	c.w.meter = in.w.meter
	if out == nil {
		c.error(haus.CodeInvalidSecret, spot{spanOf(l), true}, func() (string, string) {
			return fmt.Sprintf("expected %s (a Secret: the value is not shown)", describe(item)), ""
		})
	}
	c.fatal = c.fatal || in.fatal
	return out, changed
}

func (c *checker) record(r haus.Record, rt *recordType, l *loc) (haus.Value, bool) {
	failed := false
	// Each missing field is an error of its own, at the record (spec §14).
	rt.absent(r, func(f *fieldType) bool {
		failed = true
		at := spot{span: spanOf(l)}
		at.end = at.start + 1
		c.error(haus.CodeMissingField, at, func() (string, string) { return "missing field " + quoteKey(f.key), "" })
		return !c.stopped()
	})
	var out entries
	next := 0
	fields := recordFields(r)
	for i, x := range fields {
		if c.stopped() {
			return nil, false
		}
		k := x.Key
		c.w.steps += int64(len(k))
		var at *loc
		key := spot{span: spanOf(l)}
		if f := l.field(i); f != nil {
			at, key.span = f.val, span{f.keyStart, f.keyEnd}
		}
		s := step{key: k, index: -1}
		f := rt.fieldAt(k, &next)
		if f != nil {
			if f.deprecated != nil {
				c.w.path = append(c.w.path, s)
				c.hint(haus.CodeDeprecated, key, func() (string, string) { return f.deprecated.note(quoteKey(k)), "" })
				c.w.path = c.w.path[:len(c.w.path)-1]
			}
			y, changed := c.child(s, x.Value, f.typ, at)
			failed = failed || y == nil
			if changed {
				out.start(fields, i)
			}
			out.add(k, y)
			continue
		}
		out.start(fields, i)
		c.w.path = append(c.w.path, s)
		if rt.closed {
			failed = true
			c.error(haus.CodeUnknownField, key, func() (string, string) {
				return fmt.Sprintf("%s is not a field of this closed record.%s", quoteKey(k), rt.suggest(k, r)), ""
			})
		} else {
			c.hint(haus.CodeUnlistedField, key, func() (string, string) {
				return fmt.Sprintf("%s is not in the schema; a reader ignores it.%s", quoteKey(k), rt.suggest(k, r)), ""
			})
		}
		c.w.path = c.w.path[:len(c.w.path)-1]
	}
	return out.decoded(r, failed)
}

func (c *checker) variant(v haus.Value, rt, t *typ, l *loc) (haus.Value, bool) {
	vt := rt.vrt
	x, ok := v.(haus.Variant)
	if !ok {
		return c.mismatch(v, t, l)
	}
	atTag := spot{private: rt.private}
	if l != nil {
		atTag.span = span{l.start, l.tagEnd}
	}
	tag := x.Tag().String()
	cs := vt.caseOf(tag)
	if cs == nil {
		if !vt.open {
			c.error(haus.CodeUnknownTag, atTag, func() (string, string) {
				return fmt.Sprintf("%s is not allowed here: expected %s.%s", tagFor(tag, rt), tags(vt), rt.suggestTag(tag)), ""
			})
			return nil, false
		}
		// < > lists no tags: any tag is meant, so there is nothing to hint.
		if len(vt.cases) > 0 {
			c.hint(haus.CodeUnlistedTag, atTag, func() (string, string) {
				return fmt.Sprintf("%s is not in the schema; a reader keeps it as an unknown value.%s", tagFor(tag, rt), rt.suggestTag(tag)), ""
			})
		}
		return c.scalar(v, anyType, t, l)
	}
	if cs.deprecated != nil {
		c.hint(haus.CodeDeprecated, atTag, func() (string, string) { return cs.deprecated.note(quote(tag)), "" })
	}
	wrongPayload := func(say func() string) (haus.Value, bool) {
		c.error(haus.CodeWrongPayload, about(l, rt), func() (string, string) { return say(), payloadFix(cs) })
		return nil, false
	}
	switch cs.payload {
	case payloadNone:
		if x.Len() > 0 {
			return wrongPayload(func() string { return tagFor(tag, rt) + " takes no payload" })
		}
		return v, false
	case payloadRecord, payloadNamed:
		r, ok := x.Payload()
		if !ok {
			return wrongPayload(func() string {
				return fmt.Sprintf("%s takes one argument, a record; found %s", tagFor(tag, rt), foundArgs(x, rt))
			})
		}
		// Tag { … }: the record is at the variant's level and place.
		var (
			y       haus.Value
			changed bool
		)
		if cs.payload == payloadRecord {
			y, changed = c.record(r, cs.rec, l.item(0))
		} else {
			y, changed = c.value(r, cs.named, l.item(0))
		}
		if y != nil && changed {
			return variantOwned(tag, []haus.Value{y}), true
		}
		if y == nil {
			return nil, false
		}
		return v, false
	}
	if len(cs.items) != x.Len() {
		return wrongPayload(func() string { return fmt.Sprintf("%s, found %d", cs.takes(tagFor(tag, rt)), x.Len()) })
	}
	return c.items(v, x.Len(), x.Arg, func(i int) (haus.Value, bool) { return c.argument(x, i, cs.items[i], l.item(i)) },
		func(values []haus.Value) haus.Value { return variantOwned(tag, values) })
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
func payloadFix(c *caseType) string {
	const shown = 6
	tag := quote(c.tag)
	if r := caseRecord(c); r != nil {
		fields := make([]string, 0, min(len(r.fields), shown+1))
		for i, f := range r.fields {
			if i == shown {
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
	if len(c.items) == 0 {
		return fmt.Sprintf("%s takes no payload: write %#q.", tag, tag)
	}
	holes := strings.Repeat(", …", min(len(c.items), shown))[len(", "):]
	return fmt.Sprintf("%s: write `%s(%s)`.", c.takes(tag), tag, holes)
}

// The names that a suggestion is looked for among (spec §9, item 2): at most
// maxCandidates that the type lists, each of at most maxSuggest characters,
// for a name of no more.
const (
	maxCandidates = 100
	maxSuggest    = 64
)

// suggest is " Did you mean price?" for the key k of r, which rt doesn't
// list, if a field that r lacks is alike, or "".
func (rt *recordType) suggest(k string, r haus.Record) string {
	if len(rt.fields) > maxCandidates {
		return ""
	}
	var unused []string
	for i := range rt.fields {
		if _, ok := r.Get(rt.fields[i].key); !ok {
			unused = append(unused, rt.fields[i].key)
		}
	}
	return suggest(k, unused)
}

// suggestTag is suggest for a tag that the variant t doesn't list: "" if t
// has a Secret below it, whose value the tag may be.
func (t *typ) suggestTag(tag string) string {
	if t.private || len(t.vrt.cases) > maxCandidates {
		return ""
	}
	names := make([]string, len(t.vrt.cases))
	for i, c := range t.vrt.cases {
		names[i] = c.tag
	}
	return suggest(tag, names)
}

// suggest is " Did you mean quantity?" for the closest candidate within two
// edits, or "".
func suggest(word string, candidates []string) string {
	short := func(s string) bool { // counted no further than it matters
		return len(s) <= utf8.UTFMax*maxSuggest && utf8.RuneCountInString(s) <= maxSuggest
	}
	if !short(word) {
		return ""
	}
	n, w := utf8.RuneCountInString(word), []rune(strings.ToLower(word))
	best, bestD := "", 3
	for _, cand := range candidates {
		if !short(cand) {
			continue
		}
		if m := utf8.RuneCountInString(cand); m-n > 2 || n-m > 2 {
			continue
		}
		if d := distance(w, []rune(strings.ToLower(cand))); d < bestD {
			best, bestD = cand, d
		}
	}
	if best == "" {
		return ""
	}
	return " Did you mean " + quote(best) + "?"
}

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
