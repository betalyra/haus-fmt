/**
 * Differential testing of `check` / `all-errors` mode (spec §14, "Every error"):
 * generated documents and streams are checked against the schema suite's types,
 * fuzz/schema, test-suite/stream/typed and test-suite/rules/schemas by every
 * binding that implements a data checker (TypeScript, Rust, Go, Zig, OCaml, Blood).
 *
 * Every runner must agree on:
 * - the multiset of `(kind, code, place)` for `error` and `hint` issues (no order,
 *   spec §14 `schema.check.all-errors-no-order`),
 * - `(code, line, column)` for `syntax` errors (except `invalid-utf8`, compared by
 *   code only, spec §8), and
 * - consistency between `all` and `first` modes on every runner (`first` has 0
 *   errors iff `all` has 0 errors, at most 1 error, and every issue `first` reports
 *   is contained in `all`'s multiset).
 *
 *   node fuzz/src/main.ts --all-errors [--count N] [--seed S] [--out DIR] [--runners typescript,rust,go,zig,ocaml,blood]
 */
import { mkdirSync, writeFileSync } from "node:fs"
import { join } from "node:path"
import { parseArgs } from "node:util"
import { canonical, checkText, parseAll, parseSchemaFile, type SchemaFile, type Value } from "../../typescript/packages/haus/dist/index.js"
import { allAgrees, allErrorsCases, decodeUtf8, firstConsistent, hostText, isError, multiset, toBytes, toIssue, type AllErrorsCase, type Issue, type Outcome } from "./all-errors-cases.ts"
import { claimFolder } from "./folder.ts"
import { Rng } from "./generate.ts"
import { schemaTexts } from "./schema-runners.ts"
import { eachOutcome } from "./batch.ts"
import { attempted, runProgram, timeoutFor } from "./spawn.ts"
import { STEP_BUDGET } from "./step-budget.ts"
import { mayShrink } from "./shrink-time.ts"
import { smaller } from "./smaller-values.ts"

const root = new URL("../..", import.meta.url).pathname
const SCHEMA_DIRS = [
  join(root, "test-suite/schema"),
  join(root, "fuzz/schema"),
  join(root, "test-suite/stream"),
  join(root, "test-suite/rules/schemas"),
]
const ALL_RUNNERS = ["typescript", "rust", "go", "zig", "ocaml", "blood"] as const


export interface AllErrorsRunner {
  readonly name: string
  run(file: string, cases: readonly AllErrorsCase[]): Outcome[]
}

export const caseLine = (c: AllErrorsCase): string =>
  `${c.suite} ${c.type} ${c.mode} ${Buffer.from(c.bytes).toString("hex")}`

// ── runners ──────────────────────────────────────────────────

export function parseOutcome(line: string): Outcome {
  if (!line.startsWith("ok ")) return { kind: "crash", reason: line.slice(0, 300) }
  try {
    const parsed = JSON.parse(line.slice(3))
    if (!Array.isArray(parsed)) return { kind: "crash", reason: `not a JSON array: ${line.slice(0, 200)}` }
    const issues: Issue[] = parsed.map((x: any) => ({
      kind: x.kind,
      code: String(x.code),
      place: String(x.place ?? ""),
      line: Number(x.line ?? 0),
      column: Number(x.column ?? 0),
    }))
    return { kind: "ok", issues }
  } catch (e) {
    return { kind: "crash", reason: `invalid JSON (${(e as Error).message}): ${line.slice(0, 200)}` }
  }
}

/** An outcome as it is judged: an issue `step-budget` is a crash. */
export const judged = (o: Outcome): Outcome =>
  o.kind === "ok" && o.issues.some((i) => i.code === STEP_BUDGET) ? { kind: "crash", reason: `CRASH: ${STEP_BUDGET}, a mistake in the binding` } : o

function external(name: string, program: string, args: readonly string[]): AllErrorsRunner {
  const runRange = (file: string, cases: readonly AllErrorsCase[]): Outcome[] =>
    eachOutcome<AllErrorsCase, Outcome>(cases, (some) => {
      const part = `${file}.${name}`
      writeFileSync(part, some.map((c) => caseLine(c) + "\n").join(""))
      return attempted(runProgram(name, program, [...args, part], timeoutFor(some.length)), some.length, parseOutcome)
    }, (why) => ({ kind: "crash", reason: `CRASH (${why})` }))
  return { name, run: runRange }
}

function typescriptRunner(files: ReadonlyMap<string, SchemaFile>): AllErrorsRunner {
  return {
    name: "typescript",
    run: (_file, cases) =>
      cases.map((c): Outcome => {
        const schema = files.get(c.suite)
        if (!schema) return { kind: "crash", reason: `CRASH: no schema ${c.suite}` }
        try {
          const report = checkText(schema, c.type, hostText(c.bytes), { first: c.mode === "first" })
          return { kind: "ok", issues: report.issues.map(toIssue) }
        } catch (e) {
          return { kind: "crash", reason: `CRASH: ${e instanceof Error ? `${e.name}: ${e.message}` : String(e)}`.slice(0, 300) }
        }
      }),
  }
}

function makeRunner(name: string, files: ReadonlyMap<string, SchemaFile>): AllErrorsRunner {
  switch (name) {
    case "typescript": return typescriptRunner(files)
    case "rust": return external("rust", join(root, "fuzz/schema-rust/target/release/check_runner"), ["--all-errors"])
    case "go": return external("go", join(root, "fuzz/.build/go-runner"), ["--all-errors"])
    case "zig": return external("zig", join(root, "zig/zig-out/bin/zig-runner"), ["--all-errors"])
    case "ocaml": return external("ocaml", join(root, "ocaml/_build/default/fuzz/runner.exe"), ["--all-errors"])
    case "blood": return external("blood", join(root, "fuzz/.build/blood-runner"), ["--all-errors"])
    default: throw new Error(`unknown runner ${name} (${ALL_RUNNERS.join(", ")})`)
  }
}

// ── comparing issues ─────────────────────────────────────────

// ── shrinking ────────────────────────────────────────────────

export function shrinkCase(
  c: AllErrorsCase,
  targetPattern: string,
  patterns: (cs: readonly AllErrorsCase[]) => string[],
): AllErrorsCase {
  const withBytes = (b: Uint8Array): AllErrorsCase => ({ ...c, bytes: b })
  const text = decodeUtf8(c.bytes)
  let value: Value | undefined
  if (text !== undefined) {
    try {
      const vs = parseAll(text)
      if (vs.length === 1) value = vs[0]
    } catch {}
  }
  if (value && patterns([withBytes(toBytes(canonical(value)))])[0] === targetPattern) {
    for (let round = 0; round < 150 && mayShrink(); round++) {
      const seen = new Set<string>()
      const candidates = [...smaller(value)]
        .map(canonical)
        .filter((t) => !seen.has(t) && seen.add(t))
        .sort((x, y) => x.length - y.length)
        .slice(0, 300)
      if (candidates.length === 0) break
      const ps = patterns(candidates.map((t) => withBytes(toBytes(t))))
      const idx = ps.findIndex((q) => q === targetPattern)
      if (idx < 0) break
      value = parseAll(candidates[idx]!)[0]!
    }
    return withBytes(toBytes(canonical(value)))
  }
  // Byte-level delta debugging (handles streams, syntax errors, invalid UTF-8).
  let best = c.bytes
  let size = Math.max(1, best.length >> 1)
  for (let round = 0; round < 300 && best.length > 1 && mayShrink(); round++) {
    const candidates: AllErrorsCase[] = []
    for (let at = 0; at < best.length; at += size) {
      candidates.push(withBytes(Uint8Array.from([...best.subarray(0, at), ...best.subarray(at + size)])))
    }
    const idx = patterns(candidates).findIndex((q) => q === targetPattern)
    if (idx >= 0) best = candidates[idx]!.bytes
    else if (size > 1) size >>= 1
    else break
  }
  return withBytes(best)
}

// ── main entry ───────────────────────────────────────────────

function formatOutcome(o: Outcome): string {
  if (o.kind === "crash") return `crash ${o.reason}`
  if (o.issues.length === 0) return "ok []"
  return `ok [${multiset(o.issues).join(", ")}]`
}

export async function run(argv: readonly string[]): Promise<number> {
  const { values: args } = parseArgs({
    args: [...argv],
    options: {
      count: { type: "string", default: "2000" },
      seed: { type: "string", default: String(Date.now() % 1_000_000) },
      out: { type: "string", default: "fuzz/.out/all-errors" },
      runners: { type: "string", default: ALL_RUNNERS.join(",") },
      batch: { type: "string", default: "1000" },
      "all-errors": { type: "boolean", default: false }, // from main.ts
    },
  })
  const count = Number(args.count)
  const seed = Number(args.seed)
  const out = args.out!
  const batchSize = Number(args.batch)
  claimFolder(out)

  // ── load schemas & build generators ────────────────────────
  const texts = schemaTexts(SCHEMA_DIRS)
  const files = new Map([...texts].map(([suite, text]) => [suite, parseSchemaFile(text)]))
  const { entries, pools, generate } = allErrorsCases(files)

  // ── runners ────────────────────────────────────────────────
  const wanted = args.runners!.split(",").filter((x) => x !== "")
  const runners = wanted.map((name) => makeRunner(name, files))

  const runBatch = (tag: string, cases: readonly AllErrorsCase[]): Outcome[][] => {
    const file = join(out, `${tag}.txt`)
    const byRunner = runners.map((r) => r.run(file, cases).map(judged))
    return cases.map((_, i) => byRunner.map((rs) => rs[i]!))
  }

  /** Pattern of disagreement across runners in `all` mode plus `first`-mode consistency per runner. */
  const evaluate = (allOutcomes: readonly Outcome[], firstOutcomes: readonly Outcome[]): { pattern: string; bad: boolean; notes: string[] } => {
    const ref = allOutcomes[0]!
    const parts: string[] = []
    const notes: string[] = []
    let bad = ref.kind === "crash"
    parts.push(ref.kind === "crash" ? "crash" : "ok")
    for (let i = 1; i < allOutcomes.length; i++) {
      const o = allOutcomes[i]!
      if (o.kind === "crash") {
        parts.push("crash")
        bad = true
      } else if (allAgrees(ref, o)) {
        parts.push("=")
      } else {
        parts.push("diff")
        bad = true
      }
    }
    for (let i = 0; i < runners.length; i++) {
      const err = firstConsistent(allOutcomes[i]!, firstOutcomes[i]!)
      if (err !== undefined) {
        parts.push(`${runners[i]!.name}:first`)
        notes.push(`${runners[i]!.name} first/all mismatch: ${err}`)
        bad = true
      }
    }
    return { pattern: parts.join(" "), bad, notes }
  }

  const evalCases = (cs: readonly AllErrorsCase[]): string[] => {
    const firstCs = cs.map((c): AllErrorsCase => ({ ...c, mode: "first" }))
    const allRs = runBatch("shrink-all", cs)
    const firstRs = runBatch("shrink-first", firstCs)
    return cs.map((_, i) => evaluate(allRs[i]!, firstRs[i]!).pattern)
  }

  // ── run ────────────────────────────────────────────────────
  const rng = new Rng(seed)
  console.log(
    `seed ${seed}: ${count} all-errors cases (${entries.length} types in ${files.size} schemas: ` +
      `${pools.streams.length} streams, ${pools.secrets.length} secret, ${pools.ruled.length} ruled/time, ${pools.deprecated.length} deprecated) ` +
      `through ${runners.map((r) => r.name).join(", ")}`,
  )

  const found = new Map<
    string,
    { case: AllErrorsCase; pattern: string; all: Outcome[]; first: Outcome[]; notes: string[]; hits: number }
  >()
  let validCases = 0
  let multiErrorCases = 0
  let hintCases = 0
  let syntaxCases = 0
  let secretErrorCases = 0
  let ruleErrorCases = 0
  let streamCases = 0

  for (let done = 0; done < count; done += batchSize) {
    const n = Math.min(batchSize, count - done)
    const cases = Array.from({ length: n }, () => generate(rng))
    const firstCases = cases.map((c): AllErrorsCase => ({ ...c, mode: "first" }))
    const allResults = runBatch("cases-all", cases)
    const firstResults = runBatch("cases-first", firstCases)

    for (let i = 0; i < n; i++) {
      const c = cases[i]!
      const allRs = allResults[i]!
      const firstRs = firstResults[i]!
      const ref = allRs[0]!
      if (ref.kind === "ok") {
        const errs = ref.issues.filter(isError)
        const hints = ref.issues.filter((x) => x.kind === "hint")
        if (errs.length === 0) validCases++
        if (errs.length >= 2) multiErrorCases++
        if (hints.length > 0) hintCases++
        if (ref.issues.some((x) => x.kind === "syntax")) syntaxCases++
        if (ref.issues.some((x) => x.code === "invalid-secret")) secretErrorCases++
        if (ref.issues.some((x) => x.code === "rule-rejected" || x.code === "invalid-time")) ruleErrorCases++
      }
      if (pools.streams.some((s) => s.suite === c.suite && s.type === c.type)) streamCases++

      const ev = evaluate(allRs, firstRs)
      if (!ev.bad) continue
      const groupKey = `${c.suite}.${c.type} ${ev.pattern}`
      const seen = found.get(groupKey)
      if (seen) {
        seen.hits++
        continue
      }
      console.error(`disagreement on ${c.suite}.${c.type} (${ev.pattern}); shrinking`)
      const small = shrinkCase(c, ev.pattern, evalCases)
      const smallAll = runBatch("shrink-all", [small])[0]!
      const smallFirst = runBatch("shrink-first", [{ ...small, mode: "first" }])[0]!
      const smallEv = evaluate(smallAll, smallFirst)
      found.set(groupKey, {
        case: small,
        pattern: smallEv.pattern,
        all: smallAll,
        first: smallFirst,
        notes: smallEv.notes,
        hits: 1,
      })
    }
    process.stdout.write(`  ${Math.min(done + n, count)} cases, ${found.size} disagreements\n`)
  }

  console.log(
    `${validCases} valid, ${count - validCases} failing (${multiErrorCases} multi-error, ${hintCases} with hints, ` +
      `${syntaxCases} syntax, ${secretErrorCases} invalid-secret, ${ruleErrorCases} rule/time, ${streamCases} stream)`,
  )
  const failDir = join(out, "failures")
  mkdirSync(failDir, { recursive: true })
  if (found.size === 0) {
    console.log("no disagreements")
    return 0
  }

  let idx = 0
  for (const [key, f] of found) {
    const textShown = decodeUtf8(f.case.bytes)
    const lines = [
      `DISAGREEMENT ${idx} ${key} (${f.hits} cases; shrunk)`,
      `  case: ${f.case.suite} ${f.case.type} ${textShown !== undefined ? JSON.stringify(textShown) : `hex:${Buffer.from(f.case.bytes).toString("hex")}`}`,
      `  line: ${caseLine(f.case)}`,
      ...f.notes.map((n) => `  note: ${n}`),
      "  -- all mode --",
      ...f.all.map((o, i) => `  ${runners[i]!.name.padEnd(11)} ${formatOutcome(o)}`),
      "  -- first mode --",
      ...f.first.map((o, i) => `  ${runners[i]!.name.padEnd(11)} ${formatOutcome(o)}`),
    ]
    const report = lines.join("\n")
    writeFileSync(join(failDir, `${idx}.haus`), f.case.bytes)
    writeFileSync(join(failDir, `${idx}.txt`), report + "\n")
    console.log(`\n${report}`)
    idx++
  }
  return 1
}

if (import.meta.url === `file://${process.argv[1]}`) process.exitCode = await run(process.argv.slice(2))
