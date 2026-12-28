import { parseAll } from "@haus-fmt/haus/internal"
import { describe, expect, it } from "vitest"
import { fromJson, type FromJson } from "../src/index.js"
import { compileAlone } from "../src/schemas.js"
import { cursor } from "./cursor.js"

const schema = {
  path: "x.schema.haus", name: "x.schema.haus", type: "Root", ...compileAlone(`import std/time (Date)
type Root = Stream Order
type Order = { id: Int64, day?: Date, lines: Array Line, key?: Secret String, status?: Status }
type Line = closed { sku: String, price: Decimal }
type Status = closed < Open | Done >
`),
}
const paste = (marked: string, json: string, withSchema: typeof schema | undefined = undefined, offer = false): FromJson | undefined => {
  const [text, at] = cursor(marked)
  const result = fromJson(text, { start: at, end: at }, json, withSchema, offer)
  if (result !== undefined) expect(() => parseAll(result.text)).not.toThrow()
  return result
}

describe("JSON as haus", () => {
  it("without a schema: tags for true, false and null, numbers as they are", () => {
    expect(paste("|", '{"id": 1, "ok": true, "Name": null, "price": 19.90}')).toEqual({ text: '{\n  id: 1,\n  ok: True,\n  "Name": None,\n  price: 19.90,\n}' })
  })

  it("JSON Lines are a stream", () => {
    expect(paste("|", '{"a": 1}\n{"a": 2}\n')!.text).toBe("{\n  a: 1,\n},\n\n{\n  a: 2,\n},")
  })

  it("is indented like its line, and brings no second comma", () => {
    const text = paste('{\n  "a": 1,\n  b: |,\n}', '[{"x": true, "t": "1\\n2"}, {"x": false}]')!.text
    expect(text.split("\n").slice(1).every((l) => l.startsWith("  "))).toBe(true)
    expect(text.endsWith("]")).toBe(true)
    expect(paste("|, 2", '{"a": 1}\n{"a": 2}\n')!.text.endsWith("}")).toBe(true)
  })

  it("is read with the type of its place", () => {
    const order = '{"id": "7", "day": "2026-12-28", "lines": [{"sku": "TEA", "price": "19.90"}], "status": "Done"}'
    const { text, type } = paste("|", order, schema)!
    expect(type).toBe("Order")
    expect(text).toContain("id: 7,")
    expect(text).toContain('day: Date("2026-12-28"),')
    expect(text).toContain("price: 19.90")
    expect(text).toContain("status: Done,")
    // A list of orders is the stream.
    expect(paste("|", `[${order}, ${order}]`, schema)!.text.match(/^\{/gm)).toHaveLength(2)
    expect(paste("{ lines: |", '[{"sku": "TEA", "price": "1.5"}]', schema)).toMatchObject({ type: "Array Line", text: expect.stringContaining("1.5") })
  })

  it("that doesn't fit is plain data, and says so", () => {
    expect(paste("|", '{"id": 7, "lines": []}', schema)).toEqual({ text: "{\n  id: 7,\n  lines: [],\n},", misfit: "Order", reason: "expected a whole number in a string at $.id" })
  })

  it("keeps the members the type doesn't list, as plain data", () => {
    expect(paste("|", '{"id": "7", "extra": null, "lines": []}', schema)).toEqual({ text: "{\n  id: 7,\n  extra: None,\n  lines: [],\n},", type: "Order" })
    const own = { ...schema, ...compileAlone("type Root = { a: Maybe R, b: Array (Maybe (Maybe R)), c: < T { r: R } | P R Int32 | S R >, d: Map R }\ntype R = { n: Int32, next?: R }") }
    const r = '{"n": 1, "x": true, "next": {"n": 2, "y": 2}}'
    const text = paste("|", `{"a": ${r}, "b": [{"_tag": "None"}, {"_tag": "Some", "value": ${r}}], "c": {"_tag": "P", "values": [${r}, 1]}, "d": {"k": ${r}}}`, own)!
    expect(text.type).toBe("Root")
    expect([text.text.match(/x: True/g)!.length, text.text.match(/y: 2/g)!.length]).toEqual([4, 4])
    expect(paste("|", `{"a": null, "b": [], "c": {"_tag": "T", "z": 1, "r": ${r}}, "d": {}}`, own)!.text).toMatch(/z: 1,[^]*x: True/)
  })

  it("says what is wrong first, and where", () => {
    const order = (lines: string) => `{"id": "7", "lines": ${lines}}`
    expect(paste("|", order('[{"sku": "a", "price": 1}]'), schema)!.reason).toBe('expected a decimal in a string ("19.90") at $.lines[0].price')
    // The item, in a list or in lines.
    expect(paste("|", `[${order("[]")}, ${order("1")}]`, schema)!.reason).toBe("expected an array at $[1].lines")
    expect(paste("|", `${order("[]")}\n${order("1")}`, schema)!.reason).toBe("expected an array at $[1].lines")
  })

  it("never tells a secret in what it says", () => {
    const { text: _, ...said } = paste("|", '{"id": "7", "lines": [], "key": {"hunter2": 1}}', schema)!
    expect(JSON.stringify(said)).not.toContain("hunter2")
    const { text: _text, ...wrong } = paste("|", '{"id": "hunter2", "lines": []}', schema)!
    expect(wrong).toEqual({ misfit: "Order", reason: "expected a whole number in a string at $.id" })
  })

  it("is offered only where it would mean something else as it is", () => {
    expect(paste("|", '{"a": [1, "x"]}', undefined, true)).toBeUndefined()
    expect(paste("|", '{"a": true}', undefined, true)).toBeDefined()
    expect(paste("|", '{"id": "7", "lines": []}', schema, true)).toBeDefined()
  })

  it("is nothing for a text that isn't JSON", () => {
    for (const text of ["", "hello", "{ a: 1 }", '{"a": 1', "a\nb"]) expect(paste("|", text)).toBeUndefined()
  })
})
