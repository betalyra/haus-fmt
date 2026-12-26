package main

// The build fuzzer (`main.ts --build`, fuzz/src/build.ts): each line builds
// a value with the constructors (spec §11, "Values built in code") and
// writes it: `err CODE` if a constructor rejects it (a string that isn't
// UTF-8, such as a lone surrogate's three bytes, is cannot-encode; anything
// beyond the default limits of §7 the limit's code), else `ok C H W`, the
// canonical form (hex), the hash and the compact writer's text (hex), which
// can't fail for a value that exists.
//
// The import fuzzer (`main.ts --imports`, fuzz/src/imports.ts): each line is
// `ENTRY ROOT` (hex; ROOT `-` for none), read with schema.ReadSources and
// compiled with no packages: `ok OWN IMPORTED` (type names, sorted, joined
// by `,`; `-` for none) or `err CODE`.

import (
	"bytes"
	"encoding/hex"
	"errors"
	"fmt"
	"slices"
	"strconv"
	"strings"

	haus "github.com/betalyra/haus-fmt/go"
	"github.com/betalyra/haus-fmt/go/schema"
)

// buildLine builds and writes the value of one line of instructions.
func buildLine(line string) string {
	tokens := strings.Fields(line)
	v, rest, err := buildValue(tokens)
	if err == nil && len(rest) != 0 {
		return "crash: tokens left over"
	}
	if err != nil {
		return "err " + codeOf(err)
	}
	canon := hex.EncodeToString([]byte(haus.Canonical(v)))
	// The value without the line break FormatValue ends it with, as the other writers write it.
	text, err := haus.FormatValue(v, haus.Compact.Options())
	if err != nil {
		return "crash: " + err.Error()
	}
	written := hex.EncodeToString(bytes.TrimSuffix(text, []byte("\n")))
	return fmt.Sprintf("ok %s %s %s", canon, haus.Hash(v), written)
}

func codeOf(err error) string {
	var e *haus.Error
	if errors.As(err, &e) {
		return string(e.Code)
	}
	return "-"
}

// buildValue builds the value the tokens start with, with the constructors,
// and returns the tokens after it.
func buildValue(tokens []string) (haus.Value, []string, error) {
	if len(tokens) == 0 {
		return nil, nil, errors.New("no value")
	}
	parts := strings.Split(tokens[0], ":")
	rest := tokens[1:]
	text := func(h string) string { return string(unhex(h)) }
	count := func(s string) int {
		n, _ := strconv.Atoi(s)
		return n
	}
	switch parts[0] {
	case "n":
		n, err := haus.ParseNumber(text(parts[1]))
		return n, rest, err
	case "s":
		s, err := haus.NewString(text(parts[1]))
		return s, rest, err
	case "b":
		b, err := haus.NewBytes(unhex(parts[1]))
		return b, rest, err
	case "a":
		items := make([]haus.Value, 0, count(parts[1]))
		for range count(parts[1]) {
			v, r, err := buildValue(rest)
			if err != nil {
				return nil, nil, err
			}
			items, rest = append(items, v), r
		}
		a, err := haus.NewArray(items...)
		return a, rest, err
	case "r":
		fields := make([]haus.Field, 0, count(parts[1]))
		for range count(parts[1]) {
			key := text(strings.TrimPrefix(rest[0], "k:"))
			v, r, err := buildValue(rest[1:])
			if err != nil {
				return nil, nil, err
			}
			fields, rest = append(fields, haus.Field{Key: key, Value: v}), r
		}
		rec, err := haus.NewRecord(fields...)
		return rec, rest, err
	case "v":
		args := make([]haus.Value, 0, count(parts[2]))
		for range count(parts[2]) {
			v, r, err := buildValue(rest)
			if err != nil {
				return nil, nil, err
			}
			args, rest = append(args, v), r
		}
		tag, err := haus.NewTag(text(parts[1]))
		if err != nil {
			return nil, nil, err
		}
		v, err := haus.NewVariant(tag, args...)
		return v, rest, err
	}
	return nil, nil, errors.New("bad token " + tokens[0])
}

// importLine reads and compiles the entry file of one line.
func importLine(line string) string {
	entry, rootDir, _ := strings.Cut(line, " ")
	var opts []schema.ReadOption
	if rootDir != "-" {
		opts = append(opts, schema.Root(string(unhex(rootDir))))
	}
	sources, err := schema.ReadSources(string(unhex(entry)), opts...)
	if err != nil {
		return "err " + codeOf(err)
	}
	s, err := schema.Compile(sources)
	if err != nil {
		return "err " + codeOf(err)
	}
	names := func(ds []schema.Definition) string {
		var ns []string
		for _, d := range ds {
			ns = append(ns, d.Name)
		}
		slices.Sort(ns)
		if len(ns) == 0 {
			return "-"
		}
		return strings.Join(ns, ",")
	}
	return fmt.Sprintf("ok %s %s", names(s.Definitions()), names(s.Imported()))
}
