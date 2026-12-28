/** The coverage table: its rows, which a case hits, and what is wrong with a run that misses some. */
import { assert, describe, it } from "@effect/vitest"
import { Array, Record, Schema, String } from "effect"
import { EXCEPTIONS } from "../src/coverage/exceptions.ts"
import { hitting } from "../src/coverage/hits.ts"
import { tableOf } from "../src/coverage/table.ts"
import { add, Gap, gaps, NO_HITS, tally } from "../src/coverage/tally.ts"
import { hausTexts, rightWords } from "../src/grammar/haus-texts.ts"
import { upTo } from "../src/grammar/list.ts"
import { operatorFiles } from "../src/grammar/operators.ts"
import { scalarFiles } from "../src/grammar/scalars.ts"
import { catalogue, grammar } from "./spec.ts"

const table = tableOf(grammar, catalogue)
const whole = Array.flatten(Record.values(table))
const hit = hitting(grammar)
const right = { codes: [], asExpected: true }

describe("table", () => {
  it("has every definition, and all 113 codes, each row once", () => {
    assert.strictEqual(Array.dedupe(whole).length, whole.length)
    assert.deepStrictEqual(Array.difference(Record.keys(grammar), whole), [])
    assert.strictEqual(Array.countBy(whole, (row) => /^code: /.test(row)), 113)
  })
  it("exceptions are rows, each once, and never more than now: shorten the list and lower this number", () => {
    assert.deepStrictEqual(gaps(whole, [], EXCEPTIONS)(NO_HITS), [])
    assert.strictEqual(Array.dedupe(Array.map(EXCEPTIONS, (e) => e.row)).length, EXCEPTIONS.length)
    assert.isAtMost(EXCEPTIONS.length, 15)
  })
  it("the lists of operators aim at every pair of the table, and at no other", () => {
    const pairs = Array.filter(whole, (row) => /^pair: /.test(row))
    const aims = Record.keys(tally(Array.map([...operatorFiles, ...scalarFiles], (f) => f.aims ?? [])))
    assert.deepStrictEqual(Array.difference(pairs, aims), [])
    assert.deepStrictEqual(Array.difference(aims, pairs), [])
  })
})

describe("hits", () => {
  it("the ways a text takes through the grammar, whoever made it", () => {
    const rows = hit({ start: "file", text: "[1, /* x */ A{}]" }, right)
    assert.includeMembers([...rows], ["array", "value: number", "payload: record", "comment: block_comment"])
    assert.notInclude(rows, "value: bytes")
  })
  it("a wrong text hits its code alone", () =>
    assert.deepStrictEqual(hit({ start: "file", text: "[1 2]" }, { codes: ["missing-comma"], asExpected: true }), ["code: missing-comma"]))
  it("what a case was made for counts only when the judge said what was expected", () => {
    const seen = { start: "file", text: "1 1", aims: ["limit: x, 0"] } as const
    assert.deepStrictEqual(hit(seen, right), ["limit: x, 0"])
    assert.deepStrictEqual(hit(seen, { codes: [], asExpected: false }), [])
  })
  it("a text that is very long or deep isn't read", () => {
    assert.deepStrictEqual(hit({ start: "file", text: `${String.repeat(300)("[")}${String.repeat(300)("]")}` }, right), [])
    assert.deepStrictEqual(hit({ start: "file", text: `"${String.repeat(6000)("x")}"` }, right), [])
    assert.isNotEmpty(hit({ start: "file", text: `${String.repeat(50)("[")}${String.repeat(50)("]")}` }, right))
  })
  it("the haus lists reach every way through the haus grammar", () => {
    const cases = [...upTo(hausTexts(grammar), 6), ...rightWords]
    const hits = tally(Array.map(cases, (c) => hit({ start: "file", ...c }, right)))
    const rows = Array.filter(table.haus, (row) => !/^(?:code|limit): /.test(row))
    assert.deepStrictEqual(gaps(whole, rows, [])(hits), [])
  })
})

describe("gaps", () => {
  const exceptions = [{ row: "b", why: "" }]
  it("names every row at 0 that is no exception", () =>
    assert.deepStrictEqual(gaps(["a", "b", "c"], ["a", "b", "c"], exceptions)({ a: 1 }), [Gap.NeverHit({ row: "c" })]))
  it("an exception that is hit has to go, and so has one for no row", () => {
    assert.deepStrictEqual(gaps(["a", "b"], ["a", "b"], exceptions)({ a: 1, b: 2 }), [Gap.HitAfterAll({ row: "b", cases: 2 })])
    assert.deepStrictEqual(gaps(["a"], ["a"], exceptions)({ a: 1 }), [Gap.NoSuchRow({ row: "b" })])
  })
  it("a hit that the table doesn't know is named too", () => assert.deepStrictEqual(gaps(["a"], [], [])({ x: 1 }), [Gap.NotInTable({ row: "x" })]))
  const Rows = Schema.Array(Schema.Array(Schema.Literals(["a", "b", "c"])))
  it.prop("batches add up to the whole, in any parts", [Rows, Rows], ([one, two]) => {
    const [sum, both] = [add(tally(one), tally(two)), tally([...one, ...two])]
    return Array.every(["a", "b", "c"], (row) => sum[row] === both[row])
  })
})
