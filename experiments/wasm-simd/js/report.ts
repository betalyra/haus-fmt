/**
 * The summary tables of the README from results/<source>.json (js/speed.ts):
 * µs per document for each task, JSON and TypeScript beside each module.
 *
 *   node js/report.ts
 *   HAUS_BENCH_TAG=round2 node js/report.ts     the round of results/<source>.round2.json
 */
import { readFileSync } from "node:fs"
import { join } from "node:path"
import { SOURCES } from "./corpus.ts"
import { VARIANTS } from "./tasks.ts"

interface Row {
  readonly group: string
  readonly impl: string
  readonly variant: string
  readonly docs: number
  readonly mean_ms: number
}

/** One line of the summary: its label, the JSON task, the TypeScript task and the WebAssembly task (by impl). */
const LINES: readonly (readonly [label: string, group: string, json: string | undefined, ts: string | undefined, wasm: string])[] = [
  ["(a) parse → TS Values", "a parse", "JSON.parse", "TS parse", "parse → TS Values"],
  ["(a) the same, from bytes", "a parse", undefined, "TS parse, from bytes (TextDecoder + parse)", "parse → TS Values, from bytes"],
  ["(a) of which: tape only, no JS values", "a parse", undefined, undefined, "tape only (no JS values)"],
  ["(a) rust/haus parse_one, no JS values", "a parse", undefined, undefined, "rust/haus parse_one (Value tree inside, no JS values)"],
  ["(a) floor: plain JS objects from the tape", "a parse", undefined, undefined, "plain JS objects from the tape (floor, not a haus mapping)"],
  ["(b) check (valid? which error)", "b check", undefined, undefined, "check (tape)"],
  ["(b) check, from bytes", "b check", undefined, undefined, "check (tape), from bytes"],
  ["(b) canonical form, text out", "b canonical", undefined, "TS canonical(parse)", "canonical (rust/haus), text out"],
  ["(b) canonical form, left in memory", "b canonical", undefined, "TS canonical(parse)", "canonical (rust/haus), left inside"],
  ["(b) hash (sync node:crypto in TS)", "b hash", undefined, "TS canonical(parse) + node:crypto sha256 (sync)", "hash (rust/haus + sha2)"],
  ["(b) hash (TS's own `hash`, Web Crypto)", "b hash", undefined, "TS hash(parse) (Web Crypto, async)", "hash (rust/haus + sha2)"],
  ["(b) haus → self-describing JSON", "b haus→JSON", undefined, "TS toHausJson(parse)", "toHausJson (rust/haus)"],
  ["(c) 4 fields of a document", "c few fields", "JSON.parse + read", "TS parse + read", "tape + lookup"],
  ["(d) geometry → Float64Array", "d geometry → Float64Array", "JSON.parse + walk", "TS parse + walk (Number(text))", "tape + floats"],
  ["(d) the same, TS typed (h.parse)", "d geometry → Float64Array", "JSON.parse + walk", "TS h.parse(schema) + walk", "tape + floats"],
  ["(d) the corpus as one stream → one Float64Array", "d stream → one Float64Array", "JSON.parse + walk", "TS parseAll + walk (Number(text))", "tape + floats"],
  ["(d) the same, TS typed (parseAll + h.decode)", "d stream → one Float64Array", "JSON.parse + walk", "TS parseAll + h.decode + walk", "tape + floats"],
]

const us = (r: Row | undefined): string => (r === undefined ? "" : ((r.mean_ms * 1000) / r.docs).toFixed(2))

const TAG = process.env.HAUS_BENCH_TAG === undefined ? "" : `.${process.env.HAUS_BENCH_TAG}`

for (const source of SOURCES) {
  const { rows, machine } = JSON.parse(readFileSync(join(import.meta.dirname, "..", "results", `${source}${TAG}.json`), "utf8")) as { rows: Row[]; machine: string }
  const find = (group: string, impl: string | undefined, variant = "") => (impl === undefined ? undefined : rows.find((r) => r.group === group && r.impl === impl && r.variant === variant))
  const jsonParse = find("a parse", "JSON.parse")!
  const tsParse = find("a parse", "TS parse")!
  console.log(`\n### ${source} (${jsonParse.docs} documents; ${machine})\n`)
  console.log(`| Task (µs per document) | JSON | TS | ${VARIANTS.join(" | ")} | best WASM vs TS | best WASM vs JSON.parse |`)
  console.log(`|---|---:|---:|${VARIANTS.map(() => "---:").join("|")}|---|---|`)
  for (const [label, group, json, ts, wasm] of LINES) {
    const cells = VARIANTS.map((v) => find(group, wasm, v))
    if (cells.every((c) => c === undefined)) continue
    const best = cells.filter((c) => c !== undefined).reduce((a, b) => (b.mean_ms < a.mean_ms ? b : a))
    // check has no TS task of its own: TypeScript checks by parsing.
    const tsRow = group === "b check" ? (label.includes("bytes") ? find("a parse", "TS parse, from bytes (TextDecoder + parse)") : tsParse) : find(group, ts)
    const jsonRow = group === "b check" ? jsonParse : find(group, json)
    const r = (x: Row | undefined) => (x === undefined ? "" : x.mean_ms / best.mean_ms >= 1 ? `${(x.mean_ms / best.mean_ms).toFixed(2)}× faster` : `${(best.mean_ms / x.mean_ms).toFixed(2)}× slower`)
    // Without a JSON task of its own, the last column measures against JSON.parse of the documents: a yardstick (in italics).
    const vsJson = jsonRow === undefined ? `_${r(jsonParse)}_` : r(jsonRow)
    console.log(`| ${label} | ${us(jsonRow)} | ${us(tsRow)} | ${cells.map(us).join(" | ")} | ${r(tsRow)} | ${vsJson} |`)
  }
  const b = (impl: string) => us(find("boundary", impl, VARIANTS[0]))
  console.log(`\nBoundary (µs per document): a call ${b("call (noop)")}, copying the text in (encodeInto) ${b("copy in (encodeInto)")}, copying bytes in ${b("copy in (bytes)")}; TS parse ${us(tsParse)}, JSON.parse ${us(jsonParse)}.`)
}
