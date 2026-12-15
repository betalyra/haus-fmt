/**
 * Correctness of every variant (results/check.json, and a summary on stdout):
 *
 * - generic: on every corpus document, each variant's value equals the
 *   package's `parse` (same values, records' fields in the same order;
 *   compare.ts); on the conformance suite (test-suite/valid, test-suite/invalid)
 *   and on mutated corpus documents (characters deleted, replaced or inserted at
 *   seeded random places), the same outcome: the same value, or the same error
 *   (class, code, message, offset, line, column).
 * - typed: on every corpus document, each T5 variant's result equals
 *   `h.parse`'s (compare.ts `sameTyped`), with no fallback to the generic path;
 *   on mutated documents, the same outcome as `h.parse` (value, or error with
 *   class, code, message, path, position).
 *
 *   node src/check.ts [mutationsPerSource]
 */
import { mkdirSync, readdirSync, readFileSync, writeFileSync } from "node:fs"
import { fileURLToPath } from "node:url"
import { compileSchemaFile, h, parse } from "../../../typescript/packages/haus/dist/index.js"
import { sameGeneric, sameTyped } from "./compare.ts"
import { readCorpus, REPO, SOURCES } from "./corpus.ts"
import { GENERIC_VARIANTS, makeGeneric } from "./generic.ts"
import { makeTyped, TYPED_VARIANTS } from "./typed.ts"

const MUTATIONS = Number(process.argv[2] ?? 300)

/** mulberry32: a seeded generator, so the mutations are the same every run. */
const random = (seed: number) => () => {
  seed = (seed + 0x6d2b79f5) | 0
  let t = seed
  t = Math.imul(t ^ (t >>> 15), t | 1)
  t ^= t + Math.imul(t ^ (t >>> 7), t | 61)
  return ((t ^ (t >>> 14)) >>> 0) / 4294967296
}
const NOISE = ['"', "{", "}", "[", "]", ",", ":", "0", "9", ".", "-", "a", "Z", " ", "\n", "\\", "e", "x", "(", ")", "‮", "/"]

/** Mutated copies of the documents: one character deleted, replaced or inserted. */
const mutate = (texts: readonly string[], n: number, seed: number): { doc: number; text: string }[] => {
  const rnd = random(seed)
  return Array.from({ length: n }, () => {
    const doc = Math.floor(rnd() * texts.length)
    const t = texts[doc]!
    const at = Math.floor(rnd() * t.length)
    const c = NOISE[Math.floor(rnd() * NOISE.length)]!
    const op = Math.floor(rnd() * 3)
    const text = op === 0 ? t.slice(0, at) + t.slice(at + 1) : op === 1 ? t.slice(0, at) + c + t.slice(at + 1) : t.slice(0, at) + c + t.slice(at)
    return { doc, text }
  })
}

type Outcome = { ok: true; value: unknown } | { ok: false; error: string }
const run = (f: () => unknown): Outcome => {
  try {
    return { ok: true, value: f() }
  } catch (e) {
    const x = e as Record<string, unknown>
    return { ok: false, error: [x.constructor === undefined ? "?" : (x.constructor as { name: string }).name, x.code, x.message, x.offset, x.line, x.column, JSON.stringify(x.path)].join(" | ") }
  }
}

const report: Record<string, unknown> = {}
const problems: string[] = []

// ── generic ──────────────────────────────────────────────────
const suiteFiles = (dir: string) => readdirSync(`${REPO}test-suite/${dir}`).filter((f) => f.endsWith(".haus")).map((f) => ({ name: `${dir}/${f}`, text: readFileSync(`${REPO}test-suite/${dir}/${f}`, "utf8") }))
const suite = [...suiteFiles("valid"), ...suiteFiles("invalid")]
const corpora = SOURCES.map(readCorpus)

for (const [name, cfg] of Object.entries(GENERIC_VARIANTS)) {
  const p = makeGeneric(cfg)
  const repr = cfg.values
  const counts = { documents: 0, documentDiffs: 0, suite: suite.length, suiteDiffs: 0, mutations: 0, mutationDiffs: 0, mutationsRejected: 0 }
  const same = (a: Outcome, b: Outcome): string | undefined => {
    if (a.ok !== b.ok) return `ok ${a.ok} vs ${b.ok}${a.ok ? "" : `: ${(a as { error: string }).error}`}${b.ok ? "" : `: ${(b as { error: string }).error}`}`
    if (!a.ok) return a.error === (b as { error: string }).error ? undefined : `${a.error} vs ${(b as { error: string }).error}`
    return sameGeneric(a.value, (b as { value: never }).value, "$", repr)
  }
  for (const c of corpora) {
    c.haus.forEach((t, k) => {
      counts.documents++
      const d = same(run(() => p(t)), run(() => parse(t)))
      if (d !== undefined && counts.documentDiffs++ < 5) problems.push(`generic ${name}: ${c.source} ${c.ids[k]}: ${d}`)
    })
    for (const m of mutate(c.haus, MUTATIONS, 7 + c.source.length)) {
      counts.mutations++
      const ref = run(() => parse(m.text))
      if (!ref.ok) counts.mutationsRejected++
      const d = same(run(() => p(m.text)), ref)
      if (d !== undefined && counts.mutationDiffs++ < 5) problems.push(`generic ${name}: mutated ${c.source} doc ${m.doc}: ${d}`)
    }
  }
  for (const f of suite) {
    const d = same(run(() => p(f.text)), run(() => parse(f.text)))
    if (d !== undefined && counts.suiteDiffs++ < 5) problems.push(`generic ${name}: ${f.name}: ${d}`)
  }
  report[`generic: ${name}`] = counts
  console.log(`generic ${name.padEnd(40)} ${JSON.stringify(counts)}`)
}

// ── typed ────────────────────────────────────────────────────
for (const c of corpora) {
  const schemas = compileSchemaFile(c.schemaText).schemas as Record<string, object>
  const schemaOf = c.roots.map((r) => schemas[r]!)
  const ref = c.haus.map((t, k) => h.parse(schemaOf[k] as never, t))
  const mutated = mutate(c.haus, MUTATIONS, 11 + c.source.length)
  const refMutated = mutated.map((m) => run(() => h.parse(schemaOf[m.doc] as never, m.text)))
  for (const [name, cfg] of Object.entries(TYPED_VARIANTS)) {
    const p = makeTyped(cfg)
    const counts = { documents: c.haus.length, documentDiffs: 0, fallbacksOnValid: 0, notGenerated: 0, mutations: mutated.length, mutationsRejected: refMutated.filter((o) => !o.ok).length, mutationDiffs: 0 }
    c.haus.forEach((t, k) => {
      const d = sameTyped(p.parse(schemaOf[k]!, t), ref[k])
      if (d !== undefined && counts.documentDiffs++ < 5) problems.push(`typed ${name}: ${c.source} ${c.ids[k]}: ${d}`)
    })
    counts.fallbacksOnValid = p.stats.fallbacks
    counts.notGenerated = p.notGenerated.size
    mutated.forEach((m, i) => {
      const a = run(() => p.parse(schemaOf[m.doc]!, m.text))
      const b = refMutated[i]!
      const d = a.ok !== b.ok ? `ok ${a.ok} vs ${b.ok}` : !a.ok ? (a.error === (b as { error: string }).error ? undefined : `${a.error} vs ${(b as { error: string }).error}`) : sameTyped(a.value, (b as { value: unknown }).value)
      if (d !== undefined && counts.mutationDiffs++ < 5) problems.push(`typed ${name}: mutated ${c.source} doc ${m.doc}: ${d}`)
    })
    report[`typed: ${c.source}: ${name}`] = counts
    console.log(`typed ${c.source.padEnd(12)} ${name.padEnd(34)} ${JSON.stringify(counts)}`)
  }
}

console.log(problems.length === 0 ? "no differences" : `${problems.length} differences (first few per variant):\n${problems.join("\n")}`)
const out = fileURLToPath(new URL("../results/", import.meta.url))
mkdirSync(out, { recursive: true })
writeFileSync(`${out}check.json`, `${JSON.stringify({ mutationsPerSource: MUTATIONS, report, problems }, null, 2)}\n`)
