/**
 * The rule language: wide character sets load and match in time near linear (rules.md §5.2, §9.6). A `chars`
 * definition is merged into runs where it is defined, so a set of 10,000 items and 300 definitions each naming the
 * one before (`c_i = c_(i−1) | "x"`, or `c_(i−1) | c_(i−1)`, which doubled the items at each step) load at once;
 * and a match finds the targets that read a character by an and of two rows of bits, whatever the text: thousands of
 * different atoms through `(c0 | … | c1023)*` (1024 sets of 14 runs, about a million edges; the fuzz family
 * `wide-sets`).
 */
import { describe, expect, it } from "vitest"
import { checkOwn, loadRules } from "../src/rules/batch.js"

/** Every other code point of CJK extension B: each item a run of its own. */
const extB = (i: number) => String.fromCodePoint(0x20000 + i)
const ev = (i: number) => extB(2 * i)
const items = (n: number, at: (i: number) => string) => Array.from({ length: n }, (_, i) => `"${at(i)}"`).join(" | ")
const file = (defs: readonly string[], pattern: string) =>
  `${defs.join("\n\n")}\n\ntype T = closed < T String >\n  by "test"\n  where T(s):\n    s is ${pattern} otherwise "m"\n  ok T("")\n  bad T("!")\n`

const load = (text: string) => {
  const r = loadRules(text)
  if (!r.ok) throw new Error(`${r.error.code}: ${r.error.message}`)
  return r.rules
}
const check = (rules: ReturnType<typeof load>, s: string) => checkOwn(rules, "T", { _tag: "T", values: [s] })

describe("rules: wide character sets", () => {
  it("a set of 1,500 runs and a chain of 300 unions load and match quickly; past the budget it is refused", () => {
    const chain = Array.from({ length: 300 }, (_, i) => `chars c${i} = ${i === 0 ? "b" : `c${i - 1}`} | "${String.fromCodePoint(0x4e00 + i)}"`)
    const text = file([`chars b = ${items(1_500, ev)}`, ...chain], "c299*")
    const start = performance.now()
    const rules = load(text)
    const long = Array.from({ length: 15_000 }, (_, i) => ev((i * 7919) % 1_500)).join("")
    expect(check(rules, long)).toBeUndefined()
    expect(check(rules, `${long}${String.fromCodePoint(0x4e00 + 299)}`)).toBeUndefined()
    expect(check(rules, `${long}${extB(1)}`)).toBe("m")
    expect(check(rules, String.fromCodePoint(0x4e00 + 300))).toBe("m")
    expect(performance.now() - start).toBeLessThan(2000)

    // 64 positions of 4,097 runs each: 64 × (64 + 64 × 4,097) pairs.
    const over = loadRules(file([`chars b = ${items(4_097, ev)}`], "b*64"))
    expect(over.ok).toBe(false)
    if (!over.ok) expect(over.error.code).toBe("schema-too-large")
  })

  it("a chain of 60 definitions each the union of the one before with itself loads at once", () => {
    const chain = Array.from({ length: 60 }, (_, i) => `chars c${i + 1} = c${i} | c${i}`)
    const start = performance.now()
    const rules = load(file([`chars c0 = "a" | "c"`, ...chain], "c60*"))
    expect(check(rules, "acca")).toBeUndefined()
    expect(check(rules, "ab")).toBe("m")
    expect(performance.now() - start).toBeLessThan(1000)
  })

  it("1024 crossed sets of 14 runs under a star match texts of thousands of different characters quickly", () => {
    // Set i holds i + 2048 j for j < 14: about 1024 × 28 atoms, and 1025 states with the same 1024 targets.
    const at = (i: number, j: number) => extB(i + 2048 * j)
    const defs = Array.from({ length: 1024 }, (_, i) => `chars c${i} = ${Array.from({ length: 14 }, (_, j) => `"${at(i, j)}"`).join(" | ")}`)
    const start = performance.now()
    const rules = load(file(defs, `(${Array.from({ length: 1024 }, (_, i) => `c${i}`).join(" | ")})*`))
    const long = (k: number) => Array.from({ length: k }, (_, i) => at((i * 7) % 1024, i % 14)).join("")
    expect(check(rules, long(5000))).toBeUndefined()
    expect(check(rules, `${long(10)}${extB(1024)}`)).toBe("m")
    expect(performance.now() - start).toBeLessThan(3000)
  })
})
