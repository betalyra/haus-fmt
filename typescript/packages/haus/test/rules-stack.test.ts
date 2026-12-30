/**
 * The stack that loading a schema needs (rules.md §7.6, core §14, "The work of loading"): what is written nests 128
 * levels at most, and chains of references of any length are not followed on the stack. Every shape is loaded in a
 * worker thread with half of Node's default stack (984 KiB), called from 200 frames deep: each must load or reach
 * its error, never the engine's RangeError. Loaded twice: alone (the batch format, test-suite/rules/formats.md, Appendix A, examples run), and as a schema file
 * (`compileSchemaFile`, the load of every schema). Runs the built package (dist/), as a worker can't load the
 * TypeScript sources.
 */
import { existsSync } from "node:fs"
import { join } from "node:path"
import { pathToFileURL } from "node:url"
import { Worker } from "node:worker_threads"
import { describe, expect, it } from "vitest"

const BATCH = join(import.meta.dirname, "../dist/rules/batch.js")
const SCHEMA = join(import.meta.dirname, "../dist/schema-compile.js")
/** Half of Node's default stack on 64-bit platforms (984 KiB): twice the headroom the shapes need at most. */
const HALF_STACK_MB = 0.48

/** A type `T` with one string, the clause `where T(s): …`, and its examples. */
const T = (where: string, ok = "a", bad = "b") =>
  `type T = closed < T String > by "test" where T(s): ${where} ok T(${JSON.stringify(ok)}) bad T(${JSON.stringify(bad)})`
const rule = (cond: string, before = 's is "a"') => T(`${before}, ${cond}`)
const around = (n: number, open: string, inner: string, close: string) => `${open.repeat(n)}${inner}${close.repeat(n)}`
const optional = (cond: string) => T(`s is {x: digit in 0..9}?, ${cond}`, "1", "a")
const calls = (body: string, n: number) => `fn f(x) = ${body}\n${rule(`${around(n, "f(", "len(s)", ")")} != 0`)}`

const flat = (op: string, n: number) => Array.from({ length: n }, () => "has(x)").join(` ${op} `)
const chain = (n: number, first: string, next: (i: number) => string) => [first, ...Array.from({ length: n }, (_, i) => next(i + 1))].join("\n")

/** Each shape, and the error code it must give (or "ok"). Brackets are read on the stack, 128 levels at most; references of any length are not. */
const SHAPES: Readonly<Record<string, readonly [string, string]>> = {
  "128 parentheses": [rule(`len(s) > ${around(128, "(", "0", ")")}`), "ok"],
  "128 pattern groups": [`pattern p = ${around(128, "(", '"x"', ")")}`, "ok"],
  "128 pattern options": [`pattern p = ${around(128, "(", '"x"', ")?")}`, "ok"],
  "5000 parentheses": [rule(`len(s) > ${around(5000, "(", "1", ")")}`), "rule-too-large"],
  "5000 captures": [rule("len(s) > 0", `s is ${Array.from({ length: 5000 }, (_, i) => `{c${i}: `).join("")}"a"${"}".repeat(5000)}`), "rule-too-large"],
  "f(f(…))": [calls("x", 5000), "rule-too-large"],
  "a chain of 20,000 functions": [`${chain(20_000, "fn f0(x) = x", (i) => `fn f${i}(x) = f${i - 1}(x)`)}\n${rule("f20000(len(s)) > 0")}`, "ok"],
  "a chain of 20,000 pattern references": [`${chain(20_000, 'pattern p0 = {c: "a"} where len(c) == 1', (i) => `pattern p${i} = p${i - 1}`)}\n${T("s is p20000")}`, "ok"],
  "a chain of 900 patterns, each an option of the one before": [`${chain(900, 'pattern p0 = "a"', (i) => `pattern p${i} = (p${i - 1})?`)}\n${T("s is p900")}`, "ok"],
  "60 patterns nested 128 levels each": [`${chain(60, 'pattern p0 = "a"', (i) => `pattern p${i} = ${around(128, "(", `p${i - 1}`, ")?")}`)}\n${T("s is p60")}`, "ok"],
  "2,800 optional copies": [T('s is "a"*0..2800'), "ok"],
  "a sum of 100,000 terms in a range's end": [`pattern p = {d: digit in 0..${Array.from({ length: 100_000 }, () => "1").join(" + ")}}`, "ok"],
  "a flat or of 100,000 terms": [optional(`${flat("or", 100_000)}`), "rule-too-large"],
  "a chain of 20,000 records": [chain(20_000, "type R0 = { x: Int }", (i) => `type R${i} = { x: R${i - 1} }`), "ok"],
  "a chain of 20,000 aliases, the last first": [chain(20_000, "type A0 = A1", (i) => `type A${i} = ${i === 20_000 ? "Int" : `A${i + 1}`}`), "ok"],
  "a chain of 20,000 instances": [`${chain(20_000, "type G0 a = { x: a }", (i) => `type G${i} a = G${i - 1} a`)}\ntype R = G20000 Int`, "ok"],
  "a chain of 500 spreads, the last first": [chain(500, "type S0 = { ...S1 }", (i) => `type S${i} = { ${i === 500 ? "" : `...S${i + 1}, `}f${i}: Int }`), "ok"],
}

/** Loads every shape in a worker with `stackSizeMb`, from 200 frames deep: the code of each, or the thrown error. */
const compileAll = (stackSizeMb: number): Promise<Record<string, string>> => {
  const code = `
const { parentPort, workerData } = require("node:worker_threads")
;(async () => {
  const { loadRules } = await import(workerData.batch)
  const { compileSchemaFile } = await import(workerData.schema)
  const deep = (k, f) => (k === 0 ? f() : deep(k - 1, f))
  const out = {}
  for (const [name, [source]] of Object.entries(workerData.shapes)) {
    try {
      const r = deep(200, () => loadRules(source, { runExamples: true }))
      out[name] = r.ok ? "ok" : r.error.code
    } catch (e) { out[name] = String(e && e.name) + ": " + String(e && e.message) }
    try {
      deep(200, () => compileSchemaFile(source))
      out["schema: " + name] = "ok"
    } catch (e) { out["schema: " + name] = e && typeof e.code === "string" ? e.code : String(e && e.name) + ": " + String(e && e.message) }
  }
  parentPort.postMessage(out)
})().catch((e) => parentPort.postMessage({ setup: String(e) }))
`
  return new Promise((resolve, reject) => {
    const worker = new Worker(code, { eval: true, workerData: { batch: pathToFileURL(BATCH).href, schema: pathToFileURL(SCHEMA).href, shapes: SHAPES }, resourceLimits: { stackSizeMb } })
    worker.once("message", (m: Record<string, string>) => {
      void worker.terminate()
      resolve(m)
    })
    worker.once("error", reject)
  })
}

describe("rules: the stack of loading", () => {
  it(`every shape loads or reaches its error on ${HALF_STACK_MB} MB of stack, half of Node's default`, async () => {
    expect(existsSync(BATCH) && existsSync(SCHEMA), "build the package first (tsc -p tsconfig.build.json): the worker loads dist/").toBe(true)
    const results = await compileAll(HALF_STACK_MB)
    expect(results).toEqual(Object.fromEntries(Object.entries(SHAPES).flatMap(([name, [, code]]) => [[name, code], [`schema: ${name}`, code]])))
  }, 60_000)
})
