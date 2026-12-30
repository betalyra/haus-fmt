/** The plain parts of the text modes: the runners' lines, the values in them, and Lean's two answers for a stream. */
import { assert, describe, it } from "@effect/vitest"
import { Array, Option } from "effect"
import { Answer } from "../src/core/answer.ts"
import { cuts } from "../src/core/shrink.ts"
import { limitsLine, textLine } from "../src/core/text-lines.ts"
import { stringsText, valuesText } from "../src/core/values.ts"
import { streamTruth } from "../src/modes/text-runners.ts"
import { showText } from "../src/modes/text.ts"

const err = (code: string, line: number, column: number) => Answer.Rejected({ error: Option.some({ code, line, column }) })
const read = textLine("values", valuesText)

describe("a line", () => {
  it("gives the values, whatever the order of keys and the blanks", () => {
    const one = read('ok [{"rec":{"b":"x","a":{"num":"1"}}}]')
    assert.isTrue(Option.isSome(one))
    assert.deepStrictEqual(read('ok [ {"rec": {"a": {"num": "1"}, "b": "\\u0078"}} ]'), one)
    assert.notDeepEqual(read('ok [{"rec":{"b":"x","a":{"num":"1.0"}}}]'), one)
  })
  it("gives the error", () => {
    assert.deepStrictEqual(read("err 1 12 missing-comma expected ','"), Option.some(err("missing-comma", 1, 12)))
    assert.deepStrictEqual(read("err 0 0 invalid-utf8"), Option.some(err("invalid-utf8", 0, 0)))
    assert.deepStrictEqual(limitsLine("err 1:12 missing-comma expected ','"), Option.some(err("missing-comma", 1, 12)))
    assert.deepStrictEqual(limitsLine("ok {a:1},2"), Option.some(Answer.Accepted({ result: {} })))
  })
  it("is nothing when it isn't the protocol's", () =>
    Array.forEach(
      ["", "ok", "ok ", "ok 1", 'ok "x"', "ok [1]", 'ok [{"rec":{"a":1}}]', "ok [null]", "ok [true]", "ok [", "err", "err 1", "err 1 2", "err -1 2 missing-comma", "err 1:2 missing-comma", "err 1 2 missing-comma!", "error: 1 2 missing-comma", "err 1 2 Missing x", "panic: err 1 2 missing-comma"],
      (line) => assert.isTrue(Option.isNone(read(line)), line),
    ))
  it("of canonical forms has strings only", () => {
    assert.deepStrictEqual(stringsText('["1", "\\u0061"]'), Option.some('["1","a"]'))
    assert.deepStrictEqual(Array.map(['[{"num":"1"}]', '"1"', "[1]", "["], stringsText), Array.replicate(Option.none(), 4))
  })
})

describe("what a stream reader must give", () => {
  const values = Answer.Accepted({ result: { values: "[]" } })
  const ok = Answer.Accepted({ result: {} })
  const comma = err("missing-comma", 1, 3)
  const utf8 = err("invalid-utf8", 0, 0)
  it("is what the whole text gives", () => {
    assert.deepStrictEqual(streamTruth([values, ok]), values)
    assert.deepStrictEqual(streamTruth([comma, comma]), comma)
  })
  it("is the first error of the stream when the text isn't UTF-8 (spec §6, In order)", () => {
    assert.deepStrictEqual(streamTruth([utf8, comma]), comma)
    assert.deepStrictEqual(streamTruth([utf8, utf8]), utf8)
  })
  it("is a contradiction for every other difference", () =>
    Array.forEach([[values, comma], [comma, ok], [utf8, ok], [comma, err("missing-comma", 1, 4)], [comma, utf8]] as const, ([whole, streamed]) =>
      assert.isTrue(Answer.$is("Contradiction")(streamTruth([whole, streamed])))))
  it("is unknown when Lean gives one of the two answers only", () => {
    const bad = Answer.BadOutput({ line: "?" })
    assert.deepStrictEqual(streamTruth([bad, ok]), bad)
    assert.deepStrictEqual(streamTruth([values, bad]), bad)
    assert.deepStrictEqual(streamTruth([values]), Answer.NotAsked())
  })
})

it("a text is shown so that it can be used again", () => {
  assert.strictEqual(showText(Uint8Array.of(0x22, 0x0a)), '"\\"\\n"')
  assert.strictEqual(showText(Uint8Array.of(0x31, 0xff)), 'x"31ff" ("1\uFFFD")')
})

it("a list is cut to nothing, to halves, and to all but one", () => assert.deepStrictEqual(cuts([1, 2, 3, 4]), [[], [3, 4], [1, 2], [2, 3, 4], [1, 3, 4], [1, 2, 4], [1, 2, 3]]))
