/**
 * Worst-case rules files for the differential rule fuzz (rule-diff.ts): rules
 * at or just past the limits of spec/rules.md §7, in every place where they
 * can stand, with texts of thousands of characters in the cases, to catch
 * cost bugs that every engine shares (a shared bug looks like agreement).
 * Their verdicts still come from comparing the runners; the oracle of their
 * own is rule-diff.ts's time limit.
 *
 * One category per file:
 * - `fn-cond`, `fn-range`, `fn-named`, `fn-tag`, `fn-unused`: doubling and
 *   tripling function chains (`fn f_i(x) = f_(i−1)(x) + f_(i−1)(x)`, about 2^k
 *   nodes after inlining), near and far past the node limit, in a condition,
 *   a capture range's ends, a named pattern's conditions, a tag clause, and
 *   as the argument of a parameter the body doesn't use;
 * - `fn-kinds`: a chain of functions reordering arguments of three kinds
 *   (the kind step's blow-up: a parameter's kind is fixed at its first call);
 * - `pat-1024`, `pat-256`: patterns at the 1024-position limit, and at the
 *   256-position limit with captures, with many live states (overlapping
 *   character sets, alternations of stars, coprime cycles), some ambiguous;
 * - `nest-128`, `deep-text`: nesting at 128, and text nested near and past
 *   the 2000-level reading cap (§7.7), up to 100,000 levels;
 * - `op-chain`: chains of thousands of operators, set items, sequence and
 *   alternation items, character set items, and long literals;
 * - `examples-64`: 64 examples of each kind, or 65;
 * - `many-defs`: hundreds or thousands of functions, named patterns,
 *   character sets and types.
 */
import type { GenFile, Rng } from "./rule-gen.ts"

export const HOSTILE = ["fn-cond", "fn-range", "fn-named", "fn-tag", "fn-unused", "fn-kinds", "pat-1024", "pat-256", "nest-128", "deep-text", "op-chain", "examples-64", "many-defs"] as const
export type Category = (typeof HOSTILE)[number]

interface Case { readonly type: string; readonly s: string }
/** A file being written: its definitions in order, its cases, the number of the next message. */
interface File { readonly r: Rng; readonly defs: string[]; readonly cases: Case[]; msg: number }

const otherwise = (f: File, cond: string) => `${cond} otherwise "m${f.msg++}"`
const repeat = (n: number, f: (i: number) => string, sep = "") => Array.from({ length: n }, (_, i) => f(i)).join(sep)

/** `type NAME = closed < NAME String >` with one clause of `conds`, each with a message of its own, and its cases. */
function stringType(f: File, name: string, conds: readonly string[], texts: readonly string[]): void {
  f.defs.push(`type ${name} = closed < ${name} String >\n  by "hostile"\n  where ${name}(s):\n    ${conds.map((c) => otherwise(f, c)).join(",\n    ")}\n  ok ${name}("a")\n  bad ${name}("")`)
  for (const s of texts) f.cases.push({ type: name, s })
}

/** `type NAME = < >` with a tag clause, and its cases: tags without payload (`@NAME`). */
function tagType(f: File, name: string, pattern: string, tags: readonly string[]): void {
  f.defs.push(`type ${name} = < >\n  by "hostile"\n  where ${otherwise(f, `tag is ${pattern}`)}\n  ok A\n  bad B`)
  for (const s of tags) f.cases.push({ type: `@${name}`, s })
}

// ── texts ────────────────────────────────────────────────────

const text = (r: Rng, alphabet: string, n: number) => repeat(n, () => alphabet[r.int(alphabet.length)]!)
/** Thousands of characters: what matching costs is in the length. */
const longLength = (r: Rng) => r.pick([1000, 2000, 4000, 8000])
/** Short texts of `alphabet` and two long ones. */
const texts = (r: Rng, alphabet: string): string[] => ["", alphabet[0]!, text(r, alphabet, 3), text(r, alphabet, 20), text(r, alphabet, longLength(r)), text(r, alphabet, longLength(r))]
const digitTexts = (r: Rng): string[] => ["0", "7", "42", "999", "1000", "", "12a", text(r, "0123456789", longLength(r))]
const tags = (r: Rng, rest: string): string[] => ["A", "B", "a", "", `A${text(r, rest, 2)}`, `Z${text(r, rest, 3)}`, `A${text(r, rest, longLength(r))}`, `${text(r, "ABC", 1)}${text(r, rest, longLength(r))}`]

// ── function chains ──────────────────────────────────────────

const FANS = ["double", "triple", "if", "swap", "unused", "bool"] as const
type Fan = (typeof FANS)[number]
const INT_FANS: readonly Fan[] = ["double", "triple", "if", "swap", "unused"]
/** Chain lengths: just under and over the node limit for doubling and tripling, and far past it (also past the nesting limit). */
const depth = (r: Rng) => r.pick([7, 8, 9, 10, 11, 12, 12, 13, 14, 16, 30, 60, 127, 129, 1000])

interface Chain { readonly defs: readonly string[]; readonly call: (arg: string) => string; readonly bool: boolean }

/**
 * Functions `p1 … pk`, each calling the one before two or three times, so
 * that `pk`'s call has about 2^k or 3^k nodes after inlining: `double`
 * (`+`), `triple` (`+` and `-`, whose value stays its argument), `if`
 * (three calls in an `if`), `swap` (two parameters, swapped in one call),
 * `unused` (the parameter is never used: the argument counts at each call
 * that drops it), `bool` (`and`, a condition).
 */
function chain(r: Rng, p: string, k: number, fan: Fan = r.pick(FANS)): Chain {
  const c = (i: number, args = "x") => `${p}${i - 1}(${args})`
  const step = (i: number): string => {
    switch (fan) {
      case "double": case "unused": return `${c(i)} + ${c(i)}`
      case "triple": return `${c(i)} + ${c(i)} - ${c(i)}`
      case "if": return `if ${c(i)} > 0 then ${c(i)} else ${c(i)}`
      case "swap": return `${c(i, "x, y")} - ${c(i, "y, x")}`
      case "bool": return `${c(i)} and ${c(i)}`
    }
  }
  const params = fan === "swap" ? "x, y" : "x"
  const base = { double: "x", triple: "x", if: "x", swap: "x - y", unused: "1", bool: "x > 0" }[fan]
  const defs = [`fn ${p}1(${params}) = ${base}`, ...Array.from({ length: k - 1 }, (_, i) => `fn ${p}${i + 2}(${params}) = ${step(i + 2)}`)]
  return { defs, call: (arg) => `${p}${k}(${fan === "swap" ? `${arg}, 1` : arg})`, bool: fan === "bool" }
}

/** A condition on the chain's call with `arg`. */
const chainCond = (r: Rng, ch: Chain, arg: string) => (ch.bool ? ch.call(arg) : `${ch.call(arg)} ${r.pick([">=", "<", "!=", "=="])} ${r.int(10)}`)

function fnCond(f: File): void {
  const { r } = f
  const ch = chain(r, "f", depth(r))
  f.defs.push(...ch.defs)
  const cond = chainCond(r, ch, "len(s)")
  stringType(f, "T0", r.pick([[cond], [`s is lower*`, cond], [`len(s) > 0`, `(if ${chainCond(r, ch, "len(s)")} then 1 else 0) == 1`], [`s is {x: lower*} "!"?`, chainCond(r, ch, "len(x)")]]), texts(r, "abc!"))
}

function fnRange(f: File): void {
  const { r } = f
  const ch = chain(r, "f", depth(r), r.pick(INT_FANS))
  f.defs.push(...ch.defs)
  const [lo, hi] = r.pick([[ch.call("0"), "999"], ["0", ch.call("1")], [ch.call("0"), ch.call("1")], ["0", `${ch.call("1")} + 5`]])
  const cap = `{d: digit*1..3 in ${lo}..${hi}}`
  switch (r.int(3)) {
    case 0: return stringType(f, "T0", [`s is ${cap}`, `d >= 0`], digitTexts(r))
    case 1:
      f.defs.push(`pattern q = ${cap}`)
      return stringType(f, "T0", [`s is ${r.pick(["q", `q "-" q`, `"<" q ">"`])}`], [...digitTexts(r), "1-2", "<7>", "999-999"])
    default: return tagType(f, "C0", `upper ${cap}`, tags(r, "0123456789"))
  }
}

function fnNamed(f: File): void {
  const { r } = f
  const ch = chain(r, "f", depth(r))
  f.defs.push(...ch.defs, `pattern q = {x: lower*1..}\n  where ${otherwise(f, chainCond(r, ch, "len(x)"))}`)
  if (r.chance(0.3)) f.defs.push(`pattern q2 = q "!"`)
  const use = f.defs.at(-1)!.startsWith("pattern q2") ? "q2" : r.pick(["q", `q "-" q`, `q | digit*1..`, `"<" q ">"`])
  stringType(f, "T0", r.chance(0.15) ? [`s is lower*`] : [`s is ${use}`], [...texts(r, "abc-"), "ab!", "a-b", "<abc>", "123"])
}

function fnTag(f: File): void {
  const { r } = f
  const ch = chain(r, "f", depth(r))
  f.defs.push(...ch.defs)
  if (r.chance(0.6) || ch.bool) {
    f.defs.push(`pattern q = {x: lower*1..}\n  where ${otherwise(f, chainCond(r, ch, "len(x)"))}`)
    return tagType(f, "C0", r.pick(["upper q", "upper q digit?", "(upper q | upper digit*1..)"]), tags(r, "abc"))
  }
  tagType(f, "C0", `upper {d: digit*1..3 in 0..${ch.call("1")}}`, tags(r, "0123456789"))
}

function fnUnused(f: File): void {
  const { r } = f
  const ch = chain(r, "f", depth(r))
  f.defs.push(...ch.defs)
  const big = ch.call("len(s)")
  switch (r.int(5)) {
    case 0:
      f.defs.push(`fn u(a) = 1 > 0`)
      return stringType(f, "T0", [`u(${big})`], texts(r, "ab"))
    case 1:
      f.defs.push(`fn u(a, b) = b > 0`)
      return stringType(f, "T0", [`u(${big}, len(s))`], texts(r, "ab"))
    case 2:
      // `w` passes its parameter to one `u` doesn't use: the argument counts there.
      f.defs.push(`fn u(a) = 1 > 0`, `fn w(a) = u(a) and u(a)`)
      return stringType(f, "T0", [`w(${big})`], texts(r, "ab"))
    case 3: {
      const dropped = chain(r, "g", depth(r), "unused")
      f.defs.push(...dropped.defs)
      return stringType(f, "T0", [`${dropped.call(big)} > 0`], texts(r, "ab"))
    }
    default:
      f.defs.push(`fn v(a) = 7`)
      return stringType(f, "T0", [`s is {d: digit*1..3 in 0..v(${ch.call("1")})}`], digitTexts(r))
  }
}

/**
 * A chain of functions reordering arguments of different kinds,
 * `fn f_i(a1, …, ap) = f_(i−1)(a2, a1, a3, …, ap) and f_(i−1)(a2, …, ap, a1)`,
 * with p of 5 to 12 and 10 to 40 links, called with a text, an integer and a
 * `Float64` binder name: checking kinds per call is exponential in the chain.
 * A parameter takes one kind, fixed at its first call (§6.4), so with mixed
 * kinds it is `rule-invalid`, at once; with one kind it loads, or is too
 * large. Tested through `=T` lines, whole values.
 */
function fnKinds(f: File): void {
  const { r } = f
  const [p, k] = [5 + r.int(8), 10 + r.int(31)]
  const params = Array.from({ length: p }, (_, i) => `a${i + 1}`)
  const call = (i: number, args: readonly string[]) => `f${i}(${args.join(", ")})`
  const swapped = [params[1]!, params[0]!, ...params.slice(2)]
  const rotated = [...params.slice(1), params[0]!]
  // The innermost body: no parameter used, or one compared with itself (its kind matters there).
  const base = r.pick(["1 > 0", "a1 == a1", "a1 != a2 or 1 > 0"])
  f.defs.push(`fn f1(${params.join(", ")}) = ${base}`, ...Array.from({ length: k - 1 }, (_, i) => `fn f${i + 2}(${params.join(", ")}) = ${call(i + 1, swapped)} and ${call(i + 1, rotated)}`))
  const kinds = r.pick([["s", "len(s)", "x"], ["s", "len(s)", "x"], ["len(s)"], ["x"]])
  const args = params.map((_, i) => kinds[i % kinds.length]!)
  f.defs.push(`type T = closed < T String Float64 >\n  by "hostile"\n  where T(s, x):\n    ${otherwise(f, call(k, args))}\n  ok T("a", 1.0)\n  bad T("", 1.0)`)
  for (const v of [`T("a", 1.0)`, `T("", -2.5)`, `T("${text(r, "ab", longLength(r))}", 0.0)`]) f.cases.push({ type: "=T", s: v })
}

// ── patterns at the position limits ──────────────────────────

const PRIMES = [2, 3, 5, 7, 11, 13, 17, 19, 23, 29, 31, 37, 41, 43, 47, 53, 59, 61, 67, 71, 73, 79, 83, 89]
const TERMINATORS = "ABCDEFGHIJKLMNOPQRSTUVWX"
/** A broad character set, its alphabet, and narrower sets inside it with theirs. */
const BROAD = { set: "alnum", chars: "abmxz019ABZ" }
const NARROW: readonly { readonly set: string; readonly chars: string; readonly not: string }[] = [
  { set: "lower", chars: "abmxz", not: "0A" }, { set: "upper", chars: "ABZ", not: "a0" }, { set: "digit", chars: "019", not: "aZ" },
  { set: '"a".."m"', chars: "abm", not: "xz0" }, { set: '"0".."5"', chars: "05", not: "9a" }, { set: "alpha", chars: "abzAZ", not: "019" },
  { set: '"x".."z"', chars: "xz", not: "a0" }, { set: '"A".."F"', chars: "AF", not: "Za" },
]
const PUNCT = "!?.,;:#%&+=@~^"

/**
 * A pattern of `budget` positions, or one over with `over`, and texts for it
 * (matching, nearly matching, long), with captures when `caps` (the 256 limit).
 */
interface Pat { readonly text: string; readonly cases: readonly string[] }

/** `(a|b)* "a" (a|b)×m "b"…`: unambiguous (the tail's length places the `a`), with a live state for every place it may be. */
function tailPattern(r: Rng, budget: number, caps: boolean): Pat {
  const m = caps ? 126 : 510
  const pad = budget - 3 - 2 * m
  const tail = caps ? `("a" | "b")*126` : `(("a" | "b")*255)*2`
  const text_ = caps ? `{x: ("a" | "b")*} "a" {y: ${tail}} "b"*${pad}` : `("a" | "b")* "a" ${tail} "b"*${pad}`
  const yes = (n: number) => `${text(r, "ab", n)}a${text(r, "ab", m)}${"b".repeat(pad)}`
  const no = (n: number) => `${text(r, "ab", n)}b${text(r, "ab", m)}${"b".repeat(pad)}`
  return { text: text_, cases: [yes(0), yes(5), no(5), yes(longLength(r)), no(longLength(r)), text(r, "ab", longLength(r))] }
}

/** Branches `("a"*p)* T` for primes p and distinct terminators: every cycle is live on a text of `a`s. */
function coprimePattern(r: Rng, budget: number, caps: boolean): Pat {
  const primes: number[] = []
  let used = 0
  for (const p of PRIMES) {
    if (used + p + 1 > budget - 2) break
    primes.push(p)
    used += p + 1
  }
  const pad = budget - used - 1
  const branch = (p: number, i: number) => (caps ? `{x${i}: ("a"*${p})*} "${TERMINATORS[i]}"` : `("a"*${p})* "${TERMINATORS[i]}"`)
  const text_ = [...primes.map(branch), `"c"*${pad} "Z"`].join(" | ")
  const i = r.int(primes.length)
  const p = primes[i]!
  const n = longLength(r)
  return { text: text_, cases: [`${"a".repeat(p * 3)}${TERMINATORS[i]}`, `${"a".repeat(p * 3 + 1)}${TERMINATORS[i]}`, `${"c".repeat(pad)}Z`, `${"a".repeat(n - (n % p))}${TERMINATORS[i]}`, `${"a".repeat(n)}${r.pick([...TERMINATORS])}`, "a".repeat(n)] }
}

/**
 * Branches `alnum* N_i alnum×m_i T_i`, `N_i` narrower than `alnum`: the
 * terminator picks the branch and the tail's length places `N_i`, so it is
 * unambiguous, with up to m_i live states in every branch on any text.
 */
function starsPattern(r: Rng, budget: number, caps: boolean): Pat {
  const k = 4 + r.int(5)
  const each = Math.floor(budget / k)
  const ms = Array.from({ length: k }, (_, i) => Math.min(255, (i === k - 1 ? budget - each * (k - 1) : each) - 3))
  const ns = ms.map((_, i) => NARROW[i % NARROW.length]!)
  const branch = (m: number, i: number) =>
    caps ? `{x${i}: ${BROAD.set}*} ${ns[i]!.set} {y${i}: ${BROAD.set}*${m}} "${PUNCT[i]}"` : `${BROAD.set}* ${ns[i]!.set} ${BROAD.set}*${m} "${PUNCT[i]}"`
  const i = r.int(k)
  const t = (n: number, hit: boolean) => `${text(r, BROAD.chars, n)}${text(r, hit ? ns[i]!.chars : ns[i]!.not, 1)}${text(r, BROAD.chars, ms[i]!)}${PUNCT[i]}`
  return { text: ms.map(branch).join(" | "), cases: [t(0, true), t(3, false), t(longLength(r), true), t(longLength(r), false), text(r, BROAD.chars, longLength(r))] }
}

/** `{x: alnum*} {y: digit×n} "."`: the boundary between the captures may be at any of n places. */
function overlapPattern(r: Rng, budget: number): Pat {
  const n = Math.min(255, budget - 2)
  const pad = budget - 2 - n
  const t = (k: number) => `${text(r, BROAD.chars, k)}${text(r, "0123456789", n)}${"-".repeat(pad)}.`
  return { text: `{x: ${BROAD.set}*} {y: digit*${n}} ${pad > 0 ? `"-"*${pad} ` : ""}"."`, cases: [t(0), t(longLength(r)), `${text(r, "0123456789", longLength(r))}.`, text(r, BROAD.chars, longLength(r))] }
}

/** Many captures, each of a fixed length, after a star: every live path has its own offsets for all of them. */
function manyCapsPattern(r: Rng, budget: number): Pat {
  const n = Math.min(31, Math.floor((budget - 3) / 8))
  const pad = budget - 3 - 8 * n
  const yes = (k: number) => `${text(r, "ab", k)}a${text(r, "ab", 4 * n)}${"b".repeat(pad)}`
  return { text: `{c0: ("a" | "b")*} "a" ${repeat(n, (i) => `{c${i + 1}: ("a" | "b")*4}`, " ")}${pad > 0 ? ` "b"*${pad}` : ""}`, cases: [yes(0), yes(longLength(r)), text(r, "ab", longLength(r))] }
}

/** Ambiguous at the position limit: what loading costs (quadratic in the positions at most, §9.6). */
function ambiguousPattern(r: Rng, budget: number, caps: boolean): Pat {
  const pick = r.pick([
    `("a" | "b")* (("a" | "b")*0..${Math.floor((budget - 3) / 4)})*2 "b"`,
    `("a"*0..${Math.min(255, Math.floor(budget / 4))})*4 "a"*${Math.max(0, budget - 4 * 255)}`,
    `(${BROAD.set} | lower)* ${BROAD.set}*${Math.min(255, budget - 2)}`,
    `${PRIMES.slice(0, 12).map((p) => `("a"*${p})*`).join(" | ")}`,
  ])
  return { text: caps ? `{x: ${pick}}` : pick, cases: ["", "a", text(r, "ab", longLength(r))] }
}

function positions(f: File, limit: 1024 | 256): void {
  const { r } = f
  const budget = limit + (r.chance(0.25) ? 1 : 0)
  const caps = limit === 256
  const family = r.chance(0.15) ? ambiguousPattern : r.pick([tailPattern, coprimePattern, starsPattern, ...(caps ? [overlapPattern, manyCapsPattern] : [])])
  const p = family(r, budget, caps)
  const named = r.chance(0.2)
  if (named) f.defs.push(`pattern q = ${p.text}`)
  stringType(f, "T0", [`s is ${named ? "q" : p.text}`, ...(caps ? [`len(s) >= 0`] : [])], p.cases)
  // Through a tag clause too, now and then: a tag starts with an upper case letter, one position more.
  if (!caps && r.chance(0.2)) {
    const t = family(r, budget - 1, false)
    tagType(f, "C0", `upper (${t.text})`, t.cases.map((s) => `A${s}`))
  }
}

// ── nesting ──────────────────────────────────────────────────

/** Nesting of 127, 128 or 129 levels, in a pattern, an expression, a call, a capture range, a named pattern chain. */
function nest128(f: File): void {
  const { r } = f
  const n = 126 + r.int(4)
  // Captures are numbered by their condition: no name is bound twice in a clause.
  const forms = [
    () => `s is ${"(".repeat(n)}lower*${")".repeat(n)}`,
    () => `len(s) > ${"(".repeat(n)}0${")".repeat(n)}`,
    () => `${"not ".repeat(n)}(len(s) > 0)`,
    () => `len(s) > ${"- ".repeat(n)}len(s)`,
    // In parentheses: an `else` takes the rest of the expression, `>= 0` included.
    () => `(${"if len(s) > 0 then 1 else ".repeat(n)}0) >= 0`,
    (i: number) => `s is {d${i}: digit*1..3 in 0..${"(".repeat(n)}999${")".repeat(n)}}`,
    (i: number) => `s is {x${i}: ${"(".repeat(n - 1)}lower*${")".repeat(n - 1)}}`,
    () => `${"g(".repeat(n)}len(s)${")".repeat(n)} >= 0`,
  ]
  const conds = Array.from({ length: 1 + r.int(3) }, (_, i) => r.pick(forms)(i))
  if (conds.some((c) => c.startsWith("g("))) f.defs.push(`fn g(x) = x`)
  if (r.chance(0.3)) {
    f.defs.push(`pattern q0 = lower*`, ...Array.from({ length: n }, (_, i) => `pattern q${i + 1} = q${i}`))
    conds.push(`s is q${n}`)
  }
  stringType(f, "T0", conds, texts(r, "abc"))
}

/** Text nested near and far past the 2000 levels a binding may stop reading at (§7.7): it must not overflow its stack. */
function deepText(f: File): void {
  const { r } = f
  const n = r.pick([1999, 2000, 2001, 2500, 5000, 20000, 100000])
  const cond = r.pick([
    () => `s is ${"(".repeat(n)}"a"${")".repeat(n)}`,
    () => `len(s) > ${"(".repeat(n)}0${")".repeat(n)}`,
    () => `${"not ".repeat(n)}(len(s) > 0)`,
    () => `len(s) > ${"- ".repeat(n)}1`,
    () => `(${"if len(s) > 0 then 1 else ".repeat(n)}0) >= 0`,
    () => `len(s) > ${"(".repeat(n)}1 + ${"(".repeat(n)}2${")".repeat(n)}${")".repeat(n)}`,
    () => `s is ${"(".repeat(n)}("a" | ${"(".repeat(n)}"b"${")".repeat(n)})${")".repeat(n)}`,
    () => `s is {d: digit in 0..${"(".repeat(n)}9${")".repeat(n)}}`,
  ])()
  if (r.chance(0.3)) {
    // In a named pattern or a function, where it is defined, instead.
    if (cond.startsWith("s is ")) {
      f.defs.push(`pattern q = ${cond.slice(5)}`)
      return stringType(f, "T0", [`s is lower*`], texts(r, "ab"))
    }
    f.defs.push(`fn h(x) = ${cond.replaceAll("len(s)", "x")}`)
    return stringType(f, "T0", [`h(len(s))`], texts(r, "ab"))
  }
  stringType(f, "T0", [cond], texts(r, "ab"))
}

// ── chains of operators and items ────────────────────────────

/** Chains of thousands of operators and items, at the node limit, just over it, and far past it (they must be read without recursing per operator). */
function opChain(f: File): void {
  const { r } = f
  const t = r.pick([1000, 1023, 1024, 2046, 2047, 4093, 4094, 10000, 100000])
  const two = 26 * 26
  const pair = (i: number) => String.fromCharCode(97 + Math.floor(i / 26) % 26, 97 + (i % 26))
  const forms: (() => void)[] = [
    () => stringType(f, "T0", [`len(s)${" + -1".repeat(t)} < 0`], texts(r, "ab")),
    () => stringType(f, "T0", [`len(s)${" + len(s)".repeat(t)} >= 0`], texts(r, "ab")),
    () => stringType(f, "T0", [`len(s) > 0${" and len(s) > 0".repeat(Math.floor(t / 4))}`], texts(r, "ab")),
    () => stringType(f, "T0", [`len(s) < 0${" or len(s) < 0".repeat(Math.floor(t / 4))} or len(s) >= 0`], texts(r, "ab")),
    () => stringType(f, "T0", [`len(s)${" * 1".repeat(t)} >= 0`], texts(r, "ab")),
    () => stringType(f, "T0", [`len(s)${" - 1 + 1".repeat(t >> 1)} >= 0`], texts(r, "ab")),
    () => stringType(f, "T0", [`len(s) in {${repeat(t, (i) => String(i), ", ")}}`], texts(r, "ab")),
    () => stringType(f, "T0", [`s is ${repeat(t, () => "lower", " ")}`], [text(r, "abc", t), text(r, "abc", t - 1), text(r, "abc", longLength(r))]),
    () => stringType(f, "T0", [`s is ${repeat(Math.min(t, two), (i) => `"${pair(i)}"`, " | ")}`], ["aa", "zz", "ab", "a", text(r, "ab", longLength(r))]),
    () => stringType(f, "T0", [`s is ${repeat(t, () => '"a"', " | ")}`], ["a", "b"]),
    () => stringType(f, "T0", [`s is "${"a".repeat(t)}"`], ["a".repeat(t), "a".repeat(t + 1), "a".repeat(longLength(r))]),
    () => {
      f.defs.push(`chars k = ${repeat(t, (i) => `"${String.fromCodePoint(0x4e00 + (i % 20000))}"`, " | ")}`)
      stringType(f, "T0", [`s is k*`], [text(r, "一丁七", longLength(r)), "a"])
    },
  ]
  r.pick(forms)()
}

// ── examples and definitions ─────────────────────────────────

/** 64 examples of each kind (or 65 of one), on a few types; examples are checked for their shape, not run. */
function examples64(f: File): void {
  const { r } = f
  for (let k = 1 + r.int(4); k > 0; k--) {
    const name = `T${k}`
    const [oks, bads] = r.pick([[64, 64], [65, 64], [64, 65], [1, 64], [64, 1]])
    const value = () => `${name}("${text(r, "abc", r.pick([1, 10, 200, 1000]))}")`
    f.defs.push(`type ${name} = closed < ${name} String >\n  by "hostile"\n  where ${name}(s):\n    ${otherwise(f, "s is lower*")}\n  ${repeat(oks, () => `ok ${value()}`, "\n  ")}\n  ${repeat(bads, () => `bad ${value()}`, "\n  ")}`)
    for (const s of texts(r, "abc")) f.cases.push({ type: name, s })
  }
  if (r.chance(0.3)) f.defs.push(`type C0 = < >\n  by "hostile"\n  where ${otherwise(f, "tag is upper lower*")}\n  ${repeat(64, () => `ok A${text(r, "abc", 5)}`, "\n  ")}\n  ${repeat(64, () => `bad Z9${text(r, "abc", 5)}`, "\n  ")}`)
}

/** Hundreds or thousands of definitions: functions in a tree, named patterns, a chain of character sets, types. */
function manyDefs(f: File): void {
  const { r } = f
  const n = r.pick([100, 300, 1000, 3000])
  switch (r.int(4)) {
    case 0: {
      // A tree of functions, each calling two more, defined before: `h0` reaches every one, so none is unused.
      const body = (i: number) => [2 * i + 1, 2 * i + 2].filter((c) => c < n).map((c) => `h${c}(x)`).join(" + ") || `x + ${i}`
      f.defs.push(...Array.from({ length: n }, (_, j) => n - 1 - j).map((i) => `fn h${i}(x) = ${body(i)}`))
      return stringType(f, "T0", [`h0(len(s)) >= 0`], texts(r, "ab"))
    }
    case 1: {
      // Named patterns with distinct prefixes, a few hundred of them in one alternation.
      f.defs.push(...Array.from({ length: n }, (_, i) => `pattern q${i} = "w${i}-" lower*`))
      const used = Math.min(n, r.pick([50, 150, 300]))
      return stringType(f, "T0", [`s is ${repeat(used, (i) => `q${i}`, " | ")}`], [`w0-abc`, `w${used - 1}-${text(r, "ab", longLength(r))}`, `w${used}-a`, "w-"])
    }
    case 2: {
      // A chain of character sets, each naming the one before.
      f.defs.push(`chars k0 = "a"`, ...Array.from({ length: n - 1 }, (_, i) => `chars k${i + 1} = k${i} | "${String.fromCodePoint(0x4e00 + i)}"`))
      return stringType(f, "T0", [`s is k${n - 1}*`], [text(r, "a一丁", longLength(r)), "b"])
    }
    default: {
      // Many types, each with a clause and a few cases.
      for (let i = 0; i < Math.min(n, 1000); i++) {
        f.defs.push(`type T${i} = closed < T${i} String >\n  by "hostile"\n  where T${i}(s):\n    ${otherwise(f, `s is "${i}" lower*`)}\n  ok T${i}("${i}a")\n  bad T${i}("")`)
        if (i % 10 === 0) f.cases.push({ type: `T${i}`, s: `${i}${text(r, "ab", 50)}` })
      }
    }
  }
}

// ── files ────────────────────────────────────────────────────

const GENERATORS: Readonly<Record<Category, (f: File) => void>> = {
  "fn-cond": fnCond,
  "fn-range": fnRange,
  "fn-named": fnNamed,
  "fn-tag": fnTag,
  "fn-unused": fnUnused,
  "fn-kinds": fnKinds,
  "pat-1024": (f) => positions(f, 1024),
  "pat-256": (f) => positions(f, 256),
  "nest-128": nest128,
  "deep-text": deepText,
  "op-chain": opChain,
  "examples-64": examples64,
  "many-defs": manyDefs,
}

/** One worst-case file of a category. */
export function generateHostile(r: Rng, category: Category): GenFile {
  const f: File = { r, defs: [], cases: [], msg: 0 }
  GENERATORS[category](f)
  return { text: f.defs.join("\n\n") + "\n", cases: f.cases, hostile: category }
}
