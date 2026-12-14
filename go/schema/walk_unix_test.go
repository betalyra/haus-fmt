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
	for path, text := range map[string]string{
		"app/sub/x.schema.haus":     "type X = Int",
		"outside/x.schema.haus":     "type X = String",
		"outside/sub/x.schema.haus": "type X = String",
		"app/a.schema.haus":         "import ./sub/x (X)\ntype A = X",
	} {
		p := filepath.Join(dir, path)
		if err := os.MkdirAll(filepath.Dir(p), 0o755); err != nil {
			t.Fatal(err)
		}
		if err := os.WriteFile(p, []byte(text), 0o644); err != nil {
			t.Fatal(err)
		}
	}
	walkHook = swap
	defer func() { walkHook = func(string) {} }()
	_, err = Load(filepath.Join(dir, "app", "a.schema.haus"))
	return err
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
