/**
 * One variant on one source, per document, with tinybench, as bench/speed/ts
 * does: every document parsed once per iteration, warm-up first, garbage
 * collected before each task. JSON.parse is measured in the same process as
 * the baseline. Each variant runs in its own process (run.ts), so that no
 * variant's type feedback or optimized code shapes another's.
 *
 *   node --expose-gc src/bench.ts <generic|typed> <source> <variant> [timeMs] [warmupMs]
 *
 * Prints one JSON line: { group, source, variant, ms, json_ms, ratio, us_per_doc, … }.
 */
import { Bench } from "../../../bench/node_modules/tinybench/dist/index.js"
import { ajvValidators, zodSchemas } from "../../../bench/speed/ts/validators.ts"
import { withCodec } from "../../../typescript/packages/haus/dist/codegen.js"
import { compileSchemaFile, h, parse } from "../../../typescript/packages/haus/dist/index.js"
import { readCorpus } from "./corpus.ts"
import { GENERIC_VARIANTS, makeGeneric } from "./generic.ts"
import { makeTyped, TYPED_VARIANTS } from "./typed.ts"

const [group, source, variant, timeArg, warmupArg] = process.argv.slice(2) as [string, string, string, string?, string?]
const time = Number(timeArg ?? 1500)
const warmupTime = Number(warmupArg ?? 500)
const c = readCorpus(source)
const texts = c.haus
const jsonTexts = c.json
let checksum = 0

/** The timed body: every document once. */
let body: () => void
if (group === "generic") {
  if (variant === "package parse") body = () => {
    for (const t of texts) checksum += parse(t) === undefined ? 0 : 1
  }
  else {
    const cfg = GENERIC_VARIANTS[variant]
    if (cfg === undefined) throw new Error(`no generic variant ${variant}`)
    const p = makeGeneric(cfg)
    body = () => {
      for (const t of texts) checksum += p(t) === undefined ? 0 : 1
    }
  }
} else {
  const schemas = compileSchemaFile(c.schemaText).schemas as Record<string, object>
  const schemaOf = c.roots.map((r) => schemas[r]!)
  if (variant === "JSON.parse + Ajv" || variant === "JSON.parse + Zod") {
    const perRoot = <A>(make: (root: string) => A): A[] => {
      const m = new Map<string, A>()
      return c.roots.map((r) => (m.has(r) ? m.get(r)! : (m.set(r, make(r)), m.get(r)!)))
    }
    if (variant === "JSON.parse + Ajv") {
      const ajv = perRoot(ajvValidators(c.jsonSchema as never))
      body = () => {
        jsonTexts.forEach((t, k) => {
          if (!ajv[k]!(JSON.parse(t))) throw new Error("invalid")
          checksum++
        })
      }
    } else {
      const zod = perRoot(zodSchemas(c.jsonSchema as never))
      body = () => {
        jsonTexts.forEach((t, k) => {
          zod[k]!.parse(JSON.parse(t))
          checksum++
        })
      }
    }
  } else if (variant.startsWith("package ")) {
    const options = variant === "package h.parse (closures)" ? {} : variant === "package generic path (two passes)" ? withCodec({}, "generic") : variant === "package generated (h.optimize)" ? withCodec({}, "generated") : undefined
    if (options === undefined) throw new Error(`no typed variant ${variant}`)
    body = () => {
      texts.forEach((t, k) => {
        checksum += h.parse(schemaOf[k]! as never, t, options) === undefined ? 0 : 1
      })
    }
  } else {
    const cfg = TYPED_VARIANTS[variant]
    if (cfg === undefined) throw new Error(`no typed variant ${variant}`)
    const p = makeTyped(cfg)
    body = () => {
      texts.forEach((t, k) => {
        checksum += p.parse(schemaOf[k]!, t) === undefined ? 0 : 1
      })
    }
  }
}

const gc = (globalThis as { gc?: () => void }).gc
const bench = new Bench({ time, warmup: true, warmupTime, throws: true, setup: () => gc?.() })
bench.add("JSON.parse", () => {
  for (const t of jsonTexts) checksum += JSON.parse(t) === null ? 0 : 1
})
bench.add(variant, body)
await bench.run()
const stat = (name: string) => {
  const t = bench.tasks.find((x) => x.name === name)!
  const r = t.result as { state: string; latency: { mean: number; p99: number; rme: number; samplesCount: number } }
  if (r.state !== "completed") throw new Error(`${name}: ${r.state}`)
  return r.latency
}
const v = stat(variant)
const j = stat("JSON.parse")
console.log(JSON.stringify({
  group, source, variant, docs: texts.length,
  ms: v.mean, rme: v.rme, samples: v.samplesCount, us_per_doc: (v.mean * 1000) / texts.length,
  json_ms: j.mean, json_rme: j.rme, ratio: v.mean / j.mean, checksum,
}))
