/**
 * The complete list of the rule fuzz (rule-diff.ts): every operator of the
 * rule language (spec/rules.md §6) on every edge value, by enumeration and
 * not by luck. A random file almost never has a remainder near 2^53 on a
 * capture near 2^53, and that is where a fast path goes wrong.
 *
 * What each case must give is worked out here, by BigInt and by hand-written
 * comparisons of decimals, and by no engine: every engine, Lean too, is
 * compared with that. The order of what is listed never changes, so a finding
 * is found again by every run.
 *
 * A type packs as many conditions as a clause may have. Condition 3 reads
 * `i != 3 or … == r`: the value picks the condition by `i` and brings the
 * result in `r`. Each is tried with the right result (`ok`) and with one that
 * is off by one (`no`, with its own message), so that an engine that skips a
 * condition is caught as well as one that computes it wrongly.
 */
import type { GenFile } from "./rule-gen.ts"

// ── the edge values ──────────────────────────────────────────

const P53 = 2n ** 53n
/** The largest integer that every double up to it is exact for: a capture up to here is read in doubles by JavaScript. */
const SAFE = P53 - 1n
const MAX = 2n ** 63n - 1n
const MIN = -(2n ** 63n)
/** The largest integer capture: 18 digits. */
const CAPTURE = 10n ** 18n - 1n
/** What §6.5 takes `len` for. */
const LEN = 16_777_216n

const EDGES: readonly bigint[] = [
  0n, 1n, 2n, ...[2n ** 31n, 2n ** 32n].flatMap((p) => [p - 1n, p, p + 1n]), ...[-49n, -48n, -47n, -2n, -1n, 0n, 1n, 2n].map((d) => P53 + d), 2n ** 62n - 1n, 2n ** 62n, 2n ** 62n + 1n, MAX,
]
/** As literals: all but -2^63, which can't be written. */
export const SIGNED: readonly bigint[] = [...EDGES, ...EDGES.slice(1).map((v) => -v)]
/** As `Int64` arguments. */
const ARGS = [...SIGNED, MIN]
/** What `*`, `div` and `mod` take: 2^52 + 1 is where `(a mod k) + k` leaves the doubles. */
const FACTORS = [...EDGES.slice(1), 3n, 10n, 2n ** 52n + 1n]
const CAPTURES = [...EDGES.filter((v) => v <= CAPTURE), 2n ** 52n + 1n, CAPTURE]
/** Every integer around 2^53, where a digit read one by one can round. */
const WINDOW = Array.from({ length: 54 }, (_, i) => P53 - 51n + BigInt(i))

// ── expressions, with their values ───────────────────────────

/** What a value gives the names of a rule. */
interface Env {
  readonly x?: bigint; readonly y?: bigint; readonly a?: bigint; readonly b?: bigint
  readonly t?: string; readonly c?: string
  readonly p?: Scalar; readonly q?: Scalar
  readonly r?: bigint
}
interface Expr<V> {
  readonly text: string
  readonly at: (env: Env) => V
  /** Its operations (§7.4), by their text: equal ones count once. */
  readonly ops: readonly string[]
  /** Steps for each character of an argument (§7.5), at most. */
  readonly steps: number
  /** Whether an integer in it may leave 64 bits (§6.5): then it is refused. */
  readonly wide: boolean
}
type Cond = Expr<boolean>
interface Num extends Expr<bigint> { readonly lo: bigint; readonly hi: bigint }

type Parts = readonly Pick<Expr<unknown>, "ops" | "steps" | "wide">[]
const joined = (parts: Parts, own: readonly string[] = [], steps = 0) =>
  ({ ops: [...parts.flatMap((e) => e.ops), ...own], steps: parts.reduce((sum, e) => sum + e.steps, steps), wide: parts.some((e) => e.wide) })

const num = (text: string, lo: bigint, hi: bigint, at: Num["at"], parts: Parts = [], own: readonly string[] = [], steps = 0): Num => {
  const all = joined(parts, own, steps)
  return { text, lo, hi, at, ...all, wide: all.wide || lo < MIN || hi > MAX }
}
const lit = (n: bigint): Num => num(String(n), n, n, () => n)
const x = (lo: bigint, hi: bigint): Num => num("x", lo, hi, (e) => e.x!)
const y = (lo: bigint, hi: bigint): Num => num("y", lo, hi, (e) => e.y!)
const [a, b]: readonly [Num, Num] = [num("a", MIN, MAX, (e) => e.a!), num("b", MIN, MAX, (e) => e.b!)]
const min = (...ns: readonly bigint[]) => ns.reduce((m, n) => (n < m ? n : m))
const max = (...ns: readonly bigint[]) => ns.reduce((m, n) => (n > m ? n : m))
const orElse = (c: Num, d: bigint): Num => num(`(${c.text} ?? ${d})`, min(c.lo, d), max(c.hi, d), (e) => c.at(e) ?? d, [], [`${c.text} ?? ${d}`])
const neg = (e: Num): Num => num(`(-${e.text})`, -e.hi, -e.lo, (v) => -e.at(v), [e], [`-${e.text}`])
const floorDiv = (n: bigint, k: bigint) => (n - floorMod(n, k)) / k
const floorMod = (n: bigint, k: bigint) => ((n % k) + k) % k

type Op = "+" | "-" | "*" | "div" | "mod"
const COMPUTE: Readonly<Record<Op, (v: bigint, w: bigint) => bigint>> = { "+": (v, w) => v + w, "-": (v, w) => v - w, "*": (v, w) => v * w, div: floorDiv, mod: floorMod }
/** `e op f`; `f` is a literal for `*`, `div` and `mod`, a positive one for the last two. */
const calc = (op: Op, e: Num, f: Num): Num => {
  const text = `(${e.text} ${op} ${f.text})`
  const ends = op === "mod" ? [0n, f.lo - 1n] : [e.lo, e.hi].flatMap((v) => [COMPUTE[op](v, f.lo), COMPUTE[op](v, f.hi)])
  return num(text, min(...ends), max(...ends), (v) => COMPUTE[op](e.at(v), f.at(v)), [e, f], [text])
}
const swapped = (e: Num, k: bigint): Num => {
  const [{ lo, hi, at }, text] = [calc("*", e, lit(k)), `(${k} * ${e.text})`]
  return num(text, lo, hi, at, [e], [text])
}

const cond = (text: string, at: Cond["at"], parts: Parts, own: readonly string[] = [], steps = 0): Cond => ({ text, at, ...joined(parts, own, steps) })
const RELATIONS = ["==", "!=", "<", "<=", ">", ">="] as const
type Relation = (typeof RELATIONS)[number]
/** Whether `v rel w` holds, by the sign of `v - w`. */
const holds = (rel: Relation, sign: number): boolean =>
  ({ "==": sign === 0, "!=": sign !== 0, "<": sign < 0, "<=": sign <= 0, ">": sign > 0, ">=": sign >= 0 })[rel]
const signOf = (v: bigint, w: bigint) => (v < w ? -1 : v > w ? 1 : 0)

const compare = (rel: Relation, e: Num, f: Num): Cond => {
  const text = `${e.text} ${rel} ${f.text}`
  return cond(text, (v) => holds(rel, signOf(e.at(v), f.at(v))), [e, f], [text])
}
const within = (e: Num, lo: Num, hi: Num): Cond => {
  const text = `${e.text} in ${lo.text}..${hi.text}`
  return cond(text, (v) => lo.at(v) <= e.at(v) && e.at(v) <= hi.at(v), [e, lo, hi], [text])
}
/** What a set lookup costs: 1 + ⌈log₂ k⌉ operations. */
const lookup = (text: string, size: number) => Array.from({ length: 1 + Math.ceil(Math.log2(size)) }, (_, i) => `${text} #${i}`)
const among = (e: Num, set: readonly bigint[]): Cond => {
  const text = `${e.text} in {${set.join(", ")}}`
  return cond(text, (v) => set.includes(e.at(v)), [e], lookup(text, set.length))
}

/** Conditions as one integer, a bit for each: one wrong bit is a wrong number. */
const bits = (conds: readonly Cond[]): Num => {
  const ifs = conds.map((c, i) => `(if ${c.text} then ${1 << i} else 0)`)
  const top = (1n << BigInt(conds.length)) - 1n
  return num(`(${ifs.join(" + ")})`, 0n, top, (v) => conds.reduce((sum, c, i) => sum + (c.at(v) ? 1n << BigInt(i) : 0n), 0n), conds,
    [...ifs, ...ifs.slice(1).map((_, i) => ifs.slice(0, i + 2).join(" + "))])
}
const relations = (e: Num, f: Num): Num => bits(RELATIONS.map((rel) => compare(rel, e, f)))
/** The comparisons with a literal, and the range and the set of it alone. */
const relationsWith = (e: Num, k: bigint): Num => bits([...RELATIONS.map((rel) => compare(rel, e, lit(k))), within(e, lit(k), lit(k)), among(e, [k])])

// ── types of many conditions ─────────────────────────────────

/** What is tried: an integer, against its right result and another, or a condition as it is, for these values. */
interface Trial { readonly of: Num | Cond; readonly envs: readonly Env[] }
const isNum = (e: Num | Cond): e is Num => "lo" in e

/** The type that trials are packed into: its arguments (besides `i` and `r`), their names and what comes before the conditions. */
interface Shape {
  readonly types: string
  readonly names: string
  /** The `is` of its text, with the operations and the steps that takes. */
  readonly is?: { readonly text: string; readonly ops: number; readonly steps: number }
  readonly value: (env: Env) => string
  /** Whether a value fails every condition that names an argument, whichever is picked (NaN, §6.6). */
  readonly fails?: (e: Expr<unknown>, env: Env) => boolean
  /** One condition for each type. */
  readonly alone?: true
}

interface Case { readonly type: string; readonly s: string; readonly want: string }
interface Block { readonly text: string; readonly cases: readonly Case[]; readonly conditions: number }

const hex = (s: string) => Buffer.from(s, "utf8").toString("hex")
const no = (message: string) => `no ${hex(message)}`
/** A text of the rule language and of haus. */
const quote = (s: string) => `"${s.replace(/["\\]/g, "\\$&")}"`

/** A type with these conditions, and its cases. Every condition is a line of its own, so that a finding can be cut down (`smaller`). */
function block(name: string, shape: Shape, trials: readonly Trial[]): Block {
  const lines = trials.map(({ of }, n) => `i != ${n} or ${isNum(of) ? `${of.text} == r` : of.text} otherwise "m${n}"`)
  const value = (env: Env, n: number, r: bigint) => `${name}(${shape.value(env)}, ${n}, ${r})`
  const failing = (env: Env, n: number, holds: boolean): string => {
    const first = trials.findIndex((t, j) => shape.fails?.(t.of, env) || (j === n && !holds))
    return first < 0 ? "ok" : no(`m${first}`)
  }
  const cases = trials.flatMap(({ of, envs }, n) => envs.flatMap((env): Case[] => {
    if (!isNum(of)) return [{ type: `=${name}`, s: value(env, n, env.r ?? 0n), want: failing(env, n, of.at(env)) }]
    const right = of.at(env)
    return [right, right < MAX ? right + 1n : right - 1n].map((r) => ({ type: `=${name}`, s: value(env, n, r), want: failing(env, n, r === right) }))
  }))
  const example = cases[0]!.s
  const conds = [...(shape.is ? [`${shape.is.text} otherwise "is"`] : []), ...lines].map((l) => `    ${l},\n`).join("")
  const text = `type ${name} = closed < ${name} ${shape.types} Int32 Int64 >\n  by "test"\n  where ${name}(${shape.names}, i, r):\n${conds}  ok ${example}\n  bad ${example}`
  return { text, cases, conditions: trials.length }
}

const [MAX_OPS, MAX_STEPS, MAX_CONDITIONS] = [96, 62, 31]
/** The trials in as few types as the limits of a clause allow (§7.1); those that §6.5 refuses are left out (`refused` has them). */
function pack(prefix: string, shape: Shape, trials: readonly Trial[]): Block[] {
  const out: Block[] = []
  let [group, ops, steps]: [Trial[], Set<string>, number] = [[], new Set(), 0]
  const flush = () => {
    if (group.length > 0) out.push(block(`${prefix}${out.length}`, shape, group))
    ;[group, ops, steps] = [[], new Set(), 0]
  }
  for (const t of trials) {
    if (t.of.wide || t.envs.length === 0) continue
    const more = new Set([...ops, ...t.of.ops])
    // Each has its `!=`, its `or` and its `== r`, and a test for NaN of each float.
    const full = more.size + (shape.fails ? 5 : 3) * (group.length + 1) + (shape.is?.ops ?? 0) > MAX_OPS || steps + t.of.steps + (shape.is?.steps ?? 0) > MAX_STEPS
    if (full || group.length === MAX_CONDITIONS || (shape.alone && group.length > 0)) flush()
    group.push(t)
    for (const op of t.of.ops) ops.add(op)
    steps += t.of.steps
  }
  flush()
  return out
}

// ── integers ─────────────────────────────────────────────────

/** `x` and `y`, captured digits; always there, or perhaps not. */
const digits = (lo: bigint, hi: bigint, absent = false): Shape => {
  const capture = (name: string) => `{${name}: digit*1..18 in ${lo}..${hi}}${absent ? "?" : ""}`
  return {
    types: "String", names: "s", is: { text: `s is ${capture("x")} "," ${capture("y")}`, ops: 5, steps: 4 },
    value: (e) => `"${e.x ?? (absent ? "" : lo)},${e.y ?? (absent ? "" : lo)}"`,
  }
}
/** `a` and `b`, the whole of 64 bits. */
const INT64: Shape = { types: "Int64 Int64", names: "a, b", value: (e) => `${e.a ?? 0n}, ${e.b ?? 0n}` }
/** Both. */
const mixed = (shape: Shape): Shape => ({ ...shape, types: `${shape.types} ${INT64.types}`, names: `${shape.names}, ${INT64.names}`, value: (e) => `${shape.value(e)}, ${INT64.value(e)}` })

const pairs = <A, B, C>(as: readonly A[], bs: readonly B[], f: (a: A, b: B) => C): C[] => as.flatMap((v) => bs.map((w) => f(v, w)))
/** The products, quotients and remainders of an integer by a literal, by the literal. */
const byFactor = (e: Num, envs: readonly Env[], factors: readonly bigint[] = FACTORS): Trial[] =>
  factors.flatMap((k) => [calc("mod", e, lit(k)), calc("div", e, lit(k)), calc("*", e, lit(k)), calc("*", e, lit(-k)), swapped(e, k)].map((of) => ({ of, envs })))

/** Integers read from digits: within 2^53, beyond it, and within 32 bits, whose products come near 2^63. */
function captured(): Block[] {
  return ([["Narrow", SAFE], ["Wide", CAPTURE], ["Half", 2n ** 32n + 1n]] as const).flatMap(([name, hi]) => {
    const shape = digits(0n, hi)
    const values = CAPTURES.filter((v) => v <= hi)
    const envs = values.map((v): Env => ({ x: v }))
    const [X, Y] = [x(0n, hi), y(0n, hi)]
    const both = pairs(values, values, (v, w): Env => ({ x: v, y: w }))
    /** `e == y` in one fast path, with the right result and one off by one. */
    const asY = (e: Num): Trial => ({ of: compare("==", e, Y), envs: values.map((v) => e.at({ x: v })).flatMap((r, i) => [r, r + 1n].filter((w) => w >= 0n && w <= hi).map((w): Env => ({ x: values[i]!, y: w }))) })
    return pack(name, shape, [
      ...byFactor(X, envs), ...byFactor(neg(X), envs),
      ...FACTORS.flatMap((k) => [asY(calc("mod", X, lit(k))), asY(calc("div", X, lit(k))), asY(calc("mod", neg(X), lit(k)))]),
      { of: X, envs: WINDOW.filter((v) => v <= hi).map((v) => ({ x: v })) }, asY(X),
      ...WINDOW.filter((v) => v <= hi).map((v): Trial => ({ of: compare("==", X, lit(v)), envs: [v - 1n, v, v + 1n].filter((w) => w <= hi).map((w) => ({ x: w })) })),
      ...[neg(X), calc("+", X, Y), calc("-", X, Y), calc("-", neg(X), Y), relations(X, Y)].map((of): Trial => ({ of, envs: both })),
      ...RELATIONS.map((rel): Trial => ({ of: compare(rel, X, Y), envs: both })),
      ...SIGNED.flatMap((k) => [calc("+", X, lit(k)), calc("-", X, lit(k)), calc("-", lit(k), X), relationsWith(X, k), relations(lit(k), X)].map((of): Trial => ({ of, envs }))),
    ])
  })
}

/** `Int64` arguments: all 64 bits, so no sums, but every comparison, quotient and remainder. */
function argued(): Block[] {
  const envs = ARGS.map((v): Env => ({ a: v }))
  const some = [MIN, -P53 - 1n, -P53, -SAFE, -1n, 0n, 1n, SAFE - 47n, SAFE, P53, P53 + 1n, MAX]
  return pack("Arg", INT64, [
    ...byFactor(a, envs),
    { of: a, envs },
    ...[relations(a, b)].map((of): Trial => ({ of, envs: pairs(ARGS, ARGS, (v, w) => ({ a: v, b: w })) })),
    ...RELATIONS.map((rel): Trial => ({ of: compare(rel, a, b), envs: pairs(some, some, (v, w) => ({ a: v, b: w })) })),
    { of: within(a, b, num("r", MIN, MAX, (e) => e.r!)), envs: pairs(some, pairs(some, some, (v, w) => [v, w] as const), (v, [lo, hi]) => ({ a: v, b: lo, r: hi })) },
    ...SIGNED.flatMap((k) => [relationsWith(a, k), relations(lit(k), a)]).map((of): Trial => ({ of, envs })),
  ])
}

const present = cond("has(x)", (e) => e.x !== undefined, [], ["has(x)"])

/** The default of `??`, where the capture took no part, and a capture that did beside such a default. */
function defaults(): Block[] {
  const none: readonly Env[] = [{}], some: readonly Env[] = [{}, { x: SAFE - 47n }, { x: SAFE }]
  return SIGNED.flatMap((d, n) => {
    const e = orElse(x(0n, SAFE), d)
    return [
      ...pack(`Default${n}n`, digits(0n, SAFE, true), [
        ...byFactor(e, some), { of: e, envs: some }, { of: neg(e), envs: some }, { of: bits([present]), envs: some },
        ...SIGNED.flatMap((k) => [calc("+", e, lit(k)), calc("-", e, lit(k)), calc("-", lit(k), e)].map((of): Trial => ({ of, envs: none }))),
        ...SIGNED.map((k): Trial => ({ of: relations(e, lit(k)), envs: none })),
        // Of two captures, both absent: the same default, and its neighbour.
        ...[d, d < 0n ? d + 1n : d - 1n].map((k): Trial => ({ of: relations(e, orElse(y(0n, SAFE), k)), envs: none })),
      ]),
      ...pack(`Default${n}a`, mixed(digits(0n, SAFE, true)), [{ of: relations(e, a), envs: ARGS.map((v) => ({ a: v })) }]),
    ]
  })
}

const constants = (): Num[] => [
  ...pairs(SIGNED, SIGNED, (v, w) => [calc("+", lit(v), lit(w)), calc("-", lit(v), lit(w))]).flat(),
  ...pairs(SIGNED, FACTORS, (v, k) => [calc("mod", lit(v), lit(k)), calc("div", lit(v), lit(k)), calc("*", lit(v), lit(k))]).flat(),
]
/** Literals alone, which an implementation may work out when it loads the rule. */
const literals = (): Block[] =>
  pack("Literal", INT64, [...constants(), ...pairs(SIGNED, SIGNED, (v, w) => relations(lit(v), lit(w)))].map((of) => ({ of, envs: [{}] })))

/** Sums and products that leave the doubles, or 32 bits, and come back. */
function roundabout(): Block[] {
  const chain = (first: Num, ...rest: readonly (readonly [Op, bigint])[]) => rest.reduce((e, [op, k]) => calc(op, e, lit(k)), first)
  const trials = (e: Num, envs: readonly Env[]): Trial[] => [
    ...EDGES.slice(1).flatMap((k) => [chain(e, ["+", k], ["-", k]), chain(e, ["-", k], ["+", k]), chain(e, ["+", k], ["-", 1n], ["-", k]), chain(e, ["-", k], ["-", 1n], ["+", k]), calc("-", lit(k), calc("-", lit(k), e)), neg(calc("-", neg(e), lit(k)))]),
    ...[2n, 3n, 1024n].flatMap((k) => [chain(e, ["*", k], ["div", k]), chain(e, ["*", k], ["mod", k]), chain(e, ["*", k], ["-", SAFE], ["+", SAFE], ["div", k])]),
  ].map((of) => ({ of, envs }))
  const envs = CAPTURES.filter((v) => v <= SAFE).map((v): Env => ({ x: v, y: SAFE - v }))
  const [X, Y] = [x(0n, SAFE), y(0n, SAFE)]
  return [
    ...pack("Round", digits(0n, SAFE), [
      ...trials(X, envs),
      ...[calc("-", calc("+", X, Y), Y), calc("-", calc("+", X, Y), X), calc("+", calc("-", X, Y), Y), calc("-", calc("+", calc("+", X, Y), X), X)].map((of) => ({ of, envs })),
    ]),
    ...pack("RoundDefault", digits(0n, SAFE, true), [SAFE, -SAFE, P53 + 1n, 2n ** 62n].flatMap((d) => trials(orElse(X, d), [{}]))),
    ...pack("RoundArg", INT64, trials(calc("div", a, lit(4n)), ARGS.map((v) => ({ a: v })))),
  ]
}

/** Whether a set has a value: all the edges, all but one, and with integers beyond 64 bits, which match nothing. */
function sets(): Block[] {
  const beyond = [2n ** 63n, -(2n ** 63n), 2n ** 64n, 10n ** 30n, -(10n ** 30n)]
  const next = (v: bigint) => SIGNED[(SIGNED.indexOf(v) + 1) % SIGNED.length]!
  const without = (e: Num, v: bigint) => among(e, SIGNED.filter((w) => w !== v))
  const inCapture = EDGES.filter((v) => v <= SAFE)
  const near = (e: Num, set: readonly bigint[]): Trial => ({ of: among(e, set), envs: [...new Set(ARGS.flatMap((v) => [v - 1n, v, v + 1n]))].filter((v) => v >= MIN && v <= MAX).map((v) => ({ a: v })) })
  return [
    // -2^63 can be written in a set only: it is within 64 bits, though its digits before the minus aren't.
    ...pack("Set", INT64, [near(a, [MIN]), near(a, SIGNED), near(a, [...beyond, ...SIGNED]), near(a, SIGNED.filter((_, n) => n % 2 === 0)), ...SIGNED.map((v): Trial => ({ of: without(a, v), envs: [{ a: v }, { a: next(v) }] }))]),
    ...pack("SetCapture", digits(0n, SAFE), [
      { of: among(x(0n, SAFE), SIGNED), envs: [...inCapture, ...WINDOW.filter((v) => v <= SAFE)].map((v) => ({ x: v })) },
      ...inCapture.map((v): Trial => ({ of: without(x(0n, SAFE), v), envs: [v, inCapture[0] === v ? 1n : 0n].map((w) => ({ x: w })) })),
    ]),
    ...pack("SetDefault", digits(0n, SAFE, true), SIGNED.flatMap((v) => [without(orElse(x(0n, SAFE), v), v), without(orElse(x(0n, SAFE), v), next(v)), without(lit(v), v), without(lit(v), next(v))]).map((c) => ({ of: bits([c]), envs: [{}] }))),
    ...pack("Span", INT64, SIGNED.map((v) => [...SIGNED].sort((p, q) => signOf(p, q)).slice(...((i) => [i, i + 2])([...SIGNED].filter((w) => w < v).length)))
      .filter((s) => s.length === 2).map(([lo, hi]): Trial => ({ of: within(a, lit(lo!), lit(hi!)), envs: [lo! - 1n, lo!, lo! + 1n, hi! - 1n, hi!, hi! + 1n].filter((v) => v <= MAX).map((v) => ({ a: v })) }))),
  ]
}

/** `len(x)` as the integer, with the edges as literals: it is short, but its interval isn't. */
function lengths(): Block[] {
  const text: Shape = { types: "String", names: "t", value: (e) => quote(e.t!) }
  const len = num("len(t)", 0n, LEN, (e) => BigInt([...e.t!].length), [], ["len(t)"], 1)
  const texts = [0, 1, 2, 47, 48, 49, 1000].map((n) => "x".repeat(n)).concat("\u{1f600}", "é\u{1f600}")
  const envs = texts.map((t): Env => ({ t }))
  return pack("Len", text, [
    { of: len, envs }, ...byFactor(len, envs), ...byFactor(neg(len), envs),
    ...SIGNED.flatMap((k) => [calc("+", len, lit(k)), calc("-", len, lit(k)), calc("-", lit(k), len), calc("mod", calc("+", len, lit(k)), lit(10n)), relations(calc("+", len, lit(k)), lit(k)), relationsWith(len, k)].map((of) => ({ of, envs }))),
  ])
}

/** A type with one text and no conditions but its `is`: the range of a capture, its ends literals or worked out when the file is loaded. */
function ranges(): Block[] {
  const values = [...CAPTURES, ...WINDOW]
  const top = EDGES.filter((v) => v <= CAPTURE)
  const ends = [
    ...top.flatMap((v, n) => [[lit(v), lit(v)], [lit(0n), lit(v)], [lit(v), lit(top[n + 1] ?? CAPTURE)], [lit(-v), lit(v)]] as const),
    ...pairs([2n, SAFE - 47n, SAFE - 1n, SAFE, P53, P53 + 1n, 2n ** 62n, MAX], [2n, SAFE - 47n, SAFE - 1n, SAFE, P53, P53 + 1n, 2n ** 62n, MAX], (v, w) =>
      (["+", "-", "mod", "div"] as const).map((op) => calc(op, lit(v), lit(w)))).flat().filter((e) => !e.wide && e.at({}) >= 0n && e.at({}) <= CAPTURE).map((e) => [e, e] as const),
  ]
  return ends.map(([lo, hi], n): Block => {
    const [from, to] = [lo.at({}), hi.at({})]
    const tried = lo === hi ? [from - 1n, from, from + 1n].filter((v) => v >= 0n && v <= CAPTURE) : values
    return {
      text: `type Range${n} = closed < Range${n} String >\n  by "test"\n  where Range${n}(s): s is {x: digit*1..18 in ${lo.text}..${hi.text}} otherwise "m0"\n  ok Range${n}("1")\n  bad Range${n}("1")`,
      cases: tried.map((v) => ({ type: `Range${n}`, s: String(v), want: from <= v && v <= to ? "ok" : no("m0") })),
      conditions: 1,
    }
  })
}

// ── texts ────────────────────────────────────────────────────

const LONG = "x".repeat(1000)
/** Long ones that differ at the end only, and one that is as long in UTF-16 as another in characters. */
const TEXTS = ["", "a", "b", "ab", "é", "\u{1f600}", "a\u{1f600}", "\u{1f600}a", '"\\', LONG, `${LONG}a`, `${LONG}b`, `${LONG.slice(1)}\u{1f600}`]

function texts(): Block[] {
  type Text = Expr<string>
  const literal = (s: string): Text => ({ text: quote(s), at: () => s, ops: [], steps: 0, wide: false })
  const T: Text = { text: "t", at: (e) => e.t!, ops: [], steps: 0, wide: false }
  const orText = (d: string): Text => ({ text: `(c ?? ${quote(d)})`, at: (e) => e.c ?? d, ops: [`c ?? ${d}`], steps: 0, wide: false })
  const same = (rel: "==" | "!=", e: Text, f: Text): Cond => {
    const text = `${e.text} ${rel} ${f.text}`
    return cond(text, (v) => (e.at(v) === f.at(v)) === (rel === "=="), [e, f], [text], 1)
  }
  const inSet = (e: Text, set: readonly string[]): Cond => {
    const [text, found] = [`${e.text} in {${set.map(quote).join(", ")}}`, 1 + Math.ceil(Math.log2(set.length))]
    return cond(text, (v) => set.includes(e.at(v)), [e], lookup(text, set.length), found)
  }
  const len = (e: Text): Num => num(`len(${e.text})`, 0n, LEN, (v) => BigInt([...e.at(v)].length), [e], [`len(${e.text})`], 1)
  const asWell = (c: Cond): Num => bits([c])
  const shape: Shape = {
    types: "String String", names: "s, t", is: { text: 's is ("=" {c: any_char*})?', ops: 2, steps: 4 },
    value: (e) => `${quote(e.c === undefined ? "" : `=${e.c}`)}, ${quote(e.t ?? "")}`,
  }
  const others = (s: string) => TEXTS.filter((o) => o !== s)
  return [
    ...TEXTS.flatMap((d, n) => {
      const e = orText(d)
      const absent: readonly Env[] = [{}]
      const against = (k: string): Trial[] => [same("==", e, literal(k)), same("!=", e, literal(k)), inSet(e, [k])].map((c) => ({ of: asWell(c), envs: [{}, { c: k }, { c: `${k}a` }] }))
      return pack(`Text${n}d`, shape, [
        ...TEXTS.flatMap(against),
        { of: asWell(inSet(e, TEXTS)), envs: [...absent, ...[...TEXTS, "c", `${LONG}c`].map((c) => ({ c }))] },
        { of: asWell(inSet(e, others(d))), envs: [{}, { c: d }, { c: others(d)[0]! }] },
        { of: asWell(inSet(e, others(d).slice(-3))), envs: [{}, { c: d }, { c: others(d).at(-1)! }] },
        { of: len(e), envs: [...absent, ...TEXTS.map((c) => ({ c }))] },
        // Conditions as they are, not inside an `if`.
        ...[same("==", e, literal(d)), same("!=", e, literal(d)), inSet(e, others(d)), inSet(e, TEXTS)].map((of): Trial => ({ of, envs: [{}, { c: d }, { c: others(d)[0]! }, { c: "c" }] })),
        ...(["==", "!="] as const).map((rel): Trial => ({ of: asWell(same(rel, e, T)), envs: [...TEXTS.map((t): Env => ({ t })), { c: LONG, t: LONG }, { c: "", t: d }] })),
      ])
    }),
    ...pack("Text", shape, TEXTS.flatMap((k): Trial[] => [
      ...[same("==", T, literal(k)), same("!=", literal(k), T), inSet(T, [k]), inSet(T, others(k)), inSet(T, others(k).slice(0, 2))].map((c) => ({ of: asWell(c), envs: TEXTS.map((t) => ({ t })) })),
      { of: len(literal(k)), envs: [{}] },
      ...TEXTS.map((o) => ({ of: bits([same("==", literal(k), literal(o)), same("!=", literal(k), literal(o)), inSet(literal(k), [o]), inSet(literal(k), others(o))]), envs: [{}] })),
    ])),
    ...pack("TextLen", shape, [{ of: len(T), envs: TEXTS.map((t) => ({ t })) }]),
  ]
}

// ── the other arguments ──────────────────────────────────────

/** An argument that is only compared: its haus text, and its value as that type takes it. */
interface Scalar { readonly text: string; readonly value: number | Decimal }
/** `digits · 10^exponent`. */
interface Decimal { readonly digits: bigint; readonly exponent: number }

export function decimal(text: string): Decimal {
  const [, sign, whole, fraction = "", e = "0"] = /^(-?)(\d+)(?:\.(\d+))?(?:e(-?\d+))?$/.exec(text)!
  return { digits: BigInt(`${whole}${fraction}`) * (sign ? -1n : 1n), exponent: Number(e) - fraction.length }
}
export function compareDecimals(v: Decimal, w: Decimal): number {
  const low = Math.min(v.exponent, w.exponent)
  const scaled = (d: Decimal) => d.digits * 10n ** BigInt(d.exponent - low)
  return signOf(scaled(v), scaled(w))
}
/** NaN is never compared: `Shape.fails` says what it does. */
const compareScalars = (v: Scalar, w: Scalar): number =>
  typeof v.value === "number" ? (v.value < (w.value as number) ? -1 : v.value > (w.value as number) ? 1 : 0) : compareDecimals(v.value, w.value as Decimal)

const SPECIAL: Readonly<Record<string, number>> = { NaN, Infinity, NegInfinity: -Infinity }
const exact = (text: string): Scalar => ({ text, value: decimal(text) })
const float64 = (text: string): Scalar => ({ text, value: SPECIAL[text] ?? Number(text) })
const float32 = (text: string): Scalar => ({ text, value: Math.fround(float64(text).value as number) })

interface Compared { readonly name: string; readonly read: (text: string) => Scalar; readonly values: readonly string[]; readonly literals: readonly string[] }
const BIG = ["18446744073709551615", "18446744073709551616", "1000000000000000000000000000001"]
const both = (texts: readonly string[]) => [...texts, ...texts.filter((t) => !/^0(\.0*)?$/.test(t)).map((t) => `-${t}`)]
const FLOATS = ["NaN", "Infinity", "NegInfinity", "0", "-0", "0.1", "-0.1", "1", "1.5", "-1", "5e-324"]
const COMPARED: readonly Compared[] = [
  { name: "Int", read: exact, values: ["-0", ...both([...EDGES.map(String), "9223372036854775808", ...BIG])], literals: both([...EDGES.map(String), "9223372036854775808", ...BIG]) },
  { name: "UInt64", read: exact, values: [...EDGES.map(String), "9223372036854775808", "18446744073709551614", BIG[0]!], literals: ["-1", "-18446744073709551615", ...EDGES.map(String), "9223372036854775808", "18446744073709551614", ...BIG] },
  {
    name: "Decimal", read: exact,
    values: both(["0", "0.0", "1", "1.0", "1.5", "0.25", "0.250", "25e-2", "0.1", "0.10000000000000001", "9007199254740991", "9007199254740992.5", "9007199254740993", "9223372036854775807.1", "18446744073709551616", "1e30", "1e6144", "1e-6144"]).concat("-0", "-0.0", "0e6144"),
    literals: both(["0", "0.0", "1", "1.0", "0.25", "0.250", "0.1", "0.10000000000000001", "9007199254740991", "9007199254740992.5", "9007199254740993", "9223372036854775807.1", "18446744073709551616", "1000000000000000000000000000000"]),
  },
  { name: "Float64", read: float64, values: [...FLOATS, "9007199254740991", "9007199254740992", "9007199254740993", "9007199254740994", "-9007199254740992", "1.7976931348623157e308"], literals: both([0n, 1n, 2n ** 31n, 2n ** 52n + 1n, SAFE, P53].map(String)) },
  { name: "Float32", read: float32, values: [...FLOATS, "16777215", "16777216", "16777217", "16777218", "-16777216", "3.4028235e38"], literals: both([0n, 1n, 2n ** 24n - 1n, 2n ** 24n].map(String)) },
]

/** `Int`, `UInt64`, `Decimal` and the floats: compared with each other, with literals, in ranges and in sets, and NaN, which fails whatever names it. */
function comparedOnly(): Block[] {
  type Side = Expr<Scalar>
  const [p, q]: readonly [Side, Side] = [{ text: "p", at: (e) => e.p!, ops: [], steps: 0, wide: false }, { text: "q", at: (e) => e.q!, ops: [], steps: 0, wide: false }]
  return COMPARED.flatMap(({ name, read, values, literals }) => {
    const all = values.map(read)
    const literal = (text: string): Side => ({ text, at: () => (name.startsWith("Float") ? { text, value: Number(text) } : exact(text)), ops: [], steps: 0, wide: false })
    const relation = (rel: Relation, e: Side, f: Side): Cond => {
      const text = `${e.text} ${rel} ${f.text}`
      return cond(text, (v) => holds(rel, compareScalars(e.at(v), f.at(v))), [e, f], [text], 1)
    }
    const between = (lo: string, hi: string): Cond => {
      const text = `p in ${lo}..${hi}`
      return cond(text, (v) => compareScalars(literal(lo).at(v), p.at(v)) <= 0 && compareScalars(p.at(v), literal(hi).at(v)) <= 0, [], [text], 1)
    }
    const inSet = (set: readonly string[]): Cond => {
      const text = `p in {${set.join(", ")}}`
      return cond(text, (v) => set.some((k) => compareScalars(p.at(v), literal(k).at(v)) === 0), [], lookup(text, set.length), 1 + Math.ceil(Math.log2(set.length)))
    }
    const isNaNIn = (env: Env, side: string) => Number.isNaN((side === "p" ? env.p : env.q)?.value)
    const shape: Shape = {
      types: `${name} ${name}`, names: "p, q", value: (e) => `${e.p!.text}, ${(e.q ?? read("0")).text}`,
      ...(name.startsWith("Float") ? { fails: (e, env) => (/\bp\b/.test(e.text) && isNaNIn(env, "p")) || (/\bq\b/.test(e.text) && isNaNIn(env, "q")) } : {}),
    }
    const envs = all.map((v): Env => ({ p: v }))
    const sorted = [...literals].sort((v, w) => compareDecimals(decimal(v), decimal(w)))
    const whole = literals.filter((k) => !k.includes("."))[1]!
    const trials: Trial[] = [
      { of: bits(RELATIONS.map((rel) => relation(rel, p, q))), envs: pairs(all, all, (v, w) => ({ p: v, q: w })) },
      ...literals.map((k): Trial => ({ of: bits([...RELATIONS.map((rel) => relation(rel, p, literal(k))), between(k, k), inSet([k])]), envs })),
      ...literals.map((k): Trial => ({ of: bits(RELATIONS.map((rel) => relation(rel, literal(k), p))), envs })),
      ...sorted.slice(1).map((k, n): Trial => ({ of: between(sorted[n]!, k), envs })),
      ...literals.map((k): Trial => ({ of: bits([inSet(literals.filter((o) => o !== k))]), envs })),
      { of: bits([inSet(literals)]), envs },
    ]
    const nan = (text: string, of: Cond): Cond => cond(text, of.at, [of], [text])
    const single = (of: Cond): Trial => ({ of, envs: pairs(all.slice(0, 6), all.slice(0, 6), (v, w) => ({ p: v, q: w })) })
    const [equal, alike, one] = [relation("==", p, q), relation("==", p, p), relation("==", p, literal(whole))]
    return [
      ...pack(`${name}Pair`, shape, trials),
      ...pack(`${name}One`, { ...shape, alone: true }, [
        ...RELATIONS.map((rel) => single(relation(rel, p, q))), single(one), single(inSet([whole])),
        // These hold for all but NaN.
        ...(!name.startsWith("Float") ? [] : [alike, between(sorted[0]!, sorted.at(-1)!), nan(`not (${equal.text})`, { ...equal, at: (e) => !equal.at(e) }), nan(`(1 < 2 or ${equal.text})`, { ...equal, at: () => true }), nan(`(if ${one.text} then 1 < 2 else 1 < 2)`, { ...one, at: () => true })].map(single)),
      ]),
    ]
  })
}

/** Integers of each width at their ends, with one of the same width and with literals; one beyond is an error of the shape. */
function widths(): Block[] {
  const types: readonly (readonly [string, bigint, bigint])[] = [
    ...[8, 16, 32].flatMap((n): (readonly [string, bigint, bigint])[] => [[`Int${n}`, -(2n ** BigInt(n - 1)), 2n ** BigInt(n - 1) - 1n], [`UInt${n}`, 0n, 2n ** BigInt(n) - 1n]]), ["Int64", MIN, MAX],
  ]
  return types.flatMap(([type, lo, hi]) => {
    const values = [...new Set([lo, lo + 1n, -1n, 0n, 1n, hi - 1n, hi])].filter((v) => v >= lo)
    const shape: Shape = { ...INT64, types: `${type} ${type}` }
    const [A, B] = [num("a", lo, hi, (e) => e.a!), num("b", lo, hi, (e) => e.b!)]
    const [one, two] = [values.map((v): Env => ({ a: v })), pairs(values, values, (v, w): Env => ({ a: v, b: w }))]
    const blocks = pack(type, shape, [
      ...[calc("+", A, B), calc("-", A, B), relations(A, B)].map((of): Trial => ({ of, envs: two })), { of: neg(A), envs: one }, { of: A, envs: one },
      ...byFactor(A, one, [1n, 2n, 3n, 10n, hi, 2n ** 31n, SAFE - 47n, SAFE, 2n ** 62n, MAX]), ...[...new Set([lo + 1n, 0n, hi, -SAFE, SAFE])].map((k): Trial => ({ of: relationsWith(A, k), envs: one })),
      ...[SAFE - hi, 1n, SAFE].flatMap((k) => [calc("+", A, lit(k)), calc("-", A, lit(k)), calc("-", lit(k), A)]).map((of): Trial => ({ of, envs: one })),
      ...[...new Set([lo, 0n, hi])].filter((v) => v > MIN).map((v): Trial => ({ of: within(A, lit(v), B), envs: two })),
    ])
    const [first, ...rest] = blocks
    const beyond = [lo - 1n, hi + 1n].map((v): Case => ({ type: `=${type}0`, s: `${type}0(${v}, 0, 0, 0)`, want: "err out-of-range" }))
    return [{ ...first!, cases: [...first!.cases, ...beyond] }, ...rest]
  })
}

/** What has only a length: bytes, arrays and maps. */
function collections(): Block[] {
  const sizes = [0, 1, 2, 3, 100]
  const list = (n: number, f: (i: number) => string) => Array.from({ length: n }, (_, i) => f(i)).join(", ")
  const kinds: readonly (readonly [string, string, (n: number) => string])[] = [
    ["Bytes", "Bytes", (n) => `x"${"0a".repeat(n)}"`],
    ["Array", "(Array Int32)", (n) => `[${list(n, String)}]`],
    ["ArrayMaybe", "(Array (Maybe String))", (n) => `[${list(n, (i) => (i % 2 ? "None" : 'Some("ab")'))}]`],
    ["Map", "(Map String)", (n) => (n === 0 ? "{}" : `{ ${list(n, (i) => `k${i}: "é"`)} }`)],
  ]
  return kinds.flatMap(([name, type, write]) => {
    const [A, B] = ["a", "b"].map((k) => num(`len(${k})`, 0n, LEN, (e) => e[k as "a" | "b"]!, [], [`len(${k})`])) as [Num, Num]
    const shape: Shape = { types: `${type} ${type}`, names: "a, b", value: (e) => `${write(Number(e.a!))}, ${write(Number(e.b ?? 0n))}` }
    const [one, two] = [sizes.map((n): Env => ({ a: BigInt(n) })), pairs(sizes, sizes, (n, m): Env => ({ a: BigInt(n), b: BigInt(m) }))]
    return pack(`Of${name}`, shape, [
      ...[calc("+", A, B), calc("-", A, B), relations(A, B)].map((of) => ({ of, envs: two })), { of: A, envs: one },
      ...[2n, SAFE - 47n, SAFE].flatMap((k) => [calc("mod", A, lit(k)), calc("div", A, lit(k)), calc("+", A, lit(k)), calc("-", A, lit(k))]).map((of) => ({ of, envs: one })),
      ...[0n, 1n, 100n].map((k) => ({ of: relationsWith(A, k), envs: one })),
    ])
  })
}

/** Tags: the conditions of a named pattern on the number in them. And cases without a payload, whose conditions are of literals only. */
function tags(): Block[] {
  const D = num("d", 0n, SAFE, (e) => e.x!)
  const near = [2n, SAFE - 48n, SAFE - 47n, SAFE - 1n, SAFE]
  const envs = CAPTURES.filter((v) => v <= SAFE).map((v): Env => ({ x: v }))
  const conds = near.flatMap((k) => {
    const [r, q, s] = [calc("mod", D, lit(k)), calc("div", D, lit(k)), calc("-", D, lit(k))]
    return [...near.map((v) => compare("==", r, lit(r.at({ x: v })))), compare("==", q, lit(1n)), compare("==", s, lit(0n)), ...RELATIONS.map((rel) => compare(rel, D, lit(k))), within(D, lit(k), lit(SAFE)), among(D, [k, 0n])]
  })
  const clauses = conds.map((c, n): Block => ({
    text: `pattern numbered${n} = "T" {d: digit*1..16 in 0..${SAFE}} where ${c.text} otherwise "m0"\n\ntype Tag${n} = < >\n  by "test"\n  where tag is numbered${n} otherwise "is"\n  ok T1\n  bad T2`,
    cases: envs.flatMap((e) => ["@", "="].map((mark) => ({ type: `${mark}Tag${n}`, s: `T${e.x!}`, want: c.at(e) ? "ok" : no("m0") }))),
    conditions: 1,
  }))
  const known = constants().filter((e) => !e.wide)
  const bare = (name: string, lines: readonly string[], want: string): Block => ({
    text: `type ${name} = closed < None | Some Int32 >\n  by "test"\n  where None:\n${lines.map((l) => `    ${l},\n`).join("")}  ok None\n  bad Some(1)`,
    cases: [{ type: `=${name}`, s: "None", want }, { type: `=${name}`, s: "Some(1)", want: "ok" }], conditions: lines.length,
  })
  // One operation and its `==` each. -2^63 can't be written, so a result of it is compared as a sum.
  const written = (v: bigint) => (v === MIN ? `-${MAX} - 1` : String(v))
  const right = Array.from({ length: Math.ceil(known.length / 30) }, (_, n) => known.slice(n * 30, n * 30 + 30)).map((es, n) => bare(`Bare${n}`, es.map((e, i) => `${e.text} == ${written(e.at({}))} otherwise "m${i}"`), "ok"))
  const wrong = known.filter((e) => / mod | div /.test(e.text) && near.some((v) => e.text.startsWith(`(${v} `))).map((e, n) => bare(`Wrong${n}`, [`${e.text} == ${e.at({}) + (e.at({}) === MAX ? -1n : 1n)} otherwise "m0"`], no("m0")))
  return [...clauses, ...right, ...wrong]
}

// ── what the spec refuses ────────────────────────────────────

/** A file that doesn't load. */
const invalid = (types: string, names: string, condition: string, example: string, code = "rule-invalid"): GenFile => ({
  text: `type R = closed < R ${types} >\n  by "test"\n  where R(${names}): ${condition}\n  ok R(${example})\n  bad R(${example})\n`,
  cases: [], expect: [`load err ${code}`],
})

/** Integers that may leave 64 bits (§6.5), and operands of another kind (§6.2, §6.3, §6.6). */
function refused(): GenFile[] {
  const isDigits = `s is {x: digit*1..18 in 0..${CAPTURE}}?`
  const always = `s is {x: digit*1..18 in 0..${CAPTURE}}`
  const X = x(0n, CAPTURE)
  const len = num("len(s)", 0n, LEN, () => 0n)
  const wide = (es: readonly Num[]) => es.filter((e) => e.wide).map((e) => `${e.text} != 0`)
  const sums = (e: Num) => SIGNED.flatMap((k) => [calc("+", e, lit(k)), calc("-", e, lit(k)), calc("-", lit(k), e)])
  const products = (e: Num) => FACTORS.flatMap((k) => [calc("*", e, lit(k)), calc("*", e, lit(-k))])
  const big = SIGNED.filter((v) => v > SAFE || v < -SAFE)
  const back = [calc("-", calc("+", X, lit(MAX)), lit(MAX)), calc("+", calc("-", neg(X), lit(MAX)), lit(MAX)), calc("div", calc("*", X, lit(1024n)), lit(1024n)), neg(calc("-", lit(-MAX), lit(1n)))]
  const integers = [
    ...wide([...constants(), ...back, ...sums(len), ...products(len), ...products(calc("mod", len, lit(P53)))]).map((c) => [isDigits, c]),
    ...wide([...sums(X), ...products(X)]).map((c) => [always, c]),
    ...wide(big.flatMap((d) => [...sums(orElse(X, d)), ...products(orElse(X, d))])).map((c) => [isDigits, c]),
    ...[`${MAX + 1n} > 0`, `-${MAX + 1n} < 0`, `len(s) < ${MAX + 1n}`, `len(s) in 0..${MAX + 1n}`, `(x ?? ${MAX + 1n}) > 0`, `(x ?? -${MAX + 1n}) < 0`].map((c) => [isDigits, c]),
  ].map(([is, c]) => invalid("String", "s", `${is}, ${c}`, '""'))
  const arg = wide([...sums(a), ...products(a), neg(a), calc("+", a, b), calc("-", a, b)]).map((c) => invalid("Int64 Int64", "a, b", c, "0, 0"))
  const kinds = COMPARED.flatMap(({ name }) => [
    ...["p + 1 > 0", "p - q == 0", "p * 2 > 0", "p div 2 == 0", "p mod 2 == 0", "-p < 0", "len(p) == 0", 'p == "a"', 'p in {"a"}', "p in 0..q", "p == 1 + 1", "p == (1)", "p == len(\"a\")", "has(p)", "(p ?? 0) == 0", "p and p == 1", "not p", "p is \"a\"", "p < 1 - 0"],
    ...(name === "Decimal" ? [] : ["p == 0.5", "p in 0..0.5", "p in {1, 0.5}", "0.5 < p"]),
    ...(name === "Float64" ? [`p < ${P53 + 1n}`, `p in {${P53 + 1n}}`, `p in -${P53 + 1n}..0`] : name === "Float32" ? [`p < ${2n ** 24n + 1n}`, `p in {-${2n ** 24n + 1n}}`, `p in 0..${2n ** 24n + 1n}`] : []),
  ].map((c) => invalid(`${name} ${name}`, "p, q", c, "0, 0")))
  const mixed = pairs(COMPARED, [...COMPARED.map((c) => c.name), "Int64", "UInt32"], (c, other) => (c.name === other ? [] : [invalid(`${c.name} ${other}`, "p, q", "p == q", "0, 0")])).flat()
  const integer = ["a div 0 == 0", "a mod 0 == 0", "a div -2 == 0", "a mod -2 == 0", "a mod (2) == 0", "a div b == 0", "a mod b == 0", "a * b == 0", "a * (1) == 0", "a == 1.0", "a == 0.5", "a in {0.5}", "a in 0..0.5", 'a == "1"', 'a in {1, "1"}', "len(a) == 1", "has(a)", "(a ?? 1) == 1", "a", "not a", "a and a == 1", "a or a == 1", "(if a then 1 else 2) == 1", 'a is "1"', "(if a == 1 then 1 else 1 < 2) == 1"]
    .flatMap((c) => ["Int8", "UInt32", "Int64"].map((t) => invalid(`${t} ${t}`, "a, b", c, "0, 0")))
  const text = ['t < "a"', 't <= "a"', 't > "a"', 't >= "a"', 't in "a".."b"', "t == 1", "t in {1}", 't in {"a", 1}', 't + "a" == "a"', "-t == 1", "t div 2 == 1", "has(t)", '(t ?? "a") == "a"', "t", "len(t) == \"1\"", 'len("a") == "a"', "t == u"]
    .map((c) => invalid("String Bytes", "t, u", c, '"", x""'))
  const captures = ["x == 1", "x > 0", "x + 1 == 1", 'x == "1"', "x in {1}", "(x ?? \"a\") == \"a\"", "(x ?? 0.5) == 1", "len(x) == 1", "x"].map((c) => invalid("String", "s", `${isDigits}, ${c}`, '""'))
    .concat(['c == "a"', '(c ?? 1) == 1', "len(c) == 1", 'c in {"a"}'].map((c) => invalid("String", "s", `s is {c: lower*2}?, ${c}`, '""')))
  const measured = (["Bytes", "(Array Int32)", "(Map Int32)"] as const).flatMap((t) => ["a == b", "a != b", "a < b", "a == 1", 'a == "a"', "a in {1}", "a in 0..1", "a + 1 == 1", "a", "has(a)", 'a is "a"', "len(len(a)) == 1"].map((c) => invalid(`${t} ${t}`, "a, b", c, t === "Bytes" ? 'x"", x""' : t === "(Array Int32)" ? "[], []" : "{}, {}")))
  const other = (["Bool", "(Maybe Int32)", "Any"] as const).map((t) => invalid(t, "a", "1 < 2", t === "Bool" ? "True" : t === "Any" ? "1" : "None"))
  const range = [`{x: digit*1..18 in 1..0}`, `{x: digit*1..18 in 0..${MAX + 1n}}`, `{x: digit*1..18 in 0..${MAX} + 1}`, `{x: digit*1..18 in ${SAFE}..${SAFE - 1n}}`, "{x: digit*1..18 in 0..0.5}", '{x: digit*1..18 in 0.."a"}', "{x: digit*1..18 in 0..1 div 0}"].map((p) => invalid("String", "s", `s is ${p}`, '"1"'))
  return [...integers, ...arg, ...kinds, ...mixed, ...integer, ...text, ...captures, ...measured, ...other, ...range, invalid("String", "s", "s is {x: digit*19 in 0..9}", '"1"', "rule-too-large")]
}

// ── the files ────────────────────────────────────────────────

export interface RuleList {
  readonly files: readonly GenFile[]
  /** By part, for the log: types, conditions and cases. */
  readonly parts: readonly { readonly name: string; readonly types: number; readonly conditions: number; readonly cases: number }[]
  readonly refused: number
}

const PARTS: Readonly<Record<string, () => readonly Block[]>> = { captured, argued, defaults, literals, roundabout, sets, lengths, ranges, texts, comparedOnly, widths, collections, tags }
/** Types to a file: enough that files are few, and few enough that a file is quick to run alone. */
const PER_FILE = 12

export function ruleList(): RuleList {
  const parts = Object.entries(PARTS).map(([name, make]) => ({ name, blocks: make() }))
  const files = parts.flatMap(({ name, blocks }) =>
    Array.from({ length: Math.ceil(blocks.length / PER_FILE) }, (_, n) => blocks.slice(n * PER_FILE, (n + 1) * PER_FILE)).map((some): GenFile => {
      const cases = some.flatMap((t) => t.cases)
      const head = name === "texts" ? ['chars any_char = alnum | "\\"" | "\\\\" | "\\u{a0}".."\\u{10ffff}"'] : []
      return { text: [...head, ...some.map((t) => t.text)].join("\n\n") + "\n", cases: cases.map(({ type, s }) => ({ type, s })), expect: ["load ok", ...cases.map((c, i) => `${i} ${c.want}`)] }
    }))
  const no = refused()
  return {
    files: [...files, ...no],
    parts: parts.map(({ name, blocks }) => ({ name, types: blocks.length, conditions: blocks.reduce((n, t) => n + t.conditions, 0), cases: blocks.reduce((n, t) => n + t.cases.length, 0) })),
    refused: no.length,
  }
}

/** How a runner's lines for a file (without the file's number) differ from what the list says, or undefined: how many, and the first. */
export function differs(f: GenFile, lines: readonly string[]): { readonly at: number; readonly count: number } | undefined {
  const wrong = Array.from({ length: Math.max(f.expect!.length, lines.length) }, (_, i) => i).filter((i) => lines[i] !== f.expect![i])
  return wrong.length === 0 ? undefined : { at: wrong[0]!, count: wrong.length }
}

/** Only the type and the condition of line `at` of a file (its first line is the file's), smaller and smaller: the last that still fails is the finding. */
export function smaller(f: GenFile, at: number): GenFile[] {
  const tried = f.cases[at - 1]
  if (tried === undefined) return []
  const name = tried.type.replace(/^[@=]/, "")
  const want = f.expect![at]!.replace(/^\d+ /, "")
  const only = (blocks: readonly string[]): GenFile => ({ text: blocks.join("\n\n") + "\n", cases: [tried], expect: ["load ok", `0 ${want}`] })
  const blocks = f.text.trimEnd().split("\n\n").filter((t) => t.startsWith(`type ${name} `) || (!t.startsWith("type ") && (!/^pattern /.test(t) || f.text.includes(`type ${name} = < >`))))
  // The condition that the value picks, second to last of its arguments.
  const picked = /, (\d+), -?\d+\)$/.exec(tried.s)?.[1]
  const alone = blocks.map((t) => t.split("\n").filter((l) => !/ otherwise "m\d+",$/.test(l) || l.endsWith(`"m${picked}",`)).join("\n"))
  return picked === undefined ? [only(blocks)] : [only(blocks), only(alone)]
}
