/**
 * Speed: the WebAssembly modules (scalar, autovec, simd) against the
 * TypeScript parser and JSON.parse, per document, with tinybench as
 * bench/speed/ts does it (garbage collected before each task, warm-up on;
 * every document on its own, the time is for all of them; outputs consumed
 * into a checksum).
 *
 *   node --expose-gc js/speed.ts                    1 s per task after 0.25 s of warm-up
 *   HAUS_BENCH_QUICK=1 node --expose-gc js/speed.ts   50 ms per task: checks the harness only
 *   HAUS_BENCH_SOURCES=geojson ...                  only these sources
 *   HAUS_BENCH_TAG=round2 ...                       results/<source>.round2.json (another round beside the first)
 *
 * Writes results/<source>.json and prints a Markdown table per source.
 * Run js/correctness.ts first: it checks every task here gives the
 * TypeScript parser's results.
 */
import { createHash } from "node:crypto"
import { mkdirSync, writeFileSync } from "node:fs"
import { arch, cpus, platform, release } from "node:os"
import { join } from "node:path"
import { canonical, compileSchemaFile, h, hash, parse, parseAll, toHausJson } from "@haus-fmt/haus/internal"
import { Bench } from "tinybench"
import { readCorpus, SOURCES, type Corpus } from "./corpus.ts"
import { encodePaths, type Path } from "./haus-wasm.ts"
import { hausGeometry, hausGeometryAll, hausGet, hausPaths, jsGeometry, jsGeometryAll, jsonGet, jsonPaths, loadVariant, VARIANTS } from "./tasks.ts"

const QUICK = process.env.HAUS_BENCH_QUICK === "1"
const TIME = QUICK ? 50 : 1000
const WARMUP = QUICK ? 10 : 250
const RESULTS = join(import.meta.dirname, "..", "results")
/** HAUS_BENCH_TAG=round2: results/<source>.round2.json, beside the first round's. */
const TAG = process.env.HAUS_BENCH_TAG === undefined ? "" : `.${process.env.HAUS_BENCH_TAG}`
const gc = (globalThis as { gc?: () => void }).gc

const utf8 = (s: string) => Buffer.byteLength(s, "utf8")
const fatal = new TextDecoder("utf-8", { fatal: true, ignoreBOM: true })

/** The groups of the report, and which task of each is its baseline. */
type Group = "a parse" | "b check" | "b canonical" | "b hash" | "b haus→JSON" | "c few fields" | "d geometry → Float64Array" | "d stream → one Float64Array" | "boundary"

interface Row {
  readonly group: Group
  readonly impl: string
  readonly variant: string
  readonly bytes: number
  readonly docs: number
  mean_ms?: number
  p99_ms?: number
  samples?: number
}

let sink = 0

const benchSource = async (c: Corpus) => {
  const docs = c.docs
  const hausTexts = docs.map((d) => d.haus)
  const hausBytes = docs.map((d) => d.hausBytes)
  const jsonTexts = docs.map((d) => d.json)
  const hausSize = hausTexts.reduce((n, t) => n + utf8(t), 0)
  const jsonSize = jsonTexts.reduce((n, t) => n + utf8(t), 0)
  const values = hausTexts.map((t) => parse(t))
  const hPaths: Path[][] = values.map(hausPaths)
  const hEncoded = hPaths.map(encodePaths)
  const jPaths: Path[][] = jsonTexts.map((t) => jsonPaths(JSON.parse(t)))
  const geo = c.source === "geojson"
  const schemas = geo ? compileSchemaFile(c.schemaText).schemas : {}
  const schemaOf = docs.map((d) => schemas[d.root]!)

  const bench = new Bench({ time: TIME, warmup: true, warmupTime: WARMUP, throws: true, setup: () => gc?.() })
  const rows = new Map<string, Row>()
  const sizes = { haus: hausSize, json: jsonSize, "haus-corpus": utf8(c.allHaus), "json-corpus": utf8(c.allJson) }
  const task = (group: Group, impl: string, variant: string, format: keyof typeof sizes, fn: () => void | Promise<void>) => {
    const name = `${group} | ${impl} | ${variant}`
    rows.set(name, { group, impl, variant, bytes: sizes[format], docs: docs.length })
    bench.add(name, fn)
  }

  // ── TypeScript and JSON ───────────────────────────────────────
  task("a parse", "JSON.parse", "", "json", () => {
    for (const t of jsonTexts) sink += JSON.parse(t) === null ? 0 : 1
  })
  task("a parse", "TS parse", "", "haus", () => {
    for (const t of hausTexts) sink += parse(t).kind.length
  })
  task("a parse", "TS parse, from bytes (TextDecoder + parse)", "", "haus", () => {
    for (const b of hausBytes) sink += parse(fatal.decode(b)).kind.length
  })
  task("b canonical", "TS canonical(parse)", "", "haus", () => {
    for (const t of hausTexts) sink += canonical(parse(t)).length
  })
  task("b hash", "TS hash(parse) (Web Crypto, async)", "", "haus", async () => {
    for (const t of hausTexts) sink += (await hash(parse(t))).length
  })
  task("b hash", "TS canonical(parse) + node:crypto sha256 (sync)", "", "haus", () => {
    for (const t of hausTexts) sink += createHash("sha256").update(canonical(parse(t))).digest("hex").length
  })
  task("b haus→JSON", "TS toHausJson(parse)", "", "haus", () => {
    for (const t of hausTexts) sink += toHausJson(parse(t)).length
  })
  task("c few fields", "JSON.parse + read", "", "json", () => {
    jsonTexts.forEach((t, k) => {
      const v = JSON.parse(t) as unknown
      for (const p of jPaths[k]!) sink += jsonGet(v, p) === undefined ? 0 : 1
    })
  })
  task("c few fields", "TS parse + read", "", "haus", () => {
    hausTexts.forEach((t, k) => {
      const v = parse(t)
      for (const p of hPaths[k]!) sink += hausGet(v, p) === undefined ? 0 : 1
    })
  })
  if (geo) {
    task("d geometry → Float64Array", "JSON.parse + walk", "", "json", () => {
      for (const t of jsonTexts) sink += jsGeometry(JSON.parse(t)).length
    })
    task("d geometry → Float64Array", "TS parse + walk (Number(text))", "", "haus", () => {
      for (const t of hausTexts) sink += hausGeometry(parse(t)).length
    })
    task("d geometry → Float64Array", "TS h.parse(schema) + walk", "", "haus", () => {
      hausTexts.forEach((t, k) => {
        sink += jsGeometry(h.parse(schemaOf[k]!, t)).length
      })
    })
    // The whole corpus as one text (a JSON array, a haus stream), into one column.
    task("d stream → one Float64Array", "JSON.parse + walk", "", "json-corpus", () => {
      sink += jsGeometryAll(JSON.parse(c.allJson) as unknown[]).length
    })
    task("d stream → one Float64Array", "TS parseAll + walk (Number(text))", "", "haus-corpus", () => {
      sink += hausGeometryAll(parseAll(c.allHaus)).length
    })
    task("d stream → one Float64Array", "TS parseAll + h.decode + walk", "", "haus-corpus", () => {
      sink += jsGeometryAll(parseAll(c.allHaus).map((v, k) => h.decode(schemaOf[k]!, v))).length
    })
  }

  // ── WebAssembly, each module ──────────────────────────────────
  // The boundary is the same for every module: measured with the first. The
  // tasks of rust/haus's own code (parse_one, canonical, hash, toHausJson)
  // differ only between scalar and autovec (explicit-simd changes the tape
  // parser's scanners, nothing else): measured with those two.
  for (const variant of VARIANTS) {
    const w = loadVariant(variant)
    const first = variant === VARIANTS[0]
    const reference = variant === "scalar" || variant === "autovec"
    if (first) {
      task("boundary", "call (noop)", variant, "haus", () => {
        for (const t of hausTexts) sink += w.noop(t.length)
      })
      task("boundary", "copy in (encodeInto)", variant, "haus", () => {
        for (const t of hausTexts) sink += w.write(t)
      })
      task("boundary", "copy in (bytes)", variant, "haus", () => {
        for (const b of hausBytes) sink += w.writeBytes(b)
      })
      task("a parse", "plain JS objects from the tape (floor, not a haus mapping)", variant, "haus", () => {
        for (const t of hausTexts) sink += w.parseLoose(w.write(t)) === null ? 0 : 1
      })
    }
    task("a parse", "tape only (no JS values)", variant, "haus", () => {
      for (const t of hausTexts) sink += w.parseTape(w.write(t))
    })
    if (reference) {
      task("a parse", "rust/haus parse_one (Value tree inside, no JS values)", variant, "haus", () => {
        for (const t of hausTexts) sink += w.checkRef(w.write(t)) === undefined ? 1 : 0
      })
    }
    task("a parse", "parse → TS Values", variant, "haus", () => {
      for (const t of hausTexts) sink += w.parse(w.write(t)).kind.length
    })
    task("a parse", "parse → TS Values, from bytes", variant, "haus", () => {
      for (const b of hausBytes) {
        const len = w.writeBytes(b)
        sink += w.parse(len, fatal.decode(b), true).kind.length
      }
    })
    task("b check", "check (tape)", variant, "haus", () => {
      for (const t of hausTexts) sink += w.check(w.write(t)) === undefined ? 1 : 0
    })
    task("b check", "check (tape), from bytes", variant, "haus", () => {
      for (const b of hausBytes) sink += w.check(w.writeBytes(b), true) === undefined ? 1 : 0
    })
    if (reference) {
      task("b canonical", "canonical (rust/haus), text out", variant, "haus", () => {
        for (const t of hausTexts) sink += w.canonical(w.write(t)).length
      })
      task("b canonical", "canonical (rust/haus), left inside", variant, "haus", () => {
        for (const t of hausTexts) sink += w.canonicalInside(w.write(t))
      })
      task("b hash", "hash (rust/haus + sha2)", variant, "haus", () => {
        for (const t of hausTexts) sink += w.hash(w.write(t)).length
      })
      task("b haus→JSON", "toHausJson (rust/haus)", variant, "haus", () => {
        for (const t of hausTexts) sink += w.toHausJson(w.write(t)).length
      })
    }
    task("c few fields", "tape + lookup", variant, "haus", () => {
      hausTexts.forEach((t, k) => {
        w.parseTape(w.write(t), false, false)
        for (const v of w.lookup(hEncoded[k]!, hPaths[k]!.length)) sink += v === undefined ? 0 : 1
      })
    })
    if (geo) {
      task("d geometry → Float64Array", "tape + floats", variant, "haus", () => {
        for (const t of hausTexts) sink += w.geometryFloats(w.write(t)).length
      })
      task("d stream → one Float64Array", "tape + floats", variant, "haus-corpus", () => {
        sink += w.geometryFloats(w.write(c.allHaus), false, true).length
      })
    }
  }

  await bench.run()
  for (const t of bench.tasks) {
    const r = t.result
    if (r.state !== "completed") throw new Error(`${t.name}: ${r.state}`)
    const row = rows.get(t.name)!
    row.mean_ms = r.latency.mean
    row.p99_ms = r.latency.p99
    row.samples = r.latency.samplesCount
  }
  return [...rows.values()]
}

/** The baseline of a group: the task the others are compared with. */
const BASELINE: Record<Group, string> = {
  boundary: "TS parse",
  "a parse": "TS parse",
  "b check": "TS parse",
  "b canonical": "TS canonical(parse)",
  "b hash": "TS canonical(parse) + node:crypto sha256 (sync)",
  "b haus→JSON": "TS toHausJson(parse)",
  "c few fields": "TS parse + read",
  "d geometry → Float64Array": "TS parse + walk (Number(text))",
  "d stream → one Float64Array": "TS parseAll + walk (Number(text))",
}

const ratio = (x: number, base: number): string => {
  const r = x / base
  if (Math.abs(r - 1) < 0.05) return "≈ equal"
  return r > 1 ? `${r.toFixed(2)}× slower` : `${(1 / r).toFixed(2)}× faster`
}

const table = (source: string, rows: readonly Row[]): string => {
  const find = (group: Group, impl: string) => rows.find((r) => r.group === group && r.impl === impl)
  const json = find("a parse", "JSON.parse")!
  const lines = [
    `### ${source} (${rows[0]!.docs} documents)`,
    "",
    "| Task | Implementation | Module | µs/doc | MB/s | vs TS | vs JSON.parse |",
    "|---|---|---|---:|---:|---|---|",
  ]
  const groups = Object.keys(BASELINE)
  const sorted = [...rows].sort((a, b) =>
    groups.indexOf(a.group) - groups.indexOf(b.group) ||
    Number(a.variant !== "") - Number(b.variant !== "") ||
    (a.variant === "" ? 0 : a.impl.localeCompare(b.impl)) ||
    VARIANTS.indexOf(a.variant as never) - VARIANTS.indexOf(b.variant as never))
  for (const r of sorted) {
    const base = find(r.group === "b check" || r.group === "boundary" ? "a parse" : r.group, BASELINE[r.group])
    const usDoc = (r.mean_ms! * 1000) / r.docs
    const mbs = r.bytes / 1e6 / (r.mean_ms! / 1000)
    const vsTs = base === undefined || base === r ? "" : ratio(r.mean_ms!, base.mean_ms!)
    const vsJson = r === json ? "" : ratio(r.mean_ms!, json.mean_ms!)
    lines.push(`| ${r.group} | ${r.impl} | ${r.variant} | ${usDoc.toFixed(2)} | ${mbs.toFixed(1)} | ${vsTs} | ${vsJson} |`)
  }
  return lines.join("\n")
}

const machine = `${cpus()[0]?.model ?? "unknown"} (${cpus().length} cores), ${platform()} ${release()} ${arch()}, Node ${process.versions.node}`
console.log(`${machine}${QUICK ? " (quick: not for publishing)" : ""}; ${TIME} ms per task after ${WARMUP} ms of warm-up${gc === undefined ? "; no gc (run with --expose-gc)" : ""}`)
mkdirSync(RESULTS, { recursive: true })
for (const source of SOURCES) {
  const c = readCorpus(source)
  const rows = await benchSource(c)
  writeFileSync(join(RESULTS, `${source}${TAG}${QUICK ? ".quick" : ""}.json`),JSON.stringify({ source, machine, time_ms: TIME, warmup_ms: WARMUP, quick: QUICK, rows, checksum: sink }, null, 2) + "\n")
  console.log(`\n${table(source, rows)}`)
}
