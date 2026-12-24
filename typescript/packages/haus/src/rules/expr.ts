/**
 * The rule language's conditions (spec/rules.md §6, §7.4, §7.5, §9.4). Sizes
 * after inlining (computed without inlining), scope, inlining, kinds with
 * 64-bit intervals, and the evaluator (doubles when a condition stays within
 * 2^53, BigInt otherwise).
 */
import { RuleError, run, sub, type Expr, type PatAst, type Task } from "./syntax.js"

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
/** A name in scope: a capture, a clause's argument, or (in a function's body, at its kind step) a parameter. */
export type Var =
  | { readonly k: "cap"; readonly c: Capture }
  | { readonly k: "arg"; readonly index: number; readonly t: ArgType }
  | { readonly k: "param"; readonly kind: Kind }
export type Scope = Map<string, Var>

/** What a check reads: the clause's arguments, and for each `is` its text and capture offsets. */
export interface Env { readonly args: readonly unknown[]; readonly texts: string[]; readonly caps: ArrayLike<number>[] }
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
export const sizeForm = (e: Expr, params: readonly string[], fns: ReadonlyMap<string, Fn>): Form => run(sizeT(e, params, fns))

// Every pass here is a task on an explicit stack (`run`): an expression nests as deep as its rule (2000 levels)
// without the JavaScript stack.
function* sizeT(e: Expr, params: readonly string[], fns: ReadonlyMap<string, Fn>): Task<Form> {
  const zero: Form = { c: 0, k: params.map(() => 0) }
  const one: Form = { ...zero, c: 1 }
  // `s is p` is not an expression: its pattern's named conditions are counted where it is resolved.
  if (e.k === "is") return zero
  if (negativeLiteral(e) || e.k === "num" || e.k === "str" || e.k === "dflt" || (e.k === "call" && e.name === "has")) return one
  if (e.k === "var") {
    const i = params.indexOf(e.name)
    return i < 0 ? one : { ...zero, k: zero.k.map((_, j) => (j === i ? 1 : 0)) }
  }
  const fn = e.k === "call" ? fns.get(e.name) : undefined
  let acc: Form = { ...zero, c: fn?.size.c ?? (e.k === "chain" ? Math.min(CAP, e.ops.length) : 1) }
  for (const [j, x] of children(e).entries()) {
    const k = fn?.size.k[j] ?? 1
    acc = plus(acc, times(k === 0 ? 1 : k, yield* sub(sizeT(x, params, fns))))
  }
  return acc
}

/** The sub-expressions of a node in source order: a call's arguments, an operator's operands; none for a leaf, `x ?? d` or `is`. */
const children = (e: Expr): readonly Expr[] => {
  switch (e.k) {
    case "call": return e.args
    case "bin": return [e.a, e.b]
    case "chain": return e.xs
    case "not": case "neg": return [e.a]
    case "if": return [e.c, e.t, e.e]
    case "inr": return [e.a, e.lo, e.hi]
    case "ins": return [e.a, ...e.set]
    case "num": case "str": case "var": case "dflt": case "is": return []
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

export const depthForm = (e: Expr, params: readonly string[], fns: ReadonlyMap<string, Fn>, patDepth: (p: PatAst) => number): DepthForm =>
  run(depthT(e, params, fns, patDepth))

function* depthT(e: Expr, params: readonly string[], fns: ReadonlyMap<string, Fn>, patDepth: (p: PatAst) => number): Task<DepthForm> {
  const leaf = (c: number): DepthForm => ({ c, w: params.map(() => NONE) })
  const paren = e.paren ?? 0
  if (e.k === "is") return shift(leaf(patDepth(e.p)), paren)
  if (negativeLiteral(e) || e.k === "num" || e.k === "str" || e.k === "dflt" || (e.k === "call" && e.name === "has")) return shift(leaf(0), paren)
  if (e.k === "var") {
    const i = params.indexOf(e.name)
    return shift(i < 0 ? leaf(0) : { c: NONE, w: params.map((_, j) => (j === i ? 0 : NONE)) }, paren)
  }
  // A function's argument stands at its parameter's place in the body, an unused one at the call itself; other
  // operands at the node.
  const fn = e.k === "call" ? fns.get(e.name) : undefined
  let acc = leaf(fn?.depth.c ?? 0)
  for (const [j, x] of children(e).entries()) {
    const w = fn?.depth.w[j] ?? 0
    acc = dmax(acc, shift(yield* sub(depthT(x, params, fns, patDepth)), w === NONE ? 0 : w))
  }
  // A level: a call (with its arguments), `not`, unary `-`, `if`; an operator none.
  return shift(acc, (e.k === "call" || e.k === "not" || e.k === "neg" || e.k === "if" ? 1 : 0) + paren)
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
export const checkNames = (e: Expr, known: (name: string) => boolean, fns: ReadonlyMap<string, Fn>, params: ReadonlySet<string> = new Set()): void =>
  run(namesT(e, known, fns, params))

function* namesT(e: Expr, known: (name: string) => boolean, fns: ReadonlyMap<string, Fn>, params: ReadonlySet<string>): Task<void> {
  switch (e.k) {
    case "var": case "dflt":
      if (!known(e.name)) invalid(`${e.name} is not defined here`)
      if (e.k === "dflt" && params.has(e.name)) invalid(`?? takes a capture, not the parameter ${e.name}`)
      return
    case "call": {
      const arity = fns.get(e.name)?.params.length ?? BUILTINS[e.name]
      if (arity === undefined) invalid(`function ${e.name} is not defined before its use`)
      if (arity !== e.args.length) invalid(`${e.name} takes ${arity} arguments`)
      if (e.name === "has" && (e.args[0]!.k !== "var" || e.args[0]!.paren || params.has(e.args[0]!.name))) invalid("has takes a capture")
      break
    }
    case "chain":
      e.ops.forEach((op, i) => {
        const [left, right] = operands(e, i)
        if (op === "*" && left === undefined && right === undefined) invalid("* takes a literal on one side")
        if ((op === "div" || op === "mod") && !((right ?? 0n) > 0n)) invalid(`${op} takes a positive literal on its right`)
      })
      break
    case "is": return invalid("`is` stands only at the start of a condition")
  }
  for (const x of children(e)) yield* sub(namesT(x, known, fns, params))
}

/** What a caller checks on each argument of a call, as written in its scope, whether or not the body uses its parameter. */
export type ArgumentCheck = (arg: Expr, fn: string) => void

/** The calls inlined so far, by function: their arguments (inlined) and the body they became. */
type Inlined = Map<string, { readonly args: readonly Expr[]; readonly body: Expr }[]>

/**
 * The expression with every function call replaced by the function's body;
 * `used` collects the functions called. `argument` sees each argument of a
 * call before the body is inlined, its parameters already substituted, so in
 * the caller's scope: "as if inlined" is about the body, an argument is
 * checked where it is written.
 *
 * A call of one function with the same arguments (the same nodes) is inlined
 * once, and its body shared: the result is a graph whose size is linear in the
 * functions' text, so `fn f_i(x) = f_(i−1)(x) + f_(i−1)(x)` costs `i` steps,
 * not `2^i`. Its nodes counted as a tree are `sizeForm`'s; what reads it as a
 * tree (an evaluator) runs only once those are within the limits.
 */
export const inline = (
  e: Expr, fns: ReadonlyMap<string, Fn>, used: Set<string>, argument: ArgumentCheck = () => {}, bound: ReadonlyMap<string, Expr> = new Map(),
): Expr => run(inlineT(e, fns, used, argument, bound, new Map()))

function* inlineT(e: Expr, fns: ReadonlyMap<string, Fn>, used: Set<string>, argument: ArgumentCheck, bound: ReadonlyMap<string, Expr>, done: Inlined): Task<Expr> {
  if (e.k === "var") return bound.get(e.name) ?? e
  if (e.k === "dflt") {
    const s = bound.get(e.name)
    if (s === undefined) return e
    return s.k === "var" ? { ...e, name: s.name } : invalid("?? needs a capture")
  }
  const xs: Expr[] = []
  for (const x of children(e)) xs.push(yield* sub(inlineT(x, fns, used, argument, bound, done)))
  switch (e.k) {
    case "call": {
      const fn = fns.get(e.name)
      if (fn === undefined) return { ...e, args: xs }
      used.add(e.name)
      const calls = done.get(e.name) ?? []
      const same = calls.find((c) => c.args.every((a, i) => a === xs[i]))
      if (same !== undefined) return same.body
      xs.forEach((a) => argument(a, e.name))
      const body = yield* sub(inlineT(fn.body, fns, used, argument, new Map(fn.params.map((p, i) => [p, xs[i]!])), done))
      done.set(e.name, [...calls, { args: xs, body }])
      return body
    }
    case "bin": return { ...e, a: xs[0]!, b: xs[1]! }
    case "chain": return { ...e, xs }
    case "not": case "neg": return { ...e, a: xs[0]! }
    case "if": return { ...e, c: xs[0]!, t: xs[1]!, e: xs[2]! }
    case "inr": return { ...e, a: xs[0]!, lo: xs[1]!, hi: xs[2]! }
    case "ins": return { ...e, a: xs[0]!, set: xs.slice(1) }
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

/** A number literal, optionally negated, written without parentheses: `(3)` is not a literal (rules.md §6.2). */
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

/**
 * What the kinds of one expression in one scope found: the widest integer it reaches, the first interval that
 * leaves 64 bits (an error of the interval step, reported after kinds), and the kind of each node seen. `calls`:
 * for an expression as written (not inlined), the functions it may call and their signatures.
 */
export interface Widest { v: bigint; overflow?: string; readonly known: WeakMap<Expr, Kind>; readonly calls?: Calls }
export const newWidest = (): Widest => ({ v: 0n, known: new WeakMap() })

/** A function's parameters' kinds, fixed at its first call, and its body's kind (rules.md §6.4). */
export interface Signature { readonly params: readonly Kind[]; readonly result: Kind }
interface Calls {
  readonly fns: ReadonlyMap<string, Fn>
  /** The functions called so far in the file, in the order the kind step meets them. */
  readonly sigs: Map<string, Signature>
  readonly used: Set<string>
}

/** One kind (rules.md §6.1): every integer is one kind whatever its interval; each compared-only type its own. */
const sameKind = (a: Kind, b: Kind): boolean => a.k === b.k && (a.k !== "cmp" || a.num === (b as { readonly num: CmpNum }).num)

/**
 * The kind step of an expression as written (rules.md §6.1, §6.4): its kind, each argument checked where it is
 * written. A function's parameters take the kinds of its arguments at its first call, where its body is checked
 * once; a later call with other kinds is `rule-invalid`. `sigs` goes from one definition to the next, so the kind
 * step is linear in the rules. Intervals are not worked out here: they need the inlined expression (`kindOf`),
 * which the size step bounds first.
 */
export const kindsOf = (e: Expr, scope: Scope, fns: ReadonlyMap<string, Fn>, sigs: Map<string, Signature>, used: Set<string>): Kind =>
  run(kindT(e, scope, { ...newWidest(), calls: { fns, sigs, used } }))

/** A call of a function of the file at the kind step: its arguments first, then its signature, or its body at its first call. */
function* callT(e: Extract<Expr, { readonly k: "call" }>, fn: Fn, scope: Scope, widest: Widest, calls: Calls): Task<Kind> {
  const ks: Kind[] = []
  for (const a of e.args) {
    const v = a.k === "var" ? scope.get(a.name) : undefined
    if (v?.k === "cap" && v.c.absent) invalid(`${(a as { readonly name: string }).name} may be absent and is passed to ${e.name}`)
    ks.push(yield* sub(kindT(a, scope, widest)))
  }
  calls.used.add(e.name)
  const sig = calls.sigs.get(e.name)
  if (sig !== undefined) {
    if (!sig.params.every((k, i) => sameKind(k, ks[i]!))) invalid(`${e.name} was called before with arguments of other kinds`)
    return sig.result
  }
  const body: Scope = new Map(fn.params.map((p, i): [string, Var] => [p, { k: "param", kind: ks[i]! }]))
  const result = yield* sub(kindT(fn.body, body, widest))
  calls.sigs.set(e.name, { params: ks, result })
  return result
}

/**
 * The kind of an inlined expression, with the interval of an integer; checks it fits 64 bits. Each node once:
 * inlining shares an argument between its uses and checks it where written, then again inside the body, so a
 * call nested in calls would otherwise be checked again at every level.
 */
export const kindOf = (e: Expr, scope: Scope, widest: Widest): Kind => run(kindT(e, scope, widest))

function* kindT(e: Expr, scope: Scope, widest: Widest): Task<Kind> {
  const seen = widest.known.get(e)
  if (seen !== undefined) return seen
  const k = yield* kindNodeT(e, scope, widest)
  widest.known.set(e, k)
  return k
}

/** Records an integer interval: the widest so far, and the first that leaves 64 bits. */
function fits(widest: Widest, iv: Interval): Interval {
  if ((iv[0] < I64[0] || iv[1] > I64[1]) && widest.overflow === undefined) widest.overflow = `an intermediate value may leave 64 bits: ${iv[0]}..${iv[1]}`
  widest.v = maxB(widest.v, -iv[0], iv[1])
  return iv
}
function* intT(x: Expr, scope: Scope, widest: Widest): Task<Interval> {
  const k = yield* sub(kindT(x, scope, widest))
  return k.k === "int" ? k.iv : k.k === "cmp" ? invalid(`a ${k.num} is compared only`) : invalid(`expected an integer, found ${k.k}`)
}
function* boolT(x: Expr, scope: Scope, widest: Widest): Task<void> {
  if ((yield* sub(kindT(x, scope, widest))).k !== "bool") invalid("expected a condition")
}
function captureOf(scope: Scope, name: string): Capture {
  const v = scope.get(name)
  return v?.k === "cap" ? v.c : invalid(`${name} is not a capture`)
}
/** A comparison: two integers, two texts (== and != only), or a compared-only number with its own type or a literal. */
function* compareT(a: Expr, b: Expr, ordered: boolean, scope: Scope, widest: Widest): Task<Kind> {
  const ka = yield* sub(kindT(a, scope, widest))
  const kb = yield* sub(kindT(b, scope, widest))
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

function* kindNodeT(e: Expr, scope: Scope, widest: Widest): Task<Kind> {
  const int = (iv: Interval): Kind => ({ k: "int", iv: fits(widest, iv) })
  switch (e.k) {
    case "num": return int([e.v, e.v])
    case "str": return TEXT
    case "var": {
      const v = scope.get(e.name) ?? invalid(`${e.name} is not defined here`)
      if (v.k === "param") return v.kind
      if (v.k === "arg") return v.t.k === "int" ? int(v.t.iv) : v.t.k === "text" ? TEXT : v.t.k === "bytes" ? BYTES : v.t
      if (v.c.absent) invalid(`${e.name} may be absent: write has(${e.name}) or ${e.name} ?? …`)
      return v.c.int ? int(v.c.iv) : TEXT
    }
    case "dflt": {
      const c = captureOf(scope, e.name)
      const d = literal(e.v)
      if (c.int && d !== undefined) return int([minB(c.iv[0], d), maxB(c.iv[1], d)])
      return !c.int && e.v.k === "str" ? TEXT : invalid(`the default of ${e.name} is of another kind`)
    }
    case "call": {
      // As written, a call of a function of the file (inlined, only `has` and `len` are left).
      const fn = widest.calls?.fns.get(e.name)
      if (fn !== undefined) return yield* callT(e, fn, scope, widest, widest.calls!)
      if (e.name === "has") return e.args[0]!.k === "var" && !e.args[0]!.paren && captureOf(scope, e.args[0]!.name) ? BOOL : invalid("has takes a capture: a name, not in parentheses")
      const k = (yield* sub(kindT(e.args[0]!, scope, widest))).k
      if (k !== "text" && k !== "bytes") invalid("len takes a text or bytes")
      // Always 0..16 Mi: a tighter interval would change which rules load (rules.md §6.5).
      return int([0n, TEXT_MAX])
    }
    case "not": yield* boolT(e.a, scope, widest); return BOOL
    case "neg": {
      const [lo, hi] = yield* intT(e.a, scope, widest)
      return int([-hi, -lo])
    }
    case "if": {
      yield* boolT(e.c, scope, widest)
      const t = yield* sub(kindT(e.t, scope, widest))
      const f = yield* sub(kindT(e.e, scope, widest))
      if (t.k === "bool" && f.k === "bool") return BOOL
      if (t.k === "int" && f.k === "int") return int([minB(t.iv[0], f.iv[0]), maxB(t.iv[1], f.iv[1])])
      return invalid("if chooses between two integers or two conditions")
    }
    case "inr": {
      yield* compareT(e.a, e.lo, true, scope, widest)
      yield* compareT(e.a, e.hi, true, scope, widest)
      return BOOL
    }
    case "ins": {
      const k = yield* sub(kindT(e.a, scope, widest))
      const ok = e.set.every((x) => (k.k === "int" ? literal(x) !== undefined : k.k === "cmp" ? literalFor(k.num, x) !== undefined : k.k === "text" && x.k === "str"))
      return ok ? BOOL : invalid("in { … } takes literals of the kind on its left")
    }
    case "is": return invalid("`is` stands only at the start of a condition")
    case "bin": return yield* compareT(e.a, e.b, !(e.op === "==" || e.op === "!="), scope, widest)
    case "chain": {
      if (e.ops[0] === "and" || e.ops[0] === "or") {
        for (const x of e.xs) yield* boolT(x, scope, widest)
        return BOOL
      }
      // Left to right, each operator on the interval so far and the next operand's, each result checked.
      let acc = yield* intT(e.xs[0]!, scope, widest)
      for (const [i, op] of e.ops.entries()) acc = fits(widest, arith(op, acc, yield* intT(e.xs[i + 1]!, scope, widest), operands(e, i)))
      return { k: "int", iv: acc }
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
  // Always 0..k−1, whatever the operand's interval (rules.md §6.5).
  return [0n, right - 1n]
}

/** The literals on either side of a chain's operator `i`: the left side is the value so far, a literal only before the first. */
const operands = (e: Extract<Expr, { readonly k: "chain" }>, i: number): readonly [bigint | undefined, bigint | undefined] =>
  [i === 0 ? literal(e.xs[0]!) : undefined, literal(e.xs[i + 1]!)]

/**
 * A constant integer expression (the ends of a capture's range, rules.md §5.4): literals, operators, `if`, `len`
 * of a string literal and calls of these. Its kinds are checked at once (not a constant integer is `rule-invalid`,
 * the step of scope and kinds); `value` evaluates it, which the caller does only once its nodes are within the
 * limit (§7.4: they are counted in the size step, before the intervals step evaluates them). `overflow` is the
 * first interval that leaves 64 bits, which the caller reports at the intervals step (§8.2).
 */
export const constant = (e: Expr, fns: ReadonlyMap<string, Fn>, used: Set<string>): { readonly value: () => bigint; readonly overflow: string | undefined } => {
  checkNames(e, () => false, fns)
  const widest = newWidest()
  const x = inline(e, fns, used, (a) => void kindOf(a, new Map(), widest))
  if (kindOf(x, new Map(), widest).k !== "int") invalid("a range's ends are constant integers")
  const env: Env = { args: [], texts: [], caps: [] }
  return { value: () => BigInt(evaluator(x, new Map(), widest.v)(env) as number | bigint), overflow: widest.overflow }
}

/** The float arguments an expression compares: a NaN among them rejects the value, whatever the condition says. */
export const floatArgs = (e: Expr, scope: Scope): number[] => {
  const out = new Set<number>()
  const walk = (x: Expr): void => {
    if (x.k === "var") {
      const v = scope.get(x.name)
      if (v?.k === "arg" && v.t.k === "cmp" && (v.t.num === "Float64" || v.t.num === "Float32")) out.add(v.index)
    }
    for (const c of children(x)) walk(c)
  }
  walk(e)
  return [...out]
}

// ── evaluation ───────────────────────────────────────────────

/**
 * Integers as numbers when every value of a condition is below 2^53 (`NUM`), else as BigInt (`BIG`), or as numbers
 * checked against 2^53 (`CHECKED`), which give up on a value beyond it for BigInt to take over.
 */
interface Ops<T> {
  readonly lit: (v: bigint | number) => T
  /** An integer capture's value, or `d` when it took no part. */
  readonly intOr: (c: Capture, d: T) => (env: Env) => T
  readonly add: (a: T, b: T) => T
  readonly sub: (a: T, b: T) => T
  readonly mul: (a: T, b: T) => T
  readonly div: (a: T, b: T) => T
  readonly mod: (a: T, b: T) => T
  readonly neg: (a: T) => T
}
const numDiv = (a: number, b: number) => { const r = a % b; return (a - r) / b - (r < 0 ? 1 : 0) }
const numMod = (a: number, b: number) => ((a % b) + b) % b
const NUM: Ops<number> = {
  lit: Number, intOr: (c, d) => capNumber(c, d), add: (a, b) => a + b, sub: (a, b) => a - b, mul: (a, b) => a * b, neg: (a) => -a, div: numDiv, mod: numMod,
}
export const BIG: Ops<bigint> = {
  lit: BigInt,
  intOr: (c, d) => {
    const [has, t] = [present(c), capText(c)]
    return (env) => (has(env) ? BigInt(t(env)) : d)
  },
  add: (a, b) => a + b, sub: (a, b) => a - b, mul: (a, b) => a * b, neg: (a) => -a, div: floorDiv, mod: (a, b) => ((a % b) + b) % b,
}
/** What `CHECKED` throws on a value beyond 2^53. */
const UNSAFE: unique symbol = Symbol("beyond 2^53")
/**
 * An integer of at most 2^53 − 1 either way, as it is; another throws `UNSAFE`. On integers within it, `+`, `-`,
 * `*`, `div` and `mod` in doubles are exact as long as their result is too, and a result beyond rounds to a
 * double beyond (rounding keeps order, and 2^53 is a double): checking each result is enough.
 */
const safe = (x: number): number => {
  if (x <= Number.MAX_SAFE_INTEGER && x >= -Number.MAX_SAFE_INTEGER) return x
  throw UNSAFE
}
const CHECKED: Ops<number> = {
  lit: (v) => safe(Number(v)),
  intOr: (c, d) => capNumber(c, d, c.maxLen > 15),
  add: (a, b) => safe(a + b), sub: (a, b) => safe(a - b), mul: (a, b) => safe(a * b), neg: (a) => -a, div: numDiv, mod: numMod,
}

type Value = unknown
type Eval = (env: Env) => Value

export const codePoints = (s: string) => {
  let n = 0
  for (let i = 0; i < s.length; i++) if ((s.charCodeAt(i) & 0xfc00) !== 0xdc00) n++
  return n
}
export const capText = ({ match, slot }: Capture) => (env: Env) => {
  const caps = env.caps[match]!
  return env.texts[match]!.slice(caps[2 * slot]!, caps[2 * slot + 1]!)
}
/**
 * The number written by the ASCII digits `s[from, to)`: exact below 2^53; one beyond reads as a double of at
 * least 2^53 (each step rounds to a double, which keeps the order).
 */
export const digitsValue = (s: string, from: number, to: number): number => {
  let v = 0
  for (let i = from; i < to; i++) v = v * 10 + s.charCodeAt(i) - 48
  return v
}
/** The value of an integer capture, read in place (`digitsValue`), or `d` when it took no part; `checked`: `safe`. */
export const capNumber = ({ match, slot }: Capture, d = 0, checked = false) => (env: Env) => {
  const caps = env.caps[match]!
  const start = caps[2 * slot]!
  if (start < 0) return d
  const v = digitsValue(env.texts[match]!, start, caps[2 * slot + 1]!)
  return checked ? safe(v) : v
}
export const present = ({ match, slot }: Capture) => (env: Env) => env.caps[match]![2 * slot]! >= 0
/** `has(c)` (`present`), or `not has(c)`. */
interface Presence { readonly c: Capture; readonly present: boolean }
/** Whether any (or every) one of presences of captures of one match holds: one test for `has(a) or not has(b) or …`. */
const presenceOf = (ps: readonly Presence[], every: boolean): Eval => {
  const match = ps[0]!.c.match
  const at = Int32Array.from(ps, (p) => 2 * p.c.slot)
  const want = Uint8Array.from(ps, (p) => (p.present ? 1 : 0))
  return every
    ? (env) => {
      const caps = env.caps[match]!
      for (let k = 0; k < at.length; k++) if ((caps[at[k]!]! >= 0 ? 1 : 0) !== want[k]) return false
      return true
    }
    : (env) => {
      const caps = env.caps[match]!
      for (let k = 0; k < at.length; k++) if ((caps[at[k]!]! >= 0 ? 1 : 0) === want[k]) return true
      return false
    }
}

/** A decimal literal as sign, stripped significant digits (empty for zero) and power of 10 of its last digit. */
const decimalParts = (s: string): { readonly neg: boolean; readonly digits: string; readonly exp: number } => {
  let i = 0
  const neg = s[0] === "-"
  if (neg || s[0] === "+") i++
  let eAt = s.indexOf("e", i)
  if (eAt < 0) eAt = s.indexOf("E", i)
  const mant = eAt < 0 ? s.slice(i) : s.slice(i, eAt)
  const exp = eAt < 0 ? 0 : Number(s.slice(eAt + 1))
  const dot = mant.indexOf(".")
  const intPart = dot < 0 ? mant : mant.slice(0, dot)
  const fracPart = dot < 0 ? "" : mant.slice(dot + 1)
  const all = intPart + fracPart
  let lead = 0
  while (lead < all.length && all.charCodeAt(lead) === 48) lead++
  let end = all.length
  while (end > lead && all.charCodeAt(end - 1) === 48) end--
  const trail = all.length - end
  return { neg, digits: all.slice(lead, end), exp: exp - fracPart.length + trail }
}
/** Two decimals compared by value in O(|a| + |b|) time: `19.90` equals `19.9`, `-0` equals `0`. */
export const decimalCmp = (a: string, b: string): number => {
  const x = decimalParts(a)
  const y = decimalParts(b)
  const sx = x.digits.length === 0 ? 0 : x.neg ? -1 : 1
  const sy = y.digits.length === 0 ? 0 : y.neg ? -1 : 1
  if (sx !== sy || sx === 0) return sx < sy ? -1 : sx > sy ? 1 : 0
  const lx = x.digits.length + x.exp
  const ly = y.digits.length + y.exp
  let mag = lx < ly ? -1 : lx > ly ? 1 : 0
  if (mag === 0) {
    const n = Math.min(x.digits.length, y.digits.length)
    for (let i = 0; i < n; i++) {
      const ca = x.digits.charCodeAt(i), cb = y.digits.charCodeAt(i)
      if (ca !== cb) { mag = ca < cb ? -1 : 1; break }
    }
    if (mag === 0 && x.digits.length !== y.digits.length) mag = x.digits.length < y.digits.length ? -1 : 1
  }
  return sx < 0 ? -mag : mag
}
const order = (a: Value, b: Value) => ((a as number) < (b as number) ? -1 : (a as number) > (b as number) ? 1 : 0)
const COMPARE: Record<CmpNum, (a: Value, b: Value) => number> = {
  Float64: order, Float32: order, Int: order, UInt64: order, Decimal: (a, b) => decimalCmp(a as string, b as string),
}
const LITERAL: Record<CmpNum, (v: bigint) => Value> = { Float64: Number, Float32: Number, Int: (v) => v, UInt64: (v) => v, Decimal: String }
const TEST: Record<string, (c: number) => boolean> = {
  "==": (c) => c === 0, "!=": (c) => c !== 0, "<": (c) => c < 0, "<=": (c) => c <= 0, ">": (c) => c > 0, ">=": (c) => c >= 0,
}

/**
 * A condition's evaluator. One whose values may leave 2^53 is evaluated in checked doubles, and again with BigInt
 * when a value of that text does (none does on most texts); with a literal beyond 2^53, with BigInt alone.
 */
export function evaluator(e: Expr, scope: Scope, widest: bigint): Eval {
  if (widest <= SAFE) return evaluate(e, scope, NUM)
  const slow = evaluate(e, scope, BIG)
  let fast: Eval
  try {
    fast = evaluate(e, scope, CHECKED)
  } catch (x) {
    if (x === UNSAFE) return slow
    throw x
  }
  return (env) => {
    try {
      return fast(env)
    } catch (x) {
      if (x === UNSAFE) return slow(env)
      throw x
    }
  }
}

/**
 * A term of a sum: a literal (`d`), or an integer capture (`d` when it took no part: `c ?? d`), times a literal
 * `k` when it has one; `read` when the capture may read beyond 2^53 (the value goes through `ops.lit`).
 */
interface Term { readonly c: Capture | undefined; readonly d: number; readonly k: number | undefined; readonly read: boolean }

/**
 * A chain of `+` and `-` between terms (literals, integer captures, `c ?? n`, a capture times a literal), with
 * numbers: one closure that reads the captures in place and does the operations of `ops` in the written order,
 * not a closure per node. Undefined for another chain, or with BigInt.
 */
function linear<T extends number | bigint>(e: Extract<Expr, { readonly k: "chain" }>, scope: Scope, ops: Ops<T>): Eval | undefined {
  if (typeof ops.lit(0) !== "number" || !e.ops.every((op) => op === "+" || op === "-")) return undefined
  const num = (x: Expr) => (literal(x) === undefined ? undefined : (ops.lit(literal(x)!) as number))
  const captured = (x: Expr): Term | undefined => {
    const v = x.k === "var" || x.k === "dflt" ? scope.get(x.name) : undefined
    if (v?.k !== "cap" || !v.c.int) return undefined
    const d = x.k === "dflt" ? num(x.v) : 0
    return d === undefined ? undefined : { c: v.c, d, k: undefined, read: v.c.maxLen > 15 }
  }
  const term = (x: Expr): Term | undefined => {
    const n = num(x)
    if (n !== undefined) return { c: undefined, d: n, k: undefined, read: false }
    if (x.k !== "chain" || x.ops.length !== 1 || x.ops[0] !== "*") return captured(x)
    const [a, b] = x.xs as [Expr, Expr]
    const [t, k] = num(b) !== undefined ? [captured(a), num(b)] : [captured(b), num(a)]
    return t === undefined || k === undefined ? undefined : { ...t, k }
  }
  const terms = e.xs.map(term)
  if (terms.some((t) => t === undefined)) return undefined
  const ts = terms as Term[]
  const minus = e.ops.map((op) => op === "-")
  const { add, sub, mul, lit } = ops as unknown as Ops<number>
  const value = (t: Term, env: Env): number => {
    if (t.c === undefined) return t.d
    const caps = env.caps[t.c.match]!
    const start = caps[2 * t.c.slot]!
    const x = start < 0 ? t.d : digitsValue(env.texts[t.c.match]!, start, caps[2 * t.c.slot + 1]!)
    const v = t.read ? lit(x) : x
    return t.k === undefined ? v : mul(v, t.k)
  }
  return (env) => {
    let acc = value(ts[0]!, env)
    for (let i = 1; i < ts.length; i++) acc = (minus[i - 1] ? sub : add)(acc, value(ts[i]!, env))
    return acc
  }
}

function evaluate<T extends number | bigint>(e: Expr, scope: Scope, ops: Ops<T>): Eval {
  const go = (x: Expr) => evaluate(x, scope, ops)
  const capOf = (name: string) => (scope.get(name) as { c: Capture }).c
  const val = (x: Expr): Value => (x.k === "str" ? x.v : ops.lit(literal(x)!))
  /** A literal operand's value (a number or a text), undefined for another operand. */
  const constOf = (x: Expr): T | string | undefined => (x.k === "str" ? x.v : literal(x) === undefined ? undefined : ops.lit(literal(x)!))
  const cmpNum = (x: Expr): CmpNum | undefined => {
    const k = kindOf(x, scope, newWidest())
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
      // A parameter stands only in a function's body, which the evaluator sees inlined.
      if (v.k === "param") throw new Error(`the parameter ${e.name} outside its function`)
      return v.c.int ? ops.intOr(v.c, ops.lit(0)) : capText(v.c)
    }
    case "dflt": {
      const c = capOf(e.name)
      if (c.int) return ops.intOr(c, val(e.v) as T)
      const [has, t, d] = [present(c), capText(c), val(e.v)]
      return (env) => (has(env) ? t(env) : d)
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
        if (cmp === order && literal(e.lo) !== undefined && literal(e.hi) !== undefined) {
          // Ends written as literals (numbers or BigInts), compared by order: `order(x, y) <= 0` is `!(x > y)`.
          const [klo, khi] = [LITERAL[num](literal(e.lo)!), LITERAL[num](literal(e.hi)!)] as [number, number]
          return (env) => { const v = a(env) as number; return !(klo > v) && !(v > khi) }
        }
        return (env) => { const v = a(env); return cmp(lo(env), v) <= 0 && cmp(v, hi(env)) <= 0 }
      }
      const [a, klo, khi] = [go(e.a), constOf(e.lo) as T | undefined, constOf(e.hi) as T | undefined]
      if (klo !== undefined && khi !== undefined) return (env) => { const v = a(env) as T; return klo <= v && v <= khi }
      const [lo, hi] = [go(e.lo), go(e.hi)]
      if (klo !== undefined) return (env) => { const v = a(env) as T; return klo <= v && v <= (hi(env) as T) }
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
      const [a, b, k] = [go(e.a), go(e.b), constOf(e.b)]
      if (k !== undefined) {
        switch (e.op) {
          case "==": return (env) => a(env) === k
          case "!=": return (env) => a(env) !== k
          case "<": return (env) => (a(env) as T) < (k as T)
          case "<=": return (env) => (a(env) as T) <= (k as T)
          case ">": return (env) => (a(env) as T) > (k as T)
          default: return (env) => (a(env) as T) >= (k as T)
        }
      }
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
      // Built by a loop: two frames per level of nesting (evaluate, go), as for every other node.
      const logical = e.ops[0] === "and" || e.ops[0] === "or"
      // In `and` and `or`, has(…) and not has(…) operands next to each other, of one match, are one test.
      const presence = (x: Expr): Presence | undefined =>
        x.k === "call" && x.name === "has" ? { c: capOf((x.args[0] as { name: string }).name), present: true }
        : x.k === "not" && x.a.k === "call" && x.a.name === "has" ? { c: capOf((x.a.args[0] as { name: string }).name), present: false }
        : undefined
      const has = e.xs.map((x) => (logical ? presence(x) : undefined))
      const xs: Eval[] = []
      for (let i = 0; i < e.xs.length; ) {
        let j = i
        while (j < e.xs.length && has[j] !== undefined && has[j]!.c.match === has[i]!.c.match) j++
        if (j === i) {
          xs.push(go(e.xs[i++]!))
          continue
        }
        xs.push(presenceOf(has.slice(i, j) as Presence[], e.ops[0] === "and"))
        i = j
      }
      if (e.ops[0] === "and") {
        return (env) => {
          for (let i = 0; i < xs.length; i++) if (!xs[i]!(env)) return false
          return true
        }
      }
      if (e.ops[0] === "or") {
        return (env) => {
          for (let i = 0; i < xs.length; i++) if (xs[i]!(env)) return true
          return false
        }
      }
      const sum = linear(e, scope, ops)
      if (sum !== undefined) return sum
      const apply: Readonly<Record<string, (x: T, y: T) => T>> = { "+": ops.add, "-": ops.sub, "*": ops.mul, div: ops.div, mod: ops.mod }
      const fs = e.ops.map((op) => apply[op]!)
      // A literal operand is its value, not a call.
      const ks = e.xs.map((x) => (literal(x) === undefined ? undefined : ops.lit(literal(x)!)))
      if (fs.length === 1) {
        const [f, a, b, k] = [fs[0]!, xs[0]!, xs[1]!, ks[1]]
        return k === undefined ? (env) => f(a(env) as T, b(env) as T) : (env) => f(a(env) as T, k as T)
      }
      return (env) => {
        let acc = (ks[0] ?? xs[0]!(env)) as T
        for (let i = 0; i < fs.length; i++) acc = fs[i]!(acc, (ks[i + 1] ?? xs[i + 1]!(env)) as T)
        return acc
      }
    }
  }
}
