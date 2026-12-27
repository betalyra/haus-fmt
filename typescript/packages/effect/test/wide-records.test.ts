/**
 * A record costs its own fields, not those its schema lists (spec §15): in the conversion of a value read, in the
 * check before Effect's encoder and in the writer after it. Effect's own struct parser asks for each field of the
 * schema for each object, which this package can't change; it is not part of what is timed here.
 */
import { describe, expect, it } from "@effect/vitest"
import { Effect, Schema } from "effect"
import * as internal from "@haus-fmt/haus/internal"
import { checkEncodable, compile, compileEncoder, decoding, encoding } from "../src/convert.js"
import * as Haus from "../src/index.js"
import { compileText } from "./support.js"

const FIELDS = 16_000
const RECORDS = 40_000
const list = (n: number, f: (i: number) => string) => Array.from({ length: n }, (_, i) => f(i)).join(", ")

describe("records of schemas with many fields", () => {
  it.each([
    ["open", `{ ${list(FIELDS, (i) => `f${i}?: Int32`)} }`, "{}"],
    ["closed", `closed { ${list(FIELDS, (i) => `f${i}?: Int32`)} }`, "{ f15999: 1 }"],
    ["a case", `< R { ${list(FIELDS, (i) => `f${i}?: Int32`)} } | X >`, "R { f7: 1 }"],
    ["one of many cases", `< X | ${Array.from({ length: FIELDS }, (_, i) => `C${i} { a?: Int32 }`).join(" | ")} >`, "C15999 { a: 1 }"],
  ])("%s: 640 million visits if each record asked for each field", (_, type, item) => {
    const ast = compileText(`type Root = Array (${type})\n`).schemas["Root"]!.ast
    const value = internal.arr(Array.from({ length: RECORDS }, () => internal.parse(item)))
    // Built when first used.
    encoding({}, () => compileEncoder(ast)(decoding(internal.arr([internal.parse(item)]), {}, compile(ast))))
    const start = performance.now()
    const js = decoding(value, {}, compile(ast))
    checkEncodable(js, ast, {})
    const back = encoding({}, () => compileEncoder(ast)(js))
    expect(performance.now() - start).toBeLessThan(3000)
    expect(internal.equals(back, value)).toBe(true)
  }, 60_000)

  const wide = Schema.Struct(Object.fromEntries(Array.from({ length: 100 }, (_, i) => [`f${i}`, Schema.optionalKey(Schema.Struct({ a: Schema.Unknown }))])))
  const cyclic = () => {
    const x: { a?: unknown } = {}
    x.a = x
    return x
  }
  const problem = (f: () => unknown): unknown => {
    try {
      return f()
    } catch (e) {
      return e
    }
  }

  it("the first error is that of the schema's first field, in whatever order the object has them", () => {
    expect(problem(() => checkEncodable({ f90: cyclic(), f3: cyclic() }, wide.ast, {}))).toMatchObject({ code: "cyclic-value", path: ["f3", "a"] })
  })

  it("a field that a class gives by a getter is checked, as Effect reads it", () => {
    class Host {
      get f42() {
        return cyclic()
      }
    }
    expect(problem(() => checkEncodable(new Host(), wide.ast, {}))).toMatchObject({ code: "cyclic-value", path: ["f42", "a"] })
  })

  it("fields are written in the schema's order, and a closed record's other field is refused", () => {
    const Root = compileText(`type Root = closed { ${list(100, (i) => `f${i}?: Int32`)} }\n`).schemas["Root"]!
    expect(Effect.runSync(Haus.encode(Root)({ f70: 1, f5: 2 }, { style: "compact" }))).toBe("{ f5: 2, f70: 1 }")
    expect(Effect.runSync(Effect.flip(Haus.encode(Root)({ f70: 1, other: 2 })))).toMatchObject({ code: "unknown-field" })
  })
})
