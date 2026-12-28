package schema

import (
	"fmt"
	"path/filepath"
	"slices"
	"strings"
	"unicode/utf8"

	haus "github.com/betalyra/haus-fmt/go"
)

// A schema's files with their imports, and what they give together: each
// file read and its imports resolved here, one after the other from a list,
// so that a chain of imports is no recursion; then the types of all files
// ([newGraph], [makeTypes]) and their rules.

// generic is the prelude's types with parameters, and how many.
var generic = map[string]int{"Array": 1, "Map": 1, "Maybe": 1, "Result": 2, "Secret": 1, "Stream": 1}

// Definition is a type definition of the schema file, its own or imported.
type Definition struct {
	// Name is its name in the file (imported types keep their names).
	Name string
	// ID is its id (spec §13.3): @haus-fmt/money@1#Money, file-id#Name.
	ID string
	// Params are its type parameters.
	Params []string
	// Doc is the // comment lines just above it.
	Doc string
	// Deprecated is set for @deprecated, with its message in Why.
	Deprecated bool
	Why        string
	template   *instance
}

// Schema is a compiled schema: a schema file, its imports resolved, every
// rule of spec §14 and §13.3 checked, the rules of its types loaded
// (spec/rules.md) and the codecs wired (spec §13.4). Its types decode and encode values (spec §15). A
// Schema is immutable and safe for concurrent use.
type Schema struct {
	definitions []Definition // the file's own, in source order, then the imported ones by name
	own         int
	byName      map[string]int
	files       []File
	warnings    []*haus.Error // the entry file's, and those about codecs
	leftOut     int           // the warnings past MaxWarnings
	packages    []Package
	cost        loadCost
	report      func() []string
	// ids are the ids of the types of every file the schema loaded, its
	// own and those of the files and packages it imports.
	ids    map[string]bool
	codecs map[string]Codec // by type id
}

// Definitions returns the file's own definitions, in source order.
func (s *Schema) Definitions() []Definition { return slices.Clone(s.definitions[:s.own]) }

// Imported returns the types the file imports from packages, files and
// standard modules (not std/time, whose types are built in), by the name
// they have in it.
func (s *Schema) Imported() []Definition { return slices.Clone(s.definitions[s.own:]) }

// Definition returns the type called name in the file, its own or imported,
// with its id (spec §13.3): s.Definition("Order") has the ID
// ./order#Order, so no id is written by hand.
func (s *Schema) Definition(name string) (Definition, bool) {
	i, ok := s.byName[name]
	if !ok {
		return Definition{}, false
	}
	return s.definitions[i], true
}

// Packages returns every schema package the schema reaches, by name: the
// official ones it imports too.
func (s *Schema) Packages() []Package { return slices.Clone(s.packages) }

// Warnings returns what to point out in the file (not in the files it
// imports), in source order: attributes this version doesn't define
// (unknown-attribute), uses of deprecated types (deprecated), spreads that
// drop a rule (spread-drops-rule), types without a value
// (uninhabited-type), and record cases with no schema-based JSON form
// (no-json-form, spec §16.3): at most [MaxWarnings] for all its files
// together; then, at no place, a codec whose id no type has (unused-codec,
// spec/packages.md §7), by id.
func (s *Schema) Warnings() []*haus.Error { return slices.Clone(s.warnings) }

// File is a schema file that a schema loaded: its entry file, or a file or
// package it imports, directly or not.
type File struct {
	// ID is the start of the ids of its types (spec §13.3): ./order, or
	// @haus-fmt/money@1.
	ID string
	// Warnings is what to point out in it, in source order, as
	// [Schema.Warnings] gives for the entry file. The File of each is where
	// the file was read, from the root, or its ID.
	Warnings []*haus.Error
}

// Files returns the files the schema loaded, the entry file first, each with
// its own warnings: a rule that a spread in an imported file drops is pointed
// out there.
func (s *Schema) Files() []File {
	out := slices.Clone(s.files)
	for i := range out {
		out[i].Warnings = slices.Clone(out[i].Warnings)
	}
	return out
}

// WarningsLeftOut is how many warnings of all the schema's files are over
// [MaxWarnings], and not given.
func (s *Schema) WarningsLeftOut() int { return s.leftOut }

// ── loading ──────────────────────────────────────────────────

type defRef struct{ u, d int }

// origin is where a file was first imported: the importing file, the
// import's offset there, the module as written.
type origin struct {
	unit  int
	pos   int
	label string
}

// unit is one schema file: the root, or one it imports.
type unit struct {
	text   string
	file   *file
	path   string // its real path; "" for a schema given as text
	pkg    string // the package's name, for a package's schema.haus
	id     string
	origin *origin
	own    map[string]int    // its own definitions: what other files can import
	scope  map[string]defRef // every named type in scope, its own and imported ones
	std    map[string]string // the types imported from std/time
	isStd  bool              // a standard module (std/uuid), whose types can't be spread
	busy   bool              // its imports are being resolved
}

// fail is a mistake at an offset of a file.
type fail struct {
	unit int
	pos  int
	code haus.ErrorCode
	msg  string
	def  *def // the type definition it is about, if a graph found it
}

func (f *fail) Error() string { return f.msg }

func failIn(u, pos int, code haus.ErrorCode, format string, args ...any) *fail {
	return &fail{unit: u, pos: pos, code: code, msg: fmt.Sprintf(format, args...)}
}

// reached is a package a schema reaches: one per name.
type reached struct {
	path string // its schema.haus
	pkg  *foundPackage
	text string
}

type loader struct {
	cfg *config
	reg *registry // the packages; nil when reading the sources
	// reading is set when the sources are read (ReadSources): only the
	// files of relative imports are read and parsed, and nothing is checked
	// that a compile checks.
	reading  bool
	units    []*unit
	stdUnits int // how many of them are standard modules
	byPath   map[string]int
	reached  map[string]*reached
	baseDir  string // the build's root: the ids of files outside packages are their paths from it
	hasBase  bool
	files    *fileCache
	copies   map[string]bool
	// pending are the files whose imports are being resolved, each imported
	// by the one before.
	pending []importing
	// What the files give together.
	graph  *graph
	insts  []*instance
	defOf  []int32
	budget *loadBudget
}

// importing is a file whose imports are being resolved, or a copy of a
// package (at from) loaded already, whose imports must reach the same
// packages: they are resolved for the import at pos of unit.
type importing struct {
	unit    int
	imports []importDecl
	next    int
	copy    bool
	from    string
	label   string
	pos     int
}

func newLoader(cfg *config, files *fileCache, reg *registry) *loader {
	return &loader{
		cfg:     cfg,
		reg:     reg,
		byPath:  map[string]int{},
		reached: map[string]*reached{},
		files:   files,
		copies:  map[string]bool{},
	}
}

// lineCol returns the 1-based line and column (in code points) of a byte
// offset of text (spec §8).
func lineCol(text string, pos int) (line, col int) {
	pos = min(pos, len(text))
	before := text[:pos]
	start := strings.LastIndexByte(before, '\n') + 1
	return 1 + strings.Count(before, "\n"), 1 + utf8.RuneCountInString(before[start:])
}

// maxLabels is how many imports the message of an error in an imported file
// names, from the file the build starts from to that file.
const maxLabels = 8

// lift turns a mistake in a file into an error of the root file: errors
// inside an imported file are reported at the import, with their place in
// that file.
func (l *loader) lift(f *fail) *haus.Error {
	var labels []string // the imports on the way, the last first
	u, pos := l.units[f.unit], f.pos
	line, col := lineCol(u.text, pos)
	for u.origin != nil {
		labels = append(labels, fmt.Sprintf("%s (%d:%d)", u.origin.label, line, col))
		u, pos = l.units[u.origin.unit], u.origin.pos
		line, col = lineCol(u.text, pos)
	}
	slices.Reverse(labels)
	if len(labels) > maxLabels {
		labels = slices.Concat(labels[:maxLabels/2], []string{"…"}, labels[len(labels)-maxLabels/2:])
	}
	return &haus.Error{Code: f.code, Message: strings.Join(append(labels, f.msg), ": "), Line: line, Column: col}
}

// run loads the entry file, text at path ("" for a schema given as text),
// and what it imports, and compiles it; the ids of files outside packages
// are their paths from root (spec §13.3, "Identity"; "" for plain data,
// whose paths are from the root already). When reading, it only reads.
func (l *loader) run(text, path, root string) (*Schema, error) {
	var pkg *foundPackage
	if path != "" {
		var err error
		if pkg, err = packageOfFile(path, l.files); err != nil {
			return nil, err
		}
	}
	switch {
	case path != "" && root != "":
		l.baseDir, l.hasBase = root, true
	case path != "":
		l.baseDir, l.hasBase = ".", true
	}
	var id string
	switch {
	case pkg != nil:
		// A package's schema.haus as the entry file is that package (packages.identity.entry-package).
		id = pkg.manifest.ID()
	case path != "":
		id = l.appID(path)
	default:
		id = TextSchemaID
	}
	name := ""
	if pkg != nil {
		name = pkg.manifest.Name
		if l.reg != nil {
			if err := l.reg.givenCopy(pkg, text); err != nil {
				return nil, err
			}
		}
		l.reached[name] = &reached{path: path, pkg: pkg, text: text}
	}
	rootUnit, err := l.load(text, path, name, id, nil)
	if err == nil {
		err = l.resolveImports()
	}
	if err != nil || l.reading {
		return nil, err
	}
	l.budget = l.newBudget()
	g, order, f := newGraph(l.units, unresolved{}, l.budget)
	if f != nil {
		return nil, l.lift(f)
	}
	l.graph = g
	if l.insts, l.defOf, f = makeTypes(g, order); f != nil {
		return nil, l.lift(f)
	}
	if f = g.notes(l.insts, l.defOf); f != nil {
		return nil, l.lift(f)
	}
	rules, f := l.compileRules()
	if f != nil {
		return nil, l.lift(f)
	}
	s := l.schema(rootUnit)
	s.report = func() []string { return report(g, l.budget.schema, rules) }
	given, err := byName(l.cfg.codecs, s)
	if err != nil {
		return nil, err
	}
	codecs, warnings, err := l.checkCodecs(given, s.ids)
	if err != nil {
		return nil, err
	}
	l.placeCodecs(codecs)
	s.codecs = codecs
	s.warnings = append(s.warnings, warnings...)
	return s, nil
}

// newBudget is the budget of the files loaded.
func (l *loader) newBudget() *loadBudget {
	bytes := 0
	for _, unit := range l.units {
		bytes += len(unit.text)
	}
	return newLoadBudget(int64(bytes), l.cfg.steps)
}

// schema builds the result for the root file.
func (l *loader) schema(root int) *Schema {
	u := l.units[root]
	s := &Schema{byName: map[string]int{}}
	for d, def := range u.file.types {
		s.definitions = append(s.definitions, l.definition(def.name, defRef{root, d}))
	}
	s.own = len(s.definitions)
	var imported []string
	for name, at := range u.scope {
		if at.u != root {
			imported = append(imported, name)
		}
	}
	slices.Sort(imported)
	for _, name := range imported {
		s.definitions = append(s.definitions, l.definition(name, u.scope[name]))
	}
	for i, d := range s.definitions {
		s.byName[d.Name] = i
	}
	s.ids = map[string]bool{}
	for ui, unit := range l.units {
		for d := range unit.file.types {
			s.ids[l.defID(ui, d)] = true
		}
	}
	for i, unit := range l.units {
		f := File{ID: unit.id, Warnings: l.graph.notices.of(i, unit.text)}
		at := unit.id
		if unit.path != "" && !unit.isStd {
			at = l.files.show(unit.path)
		}
		for _, w := range f.Warnings {
			w.File = at
		}
		s.files = append(s.files, f)
	}
	s.warnings = l.graph.notices.of(root, u.text)
	s.leftOut = l.graph.notices.found - len(l.graph.notices.kept)
	s.cost = l.budget.schema
	names := make([]string, 0, len(l.reached))
	for name := range l.reached {
		names = append(names, name)
	}
	slices.Sort(names)
	for _, name := range names {
		r := l.reached[name]
		d := r.pkg.data
		if d == nil { // the entry file, a package's schema.haus
			d = &pkgData{manifest: r.pkg.manifest, manifestText: r.pkg.manifestText, schemaText: r.text, dir: r.pkg.dir, key: r.path}
		}
		s.packages = append(s.packages, Package{d})
	}
	return s
}

func (l *loader) definition(name string, at defRef) Definition {
	def := l.units[at.u].file.types[at.d]
	why, _ := deprecation(def.attrs)
	return Definition{
		Name:       name,
		ID:         l.defID(at.u, at.d),
		Params:     slices.Clone(def.params),
		Doc:        def.doc,
		Deprecated: isDeprecated(def.attrs),
		Why:        why,
		template:   l.template(at.u, at.d),
	}
}

// template is the instance of definition d of file u.
func (l *loader) template(u, d int) *instance { return l.insts[l.graph.firstOf[u]+d] }

// appID is the id of a file outside packages (spec §13.3, "Identity"):
// different for different files, and always starting with ./
// (packages.identity.file-prefix), so that it never has the form of a
// package's id (@org/name@N), a standard module's (std/uuid) or the
// prelude's: order.schema.haus is ./order, std/uuid.schema.haus ./std/uuid.
// It is ./ and the path from the build's root without .schema.haus, the
// same in every binding (packages.identity.file-prefix).
func (l *loader) appID(path string) string {
	id := filepath.ToSlash(path)
	if l.hasBase {
		id = relativeID(l.baseDir, path)
	}
	if !strings.HasPrefix(id, "./") {
		id = "./" + id
	}
	return id
}

func (l *loader) defID(u, d int) string {
	name := l.units[u].file.types[d].name
	if id := l.units[u].id; id != "" {
		return id + "#" + name
	}
	return name
}

// load parses a file and puts it among those whose imports are to be
// resolved.
func (l *loader) load(text, path, pkg, id string, from *origin) (int, error) {
	f, serr := parseFile(text)
	u := len(l.units)
	l.units = append(l.units, &unit{text: text, file: f, path: path, pkg: pkg, id: id, origin: from,
		own: map[string]int{}, scope: map[string]defRef{}, std: map[string]string{}, busy: true})
	if serr != nil {
		return 0, l.lift(&fail{unit: u, pos: serr.pos, code: serr.code, msg: serr.msg})
	}
	if l.cfg.withoutAttributes {
		withoutAttributes(f)
	}
	if path != "" {
		l.byPath[path] = u
	}
	for d, def := range f.types {
		l.units[u].own[def.name] = d
	}
	l.pending = append(l.pending, importing{unit: u, imports: f.imports})
	return u, nil
}

// resolveImports resolves the imports of the files loaded, and of those they
// import: a file after what it imports, and an import only when all before
// it are done.
func (l *loader) resolveImports() error {
	for len(l.pending) > 0 {
		x := &l.pending[len(l.pending)-1]
		switch {
		case x.next < len(x.imports):
			imp := x.imports[x.next]
			x.next++
			var err error
			if x.copy {
				err = l.copyImport(*x, imp)
			} else {
				err = l.resolveImport(x.unit, imp)
			}
			if err != nil {
				return err
			}
		default:
			u, copied := x.unit, x.copy
			l.pending = l.pending[:len(l.pending)-1]
			if copied {
				continue
			}
			l.units[u].busy = false
			if l.reading {
				continue
			}
			if f := l.ownTypes(u); f != nil {
				return l.lift(f)
			}
		}
	}
	return nil
}

// resolveImport resolves an import of the file u, and brings its names in
// scope.
func (l *loader) resolveImport(u int, imp importDecl) error {
	at := func(code haus.ErrorCode, format string, args ...any) error {
		return l.lift(failIn(u, imp.pos, code, format, args...))
	}
	relative := strings.HasPrefix(imp.module, "./") || strings.HasPrefix(imp.module, "../")
	module, std := strings.CutPrefix(imp.module, "std/")
	// What names no module is an error before any file of a later import is read.
	switch named := strings.HasPrefix(imp.module, "@") && strings.Contains(imp.module, "/"); {
	case std && module == "money":
		return at(haus.CodeUnknownModule, "std/money is no longer a standard module; it is the package "+
			"@haus-fmt/money: import @haus-fmt/money (%s)", someNames(len(imp.names), func(i int) string { return imp.names[i].name }))
	case std && module != "time" && !stdModules[module]:
		return at(haus.CodeUnknownModule, "unknown standard module %s (there are %s)", quote(imp.module), stdModuleList)
	case !std && !relative && !named:
		return at(haus.CodeUnknownModule, "unknown module %s: import std/…, a package @org/name or a file ./name", quote(imp.module))
	}
	if l.reading && !relative {
		return nil // only the files of relative imports are read
	}
	if std {
		if module == "time" {
			for _, n := range imp.names {
				if !stdTime[n.name] {
					return l.lift(failIn(u, n.pos, haus.CodeUnknownImport,
						"std/time has no type %s (it has %s)", quote(n.name), strings.Join(TimeTypes, ", ")))
				}
				if err := l.bring(u, n, nil, n.name); err != nil {
					return err
				}
			}
			return nil
		}
		dep, err := l.stdModule(module, u, imp.pos)
		if err != nil {
			return err
		}
		return l.bringFrom(u, dep, imp)
	}
	// The import as written, quoted (spec §9.2, cut at 256); a relative import's message then
	// gives the path it resolves to from the root (§13.3, packages.root.import-in-messages).
	dep, err := l.importFrom(u, imp.pos, imp.module, quoteAt(imp.module, maxShownPath), l.units[u].path)
	if err != nil || l.reading {
		return err
	}
	return l.bringFrom(u, dep, imp)
}

// stdModule loads the standard module std/name, once per compile, for
// the import at the offset pos of unit u.
func (l *loader) stdModule(name string, u, pos int) (int, error) {
	path := stdPath(name)
	if cached, ok := l.byPath[path]; ok {
		return cached, nil
	}
	dep, err := l.load(stdText(name), path, "", "std/"+name, &origin{unit: u, pos: pos, label: "std/" + name})
	if err == nil {
		l.units[dep].isStd = true
		l.stdUnits++
	}
	return dep, err
}

// bringFrom puts the names an import lists in scope, from the file dep.
func (l *loader) bringFrom(u, dep int, imp importDecl) error {
	for _, n := range imp.names {
		d, ok := l.units[dep].own[n.name]
		if !ok {
			list := ""
			if has := l.units[dep].file.types; len(has) > 0 {
				list = " (it has " + someNames(len(has), func(i int) string { return has[i].name }) + ")"
			}
			return l.lift(failIn(u, n.pos, haus.CodeUnknownImport, "%s has no type %s%s", quote(imp.module), quote(n.name), list))
		}
		if err := l.bring(u, n, &defRef{dep, d}, ""); err != nil {
			return err
		}
	}
	return nil
}

// maxListed is how many names a message lists.
const maxListed = 12

// someNames lists the first of n names, for a message.
func someNames(n int, name func(i int) string) string {
	var b strings.Builder
	for i := range min(n, maxListed) {
		if i > 0 {
			b.WriteString(", ")
		}
		b.WriteString(quote(name(i)))
	}
	if n > maxListed {
		b.WriteString(", …")
	}
	return b.String()
}

// bring puts an imported name in scope, once.
func (l *loader) bring(u int, n nameAt, def *defRef, std string) error {
	unit := l.units[u]
	_, inScope := unit.scope[n.name]
	_, inStd := unit.std[n.name]
	if inScope || inStd {
		return l.lift(failIn(u, n.pos, haus.CodeDuplicateImport, "%s is imported twice", quote(n.name)))
	}
	if def != nil {
		unit.scope[n.name] = *def
	}
	if std != "" {
		unit.std[n.name] = std
	}
	return nil
}

// importFrom loads the file module names for the file at from; errors are
// reported at the offset pos of unit u, for the import label.
func (l *loader) importFrom(u, pos int, module, label, from string) (int, error) {
	at := func(code haus.ErrorCode, format string, args ...any) error {
		return l.lift(failIn(u, pos, code, format, args...))
	}
	// @org/name@2: the package, and the major version wanted.
	name, wanted := module, ""
	if strings.HasPrefix(module, "@") {
		if i := strings.LastIndexByte(module, '@'); i > 1 && i < len(module)-1 && allDigits(module[i+1:]) {
			name, wanted = module[:i], module[i+1:]
		}
	}
	var (
		found *source
		err   error
	)
	if strings.HasPrefix(name, "@") {
		found, err = l.reg.open(name)
	} else {
		l.files.full = l.filesRead() >= MaxFiles
		found, err = l.files.openRelative(name, from, l.units[u].pkg)
	}
	if err != nil {
		return 0, at(codeOf(err), "can't import %s: %s", label, messageOf(err))
	}
	if wanted != "" && found.pkg != nil && found.pkg.manifest.Major() != wanted {
		return 0, at(haus.CodeImportVersion, "%s wants major version %s, but version %s was found",
			label, wanted, quote(found.pkg.manifest.Version))
	}
	// One package per name (spec §13.3): copies with the same files, whose
	// imports reach the same packages, are one.
	path, copyPath := found.path, ""
	if found.pkg != nil {
		if old, ok := l.reached[found.pkg.manifest.Name]; ok {
			switch {
			case old.path == found.path:
				path = old.path
			case old.pkg.manifestText == found.pkg.manifestText && old.text == found.text:
				copyPath, path = found.path, old.path
			default:
				e := duplicate(old.pkg.manifest, l.files.show(old.pkg.dir), found.pkg.manifest, l.files.show(found.pkg.dir))
				return 0, at(e.Code, "can't import %s: %s", label, e.Message)
			}
		}
	}
	if cached, ok := l.byPath[path]; ok {
		if l.units[cached].busy {
			return 0, at(haus.CodeImportCycle, "import cycle: %s imports this file again", label)
		}
		if copyPath != "" {
			if err := l.copyImports(u, pos, label, cached, copyPath); err != nil {
				return 0, err
			}
		}
		return cached, nil
	}
	if l.filesRead() >= MaxFiles {
		return 0, at(errFiles.Code, "%s", errFiles.Message)
	}
	if !l.reading && found.pkg == nil {
		// Counted here: reading counts its files as it reads them, and the packages given are counted already.
		if err := l.files.left.take(len(found.text)); err != nil {
			return 0, at(codeOf(err), "can't import %s: %s", label, messageOf(err))
		}
	}
	o := &origin{unit: u, pos: pos, label: label}
	if found.pkg != nil {
		name := found.pkg.manifest.Name
		l.reached[name] = &reached{path: path, pkg: found.pkg, text: found.text}
		return l.load(found.text, path, name, found.pkg.manifest.ID(), o)
	}
	return l.load(found.text, path, "", l.appID(path), o)
}

// filesRead is how many schema files the build has, copies of packages
// included: the standard modules, built in, are none.
func (l *loader) filesRead() int { return len(l.units) - l.stdUnits + len(l.copies) }

func allDigits(s string) bool {
	for i := 0; i < len(s); i++ {
		if !isDigit(s[i]) {
			return false
		}
	}
	return s != ""
}

// copyImports has the imports of a copy of a package (its schema.haus at
// copyPath), identical to the package loaded as original, resolved from the
// copy's place: they must reach the same packages (spec §13.3).
func (l *loader) copyImports(u, pos int, label string, original int, copyPath string) error {
	if l.copies[copyPath] {
		return nil
	}
	l.copies[copyPath] = true
	if l.filesRead() > MaxFiles {
		return l.lift(failIn(u, pos, errFiles.Code, "%s", errFiles.Message))
	}
	l.pending = append(l.pending, importing{unit: u, imports: l.units[original].file.imports, copy: true,
		from: copyPath, label: label, pos: pos})
	return nil
}

// copyImport resolves an import of a copy of a package.
func (l *loader) copyImport(x importing, imp importDecl) error {
	if !strings.HasPrefix(imp.module, "@") {
		return nil
	}
	label := fmt.Sprintf("%s (its copy in %s imports %s)", x.label, l.files.show(filepath.Dir(x.from)), quoteAt(imp.module, maxShownPath))
	if len(label) > 4*maxShownPath { // copies that reach copies
		label = quoteAt(x.label, maxShownPath) + " (its copies)"
	}
	_, err := l.importFrom(x.unit, x.pos, imp.module, label, x.from)
	return err
}

// ownTypes puts the file's own definitions in scope, unless a name is also
// imported.
func (l *loader) ownTypes(u int) *fail {
	unit := l.units[u]
	for _, def := range unit.file.types {
		_, inScope := unit.scope[def.name]
		_, inStd := unit.std[def.name]
		if inScope || inStd {
			return failIn(u, def.pos, haus.CodeDuplicateType, "type %s is already imported", quote(def.name))
		}
	}
	for d, def := range unit.file.types {
		unit.scope[def.name] = defRef{u, d}
	}
	return nil
}
