/**
 * The rules suite (test-suite/rules/) through the real decode path: the
 * suite's schemas of std/time, std/uuid, @haus-fmt/money, @haus-fmt/geo and @haus-fmt/net
 * are byte for byte the live files (test-suite/rules/check.ts), which this
 * library has built in (official.test.ts), so the suite's cases run on the
 * built-in modules and packages, imported as any schema imports them. Every
 * case of `cases/NAME.batch` (test-suite/rules/formats.md, Appendix A) is decoded with
 * `Schema.decodeValue` (whole values with `Schema.decode`) and must give the
 * verdict and the message of its expected output; every `ok` example decodes
 * and every `bad` example fails (rules.md §10). std/time's types are built
 * in: a string their rules reject is `invalid-time` at the string (core §15),
 * whose message ends with the rule's.
 */
import { readFileSync } from "node:fs"
import { describe, expect, it } from "vitest"
import { checkStdTime, formatPath, isStdTimeType, Schema, Sources, str, TypeHandle, variant, type Value } from "../src/index.js"
import { parseSchemaSyntax } from "../src/schema-file.js"

const root = new URL("../../../../", import.meta.url)
const read = (path: string) => readFileSync(new URL(path, root), "utf8")
const ok = <A>(r: { readonly _tag: "Success"; readonly success: A } | { readonly _tag: "Failure"; readonly failure: unknown }): A => {
  if (r._tag === "Failure") throw r.failure
  return r.success
}

/** Each suite schema: the module that has it built in, the id of its types, and its types. */
const SUITE = {
  "std-time": { module: "std/time", id: "std/time", types: ["Date", "Time", "DateTime", "Instant", "ZonedDateTime", "Duration", "YearMonth", "TimeZone"] },
  "std-uuid": { module: "std/uuid", id: "std/uuid", types: ["Uuid"] },
  money: { module: "@haus-fmt/money", id: "@haus-fmt/money@1", types: ["Money", "Currency"] },
  geo: { module: "@haus-fmt/geo", id: "@haus-fmt/geo@1", types: ["LatLng", "BBox"] },
  net: { module: "@haus-fmt/net", id: "@haus-fmt/net@1", types: ["Url", "HttpUrl", "Email", "Ipv4", "Ipv6", "Ip"] },
} as const
type Name = keyof typeof SUITE

const schemaText = (name: Name) => read(`test-suite/rules/schemas/${name}.schema.haus`)

/** One schema that imports every suite schema's types from the built-in modules and packages. */
const schema = (() => {
  const imports = (Object.keys(SUITE) as Name[]).map((n) => `import ${SUITE[n].module} (${SUITE[n].types.join(", ")})`).join("\n")
  const uses = (Object.keys(SUITE) as Name[]).flatMap((n) => SUITE[n].types.map((t) => `${t.toLowerCase()}: ${t}`)).join(", ")
  return ok(Schema.compile(ok(Sources.make("app.schema.haus", { "app.schema.haus": `${imports}\ntype Uses = { ${uses} }` }))))
})()

const nameOf = (type: string): Name | undefined => (Object.keys(SUITE) as Name[]).find((n) => (SUITE[n].types as readonly string[]).includes(type))
const handleOf = (name: Name, type: string) => TypeHandle.make(`${SUITE[name].id}#${type}`)

const hex = (s: string) => Buffer.from(s, "utf8").toString("hex")
const NOT_A_TYPE = `no ${hex("not a type of these rules")}`

type Failure = { readonly code: string; readonly reason: string; readonly path?: readonly (string | number)[]; readonly type?: string }

/**
 * A decode's verdict in the batch format: `ok`; `no HEX` (the type's own rule rejects it at `$`; for std/time
 * `invalid-time` at `$[0]`, the rule's message the end of the error's); `at PATH HEX` (the rule of a part, or of a
 * type the type names); or `err CODE`.
 */
const verdict = (name: Name, type: string, decoded: { readonly _tag: "Success" } | { readonly _tag: "Failure"; readonly failure: unknown }, text?: string): string => {
  if (decoded._tag === "Success") return "ok"
  const e = decoded.failure as Failure
  if (e.code === "invalid-time" && JSON.stringify(e.path) === "[0]" && text !== undefined && isStdTimeType(type)) {
    const why = checkStdTime(type, text)!
    const lead = ` is not a valid ${type}: `
    return `no ${hex(why.slice(why.indexOf(lead) + lead.length))}`
  }
  if (e.code !== "rule-rejected") return `err ${e.code}`
  const own = e.path!.length === 0 && e.type === `${SUITE[name].id}#${type}`
  return own ? `no ${hex(e.reason)}` : `at ${formatPath(e.path!)} ${hex(e.reason)}`
}

/** The verdict on `TYPE(s)`, or on the tag `s` without payload (`@TYPE`). */
const decodeValue = (type: string, value: Value, text?: string): string => {
  const name = nameOf(type)
  return name === undefined ? NOT_A_TYPE : verdict(name, type, Schema.decodeValue(schema, handleOf(name, type), value), text)
}

/** The verdict on the haus text `s` as a whole value of the type (`=TYPE`). */
const decodeText = (type: string, s: string): string => {
  const name = nameOf(type)
  return name === undefined ? NOT_A_TYPE : verdict(name, type, Schema.decode(schema, handleOf(name, type), s))
}

const TAG = /^[A-Z][A-Za-z0-9_]*$/
const utf8 = new TextDecoder("utf-8", { fatal: true, ignoreBOM: true })

/** The one section of a suite schema's `.batch` file: its case lines and each one's expected verdict. */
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

describe.each(Object.keys(SUITE) as Name[])("rules suite: cases/%s.batch through the built-in schemas", (name) => {
  it.each(batch(name).map(([line, want], i) => [i, line, want] as const))("case %i: %s", (_, line, want) => {
    const [first = "", h = ""] = line.split(" ")
    const s = utf8.decode(Buffer.from(h, "hex"))
    if (first.startsWith("=")) return expect(decodeText(first.slice(1), s)).toBe(want)
    if (first.startsWith("@")) {
      // A tag without payload: a text that is no tag can't be written as haus, and no tag clause accepts it.
      if (!TAG.test(s)) return expect(want.startsWith("no ")).toBe(true)
      return expect(decodeValue(first.slice(1), variant(s))).toBe(want)
    }
    expect(decodeValue(first, variant(first, [str(s)]), s)).toBe(want)
  })
})

describe.each(Object.keys(SUITE) as Name[])("rules suite: the examples of %s (rules.md §10)", (name) => {
  const examples = parseSchemaSyntax(schemaText(name)).types.flatMap((t) => (t.rule?.examples ?? []).map((x) => [t.name, x.ok ? "ok" : "bad", x.text, x.value] as const))
  it.each(examples)("%s: %s %s", (type, kind, _, value) => {
    const text = value.kind === "variant" && value.args[0]?.kind === "string" ? value.args[0].value : undefined
    expect(decodeValue(type, value, text)).toMatch(kind === "ok" ? /^ok$/ : /^(no|at) /)
  })
})
