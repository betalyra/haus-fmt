//go:build !unix

package schema

import (
	"os"
	"path/filepath"
)

// walkFile walks names down from the real directory dir by path (walk):
// Windows' reparse points are checked at each name and the file is opened
// with FILE_FLAG_OPEN_REPARSE_POINT when it is read, which leaves the race
// walk describes (spec §13.3, packages.files.walk-by-handle). The file is
// opened by its path when it is read (no lastFile).
func (c *fileCache) walkFile(dir string, names []string) (string, *lastFile, error) {
	path, err := c.walk(dir, names)
	return path, nil, err
}

// walk returns the path names lead to from the real directory dir, walked
// down one name at a time (spec §13.3, "Resolution"): each name listed by
// its directory byte for byte (on file systems that ignore case or Unicode
// normalization, ./Billing/common would find billing/common.schema.haus,
// and on Windows ./sub./x would find sub/x; a directory that can't be listed
// lists no name), and none a symbolic link, checked without following it
// (os.Lstat), so nothing behind a link is looked at; each name but the last
// a directory. The path reached has no links: it is a real path.
//
// This walk is by path: a directory on the path swapped for a link between
// the walk and the open can still be followed there (spec §13.3,
// packages.files.walk-by-handle; the file opened is still checked to be a
// regular file, the one Lstat saw). Unix walks by handle (walk_unix.go).
func (c *fileCache) walk(dir string, names []string) (string, error) {
	wanted := filepath.Join(append([]string{dir}, names...)...)
	at := dir
	for i, name := range names {
		ok, err := c.lists(at, name)
		switch {
		case err != nil:
			return "", c.unlistable(wanted, name, err)
		case !ok:
			return "", c.unspelled(wanted, name)
		}
		at = filepath.Join(at, name)
		fi, err := os.Lstat(at)
		switch {
		case err != nil:
			return "", c.walkFailed(wanted, err)
		case isLink(fi):
			return "", linkMet(name)
		case i < len(names)-1 && !fi.IsDir():
			return "", c.notADir(wanted, name)
		}
	}
	return at, nil
}
