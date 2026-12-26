/**
 * Schemas of many definitions, and types that spreads bring to many places (spec §14, "The work of loading"): each type
 * is made once, and no chain of references overflows the stack, neither ours nor that of Effect's schemas.
 */
import { describe, expect, it } from "@effect/vitest"
import { Effect } from "effect"
import * as Haus from "../src/index.js"
import { compileText } from "./support.js"

const N = 20_000
const list = (n: number, f: (i: number) => string) => Array.from({ length: n }, (_, i) => f(i)).join("")

describe("large schemas", () => {
  it.each([
    ["a chain of records, the first first", `type Root = C0\n` + list(N, (i) => `type C${i} = { x?: C${i + 1} }\n`) + `type C${N} = Int\n`, "{ x: { x: {} } }"],
    ["a chain of records, the last first", `type C0 = Int\n` + list(N, (i) => `type C${i + 1} = { x?: C${i} }\n`) + `type Root = C${N}\n`, "{ x: { x: {} } }"],
    ["a chain of names", `type Root = C0\n` + list(N, (i) => `type C${i} = C${i + 1}\n`) + `type C${N} = Int\n`, "1"],
    ["records inside each other by spreads", `type R0 = { x?: Int }\n` + list(N, (i) => `type R${i + 1} = { a?: { ...R${i} } }\n`) + `type Root = R${N}\n`, "{ a: { a: {} } }"],
    ["a record in two places of the next, 128 times", `type R0 = { x?: Int }\n` + list(128, (i) => `type R${i + 1} = { a?: { ...R${i} }, b?: { ...R${i} } }\n`) + `type Root = R128\n`, "{ a: { b: {} } }"],
    ["a large case copied to many variants", `type V = < A { ${list(5000, (i) => `f${i}?: Int, `)} } >\n` + list(5000, (i) => `type W${i} = < ...V | B${i} >\n`) + `type Root = W0\n`, "A { f1: 1 }"],
  ])("%s", (_, schema, text) => {
    const Root = compileText(schema).schemas["Root"]!
    const value = Effect.runSync(Haus.decode(Root)(text))
    expect(Effect.runSync(Haus.encode(Root)(value, { style: "compact" }))).toBe(text)
  }, 60_000)

  it("the work of building is metered: a case needs a copy of the fields of the record it names (spec §14)", () => {
    const cases = (n: number) => `type R = { ${list(n, (i) => `f${i}?: Int, `)} }\ntype Root = < ${list(n, (i) => `C${i} R | `)} X >\n`
    expect(Object.keys(compileText(cases(300)).schemas)).toEqual(["R", "Root"])
    expect(() => compileText(cases(2500))).toThrow(expect.objectContaining({ code: "step-budget" }))
  }, 60_000)

  it("the declarations write a large shared type once", () => {
    const { file } = compileText(`type R0 = { x: Int }\n` + list(128, (i) => `type R${i + 1} = { a: { ...R${i} }, b: { ...R${i} } }\n`))
    const declarations = Haus.schemaDeclarations(file)
    expect(declarations.length).toBeLessThan(500_000)
    expect(declarations).toMatch(/\ntype Shared\$1<C\$ = \{\}> = \{ readonly a: /)
  })
})
