/**
 * The rounds side by side (results/summary.md): per source and group, each
 * variant's µs per document, its time over JSON.parse's (same process) and
 * its gain over the baseline, in every round; "differ" marks a variant whose
 * gain differs by more than 10% between rounds.
 *
 *   node src/summary.ts 1 2
 */
import { readFileSync, writeFileSync } from "node:fs"
import { fileURLToPath } from "node:url"

interface Row { group: string; source: string; variant: string; docs: number; us_per_doc: number; ratio: number }
const dir = fileURLToPath(new URL("../results/", import.meta.url))
const rounds = process.argv.slice(2)
const data = rounds.map((r) => (JSON.parse(readFileSync(`${dir}round-${r}.json`, "utf8")) as { rows: Row[] }).rows)
const BASELINE: Record<string, string> = { generic: "base", typed: "package h.parse (closures)" }
const md: string[] = []
const sources = [...new Set(data[0]!.map((r) => r.source))]
for (const source of sources) {
  for (const group of ["generic", "typed"]) {
    const variants = [...new Set(data[0]!.filter((r) => r.source === source && r.group === group).map((r) => r.variant))]
    if (variants.length === 0) continue
    const get = (k: number, v: string) => data[k]!.find((r) => r.source === source && r.group === group && r.variant === v)!
    md.push(`### ${source}, ${group} (${get(0, variants[0]!).docs} documents)`, "")
    md.push(`| Variant | ${rounds.map((r) => `µs/doc (${r})`).join(" | ")} | ${rounds.map((r) => `× JSON.parse (${r})`).join(" | ")} | ${rounds.map((r) => `gain (${r})`).join(" | ")} | |`)
    md.push(`|---|${rounds.map(() => "---:").join("|")}|${rounds.map(() => "---:").join("|")}|${rounds.map(() => "---:").join("|")}|---|`)
    for (const v of variants) {
      const gains = rounds.map((_, k) => get(k, BASELINE[group]!).ratio / get(k, v).ratio)
      const differ = Math.max(...gains) / Math.min(...gains) > 1.1 ? "differ" : ""
      md.push(`| ${v} | ${rounds.map((_, k) => get(k, v).us_per_doc.toFixed(2)).join(" | ")} | ${rounds.map((_, k) => `${get(k, v).ratio.toFixed(2)}×`).join(" | ")} | ${gains.map((g) => `**${g.toFixed(2)}×**`).join(" | ")} | ${differ} |`)
    }
    md.push("")
  }
}
writeFileSync(`${dir}summary.md`, `${md.join("\n")}\n`)
console.log(md.join("\n"))
