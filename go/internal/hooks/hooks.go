// Package hooks lets the schema package build values it knows are valid
// without the copies and checks of the public constructors, and use the
// JSON reader and writer of package haus. Package haus sets the hooks when
// it is initialised; this package doesn't import it, so the hooks are typed
// as any and asserted once by their users.
package hooks

var (
	// RecordOwned is a func([]haus.Field) haus.Record that takes ownership of
	// fields whose keys are known to be distinct and whose values are
	// values, without copying or checking them.
	RecordOwned any
	// RecordFields is a func(haus.Record) []haus.Field that returns a
	// record's fields, in order, without copying them; they must not be
	// changed.
	RecordFields any
	// ArrayOwned is a func([]haus.Value) haus.Array that takes ownership of
	// items that are values, without copying or checking them.
	ArrayOwned any
	// VariantOwned is a func(tag string, args []haus.Value) haus.Variant for
	// a tag known to be one and arguments that are values, which it keeps.
	VariantOwned any
	// StringOf is a func(string) haus.String for valid UTF-8, unchecked.
	StringOf any
	// BytesOf is a func([]byte) haus.Bytes, unchecked.
	BytesOf any
	// AppendQuoted is a func([]byte, string) []byte that appends a "…"
	// string as the writers write it.
	AppendQuoted any
	// AppendLine is a func(b []byte, v haus.Value, minimised bool) []byte
	// that appends a value in the compact or minimised layout, as
	// FormatValue writes it.
	AppendLine any
	// NumberLit is a func(string) haus.Number for a normalized literal
	// (spec §2), which it doesn't check.
	NumberLit any
	// ParseSchemaJSON is a func(src string, lim haus.Limits, skipBOM bool)
	// (haus.Value, error) that reads a JSON text for schema-based JSON
	// (spec §16.3) as the value the import gives (§16.1), with the nesting
	// limit 4·d+1; lim is resolved.
	ParseSchemaJSON any
	// ParseValues is a func(src string) ([]haus.Value, error) that parses
	// values within a file, as the arguments of an attribute (spec §14):
	// src doesn't start the file, so a byte order mark is no more skipped
	// there than after a comma, and #haus is no version directive.
	ParseValues any
	// ParseValueAt is a func(src string, pos int) (haus.Value, int, error)
	// that parses the one value at the offset pos of src, within the default
	// limits, and returns the offset where it ends: a rule's example in a
	// schema file (spec/rules.md §4.4). Errors have their line and column in
	// src.
	ParseValueAt any
	// RuleBatch is a func(rules, cases []byte, k string) []string that runs
	// batch k of the rule language's differential runners (test-suite/rules/formats.md,
	// Appendix A) and returns its output lines. Package schema sets it.
	RuleBatch any
	// SelfDescribing is a func(j haus.Value, lim haus.Limits, depth int,
	// prefix string) (haus.Value, error) that reads the self-describing
	// form (§16.2, no envelope) j at nesting depth; error paths start with
	// prefix.
	SelfDescribing any
	// SelfDescribingArgs is a func(tag string, args haus.Value, lim
	// haus.Limits, depth int, prefix string) (haus.Value, error) that reads
	// the "_args" of an unknown tag (§16.3) as self-describing values.
	SelfDescribingArgs any
	// AppendSelfDescribing is a func([]byte, haus.Value) []byte that appends
	// the self-describing form of a value, without the envelope.
	AppendSelfDescribing any
	// AppendJSONString is a func([]byte, string) []byte that appends a JSON
	// string with the escapes of §16.
	AppendJSONString any
	// JSONLines is a func(r io.Reader, lim haus.Limits, convert func(line
	// string, i int) (haus.Value, error)) iter.Seq2[haus.Value, error] that
	// reads JSON Lines (§16, "Streams"); lim is resolved.
	JSONLines any
	// Depth is a func(haus.Value) int that gives the depth a value recorded
	// when it was built (spec §7), counted as for values built in code.
	Depth any
	// Length is a func(haus.Value) int64 that gives the length of a value
	// (spec §7.2): the characters of its canonical form, which a container
	// recorded when it was built. It stops at the largest uint32.
	Length any
	// PathKeyForMessage is a func(string) string that writes a key as a step
	// of a path, cut as messages show it (spec §15).
	PathKeyForMessage any
	// CutPath is a func(string) string that cuts the long keys of a path as
	// messages show them.
	CutPath any
	// SelfDescribingTo is a func(io.Writer, haus.Value) error that writes
	// what AppendSelfDescribing appends, in pieces.
	SelfDescribingTo any
	// OverText is a func(haus.Value, haus.Limits) error that gives the
	// error, at $, of a value longer than the text limit written out (spec
	// §7.2), or nil; the limits are resolved.
	OverText any
)
