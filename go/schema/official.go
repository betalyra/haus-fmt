package schema

import (
	"embed"
	"path"
)

// The official packages (spec/packages.md §3): @haus-fmt/money,
// @haus-fmt/geo and @haus-fmt/net, built into every compile, their rules
// with them (in their schemas, spec/packages.md §6). Their texts are byte for byte the files of
// the repository's extensions/ at the version this library ships
// (std_test.go checks it).

//go:embed official/*/package.haus official/*/schema.haus
var officialFiles embed.FS

// official is the built-in packages, by name.
var official = func() map[string]*pkgData {
	out := map[string]*pkgData{}
	for _, dir := range []string{"money", "geo", "net"} {
		read := func(name string) string {
			b, err := officialFiles.ReadFile(path.Join("official", dir, name))
			if err != nil {
				panic(err)
			}
			return string(b)
		}
		manifest := read(ManifestFile)
		m, err := ParseManifest([]byte(manifest))
		if err != nil {
			panic(err)
		}
		out[m.Name] = &pkgData{manifest: m, manifestText: manifest, schemaText: read(SchemaFile),
			key: "official:" + m.Name + "/" + SchemaFile, official: true}
	}
	return out
}()

// Official returns the official package called name, built into this
// library ("@haus-fmt/money", "@haus-fmt/geo", "@haus-fmt/net"), and whether there is one.
// Every compile has them without being given them.
func Official(name string) (Package, bool) {
	d, ok := official[name]
	if !ok {
		return Package{}, false
	}
	return Package{d}, true
}
