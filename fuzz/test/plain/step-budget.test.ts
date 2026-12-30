/** `step-budget` never counts as an answer (step-budget.ts), so not as a limit in the scaling matrix. */
import assert from "node:assert/strict"
import { test } from "vitest"
import { CELLS, cellId, LIMITS } from "../../src/plain/scaling.ts"

test("no cell of the scaling matrix may end with it", () => {
  assert.ok(!LIMITS.has("step-budget"))
  for (const c of CELLS) assert.ok(!c.expect?.includes("step-budget"), cellId(c))
})
