import { describe, expect, it } from "vitest"
import { completeAt, Nesting, parseSchemaFile, placeAt, tokens } from "../src/index.js"

const schema = parseSchemaFile(`
  import std/time (Date)
  type Money = closed < Money Decimal Currency >
  type Currency = closed < EUR | USD >
  type Status = closed < Pending | Shipped { tracking: String } | Cancelled >
  type Line = { product: String, quantity: UInt8, price: Money, gift?: Bool }
  type Root = { id: Int, lines: Array Line, status: Status, note?: Maybe String, tags: Map String, day?: Date }
`)

/** Labels offered at the | in `text`. */
const at = (text: string) => {
  const offset = text.indexOf("|")
  return completeAt(schema, "Root", text.replace("|", ""), offset).map((c) => c.label)
}

describe("completeAt", () => {
  it("field names, without the ones already written", () => {
    expect(at(`{ |`)).toEqual(["id", "lines", "status", "note?", "tags", "day?"])
    expect(at(`{ id: 1, |`)).toEqual(["lines", "status", "note?", "tags", "day?"])
    expect(at(`{ id: 1, sta|`)).toEqual(["lines", "status", "note?", "tags", "day?"])
    expect(at(`{ id: 1, lines: [{ product: "a", |`)).toEqual(["quantity", "price", "gift?"])
  })

  it("values for the type at the cursor", () => {
    expect(at(`{ status: |`)).toEqual(["Pending", "Shipped {…}", "Cancelled"])
    expect(at(`{ status: Sh|`)).toEqual(["Pending", "Shipped {…}", "Cancelled"])
    expect(at(`{ note: |`)).toEqual(["None", "Some(…)"])
    expect(at(`{ note: Some(|`)).toEqual(['"…"'])
    expect(at(`{ lines: [{ gift: |`)).toEqual(["True", "False"])
    expect(at(`{ lines: [{ price: |`)).toEqual(["Money(…)"])
    expect(at(`{ lines: [{ price: Money(1, |`)).toEqual(["EUR", "USD"])
    expect(at(`{ day: |`)).toEqual(["Date(…)"])
    expect(at(`{ lines: [{ product: "x" }, |`)).toEqual(["{…}"])
  })

  it("inside variant payloads, past strings and comments", () => {
    expect(at(`{ status: Shipped { |`)).toEqual(["tracking"])
    expect(at(`{ note: "a, b: { [", // id: x\n status: |`)).toEqual(["Pending", "Shipped {…}", "Cancelled"])
    expect(at(`{ note: "unfinished |`)).toEqual([])
    expect(at(`{ // a comment |`)).toEqual([])
  })

  it("snippets fill in required fields", () => {
    const text = `{ status: `
    const shipped = completeAt(schema, "Root", text, text.length).find((c) => c.label === "Shipped {…}")
    expect(shipped?.insertText).toBe("Shipped { tracking: $1 }")
  })

  it("after a finished value nothing, on a new line the next field, without those after the cursor", () => {
    expect(at(`{ status: Pending |`)).toEqual([])
    expect(at(`{ id: 1\n  |`)).toEqual(["lines", "status", "note?", "tags", "day?"])
    expect(at(`{ | id: 1, status: Pending }`)).toEqual(["lines", "note?", "tags", "day?"])
    expect(at(`{ "id": 1, | }`)).not.toContain("id")
  })

  it("the fields in the schema's order, the required ones first", () => {
    const sorted = completeAt(schema, "Root", "{ ", 2).sort((a, b) => (a.sortText < b.sortText ? -1 : 1))
    expect(sorted.map((c) => c.label)).toEqual(["id", "lines", "status", "tags", "note?", "day?"])
  })

  it("a date is today's, and text of the schema is no snippet", () => {
    const [date] = completeAt(schema, "Root", "{ day: ", 7, { now: new Date(2026, 11, 27) })
    expect(date?.insertText).toBe('Date("${1:2026-12-27}")')
    const odd = parseSchemaFile('type Root = { "$type": Int, "a}\\u{7}": Int }')
    expect(completeAt(odd, "Root", "{ ", 2).map((c) => c.insertText)).toEqual(['"\\$type": ', '"a\\}\\\\u{7\\}": '])
  })
})

describe("the forgiving scan", () => {
  const kinds = (text: string) => [...tokens(text)].map((t) => `${t.kind} ${text.slice(t.start, t.end)}${t.closed ? "" : " …"}`)

  it("cuts any text into tokens", () => {
    expect(kinds(`{ a: "x", b: x"0f", 'c d': -1.5e+3 } // end`)).toEqual([
      "punct {", "word a", "punct :", 'string "x"', "punct ,", "word b", "punct :", 'bytes x"0f"', "punct ,", "single 'c d'", "punct :", "number -1.5e+3", "punct }", "comment // end …",
    ])
    // A string ends with its line, an escape at the end of it too; a block with its quotes.
    expect(kinds('"a\nb "c\\\n"""\n"\\"""\n""" /* /* */')).toEqual(['string "a …', "word b", 'string "c\\ …', 'block """\n"\\"""\n"""', "comment /* /* */ …"])
    expect(kinds("it's")).toEqual(["word it", "punct '", "word s"])
  })

  it("follows the brackets past mistakes", () => {
    const frames = (text: string) => placeAt(text, text.length)?.frames.slice(1).map((f) => `${f.tag ?? ""}${f.kind}`)
    expect(frames("[{ a: Money(1, ")).toEqual(["array", "record", "Moneyargs"])
    // A bracket left open is closed with the one around it; a stray one closes nothing.
    expect(frames("{ a: [{ b: (1 ], c: ")).toEqual(["record"])
    expect(frames("[ } ) 1, ")).toEqual(["array"])
    // A field without a value: the next one is a field again.
    expect(placeAt("{ a:\n b: 1, c: ", 15)?.frames[1]?.keys).toEqual(new Set(["a", "b", "c"]))
    const nesting = new Nesting("{ a: 1 }")
    for (const t of tokens(nesting.text)) nesting.step(t)
    expect(nesting.top).toMatchObject({ kind: "file", state: "done", clean: true })
  })
})
