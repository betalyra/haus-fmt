/**
 * Integers of rules are exact (spec/rules.md §6.5) where doubles are not: sums that leave ±2^53 and come back,
 * defaults beyond it, and arithmetic on the length of a text beyond the default limit, whose values leave the
 * intervals that the rule was loaded with, to any size.
 */
import { describe, expect, it } from "vitest"
import { checkOwn, loadRules } from "../src/rules/batch.js"

const load = (where: string) => {
  const r = loadRules(`type T = closed < T String >\n  by "test"\n  where T(s): ${where}\n  ok T("")\n  bad T("!")\n`)
  if (!r.ok) throw new Error(r.error.message)
  return r.rules
}
const holds = (where: string, s: string): boolean => checkOwn(load(where), "T", { _tag: "T", values: [s] }) === undefined

const M = 9007199254740991n // 2^53 − 1
const digits = (name: string, range = `0..${M}`) => `{${name}: digit*1..16 in ${range}}`

describe("rules: exact integers", () => {
  it("a sum that leaves ±2^53 and comes back", () => {
    const two = `s is ${digits("x")} "," ${digits("y")}`
    const s = `${M},${M - 1n}`
    expect(holds(`${two}, x + y - ${M} == ${M - 1n}`, s)).toBe(true)
    expect(holds(`${two}, x + y - ${M} == ${M - 2n}`, s)).toBe(false)
    expect(holds(`${two}, 0 - x - y + ${M} == -${M - 1n}`, s)).toBe(true)
    expect(holds(`${two}, x * 3 - y - ${M} - ${M} == 1`, s)).toBe(true)
    expect(holds(`${two}, (x + y) mod 2 == 1`, s)).toBe(true)
  })

  it("mod by a modulus near 2^53 stays exact in double arithmetic", () => {
    expect(holds(`len(s) mod ${M} == 2`, "ab")).toBe(true)
    expect(holds(`len(s) mod ${M} == 0`, "")).toBe(true)
    expect(holds(`(0 - len(s)) mod ${M} == ${M - 2n}`, "ab")).toBe(true)
    expect(holds(`s is ${digits("x")}, x mod ${M} == ${M - 1n}`, `${M - 1n}`)).toBe(true)
    expect(holds(`s is ${digits("x")}, x == ${M}`, `${M}`)).toBe(true)
    expect(holds(`s is ${digits("x")}, (0 - x) mod ${M} == 0`, `${M}`)).toBe(true)
  })

  it("a default beyond 2^53, alone and in arithmetic", () => {
    for (const d of [M, M + 1n, M + 2n, 2n ** 62n + 1n, 2n ** 63n - 1n, -M - 2n, -(2n ** 63n) + 1n]) {
      const c = `s is {x: digit in 0..9}?`
      const mod = ((d % 1000n) + 1000n) % 1000n
      expect(holds(`${c}, (x ?? ${d}) mod 1000 == ${mod}`, ""), String(d)).toBe(true)
      // A set's literals fit 64 bits (rules.md §6.5).
      const beside = [d - 1n, d + 1n].filter((n) => n < 2n ** 63n)
      expect(holds(`${c}, (x ?? ${d}) in {${beside.join(", ")}}`, ""), String(d)).toBe(false)
      expect(holds(`${c}, (x ?? ${d}) in ${d}..${d}`, ""), String(d)).toBe(true)
      expect(holds(`${c}, (x ?? ${d}) == 7`, "7"), String(d)).toBe(true)
    }
  })

  it("the length of a text beyond the default limit, whatever the size of the result", () => {
    const n = 16_777_217
    const s = "a".repeat(n)
    const max = 2n ** 63n - 1n
    const power = (k: number) => Array.from({ length: k }, () => ` * ${max}`).reduce((e, m) => `(${e}${m})`, `(len(s) div ${n})`)
    for (const [where, want] of [
      [`(len(s) * 536870911) mod 2 == 1`, true],
      [`(len(s) * 536870911) mod 2 == 0`, false],
      [`len(s) * 536870911 == ${BigInt(n) * 536870911n}`, true],
      [`${power(3)} > 0`, true],
      [`${power(60)} mod 1000 == ${max ** 60n % 1000n}`, true],
      [`-${power(3)} < -${max}`, true],
      [`(if len(s) > 5 then ${power(2)} else 0) mod 1000 == ${max ** 2n % 1000n}`, true],
      [`${power(2)} - ${power(2)} + len(s) == ${n}`, true],
      [`${power(2)} in {0, ${max}}`, false],
      [`${power(1)} in {0, ${max}}`, true],
      [`${power(2)} in 0..${max}`, false],
      [`len(s) mod 2 == 1`, true],
      [`len(s) <= ${n}, len(s) > 16777216`, true],
    ] as const) expect(holds(where, s), where).toBe(want)
  })
})

describe("rules: counts beyond 2^53", () => {
  it("cost more than any schema may, with a number in the message", () => {
    const big = `1${"0".repeat(400)}`
    for (const p of [`"a"*9007199254740993`, `""*9007199254740993..9007199254740994`, `"a"*${big}..${big}0`, `"a"*${big}..`, `(""*0)*${big}..${big}`]) {
      const r = loadRules(`type T = closed < T String >\n  by "test"\n  where T(s): s is ${p}\n  ok T("")\n  bad T("!")\n`)
      expect(r.ok, p).toBe(false)
      const e = (r as Extract<typeof r, { readonly ok: false }>).error
      expect(e.code, p).toBe("schema-too-large")
      expect(e.message, p).not.toMatch(/NaN|Infinity/)
    }
  })
  it("a count that counts down is invalid, however large its first end", () => {
    const big = `1${"0".repeat(400)}`
    for (const lo of ["4..3", "9007199254740993..9007199254740992", `${big}..3`, `${big}1..${big}0`]) {
      const r = loadRules(`type T = closed < T String >\n  by "test"\n  where T(s): s is "a"*${lo}\n  ok T("")\n  bad T("!")\n`)
      expect(!r.ok && r.error.code, lo).toBe("rule-invalid")
    }
  })
})
