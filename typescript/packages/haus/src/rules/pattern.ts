/**
 * The rule language's patterns (spec/rules.md §5, §9.2, §9.6).
 *
 * A pattern is a regular expression over code points with captures. It is
 * compiled to a Glushkov position automaton whose edges carry capture tags,
 * checked for ambiguity (two different paths for one text), and matched in
 * one pass with a set of live positions, each with its capture offsets.
 */

import { run, sub, type Task } from "./syntax.js"

/** A set of code points: sorted, disjoint, inclusive ranges. */
export type Range = readonly [number, number]

export type Pat =
  | { readonly k: "chars"; readonly ranges: readonly Range[] }
  | { readonly k: "seq"; readonly items: readonly Pat[] } // the empty sequence is ε
  | { readonly k: "alt"; readonly items: readonly Pat[] }
  | { readonly k: "opt"; readonly p: Pat }
  | { readonly k: "rep"; readonly p: Pat; readonly min: number; readonly max: number | undefined }
  | { readonly k: "cap"; readonly slot: number; readonly p: Pat }

// ── building ─────────────────────────────────────────────────

export const chars = (...ranges: Range[]): Pat => ({ k: "chars", ranges })
export const seq = (...items: Pat[]): Pat => (items.length === 1 ? items[0]! : { k: "seq", items })
export const alt = (...items: Pat[]): Pat => (items.length === 1 ? items[0]! : { k: "alt", items })
export const opt = (p: Pat): Pat => ({ k: "opt", p })
export const rep = (p: Pat, min: number, max: number | undefined): Pat => ({ k: "rep", p, min, max })
export const star = (p: Pat): Pat => rep(p, 0, undefined)
export const cap = (slot: number, p: Pat): Pat => ({ k: "cap", slot, p })
/** The empty literal `""`: a node of its own, counted by `nodes` (rules.md §7.2). */
export const EPS: Pat = { k: "seq", items: [] }
export const text = (s: string): Pat => (s === "" ? EPS : seq(...[...s].map((c) => chars([c.codePointAt(0)!, c.codePointAt(0)!]))))
/** A character set: a set of code points, one position; its ranges sorted and merged. */
export const charClass = (ranges: readonly Range[]): Pat =>
  chars(...[...ranges].sort((a, b) => a[0] - b[0]).reduce<Range[]>((out, [lo, hi]) => {
    const last = out[out.length - 1]
    if (last !== undefined && lo <= last[1] + 1) out[out.length - 1] = [last[0], Math.max(last[1], hi)]
    else out.push([lo, hi])
    return out
  }, []))

const r = (a: string, b: string): Range => [a.codePointAt(0)!, b.codePointAt(0)!]
export const CLASSES: Readonly<Record<string, readonly Range[]>> = {
  digit: [r("0", "9")],
  upper: [r("A", "Z")],
  lower: [r("a", "z")],
  alpha: [r("A", "Z"), r("a", "z")],
  alnum: [r("0", "9"), r("A", "Z"), r("a", "z")],
}

// ── measures, computed without expanding (memoised: patterns are DAGs) ──

/**
 * A measure of patterns: memoised (patterns are DAGs) and run on an explicit stack (`run`), since a pattern
 * nests as deep as its rule. `task` is the measure as a task, for another measure or pass to ask for.
 */
const measure = <T>(f: (p: Pat, self: (q: Pat) => Task<T>) => Task<T>): ((p: Pat) => T) & { readonly task: (p: Pat) => Task<T> } => {
  const cache = new WeakMap<Pat, T>()
  function* self(p: Pat): Task<T> {
    const hit = cache.get(p)
    if (hit !== undefined) return hit
    const v = yield* f(p, self)
    cache.set(p, v)
    return v
  }
  return Object.assign((p: Pat): T => run(self(p)), { task: self })
}

/** Positions after expanding counts: the size of the automaton. */
export const positions = measure<number>(function* (p, self): Task<number> {
  switch (p.k) {
    case "chars": return 1
    case "seq": case "alt": {
      let n = 0
      for (const q of p.items) n += yield* sub(self(q))
      return n
    }
    case "opt": case "cap": return yield* sub(self(p.p))
    case "rep": return (yield* sub(self(p.p))) * (p.max ?? p.min + 1)
  }
})

/** Nodes after expanding counts, for the 65,536 limit: character positions and empty literals `""`. */
export const nodes = measure<number>(function* (p, self): Task<number> {
  if (p === EPS) return 1
  switch (p.k) {
    case "chars": return 1
    case "seq": case "alt": {
      let n = 0
      for (const q of p.items) n += yield* sub(self(q))
      return n
    }
    case "opt": case "cap": return yield* sub(self(p.p))
    case "rep": return (yield* sub(self(p.p))) * (p.max ?? p.min + 1)
  }
})

/** A length times a count, exactly: `p*0` reads only the empty text, whatever p reads (Infinity × 0 is 0, not NaN). */
const times = (length: number, count: number) => (count === 0 ? 0 : length * count)

/** Shortest and longest text (Infinity when unbounded). */
export const lengths = measure<readonly [number, number]>(function* (p, self): Task<readonly [number, number]> {
  switch (p.k) {
    case "chars": return [1, 1]
    case "seq": {
      let [a, b] = [0, 0]
      for (const q of p.items) {
        const [c, d] = yield* sub(self(q))
        a += c
        b += d
      }
      return [a, b]
    }
    case "alt": {
      let [a, b] = [Infinity, 0]
      for (const q of p.items) {
        const [c, d] = yield* sub(self(q))
        a = Math.min(a, c)
        b = Math.max(b, d)
      }
      return [a, b]
    }
    case "opt": return [0, (yield* sub(self(p.p)))[1]]
    case "cap": return yield* sub(self(p.p))
    case "rep": {
      const [a, b] = yield* sub(self(p.p))
      return [a * p.min, p.max === undefined ? (b === 0 ? 0 : Infinity) : times(b, p.max)]
    }
  }
})

/** Bounds from `len(c) <= n` on a capture spanning a named pattern or a clause's `is` (length first). */
export const declaredMax = new WeakMap<Pat, number>()
/** The hidden captures that mark where a named pattern with conditions took part: not syntax, so transparent here. */
export const markers = new WeakSet<Pat>()

/**
 * The longest text that can pass (rules.md §9.2, step 1): a declared
 * bound, carried through sequence, alternation, options, bounded counts and
 * captures; not through `p*` or `p*n..`, where it is the longest text.
 */
export const boundedMax = measure<number>(function* (p, self): Task<number> {
  const own = declaredMax.get(p) ?? Infinity
  switch (p.k) {
    case "chars": return Math.min(own, 1)
    case "seq": {
      let n = 0
      for (const q of p.items) n += yield* sub(self(q))
      return Math.min(own, n)
    }
    case "alt": {
      let n = 0
      for (const q of p.items) n = Math.max(n, yield* sub(self(q)))
      return Math.min(own, n)
    }
    case "opt": case "cap": return Math.min(own, yield* sub(self(p.p)))
    case "rep": return Math.min(own, p.max === undefined ? (yield* sub(lengths.task(p)))[1] : times(yield* sub(self(p.p)), p.max))
  }
})

/** Whether every text of the pattern is ASCII digits. */
export const onlyDigits = measure<boolean>(function* (p, self): Task<boolean> {
  switch (p.k) {
    case "chars": return p.ranges.every(([a, b]) => a >= 0x30 && b <= 0x39)
    case "seq": case "alt": {
      for (const q of p.items) if (!(yield* sub(self(q)))) return false
      return true
    }
    case "opt": case "cap": case "rep": return yield* sub(self(p.p))
  }
})

// ── the position automaton ──────────────────────────────────

/** Capture tags: index `2·slot` opens, `2·slot + 1` closes, at the current offset. */
type Tags = readonly number[]
interface Entry { readonly pos: number; readonly tags: Tags }
interface Frag { readonly first: readonly Entry[]; readonly last: readonly Entry[]; readonly empty: readonly Tags[] }
export interface Edge { readonly to: number; readonly tags: Tags }

export interface Automaton {
  /** States: 0 is the start, 1… are positions. `classes[q]` is what position q reads. */
  readonly classes: readonly (readonly Range[])[]
  readonly edges: readonly (readonly Edge[])[]
  /** Tags to run when the text ends in that state; empty if it can't end there. */
  readonly final: readonly (readonly Tags[])[]
  /** Atom boundaries: atom i is [bounds[i], bounds[i+1]). */
  readonly bounds: readonly number[]
  readonly atoms: number
  /**
   * The edges taken from state p on a code point of atom t, as flat arrays:
   * `dst[j]` and `tagsAt[j]` (undefined for none) for j in [off[p·atoms + t], off[p·atoms + t + 1]).
   */
  readonly off: Int32Array
  readonly dst: Int32Array
  readonly tagsAt: readonly (Tags | undefined)[]
  /** The atom of each ASCII code point, -1 for none. */
  readonly ascii: Int16Array
  readonly width: number
  readonly maxLength: number
  /** Every state has at most one edge per atom: one path, matched without a set of live states. */
  readonly deterministic: boolean
  /** With captures, not deterministic: the longest text (code points) matched by sets of states, its steps kept. */
  readonly trailMax: number
  /** The sets of live states that matches have reached so far, and the steps between them. */
  readonly subsets: Subsets
  /** Scratch space of `match`, reused between calls. */
  readonly scratch: Scratch
}

/**
 * The sets of states a text can reach (a DFA), built while matching as texts need them: set 0 is the start
 * state alone, `end[d]` the index in set d of the state that can end the text (-1 for none). At `d·atoms + t`,
 * for set d and atom t: `next`, the set a code point of atom t leads to (-1 for none, -2 while not built), and
 * `step`, the step it takes, -1 when silent. A step keeps, for each state of the set it reaches, the state of set
 * d it came from (its index there) and the edge it came by: an unambiguous pattern has one path for a text it
 * accepts, which these give back from the end. A step is silent when each state came from the state at its own
 * index by an edge without tags: the path goes through it unchanged. At most `SUBSET_CELLS` states, edges and
 * table cells are kept in all; past that a match goes state by state.
 */
interface Subsets {
  readonly sets: Int32Array[]
  readonly end: number[]
  next: Int32Array
  step: Int32Array
  readonly steps: SubsetStep[]
  readonly ids: Map<string, number>
  cells: number
}
interface SubsetStep { readonly from: Int32Array; readonly edge: Int32Array }
const SUBSET_CELLS = 1 << 16
/** The longest text (in code points) matched with captures by sets of states: its steps are kept, one per code point. */
const TRAIL = 4096
/** A match by sets of states with captures: the step taken at each code point that isn't silent, and its offset. */
interface Trail { readonly steps: Int32Array; readonly offsets: Int32Array }
/**
 * Capture offsets: `[2·slot]` where a capture starts, `[2·slot + 1]` where it ends, -1 if it took no part.
 * What `match` gives is its automaton's scratch, valid until the next match on that automaton.
 */
export type Caps = Int32Array
/**
 * The live states of a match, and their capture vectors: vector v is `pool[v·width, (v + 1)·width)`. Each vector
 * belongs to exactly one live state; a state with two successors gives copies to all but one, the vector of a
 * state without one, or of a path that met another, goes back to `free`. Live vectors are at most twice the states.
 */
interface Scratch {
  readonly cur: Int32Array
  readonly next: Int32Array
  readonly curVec: Int32Array
  readonly nextVec: Int32Array
  readonly mark: Int32Array
  readonly pool: Int32Array
  readonly free: Int32Array
  /** The match's capture offsets. */
  readonly caps: Caps
  /** Made at the first match by sets of states with captures. */
  trail: Trail | undefined
  stamp: number
}
const scratchFor = (n: number, w: number): Scratch => ({
  cur: new Int32Array(n), next: new Int32Array(n), curVec: new Int32Array(n), nextVec: new Int32Array(n), mark: new Int32Array(n),
  pool: new Int32Array(w === 0 ? 0 : 2 * n * w), free: new Int32Array(w === 0 ? 0 : 2 * n), caps: new Int32Array(w).fill(-1), trail: undefined, stamp: 0,
})

const keyOf = (pos: number, tags: Tags) => `${pos}|${tags.join(",")}`

/**
 * Entries without duplicates, at most two readings per position: two are
 * enough to show ambiguity, and the bound keeps hostile patterns from
 * multiplying readings.
 */
const union = (...lists: (readonly Entry[])[]): Entry[] => {
  const per = new Map<number, Tags[]>()
  const out: Entry[] = []
  for (const list of lists) for (const e of list) {
    const seen = per.get(e.pos)
    if (seen === undefined) per.set(e.pos, [e.tags])
    else if (seen.length >= 2 || seen.some((t) => sameTags(t, e.tags))) continue
    else seen.push(e.tags)
    out.push(e)
  }
  return out
}
const sameTags = (a: Tags, b: Tags) => a.length === b.length && a.every((t, i) => t === b[i])
const unionTags = (...lists: (readonly Tags[])[]): Tags[] => {
  const seen = new Map<string, Tags>()
  for (const t of lists.flat()) if (seen.size < 2) seen.set(t.join(","), t)
  return [...seen.values()]
}
const before = (tags: Tags, es: readonly Entry[]) => es.map((e) => ({ pos: e.pos, tags: [...tags, ...e.tags] }))
const after = (es: readonly Entry[], tags: Tags) => es.map((e) => ({ pos: e.pos, tags: [...e.tags, ...tags] }))

/** `p*n..m` as n copies and m − n nested options; `p*n..` as n copies and a star. */
const expand = (p: Pat & { k: "rep" }): Pat => {
  const copies = Array.from({ length: p.min }, () => p.p)
  if (p.max === undefined) return seq(...copies, { k: "rep", p: p.p, min: 0, max: undefined })
  const nest = (k: number): Pat => (k === 0 ? seq() : opt(seq(p.p, nest(k - 1))))
  return seq(...copies, nest(p.max - p.min))
}

export function automaton(pattern: Pat, slots: number): Automaton {
  const classes: (readonly Range[])[] = [[]]
  const edges: Edge[][] = [[]]
  const edgeKeys: Set<string | number>[] = [new Set()]
  const link = (from: readonly Entry[], to: readonly Entry[]) => {
    for (const a of from) for (const b of to) {
      const tags = a.tags.length + b.tags.length === 0 ? a.tags : [...a.tags, ...b.tags]
      const key = tags.length === 0 ? b.pos : keyOf(b.pos, tags)
      if (edgeKeys[a.pos]!.has(key)) continue
      edgeKeys[a.pos]!.add(key)
      edges[a.pos]!.push({ to: b.pos, tags })
    }
  }
  const build = (p: Pat): Frag => {
    switch (p.k) {
      case "chars": {
        const pos = classes.push(p.ranges) - 1
        edges.push([])
        edgeKeys.push(new Set())
        const e = [{ pos, tags: [] }]
        return { first: e, last: e, empty: [] }
      }
      case "seq": return p.items.map(build).reduce((a, b) => {
        link(a.last, b.first)
        return {
          first: union(a.first, ...a.empty.map((t) => before(t, b.first))),
          last: union(b.last, ...b.empty.map((t) => after(a.last, t))),
          empty: unionTags(a.empty.flatMap((s) => b.empty.map((t) => [...s, ...t]))),
        }
      }, { first: [], last: [], empty: [[]] } as Frag)
      case "alt": {
        const fs = p.items.map(build)
        return { first: union(...fs.map((f) => f.first)), last: union(...fs.map((f) => f.last)), empty: unionTags(...fs.map((f) => f.empty)) }
      }
      case "opt": {
        const f = build(p.p)
        return { first: f.first, last: f.last, empty: unionTags(f.empty, [[]]) }
      }
      case "cap": {
        const f = build(p.p)
        const [open, close] = [2 * p.slot, 2 * p.slot + 1]
        return { first: before([open], f.first), last: after(f.last, [close]), empty: f.empty.map((t) => [open, ...t, close]) }
      }
      case "rep": {
        if (p.min !== 0 || p.max !== undefined) return build(expand(p))
        const f = build(p.p)
        link(f.last, f.first)
        return { first: f.first, last: f.last, empty: [[]] }
      }
    }
  }
  const top = build(pattern)
  link([{ pos: 0, tags: [] }], top.first)
  const final: Tags[][] = classes.map(() => [])
  for (const e of top.last) final[e.pos]!.push(e.tags)
  final[0] = [...top.empty]
  const bounds = [...new Set(classes.flat().flatMap(([a, b]) => [a, b + 1]))].sort((a, b) => a - b)
  const atomsOf = (rs: readonly Range[]) =>
    rs.flatMap(([a, b]) => bounds.flatMap((lo, i) => (lo >= a && lo <= b && i < bounds.length - 1 ? [i] : [])))
  const atomSets = classes.map(atomsOf)
  // The edges of each (state, atom), flat: counted, then placed.
  const atoms = Math.max(0, bounds.length - 1)
  const off = new Int32Array(classes.length * atoms + 1)
  edges.forEach((es, p) => es.forEach((e) => atomSets[e.to]!.forEach((t) => off[p * atoms + t + 1]!++)))
  for (let k = 1; k < off.length; k++) off[k]! += off[k - 1]!
  const dst = new Int32Array(off[off.length - 1]!)
  const tagsAt: (Tags | undefined)[] = new Array(dst.length)
  const fill = off.slice(0, -1)
  edges.forEach((es, p) => es.forEach((e) => atomSets[e.to]!.forEach((t) => {
    const j = fill[p * atoms + t]!++
    dst[j] = e.to
    tagsAt[j] = e.tags.length === 0 ? undefined : e.tags
  })))
  const ascii = Int16Array.from({ length: 128 }, (_, c) => atomOf(bounds, c))
  const width = 2 * slots
  const deterministic = off.every((o, k) => k === 0 || o - off[k - 1]! <= 1)
  const maxLength = lengths(pattern)[1]
  const subsets: Subsets = {
    sets: [Int32Array.of(0)], end: [final[0]!.length > 0 ? 0 : -1], next: new Int32Array(atoms).fill(-2), step: new Int32Array(atoms), steps: [],
    ids: new Map([["0", 0]]), cells: 1 + 2 * atoms,
  }
  const trailMax = width > 0 && !deterministic ? Math.min(maxLength, TRAIL) : 0
  return {
    classes, edges, final, bounds, atoms, off, dst, tagsAt, ascii, width, maxLength, deterministic, trailMax, subsets, scratch: scratchFor(classes.length, width),
  }
}

/** The atom of a code point, or -1 if no position's set has it. */
const atomOf = (bounds: readonly number[], c: number): number => {
  let lo = 0
  let hi = bounds.length - 1
  if (hi < 1 || c < bounds[0]! || c >= bounds[hi]!) return -1
  while (hi - lo > 1) {
    const mid = (lo + hi) >> 1
    if (c >= bounds[mid]!) lo = mid
    else hi = mid
  }
  return lo
}

// ── ambiguity ────────────────────────────────────────────────

/** Rows of bits over the states, 32 to a word: row r is `bits[r·words, (r + 1)·words)`. */
interface Rows { readonly words: number; readonly bits: Int32Array }
const rowsOf = (count: number, n: number): Rows => {
  const words = (n + 31) >>> 5
  return { words, bits: new Int32Array(count * words) }
}
const setBit = (r: Rows, row: number, i: number) => {
  r.bits[row * r.words + (i >>> 5)]! |= 1 << (i & 31)
}

/** The smallest code point of two sets (sorted, disjoint ranges), or undefined if they don't meet. */
const meet = (a: readonly Range[], b: readonly Range[]): number | undefined => {
  for (let i = 0, j = 0; i < a.length && j < b.length; ) {
    const [lo, hi] = [Math.max(a[i]![0], b[j]![0]), Math.min(a[i]![1], b[j]![1])]
    if (lo <= hi) return lo
    if (a[i]![1] < b[j]![1]) i++
    else j++
  }
  return undefined
}

/**
 * For each position, the row of the positions whose sets meet its own: one row per distinct set, `of[x]` the
 * row of position x. Built from the alphabet cut into atoms (`bounds`, the boundaries of the sets): the row of
 * a set is the union of the rows of its atoms, and an atom's row the positions whose sets hold it.
 */
function meetRows(classes: readonly (readonly Range[])[], bounds: readonly number[]): { readonly meets: Rows; readonly of: Int32Array } {
  const n = classes.length
  const ids = new Map<string, number>()
  const sets: (readonly Range[])[] = []
  const members: number[][] = []
  const of = new Int32Array(n)
  for (let x = 1; x < n; x++) {
    const key = classes[x]!.join(";")
    let id = ids.get(key)
    if (id === undefined) {
      id = sets.push(classes[x]!) - 1
      ids.set(key, id)
      members.push([])
    }
    members[id]!.push(x)
    of[x] = id
  }
  // Each set's atoms, as spans [from, to) of atom indices: a range lo..hi is the atoms from lo's boundary to hi + 1's.
  const index = new Map(bounds.map((b, i) => [b, i]))
  const spans = sets.map((rs) => rs.map(([lo, hi]) => [index.get(lo)!, index.get(hi + 1)!] as const))
  const atoms = rowsOf(Math.max(0, bounds.length - 1), n)
  spans.forEach((ss, c) => {
    for (const [from, to] of ss) for (let t = from; t < to; t++) for (const y of members[c]!) setBit(atoms, t, y)
  })
  const meets = rowsOf(sets.length, n)
  const { words } = meets
  spans.forEach((ss, c) => {
    for (const [from, to] of ss) for (let t = from; t < to; t++) {
      for (let w = 0; w < words; w++) meets.bits[c * words + w]! |= atoms.bits[t * words + w]!
    }
  })
  return { meets, of }
}

/** The shortest way from state `from` to a state where a text may end, as code points (each the smallest of its position). */
function toEnd(a: Automaton, from: number): number[] {
  const back = new Int32Array(a.classes.length).fill(-1)
  const queue = [from]
  back[from] = from
  for (let i = 0; i < queue.length; i++) {
    const p = queue[i]!
    if (a.final[p]!.length > 0) {
      const cs: number[] = []
      for (let q = p; q !== from; q = back[q]!) cs.push(a.classes[q]![0]![0])
      return cs.reverse()
    }
    for (const { to } of a.edges[p]!) {
      if (back[to] !== -1) continue
      back[to] = p
      queue.push(to)
    }
  }
  return [] // not reached: every position lies on a text the pattern accepts
}

/**
 * A text with two different paths through the automaton, or undefined if there is none (rules.md §5.5, by the
 * method of §9.6's note). Searches the unordered pairs of states one text reaches, breadth first from the start
 * with itself, each pair once: from `(p, q)`, the pairs `(x, y)` for each target x of p and each y in
 * `targets(q) ∧ meets(x)`, 32 positions to a word. It ends at the first ambiguity: a pair of different states
 * leading into one state, or both of them where a text may end; one state with two edges to one target
 * (with different tags), or two ways to end.
 */
export function ambiguity(a: Automaton): string | undefined {
  const n = a.classes.length
  const targets = rowsOf(n, n)
  const { words, bits: rows } = targets
  const lists: Int32Array[] = []
  /** Per state, a target two of its edges lead to (with different tags), -1 for none. */
  const twice = new Int32Array(n).fill(-1)
  /** Per state, the first and last word of its row that aren't 0. */
  const [lo, hi] = [new Int32Array(n).fill(words), new Int32Array(n).fill(-1)]
  for (let p = 0; p < n; p++) {
    const list: number[] = []
    for (const { to } of a.edges[p]!) {
      const w = to >>> 5
      if ((rows[p * words + w]! & (1 << (to & 31))) !== 0) twice[p] = to
      else {
        setBit(targets, p, to)
        list.push(to)
      }
      lo[p] = Math.min(lo[p]!, w)
      hi[p] = Math.max(hi[p]!, w)
    }
    lists.push(Int32Array.from(list))
  }
  const { meets, of } = meetRows(a.classes, a.bounds)
  /** Per state, the ways a text may end there: 0, 1 or 2. */
  const ends = Uint8Array.from(a.final, (f) => f.length)
  // The pairs found in order, (xs[i], ys[i]) with x ≤ y, each with the index of the pair it was found from.
  const seen = new Uint8Array(n * n)
  const size = (n * (n + 1)) / 2
  const [xs, ys, from] = [new Int32Array(size), new Int32Array(size), new Int32Array(size)]
  from[0] = -1
  seen[0] = 1
  let count = 1
  /** The text that reaches the pair at index i, then, if given, the state `then` and on to an end. */
  const text = (i: number, then?: number) => {
    const cs: number[] = []
    for (let k = i; from[k]! >= 0; k = from[k]!) cs.push(meet(a.classes[xs[k]!]!, a.classes[ys[k]!]!)!)
    cs.reverse()
    if (then !== undefined) cs.push(a.classes[then]![0]![0], ...toEnd(a, then))
    return String.fromCodePoint(...cs)
  }
  /** A text with two readings, if one state, the pair at index i, shows one. */
  const alone = (i: number, x: number): string | undefined => (ends[x]! > 1 ? text(i) : twice[x]! >= 0 ? text(i, twice[x]!) : undefined)
  const atStart = alone(0, 0)
  if (atStart !== undefined) return atStart
  for (let i = 0; i < count; i++) {
    const p = xs[i]!
    const q = ys[i]!
    // x runs over the shorter list of targets, y over the other state's row (no arrays made per pair: the loop is hot).
    const shorter = lists[p]!.length <= lists[q]!.length
    const xList = lists[shorter ? p : q]!
    const t = shorter ? q : p
    const tRow = t * words
    const tLo = lo[t]!
    const tHi = hi[t]!
    for (let j = 0; j < xList.length; j++) {
      const x = xList[j]!
      const mRow = of[x]! * words
      for (let w = tLo; w <= tHi; w++) {
        let bits = rows[tRow + w]! & meets.bits[mRow + w]!
        while (bits !== 0) {
          const low = bits & -bits
          bits ^= low
          const y = (w << 5) | (31 - Math.clz32(low))
          if (x === y && p !== q) return text(i, x)
          const u = Math.min(x, y)
          const v = Math.max(x, y)
          if (seen[u * n + v] === 1) continue
          seen[u * n + v] = 1
          xs[count] = u
          ys[count] = v
          from[count] = i
          const found = u !== v ? (ends[u]! > 0 && ends[v]! > 0 ? text(count) : undefined) : alone(count, u)
          if (found !== undefined) return found
          count++
        }
      }
    }
  }
  return undefined
}

/** Whether every text of the automaton is a tag, `[A-Z][A-Za-z0-9_]*`: a first position reads capitals, the others tag characters. */
export function tagOnly(a: Automaton): boolean {
  const within = (rs: readonly Range[], allowed: readonly Range[]) => rs.every(([lo, hi]) => allowed.some(([a0, a1]) => lo >= a0 && hi <= a1))
  const rest: Range[] = [...CLASSES.alnum!, [0x5f, 0x5f]]
  return a.final[0]!.length === 0 && a.edges.every((es, p) => es.every((e) => within(a.classes[e.to]!, p === 0 ? CLASSES.upper! : rest)))
}

// ── matching ─────────────────────────────────────────────────

/**
 * Matches `s` in one pass: the capture offsets (UTF-16 indices, -1 when a
 * capture took no part) of the match, or undefined. Where two paths meet in
 * one position the first is kept, which in an unambiguous pattern is the only
 * one that can still reach the end. The offsets are the automaton's scratch:
 * read them before the next match on the same automaton.
 */
export function match(a: Automaton, s: string): Caps | undefined {
  if (s.length > 2 * a.maxLength) return undefined // more UTF-16 units than twice the code points
  if (a.deterministic) return onePath(a, s)
  // With captures, by sets of states when the text's code points fit the trail: the pattern's longest text, or the text's units.
  if (a.width === 0 || Math.min(a.maxLength, s.length) <= a.trailMax) {
    const caps = bySubsets(a, s)
    if (caps !== FULL) return caps
  }
  return a.width === 0 ? accepts(a, s) : withCaptures(a, s)
}

/** The atom of the code point `c`, -1 if no position reads it. */
const atomAt = (a: Automaton, c: number) => (c < 128 ? a.ascii[c]! : atomOf(a.bounds, c))
/** The code point at `i` (`codePointAt`, with a fast path for a unit that isn't a high surrogate). */
const pointAt = (s: string, i: number): number => {
  const c = s.charCodeAt(i)
  return c < 0xd800 || c > 0xdbff ? c : s.codePointAt(i)!
}
/** Every capture offset to -1 (a loop: `fill` costs more on a few elements). */
const unset = (caps: Caps): Caps => {
  for (let x = 0; x < caps.length; x++) caps[x] = -1
  return caps
}
const nextStamp = (sc: Scratch) => {
  if (sc.stamp > 2 ** 30) [sc.stamp] = [0, sc.mark.fill(0)]
  return ++sc.stamp
}
/** Runs an edge's tags (or a final state's) on the vector at `base` of `v`: each sets its offset to `at`. */
const runTags = (v: Int32Array, base: number, tags: Tags, at: number) => {
  for (let k = 0; k < tags.length; k++) v[base + tags[k]!] = at
}

/** A deterministic automaton: one state, its capture offsets set in place. */
function onePath(a: Automaton, s: string): Caps | undefined {
  const { off, dst, tagsAt, atoms } = a
  const caps = unset(a.scratch.caps)
  let p = 0
  for (let i = 0; i < s.length; ) {
    const c = pointAt(s, i)
    const atom = atomAt(a, c)
    if (atom < 0) return undefined
    const j = off[p * atoms + atom]!
    if (j === off[p * atoms + atom + 1]) return undefined
    const tags = tagsAt[j]
    if (tags !== undefined) runTags(caps, 0, tags, i)
    p = dst[j]!
    i += c > 0xffff ? 2 : 1
  }
  const tags = a.final[p]![0]
  if (tags === undefined) return undefined
  runTags(caps, 0, tags, s.length)
  return caps
}

const NO_TRAIL: Trail = { steps: new Int32Array(0), offsets: new Int32Array(0) }
/** What `bySubsets` gives when a step it needs would pass the cells kept: the match goes state by state instead. */
const FULL: unique symbol = Symbol("subsets full")

/**
 * A match by sets of states, one step per code point. With captures, the steps that aren't silent are kept (at
 * most `TRAIL`), and the one path of the text is followed back from the state that ends it, setting each capture
 * offset by the last tag that sets it (the first seen from the end).
 */
function bySubsets(a: Automaton, s: string): Caps | undefined | typeof FULL {
  const { atoms, subsets: sub, scratch: sc } = a
  const keep = a.width > 0
  const { steps: trail, offsets } = keep ? (sc.trail ??= { steps: new Int32Array(a.trailMax), offsets: new Int32Array(a.trailMax) }) : NO_TRAIL
  const caps = sc.caps
  let { next, step } = sub
  let d = 0
  let points = 0
  let n = 0
  for (let i = 0; i < s.length; ) {
    const c = pointAt(s, i)
    const atom = atomAt(a, c)
    if (atom < 0 || points++ >= a.maxLength) return undefined
    const x = d * atoms + atom
    if (next[x] === -2) {
      if (!subsetStep(a, d, atom)) return FULL
      ;({ next, step } = sub)
    }
    d = next[x]!
    if (d < 0) return undefined
    if (keep && step[x]! >= 0) {
      trail[n] = step[x]!
      offsets[n++] = i
    }
    i += c > 0xffff ? 2 : 1
  }
  let k = sub.end[d]!
  if (k < 0) return undefined
  if (!keep) return caps
  unset(caps)
  firstTags(caps, a.final[sub.sets[d]![k]!]![0]!, s.length)
  for (let m = n - 1; m >= 0; m--) {
    const { edge, from } = sub.steps[trail[m]!]!
    const tags = a.tagsAt[edge[k]!]
    if (tags !== undefined) firstTags(caps, tags, offsets[m]!)
    k = from[k]!
  }
  return caps
}
const firstTags = (caps: Caps, tags: Tags, at: number) => {
  for (let x = 0; x < tags.length; x++) if (caps[tags[x]!]! < 0) caps[tags[x]!] = at
}

/** Builds the step from set d on atom t; false when the cells kept would pass `SUBSET_CELLS`. */
function subsetStep(a: Automaton, d: number, atom: number): boolean {
  const { off, dst, atoms, subsets: sub, scratch: sc } = a
  if (sub.cells >= SUBSET_CELLS) return false
  const set = sub.sets[d]!
  const mark = sc.mark
  const stamp = nextStamp(sc)
  // Each state reached, with the index in set d of the first state reaching it and the edge it came by.
  const found: (readonly [number, number, number])[] = []
  for (let k = 0; k < set.length; k++) {
    const base = set[k]! * atoms + atom
    for (let j = off[base]!, end = off[base + 1]!; j < end; j++) {
      const q = dst[j]!
      if (mark[q] === stamp) continue
      mark[q] = stamp
      found.push([q, k, j])
    }
  }
  const x = d * atoms + atom
  if (found.length === 0) {
    sub.next[x] = -1
    return true
  }
  found.sort((p, q) => p[0] - q[0])
  const key = found.map((f) => f[0]).join(",")
  const known = sub.ids.get(key)
  const silent = found.every(([, k, j], i) => k === i && a.tagsAt[j] === undefined)
  const cells = (silent ? 0 : 2 * found.length) + (known === undefined ? found.length + 2 * atoms : 0)
  if (sub.cells + cells > SUBSET_CELLS) {
    sub.cells = SUBSET_CELLS
    return false
  }
  sub.cells += cells
  const to = known ?? sub.sets.push(Int32Array.from(found, (f) => f[0])) - 1
  if (known === undefined) {
    sub.end.push(found.findIndex((f) => a.final[f[0]]!.length > 0))
    sub.ids.set(key, to)
    if (sub.next.length < sub.sets.length * atoms) {
      // Room for twice the sets: the cells kept count each set's row once.
      const [next, step] = [new Int32Array(2 * sub.next.length).fill(-2), new Int32Array(2 * sub.next.length)]
      next.set(sub.next)
      step.set(sub.step)
      sub.next = next
      sub.step = step
    }
  }
  sub.next[x] = to
  sub.step[x] = silent ? -1 : sub.steps.push({ from: Int32Array.from(found, (f) => f[1]), edge: Int32Array.from(found, (f) => f[2]) }) - 1
  return true
}

/** A pattern without captures: the set of live positions only, on flat arrays. */
function accepts(a: Automaton, s: string): Caps | undefined {
  const { off, dst, atoms, scratch: sc } = a
  let { cur, next } = sc
  const mark = sc.mark
  cur[0] = 0
  let live = 1
  let points = 0
  for (let i = 0; i < s.length; ) {
    const c = pointAt(s, i)
    const atom = atomAt(a, c)
    if (atom < 0 || ++points > a.maxLength) return undefined
    const stamp = nextStamp(sc)
    let count = 0
    for (let k = 0; k < live; k++) {
      const base = cur[k]! * atoms + atom
      for (let j = off[base]!, end = off[base + 1]!; j < end; j++) {
        const q = dst[j]!
        if (mark[q] === stamp) continue
        mark[q] = stamp
        next[count++] = q
      }
    }
    if (count === 0) return undefined
    const t = cur
    cur = next
    next = t
    live = count
    i += c > 0xffff ? 2 : 1
  }
  for (let k = 0; k < live; k++) if (a.final[cur[k]!]!.length > 0) return sc.caps
  return undefined
}

/**
 * A pattern with captures: each live position with its own capture vector (a Pike machine). A state's vector
 * goes to its last successor, changed in place; the others take copies made before.
 */
function withCaptures(a: Automaton, s: string): Caps | undefined {
  const { off, dst, tagsAt, atoms, width, scratch: sc } = a
  const { mark, pool, free } = sc
  let { cur, next, curVec, nextVec } = sc
  // Vectors: fresh ones from `fresh` on, given back ones on the stack `free[0, freed)`.
  let fresh = 0
  let freed = 0
  const take = () => (freed > 0 ? free[--freed]! : fresh++)
  cur[0] = 0
  curVec[0] = take()
  pool.fill(-1, 0, width)
  let live = 1
  let points = 0
  for (let i = 0; i < s.length; ) {
    const c = pointAt(s, i)
    const atom = atomAt(a, c)
    if (atom < 0 || ++points > a.maxLength) return undefined
    const stamp = nextStamp(sc)
    let count = 0
    for (let k = 0; k < live; k++) {
      const v = curVec[k]!
      const base = cur[k]! * atoms + atom
      // The first successor waits for the vector itself: the others copy it unchanged.
      let first = -1
      let firstTags: Tags | undefined
      for (let j = off[base]!, end = off[base + 1]!; j < end; j++) {
        const q = dst[j]!
        if (mark[q] === stamp) continue
        mark[q] = stamp
        if (first < 0) {
          first = count
          firstTags = tagsAt[j]
        } else {
          const w = take()
          pool.copyWithin(w * width, v * width, (v + 1) * width)
          const tags = tagsAt[j]
          if (tags !== undefined) runTags(pool, w * width, tags, i)
          nextVec[count] = w
        }
        next[count++] = q
      }
      if (first < 0) free[freed++] = v
      else {
        if (firstTags !== undefined) runTags(pool, v * width, firstTags, i)
        nextVec[first] = v
      }
    }
    if (count === 0) return undefined
    const [t, tv] = [cur, curVec]
    cur = next
    curVec = nextVec
    next = t
    nextVec = tv
    live = count
    i += c > 0xffff ? 2 : 1
  }
  for (let k = 0; k < live; k++) {
    const tags = a.final[cur[k]!]![0]
    if (tags === undefined) continue
    const v = curVec[k]!
    const caps = sc.caps
    for (let x = 0; x < width; x++) caps[x] = pool[v * width + x]!
    runTags(caps, 0, tags, s.length)
    return caps
  }
  return undefined
}
