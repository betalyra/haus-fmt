/**
 * Differential testing: the same generated inputs through every haus parser,
 * reporting where they disagree. See ../README.md.
 *
 *   node fuzz/src/main.ts [--count N] [--seed S] [--out DIR] [--canonical] [--runners lean,go,zig]
 *   node fuzz/src/main.ts --schema [--count N] [--seed S] [--runners …]   schema decoding (schema.ts)
 *   node fuzz/src/main.ts --all-errors [--count N] [--seed S] [--runners …]   data checking / every error (all-errors.ts)
 *   node fuzz/src/main.ts --json [--count N] [--seed S] [--modes …] [--runners …]   the JSON mappings (json.ts)
 *   node fuzz/src/main.ts --format [--count N] [--seed S]   the formatters and value writers (format.ts)
 *   node fuzz/src/main.ts --schema-check [--count N] [--seed S] [--runners …]   the schema-file checkers (schema-check.ts)
 *   node fuzz/src/main.ts --build [--count N] [--seed S] [--runners …]   values built in code (build.ts)
 *   node fuzz/src/main.ts --imports [--count N] [--seed S] [--runners …]   relative imports on real file trees (imports.ts)
 *   node fuzz/src/main.ts --strings [--count N] [--seed S] [--runners …]   the string APIs, lone surrogates (strings.ts)
 */
import { mkdirSync, readdirSync, readFileSync, writeFileSync } from "node:fs"
import { join } from "node:path"
import { parseArgs } from "node:util"
import { input, Rng } from "./generate.ts"
import { activeRunners, runAll, selectRunners, useCanonical, type Result } from "./runners.ts"
import { run as runFormat } from "./format.ts"
import { run as runJson } from "./json.ts"
import { run as runSchema } from "./schema.ts"
import { run as runAllErrors } from "./all-errors.ts"
import { run as runSchemaCheck } from "./schema-check.ts"
import { run as runBuild } from "./build.ts"
import { run as runImports } from "./imports.ts"
import { run as runStrings } from "./strings.ts"

const { values: args } = parseArgs({
  options: {
    count: { type: "string", default: "2000" },
    seed: { type: "string", default: String(Date.now() % 1_000_000) },
    out: { type: "string", default: "fuzz/.out" },
    // Compare the canonical forms (spec §12) instead of the parsed values.
    canonical: { type: "boolean", default: false },
    // Decode generated values with the schema suite's types instead (schema.ts).
    schema: { type: "boolean", default: false },
    // Check generated data for every error and hint instead (all-errors.ts).
    "all-errors": { type: "boolean", default: false },
    // The JSON mappings instead (json.ts).
    json: { type: "boolean", default: false },
    // The formatters (spec §11) and value writers instead (format.ts).
    format: { type: "boolean", default: false },
    // The schema-file checkers instead (schema-check.ts).
    "schema-check": { type: "boolean", default: false },
    // Values built in code (build.ts), relative imports (imports.ts), the string APIs (strings.ts) instead.
    build: { type: "boolean", default: false },
    imports: { type: "boolean", default: false },
    strings: { type: "boolean", default: false },
    modes: { type: "string" },
    runners: { type: "string" },
    batch: { type: "string" },
    // --build's time for shrinking (build.ts).
    "shrink-seconds": { type: "string" },
  },
})
if (args.canonical) useCanonical()
const otherMode = args.schema || args["all-errors"] || args.json || args.format || args["schema-check"] || args.build || args.imports || args.strings
if (args.runners && !otherMode) selectRunners(args.runners.split(","))
const runners = activeRunners()
const count = Number(args.count)
const seed = Number(args.seed)
const out = args.out!
const BATCH = 5000

/** What must agree: accepted with these values, or rejected. A crash (line -1) never agrees. */
const outcome = (r: Result) => (r.ok ? `ok ${r.json}` : r.line < 0 ? "crash" : "err")
/**
 * Error codes (spec §17) must agree too, among the runners that report them,
 * wherever they report an error at the same position (which error a parser
 * finds first is not fixed, §8; one at the same place is the same mistake).
 */
const codesByPosition = (rs: readonly Result[]) => {
  const byPosition = new Map<string, string[]>()
  for (const r of rs) {
    if (r.ok || r.code === undefined) continue
    const at = `${r.line}:${r.column}`
    byPosition.set(at, [...(byPosition.get(at) ?? []), r.code])
  }
  return [...byPosition.values()]
}
const codesDisagree = (rs: readonly Result[]) => codesByPosition(rs).some((codes) => new Set(codes).size > 1)
/** Whether two runners' codes were compared for this case. */
const codesCompared = (rs: readonly Result[]) => codesByPosition(rs).some((codes) => codes.length > 1)
const disagrees = (rs: readonly Result[]) => new Set(rs.map(outcome)).size > 1 || codesDisagree(rs)
/** Positions of the errors, where every parser reports one (line 0: no position, e.g. invalid UTF-8). */
const positionsDiffer = (rs: readonly Result[]) =>
  rs.every((r) => !r.ok && r.line > 0) && new Set(rs.map((r) => (r.ok ? "" : `${r.line}:${r.column}`))).size > 1

/**
 * The smallest input that still disagrees, found by removing ever smaller
 * slices (delta debugging). Each round runs every parser once on a batch of
 * candidates.
 */
function shrink(bytes: Uint8Array): Uint8Array {
  let best = bytes
  let size = Math.max(1, best.length >> 1)
  for (let round = 0; round < 400 && best.length > 1; round++) {
    const candidates: Uint8Array[] = []
    for (let at = 0; at < best.length; at += size) {
      candidates.push(Uint8Array.from([...best.subarray(0, at), ...best.subarray(at + size)]))
    }
    const results = runAll(join(out, "shrink"), candidates)
    const i = results.findIndex(disagrees)
    if (i >= 0) best = candidates[i]!
    else if (size > 1) size >>= 1
    else break
  }
  return best
}

const show = (bytes: Uint8Array) => JSON.stringify(Buffer.from(bytes).toString("utf8"))

function describe(bytes: Uint8Array): string {
  const rs = runAll(join(out, "shrink"), [bytes])[0]!
  return [
    `input: ${show(bytes)}`,
    ...rs.map((r, i) => `  ${runners[i]!.name.padEnd(10)} ${r.ok ? `ok ${r.json}` : `err ${r.line}:${r.column} ${r.code === undefined ? "" : `[${r.code}] `}${r.reason}`}`),
  ].join("\n")
}

// ── run ──────────────────────────────────────────────────────

if (args.schema) process.exitCode = await runSchema(process.argv.slice(2))
else if (args["all-errors"]) process.exitCode = await runAllErrors(process.argv.slice(2))
else if (args.json) process.exitCode = await runJson(process.argv.slice(2))
else if (args.format) process.exitCode = await runFormat(process.argv.slice(2))
else if (args["schema-check"]) process.exitCode = await runSchemaCheck(process.argv.slice(2))
else if (args.build) process.exitCode = await runBuild(process.argv.slice(2))
else if (args.imports) process.exitCode = await runImports(process.argv.slice(2))
else if (args.strings) process.exitCode = await runStrings(process.argv.slice(2))
else runParsers()

function runParsers() {
  const suite = join(new URL("../..", import.meta.url).pathname, "test-suite")
  const seeds = ["valid", "invalid"].flatMap((d) =>
    readdirSync(join(suite, d)).filter((f) => f.endsWith(".haus")).map((f) => new Uint8Array(readFileSync(join(suite, d, f)))))

  const rng = new Rng(seed)
  const failures: Uint8Array[] = []
  const seen = new Set<string>()
  let accepted = 0
  let positionMismatches = 0
  let compared = 0
  let shrunk = 0
  let unshrunk = 0
  const MAX_SHRUNK = 10
  const positionExamples: Uint8Array[] = []

  console.log(`seed ${seed}: ${count} cases through ${runners.map((r) => r.name).join(", ")}`)
  for (let done = 0; done < count; done += BATCH) {
    const cases = Array.from({ length: Math.min(BATCH, count - done) }, () => input(rng, seeds))
    const results = runAll(join(out, "cases"), cases)
    results.forEach((rs, i) => {
      if (rs[0]!.ok) accepted++
      if (codesCompared(rs)) compared++
      if (disagrees(rs)) {
        // Shrinking runs every parser many times: a few examples are enough,
        // the rest are counted (a binding wrong on a common input would
        // otherwise keep the run busy for hours).
        if (shrunk >= MAX_SHRUNK) return void unshrunk++
        shrunk++
        console.error(`disagreement on case ${done + i}; shrinking`)
        const small = shrink(cases[i]!)
        const key = show(small)
        if (!seen.has(key)) {
          seen.add(key)
          failures.push(small)
        }
      } else if (positionsDiffer(rs)) {
        positionMismatches++
        if (positionExamples.length < 5) positionExamples.push(cases[i]!)
      }
    })
  }

  console.log(`${accepted} accepted, ${count - accepted} rejected (by lean); error codes compared in ${compared}`)
  mkdirSync(join(out, "failures"), { recursive: true })
  if (failures.length === 0) console.log("no disagreements")
  if (unshrunk > 0) console.log(`${unshrunk} more disagreements, not shrunk (only the first ${MAX_SHRUNK} are)`)
  failures.forEach((f, i) => {
    const report = describe(f)
    writeFileSync(join(out, "failures", `${i}.haus`), f)
    writeFileSync(join(out, "failures", `${i}.txt`), report + "\n")
    console.log(`\nDISAGREEMENT ${i} (shrunk, saved to ${join(out, "failures", `${i}.haus`)}):\n${report}`)
  })
  console.log(`\n${positionMismatches} cases rejected by all, at different positions`)
  for (const p of positionExamples) console.log(describe(p))
  process.exitCode = failures.length ? 1 : 0
}
