/**
 * The rule language: a function chain that doubles at each step (`fn f_i(x) = f_(i−1)(x) + f_(i−1)(x)`, `f_i(0)`
 * has 2^i − 1 nodes) is counted, never inlined as a tree (rules.md §7.4): in a capture range's end and in a
 * condition, `f60` is `rule-too-large` at once, in the batch format and in a schema file. `f12(0)` as a range end
 * (4095 nodes, 4096 with the lower end) loads and is evaluated.
 */
import { describe, expect, it } from "vitest"
import { compileSchemaFile, HausSchemaFileError } from "../src/index.js"
import { loadRules } from "../src/rules/batch.js"

const chain = (n: number) => ["fn f1(x) = x", ...Array.from({ length: n - 1 }, (_, i) => `fn f${i + 2}(x) = f${i + 1}(x) + f${i + 1}(x)`)].join("\n")
const file = (n: number, cond: string) =>
  `${chain(n)}\ntype T = closed < T String >\n  by "test"\n  where T(s): ${cond}\n  ok  T("0")\n  bad T("a")\n`

const batchCode = (text: string) => {
  const r = loadRules(text)
  return r.ok ? "ok" : r.error.code
}
const schemaCode = (text: string) => {
  try {
    compileSchemaFile(text)
    return "ok"
  } catch (e) {
    if (e instanceof HausSchemaFileError) return e.code
    throw e
  }
}

describe("rules: a doubling function chain", () => {
  const cases: readonly (readonly [string, string, string])[] = [
    ["f60(0) in a capture range's end", file(60, "s is {d: digit in 0..f60(0)}"), "rule-too-large"],
    ["f60(0) in a capture range's lower end", file(60, "s is {d: digit in f60(0)..9}"), "rule-too-large"],
    ["f60(len(s)) in a condition", file(60, "f60(len(s)) == 1"), "rule-too-large"],
    ["f13(0) in a capture range's end: 8192 nodes", file(13, "s is {d: digit in 0..f13(0)}"), "rule-too-large"],
    ["f12(0) in a capture range's end: 4096 nodes", file(12, "s is {d: digit in 0..f12(0)}"), "ok"],
  ]
  it.each(cases)("%s", (_, text, code) => {
    const start = performance.now()
    expect(batchCode(text)).toBe(code)
    expect(schemaCode(text)).toBe(code)
    expect(performance.now() - start).toBeLessThan(2000)
  })
})
