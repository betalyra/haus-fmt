package schema

import (
	"bytes"
	"encoding/base64"
	"fmt"
	"io"
	"iter"
	"strings"
	"unicode/utf8"

	haus "github.com/betalyra/haus-fmt/go"
	"github.com/betalyra/haus-fmt/go/internal/hooks"
)

// Schema-based JSON (spec §16.3): the values of a type written as the JSON
// a JSON consumer expects, and read back with the type. Reading parses the
// JSON as the import does (§16.1) and walks that value with the type, as
// decoding walks haus values (§15), so that every rule of decoding, the
// work budget, the types' rules and codecs apply alike; the result is the
// decoded value, the one an encoder writes back.

var (
	parseSchemaJSON      = hooks.ParseSchemaJSON.(func(string, haus.Limits, bool) (haus.Value, error))
	selfDescribing       = hooks.SelfDescribing.(func(haus.Value, haus.Limits, int, string) (haus.Value, error))
	selfDescribingArgs   = hooks.SelfDescribingArgs.(func(string, haus.Value, haus.Limits, int, string) (haus.Value, error))
	appendSelfDescribing = hooks.AppendSelfDescribing.(func([]byte, haus.Value) []byte)
	selfDescribingTo     = hooks.SelfDescribingTo.(func(io.Writer, haus.Value) error)
	appendJSONString     = hooks.AppendJSONString.(func([]byte, string) []byte)
	jsonLines            = hooks.JSONLines.(func(io.Reader, haus.Limits, func(string, int) (haus.Value, error)) iter.Seq2[haus.Value, error])
)

var (
	noneValue haus.Value = variantOwned("None", nil)
	nanValue  haus.Value = variantOwned("NaN", nil)
	infValue  haus.Value = variantOwned("Infinity", nil)
	ninfValue haus.Value = variantOwned("NegInfinity", nil)
)

// ── the API ──────────────────────────────────────────────────

// ToJSON writes v as the type's schema-based JSON (spec §16.3), on one line
// without spaces. v is checked and encoded as [Type.Encode] does first, so
// a secret is written only with [RevealSecrets]; what an open record
// doesn't list is left out. A value of a record case with a field named
// _tag or _args has no schema-based form (no-json-form).
func (t Type) ToJSON(v haus.Value, opts ...ValueOption) ([]byte, error) {
	return t.AppendJSON(nil, v, opts...)
}

// AppendJSON appends the schema-based JSON of v to dst (see [Type.ToJSON]).
func (t Type) AppendJSON(dst []byte, v haus.Value, opts ...ValueOption) ([]byte, error) {
	out, err := t.run(v, valueOptionsOf(opts), true, nil)
	if err != nil {
		return dst, err
	}
	jw := jsonWriter{b: dst}
	if err := jw.value(out, t.t); err != nil {
		return dst, err
	}
	return jw.b, nil
}

// JSONTo writes the schema-based JSON of v to w in pieces (see
// [Type.ToJSON]): besides the value, it holds memory only for the open
// brackets. A value without such a form (no-json-form) is found on the way,
// so w has then got what is before it.
func (t Type) JSONTo(w io.Writer, v haus.Value, opts ...ValueOption) error {
	out, err := t.run(v, valueOptionsOf(opts), true, nil)
	if err != nil {
		return err
	}
	jw := jsonWriter{sink: w}
	if err := jw.value(out, t.t); err != nil {
		return err
	}
	return jw.empty()
}

// FromJSON reads the type's schema-based JSON (spec §16.3), and returns the
// decoded value: what [Type.Decode] gives for the haus value the JSON stands
// for. The rules of decoding apply (§15): open records ignore members they
// don't list, a tag an open variant doesn't list reads as an unknown value.
// Errors in the JSON text have its position; errors in the value have the
// path of the JSON member, such as $.items[2].price. The text limit
// ([WithLimits]) is that of the JSON text, and the other limits apply to the
// value read (spec §16, "Limits"); the JSON nesting is limited to 4·d+1 for
// the depth limit d.
func (t Type) FromJSON(data []byte, opts ...ValueOption) (Decoded, error) {
	lim, err := resolveLimits(valueOptionsOf(opts).limits)
	if err != nil {
		return Decoded{}, err
	}
	return t.fromJSON(string(data), lim, true, nil)
}

func (t Type) fromJSON(text string, lim haus.Limits, skipBOM bool, prefix []step) (Decoded, error) {
	if t.t == nil {
		return Decoded{}, newError(haus.CodeUnknownType, "a zero Type: get one with Schema.Type")
	}
	j, err := parseSchemaJSON(text, lim, skipBOM)
	if err != nil {
		return Decoded{}, err
	}
	w := newWalker(lim, j, prefix)
	w.reading, w.codecs = true, t.codecs()
	out, _, err := w.value(j, t.t)
	secrets := w.inside
	w.release()
	if err != nil {
		return Decoded{}, err
	}
	return newDecoded(out, secrets), nil
}

// ToJSONLines writes values as JSON Lines (spec §16, "Streams"): the
// schema-based JSON of each, followed by a line feed. For a Stream
// definition each value is one of the stream. An error's path starts with
// the value's index, $[3].total.
func (t Type) ToJSONLines(values []haus.Value, opts ...ValueOption) ([]byte, error) {
	var out []byte
	for i, v := range values {
		var err error
		if out, err = t.AppendJSON(out, v, opts...); err != nil {
			return nil, atIndex(err, i)
		}
		out = append(out, '\n')
	}
	return out, nil
}

// JSONLinesTo writes what [Type.ToJSONLines] gives to w, in pieces: the
// values before one that can't be written are written.
func (t Type) JSONLinesTo(w io.Writer, values []haus.Value, opts ...ValueOption) error {
	for i, v := range values {
		if err := t.JSONTo(w, v, opts...); err != nil {
			return atIndex(err, i)
		}
		if _, err := w.Write([]byte{'\n'}); err != nil {
			return err
		}
	}
	return nil
}

// FromJSONLines reads a whole text of JSON Lines with the type (see
// [Type.ReadJSONLines]): every value, or the first error.
func (t Type) FromJSONLines(data []byte, opts ...ValueOption) ([]Decoded, error) {
	var out []Decoded
	for v, err := range t.ReadJSONLines(bytes.NewReader(data), opts...) {
		if err != nil {
			return nil, err
		}
		out = append(out, v)
	}
	return out, nil
}

// ReadJSONLines reads JSON Lines from r (spec §16, "Streams"), each line
// the schema-based JSON of a value of the type (of a stream's value, for a
// Stream definition). It holds one line at a time, of at most the characters
// of the text limit. Errors in a line's
// text have the line's number; errors in a value have a path that starts
// with its index, $[3].total. The iteration stops after the first error.
func (t Type) ReadJSONLines(r io.Reader, opts ...ValueOption) iter.Seq2[Decoded, error] {
	lim, err := resolveLimits(valueOptionsOf(opts).limits)
	if err != nil {
		return func(yield func(Decoded, error) bool) { yield(Decoded{}, err) }
	}
	return func(yield func(Decoded, error) bool) {
		// The lines are read as values that hold the decoded ones; secrets
		// are carried beside them.
		var last Decoded
		for _, err := range jsonLines(r, lim, func(line string, i int) (haus.Value, error) {
			d, err := t.fromJSON(line, lim, i == 0, nil)
			last = d
			return d.Reveal(), err
		}) {
			if !yield(last, err) || err != nil {
				return
			}
		}
	}
}

// atIndex puts the index of a stream's value before an error's path.
func atIndex(err error, i int) error {
	e, ok := err.(*haus.Error)
	if !ok {
		return err
	}
	c := *e
	p := strings.TrimPrefix(c.Path, "$")
	c.Path = pathString([]step{{index: i}}) + p
	return &c
}

// ── reading ──────────────────────────────────────────────────

// uuidID is the id of std/uuid's type, whose schema-based JSON is its string.
const uuidID = "std/uuid#Uuid"

// isStdUUID reports whether t is std/uuid's Uuid, also behind other names.
func isStdUUID(t *typ) bool { return t.kind == kRef && t.inst.last.id == uuidID }

// readJSON reads the JSON j (as the import reads it) with the type t, whose
// resolved form is rt.
func (w *walker) readJSON(j haus.Value, rt, t *typ) (haus.Value, error) {
	if isStdUUID(t) {
		s, ok := j.(haus.String)
		if !ok {
			return w.jsonMismatch(j, t, "a string")
		}
		return variantOwned("Uuid", []haus.Value{s}), nil
	}
	switch rt.kind {
	case kString:
		if s, ok := j.(haus.String); ok {
			return s, nil
		}
		return w.jsonMismatch(j, t, "a string")
	case kTime:
		s, ok := j.(haus.String)
		if !ok {
			return w.jsonMismatch(j, t, "a string")
		}
		w.countTime(s.String())
		if err := timeProblem(timeRule(rt.name), rt.name, s.String()); err != nil {
			return nil, w.fail(haus.CodeInvalidTime, "%v", err)
		}
		return variantOwned(rt.name, []haus.Value{s}), nil
	case kBytes:
		s, ok := j.(haus.String)
		if !ok {
			return w.jsonMismatch(j, t, "a string in base64 with padding")
		}
		b, ok := fromBase64(s.String())
		if !ok {
			return nil, w.fail(haus.CodeInvalidBase64, "expected base64 with padding (RFC 4648 §4), found %s", describeJSON(j))
		}
		return bytesOf(b), nil
	case kBool:
		if x, ok := j.(haus.Variant); ok && (x.Tag().String() == "True" || x.Tag().String() == "False") {
			return j, nil
		}
		return w.jsonMismatch(j, t, "true or false")
	case kInt8, kInt16, kInt32, kUInt8, kUInt16, kUInt32:
		if n, ok := j.(haus.Number); ok {
			out, _, err := w.integer(n, n, rt.kind)
			return out, err
		}
		return w.jsonMismatch(j, t, "a number")
	case kInt, kInt64, kUInt64:
		if s, ok := j.(haus.String); ok {
			return w.intString(s.String(), rt.kind)
		}
		return w.jsonMismatch(j, t, "a string of a decimal integer")
	case kFloat32, kFloat64:
		switch x := j.(type) {
		case haus.Number:
			out, _, err := w.float(j, x, rt.kind)
			return out, err
		case haus.String:
			switch x.String() {
			case "NaN":
				return nanValue, nil
			case "Infinity":
				return infValue, nil
			case "-Infinity":
				return ninfValue, nil
			}
		}
		return w.jsonMismatch(j, t, `a number, "NaN", "Infinity" or "-Infinity"`)
	case kDecimal:
		if s, ok := j.(haus.String); ok {
			return w.decimalString(s.String())
		}
		return w.jsonMismatch(j, t, "a string of a number")
	case kAny:
		return selfDescribing(j, w.lim, w.depth, pathString(w.path))
	case kArray:
		a, ok := j.(haus.Array)
		if !ok {
			return w.jsonMismatch(j, t, "an array")
		}
		out := items{values: make([]haus.Value, a.Len())}
		for i, x := range a.All() {
			y, _, err := w.child(step{index: i}, x, rt.elem)
			if err != nil {
				return nil, err
			}
			out.set(i, y)
			if w.inside != nil {
				out.note(i, w)
			}
		}
		w.inside = out.secrets
		return arrayOwned(out.values), nil
	case kMap:
		r, ok := j.(haus.Record)
		if !ok {
			return w.jsonMismatch(j, t, "an object")
		}
		out := entries{fields: make([]haus.Field, 0, r.Len())}
		for k, x := range r.All() {
			w.steps += int64(len(k))
			y, _, err := w.child(step{key: k, index: -1}, x, rt.elem)
			if err != nil {
				return nil, err
			}
			out.add(k, y)
			if w.inside != nil {
				out.note(len(out.fields)-1, w)
			}
		}
		w.inside = out.secrets
		return recordOwned(out.fields), nil
	case kMaybe:
		return w.readMaybe(j, rt, t)
	case kSecret:
		out, _, err := w.secret(j, rt.elem)
		return out, err
	case kRecord:
		r, ok := j.(haus.Record)
		if !ok {
			return w.jsonMismatch(j, t, "an object")
		}
		return w.readRecord(r, rt.rec, false)
	case kVariant:
		return w.readVariant(j, rt, t)
	}
	// A type parameter: only in the template of a generic type, which
	// values aren't read with.
	return j, w.imported(j, w.depth)
}

func (w *walker) jsonMismatch(j haus.Value, t *typ, form string) (haus.Value, error) {
	return nil, w.fail(haus.CodeTypeMismatch, "expected %s (%s), found %s", describe(t), form, jsonFor(j, t))
}

// jsonFor is describeJSON for JSON that isn't a value of t: only its kind if
// it may be a secret (see foundFor).
func jsonFor(j haus.Value, t *typ) string {
	if resolve(t).private {
		switch j.(type) {
		case haus.String:
			return "a string"
		case haus.Number:
			return "a number"
		}
	}
	return describeJSON(j)
}

// intString reads Int, Int64 and UInt64, written as a string of a decimal
// integer: -?(0|[1-9][0-9]*), "-0" being 0.
func (w *walker) intString(s string, k kind) (haus.Value, error) {
	if !isDecimalInteger(s) {
		code := haus.CodeInvalidNumber
		if isJSONNumber(s) {
			code = haus.CodeNotAnInteger
		}
		return nil, w.fail(code, "expected a decimal integer in a string (%s), found %s", builtinNames[k], quote(shortText(s)))
	}
	// A sized type checks its range: a number too long for the limit is out
	// of range for it.
	if k == kInt && len(s) > w.lim.MaxNumberLength {
		return nil, w.fail(haus.CodeNumberTooLong, "a number of %d characters, more than the limit of %d", len(s), w.lim.MaxNumberLength)
	}
	n := numberLit(s)
	out, _, err := w.integer(n, n, k)
	return out, err
}

// decimalString reads a Decimal: a JSON number literal in a string,
// normalized (spec §2).
func (w *walker) decimalString(s string) (haus.Value, error) {
	if !isJSONNumber(s) {
		return nil, w.fail(haus.CodeInvalidNumber, "expected a number literal in a string (Decimal), found %s", quote(shortText(s)))
	}
	n := numberLit(normalizeJSONNumber(s))
	if err := haus.CheckValue(n, w.lim); err != nil {
		return nil, w.fail(codeOf(err), "%s", messageOf(err))
	}
	return n, nil
}

func (w *walker) readMaybe(j haus.Value, rt, t *typ) (haus.Value, error) {
	if rt.jsonNull {
		if isNull(j) {
			return noneValue, nil
		}
		// Some(x) is a level that the JSON doesn't show.
		if w.depth >= w.lim.MaxDepth {
			return nil, w.tooDeep()
		}
		levels := 1
		if givesRecord(j, rt.elem) {
			levels = 0
		}
		w.depth += levels
		y, _, err := w.value(j, rt.elem)
		w.depth -= levels
		if err != nil {
			return nil, err
		}
		w.inside = w.inside.below(0)
		return variantOwned("Some", []haus.Value{y}), nil
	}
	r, ok := j.(haus.Record)
	if !ok {
		return w.jsonMismatch(j, t, `{"_tag": "None"} or {"_tag": "Some", "value": …}`)
	}
	tag, err := w.tagMember(r, rt)
	if err != nil {
		return nil, err
	}
	switch tag {
	case "None":
		if err := w.onlyMembers(r, ""); err != nil {
			return nil, err
		}
		return noneValue, nil
	case "Some":
		x, err := w.member(r, "value", tag)
		if err != nil {
			return nil, err
		}
		y, _, err := w.only(step{key: "value", index: -1}, x, rt.elem, givesRecord(x, rt.elem))
		if err != nil {
			return nil, err
		}
		w.inside = w.inside.below(0)
		return variantOwned("Some", []haus.Value{y}), nil
	}
	return nil, w.fail(haus.CodeUnknownTag, "%s is not allowed here: expected None or Some", tagFor(tag, rt))
}

// givesRecord reports whether the JSON j read with t is a record, if it is
// valid: a record type or a Map, also in a Secret, or an Any's {"_rec": …}.
func givesRecord(j haus.Value, t *typ) bool {
	r, ok := j.(haus.Record)
	if !ok {
		return false
	}
	rt := resolve(t)
	for rt.kind == kSecret {
		rt = resolve(rt.elem)
	}
	switch rt.kind {
	case kRecord, kMap:
		return true
	case kAny:
		_, ok := r.Get("_rec")
		return ok
	}
	return false
}

// tagMember returns the "_tag" of an object: missing-member without one,
// invalid-tag if it isn't a string or isn't a tag (§16.3), at the object,
// where a value of rt should be.
func (w *walker) tagMember(r haus.Record, rt *typ) (string, error) {
	j, ok := r.Get("_tag")
	if !ok {
		return "", w.fail(haus.CodeMissingMember, `expected the member "_tag", found %s`, describeJSON(r))
	}
	s, ok := j.(haus.String)
	if !ok {
		return "", w.fail(haus.CodeInvalidTag, "expected a tag in '_tag', found %s", jsonFor(j, rt))
	}
	if !isTagName(s.String()) {
		return "", w.fail(haus.CodeInvalidTag, "expected a tag ([A-Z][A-Za-z0-9_]*) in '_tag', found %s", jsonFor(j, rt))
	}
	return s.String(), nil
}

// member returns the member name of an object with "_tag" (and no other).
func (w *walker) member(r haus.Record, name, tag string) (haus.Value, error) {
	x, ok := r.Get(name)
	if !ok {
		return nil, w.fail(haus.CodeMissingMember, `%s needs the member %q`, tag, name)
	}
	return x, w.onlyMembers(r, name)
}

// onlyMembers checks that an object has no members besides "_tag" and
// name (if not "": then a member named "" is unexpected too).
func (w *walker) onlyMembers(r haus.Record, name string) error {
	for k := range r.All() {
		if k != "_tag" && (name == "" || k != name) {
			w.path = append(w.path, step{key: k, index: -1})
			return w.fail(haus.CodeUnexpectedMember, "unexpected member %s", quote(k))
		}
	}
	return nil
}

// readRecord reads an object with a record type; with payload, its "_tag"
// is the case's, not a field.
func (w *walker) readRecord(r haus.Record, rt *recordType, payload bool) (haus.Value, error) {
	if err := w.missing(r, rt); err != nil {
		return nil, err
	}
	out := entries{fields: make([]haus.Field, 0, min(r.Len(), len(rt.fields)))}
	for k, x := range r.All() {
		if payload && k == "_tag" {
			continue
		}
		w.steps += int64(len(k))
		f := rt.field(k)
		if f == nil {
			if rt.closed {
				w.path = append(w.path, step{key: k, index: -1})
				return nil, w.fail(haus.CodeUnknownField, "%s is not a field of this closed record", quoteKey(k))
			}
			continue
		}
		y, _, err := w.child(step{key: k, index: -1}, x, f.typ)
		if err != nil {
			return nil, err
		}
		out.add(f.key, y)
		if w.inside != nil {
			out.note(len(out.fields)-1, w)
		}
	}
	w.inside = out.secrets
	return recordOwned(out.fields), nil
}

func (w *walker) readVariant(j haus.Value, rt, t *typ) (haus.Value, error) {
	vt := rt.vrt
	if vt.enum {
		s, ok := j.(haus.String)
		if !ok {
			return w.jsonMismatch(j, t, "a string")
		}
		if !isTagName(s.String()) {
			return nil, w.fail(haus.CodeInvalidTag, "expected a tag ([A-Z][A-Za-z0-9_]*), one of %s, found %s", tags(vt), quote(shortText(s.String())))
		}
		c := vt.caseOf(s.String())
		if c == nil {
			return nil, w.fail(haus.CodeUnknownTag, "%s is not allowed here: expected %s", quote(s.String()), tags(vt))
		}
		return variantOwned(c.tag, nil), nil
	}
	r, ok := j.(haus.Record)
	if !ok {
		return w.jsonMismatch(j, t, `an object with "_tag"`)
	}
	tag, err := w.tagMember(r, rt)
	if err != nil {
		return nil, err
	}
	c := vt.caseOf(tag)
	if c == nil {
		if !vt.open {
			return nil, w.fail(haus.CodeUnknownTag, "%s is not allowed here: expected %s", tagFor(tag, rt), tags(vt))
		}
		return w.unknownJSON(tag, r)
	}
	switch c.payload {
	case payloadNone:
		if err := w.onlyMembers(r, ""); err != nil {
			return nil, err
		}
		return variantOwned(c.tag, nil), nil
	case payloadRecord, payloadNamed:
		if err := w.reserved(c); err != nil {
			return nil, err
		}
		// The record's fields beside "_tag", at the variant's level and place.
		var y haus.Value
		if c.payload == payloadRecord {
			y, err = w.readRecord(r, c.rec, true)
		} else {
			fields := make([]haus.Field, 0, r.Len()-1)
			for k, x := range r.All() {
				if k != "_tag" {
					fields = append(fields, haus.Field{Key: k, Value: x})
				}
			}
			y, _, err = w.value(recordOwned(fields), c.named)
		}
		if err != nil {
			return nil, err
		}
		w.inside = w.inside.below(0)
		return variantOwned(c.tag, []haus.Value{y}), nil
	}
	if len(c.items) == 1 {
		x, err := w.member(r, "value", tag)
		if err != nil {
			return nil, err
		}
		y, _, err := w.only(step{key: "value", index: -1}, x, c.items[0], givesRecord(x, c.items[0]))
		if err != nil {
			return nil, err
		}
		w.inside = w.inside.below(0)
		return variantOwned(c.tag, []haus.Value{y}), nil
	}
	x, err := w.member(r, "values", tag)
	if err != nil {
		return nil, err
	}
	// A wrong payload is at the variant (§15), as in haus text.
	a, ok := x.(haus.Array)
	if !ok {
		return nil, w.fail(haus.CodeWrongPayload, "%s takes %d arguments, as an array in \"values\"; found %s", tagFor(tag, rt), len(c.items), jsonFor(x, rt))
	}
	if a.Len() != len(c.items) {
		return nil, w.fail(haus.CodeWrongPayload, "%s takes %d arguments, found %d", tagFor(tag, rt), len(c.items), a.Len())
	}
	w.path = append(w.path, step{key: "values", index: -1})
	args := items{values: make([]haus.Value, a.Len())}
	for i, x := range a.All() {
		y, _, err := w.child(step{index: i}, x, c.items[i])
		if err != nil {
			return nil, err
		}
		args.set(i, y)
		if w.inside != nil {
			args.note(i, w)
		}
	}
	w.inside = args.secrets
	w.path = w.path[:len(w.path)-1]
	return variantOwned(c.tag, args.values), nil
}

// unknownJSON reads a tag an open variant doesn't list (§16.3): the bare
// tag; with "_args" alone, its arguments as self-describing values;
// otherwise its other members as a record payload, by the import.
func (w *walker) unknownJSON(tag string, r haus.Record) (haus.Value, error) {
	if !isTagName(tag) {
		return nil, w.fail(haus.CodeInvalidTag, "expected a tag ([A-Z][A-Za-z0-9_]*) in '_tag', found %s", quote(shortText(tag)))
	}
	if r.Len() == 1 {
		return variantOwned(tag, nil), nil
	}
	if args, ok := r.Get("_args"); ok && r.Len() == 2 {
		return selfDescribingArgs(tag, args, w.lim, w.depth, pathString(w.path))
	}
	fields := make([]haus.Field, 0, r.Len()-1)
	for k, x := range r.All() {
		if k != "_tag" {
			fields = append(fields, haus.Field{Key: k, Value: x})
		}
	}
	payload := recordOwned(fields)
	if err := w.imported(payload, w.depth); err != nil {
		return nil, err
	}
	return variantOwned(tag, []haus.Value{payload}), nil
}

// imported checks the nesting of a value the import gave (§16.1) against the
// depth limit, for a value at depth (a record payload counts as the variant's
// level).
func (w *walker) imported(v haus.Value, depth int) error {
	if depth+depthOf(v) <= w.lim.MaxDepth {
		return nil
	}
	if depth >= w.lim.MaxDepth {
		return w.tooDeep()
	}
	// In the first part that is too deep.
	tooDeep := func(s step, x haus.Value) bool {
		if depth+1+depthOf(x) <= w.lim.MaxDepth {
			return false
		}
		w.path = append(w.path, s)
		v = x
		return true
	}
	switch v := v.(type) {
	case haus.Array:
		for i, x := range v.All() {
			if tooDeep(step{index: i}, x) {
				break
			}
		}
	case haus.Record:
		for k, x := range v.All() {
			if tooDeep(step{key: k, index: -1}, x) {
				break
			}
		}
	}
	return w.imported(v, depth+1)
}

// reserved fails for a record case with a field named _tag or _args, which
// has no schema-based form (§16.3).
func (w *walker) reserved(c *caseType) error {
	if f := reservedField(c); f != "" {
		return w.fail(haus.CodeNoJSONForm, "%s has a field named %s, so it has no schema-based JSON form", c.tag, f)
	}
	return nil
}

// caseRecord returns the record of a record case, or nil.
func caseRecord(c *caseType) *recordType {
	switch c.payload {
	case payloadRecord:
		return c.rec
	case payloadNamed:
		if r := resolve(c.named); r.kind == kRecord {
			return r.rec
		}
	}
	return nil
}

// reservedField returns _tag or _args, if a record case has such a field.
func reservedField(c *caseType) string {
	r := caseRecord(c)
	if r == nil {
		return ""
	}
	for _, f := range r.fields {
		if f.key == "_tag" || f.key == "_args" {
			return f.key
		}
	}
	return ""
}

func isNull(j haus.Value) bool {
	x, ok := j.(haus.Variant)
	return ok && x.Tag().String() == "None"
}

func isTagName(s string) bool {
	if s == "" || s[0] < 'A' || s[0] > 'Z' {
		return false
	}
	for i := 1; i < len(s); i++ {
		c := s[i]
		if !isWordByte(c) {
			return false
		}
	}
	return true
}

// isDecimalInteger reports whether s is -?(0|[1-9][0-9]*).
func isDecimalInteger(s string) bool {
	s = strings.TrimPrefix(s, "-")
	if s == "" || s[0] == '0' && len(s) > 1 {
		return false
	}
	for i := 0; i < len(s); i++ {
		if s[i] < '0' || s[i] > '9' {
			return false
		}
	}
	return true
}

// isJSONNumber reports whether s is a JSON number literal (RFC 8259):
// -?(0|[1-9][0-9]*)(\.[0-9]+)?([eE][+-]?[0-9]+)?
func isJSONNumber(s string) bool {
	i := 0
	digits := func() int {
		j := i
		for i < len(s) && s[i] >= '0' && s[i] <= '9' {
			i++
		}
		return i - j
	}
	if i < len(s) && s[i] == '-' {
		i++
	}
	switch {
	case i < len(s) && s[i] == '0':
		i++
	case digits() == 0:
		return false
	}
	if i < len(s) && s[i] == '.' {
		i++
		if digits() == 0 {
			return false
		}
	}
	if i < len(s) && (s[i] == 'e' || s[i] == 'E') {
		i++
		if i < len(s) && (s[i] == '+' || s[i] == '-') {
			i++
		}
		if digits() == 0 {
			return false
		}
	}
	return i == len(s)
}

// normalizeJSONNumber writes a JSON number literal normalized (spec §2):
// the exponent as e, without + and leading zeros, and no - on a zero
// exponent: 1E+05 is 1e5.
func normalizeJSONNumber(s string) string {
	i := strings.IndexAny(s, "eE")
	if i < 0 {
		return s
	}
	exp := s[i+1:]
	neg := strings.HasPrefix(exp, "-")
	exp = strings.TrimLeft(strings.TrimLeft(exp, "+-"), "0")
	if exp == "" {
		return s[:i] + "e0"
	}
	if neg {
		return s[:i] + "e-" + exp
	}
	return s[:i] + "e" + exp
}

// fromBase64 decodes canonical padded base64 (RFC 4648 §4): no
// whitespace, no URL alphabet, zero pad bits.
func fromBase64(s string) ([]byte, bool) {
	if len(s)%4 != 0 {
		return nil, false
	}
	for i := 0; i < len(s); i++ {
		c := s[i]
		if !isWordByte(c) && c != '+' && c != '/' && c != '=' || c == '_' {
			return nil, false
		}
	}
	b, err := base64.StdEncoding.Strict().DecodeString(s)
	return b, err == nil
}

// shortText is at most 30 characters of s, for messages.
func shortText(s string) string {
	if utf8.RuneCountInString(s) <= 30 {
		return s
	}
	n := 0
	for i := range s {
		if n == 30 {
			return s[:i] + "…"
		}
		n++
	}
	return s
}

// describeJSON is a short description of JSON (read as the import reads
// it), for messages.
func describeJSON(j haus.Value) string {
	switch j := j.(type) {
	case haus.String:
		return "the string " + quote(shortText(j.String()))
	case haus.Number:
		return "the number " + short(j.String())
	case haus.Array:
		return "an array"
	case haus.Record:
		if j.Len() == 0 {
			return "an empty object"
		}
		return "an object"
	case haus.Variant:
		switch j.Tag().String() {
		case "True":
			return "true"
		case "False":
			return "false"
		}
		return "null"
	}
	return "nothing"
}

// ── writing ──────────────────────────────────────────────────

// jsonWriter writes an encoded value with its type.
type jsonWriter struct {
	b    []byte
	sink io.Writer // what b goes to in pieces; nil to keep it
	path []step
}

// pieceSize is how many bytes a writer to a sink collects.
const pieceSize = 16 << 10

// sync passes the text on to the sink once there is a piece of it.
func (jw *jsonWriter) sync() error {
	if jw.sink == nil || len(jw.b) < pieceSize {
		return nil
	}
	return jw.empty()
}

func (jw *jsonWriter) empty() error {
	_, err := jw.sink.Write(jw.b)
	jw.b = jw.b[:0]
	return err
}

// str writes a JSON string.
func (jw *jsonWriter) str(s string) error {
	if jw.sink == nil || len(s) <= pieceSize {
		jw.b = appendJSONString(jw.b, s)
		return jw.sync()
	}
	jw.b = append(jw.b, '"')
	for s != "" {
		n := min(len(s), pieceSize)
		for n < len(s) && n > pieceSize-utf8.UTFMax && !utf8.RuneStart(s[n]) {
			n--
		}
		piece := appendJSONString(nil, s[:n])
		jw.b = append(jw.b, piece[1:len(piece)-1]...)
		if err := jw.sync(); err != nil {
			return err
		}
		s = s[n:]
	}
	jw.b = append(jw.b, '"')
	return nil
}

// base64 writes bytes as a string in base64.
func (jw *jsonWriter) base64(b haus.Bytes) error {
	jw.b = append(jw.b, '"')
	data := b.Bytes()
	for jw.sink != nil && len(data) > 3*pieceSize {
		jw.b = base64.StdEncoding.AppendEncode(jw.b, data[:3*pieceSize])
		if err := jw.sync(); err != nil {
			return err
		}
		data = data[3*pieceSize:]
	}
	jw.b = base64.StdEncoding.AppendEncode(jw.b, data)
	jw.b = append(jw.b, '"')
	return jw.sync()
}

// raw writes the self-describing JSON of v.
func (jw *jsonWriter) raw(v haus.Value) error {
	if jw.sink == nil {
		jw.b = appendSelfDescribing(jw.b, v)
		return nil
	}
	if err := jw.empty(); err != nil {
		return err
	}
	return selfDescribingTo(jw.sink, v)
}

func (jw *jsonWriter) fail(code haus.ErrorCode, format string, args ...any) error {
	return &haus.Error{Code: code, Message: fmt.Sprintf(format, args...), Path: pathString(jw.path)}
}

func (jw *jsonWriter) quoted(s string) {
	jw.b = append(jw.b, '"')
	jw.b = append(jw.b, s...)
	jw.b = append(jw.b, '"')
}

// value writes v, which the type t encoded.
func (jw *jsonWriter) value(v haus.Value, t *typ) error {
	if isStdUUID(t) {
		if x, ok := v.(haus.Variant); ok && x.Len() == 1 {
			if s, ok := x.Arg(0).(haus.String); ok {
				return jw.str(s.String())
			}
		}
		return jw.fail(haus.CodeCannotEncode, "expected %s, found %s", describe(t), found(v))
	}
	if err := jw.sync(); err != nil {
		return err
	}
	rt := resolve(t)
	switch rt.kind {
	case kString:
		if s, ok := v.(haus.String); ok {
			return jw.str(s.String())
		}
	case kTime:
		if x, ok := v.(haus.Variant); ok && x.Len() == 1 {
			if s, ok := x.Arg(0).(haus.String); ok {
				return jw.str(s.String())
			}
		}
	case kBytes:
		if b, ok := v.(haus.Bytes); ok {
			return jw.base64(b)
		}
	case kBool:
		if x, ok := v.(haus.Variant); ok {
			if x.Tag().String() == "True" {
				jw.b = append(jw.b, "true"...)
			} else {
				jw.b = append(jw.b, "false"...)
			}
			return nil
		}
	case kInt8, kInt16, kInt32, kUInt8, kUInt16, kUInt32:
		if n, ok := v.(haus.Number); ok {
			jw.b = append(jw.b, n.String()...)
			return nil
		}
	case kInt, kInt64, kUInt64, kDecimal:
		if n, ok := v.(haus.Number); ok {
			jw.quoted(n.String())
			return nil
		}
	case kFloat32, kFloat64:
		switch x := v.(type) {
		case haus.Number:
			jw.b = append(jw.b, x.String()...)
			return nil
		case haus.Variant:
			switch x.Tag().String() {
			case "NaN":
				jw.quoted("NaN")
			case "Infinity":
				jw.quoted("Infinity")
			default:
				jw.quoted("-Infinity")
			}
			return nil
		}
	case kAny:
		return jw.raw(v)
	case kArray:
		if a, ok := v.(haus.Array); ok {
			jw.b = append(jw.b, '[')
			for i, x := range a.All() {
				if i > 0 {
					jw.b = append(jw.b, ',')
				}
				jw.path = append(jw.path, step{index: i})
				if err := jw.value(x, rt.elem); err != nil {
					return err
				}
				jw.path = jw.path[:len(jw.path)-1]
			}
			jw.b = append(jw.b, ']')
			return nil
		}
	case kMap:
		if r, ok := v.(haus.Record); ok {
			jw.b = append(jw.b, '{')
			first := true
			for k, x := range r.All() {
				if err := jw.member(&first, k, x, rt.elem); err != nil {
					return err
				}
			}
			jw.b = append(jw.b, '}')
			return nil
		}
	case kMaybe:
		return jw.maybe(v, rt)
	case kSecret:
		// Encoding refused it unless the secrets are revealed. What it holds
		// may have no JSON form, which is said of the secret only (spec §15).
		at := len(jw.path)
		err := jw.value(v, rt.elem)
		if _, ok := err.(*haus.Error); ok {
			jw.path = jw.path[:at]
			return jw.fail(haus.CodeInvalidSecret, "%s can't be written (a Secret: the value is not shown)", describe(rt.elem))
		}
		return err
	case kRecord:
		if r, ok := v.(haus.Record); ok {
			jw.b = append(jw.b, '{')
			first := true
			if err := jw.fields(&first, r, rt.rec); err != nil {
				return err
			}
			jw.b = append(jw.b, '}')
			return nil
		}
	case kVariant:
		if x, ok := v.(haus.Variant); ok {
			return jw.variant(x, rt.vrt)
		}
	}
	return jw.fail(haus.CodeCannotEncode, "expected %s, found %s", describe(t), found(v))
}

// member writes "key": value, after a comma unless first.
func (jw *jsonWriter) member(first *bool, k string, x haus.Value, t *typ) error {
	if !*first {
		jw.b = append(jw.b, ',')
	}
	*first = false
	if err := jw.str(k); err != nil {
		return err
	}
	jw.b = append(jw.b, ':')
	jw.path = append(jw.path, step{key: k, index: -1})
	if err := jw.value(x, t); err != nil {
		return err
	}
	jw.path = jw.path[:len(jw.path)-1]
	return nil
}

func (jw *jsonWriter) fields(first *bool, r haus.Record, rt *recordType) error {
	for k, x := range r.All() {
		f := rt.field(k)
		if f == nil {
			continue // ignored by an open record
		}
		if err := jw.member(first, k, x, f.typ); err != nil {
			return err
		}
	}
	return nil
}

func (jw *jsonWriter) maybe(v haus.Value, rt *typ) error {
	x, ok := v.(haus.Variant)
	if !ok || x.Tag().String() != "None" && x.Len() != 1 {
		return jw.fail(haus.CodeCannotEncode, "expected None or Some(…), found %s", found(v))
	}
	switch {
	case x.Tag().String() == "None" && rt.jsonNull:
		jw.b = append(jw.b, "null"...)
		return nil
	case x.Tag().String() == "None":
		jw.b = append(jw.b, `{"_tag":"None"}`...)
		return nil
	}
	jw.path = append(jw.path, step{index: 0})
	if rt.jsonNull {
		if err := jw.value(x.Arg(0), rt.elem); err != nil {
			return err
		}
	} else {
		jw.b = append(jw.b, `{"_tag":"Some","value":`...)
		if err := jw.value(x.Arg(0), rt.elem); err != nil {
			return err
		}
		jw.b = append(jw.b, '}')
	}
	jw.path = jw.path[:len(jw.path)-1]
	return nil
}

func (jw *jsonWriter) variant(x haus.Variant, vt *variantType) error {
	tag := x.Tag().String()
	if vt.enum {
		return jw.str(tag)
	}
	jw.b = append(jw.b, `{"_tag":`...)
	if err := jw.str(tag); err != nil {
		return err
	}
	c := vt.caseOf(tag)
	switch {
	case c == nil && x.Len() > 0: // an unknown value
		jw.b = append(jw.b, `,"_args":[`...)
		for i, a := range x.All() {
			if i > 0 {
				jw.b = append(jw.b, ',')
			}
			if err := jw.raw(a); err != nil {
				return err
			}
		}
		jw.b = append(jw.b, ']')
	case c == nil, c.payload == payloadNone:
	case c.payload == payloadRecord || c.payload == payloadNamed:
		if f := reservedField(c); f != "" {
			return jw.fail(haus.CodeNoJSONForm, "%s has a field named %s, so it has no schema-based JSON form", c.tag, f)
		}
		r, ok := x.Payload()
		if !ok {
			return jw.fail(haus.CodeCannotEncode, "%s takes one argument, a record", c.tag)
		}
		first := false
		if err := jw.fields(&first, r, caseRecord(c)); err != nil {
			return err
		}
	case len(c.items) == 1:
		jw.b = append(jw.b, `,"value":`...)
		jw.path = append(jw.path, step{index: 0})
		if err := jw.value(x.Arg(0), c.items[0]); err != nil {
			return err
		}
		jw.path = jw.path[:len(jw.path)-1]
	default:
		jw.b = append(jw.b, `,"values":[`...)
		for i, a := range x.All() {
			if i > 0 {
				jw.b = append(jw.b, ',')
			}
			jw.path = append(jw.path, step{index: i})
			if err := jw.value(a, c.items[i]); err != nil {
				return err
			}
			jw.path = jw.path[:len(jw.path)-1]
		}
		jw.b = append(jw.b, ']')
	}
	jw.b = append(jw.b, '}')
	return nil
}
