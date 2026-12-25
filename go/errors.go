package haus

import (
	"bytes"
	"fmt"
	"strconv"
	"strings"
	"unicode/utf8"
)

//go:generate go run ./internal/gen/errorcodes

// ErrorCode names the mistake an [Error] reports (spec §17): a lowercase
// kebab-case code such as "payload-newline", the same in every binding.
// The codes are the constants Code…, generated from spec/errors.haus.
type ErrorCode string

// ErrorCategory is the part of the catalogue a code belongs to (spec §17).
type ErrorCategory string

// Info returns the catalogue's entry for the code: its category, what it
// means, and the usual fix. ok is false for a code that isn't in the catalogue.
func (c ErrorCode) Info() (info ErrorInfo, ok bool) {
	info, ok = errorCatalogue[c]
	return info, ok
}

// Hint returns the catalogue's fix for the code, or "" if it has none.
func (c ErrorCode) Hint() string { return errorCatalogue[c].Fix }

// Docs returns the URL that documents the code.
func (c ErrorCode) Docs() string { return "https://haus-fmt.org/docs/errors#" + string(c) }

// ErrorInfo is one entry of the error catalogue.
type ErrorInfo struct {
	Category ErrorCategory
	Means    string
	Fix      string
}

// ErrorCodes returns every code of the catalogue, in its order.
func ErrorCodes() []ErrorCode { return append([]ErrorCode(nil), errorCodeList...) }

// Error is an error reported by this package. Every Error has a [ErrorCode]
// from the catalogue (spec §17). An error in text has a 1-based Line and
// Column, counted in code points (spec §8); both are 0 for an error without a
// place in text. Use [errors.As] to get at it:
//
//	var e *haus.Error
//	if errors.As(err, &e) && e.Code == haus.CodePayloadNewline { … }
type Error struct {
	Code    ErrorCode
	Message string // for people, without the position
	// File is the file the error is in, for an error in a schema file or
	// a package (package schema); "" otherwise. It is part of the text of
	// [Error.Error], not of the JSON form.
	File   string
	Line   int // 1-based; 0 if the error has no place in text
	Column int // 1-based, in code points; 0 if the error has no place in text
	// Path is the place in a value, such as $.items[2]; "" if none. Its keys
	// are whole, for a program to find the value; [Error.Error] shows long
	// ones cut, and so does the Path of an issue of a check (package schema).
	Path string
	// Expected and Found describe what should be there and what is, where
	// that is natural; otherwise "".
	Expected string
	Found    string
	// Hint is a concrete fix. Empty means the catalogue's fix for the code.
	Hint string
	// Type is the id of the type whose rule (rule-rejected) or the
	// application's codec (codec-rejected) rejected the value, always set
	// for those two codes and "" for every other (spec §17):
	// @haus-fmt/money@1#Currency.
	Type string
	// Cause is the error the application's codec rejected the value with,
	// always set for codec-rejected and nil for every other code (spec
	// §13.4); the message is the cause's. [Error.Unwrap] returns it, so
	// [errors.As] and [errors.Is] reach it. It is not part of the JSON form.
	Cause error
}

// Unwrap returns the error the application's codec rejected the value with
// (codec-rejected), or nil.
func (e *Error) Unwrap() error { return e.Cause }

// Error returns "file:line:column: path: message [code]", leaving out the
// parts it doesn't have. A rule's or a codec's rejection names the type
// before the message: "$.total[1]: type @haus-fmt/money@1#Currency: not
// three capital letters [rule-rejected]".
func (e *Error) Error() string {
	var b strings.Builder
	if e.File != "" {
		b.WriteString(e.File)
		b.WriteString(":")
		if e.Line == 0 {
			b.WriteString(" ")
		}
	}
	if e.Line > 0 {
		fmt.Fprintf(&b, "%d:%d: ", e.Line, e.Column)
	}
	if e.Path != "" {
		b.WriteString(cutPath(e.Path))
		b.WriteString(": ")
	}
	if e.Type != "" {
		b.WriteString("type ")
		b.WriteString(cutID(e.Type))
		b.WriteString(": ")
	}
	b.WriteString(e.Message)
	b.WriteString(" [")
	b.WriteString(string(e.Code))
	b.WriteString("]")
	return b.String()
}

// MarshalJSON writes the error's JSON form (spec §17): code, message, line,
// column, path, expected, found, hint, type and docs, leaving out
// members that don't apply. A codec's Cause is a host value and no member.
func (e *Error) MarshalJSON() ([]byte, error) {
	var b bytes.Buffer
	b.WriteByte('{')
	member := func(name, value string) {
		if b.Len() > 1 {
			b.WriteString(",")
		}
		b.WriteString(strconv.Quote(name))
		b.WriteByte(':')
		b.WriteString(value)
	}
	// Strings as JSON writers write them (spec §16): controls, DEL, C1 and
	// bidi controls and U+2028 and U+2029 escaped.
	str := func(s string) string {
		if !utf8.ValidString(s) {
			s = strings.ToValidUTF8(s, "\uFFFD")
		}
		return string(appendJSONString(nil, s))
	}
	member("code", str(string(e.Code)))
	member("message", str(e.Message))
	if e.Line > 0 {
		member("line", strconv.Itoa(e.Line))
		member("column", strconv.Itoa(e.Column))
	}
	if e.Path != "" {
		member("path", str(e.Path))
	}
	if e.Expected != "" {
		member("expected", str(e.Expected))
	}
	if e.Found != "" {
		member("found", str(e.Found))
	}
	if hint := e.hint(); hint != "" {
		member("hint", str(hint))
	}
	if e.Type != "" {
		member("type", str(e.Type))
	}
	member("docs", str(e.Code.Docs()))
	b.WriteByte('}')
	return b.Bytes(), nil
}

func (e *Error) hint() string {
	if e.Hint != "" {
		return e.Hint
	}
	return e.Code.Hint()
}

func newError(code ErrorCode, msg string) *Error {
	return &Error{Code: code, Message: msg}
}

// maxShown is the most characters of a text quoted in a message (spec §9).
const maxShown = 40

// quoteForMessage quotes text for an error message (spec §9) as a "…" string
// (bytes that aren't UTF-8 as U+FFFD), of at most 40 characters as shown,
// after escaping. It looks at no more of the text than it shows.
func quoteForMessage(s string) string {
	n, end := 0, len(s)
	for i := range s {
		if n > maxShown {
			end = i
			break
		}
		n++
	}
	return cutQuoted(string(appendQuoted(nil, strings.ToValidUTF8(s[:end], "\uFFFD"))))
}

// cutQuoted cuts a "…" string whose text is longer than 40 characters as
// shown to 39 and a …. An escape that would cross the cut is left out.
func cutQuoted(quoted string) string {
	text := quoted[1 : len(quoted)-1]
	if utf8.RuneCountInString(text) <= maxShown {
		return quoted
	}
	end := 0
	for shown := 0; ; {
		_, size := utf8.DecodeRuneInString(text[end:])
		n := 1 // the characters of the next one as shown
		if text[end] == '\\' {
			n = 2
			if text[end+1] == 'u' {
				n = strings.IndexByte(text[end:], '}') + 1
			}
			size = n
		}
		if shown += n; shown > maxShown-1 {
			return `"` + text[:end] + `…"`
		}
		end += size
	}
}

// cutPath is a path as a message shows it (spec §15): a key that is longer
// than 40 characters as shown is cut.
func cutPath(path string) string {
	if len(path) <= maxShown {
		return path
	}
	var b strings.Builder
	for path != "" {
		end := 1
		quoted := strings.HasPrefix(path, `["`)
		if quoted {
			for end = 2; path[end] != '"'; end++ {
				if path[end] == '\\' {
					end++
				}
			}
			end += 2
		} else {
			for end < len(path) && path[end] != '.' && path[end] != '[' {
				end++
			}
		}
		step := path[:end]
		path = path[end:]
		switch {
		case quoted:
			step = "[" + cutQuoted(step[1:len(step)-1]) + "]"
		case step[0] == '.' && len(step)-1 > maxShown:
			step = "[" + quoteForMessage(step[1:]) + "]"
		}
		b.WriteString(step)
	}
	return b.String()
}

// cutID is a type's id as a message shows it: a name (which is ASCII) that
// is longer than 40 characters is cut.
func cutID(id string) string {
	from := strings.IndexByte(id, '#') + 1
	if len(id)-from <= maxShown {
		return id
	}
	return id[:from+maxShown-1] + "…"
}

// pathKeyForMessage writes a key as a step of a path, cut as [cutPath] does.
func pathKeyForMessage(key string) string {
	if len(key) <= maxShown && isIdent(key) {
		return "." + key
	}
	return "[" + quoteForMessage(key) + "]"
}

// describeChar names the character at s[i] for a message: 'x', U+0007, or
// end of input.
func describeChar(s string, i int) string {
	if i >= len(s) {
		return "end of input"
	}
	r, _ := utf8.DecodeRuneInString(s[i:])
	if r == utf8.RuneError || needsEscape(r) || r == ' ' || r == '\uFEFF' {
		return fmt.Sprintf("U+%04X", r)
	}
	return "'" + string(r) + "'"
}
