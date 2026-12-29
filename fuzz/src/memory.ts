/** Reading the memory of a running program: for the watchdog of measure.ts, and for the new fuzzer's (../next/src/run/memory.ts). */
import { execFile, spawn } from "node:child_process"
import { existsSync, readFileSync } from "node:fs"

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
export interface Memory {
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
  let gone = false
  helper.on("exit", () => {
    gone = true
    for (const w of waiting.splice(0)) w({ now: -1, peak: -1 })
  })
  // Writing to a helper that has just ended fails: its exit says it.
  helper.stdin.on("error", () => {})
  return {
    read: (pid) =>
      new Promise((resolve) => {
        if (gone) return resolve({ now: -1, peak: -1 })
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
export async function memoryReader(): Promise<MemoryReader | undefined> {
  const candidates = process.platform === "linux" ? [linuxReader] : process.platform === "darwin" && existsSync("/usr/bin/python3") ? [macReader, psReader] : [psReader]
  for (const make of candidates) {
    const r = make()
    if ((await r.read(process.pid)).now > 0) return r
    r.close()
  }
  return undefined
}
