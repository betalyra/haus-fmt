/**
 * Rule-language spike: conditions. Sizes after inlining (computed without
 * inlining), scope, inlining, kinds with 64-bit intervals, and the evaluator
 * (doubles when a condition stays within 2^53, BigInt otherwise).
 */
import { RuleError, type Expr, type PatAst } from "./syntax.js"

export const LIMITS = { positions: 1024, positionsWithCaptures: 256, count: 255, captures: 32, digits: 18, nodes: 4096 } as const
export type Interval = readonly [bigint, bigint]
const I64: Interval = [-(2n ** 63n), 2n ** 63n - 1n]
const SAFE = 2n ** 53n - 1n
/** `len` of a value that isn't a bounded capture: at most the string limit of core §7. */
export const TEXT_MAX = 16n * 1024n * 1024n

export interface Capture {
  readonly slot: number
  readonly match: number
  readonly int: boolean
  readonly maxLen: number
  readonly absent: boolean
  readonly iv: Interval
}
/** Numbers that are compared only: with one of their own type, or with an integer literal. */
export type CmpNum = "Int" | "UInt64" | "Decimal" | "Float32" | "Float64"
export type ArgType = { readonly k: "text" } | { readonly k: "bytes" } | { readonly k: "int"; readonly iv: Interval } | { readonly k: "cmp"; readonly num: CmpNum }
export type Var = { readonly k: "cap"; readonly c: Capture } | { readonly k: "arg"; readonly index: number; readonly t: ArgType }
export type Scope = Map<string, Var>

/** What a check reads: the clause's arguments, and for each `is` its text and capture offsets. */
export interface Env { readonly args: readonly unknown[]; readonly texts: string[]; readonly caps: (readonly number[])[] }
export interface Fn { readonly params: readonly string[]; readonly body: Expr; readonly size: Form; readonly depth: DepthForm }

export const invalid = (msg: string): never => {
  throw new RuleError("rule-invalid", msg)
}
export const tooLarge = (msg: string): never => {
  throw new RuleError("rule-too-large", msg)
}

// ── sizes after inlining, without inlining ───────────────────

/**
 * A size linear in a function's parameters: `c + Σ k[i]·size(arg i)`, capped above the limit.
 * `k[i]` is 0 exactly when the body doesn't use parameter i: every use counts at least once.
 */
interface Form { readonly c: number; readonly k: readonly number[] }
const CAP = LIMITS.nodes + 1
const plus = (a: Form, b: Form): Form => ({ c: Math.min(CAP, a.c + b.c), k: a.k.map((x, i) => Math.min(CAP, x + b.k[i]!)) })
const times = (n: number, f: Form): Form => ({ c: Math.min(CAP, n * f.c), k: f.k.map((x) => Math.min(CAP, n * x)) })

/** `-5`: a negative number literal, one literal (`-x` and `-(5)` are a unary minus). */
const negativeLiteral = (e: Expr): boolean => e.k === "neg" && e.a.k === "num" && !e.a.paren

/**
 * Nodes after inlining: every node and every literal of a set 1, a negative
 * literal `-5` included, `has(x)` and `x ?? d` 1 each; a call is its body
 * with each parameter replaced by its argument; an argument whose parameter
 * the body doesn't use counts once, as written (inlining drops it, the count
 * doesn't).
 */
export function sizeForm(e: Expr, params: readonly string[], fns: ReadonlyMap<string, Fn>): Form {
  const zero: Form = { c: 0, k: params.map(() => 0) }
  const one: Form = { ...zero, c: 1 }
  /** `n` nodes of its own and its operands'. */
  const nodes = (n: number, xs: readonly Expr[]) => xs.map((x) => sizeForm(x, params, fns)).reduce(plus, { ...zero, c: Math.min(CAP, n) })
  const node = (...xs: Expr[]) => nodes(1, xs)
  if (negativeLiteral(e)) return one
  switch (e.k) {
    // `s is p` is not an expression: its pattern's named conditions are counted where it is resolved.
    case "is": return zero
    case "num": case "str": case "dflt": return one
    case "var": {
      const i = params.indexOf(e.name)
      return i < 0 ? one : { ...zero, k: zero.k.map((_, j) => (j === i ? 1 : 0)) }
    }
    case "call": {
      if (e.name === "has") return one
      const fn = fns.get(e.name)
      if (fn === undefined) return node(...e.args)
      const copies = (k: number) => (k === 0 ? 1 : k)
      return fn.size.k.reduce((acc, k, j) => plus(acc, times(copies(k), sizeForm(e.args[j]!, params, fns))), { ...zero, c: fn.size.c })
    }
    case "bin": return node(e.a, e.b)
    case "chain": return nodes(e.ops.length, e.xs)
    // One frame per level: 2000 levels of `-` or `not` fit the default stack.
    case "not": case "neg": return plus(one, sizeForm(e.a, params, fns))
    case "if": return node(e.c, e.t, e.e)
    case "inr": return node(e.a, e.lo, e.hi)
    case "ins": return node(e.a, ...e.set)
  }
}

// ── nesting after inlining, without inlining ─────────────────

/**
 * A nesting depth as a max-plus form in a function's parameters:
 * `max(c, max_i(w[i] + depth(arg i)))`, -Infinity for none. A level each:
 * parentheses, `not`, unary `-` (a negative literal `-5` none), `if`, and a call (of a function or of `len`,
 * `has(x)` none) together with its arguments, with no extra level for the
 * argument list. After inlining, so chains count: an argument stands at its
 * parameter's place in the body, so `fn f1(x) = x`, `fn f_i(x) = f_(i-1)(x)`
 * give `f_n(a)` n levels plus a's. An argument whose parameter the body
 * doesn't use (`w[i]` none) counts at the call, as written: 1 + its depth.
 */
export interface DepthForm { readonly c: number; readonly w: readonly number[] }
const NONE = -Infinity
const dmax = (a: DepthForm, b: DepthForm): DepthForm => ({ c: Math.max(a.c, b.c), w: a.w.map((x, i) => Math.max(x, b.w[i]!)) })
const shift = (f: DepthForm, k: number): DepthForm => ({ c: f.c + k, w: f.w.map((x) => x + k) })

export function depthForm(e: Expr, params: readonly string[], fns: ReadonlyMap<string, Fn>, patDepth: (p: PatAst) => number): DepthForm {
  const go = (x: Expr) => depthForm(x, params, fns, patDepth)
  const leaf = (c: number): DepthForm => ({ c, w: params.map(() => NONE) })
  const all = (xs: readonly Expr[]) => xs.map(go).reduce(dmax, leaf(0))
  const base = (): DepthForm => {
    switch (e.k) {
      case "num": case "str": case "dflt": return leaf(0)
      case "var": {
        const i = params.indexOf(e.name)
        return i < 0 ? leaf(0) : { c: NONE, w: params.map((_, j) => (j === i ? 0 : NONE)) }
      }
      case "call": {
        if (e.name === "has") return leaf(0)
        const fn = fns.get(e.name)
        if (fn === undefined) return shift(all(e.args), 1)
        // An argument stands at its parameter's place in the body; an unused one at the call itself.
        const at = (w: number) => (w === NONE ? 0 : w)
        return shift(e.args.reduce((acc, a, j) => dmax(acc, shift(go(a), at(fn.depth.w[j]!))), leaf(fn.depth.c)), 1)
      }
      case "bin": return all([e.a, e.b])
      case "chain": return all(e.xs)
      case "inr": return all([e.a, e.lo, e.hi])
      case "ins": return all([e.a, ...e.set])
      case "not": case "neg": return negativeLiteral(e) ? leaf(0) : shift(depthForm(e.a, params, fns, patDepth), 1)
      case "if": return shift(all([e.c, e.t, e.e]), 1)
      case "is": return leaf(patDepth(e.p))
    }
  }
  return shift(base(), e.paren ?? 0)
}

// ── scope and inlining ───────────────────────────────────────

export const BUILTINS: Readonly<Record<string, number>> = { has: 1, len: 1 }

/**
 * Scope and the syntactic kind rules, on an expression as written (a
 * function body before any inlining): every name is a parameter or bound,
 * every call is to a function defined before; `*` has a literal on one side
 * and `div`, `mod` a positive literal on the right, written there; `has` and
 * `??` take a capture, never a function's parameter.
 */
export function checkNames(e: Expr, known: (name: string) => boolean, fns: ReadonlyMap<string, Fn>, params: ReadonlySet<string> = new Set()): void {
  const go = (x: Expr): void => checkNames(x, known, fns, params)
  switch (e.k) {
    case "var": case "dflt":
      if (!known(e.name)) invalid(`${e.name} is not defined here`)
      if (e.k === "dflt" && params.has(e.name)) invalid(`?? takes a capture, not the parameter ${e.name}`)
      return
    case "call": {
      const arity = fns.get(e.name)?.params.length ?? BUILTINS[e.name]
      if (arity === undefined) invalid(`function ${e.name} is not defined before its use`)
      if (arity !== e.args.length) invalid(`${e.name} takes ${arity} arguments`)
      if (e.name === "has" && (e.args[0]!.k !== "var" || params.has(e.args[0]!.name))) invalid("has takes a capture")
      return e.args.forEach(go)
    }
    case "bin": go(e.a); return go(e.b)
    case "chain":
      e.ops.forEach((op, i) => {
        const [left, right] = operands(e, i)
        if (op === "*" && left === undefined && right === undefined) invalid("* takes a literal on one side")
        if ((op === "div" || op === "mod") && !((right ?? 0n) > 0n)) invalid(`${op} takes a positive literal on its right`)
      })
      return e.xs.forEach(go)
    case "not": case "neg": return go(e.a)
    case "if": go(e.c); go(e.t); return go(e.e)
    case "inr": go(e.a); go(e.lo); return go(e.hi)
    case "ins": go(e.a); return e.set.forEach(go)
    case "num": case "str": return
    case "is": return invalid("`is` stands only at the start of a condition")
  }
}

/** What a caller checks on each argument of a call, as written in its scope, whether or not the body uses its parameter. */
export type ArgumentCheck = (arg: Expr, fn: string) => void

/**
 * The expression with every function call replaced by the function's body;
 * `used` collects the functions called. `argument` sees each argument of a
 * call before the body is inlined, its parameters already substituted, so in
 * the caller's scope: "as if inlined" is about the body, an argument is
 * checked where it is written.
 */
export function inline(
  e: Expr, fns: ReadonlyMap<string, Fn>, used: Set<string>, argument: ArgumentCheck = () => {}, sub: ReadonlyMap<string, Expr> = new Map(),
): Expr {
  const go = (x: Expr) => inline(x, fns, used, argument, sub)
  switch (e.k) {
    case "var": return sub.get(e.name) ?? e
    case "dflt": {
      const s = sub.get(e.name)
      if (s === undefined) return e
      return s.k === "var" ? { ...e, name: s.name } : invalid("?? needs a capture")
    }
    case "call": {
      const args = e.args.map(go)
      const fn = fns.get(e.name)
      if (fn === undefined) return { ...e, args }
      used.add(e.name)
      args.forEach((a) => argument(a, e.name))
      return inline(fn.body, fns, used, argument, new Map(fn.params.map((p, i) => [p, args[i]!])))
    }
    case "bin": return { ...e, a: go(e.a), b: go(e.b) }
    case "chain": return { ...e, xs: e.xs.map(go) }
    case "not": case "neg": return { ...e, a: go(e.a) }
    case "if": return { ...e, c: go(e.c), t: go(e.t), e: go(e.e) }
    case "inr": return { ...e, a: go(e.a), lo: go(e.lo), hi: go(e.hi) }
    case "ins": return { ...e, a: go(e.a), set: e.set.map(go) }
    case "num": case "str": case "is": return e
  }
}

// ── kinds and intervals ──────────────────────────────────────

export type Kind =
  | { readonly k: "int"; readonly iv: Interval }
  | { readonly k: "bool" }
  | { readonly k: "text" }
  | { readonly k: "bytes" }
  | { readonly k: "cmp"; readonly num: CmpNum }
const BOOL: Kind = { k: "bool" }
const TEXT: Kind = { k: "text" }
const BYTES: Kind = { k: "bytes" }
export const minB = (...xs: bigint[]) => xs.reduce((a, b) => (a < b ? a : b))
export const maxB = (...xs: bigint[]) => xs.reduce((a, b) => (a > b ? a : b))
const floorDiv = (a: bigint, b: bigint) => (a % b < 0n ? a / b - 1n : a / b)

/** A literal number, possibly negated: the only operand `*`, `div` and `mod` take on one side. */
/** A number literal, optionally negated, written without parentheses: `(3)` is not a literal (draft v3, decided). */
const literal = (e: Expr): bigint | undefined =>
  e.paren ? undefined : e.k === "num" ? e.v : e.k === "neg" && e.a.k === "num" && !e.a.paren ? -e.a.v : undefined

/** A float's literal is an integer the float type holds exactly. */
const FLOAT_EXACT: Partial<Record<CmpNum, bigint>> = { Float64: 2n ** 53n, Float32: 2n ** 24n }
const literalFor = (num: CmpNum, e: Expr): bigint => {
  const v = literal(e) ?? invalid(`a ${num} compares with another ${num} or with a literal`)
  const exact = FLOAT_EXACT[num]
  if (exact !== undefined && (v > exact || v < -exact)) invalid(`${v} is not exactly a ${num}`)
  return v
}

/** The kind of an inlined expression, with the interval of an integer; checks it fits 64 bits. */
/** The widest integer an expression reaches, and the first interval that leaves 64 bits (an error of the interval step, reported after kinds). */
export interface Widest { v: bigint; overflow?: string }

export function kindOf(e: Expr, scope: Scope, widest: Widest): Kind {
  /** Records an integer interval: the widest so far, and the first that leaves 64 bits. */
  const fits = (iv: Interval): Interval => {
    if ((iv[0] < I64[0] || iv[1] > I64[1]) && widest.overflow === undefined) widest.overflow = `an intermediate value may leave 64 bits: ${iv[0]}..${iv[1]}`
    widest.v = maxB(widest.v, -iv[0], iv[1])
    return iv
  }
  const int = (iv: Interval): Kind => ({ k: "int", iv: fits(iv) })
  // A level of nesting costs at most two frames here (kindOf and one of these), so 2000 levels fit the default stack.
  const go = (x: Expr) => kindOf(x, scope, widest)
  const intOf = (x: Expr): Interval => {
    const k = kindOf(x, scope, widest)
    return k.k === "int" ? k.iv : k.k === "cmp" ? invalid(`a ${k.num} is compared only`) : invalid(`expected an integer, found ${k.k}`)
  }
  const bool = (x: Expr): void => void (kindOf(x, scope, widest).k === "bool" || invalid("expected a condition"))
  const bools = (xs: readonly Expr[]) => xs.forEach(bool)
  const capture = (name: string) => {
    const v = scope.get(name)
    return v?.k === "cap" ? v.c : invalid(`${name} is not a capture`)
  }
  /** A comparison: two integers, two texts (== and != only), or a compared-only number with its own type or a literal. */
  const compare = (a: Expr, b: Expr, ordered: boolean): Kind => {
    const [ka, kb] = [go(a), go(b)]
    if (ka.k === "cmp" || kb.k === "cmp") {
      const num = ka.k === "cmp" ? ka.num : (kb as { num: CmpNum }).num
      if (ka.k === "cmp" && kb.k === "cmp" && ka.num !== kb.num) invalid(`a ${ka.num} compares with a ${kb.num}`)
      if (ka.k !== "cmp") literalFor(num, a)
      if (kb.k !== "cmp") literalFor(num, b)
      return BOOL
    }
    if (ka.k === "int" && kb.k === "int") return BOOL
    return !ordered && ka.k === "text" && kb.k === "text" ? BOOL : invalid(`${ka.k} and ${kb.k} can't be compared${ordered ? " by order" : ""}`)
  }
  switch (e.k) {
    case "num": return int([e.v, e.v])
    case "str": return TEXT
    case "var": {
      const v = scope.get(e.name) ?? invalid(`${e.name} is not defined here`)
      if (v.k === "arg") return v.t.k === "int" ? int(v.t.iv) : v.t.k === "text" ? TEXT : v.t.k === "bytes" ? BYTES : v.t
      if (v.c.absent) invalid(`${e.name} may be absent: write has(${e.name}) or ${e.name} ?? …`)
      return v.c.int ? int(v.c.iv) : TEXT
    }
    case "dflt": {
      const c = capture(e.name)
      const d = literal(e.v)
      if (c.int && d !== undefined) return int([minB(c.iv[0], d), maxB(c.iv[1], d)])
      return !c.int && e.v.k === "str" ? TEXT : invalid(`the default of ${e.name} is of another kind`)
    }
    case "call": {
      if (e.name === "has") return e.args[0]!.k === "var" && capture(e.args[0]!.name) ? BOOL : invalid("has takes a capture")
      const k = go(e.args[0]!).k
      if (k !== "text" && k !== "bytes") invalid("len takes a text or bytes")
      // Always 0..16 Mi: a tighter interval would change which rules load (draft v3, decided).
      return int([0n, TEXT_MAX])
    }
    // A run of `not` or of unary `-` is a loop: no frame per level.
    case "not": {
      let x = e.a
      while (x.k === "not") x = x.a
      bool(x)
      return BOOL
    }
    case "neg": {
      let [x, n] = [e.a, 1]
      while (x.k === "neg") [x, n] = [x.a, n + 1]
      return { k: "int", iv: Array.from({ length: n }).reduce<Interval>(([lo, hi]) => fits([-hi, -lo]), intOf(x)) }
    }
    case "if": {
      bool(e.c)
      const [t, f] = [go(e.t), go(e.e)]
      if (t.k === "bool" && f.k === "bool") return BOOL
      if (t.k === "int" && f.k === "int") return int([minB(t.iv[0], f.iv[0]), maxB(t.iv[1], f.iv[1])])
      return invalid("if chooses between two integers or two conditions")
    }
    case "inr": compare(e.a, e.lo, true); compare(e.a, e.hi, true); return BOOL
    case "ins": {
      const k = go(e.a)
      const ok = e.set.every((x) => (k.k === "int" ? literal(x) !== undefined : k.k === "cmp" ? literalFor(k.num, x) !== undefined : k.k === "text" && x.k === "str"))
      return ok ? BOOL : invalid("in { … } takes literals of the kind on its left")
    }
    case "is": return invalid("`is` stands only at the start of a condition")
    case "bin": return compare(e.a, e.b, !(e.op === "==" || e.op === "!="))
    case "chain": {
      if (e.ops[0] === "and" || e.ops[0] === "or") return bools(e.xs), BOOL
      // Left to right, each operator on the interval so far and the next operand's, each result checked.
      const [head, ...tail] = e.xs
      const last = tail.reduce<Interval>((acc, x, i) => fits(arith(e.ops[i]!, acc, intOf(x), operands(e, i))), intOf(head!))
      return { k: "int", iv: last }
    }
  }
}

/** The interval of `a op b` for an arithmetic operator; `left` and `right` are the literals on its sides. */
function arith(op: string, [a0, a1]: Interval, [b0, b1]: Interval, [left, right]: readonly [bigint | undefined, bigint | undefined]): Interval {
  if (op === "+") return [a0 + b0, a1 + b1]
  if (op === "-") return [a0 - b1, a1 - b0]
  if (op === "*") {
    const k = right ?? left ?? invalid("* takes a literal on one side")
    const [lo, hi] = right !== undefined ? [a0, a1] : [b0, b1]
    return [minB(lo * k, hi * k), maxB(lo * k, hi * k)]
  }
  if (right === undefined || right <= 0n) return invalid(`${op} takes a positive literal on its right`)
  if (op === "div") return [floorDiv(a0, right), floorDiv(a1, right)]
  // Always 0..k−1, whatever the operand's interval (draft v3, decided).
  return [0n, right - 1n]
}

/** The literals on either side of a chain's operator `i`: the left side is the value so far, a literal only before the first. */
const operands = (e: Extract<Expr, { readonly k: "chain" }>, i: number): readonly [bigint | undefined, bigint | undefined] =>
  [i === 0 ? literal(e.xs[0]!) : undefined, literal(e.xs[i + 1]!)]

/** A constant integer expression (the ends of a capture's range). */
export const constant = (e: Expr, fns: ReadonlyMap<string, Fn>, used: Set<string>): bigint => {
  checkNames(e, () => false, fns)
  const widest: Widest = { v: 0n }
  const x = inline(e, fns, used, (a) => void kindOf(a, new Map(), widest))
  const k = kindOf(x, new Map(), widest)
  if (widest.overflow !== undefined) invalid(widest.overflow)
  return k.k === "int" && k.iv[0] === k.iv[1] ? k.iv[0] : invalid("a range's ends are constant integers")
}

/** The float arguments an expression compares: a NaN among them rejects the value, whatever the condition says. */
export const floatArgs = (e: Expr, scope: Scope): number[] => {
  const out = new Set<number>()
  const walk = (x: Expr): void => {
    if (x.k === "var") {
      const v = scope.get(x.name)
      if (v?.k === "arg" && v.t.k === "cmp" && (v.t.num === "Float64" || v.t.num === "Float32")) out.add(v.index)
    }
    for (const c of Object.values(x)) if (typeof c === "object" && c !== null && "k" in c) walk(c as Expr)
    if (x.k === "call") x.args.forEach(walk)
    if (x.k === "ins") x.set.forEach(walk)
    if (x.k === "chain") x.xs.forEach(walk)
  }
  walk(e)
  return [...out]
}

// ── evaluation ───────────────────────────────────────────────

/** Integers as numbers when every value of a condition is below 2^53, else as BigInt. */
interface Ops<T> {
  readonly lit: (v: bigint | number) => T
  readonly int: (c: Capture) => (env: Env) => T
  readonly add: (a: T, b: T) => T
  readonly sub: (a: T, b: T) => T
  readonly mul: (a: T, b: T) => T
  readonly div: (a: T, b: T) => T
  readonly mod: (a: T, b: T) => T
  readonly neg: (a: T) => T
}
const NUM: Ops<number> = {
  lit: Number, int: (c) => capNumber(c), add: (a, b) => a + b, sub: (a, b) => a - b, mul: (a, b) => a * b, neg: (a) => -a,
  div: (a, b) => { const r = a % b; return (a - r) / b - (r < 0 ? 1 : 0) },
  mod: (a, b) => ((a % b) + b) % b,
}
export const BIG: Ops<bigint> = {
  lit: BigInt, int: (c) => { const t = capText(c); return (env) => BigInt(t(env)) },
  add: (a, b) => a + b, sub: (a, b) => a - b, mul: (a, b) => a * b, neg: (a) => -a, div: floorDiv, mod: (a, b) => ((a % b) + b) % b,
}

type Value = unknown
type Eval = (env: Env) => Value

export const codePoints = (s: string) => {
  let n = 0
  for (let i = 0; i < s.length; i++) if ((s.charCodeAt(i) & 0xfc00) !== 0xdc00) n++
  return n
}
export const capText = (c: Capture) => (env: Env) => {
  const caps = env.caps[c.match]!
  return env.texts[c.match]!.slice(caps[2 * c.slot]!, caps[2 * c.slot + 1]!)
}
/** The value of an integer capture whose value is below 2^53, read in place. */
export const capNumber = (c: Capture) => (env: Env) => {
  const [caps, s] = [env.caps[c.match]!, env.texts[c.match]!]
  let v = 0
  for (let i = caps[2 * c.slot]!, end = caps[2 * c.slot + 1]!; i < end; i++) v = v * 10 + s.charCodeAt(i) - 48
  return v
}
export const present = (c: Capture) => (env: Env) => env.caps[c.match]![2 * c.slot]! >= 0

/** A decimal literal's value as `m · 10^e`. */
const decimalParts = (s: string): readonly [bigint, number] => {
  const m = /^(-?)(\d+)(?:\.(\d+))?(?:[eE]([+-]?\d+))?$/.exec(s)
  if (m === null) return [0n, 0]
  const frac = m[3] ?? ""
  const mant = BigInt(m[2]! + frac) * (m[1] === "-" ? -1n : 1n)
  return [mant, Number(m[4] ?? 0) - frac.length]
}
const sign = (x: bigint) => (x < 0n ? -1 : x > 0n ? 1 : 0)
/** Two decimals compared by value: `19.90` equals `19.9`, `-0` equals `0`. */
export const decimalCmp = (a: string, b: string): number => {
  const [[ma, ea], [mb, eb]] = [decimalParts(a), decimalParts(b)]
  const e = Math.min(ea, eb)
  return sign(ma * 10n ** BigInt(ea - e) - mb * 10n ** BigInt(eb - e))
}
const order = (a: Value, b: Value) => ((a as number) < (b as number) ? -1 : (a as number) > (b as number) ? 1 : 0)
const COMPARE: Record<CmpNum, (a: Value, b: Value) => number> = {
  Float64: order, Float32: order, Int: order, UInt64: order, Decimal: (a, b) => decimalCmp(a as string, b as string),
}
const LITERAL: Record<CmpNum, (v: bigint) => Value> = { Float64: Number, Float32: Number, Int: (v) => v, UInt64: (v) => v, Decimal: String }
const TEST: Record<string, (c: number) => boolean> = {
  "==": (c) => c === 0, "!=": (c) => c !== 0, "<": (c) => c < 0, "<=": (c) => c <= 0, ">": (c) => c > 0, ">=": (c) => c >= 0,
}

export function evaluator(e: Expr, scope: Scope, widest: bigint): Eval {
  return widest <= SAFE ? evaluate(e, scope, NUM) : evaluate(e, scope, BIG)
}

function evaluate<T extends number | bigint>(e: Expr, scope: Scope, ops: Ops<T>): Eval {
  const go = (x: Expr) => evaluate(x, scope, ops)
  const capOf = (name: string) => (scope.get(name) as { c: Capture }).c
  const val = (x: Expr): Value => (x.k === "str" ? x.v : ops.lit(literal(x)!))
  const cmpNum = (x: Expr): CmpNum | undefined => {
    const k = kindOf(x, scope, { v: 0n })
    return k.k === "cmp" ? k.num : undefined
  }
  /** A comparison of a compared-only number: both sides as that type's values. */
  const compared = (num: CmpNum, x: Expr): Eval => {
    const v = literal(x)
    if (v === undefined) return go(x)
    const c = LITERAL[num](v)
    return () => c
  }
  switch (e.k) {
    case "num": { const v = ops.lit(e.v); return () => v }
    case "str": { const v = e.v; return () => v }
    case "var": {
      const v = scope.get(e.name)!
      if (v.k === "arg") {
        const i = v.index
        return v.t.k === "int" ? (env) => ops.lit(env.args[i] as number) : (env) => env.args[i]
      }
      return v.c.int ? ops.int(v.c) : capText(v.c)
    }
    case "dflt": {
      const c = capOf(e.name)
      const [has, t, d] = [present(c), capText(c), val(e.v)]
      if (!c.int) return (env) => (has(env) ? t(env) : d)
      const n = ops.int(c)
      return (env) => (has(env) ? n(env) : d)
    }
    case "call": {
      if (e.name === "has") return present(capOf((e.args[0] as { name: string }).name))
      const s = go(e.args[0]!)
      return (env) => {
        const x = s(env)
        return ops.lit(typeof x === "string" ? codePoints(x) : (x as Uint8Array).length)
      }
    }
    case "not": { const a = go(e.a); return (env) => !a(env) }
    case "neg": { const a = go(e.a); return (env) => ops.neg(a(env) as T) }
    case "if": { const [c, t, f] = [go(e.c), go(e.t), go(e.e)]; return (env) => (c(env) ? t(env) : f(env)) }
    case "inr": {
      const num = cmpNum(e.a)
      if (num !== undefined) {
        const [a, lo, hi, cmp] = [go(e.a), compared(num, e.lo), compared(num, e.hi), COMPARE[num]]
        return (env) => { const v = a(env); return cmp(lo(env), v) <= 0 && cmp(v, hi(env)) <= 0 }
      }
      const [a, lo, hi] = [go(e.a), go(e.lo), go(e.hi)]
      return (env) => { const v = a(env) as T; return (lo(env) as T) <= v && v <= (hi(env) as T) }
    }
    case "ins": {
      const num = cmpNum(e.a)
      if (num !== undefined) {
        const [a, set, cmp] = [go(e.a), e.set.map((x) => LITERAL[num](literal(x)!)), COMPARE[num]]
        return (env) => { const v = a(env); return set.some((x) => cmp(v, x) === 0) }
      }
      const [a, set] = [go(e.a), e.set.map(val)]
      return (env) => set.includes(a(env))
    }
    case "is": return invalid("`is` stands only at the start of a condition")
    case "bin": {
      const test = TEST[e.op]!
      const num = cmpNum(e.a) ?? cmpNum(e.b)
      if (num !== undefined) {
        const [a, b, cmp] = [compared(num, e.a), compared(num, e.b), COMPARE[num]]
        return (env) => test(cmp(a(env), b(env)))
      }
      const [a, b] = [go(e.a), go(e.b)]
      switch (e.op) {
        case "==": return (env) => a(env) === b(env)
        case "!=": return (env) => a(env) !== b(env)
        case "<": return (env) => (a(env) as T) < (b(env) as T)
        case "<=": return (env) => (a(env) as T) <= (b(env) as T)
        case ">": return (env) => (a(env) as T) > (b(env) as T)
        default: return (env) => (a(env) as T) >= (b(env) as T)
      }
    }
    case "chain": {
      // A loop over the operands, however long the chain: `and` and `or` stop at the first operand that decides.
      const xs = e.xs.map(go)
      if (e.ops[0] === "and") return (env) => xs.every((x) => x(env) as boolean)
      if (e.ops[0] === "or") return (env) => xs.some((x) => x(env) as boolean)
      const [head, ...tail] = xs
      const apply: Readonly<Record<string, (x: T, y: T) => T>> = { "+": ops.add, "-": ops.sub, "*": ops.mul, div: ops.div, mod: ops.mod }
      const fs = e.ops.map((op) => apply[op]!)
      return (env) => tail.reduce((acc, x, i) => fs[i]!(acc, x(env) as T), head!(env) as T)
    }
  }
}
