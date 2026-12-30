package schema

import (
	"fmt"
	"io/fs"
	"os"
	"path/filepath"
	"runtime"
	"strings"
	"testing"
	"testing/fstest"

	haus "github.com/betalyra/haus-fmt/go"
)

// The limits of all the files of a build together (spec §13.3, "Files and
// limits"): each is checked before the work it guards.

func wantCode(t *testing.T, what string, err error, want haus.ErrorCode) {
	t.Helper()
	if codeOf(err) != want {
		t.Errorf("%s: got %v, want %q", what, err, want)
	}
}

// importing is the text of a schema that imports T0 to T(n-1) of ./f0, ….
func importingFiles(n int) string {
	var b strings.Builder
	for i := range n {
		fmt.Fprintf(&b, "import ./f%d (T%d)\n", i, i)
	}
	return b.String()
}

// padded is text with a comment after it, size bytes together.
func padded(text string, size int) string {
	return text + "\n//" + strings.Repeat("x", size-len(text)-3)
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

func writeText(t *testing.T, path, text string) {
	t.Helper()
	writeFiles(t, filepath.Dir(path), map[string]string{filepath.Base(path): text})
}

// A file with the entry file's id is the entry file itself, import-cycle: it
// is found, but not read (spec §13.3, "Identity").
func TestEntryFileAgain(t *testing.T) {
	dir := t.TempDir()
	writeFiles(t, dir, map[string]string{
		"large": "import ./large (L)\ntype A = L", "large.schema.haus": strings.Repeat(" ", MaxFile+1),
		"broken": "import ./a (L)\ntype A = L", "a.schema.haus": "import ./broken (B)\ntype L = B", "broken.schema.haus": "type",
		"dir": "import ./dir (L)\ntype A = L", "dir.schema.haus/x": "",
		"x.haus": "import ./x (X)\ntype A = X", "x.schema.haus": "type X = Int",
		"dot.": "type A = Int", // no name ends in a dot, the entry file's neither
		"link": "import ./link (L)\ntype A = L",
	})
	want := map[string]haus.ErrorCode{"large": haus.CodeImportCycle, "broken": haus.CodeImportCycle,
		"dir": haus.CodeImportNotFound, "x.haus": "", "dot.": haus.CodeImportNotFound}
	if runtime.GOOS == "windows" {
		want["dot."] = "" // Windows drops the dot: the file is named dot
	}
	if os.Symlink("x.schema.haus", filepath.Join(dir, "link.schema.haus")) == nil {
		want["link"] = haus.CodeImportNotFound
	}
	for entry, code := range want {
		_, err := Load(filepath.Join(dir, entry))
		wantCode(t, entry, err, code)
	}
}

// The texts of a build are at most MaxTexts bytes together: read from files,
// given as plain data, or the values of packages.
func TestTextsTogether(t *testing.T) {
	dir := t.TempDir()
	files := map[string][]byte{}
	const n = MaxTexts/MaxFile - 1 // and the entry file
	for i := range n {
		text := padded(fmt.Sprintf("type T%d = Int", i), MaxFile)
		files[fmt.Sprintf("f%d.schema.haus", i)] = []byte(text)
		writeText(t, filepath.Join(dir, fmt.Sprintf("f%d.schema.haus", i)), text)
	}
	entry := importingFiles(n) + "import ./last (L)\nimport std/uuid (Uuid)\ntype Root = L"
	for _, over := range []int{0, 1} {
		last := padded("type L = Int", MaxFile-len(entry)+over)
		// Not UTF-8: the code shows that the file over the limit isn't read.
		if over == 1 {
			last = last[:len(last)-1] + "\xff"
		}
		files["last.schema.haus"], files["a.schema.haus"] = []byte(last), []byte(entry)
		writeText(t, filepath.Join(dir, "last.schema.haus"), last)
		writeText(t, filepath.Join(dir, "a.schema.haus"), entry)
		want := haus.ErrorCode("")
		if over > 0 {
			want = haus.CodeTooManyFiles
		}
		_, err := Load(filepath.Join(dir, "a.schema.haus"))
		wantCode(t, fmt.Sprintf("files, %d over", over), err, want)
		if over > 0 && err != nil && err.(*haus.Error).Line != n+1 {
			t.Errorf("not at the import: %v", err)
		}
		sources, err := NewSources("a.schema.haus", files)
		if err != nil {
			t.Fatal(err)
		}
		_, err = Compile(sources)
		wantCode(t, fmt.Sprintf("data, %d over", over), err, want)
	}
	writeText(t, filepath.Join(dir, "last.schema.haus"), padded("type L = Int", MaxFile+1))
	_, err := Load(filepath.Join(dir, "a.schema.haus"))
	wantCode(t, "a file over both limits", err, haus.CodeFileTooLarge)
}

func manifestText(i int) string { return fmt.Sprintf(`{ name: "@acme/p%d", version: "1.0.0" }`, i) }

// Packages given count, imported or not, each once.
func TestPackageTextsTogether(t *testing.T) {
	const n = MaxTexts / MaxFile
	var packages []Package
	for i := range n {
		p, err := NewPackage([]byte(manifestText(i)), []byte(padded("type T = Int", MaxFile)))
		if err != nil {
			t.Fatal(err)
		}
		packages = append(packages, p)
	}
	entry := []byte("type A = Int")
	_, err := Parse(entry, WithPackage(packages[:n-1]...), WithPackage(packages[0], packages[1].WithDependencies(packages[2])))
	wantCode(t, "packages within the limit", err, "")
	_, err = Parse(entry, WithPackage(packages...))
	wantCode(t, "packages over the limit", err, haus.CodeTooManyFiles)
}

// countedFS counts the bytes read from the files of a tree, and the entries
// listed of its directories. Its files say they are empty: only reading them
// shows their size.
type countedFS struct {
	fstest.MapFS
	bytes, entries int
}

type countedFile struct {
	fs.File
	c *countedFS
}

type countedDir struct {
	fs.ReadDirFile
	c *countedFS
}

type sizeless struct{ fs.FileInfo }

func (sizeless) Size() int64 { return 0 }

func (c *countedFS) Open(name string) (fs.File, error) {
	f, err := c.MapFS.Open(name)
	if d, ok := f.(fs.ReadDirFile); ok {
		return countedDir{d, c}, err
	}
	return countedFile{f, c}, err
}

func (f countedFile) Stat() (fs.FileInfo, error) {
	fi, err := f.File.Stat()
	return sizeless{fi}, err
}

func (f countedFile) Read(b []byte) (int, error) {
	n, err := f.File.Read(b)
	f.c.bytes += n
	return n, err
}

func (d countedDir) ReadDir(n int) ([]fs.DirEntry, error) {
	entries, err := d.ReadDirFile.ReadDir(n)
	d.c.entries += len(entries)
	return entries, err
}

// The packages of a folder count together, on disk and in a file tree, and
// reading stops at the byte over the limit.
func TestFolderTextsTogether(t *testing.T) {
	dir := t.TempDir()
	tree := &countedFS{MapFS: fstest.MapFS{}}
	schema := padded("type T = Int", MaxFile)
	add := func(i int, text string) {
		p := fmt.Sprintf("schemas/p%02d/", i)
		for name, text := range map[string]string{ManifestFile: manifestText(i), SchemaFile: text} {
			tree.MapFS[p+name] = &fstest.MapFile{Data: []byte(text)}
			writeText(t, filepath.Join(dir, p, name), text)
		}
	}
	const n = MaxTexts / MaxFile
	manifests := 0
	for i := range n {
		add(i, schema)
		manifests += len(manifestText(i))
	}
	last := MaxFile - manifests
	add(n-1, padded("type T = Int", last))
	for _, over := range []int{0, 1} {
		add(n-1, padded("type T = Int", last+over))
		if over == 1 {
			for i := n; i < n+5; i++ {
				add(i, schema)
			}
		}
		want := haus.ErrorCode("")
		if over > 0 {
			want = haus.CodeTooManyFiles
		}
		tree.bytes = 0
		_, err := ReadPackagesFS(tree, "schemas")
		wantCode(t, fmt.Sprintf("a tree, %d over", over), err, want)
		if tree.bytes != MaxTexts+over {
			t.Errorf("%d over: read %d bytes", over, tree.bytes)
		}
		_, err = ReadPackages(filepath.Join(dir, "schemas"))
		wantCode(t, fmt.Sprintf("a folder, %d over", over), err, want)
	}
}

// The entries of the directories a build lists are limited together, and
// listing stops at the entry over the limit.
func TestEntriesTogether(t *testing.T) {
	dir, err := filepath.EvalSymlinks(t.TempDir())
	if err != nil {
		t.Fatal(err)
	}
	tree := &countedFS{MapFS: fstest.MapFS{}}
	files := map[string]string{"p/package.haus": manifestText(0), "p/schema.haus": "type T = Int",
		"a.schema.haus": "import ./sub/x (X)\ntype A = X", "sub/x.schema.haus": "type X = Int"}
	const n = 1000
	for i := range n - 2 {
		files[fmt.Sprintf("p/%d", i)] = ""
		files[fmt.Sprintf("sub/%d", i)] = ""
	}
	writeFiles(t, dir, files)
	for name, text := range files {
		tree.MapFS[name] = &fstest.MapFile{Data: []byte(text)}
	}
	for _, c := range []struct {
		entries int
		want    haus.ErrorCode
	}{{n + 3, ""}, {n + 2, ""}, {n + 1, ""}, {n, ""}, {n - 1, haus.CodeTooManyFiles}, {5, haus.CodeTooManyFiles}} {
		// p's own entries, on disk.
		c1 := newFileCache(dir)
		c1.left.entries = c.entries
		_, err := readPackage(onDisk(filepath.Join(dir, "p")), c1, "p")
		wantCode(t, fmt.Sprintf("a package, %d entries", c.entries), err, c.want)
		// The entries of the root (p, a.schema.haus, sub), and of sub.
		c2 := newFileCache(dir)
		c2.left.entries = c.entries + 2
		_, err = c2.openRelative("./sub/x", filepath.Join(dir, "a.schema.haus"), "")
		wantCode(t, fmt.Sprintf("an import, %d entries", c.entries+2), err, c.want)
		// The entries of the tree's root and of p.
		tr := newTree(tree)
		tr.entries, tree.entries = c.entries+3, 0
		_, err = readPackage(tr.at("p"), newFileCache(""), "p")
		wantCode(t, fmt.Sprintf("a tree, %d entries", c.entries+3), err, c.want)
		if want := min(n+3, c.entries+4); tree.entries != want {
			t.Errorf("%d entries: listed %d, want %d", c.entries+3, tree.entries, want)
		}
	}
}

// A tree's directory other than a folder of packages may have more entries
// than a folder of packages: only their sum is limited.
func TestTreeDirectoryBound(t *testing.T) {
	files := fstest.MapFS{"p/package.haus": {Data: []byte(manifestText(0))}, "p/schema.haus": {Data: []byte("type T = Int")}}
	for i := range MaxFolderEntries {
		files[fmt.Sprintf("p/%d", i)] = &fstest.MapFile{}
	}
	_, err := ReadPackageFS(files, "p")
	wantCode(t, "a large package directory", err, "")
}

// The limit of MaxFiles files comes after the checks of the path, and before
// the file is opened (spec §13.3, packages.relative.check-order); a file
// read already is found at the limit, and std/uuid is no file.
func TestFilesLimitOrder(t *testing.T) {
	dir := t.TempDir()
	files := map[string]string{"p/x.schema.haus": "type X = Int", "p/package.haus": manifestText(0),
		"large.schema.haus": strings.Repeat(" ", MaxFile+1), "late.schema.haus": "type L = Int"}
	for i := range MaxFiles - 1 {
		files[fmt.Sprintf("f%d.schema.haus", i)] = fmt.Sprintf("type T%d = Int\ntype U%d = Int", i, i)
	}
	writeFiles(t, dir, files)
	if err := os.Mkdir(filepath.Join(dir, "dir.schema.haus"), 0o755); err != nil {
		t.Fatal(err)
	}
	full := "import std/uuid (Uuid)\n" + importingFiles(MaxFiles-1)
	for _, c := range []struct {
		imports string
		want    haus.ErrorCode
	}{
		{"import ./f0 (U0)", ""},
		{"import ./late (L)", haus.CodeTooManyFiles},
		{"import ./dir (L)", haus.CodeTooManyFiles},
		{"import ./large (L)", haus.CodeTooManyFiles},
		{"import ../late (L)", haus.CodeImportOutsideRoot},
		{"import ./missing (L)", haus.CodeImportNotFound},
		{"import ./p/x (X)", haus.CodePackagePath},
	} {
		entry := filepath.Join(dir, "a.schema.haus")
		writeText(t, entry, full+c.imports+"\ntype A = Uuid")
		_, err := Load(entry)
		wantCode(t, c.imports, err, c.want)
	}
	writeText(t, filepath.Join(dir, "b.schema.haus"), importingFiles(MaxFiles-1)+"import std/uuid (Uuid)\ntype A = Uuid")
	_, err := Load(filepath.Join(dir, "b.schema.haus"))
	wantCode(t, "std/uuid after the last file", err, "")
}

// Writing a field that a closed record doesn't list is unknown-field, as reading it is (spec §15, "Encoding").
func TestEncodeUnlistedField(t *testing.T) {
	s, err := Parse([]byte(`type Base = { id: Int }
type C = closed { ...Base, inner?: closed { a: Int }, k?: Secret (closed { a: Int }) }
type V = < K closed { a: Int } | O { a: Int } >
type O = { id: Int }`))
	if err != nil {
		t.Fatal(err)
	}
	for _, c := range []struct{ typ, value, code, path string }{
		{"C", "{ id: 1, extra: 2 }", "unknown-field", "$.extra"},
		{"C", "{ id: 1, inner: { a: 1, extra: 2 } }", "unknown-field", "$.inner.extra"},
		{"V", "K { a: 1, extra: 2 }", "unknown-field", "$.extra"},
		{"C", "{ id: 1, k: { a: 1, hunter2: 2 } }", "invalid-secret", "$.k"},
		{"V", "O { a: 1, extra: 2 }", "", ""},
		{"O", "{ id: 1, extra: 2 }", "", ""},
	} {
		ty, err := s.Type(c.typ)
		if err != nil {
			t.Fatal(err)
		}
		v, err := haus.Parse([]byte(c.value))
		if err != nil {
			t.Fatal(err)
		}
		_, encoded := ty.Encode(v, RevealSecrets())
		_, written := ty.ToJSON(v, RevealSecrets())
		for _, err := range []error{encoded, written} {
			wantCode(t, c.value, err, haus.ErrorCode(c.code))
			if e, ok := err.(*haus.Error); ok && (e.Path != c.path || strings.Contains(e.Error(), "hunter2")) {
				t.Errorf("%s: %v", c.value, e)
			}
		}
	}
}

// A schema's text given in code has the limit of a file (spec §13.3).
func TestParseTextLimit(t *testing.T) {
	_, err := Parse([]byte(padded("type A = Int", MaxFile)))
	wantCode(t, "1 MiB", err, "")
	for _, size := range []int{MaxFile + 1, MaxTexts + 1} {
		_, err = Parse([]byte(padded("type A = Int", size)))
		wantCode(t, "more than 1 MiB", err, haus.CodeFileTooLarge)
	}
}
