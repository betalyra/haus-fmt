/**
 * The limits of all the files of a build together (spec §13.3, "Files and
 * limits"): 16 MiB of texts and 1,048,576 entries of directories, each
 * checked before the work it guards, and the order of the checks of an
 * import. A source that counts what it gives shows where reading stops.
 */
import { mkdirSync, mkdtempSync, realpathSync, writeFileSync } from "node:fs"
import { tmpdir } from "node:os"
import { dirname, join } from "node:path"
import { describe, expect, it } from "vitest"
import { Files, Package, readPackage, readPackages, Result, Schema, Sources, type HausError } from "../src/haus.js"
import type { FilesSync } from "../src/files.js"
import { nodeFiles } from "../src/node.js"

const MIB = 1024 * 1024
const MAX_BYTES = 16 * MIB
const MAX_ENTRIES = 1024 * 1024

const codeOf = (r: Result<unknown, HausError>): string | undefined => (r._tag === "Failure" ? r.failure.code : undefined)
const ok = <A>(r: Result<A, HausError>): A => {
  if (r._tag === "Failure") throw r.failure
  return r.success
}
const load = (path: string, files: FilesSync) => Result.flatMap(Sources.readSync(path, files), Schema.compile)

/** `text` with a comment after it, `size` bytes together. */
const padded = (text: string, size: number): string => `${text}\n//${"x".repeat(size - text.length - 3)}`
const imports = (n: number): string => Array.from({ length: n }, (_, i) => `import ./f${i} (T${i})\n`).join("")
const manifest = (i: number): string => `{ name: "@acme/p${i}", version: "1.0.0" }`

/** `files`, counting the bytes and names given and the files read; as a file system that gives no more than it is asked for. */
const counting = (files: FilesSync) => {
  const given = { bytes: 0, names: 0, read: [] as string[] }
  const counted: FilesSync = {
    ...files,
    read: (path, limit) => {
      const bytes = files.read(path, limit)?.subarray(0, limit + 1)
      given.bytes += bytes?.length ?? 0
      given.read.push(path)
      return bytes
    },
    list: (dir, limit) => {
      const names = files.list(dir, limit)?.slice(0, limit + 1)
      given.names += names?.length ?? 0
      return names
    },
  }
  return { given, files: counted }
}

const onDisk = (files: Readonly<Record<string, string>>): string => {
  const root = realpathSync(mkdtempSync(join(tmpdir(), "haus-limits-")))
  for (const [path, text] of Object.entries(files)) {
    mkdirSync(dirname(join(root, path)), { recursive: true })
    writeFileSync(join(root, path), text)
  }
  return root
}

// Tens of MiB of schemas are parsed.
const slow = { timeout: 60_000 }

describe("the texts of a build together", slow, () => {
  const n = 15 // of 1 MiB each, and the entry file and the last one together 1 MiB more
  const entry = `${imports(n)}import ./last (L)\nimport ./after (A)\nimport std/uuid (Uuid)\ntype Root = L`
  const after = "type A = Int"
  const files = (over: number): Record<string, string> => ({
    "a.schema.haus": entry,
    ...Object.fromEntries(Array.from({ length: n }, (_, i) => [`f${i}.schema.haus`, padded(`type T${i} = Int`, MIB)])),
    "last.schema.haus": padded("type L = Int", MIB - entry.length - after.length + over),
    "after.schema.haus": after,
  })

  it("of files: the limit loads, one byte over is refused, and reading stops there", () => {
    const within = counting(Files.fromMap(files(0)))
    ok(load("a.schema.haus", within.files))
    expect(within.given.bytes).toBe(MAX_BYTES)
    // The file `after` is one byte too long.
    const over = counting(Files.fromMap(files(1)))
    expect(codeOf(load("a.schema.haus", over.files))).toBe("too-many-files")
    expect(over.given.bytes).toBe(MAX_BYTES + 1)
    // Much more than the limit: the files after the one over it aren't read.
    const all = Object.fromEntries(Array.from({ length: 40 }, (_, i) => [`f${i}.schema.haus`, padded(`type T${i} = Int`, MIB)]))
    const many = counting(Files.fromMap({ ...all, "a.schema.haus": `${imports(40)}type Root = T0` }))
    const failed = Sources.readSync("a.schema.haus", many.files)
    expect(codeOf(failed)).toBe("too-many-files")
    expect(failed._tag === "Failure" && failed.failure.message).toContain("./f15")
    expect(many.given.bytes).toBe(MAX_BYTES + 1)
    expect(many.given.read.length).toBe(17)
  })

  it("on disk, with nodeFiles", () => {
    const root = onDisk(files(0))
    ok(load(join(root, "a.schema.haus"), nodeFiles))
    writeFileSync(join(root, "last.schema.haus"), files(1)["last.schema.haus"]!)
    expect(codeOf(load(join(root, "a.schema.haus"), nodeFiles))).toBe("too-many-files")
    // The temporary directory stays: not its 16 MiB.
    for (const path of Object.keys(files(0))) writeFileSync(join(root, path), "")
  })

  it("given as values, packages included, each once", () => {
    ok(Result.flatMap(Sources.make("a.schema.haus", files(0)), Schema.compile))
    const over = Result.flatMap(Sources.make("a.schema.haus", files(1)), Schema.compile)
    expect(codeOf(over)).toBe("too-many-files")
    const packages = Array.from({ length: 16 }, (_, i) => ok(Package.make({ manifest: manifest(i), schema: padded("type T = Int", MIB) })))
    const sources = ok(Sources.make("a.schema.haus", { "a.schema.haus": "type Root = Int" }))
    const given = (ps: readonly Package[]) => Schema.compile(ps.reduce((s, p) => Sources.withPackage(s, p), sources))
    ok(given([...packages.slice(1), packages[1]!]))
    expect(codeOf(given(packages))).toBe("too-many-files")
  })

  it("of a folder of packages, manifests and package.json included", async () => {
    const files = Object.fromEntries(Array.from({ length: 20 }, (_, i) => [
      [`schemas/p${i}/package.haus`, manifest(i)],
      [`schemas/p${i}/package.json`, `{"version":"1.0.0"}`],
      [`schemas/p${i}/schema.haus`, padded("type T = Int", MIB)],
    ]).flat())
    const { given, files: counted } = counting(Files.fromMap(files))
    expect(codeOf(await readPackages("schemas", counted))).toBe("too-many-files")
    expect(given.bytes).toBe(MAX_BYTES + 1)
    // The same folder, read with a schema.
    const more = counting(Files.fromMap({ ...files, "a.schema.haus": "type Root = Int" }))
    expect(codeOf(Sources.readSync("a.schema.haus", more.files, { folders: ["schemas"] }))).toBe("too-many-files")
    expect(more.given.bytes).toBe(MAX_BYTES + 1)
  })

  it("a file that isn't UTF-8 is read once", () => {
    const invalid = counting(Files.fromMap({
      "a.schema.haus": "import ./b (B)\nimport ./x (X)\ntype Root = Int",
      "b.schema.haus": "import ./x (X)\ntype B = Int",
      "x.schema.haus": new Uint8Array([0xff]),
    }))
    expect(codeOf(load("a.schema.haus", invalid.files))).toBe("invalid-utf8")
    expect(invalid.given.read.length).toBe(3)
  })
})

describe("the entries of the directories listed together", slow, () => {
  /** A store whose directory `/p` has `more` entries besides those of `files`. */
  const wide = (files: Readonly<Record<string, string>>, dir: string, more: number): FilesSync => {
    const base = Files.fromMap(files)
    const names = Array.from({ length: more }, (_, i) => `${i}`)
    return { ...base, list: (d, limit) => (d === dir ? [...base.list(d, limit)!, ...names] : base.list(d, limit)) }
  }

  it("of the directories an import is looked up in", () => {
    const files = { "a.schema.haus": "import ./sub/x (X)\ntype Root = X", "sub/x.schema.haus": "type X = Int" }
    // The root's two entries, and those of sub.
    const within = counting(wide(files, "/sub", MAX_ENTRIES - 3))
    ok(load("a.schema.haus", within.files))
    expect(within.given.names).toBe(MAX_ENTRIES)
    for (const more of [MAX_ENTRIES - 2, MAX_ENTRIES + 1000]) {
      const over = counting(wide(files, "/sub", more))
      expect(codeOf(load("a.schema.haus", over.files))).toBe("too-many-files")
      expect(over.given.names).toBe(MAX_ENTRIES + 1)
      expect(over.given.read).toEqual(["/a.schema.haus"])
    }
  })

  it("of a package's directory", async () => {
    const files = { "p/package.haus": manifest(0), "p/schema.haus": "type T = Int" }
    ok(await readPackage("p", wide(files, "/p", MAX_ENTRIES - 2)))
    expect(codeOf(await readPackage("p", wide(files, "/p", MAX_ENTRIES - 1)))).toBe("too-many-files")
    // In a folder of packages it isn't skipped: the read ends.
    const folder = Object.fromEntries(Object.entries(files).map(([path, text]) => [`schemas/${path}`, text]))
    expect(codeOf(await readPackages("schemas", wide(folder, "/schemas/p", MAX_ENTRIES)))).toBe("too-many-files")
  })

  it("a folder of packages has its own limit, and is listed to the entry over it", async () => {
    const files = { "schemas/p/package.haus": manifest(0), "schemas/p/schema.haus": "type T = Int" }
    expect(ok(await readPackages("schemas", wide(files, "/schemas", 4095))).packages.length).toBe(1)
    const over = counting(wide(files, "/schemas", 10_000))
    expect(codeOf(await readPackages("schemas", over.files))).toBe("too-many-files")
    expect(over.given.names).toBeLessThanOrEqual(4097 + 1)
  })

  it("nodeFiles lists no more than it is asked for", () => {
    const root = onDisk(Object.fromEntries(Array.from({ length: 50 }, (_, i) => [`${i}`, ""])))
    expect(nodeFiles.list(root, 10)?.length).toBe(11)
    expect(nodeFiles.list(root, 50)?.length).toBe(50)
  })
})

describe("the number of schema files", () => {
  // Spec §13.3, packages.relative.check-order: after the checks of the path, before the file is opened.
  const base = {
    ...Object.fromEntries(Array.from({ length: 255 }, (_, i) => [`f${i}.schema.haus`, `type T${i} = Int\ntype U${i} = Int`])),
    "late.schema.haus": "type L = Int",
    "large.schema.haus": " ".repeat(MIB + 1),
    "dir.schema.haus/x": "",
    "p/package.haus": manifest(0),
    "p/x.schema.haus": "type X = Int",
  }
  it.each([
    ["import ./f0 (U0)", undefined],
    ["import ./late (L)", "too-many-files"],
    ["import ./large (L)", "too-many-files"],
    ["import ./dir (L)", "too-many-files"],
    ["import ../late (L)", "import-outside-root"],
    ["import ./missing (L)", "import-not-found"],
    ["import ./p/x (X)", "package-path"],
  ])("%s after 256 files: %s", (last, code) => {
    const { given, files } = counting(Files.fromMap({ ...base, "a.schema.haus": `import std/uuid (Uuid)\n${imports(255)}${last}\ntype Root = Uuid` }))
    expect(codeOf(load("a.schema.haus", files))).toBe(code)
    expect(given.read.length).toBe(256)
  })

  it("std/uuid is not one of them", () => {
    ok(load("a.schema.haus", Files.fromMap({ ...base, "a.schema.haus": `${imports(255)}import std/uuid (Uuid)\ntype Root = Uuid` })))
  })
})
