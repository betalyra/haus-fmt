package schema

import (
	"errors"
	"fmt"
	"io"
	"io/fs"
	"path"
	"path/filepath"
	"slices"
	"strings"
	"sync/atomic"
	"unicode/utf8"

	haus "github.com/betalyra/haus-fmt/go"
)

// Packages as values (spec/packages.md §2, §3). A compile has the packages
// it is given and looks for none: the official packages built into this
// library ([Official]), packages given as values ([NewPackage], the bundles
// of Go modules that publish schema packages), and packages read from
// directories the program names ([ReadPackage], [ReadPackages]). Reading is
// the only step that touches files; [Compile] takes values only.

// Package is a schema package as a value (spec/packages.md §3): its
// manifest and its schema text, its rules included (spec/packages.md §6),
// and, for a bundle, the packages its schema imports
// ([Package.WithDependencies]). A Package is immutable:
// [Package.WithDependencies] returns a new value.
//
// The zero Package is no package; get one from [NewPackage], [ReadPackage],
// [ReadPackages] or [Official].
type Package struct {
	p *pkgData
}

type pkgData struct {
	manifest     Manifest
	manifestText string
	schemaText   string
	// schemaErr is why the schema.haus of a package found in a folder can't
	// be read; reported when the package is imported.
	schemaErr error
	// dir is the package's directory as messages show it (vendor/money,
	// schemas/money, fs1:money); "" for a package made from plain data.
	dir string
	// key is the name its schema.haus has among the files of a compile:
	// one per package value.
	key      string
	inFolder bool  // found by reading a folder: a package given by its directory comes first
	skipped  error // a folder's subdirectory that isn't a package: why
	deps     []Package
	official bool // one of the official packages built into this library
}

var packageKeys atomic.Uint64

// newKey is the key of a new package value's schema.haus.
func newKey(dir string) string {
	if dir == "" {
		dir = "value"
	}
	return fmt.Sprintf("pkg%d:%s/%s", packageKeys.Add(1), dir, SchemaFile)
}

// NewPackage makes a package value from plain data (spec/packages.md §3,
// "packages.values.plain-data"): the text of its manifest, package.haus, and
// of its schema, schema.haus, from wherever the program has them (a file, a
// database, memory). The manifest is checked as one read from a directory
// is (package-manifest: one record with a name and a version, at most 64
// KiB; a manifest with the rules field of draft 0.2 is package-manifest when
// a compile reaches the package), and the schema's size (file-too-large over 1 MiB). It has no files, so no
// file rule applies, nor the version check of a package manager.
func NewPackage(manifest, schema []byte) (Package, error) {
	m, err := manifestOf(manifest)
	if err != nil {
		return Package{}, err
	}
	if len(schema) > MaxFile {
		return Package{}, newError(haus.CodeFileTooLarge, "the schema of %s has %d bytes, more than 1 MiB", m.Name, len(schema))
	}
	return Package{&pkgData{manifest: m, manifestText: string(manifest), schemaText: string(schema), key: newKey("")}}, nil
}

// manifestOf checks a manifest's text: UTF-8, within its limit, one record
// with a name and a version.
func manifestOf(text []byte) (Manifest, error) {
	if !utf8.Valid(text) {
		return Manifest{}, newError(haus.CodePackageManifest, "the manifest is not UTF-8")
	}
	m, why := parseManifest(text)
	if why != "" {
		return Manifest{}, newError(haus.CodePackageManifest, "%s", why)
	}
	return m, nil
}

// Name returns the package's name, @haus-fmt/money; "" for the zero Package.
func (p Package) Name() string {
	if p.p == nil {
		return ""
	}
	return p.p.manifest.Name
}

// Version returns the version of its manifest: 1.0.2.
func (p Package) Version() string {
	if p.p == nil {
		return ""
	}
	return p.p.manifest.Version
}

// Manifest returns its manifest's name and version.
func (p Package) Manifest() Manifest {
	if p.p == nil {
		return Manifest{}
	}
	return p.p.manifest
}

// Skipped returns why a subdirectory of a folder that [ReadPackages] read
// isn't a package (its manifest can't be read, or its package.json gives
// another version), or nil for a package. A compile given such a value
// uses no package from it, and names it when an import isn't found.
func (p Package) Skipped() error {
	if p.p == nil {
		return nil
	}
	return p.p.skipped
}

// with returns a copy of p's data, to change.
func (p Package) with() *pkgData {
	d := *p.p
	d.deps = slices.Clone(d.deps)
	return &d
}

// WithDependencies returns the package as a bundle (spec/packages.md §3):
// with the packages its schema imports, which a compile given the bundle
// is given too. A bundle never carries an official package: they are built
// in.
func (p Package) WithDependencies(deps ...Package) Package {
	if p.p == nil {
		return p
	}
	d := p.with()
	d.deps = append(d.deps, deps...)
	return Package{d}
}

// ── reading packages from files ──────────────────────────────

// ReadPackage reads the package in dir (spec/packages.md §2, "Packages read
// from directories"): its package.haus and schema.haus, which must be
// regular files and not symbolic links (dir may be one), within their
// limits, spelled exactly; and the version of a package.json beside the
// manifest, if it gives one, must be the manifest's (package-version). A
// directory without a manifest is import-not-found. Messages show its
// files relative to dir's parent (money/package.haus).
func ReadPackage(dir string) (Package, error) {
	resolved, err := realPath(dir)
	if err != nil {
		return Package{}, &haus.Error{Code: haus.CodeImportNotFound, Message: errorText(err), File: shown(filepath.Base(dir))}
	}
	files := newFileCache(filepath.Dir(resolved))
	d, err := readPackage(onDisk(resolved), files, lastNames(resolved))
	if err != nil {
		return Package{}, err
	}
	if d.schemaErr != nil {
		return Package{}, d.schemaErr
	}
	return Package{d}, nil
}

// ReadPackageFS reads the package in the directory dir of the file tree
// fsys (an [fs.FS] path, "." for its root), such as the schema package a Go
// module embeds, under the rules of a directory on disk; the tree follows
// no links. Messages name its files by a key of the tree
// (fs1:money/schema.haus).
//
//	//go:embed money
//	var money embed.FS
//
//	pkg, err := schema.ReadPackageFS(money, "money")
func ReadPackageFS(fsys fs.FS, dir string) (Package, error) {
	t := newTree(fsys)
	if err := t.dir(dir); err != nil {
		return Package{}, err
	}
	at := t.at(dir)
	d, err := readPackage(at, newFileCache(""), at.dir)
	if err != nil {
		return Package{}, err
	}
	if d.schemaErr != nil {
		return Package{}, d.schemaErr
	}
	return Package{d}, nil
}

// readPackage reads the package at: its manifest and the version beside it
// (errors), and its schema (an error kept in schemaErr, but for one of the
// whole build, tooMany).
func readPackage(at place, files *fileCache, dir string) (*pkgData, error) {
	m, text, err := files.manifest(at)
	if err != nil {
		return nil, err
	}
	version, ok, err := files.lenientVersion(at)
	if err != nil {
		return nil, err
	}
	if ok && version != m.Version {
		if isSemver(version) {
			return nil, newError(haus.CodePackageVersion, "the package.haus of %s says version %s, its package manager %s (%s)",
				m.Name, quote(m.Version), quote(version), dir)
		}
		return nil, newError(haus.CodePackageVersion, "the package.haus of %s says version %s, and the version its package "+
			"manager gives isn't a semantic version (%s)", m.Name, quote(m.Version), dir)
	}
	d := &pkgData{manifest: m, manifestText: text, dir: dir, key: newKey(dir)}
	d.schemaText, d.schemaErr = files.schemaText(at, SchemaFile, kindPackageSchema, func() string {
		return fmt.Sprintf("%s has no %s next to its manifest (%s)", m.Name, SchemaFile, dir)
	})
	if tooMany(d.schemaErr) {
		return nil, d.schemaErr
	}
	return d, nil
}

// ReadPackages reads the packages in folder (spec/packages.md §2): its
// subdirectories (or links to directories) that have a package.haus, not
// deeper, each as [ReadPackage] reads one. A folder that can't be read is
// import-not-found, one with more than [MaxFolderEntries] entries
// too-many-files, and so is one whose packages have more than [MaxTexts]
// bytes of files or [MaxEntries] entries together. A subdirectory whose
// manifest is invalid, or whose package.json gives another version, is in
// the list as a value whose [Package.Skipped] says why: a compile uses no
// package from it, and an import that isn't found names it by the last name of the folder's real
// path and its own (schemas/broken), however the folder was given. A
// package found in a folder doesn't replace one given by its directory.
func ReadPackages(folder string) ([]Package, error) {
	resolvedFolder, err := realPath(folder)
	if err != nil {
		return nil, &haus.Error{Code: haus.CodeImportNotFound, Message: errorText(err), File: shown(filepath.Base(folder))}
	}
	base := filepath.Base(resolvedFolder)
	f, err := openDir(resolvedFolder)
	if err != nil {
		return nil, &haus.Error{Code: haus.CodeImportNotFound, Message: errorText(err), File: shown(base)}
	}
	names, err := f.Readdirnames(MaxFolderEntries + 1)
	_ = f.Close()
	if err != nil && len(names) == 0 && !isEOF(err) {
		return nil, &haus.Error{Code: haus.CodeImportNotFound, Message: errorText(err), File: shown(base)}
	}
	if len(names) > MaxFolderEntries {
		return nil, &haus.Error{Code: haus.CodeTooManyFiles, File: shown(base),
			Message: fmt.Sprintf("the folder of packages has more than %d entries", MaxFolderEntries)}
	}
	slices.Sort(names)
	files := newFileCache(filepath.Dir(resolvedFolder))
	var out []Package
	for _, n := range names {
		resolved, err := realPath(filepath.Join(resolvedFolder, n))
		if err != nil {
			continue // a link to nothing
		}
		isPackage, err := files.hasManifest(resolved)
		if err != nil {
			return nil, inFile(err, shown(base))
		}
		if !isPackage {
			continue
		}
		shownDir := filepath.Join(base, n)
		d, err := readPackage(onDisk(resolved), files, shown(shownDir))
		if tooMany(err) {
			return nil, inFile(err, shown(base))
		}
		out = append(out, folderEntry(d, err, shownDir))
	}
	return out, nil
}

// ReadPackagesFS reads the packages in the directory folder of the file
// tree fsys ("." for its root), as [ReadPackages] does on disk: its
// subdirectories (not links) that have a package.haus.
func ReadPackagesFS(fsys fs.FS, folder string) ([]Package, error) {
	t := newTree(fsys)
	if err := t.dir(folder); err != nil {
		return nil, err
	}
	base := path.Base(folder)
	// Listed once: its subdirectories' lookups use the same listing.
	l := t.listFolder(path.Clean(folder), newError(haus.CodeTooManyFiles,
		"the folder of packages %s has more than %d entries", quote(folder), MaxFolderEntries))
	switch {
	case tooMany(l.err):
		return nil, l.err
	case l.err != nil:
		return nil, notFound("%s: %s", quote(folder), errorText(l.err))
	}
	files := newFileCache("")
	var out []Package
	for _, x := range l.sorted {
		inner := path.Join(folder, x.Name())
		if !x.Type().IsDir() {
			continue
		}
		_, ok, err := t.entry(path.Join(inner, ManifestFile))
		if tooMany(err) {
			return nil, err
		}
		if err != nil || !ok {
			continue
		}
		at := t.at(inner)
		d, err := readPackage(at, files, at.dir)
		if tooMany(err) {
			return nil, err
		}
		out = append(out, folderEntry(d, err, path.Join(base, x.Name())))
	}
	return out, nil
}

// folderEntry is a package found in a folder, or the subdirectory skipped
// for err.
func folderEntry(d *pkgData, err error, shownDir string) Package {
	if err != nil {
		return Package{&pkgData{dir: shown(shownDir), skipped: err, inFolder: true}}
	}
	d.inFolder = true
	return Package{d}
}

func isEOF(err error) bool { return errors.Is(err, io.EOF) }

// lastNames is a package's directory for a message given before any
// build: its last two names (vendor/money), or a tree's key.
func lastNames(dir string) string {
	if isTreeKey(dir) {
		return shown(dir)
	}
	return shown(filepath.Join(filepath.Base(filepath.Dir(dir)), filepath.Base(dir)))
}

// lenientVersion returns the version of the package.json beside the manifest
// of a package read from files, if it gives one. Such a package.json only
// gives a version: one that can't be read (a link, not a regular file, too
// large, not JSON) is ignored, and is no error (spec/packages.md §4), but
// for one over what the build may read or list together.
func (c *fileCache) lenientVersion(at place) (version string, ok bool, err error) {
	v, _, err := c.packageJSON(at)
	version, ok = member(v, "version").(string)
	return version, ok, err
}

// member returns the member key of a JSON object (the last one, as
// encoding/json and JSON.parse keep), or nil.
func member(doc any, key string) any {
	if obj, ok := doc.(map[string]any); ok {
		return obj[key]
	}
	return nil
}

func codeOf(err error) haus.ErrorCode {
	if e, ok := err.(*haus.Error); ok {
		return e.Code
	}
	return ""
}

func messageOf(err error) string {
	if e, ok := err.(*haus.Error); ok {
		return e.Message
	}
	return err.Error()
}

// ── the packages of a compile ────────────────────────────────

// registry is the packages a compile has, one per name (spec/packages.md
// §3): the official ones built in, and those it was given.
type registry struct {
	byName  map[string]*pkgData
	opened  map[string]*source // the packages imported so far, checked once each
	skipped []*pkgData         // subdirectories of folders that aren't packages
}

// newRegistry collects the packages given, with the bundles they hold, and
// checks one package per name: two with one name are duplicate-package
// unless their texts are the same, but that a package given by its
// directory or as a value comes before one found in a folder; a package
// with an official package's name must be the built-in one. The texts of the
// packages given count among those of the build (left), each once, but for
// those built in.
func newRegistry(given []Package, left *budget) (*registry, error) {
	r := &registry{byName: map[string]*pkgData{}, opened: map[string]*source{}}
	for name, d := range official {
		r.byName[name] = d
	}
	var all []*pkgData
	seen := map[*pkgData]bool{}
	var collect func(ps []Package)
	collect = func(ps []Package) {
		for _, p := range ps {
			if p.p == nil || seen[p.p] {
				continue
			}
			seen[p.p] = true
			all = append(all, p.p)
			collect(p.p.deps)
		}
	}
	collect(given)
	counted := map[string]bool{}
	for _, d := range all {
		if d.official || counted[d.key] {
			continue
		}
		counted[d.key] = true
		if err := left.take(len(d.manifestText) + len(d.schemaText)); err != nil {
			return nil, err
		}
	}
	// Packages given by their directories or as values first: they come
	// before those found in folders.
	slices.SortStableFunc(all, func(a, b *pkgData) int {
		switch {
		case a.inFolder == b.inFolder:
			return 0
		case b.inFolder:
			return -1
		}
		return 1
	})
	for _, d := range all {
		if d.skipped != nil {
			r.skipped = append(r.skipped, d)
			continue
		}
		name := d.manifest.Name
		old, ok := r.byName[name]
		switch {
		case !ok:
			r.byName[name] = d
		case old.official:
			if d.manifestText != old.manifestText || d.schemaText != old.schemaText {
				return nil, newError(haus.CodeDuplicatePackage, "%s is an official package, built in: a package given with its name "+
					"must be the built-in one, %s, and %s in %s is not (an official package can't be replaced)",
					quote(name), quote(old.manifest.Version), quote(d.manifest.Version), where(d))
			}
		case d.manifestText == old.manifestText && d.schemaText == old.schemaText:
			// The same package twice: one.
		case d.inFolder && !old.inFolder && old.dir != "":
			// A package given by its directory is used instead of one found in a folder.
		default:
			return nil, duplicate(old.manifest, where(old), d.manifest, where(d))
		}
	}
	return r, nil
}

// givenCopy checks the package given with the name of the entry file's
// package (its schema.haus, whose text is text, is the entry file), which
// is given to the build as by its directory (spec §13.3,
// packages.identity.entry-package): a package given with its name is the
// same package, or a second one, duplicate-package, whether a file imports
// the name or not; one found in a folder is replaced by it.
func (r *registry) givenCopy(entry *foundPackage, text string) error {
	d, ok := r.byName[entry.manifest.Name]
	if !ok || d.inFolder || d.manifestText == entry.manifestText && d.schemaText == text {
		return nil
	}
	return duplicate(entry.manifest, entry.dir, d.manifest, where(d))
}

// where is a package's place for a message.
func where(d *pkgData) string {
	switch {
	case d.official:
		return "this library"
	case d.dir == "":
		return "a package value"
	}
	return d.dir
}

// open returns the package called name, as a schema file to import.
func (r *registry) open(name string) (*source, error) {
	if s, ok := r.opened[name]; ok {
		return s, nil
	}
	d, ok := r.byName[name]
	if !ok {
		why := fmt.Sprintf("package %s is not among the packages given (give it with schema.WithPackage: a package "+
			"value, or one read with schema.ReadPackage or schema.ReadPackages)", name)
		if len(r.skipped) > 0 {
			dirs := make([]string, len(r.skipped))
			for i, s := range r.skipped {
				dirs[i] = fmt.Sprintf("%s (%s)", s.dir, messageOf(s.skipped))
			}
			why += fmt.Sprintf("; packages in the folders given that could not be read: %s", strings.Join(dirs, ", "))
		}
		if name == "@haus-fmt/uuid" {
			why += "; @haus-fmt/uuid is no longer a package: its type Uuid is in the standard module std/uuid " +
				"(import std/uuid (Uuid))"
		}
		return nil, notFound("%s", why)
	}
	if d.schemaErr != nil {
		return nil, d.schemaErr
	}
	if hasRulesField(d.manifestText) {
		return nil, newError(haus.CodePackageManifest, "the manifest of %s has the field rules of packages.md 0.2: "+
			"a package's rules are written in its schema.haus, in the rule language; remove the field (%s)", name, where(d))
	}
	s := &source{path: d.key, text: d.schemaText, pkg: &foundPackage{manifest: d.manifest, dir: where(d), manifestText: d.manifestText, data: d}}
	r.opened[name] = s
	return s, nil
}
