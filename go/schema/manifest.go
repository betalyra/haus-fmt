package schema

import (
	"fmt"
	"slices"
	"strconv"
	"strings"
	"unicode/utf8"

	haus "github.com/betalyra/haus-fmt/go"
)

// The files of a schema package (spec §13.3).
const (
	// ManifestFile is a schema package's manifest: { name, version }.
	ManifestFile = "package.haus"
	// SchemaFile is a schema package's one schema file, next to its manifest.
	SchemaFile = "schema.haus"
	// Extension is the extension of schema files, always added to relative
	// imports: import ./common reads common.schema.haus.
	Extension = ".schema.haus"
)

// Manifest is a schema package's package.haus: { name: "@haus-fmt/money",
// version: "1.2.0" }. Other fields are ignored.
type Manifest struct {
	Name    string
	Version string
}

// Major returns the major version: "1" for 1.2.0.
func (m Manifest) Major() string {
	major, _, _ := strings.Cut(m.Version, ".")
	return major
}

// ID returns the package's id (spec §13.3): @haus-fmt/money@1.
func (m Manifest) ID() string { return m.Name + "@" + m.Major() }

// ParseManifest reads a manifest: one record with a string name that is a
// package name (@org/name in lowercase) and a string version that is a
// semantic version. It fails with the code package-manifest.
func ParseManifest(text []byte) (Manifest, error) {
	m, why := parseManifest(text)
	if why != "" {
		return Manifest{}, &haus.Error{Code: haus.CodePackageManifest, Message: why}
	}
	return m, nil
}

func parseManifest(text []byte) (m Manifest, why string) {
	if len(text) > MaxManifest {
		return Manifest{}, fmt.Sprintf("the manifest has %d bytes, more than 64 KiB", len(text))
	}
	values, err := haus.ParseAll(text)
	if err != nil {
		return Manifest{}, "the manifest is not valid haus: " + err.Error()
	}
	var rec haus.Record
	if len(values) == 1 {
		rec, _ = values[0].(haus.Record)
	}
	if len(values) != 1 || values[0].Kind() != haus.KindRecord {
		return Manifest{}, `a manifest is one record: { name: "@org/name", version: "1.0.0" }`
	}
	field := func(key string) (string, bool) {
		v, _ := rec.Get(key)
		s, ok := v.(haus.String)
		return s.String(), ok
	}
	name, ok := field("name")
	if !ok {
		return Manifest{}, "the manifest needs a string field name"
	}
	version, ok := field("version")
	if !ok {
		return Manifest{}, "the manifest needs a string field version"
	}
	if !isPackageName(name) {
		return Manifest{}, `"` + quote(name) + fmt.Sprintf(`" is not a package name: @org/name in lowercase, each part starting with a letter or digit, `+
			"made of a-z, 0-9, -, . and _, and not node_modules, at most %d characters", maxName)
	}
	if strings.HasPrefix(name, officialScope) && !slices.Contains(officialNames, name) {
		return Manifest{}, `"` + quote(name) + `" is not a package name: the scope ` + officialScope +
			` is reserved for the official packages, built in (` + strings.Join(officialNames, ", ") + `)`
	}
	if !isSemver(version) {
		return Manifest{}, `"` + quote(version) + `" is not a semantic version, like 1.2.0`
	}
	return Manifest{Name: name, Version: version}, ""
}

// officialScope is the scope of the official packages, reserved for them
// (spec/packages.md §3, packages.official.scope-reserved): a manifest with
// another name in it breaks the rules of a name.
const officialScope = "@haus-fmt/"

// officialNames are the official packages built into this library.
var officialNames = []string{"@haus-fmt/money", "@haus-fmt/geo", "@haus-fmt/net"}

// hasRulesField reports whether a manifest has the field rules of
// packages.md 0.2 (spec/packages.md §4).
func hasRulesField(manifest string) bool {
	values, err := haus.ParseAll([]byte(manifest))
	if err != nil || len(values) != 1 {
		return false
	}
	rec, ok := values[0].(haus.Record)
	if !ok {
		return false
	}
	_, has := rec.Get("rules")
	return has
}

// maxName is the longest package name (npm's limit).
const maxName = 214

// isPackageName reports whether name is @org/name (spec §13.3): npm's rules
// for scoped names in lowercase.
func isPackageName(name string) bool {
	segment := func(s string) bool {
		if s == "" || s == "node_modules" || !isLower(s[0]) && !isDigit(s[0]) {
			return false
		}
		for i := 0; i < len(s); i++ {
			if c := s[i]; !isLower(c) && !isDigit(c) && c != '-' && c != '.' && c != '_' {
				return false
			}
		}
		return true
	}
	rest, ok := strings.CutPrefix(name, "@")
	if !ok || len(name) > maxName {
		return false
	}
	org, pkg, ok := strings.Cut(rest, "/")
	return ok && segment(org) && segment(pkg)
}

// isSemver reports whether version is a semantic version (SemVer 2.0):
// 1.2.0, 1.0.0-rc.1+build.5.
func isSemver(version string) bool {
	number := func(s string) bool {
		if s == "" || len(s) > 1 && s[0] == '0' {
			return false
		}
		for i := 0; i < len(s); i++ {
			if !isDigit(s[i]) {
				return false
			}
		}
		return true
	}
	ident := func(s string) bool {
		if s == "" {
			return false
		}
		for i := 0; i < len(s); i++ {
			if c := s[i]; (!isWord(c) || c == '_') && c != '-' {
				return false
			}
		}
		return true
	}
	allDigits := func(s string) bool {
		for i := 0; i < len(s); i++ {
			if !isDigit(s[i]) {
				return false
			}
		}
		return true
	}
	rest, build, hasBuild := strings.Cut(version, "+")
	core, pre, hasPre := strings.Cut(rest, "-")
	parts := strings.Split(core, ".")
	if len(parts) != 3 {
		return false
	}
	for _, p := range parts {
		if !number(p) {
			return false
		}
	}
	if hasPre {
		for _, id := range strings.Split(pre, ".") {
			if !ident(id) || allDigits(id) && !number(id) {
				return false
			}
		}
	}
	if hasBuild {
		for _, id := range strings.Split(build, ".") {
			if !ident(id) {
				return false
			}
		}
	}
	return true
}

// quote returns text from a file for a message (spec §9.2): control and
// bidirectional characters escaped as \u{…}, at most 40 characters, cut
// with an ellipsis.
func quote(text string) string { return quoteAt(text, 40) }

// maxShownPath is the most characters shown of an import's module or a
// file's path (spec §9.2).
const maxShownPath = 256

// quoteAt is quote with at most most characters. It reads no more of the
// text than it shows.
func quoteAt(text string, most int) string {
	var b strings.Builder
	used, cut := 0, 0 // the characters written, and the bytes that fit with an ellipsis after them
	for i, r := range text {
		if r == utf8.RuneError {
			if _, size := utf8.DecodeRuneInString(text[i:]); size == 1 {
				r = 0xFFFD
			}
		}
		if used < most {
			cut = b.Len()
		}
		if isControlOrBidi(r) {
			used += len(`\u{}`) + len(strconv.FormatInt(int64(r), 16))
			fmt.Fprintf(&b, `\u{%X}`, r)
		} else {
			used++
			b.WriteRune(r)
		}
		if used > most {
			return b.String()[:cut] + "…"
		}
	}
	return b.String()
}

func isControlOrBidi(r rune) bool {
	return r < 0x20 || r >= 0x7f && r <= 0x9f || r == 0x61c || r == 0x200e || r == 0x200f ||
		r >= 0x202a && r <= 0x202e || r >= 0x2066 && r <= 0x2069 || r == 0x2028 || r == 0x2029
}

// quoteKey writes a key as data writes it: bare if it can be, else quoted.
func quoteKey(k string) string {
	if isIdent(k) {
		return quote(k) // cut at 40 characters too (spec §9, item 2)
	}
	n := 0
	for i := range k { // no more of it than is shown
		if n > 40 {
			k = k[:i]
			break
		}
		n++
	}
	return quote(string(appendQuoted(nil, k)))
}

// quoteID is the id of a type for a message: its name cut as quote does.
func quoteID(id string) string {
	from := strings.IndexByte(id, '#') + 1
	return quoteAt(id[:from], maxShownPath) + quote(id[from:])
}

// isIdent reports whether k is a bare key: [a-z_][A-Za-z0-9_]*.
func isIdent(k string) bool {
	if k == "" || !isLower(k[0]) && k[0] != '_' {
		return false
	}
	for i := 1; i < len(k); i++ {
		if !isWord(k[i]) {
			return false
		}
	}
	return true
}
