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
	pathKeyShown = hooks.PathKeyForMessage.(func(string) string)
	cutPath      = hooks.CutPath.(func(string) string)
	overText     = hooks.OverText.(func(haus.Value, haus.Limits) error)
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
// limit, the limits that the numbers of raw values (an Any, an unknown tag)
// and of values encoded are checked against, and, when encoding, the text
// limit of the value written out; for [Type.Parse] and the JSON readers, the
// limits of the text read too. Zero fields take their defaults.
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
// the secret. A value a type's rule or a codec rejects is cannot-encode
// at the place of its type. With limits ([WithLimits]) lower than those the
// value was built with, it is checked against them: its depth, its numbers,
// and its length written out (text-too-long, at $).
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

// decode decodes v, and keeps where its secrets are.
func (t Type) decode(v haus.Value, o valueOptions, prefix []step) (Decoded, error) {
	var in *secretsIn
	out, err := t.walk(v, o, false, prefix, &in)
	if err != nil {
		return Decoded{}, err
	}
	return newDecoded(out, in), nil
}

func (t Type) run(v haus.Value, o valueOptions, encoding bool, prefix []step) (haus.Value, error) {
	return t.walk(v, o, encoding, prefix, nil)
}

func (t Type) walk(v haus.Value, o valueOptions, encoding bool, prefix []step, secrets **secretsIn) (haus.Value, error) {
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
	w := newWalker(lim, v, prefix)
	w.encoding, w.codecs, w.reveal = encoding, t.codecs(), o.reveal
	w.plain = !encoding && len(w.codecs) == 0
	out, _, err := w.value(v, t.t)
	if secrets != nil {
		*secrets = w.inside
	}
	w.release()
	if err != nil {
		return nil, err
	}
	if encoding {
		return out, atPrefix(overText(out, lim), prefix)
	}
	return out, nil
}

// atPrefix places err, an error at $ or nil, at prefix.
func atPrefix(err error, prefix []step) error {
	if e, ok := err.(*haus.Error); ok {
		e.Path = pathString(prefix)
	}
	return err
}

// codecs returns the codecs of the type's schema, by id.
func (t Type) codecs() map[string]Codec {
	if t.s == nil {
		return nil
	}
	return t.s.codecs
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
		MaxTextLength:   pick(l.MaxTextLength, d.MaxTextLength),
	}
	if l.MaxDepth < 0 || r.MaxDepth > haus.MaxSupportedDepth {
		return r, newError(haus.CodeUnsupportedDepth, "MaxDepth %d is outside the supported range, 0 (the default) to %d", l.MaxDepth, haus.MaxSupportedDepth)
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
func pathString(steps []step) string { return writePath(steps, false) }

// writePath is pathString, with long keys cut (spec §15) if cut.
func writePath(steps []step, cut bool) string {
	var b strings.Builder
	b.WriteByte('$')
	for _, s := range steps {
		switch {
		case s.index >= 0:
			b.WriteByte('[')
			b.WriteString(strconv.Itoa(s.index))
			b.WriteByte(']')
		case cut:
			b.WriteString(pathKeyShown(s.key))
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
	meter
	path  []step
	depth int
	// hiding is how many Secrets the walk is in: errors there are replaced
	// by one at the secret, so they say nothing (errHidden).
	hiding int
	// inside is where the secrets of the value just decoded are, nil if it
	// has none; nil again once its container has noted them.
	inside *secretsIn
	// writing (with encoding) also appends the value the walk returns to
	// b, in the compact or minimised layout, as it is checked (see
	// Type.Format); the returned values are then not built. Any error makes
	// the caller start again in two passes, which gives the exact error, so
	// a writing walk may give up wherever a check is easier to leave to them
	// (errTwoPasses).
	writing   bool
	minimised bool
	b         []byte
	// issues is set when errors are the issues of a check: long keys in
	// their paths are cut.
	issues bool
	slots  []int64 // for the types' rules (typeRule.check)
}

// errTwoPasses is what a writing walk gives up with where the value is
// left to Type.Encode and haus.FormatValue.
var errTwoPasses = errors.New("schema: left to encoding and writing in two passes")

// errHidden is an error inside a Secret.
var errHidden = errors.New("schema: an error inside a Secret")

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
	*w = walker{lim: withoutText(lim), meter: newMeter(root), path: append(path, prefix...), b: b}
	return w
}

// withoutText is the limits of a walk: the text limit isn't that of a part,
// but of the whole value encoded (Type.walk).
func withoutText(lim haus.Limits) haus.Limits {
	lim.MaxTextLength = math.MaxInt
	return lim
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
	if w.hiding > 0 {
		return errHidden
	}
	return &haus.Error{Code: code, Message: fmt.Sprintf(format, args...), Path: w.place()}
}

// place is the path of the walk, for an error.
func (w *walker) place() string { return writePath(w.path, w.issues) }

// child decodes v with t one level deeper, at the step s.
func (w *walker) child(s step, v haus.Value, t *typ) (haus.Value, bool, error) {
	// A scalar decoded as it is takes a shorter way, with the same counts
	// (value): nothing in it can fail or nest.
	if (w.plain || w.writing) && w.depth < w.lim.MaxDepth && ruled(t) == nil {
		rt := resolve(t)
		var done bool
		if w.plain {
			done = plainScalar(v, rt)
		} else {
			done = w.writeScalar(v, rt)
		}
		if done {
			w.steps += 1 + characters(v)
			return v, false, nil
		}
	}
	return w.part(s, v, t, 1)
}

// only is child for v, the only argument of a variant. A record is at the
// variant's level, Tag { … } being one (spec §7.3): record says whether what
// v decodes to is one.
func (w *walker) only(s step, v haus.Value, t *typ, record bool) (haus.Value, bool, error) {
	if record {
		return w.part(s, v, t, 0)
	}
	return w.child(s, v, t)
}

// part decodes v, in a container at the walk's place, with t at the step s,
// levels deeper.
func (w *walker) part(s step, v haus.Value, t *typ, levels int) (haus.Value, bool, error) {
	if w.depth >= w.lim.MaxDepth {
		return nil, false, w.tooDeep()
	}
	w.path = append(w.path, s)
	w.depth += levels
	out, changed, err := w.value(v, t)
	w.depth -= levels
	if err == nil {
		w.path = w.path[:len(w.path)-1]
	}
	return out, changed, err
}

// isRecord reports whether v is a record.
func isRecord(v haus.Value) bool {
	_, ok := v.(haus.Record)
	return ok
}

// tooDeep is the error for a value whose level is the first one too many.
func (w *walker) tooDeep() error {
	return w.fail(haus.CodeNestingTooDeep, "nesting deeper than %d levels", w.lim.MaxDepth)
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
		w.b = appendQuoted(w.b, v.String())
	case haus.Variant:
		w.b = append(w.b, v.Tag().String()...)
	case haus.Number:
		if !w.shortNumber(v) {
			return false
		}
		w.b = append(w.b, v.String()...)
	}
	return true
}

// plainScalar reports whether decoding v with rt (resolved) gives v itself
// without looking deeper: a string or a tag alone as an Any, a string as a
// String, a tag of an enum (Bool, None of a Maybe), a number as a Decimal, as
// an integer that is written as one (not -0) and in range, or as a float in
// its one spelling.
func plainScalar(v haus.Value, rt *typ) bool {
	switch v := v.(type) {
	case haus.String:
		return rt.kind == kString || rt.kind == kAny
	case haus.Variant:
		if v.Len() > 0 {
			return false
		}
		switch rt.kind {
		case kAny:
			return true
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
		case kFloat32:
			return floats.IsShortest(v.String(), 32)
		case kFloat64:
			return floats.IsShortest(v.String(), 64)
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

// value decodes v with t. changed is false when the result is v itself.
func (w *walker) value(v haus.Value, t *typ) (haus.Value, bool, error) {
	if !w.count(1 + characters(v)) {
		return nil, false, w.fail(haus.CodeStepBudget, "%s", w.exceeded())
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
		if depthOf(out) > 0 {
			// A level with nothing in it to nest is one too (spec §7.3): an
			// empty record or array, or a Date or Uuid, which JSON writes as
			// a string.
			return nil, false, w.tooDeep()
		}
	}
	if err != nil {
		return out, changed, err
	}
	// A type's rule is checked on the value the schema decoded, after its
	// parts and before any codec, also behind other names (spec/rules.md
	// §9.1). A codec applies wherever its type occurs, also behind other names.
	if inst := ruled(t); inst != nil && !w.noRules {
		if w.writing && inst.id != uuidID {
			// The rule sees the value encoded, which isn't built. A Uuid's
			// string is encoded as it is.
			return nil, false, errTwoPasses
		}
		msg, bad, steps := inst.lang.check(out, &w.slots)
		switch {
		case bad && w.writing:
			return nil, false, errTwoPasses
		case bad && w.hiding > 0:
			return nil, false, errHidden
		case bad && w.encoding:
			return nil, false, w.fail(haus.CodeCannotEncode, "%s is rejected by its rule: %s", quoteID(inst.id), msg)
		case bad:
			return nil, false, &haus.Error{Code: haus.CodeRuleRejected, Message: msg, Path: pathString(w.path), Type: inst.id}
		case !w.count(steps):
			return nil, false, w.fail(haus.CodeStepBudget, "%s", w.exceeded())
		}
	}
	if len(w.codecs) > 0 {
		err = w.applyCodecs(out, rt, t)
	}
	return out, changed, err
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
		var out items
		for i := range a.Len() {
			if w.writing && i > 0 {
				w.separator()
			}
			y, changed, err := w.child(step{index: i}, a.At(i), rt.elem)
			if err != nil {
				return nil, false, err
			}
			if changed {
				out.start(a.Len(), i, a.At)
			}
			out.set(i, y)
			if w.inside != nil {
				out.note(i, w)
			}
		}
		w.inside = out.secrets
		if w.writing {
			w.b = append(w.b, ']')
		}
		if out.values != nil {
			return arrayOwned(out.values), true, nil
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
				w.b = append(w.b, "None"...)
			}
			return v, false, nil
		case ok && x.Tag().String() == "Some" && x.Len() == 1:
			var record bool
			if w.writing {
				w.b = append(w.b, "Some"...)
				record = w.payloadStart(x.Arg(0))
			}
			y, changed, err := w.only(step{index: 0}, x.Arg(0), rt.elem, isRecord(x.Arg(0)))
			if w.writing {
				if !record {
					w.b = append(w.b, ')')
				}
				return v, false, err
			}
			w.inside = w.inside.below(0)
			if err != nil || !changed {
				return v, false, err
			}
			return variantOwned("Some", []haus.Value{y}), true, nil
		}
		return nil, false, w.fail(notCase(v, "None", "Some"), "expected None or Some(…) (%s), found %s", describe(t), foundFor(v, rt))
	case kSecret:
		return w.secret(v, rt.elem)
	case kRecord:
		r, ok := v.(haus.Record)
		if !ok {
			return w.mismatch(v, t)
		}
		return w.record(v, r, rt.rec)
	case kVariant:
		return w.variant(v, rt, t)
	case kParam:
		if w.writing {
			return v, false, w.writeRaw(v)
		}
		return v, false, nil
	}
	return w.builtin(v, rt.kind, t)
}

func (w *walker) mismatch(v haus.Value, t *typ) (haus.Value, bool, error) {
	return nil, false, w.fail(haus.CodeTypeMismatch, "expected %s, found %s", describe(t), foundFor(v, t))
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
// and tags of the data, and paths may name keys. Decoding notes that the
// value is a secret, so that the result hides it ([Decoded]). Encoding and
// writing refuse it, unless the secrets are revealed (spec §15, "Encoding a
// secret").
func (w *walker) secret(v haus.Value, item *typ) (haus.Value, bool, error) {
	if (w.encoding || w.writing) && !w.reveal {
		return nil, false, w.fail(haus.CodeCannotEncode,
			"a value of a Secret type (%s), which is written only when secrets are revealed (RevealSecrets): the value is not shown", describe(item))
	}
	at, depth := len(w.path), w.depth
	w.hiding++
	w.steps -= characters(v) // read once, however many Secrets are around it
	out, changed, err := w.value(v, item)
	w.hiding--
	switch {
	case err == errTwoPasses:
		return nil, false, err
	case err != nil:
		w.path, w.depth = w.path[:at], depth
		return nil, false, w.fail(haus.CodeInvalidSecret, "expected %s (a Secret: the value is not shown)", describe(item))
	}
	w.inside = isSecret
	return out, changed, nil
}

func (w *walker) builtin(v haus.Value, k kind, t *typ) (haus.Value, bool, error) {
	switch k {
	case kAny:
		return w.raw(v)
	case kString:
		if s, ok := v.(haus.String); ok {
			if w.writing {
				w.b = appendQuoted(w.b, s.String())
			}
			return v, false, nil
		}
	case kBytes:
		if b, ok := v.(haus.Bytes); ok {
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
					w.b = append(w.b, x.Tag().String()...)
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
				w.b = append(w.b, x.Tag().String()...)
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
	if !w.encoding || w.parsed || w.shortNumber(n) {
		return nil
	}
	if err := haus.CheckValue(v, w.lim); err != nil {
		return w.fail(codeOf(err), "%s", messageOf(err))
	}
	return nil
}

// shortNumber reports whether n is surely within the number limits: within
// the length limit, and without an exponent.
func (w *walker) shortNumber(n haus.Number) bool {
	text := n.String()
	return len(text) <= w.lim.MaxNumberLength && strings.IndexByte(text, 'e') < 0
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
	var buf [32]byte
	spelled := buf[:0]
	if floats.IsShortest(text, bits) {
		// Most floats are written in their spelling already, which tells at a
		// glance for short plain decimals: no rounding to do (spec §15).
		spelled = append(spelled, text...)
	} else {
		f := floats.Parse(text, bits)
		if math.IsInf(f, 0) {
			return nil, false, w.fail(haus.CodeOutOfRange, "%s is too large for %s", short(text), builtinNames[k])
		}
		spelled = floats.Append(spelled, f, bits)
	}
	if w.writing {
		w.b = append(w.b, spelled...)
		if len(spelled) > w.lim.MaxNumberLength {
			return nil, false, errTwoPasses
		}
		return v, false, nil
	}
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
	switch v := v.(type) {
	case haus.String, haus.Bytes:
		return nil // the limits of a walk have none for these (withoutText)
	case haus.Number:
		if w.shortNumber(v) {
			return nil
		}
	}
	lim := w.lim
	room := lim.MaxDepth - w.depth
	if room < 1 {
		if depthOf(v) > 0 {
			return w.tooDeep()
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
	if w.hiding > 0 {
		return errHidden
	}
	inside := e.Path
	if w.issues {
		inside = cutPath(inside)
	}
	return &haus.Error{Code: e.Code, Message: msg, Path: w.place() + strings.TrimPrefix(inside, "$")}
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
	w.countTime(s.String())
	if err := timeProblem(timeRule(name), name, s.String()); err != nil {
		w.path = append(w.path, step{index: 0})
		return nil, false, w.fail(haus.CodeInvalidTime, "%v", err)
	}
	if w.writing {
		w.b = append(w.b, name...)
		w.b = append(w.b, '(')
		w.b = appendQuoted(w.b, s.String())
		w.b = append(w.b, ')')
	}
	return v, false, nil
}

// writeKey writes the key of the next of a record's entries, the n-th (from
// 0): written as it is when quote is false, quoted otherwise.
func (w *walker) writeKey(n int, key string, quote bool) {
	if n > 0 {
		w.separator()
	} else {
		w.space()
	}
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
	var out entries
	for i := range fields {
		k := fields[i].Key
		w.steps += int64(len(k))
		if w.writing {
			w.writeKey(i, k, !isIdent(k))
		}
		y, changed, err := w.child(step{key: k, index: -1}, fields[i].Value, elem)
		if err != nil {
			return nil, false, err
		}
		if changed {
			out.start(fields, i)
		}
		out.add(k, y)
		if w.inside != nil {
			out.note(i, w)
		}
	}
	w.inside = out.secrets
	if w.writing {
		w.writeClose(len(fields))
	}
	if out.fields != nil {
		return recordOwned(out.fields), true, nil
	}
	return v, false, nil
}

// absent calls yield with each field that rt requires and r lacks, until it
// returns false. It looks at one more field than r has for each it finds.
func (rt *recordType) absent(r haus.Record, yield func(f *fieldType) bool) {
	for _, i := range rt.required {
		f := &rt.fields[i]
		if _, ok := r.Get(f.key); !ok && !yield(f) {
			return
		}
	}
}

// missing returns the error for the fields of rt that r lacks, or nil.
func (w *walker) missing(r haus.Record, rt *recordType) error {
	const shown = 5
	var missing []string
	rt.absent(r, func(f *fieldType) bool {
		missing = append(missing, quoteKey(f.key))
		return len(missing) <= shown
	})
	s := "s"
	switch {
	case len(missing) == 0:
		return nil
	case len(missing) == 1:
		s = ""
	case len(missing) > shown:
		missing[shown] = "…"
	}
	return w.fail(haus.CodeMissingField, "missing field%s %s", s, strings.Join(missing, ", "))
}

// missingFirst returns the error for the fields of rt that r lacks, if it
// lacks any, instead of err, an error inside r (nil: none so far); at is
// the length of the path at r.
func (w *walker) missingFirst(r haus.Record, rt *recordType, at int, err error) error {
	if len(rt.required) == 0 || err == errTwoPasses {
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
	var out entries
	required, listed, next := 0, 0, 0
	for i := range fields {
		k := fields[i].Key
		w.steps += int64(len(k))
		f := rt.fieldAt(k, &next)
		if f == nil {
			if rt.closed {
				if err := w.missingFirst(r, rt, at, nil); err != nil {
					return nil, false, err
				}
				w.path = append(w.path, step{key: k, index: -1})
				return nil, false, w.fail(haus.CodeUnknownField, "%s is not a field of this closed record", quoteKey(k))
			}
			if !w.writing {
				out.start(fields, i)
			}
			continue
		}
		if !f.optional {
			required++
		}
		if w.writing {
			w.writeKey(listed, f.written, false)
		}
		y, changed, err := w.child(step{key: k, index: -1}, fields[i].Value, f.typ)
		if err != nil {
			return nil, false, w.missingFirst(r, rt, at, err)
		}
		if changed && !w.writing {
			out.start(fields, i)
		}
		out.add(k, y)
		if w.inside != nil {
			out.note(listed, w)
		}
		listed++
	}
	if required < len(rt.required) {
		return nil, false, w.missing(r, rt)
	}
	w.inside = out.secrets
	if w.writing {
		w.writeClose(listed)
		return v, false, nil
	}
	if out.fields != nil {
		return recordOwned(out.fields), true, nil
	}
	return v, false, nil
}

func (w *walker) variant(v haus.Value, rt, t *typ) (haus.Value, bool, error) {
	vt := rt.vrt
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
		return nil, false, w.fail(haus.CodeUnknownTag, "%s is not allowed here: expected %s", tagFor(tag, rt), tags(vt))
	}
	switch c.payload {
	case payloadNone:
		if x.Len() == 0 {
			if w.writing {
				w.b = append(w.b, tag...)
			}
			return v, false, nil
		}
		return nil, false, w.fail(haus.CodeWrongPayload, "%s takes no payload", tagFor(tag, rt))
	case payloadRecord, payloadNamed:
		r, ok := x.Payload()
		if !ok {
			return nil, false, w.fail(haus.CodeWrongPayload, "%s takes one argument, a record; found %s", tagFor(tag, rt), foundArgs(x, rt))
		}
		if w.writing {
			w.b = append(w.b, tag...)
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
		w.inside = w.inside.below(0)
		if err != nil || !changed || w.writing {
			return v, false, err
		}
		return variantOwned(tag, []haus.Value{y}), true, nil
	}
	if len(c.items) != x.Len() {
		return nil, false, w.fail(haus.CodeWrongPayload, "%s, found %d", c.takes(tagFor(tag, rt)), x.Len())
	}
	record := false
	if w.writing {
		w.b = append(w.b, tag...)
		if x.Len() == 1 {
			record = w.payloadStart(x.Arg(0))
		} else {
			w.b = append(w.b, '(')
		}
	}
	var out items
	for i := range x.Len() {
		if w.writing && i > 0 {
			w.separator()
		}
		y, changed, err := w.only(step{index: i}, x.Arg(i), c.items[i], x.Len() == 1 && isRecord(x.Arg(i)))
		if err != nil {
			return nil, false, err
		}
		if changed && !w.writing {
			out.start(x.Len(), i, x.Arg)
		}
		out.set(i, y)
		if w.inside != nil {
			out.note(i, w)
		}
	}
	w.inside = out.secrets
	if w.writing {
		if !record {
			w.b = append(w.b, ')')
		}
		return v, false, nil
	}
	if out.values != nil {
		return variantOwned(tag, out.values), true, nil
	}
	return v, false, nil
}

// takes says what a case with positional arguments takes, for messages: tag
// takes 2 arguments (Int, String).
func (c *caseType) takes(tag string) string {
	const shown = 5
	described := make([]string, 0, shown+1)
	for i, it := range c.items {
		if i == shown {
			described = append(described, "…")
			break
		}
		described = append(described, describe(it))
	}
	s := "s"
	if len(c.items) == 1 {
		s = ""
	}
	return fmt.Sprintf("%s takes %d argument%s (%s)", tag, len(c.items), s, strings.Join(described, ", "))
}

// items is the values decoded of an array or a payload: those of the input
// until one changes, from which on values has all.
type items struct {
	values  []haus.Value
	secrets *secretsIn
}

// start has values from the i-th of n on, the ones before it as they are
// (at gives them).
func (x *items) start(n, i int, at func(int) haus.Value) {
	if x.values != nil {
		return
	}
	x.values = make([]haus.Value, n)
	for j := range i {
		x.values[j] = at(j)
	}
}

func (x *items) set(i int, v haus.Value) {
	if x.values != nil {
		x.values[i] = v
	}
}

// note notes the secrets in the i-th value, just decoded: w.inside, not nil.
func (x *items) note(i int, w *walker) {
	x.secrets = x.secrets.with(i, w.inside)
	w.inside = nil
}

// entries is the fields decoded of a record, as [items] is of an array.
type entries struct {
	fields  []haus.Field
	secrets *secretsIn
}

func (x *entries) start(fields []haus.Field, i int) {
	if x.fields == nil {
		x.fields = append(make([]haus.Field, 0, len(fields)), fields[:i]...)
	}
}

func (x *entries) add(k string, v haus.Value) {
	if x.fields != nil {
		x.fields = append(x.fields, haus.Field{Key: k, Value: v})
	}
}

// note is [items.note] for the i-th field.
func (x *entries) note(i int, w *walker) {
	x.secrets = x.secrets.with(i, w.inside)
	w.inside = nil
}

func foundArgs(x haus.Variant, t *typ) string {
	switch x.Len() {
	case 0:
		return "no payload"
	case 1:
		return foundFor(x.Arg(0), t)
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

// foundFor is found for a value that isn't one of t. Where t has a Secret
// below it, the value may be that secret, given without what is around it, so
// only its kind is said (spec §15, "Secrets").
func foundFor(v haus.Value, t *typ) string {
	if !resolve(t).private {
		return found(v)
	}
	switch v.(type) {
	case haus.String:
		return "a string"
	case haus.Number:
		return "a number"
	case haus.Variant:
		return "a variant"
	}
	return found(v)
}

// tagFor is a tag of a value that isn't one of t, for messages (see
// foundFor).
func tagFor(tag string, t *typ) string {
	if t.private {
		return "this tag"
	}
	return quote(tag)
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
