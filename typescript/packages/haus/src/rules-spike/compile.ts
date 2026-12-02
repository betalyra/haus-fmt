/**
 * Rule-language spike: the load checks and the evaluator. `compileRules`
 * reads a rules file (scope, kinds, absent captures, sizes, 64-bit
 * intervals, pattern ambiguity) and `checkRule` checks a value with it, with
 * the signature of today's `checkStdTime`.
 */
import { alt, ambiguity, automaton, cap, CLASSES, chars, lengths, match, onlyDigits, opt, positions, rep, seq, text, type Pat } from "./pattern.js"
import { parse, RuleError, type Cond, type Expr, type Item, type PatAst } from "./syntax.js"

export { RuleError }

export const LIMITS = { positions: 1024, count: 255, captures: 32, digits: 18, nodes: 4096 } as const
const I64: Interval = [-(2n ** 63n), 2n ** 63n - 1n]
const SAFE = 2n ** 53n - 1n
const TEXT_MAX = 2n ** 53n - 1n

type Interval = readonly [bigint, bigint]
interface Capture {
  readonly slot: number
  readonly match: number
  readonly int: boolean
  readonly maxLen: number
  readonly absent: boolean
  readonly iv: Interval
}
type Var = { readonly k: "cap"; readonly c: Capture } | { readonly k: "arg"; readonly index: number }
type Scope = Map<string, Var>

/** One check of a value; the message when it fails. */
interface Env { readonly args: readonly string[]; readonly texts: string[]; readonly caps: (readonly number[])[] }
type Step = (env: Env) => string | undefined

interface Fn { readonly params: readonly string[]; readonly body: Expr; readonly size: Form }
interface NamedPattern { readonly ast: PatAst; readonly conds: readonly Cond[]; readonly plain: Pat | undefined }
interface Defs { readonly fns: Map<string, Fn>; readonly patterns: Map<string, NamedPattern> }

const invalid = (msg: string): never => {
  throw new RuleError("rule-invalid", msg)
}
const tooLarge = (msg: string): never => {
  throw new RuleError("rule-too-large", msg)
}

// ── sizes of conditions after inlining, without inlining ────

/** A size linear in a function's parameters: `c + Σ k[i]·size(arg i)`, capped above the limit. */
interface Form { readonly c: number; readonly k: readonly number[] }
const CAP = LIMITS.nodes + 1
const plus = (a: Form, b: Form): Form => ({ c: Math.min(CAP, a.c + b.c), k: a.k.map((x, i) => Math.min(CAP, x + b.k[i]!)) })
const times = (n: number, f: Form): Form => ({ c: Math.min(CAP, n * f.c), k: f.k.map((x) => Math.min(CAP, n * x)) })

function sizeForm(e: Expr, params: readonly string[], fns: Map<string, Fn>): Form {
  const zero: Form = { c: 0, k: params.map(() => 0) }
  const node = (...xs: Expr[]) => xs.map((x) => sizeForm(x, params, fns)).reduce(plus, { ...zero, c: 1 })
  switch (e.k) {
    case "num": case "str": return { ...zero, c: 1 }
    case "var": case "dflt": {
      const i = params.indexOf(e.name)
      return i < 0 ? { ...zero, c: e.k === "dflt" ? 2 : 1 } : { ...zero, k: zero.k.map((_, j) => (j === i ? 1 : 0)) }
    }
    case "call": {
      const fn = fns.get(e.name)
      if (fn === undefined) return node(...e.args)
      return fn.size.k.reduce((acc, k, j) => plus(acc, times(k, sizeForm(e.args[j]!, params, fns))), { ...zero, c: fn.size.c })
    }
    case "bin": return node(e.a, e.b)
    case "not": case "neg": return node(e.a)
    case "if": return node(e.c, e.t, e.e)
    case "inr": return node(e.a, e.lo, e.hi)
    case "ins": return node(e.a, ...e.set)
    case "is": return { ...zero, c: 1 }
  }
}

// ── scope and inlining ───────────────────────────────────────

const BUILTINS: Record<string, number> = { has: 1, len: 1 }

/** Every name used is a parameter (in a function) or bound; every call is to a function defined before. */
function checkNames(e: Expr, known: (name: string) => boolean, fns: Map<string, Fn>): void {
  const go = (x: Expr): void => checkNames(x, known, fns)
  switch (e.k) {
    case "var": case "dflt":
      if (!known(e.name)) invalid(`${e.name} is not defined here`)
      if (e.k === "dflt") go(e.v)
      return
    case "call": {
      const arity = fns.get(e.name)?.params.length ?? BUILTINS[e.name]
      if (arity === undefined) invalid(`function ${e.name} is not defined before its use`)
      if (arity !== e.args.length) invalid(`${e.name} takes ${arity} arguments`)
      return e.args.forEach(go)
    }
    case "bin": go(e.a); return go(e.b)
    case "not": case "neg": return go(e.a)
    case "if": go(e.c); go(e.t); return go(e.e)
    case "inr": go(e.a); go(e.lo); return go(e.hi)
    case "ins": go(e.a); return e.set.forEach(go)
    case "num": case "str": return
    case "is": return invalid("`is` stands only at the start of a condition")
  }
}

/** The expression with every function call replaced by the function's body. */
function inline(e: Expr, fns: Map<string, Fn>, sub: ReadonlyMap<string, Expr> = new Map()): Expr {
  const go = (x: Expr) => inline(x, fns, sub)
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
      return fn === undefined ? { ...e, args } : inline(fn.body, fns, new Map(fn.params.map((p, i) => [p, args[i]!])))
    }
    case "bin": return { ...e, a: go(e.a), b: go(e.b) }
    case "not": case "neg": return { ...e, a: go(e.a) }
    case "if": return { ...e, c: go(e.c), t: go(e.t), e: go(e.e) }
    case "inr": return { ...e, a: go(e.a), lo: go(e.lo), hi: go(e.hi) }
    case "ins": return { ...e, a: go(e.a), set: e.set.map(go) }
    case "num": case "str": case "is": return e
  }
}

// ── kinds and intervals ──────────────────────────────────────

type Kind = { readonly k: "int"; readonly iv: Interval } | { readonly k: "bool" } | { readonly k: "text" }
const BOOL: Kind = { k: "bool" }
const TEXT: Kind = { k: "text" }
const minB = (...xs: bigint[]) => xs.reduce((a, b) => (a < b ? a : b))
const maxB = (...xs: bigint[]) => xs.reduce((a, b) => (a > b ? a : b))
const floorDiv = (a: bigint, b: bigint) => (a % b < 0n ? a / b - 1n : a / b)

/** A literal number, possibly negated: the only operand `*`, `div` and `mod` take on one side. */
const literal = (e: Expr): bigint | undefined => (e.k === "num" ? e.v : e.k === "neg" && e.a.k === "num" ? -e.a.v : undefined)

/** The kind of an inlined expression, with the interval of an integer; checks it fits 64 bits. */
function kindOf(e: Expr, scope: Scope, widest: { v: bigint }): Kind {
  const int = (iv: Interval): Kind => {
    if (iv[0] < I64[0] || iv[1] > I64[1]) invalid(`an intermediate value may leave 64 bits: ${iv[0]}..${iv[1]}`)
    widest.v = maxB(widest.v, -iv[0], iv[1])
    return { k: "int", iv }
  }
  const go = (x: Expr) => kindOf(x, scope, widest)
  const ints = (...xs: Expr[]) => xs.map((x) => {
    const k = go(x)
    return k.k === "int" ? k.iv : invalid(`expected an integer, found ${k.k}`)
  })
  const bools = (...xs: Expr[]) => xs.forEach((x) => go(x).k === "bool" || invalid("expected a condition"))
  const capture = (name: string) => {
    const v = scope.get(name)
    return v?.k === "cap" ? v.c : invalid(`${name} is not a capture`)
  }
  switch (e.k) {
    case "num": return int([e.v, e.v])
    case "str": return TEXT
    case "var": {
      const v = scope.get(e.name) ?? invalid(`${e.name} is not defined here`)
      if (v.k === "arg") return TEXT
      if (v.c.absent) invalid(`${e.name} may be absent: write has(${e.name}) or ${e.name} ?? …`)
      return v.c.int ? int(v.c.iv) : TEXT
    }
    case "dflt": {
      const c = capture(e.name)
      if (c.int && e.v.k === "num") return int([minB(c.iv[0], e.v.v), maxB(c.iv[1], e.v.v)])
      return !c.int && e.v.k === "str" ? TEXT : invalid(`the default of ${e.name} is of another kind`)
    }
    case "call":
      if (e.name === "has") return e.args[0]!.k === "var" && capture(e.args[0]!.name) ? BOOL : invalid("has takes a capture")
      if (go(e.args[0]!).k !== "text") invalid("len takes a text")
      return int([0n, e.args[0]!.k === "var" ? lenMax(scope, e.args[0]!.name) : TEXT_MAX])
    case "not": bools(e.a); return BOOL
    case "neg": {
      const [[lo, hi]] = ints(e.a) as [Interval]
      return int([-hi, -lo])
    }
    case "if": {
      bools(e.c)
      const [t, f] = [go(e.t), go(e.e)]
      if (t.k === "bool" && f.k === "bool") return BOOL
      if (t.k === "int" && f.k === "int") return int([minB(t.iv[0], f.iv[0]), maxB(t.iv[1], f.iv[1])])
      return invalid("if chooses between two integers or two conditions")
    }
    case "inr": ints(e.a, e.lo, e.hi); return BOOL
    case "ins": {
      const k = go(e.a).k
      const ok = e.set.every((x) => (k === "int" ? literal(x) !== undefined : k === "text" && x.k === "str"))
      return ok ? BOOL : invalid("in { … } takes literals of the kind on its left")
    }
    case "is": return invalid("`is` stands only at the start of a condition")
    case "bin": {
      if (e.op === "and" || e.op === "or") return bools(e.a, e.b), BOOL
      if (e.op === "==" || e.op === "!=") {
        const [a, b] = [go(e.a), go(e.b)]
        return a.k === b.k && a.k !== "bool" ? BOOL : invalid(`${e.op} compares two integers or two texts`)
      }
      if (["<", "<=", ">", ">="].includes(e.op)) return ints(e.a, e.b), BOOL
      const [[a0, a1], [b0, b1]] = ints(e.a, e.b) as [Interval, Interval]
      if (e.op === "+") return int([a0 + b0, a1 + b1])
      if (e.op === "-") return int([a0 - b1, a1 - b0])
      if (e.op === "*") {
        const k = literal(e.b) ?? literal(e.a) ?? invalid("* takes a literal on one side")
        const [lo, hi] = literal(e.b) !== undefined ? [a0, a1] : [b0, b1]
        return int([minB(lo * k, hi * k), maxB(lo * k, hi * k)])
      }
      const k = literal(e.b)
      if (k === undefined || k <= 0n) return invalid(`${e.op} takes a positive literal on its right`)
      if (e.op === "div") return int([floorDiv(a0, k), floorDiv(a1, k)])
      return int(a0 >= 0n && a1 < k ? [a0, a1] : [0n, k - 1n])
    }
  }
}
const lenMax = (scope: Scope, name: string): bigint => {
  const v = scope.get(name)
  return v?.k === "cap" ? BigInt(Math.min(Number(TEXT_MAX), v.c.maxLen)) : TEXT_MAX
}

/** A constant integer expression (the ends of a capture's range). */
const constant = (e: Expr, defs: Defs): bigint => {
  const x = inline(e, defs.fns)
  checkNames(x, () => false, defs.fns)
  const k = kindOf(x, new Map(), { v: 0n })
  return k.k === "int" && k.iv[0] === k.iv[1] ? k.iv[0] : invalid("a range's ends are constant integers")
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
const BIG: Ops<bigint> = {
  lit: BigInt, int: (c) => { const t = capText(c); return (env) => BigInt(t(env)) },
  add: (a, b) => a + b, sub: (a, b) => a - b, mul: (a, b) => a * b, neg: (a) => -a, div: floorDiv, mod: (a, b) => ((a % b) + b) % b,
}

type Value = number | bigint | boolean | string
type Eval = (env: Env) => Value

const codePoints = (s: string) => {
  let n = 0
  for (let i = 0; i < s.length; i++) if ((s.charCodeAt(i) & 0xfc00) !== 0xdc00) n++
  return n
}
const capText = (c: Capture) => (env: Env) => {
  const caps = env.caps[c.match]!
  return env.texts[c.match]!.slice(caps[2 * c.slot]!, caps[2 * c.slot + 1]!)
}
/** The value of an integer capture of at most 15 digits, read in place. */
const capNumber = (c: Capture) => (env: Env) => {
  const [caps, s] = [env.caps[c.match]!, env.texts[c.match]!]
  let v = 0
  for (let i = caps[2 * c.slot]!, end = caps[2 * c.slot + 1]!; i < end; i++) v = v * 10 + s.charCodeAt(i) - 48
  return v
}
const present = (c: Capture) => (env: Env) => env.caps[c.match]![2 * c.slot]! >= 0

function evaluator<T extends number | bigint>(e: Expr, scope: Scope, ops: Ops<T>): Eval {
  const go = (x: Expr) => evaluator(x, scope, ops)
  const capOf = (name: string) => (scope.get(name) as { c: Capture }).c
  const val = (x: Expr): Value => (x.k === "str" ? x.v : ops.lit(literal(x)!))
  switch (e.k) {
    case "num": { const v = ops.lit(e.v); return () => v }
    case "str": { const v = e.v; return () => v }
    case "var": {
      const v = scope.get(e.name)!
      if (v.k === "arg") return (env) => env.args[v.index]!
      const t = capText(v.c)
      return v.c.int ? ops.int(v.c) : t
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
      return (env) => ops.lit(codePoints(s(env) as string))
    }
    case "not": { const a = go(e.a); return (env) => !a(env) }
    case "neg": { const a = go(e.a); return (env) => ops.neg(a(env) as T) }
    case "if": { const [c, t, f] = [go(e.c), go(e.t), go(e.e)]; return (env) => (c(env) ? t(env) : f(env)) }
    case "inr": {
      const [a, lo, hi] = [go(e.a), go(e.lo), go(e.hi)]
      return (env) => { const v = a(env); return lo(env) <= v && v <= hi(env) }
    }
    case "ins": { const [a, set] = [go(e.a), e.set.map(val)]; return (env) => set.includes(a(env)) }
    case "is": return invalid("`is` stands only at the start of a condition")
    case "bin": {
      const [a, b] = [go(e.a), go(e.b)]
      const arith = (f: (x: T, y: T) => T): Eval => (env) => f(a(env) as T, b(env) as T)
      switch (e.op) {
        case "and": return (env) => (a(env) as boolean) && (b(env) as boolean)
        case "or": return (env) => (a(env) as boolean) || (b(env) as boolean)
        case "==": return (env) => a(env) === b(env)
        case "!=": return (env) => a(env) !== b(env)
        case "<": return (env) => a(env) < b(env)
        case "<=": return (env) => a(env) <= b(env)
        case ">": return (env) => a(env) > b(env)
        case ">=": return (env) => a(env) >= b(env)
        case "+": return arith(ops.add)
        case "-": return arith(ops.sub)
        case "*": return arith(ops.mul)
        case "div": return arith(ops.div)
        default: return arith(ops.mod)
      }
    }
  }
}

// ── patterns ─────────────────────────────────────────────────

interface Ctx {
  readonly match: number
  readonly slots: { n: number }
  readonly checks: Step[]
  readonly inRep: boolean
}
interface Resolved { readonly pat: Pat; readonly always: ReadonlySet<string> }

const codePoint = (s: string): number => ([...s].length === 1 ? s.codePointAt(0)! : invalid(`a range's ends are single characters: "${s}"`))
const kindOfChar = (c: number) => (c >= 0x30 && c <= 0x39 ? 1 : c >= 0x41 && c <= 0x5a ? 2 : c >= 0x61 && c <= 0x7a ? 3 : c > 0x7f ? 4 : 0)
const allocate = (ctx: Ctx) => (ctx.slots.n < LIMITS.captures ? ctx.slots.n++ : tooLarge(`more than ${LIMITS.captures} captures in one pattern`))

/** A pattern's syntax as a `Pat`, with captures given slots and their checks added to `ctx`, in the order of the text. */
function resolve(ast: PatAst, scope: Scope, ctx: Ctx, defs: Defs): Resolved {
  const none = new Set<string>()
  const go = (p: PatAst, c: Ctx = ctx) => resolve(p, scope, c, defs)
  switch (ast.k) {
    case "str": return { pat: text(ast.text), always: none }
    case "range": {
      const [lo, hi] = [codePoint(ast.lo), codePoint(ast.hi)]
      if (kindOfChar(lo) === 0 || kindOfChar(lo) !== kindOfChar(hi) || lo > hi) invalid(`"${ast.lo}".."${ast.hi}" is not a range of one kind`)
      return { pat: chars([lo, hi]), always: none }
    }
    case "seq": {
      const rs = ast.items.map((p) => go(p))
      return { pat: seq(...rs.map((r) => r.pat)), always: new Set(rs.flatMap((r) => [...r.always])) }
    }
    case "alt": {
      const rs = ast.items.map((p) => go(p))
      return { pat: alt(...rs.map((r) => r.pat)), always: new Set([...rs[0]!.always].filter((n) => rs.every((r) => r.always.has(n)))) }
    }
    case "opt": return { pat: opt(go(ast.p).pat), always: none }
    case "rep": {
      if ((ast.max ?? ast.min) > LIMITS.count) tooLarge(`a count above ${LIMITS.count}`)
      if (ast.max !== undefined && ast.max < ast.min) invalid(`*${ast.min}..${ast.max} counts down`)
      const r = go(ast.p, { ...ctx, inRep: true })
      return { pat: rep(r.pat, ast.min, ast.max), always: ast.min > 0 ? r.always : none }
    }
    case "ref": {
      const builtin = CLASSES[ast.name]
      if (builtin !== undefined) return { pat: chars(...builtin), always: none }
      const def = defs.patterns.get(ast.name) ?? invalid(`pattern ${ast.name} is not defined before its use`)
      if (def.plain !== undefined) return { pat: def.plain, always: none }
      if (ctx.inRep) invalid(`pattern ${ast.name} has captures or conditions and stands inside a repetition`)
      return { pat: instance(def, ctx, defs), always: none }
    }
    case "cap": {
      if (ctx.inRep) invalid(`capture ${ast.name} stands inside a repetition`)
      if (scope.has(ast.name)) invalid(`${ast.name} is bound twice`)
      const r = go(ast.p)
      const [min, max] = lengths(r.pat)
      const int = onlyDigits(r.pat) && min >= 1 && max <= LIMITS.digits
      const maxLen = Number.isFinite(max) ? max : Number(TEXT_MAX)
      const width: Interval = [0n, int ? 10n ** BigInt(maxLen) - 1n : 0n]
      const range = ast.range?.map((x) => constant(x, defs))
      if (range !== undefined && !int) invalid(`${ast.name} has a range and is not an integer capture`)
      const iv: Interval = range ? [maxB(width[0], range[0]!), minB(width[1], range[1]!)] : width
      const c: Capture = { slot: allocate(ctx), match: ctx.match, int, maxLen, absent: false, iv }
      scope.set(ast.name, { k: "cap", c })
      if (range !== undefined) {
        const [lo, hi] = range as [bigint, bigint]
        const msg = `${ast.name} is not in ${lo}..${hi}`
        const [has, num, big, nlo, nhi] = [present(c), capNumber(c), BIG.int(c), Number(lo), Number(hi)]
        const inRange = maxLen <= 15
          ? (env: Env) => { const x = num(env); return x >= nlo && x <= nhi }
          : (env: Env) => { const x = big(env); return x >= lo && x <= hi }
        ctx.checks.push((env) => (!has(env) || inRange(env) ? undefined : msg))
      }
      return { pat: cap(c.slot, r.pat), always: new Set([...r.always, ast.name]) }
    }
  }
}

/** One use of a named pattern with captures or conditions: its own scope and slots, its conditions checked when it took part. */
function instance(def: NamedPattern, ctx: Ctx, defs: Defs): Pat {
  const marker = def.conds.length > 0 ? allocate(ctx) : undefined
  const scope: Scope = new Map()
  const r = resolve(def.ast, scope, { ...ctx, inRep: false }, defs)
  markAbsent(scope, r.always)
  if (marker === undefined) return r.pat
  const took = (env: Env) => env.caps[ctx.match]![2 * marker] !== -1
  for (const step of conditions(def.conds, scope, defs, false)) ctx.checks.push((env) => (took(env) ? step(env) : undefined))
  return cap(marker, r.pat)
}

const markAbsent = (scope: Scope, always: ReadonlySet<string>) => {
  for (const [name, v] of scope) if (v.k === "cap" && !always.has(name)) scope.set(name, { k: "cap", c: { ...v.c, absent: true } })
}

// ── conditions ───────────────────────────────────────────────

/** The steps of a list of conditions; `x is p` binds the captures of p for the conditions after it. */
function conditions(conds: readonly Cond[], scope: Scope, defs: Defs, allowIs: boolean, matches = { n: 0 }): Step[] {
  const total = conds.reduce((n, c) => n + sizeForm(c.e, [], defs.fns).c, 0)
  if (total > LIMITS.nodes) tooLarge(`conditions of more than ${LIMITS.nodes} nodes after inlining`)
  return conds.map((cond): Step => {
    const e = cond.e
    if (e.k === "is") {
      if (!allowIs) invalid("`is` in the conditions of a pattern is not in the spike")
      return patternStep(e.name, e.p, cond.msg, scope, defs, matches.n++)
    }
    checkNames(e, (n) => scope.has(n), defs.fns)
    const x = inline(e, defs.fns)
    const widest = { v: 0n }
    if (kindOf(x, scope, widest).k !== "bool") invalid(`"${cond.src}" is not a condition`)
    const f = widest.v <= SAFE ? evaluator(x, scope, NUM) : evaluator(x, scope, BIG)
    const msg = cond.msg ?? `${cond.src} does not hold`
    return (env) => (f(env) ? undefined : msg)
  })
}

function patternStep(name: string, ast: PatAst, msg: string | undefined, scope: Scope, defs: Defs, m: number): Step {
  const v = scope.get(name) ?? invalid(`${name} is not defined here`)
  if (v.k === "cap" && (v.c.int || v.c.absent)) invalid(`${name} is not a text that is always present`)
  const subject = v.k === "arg" ? (env: Env) => env.args[v.index]! : capText(v.c)
  const ctx: Ctx = { match: m, slots: { n: 0 }, checks: [], inRep: false }
  const local: Scope = new Map()
  const r = resolve(ast, local, ctx, defs)
  markAbsent(local, r.always)
  for (const [n, x] of local) {
    if (scope.has(n)) invalid(`${n} is bound twice`)
    scope.set(n, x)
  }
  const auto = compilePattern(r.pat, ctx.slots.n)
  const fail = msg ?? `${name} does not have the form`
  return (env) => {
    const s = subject(env)
    const caps = match(auto, s)
    if (caps === undefined) return fail
    env.texts[m] = s
    env.caps[m] = caps
    for (const check of ctx.checks) {
      const why = check(env)
      if (why !== undefined) return why
    }
    return undefined
  }
}

/**
 * Every pattern is checked for ambiguity, also one without captures (a change
 * to the draft, which checks only patterns with captures): in an unambiguous
 * automaton no two live paths enter one position, so matching takes at most
 * `positions` steps per character. An ambiguous one can take `positions²`.
 */
export const ALL_PATTERNS_UNAMBIGUOUS = true

function compilePattern(p: Pat, slots: number) {
  if (positions(p) > LIMITS.positions) tooLarge(`a pattern of more than ${LIMITS.positions} positions`)
  const auto = automaton(p, slots)
  const witness = slots > 0 || ALL_PATTERNS_UNAMBIGUOUS ? ambiguity(auto) : undefined
  if (witness !== undefined) invalid(`the pattern is ambiguous: ${JSON.stringify(witness)} has two readings`)
  return auto
}

// ── items ────────────────────────────────────────────────────

export type Clause = (args: readonly string[]) => string | undefined
export interface Rules { readonly types: ReadonlyMap<string, ReadonlyMap<string, Clause>> }

function define(item: Item, defs: Defs, types: Map<string, Map<string, Clause>>): void {
  const taken = (n: string) => defs.fns.has(n) || defs.patterns.has(n) || types.has(n) || n in CLASSES || n in BUILTINS
  if (taken(item.name)) invalid(`${item.name} is defined twice or is built in`)
  switch (item.k) {
    case "fn": {
      if (new Set(item.params).size !== item.params.length) invalid(`a parameter of ${item.name} is named twice`)
      checkNames(item.body, (n) => item.params.includes(n), defs.fns)
      defs.fns.set(item.name, { params: item.params, body: item.body, size: sizeForm(item.body, item.params, defs.fns) })
      return
    }
    case "pattern": {
      // Checked once on its own; a use with captures or conditions resolves it again, with its own slots.
      const ctx: Ctx = { match: 0, slots: { n: 0 }, checks: [], inRep: false }
      const named: NamedPattern = { ast: item.p, conds: item.conds, plain: undefined }
      const p = instance(named, ctx, defs)
      compilePattern(p, ctx.slots.n)
      defs.patterns.set(item.name, ctx.slots.n === 0 ? { ...named, plain: p } : named)
      return
    }
    case "type": {
      const clauses = new Map<string, Clause>()
      for (const c of item.clauses) {
        if (clauses.has(c.tag)) invalid(`two clauses for ${item.name}(${c.tag})`)
        const scope: Scope = new Map(c.args.flatMap((a, index) => (a === "_" ? [] : [[a, { k: "arg", index } as Var]])))
        const steps = conditions(c.conds, scope, defs, true)
        const width = steps.length
        clauses.set(c.tag, (args) => {
          const env: Env = { args, texts: new Array(width), caps: new Array(width) }
          for (const step of steps) {
            const why = step(env)
            if (why !== undefined) return why
          }
          return undefined
        })
      }
      types.set(item.name, clauses)
    }
  }
}

export type Compiled = { readonly ok: true; readonly rules: Rules } | { readonly ok: false; readonly error: RuleError }

/** Reads a rules file: every load check, then a checker per type. Never reads a file itself. */
export function compileRules(source: string): Compiled {
  try {
    const defs: Defs = { fns: new Map(), patterns: new Map() }
    const types = new Map<string, Map<string, Clause>>()
    for (const item of parse(source)) define(item, defs, types)
    return { ok: true, rules: { types } }
  } catch (e) {
    if (e instanceof RuleError) return { ok: false, error: e }
    throw e
  }
}

/** Why `text` is not a valid value of the single-string type `type`, or undefined if it is (today's `checkStdTime` signature). */
export function checkRule(rules: Rules, type: string, value: string): string | undefined {
  const clause = rules.types.get(type)?.get(type)
  if (clause === undefined) return `${type} has no rule`
  const why = clause([value])
  return why === undefined ? undefined : `${JSON.stringify(value)} is not a valid ${type}: ${why}`
}
