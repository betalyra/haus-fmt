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
import { quoteText } from "../chars.js"
import type { LoadCost } from "../load-cost.js"
import { run, sub, type Task } from "../task.js"
import type { Value } from "../value.js"
import { BUILTINS, codeOf, invalid, isFloat, kindOf, type Capture, type Code, type Fn, type Interval, type Kind, type Scope } from "./expr.js"
import { alternative, automaton, cap, charClass, chars, CLASSES, match, opt, rep, sequence, tagOnly, text, times, unionRanges, type Automaton, type Pat, type Range } from "./pattern.js"
import { codePoints, digitsValue, newEnv, Program, type Calls, type Env, type Eval } from "./program.js"
import { RuleError, WORDS, type Binder, type ClassItem, type Clause, type Cond, type Definition, type Expr, type PatAst, type Rule } from "./syntax.js"

export { RuleError }

/** The limits of rules.md §7.1 that are checked here. */
export const LIMITS = { tagOperations: 32, caseOperations: 96, steps: 64, digits: 18, text: 512 } as const

/** The steps of rules.md §8.2 whose errors wait for the earlier steps of the same definition (steps 1–2 fail at once). */
const SIZE = 3
const INTERVALS = 4
const PATTERNS = 5
const STEPS = 6
const EXAMPLES = 7

/** What a text (`by`, `otherwise`, `@deprecated`) may not hold (rules.md §4.1): controls (C0, DEL, C1), bidirectional controls, U+2028 and U+2029. */
const NOT_IN_TEXT = /[\u0000-\u001f\u007f-\u009f\u202a-\u202e\u2066-\u2069\u2028\u2029]/

/** What is wrong with a text that messages show whole (rules.md §4.1), or undefined: nothing to show, a character it may not hold, or its length. */
export const textProblem = (s: string): { readonly why: string; readonly long: boolean } | undefined => {
  if (/^ *$/.test(s)) return { why: "holds no character other than spaces", long: false }
  const bad = NOT_IN_TEXT.exec(s)
  if (bad !== null) return { why: `holds U+${bad[0].codePointAt(0)!.toString(16).toUpperCase().padStart(4, "0")}, a control character`, long: false }
  return s.length > LIMITS.text && codePoints(s) > LIMITS.text ? { why: `has more than ${LIMITS.text} characters`, long: true } : undefined
}

// ── what the caller gives ────────────────────────────────────

/**
 * An argument of a case, as a binder sees it (rules.md §4.2): a prelude type by its name (`String`, `Int8`, `Bool`),
 * an array or a map, a type name of the schema (which a nested binder takes apart when it is defined directly as a
 * closed variant with one case), any other type (only `_` skips it), or a name the file doesn't define (only in the
 * batch format, which resolves nothing: test-suite/rules/formats.md, Appendix A).
 */
export type Arg =
  | { readonly k: "prelude"; readonly name: string }
  | { readonly k: "collection" }
  | { readonly k: "named"; readonly name: string; readonly single: () => SingleCase | undefined }
  | { readonly k: "other" }
  | { readonly k: "undefined"; readonly name: string }

/** The one case of a closed variant defined directly as the type `id`, and its arguments. */
export interface SingleCase { readonly id: string; readonly tag: string; readonly args: readonly Arg[] }

/** A type of the file, as the caller resolved it. */
export interface TypeItem {
  readonly k: "type"
  readonly name: string
  /** Its id (core §13.3), different for each type of the schema. */
  readonly id: string
  /** The entries paid for its definition (core §14); not known in the batch format. */
  readonly entries?: number
  readonly pos: number
  /** Why a rule can't stand on the type (rules.md §2.2): not a variant written directly, parameters, a Stream; undefined where it can. */
  readonly misplaced: string | undefined
  /** The cases written in the variant itself (not copied by a spread), with their arguments. */
  readonly cases: ReadonlyMap<string, readonly Arg[]>
  /** The tags of the cases with a payload that a spread copied. */
  readonly copied?: ReadonlySet<string>
  readonly rule: Rule | undefined
  /**
   * A name the type's shape reaches, directly or through the types it names, that the file doesn't define (a
   * type, or a parameter the type doesn't have); only in the batch format, which resolves nothing (test-suite/rules/formats.md, Appendix A).
   */
  readonly unresolved?: string | undefined
  /** An example decoded by the type's shape, rules not applied (rules.md §4.4), or why it doesn't decode. */
  readonly decodeExample: (value: Value) => { readonly value: unknown } | { readonly error: string }
}

export type Item = TypeItem | Definition

/**
 * A type's rule, compiled: on the value its shape decoded, why it rejects it, or undefined. The steps it takes (core
 * §15, "The cost of decoding") are added to `meter`: the operations of the clause, and those for each character of
 * the texts that it reads.
 */
export type RuleCheck = (value: unknown, meter?: { steps: number }) => string | undefined

/** A type of the compiled file: its cases, its own rule (undefined without one) and its tag clause on a tag without payload. */
export interface TypeDef {
  readonly cases: ReadonlyMap<string, readonly Arg[]>
  readonly own: RuleCheck | undefined
  readonly tag: TagCheck | undefined
}
type TagCheck = (tag: string, meter?: { steps: number }) => string | undefined

/** A use of a pattern (rules.md §7.3), for the compile report: `of` is a type's id or the name of a named pattern. */
export interface Use {
  readonly of: { readonly type: string } | { readonly pattern: string }
  readonly nodes: number
  readonly positions: number
  readonly runs: number
  readonly width: number
}
/** An argument that a case clause reads (rules.md §7.5): the steps of the clause itself for each of its characters. */
interface Read {
  readonly tag: string
  /** Its place in the value: the argument of the case, then that of the case inside, and so on. */
  readonly path: readonly number[]
  /** The types that the binder takes apart on the way. */
  readonly through: readonly string[]
  readonly steps: number
}
/** What a type's rule costs a value (rules.md §7.4, §7.5). */
export interface RuleCost { readonly operations: number; readonly reads: readonly Read[]; readonly tagSteps: number | undefined }
export interface Rules {
  readonly types: ReadonlyMap<string, TypeDef>
  readonly uses: readonly Use[]
  /** By type id: the types with a rule. */
  readonly costs: ReadonlyMap<string, RuleCost>
}

/** A load check's error with the place of the definition it is about. */
export class PlacedRuleError extends RuleError {
  constructor(error: RuleError, readonly pos: number) {
    super(error.code, error.message)
  }
}

// ── the state of one file's compile ──────────────────────────

/** What a use of a pattern counts (rules.md §7.3). */
interface Size { readonly nodes: number; readonly positions: number; readonly runs: number }
/** A condition of a named pattern, checked where it is written; each use compiles it for its own captures. */
interface PatternCondition { readonly code: Code; readonly msg: string | undefined }
interface NamedPattern {
  readonly ast: PatAst
  readonly size: Size
  readonly conditions: readonly PatternCondition[]
  /** Without captures and conditions: the pattern itself. */
  readonly plain: Pat | undefined
  /** For the uses that only name it; not that of one position, which can be as large as its set and is made at once. */
  readonly auto: Automaton | undefined
  /** The entries of its conditions and ranges, those of the patterns it uses included, which each use pays (rules.md §7.2). */
  readonly entries: number
  /** The bound that a condition `len(c) <= n` puts on it (rules.md §9.2). */
  readonly bound: number
}
/** An integer capture's range, worked out where it is written. */
interface CaptureRange { readonly ends: Interval }

interface Defs {
  readonly fns: Map<string, Fn>
  readonly patterns: Map<string, NamedPattern>
  readonly classes: Map<string, readonly Range[]>
  readonly types: Map<string, TypeDef>
  /** Functions some definition calls, directly or through another: a function none calls is an error. */
  readonly used: Set<Fn>
  readonly ranges: Map<PatAst, CaptureRange>
  readonly uses: Use[]
  readonly costs: Map<string, RuleCost>
  /** The current definition's errors of the later steps, the first of each step. */
  readonly deferred: Map<number, RuleError>
  readonly cost: LoadCost
  /** The entries paid for conditions and ranges. */
  paid: number
}

/** Records an error of a later step; the definition's earliest step wins when it ends. */
const defer = (defs: Defs, step: number, code: "rule-invalid" | "rule-too-large", msg: string): void => {
  if (!defs.deferred.has(step)) defs.deferred.set(step, new RuleError(code, msg))
}
const pay = (defs: Defs, entries: number, pairs = 0): void => {
  if (!defs.cost.pay(entries, pairs)) throw new RuleError("schema-too-large", defs.cost.over())
}
const payConditions = (defs: Defs, entries: number): void => {
  defs.paid += entries
  pay(defs, entries)
}

/** Checks a text of the rule, where it is written (rules.md §4.1): its characters at once, its length at the size step. */
const checkText = (s: string | undefined, defs: Defs): void => {
  const problem = s === undefined ? undefined : textProblem(s)
  if (problem === undefined) return
  const why = `a text of a rule (by, otherwise) ${problem.why}`
  if (problem.long) defer(defs, SIZE, "rule-too-large", why)
  else invalid(why)
}

const FIXED = { match: "does not match", range: "a capture is out of its range", cond: "a condition does not hold" }

// ── patterns ─────────────────────────────────────────────────

const codePoint = (s: string): number => (codePoints(s) === 1 ? s.codePointAt(0)! : invalid(`one character, not "${quoteText(s)}"`))
const kindOfChar = (c: number) => (c >= 0x30 && c <= 0x39 ? 1 : c >= 0x41 && c <= 0x5a ? 2 : c >= 0x61 && c <= 0x7a ? 3 : c > 0x7f ? 4 : 0)
const charRange = (lo: string, hi: string): Range => {
  const [a, b] = [codePoint(lo), codePoint(hi)]
  if (kindOfChar(a) === 0 || kindOfChar(a) !== kindOfChar(b) || a > b) invalid(`"${quoteText(lo)}".."${quoteText(hi)}" is not a range of one kind`)
  return [a, b]
}

/** What a pattern counts (rules.md §7.3), found without expanding it: a named pattern counts as its body. */
function sizeOf(ast: PatAst, defs: Defs): Size {
  switch (ast.k) {
    case "str": {
      const n = codePoints(ast.text)
      return { nodes: 1 + n, positions: n, runs: n }
    }
    case "range": return { nodes: 1, positions: 1, runs: 1 }
    case "ref": return defs.patterns.get(ast.name)?.size ?? { nodes: 1, positions: 1, runs: (CLASSES[ast.name] ?? defs.classes.get(ast.name))?.length ?? 1 }
    case "seq": case "alt": {
      const sum = { nodes: 1, positions: 0, runs: 0 }
      for (const item of ast.items) {
        const s = sizeOf(item, defs)
        sum.nodes += s.nodes
        sum.positions += s.positions
        sum.runs += s.runs
      }
      return sum
    }
    case "opt": case "cap": {
      const s = sizeOf(ast.p, defs)
      return { ...s, nodes: 1 + s.nodes }
    }
    case "rep": {
      if (ast.reversed) invalid("a count p*n..m has its larger end first")
      const s = sizeOf(ast.p, defs)
      const copies = Math.max(1, ast.max ?? ast.min + 1) // `p*0` counts like `p*1`
      const own = ast.star ? 1 : ast.max === undefined ? 2 : 1 + Math.max(0, ast.max - ast.min)
      return { nodes: own + times(s.nodes, copies), positions: times(s.positions, copies), runs: times(s.runs, copies) }
    }
  }
}

type Step = (env: Env) => string | undefined

/** What a match checks after it, in post-order: a capture's range, or a condition of a named pattern that took part. */
type Check =
  | { readonly k: "range"; readonly at: number; readonly ends: Interval; readonly msg: string }
  | { readonly k: "condition"; readonly at: number; readonly root: number; readonly msg: string }

/** One use of a pattern being resolved: what its captures, ranges and named patterns add to the clause's program. */
interface Match {
  /** Its number among the clause's `is`, and the argument it reads. */
  readonly index: number
  readonly argument: number
  readonly program: Program
  slots: number
  readonly checks: Check[]
  /** The `is` condition's message: for a failed range and a named pattern's condition without its own. */
  readonly msg: string | undefined
}
/** Where a part of a pattern stands: inside a repetition; inside an option or alternative; in a named pattern whose use is paid. */
interface Place { readonly repeated: boolean; readonly absent: boolean; readonly paid: boolean }
const TOP: Place = { repeated: false, absent: false, paid: false }

/**
 * A pattern's syntax as a `Pat`, its captures bound in `scope` with slots of their own, their checks added to the
 * match in post-order. A task, since named patterns use each other in chains of any length (rules.md §7.6).
 */
function* resolve(ast: PatAst, scope: Scope, m: Match, place: Place, defs: Defs): Task<Pat> {
  defs.cost.step(1)
  const literal = (s: string): Pat => {
    defs.cost.step(s.length)
    return text(s)
  }
  switch (ast.k) {
    case "str": return literal(ast.text)
    case "range": return chars(charRange(ast.lo, ast.hi))
    case "seq": case "alt": {
      const inside = ast.k === "alt" ? { ...place, absent: true } : place
      const items: Pat[] = []
      for (const p of ast.items) items.push(p.k === "str" ? literal(p.text) : yield* sub(resolve(p, scope, m, inside, defs)))
      return ast.k === "seq" ? sequence(items) : alternative(items)
    }
    case "opt": return opt(yield* sub(resolve(ast.p, scope, m, { ...place, absent: true }, defs)))
    case "rep":
      return rep(yield* sub(resolve(ast.p, scope, m, { ...place, repeated: true }, defs)), ast.min, ast.max)
    case "ref": {
      const set = CLASSES[ast.name] ?? defs.classes.get(ast.name)
      if (set !== undefined) return charClass(set)
      const def = defs.patterns.get(ast.name) ?? invalid(`pattern ${quoteText(ast.name)} is not defined before its use`)
      if (def.plain !== undefined) return def.plain
      if (place.repeated) invalid(`pattern ${quoteText(ast.name)} has captures or conditions and stands inside a repetition`)
      if (!place.paid) payConditions(defs, def.entries)
      const inner: Scope = new Map()
      const body = yield* sub(resolve(def.ast, inner, m, { ...TOP, paid: true }, defs))
      return conditioned(body, def.conditions, def.bound, inner, m)
    }
    case "cap": {
      if (place.repeated) invalid(`capture ${quoteText(ast.name)} stands inside a repetition`)
      if (scope.has(ast.name)) invalid(`${quoteText(ast.name)} is bound twice`)
      const p = yield* sub(resolve(ast.p, scope, m, place, defs))
      const range = ast.range === undefined ? undefined : captureRange(ast.name, ast, ast.range, p, defs)
      const slot = m.slots++
      m.program.operations++
      const c: Capture = { slot, match: m.index, argument: m.argument, range, absent: place.absent }
      if (scope.has(ast.name)) invalid(`${quoteText(ast.name)} is bound twice`)
      scope.set(ast.name, { k: "cap", c })
      if (range !== undefined) {
        m.program.operations++
        m.checks.push({ k: "range", at: 2 * slot, ends: range, msg: m.msg ?? FIXED.range })
      }
      return cap(slot, p)
    }
  }
}

/** One use of a named pattern: its conditions on its own captures, checked when it took part, which a capture of the whole marks. */
function conditioned(body: Pat, conditions: readonly PatternCondition[], bound: number, scope: Scope, m: Match): Pat {
  if (conditions.length === 0) return body
  const slot = m.slots++
  m.program.operations++
  const calls: Calls = new Map()
  for (const { code, msg } of conditions) {
    const root = m.program.compile(code, scope, calls, () => {})
    m.program.need(root)
    m.checks.push({ k: "condition", at: 2 * slot, root, msg: msg ?? m.msg ?? FIXED.cond })
  }
  return cap(slot, body, bound)
}

/**
 * `{name: p in a..b}` (rules.md §5.4): p reads only digits and not the empty text, at most 18 of them (size); the
 * ends are constant integers, worked out once, where they are written, after their entries are paid.
 */
function captureRange(name: string, at: PatAst, ends: readonly [Expr, Expr], p: Pat, defs: Defs): Interval {
  const known = defs.ranges.get(at)
  if (known !== undefined) return known.ends
  if (!p.of.digits) invalid(`the integer capture ${quoteText(name)} accepts more than digits`)
  if (p.of.min < 1) invalid(`the integer capture ${quoteText(name)} can be empty`)
  if (p.of.max > LIMITS.digits) defer(defs, SIZE, "rule-too-large", `the integer capture ${quoteText(name)} has more than ${LIMITS.digits} digits`)
  const tooWide = (why: string) => defer(defs, INTERVALS, "rule-invalid", why)
  const [lo, hi] = ends.map((end): bigint => {
    const code = codeOf(end, defs.fns, () => false)
    if (kindOf(code, new Map(), defs.used, tooWide, defs.cost) !== "int") invalid("a range's ends are constant integers")
    payConditions(defs, code.nodes)
    const program = new Program(tooWide, defs.cost)
    const root = program.compile(code, new Map(), new Map(), (nodes) => payConditions(defs, nodes))
    return defs.deferred.has(INTERVALS) ? 0n : (program.constant(root) as bigint)
  }) as [bigint, bigint]
  if (lo > hi) defer(defs, INTERVALS, "rule-invalid", `the range of ${quoteText(name)} is empty`)
  const range: Interval = [lo, hi]
  defs.ranges.set(at, { ends: range })
  return range
}

/** The bounds `len(c) <= n` among conditions, by capture (length first, rules.md §9.2): the smallest for each, written in exactly this form. */
const lengthBounds = (conds: readonly Cond[]): ReadonlyMap<string, number> => {
  const bounds = new Map<string, number>()
  for (const { e } of conds) {
    if (e.k !== "bin" || e.op !== "<=" || e.paren || e.a.k !== "call" || e.a.paren || e.a.name !== "len" || e.b.k !== "lit" || e.b.paren) continue
    const [x] = e.a.args
    if (x?.k !== "var" || x.paren || e.b.v.k !== "num" || e.b.v.whole === undefined || e.b.v.whole < 0n) continue
    bounds.set(x.name, Math.min(bounds.get(x.name) ?? Infinity, Number(e.b.v.whole)))
  }
  return bounds
}

/** The most captures a match keeps offsets for: a clause that uses a pattern with more has too many operations. */
const MAX_SLOTS = LIMITS.caseOperations

/**
 * Pays a use of a pattern, before anything of it is expanded, and gives its pattern and automaton, checked for
 * ambiguity (reported after sizes): that of the named pattern, if it only names one.
 */
function usePattern(ast: PatAst, scope: Scope, m: Match, of: Use["of"], defs: Defs, finish: (body: Pat) => Pat = (p) => p): { readonly pat: Pat; readonly auto: Automaton; readonly size: Size } {
  const size = sizeOf(ast, defs)
  pay(defs, size.nodes, times(size.positions, size.positions + size.runs))
  const pat = finish(run(resolve(ast, scope, m, TOP, defs)))
  const named = ast.k === "ref" ? defs.patterns.get(ast.name) : undefined
  const auto = named?.auto ?? automaton(pat, m.slots <= MAX_SLOTS ? m.slots : 0, defs.cost)
  if (auto.witness !== undefined) defer(defs, PATTERNS, "rule-invalid", `the pattern is ambiguous: ${quoteWitness(auto.witness)} has two readings`)
  defs.uses.push({ of, ...size, width: auto.width })
  return { pat, auto, size }
}
const quoteWitness = (s: string): string => `"${quoteText(s, 200)}"`

/** An `is` or a tag clause compiled: its test of a text once the clause's evaluators are there. */
interface Matcher {
  readonly pat: Pat
  readonly auto: Automaton
  /** The match, then the ranges and named patterns' conditions inside it, in post-order (§9.2 steps 2–3). */
  readonly test: (evaluators: Evaluators) => (env: Env, s: string) => string | undefined
}
/** Evaluators of the clause's conditions, and those that hold whenever a later step of the clause runs. */
interface Evaluators { readonly of: (root: number) => Eval | boolean; readonly passed: Set<number> }

/** The pattern of an `is` or a tag clause: its captures bound in `scope`, each once; its match kept as match `index` of the env. */
function matcher(ast: PatAst, msg: string | undefined, scope: Scope, program: Program, index: number, argument: number, type: string, defs: Defs): Matcher {
  const local: Scope = new Map()
  const m: Match = { index, argument, program, slots: 0, checks: [], msg }
  program.operations++
  const { pat, auto } = usePattern(ast, local, m, { type }, defs)
  for (const [n, x] of local) {
    if (scope.has(n)) invalid(`${quoteText(n)} is bound twice`)
    scope.set(n, x)
  }
  program.step(argument, 2 * auto.width)
  return {
    pat, auto,
    test: (evaluators) => {
      defs.cost.step(m.checks.length)
      // A condition written twice in one named pattern is checked once: the first gives the message.
      const seen = new Set<string>()
      const checks = m.checks.filter((c) => c.k === "range" || (!seen.has(`${c.at} ${c.root}`) && seen.add(`${c.at} ${c.root}`)))
      return matchAndCheck(auto, index, checkSteps(checks, index, evaluators), msg ?? FIXED.match)
    },
  }
}

const matchAndCheck = (auto: Automaton, index: number, checks: readonly Step[], fail: string) => {
  const caps = new Int32Array(auto.offsets)
  return (env: Env, s: string): string | undefined => {
    if (match(auto, s, caps) === undefined) return fail
    env.texts[index] = s
    env.caps[index] = caps
    for (let i = 0; i < checks.length; i++) {
      const why = checks[i]!(env)
      if (why !== undefined) return why
    }
    return undefined
  }
}

/** The checks of match `index` as steps: ranges next to each other are one; a condition that always holds is none. */
function checkSteps(checks: readonly Check[], index: number, evaluators: Evaluators): readonly Step[] {
  const steps: Step[] = []
  let ranges: Extract<Check, { readonly k: "range" }>[] = []
  const flush = () => {
    if (ranges.length > 0) steps.push(rangeStep(ranges, index))
    ranges = []
  }
  for (const c of checks) {
    if (c.k === "range") {
      ranges.push(c)
      continue
    }
    const holds = evaluators.of(c.root)
    if (holds === true || evaluators.passed.has(c.root)) continue
    flush()
    steps.push(conditionStep(holds, index, c.at, c.msg))
  }
  flush()
  return steps
}

/** A named pattern's condition, when the pattern took part (its mark is at `at`). */
const conditionStep = (holds: Eval | false, index: number, at: number, msg: string): Step =>
  (env) => (env.caps[index]![at] !== -1 && (holds === false || !holds(env)) ? msg : undefined)

/** Capture ranges, one after another: the first that fails gives its message; a capture that took no part passes. */
function rangeStep(ranges: readonly Extract<Check, { readonly k: "range" }>[], index: number): Step {
  const at = Int32Array.from(ranges, (r) => r.at)
  const [lo, hi] = [Float64Array.from(ranges, (r) => Number(r.ends[0])), Float64Array.from(ranges, (r) => Number(r.ends[1]))]
  return (env) => {
    const caps = env.caps[index]!
    const s = env.texts[index]!
    for (let k = 0; k < at.length; k++) {
      const start = caps[at[k]!]!
      if (start < 0) continue
      const end = caps[at[k]! + 1]!
      // Below 2^53 a capture's number is exact, and comparing it with the ends as doubles is too (rounding keeps
      // order); a capture of more than 15 digits that reads beyond is compared as a BigInt.
      const x = digitsValue(s, start, end)
      if (x <= Number.MAX_SAFE_INTEGER ? x < lo[k]! || x > hi[k]! : outside(BigInt(s.slice(start, end)), ranges[k]!.ends)) return ranges[k]!.msg
    }
    return undefined
  }
}
const outside = (x: bigint, [lo, hi]: Interval) => x < lo || x > hi

// ── types ────────────────────────────────────────────────────

const int = (lo: bigint, hi: bigint) => ({ kind: "int", range: [lo, hi] }) as const
const other = (kind: Kind) => ({ kind, range: undefined })
/** What a name in a binder binds, by the argument's prelude type (rules.md §4.2, §6.1); other types can only be skipped or taken apart. */
const PRELUDE: Readonly<Record<string, { readonly kind: Kind; readonly range: Interval | undefined }>> = {
  String: other("text"), Bytes: other("bytes"),
  Int8: int(-128n, 127n), Int16: int(-32768n, 32767n), Int32: int(-(2n ** 31n), 2n ** 31n - 1n), Int64: int(-(2n ** 63n), 2n ** 63n - 1n),
  UInt8: int(0n, 255n), UInt16: int(0n, 65535n), UInt32: int(0n, 2n ** 32n - 1n),
  Int: other("Int"), UInt64: other("UInt64"), Decimal: other("Decimal"), Float32: other("Float32"), Float64: other("Float64"),
}

/** A binder fits its case (rules.md §4.2, the place step): one `sub` per argument, nested binders only on closed variants of one case of that tag. */
function checkBinder(b: Binder, args: readonly Arg[]): void {
  if (b.subs.length !== args.length) invalid(`${quoteText(b.tag)} has ${args.length} argument${args.length === 1 ? "" : "s"}, the binder ${b.subs.length}`)
  b.subs.forEach((s, i) => {
    if (typeof s === "string") return
    const arg = args[i]!
    const inner = arg.k === "named" ? arg.single() : undefined
    if (inner?.tag === s.tag) return checkBinder(s, inner.args)
    invalid(`${quoteText(s.tag)}(…) takes apart only a type defined directly as a closed variant with that one case; ${nameOf(arg)} isn't`)
  })
}
const nameOf = (arg: Arg): string => (arg.k === "named" || arg.k === "prelude" ? quoteText(arg.name) : "this argument")

/** Where a clause's binder finds a value: argument `i` of the value `from` (0 is the clause's own, then those of nested binders). */
interface Source { readonly from: number; readonly i: number }
/** The names a binder binds, and the values of its nested binders. */
interface Bound {
  readonly args: (Source & { readonly path: readonly number[]; readonly through: readonly string[] })[]
  readonly values: Source[]
}
function bind(b: Binder, args: readonly Arg[], from: number, path: readonly number[], through: readonly string[], scope: Scope, bound: Bound): void {
  b.subs.forEach((s, i) => {
    const arg = args[i]!
    if (s === "_") return
    if (typeof s !== "string") {
      const inner = (arg as { readonly single: () => SingleCase }).single()
      return bind(s, inner.args, bound.values.push({ from, i }), [...path, i], [...through, inner.id], scope, bound)
    }
    const t = arg.k === "collection" ? other("collection") : (arg.k === "prelude" ? PRELUDE[arg.name] : undefined)
    if (t === undefined) return invalid(`${quoteText(s)}: ${arg.k === "named" || arg.k === "prelude" ? `an argument of type ${quoteText(arg.name)}` : "an argument of this type"} can only be skipped (_) or taken apart`)
    if (scope.has(s)) invalid(`${quoteText(s)} is bound twice`)
    scope.set(s, { k: "arg", a: { index: bound.args.length, ...t } })
    bound.args.push({ from, i, path: [...path, i], through })
  })
}

/** Reads what a clause needs of a decoded value (`values[i]`, case by case) into `args`: a nested binder's value once, a name nothing reads never. */
function reader(bound: Bound, needed: ReadonlySet<number>, args: unknown[]): (value: unknown) => void {
  const values = new Set<number>()
  for (const index of needed) for (let v = bound.args[index]!.from; v > 0 && !values.has(v); v = bound.values[v - 1]!.from) values.add(v)
  const steps = [
    ...[...values].sort((a, b) => a - b).map((v) => ({ ...bound.values[v - 1]!, value: true, to: v })),
    ...[...needed].map((index) => ({ from: bound.args[index]!.from, i: bound.args[index]!.i, value: false, to: index })),
  ]
  type Case = { readonly values: readonly unknown[] }
  const held: unknown[] = [undefined]
  return (value) => {
    held[0] = value
    for (let k = 0; k < steps.length; k++) {
      const { from, i, value: inner, to } = steps[k]!
      const v = (held[from] as Case).values[i]
      if (inner) held[to] = v
      else args[to] = v
    }
  }
}

/** A clause compiled: its check, and what it costs. */
interface Checked<T> { readonly check: T; readonly program: Program }

/** A case clause: its binder's arguments read from the decoded value, then its conditions in source order. */
function caseClause(id: string, args: readonly Arg[], c: Extract<Clause, { k: "case" }>, defs: Defs): Checked<RuleCheck> & { readonly reads: readonly Read[] } {
  const scope: Scope = new Map()
  const bound: Bound = { args: [], values: [] }
  bind(c.binder, args, 0, [], [], scope, bound)
  const tooWide = (why: string) => defer(defs, INTERVALS, "rule-invalid", why)
  const program = new Program(tooWide, defs.cost)
  program.operations = bound.values.length
  const bounds = lengthBounds(c.conds)
  const calls: Calls = new Map()
  const needed = new Set<number>()
  let matches = 0
  // Each condition as a step, made once the program is whole: which operations several take is known then.
  const steps = c.conds.map(({ e, msg, src }): ((evaluators: Evaluators) => readonly Step[]) => {
    checkText(msg, defs)
    if (e.k === "is") {
      const v = scope.get(e.name) ?? invalid(`${quoteText(e.name)} is not defined here`)
      if (v.k !== "arg" || v.a.kind !== "text") return invalid(`is stands only on a bound String argument, not on ${quoteText(e.name)}`)
      const { index } = v.a
      needed.add(index)
      payConditions(defs, 1)
      const { pat, test } = matcher(e.p, msg, scope, program, matches++, index, id, defs)
      const limit = Math.min(pat.of.bound, e.p.k === "cap" && !e.p.group ? bounds.get(e.p.name) ?? Infinity : Infinity)
      return (evaluators) => [isStep(index, limit, test(evaluators))]
    }
    const code = codeOf(e, defs.fns, (n) => scope.has(n))
    if (kindOf(code, scope, defs.used, tooWide, defs.cost) !== "bool") invalid(`"${quoteText(src)}" is not a condition`)
    payConditions(defs, code.nodes)
    const root = program.compile(code, scope, calls, (nodes) => payConditions(defs, nodes))
    program.need(root)
    const floats = floatNames(code, scope, defs.cost)
    for (const index of floats) needed.add(index)
    program.operations += floats.length
    const why = msg ?? FIXED.cond
    return (evaluators) => {
      const holds = evaluators.of(root)
      const passed = evaluators.passed.has(root)
      evaluators.passed.add(root)
      const nan = floats.map((index) => nanStep(index, why))
      return holds === true || passed ? nan : [...nan, holdsStep(holds, why)]
    }
  })
  limitOperations(program, LIMITS.caseOperations, `the clause of ${quoteText(c.binder.tag)}`, defs)
  const reads = bound.args.map(({ path, through }, index): Read => ({ tag: c.binder.tag, path, through, steps: program.steps.get(index) ?? 0 })).filter((r) => r.steps > 0)
  for (const r of reads) if (r.steps > LIMITS.steps) defer(defs, STEPS, "rule-too-large", tooManySteps(`the clause of ${quoteText(r.tag)} takes`, r.steps, "an argument"))
  if (defs.deferred.size > 0) return { check: () => undefined, program, reads }
  const evaluators: Evaluators = { of: program.evaluators(), passed: new Set() }
  const ready = steps.flatMap((step) => step(evaluators))
  for (const index of program.read()) needed.add(index)
  const values: unknown[] = bound.args.map(() => undefined)
  const check = checkInOrder(ready, newEnv(values, matches), reader(bound, needed, values), program.operations, [...program.steps])
  if (args.length > 0) return { check, program, reads }
  // The conditions of a case without payload read nothing of a value (rules.md §7.4).
  const why = check(undefined)
  return { check: () => why, program, reads }
}

const HIGH_SURROGATE = /[\ud800-\udbff]/
/**
 * A clause's check. Its env is reused: a check runs to its end before the next starts (none checks a rule inside
 * another), and a condition reads the match of an `is` only after it, which this check ran.
 */
const checkInOrder = (steps: readonly Step[], env: Env, read: (value: unknown) => void, operations: number, characters: readonly (readonly [number, number])[]): RuleCheck => (value, meter) => {
  read(value)
  env.run++
  if (meter !== undefined) {
    meter.steps += operations
    for (let i = 0; i < characters.length; i++) {
      const [index, count] = characters[i]!
      const text = env.args[index]
      // A number that is no text here is short, or compared in time far below a step for each of its digits.
      if (typeof text === "string") meter.steps += count * (HIGH_SURROGATE.test(text) ? codePoints(text) : text.length)
    }
  }
  for (let i = 0; i < steps.length; i++) {
    const why = steps[i]!(env)
    if (why !== undefined) return why
  }
  return undefined
}

// The steps of a clause, made here so that each holds what it needs and not all of the clause's compile.
const isStep = (index: number, limit: number, matching: (env: Env, s: string) => string | undefined): Step => {
  const tooLong = `longer than ${limit} characters`
  return (env) => {
    const s = env.args[index] as string
    // A code point is one or two UTF-16 units: past twice the limit, no need to count.
    return s.length > limit && (s.length > 2 * limit || codePoints(s) > limit) ? tooLong : matching(env, s)
  }
}
const nanStep = (index: number, why: string): Step => (env) => (Number.isNaN(env.args[index]) ? why : undefined)
const holdsStep = (holds: Eval | false, why: string): Step => (holds === false ? () => why : (env) => (holds(env) ? undefined : why))

const limitOperations = (program: Program, most: number, clause: string, defs: Defs): void => {
  if (program.operations > most) defer(defs, SIZE, "rule-too-large", `${clause} takes ${program.operations} operations for one value, at most ${most} (rules.md §7.4)`)
}
const tooManySteps = (takes: string, steps: number, of: string): string => `${takes} ${steps} steps for each character of ${of}, at most ${LIMITS.steps} (rules.md §7.5)`

/** The float arguments a condition names (rules.md §6.6): a NaN among them rejects the value, whatever the condition says. */
const floatNames = (code: Code, scope: Scope, cost: LoadCost): readonly number[] => {
  cost.step(code.nodes)
  const found = new Set<number>()
  for (const i of code.list) {
    const v = i.o === "name" ? scope.get(i.name) : undefined
    if (v?.k === "arg" && isFloat(v.a.kind)) found.add(v.a.index)
  }
  return [...found]
}

/**
 * `where tag is PATTERN [otherwise "…"]` (rules.md §4.3), on any variant: the tag of a value without payload,
 * checked as an `is` checks a string without length first.
 */
function tagClause(name: string, id: string, clause: Extract<Clause, { k: "tag" }>, defs: Defs): Checked<TagCheck> {
  checkText(clause.msg, defs)
  const program = new Program((why) => defer(defs, INTERVALS, "rule-invalid", why), defs.cost)
  const { auto, test } = matcher(clause.p, clause.msg, new Map(), program, 0, 0, id, defs)
  limitOperations(program, LIMITS.tagOperations, `the tag clause of ${quoteText(name)}`, defs)
  if (auto.witness === undefined && !tagOnly(auto)) defer(defs, PATTERNS, "rule-invalid", `the tag pattern of ${quoteText(name)} accepts texts that aren't tags ([A-Z][A-Za-z0-9_]*)`)
  const characters = program.steps.get(0) ?? 0
  if (characters > LIMITS.steps) defer(defs, STEPS, "rule-too-large", tooManySteps(`the tag clause of ${quoteText(name)} takes`, characters, "the tag"))
  if (defs.deferred.size > 0) return { check: () => undefined, program }
  const matching = test({ of: program.evaluators(), passed: new Set() })
  const env = newEnv([], 1)
  return { program, check: checkTag(matching, env, program.operations, program.steps.get(0)!) }
}

const checkTag = (matching: (env: Env, s: string) => string | undefined, env: Env, operations: number, characters: number): TagCheck => (tag, meter) => {
  env.run++
  if (meter !== undefined) meter.steps += operations + characters * tag.length
  return matching(env, tag)
}

/**
 * A decoded variant value's tag: a `< >` tag decodes to its name and a closed variant of tags without payload to
 * its tag, an unknown value keeps the variant it was.
 */
const tagName = (value: unknown): string => {
  if (typeof value === "string") return value
  const v = value as { readonly _tag: string; readonly tag?: string }
  return v._tag === "@unknown" ? v.tag! : v._tag
}

/**
 * Whether a decoded variant value has a payload: a case has one when the type's case takes arguments (a record case
 * `T {}` too). A value of no case of the type (the batch format's `TYPE(s)`, test-suite/rules/formats.md, Appendix A) has one when it
 * holds more than its tag.
 */
function hasPayload(value: unknown, { cases, copied }: Pick<TypeItem, "cases" | "copied">): boolean {
  if (typeof value === "string") return false
  const v = value as { readonly _tag: string; readonly value?: { readonly args?: readonly unknown[] } }
  if (v._tag === "@unknown") return (v.value?.args?.length ?? 0) > 0
  return copied?.has(v._tag) === true || (cases.get(v._tag)?.length ?? Object.keys(v).length - 1) > 0
}

/** Why a rule can't stand on a record, an array, another type's name …, and what to write instead. */
export const NOT_DIRECT = "is not a variant written directly; put it on a type of its own, such as `type Email = closed < Email String >`"

/** The place step of a type with a rule (rules.md §8.2, step 1): the definition as a whole first, then its clauses in source order. */
function checkPlace(item: TypeItem, rule: Rule): void {
  const { name, cases } = item
  if (item.misplaced !== undefined) invalid(`${quoteText(name)}: a rule stands only on a variant written directly as the type's definition, without parameters; ${quoteText(name)} ${item.misplaced}`)
  if (rule.clauses.length === 0) invalid(`${quoteText(name)} has by "…" and no clause`)
  if (!rule.examples.some((x) => x.ok)) invalid(`${quoteText(name)}: a rule needs at least one ok example`)
  if (!rule.examples.some((x) => !x.ok)) invalid(`${quoteText(name)}: a rule needs at least one bad example`)
  const tagged = rule.clauses.some((c) => c.k === "tag")
  const seen = new Set<string>()
  for (const c of rule.clauses) {
    const key = c.k === "tag" ? "" : c.binder.tag
    if (seen.has(key)) invalid(c.k === "tag" ? `${quoteText(name)} has two tag clauses` : `two clauses for ${quoteText(name)}(${quoteText(key)})`)
    seen.add(key)
    if (c.k === "tag") continue
    const args = cases.get(c.binder.tag) ?? invalid(`${quoteText(name)} has no case ${quoteText(c.binder.tag)} written in its variant`)
    checkBinder(c.binder, args)
    // A tag clause rejects every value with a payload (rules.md §4.3).
    if (tagged && args.length > 0) invalid(`the clause for ${quoteText(c.binder.tag)} is never reached: the tag clause of ${quoteText(name)} rejects every value with a payload`)
  }
}

function defineType(item: TypeItem, defs: Defs): TypeDef {
  const { name, id, cases, rule } = item
  if (rule === undefined) return { cases, own: undefined, tag: undefined }
  checkPlace(item, rule)
  // A name the file doesn't define, reached by a ruled type's shape: only in the batch format (test-suite/rules/formats.md, Appendix A).
  if (item.unresolved !== undefined) invalid(`${quoteText(name)}: its shape reaches ${quoteText(item.unresolved)}, which the file doesn't define`)
  checkText(rule.by, defs)
  // The clauses in source order: each one's checks of a step before the next one's (rules.md §8.1).
  const byCase = new Map<string, RuleCheck>()
  const reads: Read[] = []
  let operations = 0
  let tagSteps: number | undefined
  let tag: TagCheck | undefined
  let withPayload = FIXED.match
  for (const c of rule.clauses) {
    let program: Program
    if (c.k === "case") {
      const clause = caseClause(id, cases.get(c.binder.tag)!, c, defs)
      byCase.set(c.binder.tag, clause.check)
      reads.push(...clause.reads)
      program = clause.program
    } else {
      const clause = tagClause(name, id, c, defs)
      ;[tag, withPayload, program] = [clause.check, c.msg ?? FIXED.match, clause.program]
      tagSteps = program.steps.get(0) ?? 0
    }
    operations = Math.max(operations, program.operations)
  }
  defs.costs.set(id, { operations, reads, tagSteps })
  // §9.1: the tag clause first (a value with a payload fails it), then the clause of the value's case.
  const tagged = tag
  const only = byCase.size === 1 ? [...byCase][0]! : undefined
  const own: RuleCheck = tagged === undefined
    ? only !== undefined
      ? (value, meter) => (tagName(value) === only[0] ? only[1](value, meter) : undefined)
      : (value, meter) => byCase.get(tagName(value))?.(value, meter)
    : (value, meter) => {
      const t = tagName(value)
      return (hasPayload(value, item) ? withPayload : tagged(t, meter)) ?? byCase.get(t)?.(value, meter)
    }
  return { cases, own, tag }
}

// ── examples ─────────────────────────────────────────────────

/** Every example has the type's shape (rules.md §4.4); with `run` (tools and tests, §10), an `ok` passes the rules and a `bad` fails the type's own. */
function checkExamples(item: TypeItem, defs: Defs, runExamples: boolean): void {
  if (item.rule === undefined || defs.deferred.size > 0) return
  for (const x of item.rule.examples) {
    defs.cost.step(1 + x.text.length) // decoding it has a meter of its own
    const d = item.decodeExample(x.value)
    if ("error" in d) return defer(defs, EXAMPLES, "rule-invalid", `${quoteText(item.name)}: the example ${quoteText(x.text)} doesn't have the type's shape: ${d.error}`)
    if (!runExamples) continue
    const why = checkValue({ types: defs.types }, item.name, d.value)
    if (x.ok && why !== undefined) throw new RuleError("rule-example", `${quoteText(item.name)}: ok ${quoteText(x.text)} is rejected: ${why}`)
    if (!x.ok && why === undefined) throw new RuleError("rule-example", `${quoteText(item.name)}: bad ${quoteText(x.text)} is accepted`)
  }
}

// ── definitions ──────────────────────────────────────────────

/** A `chars` definition's runs, merged where it is defined (rules.md §9.6), once they are paid. */
function classRanges(item: Definition & { readonly k: "class" }, defs: Defs): readonly Range[] {
  const one = (x: ClassItem): readonly Range[] => {
    if (x.k === "char") return [[codePoint(x.s), codePoint(x.s)]]
    if (x.k === "range") return [charRange(x.lo, x.hi)]
    return CLASSES[x.name] ?? defs.classes.get(x.name) ?? invalid(`no character set ${quoteText(x.name)} defined before its use`)
  }
  const parts = item.items.map(one)
  const runs = parts.reduce((n, runs) => n + runs.length, 0)
  pay(defs, runs)
  defs.cost.step(runs * Math.ceil(1 + Math.log2(parts.length)))
  return unionRanges(parts)
}

/** A named pattern, checked as if it were used alone (rules.md §8.2). */
function definePattern(item: Definition & { readonly k: "pattern" }, defs: Defs): NamedPattern {
  // A pattern that only names another one is that one: a chain of them is followed once.
  const same = item.p.k === "ref" && item.conds.length === 0 ? defs.patterns.get(item.p.name) : undefined
  const before = defs.paid
  const tooWide = (why: string) => defer(defs, INTERVALS, "rule-invalid", why)
  const program = new Program(tooWide, defs.cost)
  const m: Match = { index: 0, argument: 0, program, slots: 0, checks: [], msg: undefined }
  const scope: Scope = new Map()
  const conditions: PatternCondition[] = []
  const calls: Calls = new Map()
  const bound = item.p.k === "cap" && !item.p.group ? lengthBounds(item.conds).get(item.p.name) ?? Infinity : Infinity
  const { pat, auto, size } = usePattern(item.p, scope, m, { pattern: item.name }, defs, (body) => {
    for (const { e, msg, src } of item.conds) {
      checkText(msg, defs)
      if (e.k === "is") invalid("`is` stands only in a type's clause, not in a named pattern's where")
      const code = codeOf(e, defs.fns, (n) => scope.has(n))
      if (kindOf(code, scope, defs.used, tooWide, defs.cost) !== "bool") invalid(`"${quoteText(src)}" is not a condition`)
      payConditions(defs, code.nodes)
      program.compile(code, scope, calls, (nodes) => payConditions(defs, nodes))
      conditions.push({ code, msg })
    }
    return conditions.length === 0 ? body : cap(m.slots++, body, bound)
  })
  return same ?? { ast: item.p, size, conditions, plain: m.slots === 0 ? pat : undefined, auto: size.positions > 1 ? auto : undefined, entries: defs.paid - before, bound }
}

function define(item: Item, defs: Defs, runExamples: boolean): void {
  defs.deferred.clear()
  defs.cost.step(1)
  if (item.k !== "type") defs.cost.turn(item, item.name)
  else if (item.rule !== undefined) defs.cost.turn(item.id, item.name, item.entries)
  // Character sets, patterns and functions share one namespace; types have their own.
  const taken = item.k === "type"
    ? defs.types.has(item.name)
    : defs.fns.has(item.name) || defs.patterns.has(item.name) || defs.classes.has(item.name) || item.name in CLASSES || item.name in BUILTINS || WORDS.has(item.name)
  if (taken) invalid(`${quoteText(item.name)} is defined twice`)
  switch (item.k) {
    case "class":
      defs.classes.set(item.name, classRanges(item, defs))
      break
    case "fn": {
      const params = new Map(item.params.map((p, i) => [p, i] as const))
      if (params.size !== item.params.length) invalid(`a parameter of ${quoteText(item.name)} is named twice`)
      defs.fns.set(item.name, { name: item.name, id: defs.fns.size, params: params.size, code: codeOf(item.body, defs.fns, () => false, params), signature: undefined })
      break
    }
    case "pattern":
      defs.patterns.set(item.name, definePattern(item, defs))
      break
    case "type":
      defs.types.set(item.name, defineType(item, defs))
      checkExamples(item, defs, runExamples)
  }
  const first = [...defs.deferred.entries()].sort(([a], [b]) => a - b)[0]
  if (first !== undefined) throw first[1]
}

export interface CompileOptions {
  /** Run the examples (tools and tests); a runtime compile only checks their shape (rules.md §10). */
  readonly runExamples?: boolean
  /** The schema's load cost so far (core §14), one budget for all its files. */
  readonly cost: LoadCost
}

/** Runs `f`, with an error of a rule placed at `pos`. */
const placed = <T>(pos: number, f: () => T): T => {
  try {
    return f()
  } catch (e) {
    if (e instanceof RuleError && !(e instanceof PlacedRuleError)) throw new PlacedRuleError(e, pos)
    throw e
  }
}

/**
 * The load checks of one schema file's rules (rules.md §8), its definitions given in source order: the first
 * error, a PlacedRuleError at the definition it is about. Then a checker per type.
 */
export function compileRules(items: readonly Item[], options: CompileOptions): Rules {
  const defs: Defs = {
    fns: new Map(), patterns: new Map(), classes: new Map(), types: new Map(), used: new Set(), ranges: new Map(), uses: [], costs: new Map(),
    deferred: new Map(), cost: options.cost, paid: 0,
  }
  for (const item of items) placed(item.pos, () => define(item, defs, options.runExamples ?? false))
  const unused = items.find((item) => item.k === "fn" && !defs.used.has(defs.fns.get(item.name)!))
  if (unused !== undefined) placed(unused.pos, () => invalid(`no definition calls the function ${quoteText(unused.name)}`))
  return { types: defs.types, uses: defs.uses, costs: defs.costs }
}

/** The steps for each character of an argument that a clause reads, those of the types inside included (rules.md §7.5, "Every reader counts"). */
export function stepsOf(read: Read, costs: ReadonlyMap<string, RuleCost>, cost?: LoadCost): number {
  let steps = read.steps
  read.through.forEach((type, k) => {
    const rest = read.path.slice(k + 1)
    const reads = costs.get(type)?.reads ?? []
    cost?.step(1 + reads.length)
    for (const r of reads) if (r.path.length === rest.length && r.path.every((x, i) => x === rest[i])) steps += r.steps
  })
  return steps
}

/**
 * The last step of loading (rules.md §8.1, item 4), when the rules of all files are compiled: the steps that nested
 * binders bring to one argument together. `costs` are those of every type of the schema.
 */
export function checkNested(items: readonly Item[], costs: ReadonlyMap<string, RuleCost>, cost: LoadCost): void {
  for (const item of items) {
    if (item.k !== "type") continue
    for (const read of costs.get(item.id)?.reads ?? []) {
      placed(item.pos, () => {
        const steps = read.through.length === 0 ? 0 : stepsOf(read, costs, cost)
        if (steps > LIMITS.steps) {
          throw new RuleError("rule-too-large", tooManySteps(`the clause of ${quoteText(read.tag)} and those of the types inside take`, steps, "an argument"))
        }
      })
    }
  }
}

/** Why a decoded value of `type` is rejected by its rule or a rule of its parts, parts first; or undefined. */
export function checkValue(rules: Pick<Rules, "types">, type: string, value: unknown): string | undefined {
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
