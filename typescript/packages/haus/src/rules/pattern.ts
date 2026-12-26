/**
 * The rule language's patterns (spec/rules.md §5, §7.3, §7.5, §9.2, §9.6).
 *
 * A pattern is a regular expression over code points with captures. It is
 * compiled to a position automaton kept as rows of bits, checked for
 * ambiguity (two different paths for one text), which also gives its width,
 * and matched in one pass with the set of live positions.
 */
import type { LoadCost } from "../load-cost.js"

/** A set of code points: sorted, disjoint, inclusive ranges. */
export type Range = readonly [number, number]

/** What is known of a pattern without expanding it. */
interface Measures {
  /** Its positions after expanding counts: the size of its automaton. */
  readonly positions: number
  /** The runs of its positions' sets, summed (rules.md §7.3, `R`). */
  readonly runs: number
  /** Its shortest and longest text, in code points. */
  readonly min: number
  readonly max: number
  /** The longest text that can pass, with the `len` bounds inside it (rules.md §9.2). */
  readonly bound: number
  /** Every text of it is ASCII digits, judged as written (rules.md §5.4). */
  readonly digits: boolean
  /** How it reads the empty text: not, without captures, or with some. */
  readonly empty: Empty
  /** It has neither positions nor captures. */
  readonly blank: boolean
  /** A part of it has two different empty readings (rules.md §9.6), so the pattern is ambiguous. */
  readonly conflict: boolean
}
type Shape =
  | { readonly k: "chars"; readonly ranges: readonly Range[] }
  | { readonly k: "seq"; readonly items: readonly Pat[] } // the empty sequence is ε
  | { readonly k: "alt"; readonly items: readonly Pat[] }
  | { readonly k: "opt"; readonly p: Pat }
  | { readonly k: "rep"; readonly p: Pat; readonly min: number; readonly max: number | undefined }
  | { readonly k: "cap"; readonly slot: number; readonly p: Pat }
export type Pat = Shape & { readonly of: Measures }

const [NEVER, PLAIN, TAGGED] = [0, 1, 2] as const
type Empty = typeof NEVER | typeof PLAIN | typeof TAGGED

// ── building ─────────────────────────────────────────────────

/** A size times a count, exactly: `p*0` is the empty text, whatever p is (Infinity × 0 is 0, not NaN). */
export const times = (size: number, count: number): number => (count === 0 || size === 0 ? 0 : size * count)

const isDigits = (ranges: readonly Range[]) => ranges.every(([a, b]) => a >= 0x30 && b <= 0x39)
const oneOf = (ranges: readonly Range[]): Pat =>
  ({ k: "chars", ranges, of: { positions: 1, runs: ranges.length, min: 1, max: 1, bound: 1, digits: isDigits(ranges), empty: NEVER, blank: false, conflict: false } })

export const chars = (...ranges: Range[]): Pat => oneOf(ranges)

export const seq = (...items: Pat[]): Pat => sequence(items)
export const sequence = (items: readonly Pat[]): Pat => {
  if (items.length === 1) return items[0]!
  const of = { positions: 0, runs: 0, min: 0, max: 0, bound: 0, digits: true, empty: PLAIN as Empty, blank: true, conflict: false }
  for (const { of: q } of items) {
    of.positions += q.positions
    of.runs += q.runs
    of.min += q.min
    of.max += q.max
    of.bound += q.bound
    of.digits &&= q.digits
    of.empty = of.empty === NEVER || q.empty === NEVER ? NEVER : of.empty === TAGGED ? TAGGED : q.empty
    of.blank &&= q.blank
    of.conflict ||= q.conflict
  }
  return { k: "seq", items, of }
}

export const alt = (...items: Pat[]): Pat => alternative(items)
export const alternative = (items: readonly Pat[]): Pat => {
  if (items.length === 1) return items[0]!
  const of = { positions: 0, runs: 0, min: Infinity, max: 0, bound: 0, digits: true, empty: NEVER as Empty, blank: true, conflict: false }
  for (const { of: q } of items) {
    of.positions += q.positions
    of.runs += q.runs
    of.min = Math.min(of.min, q.min)
    of.max = Math.max(of.max, q.max)
    of.bound = Math.max(of.bound, q.bound)
    of.digits &&= q.digits
    // Captures are their own in each part: two empty readings are the same one only when neither has any.
    of.conflict ||= q.conflict || (of.empty !== NEVER && q.empty !== NEVER && (of.empty === TAGGED || q.empty === TAGGED))
    if (q.empty > of.empty) of.empty = q.empty
    of.blank &&= q.blank
  }
  return { k: "alt", items, of }
}

export const opt = (p: Pat): Pat =>
  ({ k: "opt", p, of: { ...p.of, min: 0, empty: PLAIN, conflict: p.of.conflict || p.of.empty === TAGGED } })

export const rep = (p: Pat, min: number, max: number | undefined): Pat => {
  const q = p.of
  const copies = max ?? min + 1
  const longest = max === undefined ? (q.max === 0 ? 0 : Infinity) : times(q.max, max)
  return {
    k: "rep", p, min, max,
    of: {
      positions: times(q.positions, copies), runs: times(q.runs, copies), min: times(q.min, min), max: longest,
      bound: max === undefined ? longest : times(q.bound, max),
      digits: q.digits, empty: min === 0 || q.empty !== NEVER ? PLAIN : NEVER, blank: q.blank || max === 0, conflict: q.conflict || q.empty === TAGGED,
    },
  }
}
export const star = (p: Pat): Pat => rep(p, 0, undefined)

/** A capture of `p`, or, with `bound`, one whose text a `len` condition bounds (rules.md §9.2). */
export const cap = (slot: number, p: Pat, bound = Infinity): Pat =>
  ({ k: "cap", slot, p, of: { ...p.of, bound: Math.min(p.of.bound, bound), empty: p.of.empty === NEVER ? NEVER : TAGGED, blank: false } })

export const text = (s: string): Pat => {
  const items: Pat[] = []
  for (const c of s) items.push(oneOf([[c.codePointAt(0)!, c.codePointAt(0)!]]))
  return sequence(items)
}
/** A character set, from its merged runs. */
export const charClass = (ranges: readonly Range[]): Pat => oneOf(ranges)

/** The pattern's positions, after expanding counts. */
export const positions = (p: Pat): number => p.of.positions

// ── character sets ───────────────────────────────────────────

/** Two sets' runs merged into one's, in one pass. */
const merge = (a: readonly Range[], b: readonly Range[]): readonly Range[] => {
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
 * each run takes part in about log₂(sets) merges.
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
/** The built-in character sets, in an object without a prototype: a schema may name its own set `constructor`. */
export const CLASSES: Readonly<Record<string, readonly Range[]>> = Object.assign(Object.create(null) as object, {
  digit: [r("0", "9")],
  upper: [r("A", "Z")],
  lower: [r("a", "z")],
  alpha: [r("A", "Z"), r("a", "z")],
  alnum: [r("0", "9"), r("A", "Z"), r("a", "z")],
})

// ── the expansion (rules.md §5.5, §9.6) ──────────────────────
//
// The expansion (counts copied, each copy with its own positions) is built as a list of nodes, parts before the
// node they are in, and normalized on the way: a part that reads only the empty text is `EPS`, sequences and
// alternatives are flattened, options and stars directly around each other are one. So there are O(P + captures)
// nodes, and no pass over them recurses.

type NodeKind = "eps" | "pos" | "seq" | "alt" | "opt" | "star" | "cap"
interface Node {
  readonly k: NodeKind
  readonly kids: readonly number[]
  /** The position of `pos`, the slot of `cap`. */
  readonly v: number
  readonly empty: Empty
  /** The capture tags of its empty reading, when it has some. */
  readonly tags: Tags
}

/** Capture tags, in the order they are crossed: `2·slot` opens, `2·slot + 1` closes, at the current offset. */
type Tags = readonly number[]
const NO_TAGS: Tags = []
const EPS: Node = { k: "eps", kids: [], v: 0, empty: PLAIN, tags: NO_TAGS }

const append = (a: Tags, b: Tags): Tags => (a.length === 0 ? b : b.length === 0 ? a : [...a, ...b])

/** The nodes of a pattern's expansion, the last one the whole, and its positions' sets from 1 on. `tags`: keep the captures' tags. */
function expansion(pattern: Pat, tags: boolean, cost: LoadCost): { readonly nodes: readonly Node[]; readonly classes: readonly (readonly Range[])[] } {
  const nodes: Node[] = [EPS]
  const classes: (readonly Range[])[] = [[]]
  const add = (n: Node): number => nodes.push(n) - 1
  const emptyOf = (kids: readonly number[]): Pick<Node, "empty" | "tags"> => {
    let empty: Empty = PLAIN
    for (const k of kids) {
      const e = nodes[k]!.empty
      if (e === NEVER) return { empty: NEVER, tags: NO_TAGS }
      if (e === TAGGED) empty = TAGGED
    }
    if (empty === PLAIN || !tags) return { empty, tags: NO_TAGS }
    const all: number[] = []
    for (const k of kids) for (const t of nodes[k]!.tags) all.push(t)
    return { empty, tags: all }
  }
  const seqOf = (parts: readonly number[]): number => {
    const kids: number[] = []
    const push = (id: number) => {
      const n = nodes[id]!
      if (n.k === "eps") {
        if (n.empty === PLAIN) return
        const last = kids[kids.length - 1]
        // Captures of the empty text next to each other are one node.
        if (last !== undefined && nodes[last]!.k === "eps") {
          kids[kids.length - 1] = add({ ...EPS, empty: TAGGED, tags: append(nodes[last]!.tags, n.tags) })
          return
        }
      }
      kids.push(id)
    }
    for (const p of parts) {
      cost.step(1 + nodes[p]!.kids.length)
      if (nodes[p]!.k === "seq") for (const kid of nodes[p]!.kids) push(kid)
      else push(p)
    }
    return kids.length === 0 ? 0 : kids.length === 1 ? kids[0]! : add({ k: "seq", kids, v: 0, ...emptyOf(kids) })
  }
  const optOf = (id: number): number => {
    const n = nodes[id]!
    return n.k === "eps" || n.k === "opt" || n.k === "star" ? id : add({ ...EPS, k: "opt", kids: [id] })
  }
  const starOf = (id: number): number => {
    const n = nodes[id]!
    if (n.k === "eps") return 0
    return add({ ...EPS, k: "star", kids: [n.k === "opt" || n.k === "star" ? n.kids[0]! : id] })
  }
  const altOf = (parts: readonly number[]): number => {
    const kids: number[] = []
    let eps: number | undefined
    for (const p of parts) {
      cost.step(1 + nodes[p]!.kids.length)
      for (const id of nodes[p]!.k === "alt" ? nodes[p]!.kids : [p]) {
        if (nodes[id]!.k === "eps") eps ??= id
        else kids.push(id)
      }
    }
    if (kids.length === 0) return eps ?? 0
    if (eps !== undefined && nodes[eps]!.empty === PLAIN) return optOf(kids.length === 1 ? kids[0]! : altNode(kids))
    if (eps !== undefined) kids.push(eps)
    return kids.length === 1 ? kids[0]! : altNode(kids)
  }
  const altNode = (kids: readonly number[]): number => {
    const reads = kids.map((k) => nodes[k]!).find((n) => n.empty !== NEVER)
    return add({ k: "alt", kids, v: 0, empty: reads?.empty ?? NEVER, tags: reads?.tags ?? NO_TAGS })
  }
  const capOf = (slot: number, id: number): number => {
    const n = nodes[id]!
    const of = n.empty === NEVER ? { empty: n.empty, tags: NO_TAGS } : { empty: TAGGED, tags: tags ? [2 * slot, ...n.tags, 2 * slot + 1] : NO_TAGS }
    return add(n.k === "eps" ? { ...EPS, ...of } : { k: "cap", kids: [id], v: slot, ...of })
  }

  // The parts still to expand, and what to do with the nodes they gave: `done` holds those.
  const done: number[] = []
  type Work = Pat | ((done: number[]) => void)
  const work: Work[] = [pattern]
  const take = (n: number) => done.splice(done.length - n, n)
  while (work.length > 0) {
    const w = work.pop()!
    cost.step(1)
    if (typeof w === "function") {
      w(done)
      continue
    }
    if (w.of.blank) {
      done.push(0)
      continue
    }
    switch (w.k) {
      case "chars":
        done.push(add({ k: "pos", kids: [], v: classes.push(w.ranges) - 1, empty: NEVER, tags: NO_TAGS }))
        break
      case "seq": case "alt": {
        const { items } = w
        const build = w.k === "seq" ? seqOf : altOf
        work.push(() => done.push(build(take(items.length))))
        for (let i = items.length - 1; i >= 0; i--) work.push(items[i]!)
        break
      }
      case "opt":
        work.push(() => done.push(optOf(done.pop()!)), w.p)
        break
      case "cap": {
        const { slot } = w
        work.push(() => done.push(capOf(slot, done.pop()!)), w.p)
        break
      }
      case "rep": {
        // `p*n..m` as n copies and m − n nested options; `p*n..` as n copies and a star.
        const { min, max, p } = w
        const copies = max ?? min + 1
        work.push(() => {
          const parts = take(copies)
          let tail = max === undefined ? starOf(parts.pop()!) : 0
          if (max !== undefined) for (let i = max; i > min; i--) tail = optOf(seqOf([parts.pop()!, tail]))
          parts.push(tail)
          done.push(seqOf(parts))
        })
        for (let i = 0; i < copies; i++) work.push(p)
      }
    }
  }
  return { nodes: done[0] === nodes.length - 1 ? nodes : [...nodes, nodes[done[0]!]!], classes }
}

// ── rows of bits ─────────────────────────────────────────────

/** One bit for each state of an automaton: 0 the start, then the positions. */
type Row = Int32Array

const hasBit = (row: Row, i: number): boolean => (row[i >>> 5]! & (1 << (i & 31))) !== 0
const setBit = (row: Row, i: number): void => {
  row[i >>> 5]! |= 1 << (i & 31)
}
const orInto = (row: Row, other: Row): Row => {
  for (let w = 0; w < row.length; w++) row[w]! |= other[w]!
  return row
}
const lowest = (bits: number) => 31 - Math.clz32(bits & -bits)
/** The states of a row, in order. */
const eachBit = (row: Row, f: (i: number) => void): void => {
  for (let w = 0; w < row.length; w++) for (let bits = row[w]!; bits !== 0; bits &= bits - 1) f((w << 5) | lowest(bits))
}

/**
 * The positions that may be read next from some place in the pattern: all of them, and those reached by crossing
 * capture tags (`tagged`). The tags aren't written out for each position: they are `tags`, then those of the one of
 * `parts` that has the position (an edge's tags are fixed by its source and target, rules.md §9.6), and what stands
 * further on in the pattern shares its parts.
 */
interface Reach {
  readonly row: Row
  readonly tagged: Row | undefined
  readonly tags: Tags
  readonly parts: readonly Reach[]
  /** With `tags`: what is crossed to each position asked for so far. */
  readonly links: Map<number, Link>
}

/** Tags crossed one after the other: the first, and those after it. */
interface Link { readonly tag: number; readonly rest: Link | undefined }

const link = (tags: Tags, rest: Link | undefined): Link | undefined => tags.reduceRight<Link | undefined>((after, tag) => ({ tag, rest: after }), rest)

const untagged = (row: Row): Reach => ({ row, tagged: undefined, tags: NO_TAGS, parts: [], links: new Map() })

const union = (a: Reach, b: Reach): Reach => ({
  row: orInto(a.row.slice(), b.row),
  tagged: a.tagged === undefined ? b.tagged : b.tagged === undefined ? a.tagged : orInto(a.tagged.slice(), b.tagged),
  tags: NO_TAGS,
  parts: [a, b].filter((x) => x.tagged !== undefined),
  links: new Map(),
})

/** The same positions, reached after crossing `tags`. */
const crossing = (tags: Tags, a: Reach): Reach =>
  tags.length === 0 ? a : { row: a.row, tagged: a.row, tags, parts: a.tagged === undefined ? [] : [a], links: new Map() }

/** What is crossed to the tagged position `q`. */
function linkTo(reach: Reach, q: number): Link | undefined {
  const way: Reach[] = []
  let known: Link | undefined
  for (let r: Reach | undefined = reach; r !== undefined && known === undefined; r = r.parts.find((p) => hasBit(p.tagged!, q))) {
    known = r.links.get(q)
    if (known === undefined && r.tags.length > 0) way.push(r)
  }
  for (let i = way.length - 1; i >= 0; i--) way[i]!.links.set(q, (known = link(way[i]!.tags, known)!))
  return known
}

/** What follows a state: the positions read next, and whether the text may end there, crossing which tags. */
interface After {
  readonly reach: Reach
  readonly final: boolean
  readonly finalTags: Link | undefined
  /** The first and last words of `reach.row` that aren't 0. */
  readonly from: number
  readonly to: number
  /**
   * Of a deterministic automaton: the one target for each atom, 0 for none, negative where the edge crosses tags. Made
   * when a match first gets here. All of them are at most P × (2R + 1) numbers, which the load cost of the use bounds.
   */
  next: Int16Array | undefined
}
const afterOf = (reach: Reach, final: boolean, finalTags?: Link): After => {
  let [from, to] = [0, reach.row.length - 1]
  while (from <= to && reach.row[from] === 0) from++
  while (to >= from && reach.row[to] === 0) to--
  return { reach, final, finalTags, from, to, next: undefined }
}

/** The tags of the edge to position `q`, if it crosses some. */
const tagsTo = ({ reach }: After, q: number): Link | undefined => (reach.tagged !== undefined && hasBit(reach.tagged, q) ? linkTo(reach, q) : undefined)

// ── the position automaton ──────────────────────────────────

export interface Automaton {
  /** What each state reads: 0 is the start, which reads nothing, 1… are positions. */
  readonly classes: readonly (readonly Range[])[]
  /** What follows each state; states followed by the same share it. */
  readonly after: readonly After[]
  readonly words: number
  /** Atom boundaries: atom i is [bounds[i], bounds[i+1]), wholly inside or outside each set; at most 2R + 1 of them. */
  readonly bounds: Int32Array
  /** The positions that read each atom: a row of `words` for each. */
  readonly reads: Row
  readonly atoms: number
  /** The atom of each ASCII code point, -1 for none. */
  readonly ascii: Int16Array
  /** Capture offsets of a match: two for each slot. */
  readonly offsets: number
  readonly maxLength: number
  /** Every state has at most one edge per atom: one path. */
  readonly deterministic: boolean
  /** A text with two readings, if there is one (rules.md §5.5). */
  readonly witness: string | undefined
  /** The pattern's width (rules.md §7.5); 1 for an ambiguous one. */
  readonly width: number
  /** Made when a match first needs them. */
  subsets: Subsets | undefined
  /** Scratch space of `match`. */
  readonly mark: Int32Array
  stamp: number
  trail: Trail | undefined
}

/** The automaton of a pattern whose load cost is paid, checked for ambiguity. `slots`: its captures, 0 to leave their tags out. The steps are row operations. */
export function automaton(pattern: Pat, slots: number, cost: LoadCost): Automaton {
  if (pattern.of.conflict) return unread(conflicting(pattern))
  const { nodes, classes } = expansion(pattern, slots > 0, cost)
  const n = classes.length
  const words = (n + 31) >>> 5
  const nothing = untagged(new Int32Array(words))

  // Bottom up: the positions each node may start with.
  const first: Reach[] = new Array(nodes.length)
  nodes.forEach((x, id) => {
    cost.step(1 + x.kids.length)
    switch (x.k) {
      case "eps": first[id] = nothing; return
      case "pos": {
        const row = new Int32Array(words)
        setBit(row, x.v)
        first[id] = untagged(row)
        return
      }
      case "opt": case "star": first[id] = first[x.kids[0]!]!; return
      case "cap": first[id] = slots > 0 ? crossing([2 * x.v], first[x.kids[0]!]!) : first[x.kids[0]!]!; return
      case "alt": first[id] = x.kids.map((k) => first[k]!).reduce(union); return
      case "seq": {
        let all = nothing
        let crossed = NO_TAGS
        for (const k of x.kids) {
          const kid = nodes[k]!
          if (kid.k !== "eps") all = all === nothing ? crossing(crossed, first[k]!) : union(all, crossing(crossed, first[k]!))
          if (kid.empty === NEVER) break
          crossed = append(crossed, kid.tags)
        }
        first[id] = all
      }
    }
  })

  // Top down: what may follow each node's end.
  const follow: After[] = new Array(nodes.length)
  const after: After[] = new Array(n)
  const root = nodes.length - 1
  follow[root] = afterOf(nothing, true)
  for (let id = root; id >= 0; id--) {
    const x = nodes[id]!
    const then = follow[id]
    if (then === undefined) continue // a part that was taken into another node
    cost.step(1 + x.kids.length)
    switch (x.k) {
      case "eps": break
      case "pos": after[x.v] = then; break
      case "opt": case "alt": for (const k of x.kids) follow[k] = then; break
      case "star": follow[x.kids[0]!] = afterOf(union(first[id]!, then.reach), then.final, then.finalTags); break
      case "cap": follow[x.kids[0]!] = slots > 0 ? afterOf(crossing([2 * x.v + 1], then.reach), then.final, then.final ? link([2 * x.v + 1], then.finalTags) : undefined) : then; break
      case "seq": {
        let next = then
        for (let i = x.kids.length - 1; i >= 0; i--) {
          const k = x.kids[i]!
          const kid = nodes[k]!
          if (kid.k !== "eps") follow[k] = next
          if (i === 0) break
          if (kid.empty === NEVER) next = afterOf(first[k]!, false)
          else if (kid.k !== "eps" || kid.tags.length > 0) {
            const rest = crossing(kid.tags, next.reach)
            next = afterOf(kid.k === "eps" ? rest : union(first[k]!, rest), next.final, next.final ? link(kid.tags, next.finalTags) : undefined)
          }
        }
      }
    }
  }
  after[0] = afterOf(first[root]!, nodes[root]!.empty !== NEVER, link(nodes[root]!.tags, undefined))

  // The boundaries of the sets cut the alphabet into atoms.
  const bounds = boundaries(new Set(classes))
  const atoms = Math.max(0, bounds.length - 1)
  const reads = new Int32Array(atoms * words)
  cost.step(atoms)
  for (let p = 1; p < n; p++) {
    let taken = 1
    for (const [lo, hi] of classes[p]!) for (let t = atomOf(bounds, lo); t < atoms && bounds[t]! <= hi; t++, taken++) reads[t * words + (p >>> 5)]! |= 1 << (p & 31)
    cost.step(taken)
  }

  const deterministic = isDeterministic(classes, after, cost)
  const found = deterministic ? { witness: undefined, width: 1 } : search(classes, after, bounds, reads, cost)
  return {
    classes, after, words, bounds, reads, atoms,
    ascii: Int16Array.from({ length: 128 }, (_, c) => atomOf(bounds, c)),
    offsets: 2 * slots, maxLength: pattern.of.max, deterministic, ...found,
    subsets: undefined,
    mark: new Int32Array(n), stamp: 0, trail: undefined,
  }
}

/** Where the ranges of the sets start and where they have ended, sorted, each once. */
const boundaries = (sets: ReadonlySet<readonly Range[]>): Int32Array => {
  let n = 0
  for (const rs of sets) n += 2 * rs.length
  const cuts = new Int32Array(n)
  let i = 0
  for (const rs of sets) {
    for (const [lo, hi] of rs) {
      cuts[i++] = lo
      cuts[i++] = hi + 1
    }
  }
  cuts.sort()
  let kept = 0
  for (const c of cuts) if (kept === 0 || c !== cuts[kept - 1]) cuts[kept++] = c
  return cuts.slice(0, kept)
}

/** The start state alone. */
const startSet = ({ after, atoms }: Automaton): Subsets => ({
  sets: [Int32Array.of(0)], end: [after[0]!.final ? 0 : -1], next: new Int32Array(atoms).fill(-2), step: new Int32Array(atoms), steps: [],
  ids: new Map([["0", 0]]), cells: 1 + 2 * atoms,
})

/** The automaton of an ambiguous pattern that isn't built: it is never matched. */
const unread = (witness: string): Automaton => ({
  classes: [[]], after: [], words: 0, bounds: new Int32Array(0), reads: new Int32Array(0), atoms: 0, ascii: new Int16Array(0), offsets: 0, maxLength: 0, deterministic: true, witness, width: 1,
  subsets: undefined, mark: new Int32Array(0), stamp: 0, trail: undefined,
})

/**
 * Whether every state has at most one edge per code point: the sets of its targets don't meet. Each different list
 * of targets is looked at once, its ranges sorted: time about the sum of their runs, which the load cost bounds.
 */
function isDeterministic(classes: readonly (readonly Range[])[], after: readonly After[], cost: LoadCost): boolean {
  for (const { reach } of new Set(after)) {
    const rs: Range[] = []
    eachBit(reach.row, (q) => {
      for (const range of classes[q]!) rs.push(range)
    })
    cost.step(1 + rs.length)
    rs.sort((a, b) => a[0] - b[0])
    for (let i = 1; i < rs.length; i++) if (rs[i]![0] <= rs[i - 1]![1]) return false
  }
  return true
}

/** The atom of a code point, or -1 if no set's boundaries are around it. */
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

/** Whether every text of the automaton is a tag, `[A-Z][A-Za-z0-9_]*`: a first position reads capitals, the others tag characters. */
export function tagOnly(a: Automaton): boolean {
  const within = (rs: readonly Range[], allowed: readonly Range[]) => rs.every(([lo, hi]) => allowed.some(([a0, a1]) => lo >= a0 && hi <= a1))
  const start = a.after[0]
  if (start === undefined || start.final) return false
  let ok = a.classes.every((rs) => within(rs, [...CLASSES.alnum!, [0x5f, 0x5f]]))
  eachBit(start.reach.row, (q) => {
    ok &&= within(a.classes[q]!, CLASSES.upper!)
  })
  return ok
}

// ── ambiguity and width ──────────────────────────────────────

/** A string of code points, made in pieces (a spread of many arguments would overflow the stack). */
const fromCodePoints = (cs: readonly number[]): string => {
  let s = ""
  for (let i = 0; i < cs.length; i += 4096) s += String.fromCodePoint(...cs.slice(i, i + 4096))
  return s
}

/** A text that passes through a part with two empty readings: that part read as the empty text, the others by a shortest text. */
function conflicting(pattern: Pat): string {
  const out: number[] = []
  // The parts still to read, each by a shortest text, or through its part with two empty readings.
  const work: [Pat, boolean][] = [[pattern, true]]
  while (work.length > 0) {
    const [p, through] = work.pop()!
    if (through) {
      const parts = p.k === "seq" || p.k === "alt" ? p.items : p.k === "chars" ? [] : [p.p]
      const at = parts.findIndex((q) => q.of.conflict)
      if (at < 0) continue
      if (p.k === "seq") for (let i = parts.length - 1; i >= 0; i--) work.push([parts[i]!, i === at])
      else work.push([parts[at]!, true])
      continue
    }
    switch (p.k) {
      case "chars": out.push(p.ranges[0]![0]); break
      case "seq": for (let i = p.items.length - 1; i >= 0; i--) work.push([p.items[i]!, false]); break
      case "alt": work.push([p.items.find((q) => q.of.min === p.of.min)!, false]); break
      case "opt": break
      case "cap": work.push([p.p, false]); break
      case "rep": for (let i = 0; i < p.min; i++) work.push([p.p, false])
    }
  }
  return fromCodePoints(out)
}

/** The shortest way from state `from` to a state that `ends`, as code points (each the smallest of its position). */
function shortest(classes: readonly (readonly Range[])[], after: readonly After[], from: number, ends: (state: number) => boolean): number[] {
  const back = new Int32Array(classes.length).fill(-1)
  const queue = [from]
  back[from] = from
  for (let i = 0; i < queue.length; i++) {
    const p = queue[i]!
    if (ends(p)) {
      const cs: number[] = []
      for (let q = p; q !== from; q = back[q]!) cs.push(classes[q]![0]![0])
      return cs.reverse()
    }
    eachBit(after[p]!.reach.row, (to) => {
      if (back[to] !== -1) return
      back[to] = p
      queue.push(to)
    })
  }
  return [] // not reached: every position lies on a text the pattern accepts
}

/** The smallest code point of two sets that meet. */
const meet = (a: readonly Range[], b: readonly Range[]): number => {
  for (let i = 0, j = 0; ; ) {
    const [lo, hi] = [Math.max(a[i]![0], b[j]![0]), Math.min(a[i]![1], b[j]![1])]
    if (lo <= hi) return lo
    if (a[i]![1] < b[j]![1]) i++
    else j++
  }
}

/** The ambiguity check (rules.md §9.6): a text with two readings, if there is one, else the width. */
function search(
  classes: readonly (readonly Range[])[], after: readonly After[], bounds: Int32Array, reads: Row, cost: LoadCost,
): { readonly witness: string | undefined; readonly width: number } {
  // For each position, the positions whose sets meet its own: the or of the rows of its set's atoms, once for each set.
  const words = after[0]!.reach.row.length
  const meets = new Map<readonly Range[], Row>()
  for (const rs of classes) {
    if (meets.has(rs)) continue
    const row = new Int32Array(words)
    let taken = 1
    for (const [lo, hi] of rs) {
      for (let t = atomOf(bounds, lo); t < bounds.length - 1 && bounds[t]! <= hi; t++, taken++) for (let w = 0; w < words; w++) row[w]! |= reads[t * words + w]!
    }
    cost.step(taken)
    meets.set(rs, row)
  }
  const targets = after.map((a) => a.reach.row)
  const found = pairSearch(targets, classes.map((rs) => meets.get(rs)!), after.map((a) => a.final), cost)
  if ("seen" in found) return { witness: undefined, width: degeneracy(found.seen, cost) + 1 }
  // The characters of the pairs that lead to the stop, then where two paths meet, that state's and on to an end.
  const { xs, ys, from, at, meet: then } = found
  const cs: number[] = []
  for (let k = at; from[k]! >= 0; k = from[k]!) cs.push(meet(classes[xs[k]!]!, classes[ys[k]!]!))
  cs.reverse()
  if (then >= 0) cs.push(classes[then]![0]![0], ...shortest(classes, after, then, (p) => after[p]!.final))
  return { witness: fromCodePoints(cs), width: 1 }
}

/**
 * The pair search of §9.6's note (the third part), on rows of bits: `targets` has the row T(s) of each state s (0
 * the start, then the positions), `meets` the positions whose sets meet each position's, `final` whether each state
 * may end the text. When no text has two readings, `seen`: for each position the positions co-live with it. Else the
 * pairs found in order, `(xs[i], ys[i])` each with the index `from[i]` of the pair it was found from (-1 for the
 * first), and the stop: at pair `at`, two different states step into the state `meet` (two paths meet), or with
 * `meet` -1 both may end the text.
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
function pairSearch(targets: readonly Row[], meets: readonly Row[], final: readonly boolean[], cost: LoadCost):
  | { readonly seen: readonly Row[] }
  | { readonly xs: readonly number[]; readonly ys: readonly number[]; readonly from: readonly number[]; readonly at: number; readonly meet: number } {
  const words = targets[0]!.length
  const taken = targets.map(() => new Int32Array(words))
  const seen = targets.map(() => new Int32Array(words))
  // The words of each row of targets from the first to the last that isn't 0: most rows have a few targets close to each other.
  const lo = Int32Array.from(targets, (row) => Math.max(0, row.findIndex((bits) => bits !== 0)))
  const hi = Int32Array.from(targets, (row) => row.reduce((last, bits, w) => (bits === 0 ? last : w), -1))
  const [xs, ys, from] = [[0], [0], [-1]]
  for (let i = 0; i < xs.length; i++) {
    const [p, q] = [xs[i]!, ys[i]!]
    const [tp, tq, tk] = [targets[p]!, targets[q]!, taken[q]!]
    const [firstOfP, lastOfP, firstOfQ, lastOfQ] = [lo[p]!, hi[p]!, lo[q]!, hi[q]!]
    let rows = 1
    if (p !== q) {
      for (let w = Math.max(firstOfP, firstOfQ); w <= lastOfP && w <= lastOfQ; w++) {
        const both = tp[w]! & tq[w]!
        if (both !== 0) return { xs, ys, from, at: i, meet: (w << 5) | lowest(both) } // two paths meet
      }
    }
    for (let w = firstOfP; w <= lastOfP; w++) {
      let bx = tp[w]! & ~tk[w]!
      tk[w]! |= bx
      for (; bx !== 0; bx &= bx - 1) {
        rows++
        const x = (w << 5) | lowest(bx)
        const [mx, sx] = [meets[x]!, seen[x]!]
        for (let v = firstOfQ; v <= lastOfQ; v++) {
          for (let by = tq[v]! & mx[v]! & ~sx[v]!; by !== 0; by &= by - 1) {
            const y = (v << 5) | lowest(by)
            setBit(sx, y)
            setBit(seen[y]!, x)
            xs.push(x)
            ys.push(y)
            from.push(i)
            if (x !== y && final[x] && final[y]) return { xs, ys, from, at: xs.length - 1, meet: -1 } // both may end
          }
        }
      }
    }
    cost.step(rows)
  }
  return { seen }
}

/** The degeneracy of a graph (rules.md §7.5): the most neighbours a node has left when nodes with the fewest are taken away one by one. */
function degeneracy(rows: readonly Row[], cost: LoadCost): number {
  const degree = rows.map((row, x) => {
    let n = 0
    eachBit(row, (y) => {
      if (y !== x) n++
    })
    cost.step(1 + 2 * n) // now, and when x is taken away
    return n
  })
  const buckets: number[][] = []
  const put = (x: number) => (buckets[degree[x]!] ??= []).push(x)
  for (let x = 1; x < rows.length; x++) put(x)
  const gone = new Uint8Array(rows.length)
  let most = 0
  for (let d = 0; d < buckets.length; ) {
    const x = buckets[d]?.pop()
    if (x === undefined) {
      d++
      continue
    }
    if (gone[x] === 1 || degree[x] !== d) continue // put again with fewer neighbours
    gone[x] = 1
    most = Math.max(most, d)
    eachBit(rows[x]!, (y) => {
      if (gone[y] === 1) return
      degree[y]!--
      put(y)
    })
    d = Math.max(0, d - 1)
  }
  return most
}

// ── matching ─────────────────────────────────────────────────

/**
 * The sets of states a text can reach (a DFA), built while matching as texts need them: set 0 is the start
 * state alone, `end[d]` the index in set d of the state that can end the text (-1 for none). At `d·atoms + t`,
 * for set d and atom t: `next`, the set a code point of atom t leads to (-1 for none, -2 while not built), and
 * `step`, the step it takes, -1 when silent. A step keeps, for each state of the set it reaches, the state of set
 * d it came from (its index there) and the tags of the edge it came by: an unambiguous pattern has one path for a
 * text it accepts, which these give back from the end. A step is silent when each state came from the state at its
 * own index by an edge without tags: the path goes through it unchanged. At most `SUBSET_CELLS` states, edges and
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
interface SubsetStep { readonly from: Int32Array; readonly tags: readonly (Link | undefined)[] }
const SUBSET_CELLS = 1 << 16
/** The longest text (in code points) matched with captures by sets of states: its steps are kept, one per code point. */
const TRAIL = 4096
/** A match by sets of states with captures: the step taken at each code point that isn't silent, and its offset. */
interface Trail { readonly steps: Int32Array; readonly offsets: Int32Array }

/** Capture offsets: `[2·slot]` where a capture starts, `[2·slot + 1]` where it ends (UTF-16 indices), -1 if it took no part. */
export type Caps = Int32Array
const NO_CAPS: Caps = new Int32Array(0)

/**
 * Matches `s` in one pass: the capture offsets of the match, in `caps` when it is given (2 for each slot), or
 * undefined when the pattern doesn't accept the text.
 */
export function match(a: Automaton, s: string, caps: Caps = a.offsets === 0 ? NO_CAPS : new Int32Array(a.offsets)): Caps | undefined {
  if (s.length > 2 * a.maxLength) return undefined // more UTF-16 units than twice the code points
  if (a.deterministic) return onePath(a, s, caps)
  if (a.offsets === 0 || Math.min(a.maxLength, s.length) <= TRAIL) {
    const by = bySubsets(a, s, caps)
    if (by !== FULL) return by
  }
  return byState(a, s, caps)
}

/** The atom of the code point `c`, -1 if no position reads it. */
const atomAt = (a: Automaton, c: number) => (c < 128 ? a.ascii[c]! : atomOf(a.bounds, c))
/** The code point at `i` (`codePointAt`, with a fast path for a unit that isn't a high surrogate). */
const pointAt = (s: string, i: number): number => {
  const c = s.charCodeAt(i)
  return c < 0xd800 || c > 0xdbff ? c : s.codePointAt(i)!
}
const nextStamp = (a: Automaton) => {
  if (a.stamp > 2 ** 30) [a.stamp] = [0, a.mark.fill(0)]
  return ++a.stamp
}

/** The target of each atom from a state of a deterministic automaton (`After.next`). */
function targetsOf(a: Automaton, here: After): Int16Array {
  const next = new Int16Array(a.atoms)
  eachBit(here.reach.row, (q) => {
    const to = here.reach.tagged !== undefined && hasBit(here.reach.tagged, q) ? -q : q
    for (const [lo, hi] of a.classes[q]!) for (let t = atomOf(a.bounds, lo); t < next.length && a.bounds[t]! <= hi; t++) next[t] = to
  })
  return (here.next = next)
}

/** A deterministic automaton: one state, its capture offsets set in place. */
function onePath(a: Automaton, s: string, caps: Caps): Caps | undefined {
  // A loop: `fill` costs more on a few elements.
  for (let i = 0; i < caps.length; i++) caps[i] = -1
  const { ascii, after } = a
  let here = after[0]!
  for (let i = 0; i < s.length; i++) {
    let c = s.charCodeAt(i)
    const at = i
    let atom: number
    if (c < 128) atom = ascii[c]!
    else {
      c = pointAt(s, i)
      if (c > 0xffff) i++
      atom = atomOf(a.bounds, c)
    }
    if (atom < 0) return undefined
    let q = (here.next ?? targetsOf(a, here))[atom]!
    if (q <= 0) {
      if (q === 0) return undefined
      q = -q
      for (let tag = tagsTo(here, q); tag !== undefined; tag = tag.rest) caps[tag.tag] = at
    }
    here = after[q]!
  }
  if (!here.final) return undefined
  for (let tag = here.finalTags; tag !== undefined; tag = tag.rest) caps[tag.tag] = s.length
  return caps
}

const NO_TRAIL: Trail = { steps: new Int32Array(0), offsets: new Int32Array(0) }
/** What `bySubsets` gives when a step it needs would pass the cells kept: the match goes state by state instead. */
const FULL: unique symbol = Symbol("subsets full")

/** Sets the offsets of `tags` that aren't set yet: a path followed from its end meets a tag's last crossing first. */
const lastTags = (caps: Caps, tags: Link | undefined, at: number) => {
  for (let x = tags; x !== undefined; x = x.rest) if (caps[x.tag]! < 0) caps[x.tag] = at
}

/**
 * A match by sets of states, one step per code point. With captures, the steps that aren't silent are kept (at
 * most `TRAIL`), and the one path of the text is followed back from the state that ends it.
 */
function bySubsets(a: Automaton, s: string, caps: Caps): Caps | undefined | typeof FULL {
  const sets = (a.subsets ??= startSet(a))
  const { atoms } = a
  const keep = a.offsets > 0
  const { steps: trail, offsets } = keep ? (a.trail ??= { steps: new Int32Array(Math.min(a.maxLength, TRAIL)), offsets: new Int32Array(Math.min(a.maxLength, TRAIL)) }) : NO_TRAIL
  let { next, step } = sets
  let [d, points, n] = [0, 0, 0]
  for (let i = 0; i < s.length; ) {
    const c = pointAt(s, i)
    const atom = atomAt(a, c)
    if (atom < 0 || points++ >= a.maxLength) return undefined
    const x = d * atoms + atom
    if (next[x] === -2) {
      if (!subsetStep(a, sets, d, atom)) return FULL
      ;({ next, step } = sets)
    }
    d = next[x]!
    if (d < 0) return undefined
    if (keep && step[x]! >= 0) {
      trail[n] = step[x]!
      offsets[n++] = i
    }
    i += c > 0xffff ? 2 : 1
  }
  let k = sets.end[d]!
  if (k < 0) return undefined
  if (!keep) return caps
  caps.fill(-1)
  lastTags(caps, a.after[sets.sets[d]![k]!]!.finalTags, s.length)
  for (let m = n - 1; m >= 0; m--) {
    const { tags, from } = sets.steps[trail[m]!]!
    lastTags(caps, tags[k]!, offsets[m]!)
    k = from[k]!
  }
  return caps
}

/** Builds the step from set d on the atom; false when the cells kept would pass `SUBSET_CELLS`. */
function subsetStep(a: Automaton, sets: Subsets, d: number, atom: number): boolean {
  const { mark, atoms, reads, words } = a
  if (sets.cells >= SUBSET_CELLS) return false
  const stamp = nextStamp(a)
  // Each state reached, with the index in set d of the state reaching it and the tags crossed.
  const found: { readonly q: number; readonly k: number; readonly tags: Link | undefined }[] = []
  sets.sets[d]!.forEach((p, k) => {
    const here = a.after[p]!
    for (let w = here.from; w <= here.to; w++) {
      for (let bits = here.reach.row[w]! & reads[atom * words + w]!; bits !== 0; bits &= bits - 1) {
        const q = (w << 5) | lowest(bits)
        if (mark[q] === stamp) continue
        mark[q] = stamp
        found.push({ q, k, tags: tagsTo(here, q) })
      }
    }
  })
  const x = d * atoms + atom
  if (found.length === 0) {
    sets.next[x] = -1
    return true
  }
  found.sort((f, g) => f.q - g.q)
  const key = found.map((f) => f.q).join(",")
  const known = sets.ids.get(key)
  const silent = found.every((f, i) => f.k === i && f.tags === undefined)
  const cells = (silent ? 0 : 2 * found.length) + (known === undefined ? found.length + 2 * atoms : 0)
  if (sets.cells + cells > SUBSET_CELLS) {
    sets.cells = SUBSET_CELLS
    return false
  }
  sets.cells += cells
  const to = known ?? sets.sets.push(Int32Array.from(found, (f) => f.q)) - 1
  if (known === undefined) {
    sets.end.push(found.findIndex((f) => a.after[f.q]!.final))
    sets.ids.set(key, to)
    if (sets.next.length < sets.sets.length * atoms) {
      // Room for twice the sets: the cells kept count each set's row once.
      const [next, step] = [new Int32Array(2 * sets.next.length).fill(-2), new Int32Array(2 * sets.next.length)]
      next.set(sets.next)
      step.set(sets.step)
      sets.next = next
      sets.step = step
    }
  }
  sets.next[x] = to
  sets.step[x] = silent ? -1 : sets.steps.push({ from: Int32Array.from(found, (f) => f.k), tags: found.map((f) => f.tags) }) - 1
  return true
}

/** The tags a path crossed, the last first: paths that part share what they crossed before. */
interface Crossed { readonly tags: Link; readonly at: number; readonly before: Crossed | undefined }

/** A match state by state: the live positions, each with the tags its path crossed. */
function byState(a: Automaton, s: string, caps: Caps): Caps | undefined {
  const { mark, reads, words } = a
  let live: { readonly here: After; readonly crossed: Crossed | undefined }[] = [{ here: a.after[0]!, crossed: undefined }]
  let points = 0
  for (let i = 0; i < s.length; ) {
    const c = pointAt(s, i)
    const atom = atomAt(a, c)
    if (atom < 0 || ++points > a.maxLength) return undefined
    const stamp = nextStamp(a)
    const next: typeof live = []
    for (const { here, crossed } of live) {
      const { row } = here.reach
      for (let w = here.from; w <= here.to; w++) {
        for (let bits = row[w]! & reads[atom * words + w]!; bits !== 0; bits &= bits - 1) {
          const q = (w << 5) | lowest(bits)
          if (mark[q] === stamp) continue
          mark[q] = stamp
          const tags = tagsTo(here, q)
          next.push({ here: a.after[q]!, crossed: tags === undefined ? crossed : { tags, at: i, before: crossed } })
        }
      }
    }
    if (next.length === 0) return undefined
    live = next
    i += c > 0xffff ? 2 : 1
  }
  const end = live.find((x) => x.here.final)
  if (end === undefined) return undefined
  caps.fill(-1)
  lastTags(caps, end.here.finalTags, s.length)
  for (let x = end.crossed; x !== undefined; x = x.before) lastTags(caps, x.tags, x.at)
  return caps
}
