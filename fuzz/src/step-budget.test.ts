/**
 * `step-budget` never counts as an answer (step-budget.ts): not as a limit in the scaling matrix, and not where all
 * runners agree on it.
 *
 *   node --test fuzz/src/
 */
import assert from "node:assert/strict"
import { test } from "node:test"
import { judged, parseOutcome as issues } from "./all-errors.ts"
import { CELLS, cellId, LIMITS } from "./scaling.ts"
import { parseOutcome } from "./schema-runners.ts"
import { noStepBudget, saysStepBudget } from "./step-budget.ts"

test("no cell of the scaling matrix may end with it", () => {
  assert.ok(!LIMITS.has("step-budget"))
  for (const c of CELLS) assert.ok(!c.expect?.includes("step-budget"), cellId(c))
})

test("a runner's line with it is recognized, one that only mentions it isn't", () => {
  for (const line of ["err step-budget", "err 3 1 step-budget loading took more", "err $.a[1] step-budget more than 5 steps", "00007 load err step-budget", "00007 12 err step-budget"]) assert.ok(saysStepBudget(line), line)
  for (const line of ["ok", "00007 load ok", "err schema-too-large", "err 3 1 schema-syntax expected a type, found step-budget", "ok step-budget"]) assert.ok(!saysStepBudget(line), line)
})

test("an outcome with it is a crash, any other stays as it is", () => {
  assert.equal(noStepBudget(parseOutcome("err $.a step-budget more than 5 steps", true)).kind, "crash")
  for (const line of ["err $.a type-mismatch step-budget", "ok 1"]) assert.deepEqual(noStepBudget(parseOutcome(line, true)), parseOutcome(line, true))
  const issue = (code: string) => `ok ${JSON.stringify([{ kind: "error", code, place: "$" }])}`
  assert.equal(judged(issues(issue("step-budget"))).kind, "crash")
  assert.equal(judged(issues(issue("type-mismatch"))).kind, "ok")
})
