/**
 * The rule language's pattern engine (spec/rules.md §5) against a naive reference.
 * Random small patterns over a small alphabet, every short string: the
 * reference enumerates the derivations of the pattern itself (counts expanded
 * as rules.md §5.5 says: n copies, then m − n nested options) and identifies a
 * reading by its events (the positions read and the capture tags crossed, in
 * order), which is rules.md §5.5's definition of a reading. Checked:
 *
 * - accepted as unambiguous: no string has two readings; the matcher accepts
 *   exactly the strings with one, with the same captures;
 * - rejected: the witness has two readings; the matcher still decides membership.
 *
 *   ENGINE_FUZZ_N=100000 ENGINE_FUZZ_SEED=1 pnpm vitest run test/rules-engine.test.ts
 */
import { describe, expect, it } from "vitest"
import { alt, automaton, cap, CLASSES, chars, match, opt, rep, seq, star, text, type Pat, type Range } from "../src/rules/pattern.js"
import { LoadCost } from "../src/load-cost.js"

const UNMETERED = new LoadCost(Infinity)

const N = Number(process.env.ENGINE_FUZZ_N ?? 3000)
const SEED = Number(process.env.ENGINE_FUZZ_SEED ?? 7)
const ALPHABET = ["a", "b", "0"]
const MAX_LENGTH = 4

/** A small deterministic generator (xorshift). */
const rng = (seed: number) => {
  let s = seed >>> 0 || 1
  const next = () => ((s ^= s << 13), (s ^= s >>> 17), (s ^= s << 5), (s >>> 0) / 2 ** 32)
  return { next, int: (n: number) => Math.floor(next() * n), pick: <T>(xs: readonly T[]) => xs[Math.floor(next() * xs.length)]! }
}
type Rng = ReturnType<typeof rng>

const r = (a: string, b: string): Range => [a.codePointAt(0)!, b.codePointAt(0)!]
const LEAVES: readonly (() => Pat)[] = [
  () => text("a"), () => text("b"), () => text("0"), () => text("ab"), () => text(""),
  () => chars(r("a", "b")), () => chars(...CLASSES.digit!), () => chars(...CLASSES.alnum!),
]

/** A random pattern; captures (slots from `slots`) never inside a repetition. */
function pattern(g: Rng, depth: number, inRep: boolean, slots: { n: number }): Pat {
  if (depth === 0 || g.next() < 0.25) return g.pick(LEAVES)()
  const sub = (rep = inRep) => pattern(g, depth - 1, rep, slots)
  switch (g.int(7)) {
    case 0: return seq(sub(), sub(), ...(g.next() < 0.3 ? [sub()] : []))
    case 1: return alt(sub(), sub(), ...(g.next() < 0.3 ? [sub()] : []))
    case 2: return opt(sub())
    case 3: return star(sub(true))
    case 4: {
      const min = g.int(3)
      return rep(sub(true), min, g.next() < 0.2 ? undefined : min + g.int(3))
    }
    default: return inRep || slots.n >= 4 ? seq(sub(), sub()) : cap(slots.n++, sub())
  }
}

// ── the reference ────────────────────────────────────────────

/** A pattern with counts expanded and each character position numbered. */
type Ref =
  | { readonly k: "leaf"; readonly id: number; readonly ranges: readonly Range[] }
  | { readonly k: "seq" | "alt"; readonly items: readonly Ref[] }
  | { readonly k: "opt" | "star"; readonly p: Ref }
  | { readonly k: "cap"; readonly slot: number; readonly p: Ref }

function expand(p: Pat, ids: { n: number }): Ref {
  switch (p.k) {
    case "chars": return { k: "leaf", id: ids.n++, ranges: p.ranges }
    case "seq": case "alt": return { k: p.k, items: p.items.map((q) => expand(q, ids)) }
    case "opt": return { k: "opt", p: expand(p.p, ids) }
    case "cap": return { k: "cap", slot: p.slot, p: expand(p.p, ids) }
    case "rep": {
      const copies = Array.from({ length: p.min }, () => expand(p.p, ids))
      if (p.max === undefined) return { k: "seq", items: [...copies, { k: "star", p: expand(p.p, ids) }] }
      const nest = (k: number): Ref => (k === 0 ? { k: "seq", items: [] } : { k: "opt", p: { k: "seq", items: [expand(p.p, ids), nest(k - 1)] } })
      return { k: "seq", items: [...copies, nest(p.max - p.min)] }
    }
  }
}

type Reading = readonly [end: number, events: readonly string[]]

/** Every derivation of `p` from index `i` of `s`: where it ends and its events. An iteration of a star reads something. */
function derive(p: Ref, s: string, i: number): Reading[] {
  switch (p.k) {
    case "leaf": {
      const c = s.codePointAt(i)
      return c !== undefined && p.ranges.some(([a, b]) => c >= a && c <= b) ? [[i + 1, [`p${p.id}`]]] : []
    }
    case "seq": return p.items.reduce<Reading[]>((acc, q) => acc.flatMap(([j, ev]) => derive(q, s, j).map(([k, ev2]) => [k, [...ev, ...ev2]] as const)), [[i, []]])
    case "alt": return p.items.flatMap((q) => derive(q, s, i))
    case "opt": return [[i, []], ...derive(p.p, s, i)]
    case "cap": return derive(p.p, s, i).map(([j, ev]) => [j, [`o${p.slot}`, ...ev, `c${p.slot}`]])
    case "star": return [[i, []], ...derive(p.p, s, i).filter(([j]) => j > i).flatMap(([j, ev]) => derive(p, s, j).map(([k, ev2]) => [k, [...ev, ...ev2]] as const))]
  }
}

/** The distinct readings of the whole of `s`, each with its capture offsets. */
function readings(p: Ref, s: string, slots: number): number[][] {
  const streams = new Map<string, readonly string[]>()
  for (const [j, ev] of derive(p, s, 0)) if (j === s.length) streams.set(ev.join(" "), ev)
  return [...streams.values()].map((ev) => {
    const caps = new Array<number>(2 * slots).fill(-1)
    let at = 0
    for (const e of ev) {
      if (e[0] === "p") at++
      else caps[2 * Number(e.slice(1)) + (e[0] === "c" ? 1 : 0)] = at
    }
    return caps
  })
}

const strings = (n: number): string[] => (n === 0 ? [""] : [...strings(n - 1), ...strings(n - 1).filter((s) => s.length === n - 1).flatMap((s) => ALPHABET.map((c) => s + c))])
const ALL = strings(MAX_LENGTH)

const show = (p: Pat): string => {
  switch (p.k) {
    case "chars": return p.ranges.length === 1 && p.ranges[0]![0] === p.ranges[0]![1] ? JSON.stringify(String.fromCodePoint(p.ranges[0]![0])) : `[${p.ranges.map(([a, b]) => `${String.fromCodePoint(a)}-${String.fromCodePoint(b)}`).join("")}]`
    case "seq": return p.items.length === 0 ? '""' : `(${p.items.map(show).join(" ")})`
    case "alt": return `(${p.items.map(show).join(" | ")})`
    case "opt": return `${show(p.p)}?`
    case "cap": return `{c${p.slot}: ${show(p.p)}}`
    case "rep": return `${show(p.p)}*${p.min === 0 && p.max === undefined ? "" : `${p.min}..${p.max ?? ""}`}`
  }
}

/** What is wrong with the engine on one pattern, or undefined. */
function problem(p: Pat, slots: number): string | undefined {
  const a = automaton(p, slots, UNMETERED)
  const witness = a.witness
  const ref = expand(p, { n: 0 })
  // An ambiguous pattern doesn't load: it is never matched.
  if (witness !== undefined) return readings(ref, witness, slots).length < 2 ? `witness ${JSON.stringify(witness)} has fewer than two readings` : undefined
  for (const s of ALL) {
    const rs = readings(ref, s, slots)
    const got = match(a, s)
    if ((got !== undefined) !== (rs.length > 0)) return `${JSON.stringify(s)}: matcher ${got !== undefined ? "accepts" : "rejects"}, reference has ${rs.length} readings`
    if (rs.length > 1) return `accepted as unambiguous, but ${JSON.stringify(s)} has ${rs.length} readings`
    if (got !== undefined && got.join(",") !== rs[0]!.join(",")) return `${JSON.stringify(s)}: captures ${got.join(",")}, reference ${rs[0]!.join(",")}`
  }
  return undefined
}

describe("rules: the pattern engine against a reference", () => {
  it(`${N} random patterns, every string up to ${MAX_LENGTH} characters over a, b, 0`, () => {
    const g = rng(SEED)
    let [ambiguous, captured] = [0, 0]
    const failures: string[] = []
    for (let k = 0; k < N && failures.length < 5; k++) {
      const slots = { n: 0 }
      const p = pattern(g, 3, false, slots)
      const why = problem(p, slots.n)
      if (why !== undefined) failures.push(`${show(p)}: ${why}`)
      if (automaton(p, slots.n, UNMETERED).witness !== undefined) ambiguous++
      if (slots.n > 0) captured++
    }
    console.log(`engine fuzz: ${N} patterns (seed ${SEED}), ${captured} with captures, ${ambiguous} rejected as ambiguous, ${failures.length} failures`)
    expect(failures).toEqual([])
  }, 3_600_000)
})
