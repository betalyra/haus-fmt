/**
 * The memory that values and schemas hold (spec §7, "Memory"): what is in use after a garbage collection, on V8's heap
 * and in array buffers. The shapes are those of fuzz/src/plain/worst-cells.ts. The limits are at most twice what was measured. To
 * measure again, with the numbers printed:
 *
 *   HAUS_MEMORY=1 pnpm vitest run --reporter=default test/memory.test.ts
 */
import { setFlagsFromString } from "node:v8"
import { runInNewContext } from "node:vm"
import { describe, expect, it } from "vitest"
import { compileSchemaFile, h, parse } from "../src/index.js"

setFlagsFromString("--expose-gc")
const gc = runInNewContext("gc") as () => void

const inUse = (): number => {
  // V8 keeps the text that a regular expression matched last (RegExp.input): not one of ours.
  /x/.exec("x")
  gc()
  gc()
  const { heapUsed, arrayBuffers } = process.memoryUsage()
  return heapUsed + arrayBuffers
}

/** Bytes held for each of `size` units by what `make` gives, of the second run: the first one also leaves V8's compiled code. */
const heldBy = (size: number, make: () => unknown): number => {
  make()
  const before = inUse()
  const kept = [make()]
  const held = (inUse() - before) / size
  expect(kept).toHaveLength(1)
  return held
}

/** Checks what `make` holds, of up to three measurements: what is really held shows in each, what V8 did meanwhile doesn't. */
const judge = (what: string, size: number, make: () => unknown, unit: string, limit: number): void => {
  let held = heldBy(size, make)
  for (let again = 0; again < 2 && held > limit; again++) held = Math.min(held, heldBy(size, make))
  if (process.env["HAUS_MEMORY"]) console.log(`${what}: ${held.toFixed(3)} bytes held for each ${unit}, at most ${limit}`)
  expect(held, `${what}: bytes held for each ${unit}`).toBeLessThanOrEqual(limit)
}

const list = (n: number, f: (i: number) => string, separator = "") => Array.from({ length: n }, (_, i) => f(i)).join(separator)
const letter = (code: number) => `"${String.fromCodePoint(code)}"`

/** The characters of a text. */
const TEXT = 1 << 20

// The text is made anew and dropped, so it counts (1 byte for each character) where the result keeps it, as V8's slices of it do.
describe("bytes held for each character of a text of 1 Mi characters", () => {
  // The name, the schema, the piece repeated in an array, and the limits for its value and for what decoding it gives.
  it.each([
    ["ints", "type Root = Array Int", "1", 40, 30],
    ["any", "type Root = Array Any", "1", 40, 40],
    ["records", "type Root = Array { a: Int }", "{a:1}", 80, 30],
    ["absent", `type Root = Array { ${list(1000, (i) => `f${i}?: Int`, ", ")} }`, "{}", 150, 40],
    ["variants", "type Root = Array < A | B >", "A", 70, 40],
    ["strings", "type Root = Array String", `"a"`, 30, 5],
    ["string", "type Root = Array String", `"${"a".repeat(TEXT - 16)}"`, 2, 2],
    ["secrets", "type S = Secret (Secret (Secret (Secret Int)))\ntype Root = Array S", "1", 40, 150],
    ["operations", `type T = closed < T Int32 >\n  by "worst"\n  where T(a): ${list(48, (i) => `a + ${i} < 1000`, ", ")}\n  ok T(1)\n  bad T(2000)\ntype Root = Array T`, "T(1)", 100, 40],
  ])("%s", (name, schema, piece, parsed, decoded) => {
    const root = compileSchemaFile(schema).schemas["Root"]!
    const pieces = Math.floor((TEXT - 2) / (piece.length + 1))
    const text = () => `[${`${piece},`.repeat(pieces)}]`
    const { length } = text()
    judge(`${name}, parsed`, length, () => parse(text()), "character", parsed)
    judge(`${name}, decoded`, length, () => h.parse(root, text()), "character", decoded)
  }, 60_000)
})

describe("bytes held for each point of the load cost (spec §14), at about a quarter of the budget", () => {
  it.each([
    ["load-spreads", 4_202_432, 8, `type R0 = { f0: Int }\n${list(509, (i) => `type R${i + 1} = { ...R${i}, f${i + 1}: Int }\n`)}type Root = R509`],
    ["load-instances", 4_064_064, 6, `type G a = { ${list(500, (i) => `f${i}: a`, ", ")} }\n${list(125, (i) => `type A${i} = { x${i}: Int }\ntype U${i} = G A${i}\n`)}type Root = { ${list(125, (i) => `u${i}: U${i}`, ", ")} }`],
    ["load-ranges", 4_516_757, 0.3, `chars c = ${list(9000, (i) => letter(0x4e00 + 2 * i), " | ")}\n${list(15, (k) => `pattern p${k} = ${list(30, (i) => `${letter(0x3000 + i)}..${letter(0x9fff0 + i)}`, " ")} c\n`)}type Root = Int`],
    ["load-calls", 3_328_256, 0.3, `fn f(x) = x${" + 1".repeat(50)}\nfn pick(a, b) = a\ntype Root = closed < T String >\n  by "worst"\n  where T(s): pick(len(s), ${list(1000, (i) => `f(${i})`, " + ")}) < 9\n  ok T("a")\n  bad T("${"a".repeat(20)}")`],
  ])("%s", (name, cost, limit, schema) => {
    judge(name, cost, () => compileSchemaFile(schema), "point of load cost", limit)
  }, 60_000)
})
