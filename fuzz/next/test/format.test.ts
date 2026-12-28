/** The format mode's plain parts: which questions follow, what Lean is held to, and what a writer must give. */
import * as NodeServices from "@effect/platform-node/NodeServices"
import { assert, layer } from "@effect/vitest"
import { Array, Effect, Option, Order } from "effect"
import { Answer } from "../src/core/answer.ts"
import { format, FormatCase, type Layout, type Style } from "../src/modes/format.ts"
import { formatRunners } from "../src/modes/format-runners.ts"
import type { Batch } from "../src/run/input.ts"

const bytes = (text: string): Uint8Array => new TextEncoder().encode(text)
const layoutOf = (style: Style, more: Partial<Layout> = {}): Layout => ({ style, indent: 2, width: 80, stream: false, ...more })
const document = (text: string, style: Style, before: Option.Option<Answer> = Option.none()) => FormatCase.Document({ text: bytes(text), layout: layoutOf(style), before })
const values = (text: string, style: Style, more: Partial<Layout> = {}) => FormatCase.Values({ text: bytes(text), layout: layoutOf(style, more), before: Option.none() })
const text = (out: string) => Answer.Accepted({ result: { text: out } })
const written = (each: string, file: string) => Answer.Accepted({ result: { values: each, file } })
const comma = Answer.Rejected({ error: Option.some({ code: "missing-comma", line: 1, column: 3 }) })

layer(NodeServices.layer)("the format mode", (it) => {
  /** What Lean answers for the text `[1,2]`, with a comment. */
  const answers = (c: FormatCase): Answer =>
    FormatCase.$is("Values")(c)
      ? written('["[1, 2]"]', "[1, 2]\n")
      : text(c.layout.style === "pretty" ? "[1, 2]\n" : c.layout.style === "compact" ? "[1, 2]\n" : "[1,2]\n")

  it.effect("asks for every layout, for each once more, for both others as pretty, and for the values", () =>
    Effect.gen(function* () {
      const mode = yield* format
      const all = (cases: Batch<FormatCase>): ReadonlyArray<string> => [
        ...Array.map(cases, mode.kind),
        ...Array.flatMap(mode.follow(Array.map(cases, (c) => [c, answers(c)] as const)), all),
      ]
      assert.deepStrictEqual(Array.sort(all([document("[1,2] // c", "pretty")]), Order.String), [
        "compact → compact", "compact → pretty", "format compact", "format minimised", "format pretty", "minimised → minimised",
        "minimised → pretty", "pretty → pretty", "write compact", "write minimised", "write pretty",
      ])
    }))

  it.effect("knows what has to come out when Lean's text is formatted again", () =>
    Effect.gen(function* () {
      const mode = yield* format
      const musts = (c: FormatCase, answer: Answer) =>
        Array.flatMap(Array.flatten(mode.follow([[c, answer]])), (n) => (FormatCase.$is("Again")(n) ? [[mode.kind(n), n.must] as const] : []))
      assert.deepStrictEqual(musts(document("1", "pretty"), text("1\n")), [["pretty → pretty", Option.some("1\n")]])
      const [again] = Array.filter(Array.flatten(mode.follow([[document("1", "minimised", Option.some(text("1 \n"))), text("1\n")]])), (n) => mode.kind(n) === "compact → pretty")
      assert.isDefined(again)
      if (again !== undefined) assert.deepStrictEqual(musts(again, text("pretty\n")), [["minimised → pretty", Option.some("pretty\n")]])
    }))

  it.effect("asks for the other layouts and the values also when a text is rejected", () =>
    Effect.gen(function* () {
      const mode = yield* format
      const next = mode.follow([[document("1 2", "pretty"), comma]])
      assert.deepStrictEqual(Array.map(Array.flatten(next), mode.kind), ["format compact", "write pretty", "write compact", "write minimised"])
    }))

  it.effect("holds Lean to the rules of spec §11", () =>
    Effect.gen(function* () {
      const mode = yield* format
      const again = (from: Style, style: Style, source: string, must: Option.Option<string>) =>
        FormatCase.Again({ text: bytes(source), layout: layoutOf(style), from, source: bytes(source), must, minimised: Option.none() })
      const broken = (c: FormatCase, answer: Answer) => Option.match(Option.liftPredicate(answer, (a) => Answer.$is("Accepted")(a) || Answer.$is("Rejected")(a)), { onNone: () => [], onSome: (a) => mode.laws(c, a) })
      const none: ReadonlyArray<readonly [FormatCase, Answer]> = [
        [document("[1,2] // c", "pretty"), text("[1, 2] // c\n")],
        [document("1 2", "compact", Option.some(comma)), comma],
        [values("[1,2]", "minimised"), written('["[1,2]"]', "[1,2]\n")],
        [values("1", "compact", { stream: true }), written('["1"]', "1,\n")],
        // A comma after the item in the stream, but not after the value alone.
        [values("1", "pretty", { stream: true }), written('["1"]', "1,\n")],
        [again("compact", "compact", "[1, 2]\n", Option.some("[1, 2]\n")), text("[1, 2]\n")],
        [again("minimised", "pretty", "[1, 2] // c\n", Option.some("[1, 2]\n")), text("[1, 2]\n")],
      ]
      Array.forEach(none, ([c, answer]) => assert.deepStrictEqual(broken(c, answer), [], mode.show(c)))
      const some: ReadonlyArray<readonly [FormatCase, Answer, string]> = [
        [document("[1,2] // c", "pretty"), text("[1, 2]\n"), "comments: pretty"],
        [document("[1,2]", "pretty"), text("[1, 3]\n"), "values: pretty"],
        [document("[1,2]", "pretty"), text("[1,2]\n"), "spacing: pretty"],
        [document("1 2", "compact", Option.some(text("1\n"))), comma, "the same error in every layout"],
        [document("1", "compact", Option.some(comma)), text("1\n"), "the same error in every layout"],
        [values("[1,2]", "minimised"), written('["[1,3]"]', "[1,2]\n"), "each written value reads as it was"],
        [values("[1,2]", "minimised"), written('["[1,2]"]', "[1,3]\n"), "the written file reads as it was"],
        [values("[1,2]", "minimised"), written('["[1,\\n2]"]', "[1,2]\n"), "a value is on one line"],
        [values("[1,2]", "minimised"), written('["[1, 2]"]', "[1,2]\n"), "spacing"],
        [values("[1,2]", "minimised"), written('["[1,2]"]', "[1, 2]\n"), "spacing"],
        [values("1", "pretty", { stream: true }), written('["1"]', "1\n"), "stream"],
        [again("compact", "compact", "[1, 2]\n", Option.some("[1, 2]\n")), text("[1,2]\n"), "formatting again changes nothing"],
        [again("minimised", "pretty", "1\n", Option.some("1\n")), text("1\n\n"), "minimised → pretty is compact → pretty"],
        [again("minimised", "pretty", "1\n", Option.none()), text("2\n"), "minimised → pretty is pretty without comments"],
        [again("pretty", "pretty", "1\n", Option.some("1\n")), comma, "what a layout writes is haus"],
      ]
      Array.forEach(some, ([c, answer, rule]) => assert.include(broken(c, answer), rule))
    }))

  it.effect("forgets what it knew of a text when it makes it smaller", () =>
    Effect.gen(function* () {
      const mode = yield* format
      const small = mode.smaller(document("12", "compact", Option.some(comma)))
      assert.deepStrictEqual(small, [document("", "compact"), document("2", "compact"), document("1", "compact")])
    }))

  it.effect("asks for a stream where the batch is one, and has Lean's for writers that write nothing else", () =>
    Effect.gen(function* () {
      const { judge, others } = yield* formatRunners("/nowhere")
      const args = (c: FormatCase) => Array.map(Array.getSomes(Array.map([...judge.runners, ...others], (r) => r.asks.question(c))), (q) => Array.contains(q.args("DIR", 1), "--stream"))
      assert.deepStrictEqual(Array.dedupe(args(values("1", "compact"))), [false])
      assert.deepStrictEqual(Array.dedupe(args(values("1", "compact", { stream: true }))), [true])
      const lean = Option.flatMap(Array.headNonEmpty(judge.runners).asks.question(values("1", "compact")), (q) => q.read('ok {"values":["1","2"],"file":"1,\\n2,\\n"}'))
      assert.deepStrictEqual(lean, Option.some(Answer.Accepted({ result: { values: '["1","2"]', file: "1,\n2,\n", stream: "1,\n2,\n" } })))
    }))

  it.effect("wants from a writer all that its binding has", () =>
    Effect.gen(function* () {
      const { judge, others } = yield* formatRunners("/nowhere")
      const answersTo = (name: string, c: FormatCase, line: string) =>
        Option.map(Option.flatMap(Array.findFirst([...judge.runners, ...others], (r) => r.name === name), (r) => r.asks.question(c)), (q) => Option.isSome(q.read(line)))
      const compact = values("1", "compact")
      assert.deepStrictEqual(answersTo("go", compact, 'ok {"values":["1"],"file":"1\\n"}'), Option.some(true))
      assert.deepStrictEqual(answersTo("go", compact, 'ok {"values":["1"],"file":null}'), Option.some(false))
      assert.deepStrictEqual(answersTo("rust", compact, 'ok {"values":["1"],"file":"1\\n"}'), Option.some(false))
      assert.deepStrictEqual(answersTo("rust", compact, 'ok {"values":["1"],"file":"1\\n","stream":"1,\\n"}'), Option.some(true))
      assert.deepStrictEqual(answersTo("roc", compact, 'ok {"values":["1"]}'), Option.some(false))
      assert.deepStrictEqual(answersTo("rust", values("1", "pretty"), "ok"), Option.none())
      assert.deepStrictEqual(answersTo("roc", document("1", "compact"), "ok"), Option.none())
    }))
})
