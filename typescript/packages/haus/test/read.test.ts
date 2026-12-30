/**
 * Reading from the file system (packages.md §2, "Reading is separate from
 * compiling"): `Sources.read`, `readPackage`, `readPackages` with `nodeFiles`. What the package
 * suite doesn't check: each file read once, a relative import that can't be
 * read reported at the import when compiling, file ids, no lookup.
 */
import { mkdirSync, mkdtempSync, realpathSync, symlinkSync, writeFileSync } from "node:fs"
import { tmpdir } from "node:os"
import { dirname, join } from "node:path"
import { describe, expect, it } from "vitest"
import { Files, readPackage as readPackageWith, readPackages as readPackagesWith, Result, Schema, Sources, type HausError, type ReadSourcesOptions } from "../src/haus.js"
import { nodeFiles } from "../src/node.js"

const readSources = (path: string, options?: ReadSourcesOptions) => Sources.read(path, nodeFiles, options)
const readPackage = (dir: string) => readPackageWith(dir, nodeFiles)
const readPackages = (folder: string) => readPackagesWith(folder, nodeFiles)

const tree = (files: Readonly<Record<string, string>>): string => {
  const root = realpathSync(mkdtempSync(join(tmpdir(), "haus-read-")))
  for (const [path, text] of Object.entries(files)) {
    mkdirSync(dirname(join(root, path)), { recursive: true })
    writeFileSync(join(root, path), text)
  }
  return root
}

const ok = <A>(r: Result<A, HausError>): A => {
  if (r._tag === "Failure") throw new Error(r.failure.message)
  return r.success
}

describe("readSources", () => {
  it("a message shows at most 256 characters of a path (spec §9.2)", () => {
    const names = Array.from({ length: 40 }, () => "directory").join("/")
    const sources = ok(Sources.readSync("/a.schema.haus", Files.fromMap({ "a.schema.haus": `import ./${names}/x (X)\ntype Root = X` }), {}))
    const compiled = Schema.compile(sources)
    const message = compiled._tag === "Failure" ? compiled.failure.message : ""
    expect(message).toContain(`${`${names}/x`.slice(0, 255)}…`)
    expect(message).not.toContain(names)
  })

  it("a root that is the entry file itself is no directory that contains it", async () => {
    const root = tree({ "a.schema.haus": "type T = Int" })
    const r = await readSources(join(root, "a.schema.haus"), { root: "a.schema.haus" })
    expect(r._tag === "Failure" ? r.failure.code : "read").toBe("import-outside-root")
  })

  it("a package of a folder whose schema.haus is no regular file is an error where an import reaches it, and only there", async () => {
    const manifest = (name: string) => `{ name: "@a/${name}", version: "1.0.0", description: "", license: "MIT", spec_version: "0.1" }`
    const root = tree({
      "uses.schema.haus": "import @a/link (T)\ntype Root = T",
      "other.schema.haus": "import @a/good (T)\ntype Root = T",
      "elsewhere.haus": "type T = Int",
      "schemas/link/package.haus": manifest("link"),
      "schemas/dir/package.haus": manifest("dir"),
      "schemas/dir/schema.haus/x": "",
      "schemas/good/package.haus": manifest("good"),
      "schemas/good/schema.haus": "type T = Int",
    })
    symlinkSync(join(root, "elsewhere.haus"), join(root, "schemas/link/schema.haus"))
    const compiled = async (file: string) => {
      const c = Schema.compile(ok(await readSources(join(root, file), { folders: [join(root, "schemas")] })))
      return c._tag === "Failure" ? c.failure.code : "compiled"
    }
    expect(await compiled("uses.schema.haus")).toBe("package-path")
    expect(await compiled("other.schema.haus")).toBe("compiled")
  })

  it("reads the entry file and its relative imports, each once, as plain data", async () => {
    const root = tree({
      "app/order.schema.haus": "import ./common (Address)\nimport ./more (Note)\ntype Root = { to: Address, note: Note }",
      "app/common.schema.haus": "type Address = { city: String }",
      "app/more.schema.haus": "import ./common (Address)\ntype Note = { at: Address }",
    })
    const opened: string[] = []
    const sources = ok(await readSources(join(root, "app/order.schema.haus"), { onOpen: (p) => opened.push(p) }))
    expect(sources.entry).toBe("order.schema.haus")
    expect([...sources.files.keys()].sort()).toEqual(["common.schema.haus", "more.schema.haus", "order.schema.haus"])
    expect(opened.sort()).toEqual(["common", "more", "order"].map((n) => join(root, "app", `${n}.schema.haus`)))
    const schema = ok(Schema.compile(sources))
    // A file's id is its path from the build's root (spec §13.3, "Identity").
    expect(schema.file.typeIds.has("./common#Address")).toBe(true)
  })

  it("reads nothing where a directory checked by the walk now resolves elsewhere (packages.files.walk-by-handle)", () => {
    const base = Files.fromMap({
      "app/app.schema.haus": "import ./sub/x (X)\ntype Root = { x: X }",
      "app/sub/x.schema.haus": "type X = Int",
      "evil/x.schema.haus": "type X = String",
    })
    const read: string[] = []
    // `sub` swapped for a link to /evil after the walk checked it: its real path is now /evil.
    const swapped = { ...base, read: (p: string, limit: number) => (read.push(p), base.read(p, limit)), realPath: (p: string) => (p === "/app/sub" ? "/evil" : p) }
    const sources = ok(Sources.readSync("/app/app.schema.haus", swapped, {}))
    expect(read).toEqual(["/app/app.schema.haus"])
    const compiled = Schema.compile(sources)
    expect(compiled._tag === "Failure" && compiled.failure.code).toBe("import-not-found")
  })

  it("a relative import it can't read is reported at the import when compiling", async () => {
    const root = tree({ "order.schema.haus": "// the root\nimport ../outside (X)\ntype A = Int\n" })
    const sources = ok(await readSources(join(root, "order.schema.haus")))
    const compiled = Schema.compile(sources)
    expect(compiled._tag).toBe("Failure")
    const e = (compiled as Extract<typeof compiled, { _tag: "Failure" }>).failure
    expect(e.code).toBe("import-outside-root")
    expect("line" in e && e.line).toBe(2)
  })

  it("never looks for a package: one not given is import-not-found, even in node_modules beside it", async () => {
    const root = tree({
      "order.schema.haus": "import @acme/ids (Id)\ntype Root = { id: Id }",
      "node_modules/@acme/ids/package.haus": `{ name: "@acme/ids", version: "1.0.0" }`,
      "node_modules/@acme/ids/schema.haus": "type Id = String",
      "package.json": `{ "name": "app", "dependencies": { "@acme/ids": "1.0.0" } }`,
    })
    const compiled = Result.flatMap(await readSources(join(root, "order.schema.haus")), Schema.compile)
    expect(compiled._tag === "Failure" && compiled.failure.code).toBe("import-not-found")
    // Given explicitly, it is used.
    const given = Result.flatMap(await readSources(join(root, "order.schema.haus"), { packages: [join(root, "node_modules/@acme/ids")] }), Schema.compile)
    expect(ok(given).packages.has("@acme/ids")).toBe(true)
  })
})

describe("readPackage and readPackages", () => {
  it("give package values", async () => {
    const root = tree({
      "codes/package.haus": `{ name: "@acme/codes", version: "1.2.0" }`,
      "codes/schema.haus": "type Code = < >",
      "folder/a/package.haus": `{ name: "@acme/a", version: "1.0.0" }`,
      "folder/a/schema.haus": "type A = Int",
      "folder/broken/package.haus": "not a manifest",
    })
    const codes = ok(await readPackage(join(root, "codes")))
    expect([codes.name, codes.version, codes.schema]).toEqual(["@acme/codes", "1.2.0", "type Code = < >"])
    const folder = ok(await readPackages(join(root, "folder")))
    expect(folder.packages.map((p) => p.name)).toEqual(["@acme/a"])
    expect(folder.skipped).toEqual([expect.stringContaining("folder/broken")])
    const missing = await readPackage(join(root, "nowhere"))
    expect(missing._tag === "Failure" && missing.failure.code).toBe("import-not-found")
  })
})
