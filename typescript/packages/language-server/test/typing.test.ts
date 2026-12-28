import { parseAll } from "@haus-fmt/haus/internal"
import { describe, expect, it } from "vitest"
import { afterEnter, afterQuote } from "../src/index.js"
import { after, cursor } from "./cursor.js"

const enter = (marked: string, language?: "haus" | "haus-schema") => {
  const [text, offset] = cursor(marked)
  return after(text, offset, afterEnter(text, offset, language))
}
const quote = (marked: string, indent?: string) => {
  const [text, offset] = cursor(marked)
  return after(text, offset, afterQuote(text, offset, indent))
}
/** Nothing changes. */
const same = (f: (marked: string) => string, marked: string) => expect(f(marked)).toBe(marked)

describe("a text block closes itself", () => {
  it("with the cursor on an indented line", () => {
    const text = '{\n  note: """\n    |\n    """,\n}'
    expect(quote('{\n  note: """|\n}')).toBe(text)
    // What VS Code has added already.
    expect(quote('{\n  note: """|"""\n}')).toBe(text)
    expect(quote('{\n  note: """|"\n}')).toBe(text)
    expect(parseAll(text.replace("|", "haus"))).toEqual(parseAll('{ note: "haus" }'))
  })

  it("adds a comma only where one is missing", () => {
    expect(quote('{ note: """|""" }')).toBe('{ note: """\n  |\n  """ }')
    expect(quote('{ note: """|""", a: 1 }')).toBe('{ note: """\n  |\n  """, a: 1 }')
    expect(quote('"""|"""')).toBe('"""\n  |\n  """')
    expect(quote('[\n  """|\n  , 1]')).toBe('[\n  """\n    |\n    """\n  , 1]')
  })

  it("with the file's indentation and line breaks", () => {
    expect(quote('{\r\n\ta: """|\r\n}', "\t")).toBe('{\r\n\ta: """\r\n\t\t|\r\n\t\t""",\r\n}')
  })

  it("not where no value goes, and not the closing quotes", () => {
    same(quote, '{ """|')
    same(quote, '{ a: """\n  text\n  """|')
    same(quote, '{ a: "x" """|')
    same(quote, '// """|')
    same(quote, '{ a: """|hello')
    same(quote, '{ a: ""|')
    same(quote, '{ a: """"|')
  })

  it("not the opening quotes of a block that is there", () => {
    same(quote, '{\n  a: """|\n    text\n    """,\n}')
    // Another block further down is not this one's end.
    expect(quote('{\n  a: """|\n  b: """\n    text\n    """,\n}')).toBe('{\n  a: """\n    |\n    """,\n  b: """\n    text\n    """,\n}')
  })
})

describe("Enter adds the missing comma", () => {
  it("at the end of an entry", () => {
    expect(enter("{\n  a: 1\n  |\n}")).toBe("{\n  a: 1,\n  |\n}")
    expect(enter("{\n  a: 1 // one\n  |\n}")).toBe("{\n  a: 1, // one\n  |\n}")
    expect(enter('[\n  "a"\n  |')).toBe('[\n  "a",\n  |')
    expect(enter("{\n  a: { b: 1 }\n  |\n  c: 2\n}")).toBe("{\n  a: { b: 1 },\n  |\n  c: 2\n}")
    expect(enter("{ s: Shipped\n|}")).toBe("{ s: Shipped,\n|}")
    expect(enter("[\n  { a: 1 }\n  |\n  { b: 2 }\n]")).toBe("[\n  { a: 1 },\n  |\n  { b: 2 }\n]")
    expect(enter('{\r\n  "x y": x"0f"\r\n  |\r\n}')).toBe('{\r\n  "x y": x"0f",\r\n  |\r\n}')
  })

  it("only where one is surely missing", () => {
    for (const text of [
      "{\n  a: 1,\n  |\n}",
      "{\n  a:\n  |\n}",
      "{\n  a\n  |\n}",
      "{\n  a: tru\n  |\n}",
      "{\n  a: 12x\n  |\n}",
      "{\n  a: 1\n  |, b: 2 }",
      "{\n  a: 1\n  |\n  , b: 2 }",
      "{\n  a: 1\n\n  |\n}",
      "{ a: 1 }\n|",
      "{\n|",
      "[1 2\n|]",
      "{ a = 1\n|}",
      // The payload moved to the next line, a value cut in two.
      "[Circle\n  |{ r: 1 }]",
      "[Circle\n|\n(1)]",
      "[12\n|34]",
      "{ a: 1\n|b: 2 }",
      // In strings and comments.
      '{\n  a: "x\n  |',
      '{ a: """\n  b: 1\n  |\n  """ }',
      "{ a: 1 // b: 2\n  // c: 3\n  |\n}",
    ]) same(enter, text)
    expect(enter("type A = {\n  a: Int\n  |\n}", "haus-schema")).toBe("type A = {\n  a: Int\n  |\n}")
  })
})

describe("Enter in a block comment goes on", () => {
  it("with a star on each line", () => {
    expect(enter("/*\n| */")).toBe("/*\n * |\n */")
    expect(enter("  /**\n  | */")).toBe("  /**\n   * |\n   */")
    expect(enter("/* one\n|")).toBe("/* one\n * |")
    expect(enter("/*\n * one\n | \n */")).toBe("/*\n * one\n * |\n */")
    expect(enter("/*\n * one\n | two\n */")).toBe("/*\n * one\n * |two\n */")
    expect(enter("/*\n * one\n |*/")).toBe("/*\n * one\n |*/")
    expect(enter("/*\n| */\ntype A = Int", "haus-schema")).toBe("/*\n * |\n */\ntype A = Int")
  })

  it("not in a comment written without them, in a text that looks like one, or after a comment", () => {
    same(enter, "/* one\n   two\n|\n*/")
    same(enter, "/* one\n|\n   two */")
    same(enter, "/* one */\n|")
    same(enter, '{ a: """\n   * one\n   |\n   """ }')
    same(enter, "[1, /* one\n| */]")
    same(enter, "|\n/*\n")
  })
})
