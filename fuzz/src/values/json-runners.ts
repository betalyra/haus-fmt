/** The JSON converters: `MODE FILE`, with a line `SUITE TYPE HEX` or `HEX` for each case, and `--limits FILE` (../../README.md, "JSON", "Limits"). */
import { Array, Effect, Option, pipe } from "effect"
import { Hex } from "effect/encoding"
import { Rng } from "../plain/generate.ts"
import { depthCases } from "../plain/json-depth.ts"
import { codeRows, coveringCodes } from "../coverage/errors.ts"
import { spec } from "../coverage/spec.ts"
import { suiteFiles } from "../modes/text.ts"
import { type Campaign, NODE, onlyJudge, runner, under } from "../programs.ts"
import { Input } from "../run/input.ts"
import type { Asks, Question } from "../run/runner.ts"
import { haus, isTyped, isWriting, type JsonCase, jsonMode, jsonText, type Kind, limitsKind, RANDOM_KINDS, randomCases, shortTexts, typedCase, untyped } from "./json.ts"
import { results } from "./lean.ts"
import { canonicalResult, valueLine } from "./lines.ts"
import { ROC_WITHOUT } from "./schema-runners.ts"
import { kindOfSuite } from "./schema.ts"
import { checking } from "./second-opinion.ts"
import { valueOf } from "./shrink.ts"
import { BadSchema, isByPath, nameOfOwn, suitesOf } from "./suites.ts"
import { examples, smallTypes, smallValues } from "./value-lists.ts"
import { canonical } from "../../../typescript/packages/haus/dist/index.js"

/** The default limits (spec §7), before the kind and the text. */
const DEFAULTS = "256 1000 6144 16777216"

const FILE = Input.Lines<JsonCase>({
  line: (c) => Option.match(limitsKind(c.kind), { onSome: (kind) => `${DEFAULTS} ${kind} ${Hex.encode(c.text)}`, onNone: () => (isTyped(c.kind) ? `${c.suite} ${c.type} ${Hex.encode(c.text)}` : Hex.encode(c.text)) }),
})

const reading = valueLine(canonicalResult)
const writing = valueLine((text) => Option.map(jsonText(text), (json) => ({ JSON: json })))
const readerOf = (kind: Kind) => (isWriting(kind) ? writing : reading)

/** `without`: the schema files that the program doesn't have. */
const asks = (args: (kind: Kind) => Option.Option<ReadonlyArray<string>>, without: (suite: string) => boolean = () => false): Asks<JsonCase> => ({
  input: FILE,
  question: (like) => (isTyped(like.kind) && without(like.suite) ? Option.none() : Option.map(args(like.kind), (some): Question => ({ args: (file) => [...some, file], read: readerOf(like.kind) }))),
})

/** Every kind of a binding with one program for all: `before` stands before the mode, and `--limits` alone. */
const all = (...before: ReadonlyArray<string>) => (kind: Kind): Option.Option<ReadonlyArray<string>> => Option.some(Option.isSome(limitsKind(kind)) ? ["--limits"] : [...before, kind])
/** The kinds of a program that has `--limits` in another one, or not at all. */
const converting = (...before: ReadonlyArray<string>) => (kind: Kind): Option.Option<ReadonlyArray<string>> => (Option.isSome(limitsKind(kind)) ? Option.none() : Option.some([...before, kind]))
const limiting = (kind: Kind): Option.Option<ReadonlyArray<string>> => Option.as(limitsKind(kind), ["--limits"])

const leanArgs = (types: string) => (kind: Kind): Option.Option<ReadonlyArray<string>> => {
  switch (kind) {
    case "write":
      return Option.some(["--json-batch", types])
    case "read":
      return Option.some(["--json-read-batch", types])
    case "haus-json-write":
      return Option.some(["--haus-json-batch"])
    case "haus-json-read":
      return Option.some(["--haus-json-read-batch"])
    case "import":
      return Option.some(["--import-batch"])
    default:
      return Option.some(["--limits-batch"])
  }
}

/** Values that a type accepts and that JSON can't say (spec §16.3): a record payload with a field called as JSON calls the tag or its arguments. In a `Secret` the error is the secret's (§15). */
const NO_FORM = {
  name: "no-json-form",
  text: "type Odd = < Odd { _tag: Int } | Args { _args: Int } | Even >\ntype Held = { a: Array (Maybe Odd), m?: Map Odd }\ntype Hidden = { s: Secret Odd }\ntype Kept = Array (Secret (Maybe Odd))\n",
  cases: [
    ["Odd", "Odd { _tag: 1 }", "no-json-form"],
    ["Odd", "Args { _args: 1 }", "no-json-form"],
    ["Held", "{ a: [None, Some(Odd { _tag: 1 })] }", "no-json-form"],
    ["Held", "{ a: [], m: { \"x y\": Args { _args: 1 } } }", "no-json-form"],
    ["Hidden", "{ s: Odd { _tag: 1 } }", "invalid-secret"],
    ["Kept", "[None, Some(Args { _args: 1 })]", "invalid-secret"],
  ],
} as const

/** Haus values of up to so many tokens, written as self-describing JSON. */
const HAUS_TOKENS = 6

export const jsonCampaign = Effect.fn("jsonCampaign")(function* (root: string, list: boolean, quick: boolean) {
  const at = yield* under(root)
  const { grammar, catalogue, table } = yield* spec
  const known = list ? Array.filter(examples(catalogue), (e) => e.kind !== "haus") : []
  const types = list ? smallTypes(grammar) : []
  const suites = yield* suitesOf(root, ["test-suite/schema", "fuzz/schema", "test-suite/json", "fuzz/json"], [...types, ...known, ...(list ? [NO_FORM] : [])])
  const lean = runner("lean", asks(leanArgs(suites.types)), at("spec/lean/.lake/build/bin/haus-ref"))
  const written = (cases: ReadonlyArray<JsonCase>) => results(lean, cases)

  const lists = Effect.gen(function* () {
    // The nestings at the depth limit: `read` has the JSON that Lean writes for the parts of the haus texts.
    const parts = depthCases("write", (texts) => texts)
    const pieces = new Set<string>()
    depthCases("read", (texts) => (Array.forEach(texts, (t) => pieces.add(t)), texts))
    const pieceTexts = Array.fromIterable(pieces)
    const pieceJson = yield* results(lean, Array.map(pieceTexts, (text) => typedCase("write", "depth", "Node", text)))
    const jsonOf = new Map(Array.zip(pieceTexts, Array.map(pieceJson, Option.getOrElse(() => ""))))
    if (Array.some(Array.fromIterable(jsonOf.values()), (json) => json === "")) return yield* BadSchema.make({ message: "Lean doesn't write a part of fuzz/src/plain/json-depth.ts" })
    const deep = depthCases("read", (texts) => Array.map(texts, (t) => jsonOf.get(t) ?? ""))

    const values = smallValues(grammar)
    const named = yield* Effect.forEach(types, ({ name, type }) => Effect.map(nameOfOwn(name), (suite) => ({ suite, type })), { concurrency: 1 })
    const typed = Array.flatMap(named, ({ suite, type }) => Array.map(values, (text) => typedCase("write", suite, type, text)))
    // Each type reads whatever JSON is written for any of them.
    const forms = yield* written(typed)
    const read = Array.flatMap(named, ({ suite, type }) => Array.map(Array.dedupe(Array.getSomes(forms)), (json) => typedCase("read", suite, type, json)))

    const plain = smallValues(grammar, HAUS_TOKENS)
    const described = yield* written(Array.map(plain, haus))
    const back = pipe(Array.zip(plain, described), Array.flatMap(([text, json]) => Option.match(json, {
      onNone: () => [],
      onSome: (j) => [untyped("haus-json-read", j, Option.match(valueOf(text), { onNone: () => ({}), onSome: (v) => ({ must: canonical(v) }) })), untyped("import", j)],
    })))
    const catalogued = yield* Effect.forEach(known, (e) => Effect.map(nameOfOwn(e.name), (suite) =>
      e.kind === "schema JSON" ? typedCase("read", suite, e.type, e.data, { code: e.code, single: true }) : untyped("haus-json-read", e.data, { code: e.code, single: true })), { concurrency: 1 })
    const noForm = yield* nameOfOwn(NO_FORM.name)
    const noForms = Array.map(NO_FORM.cases, ([type, text, code]) => typedCase("write", noForm, type, text, { code, single: true }))
    return [
      ...catalogued,
      ...Array.map([...parts, ...deep], (c) => typedCase(c.mode === "read" ? "read" : "write", c.suite, c.type, c.text)),
      ...typed, ...read, ...Array.map(plain, haus), ...back, ...noForms, ...shortTexts(!quick),
    ]
  })
  const listed = list ? yield* lists : []

  const seeds = yield* suiteFiles(["valid"])
  const coverage = coveringCodes<JsonCase>(table, "json", [], (_, answers) => codeRows(answers))
  const random = randomCases(suites.all, Array.map(seeds, (bytes) => new TextDecoder("utf-8", { ignoreBOM: true }).decode(bytes)), written)

  // Ours, not `root`'s: it only calls the packages that are tested.
  const program = `${import.meta.dirname}/typescript.ts`
  const typescript = (name: string, file: string) =>
    runner(name, asks((kind) => (Option.isSome(limitsKind(kind)) ? Option.none() : Option.some([kind, suites.manifest]))), NODE, [program, root, name], [program, at("fuzz/src/typescript/json.ts"), at(file)])
  const python = [at("python/fuzz/json_runner.py"), at("python/fuzz/runner.py")] as const
  const texts = at("fuzz/src/typescript/ts-runner.ts")
  return {
    mode: jsonMode(suites.all, listed, list && quick ? Option.some("the texts of three pieces, 35,937 before the double ones, each in three ways (fuzz/src/plain/json-texts.ts)") : Option.none(), checking(suites.all), kindOfSuite(ROC_WITHOUT), list ? Option.some(coverage) : Option.none()),
    made: (seed: number, count: number) => ({ count: count * RANDOM_KINDS, cases: random(new Rng(seed), count) }),
    runners: {
      judge: onlyJudge(lean),
      others: [
        typescript("typescript", "typescript/packages/haus/dist/index.js"),
        typescript("effect", "typescript/packages/effect/dist/index.js"),
        runner("go", asks(all("--json")), at("fuzz/.build/go-runner")),
        runner("swift", asks(all("--json")), at("fuzz/.build/swift-runner")),
        runner("jvm", asks(all("--json")), at("fuzz/.build/jvm-runner/bin/jvm-runner"), [], [at("fuzz/.build/jvm-runner/lib")]),
        runner("zig", asks(all("--json")), at("zig/zig-out/bin/zig-runner")),
        runner("blood", asks(all("--json")), at("fuzz/.build/blood-runner")),
        // Code that is generated when they are built: only for the checkout's files. Python's program looks in four folders only.
        runner("rust", asks(converting(), isByPath), at("fuzz/schema-rust/target/release/json_runner")),
        runner("roc", asks(converting(), (suite) => isByPath(suite) || Array.contains(ROC_WITHOUT, suite)), at("fuzz/.build/roc-json-runner")),
        runner("python", asks(converting(), isByPath), at("python/.venv/bin/python"), [python[0]], [python[0]]),
        // The same bindings' other programs, which take limits.
        runner("typescript-text", asks(limiting), NODE, [texts], [texts, at("typescript/packages/haus/dist/index.js")]),
        runner("rust-text", asks(limiting), at("rust/target/release/examples/fuzz_runner")),
        runner("roc-text", asks(limiting), at("fuzz/.build/roc-runner")),
        runner("python-text", asks(limiting), at("python/.venv/bin/python"), [python[1]], [python[1]]),
      ],
    },
  } satisfies Campaign<JsonCase, unknown, unknown>
})
