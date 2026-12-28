import { checkText } from "@haus-fmt/haus/internal"
import { describe, expect, it } from "vitest"
import { newFile } from "../src/index.js"
import { compileAlone } from "../src/schemas.js"

const now = new Date(Date.UTC(2026, 11, 28, 12, 0))
const made = (schema: string, type = "Root"): string | undefined => {
  const { file, schema: compiled } = compileAlone(schema)
  const text = newFile(file, type, now)
  if (text !== undefined) expect(checkText(compiled, type, text).issues.filter((i) => i.severity === "error"), text).toEqual([])
  return text
}

describe("a new file", () => {
  it("has every required field, with the simplest values", () => {
    expect(made(`import std/time (Instant)
import @haus-fmt/money (Money)
type Root = { id: Int, "a b": String, on: Bool, at: Instant, total: Money, tags: Array String, by: Map Int, nick: Maybe String, note?: String, raw: Bytes, rate: Float64 }`)).toBe(`{
  id: 0,
  "a b": "",
  on: False,
  at: Instant("2026-12-28T12:00:00Z"),
  total: Money(0.00, EUR),
  tags: [],
  by: {},
  nick: None,
  raw: x"",
  rate: 0.0,
}
`)
  })

  it("of a stream has one item, ready for the next", () => {
    expect(made("type Root = Stream Event\ntype Event = < Up { host: String } | Down >")).toBe('Up {\n  host: "",\n},\n')
  })

  it("takes a case that ends, and not a deprecated one", () => {
    expect(made("type Root = < Node { l: Root, r: Root } | Leaf Int >")).toBe("Leaf(0)\n")
    expect(made("type Root = < @deprecated Old | New >")).toBe("New\n")
    expect(made("type Root = < Some Root | Many (Array Root) >")).toBe("Many([])\n")
    expect(made("type Root = { a: Root }")).toBeUndefined()
    expect(made("type Root = closed < A Root >")).toBeUndefined()
  })

  it("takes a rule's first ok example, but never as a secret", () => {
    const code = `type Code = closed < Code String >
  by "three letters"
  where Code(c): len(c) == 3 otherwise "write three letters"
  ok Code("ABC")
  bad Code("A")
`
    expect(made(`type Root = { code: Code }\n${code}`)).toBe('{\n  code: Code("ABC"),\n}\n')
    expect(newFile(compileAlone(`type Root = { code: Secret Code }\n${code}`).file, "Root", now)).toBe('{\n  code: Code(""),\n}\n')
  })

  it("ends for a type much larger than its schema", () => {
    const wide = `type P a = { l: a, r: a }\ntype T0 = { n: Int }\n${Array.from({ length: 20 }, (_, i) => `type T${i + 1} = P T${i}`).join("\n")}\n`
    const { file } = compileAlone(wide)
    expect(newFile(file, "T20", now)!.length).toBeLessThan(1_000_000)
  })
})
