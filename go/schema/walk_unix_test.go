//go:build unix

package schema

import (
	"os"
	"path/filepath"
	"strings"
	"testing"

	haus "github.com/betalyra/haus-fmt/go"
)

// loadSwapped loads app/a.schema.haus, which imports ./sub/x, with swap run
// between the check and the open of each name of the walk; outside/x is what
// a link would lead to.
func loadSwapped(t *testing.T, swap func(at string)) error {
	t.Helper()
	dir, err := filepath.EvalSymlinks(t.TempDir())
	if err != nil {
		t.Fatal(err)
	}
	writeFiles(t, dir, map[string]string{
		"app/sub/x.schema.haus":     "type X = Int",
		"outside/x.schema.haus":     "type X = String",
		"outside/sub/x.schema.haus": "type X = String",
		"app/a.schema.haus":         "import ./sub/x (X)\ntype A = X",
	})
	walkHook = swap
	defer func() { walkHook = func(string) {} }()
	_, err = Load(filepath.Join(dir, "app", "a.schema.haus"))
	return err
}

func writeFiles(t *testing.T, dir string, files map[string]string) {
	t.Helper()
	for path, text := range files {
		p := filepath.Join(dir, path)
		if err := os.MkdirAll(filepath.Dir(p), 0o755); err != nil {
			t.Fatal(err)
		}
		if err := os.WriteFile(p, []byte(text), 0o644); err != nil {
			t.Fatal(err)
		}
	}
}

func wantNotFound(t *testing.T, err error, mentions string) {
	t.Helper()
	e, ok := err.(*haus.Error)
	if !ok || e.Code != haus.CodeImportNotFound || !strings.Contains(e.Message, mentions) {
		t.Fatalf("got %v, want import-not-found mentioning %q", err, mentions)
	}
}

// A directory on an import's path swapped for a link after the walk checked
// it is not followed (spec §13.3, packages.files.walk-by-handle): a link out
// of its parent, or one to another directory inside it.
func TestWalkDoesNotFollowASwappedDirectory(t *testing.T) {
	for _, target := range []string{"../outside", "../outside/sub/.."} {
		err := loadSwapped(t, func(at string) {
			if strings.HasSuffix(at, filepath.Join("app", "sub")) {
				if err := os.Rename(at, at+".real"); err != nil {
					t.Fatal(err)
				}
				if err := os.Symlink(target, at); err != nil {
					t.Fatal(err)
				}
			}
		})
		wantNotFound(t, err, "symbolic link")
	}
	// A link inside the directory: to another directory than the one checked
	// (os.Root follows a link that stays inside; it is refused all the same).
	err := loadSwapped(t, func(at string) {
		if strings.HasSuffix(at, filepath.Join("app", "sub")) {
			other := filepath.Join(filepath.Dir(at), "other")
			if err := os.MkdirAll(other, 0o755); err != nil {
				t.Fatal(err)
			}
			if err := os.WriteFile(filepath.Join(other, "x.schema.haus"), []byte("type X = String"), 0o644); err != nil {
				t.Fatal(err)
			}
			if err := os.Rename(at, at+".real"); err != nil {
				t.Fatal(err)
			}
			if err := os.Symlink("other", at); err != nil {
				t.Fatal(err)
			}
		}
	})
	wantNotFound(t, err, "symbolic link")
}

// The file itself swapped for a link after the walk checked it is not
// followed either.
func TestWalkDoesNotFollowASwappedFile(t *testing.T) {
	err := loadSwapped(t, func(at string) {
		if strings.HasSuffix(at, "x.schema.haus") {
			if err := os.Rename(at, at+".real"); err != nil {
				t.Fatal(err)
			}
			if err := os.Symlink("../../outside/x.schema.haus", at); err != nil {
				t.Fatal(err)
			}
		}
	})
	wantNotFound(t, err, "not a regular file")
}

// Without a swap, the walk by handle reads the file.
func TestWalkByHandleReads(t *testing.T) {
	if err := loadSwapped(t, func(string) {}); err != nil {
		t.Fatal(err)
	}
}

// Each module of a directory is resolved once per build, however many imports
// name it (spec §13.3, packages.files.read-once).
func TestImportsResolveOnce(t *testing.T) {
	dir := t.TempDir()
	writeFiles(t, dir, map[string]string{
		"a.schema.haus": "import ./x (A)\nimport ./x (B)\nimport ./b (D)\nimport ./x (C)\ntype T = A",
		"b.schema.haus": "import ./x (A)\ntype D = A",
		"x.schema.haus": "type A = Int\ntype B = Int\ntype C = Int",
	})
	walked := map[string]int{}
	walkHook = func(at string) { walked[filepath.Base(at)]++ }
	defer func() { walkHook = func(string) {} }()
	if _, err := Load(filepath.Join(dir, "a.schema.haus")); err != nil {
		t.Fatal(err)
	}
	if walked["x.schema.haus"] != 1 || walked["b.schema.haus"] != 1 {
		t.Errorf("walked %v, want each file once", walked)
	}
}

// A directory's listing is kept for a build, but not used for another
// directory put in its place: that one is listed itself, so a name is still
// spelled as the directory it is opened in lists it.
func TestWalkListsAReplacedDirectory(t *testing.T) {
	dir := t.TempDir()
	writeFiles(t, dir, map[string]string{
		"a.schema.haus":       "import ./sub/x (X)\nimport ./sub/y (Y)\ntype A = X",
		"sub/x.schema.haus":   "type X = Int",
		"sub/y.schema.haus":   "type Y = Int",
		"other/Y.schema.haus": "type Y = String",
	})
	walkHook = func(at string) {
		if filepath.Base(at) != "x.schema.haus" {
			return
		}
		for _, move := range [][2]string{{"sub", "old"}, {"other", "sub"}} {
			if err := os.Rename(filepath.Join(dir, move[0]), filepath.Join(dir, move[1])); err != nil {
				t.Fatal(err)
			}
		}
	}
	defer func() { walkHook = func(string) {} }()
	_, err := Load(filepath.Join(dir, "a.schema.haus"))
	wantNotFound(t, err, "no y.schema.haus in its directory")
}
