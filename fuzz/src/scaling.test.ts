/**
 * The scaling matrix is complete (scaling.ts), and its schemas are what they
 * should be: at its smallest size every cell gives the answer it expects.
 *
 *   node --test fuzz/src/
 */
import assert from "node:assert/strict"
import { test } from "node:test"
import { compileSchemaFile } from "../../typescript/packages/haus/dist/index.js"
import { KNOWN } from "./known.ts"
import { CELLS, cellId, CONSTRUCTS, leftOut, LIMITS, OPS, SHAPES } from "./scaling.ts"

test("every place of the matrix has a cell or a reason", () => {
  for (const c of CONSTRUCTS)
    for (const s of SHAPES)
      for (const op of OPS) {
        const cells = CELLS.filter((x) => x.construct === c && x.shape === s && x.op === op)
        if (cells.length === 0) assert.ok(leftOut(c, s, op) !== undefined, `${c}/${s}/${op}: neither a cell nor a reason in LEFT_OUT`)
      }
})

test("the cells' names are distinct, and their sizes grow", () => {
  assert.equal(new Set(CELLS.map(cellId)).size, CELLS.length)
  for (const c of CELLS) assert.ok(c.sizes[0] <= c.sizes[1] && c.sizes[1] <= c.sizes[2], cellId(c))
})

test("the schemas load at the smallest size", () => {
  for (const c of CELLS) {
    const { schema } = c.gen(c.sizes[0])
    if (schema === undefined) continue
    let code = "ok"
    try {
      compileSchemaFile(schema)
    } catch (e) {
      code = (e as { code?: string }).code ?? String(e)
    }
    assert.ok(code === "ok" || (c.op.endsWith("load") && c.expect?.includes(code)) || (c.refusable && LIMITS.has(code)), `${cellId(c)}: ${code}`)
  }
})

test("a schema that must load stays within the 1 MiB of a schema file", () => {
  for (const c of CELLS) {
    if (c.refusable) continue
    const { schema, tree } = c.gen(c.sizes[2])
    for (const text of [schema ?? "", ...Object.values(tree?.files ?? {})]) assert.ok(Buffer.byteLength(text) <= 1 << 20, `${cellId(c)}: ${Buffer.byteLength(text)} bytes`)
  }
})

test("the known failures name cells that exist, each pair once", () => {
  const names = new Set([...CELLS.map(cellId), "flat/values", "flat/continuation", "flat/continuation-in-string"])
  const pairs = KNOWN.flatMap((k) => k.cells.flatMap((c) => k.bindings.map((b) => `${b} ${c}`)))
  for (const k of KNOWN) for (const c of k.cells) assert.ok(names.has(c), `known.ts: no cell ${c}`)
  assert.deepEqual(pairs.filter((p, i) => pairs.indexOf(p) !== i), [])
})
