import { describe, expect, it } from "vitest"
import { foldsOf } from "../src/index.js"

const folds = (text: string, language?: "haus" | "haus-schema", limit?: number) => foldsOf(text, language, limit).map((f) => `${f.start}-${f.end} ${f.kind}`)

describe("folding", () => {
  it("brackets, text blocks and comments", () => {
    expect(folds('// one\n// two\n{\n  a: [\n    1,\n  ],\n  b: """\n    x\n    """,\n  /* c\n     d */\n}')).toEqual([
      "0-1 comment", "2-10 region", "3-4 region", "6-7 region", "9-10 comment",
    ])
    expect(folds("{ a: [1, 2] }")).toEqual([])
    expect(folds("{ a: 1, // one\n  // two\n  b: 2 }\n// x\n\n// y")).toEqual(["0-1 region"])
  })

  it("imports and types", () => {
    expect(folds("import std/time (Date)\nimport ./a (B)\n\ntype A = <\n  X\n  | Y\n>\ntype B = {\n  a: Int,\n}", "haus-schema")).toEqual(["0-1 imports", "3-5 region", "7-8 region"])
    expect(folds("type A = Int where {\n  a < b\n}\n", "haus-schema")).toEqual(["0-1 region"])
  })

  it("the outermost, up to the limit", () => {
    expect(folds("[\n[\n[\n1\n]\n]\n]", "haus", 2)).toEqual(["0-5 region", "1-4 region"])
  })
})
