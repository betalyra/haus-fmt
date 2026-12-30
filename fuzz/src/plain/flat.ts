/**
 * Flat memory (../cost/flat.ts; fuzz/README.md, "Flat memory"): long streams, made
 * as they are read, through each stream reader, whose memory must stay flat.
 */
import type { Writable } from "node:stream"
import { fmtMs, fmtSize, type Run, type Verdict } from "./measure.ts"

const MI = 1 << 20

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
export const FLAT_STREAMS = ["values", "continuation", "continuation-in-string"] as const
export type FlatKind = (typeof FLAT_STREAMS)[number]
const CONTINUATION = Buffer.alloc(MI, 0x80)

/** A stream of about `total` bytes, made piece by piece as it is written (never all in memory, never on disk). */
export class FlatStream {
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

export interface FlatStep {
  readonly bytes: number
  readonly values: number
  readonly ms: number
  readonly peakMb?: number | undefined
}

export interface FlatRow {
  readonly kind: FlatKind
  readonly steps: FlatStep[]
  verdict: Verdict
  readonly notes: string[]
}

export interface FlatSettings {
  readonly sizes: readonly number[]
  readonly timeoutMs: number
  readonly rssMb: number
  /** The most the peak RSS may grow from the smallest stream to the largest, in MB. */
  readonly slackMb: number
}

/** Judges growing streams of one kind through one runner's stream reader (`--stream-stdin`): its peak RSS must stay flat. It asks for a run with each stream and is given it. */
export function* judgingFlat(kind: FlatKind, s: FlatSettings, again = true): Generator<FlatStream, FlatRow, Run> {
  const row: FlatRow = { kind, steps: [], verdict: { kind: "pass" }, notes: [] }
  for (const size of s.sizes) {
    const prev = row.steps.at(-1)
    // Stop before a stream that would take most of the time limit at the speed so far.
    if (prev && (prev.ms * size) / prev.bytes > s.timeoutMs * 0.8) {
      row.notes.push(`stopped before ${fmtSize(size)}: about ${fmtMs((prev.ms * size) / prev.bytes)} at ${(prev.bytes / MI / (prev.ms / 1000)).toFixed(0)} MB/s, past --timeout`)
      break
    }
    const stream = new FlatStream(kind, size)
    const r = yield stream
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
  }
  // The first stream is the warm-up: the reference is the second.
  const ref = row.steps[1], last = row.steps[2]
  if (row.verdict.kind === "pass" && ref?.peakMb !== undefined && last?.peakMb !== undefined) {
    const grew = last.peakMb - ref.peakMb
    // One late garbage collection can look like growth: it counts when it happens twice.
    if (grew > s.slackMb && again) return yield* judgingFlat(kind, s, false)
    if (grew > s.slackMb)
      row.verdict = { kind: "fail", why: `peak ${ref.peakMb} MB at ${fmtSize(ref.bytes)} → ${last.peakMb} MB at ${fmtSize(last.bytes)}: grew ${grew} MB (at most ${s.slackMb})` }
  } else if (row.verdict.kind === "pass") row.verdict = { kind: "warn", why: "the reference or the largest stream has no peak measured: nothing to compare" }
  return row
}

/** The streams' sizes up to `top`, the time limit in seconds and the memory limit. */
export const flatSettingsOf = (top: number, seconds = 600, rssMb = 1500, slackMb = 32): FlatSettings => ({
  // A warm-up stream (garbage-collected heaps grow to their working size), the reference, the largest.
  sizes: [Math.min(64 * MI, top / 4) / 4, Math.min(64 * MI, top / 4), top],
  timeoutMs: seconds * 1000,
  rssMb,
  slackMb,
})
/** The largest stream of a run. */
export const flatTop = (quick: boolean): number => (quick ? 256 * MI : 1024 * MI)

/** What the report shows of a row, before its verdict. */
export const FLAT_HEAD: readonly string[] = ["stream", "size: peak RSS (MB)", "grew (MB, 2nd→last)", "MB/s", "time"]
export function flatColumns(r: FlatRow): readonly string[] {
  const peaks = r.steps.map((st) => `${fmtSize(st.bytes)} ${st.peakMb ?? "?"}`).join(", ")
  const ref = r.steps[1], last = r.steps.at(-1)
  const grew = ref?.peakMb !== undefined && last?.peakMb !== undefined && ref !== last ? `${last.peakMb - ref.peakMb}` : "-"
  const speed = last ? `${(last.bytes / MI / (last.ms / 1000)).toFixed(0)}` : "-"
  const time = last ? fmtMs(last.ms) : "-"
  return [r.kind, peaks, grew, speed, time]
}
