/**
 * The families of the timing suite (timing.ts; fuzz/README.md, "Timing"): the
 * hostile documents, how a runner gets them, and the settings they run with.
 */
import { writeFileSync } from "node:fs"
import { join } from "node:path"
import { fmtSize, type Case, type Run, type Series, type Settings } from "./measure.ts"
import type { Binding, Mode } from "./timing-runners.ts"

// ── The families ────────────────────────────────────────────────────────

/** What a document must give: accepted, or rejected with this code (spec §17). */
type Expect = "ok" | { readonly err: string }

export interface Family {
  readonly name: string
  readonly about: string
  readonly expect: Expect
  /**
   * `size`: the document grows to about `n` bytes (`gen(n)`), up to `cap`
   * bytes (a limit of §7 the family must stay within).
   * `param`: the document stays at about `budget` bytes while its parameter
   * runs through `params` (`gen(p, budget)`).
   */
  readonly kind: "size" | "param"
  readonly gen: (n: number, budget: number) => string
  readonly params?: readonly number[]
  readonly cap?: number
}

/** Items `item(0)`, `item(1)`, … joined by `sep` until about `n` characters. */
function fill(n: number, item: (i: number) => string, sep = ""): string {
  const parts: string[] = []
  for (let i = 0, len = 0; len < n; i++) {
    const s = item(i)
    parts.push(s)
    len += s.length + sep.length
  }
  return parts.join(sep)
}

/** 2^20 keys of 40 characters that all hash alike under `h = 31·h + c` (Java's String.hashCode and its kin): "Aa" and "BB" collide, and so do their concatenations. */
const collide = (i: number): string => {
  let s = "_"
  for (let b = 0; b < 20; b++) s += (i >> b) & 1 ? "BB" : "Aa"
  return s
}

/**
 * Keys that collide in MurmurHash3 (x86, 32 bits; OCaml's `Hashtbl.hash`,
 * Guava, Scala) whatever its seed. A block w is mixed as
 * k = rotl(w·c1, 15)·c2, then h = rotl(h ^ k, 13)·5 + c. Flipping bit 18 of
 * one block's k flips only bit 31 of h after it (a rotation moves it to the
 * top bit, where ·5 and + c carry nothing out), and flipping bit 31 of the
 * next block's k flips it back: so two 8-byte segments AB and A'B' leave the
 * same h for every h before them. A key of k such segments has 2^k
 * spellings with one hash, after a 4-byte prefix (the blocks stay aligned).
 */
const murmurPairs = ((): [string, string][] => {
  const C1 = 0xcc9e2d51, C2 = 0x1b873593
  const inverse = (a: number) => {
    let x = a // Newton's iteration for the inverse of an odd number mod 2^32
    for (let i = 0; i < 5; i++) x = Math.imul(x, 2 - Math.imul(a, x))
    return x
  }
  const I1 = inverse(C1), I2 = inverse(C2)
  const mix = (w: number) => Math.imul(((Math.imul(w, C1) << 15) | (Math.imul(w, C1) >>> 17)), C2)
  const unmix = (k: number) => {
    const x = Math.imul(k, I2)
    return Math.imul((x >>> 15) | (x << 17), I1)
  }
  const utf8 = new TextDecoder("utf-8", { fatal: true })
  /** The block's 4 bytes (little-endian) as the text of a quoted key, if they are one by themselves: valid UTF-8, no control or bidi character, no `"` or `\`. */
  const text = (w: number): string | undefined => {
    try {
      const s = utf8.decode(new Uint8Array([w & 0xff, (w >>> 8) & 0xff, (w >>> 16) & 0xff, w >>> 24]))
      return /^[^\x00-\x1f\x7f-\x9f"\\\u202a-\u202e\u2066-\u2069]*$/u.test(s) ? s : undefined
    } catch {
      return undefined
    }
  }
  /** A block whose partner, its k differing by `delta`, is key text too (about 1 in 20 candidates for 2^18, ASCII-only never). */
  const find = (delta: number): [string, string] => {
    for (let i = 1; i < 1e7; i++) {
      const w = Math.imul(i, 0x9e3779b1)
      const a = text(w), b = a === undefined ? undefined : text(unmix(mix(w) ^ delta))
      if (b !== undefined) return [a!, b]
    }
    throw new Error("no MurmurHash3 block pair found")
  }
  const a = find(1 << 18), b = find(0x80000000)
  return [[a[0] + b[0], a[1] + b[1]]]
})()
/** The i-th key of 2^20 that collide, quoted. */
const murmurKey = (i: number): string => {
  let s = "kkkk"
  for (let bit = 0; bit < 20; bit++) s += murmurPairs[0]![(i >> bit) & 1]
  return `"${s}"`
}

const HEX = "0123456789abcdefFEDCBA"
const digits = (len: number, alphabet: string, seed: number) => {
  let s = ""
  for (let i = 0; i < len; i++) s += alphabet[(i * 7 + seed * 13) % alphabet.length]
  return s
}

/** A value nested `depth` levels deep, its levels cycling through an array, a record, a payload in parentheses and a record payload (spec §7: each is one level). */
function nest(depth: number, inner = "0"): string {
  const open = ["[", "{ a: ", "T(", "T { a: "]
  const close = ["]", " }", ")", " }"]
  let o = "", c = ""
  for (let i = 0; i < depth; i++) {
    o += open[i % 4]
    c = close[i % 4] + c
  }
  return o + inner + c
}

const MI = 1 << 20
/** The string limit of §7, in characters; the bytes of the string families are characters too, nearly. */
const STRING_LIMIT = 16 * MI

export const FAMILIES: readonly Family[] = [
  // Records and keys.
  { name: "keys-many", about: "one record with many distinct short keys", kind: "size", expect: "ok", gen: (n) => `{ ${fill(n, (i) => `k${i}: 0`, ", ")} }` },
  { name: "keys-collide", about: "many keys with equal hashes under h = 31·h + c (Aa/BB blocks)", kind: "size", expect: "ok", gen: (n) => `{ ${fill(n, (i) => `${collide(i)}: 0`, ", ")} }` },
  { name: "keys-murmur", about: "many keys with equal MurmurHash3 hashes whatever the seed (OCaml's Hashtbl.hash)", kind: "size", expect: "ok", gen: (n) => `{ ${fill(n, (i) => `${murmurKey(i)}: 0`, ", ")} }` },
  { name: "keys-prefix", about: "many keys sharing a 200-character prefix, different only at the end", kind: "size", expect: "ok", gen: (n) => `{ ${fill(n, (i) => `k${"x".repeat(200)}${i}: 0`, ", ")} }` },
  { name: "dup-late", about: "many keys, then the first key again at the end", kind: "size", expect: { err: "duplicate-key" }, gen: (n) => `{ ${fill(n, (i) => `k${i}: 0`, ", ")}, k0: 1 }` },
  { name: "dup-late-murmur", about: "many keys colliding in MurmurHash3, then the first again at the end", kind: "size", expect: { err: "duplicate-key" }, gen: (n) => `{ ${fill(n, (i) => `${murmurKey(i)}: 0`, ", ")}, ${murmurKey(0)}: 1 }` },
  { name: "key-long", about: "one key of n characters", kind: "size", expect: "ok", cap: STRING_LIMIT, gen: (n) => `{ k${"a".repeat(n)}: 0 }` },
  { name: "tag-long", about: "one tag of n characters", kind: "size", expect: "ok", cap: STRING_LIMIT, gen: (n) => `T${"a".repeat(n)}` },
  // Wide values, lines, comments.
  { name: "wide-array", about: "one array of n/2 elements on one line", kind: "size", expect: "ok", gen: (n) => `[${fill(n, () => "0", ",")}]` },
  { name: "wide-payload", about: "one variant with n/3 arguments", kind: "size", expect: "ok", gen: (n) => `T(${fill(n, () => "0", ", ")})` },
  { name: "many-lines", about: "one array with an element on each of n/5 lines", kind: "size", expect: "ok", gen: (n) => `[\n${fill(n, () => "  0,\n")}]` },
  { name: "many-values", about: "a stream of n/3 top-level values", kind: "size", expect: "ok", gen: (n) => fill(n, () => "0,\n") },
  { name: "line-error", about: "a long line with an error at its end (its column is counted)", kind: "size", expect: { err: "unexpected-closer" }, gen: (n) => `[${fill(n, () => "0", ", ")} }` },
  { name: "lines-error", about: "many lines with an error at the end (its line is counted)", kind: "size", expect: { err: "unexpected-closer" }, gen: (n) => `[\n${fill(n, () => "0", ",\n")}\n}` },
  { name: "comments-many", about: "n/12 line comments before a value", kind: "size", expect: "ok", gen: (n) => `${fill(n, () => "// comment\n")}0` },
  { name: "comment-nested", about: "block comments nested n/6 deep (comments have no depth limit)", kind: "size", expect: "ok", gen: (n) => `${"/* ".repeat(n / 5)}${"*/ ".repeat(n / 5)}0` },
  // Strings and byte strings.
  { name: "string-plain", about: "one string of n characters", kind: "size", expect: "ok", cap: STRING_LIMIT, gen: (n) => `"${"a".repeat(n)}"` },
  { name: "string-escapes", about: "one string of escapes only", kind: "size", expect: "ok", cap: STRING_LIMIT, gen: (n) => `"${fill(n, () => '\\n\\"\\\\\\t\\u{1F600}\\u{0}')}"` },
  { name: "string-unicode", about: "one string of 2-, 3- and 4-byte UTF-8 characters", kind: "size", expect: "ok", cap: STRING_LIMIT, gen: (n) => `"${fill(n, () => "é中😀a")}"` },
  { name: "block-string", about: "one block string of many indented lines", kind: "size", expect: "ok", cap: STRING_LIMIT, gen: (n) => `"""\n${fill(n, () => "    line\\t of text\n")}    """` },
  { name: "bytes-long", about: "one byte string of n/2.5 bytes", kind: "size", expect: "ok", cap: STRING_LIMIT, gen: (n) => `x"${fill(n, () => "00ff ")}"` },
  // Numbers, at their limits (§7: 1000 characters, 829 hex digits, exponent 6144).
  { name: "hex-max", about: "many hex literals of 829 digits (the limit)", kind: "size", expect: "ok", gen: (n) => `[${fill(n, (i) => `0x${digits(829, HEX, i)}`, ", ")}]` },
  { name: "decimal-max", about: "many integers of 1000 digits (the limit)", kind: "size", expect: "ok", gen: (n) => `[${fill(n, (i) => `-${digits(999, "123456789", i)}`, ", ")}]` },
  { name: "exponent-max", about: "many numbers with exponents of ±6144 (the limit)", kind: "size", expect: "ok", gen: (n) => `[${fill(n, (i) => ["1.5e6144", "-7e-6144", "0.000e+6144", "9_9.9_9E-6_144"][i % 4]!, ", ")}]` },
  {
    name: "hex-length", about: "hex literals of L digits, L doubling up to 829, the bytes fixed", kind: "param", expect: "ok",
    params: [13, 26, 52, 104, 208, 416, 829],
    gen: (L, budget) => `[${fill(budget, (i) => `0x${digits(L, HEX, i)}`, ", ")}]`,
  },
  {
    name: "decimal-length", about: "integers of L digits, L doubling up to 1000, the bytes fixed", kind: "param", expect: "ok",
    params: [15, 31, 62, 125, 250, 500, 999],
    gen: (L, budget) => `[${fill(budget, (i) => `-${digits(L, "123456789", i)}`, ", ")}]`,
  },
  {
    name: "fraction-length", about: "fractions of L digits (trailing zeros in every other), L doubling up to 1000", kind: "param", expect: "ok",
    params: [15, 31, 62, 125, 250, 500, 998],
    gen: (L, budget) => `[${fill(budget, (i) => (i % 2 ? `0.${digits(L - 1, "0123456789", i)}1` : `1.${"0".repeat(L)}`), ", ")}]`,
  },
  {
    name: "exponent-size", about: "short numbers whose exponent E doubles up to 6144, the bytes about fixed", kind: "param", expect: "ok",
    params: [12, 24, 48, 96, 192, 384, 768, 1536, 3072, 6144],
    gen: (E, budget) => `[${fill(budget, (i) => [`1e${E}`, `-2.5e-${E}`, `0x1F`, `7E+${E}`][i % 4]!, ", ")}]`,
  },
  // Depth (§7: 256).
  {
    name: "depth", about: "values nested d deep, d doubling up to 256 (the limit), the bytes fixed", kind: "param", expect: "ok",
    params: [4, 8, 16, 32, 64, 128, 256],
    gen: (d, budget) => fill(budget, () => nest(d), ",\n"),
  },
  { name: "deep-many", about: "many values nested 256 deep (the limit)", kind: "size", expect: "ok", gen: (n) => fill(n, () => nest(256), ",\n") },
  { name: "deep-past", about: "a value nested 257 deep (one past the limit) around n bytes", kind: "size", expect: { err: "nesting-too-deep" }, gen: (n) => `${"[".repeat(257)}${fill(n, () => "0", ",")}${"]".repeat(257)}` },
]

// ── Measuring a family ──────────────────────────────────────────────────

/** The sizes of a run. */
export interface Sizes {
  readonly min: number
  readonly max: number
  readonly budget: number
}

/** What a runner's one line says: ok, or the error's code. */
function outcome(r: Run): string | undefined {
  if (r.lines !== 1) return undefined
  if (r.stdout.startsWith("ok ")) return "ok"
  return /^err \d+ \d+ ([a-z0-9-]+)/.exec(r.stdout)?.[1]
}

/** A document as a runner's input in one mode: `program [MODE] DIR 1`. `dir` is one for the whole run, its one case overwritten each time. */
export function document(b: Binding, mode: Mode, text: string, dir: string): Case {
  const bytes = new TextEncoder().encode(text)
  return {
    bytes: bytes.length,
    write: () => {
      writeFileSync(join(dir, "00000.haus"), bytes)
      return [...(b.prefix ?? []), ...b.modes[mode]!, dir, "1"]
    },
  }
}

/** A family's inputs in one mode. */
export function series(b: Binding, mode: Mode, f: Family, s: Settings, sizes: Sizes, dir: string): Series {
  const expected = [f.expect === "ok" ? "ok" : f.expect.err]
  if (f.kind === "size") {
    const inputs = []
    for (let n = sizes.min; n <= Math.min(sizes.max, f.cap ?? Infinity); n *= 2) inputs.push({ label: fmtSize(n), x: n, make: () => document(b, mode, f.gen(n, 0), dir) })
    return { inputs, outcome, expected }
  }
  // Quick runs take every other parameter (the last always).
  const params = s.enough > 0 ? f.params!.filter((_, i, all) => i % 2 === 0 || i === all.length - 1) : f.params!
  return { inputs: params.map((p) => ({ label: String(p), x: p, make: () => document(b, mode, f.gen(p, sizes.budget), dir) })), outcome, expected }
}


/** What the modes run by default, and what `--quick` does: the CI setting. */
export const sizesOf = (quick: boolean): Sizes => {
  // A quick run of a slow binding stops long before 4 MiB, once two steps were judged (`enough`): only the fast ones, which
  // have too little work to judge in 1 MiB, go on.
  const max = quick ? 4 * MI : 8 * MI
  return { min: quick ? 256 * 1024 : 64 * 1024, max, budget: quick ? 512 * 1024 : 2 * MI }
}

export const settingsOf = (matrix: boolean, quick: boolean): Settings => ({
  timeoutMs: (quick ? (matrix ? 6 : 10) : matrix ? 30 : 60) * 1000,
  rssMb: matrix ? 3000 : 1500,
  floorMs: 25,
  // Halfway between linear (2) and quadratic (4) for the matrix, whose inputs were made to be one or the other.
  threshold: matrix ? 2 ** 1.5 : 3,
  // The matrix's crashes come at its largest sizes.
  enough: quick && !matrix ? 2 : 0,
  repeats: quick ? 1 : 3,
  memory: true,
  memFloorMb: 32,
})

/** Whether a family is worth a mode's time. `all`: the modes were asked for by name. */
export const isRun = (mode: Mode, f: Family, quick: boolean, all: boolean): boolean => {
  // A document rejected before its value is built gives no canonical form: canonical mode would time parsing again.
  if (mode === "canonical" && f.expect !== "ok") return false
  // Quick runs leave parse mode to the rejected documents: canonical mode parses the accepted ones too, with less output.
  return !(quick && !all && mode === "parse" && f.expect === "ok")
}
