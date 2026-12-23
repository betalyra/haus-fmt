package schema

import (
	"embed"
	"fmt"
	"sync"

	haus "github.com/betalyra/haus-fmt/go"
)

// The standard modules (spec §13.2): std/time and std/uuid, whose schemas,
// rules included, are byte for byte the files of the repository's spec/std/
// (std_test.go checks it). Their rules are checked by the rule engine, as
// every schema's are: no code of this library is about a particular type
// (spec/rules.md §9.6).
//
// std/time's types are built in (spec §15): a value of one is its tag with
// one string, anything else is type-mismatch at the value, and a string the
// type's rule rejects is invalid-time at the string. std/uuid is loaded as a
// schema file of its own, with the id std/uuid.

//go:embed std/time.schema.haus std/uuid.schema.haus
var stdFiles embed.FS

// stdText returns the schema of the standard module std/name.
func stdText(name string) string {
	b, err := stdFiles.ReadFile("std/" + name + Extension)
	if err != nil {
		panic(err)
	}
	return string(b)
}

// TimeTypes are the types of std/time.
var TimeTypes = []string{"Date", "Time", "DateTime", "Instant", "ZonedDateTime", "Duration", "YearMonth", "TimeZone"}

// stdTime is the set of TimeTypes.
var stdTime = func() map[string]bool {
	m := map[string]bool{}
	for _, name := range TimeTypes {
		m[name] = true
	}
	return m
}()

// namedRule is a type's name and its compiled rule.
type namedRule struct {
	name string
	rule *typeRule
}

// timeRules are the compiled rules of std/time's types, in the order of
// TimeTypes, compiled from its schema the first time a value is checked.
var timeRules = sync.OnceValue(func() []namedRule {
	s, err := Parse([]byte(stdText("time")))
	if err != nil {
		panic(fmt.Sprintf("schema: std/time doesn't compile: %v", err))
	}
	byName := map[string]*typeRule{}
	for _, def := range s.definitions {
		byName[def.Name] = def.template.lang
	}
	rules := make([]namedRule, len(TimeTypes))
	for i, name := range TimeTypes {
		if byName[name] == nil {
			panic("schema: std/time has no rule for " + name)
		}
		rules[i] = namedRule{name, byName[name]}
	}
	return rules
})

// timeRule is the rule of the std/time type name, nil if there is none: the
// types are few, and a scan finds one sooner than a map.
func timeRule(name string) *typeRule {
	for _, r := range timeRules() {
		if r.name == name {
			return r.rule
		}
	}
	return nil
}

// CheckTime reports whether text is a valid value of the std/time type
// typeName ("Date", "Instant", …), by the type's rule
// (spec/std/time.schema.haus), and if not, why: nil if it is.
func CheckTime(typeName, text string) error {
	rule := timeRule(typeName)
	if rule == nil {
		return fmt.Errorf("%s is not a std/time type", typeName)
	}
	s, err := haus.NewString(text)
	if err != nil {
		return fmt.Errorf("the text of a %s is not UTF-8", typeName)
	}
	return timeProblem(rule, typeName, s.String())
}

// timeProblem checks typeName(text) with the type's rule: nil, or why the
// rule rejects it.
func timeProblem(rule *typeRule, typeName, text string) error {
	if msg, bad := rule.checkString(typeName, text); bad {
		return fmt.Errorf("%s is not a valid %s: %s", `"`+quote(text)+`"`, typeName, msg)
	}
	return nil
}

// uuidRule is the compiled rule of std/uuid's Uuid, compiled from its schema
// the first time CheckUuid is called.
var uuidRule = sync.OnceValue(func() *typeRule {
	s, err := Parse([]byte(stdText("uuid")))
	if err != nil {
		panic(fmt.Sprintf("schema: std/uuid doesn't compile: %v", err))
	}
	for _, def := range s.definitions {
		if def.Name == "Uuid" && def.template.lang != nil {
			return def.template.lang
		}
	}
	panic("schema: std/uuid has no rule for Uuid")
})

// CheckUuid reports whether text is a valid value of std/uuid's Uuid
// (spec/std/uuid.schema.haus: 8-4-4-4-12 lowercase hexadecimal digits),
// and if not, why: nil if it is.
func CheckUuid(text string) error {
	s, err := haus.NewString(text)
	if err != nil {
		return fmt.Errorf("the text of a Uuid is not UTF-8")
	}
	return timeProblem(uuidRule(), "Uuid", s.String())
}

// stdModules are the standard modules other than std/time, which a schema
// imports as schema files, by name.
var stdModules = map[string]bool{"uuid": true}

// stdTypes are the types of the standard modules other than std/time, by
// module.
var stdTypes = sync.OnceValue(func() map[string][]string {
	out := map[string][]string{}
	for module := range stdModules {
		f, err := parseFile(stdText(module))
		if err != nil {
			panic(fmt.Sprintf("schema: std/%s doesn't parse: %v", module, err.msg))
		}
		for _, def := range f.types {
			out[module] = append(out[module], def.name)
		}
	}
	return out
})

// stdModuleList names the standard modules, for messages.
const stdModuleList = "std/time and std/uuid"

// stdPath is the key of a standard module among the files of a compile: no
// file has it (paths on disk are absolute, those of plain data end with
// .schema.haus).
func stdPath(name string) string { return "std:" + name }
