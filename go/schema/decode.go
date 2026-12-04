package schema

import (
	"errors"
	"fmt"
	"io"
	"iter"
	"math"
	"strconv"
	"strings"
	"sync"
	"unicode/utf8"

	haus "github.com/betalyra/haus-fmt/go"
	"github.com/betalyra/haus-fmt/go/internal/floats"
	"github.com/betalyra/haus-fmt/go/internal/hooks"
)

// Decoding with a schema (spec §15). The result is the value an encoder
// writes back, with floats in their one spelling, integers in decimal (-0 as
// 0), and the fields an open record ignores left out, its secrets hidden
// ([Decoded]). Parts the type keeps as they are share memory with the input.

var (
	recordOwned  = hooks.RecordOwned.(func([]haus.Field) haus.Record)
	recordFields = hooks.RecordFields.(func(haus.Record) []haus.Field)
	arrayOwned   = hooks.ArrayOwned.(func([]haus.Value) haus.Array)
	variantOwned = hooks.VariantOwned.(func(string, []haus.Value) haus.Variant)
	stringOf     = hooks.StringOf.(func(string) haus.String)
	bytesOf      = hooks.BytesOf.(func([]byte) haus.Bytes)
	numberLit    = hooks.NumberLit.(func(string) haus.Number)
	appendQuoted = hooks.AppendQuoted.(func([]byte, string) []byte)
	appendLine   = hooks.AppendLine.(func([]byte, haus.Value, bool) []byte)
	depthOf      = hooks.Depth.(func(haus.Value) int)
	sizeOf       = hooks.Size.(func(haus.Value) int)
)

// stepsPerValue is the work budget of one decode: steps per value of the
// input, after a start of budgetStart (spec §9.8).
const (
	stepsPerValue = 16
	budgetStart   = 1024
)

// Type is a named type of a [Schema], without parameters: what a whole
// value (or, for a Stream definition, each value of a stream) is decoded
// with. The zero Type is not usable; get one with [Schema.Type].
type Type struct {
	t      *typ
	name   string
	stream bool
	s      *Schema
}

// ValueOption configures decoding and encoding with a type.
type ValueOption func(*valueOptions)

type valueOptions struct {
	limits haus.Limits
	reveal bool
}

// WithLimits sets the limits (spec §7) of decoding and encoding: the depth
// limit, and the limits raw values (an Any, an unknown tag) and, when
// encoding, the values built are checked against; for [Type.Parse] and the
// JSON readers, the limits of the text read too. Zero fields take their
// defaults.
func WithLimits(limits haus.Limits) ValueOption {
	return func(o *valueOptions) { o.limits = limits }
}

// RevealSecrets makes an encoder write every secret in full (spec §15,
// "Encoding a secret"): the value it builds is then ordinary data, whose
// canonical form and hash include the secret, by the program's choice.
// Without it, encoding refuses a value of a Secret type with cannot-encode,
// at the secret, in an error that doesn't show it. A program that saves a
// document with a secret in it again (a configuration file) sets it.
// Decoding ignores it.
func RevealSecrets() ValueOption {
	return func(o *valueOptions) { o.reveal = true }
}

func valueOptionsOf(opts []ValueOption) valueOptions {
	var o valueOptions
	for _, opt := range opts {
		opt(&o)
	}
	return o
}

// Type returns the definition called name, which must have no parameters:
// unknown-type if there is none, wrong-arity if it has parameters.
func (s *Schema) Type(name string) (Type, error) {
	i, ok := s.byName[name]
	if !ok {
		return Type{}, newError(haus.CodeUnknownType, "the schema has no type %s", quote(name))
	}
	d := s.definitions[i]
	if len(d.Params) > 0 {
		return Type{}, newError(haus.CodeWrongArity, "%s needs arguments, so it can't describe a whole file", name)
	}
	return Type{t: &typ{kind: kRef, inst: d.template}, name: name, stream: d.template.stream, s: s}, nil
}

// Name returns the type's name in the schema.
func (t Type) Name() string { return t.name }

// IsStream reports whether the type is a Stream definition, type Events =
// Stream Event: it describes a file, each of whose values [Type.Decode]
// decodes as an Event.
func (t Type) IsStream() bool { return t.stream }

// Decode decodes v with the type named name. See [Type.Decode].
func (s *Schema) Decode(name string, v haus.Value, opts ...ValueOption) (Decoded, error) {
	t, err := s.Type(name)
	if err != nil {
		return Decoded{}, err
	}
	return t.Decode(v, opts...)
}

// Decode decodes v with the type and returns the value an encoder writes
// back (spec §15), each value of a Secret type in it hidden ([Decoded]), or
// the first error: an *haus.Error with the code and the path of the failing
// value ($.items[2].price). An error inside a Secret is invalid-secret, at
// the secret. The rule of a package's type is checked on the value the
// schema decoded (rule-rejected), and then the type's codec
// (codec-rejected). For a Stream
// definition, v is one value of the stream.
func (t Type) Decode(v haus.Value, opts ...ValueOption) (Decoded, error) {
	return t.decode(v, valueOptionsOf(opts), nil)
}

// Encode checks a value against the type and returns the value to write
// (spec §15): what Decode gives for it, with every secret in full. Without
// [RevealSecrets], a value of a Secret type is refused, with cannot-encode at
// the secret. A value a package's rule or a codec rejects is cannot-encode
// at the place of its type. With limits ([WithLimits]) lower than the
// defaults the value was built with, it is checked against them: its depth,
// lengths, numbers and size (too-many-nodes, at $).
func (t Type) Encode(v haus.Value, opts ...ValueOption) (haus.Value, error) {
	return t.run(v, valueOptionsOf(opts), true, nil)
}

// DecodeAll decodes the values of a file with the type: each one, on its
// own, with the type a Stream definition holds; any other type expects
// exactly one value (not-one-value). An error's path starts with the value's
// index for a stream: $[3].total.
func (t Type) DecodeAll(values []haus.Value, opts ...ValueOption) ([]Decoded, error) {
	o := valueOptionsOf(opts)
	if !t.stream {
		if len(values) != 1 {
			e := newError(haus.CodeNotOneValue, "%s is not a Stream: expected one value, found %d", t.name, len(values))
			e.Path = "$"
			return nil, e
		}
		d, err := t.decode(values[0], o, nil)
		if err != nil {
			return nil, err
		}
		return []Decoded{d}, nil
	}
	out := make([]Decoded, len(values))
	for i, v := range values {
		d, err := t.decode(v, o, []step{{index: i}})
		if err != nil {
			return nil, err
		}
		out[i] = d
	}
	return out, nil
}

// DecodeStream reads a stream from r and decodes each value with the type
// as it is read (spec §6, §15); the type must be a Stream definition, or
// it decodes each value as itself. An error's path starts with the value's
// index: $[3].total. The iteration stops after the first error.
func (t Type) DecodeStream(r io.Reader, opts haus.StreamOptions) iter.Seq2[Decoded, error] {
	return func(yield func(Decoded, error) bool) {
		reader := haus.NewStreamReader(r, opts)
		i := 0
		for v, err := range reader.All() {
			if err != nil {
				yield(Decoded{}, err)
				return
			}
			d, err := t.decode(v, valueOptions{limits: opts.Limits}, []step{{index: i}})
			if !yield(d, err) || err != nil {
				return
			}
			i++
		}
	}
}

// decode decodes v, and keeps the places of its secrets.
func (t Type) decode(v haus.Value, o valueOptions, prefix []step) (Decoded, error) {
	var secrets [][]step
	out, err := t.walk(v, o, false, prefix, &secrets)
	if err != nil {
		return Decoded{}, err
	}
	return Decoded{v: out, secrets: secrets}, nil
}

func (t Type) run(v haus.Value, o valueOptions, encoding bool, prefix []step) (haus.Value, error) {
	return t.walk(v, o, encoding, prefix, nil)
}

func (t Type) walk(v haus.Value, o valueOptions, encoding bool, prefix []step, secrets *[][]step) (haus.Value, error) {
	if t.t == nil {
		return nil, newError(haus.CodeUnknownType, "a zero Type: get one with Schema.Type")
	}
	lim, err := resolveLimits(o.limits)
	if err != nil {
		return nil, err
	}
	if v == nil {
		return nil, &haus.Error{Code: haus.CodeTypeMismatch, Message: "a nil value, which is no haus value", Path: pathString(prefix)}
	}
	if encoding && sizeOf(v) > lim.MaxNodes {
		return nil, tooManyNodes(lim.MaxNodes, prefix)
	}
	w := newWalker(lim, v, prefix)
	w.encoding, w.codecs, w.reveal = encoding, t.codecs(), o.reveal
	w.plain = !encoding && len(w.codecs) == 0
	out, _, err := w.value(v, t.t)
	if err == nil && secrets != nil {
		*secrets = w.secrets
	}
	w.release()
	if err != nil {
		return nil, err
	}
	return out, nil
}

// codecs returns the codecs of the type's schema, by id.
func (t Type) codecs() map[string]Codec {
	if t.s == nil {
		return nil
	}
	return t.s.codecs
}

func tooManyNodes(limit int, prefix []step) error {
	return &haus.Error{Code: haus.CodeTooManyNodes, Path: pathString(prefix),
		Message: fmt.Sprintf("the value is written as more than %d values, the node limit: its parts share one another", limit)}
}

// resolveLimits fills in the default limits and checks the depth limit.
func resolveLimits(l haus.Limits) (haus.Limits, error) {
	d := haus.DefaultLimits()
	pick := func(v, def int) int {
		if v <= 0 {
			return def
		}
		return v
	}
	r := haus.Limits{
		MaxDepth:        pick(l.MaxDepth, d.MaxDepth),
		MaxNumberLength: pick(l.MaxNumberLength, d.MaxNumberLength),
		MaxExponent:     pick(l.MaxExponent, d.MaxExponent),
		MaxStringLength: pick(l.MaxStringLength, d.MaxStringLength),
		MaxValueLength:  pick(l.MaxValueLength, d.MaxValueLength),
		MaxNodes:        pick(l.MaxNodes, d.MaxNodes),
	}
	if r.MaxDepth > haus.MaxSupportedDepth {
		return r, newError(haus.CodeUnsupportedDepth, "MaxDepth %d is more than the supported maximum, %d", r.MaxDepth, haus.MaxSupportedDepth)
	}
	return r, nil
}

// step is one step of a path (spec §15): a key, or an index.
type step struct {
	key   string
	index int // -1 for a key
}

// pathString writes a path from $: .key for an identifier, ["key"] with the
// key as a string in canonical form otherwise, [i] for an index.
func pathString(steps []step) string {
	var b strings.Builder
	b.WriteByte('$')
	for _, s := range steps {
		switch {
		case s.index >= 0:
			b.WriteByte('[')
			b.WriteString(strconv.Itoa(s.index))
			b.WriteByte(']')
		case isIdent(s.key):
			b.WriteByte('.')
			b.WriteString(s.key)
		default:
			b.WriteByte('[')
			b.Write(appendQuoted(nil, s.key))
			b.WriteByte(']')
		}
	}
	return b.String()
}

// walker decodes (or, encoding, checks) one value with a type.
type walker struct {
	lim      haus.Limits
	encoding bool
	reveal   bool // encoding writes secrets in full
	reading  bool // v is JSON read as by the import: schema-based JSON (§16.3)
	noRules  bool // the types' rules are not checked: a rule's examples (spec/rules.md §4.4)
	// parsed is set when v is what the parser read with lim: its raw parts
	// are within the limits.
	parsed bool
	// plain is set when decoding without codecs (not encoding, reading
	// JSON or writing): scalars decoded as they are take a shorter way.
	plain  bool
	codecs map[string]Codec
	root   haus.Value
	path   []step
	prefix int // steps of path before the root: a stream's index
	depth  int
	steps  int
	budget int
	// secrets are the places of the secrets decoded, after the prefix.
	secrets [][]step
	// writing (with encoding) also appends the value the walk returns to
	// b, in the compact or minimised layout, as it is checked (see
	// Type.Format); the returned values are then not built. Any error makes
	// the caller start again in two passes, which gives the exact error, so
	// a writing walk may give up wherever a check is easier to leave to them
	// (errTwoPasses).
	writing   bool
	minimised bool
	b         []byte
	// tooLong is set when a writing walk wrote a string, key, tag or byte
	// string longer than the string limit: the two passes report it.
	tooLong bool
}

// writeTag writes a tag, noting one longer than the string limit.
func (w *walker) writeTag(tag string) {
	if len(tag) > w.lim.MaxStringLength {
		w.tooLong = true
	}
	w.b = append(w.b, tag...)
}

// writeLength notes a string or key longer than the string limit, in code
// points.
func (w *walker) writeLength(s string) {
	if len(s) > w.lim.MaxStringLength && utf8.RuneCountInString(s) > w.lim.MaxStringLength {
		w.tooLong = true
	}
}

// errTwoPasses is what a writing walk gives up with where the value is
// left to Type.Encode and haus.FormatValue.
var errTwoPasses = errors.New("schema: left to encoding and writing in two passes")

// walkers keeps walkers for reuse, so that their paths and buffers don't
// grow anew for every value.
var walkers = sync.Pool{New: func() any { return new(walker) }}

// The most room a pooled walker's path and buffer may have.
const (
	maxPooledPath   = 1024
	maxPooledBuffer = 4 << 20
)

// newWalker returns a walker from the pool for a walk of root, its path
// starting with prefix.
func newWalker(lim haus.Limits, root haus.Value, prefix []step) *walker {
	w := walkers.Get().(*walker)
	path, b := w.path[:0], w.b[:0]
	if cap(path) < 16 {
		path = make([]step, 0, 16)
	}
	*w = walker{lim: lim, budget: budgetStart, root: root, path: append(path, prefix...), prefix: len(prefix), b: b}
	return w
}

// release returns w to the pool, without the values it refers to. w must
// not be used after.
func (w *walker) release() {
	if cap(w.path) > maxPooledPath || cap(w.b) > maxPooledBuffer {
		return
	}
	clear(w.path[:cap(w.path)])
	*w = walker{path: w.path[:0], b: w.b[:0]}
	walkers.Put(w)
}

func (w *walker) fail(code haus.ErrorCode, format string, args ...any) error {
	return &haus.Error{Code: code, Message: fmt.Sprintf(format, args...), Path: pathString(w.path)}
}

// ruleRejected is the error for a value the package's rule of inst rejected
// with err (spec/packages.md §6): rule-rejected, with the type's id and the
// rule's name, and the rule's reason as the message.
func (w *walker) ruleRejected(inst *instance, err error) error {
	return &haus.Error{Code: haus.CodeRuleRejected, Message: messageOf(err), Path: pathString(w.path),
		Type: inst.id, Rule: inst.ruleName}
}

// child decodes v with t one level deeper, at the step s.
func (w *walker) child(s step, v haus.Value, t *typ) (haus.Value, bool, error) {
	// A scalar decoded as it is takes a shorter way, with the same counts
	// (nest, value): nothing in it can fail or nest.
	if (w.plain || w.writing) && w.depth < w.lim.MaxDepth && w.steps < w.budget+stepsPerValue && !hasRule(t) {
		rt := resolve(t)
		var done bool
		if w.plain {
			done = plainScalar(v, rt)
		} else {
			done = w.writeScalar(v, rt)
		}
		if done {
			w.budget += stepsPerValue
			w.steps++
			return v, false, nil
		}
	}
	w.path = append(w.path, s)
	return w.nest(v, t, 1)
}

// hasRule reports whether t, or a named type it stands for, has a rule: a
// package's, or one in the rule language.
func hasRule(t *typ) bool {
	for x := t; x.kind == kRef; x = x.inst.body {
		if x.inst.rule != nil || x.inst.lang != nil {
			return true
		}
	}
	return false
}

// writeScalar writes v as encoding it with rt (resolved) and writing it
// does, if v is a plain scalar of rt (see plainScalar) within the limits,
// and reports whether it did.
func (w *walker) writeScalar(v haus.Value, rt *typ) bool {
	if !plainScalar(v, rt) {
		return false
	}
	switch v := v.(type) {
	case haus.String:
		w.writeLength(v.String())
		w.b = appendQuoted(w.b, v.String())
	case haus.Variant:
		w.writeTag(v.Tag().String())
	case haus.Number:
		text := v.String()
		if len(text) > w.lim.MaxNumberLength || strings.IndexByte(text, 'e') >= 0 {
			return false
		}
		w.b = append(w.b, text...)
	}
	return true
}

// plainScalar reports whether decoding v with rt (resolved) gives v itself
// without looking deeper: a string as a String, a tag of an enum (Bool,
// None of a Maybe), a number as a Decimal or as an integer that is written
// as one (not -0) and in range.
func plainScalar(v haus.Value, rt *typ) bool {
	switch v := v.(type) {
	case haus.String:
		return rt.kind == kString
	case haus.Variant:
		if v.Len() > 0 {
			return false
		}
		switch rt.kind {
		case kBool:
			return v.Tag().String() == "True" || v.Tag().String() == "False"
		case kMaybe:
			return v.Tag().String() == "None"
		case kVariant:
			c := rt.vrt.caseOf(v.Tag().String())
			return c != nil && c.payload == payloadNone
		}
	case haus.Number:
		switch rt.kind {
		case kDecimal:
			return true
		case kInt, kInt8, kInt16, kInt32, kInt64, kUInt8, kUInt16, kUInt32, kUInt64:
			return plainInteger(v.String(), rt.kind)
		}
	}
	return false
}

// plainInteger reports whether text is an integer of the type k, written as
// decoding writes it: decimal digits, a - only before a nonzero value.
func plainInteger(text string, k kind) bool {
	digits := text
	if text[0] == '-' {
		digits = text[1:]
	}
	if digits == "" || digits[0] == '0' && len(digits) > 1 {
		return false
	}
	for i := 0; i < len(digits); i++ {
		if c := digits[i]; c < '0' || c > '9' {
			return false
		}
	}
	if digits == "0" {
		return text == "0"
	}
	if k == kInt {
		return true
	}
	r := ranges[k]
	var err error
	switch {
	case r.signed:
		_, err = strconv.ParseInt(text, 10, r.bits)
	case text[0] == '-':
		return false
	default:
		_, err = strconv.ParseUint(text, 10, r.bits)
	}
	return err == nil
}

// nest decodes v with t one level deeper; on success it drops the last
// pop steps of the path.
func (w *walker) nest(v haus.Value, t *typ, pop int) (haus.Value, bool, error) {
	if w.depth >= w.lim.MaxDepth {
		return nil, false, w.fail(haus.CodeNestingTooDeep, "nesting deeper than %d levels", w.lim.MaxDepth)
	}
	w.budget += stepsPerValue
	w.depth++
	out, changed, err := w.value(v, t)
	w.depth--
	if err == nil {
		w.path = w.path[:len(w.path)-pop]
	}
	return out, changed, err
}

// value decodes v with t. changed is false when the result is v itself.
func (w *walker) value(v haus.Value, t *typ) (haus.Value, bool, error) {
	w.steps++
	if w.steps > w.budget {
		return nil, false, w.fail(haus.CodeStepBudget,
			"decode budget of %d steps exceeded (a schema doing more work than the input justifies)", w.budget)
	}
	rt := resolve(t)
	var (
		out     haus.Value
		changed bool
		err     error
	)
	if w.reading {
		out, err = w.readJSON(v, rt, t)
		changed = true
	} else {
		out, changed, err = w.resolved(v, rt, t)
	}
	if err == nil && w.depth >= w.lim.MaxDepth {
		if w.writing {
			return nil, false, errTwoPasses // out isn't built to look at
		}
		if emptyLevel(out) {
			// An empty record, array or record payload is a level, as when
			// parsing (spec §7), though it has nothing in it to nest.
			return nil, false, w.fail(haus.CodeNestingTooDeep, "nesting deeper than %d levels", w.lim.MaxDepth)
		}
	}
	if err != nil {
		return out, changed, err
	}
	// A type's rule is checked on the value the schema decoded, after its
	// parts and before any codec, also behind other names (spec/rules.md
	// §9.1, spec/packages.md §6).
	for x := t; x.kind == kRef; x = x.inst.body {
		if x.inst.lang != nil && !w.noRules {
			if w.writing {
				return nil, false, errTwoPasses // checked on the value encoded
			}
			if msg, bad := x.inst.lang.check(out); bad {
				if w.encoding {
					return nil, false, w.fail(haus.CodeCannotEncode, "%s is rejected by its rule: %s", x.inst.id, msg)
				}
				return nil, false, &haus.Error{Code: haus.CodeRuleRejected, Message: msg, Path: pathString(w.path), Type: x.inst.id}
			}
		}
		if x.inst.rule == nil {
			continue
		}
		if w.writing {
			return nil, false, errTwoPasses // checked on the value encoded
		}
		if rerr := x.inst.rule(out); rerr != nil {
			if w.encoding {
				return nil, false, w.fail(haus.CodeCannotEncode, "%s is rejected by its package's rule %s: %s",
					x.inst.id, x.inst.ruleName, messageOf(rerr))
			}
			return nil, false, w.ruleRejected(x.inst, rerr)
		}
	}
	if len(w.codecs) == 0 {
		return out, changed, nil
	}
	// A codec applies wherever its type occurs, also behind other names.
	for x := t; ; x = x.inst.body {
		if codec := codecFor(w.codecs, x); codec != nil {
			if out, changed, err = w.applyCodec(codec, out, changed); err != nil {
				return out, changed, err
			}
		}
		if x.kind != kRef {
			return out, changed, nil
		}
	}
}

// emptyLevel reports whether v is an empty record or array, or a variant
// with an empty record payload (Tag {}): a level of nesting with nothing
// below it.
func emptyLevel(v haus.Value) bool {
	switch v := v.(type) {
	case haus.Array:
		return v.Len() == 0
	case haus.Record:
		return v.Len() == 0
	case haus.Variant:
		r, ok := v.Payload()
		return ok && r.Len() == 0
	}
	return false
}

// separator writes the comma between two entries.
func (w *walker) separator() {
	if w.minimised {
		w.b = append(w.b, ',')
	} else {
		w.b = append(w.b, ", "...)
	}
}

// space writes a space in the compact layout.
func (w *walker) space() {
	if !w.minimised {
		w.b = append(w.b, ' ')
	}
}

// writeNumber writes a number literal, which must be within the number
// limit.
func (w *walker) writeNumber(text string) error {
	if len(text) > w.lim.MaxNumberLength {
		return errTwoPasses
	}
	w.b = append(w.b, text...)
	return nil
}

// payloadStart writes what comes between a tag and its one argument a:
// a space before a record payload in the compact layout, which the writers
// write as Tag { … }, and '(' before any other.
func (w *walker) payloadStart(a haus.Value) (record bool) {
	if _, ok := a.(haus.Record); ok {
		w.space()
		return true
	}
	w.b = append(w.b, '(')
	return false
}

func (w *walker) resolved(v haus.Value, rt, t *typ) (haus.Value, bool, error) {
	switch rt.kind {
	case kTime:
		return w.time(v, rt.name, t)
	case kArray:
		a, ok := v.(haus.Array)
		if !ok {
			return w.mismatch(v, t)
		}
		if w.writing {
			w.b = append(w.b, '[')
		}
		var out []haus.Value
		for i := range a.Len() {
			if w.writing && i > 0 {
				w.separator()
			}
			x := a.At(i)
			y, changed, err := w.child(step{index: i}, x, rt.elem)
			if err != nil {
				return nil, false, err
			}
			if changed && out == nil {
				out = make([]haus.Value, a.Len())
				for j := range i {
					out[j] = a.At(j)
				}
			}
			if out != nil {
				out[i] = y
			}
		}
		if w.writing {
			w.b = append(w.b, ']')
		}
		if out != nil {
			return arrayOwned(out), true, nil
		}
		return v, false, nil
	case kMap:
		r, ok := v.(haus.Record)
		if !ok {
			return w.mismatch(v, t)
		}
		return w.mapEntries(v, r, rt.elem)
	case kMaybe:
		x, ok := v.(haus.Variant)
		switch {
		case ok && x.Tag().String() == "None" && x.Len() == 0:
			if w.writing {
				w.writeTag("None")
			}
			return v, false, nil
		case ok && x.Tag().String() == "Some" && x.Len() == 1:
			var record bool
			if w.writing {
				w.writeTag("Some")
				record = w.payloadStart(x.Arg(0))
			}
			y, changed, err := w.child(step{index: 0}, x.Arg(0), rt.elem)
			if w.writing {
				if !record {
					w.b = append(w.b, ')')
				}
				return v, false, err
			}
			if err != nil || !changed {
				return v, false, err
			}
			return variantOwned("Some", []haus.Value{y}), true, nil
		}
		return nil, false, w.fail(notCase(v, "None", "Some"), "expected None or Some(…) (%s), found %s", describe(t), found(v))
	case kSecret:
		return w.secret(v, rt.elem)
	case kRecord:
		r, ok := v.(haus.Record)
		if !ok {
			return w.mismatch(v, t)
		}
		return w.record(v, r, rt.rec)
	case kVariant:
		return w.variant(v, rt.vrt, t)
	case kParam:
		if w.writing {
			return v, false, w.writeRaw(v)
		}
		return v, false, nil
	}
	return w.builtin(v, rt.kind, t)
}

func (w *walker) mismatch(v haus.Value, t *typ) (haus.Value, bool, error) {
	return nil, false, w.fail(haus.CodeTypeMismatch, "expected %s, found %s", describe(t), found(v))
}

// notCase is the code for a value that isn't one of the cases of a closed
// variant with the tags (Bool, Maybe): a known tag with the wrong payload, an
// unknown tag, or not a variant at all.
func notCase(v haus.Value, tags ...string) haus.ErrorCode {
	x, ok := v.(haus.Variant)
	switch {
	case !ok:
		return haus.CodeTypeMismatch
	case x.Tag().String() == tags[0] || x.Tag().String() == tags[1]:
		return haus.CodeWrongPayload
	}
	return haus.CodeUnknownTag
}

// secret decodes v as item, and replaces any error inside by one at the
// secret itself, with its type only (spec §15): messages quote values, keys
// and tags of the data, and paths may name keys. Decoding notes the
// secret's place, so that the result hides it ([Decoded]). Encoding and
// writing refuse it, unless the secrets are revealed (spec §15, "Encoding a
// secret").
func (w *walker) secret(v haus.Value, item *typ) (haus.Value, bool, error) {
	if (w.encoding || w.writing) && !w.reveal {
		return nil, false, w.fail(haus.CodeCannotEncode,
			"a value of a Secret type (%s), which is written only when secrets are revealed (RevealSecrets): the value is not shown", describe(item))
	}
	at := len(w.path)
	depth := w.depth
	out, changed, err := w.value(v, item)
	if err == errTwoPasses {
		return nil, false, err
	}
	if err != nil {
		w.path, w.depth = w.path[:at], depth
		return nil, false, w.fail(haus.CodeInvalidSecret, "expected %s (a Secret: the value is not shown)", describe(item))
	}
	if !w.encoding && !w.writing {
		w.secrets = append(w.secrets, append([]step(nil), w.path[w.prefix:]...))
	}
	return out, changed, nil
}

// limited checks a string, key, tag or byte string being encoded against
// the encoder's string limit (a value built in code is within the default
// one).
func (w *walker) limited(s string, code haus.ErrorCode, what string) error {
	if !w.encoding || w.parsed || len(s) <= w.lim.MaxStringLength {
		return nil
	}
	if n := utf8.RuneCountInString(s); n > w.lim.MaxStringLength {
		return w.fail(code, "a %s of %d characters, more than the limit of %d", what, n, w.lim.MaxStringLength)
	}
	return nil
}

func (w *walker) builtin(v haus.Value, k kind, t *typ) (haus.Value, bool, error) {
	switch k {
	case kAny:
		return w.raw(v)
	case kString:
		if s, ok := v.(haus.String); ok {
			if err := w.limited(s.String(), haus.CodeStringTooLong, "string"); err != nil {
				return nil, false, err
			}
			if w.writing {
				w.writeLength(s.String())
				w.b = appendQuoted(w.b, s.String())
			}
			return v, false, nil
		}
	case kBytes:
		if b, ok := v.(haus.Bytes); ok {
			if w.encoding && !w.parsed && 2*b.Len() > w.lim.MaxStringLength {
				return nil, false, w.fail(haus.CodeStringTooLong, "a byte string of %d bytes, more than the limit of %d characters", b.Len(), w.lim.MaxStringLength)
			}
			if w.writing {
				w.b = haus.AppendCanonical(w.b, b)
			}
			return v, false, nil
		}
	case kBool:
		if x, ok := v.(haus.Variant); ok {
			switch {
			case (x.Tag().String() == "True" || x.Tag().String() == "False") && x.Len() == 0:
				if w.writing {
					w.writeTag(x.Tag().String())
				}
				return v, false, nil
			case x.Tag().String() == "True" || x.Tag().String() == "False":
				return nil, false, w.fail(haus.CodeWrongPayload, "expected %s, found %s with a payload", describe(t), found(v))
			}
			return nil, false, w.fail(haus.CodeUnknownTag, "expected %s (True or False), found %s", describe(t), found(v))
		}
	case kFloat32, kFloat64:
		if x, ok := v.(haus.Variant); ok && x.Len() == 0 && (x.Tag().String() == "NaN" || x.Tag().String() == "Infinity" || x.Tag().String() == "NegInfinity") {
			if w.writing {
				w.writeTag(x.Tag().String())
			}
			return v, false, nil
		}
		if n, ok := v.(haus.Number); ok {
			return w.float(v, n, k)
		}
	case kDecimal:
		if n, ok := v.(haus.Number); ok {
			if err := w.number(v, n); err != nil {
				return nil, false, err
			}
			if w.writing {
				return v, false, w.writeNumber(n.String())
			}
			return v, false, nil
		}
	default: // the integer types
		if n, ok := v.(haus.Number); ok {
			return w.integer(v, n, k)
		}
	}
	return w.mismatch(v, t)
}

// number checks a number being encoded, v, against the encoder's number
// limits (a value built in code is within the default ones).
func (w *walker) number(v haus.Value, n haus.Number) error {
	if !w.encoding || w.parsed {
		return nil
	}
	// Within the length limit and without an exponent, it passes.
	if text := n.String(); len(text) <= w.lim.MaxNumberLength && strings.IndexByte(text, 'e') < 0 {
		return nil
	}
	if err := haus.CheckValue(v, w.lim); err != nil {
		return w.fail(codeOf(err), "%s", messageOf(err))
	}
	return nil
}

// ranges are the ranges of the fixed-size integer types.
var ranges = [...]struct {
	bits   int
	signed bool
}{
	kInt8: {8, true}, kInt16: {16, true}, kInt32: {32, true}, kInt64: {64, true},
	kUInt8: {8, false}, kUInt16: {16, false}, kUInt32: {32, false}, kUInt64: {64, false},
}

func (w *walker) integer(v haus.Value, n haus.Number, k kind) (haus.Value, bool, error) {
	if err := w.number(v, n); err != nil {
		return nil, false, err
	}
	text := n.String()
	digits := strings.TrimPrefix(text, "-")
	whole, zero := digits != "", true
	for i := 0; i < len(digits); i++ {
		c := digits[i]
		if c < '0' || c > '9' {
			whole = false
			break
		}
		zero = zero && c == '0'
	}
	if !whole {
		return nil, false, w.fail(haus.CodeNotAnInteger, "expected a whole number (%s), found %s", builtinNames[k], short(text))
	}
	if k != kInt {
		r := ranges[k]
		var err error
		switch {
		case zero:
		case r.signed:
			_, err = strconv.ParseInt(text, 10, r.bits)
		case text[0] == '-':
			err = strconv.ErrRange
		default:
			_, err = strconv.ParseUint(text, 10, r.bits)
		}
		if err != nil {
			lo, hi := intRange(r.bits, r.signed)
			return nil, false, w.fail(haus.CodeOutOfRange, "%s is out of range for %s (%s to %s)", short(text), builtinNames[k], lo, hi)
		}
	}
	if zero && text != "0" {
		if w.writing {
			return v, false, w.writeNumber("0")
		}
		return numberLit("0"), true, nil // -0 is 0 (spec §15)
	}
	if w.writing {
		return v, false, w.writeNumber(text)
	}
	return v, false, nil
}

func intRange(bits int, signed bool) (lo, hi string) {
	if signed {
		return strconv.FormatInt(-1<<(bits-1), 10), strconv.FormatInt(1<<(bits-1)-1, 10)
	}
	return "0", strconv.FormatUint(1<<bits-1, 10)
}

// float rounds a number to the nearest float of the type, directly from
// its exact decimal value, and writes it in its one spelling (spec §15).
func (w *walker) float(v haus.Value, n haus.Number, k kind) (haus.Value, bool, error) {
	if err := w.number(v, n); err != nil {
		return nil, false, err
	}
	bits := 64
	if k == kFloat32 {
		bits = 32
	}
	text := n.String()
	f := floats.Parse(text, bits)
	if math.IsInf(f, 0) {
		return nil, false, w.fail(haus.CodeOutOfRange, "%s is too large for %s", short(text), builtinNames[k])
	}
	if w.writing {
		start := len(w.b)
		w.b = floats.Append(w.b, f, bits)
		if len(w.b)-start > w.lim.MaxNumberLength {
			return nil, false, errTwoPasses
		}
		return v, false, nil
	}
	var buf [32]byte
	spelled := floats.Append(buf[:0], f, bits)
	if string(spelled) == text {
		return v, false, nil
	}
	return numberLit(string(spelled)), true, nil
}

// raw checks a value kept as it is (an Any, an unknown tag): within the
// limits (spec §9.8), at the depth it is at.
func (w *walker) raw(v haus.Value) (haus.Value, bool, error) {
	if w.parsed {
		// Values the parser read are within the limits they were read with.
		return v, false, nil
	}
	if err := w.rawLimits(v); err != nil {
		if w.writing {
			return nil, false, errTwoPasses
		}
		return nil, false, err
	}
	if w.writing {
		w.b = appendLine(w.b, v, w.minimised)
	}
	return v, false, nil
}

// rawLimits checks a raw value against the limits, its depth counted from
// the walk's.
func (w *walker) rawLimits(v haus.Value) error {
	lim := w.lim
	room := lim.MaxDepth - w.depth
	if room < 1 {
		if depthOf(v) > 0 {
			return w.fail(haus.CodeNestingTooDeep, "nesting deeper than %d levels", w.lim.MaxDepth)
		}
		room = 1
	}
	lim.MaxDepth = room
	err := haus.CheckValue(v, lim)
	if err == nil {
		return nil
	}
	e, ok := err.(*haus.Error)
	if !ok {
		return w.fail(haus.CodeTypeMismatch, "%v", err)
	}
	msg := e.Message
	if e.Code == haus.CodeNestingTooDeep {
		msg = fmt.Sprintf("nesting deeper than %d levels", w.lim.MaxDepth)
	}
	return &haus.Error{Code: e.Code, Message: msg, Path: pathString(w.path) + strings.TrimPrefix(e.Path, "$")}
}

// writeRaw writes a value the walk keeps as it is.
func (w *walker) writeRaw(v haus.Value) error {
	if err := w.rawLimits(v); err != nil {
		return errTwoPasses
	}
	w.b = appendLine(w.b, v, w.minimised)
	return nil
}

func (w *walker) time(v haus.Value, name string, t *typ) (haus.Value, bool, error) {
	x, ok := v.(haus.Variant)
	if !ok || x.Tag().String() != name {
		return w.mismatch(v, t)
	}
	var s haus.String
	if x.Len() == 1 {
		s, ok = x.Arg(0).(haus.String)
	}
	if x.Len() != 1 || !ok {
		return nil, false, w.fail(haus.CodeTypeMismatch, "write %s(\"…\") with one string", name)
	}
	if err := CheckTime(name, s.String()); err != nil {
		w.path = append(w.path, step{index: 0})
		return nil, false, w.fail(haus.CodeInvalidTime, "%v", err)
	}
	if w.writing {
		w.writeTag(name)
		w.b = append(w.b, '(')
		w.writeLength(s.String())
		w.b = appendQuoted(w.b, s.String())
		w.b = append(w.b, ')')
	}
	return v, false, nil
}

// key checks a key being encoded against the encoder's string limit.
func (w *walker) key(k string) error {
	if !w.encoding || w.parsed || len(k) <= w.lim.MaxStringLength {
		return nil
	}
	w.path = append(w.path, step{key: k, index: -1})
	err := w.limited(k, haus.CodeKeyTooLong, "key")
	w.path = w.path[:len(w.path)-1]
	return err
}

// writeKey writes the key of the next of a record's entries, the n-th (from
// 0): written as it is when quote is false, quoted otherwise.
func (w *walker) writeKey(n int, key string, quote bool) {
	if n > 0 {
		w.separator()
	} else {
		w.space()
	}
	w.writeLength(key)
	if quote {
		w.b = appendQuoted(w.b, key)
	} else {
		w.b = append(w.b, key...)
	}
	w.b = append(w.b, ':')
	w.space()
}

// writeClose closes a record of n entries, after its '{'.
func (w *walker) writeClose(n int) {
	if n > 0 {
		w.space()
	}
	w.b = append(w.b, '}')
}

func (w *walker) mapEntries(v haus.Value, r haus.Record, elem *typ) (haus.Value, bool, error) {
	fields := recordFields(r)
	if w.writing {
		w.b = append(w.b, '{')
	}
	var out []haus.Field
	for i := range fields {
		k := fields[i].Key
		if err := w.key(k); err != nil {
			return nil, false, err
		}
		if w.writing {
			w.writeKey(i, k, !isIdent(k))
		}
		y, changed, err := w.child(step{key: k, index: -1}, fields[i].Value, elem)
		if err != nil {
			return nil, false, err
		}
		if changed && out == nil {
			out = append(make([]haus.Field, 0, len(fields)), fields[:i]...)
		}
		if out != nil {
			out = append(out, haus.Field{Key: k, Value: y})
		}
	}
	if w.writing {
		w.writeClose(len(fields))
	}
	if out != nil {
		return recordOwned(out), true, nil
	}
	return v, false, nil
}

// missing returns the error for the fields of rt that r lacks, or nil.
func (w *walker) missing(r haus.Record, rt *recordType) error {
	var missing []string
	for i := range rt.fields {
		f := &rt.fields[i]
		if f.optional {
			continue
		}
		if _, ok := r.Get(f.key); !ok {
			missing = append(missing, quoteKey(f.key))
		}
	}
	if len(missing) == 0 {
		return nil
	}
	s := ""
	if len(missing) > 1 {
		s = "s"
	}
	if len(missing) > 5 {
		missing = append(missing[:5], "…")
	}
	return w.fail(haus.CodeMissingField, "missing field%s %s", s, strings.Join(missing, ", "))
}

// missingFirst returns the error for the fields of rt that r lacks, if it
// lacks any, instead of err, an error inside r (nil: none so far); at is
// the length of the path at r.
func (w *walker) missingFirst(r haus.Record, rt *recordType, at int, err error) error {
	if rt.required == 0 || err == errTwoPasses {
		return err
	}
	w.path = w.path[:at]
	if m := w.missing(r, rt); m != nil {
		return m
	}
	return err
}

// record decodes r, which is v, with rt. A record that lacks fields fails with
// missing-field before anything inside it is looked at: the fields are
// counted as they are decoded, and an error inside the record gives way to
// missing-field, at the record (path holds at steps there).
func (w *walker) record(v haus.Value, r haus.Record, rt *recordType) (haus.Value, bool, error) {
	at := len(w.path)
	fields := recordFields(r)
	if w.writing {
		w.b = append(w.b, '{')
	}
	var out []haus.Field
	required, written, next := 0, 0, 0
	for i := range fields {
		k := fields[i].Key
		f := rt.fieldAt(k, &next)
		if f == nil {
			if rt.closed {
				if err := w.missingFirst(r, rt, at, nil); err != nil {
					return nil, false, err
				}
				w.path = append(w.path, step{key: k, index: -1})
				return nil, false, w.fail(haus.CodeUnknownField, "%s is not a field of this closed record", quoteKey(k))
			}
			if out == nil && !w.writing {
				out = append(make([]haus.Field, 0, len(fields)), fields[:i]...)
			}
			continue
		}
		if err := w.key(k); err != nil {
			return nil, false, err
		}
		if !f.optional {
			required++
		}
		if w.writing {
			w.writeKey(written, f.written, false)
			written++
		}
		y, changed, err := w.child(step{key: k, index: -1}, fields[i].Value, f.typ)
		if err != nil {
			return nil, false, w.missingFirst(r, rt, at, err)
		}
		if changed && out == nil && !w.writing {
			out = append(make([]haus.Field, 0, len(fields)), fields[:i]...)
		}
		if out != nil {
			out = append(out, haus.Field{Key: k, Value: y})
		}
	}
	if required < rt.required {
		return nil, false, w.missing(r, rt)
	}
	if w.writing {
		w.writeClose(written)
		return v, false, nil
	}
	if out != nil {
		return recordOwned(out), true, nil
	}
	return v, false, nil
}

func (w *walker) variant(v haus.Value, vt *variantType, t *typ) (haus.Value, bool, error) {
	x, ok := v.(haus.Variant)
	if !ok {
		return w.mismatch(v, t)
	}
	tag := x.Tag().String()
	c := vt.caseOf(tag)
	if c == nil {
		if vt.open {
			return w.raw(v)
		}
		return nil, false, w.fail(haus.CodeUnknownTag, "%s is not allowed here: expected %s", quote(tag), tags(vt))
	}
	switch c.payload {
	case payloadNone:
		if x.Len() == 0 {
			if w.writing {
				w.writeTag(tag)
			}
			return v, false, nil
		}
		return nil, false, w.fail(haus.CodeWrongPayload, "%s takes no payload", tag)
	case payloadRecord, payloadNamed:
		r, ok := x.Payload()
		if !ok {
			return nil, false, w.fail(haus.CodeWrongPayload, "%s takes one argument, a record; found %s", tag, foundArgs(x))
		}
		if w.writing {
			w.writeTag(tag)
			w.space()
		}
		// Tag { … }: the record is at the variant's level and place.
		var (
			y       haus.Value
			changed bool
			err     error
		)
		if c.payload == payloadRecord {
			y, changed, err = w.record(r, r, c.rec)
		} else {
			y, changed, err = w.value(r, c.named)
		}
		if err != nil || !changed || w.writing {
			return v, false, err
		}
		return variantOwned(tag, []haus.Value{y}), true, nil
	}
	if len(c.items) != x.Len() {
		described := make([]string, len(c.items))
		for i, it := range c.items {
			described[i] = describe(it)
		}
		s := "s"
		if len(c.items) == 1 {
			s = ""
		}
		return nil, false, w.fail(haus.CodeWrongPayload, "%s takes %d argument%s (%s), found %d",
			tag, len(c.items), s, strings.Join(described, ", "), x.Len())
	}
	record := false
	if w.writing {
		w.writeTag(tag)
		if x.Len() == 1 {
			record = w.payloadStart(x.Arg(0))
		} else {
			w.b = append(w.b, '(')
		}
	}
	var out []haus.Value
	for i := range x.Len() {
		if w.writing && i > 0 {
			w.separator()
		}
		y, changed, err := w.child(step{index: i}, x.Arg(i), c.items[i])
		if err != nil {
			return nil, false, err
		}
		if changed && out == nil && !w.writing {
			out = make([]haus.Value, x.Len())
			for j := range i {
				out[j] = x.Arg(j)
			}
		}
		if out != nil {
			out[i] = y
		}
	}
	if w.writing {
		if !record {
			w.b = append(w.b, ')')
		}
		return v, false, nil
	}
	if out != nil {
		return variantOwned(tag, out), true, nil
	}
	return v, false, nil
}

func foundArgs(x haus.Variant) string {
	switch x.Len() {
	case 0:
		return "no payload"
	case 1:
		return found(x.Arg(0))
	}
	return fmt.Sprintf("%d arguments", x.Len())
}

// short is at most 30 characters of a number's text, for messages.
func short(text string) string {
	if utf8.RuneCountInString(text) > 30 {
		return text[:30] + "…"
	}
	return text
}

// found is a short description of a value, for messages.
func found(v haus.Value) string {
	switch v := v.(type) {
	case haus.String:
		if utf8.RuneCountInString(v.String()) > 20 {
			return "a string"
		}
		return "the string " + `"` + quote(v.String()) + `"`
	case haus.Number:
		return "the number " + short(v.String())
	case haus.Bytes:
		return "bytes"
	case haus.Array:
		return "an array"
	case haus.Record:
		return "a record"
	case haus.Variant:
		return "the tag " + quote(v.Tag().String())
	}
	return "nothing"
}
