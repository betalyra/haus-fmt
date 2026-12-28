/** Each request on a file of 5 MB stays under a limit: wide enough for a slow machine, and far below what a quadratic one takes. */
import { checkData, contextOf, format, hoverAt, parseDocument, parseSchemaFile, suggestAt } from "@haus-fmt/haus/internal"
import { describe, expect, it } from "vitest"
import { afterEnter, afterQuote, checkDataFile, fitOf, fixAll, foldsOf, fromJson, habits, outlineOf, sampleOf } from "../src/index.js"
import { compileAlone } from "../src/schemas.js"

const LIMIT = Number(process.env["LIMIT_MS"] ?? 8000)
const SIZE = 5_000_000

const schemaText = `import std/time (Instant)
type Root = Stream Order
type Order = { id: UInt32, customer: String, paid: Bool, at: Instant, lines: Array Line, note?: String }
type Line = { sku: String, qty: UInt8 }
`
const order = (i: number, paid = "True") =>
  `{\n  id: ${i},\n  customer: "Customer ${i}",\n  paid: ${paid},\n  at: Instant("2026-11-08T09:12:00Z"),\n  lines: [{ sku: "TEA-${i % 50}", qty: 2 }, { sku: "MUG", qty: 1 }],\n},\n`
const repeat = (piece: (i: number) => string): string => {
  const out: string[] = []
  for (let i = 0, n = 0; n < SIZE; i++) n += out[out.push(piece(i)) - 1]!.length
  return out.join("")
}

const took = (name: string, f: () => unknown): void => {
  const start = performance.now()
  f()
  const ms = performance.now() - start
  if (process.env["SHOW_MS"]) console.log(`${name}: ${ms.toFixed(0)} ms`)
  expect(ms, name).toBeLessThan(LIMIT)
}

describe("5 MB", { timeout: 300_000 }, () => {
  const schema = { path: "x.schema.haus", name: "x.schema.haus", type: "Root", ...compileAlone(schemaText) }
  const file = parseSchemaFile(schemaText)

  it("a valid file", () => {
    const text = repeat((i) => order(i))
    const end = `${text}{ customer: "`
    took("check", () => checkDataFile(text, schema))
    const { values, comments } = parseDocument(text)
    took("outline", () => outlineOf(values))
    took("hover", () => hoverAt(contextOf(values, { file, type: "Root" }), text.length - 20))
    took("format", () => format(values, { source: text, comments, stream: true }))
    took("folds", () => foldsOf(text))
    took("suggest", () => suggestAt(end, end.length))
    took("suggest with the schema", () => suggestAt(end, end.length, { schema: { file, type: "Root" } }))
    took("suggest at the start", () => suggestAt(`{ ${text}`, 2))
    took("a sample's fit", () => fitOf(sampleOf(values), { schema, name: "Root" }))
    took("the whole's fit", () => checkData(schema.schema, "Root", values))
    took("Enter", () => afterEnter(`${text}{ a: 1\n`, text.length + 7))
    took('"""', () => afterQuote(`${text}{ a: """`, text.length + 8))
  })

  it("JSON", () => {
    const item = (i: number) => `{ "id": ${i}, "customer": "Customer ${i}", "paid": true, "at": "2026-11-08T09:12:00Z", "lines": [{ "sku": "TEA", "qty": 2 }] }\n`
    const lines = repeat(item)
    took("plain", () => fromJson("", { start: 0, end: 0 }, lines))
    took("with the schema", () => expect(fromJson("", { start: 0, end: 0 }, lines, schema)!.type).toBe("Order"))
    took("into a long file", () => fromJson(`${repeat((i) => order(i))}{ customer: `, { start: 5_000_000, end: 5_000_000 }, item(1), schema))
    for (const piece of ["[", '{"a":', '"', "1 ", "\\", "{}\n", "\n"]) {
      const text = piece.repeat(1_000_000 / piece.length)
      took(`${JSON.stringify(piece)}: JSON`, () => fromJson("", { start: 0, end: 0 }, text))
    }
  })

  it("a file full of mistakes", () => {
    const text = repeat((i) => order(i, i % 2 ? "true" : "null")).replaceAll("},\n{", "}\n{")
    took("check", () => checkDataFile(text, schema))
    const fixes = habits(text)
    took("habits", () => habits(text))
    took("fix all", () => fixAll(text, fixes))
  })

  it("texts made to be slow", () => {
    for (const piece of ["{", "[", "(", "}", "]", "{]", "A(", '"', "'", "\\'", "/*", "/* */", '"""', "\\", "a:", "a: {", ":", ",", "\n", " ", "<", "1 ", "a = null ", '"a', "{ a: 1 }\n"]) {
      const text = piece.repeat(1_000_000 / piece.length)
      took(`${JSON.stringify(piece)}: suggest`, () => suggestAt(text, text.length))
      took(`${JSON.stringify(piece)}: Enter`, () => afterEnter(`${text}\n`, text.length + 1))
      took(`${JSON.stringify(piece)}: quote`, () => afterQuote(`${text}"""`, text.length + 3))
      took(`${JSON.stringify(piece)}: folds`, () => foldsOf(text))
      took(`${JSON.stringify(piece)}: habits`, () => fixAll(text, habits(text)))
    }
  })
})
