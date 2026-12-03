/**
 * The rules suite (test-suite/rules/) through the real decode path: the
 * schemas of std/time, std/uuid, @haus-fmt/money and @haus-fmt/geo with their
 * rules inline, loaded as ordinary schema files under module paths of their
 * own (std/time and the official packages stay as they are until the
 * switch-over): std-time as an application's file, the others as packages.
 * Every case of `NAME.cases` is decoded with `Schema.decodeValue` and must
 * give the verdict of `NAME.expected`; every vector of the official packages'
 * rules (extensions/<name>/rules/*.vectors.haus) is decoded and written back;
 * every `ok` example decodes and every `bad` example fails with
 * `rule-rejected` at `$` (rules.md §10).
 */
import { readdirSync, readFileSync } from "node:fs"
import { describe, expect, it } from "vitest"
import { canonical, Package, parseAll, Schema, Sources, str, TypeHandle, variant, type Value } from "../src/index.js"
import { parseSchemaSyntax } from "../src/schema-file.js"

const root = new URL("../../../../", import.meta.url)
const read = (path: string) => readFileSync(new URL(path, root), "utf8")
const ok = <A>(r: { readonly _tag: "Success"; readonly success: A } | { readonly _tag: "Failure"; readonly failure: unknown }): A => {
  if (r._tag === "Failure") throw r.failure
  return r.success
}

/** Each suite schema: how it is reached (`module`, the id of its types) and the types it has. */
const SUITE = {
  "std-time": { module: "./std-time", id: "std-time", types: ["Date", "Time", "DateTime", "Instant", "ZonedDateTime", "Duration", "YearMonth", "TimeZone"] },
  "std-uuid": { module: "@suite/uuid", id: "@suite/uuid@1", types: ["Uuid"] },
  money: { module: "@suite/money", id: "@suite/money@1", types: ["Money", "Currency"] },
  geo: { module: "@suite/geo", id: "@suite/geo@1", types: ["LatLng", "BBox"] },
} as const
type Name = keyof typeof SUITE

const schemaText = (name: Name) => read(`test-suite/rules/schemas/${name}.schema.haus`)

/** One schema that imports every suite schema's types: std-time as a file next to it, the others as packages. */
const schema = (() => {
  const imports = (Object.keys(SUITE) as Name[]).map((n) => `import ${SUITE[n].module} (${SUITE[n].types.join(", ")})`).join("\n")
  const uses = (Object.keys(SUITE) as Name[]).flatMap((n) => SUITE[n].types.map((t) => `${t.toLowerCase()}: ${t}`)).join(", ")
  const files = { "app.schema.haus": `${imports}\ntype Uses = { ${uses} }`, "std-time.schema.haus": schemaText("std-time") }
  const packages = (["std-uuid", "money", "geo"] as const).map((n) =>
    ok(Package.make({ manifest: `{ name: "${SUITE[n].module}", version: "1.0.0" }`, schema: schemaText(n) })))
  return ok(Schema.compile(packages.reduce((s, p) => Sources.withPackage(s, p), ok(Sources.make("app.schema.haus", files)))))
})()

const idOf = (name: Name, type: string) => `${SUITE[name].id}#${type}`
const nameOf = (type: string): Name => (Object.keys(SUITE) as Name[]).find((n) => (SUITE[n].types as readonly string[]).includes(type))!

/** `ok`, `no` (rejected by a rule: `rule-rejected`, with the type whose rule it is, at `path`), or the unexpected error. */
const verdict = (type: string, value: Value, path = "$"): string => {
  const r = Schema.decodeValue(schema, TypeHandle.make(idOf(nameOf(type), type)), value)
  if (r._tag === "Success") return "ok"
  const e = r.failure as { readonly code: string; readonly path?: readonly (string | number)[]; readonly type?: string }
  return e.code === "rule-rejected" && (path === "*" || JSON.stringify(e.path) === JSON.stringify(path === "$" ? [] : path)) ? "no" : `err ${e.code} ${JSON.stringify(e.path)}`
}

const TAG = /^[A-Z][A-Za-z0-9_]*$/
const lines = (text: string) => text.split("\n").filter((l) => l.trim() !== "")
const utf8 = new TextDecoder("utf-8", { fatal: true })

describe.each(["std-time", "std-uuid", "money"] as const)("rules suite: %s cases through Schema.decodeValue", (name) => {
  const cases = lines(read(`test-suite/rules/schemas/${name}.cases`))
  const expected = lines(read(`test-suite/rules/schemas/${name}.expected`)).map((l) => l.split(" ")[0])
  it("has one verdict per case", () => expect(expected.length).toBe(cases.length))
  it.each(cases.map((line, i) => [i, line] as const))("case %i: %s", (i, line) => {
    const [first = "", hex = ""] = line.split(" ")
    const s = utf8.decode(Buffer.from(hex, "hex"))
    if (first.startsWith("@")) {
      // A tag without payload: a text that is no tag can't be written as haus, and no tag clause accepts it.
      if (!TAG.test(s)) return expect(expected[i]).toBe("no")
      return expect(verdict(first.slice(1), variant(s))).toBe(expected[i])
    }
    expect(verdict(first, variant(first, [str(s)]))).toBe(expected[i])
  })
})

interface Vector { readonly accept: boolean; readonly type: string; readonly value: string; readonly output: string | undefined }
const field = (v: Value, key: string) => (v.kind === "record" ? v.fields.get(key) : undefined)
const text = (v: Value | undefined) => (v?.kind === "string" ? v.value : undefined)
const vectorsOf = (dir: string): Vector[] => {
  const folder = `extensions/${dir}/rules/`
  return readdirSync(new URL(folder, root)).filter((f) => f.endsWith(".vectors.haus")).flatMap((f) =>
    parseAll(read(folder + f)).map((v) => {
      if (v.kind !== "variant") throw new Error(`not a vector: ${f}`)
      const r = v.args[0]!
      return { accept: v.tag === "Accept", type: text(field(r, "type"))!, value: text(field(r, "value"))!, output: text(field(r, "output")) }
    }))
}

/** `ok TEXT` with what encoding the decoded value writes, or `err CODE`. */
const outcome = (type: string, value: string): string => {
  const handle = TypeHandle.make(idOf(nameOf(type), type))
  const decoded = Schema.decodeValue(schema, handle, parseAll(value)[0]!)
  if (decoded._tag === "Failure") return `err ${decoded.failure.code}`
  return `ok ${canonical(ok(Schema.encode(schema, handle, decoded.success as never)))}`
}

describe.each(["money", "geo", "uuid"])("rules suite: the vectors of @haus-fmt/%s", (dir) => {
  it.each(vectorsOf(dir))("%#: %o", (v) => {
    const expected = v.accept ? `ok ${canonical(parseAll(v.output ?? v.value)[0]!)}` : "err rule-rejected"
    expect(outcome(v.type, v.value)).toBe(expected)
  })
})

describe.each(Object.keys(SUITE) as Name[])("rules suite: the examples of %s (rules.md §10)", (name) => {
  const examples = parseSchemaSyntax(schemaText(name)).types.flatMap((t) => (t.rule?.examples ?? []).map((x) => [t.name, x.ok ? "ok" : "bad", x.text, x.value] as const))
  it.each(examples)("%s: %s %s", (type, kind, _, value) => {
    expect(verdict(type, value)).toBe(kind === "ok" ? "ok" : "no")
  })
})
