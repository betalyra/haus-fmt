/**
 * Every variant on every source, each in its own process (bench.ts), one round:
 *
 *   node src/run.ts <round> [timeMs] [warmupMs] [--sources a,b] [--group generic|typed]
 *
 * Writes results/round-<round>.json (every row) and results/round-<round>.md
 * (a table per source and group). "vs JSON.parse" is the variant's time over
 * JSON.parse's in the same process; "gain" is the baseline's ratio over the
 * variant's (above 1: faster than the baseline): the baseline is the copied
 * parser with every switch off (generic) or the package's h.parse (typed).
 */
import { spawnSync } from "node:child_process"
import { existsSync, mkdirSync, readFileSync, writeFileSync } from "node:fs"
import { fileURLToPath } from "node:url"
import { SOURCES } from "./corpus.ts"
import { GENERIC_VARIANTS } from "./generic.ts"
import { TYPED_VARIANTS } from "./typed.ts"

const args = process.argv.slice(2)
const flag = (name: string) => {
  const i = args.indexOf(name)
  return i < 0 ? undefined : args.splice(i, 2)[1]
}
const sources = flag("--sources")?.split(",") ?? [...SOURCES]
const only = flag("--group")
/** Only this variant, its rows added to the round's existing results (a variant added after a round ran). */
const add = flag("--add")
const [round = "1", time = "1500", warmup = "500"] = args

export const GROUPS = {
  generic: { baseline: "base", variants: ["package parse", ...Object.keys(GENERIC_VARIANTS)] },
  typed: {
    baseline: "package h.parse (closures)",
    variants: ["JSON.parse + Ajv", "JSON.parse + Zod", "package generic path (two passes)", "package h.parse (closures)", "package generated (h.optimize)", ...Object.keys(TYPED_VARIANTS)],
  },
} as const

interface Row { group: string; source: string; variant: string; docs: number; ms: number; rme: number; us_per_doc: number; json_ms: number; ratio: number }

const here = fileURLToPath(new URL(".", import.meta.url))
const rows: Row[] = []
for (const source of sources) {
  for (const [group, g] of Object.entries(GROUPS)) {
    if (only !== undefined && only !== group) continue
    for (const variant of add === undefined ? g.variants : g.variants.filter((v) => v === add)) {
      const p = spawnSync(process.execPath, ["--expose-gc", `${here}bench.ts`, group, source, variant, time, warmup], { encoding: "utf8", maxBuffer: 1 << 24 })
      if (p.status !== 0) throw new Error(`${group} ${source} ${variant}: ${p.stderr}`)
      const row = JSON.parse(p.stdout.trim().split("\n").pop()!) as Row
      rows.push(row)
      console.log(`${source.padEnd(12)} ${group.padEnd(8)} ${variant.padEnd(40)} ${row.us_per_doc.toFixed(2).padStart(8)} µs/doc  ×${row.ratio.toFixed(2)} JSON.parse  ±${row.rme.toFixed(1)}%`)
    }
  }
}

const out = fileURLToPath(new URL("../results/", import.meta.url))
mkdirSync(out, { recursive: true })
if (add !== undefined && existsSync(`${out}round-${round}.json`)) {
  const before = (JSON.parse(readFileSync(`${out}round-${round}.json`, "utf8")) as { rows: Row[] }).rows.filter((r) => r.variant !== add)
  const all = [...before, ...rows]
  const order = (r: Row) => [sources.indexOf(r.source), Object.keys(GROUPS).indexOf(r.group), (GROUPS[r.group as keyof typeof GROUPS].variants as readonly string[]).indexOf(r.variant)]
  all.sort((a, b) => { const x = order(a), y = order(b); return x[0]! - y[0]! || x[1]! - y[1]! || x[2]! - y[2]! })
  rows.splice(0, rows.length, ...all)
}
writeFileSync(`${out}round-${round}.json`, `${JSON.stringify({ node: process.version, time_ms: Number(time), warmup_ms: Number(warmup), rows }, null, 2)}\n`)

const md: string[] = [`# Round ${round} (${process.version}, ${time} ms per task, ${warmup} ms warm-up)`, ""]
for (const source of sources) {
  for (const [group, g] of Object.entries(GROUPS)) {
    const rs = rows.filter((r) => r.source === source && r.group === group)
    if (rs.length === 0) continue
    const base = rs.find((r) => r.variant === g.baseline)!
    md.push(`## ${source}, ${group} (${rs[0]!.docs} documents)`, "", "| Variant | µs/doc | vs JSON.parse | gain vs baseline |", "|---|---:|---:|---:|")
    for (const r of rs) md.push(`| ${r.variant} | ${r.us_per_doc.toFixed(2)} | ${r.ratio.toFixed(2)}× | ${(base.ratio / r.ratio).toFixed(2)}× |`)
    md.push("")
  }
}
writeFileSync(`${out}round-${round}.md`, md.join("\n"))
