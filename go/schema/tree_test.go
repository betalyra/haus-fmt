package schema_test

import (
	"errors"
	"fmt"
	"io/fs"
	"testing"
	"testing/fstest"

	haus "github.com/betalyra/haus-fmt/go"
	"github.com/betalyra/haus-fmt/go/schema"
)

// countingFS counts the directories opened in an fs.FS, by name.
type countingFS struct {
	fstest.MapFS
	opened map[string]int
}

func (c *countingFS) Open(name string) (fs.File, error) {
	f, err := c.MapFS.Open(name)
	if err == nil {
		if fi, serr := f.Stat(); serr == nil && fi.IsDir() {
			c.opened[name]++
		}
	}
	return f, err
}

// ReadDir counts a directory listed through fs.ReadDirFS too.
func (c *countingFS) ReadDir(name string) ([]fs.DirEntry, error) {
	c.opened[name]++
	return c.MapFS.ReadDir(name)
}

// A file tree's folder of packages is listed once, and so is each package's
// directory, however many packages and files are read (security round 2,
// R2-10: a tree was listed once per name of each path read).
func TestTreeListsEachDirectoryOnce(t *testing.T) {
	files := fstest.MapFS{}
	for i := range 50 {
		dir := fmt.Sprintf("schemas/p%d/", i)
		files[dir+"package.haus"] = &fstest.MapFile{Data: fmt.Appendf(nil, `{ name: "@acme/p%d", version: "1.0.0" }`, i)}
		files[dir+"schema.haus"] = &fstest.MapFile{Data: []byte("type T = Int")}
	}
	c := &countingFS{MapFS: files, opened: map[string]int{}}
	packages, err := schema.ReadPackagesFS(c, "schemas")
	if err != nil {
		t.Fatal(err)
	}
	if len(packages) != 50 {
		t.Fatalf("%d packages", len(packages))
	}
	for dir, n := range c.opened {
		if n > 1 {
			t.Errorf("%s listed %d times", dir, n)
		}
	}
}

// A folder of packages in a tree with more than MaxFolderEntries entries is
// too-many-files, after reading at most one entry more.
func TestTreeFolderBound(t *testing.T) {
	files := fstest.MapFS{}
	for i := range schema.MaxFolderEntries + 1 {
		files[fmt.Sprintf("schemas/f%d", i)] = &fstest.MapFile{}
	}
	_, err := schema.ReadPackagesFS(files, "schemas")
	var e *haus.Error
	if !errors.As(err, &e) || e.Code != haus.CodeTooManyFiles {
		t.Fatalf("got %v, want too-many-files", err)
	}
}
