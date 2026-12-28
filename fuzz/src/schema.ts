/**
 * Differential testing of schema decoding (spec §15): generated values are
 * decoded with every type of the schema suite (test-suite/schema, plus
 * fuzz/schema) and encoded again, by the Lean reference decoder and by each
 * binding. Accepting or rejecting, and the canonical form of what is encoded,
 * must agree. See ../README.md.
 *
 *   node fuzz/src/schema.ts [--count N] [--seed S] [--out DIR] [--runners lean,typescript,…]
 *   node fuzz/src/main.ts --schema …   (the same)
 */
import { spawnSync } from "node:child_process"
import { writeFileSync } from "node:fs"
import { join } from "node:path"
import { parseArgs } from "node:util"
import { canonical, checkText, parseAll, parseSchemaFile, type Value } from "../../typescript/packages/haus/dist/index.js"
import { claimFolder } from "./folder.ts"
import { Rng } from "./generate.ts"
import { schemaCase, type Entry } from "./schema-cases.ts"
import { Generator, type Env, type Type } from "./schema-gen.ts"
import { disguise, mentionsSecret, secretParts } from "./secrets.ts"
import { smaller } from "./smaller-values.ts"
import { codecStats } from "./codec.ts"
import { noStepBudget } from "./step-budget.ts"
import {
  blood, caseLine, codecRunner, effectRunner, go, jvm, lean, ocaml, python, roc, rust, rustCheck, schemaTexts, swift, typescriptRunner, unfuzzed, zig, type Outcome, type SchemaCase, type SchemaRunner,
} from "./schema-runners.ts"
import { mayShrink, noteFinding } from "./shrink-time.ts"

const root = new URL("../..", import.meta.url).pathname
const SCHEMA_DIRS = [join(root, "test-suite/schema"), join(root, "fuzz/schema")]
const ALL_RUNNERS = ["lean", "typescript", "typescript-codec", "effect", "rust", "rust-check", "roc", "python", "go", "swift", "jvm", "zig", "ocaml", "blood"]

export async function run(argv: readonly string[]): Promise<number> {
  const { values: args } = parseArgs({
    args: [...argv],
    options: {
      count: { type: "string", default: "5000" },
      seed: { type: "string", default: String(Date.now() % 1_000_000) },
      out: { type: "string", default: "fuzz/.out/schema" },
      runners: { type: "string", default: ALL_RUNNERS.join(",") },
      batch: { type: "string", default: "4000" },
      schema: { type: "boolean", default: false }, // from main.ts
    },
  })
  const count = Number(args.count)
  const seed = Number(args.seed)
  const out = args.out!
  claimFolder(out)

  // ── the types ──────────────────────────────────────────────
  // Resolved by spec/lean/scripts/schema-types.ts, for Lean and for the generator.
  const suites = SCHEMA_DIRS.flatMap((dir) => {
    const p = spawnSync(process.execPath, [join(root, "spec/lean/scripts/schema-types.ts"), dir], { encoding: "utf8", maxBuffer: 1 << 28 })
    if (p.status !== 0) throw new Error(`schema-types.ts ${dir}: ${p.stderr}`)
    return (JSON.parse(p.stdout).suites as { name: string; defs?: [string, Type][]; error?: string }[]).filter((s) => !unfuzzed(s.name))
  })
  const typesFile = join(out, "types.json")
  writeFileSync(typesFile, JSON.stringify({ suites }))
  const envs = new Map<string, Env>()
  const entries: Entry[] = []
  for (const s of suites) {
    if (s.error !== undefined) throw new Error(`${s.name}: the schema file is rejected: ${s.error}`)
    envs.set(s.name, new Map(s.defs))
    // The types a case can name: the non-generic definitions.
    for (const [name] of s.defs!) if (/^[A-Z][A-Za-z0-9_]*$/.test(name)) entries.push({ suite: s.name, type: name })
  }
  const generators = new Map([...envs].map(([s, env]) => [s, new Generator(env)]))

  // ── the runners ────────────────────────────────────────────
  const wanted = args.runners!.split(",")
  if (wanted[0] !== "lean") throw new Error("--runners must start with lean, the reference")
  const texts = schemaTexts(SCHEMA_DIRS)
  const runners: SchemaRunner[] = []
  for (const name of wanted) {
    if (name === "lean") runners.push(lean(typesFile))
    else if (name === "typescript") runners.push(typescriptRunner(texts))
    else if (name === "typescript-codec") runners.push(await codecRunner(texts, SCHEMA_DIRS, out))
    else if (name === "effect") runners.push(await effectRunner(texts))
    else if (name === "rust") runners.push(rust())
    else if (name === "rust-check") runners.push(rustCheck())
    else if (name === "roc") runners.push(roc())
    else if (name === "python") runners.push(python())
    else if (name === "go") runners.push(go())
    else if (name === "swift") runners.push(swift())
    else if (name === "jvm") runners.push(jvm())
    else if (name === "zig") runners.push(zig())
    else if (name === "ocaml") runners.push(ocaml())
    else if (name === "blood") runners.push(blood())
    else throw new Error(`unknown runner ${name} (${ALL_RUNNERS.join(", ")})`)
  }

  const runAll = (cases: readonly SchemaCase[]): Outcome[][] => {
    const file = join(out, "cases.txt")
    const byRunner = runners.map((r) => r.run(file, cases).map(noStepBudget))
    return cases.map((_, i) => byRunner.map((rs) => rs[i]!))
  }

  // ── comparing ──────────────────────────────────────────────
  const files = new Map([...texts].map(([name, text]) => [name, parseSchemaFile(text)]))
  /**
   * Whether a case has a mistake with this code at this place. A decoder may report any of several (spec §15), but
   * one that is there: every error of the case, as TypeScript's check finds them (all-errors.ts compares those).
   */
  const isMistake = (c: SchemaCase, code: string, place: string): boolean => {
    const { issues, stopped } = checkText(files.get(c.suite)!, c.type, c.text)
    // An error of the text has no path, and the decoders say `$`. A long key is cut in an issue's path.
    return stopped === true || issues.some((i) => i.severity !== "hint" && i.code === code && ((i.path ?? "$") === place || i.path?.includes("…")))
  }
  /** Per runner after lean: "=" if it agrees with lean, else its outcome's kind. The first is lean's kind. */
  const pattern = (c: SchemaCase, rs: readonly Outcome[]): string => {
    const ref = rs[0]!
    return rs.map((o, i) => (i === 0 ? ref.kind : agrees(ref, o, (code, place) => isMistake(c, code, place)) ? "=" : o.kind)).join(" ")
  }
  const disagrees = (p: string) => p.startsWith("crash") || p.split(" ").slice(1).some((x) => x !== "=")

  /** The smallest case with the same pattern of disagreement (see shrink). */
  const shrink = (c: SchemaCase, p: string) => shrinkCase(c, p, (cs) => runAll(cs).map((rs, i) => pattern(cs[i]!, rs)))

  // ── run ────────────────────────────────────────────────────
  const rng = new Rng(seed)
  const batch = Number(args.batch)
  console.log(`seed ${seed}: ${count} schema cases (${entries.length} types in ${envs.size} schema files) through ${runners.map((r) => r.name).join(", ")}`)
  const perType = new Map(entries.map((e) => [`${e.suite}.${e.type}`, { total: 0, ok: 0 }]))
  const found = new Map<string, { case: SchemaCase; pattern: string; outcomes: Outcome[]; hits: number }>()
  const leaks = new Map<string, { case: SchemaCase; reason: string; leaked: string }>()
  /** Per runner, the parts of secrets found to come from its own messages ("the value is not shown"). */
  const templateWords = new Map<string, Set<string>>()
  let accepted = 0
  /** Errors whose codes (spec §17) were compared: lean's and another runner's, at the same place. */
  let codesCompared = 0
  for (let done = 0; done < count; done += batch) {
    const cases = Array.from({ length: Math.min(batch, count - done) }, () => schemaCase(rng, entries, generators))
    const results = runAll(cases)
    results.forEach((rs, i) => {
      const c = cases[i]!
      const stat = perType.get(`${c.suite}.${c.type}`)!
      stat.total++
      if (rs[0]!.kind === "ok") (stat.ok++, accepted++)
      const ref = rs[0]!
      if (ref.kind === "err" && ref.code !== undefined && rs.slice(1).some((o) => o.kind === "err" && o.code !== undefined && o.place === ref.place)) codesCompared++
      // An error inside a Secret must not show the value (spec §15).
      rs.forEach((o, k) => {
        if (o.kind !== "err" || !mentionsSecret(envs.get(c.suite)!, { ref: c.type })) return
        const key = `${runners[k]!.name} ${c.suite}.${c.type}`
        if (leaks.has(key)) return
        const runner = runners[k]!
        const rerun = (text: string) => runner.run(join(out, "secret.txt"), [{ ...c, text }])[0]!
        const words = templateWords.get(runner.name) ?? new Set<string>()
        templateWords.set(runner.name, words)
        const leaked = shownSecret(c.text, o.reason, secretParts(envs.get(c.suite)!, c.type, c.text), rerun, words)
        if (leaked !== undefined) leaks.set(key, { case: c, reason: o.reason, leaked })
      })
      const p = pattern(c, rs)
      if (!disagrees(p)) return
      // One shrunk example per type and pattern, counting the others.
      const groupKey = `${c.suite}.${c.type} ${p}`
      const seen = found.get(groupKey)
      if (seen) return void seen.hits++
      noteFinding(groupKey)
      const small = shrink(c, p)
      found.set(groupKey, { case: small, pattern: p, outcomes: runAll([small])[0]!, hits: 1 })
    })
    process.stdout.write(`  ${Math.min(done + batch, count)} cases, ${found.size} disagreements\n`)
  }

  console.log(`${accepted} accepted, ${count - accepted} rejected (by lean); ${codesCompared} error codes compared (at the same place)`)
  if (wanted.includes("typescript-codec")) {
    const s = codecStats
    console.log(`typescript-codec: ${s.decodes} decodes and ${s.encodes} encodes, each compared on 3 compiled paths with the generic path (${s.compiledDecodes} and ${s.compiledEncodes} accepted on a compiled path; ${s.builtAhead} decodes with codecs built ahead)`)
  }
  for (const [k, s] of perType) console.log(`  ${k.padEnd(22)} ${String(s.ok).padStart(6)} accepted of ${s.total}`)
  if (found.size === 0) console.log("no disagreements")
  const report: string[] = []
  for (const [key, f] of found) {
    const lines = [
      `DISAGREEMENT ${key} (${f.hits} cases; shrunk)`,
      `  case: ${f.case.suite} ${f.case.type} ${JSON.stringify(f.case.text)}`,
      `  line: ${caseLine(f.case)}`,
      ...f.outcomes.map((o, i) => `  ${runners[i]!.name.padEnd(10)} ${o.kind === "ok" ? `ok ${o.text}` : `${o.kind} ${o.reason}`}`),
    ]
    report.push(lines.join("\n"))
    console.log("\n" + lines.join("\n"))
  }
  for (const [key, l] of leaks) {
    const lines = [
      `SECRET SHOWN IN AN ERROR: ${key}`,
      `  case: ${l.case.suite} ${l.case.type} ${JSON.stringify(l.case.text)}`,
      `  shows ${JSON.stringify(l.leaked)}: ${l.reason.slice(0, 300)}`,
    ]
    report.push(lines.join("\n"))
    console.log("\n" + lines.join("\n"))
  }
  writeFileSync(join(out, "failures.txt"), report.join("\n\n") + "\n")
  return found.size || leaks.size ? 1 : 0
}

// ── comparing with lean ──────────────────────────────────────

/**
 * Whether a runner's outcome agrees with lean's: the same kind, for ok the
 * same canonical form, and for errors the same code (spec §17) where the
 * place is the same, else another mistake that the case has: which error
 * comes first is not fixed (§15). A runner that leaves the schema file out agrees.
 */
function agrees(ref: Outcome, o: Outcome, isMistake: (code: string, place: string) => boolean): boolean {
  if (o.kind === "skip") return true
  if (ref.kind === "crash" || o.kind !== ref.kind) return false
  if (o.kind === "err" && ref.kind === "err") {
    if (o.code === undefined || ref.code === undefined) return true
    return o.place === ref.place ? o.code === ref.code : isMistake(o.code, o.place ?? "$")
  }
  return o.kind === "ok" && ref.kind === "ok" && o.text === ref.text
}

// ── secrets ──────────────────────────────────────────────────

/**
 * The first part of a secret that an error message shows, or undefined.
 * A part the message contains is confirmed by running the case again with
 * that part disguised (letters and digits shifted, same length): if the new
 * message still contains it, it comes from the binding's message template
 * (a key `value` against "the value is not shown"), not from the data, and
 * is remembered in `template` for this runner. A part that can't be
 * disguised (written with escapes) or whose new outcome isn't an error
 * counts as shown.
 */
export function shownSecret(
  text: string, reason: string, parts: readonly string[], rerun: (text: string) => Outcome, template: Set<string>,
): string | undefined {
  for (const part of parts) {
    if (!reason.includes(part) || template.has(part)) continue
    if (!text.includes(part)) return part
    const again = rerun(text.split(part).join(disguise(part)))
    if (again.kind === "err" && again.reason.includes(part)) {
      template.add(part)
      continue
    }
    return part
  }
  return undefined
}

// ── shrinking ────────────────────────────────────────────────

/**
 * A smaller case with the same pattern of disagreement. First the canonical
 * form of the value, then smaller values: elements, fields and arguments
 * removed, a node replaced by one of its children, strings cut. If the
 * canonical form doesn't disagree (the spelling matters), slices of the text
 * are removed instead.
 */
export function shrinkCase(c: SchemaCase, p: string, patterns: (cs: readonly SchemaCase[]) => string[]): SchemaCase {
  const withText = (text: string) => ({ suite: c.suite, type: c.type, text })
  let value: Value | undefined
  try {
    const vs = parseAll(c.text)
    if (vs.length === 1) value = vs[0]
  } catch {}
  if (value && patterns([withText(canonical(value))])[0] === p) {
    for (let round = 0; round < 200 && mayShrink(); round++) {
      const seen = new Set<string>()
      const candidates = [...smaller(value)].map(canonical).filter((t) => !seen.has(t) && seen.add(t)).sort((x, y) => x.length - y.length).slice(0, 400)
      if (candidates.length === 0) break
      const ps = patterns(candidates.map(withText))
      const i = ps.findIndex((q) => q === p)
      if (i < 0) break
      value = parseAll(candidates[i]!)[0]!
    }
    return withText(canonical(value))
  }
  let best = [...c.text]
  let size = Math.max(1, best.length >> 1)
  for (let round = 0; round < 400 && best.length > 1 && mayShrink(); round++) {
    const candidates: SchemaCase[] = []
    for (let at = 0; at < best.length; at += size) candidates.push(withText([...best.slice(0, at), ...best.slice(at + size)].join("")))
    const i = patterns(candidates).findIndex((q) => q === p)
    if (i >= 0) best = [...candidates[i]!.text]
    else if (size > 1) size >>= 1
    else break
  }
  return withText(best.join(""))
}

if (import.meta.url === `file://${process.argv[1]}`) process.exitCode = await run(process.argv.slice(2))
