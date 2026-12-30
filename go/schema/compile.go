package schema

import (
	"fmt"
	"io/fs"
	"path"
	"path/filepath"
	"strings"

	haus "github.com/betalyra/haus-fmt/go"
)

// Reading and compiling (spec/packages.md §2, "Reading is separate from
// compiling"). [ReadSources] reads a schema file and the files its relative
// imports reach, under every file rule of spec §13.3; [ReadPackage] and
// [ReadPackages] read packages. [Compile] takes those values, and reads no
// file: it resolves the imports, checks every rule of spec §14 and of the
// package layer, loads the rules of the types (spec/rules.md) and wires the
// codecs. [Load] is the two in one call.

// Sources are the schema files a schema is compiled from: the file it
// starts from and the files its relative imports reach, read by
// [ReadSources] or given as plain data ([NewSources]). Sources are
// immutable; the zero Sources is no schema.
type Sources struct {
	s *sourcesData
}

type sourcesData struct {
	root   string // the build's root (a real path; "" for plain data)
	entry  string // the entry file: its real path, or its name among plain data
	text   string
	replay *replayed
}

// ReadOption configures [ReadSources].
type ReadOption func(*readOptions)

type readOptions struct {
	root string
}

// TextSchemaID is the id of a schema compiled from text that has no file
// name ([Parse]), as a file schema.schema.haus at the root would have (spec
// §13.3, packages.identity.text-schema): its types are ./schema#Order.
const TextSchemaID = "./schema"

// Root sets the build's root directory (spec §13.3, "The root"), resolved to
// its real path once: relative imports never go above it
// (import-outside-root) and follow no symbolic link (import-not-found), and
// messages show paths relative to it. Default: the directory of the real
// path of the file the build starts from; a relative root is relative to
// that directory. A root that doesn't contain that file is
// import-outside-root.
func Root(dir string) ReadOption { return func(o *readOptions) { o.root = dir } }

// ReadSources reads the schema file at file (the entry file, read at its
// real path, a regular file) and the files its relative imports reach,
// inside the root, under the rules of spec §13.3: names spelled as their
// directories list them, no symbolic links on the way, regular files within
// their limits, no file in a package's directory, at most [MaxFiles] files
// and [MaxTexts] bytes of them together, in directories of at most
// [MaxEntries] entries together.
// Errors in an imported file are reported at the import, with their place
// in that file; messages show paths relative to the root. The imports of
// packages are not looked at: [Compile] resolves them with the packages it
// is given. The names on the entry file's path from the root are path
// names as an import spells them, so that its id has one form (spec §13.3,
// packages.identity.entry-names): else import-not-found, before it is read.
// The types of a file have the id ./ and its path from the root without
// .schema.haus (./billing/order#Order), the same in every binding; a
// package's schema.haus as the entry file is that package
// (@acme/orders@1#Order).
func ReadSources(file string, opts ...ReadOption) (Sources, error) {
	var o readOptions
	for _, opt := range opts {
		opt(&o)
	}
	resolved, err := realPath(file)
	if err != nil {
		return Sources{}, &haus.Error{Code: haus.CodeImportNotFound, Message: errorText(err), File: shown(filepath.Base(file))}
	}
	root := filepath.Dir(resolved)
	if o.root != "" {
		given := o.root
		if !filepath.IsAbs(given) {
			given = filepath.Join(root, given)
		}
		r, err := realPath(given)
		if err != nil || r == resolved || !inside(r, resolved) {
			return Sources{}, newError(haus.CodeImportOutsideRoot, "the root option doesn't name a directory that contains %s, "+
				"the schema file the build starts from", shown(filepath.Base(resolved)))
		}
		root = r
	}
	if rel, err := filepath.Rel(root, resolved); err == nil {
		if err := entryNames(filepath.ToSlash(rel)); err != nil {
			return Sources{}, err
		}
	}
	files := newFileCache(root)
	files.recording = &replayed{rel: map[relKey]relResult{}}
	files.entry = relativeID(root, resolved)
	text, err := files.entryText(resolved)
	if err != nil {
		return Sources{}, inFile(err, files.show(resolved))
	}
	pkg, err := packageOfFile(resolved, files)
	if err != nil {
		return Sources{}, inFile(err, files.show(resolved))
	}
	files.recording.entryPkg = pkg
	l := newLoader(&config{}, files, nil)
	l.reading = true
	if _, err := l.run(text, resolved, root); err != nil {
		return Sources{}, inFile(err, files.show(resolved))
	}
	return Sources{&sourcesData{root: root, entry: resolved, text: text, replay: files.recording}}, nil
}

// NewSources makes sources from plain data (spec/packages.md §2): the
// schema files' texts by their paths, /-separated and relative to the root
// (order.schema.haus, common/money.schema.haus), from wherever the program
// has them; entry names the file the build starts from. Relative imports
// resolve among them by the names they spell, never above the root
// (import-outside-root); no file rule applies, as there are no files. Each
// text is at most 1 MiB (file-too-large).
func NewSources(entry string, files map[string][]byte) (Sources, error) {
	virtual := make(map[string]string, len(files))
	for name, text := range files {
		if !fs.ValidPath(name) || name == "." || !strings.HasSuffix(name, Extension) {
			return Sources{}, fmt.Errorf("schema: %q is not the path of a schema file relative to the root (a/b%s)", name, Extension)
		}
		if len(text) > MaxFile {
			return Sources{}, &haus.Error{Code: haus.CodeFileTooLarge, File: shown(name),
				Message: fmt.Sprintf("%s has %d bytes, more than 1 MiB", shown(name), len(text))}
		}
		virtual[name] = string(text)
	}
	text, ok := virtual[entry]
	if !ok {
		return Sources{}, fmt.Errorf("schema: the entry file %q is not among the files", entry)
	}
	if err := entryNames(entry); err != nil {
		return Sources{}, err
	}
	return Sources{&sourcesData{entry: entry, text: text, replay: &replayed{virtual: virtual}}}, nil
}

// Entry returns the file the sources start from, as messages show it.
func (s Sources) Entry() string {
	if s.s == nil {
		return ""
	}
	if s.s.root == "" {
		return shown(s.s.entry)
	}
	return newFileCache(s.s.root).show(s.s.entry)
}

// Option configures [Compile], [Parse] and [Load].
type Option func(*config)

type config struct {
	packages          []Package
	codecs            []Codec
	withoutAttributes bool
	steps             int64 // to load, for each byte and each unit of the cost
}

// WithPackage gives the compile a package, or several; it may be given more
// than once (spec/packages.md §2). Packages are values,
// bundles with the packages they hold, and packages read from directories
// or folders. The official packages are built in and need not be given; a
// package with an official package's name must be the built-in one
// (duplicate-package). Two packages with one name are duplicate-package
// unless their texts are the same, but that one given by its directory or
// as a value is used instead of one found in a folder.
func WithPackage(packages ...Package) Option {
	return func(c *config) { c.packages = append(c.packages, packages...) }
}

// WithCodec sets a codec, or several; it may be given more than once (spec
// §13.4). Each chooses the host type of the
// named type whose id it gives, runs after the type's schema, its rule
// included, and may reject more values. Two codecs for one id, or one
// for a type that can't have one (a generic type, a Stream definition), are
// a mistake of the program's configuration, which [Compile] returns as an
// error without a code; a codec whose id no type has is the warning
// unused-codec of [Schema.Warnings].
func WithCodec(codecs ...Codec) Option {
	return func(c *config) { c.codecs = append(c.codecs, codecs...) }
}

// WithoutAttributes leaves out the attributes of every file, as if they
// weren't written: decoding is the same (spec §15). For tests of that.
func WithoutAttributes() Option {
	return func(c *config) { c.withoutAttributes = true }
}

// Compile compiles a schema from its sources and the packages it is given
// (spec §13, §14; spec/packages.md): imports resolved, every rule of the
// schema language checked, the rules of every file it loads, a package's
// included, checked and compiled (spec/rules.md §8: rule-invalid,
// rule-too-large), and the manifests of the packages it reaches checked (a
// manifest with the rules field of draft 0.2 is package-manifest). It reads
// no file.
func Compile(sources Sources, opts ...Option) (*Schema, error) {
	if sources.s == nil {
		return nil, fmt.Errorf("schema: the zero Sources: read them with ReadSources or make them with NewSources")
	}
	src := sources.s
	files := newFileCache(src.root)
	files.replay = src.replay
	return compile(src.text, src.entry, src.root, files, opts)
}

// Parse compiles a schema from its text alone: its relative imports fail
// with the code import-unavailable, as it has no place among files; the
// packages it imports are the official ones and those the options give.
// Its types have the ids of a file schema.schema.haus at the root
// ([TextSchemaID]: ./schema#Order). The text is at most 1 MiB, as a file's
// is (file-too-large).
func Parse(src []byte, opts ...Option) (*Schema, error) {
	if len(src) > MaxFile {
		return nil, newError(haus.CodeFileTooLarge, "the schema has %d bytes, more than 1 MiB", len(src))
	}
	return compile(string(src), "", "", newFileCache(""), opts)
}

// Load reads the schema file at file with [ReadSources] and compiles it
// with [Compile]. To read with a [ReadOption], such as [Root], call the two
// yourself.
func Load(file string, opts ...Option) (*Schema, error) {
	sources, err := ReadSources(file)
	if err != nil {
		return nil, err
	}
	return Compile(sources, opts...)
}

func compile(text, entry, root string, files *fileCache, opts []Option) (*Schema, error) {
	cfg := &config{steps: stepsToLoad}
	for _, opt := range opts {
		opt(cfg)
	}
	if err := files.left.take(len(text)); err != nil {
		return nil, err
	}
	reg, err := newRegistry(cfg.packages, &files.left)
	if err != nil {
		return nil, err
	}
	l := newLoader(cfg, files, reg)
	s, err := l.run(text, entry, root)
	if err != nil {
		if e, ok := err.(*haus.Error); ok && e.Line > 0 && entry != "" {
			return nil, inFile(err, files.show(entry))
		}
		return nil, err
	}
	return s, nil
}

// replayed is what reading the sources found, which a compile replays
// without reading: the entry's package, if it is a package's schema.haus,
// and the result of each relative import; or the files of plain data.
type replayed struct {
	rel      map[relKey]relResult
	entryPkg *foundPackage
	virtual  map[string]string
}

type relResult struct {
	src *source
	err error
}

// relKey is the relative import module of the files in the directory dir.
type relKey struct{ dir, module string }

// virtualRelative resolves a relative import among the files of plain data.
func (c *fileCache) virtualRelative(module, from string) (*source, error) {
	names := strings.Split(module+Extension, "/")
	if names[0] == "." {
		names = names[1:]
	}
	base := path.Dir(from)
	for len(names) > 0 && names[0] == ".." {
		if base == "." {
			return nil, newError(haus.CodeImportOutsideRoot, "%s goes above the root of the build's files: a relative import stays "+
				"inside it", quote(module))
		}
		base, names = path.Dir(base), names[1:]
	}
	p := path.Join(append([]string{base}, names...)...)
	text, ok := c.replay.virtual[p]
	if !ok {
		return nil, notFound("file not found: %s", shown(p))
	}
	return &source{path: p, text: text}, nil
}
