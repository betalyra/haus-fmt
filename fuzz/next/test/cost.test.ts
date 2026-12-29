/** The judgement of cost, on recorded measurements: nothing is run here. */
import { assert, describe, it } from "@effect/vitest"
import { Array, Option } from "effect"
import { settingsOf } from "../../src/families.ts"
import { flatSettingsOf, judgingFlat } from "../../src/flat.ts"
import type { Known } from "../../src/known.ts"
import { judging, type Measured, type Result, type Run, type Series } from "../../src/measure.ts"
import { isBad, Judgement, ofFlat, ofGrowth } from "../src/cost/judgement.ts"
import { complaints, type Report, type Row } from "../src/cost/report.ts"

const run = (more: Partial<Run>): Run => ({ ms: 1, status: 0, signal: null, stdout: "", lines: 0, stderr: "", ...more })
const failed = (more: Partial<Run>): Measured => ({ failed: run(more), peakMb: 1 })
const took = (ms: number, mem = 1): Measured => ({ ms, mem, said: "ok", peakMb: mem })
const MATRIX = settingsOf(true, false)
const FAMILIES = settingsOf(false, false)

/** What the judge says of a series at 1, 2, 4, …, when each input costs what `measure` says; `calls`: how often it was asked before. */
const judge = (sizes: number, measure: (x: number, calls: number) => Measured, matrix = true, more: Partial<Series> = {}): Judgement => {
  const at = (x: number) => ({ label: `${x}`, x, make: () => ({ bytes: x * 1000, write: () => [] }) })
  const series: Series = { inputs: Array.makeBy(sizes, (i) => at(2 ** i * 1000)), outcome: () => "ok", expected: ["ok"], ...(matrix ? { at, strict: {} } : {}), ...more }
  const judge = judging({ s: matrix ? MATRIX : FAMILIES, work: (ms) => ms }, series)
  const next = (step: IteratorResult<unknown, Result>, bytes: number, calls: number, bad: ReadonlyArray<Run>): Judgement => {
    if (step.done === true) return ofGrowth(step.value, bad)
    const m = measure(bytes / 1_000_000, calls)
    const after = judge.next(m)
    return next(after, after.done === true ? 0 : after.value.input.bytes, calls + 1, "failed" in m ? [...bad, m.failed] : bad)
  }
  const first = judge.next()
  return next(first, first.done === true ? 0 : first.value.input.bytes, 0, [])
}
/** Times recorded at 1, 2, 4, …; between two of them, as a power. */
const recorded = (...times: ReadonlyArray<number>) => (x: number): Measured => {
  const i = Math.log2(x), low = Math.floor(i + 1e-9)
  const [a = 0, b = a] = [times[low], times[low + 1]]
  return took(a * (b / a) ** (i - low))
}
const bad = (j: Judgement) => (isBad(j) ? j.why : `not bad: ${j._tag}`)

describe("growth", () => {
  it("a doubling from 90 to 380 ms is bad in the matrix, which looks between the two", () => {
    assert.match(bad(judge(2, recorded(90, 380))), /ratios 4\.\d, 4\.\d/)
  })
  it("after another such step it is bad in the families too; alone it is one high ratio, as in the old mode", () => {
    assert.match(bad(judge(3, recorded(25, 90, 380), false)), /ratios 3\.6, 4\.2/)
    assert.deepStrictEqual(judge(2, recorded(90, 380), false), Judgement.Fine())
  })
  it("2.0, 2.1, 2.0 is fine", () => Array.forEach([true, false], (matrix) => assert.deepStrictEqual(judge(4, recorded(100, 200, 420, 840), matrix), Judgement.Fine())))
  it("one jump, and then 2.0 again, is fine: a garbage collection", () => Array.forEach([true, false], (matrix) => assert.deepStrictEqual(judge(4, recorded(100, 200, 1000, 2000), matrix), Judgement.Fine())))
  it("a jump at the end is fine when the size between says that it is one", () => assert.deepStrictEqual(judge(3, (x) => took(x > 3 ? 1200 : 100 * x)), Judgement.Fine()))
  it("a high ratio that is gone when measured again is fine", () => assert.deepStrictEqual(judge(3, (x, calls) => took(calls < 3 ? 100 * x * x : 100 * x)), Judgement.Fine()))
  it("memory is judged like time", () => {
    assert.match(bad(judge(3, (x) => took(50 * x, 40 * x * x))), /^memory .*40 MB → 640 MB/)
    assert.deepStrictEqual(judge(3, (x) => took(50 * x, 40 * x)), Judgement.Fine())
  })
  it("what is too small to judge isn't called fine", () => assert.deepStrictEqual(judge(4, (x) => took(x * x * 0.1)), Judgement.TooLittle()))
  it("growth up to a limit is forgiven, growth without one isn't", () => {
    const limits = { strict: { limits: new Set(["type-too-deep"]) } }
    const square = (x: number) => 30 * x * x
    assert.isTrue(isBad(judge(4, (x) => took(square(x)), true, limits)))
    assert.isFalse(isBad(judge(5, (x) => (x > 7 ? { ...took(5), said: "type-too-deep" } : took(square(x))), true, limits)))
  })
})

describe("a run without an answer is bad, wherever it comes", () => {
  const ends: ReadonlyArray<readonly [string, Partial<Run>]> = [["a crash", { status: 1, stderr: "boom" }], ["a hang", { status: null, killed: "time" }], ["too much memory", { status: null, killed: "rss" }], ["no output", {}]]
  Array.forEach(ends, ([what, end]) =>
    it(what, () => {
      Array.forEach([true, false], (matrix) => {
        assert.isTrue(isBad(judge(4, () => failed(end), matrix)), "at once")
        assert.isTrue(isBad(judge(4, (x) => (x > 3 ? failed(end) : took(50 * x)), matrix)), "at a size")
        // The old judge forgets a failed run of a step that it measures again.
        assert.isTrue(isBad(judge(3, (x, calls) => (calls < 3 ? took(100 * x * x) : calls === 3 ? failed(end) : took(100 * x)), matrix)), "when measured again")
      })
    }))
  it("a wrong answer", () => assert.match(bad(judge(3, (x) => ({ ...took(50 * x), said: "type-mismatch" }))), /gives type-mismatch/))
})

describe("flat memory", () => {
  /** The peaks at the three sizes; `ends`: what the last run gave instead. */
  const flat = (peaks: ReadonlyArray<number>, ends?: Partial<Run>): Judgement => {
    const judge = judgingFlat("values", flatSettingsOf(4096))
    const next = (step: ReturnType<typeof judge.next>, i: number): Judgement => {
      if (step.done === true) return ofFlat(step.value)
      const answer = { stdout: `ok ${step.value.values}`, peakMb: peaks[i % 3] }
      return next(judge.next(run(i % 3 === 2 ? { ...answer, ...ends } : answer)), i + 1)
    }
    return next(judge.next(), 0)
  }
  it("stays, or grows", () => {
    assert.deepStrictEqual(flat([10, 100, 120]), Judgement.Fine())
    assert.match(bad(flat([10, 100, 140])), /grew 40 MB/)
  })
  it("isn't known without the longest stream", () =>
    Array.forEach([{ killed: "time" as const }, { killed: "rss" as const }, { status: 1 }, { stdout: "ok 1" }, { peakMb: undefined }], (end) => assert.isTrue(isBad(flat([10, 10, 10], end)))))
})

describe("the report", () => {
  const row = (runner: string, judgement: Judgement, known?: Known): Row => ({ runner, cell: "a/b", judgement, columns: ["a/b"], stopped: false, known: Option.fromUndefinedOr(known) })
  const report = (rows: ReadonlyArray<Row>, more: Partial<Report> = {}): ReadonlyArray<string> =>
    complaints({ head: ["cell"], runners: ["go"], planned: rows.length, rows, satOut: [], findings: 0, quick: false, strict: true, ...more })
  const [fine, bad] = [Judgement.Fine(), Judgement.Bad({ why: "x" })]
  const entry: Known = { finding: "f", bindings: ["go"], cells: ["a/b"] }
  it("is green only when all is measured, and enough of it judged", () => {
    assert.deepStrictEqual(report([row("go", fine), row("go", Judgement.TooLittle())]), [])
    assert.deepStrictEqual(report([]), ["no cells", "go: no cell was measured"])
    assert.deepStrictEqual(report([row("go", fine)], { planned: 2 }), ["1 of 2 cells measured"])
    assert.deepStrictEqual(report([row("go", fine)], { runners: ["go", "zig"] }), ["zig: no cell was measured"])
    assert.deepStrictEqual(report([row("go", Judgement.TooLittle())]), ["go: no cell had enough work to judge"])
    assert.deepStrictEqual(report([row("go", bad)], { findings: 1 }), ["1 bad cells"])
    assert.deepStrictEqual(report([row("go", fine)], { findings: 1 }), ["1 other findings"])
  })
  it("a known one is no finding, and has to go when it is no longer bad", () => {
    assert.deepStrictEqual(report([row("go", bad, entry)]), [])
    assert.deepStrictEqual(report([row("go", fine, entry)]), ["no longer bad, so take it out of the known ones (fuzz/src/known.ts): go a/b"])
    assert.deepStrictEqual(report([row("go", fine, entry)], { strict: false }), [])
    assert.deepStrictEqual(report([row("go", fine, { ...entry, unsteady: true })]), [])
    assert.deepStrictEqual(report([row("go", fine, { ...entry, fullOnly: true })], { quick: true }), [])
    assert.deepStrictEqual(report([{ ...row("go", fine, entry), stopped: true }]), [])
  })
})
