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
/** Whether ranges are sorted, disjoint and not adjacent: a set's runs, as `charClass` and `unionRanges` give them. */
const normal = (ranges: readonly Range[]): boolean => ranges.every(([lo], i) => i === 0 || lo > ranges[i - 1]![1] + 1)

/** A character set: a set of code points, one position; its ranges sorted and merged (kept when they already are). */
export const charClass = (ranges: readonly Range[]): Pat =>
  normal(ranges) ? { k: "chars", ranges } : { k: "chars", ranges: [...ranges].sort((a, b) => a[0] - b[0]).reduce<Range[]>((out, [lo, hi]) => {
    const last = out[out.length - 1]
    if (last !== undefined && lo <= last[1] + 1) out[out.length - 1] = [last[0], Math.max(last[1], hi)]
    else out.push([lo, hi])
    return out
  }, []) }

/** Two sets' runs merged into one's, in one pass. */
const merge = (a: readonly Range[], b: readonly Range[]): readonly Range[] => {
  if (a.length === 0) return b
  if (b.length === 0) return a
  const out: Range[] = []
  const push = (r: Range) => {
    const last = out[out.length - 1]
    if (last !== undefined && r[0] <= last[1] + 1) {
      if (r[1] > last[1]) out[out.length - 1] = [last[0], r[1]]
    } else out.push(r)
  }
  let [i, j] = [0, 0]
  while (i < a.length && j < b.length) push(a[i]![0] <= b[j]![0] ? a[i++]! : b[j++]!)
  while (i < a.length) push(a[i++]!)
  while (j < b.length) push(b[j++]!)
  return out
}

/**
 * The runs of the union of sets, each given by its runs (rules.md §5.2): merged two at a time in rounds, so that
 * each run takes part in about log₂(sets) merges. Folding the items one by one into the union instead costs the
 * union's size per item, quadratic in a set of thousands of items.
 */
export const unionRanges = (sets: readonly (readonly Range[])[]): readonly Range[] => {
  let level = sets
  while (level.length > 1) {
    const up: (readonly Range[])[] = []
    for (let i = 0; i < level.length; i += 2) up.push(i + 1 < level.length ? merge(level[i]!, level[i + 1]!) : level[i]!)
    level = up
  }
  return level[0] ?? []
}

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
 * nests as deep as its rule. `task` is the measure as a task, for another measure or pass to ask for. `hit` gives a
 * part's value when it is known, without a task: `hit(q) ?? (yield* sub(self(q)))` (a sequence of 60,000 `""`
 * is one part 60,000 times).
 */
const measure = <T>(
  f: (p: Pat, self: (q: Pat) => Task<T>, hit: (q: Pat) => T | undefined) => Task<T>,
): ((p: Pat) => T) & { readonly task: (p: Pat) => Task<T>; readonly known: (p: Pat) => T | undefined } => {
  const cache = new WeakMap<Pat, T>()
  const hit = (q: Pat): T | undefined => cache.get(q)
  function* self(p: Pat): Task<T> {
    const known = cache.get(p)
    if (known !== undefined) return known
    const v = yield* f(p, self, hit)
    cache.set(p, v)
    return v
  }
  return Object.assign((p: Pat): T => run(self(p)), { task: self, known: hit })
}

/** Positions after expanding counts: the size of the automaton. */
export const positions = measure<number>(function* (p, self, hit): Task<number> {
  switch (p.k) {
    case "chars": return 1
    case "seq": case "alt": {
      let n = 0
      for (const q of p.items) n += hit(q) ?? (yield* sub(self(q)))
      return n
    }
    case "opt": case "cap": return yield* sub(self(p.p))
    case "rep": return (yield* sub(self(p.p))) * (p.max ?? p.min + 1)
  }
})

/**
 * The runs of the positions' sets, summed, as `positions` counts positions (rules.md §7.8's R): a literal
 * character or a range is one run, a character set its maximal runs of consecutive code points (its ranges,
 * merged by `charClass`).
 */
export const runs = measure<number>(function* (p, self, hit): Task<number> {
  switch (p.k) {
    case "chars": return p.ranges.length
    case "seq": case "alt": {
      let n = 0
      for (const q of p.items) n += hit(q) ?? (yield* sub(self(q)))
      return n
    }
    case "opt": case "cap": return yield* sub(self(p.p))
    case "rep": return (yield* sub(self(p.p))) * (p.max ?? p.min + 1)
  }
})

/**
 * The load cost of one use of a pattern (rules.md §7.8): `N + P × (P + R)`, N its nodes (§7.2, counted on its syntax:
 * `nodes`), P its positions and R their runs.
 */
export const loadCost = (p: Pat, nodes: number): number => {
  const n = positions(p)
  return nodes + n * (n + runs(p))
}

/** Nodes after expanding counts, for the 65,536 limit: character positions and empty literals `""`. */
export const nodes = measure<number>(function* (p, self, hit): Task<number> {
  if (p === EPS) return 1
  switch (p.k) {
    case "chars": return 1
    case "seq": case "alt": {
      let n = 0
      for (const q of p.items) n += hit(q) ?? (yield* sub(self(q)))
      return n
    }
    case "opt": case "cap": return yield* sub(self(p.p))
    case "rep": return (yield* sub(self(p.p))) * (p.max ?? p.min + 1)
  }
})

/** A length times a count, exactly: `p*0` reads only the empty text, whatever p reads (Infinity × 0 is 0, not NaN). */
const times = (length: number, count: number) => (count === 0 ? 0 : length * count)

/** Shortest and longest text (Infinity when unbounded). */
export const lengths = measure<readonly [number, number]>(function* (p, self, hit): Task<readonly [number, number]> {
  switch (p.k) {
    case "chars": return [1, 1]
    case "seq": {
      let [a, b] = [0, 0]
      for (const q of p.items) {
        const [c, d] = hit(q) ?? (yield* sub(self(q)))
        a += c
        b += d
      }
      return [a, b]
    }
    case "alt": {
      let [a, b] = [Infinity, 0]
      for (const q of p.items) {
        const [c, d] = hit(q) ?? (yield* sub(self(q)))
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
export const boundedMax = measure<number>(function* (p, self, hit): Task<number> {
  const own = declaredMax.get(p) ?? Infinity
  switch (p.k) {
    case "chars": return Math.min(own, 1)
    case "seq": {
      let n = 0
      for (const q of p.items) n += hit(q) ?? (yield* sub(self(q)))
      return Math.min(own, n)
    }
    case "alt": {
      let n = 0
      for (const q of p.items) n = Math.max(n, hit(q) ?? (yield* sub(self(q))))
      return Math.min(own, n)
    }
    case "opt": case "cap": return Math.min(own, yield* sub(self(p.p)))
    case "rep": return Math.min(own, p.max === undefined ? (yield* sub(lengths.task(p)))[1] : times(yield* sub(self(p.p)), p.max))
  }
})

/** Whether every text of the pattern is ASCII digits. */
export const onlyDigits = measure<boolean>(function* (p, self, hit): Task<boolean> {
  switch (p.k) {
    case "chars": return p.ranges.every(([a, b]) => a >= 0x30 && b <= 0x39)
    case "seq": case "alt": {
      for (const q of p.items) if (!(hit(q) ?? (yield* sub(self(q))))) return false
      return true
    }
    case "opt": case "cap": case "rep": return yield* sub(self(p.p))
  }
})

// ── the position automaton ──────────────────────────────────

/** Capture tags: index `2·slot` opens, `2·slot + 1` closes, at the current offset. */
type Tags = readonly number[]
interface Entry { readonly pos: number; readonly tags: Tags }

export interface Automaton {
  /** States: 0 is the start, 1… are positions. `classes[q]` is what position q reads. */
  readonly classes: readonly (readonly Range[])[]
  /**
   * The edges, flat: those of state p are j in [edgeOff[p], edgeOff[p + 1]), to `edgeTo[j]`, with the tags
   * `tagList[edgeTag[j]]` (`edgeTag[j]` is -1 for none). At most P × (P + 1) of them (rules.md §7.8).
   */
  readonly edgeOff: Int32Array
  readonly edgeTo: Int32Array
  readonly edgeTag: Int32Array
  readonly tagList: readonly Tags[]
  /** Tags to run when the text ends in that state; empty if it can't end there. */
  readonly final: readonly (readonly Tags[])[]
  /** Atom boundaries: atom i is [bounds[i], bounds[i+1]); at most 2R + 1 of them. */
  readonly bounds: Int32Array
  readonly atoms: number
  /** The edges taken on each atom, built as matches need them (`column`). */
  readonly columns: Columns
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
  /** A text with two readings found while building: through a node with two different empty readings (§9.6). */
  readonly twoEmpty: string | undefined
}

/**
 * The edges taken on a code point of one atom, from every state, as flat arrays: from state p, to `dst[j]` by the
 * edge `edge[j]` (its index in `edgeTo`), for j in [off[p], end[p]). A column is built in time linear in the edges
 * and the positions (each position's set tested by a binary search), and kept while the columns kept hold at most
 * `COLUMN_CELLS` cells in all; past that they are dropped and built again as matches need them. No table of
 * states × atoms is made at load: its size isn't bounded by the load cost (rules.md §7.8), a pattern of a few
 * thousand cost units could make one of gigabytes.
 *
 * A column costs all the edges, which can be about P² (`(c0 | … | c1023)*`), while a step tries only the live
 * states' edges, at most P + 1 (§9.6): a text of thousands of different atoms would build thousands of columns.
 * So an atom gets its column only once the steps on it have tried as many edges as the column costs (`spent`,
 * `cost`); until then a step tests the live states' edges themselves (`partial`), each target's set by a binary
 * search. Either way a step costs at most twice the cheaper of the two.
 */
interface Column { readonly off: Int32Array; readonly end: Int32Array; readonly dst: Int32Array; readonly edge: Int32Array }
interface Columns { readonly at: (Column | undefined)[]; readonly built: number[]; cells: number; readonly spent: Int32Array; readonly cost: number }
const COLUMN_CELLS = 1 << 22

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
  /** The edges of one step from the live states only, for an atom without its column (`edgesOn`): `dst` and `edge` grow. */
  partial: { readonly off: Int32Array; readonly end: Int32Array; dst: Int32Array; edge: Int32Array }
  /** The one state of a deterministic match, as a list of states. */
  readonly one: Int32Array
}
const scratchFor = (n: number, w: number): Scratch => ({
  cur: new Int32Array(n), next: new Int32Array(n), curVec: new Int32Array(n), nextVec: new Int32Array(n), mark: new Int32Array(n),
  pool: new Int32Array(w === 0 ? 0 : 2 * n * w), free: new Int32Array(w === 0 ? 0 : 2 * n), caps: new Int32Array(w).fill(-1), trail: undefined, stamp: 0,
  partial: { off: new Int32Array(n), end: new Int32Array(n), dst: new Int32Array(n), edge: new Int32Array(n) }, one: new Int32Array(1),
})

// ── the expansion (rules.md §5.5, §9.6) ──────────────────────
//
// Loading a use takes O(N + P² + P × R) row operations (§9.6). The expansion is built as a tree (named patterns
// inlined, counts copied, each copy with its own positions; a part without positions or tags is the empty text, not
// expanded), then normalized in one pass: a part without positions becomes its one empty reading, sequences and
// alternatives are flattened, options and stars around options and stars merge. That leaves O(P + tags) nodes, every
// one with a position below it; each node's first positions are found bottom up and the positions that may follow
// its end top down (§9.6's note, the first part), each a list of at most P positions.

/** A node of the expansion. */
type X =
  | { readonly k: "eps" }
  | { readonly k: "pos"; readonly pos: number }
  | { readonly k: "seq" | "alt"; readonly items: readonly X[] }
  | { readonly k: "opt" | "star"; readonly p: X }
  | { readonly k: "tag"; readonly slot: number; readonly p: X }
const X_EPS: X = { k: "eps" }

/**
 * A node of the normalized expansion: its kind, parts, position (`pos`) or capture slot (`tag`), its one empty
 * reading (undefined when it doesn't read the empty text) and its first positions, each with its one tag sequence
 * from the node's start. A position is in one node's subtree only once, so `first` holds each once.
 */
interface Norm { readonly k: X["k"]; readonly kids: readonly Norm[]; readonly v: number; readonly nul: Tags | undefined; readonly first: readonly Entry[] }

/** Whether a pattern has neither positions nor captures: its expansion reads only the empty text, without tags. */
const isVoid = measure<boolean>(function* (p, self, hit): Task<boolean> {
  switch (p.k) {
    case "chars": case "cap": return false
    case "seq": case "alt": {
      for (const q of p.items) if (!(hit(q) ?? (yield* sub(self(q))))) return false
      return true
    }
    case "opt": return yield* sub(self(p.p))
    case "rep": return p.max === 0 || (yield* sub(self(p.p)))
  }
})

const seqX = (items: readonly X[]): X => {
  const out: X[] = []
  for (const x of items) {
    if (x.k === "seq") out.push(...x.items)
    else if (x.k !== "eps") out.push(x)
  }
  return out.length === 0 ? X_EPS : out.length === 1 ? out[0]! : { k: "seq", items: out }
}

/** The expansion of a pattern, its positions' sets pushed on `classes` in order. */
function expansion(pattern: Pat, classes: (readonly Range[])[]): X {
  const go = (p: Pat): X => {
    if (isVoid.known(p) ?? isVoid(p)) return X_EPS
    switch (p.k) {
      case "chars": return { k: "pos", pos: classes.push(p.ranges) - 1 }
      case "seq": return seqX(p.items.map(go))
      case "alt": return { k: "alt", items: p.items.map(go) }
      case "opt": return { k: "opt", p: go(p.p) }
      case "cap": return { k: "tag", slot: p.slot, p: go(p.p) }
      case "rep": {
        // `p*n..m` as n copies and m − n nested options; `p*n..` as n copies and a star.
        const items: X[] = []
        for (let i = 0; i < p.min; i++) items.push(go(p.p))
        if (p.max === undefined) items.push({ k: "star", p: go(p.p) })
        else if (p.max > p.min) {
          const copies: X[] = []
          for (let i = p.min; i < p.max; i++) copies.push(go(p.p))
          let tail: X = { k: "opt", p: copies[copies.length - 1]! }
          for (let i = copies.length - 2; i >= 0; i--) tail = { k: "opt", p: seqX([copies[i]!, tail]) }
          items.push(tail)
        }
        return seqX(items)
      }
    }
  }
  return go(pattern)
}

const sameTags = (a: Tags, b: Tags) => a.length === b.length && a.every((t, i) => t === b[i])
const prefix = (tags: Tags, es: readonly Entry[]): readonly Entry[] => (tags.length === 0 ? es : es.map((e) => ({ pos: e.pos, tags: [...tags, ...e.tags] })))
const nul = (s: Tags): Norm => ({ k: "eps", kids: [], v: 0, nul: s, first: [] })
const NUL0 = nul([])

/**
 * Normalizes the expansion, finding each node's empty reading and first positions. A node with two different empty
 * readings (§9.6) is two readings of every text through it: the first such node is `conflict`, and one of its
 * readings is kept, so that the automaton still reads the pattern's texts.
 */
function normalize(top: X): { readonly norm: Norm; readonly conflict: X | undefined } {
  let conflict: X | undefined
  const twice = (at: X) => void (conflict ??= at)
  const opt = (k: Norm, at: X): Norm => {
    if (k.k === "eps") {
      if (k.nul!.length > 0) twice(at)
      return k
    }
    if (k.k === "opt" || k.k === "star") return k
    if (k.nul !== undefined && k.nul.length > 0) twice(at)
    return { k: "opt", kids: [k], v: 0, nul: [], first: k.first }
  }
  const go = (x: X): Norm => {
    switch (x.k) {
      case "eps": return NUL0
      case "pos": return { k: "pos", kids: [], v: x.pos, nul: undefined, first: [{ pos: x.pos, tags: [] }] }
      case "tag": {
        const k = go(x.p)
        const [open, close] = [2 * x.slot, 2 * x.slot + 1]
        const empty = k.nul === undefined ? undefined : [open, ...k.nul, close]
        if (k.k === "eps") return nul(empty!)
        return { k: "tag", kids: [k], v: x.slot, nul: empty, first: prefix([open], k.first) }
      }
      case "seq": {
        const kids: Norm[] = []
        const add = (k: Norm) => {
          const last = kids[kids.length - 1]
          if (k.k === "seq") for (const kk of k.kids) add(kk)
          else if (k.k === "eps" && k.nul!.length === 0) return
          else if (k.k === "eps" && last?.k === "eps") kids[kids.length - 1] = nul([...last.nul!, ...k.nul!])
          else kids.push(k)
        }
        for (const item of x.items) add(go(item))
        if (kids.length === 0) return NUL0
        if (kids.length === 1) return kids[0]!
        let pre: Tags | undefined = []
        const first: Entry[] = []
        for (const k of kids) {
          first.push(...prefix(pre, k.first))
          if (k.nul === undefined) {
            pre = undefined
            break
          }
          pre = [...pre, ...k.nul]
        }
        return { k: "seq", kids, v: 0, nul: pre, first }
      }
      case "alt": {
        const items: Norm[] = []
        for (const item of x.items) {
          const k = go(item)
          if (k.k === "alt") items.push(...k.kids)
          else items.push(k)
        }
        let empty: Norm | undefined
        const others: Norm[] = []
        for (const k of items) {
          if (k.k !== "eps") others.push(k)
          else if (empty === undefined) empty = k
          else if (!sameTags(k.nul!, empty.nul!)) twice(x)
        }
        if (others.length === 0) return empty!
        if (others.length === 1 && empty === undefined) return others[0]!
        if (others.length === 1 && empty!.nul!.length === 0) return opt(others[0]!, x)
        const kids = empty === undefined ? others : [empty, ...others]
        let reading: Tags | undefined
        const first: Entry[] = []
        for (const k of kids) {
          if (k.nul !== undefined) {
            if (reading !== undefined && !sameTags(reading, k.nul)) twice(x)
            else reading = k.nul
          }
          first.push(...k.first)
        }
        return { k: "alt", kids, v: 0, nul: reading, first }
      }
      case "opt": return opt(go(x.p), x)
      case "star": {
        let k = go(x.p)
        if (k.k === "eps") {
          if (k.nul!.length > 0) twice(x)
          return NUL0
        }
        if (k.k === "opt" || k.k === "star") k = k.kids[0]!
        if (k.nul !== undefined && k.nul.length > 0) twice(x)
        return { k: "star", kids: [k], v: 0, nul: [], first: k.first }
      }
    }
  }
  return { norm: go(top), conflict }
}

/**
 * A text of the expansion whose reading passes through `target` reading the empty text there (a node with two empty
 * readings: two readings of that text), each other part read by a shortest text. No such node stands in a star (a
 * star holds no tags), so its reading is one of the pattern's.
 */
function through(top: X, target: X, classes: readonly (readonly Range[])[]): string {
  const shortest = (x: X): number[] => {
    switch (x.k) {
      case "eps": case "opt": case "star": return []
      case "pos": return [classes[x.pos]![0]![0]]
      case "tag": return shortest(x.p)
      case "seq": return x.items.flatMap(shortest)
      case "alt": return x.items.map(shortest).reduce((a, b) => (b.length < a.length ? b : a))
    }
  }
  const go = (x: X): number[] | undefined => {
    if (x === target) return []
    switch (x.k) {
      case "eps": case "pos": return undefined
      case "opt": case "star": case "tag": return go(x.p)
      case "alt": {
        for (const item of x.items) {
          const t = go(item)
          if (t !== undefined) return t
        }
        return undefined
      }
      case "seq": {
        for (let i = 0; i < x.items.length; i++) {
          const t = go(x.items[i]!)
          if (t !== undefined) return [...x.items.slice(0, i).flatMap(shortest), ...t, ...x.items.slice(i + 1).flatMap(shortest)]
        }
        return undefined
      }
    }
  }
  return fromCodePoints(go(top) ?? [])
}

export function automaton(pattern: Pat, slots: number): Automaton {
  const classes: (readonly Range[])[] = [[]]
  const top = expansion(pattern, classes)
  const { norm, conflict } = normalize(top)
  const n = classes.length
  // Each state's edges (targets and their tags) and final tags, top down (§9.6's note): a position's edges are the
  // positions that may follow its end, and it is final when the end of the text may follow it.
  const outTo: number[][] = new Array(n)
  const outTags: Tags[][] = new Array(n)
  const final: Tags[][] = new Array(n)
  /** The list each state's edges were made from: the parts of an alternative under a star share one. */
  const outFrom: (readonly Entry[])[] = new Array(n)
  const mark = new Int32Array(n)
  const markTags: Tags[] = new Array(n)
  let stamp = 0
  /** l1 and l2 with each target once (with the same tags: else both stay, two edges to one target). */
  const union = (l1: readonly Entry[], l2: readonly Entry[]): readonly Entry[] => {
    if (l2.length === 0) return l1
    if (l1.length === 0) return l2
    stamp++
    for (const e of l1) [mark[e.pos], markTags[e.pos]] = [stamp, e.tags]
    const out = [...l1]
    for (const e of l2) if (mark[e.pos] !== stamp || !sameTags(markTags[e.pos]!, e.tags)) out.push(e)
    return out
  }
  const down = (x: Norm, after: readonly Entry[], flag: Tags | undefined): void => {
    switch (x.k) {
      case "eps": return
      case "pos":
        outFrom[x.v] = after
        outTo[x.v] = after.map((e) => e.pos)
        outTags[x.v] = after.map((e) => e.tags)
        final[x.v] = flag === undefined ? [] : [flag]
        return
      case "seq":
        for (let i = x.kids.length - 1; i >= 0; i--) {
          const k = x.kids[i]!
          down(k, after, flag)
          if (k.nul === undefined) [after, flag] = [k.first, undefined]
          else [after, flag] = [union(k.first, prefix(k.nul, after)), flag === undefined ? undefined : [...k.nul, ...flag]]
        }
        return
      case "alt": case "opt":
        for (const k of x.kids) down(k, after, flag)
        return
      case "star":
        down(x.kids[0]!, union(x.kids[0]!.first, after), flag)
        return
      case "tag": {
        const close = [2 * x.v + 1]
        down(x.kids[0]!, prefix(close, after), flag === undefined ? undefined : [...close, ...flag])
      }
    }
  }
  down(norm, [], [])
  outFrom[0] = norm.first
  outTo[0] = norm.first.map((e) => e.pos)
  outTags[0] = norm.first.map((e) => e.tags)
  final[0] = norm.nul === undefined ? [] : [norm.nul]
  // The edges, flat, in the order they were made.
  const edgeOff = new Int32Array(n + 1)
  for (let p = 0; p < n; p++) edgeOff[p + 1] = edgeOff[p]! + outTo[p]!.length
  const edgeTo = new Int32Array(edgeOff[n]!)
  const edgeTag = new Int32Array(edgeOff[n]!).fill(-1)
  const tagList: Tags[] = []
  for (let p = 0; p < n; p++) {
    const [base, targets, tagsOf] = [edgeOff[p]!, outTo[p]!, outTags[p]!]
    for (let k = 0; k < targets.length; k++) {
      edgeTo[base + k] = targets[k]!
      if (tagsOf[k]!.length > 0) edgeTag[base + k] = tagList.push(tagsOf[k]!) - 1
    }
  }
  // The boundaries of the sets cut the alphabet into atoms: sorted, without duplicates.
  const cuts: number[] = []
  for (const rs of classes) for (const [lo, hi] of rs) cuts.push(lo, hi + 1)
  cuts.sort((a, b) => a - b)
  const bounds = Int32Array.from(cuts.filter((c, i) => i === 0 || c !== cuts[i - 1]))
  const atoms = Math.max(0, bounds.length - 1)
  const ascii = Int16Array.from({ length: 128 }, (_, c) => atomOf(bounds, c))
  const width = 2 * slots
  // States whose edges come from one list have the same targets: the first of them is checked for all.
  const lists = new Map<readonly Entry[], number>()
  const rep = Int32Array.from(outFrom, (l, p) => lists.get(l) ?? (lists.set(l, p), p))
  const deterministic = isDeterministic(classes, edgeOff, edgeTo, rep)
  const maxLength = lengths(pattern)[1]
  const subsets: Subsets = {
    sets: [Int32Array.of(0)], end: [final[0]!.length > 0 ? 0 : -1], next: new Int32Array(atoms).fill(-2), step: new Int32Array(atoms), steps: [],
    ids: new Map([["0", 0]]), cells: 1 + 2 * atoms,
  }
  const trailMax = width > 0 && !deterministic ? Math.min(maxLength, TRAIL) : 0
  const columns: Columns = { at: new Array<Column | undefined>(atoms), built: [], cells: 0, spent: new Int32Array(atoms), cost: n + edgeTo.length }
  return {
    classes, edgeOff, edgeTo, edgeTag, tagList, final, bounds, atoms, columns,
    ascii, width, maxLength, deterministic, trailMax, subsets, scratch: scratchFor(n, width),
    twoEmpty: conflict === undefined ? undefined : through(top, conflict, classes),
  }
}

/**
 * Whether every state has at most one edge per code point: the sets of its targets don't meet (a target reached
 * by two edges, with different tags, meets itself). Each state's targets' ranges sorted: time about the sum, over
 * the edges, of their targets' runs, which the load cost bounds. A state p with `rep[p] ≠ p` has the targets of
 * `rep[p]` and is not checked again (`(c0 | … | c1023)*`: 1025 states with the same 1024 targets).
 */
function isDeterministic(classes: readonly (readonly Range[])[], edgeOff: Int32Array, edgeTo: Int32Array, rep: Int32Array): boolean {
  const rs: Range[] = []
  for (let p = 0; p + 1 < edgeOff.length; p++) {
    const [from, to] = [edgeOff[p]!, edgeOff[p + 1]!]
    if (to - from < 2 || rep[p] !== p) continue
    rs.length = 0
    for (let j = from; j < to; j++) for (const r of classes[edgeTo[j]!]!) rs.push(r)
    rs.sort((a, b) => a[0] - b[0])
    let hi = -1
    for (const [lo, h] of rs) {
      if (lo <= hi) return false
      hi = h
    }
  }
  return true
}

/** Whether the code point `c` is in the set `rs` (sorted, disjoint ranges): a binary search (rules.md §9.6). */
const inSet = (rs: readonly Range[], c: number): boolean => {
  let lo = 0
  let hi = rs.length - 1
  while (lo <= hi) {
    const mid = (lo + hi) >> 1
    const r = rs[mid]!
    if (c < r[0]) hi = mid - 1
    else if (c > r[1]) lo = mid + 1
    else return true
  }
  return false
}

/**
 * The edges taken on the code point c, of atom t, from the states `states[0, count)` (see `Column`): the atom's
 * column if it has one or has earned it, else those of the given states only, valid until the next call.
 */
function edgesOn(a: Automaton, t: number, c: number, states: Int32Array, count: number): Column {
  const { columns, classes, edgeOff, edgeTo } = a
  const col = columns.at[t]
  if (col !== undefined) return col
  let tried = count
  for (let k = 0; k < count; k++) tried += edgeOff[states[k]! + 1]! - edgeOff[states[k]!]!
  if (columns.spent[t]! + tried >= columns.cost) return buildColumn(a, t)
  columns.spent[t]! += tried
  const part = a.scratch.partial
  if (part.dst.length < tried) [part.dst, part.edge] = [new Int32Array(2 * tried), new Int32Array(2 * tried)]
  const { off, end, dst, edge } = part
  let i = 0
  for (let k = 0; k < count; k++) {
    const p = states[k]!
    off[p] = i
    for (let j = edgeOff[p]!, e = edgeOff[p + 1]!; j < e; j++) {
      if (!inSet(classes[edgeTo[j]!]!, c)) continue
      dst[i] = edgeTo[j]!
      edge[i++] = j
    }
    end[p] = i
  }
  return part
}

function buildColumn(a: Automaton, t: number): Column {
  const { classes, edgeOff, edgeTo, columns } = a
  const n = classes.length
  // An atom lies wholly inside or outside each set: its first code point stands for it.
  const c = a.bounds[t]!
  const has = new Uint8Array(n)
  for (let x = 1; x < n; x++) if (inSet(classes[x]!, c)) has[x] = 1
  const off = new Int32Array(n + 1)
  for (let p = 0; p < n; p++) {
    let k = 0
    for (let j = edgeOff[p]!, end = edgeOff[p + 1]!; j < end; j++) k += has[edgeTo[j]!]!
    off[p + 1] = off[p]! + k
  }
  const [dst, edge] = [new Int32Array(off[n]!), new Int32Array(off[n]!)]
  // The edges are ordered by their state: one pass places them.
  for (let j = 0, i = 0; j < edgeTo.length; j++) {
    if (has[edgeTo[j]!] === 0) continue
    dst[i] = edgeTo[j]!
    edge[i++] = j
  }
  const cells = n + 1 + 2 * dst.length
  if (columns.cells + cells > COLUMN_CELLS) {
    for (const u of columns.built) columns.at[u] = undefined
    columns.built.length = 0
    columns.cells = 0
  }
  const col: Column = { off, end: off.subarray(1), dst, edge }
  columns.at[t] = col
  columns.built.push(t)
  columns.cells += cells
  return col
}

/** The tags of edge j, or undefined. */
const tagsOf = (a: Automaton, j: number): Tags | undefined => {
  const t = a.edgeTag[j]!
  return t < 0 ? undefined : a.tagList[t]
}

/** The atom of a code point, or -1 if no position's set has it. */
const atomOf = (bounds: ArrayLike<number>, c: number): number => {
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
 * row of position x (§9.6's note, the second part). The alphabet is cut into classes at the boundaries of the sets'
 * runs (at most 2R); each class has the row of the positions whose sets hold it, and a set's row is the or of its
 * classes' rows: at most P × (2R + 1) row operations, which the load cost bounds (rules.md §7.8).
 */
function meetRows(classes: readonly (readonly Range[])[]): { readonly meets: Rows; readonly of: Int32Array } {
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
  const cuts: number[] = []
  for (const rs of sets) for (const [lo, hi] of rs) cuts.push(lo, hi + 1)
  cuts.sort((a, b) => a - b)
  const bounds = cuts.filter((c, i) => i === 0 || c !== cuts[i - 1])
  /** The class that starts at boundary c (every end of a run is one). */
  const at = (c: number): number => {
    let [lo, hi] = [0, bounds.length - 1]
    while (lo < hi) {
      const mid = (lo + hi) >> 1
      if (bounds[mid]! < c) lo = mid + 1
      else hi = mid
    }
    return lo
  }
  // Each set's classes, as spans of class indices: a run lo..hi is the classes from lo's boundary to hi + 1's.
  const spans = sets.map((rs) => rs.map(([lo, hi]) => [at(lo), at(hi + 1)] as const))
  const inClass = rowsOf(bounds.length, n)
  for (let c = 0; c < sets.length; c++) {
    for (const [from, to] of spans[c]!) for (let t = from; t < to; t++) for (const y of members[c]!) setBit(inClass, t, y)
  }
  const meets = rowsOf(sets.length, n)
  const words = meets.words
  for (let c = 0; c < sets.length; c++) {
    const row = c * words
    for (const [from, to] of spans[c]!) {
      for (let t = from; t < to; t++) for (let w = 0; w < words; w++) meets.bits[row + w]! |= inClass.bits[t * words + w]!
    }
  }
  return { meets, of }
}

/** A string of code points, made in pieces (a spread of many arguments would overflow the stack). */
const fromCodePoints = (cs: readonly number[]): string => {
  let s = ""
  for (let i = 0; i < cs.length; i += 4096) s += String.fromCodePoint(...cs.slice(i, i + 4096))
  return s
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
    for (let j = a.edgeOff[p]!, end = a.edgeOff[p + 1]!; j < end; j++) {
      const to = a.edgeTo[j]!
      if (back[to] !== -1) continue
      back[to] = p
      queue.push(to)
    }
  }
  return [] // not reached: every position lies on a text the pattern accepts
}

/** The shortest way from the start to state `to`, as code points (each the smallest of its position). */
function toState(a: Automaton, to: number): number[] {
  const back = new Int32Array(a.classes.length).fill(-1)
  const queue = [0]
  back[0] = 0
  for (let i = 0; i < queue.length && back[to] === -1; i++) {
    const p = queue[i]!
    for (let j = a.edgeOff[p]!, end = a.edgeOff[p + 1]!; j < end; j++) {
      if (back[a.edgeTo[j]!] !== -1) continue
      back[a.edgeTo[j]!] = p
      queue.push(a.edgeTo[j]!)
    }
  }
  const cs: number[] = []
  for (let q = to; q !== 0; q = back[q]!) cs.push(a.classes[q]![0]![0])
  return cs.reverse()
}

/**
 * A text with two different paths through the automaton, or undefined if there is none (rules.md §5.5, §9.6). What
 * building found (`twoEmpty`), or one state with two edges to one target with different tags; else the pair search
 * (`pairSearch`), whose stop gives the text: the characters of the pairs that lead to it, then where two paths meet,
 * the state they step into and on to an end.
 */
export function ambiguity(a: Automaton): string | undefined {
  if (a.twoEmpty !== undefined) return a.twoEmpty
  const n = a.classes.length
  const targets = rowsOf(n, n)
  const { words, bits: rows } = targets
  for (let p = 0; p < n; p++) {
    for (let j = a.edgeOff[p]!, end = a.edgeOff[p + 1]!; j < end; j++) {
      const to = a.edgeTo[j]!
      // Two edges to one target, with different tags: the text to p, then to's character and on to an end.
      if ((rows[p * words + (to >>> 5)]! & (1 << (to & 31))) !== 0) return fromCodePoints([...toState(a, p), a.classes[to]![0]![0], ...toEnd(a, to)])
      setBit(targets, p, to)
    }
  }
  const { meets, of } = meetRows(a.classes)
  const stop = pairSearch(targets, meets, of, Uint8Array.from(a.final, (f) => f.length))
  if (stop === undefined) return undefined
  const { xs, ys, from, at, meet: then } = stop
  const cs: number[] = []
  for (let k = at; from[k]! >= 0; k = from[k]!) cs.push(meet(a.classes[xs[k]!]!, a.classes[ys[k]!]!)!)
  cs.reverse()
  if (then >= 0) cs.push(a.classes[then]![0]![0], ...toEnd(a, then))
  return fromCodePoints(cs)
}

/**
 * The pair search of §9.6's note (the third part), on rows of bits, 32 positions to a word: `targets` has the row
 * T(s) of each state s (0 the start, then the positions), `meets` at row `of[x]` the positions whose sets meet
 * position x's, `final` whether each state may end the text. Undefined when no text has two readings; else the pairs
 * found in order, `(xs[i], ys[i])` each with the index `from[i]` of the pair it was found from (-1 for the first),
 * and the stop: at pair `at`, two different states step into the state `meet` (two paths meet), or with `meet` -1
 * both may end the text.
 *
 * From each pair (p, q), started at (start, start) and searched breadth first, the new pairs are (x, y) for x in
 * T(p) and y in T(q) ∧ meets(x); a pair of one state twice is one path so far. The pairs found from (p, q) through x
 * don't depend on p, so the rows `taken[q]` (the x already taken for q) and `seen[x]` (the y already paired with x)
 * make each (x, q) row taken once and each pair found once: at most 2(P + 1)² row operations. The only stop that
 * depends on p, x = y with p ≠ q, is the test T(p) ∧ T(q), made for every pair. Every position reads some character
 * and reaches the end, so stopping where two paths meet is exact.
 *
 * This function is the whole search: the Lean model proves the method (spec/lean, Proofs/MaskedSearch.lean), and a
 * change to it changes only this function.
 */
function pairSearch(
  targets: Rows, meets: Rows, of: Int32Array, final: Uint8Array,
): { readonly xs: Int32Array; readonly ys: Int32Array; readonly from: Int32Array; readonly at: number; readonly meet: number } | undefined {
  const n = final.length
  const { words, bits: t } = targets
  const m = meets.bits
  // Each row's words from the first to the last that isn't 0: a row and of two rows look at those only.
  const span = (r: Rows, count: number) => {
    const [lo, hi] = [new Int32Array(count).fill(words), new Int32Array(count).fill(-1)]
    for (let i = 0; i < count; i++) {
      for (let w = 0; w < words; w++) {
        if (r.bits[i * words + w] === 0) continue
        lo[i] = Math.min(lo[i]!, w)
        hi[i] = w
      }
    }
    return [lo, hi] as const
  }
  const [tlo, thi] = span(targets, n)
  const [mlo, mhi] = span(meets, meets.bits.length / words)
  const taken = new Int32Array(n * words)
  const seen = new Int32Array(n * words)
  const size = (n * (n + 1)) / 2 + 1
  const [xs, ys, from] = [new Int32Array(size), new Int32Array(size), new Int32Array(size)]
  from[0] = -1
  let count = 1
  const lowest = (bits: number) => 31 - Math.clz32(bits & -bits)
  for (let i = 0; i < count; i++) {
    const [p, q] = [xs[i]!, ys[i]!]
    const [tp, tq] = [p * words, q * words]
    if (p !== q) {
      for (let w = Math.max(tlo[p]!, tlo[q]!), end = Math.min(thi[p]!, thi[q]!); w <= end; w++) {
        const both = t[tp + w]! & t[tq + w]!
        if (both !== 0) return { xs, ys, from, at: i, meet: (w << 5) | lowest(both) } // two paths meet
      }
    }
    for (let w = tlo[p]!, end = thi[p]!; w <= end; w++) {
      let bx = t[tp + w]! & ~taken[tq + w]!
      taken[tq + w]! |= bx
      while (bx !== 0) {
        const x = (w << 5) | lowest(bx)
        bx &= bx - 1
        const [mx, sx] = [of[x]! * words, x * words]
        for (let v = Math.max(mlo[of[x]!]!, tlo[q]!), last = Math.min(mhi[of[x]!]!, thi[q]!); v <= last; v++) {
          let by = t[tq + v]! & m[mx + v]! & ~seen[sx + v]!
          while (by !== 0) {
            const y = (v << 5) | lowest(by)
            by &= by - 1
            seen[sx + v]! |= 1 << (y & 31)
            seen[y * words + (x >>> 5)]! |= 1 << (x & 31)
            ;[xs[count], ys[count], from[count]] = [x, y, i]
            if (x !== y && final[x]! > 0 && final[y]! > 0) return { xs, ys, from, at: count, meet: -1 } // both may end
            count++
          }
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
  if (a.final[0]!.length > 0) return false
  for (let p = 0; p + 1 < a.edgeOff.length; p++) {
    for (let j = a.edgeOff[p]!, end = a.edgeOff[p + 1]!; j < end; j++) if (!within(a.classes[a.edgeTo[j]!]!, p === 0 ? CLASSES.upper! : rest)) return false
  }
  return true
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
  const { edgeTag, tagList, columns } = a
  const caps = unset(a.scratch.caps)
  const one = a.scratch.one
  let p = 0
  for (let i = 0; i < s.length; ) {
    const c = pointAt(s, i)
    const atom = atomAt(a, c)
    if (atom < 0) return undefined
    one[0] = p
    const col = columns.at[atom] ?? edgesOn(a, atom, c, one, 1)
    const j = col.off[p]!
    if (j === col.end[p]) return undefined
    const t = edgeTag[col.edge[j]!]!
    if (t >= 0) runTags(caps, 0, tagList[t]!, i)
    p = col.dst[j]!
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
      if (!subsetStep(a, d, atom, c)) return FULL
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
    const tags = tagsOf(a, edge[k]!)
    if (tags !== undefined) firstTags(caps, tags, offsets[m]!)
    k = from[k]!
  }
  return caps
}
const firstTags = (caps: Caps, tags: Tags, at: number) => {
  for (let x = 0; x < tags.length; x++) if (caps[tags[x]!]! < 0) caps[tags[x]!] = at
}

/** Builds the step from set d on the code point c of atom t; false when the cells kept would pass `SUBSET_CELLS`. */
function subsetStep(a: Automaton, d: number, atom: number, c: number): boolean {
  const { atoms, subsets: sub, scratch: sc } = a
  if (sub.cells >= SUBSET_CELLS) return false
  const set = sub.sets[d]!
  const mark = sc.mark
  const stamp = nextStamp(sc)
  const { off, end: ends, dst, edge } = edgesOn(a, atom, c, set, set.length)
  // Each state reached, with the index in set d of the first state reaching it and the edge it came by.
  const found: (readonly [number, number, number])[] = []
  for (let k = 0; k < set.length; k++) {
    const p = set[k]!
    for (let j = off[p]!, end = ends[p]!; j < end; j++) {
      const q = dst[j]!
      if (mark[q] === stamp) continue
      mark[q] = stamp
      found.push([q, k, edge[j]!])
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
  const silent = found.every(([, k, j], i) => k === i && a.edgeTag[j]! < 0)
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
  const { columns, scratch: sc } = a
  let { cur, next } = sc
  const mark = sc.mark
  cur[0] = 0
  let live = 1
  let points = 0
  for (let i = 0; i < s.length; ) {
    const c = pointAt(s, i)
    const atom = atomAt(a, c)
    if (atom < 0 || ++points > a.maxLength) return undefined
    const { off, end: ends, dst } = columns.at[atom] ?? edgesOn(a, atom, c, cur, live)
    const stamp = nextStamp(sc)
    let count = 0
    for (let k = 0; k < live; k++) {
      const p = cur[k]!
      for (let j = off[p]!, end = ends[p]!; j < end; j++) {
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
  const { edgeTag, tagList, columns, width, scratch: sc } = a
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
    const { off, end: ends, dst, edge } = columns.at[atom] ?? edgesOn(a, atom, c, cur, live)
    const stamp = nextStamp(sc)
    let count = 0
    for (let k = 0; k < live; k++) {
      const v = curVec[k]!
      const p = cur[k]!
      // The first successor waits for the vector itself: the others copy it unchanged.
      let first = -1
      let firstTag = -1
      for (let j = off[p]!, end = ends[p]!; j < end; j++) {
        const q = dst[j]!
        if (mark[q] === stamp) continue
        mark[q] = stamp
        if (first < 0) {
          first = count
          firstTag = edgeTag[edge[j]!]!
        } else {
          const w = take()
          pool.copyWithin(w * width, v * width, (v + 1) * width)
          const t = edgeTag[edge[j]!]!
          if (t >= 0) runTags(pool, w * width, tagList[t]!, i)
          nextVec[count] = w
        }
        next[count++] = q
      }
      if (first < 0) free[freed++] = v
      else {
        if (firstTag >= 0) runTags(pool, v * width, tagList[firstTag]!, i)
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
