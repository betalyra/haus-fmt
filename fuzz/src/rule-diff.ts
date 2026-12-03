/**
 * The differential rule fuzz (draft v3, "Differential rule fuzz: batch
 * format"): random rules files and test strings (rule-gen.ts) through every
 * runner, comparing load verdicts (with the error code) and every case's
 * verdict and message, line by line. Disagreements are written, shrunk where
 * possible, to the out directory.
 *
 *   node fuzz/src/rule-diff.ts [--count N] [--seed S] [--batch B] [--out DIR] [--runner NAME=COMMAND]… [--no-ref]
 *
 * Runners: `ts` (node fuzz/src/rule-runner-ts.ts) by default, and `ref`, the
 * PARTIAL derivation reference (rule-ref.ts), which judges only the files in
 * its scope and says `skip` for the others. Other implementations are added
 * with `--runner NAME=COMMAND`:
 *
 *   --runner rust=rust/target/release/examples/rule_runner   (cargo build --release -p haus-fmt-schema --example rule_runner)
 *   --runner lean=spec/lean/.lake/build/bin/haus-rulelang
 *
 * The first runner other than `ref` is the one the others are compared with.
 * A runner gets as long as it needs (there is no timeout: Lean is the slowest,
 * and slowness is never a crash); only a file that leaves no output when it is
 * run again alone is reported as a crash.
 */
import { spawnSync } from "node:child_process"
import { mkdirSync, writeFileSync } from "node:fs"
import { join } from "node:path"
import { parseArgs } from "node:util"
import { loadRules } from "../../typescript/packages/haus/dist/rules/batch.js"
import { generateFile, rng, type GenFile } from "./rule-gen.ts"
import { hasTwoReadings } from "./rule-ref.ts"

const { values: args } = parseArgs({
  options: {
    count: { type: "string", default: "1000" },
    seed: { type: "string", default: String(Date.now() % 1_000_000) },
    batch: { type: "string", default: "500" },
    out: { type: "string", default: "fuzz/.out/rule-diff" },
    runner: { type: "string", multiple: true },
    "no-ref": { type: "boolean", default: false },
  },
})
const root = new URL("../..", import.meta.url).pathname
const [count, seed, batch, out] = [Number(args.count), Number(args.seed), Number(args.batch), args.out!]

interface Runner { readonly name: string; readonly command: readonly string[] }
const runners: Runner[] = [
  ...(args.runner?.some((r) => r.startsWith("ts=")) ? [] : [{ name: "ts", command: ["node", join(root, "fuzz/src/rule-runner-ts.ts")] }]),
  ...(args.runner ?? []).map((r) => ({ name: r.slice(0, r.indexOf("=")), command: r.slice(r.indexOf("=") + 1).split(" ").filter((x) => x !== "") })),
  ...(args["no-ref"] ? [] : [{ name: "ref", command: ["node", join(root, "fuzz/src/rule-ref.ts")] }]),
]
const primary = runners.find((r) => r.name !== "ref")!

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

/** A runner's lines, by file key; a file with no lines crashed the runner. */
/**
 * A runner's lines for a batch, by file key. When its output stops before the
 * batch ends (a crash takes the process down), each missing file is run again
 * alone: only a file that crashes alone has no lines, so one crash isn't
 * reported as a crash of every later file.
 */
function runBatch(r: Runner, dir: string, files: readonly GenFile[]): Map<string, string[]> {
  const byKey = run(r, dir, files.length)
  const alone = join(out, `alone-${r.name}`)
  files.forEach((f, n) => {
    const k = key(n)
    if (byKey.has(k)) return
    writeBatch(alone, [f])
    const lines = run(r, alone, 1).get(key(0))
    if (lines !== undefined) byKey.set(k, lines.map((l) => k + l.slice(5)))
  })
  return byKey
}

function run(r: Runner, dir: string, n: number): Map<string, string[]> {
  const p = spawnSync(r.command[0]!, [...r.command.slice(1), dir, String(n)], { encoding: "utf8", maxBuffer: 1 << 30 })
  if (p.error) throw new Error(`${r.name}: ${p.error.message}`)
  const byKey = new Map<string, string[]>()
  for (const line of p.stdout.split("\n")) {
    if (line === "") continue
    const k = line.slice(0, 5)
    byKey.set(k, [...(byKey.get(k) ?? []), line])
  }
  return byKey
}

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
  if (mine === undefined || theirs === undefined) return mine === theirs ? undefined : `${mine === undefined ? primary.name : o.name} crashed`
  if (mine[0] !== theirs[0]) return `load: ${o.name} ${theirs[0]!.slice(6)}, ${primary.name} ${mine[0]!.slice(6)}`
  const diff = Array.from({ length: Math.max(mine.length, theirs.length) }, (_, i) => i).find((i) => mine[i] !== theirs[i])
  return diff === undefined ? undefined : `case ${diff - 1}: ${o.name} "${theirs[diff]?.slice(6)}", ${primary.name} "${mine[diff]?.slice(6)}"`
}

/** The disagreements of one file between the primary and `o`, run alone. */
function disagreement(f: GenFile, o: Runner, dir: string): string | undefined {
  writeBatch(dir, [f])
  const k = key(0)
  const c = compare(o, run(primary, dir, 1).get(k), run(o, dir, 1).get(k))
  return c === "unconfirmed" ? undefined : c
}

/** A smaller file with a disagreement of the same kind: definitions (blocks between blank lines) and cases removed while it stays. */
function shrink(f: GenFile, o: Runner, dir: string, kind: string): GenFile {
  if (o.name === "ref") return f // the reference's meaning is written beside the file: not shrunk
  const same = (g: GenFile) => disagreement(g, o, dir)?.split(":")[0] === kind
  let best = f
  for (let progress = true; progress;) {
    progress = false
    const blocks = best.text.trimEnd().split("\n\n")
    for (let i = 0; i < blocks.length && blocks.length > 1; i++) {
      const text = [...blocks.slice(0, i), ...blocks.slice(i + 1)].join("\n\n") + "\n"
      const types = new Set([...text.matchAll(/^type (\w+)/gm)].map((m) => m[1]))
      // A case `@TYPE` (a tag through TYPE's tag clause) stays with its type.
      const g = { text, cases: best.cases.filter((c) => types.has(c.type.replace(/^@/, ""))) }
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

// ── run ──────────────────────────────────────────────────────

console.log(`seed ${seed}: ${count} generated rules files through ${runners.map((r) => r.name).join(", ")} (compared with ${primary.name})`)
const r = rng(seed)
const dir = join(out, "batch")
const scratch = join(out, "shrink")
const verdicts = new Map<string, number>()
const found: { readonly runner: string; readonly why: string; readonly file: GenFile }[] = []
const unconfirmed: GenFile[] = []
/** Every disagreement is counted; the first 200 are kept (shrunk where possible) and written out. */
let total = 0
type Found = (typeof found)[number]
const report = (d: Found, finish: (d: Found) => Found = (x) => x) => {
  total++
  if (found.length < 200) found.push(finish(d))
}
let [cases, judged, refCases] = [0, 0, 0]
for (let done = 0; done < count; done += batch) {
  const files = Array.from({ length: Math.min(batch, count - done) }, () => generateFile(r))
  writeBatch(dir, files)
  const results = runners.map((x) => runBatch(x, dir, files))
  const mine = results[runners.indexOf(primary)]!
  files.forEach((f, n) => {
    const k = key(n)
    const lines = mine.get(k)
    const verdict = lines?.[0]?.slice(6) ?? "crash"
    verdicts.set(verdict, (verdicts.get(verdict) ?? 0) + 1)
    if (lines === undefined) report({ runner: primary.name, why: `${primary.name} crashed (no output, alone too)`, file: f })
    cases += Math.max(0, (lines?.length ?? 1) - 1)
    runners.forEach((o, i) => {
      if (o === primary) return
      const theirs = results[i]!.get(k)
      if (o.name === "ref" && theirs !== undefined && !theirs[0]!.endsWith(" skip")) {
        judged++
        refCases += theirs.filter((l, j) => j > 0 && !l.endsWith(" skip")).length
      }
      const why = compare(o, lines, theirs)
      if (why === undefined) return
      if (why === "unconfirmed") return void unconfirmed.push(f)
      report({ runner: o.name, why, file: f }, (d) => ({ ...d, file: shrink(f, o, scratch, why.split(":")[0]!) }))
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
    if (two === false) report({ runner: "ref", why: `witness: the prototype's witness ${m![1]} has fewer than two readings`, file: f })
    return two === undefined
  })
}
const deeper = recheck(unconfirmed)
const stillUnconfirmed = byWitness(deeper)

console.log(`load verdicts (${primary.name}): ${[...verdicts].sort(([, a], [, b]) => b - a).map(([v, n]) => `${v} ${n}`).join(", ")}`)
console.log(`${cases} cases checked by ${primary.name}; the reference judged ${judged} files and ${refCases} cases`)
console.log(`${unconfirmed.length} rejections as rule-invalid the reference didn't find at first: ${unconfirmed.length - deeper.length} confirmed with longer texts, ${deeper.length - stillUnconfirmed.length} by the prototype's witness; ${stillUnconfirmed.length} unconfirmed (not counted, written out)`)
mkdirSync(out, { recursive: true })
stillUnconfirmed.slice(0, 20).forEach((f, n) => writeFileSync(join(out, `unconfirmed-${seed}-${n}.rules`), f.text))
console.log(total === 0 ? "no disagreements" : `${total} disagreements${total > found.length ? `, the first ${found.length} written out` : ""}`)
found.forEach((d, n) => {
  const name = join(out, `fail-${seed}-${n}`)
  mkdirSync(name, { recursive: true })
  writeBatch(name, [d.file])
  console.log(`\nDISAGREEMENT ${n} (${d.runner}): ${d.why}\n  ${name}/00000.rules\n${d.file.text.replace(/^/gm, "    ")}`)
})
process.exitCode = found.length > 0 ? 1 : 0
