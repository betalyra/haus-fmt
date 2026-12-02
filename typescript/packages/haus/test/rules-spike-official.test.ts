/**
 * Rule-language spike, round 2: the official packages' rules from
 * spec-spike/{money,geo,uuid}.rules, run by the schema engine in place of the
 * hand-written ones, on every vector of extensions/<name>/rules/*.vectors.haus.
 * (`looser` and `reshaped` re-run a vector with an application codec; that
 * tests the engine's codec order, not the rule, and is not repeated here.)
 */
import { readdirSync, readFileSync } from "node:fs"
import { describe, expect, it } from "vitest"
import { canonical, engineSchemaOf, OFFICIAL, parseAll, Schema, Sources, TypeHandle, type Value } from "../src/index.js"
import * as h from "../src/schema.js"
import { checkOwn, compileRules } from "../src/rules-spike/compile.js"
import { withRules } from "../src/rules-spike/values.js"

const root = new URL("../../../../", import.meta.url)
const PACKAGES = [
  { dir: "money", types: ["Money", "Currency"] },
  { dir: "geo", types: ["LatLng", "BBox"] },
  { dir: "uuid", types: ["Uuid"] },
] as const

/** Each type of the package as the engine decodes it, its rules from the rules file. */
const schemasOf = (dir: string, types: readonly string[]): Record<string, h.Schema<unknown>> => {
  const pkg = `@haus-fmt/${dir}`
  const rules = compileRules(readFileSync(new URL(`spec-spike/${dir}.rules`, root), "utf8"))
  if (!rules.ok) throw rules.error
  const spiked = withRules(OFFICIAL.get(pkg)!, (type, value) => checkOwn(rules.rules, type, value))
  const sources = Sources.make("p.schema.haus", { "p.schema.haus": `import ${pkg}@1 (${types.join(", ")})\ntype Uses = { ${types.map((t, i) => `t${i}: ${t}`).join(", ")} }` })
  if (sources._tag === "Failure") throw sources.failure
  const schema = Schema.compile(Sources.withPackage(sources.success, spiked))
  if (schema._tag === "Failure") throw schema.failure
  return Object.fromEntries(types.map((t) => [t, engineSchemaOf(schema.success, TypeHandle.make(`${pkg}@1#${t}`))]))
}

interface Vector { readonly accept: boolean; readonly type: string; readonly value: string; readonly output: string | undefined }
const field = (v: Value, key: string) => (v.kind === "record" ? v.fields.get(key) : undefined)
const text = (v: Value | undefined) => (v?.kind === "string" ? v.value : undefined)
const vectorsOf = (dir: string): Vector[] => {
  const folder = new URL(`extensions/${dir}/rules/`, root)
  return readdirSync(folder).filter((f) => f.endsWith(".vectors.haus")).flatMap((f) =>
    parseAll(readFileSync(new URL(f, folder), "utf8")).map((v) => {
      if (v.kind !== "variant") throw new Error(`not a vector: ${f}`)
      const r = v.args[0]!
      return { accept: v.tag === "Accept", type: text(field(r, "type"))!, value: text(field(r, "value"))!, output: text(field(r, "output")) }
    }))
}

/** `ok TEXT` with what encoding the decoded value writes, or `err CODE`. */
const outcome = (schema: h.Schema<unknown>, value: string): string => {
  try {
    return `ok ${canonical(h.encode(schema, h.decode(schema, parseAll(value)[0]!)))}`
  } catch (e) {
    return `err ${(e as { code?: string }).code ?? (e as Error).message}`
  }
}

describe.each(PACKAGES)("rule spike: @haus-fmt/$dir vectors", ({ dir, types }) => {
  const schemas = schemasOf(dir, types)
  it.each(vectorsOf(dir))("%#: %o", (v) => {
    const expected = v.accept ? `ok ${canonical(parseAll(v.output ?? v.value)[0]!)}` : "err rule-rejected"
    expect(outcome(schemas[v.type]!, v.value)).toBe(expected)
  })
})
