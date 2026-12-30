package main

// The limits fuzzer (fuzz/README.md, "Limits"), `--limits FILE`: a case a line,
// `DEPTH NUMBERLENGTH EXPONENT TEXTLENGTH KIND HEX`, each with limits of its
// own (spec §7). KIND says what is done with the bytes:
//
//   - parse: haus.ParseWith, one value: its canonical form;
//   - stream: haus.NewStreamReader, the input in pieces: the canonical forms,
//     a comma between two;
//   - json-read, json-import: haus.FromHausJSONWith, haus.ImportJSONWith;
//   - json-lines: haus.ReadHausJSONLines, printed as a stream is;
//   - write: parsed with the default limits, then encoded as an Any with
//     the case's.
//
// `ok …`, or `err PLACE CODE REASON`, PLACE being LINE:COLUMN for parse and
// stream; else the path, and after it `:LINE:COLUMN` where the error has one.
// `skip …` where the binding can't be given these limits: a limit of 0 is
// the default one here.

import (
	"fmt"
	"strconv"
	"strings"

	haus "github.com/betalyra/haus-fmt/go"
	"github.com/betalyra/haus-fmt/go/schema"
)

func limitLines() (func(string) string, error) {
	s, err := schema.Parse([]byte("type A = Any"))
	if err != nil {
		return nil, err
	}
	anything, err := s.Type("A")
	if err != nil {
		return nil, err
	}
	i := -1
	return func(line string) string {
		i++
		return limitLine(anything, line, i)
	}, nil
}

func limitLine(anything schema.Type, line string, i int) string {
	parts := strings.Split(line, " ")
	if len(parts) != 6 {
		return "crash bad line"
	}
	var n [4]int
	for k := range n {
		v, err := strconv.Atoi(parts[k])
		if err != nil {
			return "crash bad limit"
		}
		if v == 0 {
			return "skip a limit of 0 is the default one"
		}
		n[k] = v
	}
	lim := haus.Limits{MaxDepth: n[0], MaxNumberLength: n[1], MaxExponent: n[2], MaxTextLength: n[3]}
	data := unhex(parts[5])
	switch parts[4] {
	case "parse":
		v, err := haus.ParseWith(data, lim)
		if err != nil {
			return textPlaced(err)
		}
		return "ok " + haus.Canonical(v)
	case "stream":
		r := pieces(limitChunks(data, i))
		return sequence(haus.NewStreamReader(&r, haus.StreamOptions{Limits: lim}).All(), textPlaced)
	case "json-read":
		return limitedValue(haus.FromHausJSONWith(data, lim))
	case "json-import":
		return limitedValue(haus.ImportJSONWith(data, lim))
	case "json-lines":
		r := pieces(limitChunks(data, i))
		return sequence(haus.ReadHausJSONLines(&r, haus.JSONLinesOptions{Limits: lim}), jsonPlaced)
	case "write":
		v, bad := single(data)
		if bad != "" {
			return bad
		}
		return limitedValue(anything.Encode(v, schema.WithLimits(lim)))
	}
	return "crash unknown kind " + parts[4]
}

// limitChunks are the pieces of case i (see chunks), or pieces of 64 KiB of a long text.
func limitChunks(data []byte, i int) [][]byte {
	if len(data) <= 1<<20 {
		return chunks(data, i)
	}
	var out [][]byte
	for len(data) > 0 {
		n := min(1<<16, len(data))
		out = append(out, data[:n])
		data = data[n:]
	}
	return out
}

func limitedValue(v haus.Value, err error) string {
	if err != nil {
		return jsonPlaced(err)
	}
	return "ok " + haus.Canonical(v)
}

func sequence(values func(func(haus.Value, error) bool), placed func(error) string) string {
	var forms []string
	for v, err := range values {
		if err != nil {
			return placed(err)
		}
		forms = append(forms, haus.Canonical(v))
	}
	return "ok " + strings.Join(forms, ",")
}

// textPlaced is an error of haus text: its place is LINE:COLUMN.
func textPlaced(err error) string {
	e, ok := err.(*haus.Error)
	if !ok {
		return "crash " + err.Error()
	}
	return fmt.Sprintf("err %d:%d %s %s", e.Line, e.Column, e.Code, e.Message)
}

// jsonPlaced is an error of JSON or of a value: its path, and its place in the text if it has one.
func jsonPlaced(err error) string {
	e, ok := err.(*haus.Error)
	if !ok {
		return "crash " + err.Error()
	}
	place := e.Path
	if place == "" {
		place = "$"
	}
	if e.Line > 0 {
		place = fmt.Sprintf("%s:%d:%d", place, e.Line, e.Column)
	}
	return fmt.Sprintf("err %s %s %s", place, e.Code, e.Message)
}
