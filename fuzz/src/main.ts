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
import { claimFolder } from "./folder.ts"
import { run as runFormat } from "./format.ts"
import { run as runJson } from "./json.ts"
import { run as runSchema } from "./schema.ts"
import { run as runAllErrors } from "./all-errors.ts"
import { run as runSchemaCheck } from "./schema-check.ts"
import { run as runBuild } from "./build.ts"
import { run as runImports } from "./imports.ts"
import { run as runStrings } from "./strings.ts"
import { mayShrink } from "./shrink-time.ts"
import { shortTexts } from "./short-texts.ts"

const { values: args } = parseArgs({
  options: {
    count: { type: "string", default: "2000" },
    seed: { type: "string", default: String(Date.now() % 1_000_000) },
    out: { type: "string", default: "fuzz/.out" },
    // Compare the canonical forms (spec §12) instead of the parsed values.
    canonical: { type: "boolean", default: false },
    // Only random cases, without the list of short-texts.ts.
    "no-list": { type: "boolean", default: false },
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

/**
 * What must agree: the values, or the error's code and its place (spec §8:
 * the same line and column everywhere; that of invalid UTF-8 is informative).
 */
const outcome = (r: Result) => (r.ok ? `ok ${r.json}` : r.code === "invalid-utf8" ? r.code : `${r.code} ${r.line}:${r.column}`)
const same = (rs: readonly Result[]) => new Set(rs.map(outcome)).size < 2
const [streams, texts] = [true, false].map((stream) => runners.flatMap((r, i) => (r.name.endsWith("-stream") === stream ? [i] : [])))
/**
 * A crash or a hang is a finding also when all runners have it. The stream
 * readers find what the parsers of whole texts find; only when a byte isn't
 * UTF-8 may they stop at an error of an earlier item (spec §6, "In order").
 */
function disagrees(rs: readonly Result[]): boolean {
  if (rs.some((r) => !r.ok && r.line < 0)) return true
  const [whole, streamed] = [texts!.map((i) => rs[i]!), streams!.map((i) => rs[i]!)]
  const [a, b] = [whole[0], streamed[0]]
  if (!same(whole) || !same(streamed)) return true
  return a !== undefined && b !== undefined && (outcome(a) === "invalid-utf8" ? b.ok : outcome(a) !== outcome(b))
}

/**
 * The smallest input that still disagrees, found by removing ever smaller
 * slices (delta debugging). Each round runs every parser once on a batch of
 * candidates.
 */
function shrink(bytes: Uint8Array): Uint8Array {
  let best = bytes
  let size = Math.max(1, best.length >> 1)
  for (let round = 0; round < 400 && best.length > 1 && mayShrink(); round++) {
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
else {
  claimFolder(out)
  runParsers()
}

function runParsers() {
  const suite = join(new URL("../..", import.meta.url).pathname, "test-suite")
  const seeds = ["valid", "invalid"].flatMap((d) =>
    readdirSync(join(suite, d)).filter((f) => f.endsWith(".haus")).map((f) => new Uint8Array(readFileSync(join(suite, d, f)))))

  const rng = new Rng(seed)
  const failures: Uint8Array[] = []
  const seen = new Set<string>()
  let accepted = 0
  let shrunk = 0
  let unshrunk = 0
  const MAX_SHRUNK = 10

  console.log(`seed ${seed}: ${count} cases through ${runners.map((r) => r.name).join(", ")}`)
  // First the complete list, then the random cases.
  const listed = args.canonical || args["no-list"] ? [] : shortTexts()
  const all = listed.length + count
  if (listed.length > 0) console.log(`first the complete list of ${listed.length} short texts`)
  for (let done = 0; done < all;) {
    const cases = done < listed.length ? listed.slice(done, done + BATCH) : Array.from({ length: Math.min(BATCH, all - done) }, () => input(rng, seeds))
    const results = runAll(join(out, "cases"), cases)
    results.forEach((rs, i) => {
      if (rs[0]!.ok) accepted++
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
      }
    })
    done += cases.length
  }

  console.log(`${accepted} accepted, ${all - accepted} rejected (by ${runners[0]!.name})`)
  mkdirSync(join(out, "failures"), { recursive: true })
  if (failures.length === 0) console.log("no disagreements")
  if (unshrunk > 0) console.log(`${unshrunk} more disagreements, not shrunk (only the first ${MAX_SHRUNK} are)`)
  failures.forEach((f, i) => {
    const report = describe(f)
    writeFileSync(join(out, "failures", `${i}.haus`), f)
    writeFileSync(join(out, "failures", `${i}.txt`), report + "\n")
    console.log(`\nDISAGREEMENT ${i} (shrunk, saved to ${join(out, "failures", `${i}.haus`)}):\n${report}`)
  })
  process.exitCode = failures.length ? 1 : 0
}
