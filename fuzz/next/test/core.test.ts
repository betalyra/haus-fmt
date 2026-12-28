/** The plain parts: reading lines, judging, counting, shrinking. */
import { assert, describe, it } from "@effect/vitest"
import { Array, Option, Result, Schema } from "effect"
import { Answer, Failure } from "../src/core/answer.ts"
import { type Answers, type Kind, mistakesIn, verdict, Verdict } from "../src/core/judge.ts"
import { readAnswers } from "../src/core/lines.ts"
import { add, Complaint, complaints, type Judged, NOTHING, type Report, tally } from "../src/core/report.ts"
import { cuts } from "../src/core/shrink.ts"
import { time } from "../src/modes/time.ts"

const ok = Answer.Accepted({ result: "" })
const no = Answer.Rejected({ error: "" })
const none = Answer.NoAnswer({ failure: Failure.make({ _tag: "Exited", code: 1, stderr: "" }) })
const bad = Answer.BadOutput({ line: "?" })
const row = (judge: Answer, go: Answer, rust: Answer): Answers => ({ judge, others: [{ runner: "go", answer: go }, { runner: "rust", answer: rust }] })

describe("lines", () => {
  const read = (output: string, cases: number) => readAnswers(output, cases, time.read)
  it("one for each case", () => assert.deepStrictEqual(read("ok\nno\n", 2), Result.succeed([ok, no])))
  it("anything else is bad output, never a rejection", () =>
    Array.forEach(["", "o", "OK", " ok", "ok ", "ok\r", "\uFEFFok", "err", "error: cannot open file", "panic: no", "no 1"], (line) =>
      assert.deepStrictEqual(read(`${line}\n`, 1), Result.succeed([Answer.BadOutput({ line })]), line)))
  it("too few, too many, or cut off: no answers at all", () => {
    assert.deepStrictEqual(read("", 1), Result.fail(Failure.make({ _tag: "WrongLineCount", lines: 0, cases: 1 })))
    assert.deepStrictEqual(read("ok\n\n", 1), Result.fail(Failure.make({ _tag: "WrongLineCount", lines: 2, cases: 1 })))
    assert.deepStrictEqual(read("ok\nno", 2), Result.fail(Failure.make({ _tag: "CutOff" })))
  })
})

describe("verdict", () => {
  it("agrees only on something said, and names who", () => {
    assert.deepStrictEqual(verdict(row(ok, ok, ok)), Verdict.Agreed({ said: ok, runners: ["go", "rust"] }))
    assert.deepStrictEqual(verdict(row(no, no, none)), Verdict.Agreed({ said: no, runners: ["go"] }))
  })
  it("names each mistake", () => {
    const cases: ReadonlyArray<readonly [Answers, ReadonlyArray<readonly [string, Kind]>]> = [
      [row(ok, no, ok), [["go", "rejects"]]],
      [row(no, ok, ok), [["go", "accepts"], ["rust", "accepts"]]],
      [row(ok, bad, none), [["go", "bad output"]]],
      [row(bad, ok, ok), [["lean", "bad output"]]],
      [row(none, bad, ok), [["go", "bad output"]]],
      [row(ok, Answer.Accepted({ result: "1" }), ok), [["go", "another result"]]],
      [row(no, Answer.Rejected({ error: "x" }), no), [["go", "another error"]]],
    ]
    Array.forEach(cases, ([answers, mistakes]) => assert.deepStrictEqual(mistakesIn(verdict(answers)), Array.map(mistakes, ([runner, kind]) => ({ runner, kind }))))
  })
  it("a crash agrees with nothing, not even with the same crash", () =>
    Array.forEach([row(none, none, none), row(none, ok, ok), row(ok, none, Answer.NotAsked())], (r) => assert.deepStrictEqual(verdict(r), Verdict.NotCompared())))
})

describe("report", () => {
  const judged = (kind: string, answer: Answer): Judged => ({ kind, answers: row(answer, answer, answer), wrong: false })
  const three = tally([judged("Date", ok), judged("Date", no), judged("Time", ok)])
  const report: Report = { planned: 3, runners: ["go", "rust"], tally: three, findings: 0 }
  it("counts", () => {
    assert.deepStrictEqual(three, { cases: 3, kinds: { Date: 2, Time: 1 }, accepted: { Date: 1, Time: 1 }, compared: { go: 3, rust: 3 }, wrong: 0 })
    assert.deepStrictEqual(add(NOTHING, three), three)
    assert.deepStrictEqual(add(three, three).compared, { go: 6, rust: 6 })
  })
  it("a case without an answer of the judge is compared with nobody", () =>
    assert.deepStrictEqual(tally([{ kind: "Date", answers: row(none, ok, ok), wrong: false }]).compared, {}))
  it("is green only when all was compared and nothing found", () => {
    assert.deepStrictEqual(complaints(report), [])
    assert.deepStrictEqual(complaints({ ...report, findings: 1 }), [Complaint.Findings({ count: 1 })])
    assert.deepStrictEqual(complaints({ ...report, tally: { ...three, wrong: 1 } }), [Complaint.WrongAnswers({ cases: 1 })])
    assert.deepStrictEqual(complaints({ ...report, tally: { ...three, compared: { go: 3 } } }), [Complaint.NeverCompared({ runner: "rust" })])
    assert.deepStrictEqual(complaints({ ...report, tally: { ...three, compared: { go: 3, rust: 2 } } }), [Complaint.PartlyCompared({ runner: "rust", compared: 2, planned: 3 })])
    assert.deepStrictEqual(complaints({ ...report, tally: { ...three, cases: 2 } }), [Complaint.CasesLost({ cases: 2, planned: 3 })])
    assert.deepStrictEqual(complaints({ ...report, runners: [] }), [Complaint.NoRunners()])
    assert.deepStrictEqual(complaints({ planned: 0, runners: ["go"], tally: NOTHING, findings: 0 }), [Complaint.NoCases()])
  })
})

describe("cuts", () => {
  it("of a short text", () => assert.deepStrictEqual(cuts("abc"), ["", "bc", "ac", "ab"]))
  it.prop("each is shorter, and every single character is left out once", [Schema.String], ([text]) => {
    const chars = Array.fromIterable(text)
    const all = cuts(text)
    return Array.every(all, (c) => Array.fromIterable(c).length < chars.length)
      && Array.every(chars, (_, i) => Array.contains(all, Array.join(Array.remove(chars, i), "")))
  })
})

it("std/time shows and writes a case", () => {
  assert.strictEqual(time.write({ type: "Date", text: "é" }), "Date c3a9")
  assert.strictEqual(time.show({ type: "Date", text: "\n" }), 'Date("\\n")')
  assert.deepStrictEqual(time.read("maybe"), Option.none())
})
