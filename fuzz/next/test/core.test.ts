/** The plain parts: reading lines, judging, counting, shrinking. */
import { assert, describe, it } from "@effect/vitest"
import { Array, Option, Result as Outcome, Schema } from "effect"
import { Answer, Failure, type Result } from "../src/core/answer.ts"
import { type Answers, type Kind, mistakesIn, verdict, Verdict } from "../src/core/judge.ts"
import { readAnswers } from "../src/core/lines.ts"
import { add, Complaint, complaints, type Judged, NOTHING, type Report, tally } from "../src/core/report.ts"
import { cutText } from "../src/core/shrink.ts"
import { timeLine, writeTime } from "../src/modes/time-runners.ts"
import { time } from "../src/modes/time.ts"

const ok = Answer.Accepted({ result: {} })
const no = Answer.Rejected({ error: Option.none() })
const gives = (result: Result) => Answer.Accepted({ result })
const err = (code: string, line: number, column: number) => Answer.Rejected({ error: Option.some({ code, line, column }) })
const none = Answer.NoAnswer({ failure: Failure.make({ _tag: "Exited", code: 1, stderr: "" }) })
const bad = Answer.BadOutput({ line: "?" })
const row = (judge: Answer, go: Answer, rust: Answer): Answers => ({ judge, others: [{ runner: "go", answer: go }, { runner: "rust", answer: rust }], broken: [] })

describe("lines", () => {
  const read = (output: string, cases: number) => readAnswers(output, cases, timeLine)
  it("one for each case", () => assert.deepStrictEqual(read("ok\nno\n", 2), Outcome.succeed([ok, no])))
  it("anything else is bad output, never a rejection", () =>
    Array.forEach(["", "o", "OK", " ok", "ok ", "ok\r", "\uFEFFok", "err", "error: cannot open file", "panic: no", "no 1"], (line) =>
      assert.deepStrictEqual(read(`${line}\n`, 1), Outcome.succeed([Answer.BadOutput({ line })]), line)))
  it("too few, too many, or cut off: no answers at all", () => {
    assert.deepStrictEqual(read("", 1), Outcome.fail(Failure.make({ _tag: "WrongLineCount", lines: 0, cases: 1 })))
    assert.deepStrictEqual(read("ok\n\n", 1), Outcome.fail(Failure.make({ _tag: "WrongLineCount", lines: 2, cases: 1 })))
    assert.deepStrictEqual(read("ok\nno", 2), Outcome.fail(Failure.make({ _tag: "CutOff" })))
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
      [row(gives({ text: "1", more: "2" }), gives({ text: "2" }), gives({ text: "1" })), [["go", "another text"]]],
      // Fewer parts than the judge may be given, but not none, and none that the judge doesn't know.
      [row(gives({ text: "1" }), ok, gives({ other: "1" })), [["go", "no result"], ["rust", "another other"]]],
      [row(err("missing-comma", 1, 2), err("missing-colon", 1, 2), err("missing-comma", 1, 3)), [["go", "another code"], ["rust", "another place"]]],
      [row(err("missing-comma", 1, 2), no, err("missing-comma", 2, 2)), [["go", "another code"], ["rust", "another place"]]],
      [row(Answer.Contradiction({ texts: [] }), ok, no), [["lean", "contradicts itself"]]],
    ]
    Array.forEach(cases, ([answers, mistakes]) => assert.deepStrictEqual(mistakesIn(verdict(answers)), Array.map(mistakes, ([runner, kind]) => ({ runner, kind }))))
  })
  it("compares the place of every error but of invalid UTF-8 (spec §8)", () => {
    const mistakes = (code: string) => mistakesIn(verdict(row(err(code, 1, 7), err(code, 0, 0), err(code, 1, 7))))
    assert.deepStrictEqual(mistakes("invalid-utf8"), [])
    assert.deepStrictEqual(mistakes("missing-comma"), [{ runner: "go", kind: "another place" }])
  })
  it("holds the judge to the spec's rules, whoever agrees with it", () =>
    assert.deepStrictEqual(mistakesIn(verdict({ ...row(ok, ok, ok), broken: ["a rule"] })), [{ runner: "lean", kind: "breaks a rule" }]))
  it("a crash agrees with nothing, not even with the same crash", () =>
    Array.forEach([row(none, none, none), row(none, ok, ok), row(ok, Answer.SitsOut(), Answer.SitsOut()), row(ok, none, Answer.NotAsked())], (r) => assert.deepStrictEqual(verdict(r), Verdict.NotCompared())))
})

describe("report", () => {
  const judged = (kind: string, answer: Answer): Judged => ({ kind, answers: row(answer, answer, answer), wrong: false })
  const three = tally([judged("Date", ok), judged("Date", no), judged("Time", ok)])
  const report: Report = { planned: 3, made: 3, runners: ["go", "rust"], tally: three, findings: 0 }
  it("counts", () => {
    assert.deepStrictEqual(three, { cases: 3, kinds: { Date: 2, Time: 1 }, accepted: { Date: 1, Time: 1 }, compared: { go: 3, rust: 3 }, satOut: {}, beyond: {}, known: {}, rows: {}, wrong: 0 })
    assert.deepStrictEqual(add(NOTHING, three), three)
    assert.deepStrictEqual(add(three, three).compared, { go: 6, rust: 6 })
  })
  it("a case without an answer of the judge is compared with nobody", () =>
    assert.deepStrictEqual(tally([{ kind: "Date", answers: row(none, ok, ok), wrong: false }]).compared, {}))
  it("a runner may sit out cases, but not all", () => {
    const half = tally([judged("Date", ok), { kind: "Date", answers: row(ok, Answer.SitsOut(), ok), wrong: false }])
    assert.deepStrictEqual(half.satOut, { go: 1 })
    assert.deepStrictEqual(complaints({ ...report, tally: half }), [])
    const never = tally([{ kind: "Date", answers: row(ok, Answer.SitsOut(), ok), wrong: false }])
    assert.deepStrictEqual(complaints({ ...report, tally: never }), [Complaint.NeverCompared({ runner: "go" })])
    // Sitting out doesn't hide an answer that is missing.
    const lost = add(half, tally([{ kind: "Date", answers: row(ok, none, ok), wrong: false }]))
    assert.deepStrictEqual(complaints({ ...report, tally: lost }), [Complaint.PartlyCompared({ runner: "go", compared: 1, due: 2 })])
  })
  it("is green only when all was compared and nothing found", () => {
    assert.deepStrictEqual(complaints(report), [])
    assert.deepStrictEqual(complaints({ ...report, findings: 1 }), [Complaint.Findings({ count: 1 })])
    assert.deepStrictEqual(complaints({ ...report, tally: { ...three, wrong: 1 } }), [Complaint.WrongAnswers({ cases: 1 })])
    assert.deepStrictEqual(complaints({ ...report, tally: { ...three, compared: { go: 3 } } }), [Complaint.NeverCompared({ runner: "rust" })])
    assert.deepStrictEqual(complaints({ ...report, tally: { ...three, compared: { go: 3, rust: 2 } } }), [Complaint.PartlyCompared({ runner: "rust", compared: 2, due: 3 })])
    assert.deepStrictEqual(complaints({ ...report, made: 2 }), [Complaint.CasesLost({ cases: 2, planned: 3 })])
    assert.deepStrictEqual(complaints({ ...report, runners: [] }), [Complaint.NoRunners()])
    assert.deepStrictEqual(complaints({ planned: 0, made: 0, runners: ["go"], tally: NOTHING, findings: 0 }), [Complaint.NoCases(), Complaint.NeverCompared({ runner: "go" })])
  })
})

describe("cuts", () => {
  it("of a short text", () => assert.deepStrictEqual(cutText("abc"), ["", "bc", "ac", "ab"]))
  it.prop("each is shorter, and every single character is left out once", [Schema.String], ([text]) => {
    const chars = Array.fromIterable(text)
    const all = cutText(text)
    return Array.every(all, (c) => Array.fromIterable(c).length < chars.length)
      && Array.every(chars, (_, i) => Array.contains(all, Array.join(Array.remove(chars, i), "")))
  })
})

it("std/time shows and writes a case", () => {
  assert.strictEqual(writeTime({ type: "Date", text: "é" }), "Date c3a9")
  assert.strictEqual(time.show({ type: "Date", text: "\n" }), 'Date("\\n")')
  assert.deepStrictEqual(timeLine("maybe"), Option.none())
})
