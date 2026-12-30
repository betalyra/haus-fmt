/** The value modes: the same seed gives the old fuzzer's cases, what is counted apart, and what is never let through. Needs no runner but Node. */
import * as NodeServices from "@effect/platform-node/NodeServices"
import { assert, describe, it, layer } from "@effect/vitest"
import { Array, Crypto, Effect, FileSystem, Iterable, Layer, Option, Record, Stream } from "effect"
import { Hex } from "effect/encoding"
import { allErrorsCases, type Issue } from "../../src/all-errors-cases.ts"
import { Rng } from "../../src/generate.ts"
import { Obj } from "../../src/json-gen.ts"
import type { Env } from "../../src/schema-gen.ts"
import { parseSchemaFile } from "../../../typescript/packages/haus/dist/index.js"
import { Answer, answerText, type HausError, Said } from "../src/core/answer.ts"
import { type Answers, Comparison } from "../src/core/judge.ts"
import { knownAs, repaired } from "../src/core/known.ts"
import { LEFT_TO_ALL_ERRORS } from "../src/values/schema-runners.ts"
import { tableOf } from "../src/coverage/table.ts"
import { suiteFiles } from "../src/modes/text.ts"
import { Findings } from "../src/run/findings.ts"
import { Processes } from "../src/run/processes.ts"
import { compareIssues } from "../src/values/all-errors.ts"
import { oneTruth } from "../src/values/all-errors-runners.ts"
import { isThere, type JsonCase, jsonMode, jsonText, randomCases } from "../src/values/json.ts"
import { knownIn, type KnownValue } from "../src/values/known.ts"
import { valueLine } from "../src/values/lines.ts"
import { schemaMode, type SchemaCase } from "../src/values/schema.ts"
import { agreedTruth } from "../src/values/schema-runners.ts"
import { checking } from "../src/values/second-opinion.ts"
import { isLeak, suspects } from "../src/values/secrets.ts"
import { smallerHaus, smallerJson } from "../src/values/shrink.ts"
import { type Suite, suitesOf } from "../src/values/suites.ts"
import { examples, smallTypes, smallValues } from "../src/values/value-lists.ts"
import { catalogue, grammar } from "./spec.ts"

const ROOT = `${import.meta.dirname}/../../..`

/**
 * SHA-256 of the old modes' cases, a line for each as the runners get it: 20,000 of `--schema` and `--all-errors`, and the 4000 of `--json` that write with a schema.
 * They were the same before and after the generators moved (611357b3). They change with each schema file in test-suite and
 * fuzz: then write the new ones here. When none of those has changed, a generator has.
 */
const OLD = [
  { seed: 7, schema: "8aefd67579c2053e542a919de6f9b365f718e00907a36cdc63a2f6fd659991ec", allErrors: "42367a41671d0456be3b903bbf84ef6af438c65391bc0a55d58f4e925495a699", write: "13aab00ae1bd78101afbb66d9a2b06379f6bcb522e2db5b52b086caa511bf9ad" },
  { seed: 536646, schema: "5f109e97c42d38b0ad0f1ea45892ee4411ba7cca12a694256a0bd139c801f6a5", allErrors: "69fa22f2ed0d8b2e390c6bd48fe02544eb430243c1781b24493826930379aefa", write: "c1c8b824dfe776cd8a9261d37cd652915a9fb3f179633faf90885537a74731ca" },
] as const

const hash = Effect.fn("hash")(function* (lines: Iterable<string>) {
  const crypto = yield* Crypto.Crypto
  const digest = yield* crypto.digest("SHA-256", new TextEncoder().encode(Array.join(Array.map(Array.fromIterable(lines), (line) => `${line}\n`), "")))
  return Hex.encode(digest)
})
const all = (): string => "all"

/** The schema files of this checkout, read as a run reads them. */
const loaded = (folders: ReadonlyArray<string>, untyped: ReadonlyArray<string> = []) =>
  Effect.gen(function* () {
    const fs = yield* FileSystem.FileSystem
    const dir = yield* fs.makeTempDirectoryScoped({ prefix: "haus-fuzz-" })
    const context = yield* Layer.build(Findings.layer(dir))
    const suites = yield* suitesOf(ROOT, folders, [], untyped).pipe(Effect.provide(context))
    return suites.all
  })

layer(Layer.merge(NodeServices.layer, Processes.layerNode), { excludeTestServices: true })("the cases of", (test) => {
  Array.forEach(OLD, ({ seed, schema, allErrors, write }) => {
    test.effect(`schema, seed ${seed}`, () =>
      Effect.gen(function* () {
        const suites = yield* loaded(["test-suite/schema", "fuzz/schema"])
        const mode = schemaMode(suites, [], checking([]), all, Option.none())
        const now = yield* hash(Iterable.map(Iterable.take(mode.random(seed, 1), 20_000), (c) => `${c.suite} ${c.type} ${Hex.encode(c.text)}`))
        assert.strictEqual(now, schema)
      }))
    test.effect(`all-errors, seed ${seed}`, () =>
      Effect.gen(function* () {
        const suites = yield* loaded(["test-suite/schema", "fuzz/schema"], ["test-suite/stream", "test-suite/rules/schemas"])
        const { generate } = allErrorsCases(new Map(Array.map(suites, (s) => [s.name, parseSchemaFile(s.text)] as const)))
        const rng = new Rng(seed)
        const now = yield* hash(Array.map(Array.makeBy(20_000, () => generate(rng)), (c) => `${c.suite} ${c.type} ${c.mode} ${Hex.encode(c.bytes)}`))
        assert.strictEqual(now, allErrors)
      }))
    test.effect(`json, seed ${seed}: those that write with a schema, which need no word of Lean's`, () =>
      Effect.gen(function* () {
        const suites = yield* loaded(["test-suite/schema", "fuzz/schema", "test-suite/json", "fuzz/json"])
        const seeds = yield* suiteFiles(["valid"])
        const cases = yield* randomCases(suites, Array.map(seeds, (bytes) => new TextDecoder().decode(bytes)), (some) => Effect.succeed(Array.map(some, () => Option.none())))(new Rng(seed), 4000).pipe(Stream.take(4000), Stream.runCollect)
        const now = yield* hash(Array.map(cases, (c) => `${c.suite} ${c.type} ${Hex.encode(c.text)}`))
        assert.strictEqual(now, write)
      }))
  })
})

const error = (code: string, path = "$", more: Partial<HausError> = {}): Said => Answer.Rejected({ error: Option.some({ code, path, line: 0, column: 0, ...more }) })
const ok = (text: string): Said => Answer.Accepted({ result: { "canonical form": text } })
const suite = (name: string, text: string, env: Env = new Map()): Suite => ({ name, file: "", text, env })
const isRight = Comparison.$is("Right")
const isBeyond = Comparison.$is("Beyond")
const isWrong = Comparison.$is("Wrong")

describe("lines", () => {
  const read = valueLine((text) => Option.some({ text }))
  it("an error has a path, a place in the text where it is one of the text, and a message", () => {
    assert.deepStrictEqual(read("err $[1]:3:5 json-syntax no comma"), Option.some(Answer.Rejected({ error: Option.some({ code: "json-syntax", path: "$[1]", line: 3, column: 5, message: "no comma" }) })))
    assert.deepStrictEqual(read('err $["a b"][0].c type-mismatch x'), Option.some(error("type-mismatch", '$["a b"][0].c', { message: "x" })))
    assert.deepStrictEqual(read("err $ - not a single value"), Option.some(error("-", "$", { message: "not a single value" })))
  })
  it("what isn't in the protocol is no answer, and neither is a binding's own mistake", () =>
    Array.forEach(["crash x", "err", "err type-mismatch", "error: cannot open file", "ok", "", "err $ step-budget x", "err $.a[ type-mismatch"], (line) => assert.deepStrictEqual(read(line), Option.none(), line)))
})

describe("schema", () => {
  const schemas = [suite("s", "type T = { a: Int, b: Int }\ntype K = { key: Secret { pin: Int } }")]
  const { compare, laws, smaller } = schemaMode(schemas, [], checking(schemas), all, Option.none())
  const c: SchemaCase = { suite: "s", type: "T", text: '{ a: "x", b: "y" }' }
  const against = (judge: Said, got: Said) => compare?.(c, judge, "go", got) ?? Comparison.Right()
  it("another mistake of the case than Lean's is counted apart, one that isn't there is wrong", () => {
    assert.isTrue(isRight(against(error("type-mismatch", "$.a"), error("type-mismatch", "$.a"))))
    assert.isTrue(isBeyond(against(error("type-mismatch", "$.a"), error("type-mismatch", "$.b"))))
    assert.deepStrictEqual(against(error("type-mismatch", "$.a"), error("type-mismatch", "$.c")), Comparison.Wrong({ kind: "another place" }))
    assert.isTrue(isWrong(against(error("type-mismatch", "$.a"), error("out-of-range", "$.b"))))
    assert.isTrue(isWrong(against(error("type-mismatch", "$.a"), error("not-an-integer", "$.a"))))
    // "No code", as for a schema file that a runner can't read, isn't any rejection.
    assert.isTrue(isWrong(against(error("type-mismatch", "$.a"), error("-", "$"))))
    assert.isTrue(isWrong(against(ok("1"), error("type-mismatch", "$.a"))))
    assert.isTrue(isWrong(against(ok("1"), ok("2"))))
  })
  it("Lean must give an example of the catalogue its code", () => {
    assert.isEmpty(laws({ ...c, code: "type-mismatch" }, error("type-mismatch", "$.a")))
    assert.isNotEmpty(laws({ ...c, code: "type-mismatch" }, error("missing-field")))
    assert.isNotEmpty(laws({ ...c, code: "type-mismatch" }, ok("1")))
  })
  it("Lean's own error must be one that the case has", () => {
    assert.isEmpty(laws(c, error("type-mismatch", "$.b")))
    assert.isNotEmpty(laws(c, error("type-mismatch", "$.a.broken")))
  })
  it("Lean's two readings of a schema file must agree on whether the value fits", () => {
    assert.deepStrictEqual(agreedTruth([ok("1"), Answer.Accepted({ result: {} })]), ok("1"))
    assert.deepStrictEqual(agreedTruth([error("invalid-time", "$[0]"), error("rule-rejected")]), error("invalid-time", "$[0]"))
    assert.isTrue(Answer.$is("Contradiction")(agreedTruth([ok("1"), error("type-mismatch")])))
    assert.isTrue(Answer.$is("NotAsked")(agreedTruth([ok("1"), Answer.NotAsked()])))
  })
  it("smaller cases are shorter", () => {
    assert.isNotEmpty(smaller(c))
    assert.isTrue(Array.every([...smallerHaus(c.text), ...smallerJson('{"a":[1,"xy"]}')], (t) => t.length < c.text.length))
  })
})

describe("secrets", () => {
  const env: Env = new Map([["K", { secret: { record: { closed: false, fields: [{ key: "user", optional: false, type: { builtin: "Int" } }] } } }]])
  const answers = (message: string): Answers => ({ judge: error("invalid-secret"), others: [{ runner: "go", answer: error("invalid-secret", "$", { message }) }], broken: [] })
  const c = { type: "K", text: '{ user: "hello" }' }
  it("a message with a part of a secret is asked for again, with the part in disguise", () => {
    const [again, ...more] = suspects(suite("s", "", env), c, answers("found hello"))
    assert.deepStrictEqual([again?.text, again?.shown, more.length], ['{ user: "ifmmp" }', { part: "hello", by: ["go"], disguised: true }, 0])
    assert.isEmpty(suspects(suite("s", "", env), c, answers("the value is not shown")))
  })
  it("a part that is gone then was a secret, one that stays is the binding's own word", () => {
    const shown = { part: "hello", by: ["go"], disguised: true }
    assert.isTrue(isLeak(shown, "go", error("invalid-secret", "$", { message: "found ifmmp" })))
    assert.isTrue(isLeak(shown, "go", ok("1")))
    assert.isFalse(isLeak(shown, "go", error("invalid-secret", "$", { message: "hello, no" })))
    assert.isFalse(isLeak(shown, "rust", error("invalid-secret", "$", { message: "x" })))
    assert.isTrue(isLeak({ ...shown, disguised: false }, "go", error("invalid-secret", "$", { message: "hello" })))
  })
  it("no message is ever in an answer's text", () => assert.strictEqual(answerText(error("invalid-secret", "$.a", { message: "hello" })), "err $.a invalid-secret"))
})

describe("json", () => {
  const schemas = [suite("s", "type T = Int")]
  const { compare, askAgain, laws } = jsonMode(schemas, [], Option.none(), checking(schemas), all, Option.none())
  const c = (kind: JsonCase["kind"], text: string, more: Partial<JsonCase> = {}): JsonCase => ({ kind, suite: "s", type: "T", text: new TextEncoder().encode(text), ...more })
  const against = (of: JsonCase, judge: Said, got: Said) => compare?.(of, judge, "go", got) ?? Comparison.Right()
  const two = c("read", '{"a":1,"b":2,"b c":[3]}')
  it("one form for the same data", () => {
    assert.deepStrictEqual(jsonText('{"b":[1, 2.0],"a":{"y":null,"x":"\\u0041"}}'), Option.some('{"a":{"x":"A","y":null},"b":[1,2.0]}'))
    assert.deepStrictEqual(jsonText("{"), Option.none())
  })
  it("knows which places there are", () => {
    Array.forEach(["$", "$[1]", "$[1][0]"], (at) => assert.isTrue(isThere([true, [false]], at), at))
    assert.isFalse(isThere([true], "$[1]"))
    // The names in a place have haus's escapes.
    const strange = ["\u0000", "\u202e", "\ud83d\ude00\u007f", 'a"\\\n']
    Array.forEach([String.raw`\u{0}`, String.raw`\u{202E}`, String.raw`😀\u{7F}`, String.raw`a\"\\\n`], (shown, i) => {
      assert.isTrue(isThere(new Obj([[strange[i] ?? "", true]]), `$["${shown}"]`), shown)
      assert.isFalse(isThere(new Obj([["another", true]]), `$["${shown}"]`), shown)
    })
    assert.isFalse(isThere([true], "$.a"))
  })
  it("a place with one mistake must be Lean's, else it must at least be there", () => {
    assert.isTrue(isWrong(against({ ...two, single: true }, error("type-mismatch", "$.a"), error("type-mismatch", "$.b"))))
    assert.isTrue(isBeyond(against(two, error("type-mismatch", "$.a"), error("type-mismatch", '$["b c"][0]'))))
    assert.isTrue(isWrong(against(two, error("type-mismatch", "$.a"), error("type-mismatch", "$.c"))))
    assert.isTrue(isWrong(against(two, error("type-mismatch", "$.a"), error("missing-field", "$.a"))))
    assert.isTrue(isRight(against(two, error("nesting-too-deep", "$.a"), error("nesting-too-deep", "$"))))
    // Two secrets that have no JSON form: either may be named (CI's seed 977030).
    const secrets = c("write", "{ keys: [Args { _args: 0 }], key: Args { _args: 9 } }")
    assert.isTrue(isBeyond(against(secrets, error("invalid-secret", "$.keys[0]"), error("invalid-secret", "$.key"))))
    assert.isTrue(isWrong(against({ ...secrets, single: true }, error("invalid-secret", "$.keys[0]"), error("invalid-secret", "$.key"))))
    assert.isTrue(isWrong(against(secrets, error("type-mismatch", "$.keys[0]"), error("invalid-secret", "$.key"))))
  })
  it("in JSON Lines a place starts with the line's index", () => {
    const lines = c("text json-lines", '[1,{"a":2}]\n[3]\n')
    assert.isTrue(isBeyond(against(lines, error("haus-json-number", "$[0][1].a"), error("number-too-long", "$[0][0]"))))
    assert.isTrue(isWrong(against(lines, error("haus-json-number", "$[0][1].a"), error("number-too-long", "$[0][2]"))))
  })
  it("in JSON Lines the first wrong line counts", () => {
    const lines = c("text json-lines", "1\n2\n")
    const at = (line: number, column: number) => error("json-syntax", "$", { line, column })
    assert.isTrue(isWrong(against(lines, at(1, 1), at(2, 1))))
    assert.isTrue(isBeyond(against(lines, at(1, 1), at(1, 2))))
  })
  it("another error than Lean's member too many is asked for again without it, and must still be named", () => {
    const [judge, got] = [error("unexpected-member", "$.a"), error("missing-member", "$")]
    const [again] = askAgain?.([[two, { judge, others: [{ runner: "go", answer: got, against: against(two, judge, got) }], broken: [] }]]) ?? []
    const next = Option.getOrThrow(Option.fromUndefinedOr(again))[0]
    assert.deepStrictEqual(new TextDecoder().decode(next.text), '{"b":2,"b c":[3]}')
    assert.isTrue(isRight(against(next, got, got)))
    assert.isTrue(isWrong(against(next, ok("1"), ok("1"))))
    assert.isTrue(isWrong(against(next, error("type-mismatch", "$.b"), error("type-mismatch", "$.b"))))
  })
  it("what was written must read back", () => {
    assert.isEmpty(laws(c("haus-json-read", "", { must: "A" }), ok("A")))
    assert.isNotEmpty(laws(c("haus-json-read", "", { must: "A" }), ok("B")))
    assert.isNotEmpty(laws(c("haus-json-read", "", { must: "A" }), error("json-syntax")))
  })
})

describe("all-errors", () => {
  const issue = (code: string, place: string, kind: Issue["kind"] = "error"): Issue => ({ kind, code, place, line: 0, column: 0 })
  const [a, b, hint] = [issue("missing-field", "$"), issue("type-mismatch", "$.b"), issue("deprecated", "$.c", "hint")]
  const leans = error("type-mismatch", "$.b")
  it("Lean's error must be among all, and errors be there exactly when Lean has one", () => {
    assert.isTrue(isRight(compareIssues("all", leans, [b], [b])))
    assert.isTrue(isRight(compareIssues("all", ok("1"), [], [])))
    assert.deepStrictEqual(compareIssues("all", leans, [a], [a]), Comparison.Wrong({ kind: "another error" }))
    assert.deepStrictEqual(compareIssues("all", leans, [b], []), Comparison.Wrong({ kind: "accepts" }))
    assert.deepStrictEqual(compareIssues("all", leans, [b], [hint]), Comparison.Wrong({ kind: "accepts" }))
    assert.deepStrictEqual(compareIssues("all", ok("1"), [], [b]), Comparison.Wrong({ kind: "rejects" }))
  })
  it("the rest is compared with TypeScript's check, and counted apart", () => {
    assert.isTrue(isBeyond(compareIssues("all", leans, [a, b, hint], [hint, b, a])))
    assert.isTrue(isWrong(compareIssues("all", leans, [a, b], [b])))
    assert.isTrue(isWrong(compareIssues("all", leans, [b], [b, b])))
    assert.isTrue(isWrong(compareIssues("all", ok("1"), [hint], [])))
  })
  it("the first error is Lean's or another of the case's, and one only", () => {
    assert.isTrue(isRight(compareIssues("first", leans, [a, b], [b])))
    assert.isTrue(isBeyond(compareIssues("first", leans, [a, b], [a])))
    assert.isTrue(isWrong(compareIssues("first", leans, [b], [a])))
    assert.isTrue(isWrong(compareIssues("first", leans, [a, b], [a, b])))
    assert.isTrue(isWrong(compareIssues("first", leans, [b], [])))
  })
  it("Lean's three answers make one, or contradict each other", () => {
    const fine = Answer.Accepted({ result: {} })
    const text = error("missing-comma", "", { line: 1, column: 2 })
    assert.deepStrictEqual(oneTruth([text, error("-"), error("missing-comma")]), text)
    assert.deepStrictEqual(oneTruth([fine, leans, error("type-mismatch")]), leans)
    assert.deepStrictEqual(oneTruth([fine, fine, error("rule-rejected")]), error("rule-rejected"))
    assert.deepStrictEqual(oneTruth([fine, Answer.SitsOut(), error("unknown-tag")]), error("unknown-tag"))
    Array.forEach([[text, fine, fine], [fine, leans, fine], [fine, fine, error("unknown-tag")]] as const, (three) => assert.isTrue(Answer.$is("Contradiction")(oneTruth(three))))
    assert.isTrue(Answer.$is("NotAsked")(oneTruth([fine, Answer.NotAsked(), fine])))
  })
})

describe("known differences", () => {
  const entry: KnownValue = { example: "type T = < A {} >", why: "a test", runners: ["effect"], modes: ["schema"], schema: /^type T = < A \{ \} >$/m }
  const of = knownIn("schema", (at: { readonly schema: string; readonly type: string }) => at, [entry, { ...entry, example: "another", modes: ["json"] }])
  const [yes, no] = [Said.Accepted({ result: {} }), Said.Rejected({ error: Option.none() })]
  it("are those of a runner and a type", () => {
    const at = { schema: "type T = < A { } >\n", type: "T" }
    const isKnown = (runner: string, c: typeof at) => Option.isSome(knownAs(of)(c, runner, no, yes))
    assert.deepStrictEqual([isKnown("effect", at), isKnown("go", at), isKnown("effect", { ...at, schema: "type T = < A >\n" })], [true, false, false])
  })
  it("must be seen in a run with that runner", () => {
    assert.strictEqual(repaired(of, ["effect"], {}).length, 1)
    assert.isEmpty(repaired(of, ["effect"], { "type T = < A {} >: effect": 1 }))
    assert.isEmpty(repaired(of, ["go"], {}))
  })
})

describe("lists", () => {
  it("every small type and value, each once", () => {
    const types = smallTypes(grammar)
    assert.strictEqual(types.length, 190)
    assert.strictEqual(Array.dedupe(Array.map(types, (t) => t.text)).length, types.length)
    assert.strictEqual(Array.dedupe(smallValues(grammar)).length, 158)
  })
  it("the catalogue has an example for each code of decoding and JSON that a text can have, but for those told in words", () => {
    const { values, json, built } = tableOf(grammar, catalogue)
    const codes = Array.map(examples(catalogue), (e) => `code: ${e.code}`)
    assert.deepStrictEqual(Array.difference([...values, ...json], codes), ["code: not-one-value", "code: deprecated", "code: unlisted-field", "code: unlisted-tag", "code: no-json-form"])
    assert.strictEqual(built.length, 7)
  })
  it("what the schema mode leaves to all-errors is in the table", () =>
    assert.isEmpty(Array.difference(Array.map(LEFT_TO_ALL_ERRORS, (e) => e.row), Record.get(tableOf(grammar, catalogue), "values").pipe(Option.getOrElse(() => [])))))
})
