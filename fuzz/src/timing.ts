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
import { existsSync, mkdtempSync, rmdirSync, unlinkSync } from "node:fs"
import { tmpdir } from "node:os"
import { join } from "node:path"
import { parseArgs } from "node:util"
import { document, FAMILIES, isRun, series, settingsOf, sizesOf, type Sizes } from "./families.ts"
import { FLAT_HEAD, FLAT_STREAMS, flatColumns, flatSettingsOf, flatTop, judgingFlat, type FlatKind, type FlatRow, type FlatSettings } from "./flat.ts"
import { KNOWN } from "./known.ts"
import { selected } from "./matrix-tools.ts"
import { runMatrix } from "./matrix.ts"
import { calls, fmtMs, fmtSize, measure, report, runWatched, stopWatching, table, Target, verdictText, watchMemory, type Result, type Settings } from "./measure.ts"
import { CELLS, cellId, CONSTRUCTS, leftOut, OPS, SHAPES } from "./scaling.ts"
import { bindings as runners, MODES, type Binding, type Mode } from "./timing-runners.ts"

const MI = 1 << 20
const BINDINGS = runners(new URL("../..", import.meta.url).pathname)

interface Row extends Result {
  readonly names: readonly string[]
}

/** One directory for the whole run, its one case overwritten each time (and removed at the end). */
const DIR = mkdtempSync(join(tmpdir(), "haus-timing-"))

// ── Flat memory ─────────────────────────────────────────────────────────

type FlatResult = FlatRow & { readonly binding: string }

async function flatRow(b: Binding, kind: FlatKind, s: FlatSettings): Promise<FlatResult> {
  const judge = judgingFlat(kind, s)
  let step = judge.next()
  while (!step.done) {
    const stream = step.value
    const r = await runWatched(b.program, [...(b.prefix ?? []), "--stream-stdin"], s.timeoutMs, s.rssMb, (stdin) => stream.feed(stdin))
    console.error(`  ${b.name} ${kind} ${fmtSize(stream.bytes)}: ${stream.values} values, ${fmtMs(r.ms)}, peak ${r.peakMb ?? "?"} MB`)
    step = judge.next(r)
  }
  return { binding: b.name, ...step.value }
}

const flatReport = (rows: readonly FlatResult[]): string =>
  table(["binding", ...FLAT_HEAD, "verdict"], rows.map((r) => [r.binding, ...flatColumns(r), verdictText(r.verdict) + (r.notes.length ? `  [${r.notes.join("; ")}]` : "")]))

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

const usual = sizesOf(a.quick)
const max = a.max ? parseSize(a.max) : usual.max
const sizes: Sizes = {
  min: a.min ? parseSize(a.min) : usual.min,
  max,
  budget: a.budget ? parseSize(a.budget) : Math.max(64 * 1024, max / 4),
}
const byDefault = settingsOf(a.matrix, a.quick)
const settings: Settings = {
  ...byDefault,
  timeoutMs: a.timeout ? Number(a.timeout) * 1000 : byDefault.timeoutMs,
  rssMb: a.rss ? Number(a.rss) : byDefault.rssMb,
  floorMs: a.floor ? Number(a.floor) : byDefault.floorMs,
  memory: !a["no-memory"],
  memFloorMb: a["mem-floor"] ? Number(a["mem-floor"]) : byDefault.memFloorMb,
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
  const top = a["flat-max"] ? parseSize(a["flat-max"]) : flatTop(a.quick)
  const flatSettings = flatSettingsOf(top, a.timeout ? Number(a.timeout) : undefined, a.rss ? Number(a.rss) : undefined, a.slack ? Number(a.slack) : undefined)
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
  const flatRows: FlatResult[] = []
  const started = Date.now()
  for (const b of bindings.filter((x) => x.stdin)) {
    const t0 = Date.now()
    for (const kind of FLAT_STREAMS) flatRows.push(await flatRow(b, kind, flatSettings))
    console.error(`${b.name}: ${((Date.now() - t0) / 1000).toFixed(0)} s`)
  }
  stopWatching()
  rmdirSync(DIR)
  console.log(flatReport(flatRows))
  const known = (r: FlatResult) => KNOWN.find((k) => k.bindings.includes(r.binding) && k.cells.includes(`flat/${r.kind}`))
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
    const bad = await target.measureBaseline(document(b, md, "0", DIR))
    if (bad) {
      console.error(`${b.name} ${md}: the baseline run failed (${bad.killed ?? bad.signal ?? `exit ${bad.status}`}): ${bad.stderr.trim().slice(0, 300)}`)
      process.exitCode = 1
      continue
    }
    for (const f of families) {
      if (!isRun(md, f, a.quick, a.modes !== undefined)) continue
      const row = { names: [b.name, md, f.name], ...(await measure(target, series(b, md, f, settings, sizes, DIR))) }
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
