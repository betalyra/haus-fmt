/**
 * File access (`Files`): the read is written once and runs on any of them.
 * `nodeFiles` (`@haus-fmt/haus/node`) gives the same sources as
 * `Files.fromMap` and file access over Promises; only `nodeFiles` touches
 * `node:*`, and the main entry imports nothing of Node.
 */
import { spawnSync } from "node:child_process"
import { existsSync, mkdirSync, mkdtempSync, readFileSync, realpathSync, symlinkSync, writeFileSync } from "node:fs"
import { tmpdir } from "node:os"
import { dirname, join } from "node:path"
import { describe, expect, it } from "vitest"
import { Files, readPackage, Result, Schema, Sources, type HausError } from "../src/haus.js"
import { nodeFiles } from "../src/node.js"

const DIST = join(import.meta.dirname, "../dist")

const tree = (files: Readonly<Record<string, string>>): string => {
  const root = realpathSync(mkdtempSync(join(tmpdir(), "haus-files-")))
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

const ORDER = {
  "app/order.schema.haus": "import ./shared/address (Address)\nimport @acme/ids (Id)\ntype Order = { id: Id, to: Address }",
  "app/shared/address.schema.haus": "type Address = { city: String }",
  "vendor/acme/package.haus": `{ name: "@acme/ids", version: "1.0.0" }`,
  "vendor/acme/schema.haus": "type Id = String",
}

describe("the main entry", () => {
  it("imports nothing of Node, directly or through its modules", () => {
    expect(existsSync(join(DIST, "haus.js")), "build the package first (pnpm build)").toBe(true)
    const seen = new Set<string>()
    const visit = (file: string): void => {
      if (seen.has(file)) return
      seen.add(file)
      const text = readFileSync(file, "utf8")
      // The module's import and export statements (each starts a line), and dynamic imports.
      const specifiers = [...text.matchAll(/^(?:import|export)\b[^;]*?\bfrom\s*["']([^"']+)["']|^import\s*["']([^"']+)["']|\bimport\(\s*["']([^"']+)["']\s*\)/gm)]
        .map((m) => (m[1] ?? m[2] ?? m[3])!)
      for (const s of specifiers) {
        expect(s.startsWith("node:") || !s.startsWith("."), `${file} imports ${s}`).toBe(false)
        visit(join(dirname(file), s))
      }
    }
    visit(join(DIST, "haus.js"))
    expect(seen.has(join(DIST, "node.js"))).toBe(false)
    expect(seen.has(join(DIST, "read.js"))).toBe(true)
  })
})

describe("Files", () => {
  it("nodeFiles, Files.fromMap and file access over Promises give the same sources", async () => {
    const root = tree(ORDER)
    const options = { packages: ["vendor/acme"] }
    const fromDisk = ok(await Sources.read(join(root, "app/order.schema.haus"), nodeFiles, { packages: [join(root, "vendor/acme")] }))
    const memory = Files.fromMap(ORDER)
    const fromMap = ok(Sources.readSync("app/order.schema.haus", memory, options))
    // As a fetch-based Files would be: Promises, and only `read` and `list`.
    const remote: Files = { read: async (p) => memory.read(p, Infinity), list: async (d) => memory.list(d, Infinity) }
    const fromRemote = ok(await Sources.read("/app/order.schema.haus", remote, options))
    for (const s of [fromMap, fromRemote]) {
      expect(s.entry).toBe(fromDisk.entry)
      expect([...s.files]).toEqual([...fromDisk.files])
      expect(s.packages.map((p) => [p.name, p.schema])).toEqual(fromDisk.packages.map((p) => [p.name, p.schema]))
    }
    expect(ok(Schema.compile(fromRemote)).file.typeIds.has("./shared/address#Address")).toBe(true)
  })

  it("the read's checks hold for any file access: spelling, the root, packages' files", () => {
    const files = Files.fromMap({
      "app/order.schema.haus": "import ./Common (A)\nimport ../up (B)\nimport ./acme/inner (C)\ntype R = { a: A, b: B, c: C }",
      "app/common.schema.haus": "type A = Int",
      "app/acme/package.haus": `{ name: "@acme/x", version: "1.0.0" }`,
      "app/acme/schema.haus": "type X = Int",
      "app/acme/inner.schema.haus": "type C = Int",
      "up.schema.haus": "type B = Int",
    })
    const sources = ok(Sources.readSync("app/order.schema.haus", files))
    expect([...sources.failures.values()].map((f) => f.code)).toEqual([undefined, "import-outside-root", "package-path"])
    expect([...sources.failures.values()][0]!.message).toContain("doesn't list \"Common.schema.haus\" with that spelling")
    const missing = Sources.readSync("nowhere.schema.haus", files)
    expect(missing._tag === "Failure" && missing.failure.code).toBe("import-not-found")
  })

  it("a file larger than its limit is file-too-large, whatever the file access gives", () => {
    const files = Files.fromMap({ "big.schema.haus": `type A = Int\n# ${"x".repeat(1024 * 1024)}\n` })
    const big = Sources.readSync("big.schema.haus", files)
    expect(big._tag === "Failure" && big.failure.code).toBe("file-too-large")
  })
})

describe("nodeFiles", () => {
  it("reads regular files only, at most limit + 1 bytes", () => {
    const root = tree({ "a.txt": "0123456789", "d/x.txt": "" })
    expect(nodeFiles.read(join(root, "a.txt"), 100)).toEqual(new TextEncoder().encode("0123456789"))
    expect(nodeFiles.read(join(root, "a.txt"), 4)?.length).toBe(5)
    expect(nodeFiles.read(join(root, "d"), 100)).toBeUndefined()
    expect(nodeFiles.read(join(root, "none"), 100)).toBeUndefined()
    expect([nodeFiles.kind?.(join(root, "a.txt")), nodeFiles.kind?.(join(root, "d")), nodeFiles.kind?.(join(root, "none"))]).toEqual(["file", "directory", undefined])
    expect(nodeFiles.list(join(root, "d"), 100)).toEqual(["x.txt"])
  })

  it.skipIf(process.platform === "win32")("follows no link at the last name", async () => {
    const root = tree(ORDER)
    symlinkSync(join(root, "vendor/acme/schema.haus"), join(root, "linked.txt"))
    expect(nodeFiles.kind?.(join(root, "linked.txt"))).toBe("link")
    expect(nodeFiles.read(join(root, "linked.txt"), 100)).toBeUndefined()
    symlinkSync(join(root, "vendor/acme"), join(root, "acme"))
    const pkg = await readPackage(join(root, "acme"), nodeFiles)
    expect(ok(pkg).name).toBe("@acme/ids")
  })

  // The VS Code server reads the schema next to a data file with it: none of these may hang it.
  it.skipIf(process.platform === "win32")("reads no FIFO or device, nor a link to one, and doesn't block on them", { timeout: 5000 }, () => {
    const root = tree({ "a.txt": "" })
    const made = spawnSync("mkfifo", [join(root, "fifo.schema.haus")])
    expect(made.status).toBe(0)
    symlinkSync("/dev/zero", join(root, "zero.schema.haus"))
    symlinkSync(join(root, "fifo.schema.haus"), join(root, "to-fifo.schema.haus"))
    for (const name of ["fifo.schema.haus", "zero.schema.haus", "to-fifo.schema.haus"]) expect(nodeFiles.read(join(root, name), 1024 * 1024)).toBeUndefined()
    expect(nodeFiles.read("/dev/zero", 1024 * 1024)).toBeUndefined()
    expect([nodeFiles.kind?.(join(root, "fifo.schema.haus")), nodeFiles.kind?.(join(root, "zero.schema.haus"))]).toEqual(["other", "link"])
  })
})
