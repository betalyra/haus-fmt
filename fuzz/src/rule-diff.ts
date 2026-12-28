/**
 * The differential rule fuzz (draft v3, "Differential rule fuzz: batch
 * format"): random rules files and test strings (rule-gen.ts) through every
 * runner, comparing load verdicts (with the error code) and every case's
 * verdict and message, line by line. Disagreements are written, shrunk where
 * possible, to the out directory.
 *
 *   node fuzz/src/rule-diff.ts [--count N] [--seed S] [--batch B] [--out DIR] [--no-ref]
 *                              [--runners NAME,…] [--runner NAME=COMMAND]…
 *                              [--limit MS] [--limit-per-file MS] [--limit-per-hostile MS] [--hang-budget MIN]
 *                              [--hostile] [--categories A,B] [--hostile-share P] [--no-list]
 *
 * Before the random files comes the complete list of rule-list.ts: every
 * operator on every edge value, the same in every run, whose results are known
 * without an engine. Each runner is compared with those, Lean too.
 * `--count 0` runs only the list, `--no-list` (and `--hostile`) only the files.
 *
 * Runners: `ts` (node fuzz/src/rule-runner-ts.ts) by default, and `ref`, the
 * PARTIAL derivation reference (rule-ref.ts), which judges only the files in
 * its scope and says `skip` for the others. `--runners` adds others where
 * fuzz/build.sh builds them (lean, rust, python, go, zig, swift, roc, jvm, ocaml, blood),
 * and `--runner NAME=COMMAND` any
 * command:
 *
 *   --runner rust=rust/target/release/examples/rule_runner   (cargo build --release -p haus-fmt-schema --example rule_runner)
 *   --runner lean=spec/lean/.lake/build/bin/haus-rulelang
 *
 * Lean, when it runs, is the one the others are compared with; else the first runner other than `ref`.
 *
 * Cost is checked too, as a bug every engine shares looks like agreement: a
 * runner gets `--limit` ms for a batch, and `--limit-per-file` ms more for
 * each ordinary file of it and `--limit-per-hostile` ms for each worst-case
 * one (`--limit 0`: no limit). A run over its limit (it is killed), or one
 * that dies (a signal, an out-of-memory abort, an exit status other than 0),
 * is a failure whatever its output, written out with the batch's files; the
 * files it left unanswered are then narrowed down to the ones that fail
 * alone. The defaults are far above the slowest runner's normal times
 * (Python's: about a second for 500 ordinary files, about 3 s for its
 * slowest worst-case file; a cold start is under a second). A runner that
 * spends more than `--hang-budget` minutes over its limits stops the run.
 *
 * Worst-case files (rule-hostile.ts) are a share of every run
 * (`--hostile-share`) and the whole of a `--hostile` run, one category per
 * batch (`--categories` picks some), so that each runner's batch times are
 * printed by category at the end. A runner that is known to fail on a category
 * (KNOWN_RULES in known.ts) gets its files one by one: a disagreement or a
 * crash there is counted, not a failure, and a runner that has none left is named.
 * So is a disagreement about a limit, for a runner listed with `limits`.
 */
import { spawnSync } from "node:child_process"
import { mkdirSync, writeFileSync } from "node:fs"
import { join } from "node:path"
import { parseArgs } from "node:util"
import { loadRules } from "../../typescript/packages/haus/dist/rules/batch.js"
import { claimFolder } from "./folder.ts"
import { generateFile, rng, type GenFile } from "./rule-gen.ts"
import { HOSTILE, generateHostile, type Category } from "./rule-hostile.ts"
import { KNOWN_RULES } from "./known.ts"
import { differs, ruleList, smaller } from "./rule-list.ts"
import { hasTwoReadings } from "./rule-ref.ts"
import { RULE_RUNNERS, strayLine } from "./rule-runners.ts"
import { runProgram } from "./spawn.ts"
import { saysStepBudget } from "./step-budget.ts"
import { mayShrink } from "./shrink-time.ts"

const { values: args } = parseArgs({
  options: {
    count: { type: "string", default: "1000" },
    seed: { type: "string", default: String(Date.now() % 1_000_000) },
    batch: { type: "string" },
    out: { type: "string", default: "fuzz/.out/rule-diff" },
    runner: { type: "string", multiple: true },
    runners: { type: "string" },
    "no-ref": { type: "boolean", default: false },
    limit: { type: "string", default: "30000" },
    "limit-per-file": { type: "string", default: "200" },
    "limit-per-hostile": { type: "string", default: "10000" },
    hostile: { type: "boolean", default: false },
    categories: { type: "string" },
    "hostile-share": { type: "string", default: "0.02" },
    "no-list": { type: "boolean", default: false },
    "hang-budget": { type: "string", default: "10" },
  },
})
const root = new URL("../..", import.meta.url).pathname
const hostile = args.hostile!
const [count, seed, out] = [Number(args.count), Number(args.seed), args.out!]
/** Worst-case files are larger and slower: smaller batches, so that each category gets several. */
const batch = Number(args.batch ?? (hostile ? 20 : 500))
const [limitBase, limitPerFile, limitPerHostile] = [Number(args.limit), Number(args["limit-per-file"]), Number(args["limit-per-hostile"])]
const share = Number(args["hostile-share"])
/** The most time one runner may spend over its limit before the run stops (minutes): a runner that hangs on everything is broken as a whole. */
const hangBudget = Number(args["hang-budget"]) * 60_000
const categories = (args.categories?.split(",") ?? HOSTILE) as Category[]
for (const c of categories) if (!HOSTILE.includes(c)) throw new Error(`unknown category ${c}; the categories: ${HOSTILE.join(", ")}`)
/** How many failed runs a failed batch may take to find the files that fail alone. */
const NARROW = 6

interface Runner { readonly name: string; readonly command: readonly string[] }
const named = (args.runners?.split(",") ?? []).map((name) => {
  const command = RULE_RUNNERS[name]
  if (command === undefined) throw new Error(`unknown runner ${name}; --runners knows ${Object.keys(RULE_RUNNERS).join(", ")} (others with --runner NAME=COMMAND)`)
  return { name, command: command(root) }
})
const runners: Runner[] = [
  ...(args.runner?.some((r) => r.startsWith("ts=")) ? [] : [{ name: "ts", command: ["node", join(root, "fuzz/src/rule-runner-ts.ts")] }]),
  ...named,
  ...(args.runner ?? []).map((r) => ({ name: r.slice(0, r.indexOf("=")), command: r.slice(r.indexOf("=") + 1).split(" ").filter((x) => x !== "") })),
  ...(args["no-ref"] ? [] : [{ name: "ref", command: ["node", join(root, "fuzz/src/rule-ref.ts")] }]),
]
const primary = runners.find((r) => r.name === "lean") ?? runners.find((r) => r.name !== "ref")!

// ── findings ─────────────────────────────────────────────────

/** A disagreement (one file), or a failed batch (all its files, and those that fail alone). */
interface Found { readonly runner: string; readonly why: string; readonly files: readonly GenFile[]; readonly culprits?: readonly number[] }
const found: Found[] = []
/** Every finding is counted; the first 200 are kept (shrunk where possible) and written out. */
let total = 0
const report = (d: Found, finish: (d: Found) => Found = (x) => x) => {
  total++
  if (found.length < 200) found.push(finish(d))
}

/** Whether a runner is known to fail on files of this kind (known.ts). */
const isKnown = (runner: string, f: GenFile) => f.hostile !== undefined && KNOWN_RULES.some((k) => k.category === f.hostile && k.runners.includes(runner))
/** By runner and category: how many files it got, and on how many it failed as known. */
const knownHits = new Map<string, { files: number; failed: number }>()
function hit(runner: string, f: GenFile, failed: boolean): void {
  const id = `${runner} ${f.hostile}`, h = knownHits.get(id) ?? { files: 0, failed: 0 }
  knownHits.set(id, { files: h.files + 1, failed: h.failed + (failed ? 1 : 0) })
}
/** Disagreements about a limit, by runner, for those known to have other limits. */
const limitHits = new Map<string, number>()
const otherLimits = new Set(KNOWN_RULES.flatMap((k) => (k.limits ? k.runners : [])))
const saysLimit = (lines: readonly string[] | undefined) => / load err (?:rule|schema)-too-large$/.test(lines?.[0] ?? "")

// ── running ──────────────────────────────────────────────────

const key = (n: number) => String(n).padStart(5, "0")
const hex = (s: string) => Buffer.from(s, "utf8").toString("hex")

function writeBatch(dir: string, files: readonly GenFile[]): void {
  mkdirSync(dir, { recursive: true })
  files.forEach((f, n) => {
    writeFileSync(join(dir, `${key(n)}.rules`), f.text)
    writeFileSync(join(dir, `${key(n)}.cases`), f.cases.map((c) => `${c.type} ${hex(c.s)}\n`).join(""))
    writeFileSync(join(dir, `${key(n)}.ref.json`), JSON.stringify(f.ref ?? null))
  })
}

/** The time a runner gets for a batch of these files, in milliseconds; 0 with `--limit 0`, no limit. */
const limitFor = (files: readonly GenFile[]): number => (limitBase > 0 ? files.reduce((sum, f) => sum + (f.hostile ? limitPerHostile : limitPerFile), limitBase) : 0)

/**
 * One run of a runner over `files` (written to `dir`): its lines by file key, its wall-clock
 * time, and why the run as a whole failed, if it did: over its time limit
 * (then it is killed), a signal (an out-of-memory abort, a stack overflow),
 * or an exit status other than 0 (the format exits 1 only when a runner
 * can't read its input).
 */
interface Run { readonly lines: Map<string, string[]>; readonly ms: number; readonly failure?: string }

function run(r: Runner, dir: string, files: readonly GenFile[]): Run {
  const limit = limitFor(files)
  const start = performance.now()
  const p = runProgram(r.name, r.command[0]!, [...r.command.slice(1), dir, String(files.length)], limit, { hangBudget })
  const ms = Math.round(performance.now() - start)
  if (p.error && !p.hung) throw new Error(`${r.name}: ${p.error.message}`)
  const lines = new Map<string, string[]>()
  const printed = (p.stdout ?? "").split("\n").filter((l) => l !== "")
  for (const line of printed) {
    const k = line.slice(0, 5)
    lines.set(k, [...(lines.get(k) ?? []), line])
  }
  const stderr = (p.stderr ?? "").trim()
  const said = stderr.split("\n").slice(-2).join(" | ").slice(0, 200) || "no message"
  const oom = /out of memory|MemoryError|memory allocation failed|failed to allocate/i.test(stderr) ? "out of memory: " : ""
  const failure = p.hung ? `over its time limit (${limit} ms)` : p.signal ? `killed by ${p.signal} (${oom}${said})` : p.status !== 0 ? `exit ${p.status} (${oom}${said})` : strayLine(printed)
  return { lines, ms, ...(failure !== undefined ? { failure } : {}) }
}

/**
 * The lines of a failed run that are surely complete: a runner writes the
 * files in order, so every file before the last one with output is done;
 * that one may have been cut off.
 */
function complete(x: Run): Map<string, string[]> {
  const last = [...x.lines.keys()].at(-1)
  return new Map([...x.lines].filter(([k]) => last !== undefined && k < last))
}

/** A file's lines from a run of other files, as lines of file `to` of the batch. */
const renumber = (lines: readonly string[], to: number) => lines.map((l) => key(to) + l.slice(5))

/**
 * A runner's lines for a batch, by file key (none for a file it crashed on,
 * alone too), and the files it never answered because the batch failed.
 */
interface BatchLines { readonly lines: Map<string, string[]>; readonly unknown: ReadonlySet<string> }

/**
 * A runner's lines for a batch. A run that fails as a whole (over the time
 * limit, a signal, an exit status) is a failure of the batch, whatever its
 * output, reported with the batch's files; its files are then narrowed down
 * (`narrow`) to answer the others and to find those that fail alone.
 */
function runBatch(r: Runner, dir: string, files: readonly GenFile[], category: string): BatchLines {
  const apart = files.flatMap((f, n) => (isKnown(r.name, f) ? [n] : []))
  if (apart.length > 0) {
    // The files it may crash on, one by one; the others as a batch of their own.
    const alone = join(out, `known-${r.name}`)
    const others = files.flatMap((f, n) => (isKnown(r.name, f) ? [] : [n]))
    const lines = new Map<string, string[]>(), unknown = new Set<string>()
    if (others.length > 0) {
      const mine = others.map((n) => files[n]!)
      writeBatch(join(alone, "others"), mine)
      const rest = runBatch(r, join(alone, "others"), mine, category)
      take(others, rest.lines, lines)
      others.forEach((n, i) => rest.unknown.has(key(i)) && unknown.add(key(n)))
    }
    for (const n of apart) {
      writeBatch(alone, [files[n]!])
      const x = run(r, alone, [files[n]!])
      take([n], x.failure === undefined ? x.lines : new Map(), lines)
      if (!lines.has(key(n))) lines.set(key(n), [])
    }
    return { lines, unknown }
  }
  const first = run(r, dir, files)
  timed(r.name, category, first.ms)
  const lines = new Map<string, string[]>()
  const all = files.map((_, n) => n)
  if (first.failure === undefined) {
    answer(r, files, all, first.lines, lines)
    return { lines, unknown: new Set() }
  }
  take(all, complete(first), lines)
  const culprits: { n: number; why: string }[] = []
  narrow(r, files, all.filter((n) => !lines.has(key(n))), lines, culprits, { failures: NARROW })
  const unknown = new Set(all.map(key).filter((k) => !lines.has(k)))
  const detail = culprits.length > 0 ? culprits.map((c) => `file ${key(c.n)} alone: ${c.why}`).join("; ") : unknown.size > 0 ? `${unknown.size} files unanswered, none found failing alone` : "no file fails alone"
  report({ runner: r.name, why: `${r.name} ${first.failure} after ${first.ms} ms on a batch of ${files.length} (${category}); ${detail}`, files, culprits: culprits.map((c) => c.n) })
  return { lines, unknown }
}

/** The lines `got` of a run of the files `idx` (numbered from 0 there), as lines of those files. */
function take(idx: readonly number[], got: ReadonlyMap<string, string[]>, lines: Map<string, string[]>): void {
  idx.forEach((n, i) => {
    const mine = got.get(key(i))
    if (mine !== undefined) lines.set(key(n), renumber(mine, n))
  })
}

/**
 * The lines of a run of the files `idx` that didn't fail. A file it left
 * without lines (an internal error, after which the format goes on) is run
 * again alone: only a file that crashes alone has no lines, so one crash
 * isn't reported as a crash of every later file.
 */
function answer(r: Runner, files: readonly GenFile[], idx: readonly number[], got: ReadonlyMap<string, string[]>, lines: Map<string, string[]>): void {
  take(idx, got, lines)
  const alone = join(out, `alone-${r.name}`)
  for (const n of idx) {
    if (lines.has(key(n))) continue
    writeBatch(alone, [files[n]!])
    take([n], run(r, alone, [files[n]!]).lines, lines)
    if (lines.has(key(n))) report({ runner: r.name, why: `${r.name} left out a file of a batch of ${idx.length} that it answers alone`, files: [files[n]!] })
    else lines.set(key(n), [])
  }
}

/**
 * Answers for the files `idx` of a failed batch, and the files that fail
 * alone. They are run as a batch; when that fails too, the first file it
 * left unanswered (where a runner that writes as it goes stopped) is run
 * alone and the rest again, and when it answered none, each half is. At most
 * `budget.failures` failed runs: files still unanswered then stay unknown.
 */
function narrow(r: Runner, files: readonly GenFile[], idx: readonly number[], lines: Map<string, string[]>, culprits: { n: number; why: string }[], budget: { failures: number }): void {
  if (idx.length === 0 || budget.failures <= 0) return
  writeBatch(join(out, `narrow-${r.name}`), idx.map((n) => files[n]!))
  const x = run(r, join(out, `narrow-${r.name}`), idx.map((n) => files[n]!))
  if (x.failure === undefined) return answer(r, files, idx, x.lines, lines)
  budget.failures--
  if (idx.length === 1) return void culprits.push({ n: idx[0]!, why: `${x.failure} after ${x.ms} ms` })
  take(idx, complete(x), lines)
  const rest = idx.filter((n) => !lines.has(key(n)))
  const [a, b] = rest.length < idx.length ? [rest.slice(0, 1), rest.slice(1)] : [rest.slice(0, rest.length >> 1), rest.slice(rest.length >> 1)]
  narrow(r, files, a, lines, culprits, budget)
  narrow(r, files, b, lines, culprits, budget)
}

// ── times ────────────────────────────────────────────────────

/** Each runner's batch times by category (`mixed` for an ordinary batch), in milliseconds. */
const times = new Map<string, Map<string, number[]>>()
function timed(runner: string, category: string, ms: number): void {
  const mine = times.get(runner) ?? new Map<string, number[]>()
  times.set(runner, mine.set(category, [...(mine.get(category) ?? []), ms]))
}

// ── comparing ────────────────────────────────────────────────

/** How runner `o`'s lines for one file differ from the primary's, or undefined. `unconfirmed`: the reference found no ambiguity where the primary did. */
function compare(o: Runner, mine: readonly string[] | undefined, theirs: readonly string[] | undefined): string | "unconfirmed" | undefined {
  if (o.name === "ref") {
    if (theirs === undefined || theirs[0]!.endsWith(" skip")) return undefined
    if (mine === undefined) return `${primary.name} crashed`
    // The reference doesn't judge sizes: a size error comes before an ambiguity (draft v3, Compiling).
    if (mine[0]!.endsWith("load err rule-too-large")) return undefined
    if (theirs[0] !== mine[0]) return theirs[0]!.endsWith("load ok") && mine[0]!.endsWith("load err rule-invalid") ? "unconfirmed" : `load: ${o.name} ${theirs[0]!.slice(6)}, ${primary.name} ${mine[0]!.slice(6)}`
    const diff = theirs.findIndex((l, i) => !l.endsWith(" skip") && l !== mine[i])
    return diff < 0 ? undefined : `case ${diff - 1}: ${o.name} "${theirs[diff]!.slice(6)}", ${primary.name} "${mine[diff]?.slice(6)}"`
  }
  // A type error (core §14) is outside the format: some runners say `schema-syntax`.
  const verdicts = [mine?.[0]?.slice(6), theirs?.[0]?.slice(6)]
  if (verdicts.includes("load err schema-syntax") && verdicts.includes("load err type-too-deep")) return undefined
  if (mine === undefined || theirs === undefined) return mine === theirs ? undefined : `${mine === undefined ? primary.name : o.name} crashed`
  if (mine[0] !== theirs[0]) return `load: ${o.name} ${theirs[0]!.slice(6)}, ${primary.name} ${mine[0]!.slice(6)}`
  const diff = Array.from({ length: Math.max(mine.length, theirs.length) }, (_, i) => i).find((i) => mine[i] !== theirs[i])
  return diff === undefined ? undefined : `case ${diff - 1}: ${o.name} "${theirs[diff]?.slice(6)}", ${primary.name} "${mine[diff]?.slice(6)}"`
}

/** The disagreements of one file between the primary and `o`, run alone. */
function disagreement(f: GenFile, o: Runner, dir: string): string | undefined {
  writeBatch(dir, [f])
  const k = key(0)
  const c = compare(o, run(primary, dir, [f]).lines.get(k), run(o, dir, [f]).lines.get(k))
  return c === "unconfirmed" ? undefined : c
}

/** A smaller file with a disagreement of the same kind: definitions (blocks between blank lines) and cases removed while it stays. */
function shrink(f: GenFile, o: Runner, dir: string, kind: string): GenFile {
  if (o.name === "ref") return f // the reference's meaning is written beside the file: not shrunk
  if (f.hostile) return f // a worst-case file is its structure, and shrinking its hundreds of definitions takes long
  const same = (g: GenFile) => disagreement(g, o, dir)?.split(":")[0] === kind
  let best = f
  for (let progress = true; progress && mayShrink();) {
    progress = false
    const blocks = best.text.trimEnd().split("\n\n")
    for (let i = 0; i < blocks.length && blocks.length > 1; i++) {
      const text = [...blocks.slice(0, i), ...blocks.slice(i + 1)].join("\n\n") + "\n"
      const types = new Set([...text.matchAll(/^type (\w+)/gm)].map((m) => m[1]))
      // A case `@TYPE` (a tag through TYPE's tag clause) or `=TYPE` (a whole value) stays with its type.
      const g = { text, cases: best.cases.filter((c) => types.has(c.type.replace(/^[@=]/, ""))) }
      if (same(g)) [best, progress] = [g, true]
      if (progress) break
    }
    for (let i = 0; !progress && i < best.cases.length; i++) {
      const g = { text: best.text, cases: best.cases.filter((_, j) => j !== i) }
      if (same(g)) [best, progress] = [g, true]
    }
  }
  return best
}

// ── the complete list ────────────────────────────────────────

/** A runner's lines for a file of the list, without its number. */
const said = (lines: readonly string[] | undefined) => (lines ?? []).map((l) => l.slice(6))
const lineOf = (lines: readonly string[], at: number) => (lines[at] === undefined ? "no line" : `"${lines[at].slice(0, 200)}"`)

/** What a runner says of a file of the list that isn't so, on as little of the file as still shows it. */
function wrongOnList(o: Runner, f: GenFile, got: readonly string[]): Found | undefined {
  const d = differs(f, got)
  if (d === undefined) return undefined
  const [file, lines] = (mayShrink() ? smaller(f, d.at) : []).reduce<readonly [GenFile, readonly string[]]>((best, g) => {
    writeBatch(scratch, [g])
    const again = said(run(o, scratch, [g]).lines.get(key(0)))
    return differs(g, again) === undefined ? best : [g, again]
  }, [f, got])
  const at = differs(file, lines)!.at
  const value = at > 0 && file.cases[at - 1] !== undefined ? ` for ${file.cases[at - 1]!.type} ${file.cases[at - 1]!.s.slice(0, 200)}` : ""
  return { runner: o.name, why: `list: ${o.name} ${lineOf(lines, at)}, it must be ${lineOf(file.expect!, at)}${value} (${d.count} of the file's ${f.expect!.length} lines are wrong)`, files: [file] }
}

/** The complete list through every runner but the reference, whose scope it isn't. */
function runList(): void {
  const list = ruleList()
  console.log(`the complete list: ${list.files.length} files (${list.refused} that must be refused), ${list.parts.reduce((n, p) => n + p.cases, 0)} cases: ${list.parts.map((p) => `${p.name} ${p.cases}`).join(", ")}`)
  const start = performance.now()
  for (let from = 0; from < list.files.length; from += 500) {
    const files = list.files.slice(from, from + 500)
    writeBatch(dir, files)
    for (const o of runners) {
      if (o.name === "ref") continue
      const got = runBatch(o, dir, files, "list")
      files.forEach((f, n) => {
        if (got.unknown.has(key(n))) return
        const d = wrongOnList(o, f, said(got.lines.get(key(n))))
        if (d !== undefined) report(d)
      })
    }
  }
  console.log(`the complete list took ${Math.round((performance.now() - start) / 1000)} s; ${total} wrong files and failed batches`)
}

// ── run ──────────────────────────────────────────────────────

const limits = limitBase > 0 ? `a limit of ${limitBase} ms + ${limitPerFile} ms per file (${limitPerHostile} ms per worst-case file)` : "no time limit"
const what = hostile ? `worst-case files (${categories.join(", ")})` : `generated rules files (${share * 100}% worst-case)`
console.log(`seed ${seed}: ${count} ${what} through ${runners.map((r) => r.name).join(", ")} (compared with ${primary.name}), batches of ${batch}, ${limits}`)
claimFolder(out)
const r = rng(seed)
const dir = join(out, "batch")
const scratch = join(out, "shrink")
const verdicts = new Map<string, number>()
const unconfirmed: GenFile[] = []
let [cases, judged, refCases] = [0, 0, 0]
/** A file's lines from a runner; undefined when it crashed on the file. */
const linesOf = (b: BatchLines, k: string) => {
  const lines = b.lines.get(k)
  return lines?.length ? lines : undefined
}
/** Why the run stopped early: a runner over its budget of timeouts or failed runs (spawn.ts). */
let stopped: string | undefined
if (!hostile && !args["no-list"]) {
  try {
    runList()
  } catch (e) {
    stopped = (e as Error).message
  }
}
for (let done = 0, b = 0; done < count && stopped === undefined; done += batch, b++) {
  const n = Math.min(batch, count - done)
  const category = hostile ? categories[b % categories.length]! : "mixed"
  const files = Array.from({ length: n }, () => (hostile ? generateHostile(r, category as Category) : r.chance(share) ? generateHostile(r, r.pick(HOSTILE)) : generateFile(r)))
  writeBatch(dir, files)
  let results: BatchLines[]
  try {
    results = runners.map((x) => runBatch(x, dir, files, category))
  } catch (e) {
    stopped = (e as Error).message
    break
  }
  const mine = results[runners.indexOf(primary)]!
  files.forEach((f, n) => {
    const k = key(n)
    // A file a failed batch left unanswered is reported with that batch, not compared.
    if (mine.unknown.has(k)) return
    const lines = linesOf(mine, k)
    const verdict = lines?.[0]?.slice(6) ?? "crash"
    verdicts.set(verdict, (verdicts.get(verdict) ?? 0) + 1)
    if (lines === undefined) report({ runner: primary.name, why: `${primary.name} crashed (no output, alone too)`, files: [f] })
    cases += Math.max(0, (lines?.length ?? 1) - 1)
    runners.forEach((o, i) => {
      const line = results[i]!.lines.get(k)?.find(saysStepBudget)
      if (line !== undefined) report({ runner: o.name, why: `step-budget: a mistake in the binding, whatever the others say: ${line}`, files: [f] })
    })
    runners.forEach((o, i) => {
      if (o === primary || results[i]!.unknown.has(k)) return
      const theirs = linesOf(results[i]!, k)
      if (o.name === "ref" && theirs !== undefined && !theirs[0]!.endsWith(" skip")) {
        judged++
        refCases += theirs.filter((l, j) => j > 0 && !l.endsWith(" skip")).length
      }
      const why = compare(o, lines, theirs)
      if (isKnown(o.name, f)) return hit(o.name, f, why !== undefined)
      if (why === undefined) return
      if (otherLimits.has(o.name) && lines !== undefined && theirs !== undefined && (saysLimit(lines) || saysLimit(theirs))) return void limitHits.set(o.name, (limitHits.get(o.name) ?? 0) + 1)
      if (why === "unconfirmed") return void unconfirmed.push(f)
      report({ runner: o.name, why, files: [f] }, (d) => ({ ...d, files: [shrink(f, o, scratch, why.split(":")[0]!)] }))
    })
  })
}

/** Rejections the reference didn't confirm, searched again with two more characters; those it still can't confirm are kept. */
function recheck(files: readonly GenFile[]): GenFile[] {
  const ref = runners.find((x) => x.name === "ref")
  if (ref === undefined || files.length === 0) return [...files]
  const deeper = join(out, "recheck")
  writeBatch(deeper, files)
  const p = spawnSync(ref.command[0]!, [...ref.command.slice(1), deeper, String(files.length)], { encoding: "utf8", maxBuffer: 1 << 30, env: { ...process.env, RULE_REF_DEPTH: "2" } })
  const confirmed = new Set(p.stdout.split("\n").filter((l) => l.endsWith("load err rule-invalid")).map((l) => l.slice(0, 5)))
  return files.filter((_, n) => !confirmed.has(key(n)))
}
/**
 * The rest, by the prototype's own witness: the reference counts its
 * readings. Two or more confirm the rejection; fewer is a disagreement.
 */
function byWitness(files: readonly GenFile[]): GenFile[] {
  return files.filter((f) => {
    const c = loadRules(f.text)
    const m = c.ok ? undefined : /ambiguous: (".*") has two readings/.exec(c.error.message)
    const two = m && f.ref ? hasTwoReadings(f.ref, JSON.parse(m[1]!) as string) : undefined
    if (two === false) report({ runner: "ref", why: `witness: the prototype's witness ${m![1]} has fewer than two readings`, files: [f] })
    return two === undefined
  })
}
const deeper = recheck(unconfirmed)
const stillUnconfirmed = byWitness(deeper)

const median = (xs: readonly number[]) => [...xs].sort((a, b) => a - b)[xs.length >> 1]!
console.log(`load verdicts (${primary.name}): ${[...verdicts].sort(([, a], [, b]) => b - a).map(([v, n]) => `${v} ${n}`).join(", ")}`)
console.log(`${cases} cases checked by ${primary.name}; the reference judged ${judged} files and ${refCases} cases`)
console.log(`${unconfirmed.length} rejections as rule-invalid the reference didn't find at first: ${unconfirmed.length - deeper.length} confirmed with longer texts, ${deeper.length - stillUnconfirmed.length} by the prototype's witness; ${stillUnconfirmed.length} unconfirmed (not counted, written out)`)
console.log("batch times in ms, the slowest / the median (batches):")
for (const [name, byCategory] of times) console.log(`  ${name}: ${[...byCategory].map(([c, ms]) => `${c} ${Math.max(...ms)} / ${median(ms)} (${ms.length})`).join(", ")}`)
stillUnconfirmed.slice(0, 20).forEach((f, n) => writeFileSync(join(out, `unconfirmed-${seed}-${n}.rules`), f.text))
for (const [name, n] of limitHits) console.log(`known (fuzz/src/known.ts): ${name}, other limits on ${n} files`)
for (const [name, { files, failed }] of knownHits) {
  if (failed > 0) console.log(`known (fuzz/src/known.ts): ${name}, ${failed} of ${files} files`)
  else if (files >= 50) console.log(`now agreeing on all ${files} files: take ${name} out of KNOWN_RULES in fuzz/src/known.ts`)
}
console.log(total === 0 ? "no disagreements, no failed batches" : `${total} disagreements and failed batches${total > found.length ? `, the first ${found.length} written out` : ""}`)
/** A rules file in the log: worst-case files run to megabytes, so only their start. */
const shown = (text: string) => (text.length > 4000 ? `${text.slice(0, 4000)}\n… (${text.length} characters in all)` : text).replace(/^/gm, "    ")
found.forEach((d, n) => {
  const name = join(out, `fail-${seed}-${n}`)
  mkdirSync(name, { recursive: true })
  writeBatch(name, d.files)
  if (d.files.length === 1 && d.culprits === undefined) console.log(`\nDISAGREEMENT ${n} (${d.runner}): ${d.why}\n  ${name}/00000.rules\n${shown(d.files[0]!.text)}`)
  else console.log(`\nFAILED BATCH ${n} (${d.runner}): ${d.why}\n  ${name}/ (${d.files.length} files)${(d.culprits ?? []).map((c) => `\n  ${name}/${key(c)}.rules\n${shown(d.files[c]!.text)}`).join("")}`)
})
if (stopped !== undefined) console.log(`\nSTOPPED EARLY: ${stopped}`)
process.exitCode = found.length > 0 || stopped !== undefined ? 1 : 0
