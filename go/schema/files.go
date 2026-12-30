package schema

import (
	"errors"
	"fmt"
	"io"
	"io/fs"
	"os"
	"path/filepath"
	"strings"
	"unicode/utf8"

	haus "github.com/betalyra/haus-fmt/go"
)

// Reading the files of a schema and of packages (spec §13.3): the rules here
// say whether a file may be read. Reading happens in [ReadSources],
// [ReadPackage] and [ReadPackages], never while a schema is compiled or data
// is parsed, and never over the network (§9.2).
//
// Every file is a regular file, read the same way (spec §13.3, "Files
// read"): lstat the path, open it without following a link at its last name
// and without blocking (O_NOFOLLOW | O_NONBLOCK | O_NOCTTY on Unix;
// FILE_FLAG_OPEN_REPARSE_POINT on Windows), check on the opened file that it
// is a regular file, the same one the path named, and read from it, so the
// file checked is the file read. A schema file outside packages is opened
// by its real path. Each name a build looks up itself (package.haus,
// schema.haus) and each name of a relative import is spelled as its
// directory lists it; a directory that can't be listed lists nothing.
//
// Only the entry file and the root option are resolved to real paths
// (filepath.EvalSymlinks), once, at the start, and package directories, which
// may be links. A relative import follows no link: it is walked down name by
// name from the importing file's real directory, none a symbolic link
// (os.Lstat), so the path reached is a real path and its root check is on
// the text.

// The limits of spec §13.3.
const (
	// MaxManifest is the largest package.haus, in bytes (64 KiB).
	MaxManifest = 64 << 10
	// MaxFile is the largest schema file, in bytes (1 MiB).
	MaxFile = 1 << 20
	// MaxFolderEntries is the most entries a folder of packages may have.
	MaxFolderEntries = 4096
	// MaxFiles is the most schema files one schema reads, the root included.
	MaxFiles = 256
	// MaxTexts is the most bytes that the schema files and manifests of one
	// build have together (16 MiB), read from files or given as values: of
	// one call of [ReadSources], [ReadPackage] or [ReadPackages], and of one
	// [Compile].
	MaxTexts = 16 << 20
	// MaxEntries is the most entries of the directories that one build lists
	// to check how names are spelled, together; a folder of packages has its
	// own limit, MaxFolderEntries.
	MaxEntries = 1 << 20
)

// budget is what a build may still read and list (spec §13.3, "Files and
// limits"): it stops at the byte or the entry over it.
type budget struct {
	texts   int64
	entries int
}

func newBudget() budget { return budget{texts: MaxTexts, entries: MaxEntries} }

// take counts a text of n bytes.
func (b *budget) take(n int) error {
	if int64(n) > b.texts {
		return errTexts
	}
	b.texts -= int64(n)
	return nil
}

// The errors of a build over a limit of all its files together: it ends,
// whichever file was read (tooMany).
var (
	errTexts   = newError(haus.CodeTooManyFiles, "the files of the build have more than %d bytes together", MaxTexts)
	errEntries = newError(haus.CodeTooManyFiles, "the directories to look names up in have more than %d entries together", MaxEntries)
	errFiles   = newError(haus.CodeTooManyFiles, "more than %d schema files are imported", MaxFiles)
)

// tooMany reports whether err is a limit of the whole build, not an error of
// one file.
func tooMany(err error) bool { return codeOf(err) == haus.CodeTooManyFiles }

// fileKind is which file is read, and so its limit.
type fileKind uint8

const (
	kindManifest      fileKind = iota // a package's package.haus: at most 64 KiB
	kindPackageSchema                 // a package's schema.haus
	kindSchema                        // a schema file outside packages, read at its real path
)

func (k fileKind) limit() int64 {
	if k == kindManifest {
		return MaxManifest
	}
	return MaxFile
}

// openState is what opening a file gave.
type openState uint8

const (
	opened openState = iota
	missing
	notRegular // a symbolic link, a directory, a FIFO, …: not read
	tooLarge
	overBudget // over what the build may still read or list: not read
	failed
)

type openResult struct {
	state openState
	text  string // shared by every use
	size  int64
	err   string
	over  error // why it is overBudget
}

// errNotRegular is an open that found something other than a regular file.
var errNotRegular = errors.New("not a regular file")

// readFile reads the regular file at path, of at most limit bytes and the
// left bytes the build may still read: never through a link at its last
// name, never blocking on a FIFO or a device, and checked on the opened file
// (the same file as the path's, a regular one).
func readFile(path string, limit, left int64) openResult {
	before, err := os.Lstat(path)
	switch {
	case errors.Is(err, fs.ErrNotExist):
		return openResult{state: missing}
	case err != nil:
		return openResult{state: failed, err: errorText(err)}
	case !before.Mode().IsRegular():
		return openResult{state: notRegular}
	}
	f, err := openFile(path)
	if err != nil {
		if errors.Is(err, fs.ErrNotExist) {
			return openResult{state: missing}
		}
		if fi, lerr := os.Lstat(path); errors.Is(err, errNotRegular) || lerr == nil && !fi.Mode().IsRegular() {
			return openResult{state: notRegular}
		}
		return openResult{state: failed, err: errorText(err)}
	}
	defer func() { _ = f.Close() }()
	fi, err := f.Stat()
	if err != nil {
		return openResult{state: failed, err: errorText(err)}
	}
	if !fi.Mode().IsRegular() || !os.SameFile(before, fi) {
		return openResult{state: notRegular}
	}
	return readOpened(f, fi.Size(), limit, left)
}

// readOpened reads an opened regular file of the given size: at most limit
// bytes and the left bytes the build may still read, and one more to see
// that there is no more. A file over both limits is too large itself.
func readOpened(f io.Reader, size, limit, left int64) openResult {
	over := func(n int64) (openResult, bool) {
		switch {
		case n > limit:
			return openResult{state: tooLarge, size: n}, true
		case n > left:
			return openResult{state: overBudget, size: n, over: errTexts}, true
		}
		return openResult{}, false
	}
	if r, ok := over(size); ok {
		return r
	}
	var b strings.Builder
	b.Grow(int(max(size, 0)))
	n, err := io.Copy(&b, io.LimitReader(f, min(limit, left)+1))
	if err != nil {
		return openResult{state: failed, err: errorText(err)}
	}
	if r, ok := over(n); ok {
		return r
	}
	return openResult{state: opened, text: b.String()}
}

// errorText is an error without the path it names (an absolute path, which
// messages don't show).
func errorText(err error) string {
	var pe *fs.PathError
	if errors.As(err, &pe) {
		return pe.Err.Error()
	}
	var le *os.LinkError
	if errors.As(err, &le) {
		return le.Err.Error()
	}
	return err.Error()
}

// within is a file read for one use, as another use with its own limit sees it.
func within(r openResult, kind fileKind) openResult {
	switch {
	case r.state == opened && int64(len(r.text)) > kind.limit():
		return openResult{state: tooLarge, size: int64(len(r.text))}
	case r.state == overBudget && r.size > kind.limit():
		return openResult{state: tooLarge, size: r.size}
	}
	return r
}

// realPath returns the absolute path with every link resolved.
func realPath(path string) (string, error) {
	abs, err := filepath.Abs(path)
	if err != nil {
		return "", err
	}
	return filepath.EvalSymlinks(abs)
}

// inside reports whether path is dir or inside it, by names (vendor/common-x
// is not inside vendor/common).
func inside(dir, path string) bool {
	rel, err := filepath.Rel(dir, path)
	return err == nil && !filepath.IsAbs(rel) && rel != ".." && !strings.HasPrefix(rel, ".."+string(filepath.Separator))
}

// fileCache is the files one schema reads, each once (spec §13.3), by real
// path (or, in a file tree, by its key): every use sees the same bytes, and
// each kind of file keeps its own size limit. root is the directory paths
// in messages are relative to (spec §13.3, "The root").
type fileCache struct {
	root string
	// entry is the id of the entry file, without ./, when its imports are
	// read (see entryAgain).
	entry    string
	opened   map[string]openResult
	listings map[string]listing
	left     budget
	// full is set when the build has MaxFiles schema files: one it hasn't
	// read yet is not opened.
	full bool
	// recording is set when the sources are read: what the relative imports
	// gave is kept for the compile. replay is set when they are compiled:
	// nothing is read, the imports give what reading kept.
	recording, replay *replayed
}

func newFileCache(root string) *fileCache {
	return &fileCache{root: root, opened: map[string]openResult{}, listings: map[string]listing{},
		left: newBudget()}
}

// listing is the names a directory lists, or why it can't be listed.
type listing struct {
	names map[string]bool
	dir   fs.FileInfo // the directory listed, as its handle saw it
	err   error
}

// listOpened lists the directory that was opened as f, and closes it: up to
// the entry over those the build may still list (errEntries).
func (b *budget) listOpened(f *os.File, err error) listing {
	if err != nil {
		return listing{err: err}
	}
	defer func() { _ = f.Close() }()
	dir, err := f.Stat()
	if err != nil {
		return listing{err: err}
	}
	names := map[string]bool{}
	for {
		batch, err := f.Readdirnames(min(256, b.entries+1))
		for _, n := range batch {
			names[n] = true
		}
		if len(batch) > b.entries {
			return listing{err: errEntries}
		}
		b.entries -= len(batch)
		switch {
		case errors.Is(err, io.EOF):
			return listing{names: names, dir: dir}
		case err != nil:
			return listing{err: err}
		}
	}
}

// lists reports whether dir lists name, spelled byte for byte. An error
// says that dir can't be listed: then it shows no name (spec §13.3,
// "Spelling"); or that the build has listed too much (tooMany). A load lists
// each directory once.
func (c *fileCache) lists(dir, name string) (bool, error) {
	l, ok := c.listings[dir]
	if !ok {
		l = c.left.listOpened(openDir(dir))
		c.listings[dir] = l
	}
	return l.names[name], l.err
}

// hasManifest reports whether dir has a package.haus, spelled so. A
// directory that can't be listed has one if something is there by that
// name: it may be a package, whose files are then not imported. An error
// says that the build has listed too much.
func (c *fileCache) hasManifest(dir string) (bool, error) {
	ok, err := c.lists(dir, ManifestFile)
	switch {
	case tooMany(err):
		return false, err
	case err != nil:
		_, lerr := os.Lstat(filepath.Join(dir, ManifestFile))
		return lerr == nil, nil
	}
	return ok, nil
}

// shown is a path for a message, as the platform writes it (app\x on
// Windows), with its control and bidirectional characters escaped (spec
// §9.2).
func shown(path string) string { return quoteAt(path, maxShownPath) }

// show is a path for a message: relative to the root (../vendor/x for one
// outside it), never absolute; a file tree's paths as their keys
// (fs1:money/schema.haus).
func (c *fileCache) show(path string) string {
	if c.root != "" && !isTreeKey(path) {
		if rel, err := filepath.Rel(c.root, path); err == nil {
			return shown(rel)
		}
	}
	return shown(path)
}

// open reads the file name in the package or directory at, as kind says,
// and returns the key it is cached by.
func (c *fileCache) open(at place, name string, kind fileKind) (string, openResult) {
	key := at.file(name)
	r, ok := c.opened[key]
	if !ok {
		r = at.read(c, name, max(MaxFile, MaxManifest))
		c.keep(key, r)
	}
	return key, within(r, kind)
}

// keep keeps what was read of the file key, and counts it.
func (c *fileCache) keep(key string, r openResult) {
	c.opened[key] = r
	c.left.texts -= int64(len(r.text))
}

// manifest reads and checks the manifest of the package at at.
func (c *fileCache) manifest(at place) (Manifest, string, error) {
	path, r := c.open(at, ManifestFile, kindManifest)
	invalid := func(why string) error {
		return &haus.Error{Code: haus.CodePackageManifest, Message: why, File: c.show(path)}
	}
	switch r.state {
	case missing:
		return Manifest{}, "", notFound("%s is not a schema package: it has no %s", c.show(at.dir), ManifestFile)
	case notRegular:
		return Manifest{}, "", newError(haus.CodePackagePath,
			"the manifest %s is a symbolic link or not a regular file; it is not read", c.show(path))
	case tooLarge:
		return Manifest{}, "", invalid(fmt.Sprintf("the manifest has %d bytes, more than 64 KiB", r.size))
	case overBudget:
		return Manifest{}, "", r.over
	case failed:
		return Manifest{}, "", &haus.Error{Code: haus.CodeImportNotFound, Message: r.err, File: c.show(path)}
	}
	if !utf8.ValidString(r.text) {
		return Manifest{}, "", invalid("the manifest is not UTF-8")
	}
	m, why := parseManifest([]byte(r.text))
	if why != "" {
		return Manifest{}, "", invalid(why)
	}
	return m, r.text, nil
}

// schemaText reads a schema file: a package's schema.haus, or a file outside
// packages at its real path. missingWhy says why a missing one is missing.
func (c *fileCache) schemaText(at place, name string, kind fileKind, missingWhy func() string) (string, error) {
	path, r := c.open(at, name, kind)
	return c.textOf(path, r, kind, missingWhy)
}

// walkedText reads the file of a relative import at path (a real path),
// which a walk by handle reached and opened as last: read from that handle,
// unless the file was read already. Where the walk is by path (last is
// nil), the file is opened by its path.
func (c *fileCache) walkedText(path string, last *lastFile, missingWhy func() string) (string, error) {
	if last == nil {
		return c.schemaText(onDisk(filepath.Dir(path)), filepath.Base(path), kindSchema, missingWhy)
	}
	r, ok := c.opened[path]
	if !ok {
		r = last.read(max(MaxFile, MaxManifest), c.left.texts)
		if r.state == opened {
			c.keep(path, r)
		}
	}
	return c.textOf(path, within(r, kindSchema), kindSchema, missingWhy)
}

// lastFile is the file at the end of a walk by handle, in the directory dir,
// which Lstat saw as before. It is opened when it is read: the checks after
// the walk come first.
type lastFile struct {
	dir    *os.Root
	before fs.FileInfo
	open   func() (f *os.File, state openState, why string) // f is nil if it can't be
}

func (l *lastFile) close() {
	if l != nil {
		_ = l.dir.Close()
	}
}

// read opens and reads it: a regular file, the one Lstat saw, of at most
// limit bytes and the left bytes the build may still read.
func (l *lastFile) read(limit, left int64) openResult {
	// A link, a directory, a FIFO, a device: never opened.
	if !l.before.Mode().IsRegular() {
		return openResult{state: notRegular}
	}
	f, state, why := l.open()
	if f == nil {
		return openResult{state: state, err: why}
	}
	defer func() { _ = f.Close() }()
	fi, err := f.Stat()
	switch {
	case err != nil:
		return openResult{state: failed, err: errorText(err)}
	case !fi.Mode().IsRegular() || !os.SameFile(l.before, fi):
		return openResult{state: notRegular}
	}
	return readOpened(f, fi.Size(), limit, left)
}

// textOf is the text of the schema file at path, read as r.
func (c *fileCache) textOf(path string, r openResult, kind fileKind, missingWhy func() string) (string, error) {
	switch r.state {
	case opened:
		return r.text, nil
	case missing:
		return "", notFound("%s", missingWhy())
	case notRegular:
		if kind == kindPackageSchema {
			return "", newError(haus.CodePackagePath, "%s is a symbolic link or not a regular file; it is not read", c.show(path))
		}
		return "", notFound("%s is not a regular file; it is not read", c.show(path))
	case tooLarge:
		return "", newError(haus.CodeFileTooLarge, "%s has %d bytes, more than 1 MiB; it is not read", c.show(path), r.size)
	case overBudget:
		return "", r.over
	}
	return "", notFound("%s: %s", c.show(path), r.err)
}

// source is a schema file an import names, read.
type source struct {
	path string // its real path (or key): two imports reach the same file when it is the same
	text string
	pkg  *foundPackage // for a package's schema.haus
}

// foundPackage is a package, with its manifest checked.
type foundPackage struct {
	manifest     Manifest
	dir          string // as messages show it
	manifestText string // copies of a package have the same
	data         *pkgData
}

// openRelative reads the file module (./common, ../shared/money, of the
// grammar's path, checked when the importing file was parsed) imports, next
// to the file at from (a real path inside the root; "" for a schema given as
// text, which imports no files), in the order of spec §13.3 ("Resolution"):
//
//   - a package imports no files (package-path): pkg is the name of the
//     package whose schema.haus the importing file was read as, or "" (what
//     is above it on the disk doesn't matter: an application's file may sit
//     in a package's directory);
//   - a path whose ".." names go above the root is import-outside-root,
//     checked on the text, before anything is looked at;
//   - the walk down its names from the importing file's real directory: each
//     name listed by its directory with that spelling, and none a symbolic
//     link, checked without following it (import-not-found; nothing behind a
//     link is looked at), so the path reached is a real path inside the root;
//   - the directories from the file's up to the root, the root included,
//     aren't a package's (package-path: a file outside a package imports no
//     file inside one), and can be listed to check that (import-not-found);
//   - the file isn't the entry file again, by its id (import-cycle);
//   - a file the build hasn't read yet is within MaxFiles (too-many-files);
//   - the file is opened: a regular file (import-not-found), within its limit
//     (file-too-large) and that of all the build's files (too-many-files).
//
// A build resolves each module of a directory once: what the first import
// found is what every later one finds.
func (c *fileCache) openRelative(module, from, pkg string) (*source, error) {
	if from == "" {
		return nil, newError(haus.CodeImportUnavailable, "a schema read from text imports no files (load it from its file)")
	}
	if pkg != "" {
		return nil, newError(haus.CodePackagePath, "the schema of %s can't import files, only packages by name", pkg)
	}
	switch {
	case c.replay != nil && c.replay.virtual != nil:
		return c.virtualRelative(module, from)
	case c.replay != nil:
		r, ok := c.replay.rel[relKey{filepath.Dir(from), module}]
		if !ok {
			return nil, notFound("%s was not read with the schema's sources", quote(module))
		}
		return r.src, r.err
	}
	key := relKey{filepath.Dir(from), module}
	if c.recording != nil {
		if r, ok := c.recording.rel[key]; ok {
			return r.src, r.err
		}
	}
	src, err := c.readRelative(module, from)
	if c.recording != nil {
		c.recording.rel[key] = relResult{src, err}
	}
	return src, err
}

// readRelative reads the file of a relative import from the file system,
// in the order of openRelative.
func (c *fileCache) readRelative(module, from string) (*source, error) {
	if isTreeKey(from) {
		// Only packages are in file trees.
		return nil, newError(haus.CodePackagePath, "the schema of the package in %s can't import files, only packages by name",
			c.show(filepath.Dir(from)))
	}
	// The grammar's path: "./" or "../"…, then names (no ".", "..", empty).
	names := strings.Split(module+Extension, "/")
	if names[0] == "." {
		names = names[1:]
	}
	base := filepath.Dir(from)
	for len(names) > 0 && names[0] == ".." {
		if base == c.root || !inside(c.root, base) {
			// The path it resolves to from the root, on the text (spec §13.3, packages.root.import-in-messages).
			target := filepath.Join(append([]string{base}, names...)...)
			return nil, newError(haus.CodeImportOutsideRoot, "%s is above the root directory of the build: a relative import "+
				"stays inside it (give the build a root option that contains both files, or import a package)", c.show(target))
		}
		base, names = filepath.Dir(base), names[1:]
	}
	// By handle where the platform can (spec §13.3, packages.files.walk-by-handle).
	path, last, err := c.walkFile(base, names)
	if err != nil {
		return nil, err
	}
	defer last.close()
	// An application's file doesn't reach into a package: it imports the package by name.
	if err := c.inPackage(path); err != nil {
		return nil, err
	}
	if err := c.entryAgain(path, last); err != nil {
		return nil, err
	}
	if _, read := c.opened[path]; c.full && !read {
		return nil, errFiles
	}
	text, err := c.walkedText(path, last, func() string { return "file not found: " + c.show(path) })
	if err != nil {
		return nil, err
	}
	return &source{path: path, text: text}, nil
}

// entryAgain fails if the file at path, which a walk reached as last, isn't
// the entry file but has its id: order.schema.haus, beside an entry file
// order. An import of it is one of the entry file itself (spec §13.3,
// "Identity"), import-cycle, and it is not read. Without a regular file
// there, reading says what is wrong.
func (c *fileCache) entryAgain(path string, last *lastFile) error {
	if _, read := c.opened[path]; read || relativeID(c.root, path) != c.entry {
		return nil // the entry file's own path is read, and a cycle of the loader
	}
	var fi fs.FileInfo
	if last != nil {
		fi = last.before
	} else if at, err := os.Lstat(path); err == nil {
		fi = at
	}
	if fi == nil || !fi.Mode().IsRegular() {
		return nil
	}
	return newError(haus.CodeImportCycle, "%s has the id of the file the build starts from, ./%s, so it is an import of that file itself",
		c.show(path), c.entry)
}

// The messages of a walk down a relative import's names; wanted is the
// path it walks to.

func (c *fileCache) unlistable(wanted, name string, err error) error {
	if tooMany(err) {
		return err
	}
	return notFound("file not found: %s (the directory of %s can't be listed: %s)", c.show(wanted), quote(name), errorText(err))
}

func (c *fileCache) unspelled(wanted, name string) error {
	return notFound("file not found: %s (no %s in its directory: names are spelled as the directory lists them)",
		c.show(wanted), quote(name))
}

func linkMet(name string) error {
	return notFound("%s is a symbolic link: a relative import follows no link, and nothing behind it is read", quote(name))
}

func (c *fileCache) notADir(wanted, name string) error {
	return notFound("file not found: %s (%s is not a directory)", c.show(wanted), quote(name))
}

func (c *fileCache) walkFailed(wanted string, err error) error {
	return notFound("file not found: %s: %s", c.show(wanted), errorText(err))
}

// inPackage fails if the file at path (a real path inside the root) is in a
// package's directory (spec §13.3, "Imports"): the directories from its own
// up to the root, the root included, each a package's when it lists
// package.haus. One that can't be listed can't show whether it is a
// package's: the import fails (import-not-found), never passes as one
// outside a package.
func (c *fileCache) inPackage(path string) error {
	for d := filepath.Dir(path); inside(c.root, d); d = filepath.Dir(d) {
		ok, err := c.lists(d, ManifestFile)
		switch {
		case tooMany(err):
			return err
		case err != nil:
			return notFound("whether %s is a package's directory can't be checked (it can't be listed); it is not read", c.show(d))
		case ok:
			return newError(haus.CodePackagePath, "%s is in the package directory %s: import the package by its name", c.show(path), c.show(d))
		case d == c.root || filepath.Dir(d) == d:
			return nil
		}
	}
	return nil
}

// entryText reads the entry file at its real path: a package's schema.haus
// is read as one.
func (c *fileCache) entryText(resolved string) (string, error) {
	kind := kindSchema
	isPackage, err := c.isPackageSchema(resolved)
	switch {
	case err != nil:
		return "", err
	case isPackage:
		kind = kindPackageSchema
	}
	return c.schemaText(onDisk(filepath.Dir(resolved)), filepath.Base(resolved), kind,
		func() string { return "file not found: " + c.show(resolved) })
}

// isPackageSchema reports whether the file at path is a package's
// schema.haus: next to a package.haus. An error says that the build has
// listed too much.
func (c *fileCache) isPackageSchema(path string) (bool, error) {
	if filepath.Base(path) != SchemaFile {
		return false, nil
	}
	return c.hasManifest(filepath.Dir(path))
}

// packageOfFile returns the package whose schema.haus is the file at path
// (a real path), if it is one, with its manifest checked.
func packageOfFile(path string, files *fileCache) (*foundPackage, error) {
	if files.replay != nil {
		return files.replay.entryPkg, nil
	}
	if isPackage, err := files.isPackageSchema(path); err != nil || !isPackage {
		return nil, err
	}
	dir := filepath.Dir(path)
	m, text, err := files.manifest(onDisk(dir))
	if err != nil {
		return nil, err
	}
	return &foundPackage{manifest: m, dir: files.show(dir), manifestText: text}, nil
}

// entryNames checks the names on the entry file's path from the build's
// root (rel, /-separated: its directories and its own name) are path names
// as an import spells them (grammar.ebnf path_name), so that every id has
// one form (spec §13.3, packages.identity.entry-names): else
// import-not-found, naming the first that isn't, before the file is read.
func entryNames(rel string) error {
	for name := range strings.SplitSeq(rel, "/") {
		if !isPathName(name) {
			return notFound("\"%s\" on the entry file's path is not a name an import can spell (a letter, digit, _ or - first, "+
				"then letters, digits, _ . -, no . at the end): its types would have no id", quote(name))
		}
	}
	return nil
}

// isPathName reports whether name is a path name: [A-Za-z0-9_.-], with no '.'
// at its start or end (Windows drops one at the end of a file's name).
func isPathName(name string) bool {
	for i := 0; i < len(name); i++ {
		b := name[i]
		ok := 'a' <= b && b <= 'z' || 'A' <= b && b <= 'Z' || '0' <= b && b <= '9' || b == '_' || b == '-' || b == '.' && i > 0 && i < len(name)-1
		if !ok {
			return false
		}
	}
	return name != ""
}

// relativeID returns the id of a file outside packages: its path from
// base (the build's root), /-separated, without .schema.haus at its end
// (billing/common; an entry file app.haus keeps its whole name). Different
// files have different ids.
func relativeID(base, path string) string {
	rel, err := filepath.Rel(base, path)
	if err != nil {
		rel = path
	}
	return strings.TrimSuffix(filepath.ToSlash(rel), Extension)
}

func newError(code haus.ErrorCode, format string, args ...any) *haus.Error {
	return &haus.Error{Code: code, Message: fmt.Sprintf(format, args...)}
}

func notFound(format string, args ...any) *haus.Error {
	return newError(haus.CodeImportNotFound, format, args...)
}

// inFile sets the file of an error that has none.
func inFile(err error, shownPath string) error {
	var e *haus.Error
	if errors.As(err, &e) && e.File == "" {
		c := *e
		c.File = shownPath
		return &c
	}
	return err
}

// duplicate is duplicate-package: two packages with one name, in the
// directories shown as aDir and bDir.
func duplicate(a Manifest, aDir string, b Manifest, bDir string) *haus.Error {
	copies := ""
	if a.Version == b.Version {
		copies = fmt.Sprintf(" (two copies of %s whose files or imports differ)", quote(a.Version))
	}
	return newError(haus.CodeDuplicatePackage, "two packages are called %s: %s in %s and %s in %s%s",
		quote(a.Name), quote(a.Version), aDir, quote(b.Version), bDir, copies)
}
