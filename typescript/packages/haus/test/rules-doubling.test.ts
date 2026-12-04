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

/**
 * The chain that made a check once per combination of argument kinds exponential (rules.md §6.4,
 * test-suite clean-rooms.batch [36]): `fn f_i(a1, …, ap) = f_(i−1)(a2, a1, a3, …, ap) and f_(i−1)(a2, …, ap, a1)`,
 * a transposition and a rotation, which reach every order of the arguments. A function's parameters take the
 * kinds of its first call, so with arguments of several kinds the first reordered call is `rule-invalid`, and
 * with one kind each body is checked once and the size step rejects the doubling.
 */
const reorder = (p: number, n: number, first: string, join: string) => {
  const ps = Array.from({ length: p }, (_, i) => `a${i + 1}`)
  const swap = [ps[1], ps[0], ...ps.slice(2)].join(", ")
  const rot = [...ps.slice(1), ps[0]].join(", ")
  const fns = Array.from({ length: n - 1 }, (_, i) => `fn f${i + 2}(${ps.join(", ")}) = f${i + 1}(${swap}) ${join} f${i + 1}(${rot})`)
  return [`fn f1(${ps.join(", ")}) = ${first}`, ...fns].join("\n")
}
const reorderFile = (defs: string, where: string) =>
  `${defs}\ntype T = closed < T String Float64 >\n  by "test"\n  where T(s, x): ${where}\n  ok  T("0", 1.0)\n  bad T("a", 1.0)\n`
const args = (p: number, kinds: readonly string[]) => Array.from({ length: p }, (_, i) => kinds[i % kinds.length]).join(", ")

describe("rules: a chain of functions reordering arguments of different kinds", () => {
  const cases: readonly (readonly [string, string, string])[] = [
    ["three kinds, 9 parameters, 40 functions (clean-rooms [36])", reorderFile(reorder(9, 40, "1 > 0", "and"), `f40(${args(9, ["s", "len(s)", "x"])})`), "rule-invalid"],
    ["three kinds, 12 parameters, 40 functions", reorderFile(reorder(12, 40, "1 > 0", "and"), `f40(${args(12, ["s", "len(s)", "x"])})`), "rule-invalid"],
    ["one kind: each body once, then the size step", reorderFile(reorder(9, 40, "1 > 0", "and"), `f40(${args(9, ["len(s)"])})`), "rule-too-large"],
    ["one kind, 5 functions: loads", reorderFile(reorder(9, 5, "1 > 0", "and"), `f5(${args(9, ["len(s)"])})`), "ok"],
    ["two kinds in a capture range's end", reorderFile(reorder(9, 40, "1", "+"), `s is {d: digit in 0..f40(${args(9, ['"a"', "1"])})}`), "rule-invalid"],
    ["one kind in a capture range's end", reorderFile(reorder(9, 40, "1", "+"), `s is {d: digit in 0..f40(${args(9, ["1"])})}`), "rule-too-large"],
  ]
  it.each(cases)("%s", (_, text, code) => {
    const start = performance.now()
    expect(batchCode(text)).toBe(code)
    expect(schemaCode(text)).toBe(code)
    expect(performance.now() - start).toBeLessThan(1000)
  })
})
