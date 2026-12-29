import assert from "node:assert/strict"
import { spawnSync } from "node:child_process"
import { mkdtempSync, rmSync } from "node:fs"
import { tmpdir } from "node:os"
import { join } from "node:path"
import { test } from "node:test"
import { eachOutcome, type Attempt } from "./batch.ts"
import { claimFolder } from "./folder.ts"
import { parseOutcome } from "./schema-runners.ts"

const cases = Array.from({ length: 13 }, (_, i) => i)
const run = (attempt: (part: readonly number[]) => Attempt<string>) => eachOutcome(cases, attempt, (why) => `crash ${why}`)
const answers = (part: readonly number[]): Attempt<string> => ({ outcomes: part.map((n) => `ok ${n}`) })

test("a batch that passes is run once", () => {
  let runs = 0
  assert.deepEqual(run((part) => (runs++, answers(part))), cases.map((n) => `ok ${n}`))
  assert.equal(runs, 1)
  assert.deepEqual(eachOutcome([], answers, (why) => why), [])
})

test("each case that fails alone is found, and only it", () => {
  for (const bad of [[0], [12], [5, 6], cases]) {
    const got = run((part) => (part.some((n) => bad.includes(n)) ? { failed: "exit 1" } : answers(part)))
    assert.deepEqual(got, cases.map((n) => (bad.includes(n) ? "crash exit 1" : `ok ${n}`)))
  }
})

test("a failure that needs several cases is reported, though every part passes", () => {
  const got = run((part) => (part.length > 4 ? { failed: "signal 9" } : answers(part)))
  assert.ok(got.some((o) => o.startsWith("crash only in a batch, of ") && o.endsWith("signal 9")), got.join())
  assert.equal(got.length, cases.length)
})

test("a line too few or too many is a failure", () => {
  for (const change of [(o: string[]) => o.slice(1), (o: string[]) => [...o, "ok"]]) {
    const got = run((part) => { const o = part.map((n) => `ok ${n}`); return { outcomes: part.includes(3) ? change(o) : o } })
    assert.match(got[3]!, /^crash \d outcomes for 1 cases$/)
    assert.equal(got.filter((o) => o.startsWith("crash")).length, 1)
  }
})

test("only a line of the protocol is a rejection", () => {
  assert.deepEqual(parseOutcome('err $.a["b c"][2] type-mismatch expected Int', true), { kind: "err", reason: '$.a["b c"][2] expected Int', place: '$.a["b c"][2]', code: "type-mismatch" })
  assert.equal(parseOutcome("err $ - not a single value", true).kind, "err")
  for (const line of ["error: cannot open file", "err", "err something went wrong", "err $.a", "panic: x", ""]) assert.equal(parseOutcome(line, true).kind, "crash", line)
  assert.equal(parseOutcome("errno 5", false).kind, "crash")
})

test("a folder is for one run at a time", () => {
  const dir = mkdtempSync(join(tmpdir(), "haus-folder-"))
  claimFolder(dir)
  claimFolder(dir)
  // After the mark in it, which goes at the exit too.
  process.on("exit", () => rmSync(dir, { recursive: true, force: true }))
  const other = (code: string) => spawnSync(process.execPath, ["--input-type=module", "-e", `import { claimFolder } from ${JSON.stringify(new URL("./folder.ts", import.meta.url).href)}; ${code}`], { encoding: "utf8" })
  assert.match(other(`claimFolder(${JSON.stringify(dir)})`).stderr, /in use by another run/)
  assert.equal(other(`claimFolder(${JSON.stringify(join(dir, "own"))})`).status, 0)
})
