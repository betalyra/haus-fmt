/**
 * The limits of spec §7, each case with limits of its own. The other modes
 * run with the default limits only, so a limit that is checked too late, not
 * at all, or counted wrong goes unseen there.
 *
 *   node fuzz/src/limits.ts [--runners lean,go,…] [--count N] [--seed S] [--big] [--out DIR] [--program NAME=PATH]
 *
 * First a complete list: every limit at 0, 1, 2, 3, around its default and
 * at the largest value, with inputs exactly at the limit and one beyond.
 * Then the short JSON texts of json-texts.ts with the default limits, for the
 * line and column of errors, which the other modes that read JSON leave out.
 * Then N random values, each with a limit at its size or one below. `--big`
 * runs only texts around 16 Mi characters, one at a time, under a limit of
 * time and memory. `--program` puts another build of a runner in its place,
 * such as one of older sources.
 *
 * A runner reads lines `DEPTH NUMBERLENGTH EXPONENT TEXTLENGTH KIND HEX`:
 *
 * | Kind | Does |
 * |---|---|
 * | `parse` | reads one haus value |
 * | `stream` | reads a stream, in pieces |
 * | `json-read` | reads self-describing JSON (§16.2) |
 * | `json-import` | imports JSON (§16.1) |
 * | `json-lines` | reads self-describing JSON Lines |
 * | `write` | reads one value with the default limits, and encodes it as an `Any` with the case's |
 *
 * and prints `ok` with the canonical forms, a comma between two; `err PLACE
 * CODE REASON`, PLACE being LINE:COLUMN for `parse` and `stream`, else a
 * path, and after it `:LINE:COLUMN` where the error has one; or `skip` when
 * its binding can't be given the limits, or takes text where the bytes are none.
 *
 * What is right is worked out here, from how each case was made; Lean, which
 * takes any limits, must agree. A supported depth (§7.3) is each binding's own.
 */
import { mkdirSync, writeFileSync } from "node:fs"
import { join } from "node:path"
import { parseArgs } from "node:util"
import { eachOutcome } from "./batch.ts"
import { claimFolder } from "./folder.ts"
import { Rng } from "./generate.ts"
import { bigCases, breaksOff, type Case, completeList, DEEPEST, deepestCases, DEFAULTS, jsonTextCases, type Kind, type Limits, line, randomCase, shortStreamCases, type Want } from "./limits-gen.ts"
import { runWatched, stopWatching, watchMemory } from "./measure.ts"
import { BLOOD, GO, JVM, OCAML, SWIFT, ZIG } from "./runners.ts"
import { attempted, runProgram, timeoutFor } from "./spawn.ts"

export type Outcome =
  | { readonly kind: "ok"; readonly text: string }
  | { readonly kind: "err"; readonly code: string; readonly path?: string | undefined; readonly at?: string | undefined; readonly reason: string }
  | { readonly kind: "skip" }
  | { readonly kind: "crash"; readonly reason: string }

export interface Runner {
  readonly name: string
  readonly command: readonly string[]
  /** The deepest nesting it supports, as it documents it (§7.3). */
  readonly deepest: number
}

const root = new URL("../..", import.meta.url).pathname
export const RUNNERS: readonly Runner[] = [
  { name: "lean", command: [join(root, "spec/lean/.lake/build/bin/haus-ref"), "--limits-batch"], deepest: DEEPEST.lean },
  { name: "rust", command: [join(root, "rust/target/release/examples/fuzz_runner"), "--limits"], deepest: DEEPEST.rust },
  { name: "typescript", command: [process.execPath, join(root, "fuzz/src/ts-runner.ts"), "--limits"], deepest: DEEPEST.typescript },
  { name: "python", command: [join(root, "python/.venv/bin/python"), join(root, "python/fuzz/runner.py"), "--limits"], deepest: DEEPEST.python },
  { name: "go", command: [GO, "--limits"], deepest: DEEPEST.go },
  { name: "zig", command: [ZIG, "--limits"], deepest: DEEPEST.zig },
  { name: "swift", command: [SWIFT, "--limits"], deepest: DEEPEST.swift },
  { name: "jvm", command: [JVM, "--limits"], deepest: DEEPEST.jvm },
  { name: "ocaml", command: [OCAML, "--limits"], deepest: DEEPEST.ocaml },
  { name: "roc", command: [join(root, "fuzz/.build/roc-runner"), "--limits"], deepest: DEEPEST.roc },
  { name: "blood", command: [BLOOD, "--limits"], deepest: DEEPEST.blood },
]

export const readOutcome = (l: string): Outcome => {
  if (l.startsWith("ok")) return { kind: "ok", text: l.slice(3) }
  if (l.startsWith("skip")) return { kind: "skip" }
  const m = /^err (?:(\$[^\s:]*)(?::(\d+:\d+))?|(\d+:\d+)) (-|[a-z][a-z0-9-]*) ?(.*)$/s.exec(l)
  return m ? { kind: "err", path: m[1], at: m[2] ?? m[3], code: m[4]!, reason: m[5]! } : { kind: "crash", reason: l.slice(0, 200) }
}

/** What the runner must give: limits it doesn't support are refused whatever the input is (§7.3). */
export const wantOf = (r: Pick<Runner, "deepest">, c: Case): Want | undefined => (c.limits.depth > r.deepest ? { code: "unsupported-depth" } : c.want)

/** The places that the spec leaves open: of a byte that isn't UTF-8 (§8), of limits, and in JSON and in a value built, of what is nested too deep (§16). */
const openPlace = (kind: Kind, code: string): boolean => code === "invalid-utf8" || code === "unsupported-depth" || (code === "nesting-too-deep" && kind !== "parse" && kind !== "stream")

/** Why `got` is wrong, or undefined: against what the case wants, and against `lean`, where it has the runner's limits. */
export const wrong = (r: Pick<Runner, "deepest">, c: Case, got: Outcome, lean: Outcome | undefined): string | undefined => {
  if (got.kind === "skip") return undefined
  if (got.kind === "crash") return got.reason
  const want = wantOf(r, c)
  const code = got.kind === "ok" ? "ok" : got.code
  const wantCode = want === undefined ? undefined : want === "ok" ? "ok" : want.code
  if (wantCode !== undefined && code !== wantCode) return `${code}, not ${wantCode}`
  if (got.kind === "err" && want !== undefined && want !== "ok" && want.at !== undefined && got.at !== undefined && got.at !== want.at && !openPlace(c.kind, code)) return `${code} at ${got.at}, not at ${want.at}`
  if (lean === undefined || c.limits.depth > r.deepest) return undefined
  if (lean.kind === "crash" || lean.kind === "skip") return undefined
  if (got.kind === "ok") return lean.kind === "ok" ? (got.text === lean.text ? undefined : `ok ${got.text.slice(0, 80)}, Lean: ok ${lean.text.slice(0, 80)}`) : `ok, Lean: ${lean.code}`
  if (lean.kind === "ok") return `${code}, Lean: ok`
  // A JSON number over a limit that also breaks off (`1234.`) has either code, at the same place (§8).
  const eitherCode = c.kind.startsWith("json-") && [code, lean.code].includes("json-syntax") && [code, lean.code].some((x) => x === "number-too-long" || x === "exponent-too-large") && got.at === lean.at && breaksOff(c, got.at)
  if (code !== lean.code && !eitherCode) return `${code}, Lean: ${lean.code}`
  // Lean's constructors have no place; an error in JSON text is at `$` or at its line's index.
  if (openPlace(c.kind, code) || c.kind === "write") return undefined
  if (c.kind === "parse" || c.kind === "stream") return got.at === lean.at ? undefined : `${code} at ${got.at}, Lean: at ${lean.at}`
  const samePath = got.path === lean.path || (got.at !== undefined && got.path === "$" && /^\$\[\d+\]$/.test(lean.path ?? ""))
  if (!samePath) return `${code} at ${got.path}, Lean: at ${lean.path}`
  // An error of the text has a line and column; one of the form (`haus-json-form`) has its path only.
  return got.at === lean.at || got.at === undefined ? undefined : `${code} at ${got.at}, Lean: at ${lean.at ?? "no line and column"}`
}

const run = (r: Runner, dir: string, cases: readonly Case[]): Outcome[] =>
  eachOutcome<Case, Outcome>(cases, (some) => {
    const file = join(dir, `${r.name}.txt`)
    writeFileSync(file, some.map((c) => line(c) + "\n").join(""))
    return attempted(runProgram(r.name, r.command[0]!, [...r.command.slice(1), file], timeoutFor(some.length, 120_000)), some.length, readOutcome)
  }, (why) => ({ kind: "crash", reason: `CRASH (${why})` }))

const shown = (c: Case): string => {
  const text = Buffer.from(c.bytes).toString("utf8")
  const l = (Object.keys(DEFAULTS) as (keyof Limits)[]).filter((k) => c.limits[k] !== DEFAULTS[k]).map((k) => `${k} ${c.limits[k]}`).join(", ")
  return `${c.kind} ${text.length > 160 ? `${JSON.stringify(text.slice(0, 160))}… (${c.bytes.length} bytes)` : JSON.stringify(text)} with ${l || "the default limits"}`
}

/** Runs the cases, and prints each kind of difference once, with its smallest case. Returns how many there are. */
function compare(what: string, runners: readonly Runner[], dir: string, cases: readonly Case[]): number {
  const began = Date.now()
  const outcomes = new Map(runners.map((r) => [r.name, run(r, dir, cases)]))
  const lean = outcomes.get("lean")
  const found = new Map<string, { readonly c: Case; readonly why: string; readonly n: number }>()
  const unplaced = new Map<string, number>()
  let skipped = 0
  for (const r of runners) {
    for (const [i, got] of outcomes.get(r.name)!.entries()) {
      const c = cases[i]!
      if (got.kind === "skip") skipped++
      const want = wantOf(r, c)
      if (r.name !== "lean" && got.kind === "err" && got.at === undefined && want !== undefined && want !== "ok" && want.at !== undefined && !openPlace(c.kind, got.code)) unplaced.set(r.name, (unplaced.get(r.name) ?? 0) + 1)
      const why = wrong(r, c, got, r.name === "lean" ? undefined : lean?.[i])
      if (why === undefined) continue
      const key = `${r.name} ${c.kind} ${why.replace(/\d+:\d+|"[^"]*"|\[\d+\]/g, "…")}`
      const before = found.get(key)
      found.set(key, { ...(before === undefined || c.bytes.length < before.c.bytes.length ? { c, why } : before), n: (before?.n ?? 0) + 1 })
    }
  }
  console.log(`${what}: ${cases.length} cases through ${runners.length} runners in ${((Date.now() - began) / 1000).toFixed(1)} s, ${skipped} skipped (limits or bytes a binding can't be given, or no JSON)`)
  for (const [name, n] of unplaced) console.log(`  note: ${name} gives no line and column for ${n} errors in JSON text (spec §16)`)
  for (const [key, f] of found) console.log(`WRONG ${key.split(" ")[0]}: ${f.why}\n  ${shown(f.c)}${f.n > 1 ? `\n  and ${f.n - 1} more like it` : ""}`)
  return found.size
}

// ── texts of 16 Mi characters ────────────────────────────────

const [BIG_SECONDS, BIG_MB] = [60, 4096]

/** Each big text alone, through each runner under a limit of time and memory. Without Lean, whose characters take 24 bytes each. */
async function big(runners: readonly Runner[], dir: string): Promise<number> {
  if (!(await watchMemory())) throw new Error("limits.ts --big: the memory of a program can't be read here, so nothing would stop a runner that takes too much")
  let failures = 0
  try {
    for (const [name, make] of bigCases()) {
      const c = make()
      const file = join(dir, "big.txt")
      writeFileSync(file, `${line(c)}\n`)
      const results: string[] = []
      for (const r of runners.filter((r) => r.name !== "lean")) {
        const p = await runWatched(r.command[0]!, [...r.command.slice(1), file], BIG_SECONDS * 1000, BIG_MB)
        const got: Outcome = p.killed ? { kind: "crash", reason: `killed: over the limit of ${p.killed === "time" ? `${BIG_SECONDS} s` : `${BIG_MB} MB`}` } : p.status === 0 && p.lines === 1 ? readOutcome(p.stdout.trimEnd()) : { kind: "crash", reason: `exit ${p.status} ${p.signal ?? ""} ${p.stderr.slice(0, 200)}` }
        const why = wrong(r, c, got, undefined)
        results.push(`${r.name} ${got.kind === "skip" ? "-" : `${(p.ms / 1000).toFixed(1)} s ${p.peakMb ?? "?"} MB`}`)
        if (why === undefined) continue
        failures++
        console.log(`WRONG ${r.name}: ${name}: ${why}`)
      }
      console.log(`${name}: ${results.join(", ")}`)
    }
  } finally {
    writeFileSync(join(dir, "big.txt"), "")
    stopWatching()
  }
  return failures
}

// ── run ──────────────────────────────────────────────────────

async function main(): Promise<number> {
  const { values: args } = parseArgs({
    options: {
      count: { type: "string", default: "1000" },
      seed: { type: "string", default: String(Date.now() % 1_000_000) },
      runners: { type: "string", default: RUNNERS.map((r) => r.name).filter((n) => n !== "blood").join(",") },
      out: { type: "string", default: "fuzz/.out/limits" },
      big: { type: "boolean", default: false },
      program: { type: "string", multiple: true, default: [] },
    },
  })
  const names = args.runners.split(",")
  const unknown = names.filter((n) => !RUNNERS.some((r) => r.name === n))
  if (unknown.length > 0) throw new Error(`unknown runner ${unknown.join(", ")} (${RUNNERS.map((r) => r.name).join(", ")})`)
  const programs = new Map(args.program.map((p) => [p.slice(0, p.indexOf("=")), p.slice(p.indexOf("=") + 1)]))
  const runners = RUNNERS.filter((r) => names.includes(r.name)).map((r) => (programs.has(r.name) ? { ...r, command: [programs.get(r.name)!, ...r.command.slice(1)] } : r))
  claimFolder(args.out)
  mkdirSync(args.out, { recursive: true })
  if (args.big) return big(runners, args.out)
  const rng = new Rng(Number(args.seed))
  const random = Array.from({ length: Number(args.count) }, () => randomCase(rng)).flat()
  const found =
    compare("the complete list", runners, args.out, completeList()) +
    compare("short texts as streams", runners, args.out, shortStreamCases()) +
    compare("short JSON texts", runners, args.out, jsonTextCases()) +
    // Lean's parser takes a call for each level: it isn't asked about the deepest.
    compare("the deepest values", runners.filter((r) => r.name !== "lean"), args.out, deepestCases()) +
    compare(`random, seed ${args.seed}`, runners, args.out, random)
  console.log(found === 0 ? "no differences" : `${found} kinds of differences`)
  return found
}

if (import.meta.main) process.exitCode = (await main()) === 0 ? 0 : 1
