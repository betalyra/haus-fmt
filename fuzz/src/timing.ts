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
 *
 * Measuring. Each runner is called `program [MODE] DIR 1` on one document,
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
 * bytes between the two, one that keeps nothing by a few MB at most.
 *
 * Safety. One runner call at a time, never in parallel. Each call has a time
 * limit (SIGKILL) and an RSS watchdog: the process tree's resident memory is
 * polled every 100 ms and the tree is killed above the limit (1500 MB by
 * default; a warning, except with --flat, where it is the failure looked
 * for), since macOS enforces no memory cap and swapping would hurt the
 * machine. A family stops growing at its first failure, kill, crash, or
 * when the next step would likely exceed half the time limit.
 */
import { execFile, spawn } from "node:child_process"
import type { Writable } from "node:stream"
import { existsSync, mkdtempSync, readFileSync, rmdirSync, unlinkSync, writeFileSync } from "node:fs"
import { tmpdir } from "node:os"
import { join } from "node:path"
import { parseArgs } from "node:util"

const root = new URL("../..", import.meta.url).pathname
// The runners' paths, as in runners.ts (not imported: it loads the TypeScript package, which a run without TypeScript needn't build).
const GO = join(root, "fuzz/.build/go-runner")
const SWIFT = join(root, "fuzz/.build/swift-runner")
const JVM = join(root, "fuzz/.build/jvm-runner/bin/jvm-runner")
const ZIG = join(root, "zig/zig-out/bin/zig-runner")
const OCAML = join(root, "ocaml/_build/default/fuzz/runner.exe")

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

// ── Running ─────────────────────────────────────────────────────────────

interface Run {
  readonly ms: number
  readonly status: number | null
  readonly signal: NodeJS.Signals | null
  readonly stdout: string
  readonly stderr: string
  /** Why the watchdog killed it. */
  readonly killed?: "time" | "rss"
  /** The highest resident memory seen (the high-water mark at the last poll), in MB; undefined when it ended before the first poll. */
  readonly peakMb?: number
}

/**
 * The resident memory of a process and its descendants, in KiB: now (for the
 * watchdog) and the most it has had so far (its high-water mark: a poll
 * every 100 ms misses no peak between two polls, only what comes after the
 * last). On Linux from /proc (VmRSS, VmHWM). On macOS through libproc
 * (`proc_pid_rusage`: now the larger of the resident size and the physical
 * footprint, which counts compressed and swapped pages too; the peak its
 * lifetime maximum footprint, from `RUSAGE_INFO_V4`), asked of one
 * long-lived python3 helper, since `ps` is setuid and some sandboxes refuse
 * to run it; `ps` where python3 is missing (no high-water mark: the peak is
 * the largest poll).
 */
const MAC_HELPER = `
import ctypes, sys
lib = ctypes.CDLL("/usr/lib/libproc.dylib")
buf = (ctypes.c_uint64 * 40)()
kids = (ctypes.c_int * 4096)()
def mem(pid):
    if lib.proc_pid_rusage(pid, 4, buf) == 0:
        now = max(buf[8], buf[9])
        return now, max(now, buf[30])
    if lib.proc_pid_rusage(pid, 0, buf) == 0:
        now = max(buf[8], buf[9])
        return now, now
    return 0, 0
def tree(pid, depth):
    now, peak = mem(pid)
    if depth < 4:
        n = lib.proc_listchildpids(pid, kids, ctypes.sizeof(kids))
        for c in list(kids[:max(0, min(n, 4096))]):
            a, b = tree(c, depth + 1)
            now, peak = now + a, peak + b
    return now, peak
for line in sys.stdin:
    now, peak = tree(int(line), 0)
    print(now // 1024, peak // 1024, flush=True)
`

/** Resident memory in KiB, now and the high-water mark; `now` is -1 when it can't be read. */
interface Memory {
  readonly now: number
  readonly peak: number
}

interface MemoryReader {
  read(pid: number): Promise<Memory>
  close(): void
}

function linuxReader(): MemoryReader {
  const kb = (pid: number, depth: number): Memory => {
    let now = 0, peak = 0
    try {
      const status = readFileSync(`/proc/${pid}/status`, "utf8")
      now = Number(/VmRSS:\s+(\d+)/.exec(status)?.[1] ?? 0)
      peak = Math.max(now, Number(/VmHWM:\s+(\d+)/.exec(status)?.[1] ?? 0))
      if (depth < 4)
        for (const c of readFileSync(`/proc/${pid}/task/${pid}/children`, "utf8").trim().split(/\s+/).filter((x) => x)) {
          const m = kb(Number(c), depth + 1)
          now += m.now
          peak += m.peak
        }
    } catch {
      // The process has ended.
    }
    return { now, peak }
  }
  return { read: async (pid) => kb(pid, 0), close: () => {} }
}

function macReader(): MemoryReader {
  const helper = spawn("/usr/bin/python3", ["-I", "-c", MAC_HELPER], { stdio: ["pipe", "pipe", "inherit"] })
  const waiting: ((m: Memory) => void)[] = []
  let buffered = ""
  helper.stdout.on("data", (b: Buffer) => {
    buffered += b.toString()
    let at
    while ((at = buffered.indexOf("\n")) >= 0) {
      const [now, peak] = buffered.slice(0, at).split(" ").map(Number) as [number, number]
      buffered = buffered.slice(at + 1)
      waiting.shift()?.({ now, peak })
    }
  })
  helper.on("exit", () => {
    for (const w of waiting.splice(0)) w({ now: -1, peak: -1 })
  })
  return {
    read: (pid) =>
      new Promise((resolve) => {
        waiting.push(resolve)
        helper.stdin.write(`${pid}\n`)
      }),
    close: () => helper.stdin.end(),
  }
}

function psReader(): MemoryReader {
  const read = (pid: number) =>
    new Promise<Memory>((resolve) => {
      execFile("ps", ["-A", "-o", "pid=,ppid=,rss="], (error, out) => {
        if (error) return resolve({ now: -1, peak: -1 })
        const rows = out.trim().split("\n").map((l) => l.trim().split(/\s+/).map(Number) as [number, number, number])
        const tree = new Set([pid])
        for (let pass = 0; pass < 3; pass++) for (const [p, pp] of rows) if (tree.has(pp)) tree.add(p)
        const kb = rows.filter(([p]) => tree.has(p)).reduce((sum, [, , rss]) => sum + rss, 0)
        resolve({ now: kb, peak: kb })
      })
    })
  return { read, close: () => {} }
}

/** A memory reader that works here, checked on this process; undefined if none does. */
async function memoryReader(): Promise<MemoryReader | undefined> {
  const candidates = process.platform === "linux" ? [linuxReader] : process.platform === "darwin" && existsSync("/usr/bin/python3") ? [macReader, psReader] : [psReader]
  for (const make of candidates) {
    const r = make()
    if ((await r.read(process.pid)).now > 0) return r
    r.close()
  }
  return undefined
}

let memory: MemoryReader | undefined
/** Runner calls so far. */
let calls = 0

/**
 * Runs a program with a time limit and an RSS watchdog: both kill its whole
 * process group with SIGKILL. `feed` writes its standard input (ignored
 * without), and must end it.
 */
function runWatched(program: string, args: readonly string[], limitMs: number, rssLimitMb: number, feed?: (stdin: Writable) => Promise<void>): Promise<Run> {
  return new Promise((resolve) => {
    calls++
    const start = process.hrtime.bigint()
    const child = spawn(program, args, { detached: true, stdio: [feed ? "pipe" : "ignore", "pipe", "pipe"] })
    const out: Buffer[] = []
    let err = ""
    let killed: Run["killed"]
    let peakKb: number | undefined
    let polling = false
    const kill = (why: "time" | "rss") => {
      killed ??= why
      try {
        process.kill(-child.pid!, "SIGKILL")
      } catch {
        child.kill("SIGKILL")
      }
    }
    child.stdout!.on("data", (b: Buffer) => out.push(b))
    child.stderr!.on("data", (b: Buffer) => {
      if (err.length < 65536) err += b.toString()
    })
    if (feed && child.stdin) {
      // A runner that stops reading (an error, a kill) closes the pipe: EPIPE is expected then.
      child.stdin.on("error", () => {})
      feed(child.stdin).catch(() => {})
    }
    const timer = setTimeout(() => kill("time"), limitMs)
    const poll = setInterval(async () => {
      if (polling || child.pid === undefined || memory === undefined) return
      polling = true
      const m = await memory.read(child.pid)
      polling = false
      // 0: the process has ended (or not started) between the spawn and the read.
      if (m.now > 0) peakKb = Math.max(peakKb ?? 0, m.peak)
      if (m.now > rssLimitMb * 1024) kill("rss")
    }, 100)
    const done = (status: number | null, signal: NodeJS.Signals | null) => {
      const ms = Number(process.hrtime.bigint() - start) / 1e6
      clearTimeout(timer)
      clearInterval(poll)
      const peakMb = peakKb === undefined ? undefined : Math.round(peakKb / 1024)
      resolve({ ms, status, signal, stdout: Buffer.concat(out).toString(), stderr: err, killed, peakMb })
    }
    child.on("error", (e) => {
      err += String(e)
      done(null, null)
    })
    child.on("close", done)
  })
}

// ── Measuring a family ──────────────────────────────────────────────────

interface Step {
  readonly label: string
  /** What doubles: the bytes, or a `param` family's parameter. */
  readonly x: number
  readonly bytes: number
  /** Work: the fastest time minus the baseline, in ms. */
  work: number
  /** The ratio to the previous step, scaled to a doubling of the bytes (2 linear, 4 quadratic); undefined for the first step. */
  ratio?: number
  /** Whether the ratio is judged (both steps above the floor). */
  judged?: boolean
  /** Memory: the smallest peak RSS of its runs minus the baseline's, in MB; undefined when no run lasted until a poll. */
  mem?: number
  /** The memory's ratio to the previous step, on the scale of `ratio`; undefined where either step's memory is. */
  memRatio?: number
  /** Whether the memory ratio is judged (both steps' memory at least the memory floor). */
  memJudged?: boolean
}

type Verdict =
  | { readonly kind: "pass"; readonly note?: string }
  | { readonly kind: "fail"; readonly why: string }
  | { readonly kind: "crash"; readonly why: string }
  | { readonly kind: "warn"; readonly why: string }

interface Row {
  readonly binding: string
  readonly mode: Mode
  readonly family: string
  readonly steps: Step[]
  verdict: Verdict
  readonly notes: string[]
  /** The most memory seen in any run, in MB. */
  peakMb: number
}

interface Settings {
  readonly min: number
  readonly max: number
  readonly budget: number
  readonly timeoutMs: number
  readonly rssMb: number
  readonly floorMs: number
  readonly threshold: number
  /** Stop a family after this many judged steps in a row that pass (quick runs); 0 never. */
  readonly enough: number
  /** Runs per step (the fastest counts); a suspected failure is measured again with three. */
  readonly repeats: number
  /** Judge the memory's growth too (`--no-memory`: only report it). */
  readonly memory: boolean
  /** A memory ratio is judged only when both steps' memory is at least this, in MB. */
  readonly memFloorMb: number
}

const fmtSize = (b: number) => (b >= 1024 * MI ? `${+(b / MI / 1024).toFixed(1)}G` : b >= MI ? `${+(b / MI).toFixed(1)}M` : b >= 1024 ? `${Math.round(b / 1024)}K` : `${b}`)
const fmtMs = (ms: number) => (ms >= 10_000 ? `${(ms / 1000).toFixed(0)}s` : ms >= 1000 ? `${(ms / 1000).toFixed(1)}s` : `${Math.round(ms)}ms`)

/** What a runner's one line says: ok, or err with its code. */
function outcome(stdout: string): { ok: true } | { ok: false; code: string } | undefined {
  const lines = stdout.split("\n").filter((l) => l !== "")
  if (lines.length !== 1) return undefined
  if (lines[0]!.startsWith("ok ")) return { ok: true }
  const m = /^err \d+ \d+ ([a-z0-9-]+)/.exec(lines[0]!)
  return m ? { ok: false, code: m[1]! } : undefined
}

/** One directory for the whole run, its one case overwritten each time (and removed at the end). */
const DIR = mkdtempSync(join(tmpdir(), "haus-timing-"))

class Measure {
  readonly dir = DIR
  readonly binding: Binding
  readonly mode: Mode
  readonly s: Settings
  constructor(binding: Binding, mode: Mode, s: Settings) {
    this.binding = binding
    this.mode = mode
    this.s = s
  }

  args(): string[] {
    return [...(this.binding.prefix ?? []), ...this.binding.modes[this.mode]!, this.dir, "1"]
  }

  async once(text: string | Uint8Array, limitMs = this.s.timeoutMs): Promise<Run> {
    writeFileSync(join(this.dir, "00000.haus"), text)
    return runWatched(this.binding.program, this.args(), limitMs, this.s.rssMb)
  }

  baseline = 0
  /** The baseline's peak RSS in MB (0 when it ended before the first poll, as the fast runners' does: a few MB). */
  baselineMb = 0
  async measureBaseline(): Promise<Run | undefined> {
    const runs: Run[] = []
    for (let i = 0; i < 3; i++) {
      const r = await this.once("0")
      if (r.killed || r.status !== 0) return r
      runs.push(r)
    }
    this.baseline = Math.min(...runs.map((r) => r.ms))
    const peaks = runs.flatMap((r) => (r.peakMb === undefined ? [] : [r.peakMb]))
    this.baselineMb = peaks.length ? Math.min(...peaks) : 0
    return undefined
  }
}

/** Runs one family on one runner and mode. */
async function family(m: Measure, f: Family, s: Settings): Promise<Row> {
  const row: Row = { binding: m.binding.name, mode: m.mode, family: f.name, steps: [], verdict: { kind: "pass" }, notes: [], peakMb: 0 }
  /** The inputs in order: `x` is what doubles, the bytes or the parameter. */
  const inputs: { label: string; x: number; make: () => string }[] = []
  if (f.kind === "size") {
    const top = Math.min(s.max, f.cap ?? Infinity)
    for (let n = s.min; n <= top; n *= 2) inputs.push({ label: fmtSize(n), x: n, make: () => f.gen(n, 0) })
  } else {
    // Quick runs take every other parameter (the last always).
    const params = s.enough > 0 ? f.params!.filter((_, i, all) => i % 2 === 0 || i === all.length - 1) : f.params!
    for (const p of params) inputs.push({ label: String(p), x: p, make: () => f.gen(p, s.budget) })
  }
  const texts = new Map<Step, Uint8Array>()
  const encoder = new TextEncoder()
  let passedInARow = 0

  /**
   * The work on `text`: the fastest of `runs` runs minus the baseline, and
   * its memory: the smallest peak of the runs minus the baseline's (noise,
   * a late garbage collection, only adds); or the run that failed.
   */
  const time = async (text: Uint8Array, runs: number): Promise<Run | { work: number; mem?: number }> => {
    let best = Infinity
    let mem: number | undefined
    for (let k = 0; k < runs; k++) {
      const r = await m.once(text)
      row.peakMb = Math.max(row.peakMb, r.peakMb ?? 0)
      if (r.killed || r.status !== 0) return r
      if (k === 0) {
        const o = outcome(r.stdout)
        if (o === undefined) return r
        const got = o.ok ? "ok" : o.code
        const expected = f.expect === "ok" ? "ok" : f.expect.err
        if (got !== expected && !row.notes.some((n) => n.startsWith("gives "))) row.notes.push(`gives ${got}, expected ${expected}`)
      }
      best = Math.min(best, r.ms)
      if (r.peakMb !== undefined) mem = Math.min(mem ?? Infinity, Math.max(0, r.peakMb - m.baselineMb))
      if (r.ms - m.baseline > 5_000) break // long enough to be its own average
    }
    return { work: Math.max(0, best - m.baseline), mem }
  }

  /**
   * The ratio of step `j` to the one before, as a doubling would give it: the
   * growth of the time per byte, as a power of the growth of `x`, so 2 is
   * linear and 4 quadratic whatever the step's factor (sizes double, or grow
   * fourfold while the work is tiny; a `param` family keeps its bytes). The
   * memory's ratio the same way.
   */
  const growth = (a: Step, b: Step, va: number, vb: number) =>
    2 ** (1 + (Math.log(Math.max(vb, 0.01) / Math.max(va, 0.01)) - Math.log(b.bytes / a.bytes)) / Math.log(b.x / a.x))
  const judge = (j: number) => {
    const a = row.steps[j - 1]!, b = row.steps[j]!
    b.ratio = growth(a, b, a.work, b.work)
    b.judged = a.work >= s.floorMs && b.work >= s.floorMs
    b.memRatio = a.mem === undefined || b.mem === undefined ? undefined : growth(a, b, a.mem, b.mem)
    b.memJudged = b.memRatio !== undefined && a.mem! >= s.memFloorMb && b.mem! >= s.memFloorMb
  }
  const failing = (j: number) => j >= 2 && [j - 1, j].every((k) => row.steps[k]!.judged && row.steps[k]!.ratio! > s.threshold)
  const memFailing = (j: number) => s.memory && j >= 2 && [j - 1, j].every((k) => row.steps[k]!.memJudged && row.steps[k]!.memRatio! > s.threshold)

  for (let i = 0; i < inputs.length; i++) {
    const prev = row.steps.at(-1)
    // While the work is tiny, take two doublings at once.
    if (prev && prev.work < s.floorMs / 4 && i + 1 < inputs.length) i++
    const input = inputs[i]!
    const text = encoder.encode(input.make())
    // The time this step takes if the work is linear; stop before it if that's near the limit.
    const predicted = prev ? prev.work * (text.length / prev.bytes) : 0
    if (predicted * 1.5 + m.baseline > s.timeoutMs / 2) {
      // A last ratio above the threshold can't be confirmed by a next step: say so (rerun with a larger --timeout or a smaller --min).
      if (prev?.judged && prev.ratio! > s.threshold)
        row.verdict = { kind: "warn", why: `ratio ${prev.ratio!.toFixed(1)} at ${prev.label}, unconfirmed: the next step is past the time limit` }
      row.notes.push(`stopped before ${input.label}: the time limit`)
      break
    }
    // While the work is tiny one run says enough; a suspected failure is measured again below.
    const r = await time(text, prev && prev.work >= s.floorMs / 2 ? s.repeats : 1)
    if (!("work" in r)) {
      if (r.killed === "time") {
        // A linear step would have taken `predicted`: reaching the limit takes a ratio far above the threshold.
        if (prev && prev.work >= s.floorMs && (s.timeoutMs - m.baseline) / Math.max(predicted, 1) > s.threshold)
          row.verdict = { kind: "fail", why: `${input.label}: no answer within ${s.timeoutMs / 1000} s, after ${fmtMs(prev.work)} at ${prev.label}` }
        else row.notes.push(`stopped at ${input.label}: the time limit`)
      } else if (r.killed === "rss") row.verdict = { kind: "warn", why: `${input.label}: killed above ${s.rssMb} MB of memory${prev?.mem !== undefined ? `, after ${prev.mem} MB at ${prev.label}` : ""}` }
      else {
        const said = outcome(r.stdout) ? "" : `, output ${JSON.stringify(r.stdout.slice(0, 80))}`
        row.verdict = { kind: "crash", why: `${input.label}: ${r.signal ? `signal ${r.signal}` : `exit ${r.status}`}${said} ${r.stderr.trim().split("\n").slice(-2).join(" | ").slice(0, 200)}` }
      }
      break
    }
    const step: Step = { label: input.label, x: input.x, bytes: text.length, work: r.work, mem: r.mem }
    row.steps.push(step)
    texts.set(step, text)
    const j = row.steps.length - 1
    if (j === 0) continue
    judge(j)
    if (failing(j) || memFailing(j)) {
      // Measure the last three steps again, three runs each, before it counts.
      for (const k of [j - 2, j - 1, j]) {
        const again = await time(texts.get(row.steps[k]!)!, 3)
        if (!("work" in again)) continue
        const st = row.steps[k]!
        st.work = Math.min(st.work, again.work)
        if (again.mem !== undefined) st.mem = Math.min(st.mem ?? Infinity, again.mem)
      }
      judge(j - 1)
      judge(j)
      const a = row.steps[j - 2]!, b = row.steps[j - 1]!
      if (failing(j)) {
        row.verdict = { kind: "fail", why: `${a.label}→${step.label}: ${fmtMs(a.work)} → ${fmtMs(step.work)} (ratios ${b.ratio!.toFixed(1)}, ${step.ratio!.toFixed(1)})` }
        break
      }
      if (memFailing(j)) {
        row.verdict = { kind: "fail", why: `memory ${a.label}→${step.label}: ${a.mem} MB → ${step.mem} MB (ratios ${b.memRatio!.toFixed(1)}, ${step.memRatio!.toFixed(1)})` }
        break
      }
    }
    // Only the last two steps' texts are measured again.
    if (j >= 2) texts.delete(row.steps[j - 2]!)
    passedInARow = step.judged ? passedInARow + 1 : 0
    if (s.enough > 0 && passedInARow >= s.enough) break
  }
  return row
}

// ── The report ──────────────────────────────────────────────────────────

function report(rows: readonly Row[]): string {
  const ratio = (r: number | undefined, judged: boolean | undefined) => (r === undefined ? "?" : judged ? r.toFixed(1) : `(${r.toFixed(1)})`)
  const cells = rows.map((r) => {
    const first = r.steps[0], last = r.steps.at(-1)
    const sizes = first ? (first === last ? first.label : `${first.label}→${last!.label}`) : "-"
    const bytes = last ? fmtSize(last.bytes) : "-"
    const work = last ? fmtMs(last.work) : "-"
    const mem = last?.mem !== undefined ? `${last.mem}` : r.peakMb ? `(${r.peakMb})` : "-"
    const ratios = r.steps.slice(1).map((s) => ratio(s.ratio, s.judged)).join(" ")
    const memRatios = r.steps.slice(1).map((s) => ratio(s.memRatio, s.memJudged)).join(" ")
    const v = r.verdict
    const verdict = v.kind === "pass" ? "ok" : v.kind === "fail" ? `FAIL ${v.why}` : v.kind === "crash" ? `CRASH ${v.why}` : `WARN ${v.why}`
    const notes = r.notes.length ? `  [${r.notes.join("; ")}]` : ""
    return [r.binding, r.mode, r.family, sizes, bytes, work, mem, ratios, memRatios, verdict + notes]
  })
  const head = ["binding", "mode", "family", "steps", "bytes", "work", "MB", "ratios (2 = linear; judged unless in parentheses)", "memory ratios", "verdict"]
  const last = head.length - 1
  const widths = head.map((h, i) => Math.max(h.length, ...cells.map((c) => (i === last ? 0 : c[i]!.length))))
  const line = (c: readonly string[]) => c.map((x, i) => (i === last ? x : x.padEnd(widths[i]!))).join("  ")
  return [line(head), ...cells.map(line)].join("\n")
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

/** A stream of `FLAT_VALUES` of about `total` bytes, made piece by piece as it is written (never all in memory, never on disk). */
class FlatStream {
  readonly total: number
  values = 0
  bytes = 0
  constructor(total: number) {
    this.total = total
  }
  /** The next piece, about 1 MB of whole values; undefined at the end. */
  next(): Buffer | undefined {
    if (this.bytes >= this.total) return undefined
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

/** Streams growing amounts of small values through one runner's stream reader (`--stream-stdin`): its peak RSS must stay flat. */
async function flatRow(b: Binding, s: FlatSettings): Promise<FlatRow> {
  const row: FlatRow = { binding: b.name, steps: [], verdict: { kind: "pass" }, notes: [] }
  for (const size of s.sizes) {
    const prev = row.steps.at(-1)
    // Stop before a stream that would take most of the time limit at the speed so far.
    if (prev && (prev.ms * size) / prev.bytes > s.timeoutMs * 0.8) {
      row.notes.push(`stopped before ${fmtSize(size)}: about ${fmtMs((prev.ms * size) / prev.bytes)} at ${(prev.bytes / MI / (prev.ms / 1000)).toFixed(0)} MB/s, past --timeout`)
      break
    }
    const stream = new FlatStream(size)
    const r = await runWatched(b.program, [...(b.prefix ?? []), "--stream-stdin"], s.timeoutMs, s.rssMb, (stdin) => stream.feed(stdin))
    const said = /^ok (\d+)\n?$/.exec(r.stdout)
    if (r.killed === "rss") {
      // Small values in a reader that keeps nothing never come near the watchdog: this is the failure the check looks for.
      row.verdict = { kind: "fail", why: `${fmtSize(size)}: killed above ${s.rssMb} MB of memory${prev?.peakMb !== undefined ? `, after ${prev.peakMb} MB at ${fmtSize(prev.bytes)}` : ""}` }
      break
    }
    if (r.killed === "time") {
      row.verdict = { kind: "warn", why: `${fmtSize(size)}: no answer within ${s.timeoutMs / 1000} s` }
      break
    }
    if (r.status !== 0 || !said || Number(said[1]) !== stream.values) {
      row.verdict = { kind: "crash", why: `${fmtSize(size)}: ${r.signal ? `signal ${r.signal}` : `exit ${r.status}`}, output ${JSON.stringify(r.stdout.slice(0, 120))}, expected "ok ${stream.values}" ${r.stderr.trim().split("\n").slice(-2).join(" | ").slice(0, 200)}` }
      break
    }
    row.steps.push({ bytes: stream.bytes, values: stream.values, ms: r.ms, peakMb: r.peakMb })
    console.error(`  ${b.name} ${fmtSize(stream.bytes)}: ${stream.values} values, ${fmtMs(r.ms)}, peak ${r.peakMb ?? "?"} MB`)
  }
  // The first stream is the warm-up: the reference is the second.
  const ref = row.steps[1], last = row.steps[2]
  if (row.verdict.kind === "pass" && ref?.peakMb !== undefined && last?.peakMb !== undefined) {
    const grew = last.peakMb - ref.peakMb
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
    const v = r.verdict
    const verdict = v.kind === "pass" ? "ok" : v.kind === "fail" ? `FAIL ${v.why}` : v.kind === "crash" ? `CRASH ${v.why}` : `WARN ${v.why}`
    return [r.binding, peaks, grew, speed, time, verdict + (r.notes.length ? `  [${r.notes.join("; ")}]` : "")]
  })
  const head = ["binding", "stream: peak RSS (MB)", "grew (MB, 2nd→last)", "MB/s", "time", "verdict"]
  const lastCol = head.length - 1
  const widths = head.map((h, i) => Math.max(h.length, ...cells.map((c) => (i === lastCol ? 0 : c[i]!.length))))
  const line = (c: readonly string[]) => c.map((x, i) => (i === lastCol ? x : x.padEnd(widths[i]!))).join("  ")
  return [line(head), ...cells.map(line)].join("\n")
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
  },
})

const parseSize = (s: string): number => {
  const m = /^(\d+(?:\.\d+)?)([KkMmGg]?)$/.exec(s)
  if (!m) throw new Error(`not a size: ${s} (write 64K, 8M, 1G or a number of bytes)`)
  const unit = { G: 1024 * MI, M: MI, K: 1024 }[m[2]!.toUpperCase()] ?? 1
  return Math.round(Number(m[1]) * unit)
}

if (a.list) {
  for (const f of FAMILIES) console.log(`${f.name.padEnd(18)} ${f.kind.padEnd(5)} ${f.expect === "ok" ? "ok" : f.expect.err}  ${f.about}`)
  process.exit(0)
}

const max = a.max ? parseSize(a.max) : a.quick ? MI : 8 * MI
const settings: Settings = {
  min: a.min ? parseSize(a.min) : a.quick ? 256 * 1024 : 64 * 1024,
  max,
  budget: a.budget ? parseSize(a.budget) : Math.max(64 * 1024, max / 4),
  timeoutMs: (a.timeout ? Number(a.timeout) : a.quick ? 10 : 60) * 1000,
  rssMb: a.rss ? Number(a.rss) : 1500,
  floorMs: a.floor ? Number(a.floor) : 25,
  threshold: 3,
  enough: a.quick ? 2 : 0,
  repeats: a.quick ? 1 : 3,
  memory: !a["no-memory"],
  memFloorMb: a["mem-floor"] ? Number(a["mem-floor"]) : 32,
}

if (a.show) {
  // `--show FAMILY`: print its document at the smallest size (or its first parameter), to look at.
  const f = FAMILIES.find((x) => x.name === a.show)
  if (!f) throw new Error(`unknown family: ${a.show}`)
  process.stdout.write(f.kind === "size" ? f.gen(settings.min, 0) : f.gen(f.params![0]!, settings.min))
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

if (a.flat) {
  // `--flat`: the flat-memory check of the stream readers (fuzz/README.md, "Timing").
  const top = a["flat-max"] ? parseSize(a["flat-max"]) : a.quick ? 256 * MI : 1024 * MI
  const flatSettings: FlatSettings = {
    // A warm-up stream (garbage-collected heaps grow to their working size: the JVM's from 276 to 673 MB between 16M and 64M), the reference, the largest.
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
  memory = await memoryReader()
  if (memory === undefined) {
    console.error("timing: can't read the runners' memory here (no /proc, python3 or ps): --flat has nothing to measure")
    process.exit(2)
  }
  const flatRows: FlatRow[] = []
  const started = Date.now()
  for (const b of bindings.filter((x) => x.stdin)) {
    const t0 = Date.now()
    const row = await flatRow(b, flatSettings)
    flatRows.push(row)
    console.error(`${b.name}: ${((Date.now() - t0) / 1000).toFixed(0)} s`)
  }
  memory.close()
  rmdirSync(DIR)
  console.log(flatReport(flatRows))
  const failed = flatRows.filter((r) => r.verdict.kind === "fail" || r.verdict.kind === "crash")
  console.log(`\n${flatRows.length} runners in ${((Date.now() - started) / 1000).toFixed(0)} s: ${failed.length} failed`)
  process.exit(failed.length ? 1 : (process.exitCode ?? 0))
}

console.error(
  `timing: ${bindings.map((b) => b.name).join(", ")}; modes ${modes.join(", ")}; ${families.length} families; ` +
    `sizes ${fmtSize(settings.min)}→${fmtSize(settings.max)}, param budget ${fmtSize(settings.budget)}; ` +
    `limit ${settings.timeoutMs / 1000} s and ${settings.rssMb} MB per call; floor ${settings.floorMs} ms and ${settings.memFloorMb} MB; ` +
    `fail: ratio > ${settings.threshold} twice in a row (time${settings.memory ? " or memory" : "; memory only reported"})`,
)

if (settings.rssMb > 0) {
  memory = await memoryReader()
  if (memory === undefined) {
    console.error("timing: can't read the runners' memory here (no /proc, python3 or ps), so there's no RSS watchdog; --rss 0 runs without it")
    process.exit(2)
  }
}

const rows: Row[] = []
const started = Date.now()
for (const b of bindings) {
  const t0 = Date.now()
  const calls0 = calls
  for (const md of modes) {
    if (!b.modes[md]) continue
    const m = new Measure(b, md, settings)
    const bad = await m.measureBaseline()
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
      const row = await family(m, f, settings)
      rows.push(row)
      console.error(report([row]).split("\n")[1])
    }
  }
  console.error(`${b.name}: ${((Date.now() - t0) / 1000).toFixed(0)} s, ${calls - calls0} runner calls`)
}

memory?.close()
if (existsSync(join(DIR, "00000.haus"))) unlinkSync(join(DIR, "00000.haus"))
rmdirSync(DIR)
console.log(report(rows))
const failed = rows.filter((r) => r.verdict.kind === "fail" || r.verdict.kind === "crash")
const warned = rows.filter((r) => r.verdict.kind === "warn")
console.log(
  `\n${rows.length} runs in ${((Date.now() - started) / 1000).toFixed(0)} s: ${failed.length} failed` + (warned.length ? `, ${warned.length} warned (memory, or a high ratio not confirmed)` : ""),
)
if (failed.length) process.exitCode = 1
