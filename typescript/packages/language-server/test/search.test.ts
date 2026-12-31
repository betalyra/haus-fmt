import { mkdirSync, mkdtempSync, realpathSync, rmSync, symlinkSync, writeFileSync } from "node:fs"
import { tmpdir } from "node:os"
import { dirname, join, relative } from "node:path"
import { pathToFileURL } from "node:url"
import { afterAll, describe, expect, it } from "vitest"
import { candidatesFor } from "../src/candidates.js"
import { Schemas } from "../src/schemas.js"
import { searchSchemas, type Found } from "../src/search.js"

const outer = realpathSync(mkdtempSync(join(tmpdir(), "haus-search-")))
const dir = join(outer, "project")
afterAll(() => rmSync(outer, { recursive: true, force: true }))
const write = (path: string, text: string) => {
  mkdirSync(dirname(join(dir, path)), { recursive: true })
  writeFileSync(join(dir, path), text)
}
const end = <A>(work: Generator<void, A, void>): A => {
  for (;;) {
    const step = work.next()
    if (step.done === true) return step.value
  }
}

write("a.schema.haus", "type A = { a: Int }")
write("deep/er/b.schema.haus", "type B = { b: Int }")
write("deep/broken.schema.haus", "type")
for (const skipped of ["node_modules/x", "dist", ".git"]) write(`${skipped}/no.schema.haus`, "type No = { a: Int }")
write("vendor/acme/package.haus", '{ name: "@acme/parts", version: "1.0.0" }')
write("vendor/acme/schema.haus", "type Part = { part: String }")
write("../outside/secret.schema.haus", "type Outside = { a: Int }")
symlinkSync(join(outer, "outside"), join(dir, "link"))
symlinkSync(join(outer, "outside/secret.schema.haus"), join(dir, "linked.schema.haus"))

const names = (f: Found) => f.schemas.map((p) => relative(dir, p))

describe("looking for schemas", () => {
  it("stays in the folder, follows no link and skips copies", () => {
    expect(end(searchSchemas(dir, undefined))).toMatchObject({ partial: false })
    expect(names(end(searchSchemas(dir, undefined))).sort()).toEqual(["a.schema.haus", "deep/broken.schema.haus", "deep/er/b.schema.haus"])
  })

  it("starts around the data file", () => {
    expect(names(end(searchSchemas(dir, join(dir, "deep/er/x.haus"))))[0]).toBe("deep/er/b.schema.haus")
    // Never through a link, even when the data file is behind it.
    expect(names(end(searchSchemas(dir, join(dir, "link/x.haus"))))).toHaveLength(3)
  })

  it("says when a limit cut it off", () => {
    expect(end(searchSchemas(dir, undefined, { entries: 1000, schemas: 1 }))).toMatchObject({ partial: true, schemas: [expect.any(String)] })
    expect(end(searchSchemas(dir, undefined, { entries: 2, schemas: 100 })).partial).toBe(true)
  })
})

describe("the candidates", () => {
  const data = pathToFileURL(join(dir, "x.haus")).toString()
  const settings = { [dir]: { packages: [join(dir, "vendor/acme")], root: dir, search: true } }
  const typesFor = (schemas: Schemas) => end(candidatesFor(schemas, data))

  it("are the folder's types and those of the packages", () => {
    const schemas = new Schemas(() => undefined)
    schemas.configure(settings)
    const { candidates, partial, unusable } = typesFor(schemas)
    expect(candidates.map((c) => `${c.offered.type} ${c.offered.place}`)).toEqual([
      "A a.schema.haus", "B deep/er/b.schema.haus", "Part @acme/parts", "Money @haus-fmt/money", "Currency @haus-fmt/money", "LatLng @haus-fmt/geo", "BBox @haus-fmt/geo",
      ...["Ipv4", "Ipv6", "Ip", "Url", "HttpUrl", "Email"].map((t) => `${t} @haus-fmt/net`),
    ])
    expect([partial, unusable]).toEqual([false, 1])
    expect(end(candidatesFor(schemas, undefined)).candidates.length).toBe(candidates.length)
  })

  it("of a folder that isn't trusted are only the built-in ones", () => {
    const schemas = new Schemas(() => undefined)
    schemas.configure({ [dir]: { packages: [], root: dir, search: false } })
    expect(typesFor(schemas).candidates.every((c) => c.offered.place.startsWith("@haus-fmt/"))).toBe(true)
    // Nor can one be chosen.
    schemas.choose(data, { from: pathToFileURL(join(dir, "a.schema.haus")).toString(), type: "A" })
    expect(() => schemas.of(data)).toThrow("not in a folder you trust")
  })

  it("can be chosen, and nothing outside the folder", () => {
    const schemas = new Schemas(() => undefined)
    schemas.configure(settings)
    schemas.choose(data, { from: pathToFileURL(join(dir, "a.schema.haus")).toString(), type: "A" })
    expect(schemas.of(data)).toMatchObject({ type: "A", name: "a.schema.haus" })
    schemas.choose(data, { from: "@acme/parts", type: "Part" })
    expect(schemas.of(data)!.file.definition("Part")).toBeDefined()
    for (const path of ["link/secret.schema.haus", "linked.schema.haus", "../outside/secret.schema.haus"]) {
      schemas.choose(data, { from: pathToFileURL(join(dir, path)).toString(), type: "Outside" })
      expect(() => schemas.of(data), path).toThrow()
    }
    schemas.choose(data, undefined)
    expect(schemas.of(data)).toBeUndefined()
  })
})
