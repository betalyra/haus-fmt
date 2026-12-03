/**
 * The rule language: the stack it needs at the parser's nesting limit (2000 levels, rules.md §7.7). Every shape
 * that nests, at 2000 levels (1999 where the shape adds a level of its own), loaded in a worker thread with half
 * of Node's default stack (984 KiB), called from 200 frames deep: each must reach its error, never the engine's
 * RangeError. Loaded twice: alone (the batch format, rules.md Appendix A, examples run), and as a schema file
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
/** The same with a text capture: no range ends, which count as conditions (rules.md §7.4). */
const optionalText = (cond: string) => T(`s is {x: digit}?, ${cond}`, "1", "a")
const calls = (body: string, n: number) => `fn f(x) = ${body}\n${rule(`${around(n, "f(", "len(s)", ")")} != 0`)}`
const ones = (op: string, n: number) => Array.from({ length: n }, () => "has(x)").join(` ${op} `)

/** Each shape, and the error code it must give (or "ok"). */
const SHAPES: Readonly<Record<string, readonly [string, string]>> = {
  "parentheses": [rule(`len(s) > ${around(2000, "(", "1", ")")}`), "rule-too-large"],
  "-(…)": [rule(`len(s) > ${around(1000, "-(", "1", ")")}`), "rule-too-large"],
  "not": [rule(`${"not ".repeat(2000)}1 > 0`), "rule-too-large"],
  "(if … then (if …) else 0)": [rule(`len(s) >= ${around(1000, "(if 1 > 0 then ", "1", " else 0)")}`), "rule-too-large"],
  "(if … else if …)": [rule(`len(s) >= (${"if 1 > 0 then 0 else ".repeat(1999)}1)`), "rule-too-large"],
  "len(len(…))": [rule(`${around(2000, "len(", "s", ")")} > 0`), "rule-invalid"],
  "has in parentheses": [optional(around(1999, "(", "has(x)", ")")), "rule-too-large"],
  "?? in parentheses": [optional(`len(s) >= ${around(2000, "(", "x ?? 0", ")")}`), "rule-too-large"],
  "f(f(…)), f(x) = x": [calls("x", 1999), "rule-too-large"],
  "f(f(…)), f(x) = x + 1": [calls("x + 1", 1999), "rule-too-large"],
  "f(f(…)), f(x) = 1 + x": [calls("1 + x", 1999), "rule-too-large"],
  "f(f(…)), f(x) = -x": [calls("-x", 1999), "rule-too-large"],
  "f(f(…)), f(x) = x + x": [calls("x + x", 1999), "rule-too-large"],
  "a chain of 2000 functions": [
    ["fn f1(x) = x", ...Array.from({ length: 1999 }, (_, i) => `fn f${i + 2}(x) = f${i + 1}(x)`), rule("f2000(len(s)) > 0")].join("\n"),
    "rule-too-large",
  ],
  "pattern groups": [`pattern p = ${around(2000, "(", '"x"', ")")}`, "rule-too-large"],
  "pattern options": [`pattern p = ${around(2000, "(", '"x"', ")?")}`, "rule-too-large"],
  "pattern alternatives": [`pattern p = ${around(1000, '("a" | (', '"x"', "))")}`, "rule-too-large"],
  "captures": [rule("len(s) > 0", `s is ${Array.from({ length: 2000 }, (_, i) => `{c${i}: `).join("")}"a"${"}".repeat(2000)}`), "rule-too-large"],
  "a chain of 2000 pattern references": [['pattern p0 = "x"', ...Array.from({ length: 2000 }, (_, i) => `pattern p${i + 1} = p${i}`)].join("\n"), "rule-too-large"],
  "flat or at 4096 nodes": [optionalText(`${ones("or", 2046)} or len(s) == 1`), "ok"],
  "flat and at 4096 nodes": [optionalText(`${ones("and", 2046)} and len(s) == 1`), "ok"],
  "beyond 2000: parentheses": [rule(`len(s) > ${around(5000, "(", "1", ")")}`), "rule-too-large"],
  "beyond 2000: calls": [calls("x + 1", 2000), "rule-too-large"],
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

describe("rules: the stack at 2000 levels of nesting", () => {
  it(`every nesting shape reaches its error on ${HALF_STACK_MB} MB of stack, half of Node's default`, async () => {
    expect(existsSync(BATCH) && existsSync(SCHEMA), "build the package first (tsc -p tsconfig.build.json): the worker loads dist/").toBe(true)
    const results = await compileAll(HALF_STACK_MB)
    expect(results).toEqual(Object.fromEntries(Object.entries(SHAPES).flatMap(([name, [, code]]) => [[name, code], [`schema: ${name}`, code]])))
  }, 60_000)
})
