/**
 * The values of the build fuzzer (build.ts, which says what they are), and what each must give. A file of its own because
 * the new fuzzer (../next/src/api/built.ts) builds the same values.
 */
import { canonicalNumber } from "../../typescript/packages/haus/dist/number.js"
import { number as validNumber, Rng, TAGS } from "./generate.ts"
import { wtf8Hex } from "./host-hex.ts"

// ── the trees ────────────────────────────────────────────────

export type Tree =
  | { readonly k: "n"; readonly text: string }
  | { readonly k: "s"; readonly s: string }
  | { readonly k: "b"; readonly hex: string }
  | { readonly k: "a"; readonly items: readonly Tree[] }
  | { readonly k: "r"; readonly fields: readonly (readonly [string, Tree])[] }
  | { readonly k: "v"; readonly tag: string; readonly args: readonly Tree[] }

/** The instructions of a tree: one line. */
export function line(t: Tree): string {
  const out: string[] = []
  const go = (t: Tree): void => {
    switch (t.k) {
      case "n": return void out.push(`n:${wtf8Hex(t.text)}`)
      case "s": return void out.push(`s:${wtf8Hex(t.s)}`)
      case "b": return void out.push(`b:${t.hex}`)
      case "a": out.push(`a:${t.items.length}`); return t.items.forEach(go)
      case "r": out.push(`r:${t.fields.length}`); return t.fields.forEach(([k, v]) => (out.push(`k:${wtf8Hex(k)}`), go(v)))
      case "v": out.push(`v:${wtf8Hex(t.tag)}:${t.args.length}`); return t.args.forEach(go)
    }
  }
  go(t)
  return out.join(" ")
}

const isLoneSurrogate = (s: string) => /[\uD800-\uDBFF](?![\uDC00-\uDFFF])|(?<![\uD800-\uDBFF])[\uDC00-\uDFFF]/.test(s)
const TAG_RE = /^[A-Z][A-Za-z0-9_]*$/

/**
 * The normalized literal (spec §2), whatever its length or exponent, or
 * undefined if the text isn't one number literal: TypeScript's normalizer
 * without the limits, which the facts check on their own (§7, §11).
 */
export const normalized = (text: string): string | undefined => canonicalNumber(text)

/**
 * What the generator knows about a tree (spec §7, §11, "Values built in
 * code"): the codes of its mistakes (a tag with an unpaired surrogate is
 * `invalid-tag`) and the limits it breaks (which the constructors check
 * too, with the default limits). Every value with a mistake or a limit fails
 * when it is built, and one with several may fail with any of their codes
 * (§11, §17): `allowed` gives that set.
 */
export interface Facts {
  readonly mistakes: string[]
  readonly limits: string[]
  /** Whether a text of it has an unpaired surrogate, tags included: only then may a runner say `na`. */
  loneSurrogate: boolean
}

/** The codes a value with these facts may fail with (§11, §17): any of its mistakes or limits; empty if it must be built. */
export const allowed = (f: Facts): Set<string> => new Set([...f.mistakes, ...f.limits])

/** The default number limits (§7), checked on the normalized literal (§11): both codes where both are broken. */
const MAX_NUMBER_LENGTH = 1000
const MAX_EXPONENT = 6144

/** The facts of a tree, found again from the tree (the shrinker changes trees). */
export function facts(t: Tree): Facts {
  const f: Facts = { mistakes: [], limits: [], loneSurrogate: false }
  const lone = (s: string): boolean => {
    const is = isLoneSurrogate(s)
    if (is) f.loneSurrogate = true
    return is
  }
  const go = (t: Tree): void => {
    switch (t.k) {
      case "n": {
        const n = normalized(t.text)
        if (n === undefined) return void f.mistakes.push("invalid-number")
        // The number and exponent limits, on the normalized literal (§11).
        if (n.length > MAX_NUMBER_LENGTH) f.limits.push("number-too-long")
        const e = /e-?(\d+)$/.exec(n)
        if (e && (e[1]!.length > 15 || Number(e[1]) > MAX_EXPONENT)) f.limits.push("exponent-too-large")
        return
      }
      case "s": if (lone(t.s)) f.mistakes.push("cannot-encode"); return
      case "b": return
      case "a": return t.items.forEach(go)
      case "r": {
        const seen = new Set<string>()
        for (const [k, v] of t.fields) {
          // A key with an unpaired surrogate that is there twice is both mistakes.
          if (lone(k)) f.mistakes.push("cannot-encode")
          if (seen.has(k)) f.mistakes.push("duplicate-key")
          seen.add(k)
          go(v)
        }
        return
      }
      case "v": {
        // A tag with an unpaired surrogate is no tag: invalid-tag, checked before it is encoded (§11).
        lone(t.tag)
        if (!TAG_RE.test(t.tag)) f.mistakes.push("invalid-tag")
        return t.args.forEach(go)
      }
    }
  }
  go(t)
  // The depth as §7 counts a value built in code, exactly: a depth at the limit (256) is built, one more isn't.
  if (maxDepth(t) > 256) f.limits.push("nesting-too-deep")
  return f
}

/** The nesting depth (spec §7): arrays, records and payloads are a level each, a record payload (`Tag { … }`) one level with its record. */
export function maxDepth(t: Tree): number {
  const memo = new Map<Tree, number>()
  // Children first, without recursion: trees may be thousands deep.
  const order: Tree[] = []
  const stack: Tree[] = [t]
  while (stack.length) {
    const x = stack.pop()!
    order.push(x)
    if (x.k === "a") stack.push(...x.items)
    else if (x.k === "r") stack.push(...x.fields.map(([, y]) => y))
    else if (x.k === "v") stack.push(...x.args)
  }
  for (let i = order.length - 1; i >= 0; i--) {
    const x = order[i]!
    const max = (ys: readonly Tree[]) => ys.reduce((m, y) => Math.max(m, memo.get(y)!), 0)
    memo.set(
      x,
      x.k === "a" ? 1 + max(x.items)
      : x.k === "r" ? 1 + max(x.fields.map(([, y]) => y))
      : x.k === "v" ? (x.args.length === 0 ? 0 : x.args.length === 1 && x.args[0]!.k === "r" ? memo.get(x.args[0]!)! : 1 + max(x.args))
      : 0,
    )
  }
  return memo.get(t)!
}

// ── generating ───────────────────────────────────────────────

export const STRING_PARTS = ["a", "hello", " ", "é", "é", "😀", "中文", "\n", "\t", '"', "\\", "\u0000", "\u001b", "\u007f", "\u0085", "‮", "\r", "/*", " ", "﻿", "￿", "\u{10ffff}", "'", " "]
const KEYS = ["a", "b", "id", "_x", "", "__proto__", "constructor", "toString", "x-y", "é", "é", "😀", "a b", "\u0000", "Upper", "1", "k "]
const LONE = ["\ud800", "\udbff", "\udc00", "\udfff"]
/** Text that isn't a number literal. */
export const NOT_NUMBERS = ["01", "-01", "00", "NaN", "Infinity", "-Infinity", "", " 1", "1 ", "1.", ".5", "+1", "1e", "1e+", "0x", "0xG", "0b2", "1__0", "_1", "1_", "--1", "-", "1,0", "0.0.0", "1e1.5", "1E", "0x_1", "1._5", "1_.5", "١", "１", "1\n", "0X0", "0B1", "1e_5", "true", "0x1p3", "1/2", "0o7", "1.0e", "-0x", "٣"]
/** Valid literals in the spellings people use. */
export const SPELLINGS = ["0", "-0", "-0.0", "0.000", "1e5", "1E+05", "1e-0", "-0e0", "0xFF", "0Xff", "0x0", "-0x0", "0b1010", "0b0", "1_000", "1_000.000_1e+0_5", "19.90", "100", "1e2", "0.1", "123456789012345678901234567890", "-1e-6144", "1e6144", "1e6145", "1e-6145", "0e9999", "1" + "0".repeat(999), "1" + "0".repeat(1000), "0x" + "f".repeat(829), "0x" + "f".repeat(830), "0." + "0".repeat(998) + "1", "1E+18446744073709551616", "1e-9223372036854775809", "1_0e0_099999999999999999999"]

function genString(r: Rng): string {
  return r.times(5, () => r.pick(STRING_PARTS)).join("")
}

function genTag(r: Rng): string {
  return r.chance(0.2) ? r.pick(["A_1", "Z9", "X" + "y".repeat(r.int(40)), "Q", "A__"]) : r.pick(TAGS)
}

function genLeaf(r: Rng): Tree {
  switch (r.int(5)) {
    case 0: case 1: return { k: "n", text: r.chance(0.3) ? r.pick(SPELLINGS) : validNumber(r) }
    case 2: case 3: return { k: "s", s: genString(r) }
    default: return { k: "b", hex: Buffer.from(Array.from({ length: r.int(6) }, () => r.int(256))).toString("hex") }
  }
}

function genTree(r: Rng, depth: number): Tree {
  if (depth <= 0 || r.chance(0.35)) return genLeaf(r)
  switch (r.int(3)) {
    case 0: return { k: "a", items: Array.from({ length: r.int(4) }, () => genTree(r, depth - 1)) }
    case 1: {
      const fields: [string, Tree][] = []
      for (const k of Array.from({ length: r.int(4) }, () => r.pick(KEYS))) if (!fields.some(([x]) => x === k)) fields.push([k, genTree(r, depth - 1)])
      return { k: "r", fields }
    }
    default: {
      const tag = genTag(r)
      const x = r.int(3)
      if (x === 0) return { k: "v", tag, args: [] }
      if (x === 1) return { k: "v", tag, args: [{ k: "r", fields: [["r", genTree(r, depth - 1)]] }] }
      return { k: "v", tag, args: Array.from({ length: 1 + r.int(3) }, () => genTree(r, depth - 1)) }
    }
  }
}

/** A chain of containers `n` deep, around a leaf. */
function deep(r: Rng, n: number): Tree {
  let t: Tree = genLeaf(r)
  for (let i = 0; i < n; i++) {
    const x = r.int(3)
    t = x === 0 ? { k: "a", items: [t] } : x === 1 ? { k: "r", fields: [["d", t]] } : { k: "v", tag: "Some", args: [t] }
  }
  return t
}

/** A lone surrogate somewhere in text (never just before a low surrogate: that would pair them in UTF-16 hosts and not in others). */
function withLone(r: Rng, s: string): string {
  const cps = [...s]
  const at = r.int(cps.length + 1)
  let lone = r.pick(LONE)
  // A high surrogate before a low one would make a pair; a low one after a high one too.
  if (lone < "\udc00" && /^[\udc00-\udfff]/.test(cps[at] ?? "")) lone = "\udc00"
  if (lone >= "\udc00" && /[\ud800-\udbff]$/.test(cps[at - 1] ?? "")) lone = "\ud800"
  cps.splice(at, 0, lone)
  return cps.join("")
}

function mutateLiteral(r: Rng, s: string): string {
  const cs = [...s]
  const at = r.int(cs.length + 1)
  switch (r.int(3)) {
    case 0: cs.splice(at, 1); break
    case 1: cs.splice(at, 0, r.pick([..."0_.eE+-xXbB9aZ "])); break
    default: cs.splice(at, 1, r.pick([..."0_.e+-x "]))
  }
  return cs.join("")
}

/** Every node of a tree with a way to replace it. */
export function places(t: Tree): { node: Tree; set: (x: Tree) => Tree }[] {
  const out: { node: Tree; set: (x: Tree) => Tree }[] = []
  const go = (node: Tree, set: (x: Tree) => Tree): void => {
    out.push({ node, set })
    if (node.k === "a") node.items.forEach((c, i) => go(c, (x) => set({ ...node, items: node.items.map((y, j) => (j === i ? x : y)) })))
    else if (node.k === "r") node.fields.forEach(([k, c], i) => go(c, (x) => set({ ...node, fields: node.fields.map((f, j) => (j === i ? [k, x] as const : f)) })))
    else if (node.k === "v") node.args.forEach((c, i) => go(c, (x) => set({ ...node, args: node.args.map((y, j) => (j === i ? x : y)) })))
  }
  go(t, (x) => x)
  return out
}

/** One mistake of spec §11 (or a near miss) put into the tree. */
function inject(r: Rng, t: Tree): Tree {
  const ps = places(t)
  const of = (k: Tree["k"]) => ps.filter((p) => p.node.k === k)
  const kind = r.int(7)
  const at = (k: Tree["k"]) => {
    const xs = of(k)
    return xs.length ? r.pick(xs) : undefined
  }
  switch (kind) {
    case 0: case 1: {
      const p = at("n")
      const text = kind === 0 ? r.pick(NOT_NUMBERS) : mutateLiteral(r, p?.node.k === "n" ? p.node.text : validNumber(r))
      return p ? p.set({ k: "n", text }) : { k: "a", items: [t, { k: "n", text }] }
    }
    case 2: {
      const p = at("s")
      const s = withLone(r, p?.node.k === "s" ? p.node.s : genString(r))
      return p ? p.set({ k: "s", s }) : { k: "a", items: [{ k: "s", s }, t] }
    }
    case 3: {
      const p = at("r")
      if (!p || p.node.k !== "r" || p.node.fields.length === 0) return { k: "r", fields: [[withLone(r, r.pick(KEYS)), t]] }
      const fields = [...p.node.fields] as [string, Tree][]
      const i = r.int(fields.length)
      fields[i] = [withLone(r, fields[i]![0]), fields[i]![1]]
      return p.set({ k: "r", fields })
    }
    case 4: {
      const p = at("r")
      if (!p || p.node.k !== "r" || p.node.fields.length === 0) return { k: "r", fields: [["a", t], ["a", genLeaf(r)]] }
      const fields = [...p.node.fields] as [string, Tree][]
      const [k] = r.pick(fields)
      fields.splice(r.int(fields.length + 1), 0, [k, genLeaf(r)])
      return p.set({ k: "r", fields })
    }
    default: {
      const bad = kind === 5 ? r.pick(["lower", "", "_A", "1A", "A-B", "A B", "É", "Ä", "A\u0000", "A😀", "a", "AÉ", "A.B", "A​", "Ａ"]) : withLone(r, r.pick(TAGS))
      const p = at("v")
      if (!p || p.node.k !== "v") return { k: "v", tag: bad, args: [t] }
      return p.set({ ...p.node, tag: bad })
    }
  }
}

export function buildCase(r: Rng): Tree {
  let t = r.chance(0.05) ? deep(r, r.pick([1, 128, 250, 255, 256, 257, 258, 300, 1000])) : genTree(r, 1 + r.int(4))
  const x = r.next()
  // About half valid, a third with one mistake, the rest with several.
  const n = x < 0.5 ? 0 : x < 0.83 ? 1 : 2 + r.int(3)
  for (let i = 0; i < n; i++) t = inject(r, t)
  return t
}

// ── as text, and smaller ─────────────────────────────────────

/** The value written as haus text, if Lean's parser can read it as that value (no unpaired surrogate, within its limits). */
export function render(t: Tree): string | undefined {
  const quote = (s: string) => {
    let out = '"'
    for (const ch of s) {
      const c = ch.codePointAt(0)!
      if (c >= 0xd800 && c <= 0xdfff) return undefined
      out += c >= 0x20 && c <= 0x7e && ch !== '"' && ch !== "\\" ? ch : `\\u{${c.toString(16)}}`
    }
    return out + '"'
  }
  if (maxDepth(t) > 250) return undefined
  const go = (t: Tree): string | undefined => {
    switch (t.k) {
      // Within the parser's limits (§7): Lean reads it then, and only then.
      case "n": return t.text.length <= 1000 && !(/^-?0[xX]/.test(t.text) && t.text.replace(/^-?0[xX]/, "").replace(/_/g, "").length > 829) ? t.text : undefined
      case "s": return quote(t.s)
      case "b": return `x"${t.hex}"`
      case "a": {
        const xs = t.items.map(go)
        return xs.includes(undefined) ? undefined : `[${xs.join(", ")}]`
      }
      case "r": {
        const xs = t.fields.map(([k, v]) => {
          const q = quote(k)
          const x = go(v)
          return q === undefined || x === undefined ? undefined : `${q}: ${x}`
        })
        return xs.includes(undefined) ? undefined : `{${xs.join(", ")}}`
      }
      case "v": {
        if (t.args.length === 0) return t.tag
        // A record payload as `Tag { … }`, one level with its record (§7), as the depth here counts it.
        if (t.args.length === 1 && t.args[0]!.k === "r") {
          const x = go(t.args[0]!)
          return x === undefined ? undefined : `${t.tag} ${x}`
        }
        const xs = t.args.map(go)
        return xs.includes(undefined) ? undefined : `${t.tag}(${xs.join(", ")})`
      }
    }
  }
  return go(t)
}

/** Smaller trees: a part removed, a container replaced by a part of it, text made shorter. */
export const smallerTrees = (t: Tree): Tree[] => {
  const out: Tree[] = []
  for (const { node, set } of places(t)) {
    if (node.k === "a") {
      node.items.forEach((_, i) => out.push(set({ k: "a", items: node.items.filter((_, j) => j !== i) })))
      node.items.forEach((c) => out.push(set(c)))
    } else if (node.k === "r") {
      node.fields.forEach((_, i) => out.push(set({ k: "r", fields: node.fields.filter((_, j) => j !== i) })))
      node.fields.forEach(([, c]) => out.push(set(c)))
    } else if (node.k === "v") {
      node.args.forEach((_, i) => out.push(set({ ...node, args: node.args.filter((_, j) => j !== i) })))
      node.args.forEach((c) => out.push(set(c)))
    } else if (node.k === "s" && node.s.length > 0) {
      const cps = [...node.s]
      cps.forEach((_, i) => out.push(set({ k: "s", s: cps.filter((_, j) => j !== i).join("") })))
    } else if (node.k === "n" && node.text.length > 1) {
      out.push(set({ k: "n", text: node.text.slice(0, node.text.length >> 1) }), set({ k: "n", text: node.text.slice(1) }), set({ k: "n", text: node.text.slice(0, -1) }))
    }
  }
  return out
}
