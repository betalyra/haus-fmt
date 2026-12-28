/**
 * The core of the timing suite (timing.ts; fuzz/README.md, "Timing"): it runs
 * a program under a time limit and a memory watchdog, and judges how its time
 * and memory grow over a series of inputs. The families of hostile documents
 * (timing.ts) and the scaling matrix (scaling.ts) are both such series.
 */
import { execFile, spawn } from "node:child_process"
import { existsSync, readFileSync } from "node:fs"
import { constants } from "node:os"
import type { Writable } from "node:stream"

const MI = 1 << 20

// ── Running ─────────────────────────────────────────────────────────────

export interface Run {
  /** The wall-clock time, or the CPU time if that is less: other programs on the machine then change it little. */
  readonly ms: number
  readonly status: number | null
  readonly signal: NodeJS.Signals | null
  /** The start of the output (`KEPT` bytes): a formatter's line can be longer than a string can be. */
  readonly stdout: string
  /** The lines of the whole output. */
  readonly lines: number
  readonly stderr: string
  /** Why the watchdog killed it. */
  readonly killed?: "time" | "rss"
  /** The highest resident memory seen (the high-water mark at the last poll), in MB; undefined when it ended before the first poll. */
  readonly peakMb?: number
}

/**
 * The resident memory of a process and its descendants, in KiB: now (for the
 * watchdog) and the most it has had so far (its high-water mark: a poll
 * every 25 ms misses no peak between two polls, only what comes after the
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

export interface MemoryReader {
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
/** Starts reading the runners' memory; false if nothing here can. */
export async function watchMemory(): Promise<boolean> {
  memory = await memoryReader()
  return memory !== undefined
}
export const stopWatching = () => memory?.close()

/** How often a running program's memory is read, in ms. */
const POLL_MS = 25
/** How much of a run's output is kept. */
const KEPT = MI
/** Runner calls so far. */
export let calls = 0

/**
 * Runs its arguments after the first as a program, with the first as its limit
 * of CPU seconds, and writes to file descriptor 3 what the system says about
 * it: exit status (negative for a signal), wall-clock time, CPU time (ms) and
 * peak RSS (KiB), its children included. Node can't ask for these itself.
 */
const PYTHON = "/usr/bin/python3"
const USAGE = `
import os, resource, sys, time
resource.setrlimit(resource.RLIMIT_CPU, (int(sys.argv[1]),) * 2)
t = time.perf_counter()
pid = os.posix_spawnp(sys.argv[2], sys.argv[2:], os.environ, file_actions=[(os.POSIX_SPAWN_CLOSE, 3)])
_, status, u = os.wait4(pid, 0)
wall = time.perf_counter() - t
kb = u.ru_maxrss // 1024 if sys.platform == "darwin" else u.ru_maxrss
os.write(3, b"%d %.3f %.3f %d" % (os.waitstatus_to_exitcode(status), wall * 1000, (u.ru_utime + u.ru_stime) * 1000, kb))
`
const measured = existsSync(PYTHON)
/** The time limit is one of CPU time; this many times it by the clock ends a program that waits, or gets little of a busy machine. */
const PATIENCE = measured ? 5 : 1
const signalName = (n: number) => Object.entries(constants.signals).find(([, x]) => x === n)?.[0] as NodeJS.Signals

/**
 * Runs a program with a time limit and an RSS watchdog: both kill its whole
 * process group with SIGKILL. `feed` writes its standard input (ignored
 * without), and must end it.
 */
export function runWatched(program: string, args: readonly string[], limitMs: number, rssLimitMb: number, feed?: (stdin: Writable) => Promise<void>): Promise<Run> {
  return new Promise((resolve) => {
    calls++
    const start = process.hrtime.bigint()
    const [command, all] = measured ? [PYTHON, ["-I", "-S", "-c", USAGE, String(Math.ceil(limitMs / 1000)), program, ...args]] : [program, args]
    const child = spawn(command, all, { detached: true, stdio: [feed ? "pipe" : "ignore", "pipe", "pipe", "pipe"] })
    let usage = ""
    child.stdio[3]!.on("data", (b: Buffer) => (usage += b.toString()))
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
    let kept = 0, lines = 0
    child.stdout!.on("data", (b: Buffer) => {
      for (let at = b.indexOf(10); at >= 0; at = b.indexOf(10, at + 1)) lines++
      if (kept < KEPT) out.push(b.subarray(0, KEPT - kept))
      kept += b.length
    })
    child.stderr!.on("data", (b: Buffer) => {
      if (err.length < 65536) err += b.toString()
    })
    if (feed && child.stdin) {
      // A runner that stops reading (an error, a kill) closes the pipe: EPIPE is expected then.
      child.stdin.on("error", () => {})
      feed(child.stdin).catch(() => {})
    }
    const timer = setTimeout(() => kill("time"), limitMs * PATIENCE)
    const poll = setInterval(async () => {
      if (polling || child.pid === undefined || memory === undefined) return
      polling = true
      const m = await memory.read(child.pid)
      polling = false
      // 0: the process has ended (or not started) between the spawn and the read.
      if (m.now > 0) peakKb = Math.max(peakKb ?? 0, m.peak)
      if (m.now > rssLimitMb * 1024) kill("rss")
    }, POLL_MS)
    const done = (status: number | null, signal: NodeJS.Signals | null) => {
      const ms = Number(process.hrtime.bigint() - start) / 1e6
      clearTimeout(timer)
      clearInterval(poll)
      const [exit, wall, cpu, kb] = usage === "" ? [] : usage.split(" ").map(Number)
      const peak = Math.max(peakKb ?? 0, kb ?? 0)
      const peakMb = peak === 0 ? undefined : Math.round(peak / 1024)
      const ended = exit === undefined ? { status, signal } : exit < 0 ? { status: null, signal: signalName(-exit) } : { status: exit, signal: null }
      if (cpu !== undefined && cpu >= limitMs * 0.98 && ended.status !== 0) killed ??= "time"
      resolve({ ms: wall === undefined ? ms : Math.min(wall, cpu!), ...ended, stdout: Buffer.concat(out).toString(), lines, stderr: err, killed, peakMb })
    }
    child.on("error", (e) => {
      err += String(e)
      done(null, null)
    })
    child.on("close", done)
  })
}

// ── Measuring a series of inputs ────────────────────────────────────────

/** One input of a series: it can be run again and again. */
export interface Case {
  readonly bytes: number
  /** What it may cost, if that isn't its size: time and memory are judged against this. */
  readonly cost?: number
  /** Writes its files (if they aren't there) and gives the runner's arguments for them. */
  readonly write: () => readonly string[]
  /** Removes its files. */
  readonly dispose?: () => void
}

/** What a runner said about an input: `ok`, or the error's code (spec §17). */
export type Outcome = string

/** Growing inputs, and how the runner's answers are read. */
export interface Series {
  /** In order: `x` is what grows, the bytes or a parameter. */
  readonly inputs: readonly { readonly label: string; readonly x: number; readonly make: () => Case }[]
  /** The runner's answer; undefined when its output isn't one (a crash). */
  readonly outcome: (r: Run) => Outcome | undefined
  /** The answers that are right. Another one is a note, or a failure when `strict`. */
  readonly expected: readonly Outcome[]
  /** An input of any size, to confirm a high last ratio (the matrix). */
  readonly at?: (x: number) => { readonly label: string; readonly x: number; readonly make: () => Case }
  /**
   * The matrix's rules: a kill (time or memory) and a wrong answer are
   * failures. With `limits`, the answers that are clean limit errors, an
   * input may also be refused: the growth up to the first refusal is then
   * forgiven, since the limit bounds it, and what the refusals cost is judged.
   */
  readonly strict?: { readonly limits?: ReadonlySet<Outcome> }
}

export interface Step {
  readonly label: string
  /** What doubles: the bytes, or a `param` family's parameter. */
  readonly x: number
  readonly bytes: number
  /** What the time and memory are judged against: the bytes, or `Case.cost`. */
  readonly cost: number
  /** The fastest time, in ms. */
  ms: number
  /** Work: the fastest time minus the baseline, in ms. */
  work: number
  /** Refused with a limit error (`Series.strict`). */
  readonly refused?: boolean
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

export type Verdict =
  | { readonly kind: "pass"; readonly note?: string }
  | { readonly kind: "fail"; readonly why: string }
  | { readonly kind: "crash"; readonly why: string }
  | { readonly kind: "warn"; readonly why: string }

export interface Result {
  readonly steps: Step[]
  verdict: Verdict
  readonly notes: string[]
  /** The time limit stopped it before its largest input. */
  stopped?: true
  /** The most memory seen in any run, in MB. */
  peakMb: number
}

export interface Settings {
  readonly timeoutMs: number
  readonly rssMb: number
  readonly floorMs: number
  readonly threshold: number
  /** Stop a series after this many judged steps in a row that pass (quick runs); 0 never. */
  readonly enough: number
  /** Runs per step (the fastest counts); a suspected failure is measured again with three, in the matrix two. */
  readonly repeats: number
  /** Judge the memory's growth too (`--no-memory`: only report it). */
  readonly memory: boolean
  /** A memory ratio is judged only when both steps' memory is at least this, in MB. */
  readonly memFloorMb: number
}

export const fmtSize = (b: number) => (b >= 1024 * MI ? `${+(b / MI / 1024).toFixed(1)}G` : b >= MI ? `${+(b / MI).toFixed(1)}M` : b >= 1024 ? `${Math.round(b / 1024)}K` : `${b}`)
export const fmtMs = (ms: number) => (ms >= 10_000 ? `${(ms / 1000).toFixed(0)}s` : ms >= 1000 ? `${(ms / 1000).toFixed(1)}s` : `${Math.round(ms)}ms`)

/** Why a run ended badly, in one line. */
const ending = (r: Run) => {
  const lines = r.stderr.trim().split("\n")
  const telling = lines.filter((l) => /error|overflow|panic|exceeded/i.test(l)).slice(0, 1)
  return `${r.signal ? `signal ${r.signal}` : `exit ${r.status}`} ${(telling.length ? telling : lines.slice(-2)).join(" | ").trim().slice(0, 200)}`
}

/** A program in one mode, with its baseline: what a tiny input costs, mostly the process start. */
export class Target {
  readonly program: string
  readonly s: Settings
  baseline = 0
  /** The baseline's peak RSS in MB (0 when it ended before the first poll, as the fast runners' does: a few MB). */
  baselineMb = 0
  constructor(program: string, s: Settings) {
    this.program = program
    this.s = s
  }

  /** Runs it with the time limit on top of the baseline. */
  async run(c: Case, limitMs = this.s.timeoutMs + this.baseline): Promise<Run> {
    const r = await runWatched(this.program, c.write(), limitMs, this.s.rssMb)
    // Nothing takes less than the baseline: it was measured while the machine was busy.
    if (this.baseline > 0 && !r.killed && r.status === 0) this.baseline = Math.min(this.baseline, r.ms)
    return r
  }

  work(ms: number): number {
    return Math.max(0, ms - this.baseline)
  }

  /** Measures the baseline on `tiny`, three times; the failed run if one fails. */
  async measureBaseline(tiny: Case): Promise<Run | undefined> {
    const runs: Run[] = []
    for (let i = 0; i < 3; i++) {
      const r = await this.run(tiny, 60_000)
      if (r.killed || r.status !== 0) return r
      runs.push(r)
    }
    this.baseline = Math.min(...runs.map((r) => r.ms))
    const peaks = runs.flatMap((r) => (r.peakMb === undefined ? [] : [r.peakMb]))
    this.baselineMb = peaks.length ? Math.min(...peaks) : 0
    return undefined
  }
}

/** Runs one series on one program. */
export async function measure(t: Target, series: Series): Promise<Result> {
  const { s } = t
  const { strict } = series
  const row: Result = { steps: [], verdict: { kind: "pass" }, notes: [], peakMb: 0 }
  const cases = new Map<Step, Case>()
  let passedInARow = 0
  /** Runs of a step that is measured again. */
  const again = strict ? 2 : 3
  /** Growth above the threshold that a refusal at a larger size would forgive. */
  let pending: string | undefined

  /**
   * The time of `c`: the fastest of `runs` runs, and its memory: the smallest peak of the runs minus the baseline's (noise,
   * a late garbage collection, only adds); or the run that failed.
   */
  const time = async (c: Case, runs: number): Promise<{ ms: number; mem?: number; said: Outcome } | { failed: Run }> => {
    let best = Infinity
    let mem: number | undefined
    let said: Outcome | undefined
    for (let k = 0; k < runs; k++) {
      const r = await t.run(c)
      row.peakMb = Math.max(row.peakMb, r.peakMb ?? 0)
      if (r.killed || r.status !== 0) return { failed: r }
      said ??= series.outcome(r)
      if (said === undefined) return { failed: r }
      best = Math.min(best, r.ms)
      if (r.peakMb !== undefined) mem = Math.min(mem ?? Infinity, Math.max(0, r.peakMb - t.baselineMb))
      if (r.ms - t.baseline > (strict ? 1_000 : 5_000)) break // long enough to be its own average
    }
    return { ms: best, mem, said: said! }
  }

  /**
   * The ratio of step `j` to the one before, as a doubling would give it: the
   * growth of the time per byte, as a power of the growth of `x`, so 2 is
   * linear and 4 quadratic whatever the step's factor (sizes double, or grow
   * fourfold while the work is tiny; a `param` family keeps its bytes). The
   * memory's ratio the same way.
   */
  const growth = (a: Step, b: Step, va: number, vb: number) =>
    2 ** (1 + (Math.log(Math.max(vb, 0.01) / Math.max(va, 0.01)) - Math.log(b.cost / a.cost)) / Math.log(b.x / a.x))
  const judge = (j: number) => {
    const a = row.steps[j - 1]!, b = row.steps[j]!
    // The baseline may be lower than when the first of them was run.
    for (const st of [a, b]) st.work = t.work(st.ms)
    // Refusing costs less than accepting: the two are not compared.
    const alike = a.refused === b.refused
    b.ratio = growth(a, b, a.work, b.work)
    b.judged = alike && a.work >= s.floorMs && b.work >= s.floorMs
    b.memRatio = a.mem === undefined || b.mem === undefined ? undefined : growth(a, b, a.mem, b.mem)
    b.memJudged = alike && b.memRatio !== undefined && a.mem! >= s.memFloorMb && b.mem! >= s.memFloorMb
  }
  const failing = (j: number) => j >= 2 && [j - 1, j].every((k) => row.steps[k]!.judged && row.steps[k]!.ratio! > s.threshold)
  const memFailing = (j: number) => s.memory && j >= 2 && [j - 1, j].every((k) => row.steps[k]!.memJudged && row.steps[k]!.memRatio! > s.threshold)

  /** Why the steps up to `j` fail, if they do. */
  const grown = (j: number): string | undefined => {
    const [a, b, c] = row.steps.slice(j - 2, j + 1) as [Step, Step, Step]
    if (failing(j)) return `${a.label}→${c.label}: ${fmtMs(a.work)} → ${fmtMs(c.work)} (ratios ${b.ratio!.toFixed(1)}, ${c.ratio!.toFixed(1)})`
    if (memFailing(j)) return `memory ${a.label}→${c.label}: ${a.mem} MB → ${c.mem} MB (ratios ${b.memRatio!.toFixed(1)}, ${c.memRatio!.toFixed(1)})`
    return undefined
  }

  const refusal = (said: Outcome): boolean => strict?.limits?.has(said) === true && !series.expected.includes(said)

  const { inputs } = series
  for (let i = 0; i < inputs.length; i++) {
    const prev = row.steps.at(-1), before = row.steps.at(-2)
    // While the work is tiny, take two doublings at once. (The matrix sooner stops doing so: its inputs grow over fewer doublings.)
    if (prev && prev.work < s.floorMs / (strict ? 10 : 4) && i + 1 < inputs.length) i++
    const input = inputs[i]!
    const c = input.make()
    // The time this step takes if the work is linear, or, in the matrix, if it goes on as in the last step; stop before it if that's near the limit.
    const scale = prev ? (c.cost ?? c.bytes) / prev.cost : 0
    const linear = prev ? prev.work * scale : 0
    const asBefore = strict && prev && before && prev.judged ? prev.work * (prev.work / before.work) ** (Math.log(input.x / prev.x) / Math.log(prev.x / before.x)) : 0
    const predicted = Math.max(linear, asBefore)
    if (predicted * 1.5 > s.timeoutMs / 2) {
      c.dispose?.()
      // A last ratio above the threshold can't be confirmed by a next step: say so (rerun with a larger --timeout or a smaller --min).
      if (!strict && prev?.judged && prev.ratio! > s.threshold)
        row.verdict = { kind: "warn", why: `ratio ${prev.ratio!.toFixed(1)} at ${prev.label}, unconfirmed: the next step is past the time limit` }
      row.notes.push(`stopped before ${input.label}: the time limit`)
      row.stopped = true
      break
    }
    // While the work is tiny one run says enough; a suspected failure is measured again below.
    const r = await time(c, prev && prev.work >= s.floorMs / 2 ? s.repeats : 1)
    if ("failed" in r) {
      c.dispose?.()
      const { killed, stdout } = r.failed
      const after = prev ? `, after ${fmtMs(prev.work)}${prev.mem === undefined ? "" : ` and ${prev.mem} MB`} at ${prev.label}` : ""
      if (strict && killed) row.verdict = { kind: "fail", why: killed === "time" ? `${input.label}: no answer within ${s.timeoutMs / 1000} s${after}` : `${input.label}: killed above ${s.rssMb} MB of memory${after}` }
      else if (killed === "time") {
        // A linear step would have taken `predicted`: reaching the limit takes a ratio far above the threshold.
        if (prev && prev.work >= s.floorMs && s.timeoutMs / Math.max(predicted, 1) > s.threshold)
          row.verdict = { kind: "fail", why: `${input.label}: no answer within ${s.timeoutMs / 1000} s, after ${fmtMs(prev.work)} at ${prev.label}` }
        else row.notes.push(`stopped at ${input.label}: the time limit`)
      } else if (killed === "rss") row.verdict = { kind: "fail", why: `${input.label}: killed above ${s.rssMb} MB of memory${prev?.mem !== undefined ? `, after ${prev.mem} MB at ${prev.label}` : ""}` }
      else row.verdict = { kind: "crash", why: `${input.label}: ${ending(r.failed)}${stdout ? `, output ${JSON.stringify(stdout.slice(0, 80))}` : ""}` }
      break
    }
    const refused = refusal(r.said)
    if (!refused && !series.expected.includes(r.said)) {
      const why = `gives ${r.said}, expected ${series.expected.join(" or ")}`
      row.verdict = { kind: "fail", why: `${input.label}: ${why}` }
      c.dispose?.()
      break
    }
    const step: Step = { label: input.label, x: input.x, bytes: c.bytes, cost: c.cost ?? c.bytes, ms: r.ms, work: t.work(r.ms), mem: r.mem, refused }
    if (refused && !prev?.refused) {
      pending = undefined
      row.notes.push(`${r.said} at ${input.label}`)
    }
    row.steps.push(step)
    cases.set(step, c)
    const j = row.steps.length - 1
    if (j === 0) continue
    judge(j)
    if (failing(j) || memFailing(j)) {
      // Measure the last three steps again before it counts.
      for (const k of [j - 2, j - 1, j]) {
        const remeasured = await time(cases.get(row.steps[k]!)!, again)
        if ("failed" in remeasured) continue
        const st = row.steps[k]!
        st.ms = Math.min(st.ms, remeasured.ms)
        if (remeasured.mem !== undefined) st.mem = Math.min(st.mem ?? Infinity, remeasured.mem)
      }
      judge(j - 1)
      judge(j)
      const why = grown(j)
      if (why !== undefined) {
        if (!strict?.limits || step.refused) {
          row.verdict = { kind: "fail", why }
          break
        }
        // A larger input may still be refused.
        pending ??= why
      }
    }
    // Only the last two steps' inputs are measured again.
    if (j >= 2) {
      cases.get(row.steps[j - 2]!)?.dispose?.()
      cases.delete(row.steps[j - 2]!)
    }
    passedInARow = step.judged ? passedInARow + 1 : 0
    if (s.enough > 0 && passedInARow >= s.enough) break
  }
  const [a, b] = row.steps.slice(-2)
  if (series.at && row.verdict.kind === "pass" && pending === undefined && a && b && ((b.judged && b.ratio! > s.threshold) || (s.memory && b.memJudged && b.memRatio! > s.threshold))) {
    // The last ratio alone is high: a size between the two decides.
    const input = series.at(Math.round(Math.sqrt(a.x * b.x)))
    const c = input.make()
    const [first, middle, last] = [await time(cases.get(a)!, again), await time(c, again), await time(cases.get(b)!, again)]
    c.dispose?.()
    if (!("failed" in first) && !("failed" in middle) && !("failed" in last) && refusal(middle.said) === a.refused) {
      a.ms = Math.min(a.ms, first.ms)
      b.ms = Math.min(b.ms, last.ms)
      row.steps.splice(-1, 0, { label: input.label, x: input.x, bytes: c.bytes, cost: c.cost ?? c.bytes, ms: middle.ms, work: 0, mem: middle.mem, refused: a.refused })
      const j = row.steps.length - 1
      judge(j - 1)
      judge(j)
      const why = grown(j)
      if (why !== undefined) row.verdict = { kind: "fail", why }
    }
  }
  for (const c of cases.values()) c.dispose?.()
  if (pending !== undefined && row.verdict.kind === "pass") row.verdict = { kind: "fail", why: `${pending}, and no limit stops it` }
  return row
}

// ── The report ──────────────────────────────────────────────────────────

/** `columns` name what a row is about (binding, mode, family). */
export function report(columns: readonly string[], rows: readonly (Result & { readonly names: readonly string[] })[]): string {
  const ratio = (r: number | undefined, judged: boolean | undefined) => (r === undefined ? "?" : judged ? r.toFixed(1) : `(${r.toFixed(1)})`)
  const cells = rows.map((r) => {
    const first = r.steps[0], last = r.steps.at(-1)
    const sizes = first ? (first === last ? first.label : `${first.label}→${last!.label}`) : "-"
    const bytes = last ? fmtSize(last.bytes) : "-"
    const work = last ? fmtMs(last.work) : "-"
    const mem = last?.mem !== undefined ? `${last.mem}` : r.peakMb ? `(${r.peakMb})` : "-"
    const ratios = r.steps.slice(1).map((s) => ratio(s.ratio, s.judged)).join(" ")
    const memRatios = r.steps.slice(1).map((s) => ratio(s.memRatio, s.memJudged)).join(" ")
    const notes = r.notes.length ? `  [${r.notes.join("; ")}]` : ""
    return [...r.names, sizes, bytes, work, mem, ratios, memRatios, verdictText(r.verdict) + unjudged(r) + notes]
  })
  return table([...columns, "steps", "bytes", "work", "MB", "ratios (2 = linear; judged unless in parentheses)", "memory ratios", "verdict"], cells)
}

/** Of a series that passes: that nothing was judged, when its work stayed too small to say how it grows. */
const unjudged = (r: Result): string => (r.verdict.kind === "pass" && r.steps.length > 1 && !r.steps.some((s) => s.judged || s.memJudged) ? " (too little work to judge)" : "")

export const verdictText = (v: Verdict): string => (v.kind === "pass" ? "ok" : `${{ fail: "FAIL", crash: "CRASH", warn: "WARN" }[v.kind]} ${v.why}`)

/** Aligned columns, the last one free. */
export function table(head: readonly string[], cells: readonly (readonly string[])[]): string {
  const last = head.length - 1
  const widths = head.map((h, i) => Math.max(h.length, ...cells.map((c) => (i === last ? 0 : c[i]!.length))))
  const line = (c: readonly string[]) => c.map((x, i) => (i === last ? x : x.padEnd(widths[i]!))).join("  ")
  return [line(head), ...cells.map(line)].join("\n")
}
