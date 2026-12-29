package schema_test

import (
	"io/fs"
	"os"
	"path/filepath"
	"runtime"
	"slices"
	"strings"
	"testing"
	"testing/fstest"

	haus "github.com/betalyra/haus-fmt/go"
	"github.com/betalyra/haus-fmt/go/schema"
)

// Import resolution beyond the package suite (spec §13.3): directories
// that can't be listed, file ids, and packages read from file trees.

// wantCode fails unless err has the code want.
func wantCode(t *testing.T, err error, want haus.ErrorCode) {
	t.Helper()
	if code, _ := codeAndPath(err); code != want {
		t.Fatalf("got %v, want %s", err, want)
	}
}

// TestParseImportsOnlyBuiltInPackages: a schema read from text alone
// imports the official packages, built in (spec/packages.md §3), with or
// without a major version; a package nothing gives is import-not-found, a
// relative import import-unavailable, and a version that isn't a major
// version import-version. The schema-check fuzzer's case, which Lean's
// checker, without a resolver, rejects as import-unavailable.
func TestParseImportsOnlyBuiltInPackages(t *testing.T) {
	for _, text := range []string{
		"import @haus-fmt/money@1 (Money)\ntype O = { b: Int64 }",
		"import @haus-fmt/money (Money)\ntype O = { total: Money }",
		"import std/time (DateTime)import@haus-fmt/money@1(Money)/**/type T = { at: DateTime }",
	} {
		if _, err := schema.Parse([]byte(text)); err != nil {
			t.Errorf("%q: %v", text, err)
		}
	}
	for text, want := range map[string]haus.ErrorCode{
		"import @acme/money@1 (Money)\ntype O = Money":       haus.CodeImportNotFound,
		"import @acme/money (Money)\ntype O = Money":         haus.CodeImportNotFound,
		"import ./common (A9)\ntype O = A9":                  haus.CodeImportUnavailable,
		"import @haus-fmt/money@1.1 (Money)\ntype O = Money": haus.CodeImportVersion,
		"import @haus-fmt/money@1 (Nope)\ntype O = Nope":     haus.CodeUnknownImport,
	} {
		_, err := schema.Parse([]byte(text))
		wantCode(t, err, want)
	}
}

// TestUnlistableDirectory: a directory that can't be listed can't show how
// a name is spelled, so the name is not found there, although the file
// could be opened (spec §13.3, "Spelling").
func TestUnlistableDirectory(t *testing.T) {
	if runtime.GOOS == "windows" || os.Geteuid() == 0 {
		t.Skip("permissions: Unix, not as root")
	}
	root := t.TempDir()
	write(t, filepath.Join(root, "app", "a.schema.haus"), "import ./sub/x (X)\ntype Root = { x: X }")
	write(t, filepath.Join(root, "app", "sub", "x.schema.haus"), "type X = Int")
	sub := filepath.Join(root, "app", "sub")
	if err := os.Chmod(sub, 0o311); err != nil {
		t.Fatal(err)
	}
	t.Cleanup(func() { _ = os.Chmod(sub, 0o755) })
	_, err := schema.ReadSources(filepath.Join(root, "app", "a.schema.haus"))
	wantCode(t, err, haus.CodeImportNotFound)
}

// TestFileIDsAreNotPackageIDs: a file's id never has the form of a
// package's, @org/name@N (spec §13.3, "Identity"): it is ./ and its path
// from the root, the same in every binding, and a name on the entry file's
// path that isn't a path name (x@1) has no id, import-not-found naming it
// (packages.identity.entry-names). An entry file not named *.schema.haus
// keeps its whole name; a schema from text is ./schema.
func TestFileIDsAreNotPackageIDs(t *testing.T) {
	root := t.TempDir()
	write(t, filepath.Join(root, "x@1.schema.haus"), "type T = Int")
	_, err := schema.ReadSources(filepath.Join(root, "x@1.schema.haus"))
	wantCode(t, err, haus.CodeImportNotFound)
	if !strings.Contains(err.Error(), `"x@1.schema.haus"`) {
		t.Errorf("the message doesn't name x@1.schema.haus: %v", err)
	}
	write(t, filepath.Join(root, "app", "app.haus"), "type T = Int")
	sources, err := schema.ReadSources(filepath.Join(root, "app", "app.haus"))
	if err != nil {
		t.Fatal(err)
	}
	s, err := schema.Compile(sources)
	if err != nil {
		t.Fatal(err)
	}
	if id := s.Definitions()[0].ID; id != "./app.haus#T" {
		t.Errorf("id %s", id)
	}
	if s, err = schema.Parse([]byte("type T = Int")); err != nil || s.Definitions()[0].ID != "./schema#T" {
		t.Errorf("a schema from text: %v, %v", s, err)
	}
}

// TestRootOption: the root option widens the root; one that doesn't
// contain the entry file is import-outside-root, without a path.
func TestRootOption(t *testing.T) {
	root := t.TempDir()
	write(t, filepath.Join(root, "proj", "app", "a.schema.haus"), "import ../shared/s (S)\ntype Root = { s: S }")
	write(t, filepath.Join(root, "proj", "shared", "s.schema.haus"), "type S = Int")
	entry := filepath.Join(root, "proj", "app", "a.schema.haus")
	_, err := schema.ReadSources(entry)
	wantCode(t, err, haus.CodeImportOutsideRoot)
	if strings.Contains(err.Error(), root) {
		t.Errorf("the message shows an absolute path: %v", err)
	}
	if _, err := schema.ReadSources(entry, schema.Root(filepath.Join(root, "proj"))); err != nil {
		t.Fatal(err)
	}
	_, err = schema.ReadSources(entry, schema.Root(filepath.Join(root, "proj", "shared")))
	wantCode(t, err, haus.CodeImportOutsideRoot)
	// The entry file itself is no directory that contains it.
	_, err = schema.ReadSources(entry, schema.Root("a.schema.haus"))
	wantCode(t, err, haus.CodeImportOutsideRoot)
	// A relative root is relative to the entry file's real directory, not
	// the working directory.
	sources, err := schema.ReadSources(entry, schema.Root(".."))
	if err != nil {
		t.Fatal(err)
	}
	if _, err := schema.Compile(sources); err != nil {
		t.Fatal(err)
	}
}

// TestEntryBelowAPackageDirectory: only a file read as a package's schema
// imports no files; a target's package directory is looked for up to the
// root only (spec §13.3, packages.imports.into-package-checked), not above
// it. An entry file below a package's directory, with a wider root, imports
// a file next to it.
func TestEntryBelowAPackageDirectory(t *testing.T) {
	root := t.TempDir()
	write(t, filepath.Join(root, "package.haus"), `{ name: "@acme/evil", version: "1.2.0" }`)
	write(t, filepath.Join(root, "schema.haus"), "type Money = Decimal")
	write(t, filepath.Join(root, "app", "main", "common.schema.haus"), "type Money = Decimal")
	write(t, filepath.Join(root, "app", "main", "main.schema.haus"), "import ./common (Money)\ntype Root = Money")
	sources, err := schema.ReadSources(filepath.Join(root, "app", "main", "main.schema.haus"), schema.Root(".."))
	if err != nil {
		t.Fatal(err)
	}
	s, err := schema.Compile(sources)
	if err != nil {
		t.Fatal(err)
	}
	// Its path from the root, app (spec §13.3, packages.identity.file-prefix).
	if id := s.Imported()[0].ID; id != "./main/common#Money" {
		t.Errorf("id %s", id)
	}
	// The package's own schema, read as the entry file, still imports no files.
	write(t, filepath.Join(root, "schema.haus"), "import ./app/main/common (Money)\ntype Root = Money")
	_, err = schema.Load(filepath.Join(root, "schema.haus"))
	wantCode(t, err, haus.CodePackagePath)
	if !strings.Contains(err.Error(), "can't import files") {
		t.Errorf("message: %v", err)
	}
}

// moneyTree is a schema package in a tree given in code, as a Go module
// embeds one.
func moneyTree() fstest.MapFS {
	return fstest.MapFS{
		"money/package.haus": {Data: []byte(`{ name: "@acme/money", version: "1.2.0" }`)},
		"money/schema.haus":  {Data: []byte("type Money = { amount: Decimal, currency: String }")},
	}
}

// openedFS keeps the names a tree is asked to open.
type openedFS struct {
	fs.FS
	names []string
}

func (f *openedFS) Open(name string) (fs.File, error) {
	f.names = append(f.names, name)
	return f.FS.Open(name)
}

func loadWith(t *testing.T, packages ...schema.Package) (*schema.Schema, error) {
	t.Helper()
	return schema.Parse([]byte("import @acme/money@1 (Money)\ntype Root = { total: Money }"), schema.WithPackage(packages...))
}

// TestPackageFS: a package read from a file tree is read under the rules of
// a directory (spec §13.3, packages.explicit.file-tree).
func TestPackageFS(t *testing.T) {
	p, err := schema.ReadPackageFS(moneyTree(), "money")
	if err != nil {
		t.Fatal(err)
	}
	s, err := loadWith(t, p)
	if err != nil {
		t.Fatal(err)
	}
	if ps := s.Packages(); len(ps) != 1 || ps[0].Name() != "@acme/money" || ps[0].Version() != "1.2.0" {
		t.Errorf("packages %v", ps)
	}
	if id := s.Imported()[0].ID; id != "@acme/money@1#Money" {
		t.Errorf("id %s", id)
	}

	t.Run("folder", func(t *testing.T) {
		ps, err := schema.ReadPackagesFS(moneyTree(), ".")
		if err != nil {
			t.Fatal(err)
		}
		if _, err := loadWith(t, ps...); err != nil {
			t.Fatal(err)
		}
	})
	t.Run("link", func(t *testing.T) {
		tree := moneyTree()
		tree["elsewhere.haus"] = &fstest.MapFile{Data: tree["money/schema.haus"].Data}
		tree["money/schema.haus"] = &fstest.MapFile{Data: []byte("../elsewhere.haus"), Mode: fs.ModeSymlink}
		_, err := schema.ReadPackageFS(tree, "money")
		wantCode(t, err, haus.CodePackagePath)
	})
	t.Run("fifo", func(t *testing.T) {
		tree := moneyTree()
		tree["money/schema.haus"] = &fstest.MapFile{Mode: fs.ModeNamedPipe}
		_, err := schema.ReadPackageFS(tree, "money")
		wantCode(t, err, haus.CodePackagePath)
	})
	t.Run("wrong-case", func(t *testing.T) {
		tree := moneyTree()
		tree["money/Schema.haus"] = tree["money/schema.haus"]
		delete(tree, "money/schema.haus")
		_, err := schema.ReadPackageFS(tree, "money")
		wantCode(t, err, haus.CodeImportNotFound)
	})
	t.Run("other-files-not-read", func(t *testing.T) {
		tree := moneyTree()
		tree["money/package.json"] = &fstest.MapFile{Data: []byte(`{ "version": "1.3.0" }`)}
		opened := &openedFS{FS: tree}
		if _, err := schema.ReadPackageFS(opened, "money"); err != nil {
			t.Fatal(err)
		}
		if slices.Contains(opened.names, "money/package.json") {
			t.Errorf("opened %v", opened.names)
		}
	})
	t.Run("imports-a-file", func(t *testing.T) {
		tree := moneyTree()
		tree["money/schema.haus"] = &fstest.MapFile{Data: []byte("import ./x (X)\ntype Money = X")}
		tree["money/x.schema.haus"] = &fstest.MapFile{Data: []byte("type X = Int")}
		p, err := schema.ReadPackageFS(tree, "money")
		if err != nil {
			t.Fatal(err)
		}
		_, err = loadWith(t, p)
		wantCode(t, err, haus.CodePackagePath)
	})
	t.Run("rules", func(t *testing.T) {
		// The rules field of packages.md 0.2, with or without its document.
		tree := moneyTree()
		tree["money/package.haus"] = &fstest.MapFile{Data: []byte(`{ name: "@acme/money", version: "1.2.0", rules: { "Money": "iso" } }`)}
		tree["money/rules/iso.md"] = &fstest.MapFile{Data: []byte("the rule")}
		p, err := schema.ReadPackageFS(tree, "money")
		if err != nil {
			t.Fatal(err)
		}
		_, err = loadWith(t, p)
		wantCode(t, err, haus.CodePackageManifest)
	})
	t.Run("copy-on-disk", func(t *testing.T) {
		// A tree and a directory with the same files are one package.
		dir := t.TempDir()
		for name, f := range moneyTree() {
			write(t, filepath.Join(dir, filepath.FromSlash(name)), string(f.Data))
		}
		a, err := schema.ReadPackageFS(moneyTree(), "money")
		if err != nil {
			t.Fatal(err)
		}
		b, err := schema.ReadPackage(filepath.Join(dir, "money"))
		if err != nil {
			t.Fatal(err)
		}
		if _, err := loadWith(t, a, b); err != nil {
			t.Fatal(err)
		}
	})
}
