package schema

import (
	"fmt"
	"slices"
	"strings"

	haus "github.com/betalyra/haus-fmt/go"
)

// Packages' rules and codecs, wired when a schema is compiled
// (spec/packages.md §4, §6, §7). A package's manifest says which of its types
// have a rule (rules: { "Currency": "iso" }); the rule of a type is checked
// on every value of it that is decoded or encoded, on the value the schema
// decoded, before the type's codec and whatever codecs are set. A compile
// fails with missing-rule for a reached type whose rule the program has no
// implementation of, unless it takes the package shape-only.

// ruleEntry is one entry of a manifest's rules field.
type ruleEntry struct {
	typeName, rule string
	ok             bool // the value is a string
}

// rulesField reads the rules field of a manifest's text: its entries in
// order, or why the field isn't a record ("" if it is one, or absent).
func rulesField(manifest string) (entries []ruleEntry, problem string) {
	values, err := haus.ParseAll([]byte(manifest))
	if err != nil || len(values) != 1 {
		return nil, ""
	}
	rec, ok := values[0].(haus.Record)
	if !ok {
		return nil, ""
	}
	field, ok := rec.Get("rules")
	if !ok {
		return nil, ""
	}
	r, ok := field.(haus.Record)
	if !ok {
		return nil, "the rules field is not a record of type names and rule names"
	}
	for k, v := range r.All() {
		s, isString := v.(haus.String)
		entries = append(entries, ruleEntry{typeName: k, rule: s.String(), ok: isString})
	}
	return entries, ""
}

// isRuleName reports whether s is a rule's name: [a-z][a-z0-9-]*.
func isRuleName(s string) bool {
	if s == "" || s[0] < 'a' || s[0] > 'z' {
		return false
	}
	for i := 1; i < len(s); i++ {
		if c := s[i]; (c < 'a' || c > 'z') && (c < '0' || c > '9') && c != '-' {
			return false
		}
	}
	return true
}

// packageRules checks the rules field of each package the schema reaches
// (spec/packages.md §4) and returns the rules, by type id.
func (l *loader) packageRules() (map[string]ruleOf, error) {
	names := slices.Sorted(func(yield func(string) bool) {
		for name := range l.reached {
			if !yield(name) {
				return
			}
		}
	})
	rules := map[string]ruleOf{}
	for _, name := range names {
		r := l.reached[name]
		d := r.pkg.data
		entries, problem := rulesField(r.pkg.manifestText)
		bad := func(format string, args ...any) error {
			return newError(haus.CodePackageManifest, "the rules field of %s: %s", quote(name), fmt.Sprintf(format, args...))
		}
		if problem != "" {
			return nil, bad("%s", problem)
		}
		unit := l.units[l.byPath[r.path]]
		for _, e := range entries {
			if !e.ok {
				return nil, bad("the rule of %s is not a string (a type has one rule, its name)", quote(e.typeName))
			}
			if !isRuleName(e.rule) {
				return nil, bad("%s is not a rule's name, [a-z][a-z0-9-]*", quote(e.rule))
			}
			dn, defined := unit.own[e.typeName]
			if !defined {
				return nil, bad("its schema defines no type %s", quote(e.typeName))
			}
			def := unit.file.types[dn]
			if len(def.params) > 0 {
				return nil, bad("%s has parameters: a rule is for a type without them", quote(e.typeName))
			}
			inst := l.instances[l.byKey[templateKey(l.byPath[r.path], dn, nil)]]
			if inst.stream {
				return nil, bad("%s is a Stream, no value of its own: give its items' type the rule", quote(e.typeName))
			}
			if d != nil && d.documents != nil && !d.documents[e.rule] {
				return nil, bad("the rule %s has no rules/%s.md, a regular file in the package's directory", quote(e.rule), e.rule)
			}
			id := inst.id
			rules[id] = ruleOf{pkg: name, typeName: e.typeName, rule: e.rule, data: d}
		}
	}
	return rules, nil
}

// ruleOf is a type's rule, as its package's manifest gives it.
type ruleOf struct {
	pkg, typeName, rule string
	data                *pkgData
}

// implementation returns the implementation of the rule the program has,
// and whether the package is taken shape-only.
func (r ruleOf) implementation() (Rule, bool) {
	if r.data == nil {
		return nil, false
	}
	if r.data.shapeOnly {
		return nil, true
	}
	return r.data.rules[r.typeName], false
}

// wireRules gives every instance of a type with a rule its implementation,
// and fails with missing-rule for a type the application's files reach
// whose rule the program has no implementation of (spec/packages.md §7).
func (l *loader) wireRules(rules map[string]ruleOf) error {
	for _, inst := range l.instances {
		if r, ok := rules[inst.id]; ok && len(inst.args) == 0 {
			inst.rule, _ = r.implementation()
			inst.ruleName = r.rule
		}
	}
	var missing []string
	for _, id := range l.reachedIDs() {
		r, ok := rules[id]
		if !ok {
			continue
		}
		if impl, shapeOnly := r.implementation(); impl == nil && !shapeOnly {
			missing = append(missing, id)
		}
	}
	if len(missing) == 0 {
		return nil
	}
	// Every type without its rule, sorted, in one error: the program can supply them all at once.
	slices.Sort(missing)
	each := make([]string, len(missing))
	list := make([]haus.MissingRule, len(missing))
	for i, id := range missing {
		each[i] = fmt.Sprintf("%s has the rule %s, and this program has no implementation of it: add the "+
			"package's rule (Package.WithRule), or take the package shape-only (Package.ShapeOnly)", id, quote(rules[id].rule))
		list[i] = haus.MissingRule{Type: id, Rule: rules[id].rule}
	}
	e := newError(haus.CodeMissingRule, "%s", strings.Join(each, "; "))
	e.Missing = list
	return e
}

// reachedIDs returns the ids of the named types without parameters that
// the definitions of the application's own files (not packages') reach,
// directly or through other types (spec/packages.md §7).
func (l *loader) reachedIDs() []string {
	var roots []*typ
	for u, unit := range l.units {
		if unit.pkg != "" {
			continue
		}
		for d, def := range unit.file.types {
			roots = append(roots, &typ{kind: kRef, inst: l.instances[l.byKey[templateKey(u, d, def.params)]]})
		}
	}
	ids := map[string]bool{}
	seenTypes := map[*typ]bool{}
	seenInstances := map[*instance]bool{}
	// An explicit stack: types nest as deep as schema files allow, and instances form cycles.
	stack := slices.Clone(roots)
	push := func(ts ...*typ) {
		for _, t := range ts {
			if t != nil && !seenTypes[t] {
				seenTypes[t] = true
				stack = append(stack, t)
			}
		}
	}
	for len(stack) > 0 {
		t := stack[len(stack)-1]
		stack = stack[:len(stack)-1]
		switch t.kind {
		case kRef:
			inst := t.inst
			if seenInstances[inst] {
				continue
			}
			seenInstances[inst] = true
			if len(inst.args) == 0 {
				ids[inst.id] = true
			}
			push(inst.body)
		case kArray, kMap, kMaybe, kSecret:
			push(t.elem)
		case kRecord:
			for i := range t.rec.fields {
				push(t.rec.fields[i].typ)
			}
		case kVariant:
			for i := range t.vrt.cases {
				cs := &t.vrt.cases[i]
				if cs.rec != nil {
					for j := range cs.rec.fields {
						push(cs.rec.fields[j].typ)
					}
				}
				push(cs.named)
				push(cs.items...)
			}
		}
	}
	return slices.Sorted(func(yield func(string) bool) {
		for id := range ids {
			if !yield(id) {
				return
			}
		}
	})
}

// checkSupplied reports a rule the program supplies for a type its
// package's manifest gives no rule, or for an official package's type,
// whose rules are built in: mistakes of its configuration (spec/packages.md
// §7), with no code.
func checkSupplied(given []Package) error {
	var check func(ps []Package) error
	check = func(ps []Package) error {
		for _, p := range ps {
			d := p.p
			if d == nil || d.skipped != nil {
				continue
			}
			if d.supplied {
				if _, isOfficial := official[d.manifest.Name]; isOfficial {
					return fmt.Errorf("schema: %s is an official package: its rules are built in, and a program supplies none", d.manifest.Name)
				}
				entries, _ := rulesField(d.manifestText)
				for typeName := range d.rules {
					if !slices.ContainsFunc(entries, func(e ruleEntry) bool { return e.typeName == typeName && e.ok }) {
						return fmt.Errorf("schema: a rule is supplied for %s of %s, but its manifest gives %s no rule", typeName, d.manifest.Name, typeName)
					}
				}
			}
			if err := check(d.deps); err != nil {
				return err
			}
		}
		return nil
	}
	return check(given)
}

// ── codecs ───────────────────────────────────────────────────

// checkCodecs checks the codecs a compile is given (spec/packages.md §7):
// one per id, and none for a type that can't have one (a generic type, a
// Stream definition), each a mistake of the program's configuration with no
// code; and returns them by id, with the unused-codec warning for each whose
// id no type of the schema has.
func (l *loader) checkCodecs(codecs []Codec, ids map[string]bool) (map[string]Codec, []*haus.Error, error) {
	byID := map[string]Codec{}
	for _, c := range codecs {
		id := c.TypeID()
		if _, dup := byID[id]; dup {
			return nil, nil, fmt.Errorf("schema: two codecs for the type %s", id)
		}
		byID[id] = c
	}
	// Types that can't have a codec.
	cannot := map[string]string{}
	for name, n := range generic {
		cannot["prelude#"+name] = fmt.Sprintf("%s takes %d type parameter%s: a codec is for a named type without parameters", name, n, plural(n))
	}
	for u, unit := range l.units {
		for d, def := range unit.file.types {
			id := l.defID(u, d)
			if len(def.params) > 0 {
				cannot[id] = fmt.Sprintf("%s takes type parameters: a codec is for a named type without parameters", def.name)
				continue
			}
			inst := l.instances[l.byKey[templateKey(u, d, nil)]]
			if inst.stream {
				item := "its items' type"
				if inst.body != nil && inst.body.kind == kRef {
					item = inst.body.inst.name
				}
				cannot[id] = fmt.Sprintf("%s is a Stream: set the codec for %s", def.name, item)
			}
		}
	}
	var warnings []*haus.Error
	for _, id := range slices.Sorted(func(yield func(string) bool) {
		for id := range byID {
			if !yield(id) {
				return
			}
		}
	}) {
		if why, ok := cannot[id]; ok {
			return nil, nil, fmt.Errorf("schema: a codec for %s never runs: %s", id, why)
		}
		if !ids[id] && !standardID(id) {
			warnings = append(warnings, &haus.Error{Code: haus.CodeUnusedCodec, Message: fmt.Sprintf(
				"a codec is set for %s, but no type has that id: it never runs, and its values are checked for their shape only", id)})
		}
	}
	return byID, warnings, nil
}

func plural(n int) string {
	if n == 1 {
		return ""
	}
	return "s"
}

// standardID reports whether id is the id of a type of the prelude or of
// std/time.
func standardID(id string) bool {
	if name, ok := strings.CutPrefix(id, "prelude#"); ok {
		_, builtin := builtins[name]
		return builtin
	}
	if name, ok := strings.CutPrefix(id, "std/time#"); ok {
		return slices.Contains(TimeTypes, name)
	}
	return false
}
