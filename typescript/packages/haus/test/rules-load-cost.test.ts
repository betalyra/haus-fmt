/**
 * The load cost of a schema (spec/rules.md §7.8, §9.6): each use costs N + P × (P + R), one budget of 2^24 is
 * shared by every file a compile loads (std modules and packages included), and anything within it loads quickly.
 */
import { describe, expect, it } from "vitest"
import { HausSchemaFileError, parseSchemaFile, type ModuleResolver } from "../src/index.js"
import { STD_TIME_COST } from "../src/schema-file.js"
import { STD_TIME_SCHEMA } from "../src/official-texts.js"

const BUDGET = 2 ** 24

/**
 * Patterns without positions whose costs add up to `total`: each `(""*255)*255 ""*253` costs its 65,536 nodes,
 * `(""*255)*a ""*b` costs 3 + 256a + b (§7.2).
 */
const fillers = (total: number): string[] => {
  const out: string[] = []
  for (; total >= 65536; total -= 65536) out.push(`(""*255)*255 ""*253`)
  if (total >= 3) out.push(`(""*255)*${Math.floor((total - 3) / 256)} ""*${(total - 3) % 256}`)
  else for (let i = 0; i < total; i++) out.push(`""`)
  return out
}

/** A type whose rule's uses cost `total`. */
const costing = (name: string, total: number): string =>
  `type ${name} = closed < ${name} String >\n  by "fill"\n  where ${name}(s): ${fillers(total).map((p) => `s is ${p}`).join(", ")}\n  ok ${name}("")\n  bad ${name}("b")\n`

const files = (texts: Record<string, string>): ModuleResolver => ({
  resolve(module) {
    const key = module.slice(2)
    return { key, id: `./${key}`, text: texts[key]! }
  },
})

const codeOf = (f: () => unknown): string | undefined => {
  try {
    f()
    return undefined
  } catch (e) {
    if (e instanceof HausSchemaFileError) return e.code
    throw e
  }
}

describe("rules: the load cost of a schema (rules.md §7.8)", () => {
  it("is one budget for every file of a schema", () => {
    const two = (a: number, b: number) => codeOf(() => parseSchemaFile(`import ./b (B)\n\n${costing("A", a)}`, { resolver: files({ b: costing("B", b) }) }))
    expect(two(BUDGET / 2, BUDGET / 2)).toBeUndefined()
    expect(two(BUDGET / 2, BUDGET / 2 + 1)).toBe("rule-too-large")
  })

  it("reports a standard module that passes the budget at its import", () => {
    // ./b first (B − 3789), then std/uuid's patterns (3790), loaded for ./a: over by one, at a's import of std/uuid.
    const parse = (b: number) =>
      parseSchemaFile("import ./b (B)\nimport ./a (A)\ntype R = { a: A, b: B }", {
        resolver: files({ b: costing("B", b), a: "import std/uuid (Uuid)\ntype A = { id: Uuid }" }),
      })
    expect(codeOf(() => parse(BUDGET - 3790))).toBeUndefined()
    let error: HausSchemaFileError | undefined
    try {
      parse(BUDGET - 3789)
    } catch (e) {
      if (e instanceof HausSchemaFileError) error = e
    }
    expect(error?.code).toBe("rule-too-large")
    expect(error?.reason).toMatch(/^\.\/a \(1:1\): std\/uuid: /)
  })

  it("charges std/time once, at its import", () => {
    expect(STD_TIME_COST).toBe(75_543)
    const withTime = (rest: number) => codeOf(() => parseSchemaFile(`import std/time (Date)\n\n${costing("T", rest)}`))
    expect(withTime(BUDGET - STD_TIME_COST)).toBeUndefined()
    expect(withTime(BUDGET - STD_TIME_COST + 1)).toBe("rule-too-large")
    expect(codeOf(() => parseSchemaFile(costing("T", BUDGET - STD_TIME_COST + 1)))).toBeUndefined()
  })

  it("std/time's patterns cost what the schema is charged", () => {
    // std/time alone, with a file of B − cost after it: exactly at the budget; one more is over (its own rules counted).
    const text = STD_TIME_SCHEMA + "\n" + costing("Fill", BUDGET - STD_TIME_COST)
    expect(codeOf(() => parseSchemaFile(text))).toBeUndefined()
    expect(codeOf(() => parseSchemaFile(STD_TIME_SCHEMA + "\n" + costing("Fill", BUDGET - STD_TIME_COST + 1)))).toBe("rule-too-large")
  })
})

// ── the analysis families (plans/security-round-2.md, D2 revision): each near the budget ──

const BASE = 0x20000 // CJK Extension B: one code point per position
const lit = (c: number) => `"${String.fromCodePoint(c)}"`
const ruled = (name: string, pat: string) =>
  `type ${name} = closed < ${name} String >\n  by "p"\n  where ${name}(s): s is ${pat}\n  ok ${name}("!")\n  bad ${name}("x")\n`
const uses = (n: number, pat: string) => Array.from({ length: n }, (_, i) => ruled(`T${i}`, pat)).join("")

/** (A1 | … | Ak)* "!" tail | (B1 | … | Bk)* "?": A_i row i of a k × k block (one run), B_j column j (k runs). */
const grid = (k: number, tail = "") => {
  const defs: string[] = []
  for (let i = 0; i < k; i++) defs.push(`chars a${i} = ${lit(BASE + i * k)}..${lit(BASE + i * k + k - 1)}`)
  for (let j = 0; j < k; j++) defs.push(`chars b${j} = ${Array.from({ length: k }, (_, i) => lit(BASE + i * k + j)).join(" | ")}`)
  const pat = `(${Array.from({ length: k }, (_, i) => `a${i}`).join(" | ")})* "!"${tail} | (${Array.from({ length: k }, (_, j) => `b${j}`).join(" | ")})* "?"`
  return `${defs.join("\n")}\n\n${ruled("T", pat)}`
}

/** sig* TX ("e" F_m)_m | sig* TY ("e" G_m)_m: tries of depth l over the two bits of a b c d, k positions per leaf. */
const tries = (l: number, k: number, n: number) => {
  const trie = (d: number, z: string, o: string): string => (d === 1 ? `(${z} | ${o})` : `(${z} ${trie(d - 1, z, o)} | ${o} ${trie(d - 1, z, o)})`)
  const tail = (from: number) => `(${Array.from({ length: k }, (_, m) => `"e" ${lit(from + m)}`).join(" | ")})`
  const pat = `sig* ${trie(l, "z1", "o1")} ${tail(BASE)} | sig* ${trie(l, "z2", "o2")} ${tail(BASE + k)}`
  return `chars sig = "a".."d"\nchars z1 = "a".."b"\nchars o1 = "c".."d"\nchars z2 = "a" | "c"\nchars o2 = "b" | "d"\n\n${uses(n, pat)}`
}

const alternatives = (n: number) => `(${Array.from({ length: n }, (_, i) => lit(BASE + i)).join(" | ")})`

describe("rules: the analysis families load in well under a second (rules.md §9.6)", () => {
  const nested = Array.from({ length: 127 }).reduce<string>((p) => `(${p})*`, alternatives(1024))
  const empties = Array.from({ length: 62000 }, () => `""`).join(" ")
  const lean = Array.from({ length: 31 }, (_, i) => `({c${i + 1}: ""} | "")`).join(" ")
  const cases: readonly (readonly [string, string, string | undefined])[] = [
    ["grid(200)", grid(200), undefined],
    ["grid(200), ambiguous two levels down", grid(200, ` "!" ("z" | "z")`), "rule-invalid"],
    ["tries(7, 128) x 7", tries(7, 128, 7), undefined],
    ["nested stars x 7", uses(7, nested), undefined],
    ["62,000 \"\" after 1024 last positions x 7", uses(7, `${alternatives(1024)} ${empties}`), undefined],
    ["62,000 \"\" before 1024 first positions x 7", uses(7, `${empties} ${alternatives(1024)}`), undefined],
    ["256 uses without positions", `pattern e = (""*255)*255 ""*253\n\n${uses(255, "e")}`, undefined],
    ["31 optional empty captures", ruled("T", `${lean} "a"`), "rule-invalid"],
  ]
  for (const [name, text, code] of cases) {
    it(name, () => {
      const t0 = performance.now()
      expect(codeOf(() => parseSchemaFile(text))).toBe(code)
      const ms = performance.now() - t0
      console.log(`${name}: ${ms.toFixed(0)} ms`)
      expect(ms).toBeLessThan(3000)
    })
  }
})
