/**
 * A PARTIAL reference for the differential rule fuzz: the naive derivation
 * semantics of round 2, in the batch format of draft v3. It doesn't parse
 * rules files; it reads the meaning the generator wrote beside a file in its
 * scope (DIR/k.ref.json: character sets as ranges, named patterns inlined, one `is`
 * per type and simple conditions on its captures) and prints `k skip` for
 * any other file.
 *
 *   node fuzz/src/rule-ref.ts DIR N
 *
 * What it judges, independently of the prototype:
 * - the load verdict on ambiguity: a pattern is ambiguous when some text has
 *   two derivations with different events (positions read, capture tags
 *   crossed), searched over every text up to a few characters, one character
 *   per atom of the pattern's character sets. It can miss an ambiguity whose
 *   shortest witness is longer: `load ok` from it means "none found";
 * - for each case: length first, acceptance, the captures (through the
 *   ranges and conditions that read them), the message.
 * A case whose derivations exceed a budget is `k i skip`, and so is a case
 * of a tag clause (`@TYPE`), which it doesn't judge.
 */
import { existsSync, readFileSync } from "node:fs"
import { join } from "node:path"
import type { RCond, RefFile, RefType, RP } from "./rule-gen.ts"

type Range = readonly [number, number]
/** A pattern with counts expanded (n copies, then m − n nested options) and each character position numbered. */
type Node =
  | { readonly k: "leaf"; readonly id: number; readonly ranges: readonly Range[] }
  | { readonly k: "seq" | "alt"; readonly items: readonly Node[] }
  | { readonly k: "opt" | "star"; readonly p: Node }
  | { readonly k: "cap"; readonly name: string; readonly p: Node }

function expand(p: RP, ids: { n: number }): Node {
  switch (p.k) {
    case "chars": return { k: "leaf", id: ids.n++, ranges: p.ranges }
    case "lit": return { k: "seq", items: [...p.s].map((c) => ({ k: "leaf" as const, id: ids.n++, ranges: [[c.codePointAt(0)!, c.codePointAt(0)!] as const] })) }
    case "seq": case "alt": return { k: p.k, items: p.items.map((q) => expand(q, ids)) }
    case "opt": return { k: "opt", p: expand(p.p, ids) }
    case "cap": return { k: "cap", name: p.name, p: expand(p.p, ids) }
    case "rep": {
      const copies = Array.from({ length: p.min }, () => expand(p.p, ids))
      if (p.max === null) return { k: "seq", items: [...copies, { k: "star", p: expand(p.p, ids) }] }
      const nest = (k: number): Node => (k === 0 ? { k: "seq", items: [] } : { k: "opt", p: { k: "seq", items: [expand(p.p, ids), nest(k - 1)] } })
      return { k: "seq", items: [...copies, nest(p.max - p.min)] }
    }
  }
}

class Budget extends Error {}
/** More length for the ambiguity search (the harness re-checks unconfirmed rejections with it). */
const DEPTH_BONUS = Number(process.env.RULE_REF_DEPTH ?? 0)
type Reading = readonly [end: number, events: readonly string[]]

/** Every derivation of `p` from index `i` of the code points `s`. An iteration of a star reads something. */
function derive(p: Node, s: readonly number[], i: number, budget: { n: number }): Reading[] {
  if (--budget.n < 0) throw new Budget()
  switch (p.k) {
    case "leaf": {
      const c = s[i]
      return c !== undefined && p.ranges.some(([a, b]) => c >= a && c <= b) ? [[i + 1, [`p${p.id}`]]] : []
    }
    case "seq": return p.items.reduce<Reading[]>((acc, q) => acc.flatMap(([j, ev]) => derive(q, s, j, budget).map(([k, ev2]) => [k, [...ev, ...ev2]] as const)), [[i, []]])
    case "alt": return p.items.flatMap((q) => derive(q, s, i, budget))
    case "opt": return [[i, []], ...derive(p.p, s, i, budget)]
    case "cap": return derive(p.p, s, i, budget).map(([j, ev]) => [j, [`o:${p.name}`, ...ev, `c:${p.name}`]])
    case "star": return [[i, []], ...derive(p.p, s, i, budget).filter(([j]) => j > i).flatMap(([j, ev]) => derive(p, s, j, budget).map(([k, ev2]) => [k, [...ev, ...ev2]] as const))]
  }
}

/** The distinct readings of the whole of `s`, as event lists. */
function readings(p: Node, s: readonly number[], budget: { n: number }): (readonly string[])[] {
  const streams = new Map<string, readonly string[]>()
  for (const [j, ev] of derive(p, s, 0, budget)) if (j === s.length) streams.set(ev.join(" "), ev)
  return [...streams.values()]
}

const leaves = (p: Node): Range[] =>
  p.k === "leaf" ? [...p.ranges] : "items" in p ? p.items.flatMap(leaves) : leaves(p.p)

/** One character per atom of the pattern's character sets: enough to find every ambiguity up to a length. */
function alphabet(p: Node): number[] {
  const rs = leaves(p)
  const bounds = [...new Set(rs.flatMap(([a, b]) => [a, b + 1]))].sort((a, b) => a - b)
  return bounds.slice(0, -1).filter((lo) => rs.some(([a, b]) => lo >= a && lo <= b))
}

/** Whether some text up to the length the alphabet allows has two readings; undefined when the search is too large. */
function ambiguous(p: Node): boolean | undefined {
  const sigma = alphabet(p)
  const depth = (sigma.length <= 4 ? 4 : sigma.length <= 6 ? 3 : sigma.length <= 12 ? 2 : 1) + DEPTH_BONUS
  const budget = { n: 2_000_000 }
  try {
    const texts: number[][] = [[]]
    for (let k = 0; k < texts.length; k++) {
      const s = texts[k]!
      if (readings(p, s, budget).length > 1) return true
      if (s.length < depth) for (const c of sigma) texts.push([...s, c])
    }
    return false
  } catch (e) {
    if (e instanceof Budget) return undefined
    throw e
  }
}

function longest(p: RP): number {
  switch (p.k) {
    case "chars": return 1
    case "lit": return [...p.s].length
    case "seq": return p.items.reduce((n, q) => n + longest(q), 0)
    case "alt": return p.items.reduce((n, q) => Math.max(n, longest(q)), 0)
    case "opt": case "cap": return longest(p.p)
    case "rep": return p.max === null ? (longest(p.p) === 0 ? 0 : Infinity) : p.max === 0 ? 0 : longest(p.p) * p.max
  }
}

const ranges = (p: RP): { readonly name: string; readonly range: readonly [string, string] }[] =>
  p.k === "cap" ? [...ranges(p.p), ...(p.range ? [{ name: p.name, range: p.range }] : [])]
  : p.k === "seq" || p.k === "alt" ? p.items.flatMap(ranges)
  : p.k === "opt" || p.k === "rep" ? ranges(p.p) : []

const CMP: Record<string, (a: bigint, b: bigint) => boolean> = {
  "==": (a, b) => a === b, "!=": (a, b) => a !== b, "<": (a, b) => a < b, "<=": (a, b) => a <= b, ">": (a, b) => a > b, ">=": (a, b) => a >= b,
}

function holds(c: RCond, caps: ReadonlyMap<string, string>): boolean {
  switch (c.k) {
    case "has": return caps.has(c.x)
    case "len": return CMP[c.op]!(BigInt([...caps.get(c.x)!].length), BigInt(c.n))
    case "text": {
      const v = caps.get(c.x) ?? ""
      return c.op === "==" ? v === c.s : v !== c.s
    }
    case "int": return CMP[c.op]!(caps.has(c.x) ? BigInt(caps.get(c.x)!) : BigInt(c.dflt!), BigInt(c.n))
    case "not": return !holds(c.a, caps)
    case "and": return holds(c.a, caps) && holds(c.b, caps)
    case "or": return holds(c.a, caps) || holds(c.b, caps)
  }
}

/** The verdict on one string: `ok`, the message, or undefined when the derivations exceed the budget. */
function check(t: RefType, p: Node, s: string): string | undefined | "ok" {
  const cps = [...s].map((c) => c.codePointAt(0)!)
  // Length first: the longest text, or `len(c) <= n` (a whole condition) on a capture `s is {c: …}` spanning the text.
  const top = t.is.k === "cap" ? t.is.name : undefined
  const declared = t.conds.flatMap(({ c }) => (c.k === "len" && c.op === "<=" && c.x === top ? [c.n] : []))
  const bound = Math.min(longest(t.is), ...declared)
  if (cps.length > bound) return `longer than ${bound} characters`
  let rs: (readonly string[])[]
  try {
    rs = readings(p, cps, { n: 200_000 })
  } catch (e) {
    if (e instanceof Budget) return undefined
    throw e
  }
  if (rs.length === 0) return t.isMsg ?? "does not match"
  const caps = new Map<string, string>()
  const open = new Map<string, number>()
  let at = 0
  for (const e of rs[0]!) {
    if (e.startsWith("p")) at++
    else if (e.startsWith("o:")) open.set(e.slice(2), at)
    else caps.set(e.slice(2), String.fromCodePoint(...cps.slice(open.get(e.slice(2))!, at)))
  }
  for (const { name, range } of ranges(t.is)) {
    const v = caps.get(name)
    if (v !== undefined && (BigInt(v) < BigInt(range[0]) || BigInt(v) > BigInt(range[1]))) return t.isMsg ?? "a capture is out of its range"
  }
  for (const { c, msg } of t.conds) if (!holds(c, caps)) return msg ?? "a condition does not hold"
  return "ok"
}

const hex = (s: string) => Buffer.from(s, "utf8").toString("hex")

/** What it says of a file with this meaning and these cases, without the file's number; `skip` for what it doesn't judge. */
export function linesFor(ref: RefFile, cases: readonly { readonly type: string; readonly s: string }[]): string[] {
  const typed = ref.types.map((t) => ({ t, p: expand(t.is, { n: 0 }) }))
  const verdicts = [...ref.patterns.map((p) => expand(p, { n: 0 })), ...typed.map((x) => x.p)].map(ambiguous)
  if (verdicts.includes(true)) return ["load err rule-invalid"]
  if (verdicts.includes(undefined)) return ["skip"]
  const byName = new Map(typed.map((x) => [x.t.name, x]))
  return ["load ok", ...cases.map(({ type, s }, i) => {
    // Tag clauses (`@TYPE` lines) and types outside its meaning: not judged.
    const x = byName.get(type)
    if (x === undefined) return `${i} skip`
    const v = check(x.t, x.p, s)
    return v === undefined ? `${i} skip` : v === "ok" ? `${i} ok` : `${i} no ${hex(v)}`
  })]
}

function run(dir: string, k: string): string[] {
  const file = join(dir, `${k}.ref.json`)
  // Out of the reference's scope: no meaning given (null, or no file).
  const ref = existsSync(file) ? (JSON.parse(readFileSync(file, "utf8")) as RefFile | null) : null
  if (ref === null) return [`${k} skip`]
  const cases = readFileSync(join(dir, `${k}.cases`), "utf8").split("\n").filter((l) => l !== "").map((line) => {
    const [type = "", h = ""] = line.split(" ")
    return { type, s: Buffer.from(h, "hex").toString("utf8") }
  })
  return linesFor(ref, cases).map((l) => `${k} ${l}`)
}

/** Whether some pattern of the file reads `w` in two ways: to confirm another implementation's ambiguity witness. */
export function hasTwoReadings(ref: RefFile, w: string): boolean | undefined {
  const cps = [...w].map((c) => c.codePointAt(0)!)
  try {
    return [...ref.patterns, ...ref.types.map((t) => t.is)].some((p) => readings(expand(p, { n: 0 }), cps, { n: 2_000_000 }).length > 1)
  } catch (e) {
    if (e instanceof Budget) return undefined
    throw e
  }
}

if (import.meta.main) {
  const [dir, count] = [process.argv[2], Number(process.argv[3])]
  if (dir === undefined || !Number.isInteger(count)) {
    console.error("usage: node fuzz/src/rule-ref.ts DIR N")
    process.exit(2)
  }
  const out: string[] = []
  for (let n = 0; n < count; n++) out.push(...run(dir, String(n).padStart(5, "0")))
  process.stdout.write(out.map((l) => `${l}\n`).join(""))
}
