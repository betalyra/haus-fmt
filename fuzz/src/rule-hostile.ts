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
 *
 * Security round 2's families (D10), most of them near and past the load
 * cost budget of a schema, 2^24 with a use costing `N + P × (P + R)`
 * (spec/rules.md §7.8; a batch file is one schema). A file near the budget
 * starts with a comment giving the cost of its uses and their sum:
 * - `budget-uses`: one pattern of about 1024 positions (1024 alternatives
 *   under a star, 1024 literal characters, wide sets before distinct
 *   characters, two such universes, a star then a long tail) used one fewer
 *   than the most the budget allows, the most, one or two more, and far more
 *   (100): through a named pattern, written out again for each use, all in
 *   one clause, in tag clauses, mixed;
 * - `budget-nodes`: uses that cost by their nodes: `(""*255)*255 ""*253`
 *   (2^16, no position) 255–1000 times, 1024 characters before or after
 *   1000–62,000 `""`, stars nested 64–129 deep around 256 or 1024
 *   alternatives, near the most uses;
 * - `wide-sets`: character sets of 1000–10,000 items matched against texts of
 *   up to 15,000 of their characters, unions, patterns of such sets just under
 *   and past the budget alone, 1024 crossed sets of 13–15 runs (15: over by
 *   the nodes alone), hundreds of copies of a set of 10,000 items;
 * - `ambig-grid`: the ambiguity check's worst families (D11's analysis):
 *   grid(k) up to k = 202 (one use 0.97 of the budget at 200, over at 202),
 *   with a capture, ambiguous two levels down; tries(l, k); 512 nested
 *   ranges and 512 sets of 27–29 runs;
 * - `empty-readings`: `({c1: ""} | "") … "a"`, 2^n readings, n up to 33
 *   (rule-invalid at once, not exponential), its variants and places, and
 *   its unambiguous cousin `({c1: "b"} | "") …`, which loads;
 * - `big-numbers`: rule numbers of 999 to 100,000 characters (1000 the
 *   limit, `_` counted) in comparisons, sets (compared with data numbers of
 *   up to 1001 digits), counts, capture ranges, calls and examples;
 * - `messages`: `otherwise` and `by` texts of 1 to 20,000 characters (512
 *   code points the limit: astral characters, escapes, combining marks),
 *   with control and bidirectional characters and U+2028/U+2029, escaped or
 *   raw, or their allowed neighbours;
 * - `deep-chains`: chains of up to 10,000 definitions (functions, sets, named
 *   patterns plain, doubling and counted), calls nested up to 20,000 deep,
 *   captures nested up to 5000 deep.
 *
 * And of the review before 1.0:
 * - `new-limits`: binders, `chars` unions, parameters and `is` conditions at and past their limits;
 * - `decimal-ext`: comparisons of `Decimal`s with exponents of ±6144 and literals of 1000 characters.
 *
 * And of the review of the cost-model round (2026-12):
 * - `quotes`: `"""` in a rule is `""` and the start of a string, no block string. A reader that takes it for one doesn't
 *   see what follows: types in up to 4000 parentheses, a comment with a character that no file may hold.
 * - `dead`: what has no effect: parts repeated no times (`p*0` counts like `p*1`, §7.3), arguments that no result
 *   needs, definitions that nothing uses, spreads of nothing. It must cost its text and what it counts, once.
 *
 * Files stay under about 400 KB (grid(200)'s sets, crossed sets and the
 * longest texts are the largest), as every runner reads every batch.
 */
import type { GenFile, Rng } from "./rule-gen.ts"

export const HOSTILE = [
  "fn-cond", "fn-range", "fn-named", "fn-tag", "fn-unused", "fn-kinds", "pat-1024", "pat-256", "nest-128", "deep-text", "op-chain", "examples-64", "many-defs",
  "budget-uses", "budget-nodes", "wide-sets", "ambig-grid", "empty-readings", "big-numbers", "messages", "deep-chains",
  "new-limits", "decimal-ext", "quotes", "dead",
] as const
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
  // At most 39,000 of the longest one: a file beyond 1 MiB is another error (file-too-large).
  const long = Math.min(n, 39_000)
  const cond = r.pick([
    () => `s is ${"(".repeat(n)}"a"${")".repeat(n)}`,
    () => `len(s) > ${"(".repeat(n)}0${")".repeat(n)}`,
    () => `${"not ".repeat(n)}(len(s) > 0)`,
    () => `len(s) > ${"- ".repeat(n)}1`,
    () => `(${"if len(s) > 0 then 1 else ".repeat(long)}0) >= 0`,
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

// ── the load cost (rules.md §7.8; security round 2, D10) ─────

/** The load cost budget of a schema (rules.md §7.8); a batch file is one schema. */
const BUDGET = 2 ** 24

/**
 * A pattern written out, with what §7.8 counts of it, named patterns
 * inlined: its nodes `n` (§7.2), positions `p` (§7.3) and ranges `r` (the
 * runs of each position's set, summed). `kind` says where it may stand
 * without parentheses.
 */
interface Pt { readonly s: string; readonly n: number; readonly p: number; readonly r: number; readonly kind: "atom" | "post" | "seq" | "alt" }
/** The cost of one use: `N + P × (P + R)`. */
const cost = (x: Pt) => x.n + x.p * (x.p + x.r)
const sum = (xs: readonly Pt[], f: (x: Pt) => number) => xs.reduce((a, x) => a + f(x), 0)
const bare = (x: Pt, kinds: readonly Pt["kind"][]) => (kinds.includes(x.kind) ? x.s : `(${x.s})`)
/** A literal (`""` too); its characters must not need escapes. */
const lit = (t: string): Pt => {
  const k = [...t].length
  return { s: `"${t}"`, n: 1 + k, p: k, r: k, kind: "atom" }
}
/** A character set by name, or a range, of `runs` runs. */
const set = (s: string, runs: number): Pt => ({ s, n: 1, p: 1, r: runs, kind: "atom" })
const seq = (xs: readonly Pt[]): Pt =>
  xs.length === 1 ? xs[0]! : { s: xs.map((x) => bare(x, ["atom", "post"])).join(" "), n: 1 + sum(xs, (x) => x.n), p: sum(xs, (x) => x.p), r: sum(xs, (x) => x.r), kind: "seq" }
const alt = (xs: readonly Pt[]): Pt =>
  xs.length === 1 ? xs[0]! : { s: xs.map((x) => bare(x, ["atom", "post", "seq"])).join(" | "), n: 1 + sum(xs, (x) => x.n), p: sum(xs, (x) => x.p), r: sum(xs, (x) => x.r), kind: "alt" }
const star = (x: Pt): Pt => ({ s: `${bare(x, ["atom"])}*`, n: 1 + x.n, p: x.p, r: x.r, kind: "post" })
const times = (x: Pt, k: number): Pt => ({ s: `${bare(x, ["atom"])}*${k}`, n: 1 + k * x.n, p: k * x.p, r: k * x.r, kind: "post" })
const capture = (name: string, x: Pt): Pt => ({ s: `{${name}: ${x.s}}`, n: 1 + x.n, p: x.p, r: x.r, kind: "atom" })
/** The most uses of `x` a schema may load (§7.8). */
const mostUses = (x: Pt) => Math.floor(BUDGET / cost(x))
/** A comment for whoever reads a failing file: what its uses cost together. */
const costNote = (f: File, what: string, each: number, uses: number) => f.defs.push(`// ${what}: ${uses === 1 ? "1 use" : `${uses} uses`} of cost ${each} = ${each * uses} (budget ${BUDGET})`)

/** Printable characters needing no escape: CJK (3 bytes in UTF-8, 20,000 of them) and CJK extension B (4 bytes, 42,000). */
const cjk = (i: number) => String.fromCodePoint(0x4e00 + (i % 20000))
const extB = (i: number) => String.fromCodePoint(0x20000 + i)
const CJK64 = repeat(64, cjk)
const lits = (k: number, at: (i: number) => string) => Array.from({ length: k }, (_, i) => lit(at(i)))

/** A use count near the most a schema may load, at it, just past it, and far past it. */
const nearMost = (r: Rng, most: number, far = true) => r.pick([most - 1, most, most, most + 1, most + 1, most + 2, ...(far ? [3 * most, 100] : [])])

/** Types of 1–3 `s is` conditions each, one per entry of `uses`, numbered from `from`; cases go to the first. */
function isTypes(f: File, uses: readonly string[], cases: readonly string[], from = 0): void {
  let at = 0
  for (let t = from; at < uses.length; t++) {
    const k = Math.min(uses.length - at, 1 + f.r.int(3))
    stringType(f, `T${t}`, uses.slice(at, at + k).map((u) => `s is ${u}`), t === from ? cases : [])
    at += k
  }
}

// ── many uses of one large pattern ───────────────────────────

const pairs = (o: number, k: number) => Array.from({ length: k }, (_, i) => seq([set("alnum", 3), lit(cjk(o + i))]))
/** Patterns of about 1024 positions; `o` shifts their characters, so that copies written out differ. */
const BIG: readonly ((o: number) => Pt)[] = [
  // 1024 one-character alternatives under a star: about a million follow edges.
  (o) => star(alt(lits(1024, (i) => cjk(o + i)))),
  // rules.md §7.8's example: 1024 literal characters.
  () => seq([times(lit("a"), 255), times(lit("b"), 255), times(lit("c"), 255), times(lit("d"), 255), times(lit("e"), 4)]),
  // A wide set before each of 512 characters, under a star.
  (o) => star(alt(pairs(o, 512))),
  // Two universes of such pairs, told apart by their last character.
  (o) => alt([seq([star(alt(pairs(o, 255))), lit("!")]), seq([star(alt(pairs(o + 255, 255))), lit("?")])]),
  // A star of pairs, then a long tail of the wide set.
  (o) => seq([star(alt(pairs(o, 255))), times(set("alnum", 3), 255), lit("!"), times(set("alnum", 3), 2)]),
]

/**
 * One pattern of about 1024 positions used near, at and past the most uses
 * the budget allows: through a named pattern (its definition is a use), in
 * `is` conditions spread over types or all in one clause, written out again
 * for each use, in tag clauses, and mixed.
 */
function budgetUses(f: File): void {
  const { r } = f
  const how = r.pick(["named", "named", "commas", "inline", "tags", "mixed"] as const)
  // In a tag clause, `upper` before it: a tag starts with a capital.
  const make = ((m: (o: number) => Pt) => (how === "tags" ? (o: number) => seq([set("upper", 1), m(o)]) : m))(r.pick(BIG))
  const big = make(0)
  const most = mostUses(big)
  // A copy written out is about 8 KB: those stay near the budget.
  const uses = Math.max(2, how === "inline" || how === "tags" || how === "mixed" ? nearMost(r, most, false) : nearMost(r, most))
  costNote(f, how, cost(big), uses)
  const cases = ["", "a", text(r, CJK64, 20), text(r, CJK64, longLength(r)), `${"a".repeat(255)}${"b".repeat(255)}${"c".repeat(255)}${"d".repeat(255)}eeee`, `a${cjk(0)}`.repeat(longLength(r) >> 1)]
  // Each copy of other characters, so that no engine finds it written before.
  const copy = (j: number) => make(1024 * (j % 19)).s
  switch (how) {
    case "named":
      f.defs.push(`pattern big = ${big.s}`)
      return isTypes(f, Array.from({ length: uses - 1 }, () => "big"), cases)
    case "commas":
      f.defs.push(`pattern big = ${big.s}`)
      return stringType(f, "T0", Array.from({ length: uses - 1 }, () => "s is big"), cases)
    case "inline":
      return isTypes(f, Array.from({ length: uses }, (_, j) => copy(j)), cases)
    case "tags":
      for (let j = 0; j < uses; j++) tagType(f, `C${j}`, copy(j), j === 0 ? tags(r, CJK64) : [])
      return
    case "mixed": {
      // The definition, some uses by name, the rest written out.
      f.defs.push(`pattern big = ${big.s}`)
      const named = r.int(uses)
      isTypes(f, Array.from({ length: named }, () => "big"), cases)
      for (let j = named + 1; j < uses; j++) stringType(f, `U${j}`, [`s is ${copy(j)}`], [])
    }
  }
}

// ── uses heavy in nodes ──────────────────────────────────────

/**
 * Uses whose nodes cost more than their positions: uses without positions
 * (`(""*255)*255 ""*253`, 2^16 nodes: 256 fill the budget), a literal or an
 * alternation of 1024 characters before or after a chain of thousands of
 * `""` (list-based Glushkov copies its last set at each sequence node), and
 * stars nested 64 to 129 deep around 256 or 1024 alternatives.
 */
function budgetNodes(f: File): void {
  const { r } = f
  switch (r.int(3)) {
    case 0: {
      const z = seq([times(times(lit(""), 255), 255), times(lit(""), 253)])
      const uses = r.pick([255, 256, 256, 257, 257, 300, 1000])
      costNote(f, "without positions", cost(z), uses)
      const named = r.chance(0.5)
      if (named) f.defs.push(`pattern z = ${z.s}`)
      const conds = Array.from({ length: named ? uses - 1 : uses }, () => `s is ${named ? "z" : z.s}`)
      // 64 conditions a type: a clause of a thousand conditions is another test (op-chain's).
      for (let t = 0; t * 64 < conds.length; t++) stringType(f, `T${t}`, conds.slice(t * 64, t * 64 + 64), t === 0 ? ["", "a"] : [])
      return
    }
    case 1: {
      const k = r.pick([1, 256, 1024])
      const a = k === 1 ? lit(repeat(1024, cjk)) : alt(lits(k, cjk))
      const e = r.pick([1000, 10000, 30000, 62000])
      const empties = Array.from({ length: e }, () => lit(""))
      const front = r.chance(0.3)
      const chain = seq(front ? [...empties, a] : [a, ...empties])
      const uses = Math.max(1, nearMost(r, mostUses(chain), false))
      costNote(f, `${e} empty literals ${front ? "before" : "after"} ${k === 1 ? "a literal of 1024" : `${k} alternatives`}`, cost(chain), uses)
      f.defs.push(`pattern e = ${chain.s}`)
      return isTypes(f, Array.from({ length: uses - 1 }, () => "e"), [cjk(0), text(r, CJK64, longLength(r)), repeat(1024, cjk)])
    }
    default: {
      const k = r.pick([256, 1024])
      const depth = r.pick([64, 126, 127, 128, 129])
      let x = star(alt(lits(k, cjk)))
      for (let i = 1; i < depth; i++) x = star(x)
      const uses = Math.max(1, nearMost(r, mostUses(x), false))
      costNote(f, `stars nested ${depth} deep around ${k} alternatives`, cost(x), uses)
      // Written out again for each use only when there are few.
      if (r.chance(0.5) || uses > 8) {
        f.defs.push(`pattern n = ${x.s}`)
        return isTypes(f, Array.from({ length: uses - 1 }, () => "n"), ["", text(r, CJK64, longLength(r))])
      }
      return isTypes(f, Array.from({ length: uses }, () => x.s), ["", text(r, CJK64, longLength(r))])
    }
  }
}

// ── wide character sets ──────────────────────────────────────

/**
 * Character sets of up to 10,000 items (`ev`, `od`: every other code point
 * of CJK extension B, so each item is a run of its own; their union one
 * run), matched against texts of thousands of their characters (membership
 * must be logarithmic in the runs); patterns of such sets near and past the
 * budget alone (`(ev | od)* ev ((ev | od)*255)*2 od` with 13–15 items each,
 * then with thousands); 1024 crossed sets of 13–15 runs each (at 15 the
 * cost passes 2^24 by its nodes alone); and hundreds of copies of a set of
 * 10,000 items (no use counts them, so loading must stay near linear).
 */
function wideSets(f: File): void {
  const { r } = f
  const n = r.pick([1000, 5000, 10000, 10000])
  const ev = (i: number) => extB(2 * i)
  const od = (i: number) => extB(2 * i + 1)
  const items = (k: number, at: (i: number) => string) => repeat(k, (i) => `"${at(i)}"`, " | ")
  /** Texts of the sets' characters, one outside them (between two runs), and long ones. */
  const members = (k: number): string[] => {
    const one = () => (r.chance(0.5) ? ev(r.int(k)) : od(r.int(k)))
    const long = (m: number) => repeat(m, one)
    return ["", one(), long(20), long(r.pick([1000, 4000, 8000, 8000, 15000])), `${long(100)}${extB(2 * k + 3)}`, `${long(50)}a`]
  }
  const E = (k: number) => set("ev", k)
  const O = (k: number) => set("od", k)
  const tail = (k: number) => seq([star(alt([E(k), O(k)])), E(k), times(times(alt([E(k), O(k)]), 255), 2), O(k)])
  const widePos = (k: number) => seq([star(alt([seq([E(k), lit("a")]), seq([O(k), lit("b")])])), times(E(k), 255), lit("!")])
  /** The most items of each set for which `p` stays within the budget alone. */
  const most = (p: (k: number) => Pt) => {
    let k = 1
    while (cost(p(k + 1)) <= BUDGET) k++
    return k
  }
  switch (r.int(6)) {
    case 0:
      f.defs.push(`chars ev = ${items(n, ev)}`, `chars od = ${items(n, od)}`)
      return stringType(f, "T0", [`s is ${r.pick(["(ev | od)*", "ev* od*", "(ev od)* ev?", "(ev | od | lower)*"])}`], members(n))
    case 1:
      f.defs.push(`chars ev = ${items(n, ev)}`, `chars od = ${items(n, od)}`, `chars all = ev | od`, `chars other = ${r.pick(["ev | lower", "od | digit | ev", "all | upper"])}`)
      return stringType(f, "T0", [`s is ${r.pick(["all*", "other*", "(all | other)*", "ev* other*"])}`], members(n))
    case 2:
    case 3: {
      const p = r.int(2) === 0 ? tail : widePos
      const top = most(p)
      const k = r.pick([top - 1, top, top + 1, top + 1, n])
      costNote(f, `sets of ${k} items each`, cost(p(k)), 1)
      f.defs.push(`chars ev = ${items(k, ev)}`, `chars od = ${items(k, od)}`)
      return stringType(f, "T0", [`s is ${p(k).s}`], members(k))
    }
    case 4: {
      // 1024 sets of m items each, crossed: set i holds i + 2048 j for j < m.
      const m = r.pick([13, 14, 15, 15])
      const at = (i: number, j: number) => extB(i + 2048 * j)
      const cs = Array.from({ length: 1024 }, (_, i) => set(`c${i}`, m))
      const p = star(alt(cs))
      costNote(f, `1024 crossed sets of ${m} runs`, cost(p), 1)
      f.defs.push(...Array.from({ length: 1024 }, (_, i) => `chars c${i} = ${repeat(m, (j) => `"${at(i, j)}"`, " | ")}`))
      const long = (k: number) => repeat(k, (i) => at((i * 7) % 1024, i % m))
      return stringType(f, "T0", [`s is ${p.s}`], ["", long(1), long(1000), long(r.pick([2000, 5000])), `${long(10)}${extB(1024)}`])
    }
    default: {
      const copies = r.pick([10, 100, 300])
      f.defs.push(`chars b = ${items(n, ev)}`, ...Array.from({ length: copies }, (_, i) => `chars c${i} = ${i === 0 ? "b" : `c${i - 1}`} | "${cjk(i)}"`))
      return stringType(f, "T0", [`s is c${copies - 1}*`], members(n))
    }
  }
}

// ── the ambiguity check's worst families ─────────────────────

/**
 * `(A1|…|Ak)* "!" | (B1|…|Bk)* "?"`: A_i row i of a k × k block of code
 * points (one run), B_j column j (k runs), so every A_i meets every B_j; at
 * k = 200 one use costs 0.97 of the budget, at 202 it is over. Optionally a
 * capture, and an ambiguity two levels below the `"!"`.
 */
function grid(k: number, cap: boolean, ambiguous: boolean): { defs: string[]; pattern: Pt } {
  const at = (i: number, j: number) => extB(i * k + j)
  const defs = [...Array.from({ length: k }, (_, i) => `chars a${i} = "${at(i, 0)}".."${at(i, k - 1)}"`), ...Array.from({ length: k }, (_, j) => `chars b${j} = ${repeat(k, (i) => `"${at(i, j)}"`, " | ")}`)]
  const bang = cap ? capture("c", lit("!")) : lit("!")
  const tail = ambiguous ? [lit("!"), alt([lit("z"), lit("z")])] : []
  const rows = alt(Array.from({ length: k }, (_, i) => set(`a${i}`, 1)))
  const cols = alt(Array.from({ length: k }, (_, j) => set(`b${j}`, k)))
  return { defs, pattern: alt([seq([star(rows), bang, ...tail]), seq([star(cols), lit("?")])]) }
}

/**
 * `sig* TX ("e" F_m)_m | sig* TY ("e" G_m)_m` over a b c d = (bit 1, bit 2):
 * TX a binary trie of depth `l` over bit 1, TY over bit 2, so every leaf of
 * TX is live with every leaf of TY; each leaf leads to `k` positions reading `"e"`.
 */
function tries(l: number, k: number): { defs: string[]; pattern: Pt } {
  const defs = ['chars sig = "a".."d"', 'chars z1 = "a".."b"', 'chars o1 = "c".."d"', 'chars z2 = "a" | "c"', 'chars o2 = "b" | "d"']
  const trie = (d: number, zero: Pt, one: Pt): Pt => (d === 1 ? alt([zero, one]) : alt([seq([zero, trie(d - 1, zero, one)]), seq([one, trie(d - 1, zero, one)])]))
  const leaves = (o: number) => alt(Array.from({ length: k }, (_, m) => seq([lit("e"), lit(extB(o + m))])))
  const sig = star(set("sig", 1))
  return { defs, pattern: alt([seq([sig, trie(l, set("z1", 1), set("o1", 1)), leaves(0)]), seq([sig, trie(l, set("z2", 2), set("o2", 2)), leaves(k)])]) }
}

/** 512 nested ranges, then 512 sets of `runs` runs each, in a plain sequence: at 29 runs P × (P + R) is 2^24 exactly, and the nodes pass it. */
function atoms(runs: number): { defs: string[]; pattern: Pt } {
  const [nb, ns] = [512, 512]
  const top = 2 * nb + 2 * ns * runs + 10
  const defs = Array.from({ length: nb }, (_, i) => `chars g${i} = "${extB(i)}".."${extB(top - i)}"`)
  for (let j = 0, c = nb + 2; j < ns; j++, c += 2 * runs) defs.push(`chars s${j} = ${repeat(runs, (i) => `"${extB(c + 2 * i)}"`, " | ")}`)
  return { defs, pattern: seq([...Array.from({ length: nb }, (_, i) => set(`g${i}`, 1)), ...Array.from({ length: ns }, (_, j) => set(`s${j}`, runs))]) }
}

/**
 * The families whose pair search is worst for the method engines had
 * (security round 2, D11's analysis): grid(k) near the budget (k up to
 * 202), with a capture, and ambiguous two levels down; tries(l, k); 512
 * nested ranges and 512 sets of 27–29 runs. Each used once, or through a
 * named pattern near the most uses the budget allows.
 */
function ambigGrid(f: File): void {
  const { r } = f
  const which = r.pick(["grid", "grid", "grid-big", "grid-cap", "grid-ambiguous", "tries", "tries", "atoms"] as const)
  const { defs, pattern } =
    which === "grid" ? grid(r.pick([20, 40, 70, 100]), false, false)
    : which === "grid-big" ? grid(r.pick([150, 200, 201, 202]), false, false)
    : which === "grid-cap" ? grid(r.pick([60, 100, 126]), true, false)
    : which === "grid-ambiguous" ? grid(r.pick([40, 100, 200]), false, true)
    : which === "tries" ? tries(r.pick([5, 6, 7]), r.pick([32, 64, 96, 128]))
    : atoms(r.pick([27, 28, 29, 29]))
  const most = mostUses(pattern)
  const sample = [extB(0), text(r, "abcd", 7), `${text(r, "abcd", 7)}e${extB(0)}`]
  const cases = ["", "!", "?", "!!z", ...sample, text(r, "abcd", longLength(r))]
  if (most < 2) {
    // Too large for two uses: one, or two (over).
    const uses = r.chance(0.8) ? 1 : 2
    costNote(f, which, cost(pattern), uses)
    f.defs.push(...defs)
    return isTypes(f, Array.from({ length: uses }, () => pattern.s), cases)
  }
  const uses = Math.max(2, nearMost(r, most))
  costNote(f, which, cost(pattern), uses)
  f.defs.push(...defs, `pattern g = ${pattern.s}`)
  isTypes(f, Array.from({ length: uses - 1 }, () => "g"), cases)
}

// ── empty readings ───────────────────────────────────────────

/**
 * `({c1: ""} | "") … ({cn: ""} | "") "a"`: each group reads the empty text
 * with its tag and without, so `"a"` has 2^n readings (rule-invalid; an
 * engine that keeps every empty reading is exponential), also swapped, with
 * two tags, as `{c: ""}?`, after the `"a"`, in a named pattern (used or not)
 * and a tag clause; and its unambiguous cousin `({c1: "b"} | "") …` (one
 * reading of each text, it loads), with one empty group among such groups.
 * n up to 33, past the 32 captures.
 */
function emptyReadings(f: File): void {
  const { r } = f
  const n = r.pick([2, 8, 16, 24, 31, 31, 32, 33])
  const letters = "bcdefghijklmnopqrstuvwxyzABCDEFGHIJ"
  const kind = r.pick(["empty", "empty", "swapped", "both", "optional", "letters", "letters", "mixed"] as const)
  const odd = r.int(n)
  const group = (i: number): string => {
    switch (kind) {
      case "empty": return `({c${i}: ""} | "")`
      case "swapped": return `("" | {c${i}: ""})`
      case "both": return `({c${i}: ""} | {d${i}: ""})`
      case "optional": return `{c${i}: ""}?`
      case "letters": return `({c${i}: "${letters[i]}"} | "")`
      case "mixed": return i === odd ? `({c${i}: ""} | "")` : `({c${i}: "${letters[i]}"} | "")`
    }
  }
  const groups = repeat(n, group, " ")
  const mid = r.int(n + 1)
  const pattern = r.pick([`${groups} "a"`, `${groups} "a"`, `"a" ${groups}`, `${repeat(mid, group, " ")} "a" ${repeat(n - mid, (i) => group(mid + i), " ")}`.trim()])
  // Ordered subsets of the letters and "a", and some out of order.
  const subset = () => [...letters.slice(0, n)].filter(() => r.chance(0.5)).join("")
  const cases = ["a", "", "b", "ba", `${subset()}a`, `${subset()}a`, `a${subset()}`, `${letters.slice(0, n)}a`, `${[...letters.slice(0, n)].reverse().join("")}a`, `${letters.slice(0, n)}aa`]
  switch (r.pick(["is", "is", "named", "unused", "tag"] as const)) {
    case "is": return stringType(f, "T0", [`s is ${pattern}`], cases)
    case "named":
      f.defs.push(`pattern e = ${pattern}`)
      return stringType(f, "T0", [`s is e`], cases)
    case "unused":
      f.defs.push(`pattern e = ${pattern}`)
      return stringType(f, "T0", [`s is "a"`], cases)
    case "tag": return tagType(f, "C0", `upper (${pattern})`, cases.map((s) => `A${s}`))
  }
}

// ── long numbers ─────────────────────────────────────────────

/**
 * Rule numbers of 999 to 100,000 characters (`_` counted; at most 1000, else
 * `number-too-long` wherever they stand, §3.2): literals in comparisons (past
 * 64 bits: rule-invalid), set elements (not checked: they load, and are
 * compared with data numbers of up to 1001 digits), counts, capture ranges'
 * ends, arguments of calls and examples. A negative literal only with 999
 * digits or more than 1000 (whether its `-` counts is not tested).
 */
function bigNumbers(f: File): void {
  const { r } = f
  const len = r.pick([999, 1000, 1000, 1001, 1001, 1200, 5000, 100000])
  const underscore = r.chance(0.3)
  const digits = (k: number) => repeat(k, () => String(r.int(10)))
  const number = (k: number) => (underscore && k >= 3 ? `${1 + r.int(9)}_${digits(k - 2)}` : `${1 + r.int(9)}${digits(k - 1)}`)
  const big = number(len)
  const negative = number(len === 1000 ? 999 : len)
  const strs = ["", "abcde", text(r, "ab", longLength(r))]
  switch (r.int(7)) {
    case 0: return stringType(f, "T0", [`len(s) ${r.pick(["<", ">=", "==", "!="])} ${big}`], strs)
    case 1: return stringType(f, "T0", [`len(s) in {${big}, 5}`, ...(r.chance(0.5) ? [`len(s) in {-${negative}, 0, 5}`] : [])], strs)
    case 2: return stringType(f, "T0", [`s is "a"*${big}`], strs)
    case 3: return stringType(f, "T0", [`s is {d: digit*1..3 in ${r.pick([`0..${big}`, `${big}..1`])}}`], ["7", "999", ""])
    case 4:
      f.defs.push(`fn h(x) = x`)
      return stringType(f, "T0", [`h(${big}) > len(s)`], strs)
    default: {
      // A compared-only number, its set holding the long literal (up to 5000 characters here), and data numbers of up to 1001.
      const [lit_, neg] = len > 5000 ? [number(5000), number(5000)] : [big, negative]
      const data = (s: string) => s.replaceAll("_", "").slice(0, 1001)
      const type = r.pick(["Int", "Int", "UInt64", "Decimal", "Float64"])
      const cond = r.pick([`n in {${lit_}, 5}`, `n in {-${neg}, ${lit_}}`, `n < ${lit_}`, `not (n in {${lit_}})`])
      const example = r.chance(0.3) ? lit_ : "5"
      f.defs.push(`type N = closed < N ${type} >\n  by "hostile"\n  where N(n):\n    ${otherwise(f, cond)}\n  ok N(${example})\n  bad N(6)`)
      for (const v of [data(lit_), lit_.slice(0, 1000), `-${data(neg)}`, "5", "6", `${data(lit_).slice(0, 998)}.0`, `0x${repeat(Math.min(len, 998), () => "f")}`]) f.cases.push({ type: "=N", s: `N(${v})` })
    }
  }
}

// ── texts of messages ────────────────────────────────────────

/** Characters a text may not hold (rules.md §4.1), written in the rules file as escapes, or raw (the last five). */
const FORBIDDEN = ["\\u{0}", "\\u{1B}", "\\n", "\\t", "\\r", "\\u{7F}", "\\u{85}", "\\u{9F}", "\\u{202A}", "\\u{202E}", "\\u{2066}", "\\u{2069}", "\\u{2028}", "\\u{2029}", "\u{202E}", "\u{2028}", "\u0085", "\u{2066}", "\t"]
/** Their neighbours, which a text may hold: escapes, and raw (the last two). */
const ALLOWED = ["\\u{A0}", "\\u{200F}", "\\u{200E}", "\\u{2027}", "\\u{202F}", "\\u{2065}", "\\u{206A}", "\\u{FEFF}", "\\u{1F600}", "\u{A0}", "\u{200F}"]
/** Pieces of a text in the rules file, and how many characters (code points) each is after its escapes. */
const UNITS: readonly (readonly [string, number])[] = [["a", 1], ["\u{E9}", 1], ["\u{1F600}", 1], ["\\u{41}", 1], ["\\u{1F600}", 1], ["e\u{301}", 2], ["\\\\", 1], ['\\"', 1], ["\u{20000}", 1]]

/**
 * `otherwise` and `by` texts of 1 to 20,000 characters (at most 512 code
 * points after escapes, §4.1: astral characters, escapes and combining marks
 * at 511–513), holding a control character, a bidirectional control or
 * U+2028/U+2029, as an escape or raw (rule-invalid), or a neighbour of
 * them that is allowed; in a condition, the `by`, a named pattern's
 * condition, a tag clause, and on many conditions at once. Its cases fail
 * the conditions, so a loaded text is printed.
 */
function messages(f: File): void {
  const { r } = f
  /** A text; long ones (up to 20,000 characters, 200 KB written as escapes) only once a file. */
  const make = (long = true, oddness = 0.5): string => {
    const len = r.pick([1, 100, 511, 512, 512, 513, 1000, ...(long ? [20000] : [])])
    const [unit, size] = r.pick(UNITS)
    const parts = Array.from({ length: Math.floor(len / size) }, () => unit)
    if (len % size) parts.push("a")
    const odd = r.chance(oddness) ? r.pick(FORBIDDEN) : r.chance(0.4) ? r.pick(ALLOWED) : undefined
    if (odd !== undefined) parts[r.int(parts.length)] = odd
    return parts.join("")
  }
  const short = ["", "a", "ab", text(r, "ab", longLength(r))]
  switch (r.pick(["otherwise", "otherwise", "by", "named", "tag", "many"] as const)) {
    case "otherwise":
      f.defs.push(`type T0 = closed < T0 String >\n  by "hostile"\n  where T0(s):\n    len(s) > 2 otherwise "${make()}"\n  ok T0("abc")\n  bad T0("")`)
      break
    case "by":
      f.defs.push(`type T0 = closed < T0 String >\n  by "${make()}"\n  where T0(s):\n    ${otherwise(f, "len(s) > 2")}\n  ok T0("abc")\n  bad T0("")`)
      break
    case "named":
      f.defs.push(`pattern q = {x: lower*}\n  where len(x) > 2 otherwise "${make()}"`)
      f.defs.push(`type T0 = closed < T0 String >\n  by "hostile"\n  where T0(s):\n    s is q\n  ok T0("abc")\n  bad T0("")`)
      break
    case "tag":
      f.defs.push(`type C0 = < >\n  by "hostile"\n  where tag is upper lower*2.. otherwise "${make()}"\n  ok Abc\n  bad A`)
      for (const s of ["A", "Ab", "Abc", "Z"]) f.cases.push({ type: "@C0", s })
      return
    case "many":
      f.defs.push(`type T0 = closed < T0 String >\n  by "${make(false, 0.1)}"\n  where T0(s):\n    ${repeat(1 + r.int(20), (i) => `len(s) > ${i} otherwise "${make(false, 0.05)}"`, ",\n    ")}\n  ok T0("${"a".repeat(25)}")\n  bad T0("")`)
      break
  }
  for (const s of short) f.cases.push({ type: "T0", s })
}

// ── chains of definitions and deep calls ─────────────────────

/**
 * What deep-text and nest-128 leave out: chains of 127 to 10,000
 * definitions (functions called down the chain, the last one called or not;
 * character sets; named patterns, plain, doubling and with counts), calls
 * nested 2000 to 20,000 deep, captures nested 33 to 5000 deep. Loading them
 * must neither overflow the stack nor take time quadratic in the chain.
 */
function deepChains(f: File): void {
  const { r } = f
  const n = r.pick([127, 128, 129, 130, 2000, 2001, 5000, 10000])
  const chainOf = (first: string, next: (i: number) => string) => [first, ...Array.from({ length: n }, (_, i) => next(i + 1))]
  const strs = texts(r, "ab")
  switch (r.int(8)) {
    case 0:
      f.defs.push(...chainOf("fn f0(x) = x", (i) => `fn f${i}(x) = f${i - 1}(x)`))
      return stringType(f, "T0", [`f${n}(len(s)) >= 0`], strs)
    case 1:
      // The last function is called by nothing: rule-invalid, after every definition.
      f.defs.push(...chainOf("fn f0(x) = x", (i) => `fn f${i}(x) = f${i - 1}(x)`))
      return stringType(f, "T0", [`len(s) >= 0`], strs)
    case 2:
      f.defs.push(...chainOf('chars c0 = "a"', (i) => `chars c${i} = c${i - 1}${r.chance(0.1) ? ` | "${cjk(i)}"` : ""}`))
      return stringType(f, "T0", [`s is c${n}*`], strs)
    case 3:
      f.defs.push(...chainOf('pattern p0 = "a"', (i) => `pattern p${i} = p${i - 1}`))
      return stringType(f, "T0", [r.chance(0.5) ? `s is p${n}` : `s is "a"*1..`], strs)
    case 4: {
      const k = r.pick([10, 11, 64, 1000])
      f.defs.push('pattern p0 = "a"', ...Array.from({ length: k }, (_, i) => `pattern p${i + 1} = p${i} p${i}`))
      return stringType(f, "T0", [`s is ${r.pick(["p10", "p9", `p${k}`])}`], ["a".repeat(1024), "a".repeat(512)])
    }
    case 5: {
      const k = r.pick([1, 2, 3, 100])
      f.defs.push('pattern p0 = ""*255', ...Array.from({ length: k }, (_, i) => `pattern p${i + 1} = p${i}*255`))
      return stringType(f, "T0", [`s is p${k}`], ["", "a"])
    }
    case 6: {
      const d = r.pick([2000, 2001, 5000, 20000])
      f.defs.push("fn g(x) = x")
      return stringType(f, "T0", [`${"g(".repeat(d)}len(s)${")".repeat(d)} >= 0`], strs)
    }
    default: {
      const d = r.pick([32, 33, 128, 2001, 5000])
      return stringType(f, "T0", [`s is ${repeat(d, (i) => `{c${i}: `)}"a"${"}".repeat(d)}`], ["a", "b", ""])
    }
  }
}

// ── pre-release limits & extreme Decimal comparisons ─────────

function newLimits(f: File): void {
  const { r } = f
  switch (r.int(4)) {
    case 0: {
      const d = r.pick([128, 129, 2500])
      const defs = ["type B0 = closed < B0 Int32 >"]
      for (let i = 1; i <= d; i++) defs.push(`type B${i} = closed < B${i} B${i - 1} >`)
      let bind = "x", ok = "1", bad = "0"
      for (let i = 0; i <= d; i++) { bind = `B${i}(${bind})`; ok = `B${i}(${ok})`; bad = `B${i}(${bad})` }
      // Past core §7's 256 levels an example is no haus value, and a reader may report that or the binder first (rules.md §7.7).
      if (d > 250) [ok, bad] = ["1", "0"]
      f.defs.push(`${defs.join("\n")}\n  by "hostile"\n  where ${bind}: x > 0 otherwise "m"\n  ok ${ok}\n  bad ${bad}`)
      return
    }
    case 1: {
      const copies = r.pick([64, 65, 200])
      const items = Array.from({ length: 64 }, (_, i) => `"${String.fromCharCode(0x100 + i * 2)}"`).join(" | ")
      f.defs.push(`chars c0 = ${items}`, `chars c1 = ${Array(copies).fill("c0").join(" | ")}`)
      return stringType(f, "T0", ["s is c1"], ["Ā", "!"])
    }
    case 2: {
      const n = r.pick([32, 33, 200])
      const ps = Array.from({ length: n }, (_, i) => `p${i}`).join(", ")
      const args = Array.from({ length: n }, () => "len(s)").join(", ")
      f.defs.push(`fn f(${ps}) = p0`)
      return stringType(f, "T0", [`f(${args}) > 0`], ["a", ""])
    }
    default: {
      const n = r.pick([256, 257, 1000])
      return stringType(f, "T0", Array(n).fill('s is "a"'), ["a", "b"])
    }
  }
}

/** A `Decimal` at the limits of core §7: exponents of ±6144, literals of 1000 characters. */
function extremeDecimal(r: Rng): string {
  const digits = (n: number) => `${1 + r.int(9)}${text(r, "0123456789", n - 1)}`
  const sign = r.pick(["", "", "-"])
  return sign + r.pick([
    () => `1e${r.pick([6144, 6143, -6144, -6143])}`,
    () => `${"9".repeat(r.pick([1, 500, 990]))}e${r.pick([6144, -6144])}`,
    () => `${digits(1)}.${digits(r.pick([100, 985]))}e${r.pick([6144, -6144])}`,
    () => `0.${"0".repeat(r.pick([10, 980]))}1`,
    () => digits(r.pick([1, 990])),
    () => r.pick(["0", "0.00", "0e6144", "0e-6144"]),
  ])()
}

/** Two of them, or one value in two spellings, or two values that differ in the last of up to 990 digits. */
function decimalPair(r: Rng): readonly [string, string] {
  if (r.chance(0.4)) return [extremeDecimal(r), extremeDecimal(r)]
  const n = r.pick([1, 50, 400])
  const head = `${1 + r.int(9)}${text(r, "0123456789", n - 1)}`
  const e = r.pick([0, 5000, -5000])
  const zeros = r.pick([1, 100, 400])
  return r.pick([
    [`${head}5e${e}`, `${head}.5e${e + 1}`],
    [`${head}${"0".repeat(zeros)}e${e}`, `${head}e${e + zeros}`],
    [`${head}1e${e}`, `${head}2e${e}`],
    [`-${head}1e${e}`, `-${head}2e${e}`],
  ] as const)
}

/** Comparisons of `Decimal`s that rescaling to a common exponent would make thousands of digits long (rules.md §9.6): alone, and hundreds in one value. */
function decimalExt(f: File): void {
  const { r } = f
  const conditions = r.pick([["a <= b"], ["a < b"], ["a == b"], ["a != b"], ["a > 0", "a <= b"], ["a >= b or b > 0"]])
  f.defs.push(`type T0 = closed < T0 Decimal Decimal >\n  by "hostile"\n  where T0(a, b):\n    ${conditions.map((c) => otherwise(f, c)).join(",\n    ")}\n  ok T0(1, 2)\n  bad T0(2, 1)`, "type Many = Array T0")
  const value = () => `T0(${decimalPair(r).join(", ")})`
  for (let i = 0; i < 20; i++) f.cases.push({ type: "=T0", s: value() })
  // The same pair again and again: every comparison is made unless the first is rejected.
  const again = value()
  f.cases.push({ type: "=Many", s: `[${repeat(r.pick([200, 1000]), () => again, ", ")}]` })
}

/** Quotes in a row, and after them what a reader must still see: too many parentheses, a forbidden character. */
function quotes(f: File): void {
  const { r } = f
  // Without a blank between two strings: schema-syntax, and never a block string.
  const run = r.pick(r.chance(0.3) ? ['""""', '"""" ""', '"""a"', '"a"""', '""""""'] : ['"" ""', '"" "" ""', '"" "a"', '"a" ""', '""/**/""'])
  const depth = r.pick([1, 128, 129, 200, 4000])
  const hidden = r.pick([
    () => `type X = ${"(".repeat(depth)}Int${")".repeat(depth)}`,
    () => `// ${r.pick(["\u202E", "\u2066", "\u0001", "\u007F", "plain", "a \" quote"])}`,
    () => `/* ${r.pick(["\u202E", "\u0001", "plain", '"""'])} */`,
  ])()
  f.defs.push(`pattern p0 = ${run}`, hidden)
  if (r.chance(0.1)) f.defs.push('pattern p1 = """"') // a block string would end here
  stringType(f, "T0", ["s is p0"], ["", "a", "aa", '"', "b"])
}

/** Something large that has no effect, beside a small rule that has. */
function dead(f: File): void {
  const { r } = f
  const none = () => r.pick(["*0", "*0..0"])
  const many = r.pick([1, 2, 100, 4000])
  switch (r.int(7)) {
    case 0: {
      // One part of p positions: P × 2P for each time it is written, 2^24 for 2,888 of them.
      const p = r.pick([50, 1000, 2000, 2800, 2900, 4000])
      const part = r.pick([`"${"b".repeat(p)}"`, counted(p), `(${counted(p >> 1)} | ${counted(p - (p >> 1), "c")})`, `"b"*0..${p}`, `"b"*${p}..`, `"b"*0..99999999999`])
      return stringType(f, "T0", [`s is ${repeat(p > 100 ? r.int(2) + 1 : many, () => `(${part})${none()}`, " ")} {x: "a"*}`], ["", "a", "aa", "b", "ab"])
    }
    case 1: {
      // The same through a named pattern, whose definition counts too.
      f.defs.push(`pattern p0 = ${counted(r.pick([100, 1000, 2000]))}`)
      return stringType(f, "T0", [`s is {x: "a"} ${repeat(many, () => `p0${none()}`, " ")}`], ["a", "b", ""])
    }
    case 2: {
      f.defs.push("fn u(a) = 7", "fn g(a) = a")
      const arg = r.pick([`len(s)${" + 1".repeat(10 * many)}`, repeat(many, (i) => `g(${i})`, " + "), `u(${"(".repeat(100)}len(s)${")".repeat(100)}) + g(1)`])
      return stringType(f, "T0", [`u(${arg}) == 7`, 's != "b"'], ["a", "b", ""])
    }
    case 3:
      f.defs.push(repeat(many, (i) => `pattern p${i} = "${cjk(i)}"${r.pick(["", "*", none()])}`, "\n"))
      return stringType(f, "T0", ['s is "a"*'], ["a", "b", ""])
    case 4:
      f.defs.push(`chars c0 = ${repeat(many, (i) => `"${cjk(2 * i)}"`, " | ")}`, repeat(r.pick([1, 100]), (i) => `chars c${i + 1} = c${i} | "a"`, "\n"))
      return stringType(f, "T0", ['s is "a"*'], ["a", "b", ""])
    case 5:
      // The error of a function that nothing calls, after everything else.
      f.defs.push(`fn u(a) = a${" + 1".repeat(10 * many)}`, ...(r.chance(0.5) ? [`fn v(a) = u(a)`] : []))
      return stringType(f, "T0", ["len(s) > 0"], ["a"])
    default: {
      const [empty, open, spread, close] = r.pick([["{}", "{ ", "...E, ", "x: a }"], ["< >", "< ", "...E | ", "X a >"]] as const)
      f.defs.push(`type E = ${empty}`, `type G a = ${open}${spread.repeat(many)}${close}`, repeat(r.pick([1, 4000]), (i) => `type A${i} = G B${i}\ntype B${i} = Int`, "\n"))
      return stringType(f, "T0", ["len(s) > 0"], ["a", ""])
    }
  }
}
/** `"b"*n`, counted in parts of at most 255. */
const counted = (n: number, c = "b") => repeat(Math.ceil(n / 255), (i) => `"${c}"*${Math.min(255, n - 255 * i)}`, " ")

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
  "budget-uses": budgetUses,
  "budget-nodes": budgetNodes,
  "wide-sets": wideSets,
  "ambig-grid": ambigGrid,
  "empty-readings": emptyReadings,
  "big-numbers": bigNumbers,
  messages,
  "deep-chains": deepChains,
  "new-limits": newLimits,
  "decimal-ext": decimalExt,
  quotes,
  dead,
}

/** One worst-case file of a category. */
export function generateHostile(r: Rng, category: Category): GenFile {
  const f: File = { r, defs: [], cases: [], msg: 0 }
  GENERATORS[category](f)
  return { text: f.defs.join("\n\n") + "\n", cases: f.cases, hostile: category }
}
