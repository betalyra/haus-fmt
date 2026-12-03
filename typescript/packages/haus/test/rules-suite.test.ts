/**
 * The rules suite (test-suite/rules/) through the real decode path: the
 * schemas of std/time, std/uuid, @haus-fmt/money and @haus-fmt/geo with their
 * rules inline, loaded as ordinary schema files under module paths of their
 * own (std/time and the official packages stay as they are until the
 * switch-over): std-time as an application's file, the others as packages.
 * Every case of `cases/NAME.batch` (rules.md Appendix A) is decoded with
 * `Schema.decodeValue` and must give the verdict and the message of its
 * expected output; every vector of the official packages' rules
 * (extensions/<name>/rules/*.vectors.haus) is decoded and written back; every
 * `ok` example decodes and every `bad` example fails with `rule-rejected` at
 * `$` (rules.md §10).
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

const hex = (s: string) => Buffer.from(s, "utf8").toString("hex")

/**
 * `ok`; `no HEX` (rejected by the type's own rule: `rule-rejected` at `$` with the type's id, its message as
 * hex, as the batch format writes it); or the unexpected error. With `path`, a rejection at that place.
 */
const verdict = (type: string, value: Value, path: readonly (string | number)[] = []): string => {
  const id = idOf(nameOf(type), type)
  const r = Schema.decodeValue(schema, TypeHandle.make(id), value)
  if (r._tag === "Success") return "ok"
  const e = r.failure as { readonly code: string; readonly reason: string; readonly path?: readonly (string | number)[]; readonly type?: string }
  const at = JSON.stringify(e.path) === JSON.stringify(path)
  return e.code === "rule-rejected" && at && (path.length > 0 || e.type === id) ? `no ${hex(e.reason)}` : `err ${e.code} ${JSON.stringify(e.path)} ${e.type ?? ""}`
}

const TAG = /^[A-Z][A-Za-z0-9_]*$/
const utf8 = new TextDecoder("utf-8", { fatal: true, ignoreBOM: true })

/** The one section of a suite schema's `.batch` file: its case lines and each one's expected verdict (`ok`, `no HEX`). */
const batch = (name: Name): readonly (readonly [string, string])[] => {
  const text = read(`test-suite/rules/cases/${name}.batch`)
  const body = (marker: string) => {
    const from = text.indexOf(`\n=== ${marker}\n`)
    if (from < 0) return []
    const rest = text.slice(from + marker.length + 6)
    const end = rest.indexOf("\n=== ")
    return (end < 0 ? rest : rest.slice(0, end)).split("\n").filter((l) => l.trim() !== "")
  }
  const cases = body("cases")
  const expected = body("expected").slice(1).map((l) => l.split(" ").slice(2).join(" "))
  if (expected.length !== cases.length) throw new Error(`${name}.batch: ${cases.length} cases, ${expected.length} expected lines`)
  return cases.map((c, i) => [c, expected[i]!] as const)
}

describe.each(["std-time", "std-uuid", "money"] as const)("rules suite: cases/%s.batch through Schema.decodeValue", (name) => {
  it.each(batch(name).map(([line, want], i) => [i, line, want] as const))("case %i: %s", (_, line, want) => {
    const [first = "", h = ""] = line.split(" ")
    const s = utf8.decode(Buffer.from(h, "hex"))
    if (first.startsWith("@")) {
      // A tag without payload: a text that is no tag can't be written as haus, and no tag clause accepts it.
      if (!TAG.test(s)) return expect(want.startsWith("no ")).toBe(true)
      return expect(verdict(first.slice(1), variant(s))).toBe(want)
    }
    expect(verdict(first, variant(first, [str(s)]))).toBe(want)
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
    expect(verdict(type, value)).toMatch(kind === "ok" ? /^ok$/ : /^no /)
  })
})
