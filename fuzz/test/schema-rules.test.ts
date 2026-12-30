/** The plain parts of the modes on schema files, rules and limits: reading lines, what is compared, and making cases smaller. */
import * as NodeServices from "@effect/platform-node/NodeServices"
import { assert, describe, it, layer } from "@effect/vitest"
import { Array, Effect, Iterable, Option, Result, String } from "effect"
import { Hex } from "effect/encoding"
import { completeList, DEFAULTS, type Limits } from "../src/plain/limits-gen.ts"
import { Answer, type HausError, Said } from "../src/core/answer.ts"
import { type Known, knownAs } from "../src/core/known.ts"
import { compared, Comparison, mistakesIn, verdict } from "../src/core/judge.ts"
import { readAnswers } from "../src/core/lines.ts"
import { between, firstOfEach, inTurn } from "../src/grammar/parts.ts"
import { KNOWN_SCHEMAS } from "../src/known.ts"
import { limitRunners } from "../src/modes/limits-runners.ts"
import { type LimitCase, limits } from "../src/modes/limits.ts"
import { type RuleFile, ruleFiles, smallerFiles } from "../src/modes/rule-files.ts"
import { byFile, byValue, fileLine, linesOf, valueLine, wantsAll } from "../src/modes/rule-lines.ts"
import { schemaFiles } from "../src/modes/schema-files.ts"
import type { SchemaText } from "../src/modes/schema-runners.ts"

const err = (code: string, details?: HausError["details"], line = 0, column = 0) => Answer.Rejected({ error: Option.some({ code, line, column, ...(details === undefined ? {} : { details }) }) })
const verdicts = (text: string) => Answer.Accepted({ result: { verdicts: text } })
const bad = (line: string) => Answer.BadOutput({ line })
const hex = Hex.encode

describe("a file of rules", () => {
  const read = (output: string, files: number) => readAnswers(output, files, fileLine, byFile)
  it("is one answer, with a verdict for each value", () =>
    assert.deepStrictEqual(
      read(`00000 load ok\n00000 0 ok\n00000 1 no ${hex("m")}\n00001 load err rule-invalid\n00002 load ok\n`, 3),
      Result.succeed([verdicts(`0 ok\n1 no ${hex("m")}`), err("rule-invalid", {}), verdicts("")]),
    ))
  it("that is left out is a failed run, so that it is looked for", () => assert.isTrue(Result.isFailure(read("00000 load ok\n00002 load ok\n", 3))))
  it("with a line that isn't the format's, out of order or twice, has no answer", () =>
    Array.forEach(
      ["00000 load ok\n00000 1 ok\n", "00000 load ok\n00000 0 ok\n00000 0 ok\n", "00000 0 ok\n", "00000 load ok\n00000 0 maybe\n", "00000 load ok\n00000 0 no 6\n", "00000 load err rule-invalid\n00000 0 ok\n", "00001 load ok\n", "00000 load ok\n00000 0 err step-budget\n", "00000 load err step-budget\n"],
      (output) => {
        const answers = Result.getOrElse(read(output, 1), () => [])
        assert.deepStrictEqual(Array.map(answers, (a) => a._tag), ["BadOutput"], output)
      },
    ))
  it("must have a verdict for each value, whoever else has too few", () => {
    assert.deepStrictEqual(wantsAll(1, verdicts("0 ok")), verdicts("0 ok"))
    assert.deepStrictEqual(wantsAll(2, verdicts("0 ok")), bad("1 verdicts for 2 values"))
    assert.deepStrictEqual(wantsAll(2, err("rule-invalid")), err("rule-invalid"))
  })
  it("gives its lines back", () => assert.deepStrictEqual([linesOf(verdicts("0 ok\n1 ok")), linesOf(verdicts("")), linesOf(err("rule-invalid"))], [["load ok", "0 ok", "1 ok"], ["load ok"], ["load err rule-invalid"]]))
})

describe("values of one schema", () => {
  const read = (output: string, values: number) => readAnswers(output, values, valueLine, byValue)
  it("have a verdict each, over any number of files", () =>
    assert.deepStrictEqual(
      read(`00000 load ok\n00000 0 ok\n00000 1 no ${hex("own")}\n00001 load ok\n00001 0 at $[1] ${hex("part")}\n00001 1 err type-mismatch\n`, 4),
      Result.succeed([Answer.Accepted({ result: {} }), err("rule-rejected", { path: "of the type", message: "own" }), err("rule-rejected", { path: "$[1]", message: "part" }), err("type-mismatch", {})]),
    ))
  it("have none when the schema doesn't load, or a line is out of place", () => {
    assert.deepStrictEqual(read("00000 load err rule-invalid\n", 1), Result.succeed([bad("00000 load err rule-invalid")]))
    assert.deepStrictEqual(read("00000 load ok\n00000 1 ok\n", 1), Result.succeed([bad("00000 1 ok")]))
    assert.deepStrictEqual(read("00000 load ok\ndebug: 1\n", 1), Result.succeed([bad("debug: 1")]))
  })
  it("differ by message and path, not only by code", () => {
    const kinds = (go: Answer) => Array.map(mistakesIn(verdict({ judge: err("rule-rejected", { path: "$[1]", message: "m" }), others: [{ runner: "go", answer: go }], broken: [] })), (m) => m.kind)
    assert.deepStrictEqual(kinds(err("rule-rejected", { path: "$[1]", message: "other" })), ["another message"])
    assert.deepStrictEqual(kinds(err("rule-rejected", { path: "$[0]", message: "m" })), ["another path"])
    assert.deepStrictEqual(kinds(err("rule-rejected", {})), ["no result"])
    assert.deepStrictEqual(kinds(err("rule-rejected", { path: "$[1]", message: "m" })), [])
  })
})

describe("files of rules", () => {
  const type = (name: string) => `type ${name} = closed < ${name} String >\n  by "x"\n  where ${name}(s):\n    len(s) > 0 otherwise "a",\n    len(s) < 9 otherwise "b",\n  ok ${name}("a")\n  bad ${name}("")`
  const file: RuleFile = { kind: "rules", text: `${type("A")}\n\n${type("B")}\n`, cases: [{ type: "A", s: "" }, { type: "=B", s: 'B("")' }], expect: Option.some([]), derivation: Option.none() }
  it("get smaller by a definition with its values, by values, and by a condition", () => {
    const parts = smallerFiles(file)
    assert.deepStrictEqual(Array.map(Array.take(parts, 2), (p) => [p.text, p.cases.length]), [[`${type("B")}\n`, 1], [`${type("A")}\n`, 1]])
    assert.deepStrictEqual(Array.map(Array.filter(parts, (p) => p.text === file.text), (p) => p.cases.length), [0, 1, 1])
    assert.strictEqual(Array.countBy(parts, (p) => p.cases.length === 2 && p.text.length < file.text.length), 4)
    // What was known about the whole isn't known about a part.
    assert.isTrue(Array.every(parts, (p) => Option.isNone(p.expect)))
  })
  it("are judged by a second reference, where it has a say", () => {
    const meaning = { patterns: [], types: [{ name: "A", is: { k: "lit", s: "x" }, isMsg: "m", conds: [] }] } as const
    const known: RuleFile = { ...file, cases: [{ type: "A", s: "x" }, { type: "A", s: "y" }], meaning }
    const laws = (said: Said) => ruleFiles.laws(known, said).length
    const right = `0 ok\n1 no ${hex("m")}`
    assert.deepStrictEqual([laws(Said.Accepted({ result: { verdicts: right } })), laws(Said.Accepted({ result: { verdicts: "0 ok\n1 ok" } }))], [0, 1])
    // It can miss an ambiguity, and doesn't count sizes.
    const refused = (code: string) => laws(Said.Rejected({ error: Option.some({ code, line: 0, column: 0 }) }))
    assert.deepStrictEqual(Array.map(["rule-invalid", "rule-too-large", "schema-syntax"], refused), [0, 0, 1])
  })
})

describe("schema files", () => {
  const next = Option.some(Uint8Array.of(0x31))
  const before = { text: Uint8Array.of(0x20), kind: "before a mistake", next } as const
  it("have one mistake only if they load without it", () => {
    const kinds = (answer: Answer) => Array.map(Array.flatten(schemaFiles.follow([[before, answer]])), (c) => [c.kind, schemaFiles.open?.(c)])
    assert.deepStrictEqual(kinds(Answer.Accepted({ result: {} })), [["one mistake", false]])
    assert.deepStrictEqual(kinds(err("unknown-type")), [["several mistakes", true]])
    assert.deepStrictEqual(kinds(Answer.NotAsked()), [["several mistakes", true]])
    assert.isEmpty(schemaFiles.follow([[{ ...before, next: Option.none() }, err("unknown-type")]]))
  })
  it("with several mistakes are refused with any code", () => {
    const refused = (code: string) => Said.Rejected({ error: Option.some({ code, line: 0, column: 0 }) })
    const isWrong = (open: boolean, go: Said) => Comparison.$is("Wrong")(compared(refused("unknown-type"), go, open))
    assert.deepStrictEqual([isWrong(false, refused("wrong-arity")), isWrong(true, refused("wrong-arity")), isWrong(true, Said.Accepted({ result: {} }))], [true, false, true])
  })
})

describe("known differences", () => {
  const entry: Known<SchemaText> = { example: "type T = _ Int", why: "a test", runners: ["go"], codes: { judge: "underscore-type", says: "schema-syntax" }, like: ({ text: t }) => /\b_\b/.test(new TextDecoder().decode(t)) }
  const is = knownAs([entry])
  const text = (t: string) => ({ text: new TextEncoder().encode(t) })
  const refused = (code: string) => Said.Rejected({ error: Option.some({ code, line: 0, column: 0 }) })
  const known = (t: string, runner: string, lean: string, says: string) => Option.isSome(is(text(t), runner, refused(lean), refused(says)))
  it("are told by input, runner and both codes, and there is none today", () => {
    assert.isEmpty(KNOWN_SCHEMAS)
    assert.isTrue(known("type T = _ Int", "go", "underscore-type", "schema-syntax"))
    assert.isFalse(known("type T = _ Int", "zig", "underscore-type", "schema-syntax"))
    assert.isFalse(known("type T = _ Int", "go", "underscore-type", "unknown-type"))
    assert.isFalse(known("type T = Int", "go", "underscore-type", "schema-syntax"))
    assert.isFalse(Option.isSome(is(text("type T = _ Int"), "go", refused("underscore-type"), Said.Accepted({ result: {} }))))
  })
})

describe("long lists", () => {
  const letters = { size: (n: number) => n * 2, at: (n: number, i: number) => `${n}.${i}` }
  it("have a part between two sizes", () => {
    const part = between(letters, 2, 3)
    assert.deepStrictEqual(Array.makeBy(part.size, part.at), ["2.0", "2.1", "2.2", "2.3", "3.0", "3.1", "3.2", "3.3", "3.4", "3.5"])
  })
  it("come in turn, each entry once before one comes again, and another part for the next seed", () => {
    const lists = [{ size: 10, at: (i: number) => `a${i}` }, { size: 7, at: (i: number) => `b${i}` }]
    const some = (seed: number) => Array.fromIterable(Iterable.take(inTurn(lists)(seed), 20))
    assert.strictEqual(Array.dedupe(Array.filter(some(1), (e) => String.startsWith("a")(e))).length, 10)
    assert.notDeepEqual(some(1), some(2))
  })
  it("give the first entry for each row", () => assert.deepStrictEqual(firstOfEach([["a"], ["a"], ["a", "b"], ["c"]], (rows) => rows), [["a"], ["a", "b"], ["c"]]))
})

describe("limits", () => {
  const of = (kind: LimitCase["kind"], text: string, l: Partial<Limits> = {}, more: Partial<LimitCase> = {}): LimitCase => ({ kind, bytes: new TextEncoder().encode(text), limits: { ...DEFAULTS, ...l }, ...more })
  const asked = (name: string, c: LimitCase, line: string) =>
    Effect.map(limitRunners("/nowhere"), ({ judge, others }) =>
      Option.flatMap(Array.findFirst([...judge.runners, ...others], (r) => r.name === name), (r) =>
        Option.flatMap(r.asks.question(c), (q) => Option.map(q.read(line), (answer) => q.about?.(c, answer) ?? answer))))
  const cases: ReadonlyArray<readonly [string, string, LimitCase, string, Option.Option<Answer>]> = [
    ["a canonical form", "go", of("parse", "1"), "ok 1", Option.some(Answer.Accepted({ result: { "canonical form": "1" } }))],
    ["a place in the text", "go", of("parse", "1"), "err 1:2 missing-comma x", Option.some(err("missing-comma", {}, 1, 2))],
    ["a place in JSON", "go", of("json-read", "1"), "err $[0]:1:2 json-syntax x", Option.some(err("json-syntax", { path: "$[0]" }, 1, 2))],
    ["a path alone", "go", of("json-read", "1"), "err $._haus haus-json-form", Option.some(err("haus-json-form", { path: "$._haus" }))],
    ["no place where the spec leaves it open", "go", of("json-read", "1"), "err $.a nesting-too-deep x", Option.some(err("nesting-too-deep", {}))],
    ["either code for a number that breaks off", "go", of("json-read", "1.", { number: 1 }), "err $:1:1 number-too-long x", Option.some(err("json-syntax", { path: "$" }, 1, 1))],
    ["a skip that the table has", "go", of("parse", "1", { text: 0 }), "skip", Option.some(Answer.SitsOut())],
    ["a skip that it hasn't", "go", of("parse", "1"), "skip", Option.some(bad("skip"))],
    ["a depth that is refused, as it isn't supported", "zig", of("parse", "1", { depth: 257 }), "err 1:1 unsupported-depth x", Option.some(Answer.SitsOut())],
    ["a depth that should have been refused", "zig", of("parse", "1", { depth: 257 }), "ok 1", Option.some(bad("a depth that it doesn't support, and no unsupported-depth"))],
    ["Lean, not asked", "lean", of("parse", "[]", { depth: 10_000 }, { withoutLean: true, want: "ok" }), "err 1:1 text-too-long", Option.some(Answer.SitsOut())],
    ["no line of the format", "go", of("parse", "1"), "panic: 1:1 x", Option.none()],
  ]
  layer(NodeServices.layer)("read", (it) =>
    Array.forEach(cases, ([what, name, c, line, want]) =>
      it.effect(what, () => Effect.map(asked(name, c, line), (got) => assert.deepStrictEqual(got, want)))))

  it("hold Lean to how a case was made", () => {
    const mode = limits(false)
    const c = of("parse", "123", { text: 2 }, { want: { code: "text-too-long", at: "1:1" } })
    const laws = (answer: Said) => mode.laws(c, answer).length
    const said = (code: string, line: number) => Said.Rejected({ error: Option.some({ code, line, column: 1 }) })
    assert.deepStrictEqual([laws(said("text-too-long", 1)), laws(said("text-too-long", 2)), laws(said("number-too-long", 1)), laws(Said.Accepted({ result: {} }))], [0, 1, 1, 1])
  })
  it("know what is right of nearly every listed case", () => assert.isBelow(Array.countBy(completeList(), (c) => c.want === undefined), 800))
})
