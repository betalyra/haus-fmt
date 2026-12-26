package haus

import (
	"io"

	"github.com/betalyra/haus-fmt/go/internal/hooks"
)

func init() {
	hooks.RecordOwned = func(fields []Field) Record { return mkRecord(fields, nil) }
	hooks.RecordFields = func(r Record) []Field { return r.fields }
	hooks.ArrayOwned = mkArray
	hooks.VariantOwned = mkVariant
	hooks.StringOf = func(s string) String { return String{s} }
	hooks.BytesOf = func(b []byte) Bytes { return Bytes{string(b)} }
	hooks.AppendQuoted = appendQuoted
	hooks.AppendLine = appendLine
	hooks.NumberLit = func(lit string) Number { return Number{lit: lit} }
	hooks.ParseSchemaJSON = func(src string, lim Limits, skipBOM bool) (Value, error) {
		return parseJSON(src, lim, jsonSchema, skipBOM)
	}
	hooks.ParseValues = func(src string) ([]Value, error) {
		lim, err := Limits{}.resolve()
		if err != nil {
			return nil, err
		}
		p := newParser(src, lim, false)
		defer p.release()
		p.fileStart = false
		vs, _, err := p.file()
		return vs, err
	}
	hooks.ParseValueAt = func(src string, pos int) (Value, int, error) {
		lim, err := Limits{}.resolve()
		if err != nil {
			return nil, 0, err
		}
		p := newParser(src, lim, false)
		defer p.release()
		p.fileStart = false
		p.pos = pos
		v, _, err := p.value()
		return v, p.pos, err
	}
	hooks.SelfDescribing = func(j Value, lim Limits, depth int, prefix string) (Value, error) {
		s := selfDescribing{lim: lim, prefix: prefix}
		return s.value(j, depth)
	}
	hooks.SelfDescribingArgs = func(tag string, args Value, lim Limits, depth int, prefix string) (Value, error) {
		s := selfDescribing{lim: lim, prefix: prefix}
		return s.variant(tag, args, depth)
	}
	hooks.AppendSelfDescribing = appendSelfDescribing
	hooks.AppendJSONString = appendJSONString
	hooks.JSONLines = jsonLines
	hooks.Depth = func(v Value) int { return int(depthOf(v)) }
	hooks.Length = func(v Value) int64 { return int64(lengthOf(v)) }
	hooks.PathKeyForMessage = pathKeyForMessage
	hooks.CutPath = cutPath
	hooks.SelfDescribingTo = func(w io.Writer, v Value) error {
		j := jsonWriter{output{sink: w}}
		j.value(v)
		_, err := j.end()
		return err
	}
	hooks.OverText = func(v Value, lim Limits) error {
		if overText(lengthOf(v), lim) {
			return &Error{Code: CodeTextTooLong, Path: "$", Message: overTextMessage(lim)}
		}
		return nil
	}
}
