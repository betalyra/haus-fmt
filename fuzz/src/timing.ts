/**
 * The hostile-input timing suite (fuzz/README.md, "Timing"): spec §7 "Work"
 * (rule limits.work.proportional) says parsing, the canonical form and the
 * other operations on data take time O(n log n) in their input. This runs
 * every binding's fuzz runner on families of hostile inputs that grow step
 * by step, and fails a family when a binding's time grows clearly faster
 * than its input, or its memory does (spec §7: parse memory linear in the
 * input). With `--flat`, it streams about 1 GB of small values through every
 * stream reader instead, whose peak memory must stay flat.
 *
 *   node fuzz/src/timing.ts                      every runner that is built, every family, parse/canonical/stream
 *   node fuzz/src/timing.ts --quick              the CI setting: small inputs, stop once two steps are judged
 *   node fuzz/src/timing.ts --runners rust,go --families keys-collide,hex-length --modes canonical
 *   node fuzz/src/timing.ts --max 32M --timeout 120 --rss 3000
 *   node fuzz/src/timing.ts --list                the families
 *   node fuzz/src/timing.ts --show keys-murmur     one family's smallest document
 *   node fuzz/src/timing.ts --program ocaml=PATH   a runner built elsewhere
 *   node fuzz/src/timing.ts --no-memory          the memory reported, not judged
 *   node fuzz/src/timing.ts --flat [--quick]     the flat-memory check: 16M, 64M, 1G (256M) of stream
 *   node fuzz/src/timing.ts --matrix [--quick] [--strict] [--cells alias,spread/chain]   the scaling matrix (scaling.ts, matrix.ts)
 *   node fuzz/src/timing.ts --matrix --list | --show CELL [--min N]
 *
 * Measuring (measure.ts). Each runner is called `program [MODE] DIR 1` on one document,
 * as the fuzzers call it (README, "The line formats"), so a call pays the
 * process start (a JVM, Python, Node), which would flatten the ratios at
 * small sizes. So the time of a tiny document (`0`) is measured first, the
 * runner's baseline, and subtracted: what is left is the work on the input.
 * While the work is tiny a step is timed once and the next step is two
 * doublings on; after that each step is timed three times (once with
 * --quick) and the fastest counts (noise only ever adds time).
 *
 * Judging. The ratio of a step is its work over the previous
 * step's, scaled to a doubling of the bytes, so 2 is linear and 4 quadratic
 * (`param` families keep the bytes fixed and double a parameter, a literal's
 * length or a nesting depth: linear work stays flat there, which shows as 2
 * too). n log n gives about 2.1–2.2 at these sizes. A step is judged only
 * when both its work and the previous one's are at least the floor (25 ms by
 * default): below it, start-up noise, the JIT and caches decide the ratio. A
 * family fails when two judged steps in a row have a ratio above 3: one
 * high ratio is often a garbage collection or a page-cache miss, two in a
 * row are not, and a quadratic binding gives 4 on every step. A suspected
 * failure is measured again (three more runs of the last three steps) before
 * it counts. A step that runs into the time limit when the previous step
 * predicted far less (ratio above 3 again) counts as a failed step too.
 *
 * Memory. Each run's peak RSS (its high-water mark) minus the baseline's,
 * the smallest of a step's runs, is judged the same way: its ratio per
 * doubling, judged when both steps took at least 32 MB (--mem-floor), a
 * failure at two judged ratios above 3 in a row (--no-memory: only report).
 *
 * Flat memory (--flat). Each runner's `--stream-stdin` mode reads one stream
 * from a pipe, made piece by piece as it is read (never on disk): 16M to
 * warm up (garbage-collected heaps grow to their working size), 64M as the
 * reference, then 1G (--flat-max; 256M with --quick). A runner fails when
 * its peak at the largest is more than 32 MB (--slack) above the
 * reference's: a reader that keeps its values or its input grows by the
 * bytes between the two, one that keeps nothing by a few MB at most. The same
 * with a stream that is no UTF-8, a run of continuation bytes, which a reader
 * must refuse before it has kept much of it.
 *
 * Safety. One runner call at a time, never in parallel. Each call has a time
 * limit (of CPU time, and a longer one by the clock) and an RSS watchdog: the process tree's resident memory is
 * polled every 25 ms and the tree is killed above the limit (1500 MB by
 * default; a warning, except with --flat, where it is the failure looked
 * for), since macOS enforces no memory cap and swapping would hurt the
 * machine. A family stops growing at its first failure, kill, crash, or
 * when the next step would likely exceed half the time limit.
 */
import type { Writable } from "node:stream"
import { existsSync, mkdtempSync, rmdirSync, unlinkSync, writeFileSync } from "node:fs"
import { tmpdir } from "node:os"
import { join } from "node:path"
import { parseArgs } from "node:util"
import { KNOWN } from "./known.ts"
import { runMatrix, selected } from "./matrix.ts"
import { CELLS, cellId, CONSTRUCTS, leftOut, OPS, SHAPES } from "./scaling.ts"
import { calls, fmtMs, fmtSize, measure, report, runWatched, stopWatching, table, Target, verdictText, watchMemory, type Case, type Result, type Series, type Settings, type Run, type Verdict } from "./measure.ts"

const root = new URL("../..", import.meta.url).pathname
// The runners' paths, as in runners.ts (not imported: it loads the TypeScript package, which a run without TypeScript needn't build).
const GO = join(root, "fuzz/.build/go-runner")
const SWIFT = join(root, "fuzz/.build/swift-runner")
const JVM = join(root, "fuzz/.build/jvm-runner/bin/jvm-runner")
const ZIG = join(root, "zig/zig-out/bin/zig-runner")
const OCAML = join(root, "ocaml/_build/default/fuzz/runner.exe")
const BLOOD = join(root, "fuzz/.build/blood-runner")

// ── The runners ─────────────────────────────────────────────────────────

type Mode = "parse" | "canonical" | "stream"
const MODES: readonly Mode[] = ["parse", "canonical", "stream"]

interface Binding {
  readonly name: string
  readonly program: string
  /** Arguments before the mode's. */
  readonly prefix?: readonly string[]
  /** Each mode's arguments; a mode the runner hasn't is left out. */
  readonly modes: Partial<Record<Mode, readonly string[]>>
  /** Whether the runner has `--stream-stdin`, one stream from standard input (`--flat`). */
  readonly stdin?: boolean
}

const standard = { parse: [], canonical: ["--canonical"], stream: ["--stream"] } as const
const BINDINGS: readonly Binding[] = [
  { name: "rust", program: join(root, "rust/target/release/examples/fuzz_runner"), modes: standard, stdin: true },
  { name: "typescript", program: process.execPath, prefix: [join(root, "fuzz/src/ts-runner.ts")], modes: standard, stdin: true },
  { name: "python", program: join(root, "python/.venv/bin/python"), prefix: [join(root, "python/fuzz/runner.py")], modes: standard, stdin: true },
  { name: "go", program: GO, modes: standard, stdin: true },
  { name: "zig", program: ZIG, modes: standard, stdin: true },
  { name: "jvm", program: JVM, modes: standard, stdin: true },
  { name: "swift", program: SWIFT, modes: standard, stdin: true },
  { name: "ocaml", program: OCAML, modes: standard, stdin: true },
  { name: "blood", program: BLOOD, modes: standard, stdin: true },
  { name: "roc", program: join(root, "fuzz/.build/roc-runner"), modes: standard, stdin: true },
  { name: "lean", program: join(root, "spec/lean/.lake/build/bin/haus-ref"), modes: { parse: ["--batch"], canonical: ["--canonical-batch"] } },
]

// ── The families ────────────────────────────────────────────────────────

/** What a document must give: accepted, or rejected with this code (spec §17). */
type Expect = "ok" | { readonly err: string }

interface Family {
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

const FAMILIES: readonly Family[] = [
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

interface Row extends Result {
  readonly names: readonly string[]
}

/** The sizes of a run. */
interface Sizes {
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

/** One directory for the whole run, its one case overwritten each time (and removed at the end). */
const DIR = mkdtempSync(join(tmpdir(), "haus-timing-"))

/** A document as a runner's input in one mode: `program [MODE] DIR 1`. */
function document(b: Binding, mode: Mode, text: string): Case {
  const bytes = new TextEncoder().encode(text)
  return {
    bytes: bytes.length,
    write: () => {
      writeFileSync(join(DIR, "00000.haus"), bytes)
      return [...(b.prefix ?? []), ...b.modes[mode]!, DIR, "1"]
    },
  }
}

/** A family's inputs in one mode. */
function series(b: Binding, mode: Mode, f: Family, s: Settings, sizes: Sizes): Series {
  const expected = [f.expect === "ok" ? "ok" : f.expect.err]
  if (f.kind === "size") {
    const inputs = []
    for (let n = sizes.min; n <= Math.min(sizes.max, f.cap ?? Infinity); n *= 2) inputs.push({ label: fmtSize(n), x: n, make: () => document(b, mode, f.gen(n, 0)) })
    return { inputs, outcome, expected }
  }
  // Quick runs take every other parameter (the last always).
  const params = s.enough > 0 ? f.params!.filter((_, i, all) => i % 2 === 0 || i === all.length - 1) : f.params!
  return { inputs: params.map((p) => ({ label: String(p), x: p, make: () => document(b, mode, f.gen(p, sizes.budget)) })), outcome, expected }
}

// ── Flat memory: a long stream through each stream reader ───────────────

/**
 * Small values of every kind for `--flat`, the i-th with i in it (so no two
 * are alike), each followed by `,\n`: about 60 bytes a value on average.
 */
const FLAT_VALUES: readonly ((i: number) => string)[] = [
  (i) => `{ id: ${i}, name: "item ${i}", tags: [A, B(${i % 7})], price: ${i}.25, ok: True }`,
  (i) => `"line ${i}: \\"quoted\\", a tab\\t, \\u{1F600} and é中"`,
  (i) => `// point ${i}\nPoint { x: ${i}, y: -${i % 1000}.5e3 }`,
  (i) => `x"00ff ${(i & 0xffff).toString(16).padStart(4, "0")}"`,
  (i) => `[1, 0x1F, -3.25, Some("x${i}"), None, { a: [], b: {} }]`,
  (i) => `"""\n  block ${i}\n  of text\n  """`,
  (i) => `/* ${i} */ T(${i}, "s", [${i}])`,
]

/**
 * The streams of `--flat`: `values`, small values without end, each read and
 * dropped; and one value that never ends and isn't UTF-8, a run of
 * continuation bytes (0x80) outside and inside a string. A reader must refuse
 * such a run (spec §4) before it has kept much of it: one that counts
 * characters towards the value limit counts none there.
 */
const FLAT_STREAMS = ["values", "continuation", "continuation-in-string"] as const
type FlatKind = (typeof FLAT_STREAMS)[number]
const CONTINUATION = Buffer.alloc(MI, 0x80)

/** A stream of about `total` bytes, made piece by piece as it is written (never all in memory, never on disk). */
class FlatStream {
  readonly kind: FlatKind
  readonly total: number
  values = 0
  bytes = 0
  constructor(kind: FlatKind, total: number) {
    this.kind = kind
    this.total = total
  }
  /** The next piece, about 1 MB, of whole values; undefined at the end. */
  next(): Buffer | undefined {
    if (this.bytes >= this.total) return undefined
    if (this.kind !== "values") {
      const piece = this.bytes === 0 && this.kind === "continuation-in-string" ? Buffer.from('"') : CONTINUATION
      this.bytes += piece.length
      return piece
    }
    const parts: string[] = []
    for (let len = 0; len < MI && this.bytes + len < this.total; this.values++) {
      const v = FLAT_VALUES[this.values % FLAT_VALUES.length]!(this.values) + ",\n"
      parts.push(v)
      len += v.length
    }
    const piece = Buffer.from(parts.join(""))
    this.bytes += piece.length
    return piece
  }
  /** Writes the stream to `stdin`, waiting while the pipe is full, and ends it. */
  async feed(stdin: Writable): Promise<void> {
    for (let piece; (piece = this.next()) !== undefined; ) {
      if (stdin.destroyed) return
      if (!stdin.write(piece))
        await new Promise<void>((resolve) => {
          const go = () => {
            stdin.off("drain", go)
            stdin.off("close", go)
            resolve()
          }
          stdin.on("drain", go)
          stdin.on("close", go)
        })
    }
    stdin.end()
  }
}

interface FlatStep {
  readonly bytes: number
  readonly values: number
  readonly ms: number
  readonly peakMb?: number
}

interface FlatRow {
  readonly binding: string
  readonly kind: FlatKind
  readonly steps: FlatStep[]
  verdict: Verdict
  readonly notes: string[]
}

interface FlatSettings {
  readonly sizes: readonly number[]
  readonly timeoutMs: number
  readonly rssMb: number
  /** The most the peak RSS may grow from the smallest stream to the largest, in MB. */
  readonly slackMb: number
}

/** Sends growing streams of one kind through one runner's stream reader (`--stream-stdin`): its peak RSS must stay flat. */
async function flatRow(b: Binding, kind: FlatKind, s: FlatSettings, again = true): Promise<FlatRow> {
  const row: FlatRow = { binding: b.name, kind, steps: [], verdict: { kind: "pass" }, notes: [] }
  for (const size of s.sizes) {
    const prev = row.steps.at(-1)
    // Stop before a stream that would take most of the time limit at the speed so far.
    if (prev && (prev.ms * size) / prev.bytes > s.timeoutMs * 0.8) {
      row.notes.push(`stopped before ${fmtSize(size)}: about ${fmtMs((prev.ms * size) / prev.bytes)} at ${(prev.bytes / MI / (prev.ms / 1000)).toFixed(0)} MB/s, past --timeout`)
      break
    }
    const stream = new FlatStream(kind, size)
    const r = await runWatched(b.program, [...(b.prefix ?? []), "--stream-stdin"], s.timeoutMs, s.rssMb, (stdin) => stream.feed(stdin))
    const right = kind === "values" ? r.stdout.trim() === `ok ${stream.values}` : /^err \d+ \d+ [a-z]/.test(r.stdout)
    if (r.killed === "rss") {
      // Small values in a reader that keeps nothing never come near the watchdog: this is the failure the check looks for.
      row.verdict = { kind: "fail", why: `${fmtSize(size)}: killed above ${s.rssMb} MB of memory${prev?.peakMb !== undefined ? `, after ${prev.peakMb} MB at ${fmtSize(prev.bytes)}` : ""}` }
      break
    }
    if (r.killed === "time") {
      row.verdict = { kind: "warn", why: `${fmtSize(size)}: no answer within ${s.timeoutMs / 1000} s` }
      break
    }
    if (r.status !== 0 || !right) {
      row.verdict = { kind: "crash", why: `${fmtSize(size)}: ${r.signal ? `signal ${r.signal}` : `exit ${r.status}`}, output ${JSON.stringify(r.stdout.slice(0, 120))}, expected ${kind === "values" ? `"ok ${stream.values}"` : "an error"} ${r.stderr.trim().split("\n").slice(-2).join(" | ").slice(0, 200)}` }
      break
    }
    // A reader that refuses the first bytes can end before its memory is read: it had no time to take any.
    row.steps.push({ bytes: size, values: stream.values, ms: r.ms, peakMb: r.peakMb ?? (kind === "values" ? undefined : 0) })
    console.error(`  ${b.name} ${kind} ${fmtSize(stream.bytes)}: ${stream.values} values, ${fmtMs(r.ms)}, peak ${r.peakMb ?? "?"} MB`)
  }
  // The first stream is the warm-up: the reference is the second.
  const ref = row.steps[1], last = row.steps[2]
  if (row.verdict.kind === "pass" && ref?.peakMb !== undefined && last?.peakMb !== undefined) {
    const grew = last.peakMb - ref.peakMb
    // One late garbage collection can look like growth: it counts when it happens twice.
    if (grew > s.slackMb && again) return flatRow(b, kind, s, false)
    if (grew > s.slackMb)
      row.verdict = { kind: "fail", why: `peak ${ref.peakMb} MB at ${fmtSize(ref.bytes)} → ${last.peakMb} MB at ${fmtSize(last.bytes)}: grew ${grew} MB (at most ${s.slackMb})` }
  } else if (row.verdict.kind === "pass") row.verdict = { kind: "warn", why: "the reference or the largest stream has no peak measured: nothing to compare" }
  return row
}

function flatReport(rows: readonly FlatRow[]): string {
  const cells = rows.map((r) => {
    const peaks = r.steps.map((st) => `${fmtSize(st.bytes)} ${st.peakMb ?? "?"}`).join(", ")
    const ref = r.steps[1], last = r.steps.at(-1)
    const grew = ref?.peakMb !== undefined && last?.peakMb !== undefined && ref !== last ? `${last.peakMb - ref.peakMb}` : "-"
    const speed = last ? `${(last.bytes / MI / (last.ms / 1000)).toFixed(0)}` : "-"
    const time = last ? fmtMs(last.ms) : "-"
    return [r.binding, r.kind, peaks, grew, speed, time, verdictText(r.verdict) + (r.notes.length ? `  [${r.notes.join("; ")}]` : "")]
  })
  return table(["binding", "stream", "size: peak RSS (MB)", "grew (MB, 2nd→last)", "MB/s", "time", "verdict"], cells)
}

// ── Main ────────────────────────────────────────────────────────────────

const { values: a } = parseArgs({
  options: {
    runners: { type: "string" },
    families: { type: "string" },
    modes: { type: "string" },
    quick: { type: "boolean", default: false },
    min: { type: "string" },
    max: { type: "string" },
    budget: { type: "string" },
    timeout: { type: "string" },
    rss: { type: "string" },
    floor: { type: "string" },
    list: { type: "boolean", default: false },
    program: { type: "string", multiple: true },
    show: { type: "string" },
    "no-memory": { type: "boolean", default: false },
    "mem-floor": { type: "string" },
    flat: { type: "boolean", default: false },
    "flat-max": { type: "string" },
    slack: { type: "string" },
    matrix: { type: "boolean", default: false },
    cells: { type: "string" },
    strict: { type: "boolean", default: false },
  },
})

const parseSize = (s: string): number => {
  const m = /^(\d+(?:\.\d+)?)([KkMmGg]?)$/.exec(s)
  if (!m) throw new Error(`not a size: ${s} (write 64K, 8M, 1G or a number of bytes)`)
  const unit = { G: 1024 * MI, M: MI, K: 1024 }[m[2]!.toUpperCase()] ?? 1
  return Math.round(Number(m[1]) * unit)
}

if (a.list && a.matrix) {
  const known = (id: string) => KNOWN.filter((k) => k.cells.includes(id)).map((k) => `${k.finding}: ${k.bindings.join(", ")}`).join("; ")
  for (const c of selected(a.cells?.split(","))) console.log(`${cellId(c).padEnd(44)} ${c.sizes.join("/").padEnd(20)} ${c.about}${known(cellId(c)) ? `  [known, ${known(cellId(c))}]` : ""}`)
  console.log("\nLeft out:")
  for (const c of CONSTRUCTS) for (const s of SHAPES) for (const op of OPS) if (!CELLS.some((x) => x.construct === c && x.shape === s && x.op === op)) console.log(`${`${c}/${s}/${op}`.padEnd(44)} ${leftOut(c, s, op)}`)
  process.exit(0)
}
if (a.list) {
  for (const f of FAMILIES) console.log(`${f.name.padEnd(18)} ${f.kind.padEnd(5)} ${f.expect === "ok" ? "ok" : f.expect.err}  ${f.about}`)
  process.exit(0)
}

const max = a.max ? parseSize(a.max) : a.quick ? MI : 8 * MI
const sizes: Sizes = {
  min: a.min ? parseSize(a.min) : a.quick ? 256 * 1024 : 64 * 1024,
  max,
  budget: a.budget ? parseSize(a.budget) : Math.max(64 * 1024, max / 4),
}
const settings: Settings = {
  timeoutMs: (a.timeout ? Number(a.timeout) : a.quick ? (a.matrix ? 6 : 10) : a.matrix ? 30 : 60) * 1000,
  rssMb: a.rss ? Number(a.rss) : a.matrix ? 3000 : 1500,
  floorMs: a.floor ? Number(a.floor) : 25,
  // Halfway between linear (2) and quadratic (4) for the matrix, whose inputs were made to be one or the other.
  threshold: a.matrix ? 2 ** 1.5 : 3,
  // The matrix's crashes come at its largest sizes.
  enough: a.quick && !a.matrix ? 2 : 0,
  repeats: a.quick ? 1 : 3,
  memory: !a["no-memory"],
  memFloorMb: a["mem-floor"] ? Number(a["mem-floor"]) : 32,
}

if (a.show && a.matrix) {
  const c = CELLS.find((x) => cellId(x) === a.show)
  if (!c) throw new Error(`unknown cell: ${a.show}`)
  const { schema, tree, data } = c.gen(a.min ? Number(a.min) : c.sizes[0])
  for (const [name, text] of Object.entries(tree?.files ?? { ...(schema === undefined ? {} : { schema }), ...(data === undefined ? {} : { data }) })) console.log(`// ── ${name}\n${text}`)
  process.exit(0)
}
if (a.show) {
  // `--show FAMILY`: print its document at the smallest size (or its first parameter), to look at.
  const f = FAMILIES.find((x) => x.name === a.show)
  if (!f) throw new Error(`unknown family: ${a.show}`)
  process.stdout.write(f.kind === "size" ? f.gen(sizes.min, 0) : f.gen(f.params![0]!, sizes.min))
  process.exit(0)
}

const pick = <T extends { name: string }>(all: readonly T[], list: string | undefined, what: string): T[] => {
  if (!list) return [...all]
  const names = list.split(",").filter((x) => x)
  for (const n of names) if (!all.some((x) => x.name === n)) throw new Error(`unknown ${what}: ${n} (known: ${all.map((x) => x.name).join(", ")})`)
  return all.filter((x) => names.includes(x.name))
}

const families = pick(FAMILIES, a.families, "family")
const modes = a.modes ? (a.modes.split(",") as Mode[]) : [...MODES]
for (const md of modes) if (!MODES.includes(md)) throw new Error(`unknown mode: ${md} (known: ${MODES.join(", ")})`)
// `--program ocaml=PATH`: time a runner built elsewhere.
const programs = new Map((a.program ?? []).map((p) => p.split("=", 2) as [string, string]))
for (const name of programs.keys()) if (!BINDINGS.some((b) => b.name === name)) throw new Error(`--program: unknown runner ${name}`)
let bindings = pick(BINDINGS, a.runners, "runner").map((b) => (programs.has(b.name) ? { ...b, program: programs.get(b.name)! } : b))
const missing = bindings.filter((b) => !existsSync(b.program))
if (missing.length) console.error(`not built, skipped: ${missing.map((b) => b.name).join(", ")} (sh fuzz/build.sh …)`)
bindings = bindings.filter((b) => existsSync(b.program))
if (a.runners && missing.length) process.exitCode = 1

if (a.matrix) {
  if (!(await watchMemory())) {
    console.error("timing: can't read the runners' memory here (no /proc, python3 or ps): the matrix needs its memory limit")
    process.exit(2)
  }
  const passed = await runMatrix({ bindings, quick: a.quick, settings, only: a.cells?.split(","), strict: a.strict })
  stopWatching()
  rmdirSync(DIR)
  // An exit doesn't wait for what is still to be written to a pipe (a CI log): the summary would be cut off.
  await new Promise((written) => process.stdout.write("", written))
  process.exit(passed ? (process.exitCode ?? 0) : 1)
}

if (a.flat) {
  // `--flat`: the flat-memory check of the stream readers (fuzz/README.md, "Timing").
  // A JVM's heap grows as it likes up to a quarter of the machine's memory (300 to 690 MB here), which says nothing. In one of this size a reader that keeps what it read runs out of it.
  process.env.JAVA_TOOL_OPTIONS = `${process.env.JAVA_TOOL_OPTIONS ?? ""} -Xmx128m`.trim()
  const top = a["flat-max"] ? parseSize(a["flat-max"]) : a.quick ? 256 * MI : 1024 * MI
  const flatSettings: FlatSettings = {
    // A warm-up stream (garbage-collected heaps grow to their working size), the reference, the largest.
    sizes: [Math.min(64 * MI, top / 4) / 4, Math.min(64 * MI, top / 4), top],
    timeoutMs: (a.timeout ? Number(a.timeout) : 600) * 1000,
    rssMb: a.rss ? Number(a.rss) : 1500,
    slackMb: a.slack ? Number(a.slack) : 32,
  }
  const without = bindings.filter((b) => !b.stdin)
  if (without.length) console.error(`no --stream-stdin mode, skipped: ${without.map((b) => b.name).join(", ")}`)
  console.error(
    `flat: ${bindings.filter((b) => b.stdin).map((b) => b.name).join(", ")}; streams of ${flatSettings.sizes.map(fmtSize).join(", ")} of small values; ` +
      `limit ${flatSettings.timeoutMs / 1000} s and ${flatSettings.rssMb} MB per call; fail: the peak RSS grows more than ${flatSettings.slackMb} MB from the second (the first warms up) to the last`,
  )
  if (!(await watchMemory())) {
    console.error("timing: can't read the runners' memory here (no /proc, python3 or ps): --flat has nothing to measure")
    process.exit(2)
  }
  const flatRows: FlatRow[] = []
  const started = Date.now()
  for (const b of bindings.filter((x) => x.stdin)) {
    const t0 = Date.now()
    for (const kind of FLAT_STREAMS) flatRows.push(await flatRow(b, kind, flatSettings))
    console.error(`${b.name}: ${((Date.now() - t0) / 1000).toFixed(0)} s`)
  }
  stopWatching()
  rmdirSync(DIR)
  console.log(flatReport(flatRows))
  const known = (r: FlatRow) => KNOWN.find((k) => k.bindings.includes(r.binding) && k.cells.includes(`flat/${r.kind}`))
  const failed = flatRows.filter((r) => r.verdict.kind === "fail" || r.verdict.kind === "crash")
  const fresh = failed.filter((r) => !known(r))
  const stale = flatRows.filter((r) => r.verdict.kind === "pass" && known(r))
  for (const r of failed) if (known(r)) console.log(`known: ${r.binding} flat/${r.kind} (${known(r)!.finding})`)
  for (const r of stale) console.log(`now passing, take it out of fuzz/src/known.ts: ${r.binding} flat/${r.kind} (${known(r)!.finding})`)
  console.log(`\n${flatRows.length} streams in ${((Date.now() - started) / 1000).toFixed(0)} s: ${fresh.length} new failures, ${failed.length - fresh.length} known, ${stale.length} known but now passing`)
  process.exit(fresh.length || (a.strict && stale.length) ? 1 : (process.exitCode ?? 0))
}

console.error(
  `timing: ${bindings.map((b) => b.name).join(", ")}; modes ${modes.join(", ")}; ${families.length} families; ` +
    `sizes ${fmtSize(sizes.min)}→${fmtSize(sizes.max)}, param budget ${fmtSize(sizes.budget)}; ` +
    `limit ${settings.timeoutMs / 1000} s and ${settings.rssMb} MB per call; floor ${settings.floorMs} ms and ${settings.memFloorMb} MB; ` +
    `fail: ratio > ${settings.threshold} twice in a row (time${settings.memory ? " or memory" : "; memory only reported"})`,
)

if (settings.rssMb > 0) {
  if (!(await watchMemory())) {
    console.error("timing: can't read the runners' memory here (no /proc, python3 or ps), so there's no RSS watchdog; --rss 0 runs without it")
    process.exit(2)
  }
}

const COLUMNS = ["binding", "mode", "family"]
const rows: Row[] = []
const started = Date.now()
for (const b of bindings) {
  const t0 = Date.now()
  const calls0 = calls
  for (const md of modes) {
    if (!b.modes[md]) continue
    const target = new Target(b.program, settings)
    const bad = await target.measureBaseline(document(b, md, "0"))
    if (bad) {
      console.error(`${b.name} ${md}: the baseline run failed (${bad.killed ?? bad.signal ?? `exit ${bad.status}`}): ${bad.stderr.trim().slice(0, 300)}`)
      process.exitCode = 1
      continue
    }
    for (const f of families) {
      // A document rejected before its value is built gives no canonical form: canonical mode would time parsing again.
      if (md === "canonical" && f.expect !== "ok") continue
      // Quick runs leave parse mode to the rejected documents: canonical mode parses the accepted ones too, with less output.
      if (a.quick && !a.modes && md === "parse" && f.expect === "ok") continue
      const row = { names: [b.name, md, f.name], ...(await measure(target, series(b, md, f, settings, sizes))) }
      rows.push(row)
      console.error(report(COLUMNS, [row]).split("\n")[1])
    }
  }
  console.error(`${b.name}: ${((Date.now() - t0) / 1000).toFixed(0)} s, ${calls - calls0} runner calls`)
}

stopWatching()
if (existsSync(join(DIR, "00000.haus"))) unlinkSync(join(DIR, "00000.haus"))
rmdirSync(DIR)
console.log(report(COLUMNS, rows))
const failed = rows.filter((r) => r.verdict.kind === "fail" || r.verdict.kind === "crash")
const warned = rows.filter((r) => r.verdict.kind === "warn")
console.log(
  `\n${rows.length} runs in ${((Date.now() - started) / 1000).toFixed(0)} s: ${failed.length} failed` + (warned.length ? `, ${warned.length} warned (memory, or a high ratio not confirmed)` : ""),
)
if (failed.length) process.exitCode = 1
