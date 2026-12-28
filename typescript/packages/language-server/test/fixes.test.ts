import { parseAll } from "@haus-fmt/haus/internal"
import { describe, expect, it } from "vitest"
import { applyEdits, checkDataFile, fixAll, habits, spelling } from "../src/index.js"
import { compileAlone } from "../src/schemas.js"

/** Each fix's title and the text with it. */
const fixed = (text: string) => habits(text).map((f) => [f.title, applyEdits(text, f.edits)])

describe("JSON habits", () => {
  it("true, false and null", () => {
    expect(fixed("{ a: true }")).toEqual([["Write True", "{ a: True }"]])
    expect(fixed("[false]")).toEqual([["Write False", "[False]"]])
    expect(fixed("{ a: null, b: 1 }")).toEqual([["Write None", "{ a: None, b: 1 }"], ["Leave the field out", "{ b: 1 }"]])
    expect(fixed("{\n  a: null, // why\n}")[1]![1]).toBe("{\n  // why\n}")
    expect(fixed("{\n  a: null,\n  b: 1,\n}")[1]![1]).toBe("{\n  b: 1,\n}")
    // The comment would be lost.
    expect(fixed("{ a: /* why */ null }").map(([t]) => t)).toEqual(["Write None"])
    // They are keys too, and words in strings and comments.
    expect(habits('{ true: 1, null: "null" } // null')).toEqual([])
  })

  it("single quotes", () => {
    expect(fixed("{ a: 'x' }")).toEqual([['Write it in "double quotes"', '{ a: "x" }']])
    expect(fixed("{ 'a': 1 }")).toEqual([["Write a", "{ a: 1 }"]])
    expect(fixed("{ 'a-b': 1 }")[0]![1]).toBe('{ "a-b": 1 }')
    expect(fixed(String.raw`['it\'s "so" \u00e9']`)[0]![1]).toBe(String.raw`["it's \"so\" \u{00e9}"]`)
    expect(fixed("['\\q']")).toEqual([])
  })

  it("= for :", () => {
    expect(fixed("{ a = 1 }")).toEqual([["Write : after the key", "{ a: 1 }"]])
    expect(fixed("{ a=1, b: 2 }")[0]![1]).toBe("{ a:1, b: 2 }")
  })

  it("a missing comma", () => {
    expect(fixed("{ a: 1 b: 2 }")).toEqual([["Add the missing comma", "{ a: 1, b: 2 }"]])
    expect(fixed('{\n  a: 1 // one\n  "b": 2\n}')[0]![1]).toBe('{\n  a: 1, // one\n  "b": 2\n}')
    expect(fixed("[{ a: 1 }\n{ b: 1 }]")[0]![1]).toBe("[{ a: 1 },\n{ b: 1 }]")
    expect(fixed("{ a: 1 }\n{ b: 1 }\n")[0]![1]).toBe("{ a: 1 },\n{ b: 1 }\n")
    expect(fixed("[Money(1 EUR)]")[0]![1]).toBe("[Money(1, EUR)]")
    // The tag's payload, or the next item: the author knows.
    expect(fixed("[Circle\n{ r: 1 }]")).toEqual([["Put the payload on the line of Circle", "[Circle { r: 1 }]"], ["Add the missing comma", "[Circle,\n{ r: 1 }]"]])
    expect(habits("[Circle\n{ r: 1 }]").some((f) => f.preferred)).toBe(false)
  })

  it("all at once", () => {
    const text = "{\n  id = 7\n  paid: true,\n  name: 'Ada',\n  note: null\n}"
    const every = fixAll(text, habits(text))!
    expect(every.title).toBe("Fix all JSON habits in this file (5 places)")
    expect(applyEdits(text, every.edits)).toBe('{\n  id: 7,\n  paid: True,\n  name: "Ada",\n  note: None\n}')
    expect(parseAll(applyEdits(text, every.edits))).toHaveLength(1)
    // Not when it wouldn't help.
    const broken = "{ ; a: true, b: true }"
    expect(fixAll(broken, habits(broken))).toBeUndefined()
  })
})

describe("a misspelled field or tag", () => {
  const schema = { path: "x.schema.haus", name: "x.schema.haus", type: "Root", ...compileAlone("type Root = { quantity: Int, size?: Int, status: < Shipped { at: Int } | Pending >, kind: closed < A | Bee > }") }
  const fixesOf = (text: string) => {
    const check = (t: string) => checkDataFile(t, schema).report!
    const { issues } = check(text)
    const errors = issues.filter((i) => i.severity === "error").length
    return issues.flatMap((i) => spelling(text, i, errors, check) ?? []).map((f) => [f.title, applyEdits(text, f.edits)])
  }

  it("as the schema has it", () => {
    expect(fixesOf("{ quantity: 1, status: Shiped { at: 1 }, kind: Be }")).toEqual([
      ["Change to Shipped", "{ quantity: 1, status: Shipped { at: 1 }, kind: Be }"],
      ["Change to Bee", "{ quantity: 1, status: Shiped { at: 1 }, kind: Bee }"],
    ])
    expect(fixesOf('{ "quantty": 1, status: Pending, kind: A }')).toEqual([["Change to quantity", "{ quantity: 1, status: Pending, kind: A }"]])
  })

  it("never makes a valid file invalid", () => {
    // Allowed as they are, and wrong as what they look like.
    expect(fixesOf('{ quantity: 1, sice: "x", status: Shiped { on: 1 }, kind: A }')).toEqual([])
    expect(fixesOf("{ quantity: 1, sice: 2, status: Pending, kind: A }")).toHaveLength(1)
  })
})
