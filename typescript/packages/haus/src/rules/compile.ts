/**
 * The rule language's load checks and checkers (spec/rules.md §4–§9).
 * `compileRules` takes the definitions of one schema file in source order (its
 * types, with their shapes as the caller resolved them, and its `chars`, `fn`
 * and `pattern` definitions), runs the load checks of rules.md §8 on each,
 * reporting the first error in the order of §8.1, then the functions no
 * definition calls, and gives each type with a rule its checker: why its rule
 * rejects a value its shape decoded (the value as the schema engine decodes
 * it without codecs, its parts already checked), or undefined.
 */
import {
  CLASSES, alt, ambiguity, automaton, boundedMax, cap, charClass, chars, declaredMax, lengths, loadCost, markers, match, onlyDigits, opt, positions, rep, seq,
  tagOnly, text, unionRanges, type Automaton, type Pat, type Range,
} from "./pattern.js"
import {
  BUILTINS, LIMITS, checkNames, codePoints, constant, depthForm, digitsValue, evaluator, floatArgs, inline, invalid, kindOf, kindsOf, newWidest, sizeForm,
  type ArgType, type Capture, type Env, type Fn, type Scope, type Signature,
} from "./expr.js"
import { RuleError, run, sub, WORDS, type Binder, type ClassItem, type Clause, type Cond, type Definition, type Expr, type PatAst, type Rule, type Task } from "./syntax.js"
import type { Value } from "../value.js"

export { LIMITS, RuleError }

/** The steps of rules.md §8.2 whose errors wait for the earlier steps of the same definition (steps 1–2 fail at once). */
const SIZE = 3
const INTERVALS = 4
const PATTERNS = 5
const EXAMPLES = 6
const LIMIT_NODES = 65_536
const LIMIT_NESTING = 128
const LIMIT_EXAMPLES = 64
const LIMIT_FN_PARAMS = 32
const LIMIT_IS_PER_CLAUSE = 256
const LIMIT_CHARS_RUNS = 4096

/** Nesting depth of a binder (rules.md §7.5): 0 for a flat binder, +1 per nested binder. */
const binderDepth = (b: Binder): number => {
  let max = 0
  for (const s of b.subs) if (typeof s !== "string") max = Math.max(max, 1 + binderDepth(s))
  return max
}
/**
 * The load cost of a schema's patterns (rules.md §7.8): the sum of N + P × (P + R) over the uses of every file it
 * loads (the entry, its imports, the standard modules and packages it reaches, each once).
 */
export const LIMIT_LOAD_COST = 2 ** 24
/** The characters of a text (`by`, `otherwise`), code points after escapes (rules.md §4.1). */
const LIMIT_TEXT = 512
/** What a text may not hold after its escapes (rules.md §4.1): controls (C0, DEL, C1), bidirectional controls, U+2028 and U+2029. */
const NOT_IN_TEXT = /[\u0000-\u001f\u007f-\u009f\u202a-\u202e\u2066-\u2069\u2028\u2029]/

// ── what the caller gives ────────────────────────────────────

/**
 * An argument of a case, as a binder sees it (rules.md §4.2): a prelude type by its name (`String`, `Int8`, `Bool`),
 * a type name of the schema (which a nested binder takes apart when it is defined directly as a closed variant
 * with one case), any other type (only `_` skips it), or a name the file doesn't define (only in the batch
 * format, which resolves nothing: rules.md Appendix A).
 */
export type Arg =
  | { readonly k: "prelude"; readonly name: string }
  | { readonly k: "named"; readonly name: string; readonly single: () => SingleCase | undefined }
  | { readonly k: "other" }
  | { readonly k: "undefined"; readonly name: string }

/** The one case of a closed variant defined directly as a type, and its arguments. */
export interface SingleCase { readonly tag: string; readonly args: readonly Arg[] }

/** A type of the file, as the caller resolved it. */
export interface TypeItem {
  readonly k: "type"
  readonly name: string
  readonly pos: number
  /** Why a rule can't stand on the type (rules.md §2.2): not a variant written directly, parameters, a Stream; undefined where it can. */
  readonly misplaced: string | undefined
  /** The cases written in the variant itself (not copied by a spread), with their arguments. */
  readonly cases: ReadonlyMap<string, readonly Arg[]>
  readonly rule: Rule | undefined
  /**
   * A name the type's shape reaches, directly or through the types it names, that the file doesn't define (a
   * type, or a parameter the type doesn't have); only in the batch format, which resolves nothing (rules.md Appendix A).
   */
  readonly unresolved?: string | undefined
  /** An example decoded by the type's shape, rules not applied (rules.md §4.4), or why it doesn't decode. */
  readonly decodeExample: (value: Value) => { readonly value: unknown } | { readonly error: string }
}

export type Item = TypeItem | Definition

/** A type's rule, compiled: on the value its shape decoded, why it rejects it, or undefined. */
export type RuleCheck = (value: unknown) => string | undefined

/** A type of the compiled file: its cases, its own rule (undefined without one) and its tag clause on a tag without payload. */
export interface TypeDef {
  readonly cases: ReadonlyMap<string, readonly Arg[]>
  readonly own: RuleCheck | undefined
  readonly tag: ((tag: string) => string | undefined) | undefined
}
export interface PatternStats { readonly positions: number; readonly captures: number }
export interface Rules { readonly types: ReadonlyMap<string, TypeDef>; readonly stats: ReadonlyMap<string, readonly PatternStats[]> }

/** A load check's error with the place of the definition it is about. */
export class PlacedRuleError extends RuleError {
  constructor(error: RuleError, readonly pos: number) {
    super(error.code, error.message)
  }
}

// ── the state of one file's compile ──────────────────────────

type Step = (env: Env) => string | undefined
interface NamedPattern {
  readonly ast: PatAst
  readonly conds: readonly Cond[]
  readonly plain: Pat | undefined
  /** Its body's nodes and nesting, which a reference to it counts (rules.md §7.2, §7.5). */
  readonly nodes: number
  readonly depth: number
}
interface Defs {
  readonly fns: Map<string, Fn>
  readonly patterns: Map<string, NamedPattern>
  readonly classes: Map<string, readonly Range[]>
  readonly types: Map<string, TypeDef>
  /** Functions some definition calls, directly or through another: a function none calls is an error. */
  readonly used: Set<string>
  /** The functions called so far, with the kinds their first call fixed (rules.md §6.4), from one definition to the next. */
  readonly sigs: Map<string, Signature>
  /** Per type, the size of each pattern it matches: positions and capture slots. */
  readonly stats: Map<string, PatternStats[]>
  readonly current: { name: string }
  /** The current definition's errors of the later steps, the first of each step. */
  readonly deferred: Map<number, RuleError>
  /** The schema's load cost so far (rules.md §7.8), saturating just above the limit: shared by its files. */
  readonly cost: { n: number }
}

/** Records an error of a later step; the definition's earliest step wins when it ends. */
const defer = (defs: Defs, step: number, code: "rule-invalid" | "rule-too-large", msg: string): void => {
  if (!defs.deferred.has(step)) defs.deferred.set(step, new RuleError(code, msg))
}

/**
 * A text of a rule, a `by` or an `otherwise` (rules.md §4.1): no control, bidirectional control, U+2028 or
 * U+2029 after its escapes (scope and kinds: at once), at most 512 code points (size: deferred).
 */
const checkText = (s: string | undefined, defs: Defs): void => {
  if (s === undefined) return
  const bad = NOT_IN_TEXT.exec(s)
  if (bad !== null) invalid(`a text of a rule (by, otherwise) holds U+${bad[0].codePointAt(0)!.toString(16).toUpperCase().padStart(4, "0")}, a control character`)
  if (s.length > LIMIT_TEXT && codePoints(s) > LIMIT_TEXT) defer(defs, SIZE, "rule-too-large", `a text of a rule (by, otherwise) of more than ${LIMIT_TEXT} characters`)
}

const FIXED = { match: "does not match", range: "a capture is out of its range", cond: "a condition does not hold" }
/** The capture offsets of an `is` not matched yet. */
const NO_CAPS: ArrayLike<number> = new Int32Array(0)

// ── sizes on the syntax: nodes and nesting ───────────────────

/**
 * Nodes of a pattern after expanding counts (the 65,536 limit, rules.md §7.2): a literal 1 plus its characters,
 * every range, character set, sequence, alternative, option, star and capture 1, a reference its body. `p*n..m`
 * is a sequence of m copies, the last m − n in options (1 + m·p + (m − n)); `p*n` is `p*n..n`; `p*n..` a
 * sequence of n copies and a star of one more (1 + n·p + 1 + p).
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
      // A literal part counted here, without a task: a sequence may have tens of thousands.
      for (const x of ast.items) n = cap(n + (x.k === "str" ? 1 + codePoints(x.text) : yield* sub(astNodesT(x, defs))))
      return n
    }
    case "opt": case "cap": return cap(1 + (yield* sub(astNodesT(ast.p, defs))))
    case "rep": {
      const n = yield* sub(astNodesT(ast.p, defs))
      return cap(ast.star ? 1 + n : ast.max === undefined ? 2 + (ast.min + 1) * n : 1 + ast.max * n + (ast.max - ast.min))
    }
  }
}

/** Nesting of a pattern (rules.md §7.5): a group or a capture is a level (and a capture's range expressions inside it); a reference its body's. */
const astDepth = (ast: PatAst, defs: Defs): number => run(astDepthT(ast, defs))

function* astDepthT(ast: PatAst, defs: Defs): Task<number> {
  const group = ast.group ?? 0
  switch (ast.k) {
    case "str": case "range": return group
    case "ref": return group + (defs.patterns.has(ast.name) ? 1 + defs.patterns.get(ast.name)!.depth : 0)
    case "seq": case "alt": {
      let d = 0
      for (const x of ast.items) d = Math.max(d, x.k === "str" || x.k === "range" ? x.group ?? 0 : yield* sub(astDepthT(x, defs)))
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

/** A capture's range (`{c: p in a..b}`): its start's index in the capture offsets, its ends, the message. */
interface Bounds { readonly at: number; readonly lo: bigint; readonly hi: bigint; readonly msg: string }
/** What a match checks after it, in post-order: capture ranges, and named patterns' conditions. */
type Check = Step | Bounds

interface Ctx {
  readonly match: number
  readonly slots: { n: number }
  readonly checks: Check[]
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
      for (const p of ast.items) rs.push(p.k === "str" ? { pat: text(p.text), always: none } : yield* go(p))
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
      const range = ast.range === undefined ? undefined : integerRange(ast.name, r.pat, ast.range, defs, ctx.nodes)
      const c: Capture = { slot: allocate(ctx, defs), match: ctx.match, int: range !== undefined, maxLen, absent: false, iv: range ?? [0n, 0n] }
      if (range !== undefined && min < 1) invalid(`the integer capture ${ast.name} can be empty`)
      scope.set(ast.name, { k: "cap", c })
      if (range !== undefined) ctx.checks.push({ at: 2 * c.slot, lo: range[0], hi: range[1], msg: ctx.isMsg ?? FIXED.range })
      return { pat: cap(c.slot, r.pat), always: new Set([...r.always, ast.name]) }
    }
  }
}

/**
 * `{name: p in a..b}` (rules.md §5.4): p accepts only ASCII digits (scope and kinds), at most 18 (size); the ends
 * are constants (scope and kinds) whose nodes count as conditions (size, §7.4, added to `nodes`), within 64 bits,
 * not reversed (intervals, §8.2). They are evaluated only within the condition limit.
 */
function integerRange(name: string, p: Pat, [lo, hi]: readonly [Expr, Expr], defs: Defs, nodes: { n: number }): readonly [bigint, bigint] {
  if (!onlyDigits(p)) invalid(`the integer capture ${name} accepts more than digits`)
  if (lengths(p)[1] > LIMITS.digits) defer(defs, SIZE, "rule-too-large", `the integer capture ${name} has more than ${LIMITS.digits} digits`)
  // Scope and kinds, each end as written; then the size; only within the limit inlined (intervals) and evaluated.
  for (const end of [lo, hi]) {
    checkNames(end, () => false, defs.fns)
    if (kindsOf(end, new Map(), defs.fns, defs.sigs, defs.used).k !== "int") invalid("a range's ends are constant integers")
  }
  nodes.n += sizeForm(lo, [], defs.fns).c + sizeForm(hi, [], defs.fns).c
  if (nodes.n > LIMITS.nodes) {
    defer(defs, SIZE, "rule-too-large", `conditions of more than ${LIMITS.nodes} nodes after inlining`)
    return [0n, 0n]
  }
  const [a, b] = [constant(lo, defs.fns, defs.used), constant(hi, defs.fns, defs.used)]
  const overflow = a.overflow ?? b.overflow
  if (overflow !== undefined) {
    defer(defs, INTERVALS, "rule-invalid", overflow)
    return [0n, 0n]
  }
  const [x, y] = [a.value(), b.value()]
  if (x > y) defer(defs, INTERVALS, "rule-invalid", `the range of ${name} is empty`)
  return [x, y]
}

/**
 * Ranges checked one after another, of the captures of match `m`, as one step: the first that fails gives its
 * message; one whose capture took no part passes.
 */
const rangeChecks = (m: number, ranges: readonly Bounds[]): Step => {
  const at = Int32Array.from(ranges, (r) => r.at)
  const [nlo, nhi] = [Float64Array.from(ranges, (r) => Number(r.lo)), Float64Array.from(ranges, (r) => Number(r.hi))]
  return (env) => {
    const caps = env.caps[m]!
    const s = env.texts[m]!
    for (let k = 0; k < at.length; k++) {
      const start = caps[at[k]!]!
      if (start < 0) continue
      const end = caps[at[k]! + 1]!
      // Below 2^53 a capture's number is exact, and comparing it with the ends as doubles is too (rounding keeps
      // order); a capture of more than 15 digits that reads beyond is compared as a BigInt.
      const x = digitsValue(s, start, end)
      const out = x <= Number.MAX_SAFE_INTEGER ? x < nlo[k]! || x > nhi[k]! : outside(BigInt(s.slice(start, end)), ranges[k]!)
      if (out) return ranges[k]!.msg
    }
    return undefined
  }
}
const outside = (x: bigint, r: Bounds) => x < r.lo || x > r.hi

/** A match's checks as steps: ranges next to each other are one. */
const checkSteps = (m: number, checks: readonly Check[]): Step[] => {
  const steps: Step[] = []
  for (let i = 0; i < checks.length; ) {
    const first = checks[i]!
    if (typeof first === "function") {
      steps.push(first)
      i++
      continue
    }
    let j = i
    while (j < checks.length && typeof checks[j] !== "function") j++
    steps.push(rangeChecks(m, checks.slice(i, j) as Bounds[]))
    i = j
  }
  return steps
}

/** One use of a named pattern with captures or conditions: its own scope and slots, its conditions checked when it took part. */
const instance = (def: NamedPattern, ctx: Ctx, defs: Defs): Pat => run(instanceT(def, ctx, defs))

function* instanceT(def: NamedPattern, ctx: Ctx, defs: Defs): Task<Pat> {
  const marker = def.conds.length > 0 ? allocate(ctx, defs) : undefined
  const scope: Scope = new Map()
  const r = yield* sub(resolveT(def.ast, scope, { ...ctx, inRep: false }, defs))
  markAbsent(scope, r.always)
  if (marker === undefined) return r.pat
  // Checked when the pattern took part: its marker's start is set.
  const [m, at] = [ctx.match, 2 * marker]
  for (const step of conditions(def.conds, scope, defs, { fallback: ctx.isMsg, nodes: ctx.nodes })) {
    ctx.checks.push((env) => (env.caps[m]![at] !== -1 ? step(env) : undefined))
  }
  const p = cap(marker, r.pat)
  markers.add(p)
  const bound = def.ast.k === "cap" && !def.ast.group ? lengthBound(def.conds, def.ast.name) : undefined
  if (bound !== undefined) declaredMax.set(p, bound)
  return p
}

/** `n` from a condition `len(c) <= n`, written in exactly this form (length first, rules.md §9.2). */
const lengthBound = (conds: readonly Cond[], name: string): number | undefined => {
  const bounds = conds.flatMap(({ e }) =>
    e.k === "bin" && e.op === "<=" && !e.paren && e.a.k === "call" && !e.a.paren && e.a.name === "len" && e.a.args[0]?.k === "var" && !e.a.args[0].paren && e.a.args[0].name === name && e.b.k === "num" && !e.b.paren
      ? [Number(e.b.v)] : [])
  return bounds.length > 0 ? Math.min(...bounds) : undefined
}

const markAbsent = (scope: Scope, always: ReadonlySet<string>) => {
  for (const [name, v] of scope) if (v.k === "cap" && !always.has(name)) scope.set(name, { k: "cap", c: { ...v.c, absent: true } })
}

/**
 * The witness of ambiguity of each pattern checked, by identity: a named pattern without captures or conditions is
 * one pattern where it is defined and where it is used, checked once.
 */
const witnesses = new WeakMap<Pat, string | undefined>()
const witnessOf = (p: Pat, auto: Automaton): string | undefined => {
  if (!witnesses.has(p)) witnesses.set(p, ambiguity(auto))
  return witnesses.get(p)
}

/** The automaton of a pattern, or undefined when a size limit failed (reported as that). Ambiguity is reported after sizes. */
function compilePattern(p: Pat, slots: number, defs: Defs, nodeCount: number): Automaton | undefined {
  const limit = slots > 0 ? LIMITS.positionsWithCaptures : LIMITS.positions
  if (nodeCount > LIMIT_NODES) defer(defs, SIZE, "rule-too-large", `a pattern of more than ${LIMIT_NODES} nodes`)
  else if (positions(p) > limit) defer(defs, SIZE, "rule-too-large", `a pattern ${slots > 0 ? "with captures or conditions " : ""}of more than ${limit} positions`)
  else {
    // Each use adds its cost to the schema's before its automaton is built (rules.md §7.8), saturating.
    defs.cost.n = Math.min(defs.cost.n + loadCost(p, nodeCount), LIMIT_LOAD_COST + 1)
    if (defs.cost.n > LIMIT_LOAD_COST) defer(defs, SIZE, "rule-too-large", `the patterns of this schema cost more than ${LIMIT_LOAD_COST} to load (rules.md §7.8)`)
  }
  // The definition fails on a size, reported before an ambiguity: no automaton (the pattern may nest deeper than
  // its 128 levels, and the automaton is built recursively).
  if (defs.deferred.has(SIZE) || slots > LIMITS.captures) return undefined
  const auto = automaton(p, slots)
  const witness = witnessOf(p, auto)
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
    checkText(cond.msg, defs)
    const e = cond.e
    if (e.k === "is") {
      if (opts.matches === undefined) invalid("`is` stands only in a type's clause, not in a named pattern's where")
      return patternStep(e, cond.msg, scope, defs, opts.matches!.n++, opts.nodes, opts.bounds?.get(e.p.k === "cap" ? e.p.name : ""))
    }
    opts.nodes.n += sizeForm(e, [], defs.fns).c
    checkNames(e, (n) => scope.has(n), defs.fns)
    // Kinds, as written: every argument where it is written, also one whose parameter the body ignores (an absent
    // capture can't be one: only `has` and `??` take it); a function's body once, at its first call (§6.4).
    if (kindsOf(e, scope, defs.fns, defs.sigs, defs.used).k !== "bool") invalid(`"${cond.src}" is not a condition`)
    const msg = cond.msg ?? opts.fallback ?? FIXED.cond
    // Over the condition limit the definition fails at the size step: nothing is inlined, whose tree may be as
    // large as the limit it broke. Within it, the inlined expression gives the 64-bit intervals.
    if (opts.nodes.n > LIMITS.nodes) return () => msg
    const widest = newWidest()
    const x = inline(e, defs.fns, defs.used, (a) => void kindOf(a, scope, widest))
    kindOf(x, scope, widest)
    if (widest.overflow !== undefined) defer(defs, INTERVALS, "rule-invalid", widest.overflow)
    // The definition fails whatever follows: no evaluator, whose tree may be as deep or as large (shared parts
    // counted at each use) as the limits it broke. The step never runs.
    if (defs.deferred.size > 0 || opts.nodes.n > LIMITS.nodes) return () => msg
    const f = evaluator(x, scope, widest.v)
    // Names as written (§6.6), also an argument whose parameter the body ignores: not the inlined form.
    const floats = floatArgs(e, scope)
    if (floats.length === 0) return (env) => (f(env) ? undefined : msg)
    return (env) => {
      for (let i = 0; i < floats.length; i++) if (Number.isNaN(env.args[floats[i]!])) return msg
      return f(env) ? undefined : msg
    }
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
  const checks = checkSteps(m, ctx.checks)
  const test = (env: Env, s: string): string | undefined => {
    const caps = match(auto!, s)
    if (caps === undefined) return fail
    env.texts[m] = s
    env.caps[m] = caps
    for (let i = 0; i < checks.length; i++) {
      const why = checks[i]!(env)
      if (why !== undefined) return why
    }
    return undefined
  }
  return { pat: r.pat, auto, test }
}

/** `s is p`, one unit (rules.md §9.2): length first, the match, then the ranges and named patterns' conditions inside it, in post-order. */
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
/** What a name in a binder binds, by the argument's prelude type (rules.md §4.2, §6.1); other types can only be skipped or taken apart. */
const PRELUDE: Readonly<Record<string, ArgType>> = {
  String: { k: "text" }, Bytes: { k: "bytes" },
  Int8: intType(-128n, 127n), Int16: intType(-32768n, 32767n), Int32: intType(-(2n ** 31n), 2n ** 31n - 1n), Int64: intType(-(2n ** 63n), 2n ** 63n - 1n),
  UInt8: intType(0n, 255n), UInt16: intType(0n, 65535n), UInt32: intType(0n, 2n ** 32n - 1n),
  Int: { k: "cmp", num: "Int" }, UInt64: { k: "cmp", num: "UInt64" }, Decimal: { k: "cmp", num: "Decimal" },
  Float32: { k: "cmp", num: "Float32" }, Float64: { k: "cmp", num: "Float64" },
}

/** A binder fits its case (rules.md §4.2, the place step): one `sub` per argument, nested binders only on closed variants of one case of that tag. */
function checkBinder(b: Binder, args: readonly Arg[]): void {
  if (b.subs.length !== args.length) invalid(`${b.tag} has ${args.length} argument${args.length === 1 ? "" : "s"}, the binder ${b.subs.length}`)
  b.subs.forEach((s, i) => {
    if (typeof s === "string") return
    const arg = args[i]!
    const inner = arg.k === "named" ? arg.single() : undefined
    if (inner === undefined || inner.tag !== s.tag) {
      invalid(`${s.tag}(…) takes apart only a type defined directly as a closed variant with that one case; ${arg.k === "named" || arg.k === "prelude" ? arg.name : "this argument"} isn't`)
    }
    checkBinder(s, inner!.args)
  })
}

/** Binds the names of a binder: each to the path of its argument in the decoded value (`values[i]`, case by case). */
function bind(b: Binder, args: readonly Arg[], path: readonly number[], scope: Scope, paths: (readonly number[])[]): void {
  b.subs.forEach((s, i) => {
    const arg = args[i]!
    if (s === "_") return
    if (typeof s === "string") {
      const t = (arg.k === "prelude" ? PRELUDE[arg.name] : undefined) ?? invalid(`${s}: an argument of ${arg.k === "named" || arg.k === "prelude" ? `type ${arg.name}` : "this type"} can only be skipped (_) or taken apart`)
      if (scope.has(s)) invalid(`${s} is bound twice`)
      scope.set(s, { k: "arg", index: paths.length, t })
      paths.push([...path, i])
      return
    }
    bind(s, (arg as { single: () => SingleCase }).single().args, [...path, i], scope, paths)
  })
}

/** Reads the argument at `path` of a decoded value (`values[i]`, case by case). */
const reader = (path: readonly number[]): ((value: unknown) => unknown) => {
  type Case = { readonly values: readonly unknown[] }
  const [i, j] = path
  if (path.length === 1) return (v) => (v as Case).values[i!]
  if (path.length === 2) return (v) => ((v as Case).values[i!] as Case).values[j!]
  return (value) => path.reduce((v, k) => (v as Case).values[k], value)
}

/** A case clause: its binder's arguments read from the decoded value, then its conditions in source order. */
function caseClause(args: readonly Arg[], c: Extract<Clause, { k: "case" }>, defs: Defs): RuleCheck {
  const scope: Scope = new Map()
  const paths: (readonly number[])[] = []
  bind(c.binder, args, [], scope, paths)
  // `s is {c: …}`, not in parentheses, with a condition `len(c) <= n` anywhere in the clause: a length bound for that `is`.
  const bounds = new Map(c.conds.flatMap(({ e }) => {
    if (e.k !== "is" || e.p.k !== "cap" || e.p.group) return []
    const n = lengthBound(c.conds, e.p.name)
    return n === undefined ? [] : [[e.p.name, n] as const]
  }))
  const nodeCount = { n: 0 }
  checkNesting(Math.max(binderDepth(c.binder), ...c.conds.map((x) => exprDepth(x.e, defs))), defs)
  if (c.conds.filter((x) => x.e.k === "is").length > LIMIT_IS_PER_CLAUSE) {
    defer(defs, SIZE, "rule-too-large", `more than ${LIMIT_IS_PER_CLAUSE} 'is' conditions in one clause`)
  }
  const steps = conditions(c.conds, scope, defs, { fallback: undefined, nodes: nodeCount, matches: { n: 0 }, bounds })
  if (nodeCount.n > LIMITS.nodes) defer(defs, SIZE, "rule-too-large", `conditions of more than ${LIMITS.nodes} nodes after inlining`)
  const readers = paths.map(reader)
  // One env, reused: a check runs to its end before the next starts (none checks a rule inside another), and a
  // condition reads the match of an `is` only after it, which this check ran.
  const values = readers.map(() => undefined as unknown)
  const env: Env = { args: values, texts: steps.map(() => ""), caps: steps.map(() => NO_CAPS) }
  return (value) => {
    for (let i = 0; i < readers.length; i++) values[i] = readers[i]!(value)
    for (let i = 0; i < steps.length; i++) {
      const why = steps[i]!(env)
      if (why !== undefined) return why
    }
    return undefined
  }
}

/**
 * `where tag is PATTERN [otherwise "…"]` (rules.md §4.3), on any variant: the tag of a value without payload,
 * checked as an `is` checks a string without length first, its capture ranges and named patterns' conditions
 * included (their nodes count toward the clause's limit).
 */
function tagClause(name: string, clause: Extract<Clause, { k: "tag" }>, defs: Defs): (tag: string) => string | undefined {
  checkText(clause.msg, defs)
  checkNesting(astDepth(clause.p, defs), defs)
  const nodes = { n: 0 }
  const { auto, test } = matcher(clause.p, clause.msg, new Map(), defs, 0, nodes, undefined)
  if (nodes.n > LIMITS.nodes) defer(defs, SIZE, "rule-too-large", `conditions of more than ${LIMITS.nodes} nodes after inlining`)
  if (auto !== undefined && !tagOnly(auto)) defer(defs, PATTERNS, "rule-invalid", `the tag pattern of ${name} accepts texts that aren't tags ([A-Z][A-Za-z0-9_]*)`)
  // One env, reused (as a case clause's).
  const env: Env = { args: [], texts: [""], caps: [NO_CAPS] }
  return (tag) => test(env, tag)
}

/**
 * A decoded variant value's tag, and whether it has a payload: a `< >` tag decodes to its name and a closed
 * variant of tags without payload to its tag, an unknown value keeps the variant it was, a case has a payload
 * when the type's case takes arguments (a record case `T {}` too). A value of no case of the type (the batch
 * format's `TYPE(s)`, rules.md Appendix A) has one when it holds more than its tag.
 */
/** A decoded variant value's tag (see `tagOf`). */
const tagName = (value: unknown): string => {
  if (typeof value === "string") return value
  const v = value as { readonly _tag: string; readonly tag?: string }
  return v._tag === "@unknown" ? v.tag! : v._tag
}

function tagOf(value: unknown, cases: ReadonlyMap<string, readonly Arg[]>): { readonly tag: string; readonly payload: boolean } {
  if (typeof value === "string") return { tag: value, payload: false }
  const v = value as { readonly _tag: string; readonly tag?: string; readonly value?: { readonly args?: readonly unknown[] } }
  if (v._tag === "@unknown") return { tag: v.tag!, payload: (v.value?.args?.length ?? 0) > 0 }
  const args = cases.get(v._tag)
  return { tag: v._tag, payload: args !== undefined ? args.length > 0 : Object.keys(v).some((k) => k !== "_tag") }
}

/** The place step of a type with a rule (rules.md §8.2, step 1): the definition as a whole first, then its clauses in source order. */
function checkPlace(item: TypeItem, rule: Rule): void {
  const { name, cases } = item
  if (item.misplaced !== undefined) invalid(`${name}: a rule stands only on a variant written directly as the type's definition, without parameters; ${name} ${item.misplaced}`)
  if (rule.clauses.length === 0) invalid(`${name} has by "…" and no clause`)
  if (!rule.examples.some((x) => x.ok)) invalid(`${name}: a rule needs at least one ok example`)
  if (!rule.examples.some((x) => !x.ok)) invalid(`${name}: a rule needs at least one bad example`)
  const seen = new Set<string>()
  for (const c of rule.clauses) {
    const key = c.k === "tag" ? "" : c.binder.tag
    if (seen.has(key)) invalid(c.k === "tag" ? `${name} has two tag clauses` : `two clauses for ${name}(${key})`)
    seen.add(key)
    if (c.k === "tag") continue
    const args = cases.get(c.binder.tag) ?? invalid(`${name} has no case ${c.binder.tag} written in its variant`)
    checkBinder(c.binder, args)
  }
}

function defineType(item: TypeItem, defs: Defs): TypeDef {
  const { name, cases, rule } = item
  defs.current.name = name
  defs.stats.set(name, [])
  if (rule === undefined) return { cases, own: undefined, tag: undefined }
  checkPlace(item, rule)
  // A name the file doesn't define, reached by a ruled type's shape: only in the batch format (rules.md Appendix A).
  if (item.unresolved !== undefined) invalid(`${name}: its shape reaches ${item.unresolved}, which the file doesn't define`)
  checkText(rule.by, defs)
  if (rule.examples.filter((x) => x.ok).length > LIMIT_EXAMPLES || rule.examples.filter((x) => !x.ok).length > LIMIT_EXAMPLES) {
    defer(defs, SIZE, "rule-too-large", `${name}: more than ${LIMIT_EXAMPLES} examples of a kind`)
  }
  // The clauses in source order: each one's checks of a step before the next one's (rules.md §8.1).
  const byCase = new Map<string, RuleCheck>()
  let tag: ((tag: string) => string | undefined) | undefined
  let withPayload = FIXED.match
  for (const c of rule.clauses) {
    if (c.k === "case") byCase.set(c.binder.tag, caseClause(cases.get(c.binder.tag)!, c, defs))
    else [tag, withPayload] = [tagClause(name, c, defs), c.msg ?? FIXED.match]
  }
  // §9.1: the tag clause first (a value with a payload fails it), then the clause of the value's case.
  const tagged = tag
  const only = byCase.size === 1 ? [...byCase][0]! : undefined
  const own: RuleCheck = tagged === undefined
    ? only !== undefined
      ? (value) => (tagName(value) === only[0] ? only[1](value) : undefined)
      : (value) => byCase.get(tagName(value))?.(value)
    : (value) => {
      const t = tagOf(value, cases)
      return (t.payload ? withPayload : tagged(t.tag)) ?? byCase.get(t.tag)?.(value)
    }
  return { cases, own, tag }
}

// ── examples ─────────────────────────────────────────────────

/** Every example has the type's shape (rules.md §4.4); with `run` (tools and tests, §10), an `ok` passes the rules and a `bad` fails the type's own. */
function checkExamples(item: TypeItem, defs: Defs, runExamples: boolean): void {
  if (item.rule === undefined) return
  const rules: Rules = { types: defs.types, stats: defs.stats }
  for (const x of item.rule.examples) {
    const d = item.decodeExample(x.value)
    if ("error" in d) return defer(defs, EXAMPLES, "rule-invalid", `${item.name}: the example ${x.text} doesn't have the type's shape: ${d.error}`)
    // Run only on a definition that passed the earlier steps: its error comes first, and its checks may not be built.
    if (!runExamples || defs.deferred.size > 0) continue
    const why = checkValue(rules, item.name, d.value)
    if (x.ok && why !== undefined) throw new RuleError("rule-example", `${item.name}: ok ${x.text} is rejected: ${why}`)
    if (!x.ok && why === undefined) throw new RuleError("rule-example", `${item.name}: bad ${x.text} is accepted`)
  }
}

// ── definitions ──────────────────────────────────────────────

/**
 * A `chars` definition's runs, merged where it is defined (rules.md §9.6): each item is a set's runs, so a set
 * named by a later definition is used as it is, never merged again (`c_i = c_(i−1) | "x"`, `c_i = c_(i−1) | c_(i−1)`).
 */
function classRanges(item: Definition & { readonly k: "class" }, defs: Defs): readonly Range[] {
  const one = (x: ClassItem): readonly Range[] => {
    if (x.k === "char") return [[codePoint(x.s), codePoint(x.s)]]
    if (x.k === "range") return [charRange(x.lo, x.hi)]
    return CLASSES[x.name] ?? defs.classes.get(x.name) ?? invalid(`no character set ${x.name} defined before its use`)
  }
  const parts: (readonly Range[])[] = []
  let runs = 0
  for (const x of item.items) {
    const r = one(x)
    runs += r.length
    if (runs > LIMIT_CHARS_RUNS) throw new RuleError("rule-too-large", `chars ${item.name} expands to more than ${LIMIT_CHARS_RUNS} runs`)
    parts.push(r)
  }
  return unionRanges(parts)
}

function define(item: Item, defs: Defs, runExamples: boolean): void {
  defs.deferred.clear()
  // Character sets, patterns and functions share one namespace; types have their own.
  const taken = item.k === "type"
    ? defs.types.has(item.name)
    : defs.fns.has(item.name) || defs.patterns.has(item.name) || defs.classes.has(item.name) || item.name in CLASSES || item.name in BUILTINS || WORDS.has(item.name)
  if (taken) invalid(`${item.name} is defined twice`)
  switch (item.k) {
    case "class":
      defs.classes.set(item.name, classRanges(item, defs))
      break
    case "fn": {
      if (new Set(item.params).size !== item.params.length) invalid(`a parameter of ${item.name} is named twice`)
      checkNames(item.body, (n) => item.params.includes(n), defs.fns, new Set(item.params))
      if (item.params.length > LIMIT_FN_PARAMS) throw new RuleError("rule-too-large", `fn ${item.name} has more than ${LIMIT_FN_PARAMS} parameters`)
      const depth = depthForm(item.body, item.params, defs.fns, (p) => astDepth(p, defs))
      defs.fns.set(item.name, { params: item.params, body: item.body, size: sizeForm(item.body, item.params, defs.fns), depth })
      break
    }
    case "pattern": {
      // Checked once on its own, as if used alone (rules.md §7.6); a use with captures or conditions resolves it
      // again, with its own slots.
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
      defs.types.set(item.name, defineType(item, defs))
      checkExamples(item, defs, runExamples)
    }
  }
  const first = [...defs.deferred.entries()].sort(([a], [b]) => a - b)[0]
  if (first !== undefined) throw first[1]
}

export interface CompileOptions {
  /** Run the examples (tools and tests); a runtime compile only checks their shape (rules.md §10). */
  readonly runExamples?: boolean
  /**
   * The schema's load cost so far (rules.md §7.8), which this file's uses add to: one budget for every file a
   * compile loads. Without it, the file has a budget of its own.
   */
  readonly cost?: { n: number }
}

/**
 * The load checks of one schema file's rules (rules.md §8), its definitions given in source order: the first
 * error, a PlacedRuleError at the definition it is about. Then a checker per type.
 */
export function compileRules(items: readonly Item[], options: CompileOptions = {}): Rules {
  const defs: Defs = {
    fns: new Map(), patterns: new Map(), classes: new Map(), types: new Map(), used: new Set(), sigs: new Map(), stats: new Map(),
    current: { name: "" }, deferred: new Map(), cost: options.cost ?? { n: 0 },
  }
  const placed = (pos: number, f: () => void) => {
    try {
      f()
    } catch (e) {
      if (e instanceof RuleError && !(e instanceof PlacedRuleError)) throw new PlacedRuleError(e, pos)
      throw e
    }
  }
  for (const item of items) placed(item.pos, () => define(item, defs, options.runExamples ?? false))
  const unused = items.find((item) => item.k === "fn" && !defs.used.has(item.name))
  if (unused !== undefined) placed(unused.pos, () => invalid(`no definition calls the function ${unused.name}`))
  return { types: defs.types, stats: defs.stats }
}

/** Why a decoded value of `type` is rejected by its rule or a rule of its parts, parts first; or undefined. */
export function checkValue(rules: Rules, type: string, value: unknown): string | undefined {
  const def = rules.types.get(type)
  if (def === undefined) return undefined
  const v = value as { readonly _tag?: string; readonly values?: readonly unknown[] }
  const args = typeof v === "object" && v !== null && v._tag !== undefined ? def.cases.get(v._tag) : undefined
  for (const [i, a] of (args ?? []).entries()) {
    const why = a.k === "named" ? checkValue(rules, a.name, v.values?.[i]) : undefined
    if (why !== undefined) return why
  }
  return def.own?.(value)
}
