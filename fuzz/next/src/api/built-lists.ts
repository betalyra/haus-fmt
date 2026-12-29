/**
 * Complete lists of values to build: every small value, every short text as a number, a string, a key and a tag, every
 * way to nest at the depth limit, and small values with every small limit.
 */
import { Array, pipe, String } from "effect"
import { maxDepth, NOT_NUMBERS, SPELLINGS, type Tree } from "../../../src/build-gen.ts"
import { DEFAULTS, type Limits } from "../../../src/limits-gen.ts"
import { BuiltCase } from "./built.ts"

const num = (text: string): Tree => ({ k: "n", text })
const str = (s: string): Tree => ({ k: "s", s })
const arr = (items: ReadonlyArray<Tree>): Tree => ({ k: "a", items })
const rec = (fields: ReadonlyArray<readonly [string, Tree]>): Tree => ({ k: "r", fields })
const tag = (name: string, args: ReadonlyArray<Tree> = []): Tree => ({ k: "v", tag: name, args })

// ── every small value ────────────────────────────────────────

const LEAVES: ReadonlyArray<Tree> = [num("1"), str("a"), { k: "b", hex: "00" }, tag("A"), arr([]), rec([])]
/** Not in their order in the canonical form. */
const KEYS = ["b", "a", "c"]

/** Every list of parts with so many values together. */
const lists = (values: number): ReadonlyArray<ReadonlyArray<Tree>> =>
  values === 0 ? [[]] : Array.flatMap(Array.range(1, values), (first) => Array.flatMap(small(first), (head) => Array.map(lists(values - first), (rest) => [head, ...rest])))

/** Every value of so many values: itself, and those inside it. */
const small = (values: number): ReadonlyArray<Tree> =>
  values === 1
    ? LEAVES
    : Array.flatMap(lists(values - 1), (parts) => [arr(parts), rec(Array.map(parts, (part, i) => [KEYS[i] ?? "", part] as const)), tag("T", parts)])

/** A key there twice, next to each other or not, with the same value or another. */
const twice: ReadonlyArray<Tree> = pipe(
  ["a", "", "é", "e\u0301", "__proto__", "\u0000"],
  Array.flatMap((key) => [
    rec([[key, num("1")], [key, num("1")]]),
    rec([[key, num("1")], ["z", num("2")], [key, str("")]]),
    arr([rec([[key, num("1")], [key, num("2")]])]),
    tag("T", [rec([[key, num("1")], [key, num("2")]])]),
    // One key in two records is none twice.
    arr([rec([[key, num("1")]]), rec([[key, num("1")]])]),
    rec([[key, rec([[key, num("1")]])]]),
  ]),
  Array.append(rec([["é", num("1")], ["e\u0301", num("1")]])),
)

// ── every short text ─────────────────────────────────────────

/** Every text of up to so many of the units. */
const texts = (units: ReadonlyArray<string>, most: number): ReadonlyArray<string> =>
  most === 0 ? [""] : pipe(texts(units, most - 1), Array.flatMap((before) => [before, ...Array.map(units, (unit) => before + unit)]), Array.dedupe)

const LITERALS = texts(["0", "1", "-", "_", ".", "e", "x"], 4)
/** Units of UTF-16: half characters, controls, directions, ends of lines, what is escaped, and a letter. */
export const UNITS = ["a", "\ud83d", "\ude00", "\u0000", "\u007f", "\u0085", "\u202e", "\u2028", "\ufeff", "\r", "\n", '"', "\\"]
const TAG_UNITS = ["A", "a", "1", "_", "-", " ", "é", "\ud800"]

const repeated = (times: number) => (text: string): string => String.repeat(times)(text)
/** Numbers at the edges of machine types and of the limits (§7.1): as they are written, and as they are normalized. */
const EDGES: ReadonlyArray<string> = [
  ...Array.flatMap(["2147483647", "2147483648", "2147483649", "4294967295", "4294967296", "9007199254740991", "9007199254740992", "9007199254740993", "9223372036854775807", "9223372036854775808", "18446744073709551615", "18446744073709551616"], (n) => [n, `-${n}`]),
  ...Array.flatMap([999, 1000, 1001], (n) => [repeated(n)("9"), `-${repeated(n - 1)("9")}`, `0.${repeated(n - 2)("0")}`, `1e${repeated(n)("0")}1`, Array.join(Array.replicate("1", n), "_")]),
  ...Array.flatMap([6143, 6144, 6145], (n) => [`1e${n}`, `1e-${n}`, `1E+0${n}`, `-0e${n}`]),
  ...Array.flatMap([828, 829, 830, 831, 832, 833], (n) => [`0x${repeated(n)("f")}`, `0x1${repeated(n - 1)("0")}`, `0x${repeated(n)("0")}1`]),
  ...Array.flatMap([3318, 3319, 3320, 3321, 3322, 3323, 3324], (n) => [`0b${repeated(n)("1")}`, `0b1${repeated(n - 1)("0")}`, `0b${repeated(n)("0")}1`]),
]

// ── nested ───────────────────────────────────────────────────

const WRAPS: ReadonlyArray<(t: Tree) => Tree> = [(t) => arr([t]), (t) => rec([["a", t]]), (t) => tag("T", [t]), (t) => tag("T", [rec([["a", t]])]), (t) => tag("T", [num("1"), t])]

/** So many levels of one container, or of two in turn, around a leaf. */
const nested = (levels: number, one: (t: Tree) => Tree, two: (t: Tree) => Tree, leaf: Tree): Tree => (levels === 0 ? leaf : one(nested(levels - 1, two, one, leaf)))

const chains = (depths: ReadonlyArray<number>, leaves: ReadonlyArray<Tree>): ReadonlyArray<Tree> =>
  Array.flatMap(depths, (depth) => Array.flatMap(WRAPS, (one) => Array.flatMap(WRAPS, (two) => Array.map(leaves, (leaf) => nested(depth, one, two, leaf)))))

const plain = (kind: string) => (tree: Tree): BuiltCase => BuiltCase.Plain({ kind, tree })

const plains: ReadonlyArray<BuiltCase> = [
  ...Array.map([...small(1), ...small(2), ...small(3), ...small(4)], plain("small values")),
  ...Array.map(twice, plain("keys twice")),
  ...Array.map(Array.dedupe([...LITERALS, ...SPELLINGS, ...NOT_NUMBERS, ...EDGES]), (text) => plain("numbers")(num(text))),
  ...Array.flatMap(texts(UNITS, 2), (text) => Array.map([str(text), rec([[text, num("1")]]), tag(text), tag(`A${text}`)], plain("short texts"))),
  ...Array.flatMap(texts(TAG_UNITS, 3), (text) => Array.map([tag(text), tag(text, [num("1")])], plain("tags"))),
  ...Array.map(chains([255, 256, 257], [num("1"), arr([]), rec([]), tag("A"), tag("A", [rec([])])]), plain("the depth limit")),
]

// ── other limits ─────────────────────────────────────────────

const limited = (kind: string, tree: Tree, limits: Partial<Limits>, outer: Partial<Limits> = limits): BuiltCase =>
  BuiltCase.Limited({ kind, tree, parts: { ...DEFAULTS, ...limits }, outer: { ...DEFAULTS, ...outer } })

/** xₙ₊₁ of xₙ twice: small in memory, and long written out (§7.2). */
const doubled = (times: number, of: (t: Tree) => Tree): Tree => (times === 0 ? arr([]) : of(doubled(times - 1, of)))
const DOUBLES: ReadonlyArray<(t: Tree) => Tree> = [(t) => arr([t, t]), (t) => rec([["a", t], ["b", t]]), (t) => tag("T", [t, t]), (t) => tag("T", [rec([["a", t], ["b", t]])])]

/** Larger limits for the parts than for what is made of them, and than the ones that it is encoded with. */
const LARGE: Partial<Limits> = { depth: 400, number: 5000, exponent: 100_000 }
const larger: ReadonlyArray<Tree> = [num(repeated(2000)("7")), num("1e9999"), num("-1e-50000"), num("0.5")]

const limiteds: ReadonlyArray<BuiltCase> = [
  ...Array.flatMap([...small(1), ...small(2)], (tree) => Array.map(Array.range(1, 14), (text) => limited("a small text limit", tree, { text }))),
  ...Array.flatMap(DOUBLES, (of) => Array.flatMap(Array.range(0, 5), (times) => Array.map(Array.range(2 ** times, 5 * 2 ** times + 8), (text) => limited("shared parts", doubled(times, of), { text })))),
  ...Array.flatMap(chains([0, 1, 2, 3], [num("1"), arr([]), tag("A")]), (tree) => Array.map(Array.dedupe([Math.max(maxDepth(tree) - 1, 0), maxDepth(tree), maxDepth(tree) + 1]), (depth) => limited("a small depth limit", tree, { depth }))),
  ...Array.flatMap(["1", "12", "123", "-12", "0xff", "0b111", "1_2_3", "1.25", "1e5", "1e-12", "0e99"], (text) =>
    Array.flatMap(Array.range(1, 5), (n) => [limited("small number limits", num(text), { number: n }), limited("small number limits", arr([num(text)]), { exponent: n })])),
  ...Array.flatMap(larger, (part) => [
    limited("larger limits before", part, LARGE),
    ...Array.flatMap([arr([part]), rec([["a", part]]), tag("T", [part, part])], (tree) => [limited("larger limits before", tree, LARGE), limited("larger limits before", tree, LARGE, { depth: 256 })]),
  ]),
  ...Array.flatMap(WRAPS, (wrap) =>
    Array.flatMap([255, 256, 257, 300, 399, 400, 401], (depth) => {
      const tree = nested(depth, wrap, wrap, num("1"))
      return [limited("larger limits before", tree, LARGE), limited("larger limits before", tree, LARGE, { depth: 256 })]
    })),
]

export const builtLists: ReadonlyArray<BuiltCase> = [...plains, ...limiteds]
