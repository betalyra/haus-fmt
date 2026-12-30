/**
 * The load cost of a schema (spec §14, rules.md §7.2, §7.3, §9.6): 32 for each entry and P × (P + R) for each use of
 * a pattern, one budget of 2^24 shared by every file a compile loads, packages included, the standard modules not;
 * and anything within it loads quickly. The compile report (test-suite/rules/formats.md, Appendix B) says what a schema costs.
 */
import { describe, expect, it } from "vitest"
import { HausSchemaFileError, parseSchemaFile, type ModuleResolver } from "../src/index.js"
import { compileReport } from "../src/schema-file.js"

const BUDGET = 2 ** 24 / 32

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
/** A schema of `entries` entries: a record of n fields is 1 + 2n, and a name 1. */
const costing = (name: string, entries: number): string =>
  `type ${name} = { ${Array.from({ length: Math.floor((entries - 1) / 2) }, (_, i) => `f${i}: Int`).join(", ")} }\n${entries % 2 === 0 ? `type ${name}2 = Int\n` : ""}`
const costOf = (text: string, resolver?: ModuleResolver) => /^cost .*$/m.exec(compileReport(parseSchemaFile(text, resolver === undefined ? {} : { resolver })))![0]

describe("the load cost of a schema (spec §14)", () => {
  it("counts type nodes, members after spreads, and instances", () => {
    expect(costOf("type P = { x: Int, y: Int }")).toBe("cost 160 5 0")
    expect(costOf("type P = { x: Int, y: Int }\ntype Q = { ...P }")).toBe("cost 256 8 0")
    // The definition once by itself, and once for its instance: `G Int` twice is one.
    expect(costOf("type G a = { x: a }\ntype R = { p: G Int, q: G Int }")).toBe(`cost ${32 * (3 + 3 + 7)} 13 0`)
    expect(costOf("type G a = { x: a }\ntype H b = { y: G b }")).toBe(`cost ${32 * (3 + 4)} 7 0`)
    // An inline record is the same argument only at the same place.
    expect(costOf("type G a = { x: a }\ntype R = { p: G { z: Int }, q: G { z: Int } }")).toBe(`cost ${32 * (3 + 2 * 3 + 11)} 20 0`)
  })
  it("the report of std/uuid's schema, as test-suite/rules/formats.md, Appendix B has it", async () => {
    const { STD_UUID_SCHEMA } = await import("../src/official-texts.js")
    expect(compileReport(parseSchemaFile(STD_UUID_SCHEMA))).toBe("argument ./schema#Uuid Uuid $[0] 2\ncost 5408 52 3744\ntype ./schema#Uuid 3 1\nuse ./schema#Uuid 0 46 36 68 1")
  })
  it("is one budget for every file of a schema", () => {
    // As `costing`, in a short text: a record of 1000 fields, 2001 entries, and its spreads, 1001 each.
    const spread = (name: string, entries: number): string => {
      const n = Math.floor((entries - 2001) / 1001) - 1
      return costing(`${name}P`, 2001) + Array.from({ length: n }, (_, i) => `type ${name}S${i} = { ...${name}P }\n`).join("") + costing(name, entries - 2001 - 1001 * n)
    }
    const two = (a: number, b: number) => codeOf(() => parseSchemaFile(`import ./b (B)\n${spread("A", a)}`, { resolver: files({ b: spread("B", b) }) }))
    expect(two(BUDGET / 2, BUDGET / 2)).toBeUndefined()
    expect(two(BUDGET / 2, BUDGET / 2 + 1)).toBe("schema-too-large")
  })
  it("the standard modules don't count", () => {
    expect(costOf("import std/time (Date)\nimport std/uuid (Uuid)\ntype R = { a: Date, b: Uuid }")).toBe("cost 160 5 0")
  })
  it("what doubles at each step is refused at once, by its number", () => {
    const spreads = (n: number) => `type R0 = { f0: Int }\n${Array.from({ length: n }, (_, i) => `type R${i + 1} = { ...R${i}, f${i + 1}: Int }\n`).join("")}`
    expect(codeOf(() => parseSchemaFile(spreads(1020)))).toBeUndefined()
    expect(codeOf(() => parseSchemaFile(spreads(1021)))).toBe("schema-too-large")
    const pairs = Array.from({ length: 2000 }, (_, i) => `type G${i + 1} a = { p: G${i} a, q: G${i} a }\n`).join("")
    expect(codeOf(() => parseSchemaFile(`type G0 a = { x: a }\n${pairs}type R = G2000 Int`))).toBeUndefined()
    const patterns = Array.from({ length: 2000 }, (_, i) => `pattern p${i + 1} = p${i} p${i}\n`).join("")
    expect(codeOf(() => parseSchemaFile(`pattern p0 = {c: "a"} where len(c) == 1\n${patterns}`))).toBe("schema-too-large")
  })
})

describe("the messages of a schema that costs too much", () => {
  const reasonOf = (text: string): string => {
    try {
      parseSchemaFile(text)
    } catch (e) {
      if (e instanceof HausSchemaFileError) return e.reason
      throw e
    }
    throw new Error("it loads")
  }
  const rule = (cond: string, before = "") => `${before}type T = closed < T String >\n  by "t"\n  where T(a): ${cond}\n  ok T("a")\n  bad T("")`
  const tagRule = (pattern: string) => `chars c = "A" | "B"\ntype T = < A | B >\n  by "t"\n  where tag is ${pattern}\n  ok A\n  bad B`

  it("name the clause, the operations and the limit (rules.md §7.4)", () => {
    expect(reasonOf(rule(`len(a)${" + 1".repeat(110)} > 0`))).toBe("the clause of T takes 112 operations for one value, at most 96 (rules.md §7.4)")
    const captures = Array.from({ length: 39 }, (_, i) => `{c${i}: "A"}`).join(" ")
    expect(reasonOf(tagRule(captures))).toBe("the tag clause of T takes 40 operations for one value, at most 32 (rules.md §7.4)")
  })
  it("name the clause, the steps and the limit (rules.md §7.5)", () => {
    expect(reasonOf(rule('a is c* "a" c*31', 'chars c = "a" | "b"\n'))).toBe("the clause of T takes 66 steps for each character of an argument, at most 64 (rules.md §7.5)")
    expect(reasonOf(tagRule('c* "A" c*31'))).toBe("the tag clause of T takes 66 steps for each character of the tag, at most 64 (rules.md §7.5)")
    const reads = (n: number) => Array.from({ length: n }, () => 's is "a"').join(", ")
    const nested = `type O = closed < O I >\n  by "o"\n  where O(I(s)): ${reads(17)}\n  ok O(I("a"))\n  bad O(I("b"))
type I = closed < I String >\n  by "i"\n  where I(s): ${reads(16)}\n  ok I("a")\n  bad I("b")`
    expect(reasonOf(nested)).toBe("the clause of O and those of the types inside take 66 steps for each character of an argument, at most 64 (rules.md §7.5)")
  })
  it("name the definition over the budget, and the dearest before it (spec §14)", () => {
    expect(reasonOf("pattern p = digit*2889")).toBe("the schema costs too much to load: 16,785,122 with p, at most 16,777,216 (spec §14)")
    const spreads = `type R0 = { f0: Int }\n${Array.from({ length: 1021 }, (_, i) => `type R${i + 1} = { ...R${i}, f${i + 1}: Int }\n`).join("")}`
    expect(reasonOf(spreads)).toBe("the schema costs too much to load: 16,793,504 with R1021, at most 16,777,216 (spec §14). The dearest so far: R1020 (32,736), R1019 (32,704), R1018 (32,672)")
  })
  it("name a type once, its rule and its instances added, cut a long name, and give equal ones in the order they are loaded", () => {
    const patterns = (small: string) => `type G a = { x: a }
type T = closed < T String (G Int) (G String) >
  by "t"
  where T(s, _, _): s is digit*1000
  ok T("1", { x: 1 }, { x: "" })
  bad T("", { x: 1 }, { x: "" })
pattern ${"q".repeat(60)} = digit*2000
${small}pattern z = digit*2000`
    const dearest = `The dearest so far: ${"q".repeat(39)}… (8,064,032), T (2,032,288)`
    expect(reasonOf(patterns(""))).toBe(`the schema costs too much to load: 18,160,640 with z, at most 16,777,216 (spec §14). ${dearest}, G (288)`)
    expect(reasonOf(patterns("pattern a = digit*10\npattern b = digit*10\n"))).toBe(`the schema costs too much to load: 18,161,744 with z, at most 16,777,216 (spec §14). ${dearest}, a (552)`)
  })
  it("give a count beyond what a number is exactly as the most that one is", () => {
    expect(reasonOf(`pattern p = ${"(".repeat(100)}"a"${"*255)".repeat(100)}`)).toBe("the schema costs too much to load: 9,007,199,254,740,991 with p, at most 16,777,216 (spec §14)")
  })
})

/**
 * The rules' texts are kept once, and a pattern's conditions are compiled for a use only once they are paid: many
 * types that use one pattern of many conditions, each with the longest message.
 */
describe("many uses of one pattern with many conditions", () => {
  const message = (i: number) => String(i).padStart(512, "m")
  const schema = (types: number, conditions: readonly string[]) =>
    `pattern p = {x: "a"*} where ${conditions.map((c, i) => `${c} otherwise "${message(i)}"`).join(", ")}\n${Array.from({ length: types }, (_, i) => `type T${i} = closed < T${i} String > by "b" where T${i}(s): s is p ok T${i}("a") bad T${i}("b")\n`).join("")}`
  const within = (f: () => unknown, ms: number): string | undefined => {
    const start = process.cpuUsage()
    const code = codeOf(f)
    const used = process.cpuUsage(start)
    expect((used.user + used.system) / 1000).toBeLessThan(ms)
    return code
  }
  it("1,024 types and 1,024 conditions are over the budget, refused in a fraction of a second", () => {
    const text = schema(1024, Array.from({ length: 1024 }, () => "len(x) >= 0"))
    expect(within(() => parseSchemaFile(text), 3000)).toBe("schema-too-large")
  })
  it("the most uses of the most conditions that a value may take load in a few seconds", () => {
    const text = schema(2000, Array.from({ length: 59 }, (_, i) => `len(x) >= -${i + 1}`))
    expect(within(() => parseSchemaFile(text), 6000)).toBeUndefined()
  })
  it("a condition written twice is one operation", () => {
    const file = parseSchemaFile(schema(1, Array.from({ length: 1024 }, () => "len(x) >= 0")))
    // `is`, the capture, whether the pattern took part, `len` and the comparison.
    expect(compileReport(file)).toContain("type ./schema#T0 3 5")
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
  const empties = Array.from({ length: 4000 }, () => `""`).join(" ")
  const lean = Array.from({ length: 31 }, (_, i) => `({c${i + 1}: ""} | "")`).join(" ")
  const cases: readonly (readonly [string, string, string | undefined])[] = [
    ["grid(190): 190 positions stay live", grid(190), "rule-too-large"],
    ["grid(190), ambiguous two levels down", grid(190, ` "!" ("z" | "z")`), "rule-invalid"],
    ["tries(7, 128): 128 positions stay live", tries(7, 128, 1), "rule-too-large"],
    ["tries(3, 12) x 100", tries(3, 12, 100), undefined],
    ["nested stars x 7", uses(7, nested), undefined],
    ["4,000 \"\" after 1024 last positions x 7", uses(7, `${alternatives(1024)} ${empties}`), undefined],
    ["4,000 \"\" before 1024 first positions x 7", uses(7, `${empties} ${alternatives(1024)}`), undefined],
    ["7 uses without positions, of 65,536 nodes", `pattern e = (""*255)*255 ""*253\n\n${uses(6, "e")}`, undefined],
    ["the most positions", ruled("T", "digit*2880"), undefined],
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
