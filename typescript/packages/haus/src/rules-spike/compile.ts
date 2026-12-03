/**
 * Rule-language spike: loading a rules file and checking values with it
 * (draft v3). `compileRules` runs the load checks of "Compiling" for each
 * definition in source order, its errors in the order of the steps (scope
 * and kinds, size, intervals, patterns, examples), unused functions last.
 * `checkOwn` checks a type's own rule on a value its schema decoded (what the
 * schema engine calls for each type, parts first), `checkValue` the rules of
 * its parts too, and `checkRule` has the signature of today's `checkStdTime`.
 */
import {
  CLASSES, alt, ambiguity, automaton, boundedMax, cap, charClass, chars, declaredMax, lengths, markers, match, onlyDigits, opt, positions, rep, seq,
  tagOnly, text, type Automaton, type Pat, type Range,
} from "./pattern.js"
import {
  BIG, BUILTINS, LIMITS, capNumber, capText, checkNames, codePoints, constant, depthForm, evaluator, floatArgs, inline, invalid, kindOf, newWidest, present, sizeForm,
  type ArgType, type Capture, type Env, type Fn, type Scope,
} from "./expr.js"
import {
  parse, RuleError, run, sub, WORDS, type Binder, type ClassItem, type Cond, type Expr, type Item, type PatAst, type Shape, type TagClause, type Task,
} from "./syntax.js"
import { decodeExample } from "./values.js"

export { LIMITS, RuleError }

/** The steps of "Compiling" whose errors wait for the earlier steps of the same definition. */
const SIZE = 4
const INTERVALS = 5
const PATTERNS = 6
const EXAMPLES = 7
const LIMIT_NODES = 65_536
const LIMIT_NESTING = 128

type Step = (env: Env) => string | undefined
interface NamedPattern {
  readonly ast: PatAst
  readonly conds: readonly Cond[]
  readonly plain: Pat | undefined
  /** Its body's nodes and nesting, which a reference to it counts (draft v3, Limits). */
  readonly nodes: number
  readonly depth: number
}
interface Defs {
  /** Every type the file defines: a shape may name a type defined later (core §14). */
  readonly typeNames: ReadonlySet<string>
  readonly fns: Map<string, Fn>
  readonly patterns: Map<string, NamedPattern>
  readonly classes: Map<string, readonly Range[]>
  readonly types: Map<string, TypeDef>
  /** Functions some rule calls, directly or through another: a function no rule calls is an error. */
  readonly used: Set<string>
  /** Per type, the size of each pattern it matches: positions and capture slots. */
  readonly stats: Map<string, PatternStats[]>
  readonly current: { name: string }
  /** The current definition's errors of the later steps, the first of each step. */
  readonly deferred: Map<number, RuleError>
}

/**
 * A type of the rules file: its shape, its own rule on a decoded value (undefined when it has none), and its tag
 * clause on the tag of a value without payload (undefined when it has none).
 */
interface TypeDef {
  readonly shape: Shape
  readonly own: ((value: unknown) => string | undefined) | undefined
  readonly tag: ((tag: string) => string | undefined) | undefined
}
export interface PatternStats { readonly positions: number; readonly captures: number }
export interface Rules { readonly types: ReadonlyMap<string, TypeDef>; readonly stats: ReadonlyMap<string, readonly PatternStats[]> }

/** Records an error of a later step; the definition's earliest step wins when it ends. */
const defer = (defs: Defs, step: number, code: "rule-invalid" | "rule-too-large", msg: string): void => {
  if (!defs.deferred.has(step)) defs.deferred.set(step, new RuleError(code, msg))
}

const FIXED = { match: "does not match", range: "a capture is out of its range", cond: "a condition does not hold" }

// ── sizes on the syntax: nodes and nesting ───────────────────

/**
 * Nodes of a pattern after expanding counts (the 65,536 limit): a literal 1
 * plus its characters, every range, character set, sequence, alternative, option,
 * star and capture 1, a reference its body. `p*n..m` is m copies and m − n
 * options, `p*n..` n copies and a star.
 */
const astNodes = (ast: PatAst, defs: Defs): number => run(astNodesT(ast, defs))

// The passes over a pattern's syntax are tasks on an explicit stack (`run`): a pattern nests as deep as its rule.
function* astNodesT(ast: PatAst, defs: Defs): Task<number> {
  const cap = (n: number) => Math.min(n, LIMIT_NODES + 1)
  switch (ast.k) {
    case "str": return 1 + [...ast.text].length
    case "range": return 1
    case "ref": return ast.name in CLASSES || defs.classes.has(ast.name) ? 1 : defs.patterns.get(ast.name)?.nodes ?? 1
    case "seq": case "alt": {
      let n = 1
      for (const x of ast.items) n = cap(n + (yield* sub(astNodesT(x, defs))))
      return n
    }
    case "opt": case "cap": return cap(1 + (yield* sub(astNodesT(ast.p, defs))))
    case "rep": {
      const n = yield* sub(astNodesT(ast.p, defs))
      return cap(ast.max === undefined ? (ast.min + 1) * n + 1 : ast.max * n + (ast.max - ast.min))
    }
  }
}

/** Nesting of a pattern: a group or a capture is a level (and a capture's range expressions inside it); a reference its body's. */
const astDepth = (ast: PatAst, defs: Defs): number => run(astDepthT(ast, defs))

function* astDepthT(ast: PatAst, defs: Defs): Task<number> {
  const group = ast.group ?? 0
  switch (ast.k) {
    case "str": case "range": return group
    case "ref": return group + (defs.patterns.has(ast.name) ? 1 + defs.patterns.get(ast.name)!.depth : 0)
    case "seq": case "alt": {
      let d = 0
      for (const x of ast.items) d = Math.max(d, yield* sub(astDepthT(x, defs)))
      return group + d
    }
    case "opt": case "rep": return group + (yield* sub(astDepthT(ast.p, defs)))
    case "cap": return group + 1 + Math.max(yield* sub(astDepthT(ast.p, defs)), ...(ast.range ?? []).map((e) => exprDepth(e, defs)))
  }
}

const exprDepth = (e: Expr, defs: Defs): number => Math.max(0, depthForm(e, [], defs.fns, (p) => astDepth(p, defs)).c)

const checkNesting = (depth: number, defs: Defs) => {
  if (depth > LIMIT_NESTING) defer(defs, SIZE, "rule-too-large", `nesting deeper than ${LIMIT_NESTING} after inlining`)
}

// ── patterns ─────────────────────────────────────────────────

interface Ctx {
  readonly match: number
  readonly slots: { n: number }
  readonly checks: Step[]
  readonly inRep: boolean
  /** The `is` condition's message: for a failed range and a named pattern's condition without its own. */
  readonly isMsg: string | undefined
  /** Condition nodes of the clause, named patterns' conditions included. */
  readonly nodes: { n: number }
}
interface Resolved { readonly pat: Pat; readonly always: ReadonlySet<string> }

const codePoint = (s: string): number => ([...s].length === 1 ? s.codePointAt(0)! : invalid(`one character, not "${s}"`))
const kindOfChar = (c: number) => (c >= 0x30 && c <= 0x39 ? 1 : c >= 0x41 && c <= 0x5a ? 2 : c >= 0x61 && c <= 0x7a ? 3 : c > 0x7f ? 4 : 0)
const charRange = (lo: string, hi: string): Range => {
  const [a, b] = [codePoint(lo), codePoint(hi)]
  if (kindOfChar(a) === 0 || kindOfChar(a) !== kindOfChar(b) || a > b) invalid(`"${lo}".."${hi}" is not a range of one kind`)
  return [a, b]
}
const allocate = (ctx: Ctx, defs: Defs) => {
  if (ctx.slots.n >= LIMITS.captures) defer(defs, SIZE, "rule-too-large", `more than ${LIMITS.captures} captures in one pattern`)
  return ctx.slots.n++
}

/** A pattern's syntax as a `Pat`, with captures given slots and their checks added to `ctx` in post-order. */
const resolve = (ast: PatAst, scope: Scope, ctx: Ctx, defs: Defs): Resolved => run(resolveT(ast, scope, ctx, defs))

function* resolveT(ast: PatAst, scope: Scope, ctx: Ctx, defs: Defs): Task<Resolved> {
  const none = new Set<string>()
  const go = (p: PatAst, c: Ctx = ctx) => sub(resolveT(p, scope, c, defs))
  switch (ast.k) {
    case "str": return { pat: text(ast.text), always: none }
    case "range": return { pat: chars(charRange(ast.lo, ast.hi)), always: none }
    case "seq": {
      const rs: Resolved[] = []
      for (const p of ast.items) rs.push(yield* go(p))
      return { pat: seq(...rs.map((r) => r.pat)), always: new Set(rs.flatMap((r) => [...r.always])) }
    }
    case "alt": {
      const rs: Resolved[] = []
      for (const p of ast.items) rs.push(yield* go(p))
      return { pat: alt(...rs.map((r) => r.pat)), always: new Set([...rs[0]!.always].filter((n) => rs.every((r) => r.always.has(n)))) }
    }
    case "opt": return { pat: opt((yield* go(ast.p)).pat), always: none }
    case "rep": {
      if (ast.max !== undefined && ast.max < ast.min) invalid(`*${ast.min}..${ast.max} counts down`)
      if ((ast.max ?? ast.min) > LIMITS.count) defer(defs, SIZE, "rule-too-large", `a count above ${LIMITS.count}`)
      const r = yield* go(ast.p, { ...ctx, inRep: true })
      return { pat: rep(r.pat, ast.min, ast.max), always: ast.min > 0 ? r.always : none }
    }
    case "ref": {
      const cls = CLASSES[ast.name] ?? defs.classes.get(ast.name)
      if (cls !== undefined) return { pat: charClass(cls), always: none }
      const def = defs.patterns.get(ast.name) ?? invalid(`pattern ${ast.name} is not defined before its use`)
      if (def.plain !== undefined) return { pat: def.plain, always: none }
      if (ctx.inRep) invalid(`pattern ${ast.name} has captures or conditions and stands inside a repetition`)
      return { pat: yield* sub(instanceT(def, ctx, defs)), always: none }
    }
    case "cap": {
      if (ctx.inRep) invalid(`capture ${ast.name} stands inside a repetition`)
      if (scope.has(ast.name)) invalid(`${ast.name} is bound twice`)
      const r = yield* go(ast.p)
      const [min, max] = lengths(r.pat)
      const maxLen = Number.isFinite(max) ? max : Number.MAX_SAFE_INTEGER
      // An integer capture is written with its range; every other capture is text.
      const range = ast.range === undefined ? undefined : integerRange(ast.name, r.pat, ast.range, defs)
      const c: Capture = { slot: allocate(ctx, defs), match: ctx.match, int: range !== undefined, maxLen, absent: false, iv: range ?? [0n, 0n] }
      if (range !== undefined && min < 1) invalid(`the integer capture ${ast.name} can be empty`)
      scope.set(ast.name, { k: "cap", c })
      if (range !== undefined) ctx.checks.push(rangeCheck(c, range, ctx.isMsg ?? FIXED.range))
      return { pat: cap(c.slot, r.pat), always: new Set([...r.always, ast.name]) }
    }
  }
}

/** `{name: p in a..b}`: p accepts only ASCII digits, at most 18; the ends are constants, not reversed. */
function integerRange(name: string, p: Pat, [lo, hi]: readonly [Expr, Expr], defs: Defs): readonly [bigint, bigint] {
  if (!onlyDigits(p)) invalid(`the integer capture ${name} accepts more than digits`)
  if (lengths(p)[1] > LIMITS.digits) defer(defs, SIZE, "rule-too-large", `the integer capture ${name} has more than ${LIMITS.digits} digits`)
  const range = [constant(lo, defs.fns, defs.used), constant(hi, defs.fns, defs.used)] as const
  if (range[0] > range[1]) invalid(`the range of ${name} is empty`)
  return range
}

const rangeCheck = (c: Capture, [lo, hi]: readonly [bigint, bigint], msg: string): Step => {
  const [has, num, big, nlo, nhi] = [present(c), capNumber(c), BIG.int(c), Number(lo), Number(hi)]
  const inRange = c.maxLen <= 15
    ? (env: Env) => { const x = num(env); return x >= nlo && x <= nhi }
    : (env: Env) => { const x = big(env); return x >= lo && x <= hi }
  return (env) => (!has(env) || inRange(env) ? undefined : msg)
}

/** One use of a named pattern with captures or conditions: its own scope and slots, its conditions checked when it took part. */
const instance = (def: NamedPattern, ctx: Ctx, defs: Defs): Pat => run(instanceT(def, ctx, defs))

function* instanceT(def: NamedPattern, ctx: Ctx, defs: Defs): Task<Pat> {
  const marker = def.conds.length > 0 ? allocate(ctx, defs) : undefined
  const scope: Scope = new Map()
  const r = yield* sub(resolveT(def.ast, scope, { ...ctx, inRep: false }, defs))
  markAbsent(scope, r.always)
  if (marker === undefined) return r.pat
  const took = (env: Env) => env.caps[ctx.match]![2 * marker] !== -1
  for (const step of conditions(def.conds, scope, defs, { fallback: ctx.isMsg, nodes: ctx.nodes })) {
    ctx.checks.push((env) => (took(env) ? step(env) : undefined))
  }
  const p = cap(marker, r.pat)
  markers.add(p)
  const bound = def.ast.k === "cap" ? lengthBound(def.conds, def.ast.name) : undefined
  if (bound !== undefined) declaredMax.set(p, bound)
  return p
}

/** `n` from a condition `len(c) <= n`, written in exactly this form (length first). */
const lengthBound = (conds: readonly Cond[], name: string): number | undefined => {
  const bounds = conds.flatMap(({ e }) =>
    e.k === "bin" && e.op === "<=" && !e.paren && e.a.k === "call" && !e.a.paren && e.a.name === "len" && e.a.args[0]?.k === "var" && !e.a.args[0].paren && e.a.args[0].name === name && e.b.k === "num" && !e.b.paren
      ? [Number(e.b.v)] : [])
  return bounds.length > 0 ? Math.min(...bounds) : undefined
}

const markAbsent = (scope: Scope, always: ReadonlySet<string>) => {
  for (const [name, v] of scope) if (v.k === "cap" && !always.has(name)) scope.set(name, { k: "cap", c: { ...v.c, absent: true } })
}

/** The automaton of a pattern, or undefined when a size limit failed (reported as that). Ambiguity is reported after sizes. */
function compilePattern(p: Pat, slots: number, defs: Defs, nodeCount: number): Automaton | undefined {
  const limit = slots > 0 ? LIMITS.positionsWithCaptures : LIMITS.positions
  if (nodeCount > LIMIT_NODES) defer(defs, SIZE, "rule-too-large", `a pattern of more than ${LIMIT_NODES} nodes`)
  else if (positions(p) > limit) defer(defs, SIZE, "rule-too-large", `a pattern ${slots > 0 ? "with captures or conditions " : ""}of more than ${limit} positions`)
  // The definition fails on a size, reported before an ambiguity: no automaton (the pattern may nest deeper than
  // its 128 levels, and the automaton is built recursively).
  if (defs.deferred.has(SIZE) || slots > LIMITS.captures) return undefined
  const auto = automaton(p, slots)
  const witness = ambiguity(auto)
  if (witness !== undefined) defer(defs, PATTERNS, "rule-invalid", `the pattern is ambiguous: ${JSON.stringify(witness)} has two readings`)
  return auto
}

// ── conditions ───────────────────────────────────────────────

interface CondOptions {
  readonly fallback: string | undefined
  readonly nodes: { n: number }
  /** The `is` conditions' match slots, and the length bounds a clause's `len(c) <= n` puts on them. */
  readonly matches?: { n: number }
  readonly bounds?: ReadonlyMap<string, number>
}

/** The steps of a list of conditions in source order; `s is p` binds the captures of p for the conditions after it. */
function conditions(conds: readonly Cond[], scope: Scope, defs: Defs, opts: CondOptions): Step[] {
  return conds.map((cond): Step => {
    const e = cond.e
    if (e.k === "is") {
      if (opts.matches === undefined) invalid("`is` stands only in a type's clause, not in a named pattern's where")
      return patternStep(e, cond.msg, scope, defs, opts.matches!.n++, opts.nodes, opts.bounds?.get(e.p.k === "cap" ? e.p.name : ""))
    }
    opts.nodes.n += sizeForm(e, [], defs.fns).c
    checkNames(e, (n) => scope.has(n), defs.fns)
    const widest = newWidest()
    // Every argument is checked where it is written, also one whose parameter the body ignores; an absent capture
    // can't be one (only `has` and `??` take it).
    const x = inline(e, defs.fns, defs.used, (a, fn) => {
      const v = a.k === "var" ? scope.get(a.name) : undefined
      if (a.k === "var" && v?.k === "cap" && v.c.absent) invalid(`${a.name} may be absent and is passed to ${fn}`)
      kindOf(a, scope, widest)
    })
    if (kindOf(x, scope, widest).k !== "bool") invalid(`"${cond.src}" is not a condition`)
    if (widest.overflow !== undefined) defer(defs, INTERVALS, "rule-invalid", widest.overflow)
    const msg = cond.msg ?? opts.fallback ?? FIXED.cond
    // The definition fails whatever follows: no evaluator, whose tree may be as deep or as large (shared parts
    // counted at each use) as the limits it broke. The step never runs.
    if (defs.deferred.size > 0 || opts.nodes.n > LIMITS.nodes) return () => msg
    const f = evaluator(x, scope, widest.v)
    const floats = floatArgs(x, scope)
    if (floats.length === 0) return (env) => (f(env) ? undefined : msg)
    return (env) => (floats.some((i) => Number.isNaN(env.args[i])) || !f(env) ? msg : undefined)
  })
}

/** A pattern compiled to be matched as one unit: its automaton (none when a size failed) and its test of a text. */
interface Matcher {
  readonly pat: Pat
  readonly auto: Automaton | undefined
  /** The match, then the ranges and named patterns' conditions inside it, in post-order (§9.2 steps 2–3). */
  readonly test: (env: Env, s: string) => string | undefined
}

/**
 * The pattern of an `is` or a tag clause: its captures bound in `scope` (each once), the conditions of the named
 * patterns it uses counted in `condNodes`, its match kept as match `m` of the env.
 */
function matcher(p: PatAst, msg: string | undefined, scope: Scope, defs: Defs, m: number, condNodes: { n: number }, bound: number | undefined): Matcher {
  const ctx: Ctx = { match: m, slots: { n: 0 }, checks: [], inRep: false, isMsg: msg, nodes: condNodes }
  const local: Scope = new Map()
  const r = resolve(p, local, ctx, defs)
  markAbsent(local, r.always)
  for (const [n, x] of local) {
    if (scope.has(n)) invalid(`${n} is bound twice`)
    scope.set(n, x)
  }
  if (bound !== undefined) declaredMax.set(r.pat, bound)
  const auto = compilePattern(r.pat, ctx.slots.n, defs, astNodes(p, defs))
  defs.stats.get(defs.current.name)?.push({ positions: positions(r.pat), captures: ctx.slots.n })
  const fail = msg ?? FIXED.match
  const test = (env: Env, s: string): string | undefined => {
    const caps = match(auto!, s)
    if (caps === undefined) return fail
    env.texts[m] = s
    env.caps[m] = caps
    for (const check of ctx.checks) {
      const why = check(env)
      if (why !== undefined) return why
    }
    return undefined
  }
  return { pat: r.pat, auto, test }
}

/** `s is p`, one unit: length first, the match, then the ranges and named patterns' conditions inside it, in post-order. */
function patternStep(
  e: Expr & { readonly k: "is" }, msg: string | undefined, scope: Scope, defs: Defs, m: number, condNodes: { n: number }, bound: number | undefined,
): Step {
  const v = scope.get(e.name) ?? invalid(`${e.name} is not defined here`)
  if (v.k !== "arg" || v.t.k !== "text") invalid(`is stands only on a bound String argument, not on ${e.name}`)
  const index = (v as { index: number }).index
  const { pat, test } = matcher(e.p, msg, scope, defs, m, condNodes, bound)
  const limit = boundedMax(pat)
  const tooLong = `longer than ${limit} characters`
  return (env) => {
    const s = env.args[index] as string
    // A code point is one or two UTF-16 units: past twice the limit, no need to count.
    if (s.length > limit && (s.length > 2 * limit || codePoints(s) > limit)) return tooLong
    return test(env, s)
  }
}

// ── types ────────────────────────────────────────────────────

const intType = (lo: bigint, hi: bigint): ArgType => ({ k: "int", iv: [lo, hi] })
/** What a name in a binder binds, by the argument's prelude type; other types can only be skipped or taken apart. */
const PRELUDE: Readonly<Record<string, ArgType>> = {
  String: { k: "text" }, Bytes: { k: "bytes" },
  Int8: intType(-128n, 127n), Int16: intType(-32768n, 32767n), Int32: intType(-(2n ** 31n), 2n ** 31n - 1n), Int64: intType(-(2n ** 63n), 2n ** 63n - 1n),
  UInt8: intType(0n, 255n), UInt16: intType(0n, 65535n), UInt32: intType(0n, 2n ** 32n - 1n),
  Int: { k: "cmp", num: "Int" }, UInt64: { k: "cmp", num: "UInt64" }, Decimal: { k: "cmp", num: "Decimal" },
  Float32: { k: "cmp", num: "Float32" }, Float64: { k: "cmp", num: "Float64" },
}
const OTHER_PRELUDE = new Set(["Bool", "Any"])

/** Binds the names of a binder: each to the path of its argument in the decoded value (`values[i]`, case by case). */
function bind(b: Binder, args: readonly string[], defs: Defs, path: readonly number[], scope: Scope, paths: (readonly number[])[]): void {
  if (b.subs.length !== args.length) invalid(`${b.tag} has ${args.length} arguments, the binder ${b.subs.length}`)
  b.subs.forEach((sub, i) => {
    const type = args[i]!
    if (sub === "_") return
    if (typeof sub === "string") {
      const t = PRELUDE[type] ?? invalid(`${sub}: an argument of type ${type} can only be skipped (_) or taken apart`)
      if (scope.has(sub)) invalid(`${sub} is bound twice`)
      scope.set(sub, { k: "arg", index: paths.length, t })
      paths.push([...path, i])
      return
    }
    const inner = defs.types.get(type)?.shape
    if (inner === undefined || !inner.closed || inner.open || inner.cases.size !== 1 || !inner.cases.has(sub.tag)) {
      invalid(`${sub.tag}(…) takes apart only a closed variant with that one case; ${type} isn't`)
    }
    bind(sub, inner!.cases.get(sub.tag)!, defs, [...path, i], scope, paths)
  })
}

const at = (value: unknown, path: readonly number[]): unknown =>
  path.reduce((v, i) => (v as { readonly values: readonly unknown[] }).values[i], value)

/** A clause: its binder's arguments read from the decoded value, then its conditions in source order. */
function clause(name: string, shape: Shape, c: { readonly binder: Binder; readonly conds: readonly Cond[] }, defs: Defs): (value: unknown) => string | undefined {
  const args = shape.cases.get(c.binder.tag)!
  const scope: Scope = new Map()
  const paths: (readonly number[])[] = []
  bind(c.binder, args, defs, [], scope, paths)
  // `s is {c: …}` with a condition `len(c) <= n` anywhere in the clause: a length bound for that `is`.
  const bounds = new Map(c.conds.flatMap(({ e }) => {
    if (e.k !== "is" || e.p.k !== "cap") return []
    const n = lengthBound(c.conds, e.p.name)
    return n === undefined ? [] : [[e.p.name, n] as const]
  }))
  const nodeCount = { n: 0 }
  checkNesting(Math.max(0, ...c.conds.map((x) => exprDepth(x.e, defs))), defs)
  const steps = conditions(c.conds, scope, defs, { fallback: undefined, nodes: nodeCount, matches: { n: 0 }, bounds })
  if (nodeCount.n > LIMITS.nodes) defer(defs, SIZE, "rule-too-large", `conditions of more than ${LIMITS.nodes} nodes after inlining`)
  const width = steps.length
  return (value) => {
    const env: Env = { args: paths.map((p) => at(value, p)), texts: new Array(width), caps: new Array(width) }
    for (const step of steps) {
      const why = step(env)
      if (why !== undefined) return why
    }
    return undefined
  }
}

/**
 * `where tag is PATTERN [otherwise "…"]` (§4.3), on any variant: the tag of a value without payload, checked as an
 * `is` checks a string without length first, its capture ranges and named patterns' conditions included (their
 * nodes count toward the clause's limit).
 */
function tagRule(name: string, clause: TagClause, defs: Defs): (tag: string) => string | undefined {
  checkNesting(astDepth(clause.p, defs), defs)
  const nodes = { n: 0 }
  const { auto, test } = matcher(clause.p, clause.msg, new Map(), defs, 0, nodes, undefined)
  if (nodes.n > LIMITS.nodes) defer(defs, SIZE, "rule-too-large", `conditions of more than ${LIMITS.nodes} nodes after inlining`)
  if (auto !== undefined && !tagOnly(auto)) defer(defs, PATTERNS, "rule-invalid", `the tag pattern of ${name} accepts texts that aren't tags ([A-Z][A-Za-z0-9_]*)`)
  return (tag) => test({ args: [], texts: [], caps: [] }, tag)
}

/** A decoded variant value's tag, and whether it has a payload: a `< >` tag decodes to its name, an unknown value keeps the variant it was. */
function tagOf(value: unknown): { readonly tag: string; readonly payload: boolean } {
  if (typeof value === "string") return { tag: value, payload: false }
  const v = value as { readonly _tag: string; readonly tag?: string; readonly value?: { readonly args?: readonly unknown[] } }
  if (v._tag === "@unknown") return { tag: v.tag!, payload: (v.value?.args?.length ?? 0) > 0 }
  return { tag: v._tag, payload: Object.keys(v).some((k) => k !== "_tag") }
}

function defineType(item: Item & { readonly k: "type" }, defs: Defs): TypeDef {
  const { name, shape } = item
  defs.current.name = name
  defs.stats.set(name, [])
  // Place: a rule stands on a variant written directly as the type; every clause names a case of it, once.
  if (item.by !== undefined && shape.parenthesized) invalid(`${name}: a rule stands only on a variant written directly as the type, not in parentheses`)
  if (item.by !== undefined && item.clauses.length === 0 && item.tag === undefined) invalid(`${name} has by "…" and no clause`)
  const seen = new Set<string>()
  for (const c of item.clauses) {
    if (!shape.cases.has(c.binder.tag)) invalid(`${name} has no case ${c.binder.tag}`)
    if (seen.has(c.binder.tag)) invalid(`two clauses for ${name}(${c.binder.tag})`)
    seen.add(c.binder.tag)
  }
  for (const t of [...shape.cases.values()].flat()) {
    if (!(t in PRELUDE) && !OTHER_PRELUDE.has(t) && !defs.typeNames.has(t) && !/^[({<a-z]/.test(t)) invalid(`${name}: type ${t} is not defined in this file`)
  }
  if (item.by === undefined) return { shape, own: undefined, tag: undefined }
  const byCase = new Map(item.clauses.map((c) => [c.binder.tag, clause(name, shape, c, defs)] as const))
  const tag = item.tag === undefined ? undefined : tagRule(name, item.tag, defs)
  const withPayload = item.tag?.msg ?? FIXED.match
  // §9.1: the tag clause first (a value with a payload fails it), then the clause of the value's case.
  const own = (value: unknown): string | undefined => {
    const t = tagOf(value)
    const why = tag === undefined ? undefined : t.payload ? withPayload : tag(t.tag)
    return why ?? byCase.get(t.tag)?.(value)
  }
  return { shape, own, tag }
}

// ── examples ─────────────────────────────────────────────────

/** Every example has the type's shape, at least one of each kind, at most 64; with `run`, an `ok` passes the rules and a `bad` fails one. */
function checkExamples(item: Item & { readonly k: "type" }, defs: Defs, run: boolean): void {
  if (item.by === undefined) return
  const [oks, bads] = [item.examples.filter((x) => x.ok), item.examples.filter((x) => !x.ok)]
  if (oks.length === 0 || bads.length === 0) return defer(defs, EXAMPLES, "rule-invalid", `${item.name}: a rule needs at least one ok and one bad example`)
  if (oks.length > 64 || bads.length > 64) return defer(defs, EXAMPLES, "rule-too-large", `${item.name}: more than 64 examples of a kind`)
  const shapes = new Map([...defs.types].map(([n, t]) => [n, t.shape]))
  const rules: Rules = { types: defs.types, stats: defs.stats }
  for (const x of item.examples) {
    const d = decodeExample(shapes, item.name, x.text)
    if ("error" in d) return defer(defs, EXAMPLES, "rule-invalid", `${item.name}: the example ${x.text} doesn't have the type's shape: ${d.error}`)
    // Run only on a definition that passed the earlier steps: its error comes first, and its checks may not be built.
    if (!run || defs.deferred.size > 0) continue
    const why = checkValue(rules, item.name, d.value)
    if (x.ok && why !== undefined) throw new RuleError("rule-example", `${item.name}: ok ${x.text} is rejected: ${why}`)
    if (!x.ok && why === undefined) throw new RuleError("rule-example", `${item.name}: bad ${x.text} is accepted`)
  }
}

// ── items ────────────────────────────────────────────────────

function classRanges(item: Item & { readonly k: "class" }, defs: Defs): readonly Range[] {
  const one = (x: ClassItem): readonly Range[] => {
    if (x.k === "char") return [[codePoint(x.s), codePoint(x.s)]]
    if (x.k === "range") return [charRange(x.lo, x.hi)]
    return CLASSES[x.name] ?? defs.classes.get(x.name) ?? invalid(`no character set ${x.name} defined before its use`)
  }
  return item.items.flatMap(one)
}

function define(item: Item, defs: Defs, runExamples: boolean): void {
  defs.deferred.clear()
  // Character sets, patterns and functions share one namespace; types have their own.
  const taken = item.k === "type"
    ? defs.types.has(item.name)
    : defs.fns.has(item.name) || defs.patterns.has(item.name) || defs.classes.has(item.name) || item.name in CLASSES || item.name in BUILTINS || WORDS.has(item.name)
  if (taken) invalid(`${item.name} is defined twice, built in or a word of the language`)
  switch (item.k) {
    case "class":
      defs.classes.set(item.name, classRanges(item, defs))
      break
    case "fn": {
      if (new Set(item.params).size !== item.params.length) invalid(`a parameter of ${item.name} is named twice`)
      checkNames(item.body, (n) => item.params.includes(n), defs.fns, new Set(item.params))
      const depth = depthForm(item.body, item.params, defs.fns, (p) => astDepth(p, defs))
      defs.fns.set(item.name, { params: item.params, body: item.body, size: sizeForm(item.body, item.params, defs.fns), depth })
      break
    }
    case "pattern": {
      // Checked once on its own; a use with captures or conditions resolves it again, with its own slots.
      const nodeCount = { n: 0 }
      const ctx: Ctx = { match: 0, slots: { n: 0 }, checks: [], inRep: false, isMsg: undefined, nodes: nodeCount }
      const [nodes, depth] = [astNodes(item.p, defs), astDepth(item.p, defs)]
      const named: NamedPattern = { ast: item.p, conds: item.conds, plain: undefined, nodes, depth }
      checkNesting(Math.max(depth, ...item.conds.map((x) => exprDepth(x.e, defs))), defs)
      const p = instance(named, ctx, defs)
      if (nodeCount.n > LIMITS.nodes) defer(defs, SIZE, "rule-too-large", `conditions of more than ${LIMITS.nodes} nodes after inlining`)
      compilePattern(p, ctx.slots.n, defs, nodes)
      defs.patterns.set(item.name, ctx.slots.n === 0 ? { ...named, plain: p } : named)
      break
    }
    case "type": {
      const def = defineType(item, defs)
      defs.types.set(item.name, def)
      checkExamples(item, defs, runExamples)
    }
  }
  const first = [...defs.deferred.entries()].sort(([a], [b]) => a - b)[0]
  if (first !== undefined) throw first[1]
}

export type Compiled = { readonly ok: true; readonly rules: Rules } | { readonly ok: false; readonly error: RuleError }
export interface CompileOptions {
  /** Run the examples (tools and tests); a runtime compile only checks their shape (draft v3). */
  readonly runExamples?: boolean
}

/** Reads a rules file: every load check, then a checker per type. Never reads a file itself. */
export function compileRules(source: string, options: CompileOptions = {}): Compiled {
  try {
    const items = parse(source)
    const defs: Defs = {
      typeNames: new Set(items.flatMap((item) => (item.k === "type" ? [item.name] : []))),
      fns: new Map(), patterns: new Map(), classes: new Map(), types: new Map(), used: new Set(), stats: new Map(), current: { name: "" }, deferred: new Map(),
    }
    for (const item of items) define(item, defs, options.runExamples ?? false)
    const unused = [...defs.fns.keys()].filter((f) => !defs.used.has(f))
    if (unused.length > 0) invalid(`no rule calls the function ${unused.join(", ")}`)
    return { ok: true, rules: { types: defs.types, stats: defs.stats } }
  } catch (e) {
    if (e instanceof RuleError) return { ok: false, error: e }
    throw e
  }
}

/** Why the type's own rule rejects a value its schema decoded (its parts already checked), or undefined. */
export const checkOwn = (rules: Rules, type: string, value: unknown): string | undefined => rules.types.get(type)?.own?.(value)

/** Why the type's tag clause rejects the value without payload whose tag is `tag`, or undefined (also without a tag clause). */
export const checkTag = (rules: Rules, type: string, tag: string): string | undefined => rules.types.get(type)?.tag?.(tag)

/** Why a decoded value of `type` is rejected by its rule or a rule of its parts, parts first; or undefined. */
export function checkValue(rules: Rules, type: string, value: unknown): string | undefined {
  const def = rules.types.get(type)
  if (def === undefined) return undefined
  const v = value as { readonly _tag?: string; readonly values?: readonly unknown[] }
  const args = typeof v === "object" && v !== null && v._tag !== undefined ? def.shape.cases.get(v._tag) : undefined
  for (const [i, t] of (args ?? []).entries()) {
    const why = checkValue(rules, t, v.values?.[i])
    if (why !== undefined) return why
  }
  return def.own?.(value)
}

/** Why `text` is not a valid value of the type `type` with one string argument, or undefined (today's `checkStdTime` signature). */
export function checkRule(rules: Rules, type: string, value: string): string | undefined {
  const own = rules.types.get(type)?.own
  if (own === undefined) return `${type} has no rule`
  const why = own({ _tag: type, values: [value] })
  return why === undefined ? undefined : `${JSON.stringify(value)} is not a valid ${type}: ${why}`
}
