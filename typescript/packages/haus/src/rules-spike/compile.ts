/**
 * Rule-language spike: loading a rules file and checking values with it.
 * `compileRules` runs every load check (scope, kinds, absent captures, sizes,
 * 64-bit intervals, pattern ambiguity, tag patterns, binders, examples);
 * `checkOwn` checks a type's own rule on a value its schema decoded (what
 * the schema engine calls for each type, parts first), `checkValue` the rules
 * of its parts too, and `checkRule` has the signature of today's `checkStdTime`.
 */
import {
  CLASSES, alt, ambiguity, automaton, boundedMax, cap, chars, declaredMax, lengths, match, onlyDigits, opt, positions, rep, seq, tagOnly, text,
  type Automaton, type Pat,
} from "./pattern.js"
import {
  BIG, BUILTINS, LIMITS, TEXT_MAX, capNumber, capText, checkNames, codePoints, constant, evaluator, floatArgs, inline, invalid, kindOf, maxB, minB,
  present, sizeForm, tooLarge, type ArgType, type Capture, type Env, type Fn, type Interval, type Scope,
} from "./expr.js"
import { parse, RuleError, WORDS, type Binder, type Cond, type Expr, type Item, type PatAst, type Shape, type TagClause } from "./syntax.js"
import { decodeExample } from "./values.js"

export { LIMITS, RuleError }

type Step = (env: Env) => string | undefined
interface NamedPattern { readonly ast: PatAst; readonly conds: readonly Cond[]; readonly plain: Pat | undefined }
interface Defs {
  readonly fns: Map<string, Fn>
  readonly patterns: Map<string, NamedPattern>
  readonly types: Map<string, TypeDef>
  /** Functions some rule calls, directly or through another: a function no rule calls is an error. */
  readonly used: Set<string>
  /** Per type, the size of each pattern it matches: positions and capture slots. */
  readonly stats: Map<string, PatternStats[]>
  readonly current: { name: string }
}

/** A type of the rules file: its shape, and its own rule on a decoded value (undefined when it has none). */
interface TypeDef { readonly shape: Shape; readonly own: ((value: unknown) => string | undefined) | undefined }
export interface PatternStats { readonly positions: number; readonly captures: number }
export interface Rules { readonly types: ReadonlyMap<string, TypeDef>; readonly stats: ReadonlyMap<string, readonly PatternStats[]> }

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

/** A pattern's syntax as a `Pat`, with captures given slots and their checks added to `ctx` in post-order. */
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
      const range = ast.range?.map((x) => constant(x, defs.fns, defs.used))
      if (range !== undefined && !int) invalid(`${ast.name} has a range and is not an integer capture`)
      const iv: Interval = range ? [maxB(width[0], range[0]!), minB(width[1], range[1]!)] : width
      const c: Capture = { slot: allocate(ctx), match: ctx.match, int, maxLen, absent: false, iv }
      scope.set(ast.name, { k: "cap", c })
      if (range !== undefined) ctx.checks.push(rangeCheck(ast.name, c, range as [bigint, bigint]))
      return { pat: cap(c.slot, r.pat), always: new Set([...r.always, ast.name]) }
    }
  }
}

const rangeCheck = (name: string, c: Capture, [lo, hi]: readonly [bigint, bigint]): Step => {
  const msg = `${name} is not in ${lo}..${hi}`
  const [has, num, big, nlo, nhi] = [present(c), capNumber(c), BIG.int(c), Number(lo), Number(hi)]
  const inRange = c.maxLen <= 15
    ? (env: Env) => { const x = num(env); return x >= nlo && x <= nhi }
    : (env: Env) => { const x = big(env); return x >= lo && x <= hi }
  return (env) => (!has(env) || inRange(env) ? undefined : msg)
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
  const p = cap(marker, r.pat)
  const bound = lengthBound(def.conds, scope, r.pat)
  if (bound !== undefined) declaredMax.set(p, bound)
  return p
}

/** `n` from a condition `len(c) <= n` (or `n >= len(c)`) where the capture `c` spans the whole pattern: length first. */
function lengthBound(conds: readonly Cond[], scope: Scope, body: Pat): number | undefined {
  if (body.k !== "cap") return undefined
  const spans = (e: Expr) => {
    if (e.k !== "call" || e.name !== "len" || e.args[0]?.k !== "var") return false
    const v = scope.get(e.args[0].name)
    return v?.k === "cap" && v.c.slot === body.slot
  }
  const bounds = conds.flatMap(({ e }) => {
    if (e.k !== "bin") return []
    if (e.op === "<=" && spans(e.a) && e.b.k === "num") return [Number(e.b.v)]
    if (e.op === ">=" && spans(e.b) && e.a.k === "num") return [Number(e.a.v)]
    return []
  })
  return bounds.length > 0 ? Math.min(...bounds) : undefined
}

const markAbsent = (scope: Scope, always: ReadonlySet<string>) => {
  for (const [name, v] of scope) if (v.k === "cap" && !always.has(name)) scope.set(name, { k: "cap", c: { ...v.c, absent: true } })
}

/** The automaton of a pattern: within the position limits, and unambiguous. */
function compilePattern(p: Pat, slots: number): Automaton {
  const limit = slots > 0 ? LIMITS.positionsWithCaptures : LIMITS.positions
  if (positions(p) > limit) tooLarge(`a pattern ${slots > 0 ? "with captures or conditions " : ""}of more than ${limit} positions`)
  const auto = automaton(p, slots)
  const witness = ambiguity(auto)
  if (witness !== undefined) invalid(`the pattern is ambiguous: ${JSON.stringify(witness)} has two readings`)
  return auto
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
    const x = inline(e, defs.fns, defs.used)
    const widest = { v: 0n }
    if (kindOf(x, scope, widest).k !== "bool") invalid(`"${cond.src}" is not a condition`)
    const f = evaluator(x, scope, widest.v)
    const msg = cond.msg ?? `${cond.src} does not hold`
    const floats = floatArgs(x, scope)
    if (floats.length === 0) return (env) => (f(env) ? undefined : msg)
    return (env) => (floats.some((i) => Number.isNaN(env.args[i])) || !f(env) ? msg : undefined)
  })
}

function patternStep(name: string, ast: PatAst, msg: string | undefined, scope: Scope, defs: Defs, m: number): Step {
  const v = scope.get(name) ?? invalid(`${name} is not defined here`)
  if (v.k === "cap" ? v.c.int || v.c.absent : v.t.k !== "text") invalid(`${name} is not a text that is always present`)
  const subject = v.k === "arg" ? (env: Env) => env.args[v.index] as string : capText(v.c)
  const ctx: Ctx = { match: m, slots: { n: 0 }, checks: [], inRep: false }
  const local: Scope = new Map()
  const r = resolve(ast, local, ctx, defs)
  markAbsent(local, r.always)
  for (const [n, x] of local) {
    if (scope.has(n)) invalid(`${n} is bound twice`)
    scope.set(n, x)
  }
  const auto = compilePattern(r.pat, ctx.slots.n)
  defs.stats.get(defs.current.name)?.push({ positions: positions(r.pat), captures: ctx.slots.n })
  const fail = msg ?? `${name} does not have the form`
  const limit = boundedMax(r.pat)
  const tooLong = `longer than ${limit} characters`
  return (env) => {
    const s = subject(env)
    // A code point is one or two UTF-16 units: past twice the limit, no need to count.
    if (s.length > limit && (s.length > 2 * limit || codePoints(s) > limit)) return tooLong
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

/** A clause: its binder's arguments read from the decoded value, then its steps. */
function clause(name: string, shape: Shape, c: { readonly binder: Binder; readonly conds: readonly Cond[] }, defs: Defs): (value: unknown) => string | undefined {
  const args = shape.cases.get(c.binder.tag) ?? invalid(`${name} has no case ${c.binder.tag}`)
  const scope: Scope = new Map()
  const paths: (readonly number[])[] = []
  bind(c.binder, args, defs, [], scope, paths)
  const steps = conditions(c.conds, scope, defs, true)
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

/** `where tag is PATTERN` on `< >`: a bare tag the pattern accepts. */
function tagRule(name: string, shape: Shape, clause: TagClause, defs: Defs): (value: unknown) => string | undefined {
  if (shape.closed || shape.cases.size > 0) invalid(`${name}: where tag is … stands only on < >`)
  const ctx: Ctx = { match: 0, slots: { n: 0 }, checks: [], inRep: false }
  const r = resolve(clause.p, new Map(), ctx, defs)
  if (ctx.slots.n > 0) invalid(`the tag pattern of ${name} has captures or conditions`)
  const auto = compilePattern(r.pat, 0)
  defs.stats.get(name)?.push({ positions: positions(r.pat), captures: 0 })
  if (!tagOnly(auto)) invalid(`the tag pattern of ${name} accepts texts that aren't tags ([A-Z][A-Za-z0-9_]*)`)
  return (value) =>
    typeof value !== "string" ? clause.msg ?? `not a tag of ${name}: a tag without payload`
    : match(auto, value) === undefined ? clause.msg ?? `${value} is not a tag of ${name}`
    : undefined
}

function defineType(item: Item & { readonly k: "type" }, defs: Defs): TypeDef {
  const { name, shape } = item
  defs.current.name = name
  defs.stats.set(name, [])
  for (const t of [...shape.cases.values()].flat()) {
    if (!(t in PRELUDE) && !OTHER_PRELUDE.has(t) && !defs.types.has(t)) invalid(`${name}: type ${t} is not defined before its use`)
  }
  const byCase = new Map<string, (value: unknown) => string | undefined>()
  for (const c of item.clauses) {
    if (byCase.has(c.binder.tag)) invalid(`two clauses for ${name}(${c.binder.tag})`)
    byCase.set(c.binder.tag, clause(name, shape, c, defs))
  }
  const tag = item.tag === undefined ? undefined : tagRule(name, shape, item.tag, defs)
  if (tag === undefined && byCase.size === 0) return { shape, own: undefined }
  if (item.by === undefined) invalid(`${name} has a rule and no by "…"`)
  const own = (value: unknown): string | undefined => {
    if (typeof value === "string" || (value as { _tag?: unknown })._tag === "@unknown") return tag?.(value)
    return byCase.get((value as { _tag: string })._tag)?.(value)
  }
  return { shape, own }
}

// ── examples ─────────────────────────────────────────────────

/** Every example decodes by the type's shape; an `ok` passes the rules of the value and its parts, a `bad` fails one. */
function checkExamples(item: Item & { readonly k: "type" }, rules: Rules): void {
  const fail = (msg: string): never => {
    throw new RuleError("rule-example", `${item.name}: ${msg}`)
  }
  const [oks, bads] = [item.examples.filter((x) => x.ok), item.examples.filter((x) => !x.ok)]
  if (rules.types.get(item.name)!.own === undefined) return void (item.examples.length > 0 && fail("examples for a type without a rule"))
  if (oks.length === 0 || bads.length === 0) fail("a rule needs at least one ok and one bad example")
  if (oks.length > 64 || bads.length > 64) tooLarge(`${item.name}: more than 64 examples of a kind`)
  const shapes = new Map([...rules.types].map(([n, t]) => [n, t.shape]))
  for (const x of item.examples) {
    const d = decodeExample(shapes, item.name, x.text)
    if ("error" in d) fail(`the example ${x.text} doesn't have the type's shape: ${d.error}`)
    const why = checkValue(rules, item.name, (d as { value: unknown }).value)
    if (x.ok && why !== undefined) fail(`ok ${x.text} is rejected: ${why}`)
    if (!x.ok && why === undefined) fail(`bad ${x.text} is accepted`)
  }
}

// ── items ────────────────────────────────────────────────────

function define(item: Item, defs: Defs): void {
  const taken = (n: string) => defs.fns.has(n) || defs.patterns.has(n) || defs.types.has(n) || n in CLASSES || n in BUILTINS || WORDS.has(n)
  if (taken(item.name)) invalid(`${item.name} is defined twice, built in or a word of the language`)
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
    case "type":
      defs.types.set(item.name, defineType(item, defs))
  }
}

export type Compiled = { readonly ok: true; readonly rules: Rules } | { readonly ok: false; readonly error: RuleError }

/** Reads a rules file: every load check, the examples, then a checker per type. Never reads a file itself. */
export function compileRules(source: string): Compiled {
  try {
    const defs: Defs = { fns: new Map(), patterns: new Map(), types: new Map(), used: new Set(), stats: new Map(), current: { name: "" } }
    const items = parse(source)
    for (const item of items) define(item, defs)
    const unused = [...defs.fns.keys()].filter((f) => !defs.used.has(f))
    if (unused.length > 0) invalid(`no rule calls the function ${unused.join(", ")}`)
    const rules: Rules = { types: defs.types, stats: defs.stats }
    for (const item of items) if (item.k === "type") checkExamples(item, rules)
    return { ok: true, rules }
  } catch (e) {
    if (e instanceof RuleError) return { ok: false, error: e }
    throw e
  }
}

/** Why the type's own rule rejects a value its schema decoded (its parts already checked), or undefined. */
export const checkOwn = (rules: Rules, type: string, value: unknown): string | undefined => rules.types.get(type)?.own?.(value)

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
