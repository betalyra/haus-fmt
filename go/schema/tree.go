package schema

import (
	"errors"
	"fmt"
	"io/fs"
	"path"
	"path/filepath"
	"slices"
	"strings"
	"sync"
	"sync/atomic"
)

// Packages given as a read-only tree of files that code provides, an
// [fs.FS] (spec §13.3, packages.explicit.file-tree): a Go module can embed
// a schema package (//go:embed) and give it with [Explicit.PackageFS]. A
// tree is a package under the rules of a directory: its package.haus and
// schema.haus, the version check, the limits, exact names, and no links. A
// tree that can hold links (os.DirFS) follows none: every name on the way
// to a file is listed by its directory with that spelling and is a
// directory, and the file itself is listed as a regular file, then checked
// again on the opened file. An fs.FS opens files without asking whether
// they block, so a file swapped for a FIFO between the listing and the open
// of an os.DirFS can block the build; an embed.FS has no such files.

// place is a directory a package's files are read in: on disk (dir, a real
// path), or in a file tree (tree, at inner; dir is then its key).
type place struct {
	dir   string
	tree  *tree
	inner string
}

// onDisk is the directory dir (a real path) on disk.
func onDisk(dir string) place { return place{dir: dir} }

// file is the real path, or key, of the file name in p.
func (p place) file(name string) string {
	if p.tree != nil {
		return p.dir + "/" + name
	}
	return filepath.Join(p.dir, name)
}

// read reads the file name in p, of at most limit bytes: listed by its
// directory with that spelling (a directory that can't be listed lists
// nothing), and a regular file. c keeps the listings of a load (or nil).
func (p place) read(c *fileCache, name string, limit int64) openResult {
	if p.tree != nil {
		return p.tree.read(path.Join(p.inner, name), limit, c.left.texts)
	}
	switch ok, err := c.lists(p.dir, name); {
	case tooMany(err):
		return openResult{state: overBudget, over: err}
	case err != nil || !ok:
		return openResult{state: missing}
	}
	return readFile(filepath.Join(p.dir, name), limit, c.left.texts)
}

// tree is a file tree given in code, for one call that reads it. Its id
// names it in keys and messages (fs1:money/schema.haus): the files of two
// trees are never the same file. Each of its directories is listed once,
// within the limits of a directory on disk.
type tree struct {
	fsys fs.FS
	id   string

	mu       sync.Mutex
	listings map[string]treeListing
	entries  int // those it may still list, but for the folder of packages
}

// treeListing is the entries of a tree's directory, by name, or why they
// can't be read.
type treeListing struct {
	entries map[string]fs.DirEntry
	sorted  []fs.DirEntry // by name
	err     error
}

var trees atomic.Uint64

func newTree(fsys fs.FS) *tree {
	return &tree{fsys: fsys, id: fmt.Sprintf("fs%d", trees.Add(1)), listings: map[string]treeListing{}, entries: MaxEntries}
}

// list returns the entries of the directory dir of the tree, read once, up
// to the one over those the tree may still list (errEntries).
func (t *tree) list(dir string) treeListing {
	t.mu.Lock()
	defer t.mu.Unlock()
	if l, ok := t.listings[dir]; ok {
		return l
	}
	l := t.readDir(dir, t.entries, errEntries)
	t.entries -= len(l.sorted)
	t.listings[dir] = l
	return l
}

// listFolder is list for a folder of packages, which has a limit of its own:
// over is the error of one with more than MaxFolderEntries entries.
func (t *tree) listFolder(dir string, over error) treeListing {
	t.mu.Lock()
	defer t.mu.Unlock()
	l := t.readDir(dir, MaxFolderEntries, over)
	t.listings[dir] = l
	return l
}

// readDir reads the entries of the directory dir, through its
// fs.ReadDirFile: up to the one after the first most, then the error over. A
// tree whose directories are no fs.ReadDirFile is read with fs.ReadDir (an
// fs.ReadDirFS), which reads them whole before they are counted.
func (t *tree) readDir(dir string, most int, over error) treeListing {
	var entries []fs.DirEntry
	f, err := t.fsys.Open(dir)
	if err != nil {
		return treeListing{err: err}
	}
	if rd, ok := f.(fs.ReadDirFile); ok {
		for err == nil && len(entries) <= most {
			var batch []fs.DirEntry
			batch, err = rd.ReadDir(min(256, most+1-len(entries)))
			entries = append(entries, batch...)
		}
		if isEOF(err) {
			err = nil
		}
	} else {
		entries, err = fs.ReadDir(t.fsys, dir)
	}
	_ = f.Close()
	switch {
	case len(entries) > most:
		return treeListing{err: over}
	case err != nil:
		return treeListing{err: err}
	}
	slices.SortFunc(entries, func(a, b fs.DirEntry) int { return strings.Compare(a.Name(), b.Name()) })
	byName := make(map[string]fs.DirEntry, len(entries))
	for _, e := range entries {
		byName[e.Name()] = e
	}
	return treeListing{entries: byName, sorted: entries}
}

func (t *tree) at(inner string) place {
	return place{dir: t.id + ":" + inner, tree: t, inner: inner}
}

// isTreeKey reports whether p is the key of a file tree's directory or file
// (fs1:money), not a path on disk.
func isTreeKey(p string) bool {
	i := strings.IndexByte(p, ':')
	return i > 2 && strings.HasPrefix(p, "fs") && allDigits(p[2:i])
}

// entry finds name in the tree: each name on its way is listed by its
// directory with that spelling and is a directory (not a link). found is
// false if it isn't there; an error says a directory couldn't be listed.
func (t *tree) entry(name string) (typ fs.FileMode, found bool, err error) {
	if !fs.ValidPath(name) {
		return 0, false, nil
	}
	if name == "." {
		return fs.ModeDir, true, nil
	}
	dir := "."
	parts := strings.Split(name, "/")
	for i, part := range parts {
		// Each directory listed once (list), not once per file read.
		l := t.list(dir)
		if l.err != nil {
			return 0, false, l.err
		}
		e := l.entries[part]
		switch {
		case e == nil:
			return 0, false, nil
		case i == len(parts)-1:
			return e.Type(), true, nil
		case !e.Type().IsDir():
			return 0, false, nil
		}
		dir = path.Join(dir, part)
	}
	return 0, false, nil
}

// dir fails if inner is no directory of the tree, reached without links.
func (t *tree) dir(inner string) error {
	typ, ok, err := t.entry(inner)
	switch {
	case tooMany(err):
		return err
	case err != nil || !ok || !typ.IsDir():
		return notFound("%s is not a directory of the file tree (reached without links)", quote(inner))
	}
	return nil
}

// read reads the regular file name of the tree, of at most limit bytes and
// the left bytes the build may still read.
func (t *tree) read(name string, limit, left int64) openResult {
	typ, ok, err := t.entry(name)
	switch {
	case tooMany(err):
		return openResult{state: overBudget, over: err}
	case err != nil || !ok:
		return openResult{state: missing}
	case !typ.IsRegular():
		return openResult{state: notRegular}
	}
	f, err := t.fsys.Open(name)
	if err != nil {
		if errors.Is(err, fs.ErrNotExist) {
			return openResult{state: missing}
		}
		return openResult{state: failed, err: errorText(err)}
	}
	defer func() { _ = f.Close() }()
	fi, err := f.Stat()
	switch {
	case err != nil:
		return openResult{state: failed, err: errorText(err)}
	case !fi.Mode().IsRegular():
		return openResult{state: notRegular}
	}
	return readOpened(f, fi.Size(), limit, left)
}
