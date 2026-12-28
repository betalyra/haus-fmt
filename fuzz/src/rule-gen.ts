/**
 * Random rules files for the differential rule fuzz (draft v3, "Differential
 * rule fuzz: batch format"): `closed < T String >` types with clauses of
 * patterns, conditions, functions, named patterns and character sets, aimed at the
 * corners of the language, with test strings for each type; and types with a
 * tag clause (`< >`, `closed < A | B >`), tested through `@TYPE` lines.
 *
 * A file in the reference's scope (about half) also comes with its meaning as
 * data (`RefFile`) for the partial reference in rule-ref.ts: character sets,
 * named patterns without captures or conditions, and one clause per type of
 * one `is` and simple conditions on its captures.
 */

// ── randomness ───────────────────────────────────────────────

export interface Rng {
  readonly next: () => number
  readonly int: (n: number) => number
  readonly chance: (p: number) => boolean
  readonly pick: <T>(xs: readonly T[]) => T
}
export function rng(seed: number): Rng {
  let s = seed >>> 0 || 1
  const next = () => ((s ^= s << 13), (s ^= s >>> 17), (s ^= s << 5), (s >>> 0) / 2 ** 32)
  const int = (n: number) => Math.floor(next() * n)
  return { next, int, chance: (p) => next() < p, pick: (xs) => xs[int(xs.length)]! }
}

// ── patterns as data ─────────────────────────────────────────

export type G =
  | { readonly k: "lit"; readonly s: string }
  | { readonly k: "range"; readonly lo: string; readonly hi: string }
  | { readonly k: "ref"; readonly name: string }
  | { readonly k: "seq" | "alt"; readonly items: readonly G[] }
  | { readonly k: "opt"; readonly p: G }
  | { readonly k: "rep"; readonly p: G; readonly min: number; readonly max: number | null }
  | { readonly k: "cap"; readonly name: string; readonly p: G; readonly range?: readonly [string, string] }

/** A pattern resolved for the reference: character sets as code point ranges, named patterns inlined. */
export type RP =
  | { readonly k: "chars"; readonly ranges: readonly (readonly [number, number])[] }
  | { readonly k: "lit"; readonly s: string }
  | { readonly k: "seq" | "alt"; readonly items: readonly RP[] }
  | { readonly k: "opt"; readonly p: RP }
  | { readonly k: "rep"; readonly p: RP; readonly min: number; readonly max: number | null }
  | { readonly k: "cap"; readonly name: string; readonly p: RP; readonly range?: readonly [string, string] }

/** A condition the reference can evaluate on the captures of one `is`. */
export type RCond =
  | { readonly k: "has"; readonly x: string }
  | { readonly k: "len"; readonly x: string; readonly op: string; readonly n: number }
  | { readonly k: "text"; readonly x: string; readonly op: "==" | "!="; readonly s: string; readonly dflt: boolean }
  | { readonly k: "int"; readonly x: string; readonly op: string; readonly n: string; readonly dflt?: string }
  | { readonly k: "not"; readonly a: RCond }
  | { readonly k: "and" | "or"; readonly a: RCond; readonly b: RCond }
/** `isMsg` and a condition's `msg` are undefined without `otherwise`: the fixed texts then. */
export interface RefType { readonly name: string; readonly is: RP; readonly isMsg?: string; readonly bound?: number; readonly conds: readonly { readonly c: RCond; readonly msg?: string }[] }
export interface RefFile { readonly patterns: readonly RP[]; readonly types: readonly RefType[] }

/**
 * A test case: `type` is a type of the file (the value `TYPE(s)`), or `@` and a type (the tag `s`, through its tag clause).
 * `hostile`: the category of a worst-case file (rule-hostile.ts), which gets more time.
 * `expect`: the lines it must give, without the file's number, where they are known (rule-list.ts).
 */
export interface GenFile { readonly text: string; readonly cases: readonly { readonly type: string; readonly s: string }[]; readonly ref?: RefFile; readonly hostile?: string; readonly expect?: readonly string[] }

const BUILTIN: Readonly<Record<string, readonly (readonly [number, number])[]>> = {
  digit: [[48, 57]], upper: [[65, 90]], lower: [[97, 122]], alpha: [[65, 90], [97, 122]], alnum: [[48, 57], [65, 90], [97, 122]],
}
const WORDS = ["type", "fn", "pattern", "chars", "where", "is", "otherwise", "in", "by", "ok", "bad", "tag", "if", "then", "else", "and", "or", "not", "div", "mod", "has", "len"]
const LITS = ["a", "b", "c", "ab", "ba", "aa", "0", "1", "9", "", "-", "é", "A"]
const RANGES: readonly (readonly [string, string])[] = [["a", "c"], ["0", "5"], ["A", "C"], ["b", "b"], ["1", "9"], ["à", "ê"]]
const ALPHABET = ["a", "b", "c", "d", "0", "1", "5", "9", "A", "B", "-", "é", " ", "x"]

const quote = (s: string) => `"${[...s].map((c) => (c === '"' ? '\\"' : c === "\\" ? "\\\\" : c)).join("")}"`

/** A pattern as rule-language text: alternation loosest, then sequence, then the postfix operators. */
export function print(g: G, at: "top" | "seq" | "post" = "top"): string {
  const wrap = (s: string, need: boolean) => (need ? `(${s})` : s)
  switch (g.k) {
    case "lit": return quote(g.s)
    case "range": return `${quote(g.lo)}..${quote(g.hi)}`
    case "ref": return g.name
    case "seq": return g.items.length === 0 ? '""' : wrap(g.items.map((x) => print(x, "seq")).join(" "), at === "post")
    case "alt": return wrap(g.items.map((x) => print(x, "top")).join(" | "), at !== "top")
    case "opt": return `${operand(g.p)}?`
    case "rep": return `${operand(g.p)}*${g.min === 0 && g.max === null ? "" : g.max === null ? `${g.min}..` : g.min === g.max ? g.min : `${g.min}..${g.max}`}`
    case "cap": return `{${g.name}: ${print(g.p)}${g.range ? ` in ${g.range[0]}..${g.range[1]}` : ""}}`
  }
}
/** The operand of `?` or `*`: a postfix on a postfix (`p??`, `p*?`) isn't syntax, so it is grouped. */
/**
 * Numbers at the edges of what an implementation may hold in its fast path: 32 bits, a float's 53, OCaml's 63, 64, and
 * the 18 digits of an integer capture.
 */
const EDGES: readonly bigint[] = [2n ** 31n, 2n ** 32n, 2n ** 53n, 2n ** 62n, 10n ** 18n, 2n ** 63n - 1n].flatMap((x) => [x - 1n, x, x + 1n]).filter((x) => x < 2n ** 63n)
/** One of them, below 0 in one of three. */
const edgeNumber = (r: Rng): string => `${r.chance(0.33) ? "-" : ""}${r.pick(EDGES)}`
/** Two texts longer than a small value's work allows to read, which differ in their last character. */
const LONG: readonly string[] = ["x", "y"].map((end) => "x".repeat(3000) + end)

const operand = (g: G) => (g.k === "opt" || g.k === "rep" ? `(${print(g)})` : print(g, "post"))

// ── generating ───────────────────────────────────────────────

interface Cap { readonly name: string; readonly int: boolean; readonly lo?: bigint; readonly hi?: bigint }
interface Named { readonly g: G; readonly plain: boolean }
interface FnSig { readonly name: string; readonly params: number; readonly returns: "int" | "bool"; used: boolean }
interface State {
  readonly r: Rng
  readonly ref: boolean
  readonly classes: Map<string, readonly (readonly [number, number])[]>
  readonly patterns: Map<string, Named>
  readonly fns: FnSig[]
  readonly lines: string[]
  msg: number
  names: number
}
const fresh = (st: State, prefix: string) => `${prefix}${st.names++}`
const message = (st: State) => `m${st.msg++}`
/** Text a keyword may follow without a blank: a number (not the digits ending a name), a quote, a closing bracket. */
const ENDS_IN_NUMBER_OR_CLOSE = /(?:^|[^A-Za-z0-9_])[0-9]+$|[")}\]]$/
/** A message, or none (about one in seven): then the fixed texts are what the runners compare. */
const maybeMessage = (st: State): string | undefined => (st.r.chance(0.15) ? undefined : message(st))
/** `text otherwise "msg"`, with no blank before the keyword now and then where the grammar allows it (after a digit, a quote, a bracket). */
const suffix = (st: State, text: string, msg: string | undefined): string =>
  msg === undefined ? text : `${text}${ENDS_IN_NUMBER_OR_CLOSE.test(text) && st.r.chance(0.25) ? "" : " "}otherwise "${msg}"`
/** As `suffix`, with a message of its own or none. */
const withMessage = (st: State, text: string): string => suffix(st, text, maybeMessage(st))

/** Characters of a range of one kind, or a character set. */
function leaf(st: State, inRep: boolean): G {
  const { r } = st
  const x = r.int(10)
  if (x < 4) return { k: "lit", s: r.pick(LITS) }
  if (x < 6) {
    const [lo, hi] = r.pick(RANGES)
    return { k: "range", lo, hi }
  }
  if (x < 7) return { k: "ref", name: r.pick(Object.keys(BUILTIN)) }
  if (x < 8 && st.classes.size > 0) return { k: "ref", name: r.pick([...st.classes.keys()]) }
  const named = [...st.patterns].filter(([, n]) => !inRep || n.plain)
  if (named.length > 0) return { k: "ref", name: r.pick(named)[0] }
  return { k: "lit", s: r.pick(LITS) }
}

/** An integer capture's digits and range: at most 18 digits, the range inside them, sometimes at the 18-digit edge. */
function integerCapture(st: State, name: string): G & { readonly k: "cap" } {
  const { r } = st
  if (r.chance(0.1)) return { k: "cap", name, p: { k: "rep", p: { k: "ref", name: "digit" }, min: 18, max: 18 }, range: ["0", "999999999999999999"] }
  if (r.chance(0.05)) return { k: "cap", name, p: { k: "rep", p: { k: "ref", name: "digit" }, min: 1, max: 18 }, range: ["1", "999999999999999999"] }
  if (r.chance(0.12)) {
    const [a, b] = [BigInt(edgeNumber(r)), r.chance(0.5) ? BigInt(edgeNumber(r)) : BigInt(r.int(1000))]
    return { k: "cap", name, p: { k: "rep", p: { k: "ref", name: "digit" }, min: 1, max: 18 }, range: a < b ? [String(a), String(b)] : [String(b), String(a)] }
  }
  const digits = 1 + r.int(3)
  const p: G = r.chance(0.5) ? { k: "rep", p: { k: "ref", name: "digit" }, min: 1, max: digits } : { k: "seq", items: [{ k: "range", lo: "1", hi: "9" }, { k: "rep", p: { k: "ref", name: "digit" }, min: 0, max: digits - 1 }] }
  const top = 10 ** digits - 1
  const lo = r.int(top + 1)
  return { k: "cap", name, p, range: [String(lo), String(lo + r.int(top - lo + 1))] }
}

/** A random pattern; captures recorded in `caps` (never inside a repetition, unless `wrong`). */
function pattern(st: State, depth: number, inRep: boolean, caps: Cap[] | undefined, wrong: boolean): G {
  const { r } = st
  if (depth <= 0 || r.chance(0.25)) return leaf(st, inRep)
  const sub = (rep = inRep) => pattern(st, depth - 1, rep, caps, wrong)
  switch (r.int(9)) {
    case 0: case 1: return { k: "seq", items: [sub(), sub(), ...(r.chance(0.3) ? [sub()] : [])] }
    case 2: return { k: "alt", items: [sub(), sub(), ...(r.chance(0.3) ? [sub()] : [])] }
    case 3: return { k: "opt", p: sub() }
    case 4: return { k: "rep", p: sub(true), min: 0, max: null }
    case 5: {
      // Now and then `p*0` of a larger part: it reads nothing, and counts like `p*1` (rules.md §7.3).
      if (r.chance(0.1)) return { k: "rep", p: pattern(st, depth + 1, true, undefined, false), min: 0, max: 0 }
      const form = r.int(5)
      const min = r.int(3)
      const [lo, hi] = form === 0 ? [min, min] : form === 1 ? [min, min + r.int(3)] : form === 2 ? [min, null] : form === 3 ? [1, 1] : [0, 1]
      return { k: "rep", p: sub(true), min: lo, max: hi }
    }
    default: {
      if (caps === undefined || (inRep && !wrong) || caps.length >= 6) return { k: "seq", items: [sub(), sub()] }
      const name = fresh(st, "x")
      const c = r.chance(0.35) ? integerCapture(st, name) : { k: "cap" as const, name, p: sub() }
      caps.push(c.range ? { name, int: true, lo: BigInt(c.range[0]), hi: BigInt(c.range[1]) } : { name, int: false })
      return c
    }
  }
}

/** The captures every reading passes through (in this scope: a named pattern's own are hidden). */
function always(g: G): Set<string> {
  switch (g.k) {
    case "seq": return new Set(g.items.flatMap((x) => [...always(x)]))
    case "alt": {
      const sets = g.items.map(always)
      return new Set([...sets[0]!].filter((n) => sets.every((s) => s.has(n))))
    }
    case "rep": return g.min > 0 ? always(g.p) : new Set()
    case "cap": return new Set([g.name, ...always(g.p)])
    default: return new Set()
  }
}

// ── conditions ───────────────────────────────────────────────

interface Vars {
  readonly ints: readonly string[]
  readonly intsAbsent: readonly string[]
  readonly texts: readonly string[]
  readonly textsAbsent: readonly string[]
  readonly arg: string | undefined
  readonly params: readonly string[]
}
const NO_VARS: Vars = { ints: [], intsAbsent: [], texts: [], textsAbsent: [], arg: undefined, params: [] }

function intExpr(st: State, v: Vars, depth: number): string {
  const { r } = st
  const atoms = [
    () => (r.chance(0.08) ? edgeNumber(r) : String(r.int(20))),
    ...v.ints.map((x) => () => x),
    ...v.intsAbsent.map((x) => () => `(${x} ?? ${r.chance(0.3) ? edgeNumber(r) : r.pick(["0", "-1", "7"])})`),
    ...v.params.map((x) => () => x),
    ...(v.arg ? [() => `len(${v.arg})`] : []),
    ...v.texts.map((x) => () => `len(${x})`),
  ]
  if (depth <= 0 || r.chance(0.35)) return r.pick(atoms)()
  const a = () => intExpr(st, v, depth - 1)
  switch (r.int(8)) {
    case 0: return `${a()} + ${a()}`
    case 1: return `${a()} - ${a()}`
    case 2: return `${a()} * ${r.int(5)}`
    case 3: return `${a()} div ${1 + r.int(9)}`
    case 4: return `${a()} mod ${1 + r.int(9)}`
    case 5: return `(if ${boolExpr(st, v, depth - 1)} then ${a()} else ${a()})`
    case 6: {
      const f = st.fns.filter((x) => x.returns === "int")
      if (f.length === 0) return a()
      const fn = r.pick(f)
      fn.used = true
      return `${fn.name}(${Array.from({ length: fn.params }, a).join(", ")})`
    }
    default: return `-${r.pick(atoms)()}`
  }
}

/** `left KEYWORD`, with no blank between them now and then where the grammar allows it (`2in`). */
const keyword = (st: State, left: string, word: string) => `${left}${ENDS_IN_NUMBER_OR_CLOSE.test(left) && st.r.chance(0.25) ? "" : " "}${word}`

function boolExpr(st: State, v: Vars, depth: number): string {
  const { r } = st
  const i = () => intExpr(st, v, depth - 1)
  const options: (() => string)[] = [
    () => `${i()} ${r.pick(["==", "!=", "<", "<=", ">", ">="])} ${i()}`,
    () => `${keyword(st, i(), "in")} ${r.int(5)}..${r.int(30)}`,
    () => `${keyword(st, i(), "in")} {${Array.from({ length: 1 + r.int(3), }, () => String(r.int(12) - 2)).join(", ")}}`,
    ...v.texts.map((x) => () => `${x} ${r.pick(["==", "!="])} ${quote(r.pick(LITS))}`),
    ...v.texts.map((x) => () => `${x} in {${quote(r.pick(LITS))}, ${quote(r.pick(LITS))}}`),
    ...[...v.textsAbsent, ...v.intsAbsent].map((x) => () => `has(${x})`),
    ...v.textsAbsent.map((x) => () => `(${x} ?? ${quote(r.pick(LITS))}) == ${quote(r.pick(LITS))}`),
    ...v.textsAbsent.filter(() => r.chance(0.1)).map((x) => () => `(${x} ?? ${quote(r.pick(LONG))}) ${r.pick(["== ", "!= "])}${quote(r.pick(LONG))}`),
    // `has` and `??` on a capture that is always present: allowed.
    ...v.texts.map((x) => () => (r.chance(0.5) ? `has(${x})` : `(${x} ?? ${quote(r.pick(LITS))}) != ${quote(r.pick(LITS))}`)),
    ...v.ints.map((x) => () => `(${x} ?? 0) >= 0`),
    // `*` by `(3)`: not a literal, rule-invalid (rarely).
    ...(r.chance(0.05) ? [() => `${i()} * (3) > 1`] : []),
  ]
  if (depth > 0 && r.chance(0.3)) {
    const b = () => boolExpr(st, v, depth - 1)
    const f = st.fns.filter((x) => x.returns === "bool")
    switch (r.int(4)) {
      case 0: return `not (${b()})`
      case 1: return `${b()} and ${b()}`
      case 2: return `(${b()} or ${b()})`
      default:
        if (f.length > 0) {
          const fn = r.pick(f)
          fn.used = true
          return `${fn.name}(${Array.from({ length: fn.params }, i).join(", ")})`
        }
    }
  }
  return r.pick(options)()
}

/** A condition the reference evaluates, and its text. */
function refCond(st: State, caps: readonly Cap[], absent: ReadonlySet<string>): { readonly c: RCond; readonly text: string } | undefined {
  const { r } = st
  if (caps.length === 0) return undefined
  const x = r.pick(caps)
  const opt = absent.has(x.name)
  if (x.int) {
    const n = r.chance(0.15) ? edgeNumber(r) : String(r.int(1000))
    const op = r.pick(["==", "!=", "<", "<=", ">", ">="])
    if (opt) {
      if (r.chance(0.5)) return { c: { k: "has", x: x.name }, text: `has(${x.name})` }
      const d = r.chance(0.3) ? edgeNumber(r) : r.pick(["0", "-1"])
      return { c: { k: "int", x: x.name, op, n, dflt: d }, text: `(${x.name} ?? ${d}) ${op} ${n}` }
    }
    return { c: { k: "int", x: x.name, op, n }, text: `${x.name} ${op} ${n}` }
  }
  if (opt && r.chance(0.4)) return { c: { k: "has", x: x.name }, text: `has(${x.name})` }
  const s = r.pick(LITS)
  const op = r.pick(["==", "!="] as const)
  if (opt) return { c: { k: "text", x: x.name, op, s, dflt: true }, text: `(${x.name} ?? "") ${op} ${quote(s)}` }
  if (r.chance(0.5)) {
    const n = r.int(5)
    const lop = r.pick(["<=", ">=", "==", "<"])
    return { c: { k: "len", x: x.name, op: lop, n }, text: `len(${x.name}) ${lop} ${n}` }
  }
  return { c: { k: "text", x: x.name, op, s, dflt: false }, text: `${x.name} ${op} ${quote(s)}` }
}

const notCond = (a: { c: RCond; text: string }) => ({ c: { k: "not" as const, a: a.c }, text: `not (${a.text})` })

// ── resolving for the reference ──────────────────────────────

function resolveRef(st: State, g: G): RP {
  switch (g.k) {
    case "lit": return { k: "lit", s: g.s }
    case "range": return { k: "chars", ranges: [[g.lo.codePointAt(0)!, g.hi.codePointAt(0)!]] }
    case "ref": {
      const cls = BUILTIN[g.name] ?? st.classes.get(g.name)
      if (cls) return { k: "chars", ranges: cls }
      return resolveRef(st, st.patterns.get(g.name)!.g)
    }
    case "seq": case "alt": return { k: g.k, items: g.items.map((x) => resolveRef(st, x)) }
    case "opt": return { k: "opt", p: resolveRef(st, g.p) }
    case "rep": return { k: "rep", p: resolveRef(st, g.p), min: g.min, max: g.max }
    case "cap": return { k: "cap", name: g.name, p: resolveRef(st, g.p), ...(g.range ? { range: g.range } : {}) }
  }
}

// ── test strings ─────────────────────────────────────────────

/** A text the pattern (probably) accepts: a random walk through it. */
function sample(st: State, g: G, depth = 0): string {
  const { r } = st
  if (depth > 40) return ""
  const charOf = (ranges: readonly (readonly [number, number])[]) => {
    const [lo, hi] = r.pick(ranges)
    return String.fromCodePoint(lo + r.int(hi - lo + 1))
  }
  switch (g.k) {
    case "lit": return g.s
    case "range": return charOf([[g.lo.codePointAt(0)!, g.hi.codePointAt(0)!]])
    case "ref": {
      const cls = BUILTIN[g.name] ?? st.classes.get(g.name)
      if (cls) return charOf(cls)
      const p = st.patterns.get(g.name)
      return p ? sample(st, p.g, depth + 1) : ""
    }
    case "seq": return g.items.map((x) => sample(st, x, depth + 1)).join("")
    case "alt": return sample(st, r.pick(g.items), depth + 1)
    case "opt": return r.chance(0.5) ? sample(st, g.p, depth + 1) : ""
    case "rep": {
      const n = g.min + r.int((g.max ?? g.min + 3) - g.min + 1)
      return Array.from({ length: Math.min(n, 40) }, () => sample(st, g.p, depth + 1)).join("")
    }
    case "cap": return sample(st, g.p, depth + 1)
  }
}

function nearMiss(st: State, s: string): string {
  const { r } = st
  const cs = [...s]
  const at = r.int(cs.length + 1)
  switch (r.int(4)) {
    case 0: cs.splice(at, 1); break
    case 1: cs.splice(at, 0, r.pick(ALPHABET)); break
    case 2: cs.splice(at, 1, r.pick(ALPHABET)); break
    default: cs.splice(at, 0, ...cs.slice(at, at + 2))
  }
  return cs.join("")
}

// ── files ────────────────────────────────────────────────────

function genClass(st: State): void {
  const { r } = st
  const name = fresh(st, "k")
  const items: string[] = []
  const ranges: (readonly [number, number])[] = []
  for (let n = 1 + r.int(3); n > 0; n--) {
    const x = r.int(4)
    if (x === 0) {
      const c = r.pick(ALPHABET.filter((c) => c !== " "))
      items.push(quote(c))
      ranges.push([c.codePointAt(0)!, c.codePointAt(0)!])
    } else if (x === 1) {
      const [lo, hi] = r.pick(RANGES)
      items.push(`${quote(lo)}..${quote(hi)}`)
      ranges.push([lo.codePointAt(0)!, hi.codePointAt(0)!])
    } else if (x === 2 || st.classes.size === 0) {
      const b = r.pick(Object.keys(BUILTIN))
      items.push(b)
      ranges.push(...BUILTIN[b]!)
    } else {
      const c = r.pick([...st.classes.keys()])
      items.push(c)
      ranges.push(...st.classes.get(c)!)
    }
  }
  st.classes.set(name, ranges)
  st.lines.push(`chars ${name} = ${items.join(" | ")}`)
}

function genFn(st: State): void {
  const { r } = st
  const name = fresh(st, "f")
  const params = Array.from({ length: r.int(3) }, () => fresh(st, "a"))
  const returns = r.chance(0.5) ? "int" : "bool"
  const v: Vars = { ...NO_VARS, params }
  const body = returns === "int" ? intExpr(st, v, 2) : boolExpr(st, v, 2)
  st.fns.push({ name, params: params.length, returns, used: false })
  st.lines.push(`fn ${name}(${params.join(", ")}) = ${body}`)
}

function genNamed(st: State): void {
  const { r } = st
  const name = fresh(st, "p")
  if (st.ref || r.chance(0.5)) {
    const g = pattern(st, 2, false, undefined, false)
    st.patterns.set(name, { g, plain: true })
    st.lines.push(`pattern ${name} = ${print(g)}`)
    return
  }
  const caps: Cap[] = []
  const g = pattern(st, 3, false, caps, r.chance(0.03))
  const absent = always(g)
  const vars = varsOf(caps, absent)
  const conds = caps.length > 0 && r.chance(0.6) ? Array.from({ length: 1 + r.int(2) }, () => withMessage(st, boolExpr(st, vars, 2))) : []
  st.patterns.set(name, { g, plain: caps.length === 0 && conds.length === 0 })
  st.lines.push(`pattern ${name} = ${print(g)}${conds.length > 0 ? `\n  where ${conds.join(",\n    ")}` : ""}`)
}

const varsOf = (caps: readonly Cap[], present: ReadonlySet<string>, arg?: string): Vars => ({
  ints: caps.filter((c) => c.int && present.has(c.name)).map((c) => c.name),
  intsAbsent: caps.filter((c) => c.int && !present.has(c.name)).map((c) => c.name),
  texts: caps.filter((c) => !c.int && present.has(c.name)).map((c) => c.name),
  textsAbsent: caps.filter((c) => !c.int && !present.has(c.name)).map((c) => c.name),
  arg,
  params: [],
})

/** A type, its clause, examples and test strings; in the reference's scope, its meaning too. */
function genType(st: State, k: number, cases: { type: string; s: string }[], refTypes: RefType[]): void {
  const { r } = st
  const name = `T${k}`
  const conds: string[] = []
  const strings: string[] = []
  const caps: Cap[] = []
  let present = new Set<string>()
  if (st.ref) {
    // A capture spanning the text, sometimes around `p*0` (it reads only the empty text, whatever p reads).
    const body = (): G => (r.chance(0.25) ? { k: "seq", items: [{ k: "rep", p: pattern(st, 2, true, undefined, false), min: 0, max: 0 }, pattern(st, 2, false, undefined, false)] } : pattern(st, 3, false, undefined, false))
    const g = r.chance(0.3) ? { k: "cap" as const, name: fresh(st, "x"), p: body() } : pattern(st, 3, false, caps, false)
    if (g.k === "cap" && caps.length === 0) caps.push({ name: g.name, int: false })
    const isMsg = maybeMessage(st)
    conds.push(suffix(st, `s is ${print(g)}`, isMsg))
    present = always(g)
    const absent = new Set(caps.map((c) => c.name).filter((n) => !present.has(n)))
    const rconds: { c: RCond; msg?: string }[] = []
    let bound: number | undefined
    if (g.k === "cap" && g.range === undefined && r.chance(0.5)) {
      bound = r.int(6)
      const msg = maybeMessage(st)
      conds.push(suffix(st, `len(${g.name}) <= ${bound}`, msg))
      rconds.push({ c: { k: "len", x: g.name, op: "<=", n: bound }, ...(msg !== undefined ? { msg } : {}) })
    }
    for (let n = r.int(3); n > 0; n--) {
      let c = refCond(st, caps, absent)
      if (c === undefined) break
      if (r.chance(0.2)) c = notCond(c)
      if (r.chance(0.15)) {
        const d = refCond(st, caps, absent)!
        const op = r.pick(["and", "or"] as const)
        c = { c: { k: op, a: c.c, b: d.c }, text: `(${c.text}) ${op} (${d.text})` }
      }
      const msg = maybeMessage(st)
      conds.push(suffix(st, c.text, msg))
      rconds.push({ c: c.c, ...(msg !== undefined ? { msg } : {}) })
    }
    refTypes.push({ name, is: resolveRef(st, g), ...(isMsg !== undefined ? { isMsg } : {}), ...(bound !== undefined ? { bound } : {}), conds: rconds })
    strings.push(...Array.from({ length: 4 }, () => sample(st, g)))
  } else {
    const before = r.chance(0.3)
    if (before) conds.push(withMessage(st, boolExpr(st, { ...NO_VARS, arg: "s" }, 1)))
    if (r.chance(0.04)) conds.push(withMessage(st, boolExpr(st, varsOf([{ name: "x0", int: true }], new Set(["x0"])), 1))) // a capture used before it is bound
    // A bare word of the language or built-in character set in an expression (schema-syntax), an empty set (schema-syntax), `len()` (rule-invalid).
    if (r.chance(0.03)) conds.push(withMessage(st, r.pick(["len > 1", "has", "len,(s) mod 5 == 1", "digit == 3", "alnum != 0", "len(s) in {}", "len() > 1", "not tag"])))
    for (let n = 1 + (r.chance(0.2) ? 1 : 0); n > 0; n--) {
      const mine: Cap[] = []
      const g = pattern(st, 3, false, mine, r.chance(0.02))
      caps.push(...mine)
      for (const c of always(g)) present.add(c)
      conds.push(withMessage(st, `s is ${print(g)}`))
      strings.push(...Array.from({ length: 3 }, () => sample(st, g)))
      const wrongAbsent = r.chance(0.03)
      const vars = varsOf(caps, wrongAbsent ? new Set(caps.map((c) => c.name)) : present, "s")
      for (let m = r.int(3); m > 0; m--) conds.push(withMessage(st, boolExpr(st, vars, 2)))
    }
  }
  // Examples are checked for their shape only. Outside the reference's scope, sometimes: a missing example, one of
  // another shape, one that isn't haus, a comma between them; a shape by the core grammar, valid or not.
  const pick = st.ref ? -1 : r.chance(0.1) ? r.int(15) : -1
  const ok = `ok ${name}(${quote(strings[0] ?? "")})`
  // Sometimes several values on one line, each one example: `ok T("a"), T("b")`, blanks or a line break around commas.
  const comma = () => r.pick([", ", ",", " , ", "\n    , ", ",\n    "])
  const list = (word: string, values: readonly string[]) => `${word} ${values.map((s) => `${name}(${quote(s)})`).join(comma())}`
  const fine = r.chance(0.3)
    ? `${list("ok", strings.length > 0 ? strings.slice(0, 1 + r.int(3)) : [""])}\n  ${list("bad", ["bad", "worse"].slice(0, 1 + r.int(2)))}`
    : `${ok}\n  bad ${name}(${quote("bad")})`
  const examples = [
    fine, // fine
    ok, // no bad: rule-invalid
    `${ok}\n  bad ${name}(1)`, // another shape: rule-invalid
    `${ok}\n  bad }${name}("bad")`, // not haus: schema-syntax
    `ok ${name}(${quote(strings[0] ?? "")}\n  bad ${name}("bad")`, // unclosed: schema-syntax
    `${ok}\n  ,bad ${name}("bad")`, // a comma between examples: schema-syntax
    // Trailing commas inside a payload, an array, a record: valid haus; the last two not of the shape (rule-invalid).
    `ok ${name}(${quote(strings[0] ?? "")},)\n  bad ${name}(${quote("bad")},)`,
    `${ok}\n  bad ${name}(["a", "b",],)`,
    `${ok}\n  bad ${name}({ a: 1, b: "x", },)`,
    `${ok},\n  bad ${name}("bad")`, // a comma after an example's last value: schema-syntax
    `${ok}, 5\n  bad ${name}("bad")`, // a value of another shape in a list: rule-invalid
  ][pick >= 0 && pick <= 10 ? pick : 0]!
  const shape = [
    `closed < ${name} String`, // unclosed: schema-syntax
    `closed <| ${name} String >`, // a leading bar: fine
    `closed < ${name} St|ring >`, // after a bar, a case: schema-syntax
    `closed < ${name} String | Other (Maybe String) >`, // another case, an applied type: fine
  ][pick - 11] ?? `closed < ${name} String >`
  st.lines.push(`type ${name} = ${shape}\n  by "generated"\n  where ${name}(s):\n    ${conds.join(",\n    ")}${r.chance(0.1) ? "," : ""}\n  ${examples}`)
  const tests = [...strings, ...strings.map((s) => nearMiss(st, s)), "", r.pick(ALPHABET).repeat(1 + r.int(300))]
  for (const s of tests) cases.push({ type: name, s })
}

// ── tag clauses ──────────────────────────────────────────────

const builtin = (name: string): G => ({ k: "ref", name })
const [UPPER, DIGIT, LOWER, ALNUM] = [builtin("upper"), builtin("digit"), builtin("lower"), builtin("alnum")]
const count = (p: G, min: number, max: number | null): G => ({ k: "rep", p, min, max })
const lit = (s: string): G => ({ k: "lit", s })

/** `{x: p}`, a text capture, recorded in `caps`. */
function textCapture(st: State, caps: Cap[], p: G): G {
  const name = fresh(st, "x")
  caps.push({ name, int: false })
  return { k: "cap", name, p }
}

/** An integer capture of digits, recorded in `caps`. */
function digitCapture(st: State, caps: Cap[]): G {
  const c = integerCapture(st, fresh(st, "x"))
  caps.push({ name: c.name, int: true, lo: BigInt(c.range![0]), hi: BigInt(c.range![1]) })
  return c
}

/**
 * A named pattern for a tag clause, its body from `body`, with conditions over its captures now and then (also
 * without captures: `pattern q = lower where 1 == 1`). Its definition goes into the file; its name is returned.
 */
function tagNamed(st: State, body: (caps: Cap[]) => G): string {
  const name = fresh(st, "p")
  const caps: Cap[] = []
  const g = body(caps)
  const vars = varsOf(caps, always(g))
  const conds = st.r.chance(0.6) ? Array.from({ length: 1 + st.r.int(2) }, () => withMessage(st, boolExpr(st, vars, 2))) : []
  st.patterns.set(name, { g, plain: caps.length === 0 && conds.length === 0 })
  st.lines.push(`pattern ${name} = ${print(g)}${conds.length > 0 ? `\n  where ${conds.join(",\n    ")}` : ""}`)
  return name
}

/** Uppercase letters only, never empty. */
const upperRun = (st: State): G => st.r.pick<G>([UPPER, count(UPPER, 1, 3), count(UPPER, 3, 3), { k: "seq", items: [{ k: "range", lo: "A", hi: "C" }, { k: "opt", p: UPPER }] }])

/** The first part of a tag: uppercase letters, never empty; in a named pattern or a capture now and then. */
function tagHead(st: State, caps: Cap[]): G {
  const { r } = st
  switch (r.int(7)) {
    case 0: return UPPER
    case 1: return { k: "range", lo: "A", hi: "C" }
    case 2: return lit(r.pick(["E", "EU", "USD", "X"]))
    case 3: return count(UPPER, 1 + r.int(2), r.pick([null, 3]))
    case 4: return { k: "alt", items: [lit("A"), lit("B"), lit("ZZ")] }
    case 5: return { k: "ref", name: tagNamed(st, (cs) => (r.chance(0.6) ? textCapture(st, cs, upperRun(st)) : upperRun(st))) }
    default: return textCapture(st, caps, upperRun(st))
  }
}

/** Digits after the head, perhaps none: counted, an integer capture (its range checked after the match), or a named pattern. */
function tagDigits(st: State, caps: Cap[]): G | undefined {
  const { r } = st
  switch (r.int(5)) {
    case 0: return undefined
    case 1: return count(DIGIT, r.int(2), 1 + r.int(3))
    case 2: return digitCapture(st, caps)
    case 3: return { k: "ref", name: tagNamed(st, (cs) => (r.chance(0.7) ? digitCapture(st, cs) : count(DIGIT, 1, 2))) }
    default: return { k: "opt", p: count(DIGIT, 2, 2) }
  }
}

/** Lowercase letters after the digits, perhaps none. */
function tagLower(st: State, caps: Cap[]): G | undefined {
  const { r } = st
  switch (r.int(5)) {
    case 0: return undefined
    case 1: return count(LOWER, 0, 2)
    case 2: return { k: "opt", p: textCapture(st, caps, count(LOWER, 1, 2)) }
    case 3: return { k: "ref", name: tagNamed(st, (cs) => (r.chance(0.5) ? textCapture(st, cs, LOWER) : LOWER)) }
    default: return { k: "opt", p: LOWER }
  }
}

/** The end of a tag: `_` and more, perhaps nothing. */
const tagTail = (st: State): G | undefined =>
  st.r.pick<G | undefined>([undefined, { k: "opt", p: { k: "seq", items: [lit("_"), count(ALNUM, 0, 3)] } }, { k: "seq", items: [lit("_"), DIGIT] }])

/** Something that makes a tag pattern accept a text that isn't a tag (rule-invalid): an empty head, a lowercase head, a `-`, a blank. */
const notTag = (st: State, items: readonly G[]): G[] =>
  st.r.pick<G[]>([
    [{ k: "opt", p: UPPER }, ...items.slice(1)],
    [LOWER, ...items.slice(1)],
    [...items, lit(st.r.pick(["-", " ", "é"]))],
    [lit(""), ...items.slice(1)],
  ])

/**
 * A tag clause's pattern: a head of uppercase letters, then digits, lowercase letters and a tail of `_` and
 * more, in that order, so that it accepts only tags (`[A-Z][A-Za-z0-9_]*`, never empty) and is mostly
 * unambiguous. Now and then its parts are put in reverse (perhaps ambiguous, perhaps not only tags) or broken.
 */
function tagPattern(st: State): G {
  const caps: Cap[] = []
  const parts = [tagHead(st, caps), tagDigits(st, caps), tagLower(st, caps), tagTail(st)].filter((g): g is G => g !== undefined)
  const items = st.r.chance(0.05) ? notTag(st, parts) : st.r.chance(0.05) ? [...parts].reverse() : parts
  return items.length === 1 ? items[0]! : { k: "seq", items }
}

/**
 * A type with a tag clause, on `< >` or `closed < A | B >`; its cases are `@TYPE` lines, tags the pattern
 * (probably) accepts, near misses, the empty text and a long text (no length first), and one `TYPE` line, a value
 * with a payload, which the tag clause rejects.
 */
function genTagType(st: State, k: number, cases: { type: string; s: string }[]): void {
  const { r } = st
  const name = `C${k}`
  const g = tagPattern(st)
  const shape = r.chance(0.5) ? "< >" : "closed < A | B >"
  st.lines.push(`type ${name} = ${shape}\n  by "generated"\n  where ${suffix(st, `tag is ${print(g)}`, maybeMessage(st))}\n  ok A\n  bad B`)
  const samples = Array.from({ length: 4 }, () => sample(st, g))
  const tags = [...samples, ...samples.map((s) => nearMiss(st, s)), "", "a", r.pick(["A", "Z", "_", "1"]).repeat(1 + r.int(300))]
  for (const s of tags) cases.push({ type: `@${name}`, s })
  cases.push({ type: name, s: samples[0]! })
}

/** A definition at one of the limits, on one side of it or the other. */
function edge(st: State): void {
  const { r } = st
  const over = r.chance(0.5) ? 1 : 0
  const name = fresh(st, "e")
  const caps = (n: number) => Array.from({ length: n }, (_, i) => `{${name}c${i}: "a"}`).join(" ")
  const type = (n: string, is: string) => `type ${n} = closed < ${n} String >\n  by "generated"\n  where ${n}(s):\n    s is ${is} otherwise "m"\n  ok ${n}("x")\n  bad ${n}("y")`
  switch (r.int(25)) {
    // What has no effect: `p*0` and `p*0..0` of a larger part, at the load budget or one entry over (2002 nodes, 1000
    // positions and runs; z fills the rest), an argument that no result needs, definitions that nothing uses.
    case 24: return void st.lines.push(r.pick([
      `pattern ${name}z = ""*${459_700 + r.int(100)}\n\n${type(`${name}T`, `("a"*1000)${r.pick(["*0", "*0..0"])}`)}`,
      type(`${name}T`, `(${r.pick([`"a"*${r.int(300)}`, '("a" | "b"*)*1..', "digit*", `"${"ab".repeat(r.int(100))}"`])})${r.pick(["*0", "*0..0"])} "x"`),
      `fn ${name}f(${name}a, ${name}b) = ${name}b\n\n${type(`${name}T`, '"x"').replace(' otherwise "m"', ` otherwise "m",\n    ${name}f(len(s)${" + 1".repeat(r.int(50))}, ${name}f(2, 3)) == 3 otherwise "n"`)}`,
      `pattern ${name} = {${name}x: "a"* } where len(${name}x) > 0\n\nchars ${name}c = "a" | digit | "é"`,
      `type ${name}E = {}\n\ntype ${name}G a = { ...${name}E, x: a, ...${name}E }\n\ntype ${name}I = ${name}G Int`,
    ]))
    // `import` ends a named pattern (its body or its conditions) and a type's examples: the file loads.
    case 21: {
      const imp = r.pick(["import std/time (Date)", "import std/time (Date, Time)", "import @haus-fmt/money@1 (Currency)", "import ./common (Thing)"])
      return void st.lines.push(r.pick([
        `pattern ${name} = "a"\n${imp}`,
        `pattern ${name} = "a" | "b" ${imp}`,
        `pattern ${name} = {${name}x: lower} where len(${name}x) == 1 otherwise "m"\n${imp}`,
        `pattern ${name} = "a" where 1 == 1,\n${imp}`,
        `${type(`${name}T`, '"x"')}\n${imp}`,
      ]))
    }
    // `import` is no name: schema-syntax.
    case 22: return void st.lines.push(r.pick([
      `pattern import = "a"`, `chars import = "a"`, `fn import() = 1`, `pattern ${name} = {import: "a"}`, `pattern ${name} = "a" import`,
    ]))
    // A tag clause's named patterns' conditions count toward the 4096 nodes: 4004 + 92 nodes, or one more.
    case 23: {
      const big = `pattern ${name}b = {${name}c: upper} where len(${name}c)${" + -1".repeat(2000)} > 0 otherwise "m"`
      const set = `pattern ${name}l = {${name}d: upper} where 0 in {0${Array.from({ length: 89 + over }, (_, i) => `, ${i + 1}`).join("")}} otherwise "n"`
      return void st.lines.push(`${big}\n\n${set}\n\ntype C${name} = < >\n  by "generated"\n  where tag is ${name}b ${name}l otherwise "t"\n  ok AB\n  bad Ab`)
    }
    // Negative literals: `-5` is one node and no level, `-x` and `-(5)` a unary minus (two nodes, a level). Exactly at a
    // limit, or one over.
    case 20: {
      const cond = r.pick([
        // `len(s) + -1 + … < 0`: 2 + 2n + 2 nodes.
        `len(s)${" + -1".repeat(2046 + over)} < 0`,
        // `len(s) + -len(s) + … < 1`: 2 + 4n + 2 nodes.
        `len(s)${" + -len(s)".repeat(1023 + over)} < 1`,
        // `0 in {0, -1, …}` with n literals: n + 2 nodes.
        `0 in {0${Array.from({ length: 4093 + over }, (_, i) => `, -${i + 1}`).join("")}}`,
        // Parentheses around a negative literal, or around `-(5)`: 128 levels, or 129.
        `len(s) > ${"(".repeat(128 + over)}-5${")".repeat(128 + over)}`,
        `len(s) > ${"(".repeat(126 + over)}-(5)${")".repeat(126 + over)}`,
      ])
      return void st.lines.push(type(`${name}T`, '"x"').replace(' otherwise "m"', ` otherwise "m",\n    ${cond} otherwise "n"`))
    }
    // A call whose parameter the body doesn't use: its argument counts once, as written, at the edge of a limit.
    case 19: {
      const fn = `fn ${name}f(${name}a) = 1 > 0`
      const arg = r.pick([
        // Nodes: `1 > 0` is 3, `0 in {1, …, n}` is n + 2: 4096 in all, or one more.
        `0 in {${Array.from({ length: 4091 + over }, (_, i) => i + 1).join(", ")}}`,
        // Nesting: the call is a level, each group one more: 128, or 129.
        `${"(".repeat(127 + over)}1${")".repeat(127 + over)}`,
        // `-(` is two levels: 63 of them and the inner groups.
        `${"-(".repeat(63)}${"(".repeat(1 + over)}1${")".repeat(64 + over)}`,
      ])
      return void st.lines.push(`${fn}\n\n${type(`${name}T`, '"x"').replace(' otherwise "m"', ` otherwise "m",\n    ${name}f(${arg}) otherwise "n"`)}`)
    }
    // A call whose parameter the body doesn't use: its argument is checked where it is written all the same.
    case 18: {
      const x = `${name}x`
      const arg = r.pick([
        // A capture that may be absent (`has` doesn't narrow): rule-invalid.
        `${15 + r.int(5)} + ${x}`, x, `(if has(${x}) then ${x} else 0)`,
        // Kinds, an unknown name: rule-invalid.
        `len(s) + "a"`, `"a" * 2`, `len(${quote(r.pick(LITS))} + 1)`, `${name}y`, `len(${name}y)`,
        // Fine.
        `${x} ?? 0`, `len(s) + (${x} ?? 1)`, `len(s) > 2`,
      ])
      const fn = `fn ${name}f(${name}a) = ${r.pick(["0 mod 1 >= 18", "1 > 0", "len(\"ab\") == 2"])}`
      return void st.lines.push(`${fn}\n\n${type(`${name}T`, `{${x}: digit*1..3 in 8..116}?`).replace(' otherwise "m"', ` otherwise "m",\n    ${name}f(${arg}) otherwise "n"`)}`)
    }
    // A named pattern exactly 128 levels deep loads; its use is one level more.
    case 12: {
      const deep = `pattern ${name} = ${"(".repeat(128)}"x"${")".repeat(128)}`
      return void st.lines.push(over ? `${deep}\n\n${type(`${name}U`, name)}` : deep)
    }
    // A rule on `closed < >`: rule-invalid.
    case 13: return void st.lines.push(`type C${name} = closed < >\n  by "generated"\n  where ${r.chance(0.5) ? `C${name}(s): s is "a"` : "tag is upper*3"}\n  ok C${name}("a")\n  bad C${name}("b")`)
    // A name defined twice: rule-invalid.
    case 14: return void st.lines.push(r.pick([`pattern ${name} = "a"\n\npattern ${name} = "b"`, `chars ${name} = "a"\n\npattern ${name} = "b"`, `${type(`${name}T`, '"x"')}\n\n${type(`${name}T`, '"y"')}`]))
    // A `chars` item longer than one character: rule-invalid.
    case 15: return void st.lines.push(`chars ${name} = "ab" | digit`)
    // A pattern or character set name as a capture's or a parameter's name: schema-syntax.
    case 16: return void st.lines.push(r.pick([`pattern ${name} = "a"\n\npattern ${name}q = {${name}: "x"}`, `chars ${name} = "a"\n\nfn ${name}f(${name}) = ${name} + 1`]))
    // A named pattern with conditions beside an empty branch: the reading decides whether they run, so ambiguous.
    case 17: return void st.lines.push(`pattern ${name} = "" where 1 == 1\n\n${type(`${name}A`, `(${name} | "")`)}`)
    // A chain of references, each a level of nesting (128 at most).
    case 7: return void st.lines.push([`pattern ${name}0 = "a"`, ...Array.from({ length: 128 + over }, (_, i) => `pattern ${name}${i + 1} = ${name}${i}`)].join("\n\n"))
    // A chain of calls: a call is one level with its arguments, an argument stands at its parameter's place, so with
    // `f0(x) = x`, `f_k(a)` is k + 1 levels plus a's. Exactly 128, or 129.
    case 8: {
      const parens = 1 + r.int(100)
      const [arg, depth] = r.pick([
        ["1", 0],
        ["len(s)", 1],
        [`${"(".repeat(parens)}len(s)${")".repeat(parens)}`, parens + 1],
      ] as const)
      const top = 127 + over - depth
      return void st.lines.push([`fn ${name}0(x) = x`, ...Array.from({ length: top }, (_, i) => `fn ${name}${i + 1}(x) = ${name}${i}(x)`), `type ${name}T = closed < ${name}T String >\n  by "generated"\n  where ${name}T(s):\n    ${name}${top}(${arg}) + len(s) > 1 otherwise "m"\n  ok ${name}T("aa")\n  bad ${name}T("")`].join("\n\n"))
    }
    // A rule on a parenthesised variant: rule-invalid.
    case 9: return void st.lines.push(`type ${name}P = (closed < ${name}P String >)\n  by "generated"\n  where ${name}P(s):\n    s is "a" otherwise "m"\n  ok ${name}P("a")\n  bad ${name}P("b")`)
    // A number with a leading zero, in a count or a range: schema-syntax.
    case 10: return void st.lines.push(r.chance(0.5) ? `pattern ${name} = "a"*0${1 + r.int(9)}` : `pattern ${name} = {${name}n: digit in 0${r.int(9)}..9}`)
    // A named pattern with 32 captures and a condition: its marker is the 33rd.
    case 11: return void st.lines.push(`pattern ${name} = ${caps(31 + over)}\n  where len(${name}c0) == 1 otherwise "m"`)
    case 0: return void st.lines.push(`pattern ${name} = {${name}x: "a"} "b"*${255 + over}`)
    case 1: return void st.lines.push(`pattern ${name} = ("a"*255)*4 "b"*${4 + over}`)
    case 2: return void st.lines.push(`pattern ${name} = ${caps(32 + over)}`)
    case 3: return void st.lines.push(`pattern ${name} = ${"(".repeat(128 + over)}"a"${")".repeat(128 + over)}`)
    case 4: return void st.lines.push(`pattern ${name} = (("" "")*255)*${128 + over}`)
    case 5: return void st.lines.push(`pattern ${name} = "a"*${255 + over}`)
    default: return void st.lines.push(`pattern ${name} = {${name}d: digit*${18 + over} in 0..9}`)
  }
}

/** A name that a definition can't have: a word of the language, a built-in character set, `_`. */
function badName(st: State): void {
  const { r } = st
  const w = r.pick([...WORDS, "import", "_", "digit", "alnum"])
  st.lines.push(r.pick([`pattern ${w} = "a"`, `chars ${w} = "a"`, `fn ${w}() = 1`, `pattern q${st.names++} = {${w}: "a"}`]))
}

/** One random file: definitions in order, its test cases, and, in the reference's scope, its meaning. */
export function generateFile(r: Rng): GenFile {
  const ref = r.chance(0.5)
  const st: State = { r, ref, classes: new Map(), patterns: new Map(), fns: [], lines: [], msg: 0, names: 0 }
  const cases: { type: string; s: string }[] = []
  const refTypes: RefType[] = []
  const refPatterns: RP[] = []
  let types = 0
  for (let n = 2 + r.int(6); n > 0; n--) {
    const x = r.int(10)
    if (x < 2) genClass(st)
    else if (x < 4) {
      genNamed(st)
      if (ref) refPatterns.push(resolveRef(st, [...st.patterns.values()].at(-1)!.g))
    } else if (x < 5 && !ref) genFn(st)
    // Tag clauses are outside the reference's meaning.
    else if (!ref && r.chance(0.25)) genTagType(st, types++, cases)
    else genType(st, types++, cases, refTypes)
  }
  if (types === 0) genType(st, types++, cases, refTypes)
  if (!ref) {
    // Functions no rule calls stay, sometimes: an error of the file.
    if (r.chance(0.08)) edge(st)
    if (r.chance(0.02)) badName(st)
  }
  let text = st.lines.join("\n\n") + "\n"
  if (!ref && r.chance(0.03)) {
    // A syntax error, perhaps: a character removed or one inserted.
    const at = r.int(text.length)
    text = r.chance(0.5) ? text.slice(0, at) + text.slice(at + 1) : text.slice(0, at) + r.pick(["(", ")", "{", "}", '"', ",", "|", "*", "..", " "]) + text.slice(at)
    return { text, cases: [] }
  }
  return { text, cases, ...(ref ? { ref: { patterns: refPatterns, types: refTypes } } : {}) }
}
