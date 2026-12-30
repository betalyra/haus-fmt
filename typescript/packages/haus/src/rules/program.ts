/**
 * What the conditions of a clause compile to (spec/rules.md §7.2, §7.4,
 * §7.5): one list of operations, each distinct one once, with the interval of
 * each integer (§6.5), the operations a value takes and the steps for each
 * character of its arguments; and the evaluator of a condition (§9.4).
 */
import { compareDecimals, decimalId, decimalOf, type Literal, type NumberLiteral, type TextLiteral } from "./literal.js"
import type { LoadCost } from "../load-cost.js"
import { I64, isComparedOnly, isFloat, type Argument, type Capture, type Code, type ComparedOnly, type Fn, type Instruction, type Interval, type Kind, type Scope } from "./expr.js"
import type { LiteralSet } from "./syntax.js"

/**
 * `len` of anything: at most the default text limit of core §7 (rules.md §6.5). Under a higher limit a length can be
 * more, and no interval that is worked out from it holds: such an operation is `long`, its results checked.
 */
const LENGTHS: Interval = [0n, 16_777_216n]
const NOTHING: Interval = [0n, 0n]

type Leaf =
  | { readonly o: "lit"; readonly v: Literal }
  | { readonly o: "arg"; readonly a: Argument }
  | { readonly o: "cap"; readonly c: Capture }
type Apply =
  | { readonly o: "dflt"; readonly c: Capture; readonly v: Literal }
  | { readonly o: "has"; readonly c: Capture }
  | { readonly o: "ins"; readonly set: LiteralSet }
  | { readonly o: Exclude<Instruction["o"], "lit" | "param" | "name" | "has" | "dflt" | "ins" | "call"> }
/** An operation, or an operand without cost, on the results of operations before it. */
type Operation = (Leaf | Apply) & {
  readonly on: readonly number[]
  readonly kind: Kind
  /** An integer's interval. */
  readonly interval: Interval | undefined
  /** The argument whose characters it holds: a text or number argument itself, a text capture of it, `x ?? d` on one. */
  readonly of: number | undefined
  /** An integer worked out from a `len`: it can leave its interval (`LENGTHS`), to any size. */
  readonly long: boolean
}
/** What gives an integer of any size from integers of any size: not `mod`, whose result is below its literal. */
const GROWS: ReadonlySet<string> = new Set(["+", "-", "*", "div", "neg", "if"])

/** The operations a set lookup takes (rules.md §7.4): 1 + ⌈log₂ k⌉. */
const lookups = (set: LiteralSet): number => 1 + Math.ceil(Math.log2(set.items.length))
const LEAVES: ReadonlySet<string> = new Set(["lit", "arg", "cap"])
const COMPARES: ReadonlySet<string> = new Set(["==", "!=", "<", "<=", ">", ">=", "inr"])

const min = (a: bigint, b: bigint) => (a < b ? a : b)
const max = (a: bigint, b: bigint) => (a > b ? a : b)
const floorDiv = (a: bigint, b: bigint) => (a % b < 0n ? a / b - 1n : a / b)
const floorMod = (a: bigint, b: bigint) => ((a % b) + b) % b

/** The calls compiled so far for some conditions that are counted together (rules.md §7.2, "Entries"), by function and operands. */
export type Calls = Map<string, number>

export class Program {
  private readonly all: Operation[] = []
  private readonly ids = new Map<string, number>()
  /** The operations some condition's result needs (rules.md §7.2), and how many others or conditions take each. */
  private readonly uses = new Map<number, number>()
  /** Operations of rules.md §7.4 for one value. */
  operations = 0
  /** Steps for each character of an argument (rules.md §7.5), by the argument's index. */
  readonly steps = new Map<number, number>()

  /** `tooWide` is told of an integer that may leave 64 bits. */
  constructor(private readonly tooWide: (why: string) => void, private readonly cost: LoadCost) {}

  step(argument: number, count: number): void {
    this.steps.set(argument, (this.steps.get(argument) ?? 0) + count)
  }

  /** Whether the operations read an argument. */
  *read(): Iterable<number> {
    for (const id of this.uses.keys()) {
      const x = this.all[id]!
      if (x.o === "arg") yield x.a.index
    }
  }

  private add(key: string, x: Leaf | Apply, on: readonly number[], kind: Kind, interval?: Interval, of?: number): number {
    const known = this.ids.get(key)
    if (known !== undefined) return known
    if (interval !== undefined && x.o !== "lit" && (interval[0] < I64[0] || interval[1] > I64[1])) {
      this.tooWide(`an intermediate value may leave 64 bits: ${interval[0]}..${interval[1]}`)
      interval = NOTHING // the rule is refused: no wider numbers are worked out from it
    }
    const long = kind === "int" && GROWS.has(x.o) && on.some((k) => this.all[k]!.o === "len" || this.all[k]!.long)
    const id = this.all.push({ ...x, on, kind, interval, of, long }) - 1
    this.ids.set(key, id)
    return id
  }

  private literal(v: Literal): number {
    return this.add(v.id, { o: "lit", v }, [], v.k === "str" ? "text" : v.whole === undefined ? "fraction" : "int", v.k === "num" && v.whole !== undefined ? [v.whole, v.whole] : undefined)
  }

  /**
   * Compiles an expression whose kinds are right, and gives its result's operation. Each distinct call in it is
   * compiled once for `calls`; `pay` is given the nodes of its function's body before.
   */
  compile(code: Code, scope: Scope, calls: Calls, pay: (nodes: number) => void): number {
    this.cost.step(code.nodes)
    const stack: number[] = []
    const frames: { readonly list: readonly Instruction[]; at: number; readonly args: readonly number[]; readonly call: string }[] = [{ list: code.list, at: 0, args: [], call: "" }]
    for (;;) {
      const frame = frames[frames.length - 1]!
      const i = frame.list[frame.at++]
      if (i === undefined) {
        frames.pop()
        if (frames.length === 0) return stack.pop()!
        calls.set(frame.call, stack[stack.length - 1]!)
        continue
      }
      if (i.o !== "call") {
        stack.push(this.instruction(i, scope, frame.args, stack))
        continue
      }
      const args = stack.splice(stack.length - i.count, i.count)
      const call = `${i.fn.id}(${args.join()})`
      const known = calls.get(call)
      if (known !== undefined) stack.push(known)
      else {
        pay(i.fn.code.nodes)
        this.cost.step(i.fn.code.nodes)
        frames.push({ list: i.fn.code.list, at: 0, args, call })
      }
    }
  }

  private instruction(i: Exclude<Instruction, { readonly o: "call" }>, scope: Scope, args: readonly number[], stack: number[]): number {
    const capture = (name: string): Capture => (scope.get(name) as { readonly c: Capture }).c
    const captured = (c: Capture): number =>
      this.add(`c${c.match}.${c.slot}`, { o: "cap", c }, [], c.range === undefined ? "text" : "int", c.range, c.range === undefined ? c.argument : undefined)
    switch (i.o) {
      case "lit": return this.literal(i.v)
      case "param": return args[i.i]!
      case "name": {
        const v = scope.get(i.name)!
        if (v.k === "cap") return captured(v.c)
        const { a } = v
        return this.add(`a${a.index}`, { o: "arg", a }, [], a.kind, a.range, a.kind === "text" || (isComparedOnly(a.kind) && !isFloat(a.kind)) ? a.index : undefined)
      }
      case "has": {
        const c = capture(i.name)
        return this.add(`has ${c.match}.${c.slot}`, { o: "has", c }, [], "bool")
      }
      case "dflt": {
        const c = capture(i.name)
        const d = (i.v as NumberLiteral).whole
        return this.add(`?? ${c.match}.${c.slot} ${i.v.id}`, { o: "dflt", c, v: i.v }, [], c.range === undefined ? "text" : "int",
          c.range === undefined ? undefined : [min(c.range[0], d!), max(c.range[1], d!)], c.range === undefined ? c.argument : undefined)
      }
      case "ins": {
        const a = stack.pop()!
        if (this.all[a]!.kind === "int" && i.set.items.some((x) => x.k === "num" && (x.whole! < I64[0] || x.whole! > I64[1]))) this.tooWide("a literal of a set is outside 64 bits")
        return this.add(`in ${a} ${i.set.id}`, { o: "ins", set: i.set }, [a], "bool")
      }
    }
    const count = i.o === "if" || i.o === "inr" ? 3 : i.o === "len" || i.o === "not" || i.o === "neg" ? 1 : 2
    const on = stack.splice(stack.length - count, count)
    const [a, b, c] = on.map((id) => this.all[id]!) as [Operation, Operation, Operation]
    const x = a.interval ?? NOTHING
    const y = b?.interval ?? NOTHING
    const integer = (v: Interval) => this.add(`${i.o} ${on.join()}`, { o: i.o }, on, "int", v)
    switch (i.o) {
      case "len": return integer(LENGTHS)
      case "neg": return integer([-x[1], -x[0]])
      case "+": return integer([x[0] + y[0], x[1] + y[1]])
      case "-": return integer([x[0] - y[1], x[1] - y[0]])
      case "*": {
        const [k, v] = b.o === "lit" ? [y[0], x] : [x[0], y]
        return integer([min(v[0] * k, v[1] * k), max(v[0] * k, v[1] * k)])
      }
      case "div": return integer([floorDiv(x[0], y[0]), floorDiv(x[1], y[0])])
      case "mod": return integer([0n, y[0] - 1n])
      case "if":
        if (b.kind !== "bool") return integer([min(y[0], c.interval![0]), max(y[1], c.interval![1])])
    }
    return this.add(`${i.o} ${on.join()}`, { o: i.o }, on, "bool")
  }

  /** Counts the operations that `root`, a condition's result, needs and no condition before needed. */
  need(root: number): void {
    const work = [root]
    while (work.length > 0) {
      const id = work.pop()!
      this.cost.step(1)
      const uses = this.uses.get(id)
      this.uses.set(id, (uses ?? 0) + 1)
      if (uses !== undefined) continue
      const x = this.all[id]!
      work.push(...x.on)
      if (LEAVES.has(x.o)) continue
      const cost = x.o === "ins" ? lookups(x.set) : 1
      this.operations += cost
      const reads = new Set(x.on.map((k) => this.all[k]!).filter((y) => y.of !== undefined && (y.kind !== "UInt64" || x.o === "ins") && (x.o !== "len" || y.o === "arg")).map((y) => y.of!))
      if (x.o === "ins" || x.o === "len" || COMPARES.has(x.o)) for (const argument of reads) this.step(argument, cost)
    }
  }

  /** The value of an expression of literals only, once its integers are known to fit 64 bits. */
  constant(root: number): unknown {
    this.cost.step(root + 1)
    const values: unknown[] = []
    for (let id = 0; id <= root; id++) {
      const x = this.all[id]!
      const built = operation(x, x.on.map((k): Built => ({ c: values[k] })), x.on.map((k) => this.all[k]!), BIG)
      if (!("c" in built)) throw new Error("not a constant")
      values.push(built.c)
    }
    return values[root]
  }

  /**
   * Evaluators of conditions, each operation computed at most once for one run of the clause (`Env.run`). A
   * condition whose integers may leave ±2^53 is computed in doubles that are checked, and again with BigInts when
   * one does leave them.
   */
  evaluators(): (root: number) => Eval | boolean {
    const fast = this.builder(FAST)
    const slow = this.builder(BIG)
    return (root) => {
      const built = fast(root)
      if ("c" in built) return built.c as boolean
      const { f } = built
      if (!this.wide(root)) return f as Eval
      const exact = slow(root)
      return "c" in exact ? (exact.c as boolean) : checked(f, exact.f)
    }
  }

  /** Whether an integer that `root` needs may leave ±2^53. */
  private wide(root: number): boolean {
    const seen = new Set([root])
    for (const id of seen) {
      this.cost.step(1)
      const x = this.all[id]!
      if (isWide(x)) return true
      // A literal compared with a compared-only number is taken as that type's (`comparable`).
      const compared = x.on.some((k) => isComparedOnly(this.all[k]!.kind))
      for (const k of x.on) if (!compared || this.all[k]!.o !== "lit") seen.add(k)
    }
    return false
  }

  /** Operations as closures; one that several take keeps its value for the run. A clause has at most 96, so this recursion is shallow. */
  private builder(mode: Mode): (id: number) => Built {
    const built = new Map<number, Built>()
    const single = (id: number) => this.uses.get(id) === 1
    const go = (id: number): Built => {
      const known = built.get(id)
      if (known !== undefined) return known
      const x = this.all[id]!
      this.cost.step(x.o === "ins" ? x.set.items.length : 1)
      let b = this.chain(x, single, go, mode) ?? operation(x, x.on.map(go), x.on.map((k) => this.all[k]!), mode)
      if (!("c" in b) && !single(id) && !LEAVES.has(x.o)) b = { f: kept(b.f) }
      built.set(id, b)
      return b
    }
    return go
  }

  /** The operands of a chain `a op b op c` whose steps nothing else takes, in order; undefined for another operation. */
  private operands(x: Operation, single: (id: number) => boolean, same: (y: Operation) => boolean): { readonly first: number; readonly rest: readonly (readonly [string, number])[] } | undefined {
    if (!same(x)) return undefined
    const rest: [string, number][] = []
    let first = -1
    for (let y = x; ; y = this.all[first]!) {
      rest.push([y.o, y.on[1]!])
      first = y.on[0]!
      if (!single(first) || !same(this.all[first]!)) return { first, rest: rest.reverse() }
    }
  }

  /** A long `and`, `or` or sum as one closure: a loop over its operands. */
  private chain(x: Operation, single: (id: number) => boolean, go: (id: number) => Built, mode: Mode): Built | undefined {
    if (x.o === "and" || x.o === "or") {
      const { first, rest } = this.operands(x, single, (y) => y.o === x.o)!
      const ids = [first, ...rest.map(([, id]) => id)]
      const every = x.o === "and"
      const parts: Eval[] = []
      for (let i = 0; i < ids.length; ) {
        // `has(a) or not has(b) or …` on one match is one test.
        const group: { readonly c: Capture; readonly present: boolean }[] = []
        for (let p = this.presence(ids[i]!); p !== undefined && (group.length === 0 || group[0]!.c.match === p.c.match); p = i < ids.length ? this.presence(ids[i]!) : undefined) {
          group.push(p)
          i++
        }
        if (group.length > 0) {
          parts.push(presenceOf(group, every))
          continue
        }
        const b = go(ids[i++]!)
        if (!("c" in b)) parts.push(b.f as Eval)
        else if (b.c !== every) return { c: !every }
      }
      if (parts.length === 0) return { c: every }
      if (parts.length === 1) return { f: parts[0]! }
      return { f: allOf(parts, every) }
    }
    if (mode !== FAST) return undefined
    // A sum that may leave ±2^53 is none of them, also inside one that comes back: its result is checked by itself.
    const sum = this.operands(x, single, (y) => (y.o === "+" || y.o === "-") && !isWide(y))
    if (sum === undefined) return undefined
    const terms = [["+", sum.first] as const, ...sum.rest].map(([sign, id]) => this.term(id, single, sign === "-" ? -1 : 1))
    if (terms.some((t) => t === undefined)) return undefined
    return { f: sumOf(terms as readonly Term[]) }
  }

  private presence(id: number): { readonly c: Capture; readonly present: boolean } | undefined {
    const x = this.all[id]!
    if (x.o === "has") return { c: x.c, present: true }
    const y = x.o === "not" ? this.all[x.on[0]!]! : undefined
    return y?.o === "has" ? { c: y.c, present: false } : undefined
  }

  /** An operand of a sum that is a literal or an integer capture, times a literal when it has one, all within ±2^53. */
  private term(id: number, single: (id: number) => boolean, sign: number): Term | undefined {
    const x = this.all[id]!
    if (isWide(x)) return undefined
    if (x.o === "lit") return { c: undefined, d: sign * Number((x.v as NumberLiteral).whole), k: 1 }
    if (x.o === "cap") return { c: x.c, d: 0, k: sign }
    if (x.o === "dflt") return { c: x.c, d: Number((x.v as NumberLiteral).whole), k: sign }
    if (x.o !== "*" || !single(id)) return undefined
    const [a, b] = x.on.map((k) => this.all[k]!) as [Operation, Operation]
    const [of, by] = b.o === "lit" ? [x.on[0]!, b] : [x.on[1]!, a]
    return this.all[of]!.o === "cap" || this.all[of]!.o === "dflt" ? this.term(of, single, sign * Number(((by as { readonly v: Literal }).v as NumberLiteral).whole)) : undefined
  }
}

// ── evaluation ───────────────────────────────────────────────

/** What a check of a clause reads: its arguments, and for each `is` its text and capture offsets; and what the operations of this run gave. */
export interface Env {
  readonly args: readonly unknown[]
  readonly texts: string[]
  readonly caps: ArrayLike<number>[]
  run: number
}
export const newEnv = (args: readonly unknown[], matches: number): Env =>
  ({ args, texts: new Array<string>(matches).fill(""), caps: new Array<ArrayLike<number>>(matches).fill([]), run: 0 })

type Value = unknown
export type Eval = (env: Env) => Value
/** An operation built: a constant, or a closure. */
type Built = { readonly c: Value } | { readonly f: Eval }

/** Integers as doubles, checked where their interval passes 2^53, or as BigInts. */
type Mode = "fast" | "big"
const [FAST, BIG]: readonly [Mode, Mode] = ["fast", "big"]
const SAFE = BigInt(Number.MAX_SAFE_INTEGER)
/** Whether an integer may leave ±(2^53 − 1). */
const isWide = (x: Operation): boolean => x.long || (x.interval !== undefined && !(fits(x.interval[0]) && fits(x.interval[1])))
const fits = (n: bigint): boolean => n >= -SAFE && n <= SAFE

/** Thrown on an integer beyond ±(2^53 − 1). */
const UNSAFE: unique symbol = Symbol("beyond 2^53")
/**
 * An integer within ±(2^53 − 1), as it is; another throws `UNSAFE`. On integers within it, `+`, `-`, `*`, `div`
 * and `mod` in doubles are exact as long as their result is too, and a result beyond rounds to a double beyond
 * (rounding keeps order, and 2^53 is a double): checking each result is enough.
 */
const safe = (x: number): number => {
  if (x <= Number.MAX_SAFE_INTEGER && x >= -Number.MAX_SAFE_INTEGER) return x
  throw UNSAFE
}

/** `f`, or `exact`, the same in BigInts, when an integer leaves ±(2^53 − 1). */
const checked = (f: Eval, exact: Eval): Eval => (env) => {
  try {
    return f(env)
  } catch (e) {
    if (e === UNSAFE) return exact(env)
    throw e
  }
}
/** A long `and` (`every`) or `or`: its operands in order, up to the one that decides. */
const allOf = (parts: readonly Eval[], every: boolean): Eval => (env) => {
  for (let i = 0; i < parts.length; i++) if (parts[i]!(env) !== every) return !every
  return every
}

/** Computes an operation once for a run, also one that throws `UNSAFE`. */
const kept = (f: Eval): Eval => {
  let run = -1
  let failed = false
  let value: Value
  return (env) => {
    if (run !== env.run) {
      run = env.run
      failed = true
      value = f(env)
      failed = false
    }
    if (failed) throw UNSAFE
    return value
  }
}

export const codePoints = (s: string): number => {
  let n = 0
  for (let i = 0; i < s.length; i++) if ((s.charCodeAt(i) & 0xfc00) !== 0xdc00) n++
  return n
}

/**
 * The number written by the ASCII digits `s[from, to)`: exact below 2^53; one beyond reads as a double of at
 * least 2^53 (each step rounds to a double, which keeps the order).
 */
export const digitsValue = (s: string, from: number, to: number): number => {
  let v = 0
  for (let i = from; i < to; i++) v = v * 10 + (s.charCodeAt(i) - 48)
  return v
}

/** Whether every (or any) of the captures of one match took part, or didn't, as wanted. */
const presenceOf = (ps: readonly { readonly c: Capture; readonly present: boolean }[], every: boolean): Eval => {
  const { match } = ps[0]!.c
  const at = Int32Array.from(ps, (p) => 2 * p.c.slot)
  const want = ps.map((p) => p.present)
  return (env) => {
    const caps = env.caps[match]!
    for (let k = 0; k < at.length; k++) if (caps[at[k]!]! >= 0 === want[k] !== every) return !every
    return every
  }
}

/** A term of a sum: an integer capture (`d` when it took no part), or `d`; times `k`. */
interface Term { readonly c: Capture | undefined; readonly d: number; readonly k: number }

/** A sum whose every value is within ±2^53: the captures read in place. */
const sumOf = (terms: readonly Term[]): Eval => (env) => {
  let sum = 0
  for (let i = 0; i < terms.length; i++) {
    const { c, d, k } = terms[i]!
    let v = d
    if (c !== undefined) {
      const caps = env.caps[c.match]!
      const start = caps[2 * c.slot]!
      if (start >= 0) v = digitsValue(env.texts[c.match]!, start, caps[2 * c.slot + 1]!)
    }
    sum += v * k
  }
  return sum
}

const NUMBERS: Record<string, (a: number, b: number) => number> = {
  "+": (a, b) => a + b, "-": (a, b) => a - b, "*": (a, b) => a * b,
  div: (a, b) => { const r = a % b; return (a - r) / b - (r < 0 ? 1 : 0) },
  mod: (a, b) => { const r = a % b; return r < 0 ? r + b : r + 0 },
}
const BIGINTS: Record<string, (a: bigint, b: bigint) => bigint> = { "+": (a, b) => a + b, "-": (a, b) => a - b, "*": (a, b) => a * b, div: floorDiv, mod: floorMod }

type Ordered = number
/** A comparison by the host's order, for numbers, BigInts and, with `==` and `!=`, texts. */
const COMPARISONS: Record<string, (a: Ordered, b: Ordered) => boolean> = {
  "==": (a, b) => a === b, "!=": (a, b) => a !== b, "<": (a, b) => a < b, "<=": (a, b) => a <= b, ">": (a, b) => a > b, ">=": (a, b) => a >= b,
}

/** `f` of operands, worked out now when they are constants. One beyond 2^53 throws when a condition takes it, not now. */
const map1 = (a: Built, f: (a: Value) => Value): Built => {
  if ("c" in a) {
    try {
      return { c: f(a.c) }
    } catch (e) {
      if (e !== UNSAFE) throw e
      return { f: () => { throw UNSAFE } }
    }
  }
  const g = a.f
  return { f: (env) => f(g(env)) }
}
const map2 = (a: Built, b: Built, f: (a: Value, b: Value) => Value): Built => {
  if ("c" in b) {
    const k = b.c
    return map1(a, (x) => f(x, k))
  }
  const h = b.f
  if ("c" in a) {
    const k = a.c
    return { f: (env) => f(k, h(env)) }
  }
  const g = a.f
  return { f: (env) => f(g(env), h(env)) }
}

/** Whether a sorted list has a value: numbers or BigInts, by a binary search. */
const has = (sorted: readonly Ordered[], v: Ordered): boolean => {
  let lo = 0
  let hi = sorted.length - 1
  while (lo <= hi) {
    const mid = (lo + hi) >> 1
    if (sorted[mid]! < v) lo = mid + 1
    else if (sorted[mid]! > v) hi = mid - 1
    else return true
  }
  return false
}

/** An operand of a comparison: as it is, but a literal or a Decimal in the form that `kind` compares in. */
const comparable = (kind: ComparedOnly, x: Operation, b: Built): Built => {
  if (x.o === "lit") {
    const v = x.v as NumberLiteral
    return { c: kind === "Decimal" ? v.decimal : isFloat(kind) ? Number(v.whole) : v.whole }
  }
  return kind === "Decimal" ? map1(b, (s) => decimalOf(s as string)) : b
}

const byDecimal = (test: (a: Ordered, b: Ordered) => boolean) => (a: Value, b: Value) => test(compareDecimals(a as never, b as never), 0)

/**
 * Which string literal of the schema a text is, if it is one: one written there, or the default of `x ?? d` when `x`
 * took no part. A literal can be far longer than the value, so nothing reads its characters when a value is checked
 * (rules.md §7.2, "Literals of the schema"): two are compared by which they are.
 */
const literalAt = (x: Operation): ((env: Env) => TextLiteral | undefined) => {
  if (x.o === "lit" && x.v.k === "str") {
    const { v } = x
    return () => v
  }
  if (x.o !== "dflt" || x.v.k !== "str") return () => undefined
  const { c, v } = x
  return (env) => (env.caps[c.match]![2 * c.slot]! >= 0 ? undefined : v)
}
const isText = (x: Operation): boolean => x.kind === "text" && (x.o === "lit" || x.o === "dflt")

/** An operation on one text that may be a literal: `f` of its characters, or what `known` says of the literal. */
const onText = (x: Operation, a: Built, f: (v: string) => Value, known: (v: TextLiteral) => Value): Built => {
  if (x.o === "lit") return { c: known(x.v as TextLiteral) }
  if (x.o !== "dflt" || "c" in a) return map1(a, f as (v: Value) => Value)
  const literal = literalAt(x)
  const ofLiteral = known(x.v as TextLiteral)
  const g = a.f
  return { f: (env) => (literal(env) === undefined ? f(g(env) as string) : ofLiteral) }
}

/** One operation on operands already built (`on` says what they are). */
function operation(x: Operation, operands: readonly Built[], on: readonly Operation[], mode: Mode): Built {
  const big = mode === BIG
  const [a, b, c] = operands as [Built, Built, Built]
  const compared = on.map((y) => y.kind).find(isComparedOnly)
  switch (x.o) {
    case "lit": {
      if (x.v.k === "str") return { c: x.v.value }
      const { whole } = x.v
      if (big || whole === undefined) return { c: whole }
      // Beyond 2^53 only for BigInts: a condition that takes it throws here.
      return isWide(x) ? { f: () => safe(Infinity) } : { c: Number(whole) }
    }
    case "arg": {
      const { index, kind } = x.a
      if (kind !== "int") return { f: (env) => env.args[index] }
      if (big) return { f: (env) => BigInt(env.args[index] as number) }
      return isWide(x) ? { f: (env) => safe(Number(env.args[index])) } : { f: (env) => env.args[index] }
    }
    case "cap": case "dflt": {
      const [match, start, end] = [x.c.match, 2 * x.c.slot, 2 * x.c.slot + 1]
      const read = x.c.range === undefined ? (s: string, from: number, to: number): Value => s.slice(from, to)
        : big ? (s: string, from: number, to: number) => BigInt(s.slice(from, to))
        : isWide(x) ? (s: string, from: number, to: number) => safe(digitsValue(s, from, to))
        : digitsValue
      // A default beyond 2^53 is exactly itself only as a BigInt: a condition that takes it throws here.
      const inexact = x.o === "dflt" && x.v.k === "num" && !big && !fits(x.v.whole!)
      const d = x.o === "cap" ? undefined : x.v.k === "str" ? x.v.value : big ? x.v.whole : Number(x.v.whole)
      return {
        f: (env) => {
          const caps = env.caps[match]!
          return caps[start]! >= 0 ? read(env.texts[match]!, caps[start]!, caps[end]!) : inexact ? safe(Infinity) : d
        },
      }
    }
    case "has": {
      const [match, start] = [x.c.match, 2 * x.c.slot]
      return { f: (env) => env.caps[match]![start]! >= 0 }
    }
    case "len": {
      const number: (n: number) => Value = big ? BigInt : (n) => n
      if (on[0]!.kind === "text") return onText(on[0]!, a, (s) => number(codePoints(s)), (v) => number(v.length))
      return map1(a, (v) => number(v instanceof Map ? v.size : (v as { readonly length: number }).length))
    }
    case "not": return map1(a, (v) => !v)
    case "neg": return map1(a, big ? (v) => -(v as bigint) : (v) => 0 - (v as number))
    case "if": {
      if ("c" in a) return a.c ? b : c
      const [f, g, h] = [a.f, "c" in b ? () => b.c : b.f, "c" in c ? () => c.c : c.f]
      return { f: (env) => (f(env) ? g(env) : h(env)) }
    }
    case "and": return map2(a, b, (v, w) => v && w)
    case "or": return map2(a, b, (v, w) => v || w)
    case "+": case "-": case "*": case "div": case "mod": {
      if (big) return map2(a, b, BIGINTS[x.o] as never)
      const f = NUMBERS[x.o]!
      return map2(a, b, (isWide(x) ? (v: number, w: number) => safe(f(v, w)) : f) as never)
    }
    case "inr": {
      const within = (v: Value, lo: Built, hi: Built, le: (a: Value, b: Value) => boolean): Built => {
        if ("c" in lo && "c" in hi) return { c: le(lo.c, v) && le(v, hi.c) }
        const [f, g] = ["c" in lo ? () => lo.c : lo.f, "c" in hi ? () => hi.c : hi.f]
        return { f: (env) => le(f(env), v) && le(v, g(env)) }
      }
      const le = (compared === "Decimal" ? byDecimal(COMPARISONS["<="]!) : COMPARISONS["<="]!) as (a: Value, b: Value) => boolean
      const [v, lo, hi] = compared === undefined ? [a, b, c] : [comparable(compared, on[0]!, a), comparable(compared, on[1]!, b), comparable(compared, on[2]!, c)]
      if ("c" in v) return within(v.c, lo, hi, le)
      const f = v.f
      if ("c" in lo && "c" in hi) {
        const [p, q] = [lo.c, hi.c]
        return compared === "Decimal" ? { f: (env) => { const w = f(env); return le(p, w) && le(w, q) } } : { f: (env) => { const w = f(env) as number; return (p as number) <= w && w <= (q as number) } }
      }
      const [g, h] = ["c" in lo ? () => lo.c : lo.f, "c" in hi ? () => hi.c : hi.f]
      return { f: (env) => { const w = f(env); return le(g(env), w) && le(w, h(env)) } }
    }
    case "ins": {
      const { items } = x.set
      if (on[0]!.kind === "text") {
        const values = items.map((v) => (v as { readonly value: string }).value)
        const set = values.length > 4 ? new Set(values) : undefined
        return onText(on[0]!, a, set === undefined ? (v) => values.includes(v) : (v) => set.has(v), (v) => items.includes(v))
      }
      const numbers = items as readonly NumberLiteral[]
      if (compared === "Decimal") {
        const set = new Set(numbers.map((v) => v.id))
        // An operand is a Decimal argument: a literal alone is an integer.
        return map1(a, (v) => set.has(decimalId(decimalOf(v as string))))
      }
      const wholes = numbers.map((v) => v.whole!)
      const values = (compared === undefined ? big : !isFloat(compared)) ? wholes : wholes.filter((v) => v <= SAFE + 1n && v >= -SAFE - 1n).map(Number)
      const sorted = (values as Ordered[]).sort((v, w) => (v < w ? -1 : v > w ? 1 : 0))
      return map1(a, (v) => has(sorted, v as Ordered))
    }
    default: {
      const test = COMPARISONS[x.o]!
      const [v, w] = on as readonly [Operation, Operation]
      if (isText(v) && isText(w)) {
        const [p, q] = [literalAt(v), literalAt(w)]
        const same = x.o === "=="
        if ("c" in a && "c" in b) return { c: ((v as { readonly v: Literal }).v === (w as { readonly v: Literal }).v) === same }
        const [f, g] = ["c" in a ? () => a.c : a.f, "c" in b ? () => b.c : b.f]
        return {
          f: (env) => {
            const [l, m] = [p(env), q(env)]
            return (l !== undefined && m !== undefined ? l === m : f(env) === g(env)) === same
          },
        }
      }
      if (compared === undefined) return map2(a, b, test as never)
      return map2(comparable(compared, on[0]!, a), comparable(compared, on[1]!, b), (compared === "Decimal" ? byDecimal(test) : test) as never)
    }
  }
}
