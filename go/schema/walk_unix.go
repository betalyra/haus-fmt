//go:build unix

package schema

import (
	"errors"
	"io/fs"
	"os"
	"path/filepath"
	"syscall"
)

// walkFile walks names down from the real directory dir as walk does, but
// on handles (spec §13.3, packages.files.walk-by-handle): dir is opened as an
// [os.Root], each directory on the path is opened in the one before it
// ([os.Root.OpenRoot], which opens name by name with openat and O_NOFOLLOW)
// and listed through its handle for the spelling check, and the file is
// opened in the last one with O_NOFOLLOW | O_NONBLOCK | O_NOCTTY. Each name
// is checked with Lstat in its directory's handle first, and each directory
// opened must be the one Lstat saw (the same device and inode): a directory
// swapped for a link after it was checked is never followed, whether the
// link leads out of the directory (os.Root refuses it) or inside it (it is
// another directory than the one checked). The file is opened when it is
// read: the checks after the walk come first.
func (c *fileCache) walkFile(dir string, names []string) (string, *lastFile, error) {
	wanted := filepath.Join(append([]string{dir}, names...)...)
	root, err := os.OpenRoot(dir)
	if err != nil {
		return "", nil, c.walkFailed(wanted, err)
	}
	defer func() {
		if root != nil {
			_ = root.Close()
		}
	}()
	at := dir
	for i, name := range names {
		listed, err := c.rootLists(at, root, name)
		switch {
		case err != nil:
			return "", nil, c.unlistable(wanted, name, err)
		case !listed:
			return "", nil, c.unspelled(wanted, name)
		}
		at = filepath.Join(at, name)
		fi, err := root.Lstat(name)
		switch {
		case err != nil:
			return "", nil, c.walkFailed(wanted, err)
		case isLink(fi):
			return "", nil, linkMet(name)
		case i < len(names)-1 && !fi.IsDir():
			return "", nil, c.notADir(wanted, name)
		}
		walkHook(at)
		if i < len(names)-1 {
			sub, err := root.OpenRoot(name)
			if err != nil {
				if now, lerr := root.Lstat(name); lerr == nil && isLink(now) {
					return "", nil, linkMet(name)
				}
				if errors.Is(err, fs.ErrPermission) {
					return "", nil, c.unlistable(wanted, name, err)
				}
				return "", nil, c.walkFailed(wanted, err)
			}
			// The directory opened is the one Lstat saw, not a link's target.
			if st, err := sub.Stat("."); err != nil || !os.SameFile(fi, st) {
				_ = sub.Close()
				return "", nil, linkMet(name)
			}
			_ = root.Close()
			root = sub
			continue
		}
		in := root
		root = nil // the file's from here on, which closes it
		return at, &lastFile{dir: in, before: fi, open: func() (*os.File, openState, string) { return openLast(in, name) }}, nil
	}
	return "", nil, notFound("file not found: %s", c.show(wanted))
}

// openLast opens the regular file name in dir.
func openLast(dir *os.Root, name string) (*os.File, openState, string) {
	f, err := dir.OpenFile(name, os.O_RDONLY|syscall.O_NOFOLLOW|syscall.O_NONBLOCK|syscall.O_NOCTTY, 0)
	if err == nil {
		return f, opened, ""
	}
	// Replaced by a link (ELOOP, or os.Root's "path escapes") or by
	// something else since the check, or removed.
	now, lerr := dir.Lstat(name)
	switch {
	case lerr == nil && !now.Mode().IsRegular(), errors.Is(err, syscall.ELOOP):
		return nil, notRegular, ""
	case errors.Is(err, fs.ErrNotExist):
		return nil, missing, ""
	}
	return nil, failed, errorText(err)
}

// walkHook is called with the path of each name of a walk between its check
// and its open: tests swap a directory or the file for a link there.
var walkHook = func(string) {}

// rootLists is lists for the directory at, opened as root: it is listed
// through its handle, once per load. A listing kept for at counts only if it
// is of the very directory root is open on; one put in its place since is
// listed itself.
func (c *fileCache) rootLists(at string, root *os.Root, name string) (bool, error) {
	l, ok := c.listings[at]
	if ok {
		fi, err := root.Stat(".")
		ok = err == nil && os.SameFile(l.dir, fi)
	}
	if !ok {
		l = c.left.listOpened(root.Open("."))
		c.listings[at] = l
	}
	return l.names[name], l.err
}
