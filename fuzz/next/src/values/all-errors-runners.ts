/** The data checkers: a file with a line `SUITE TYPE all|first HEX` for each case (../../../README.md, "Every error"). */
import { Array, Effect, Option, Result, String } from "effect"
import { Hex } from "effect/encoding"
import { allErrorsCases } from "../../../src/all-errors-cases.ts"
import { parseSchemaFile } from "../../../../typescript/packages/haus/dist/index.js"
import { Answer, answerText, said } from "../core/answer.ts"
import type { ReadLine } from "../core/lines.ts"
import { limitsLine } from "../core/text-lines.ts"
import { codeRows, coveringCodes } from "../coverage/errors.ts"
import { spec } from "../coverage/spec.ts"
import { codeRow } from "../coverage/table.ts"
import { type Campaign, NODE, runner, under } from "../programs.ts"
import type { Judge } from "../run/fuzz.ts"
import { type Batch, Input } from "../run/input.ts"
import type { Asks } from "../run/runner.ts"
import { type AllErrorsCase, allErrorsMode, hintsIn, issuesOf, isStreamIn } from "./all-errors.ts"
import { canonicalResult, valueLine } from "./lines.ts"
import { errorOf } from "./places.ts"
import { wholeLine } from "./schema-runners.ts"
import { checking } from "./second-opinion.ts"
import { BadSchema, isByPath, nameOfOwn, streamsIn, suitesOf } from "./suites.ts"
import { examples, smallTypes, smallValues } from "./value-lists.ts"

const FILE = Input.Lines<AllErrorsCase>({ line: (c) => `${c.suite} ${c.type} ${c.mode} ${Hex.encode(c.text)}` })
const VALUES = Input.Lines<AllErrorsCase>({ line: (c) => `${c.suite} ${c.type} ${Hex.encode(c.text)}` })
const TEXTS = Input.Lines<AllErrorsCase>({ line: (c) => `256 1000 6144 16777216 ${c.stream ? "stream" : "parse"} ${Hex.encode(c.text)}` })

/** `ok` and all issues, right or wrong: an answer that says what it found. `step-budget` is a mistake of the binding's own, so no answer. */
const issuesLine: ReadLine = (line) =>
  String.startsWith("ok ")(line)
    ? Option.flatMap(issuesOf(String.slice(3)(line)), (issues) => (Array.some(issues, (i) => i.code === "step-budget") ? Option.none() : Option.some(Answer.Accepted({ result: { issues: String.slice(3)(line) } }))))
    : Option.none()

const checker: Asks<AllErrorsCase> = { input: FILE, question: () => Option.some({ args: (file) => ["--all-errors", file], read: issuesLine }) }

/**
 * Lean three times: is it haus, and if not, where does it stop being that; what does the decoder with our script's types
 * say, which names the place but knows no rules and no streams; and Lean's own reading of the schema file, which knows both.
 */
export const oneTruth = ([text, typed = Answer.NotAsked(), whole = Answer.NotAsked()]: Batch<Answer>): Answer => {
  const contradiction = Answer.Contradiction({ texts: Array.map([text, typed, whole], answerText) })
  return Option.match(Option.all([said(text), said(whole)]), {
    onNone: () => (Option.isNone(said(text)) ? text : whole),
    onSome: ([t, w]) => {
      if (t._tag === "Rejected") return w._tag === "Rejected" ? text : contradiction
      return Option.match(said(typed), {
        onNone: () => (Answer.$is("SitsOut")(typed) ? whole : typed),
        onSome: (d) => {
          if (d._tag === "Rejected") return w._tag === "Rejected" ? typed : contradiction
          // What only the rules reject.
          return w._tag === "Accepted" || Option.exists(errorOf(w), (e) => e.code === "rule-rejected") ? whole : contradiction
        },
      })
    },
  })
}

/** What the catalogue describes in words only, and a text of two values. */
const MORE: ReadonlyArray<Omit<AllErrorsCase, "text" | "untyped"> & { readonly text: string }> = [
  { suite: "geo", type: "LatLng", text: "LatLng(91, 0)", mode: "all", stream: false, code: "rule-rejected" },
  { suite: "builtins", type: "Ints", text: "[1], [1]", mode: "all", stream: false, code: "not-one-value" },
]

export const allErrorsCampaign = Effect.fn("allErrorsCampaign")(function* (root: string, list: boolean) {
  const at = yield* under(root)
  const { grammar, catalogue, table } = yield* spec
  const known = list ? Array.filter(examples(catalogue), (e) => e.kind === "haus") : []
  const types = list ? smallTypes(grammar) : []
  const suites = yield* suitesOf(root, ["test-suite/schema", "fuzz/schema"], [...types, ...known], ["test-suite/stream", "test-suite/rules/schemas"])
  const files = yield* Effect.fromResult(Result.try({
    try: () => new Map(Array.map(Array.filter(suites.all, (s) => !isByPath(s.name)), (s) => [s.name, parseSchemaFile(s.text)] as const)),
    catch: (e) => BadSchema.make({ message: `a schema file is rejected: ${e}` }),
  }))
  const { generate } = allErrorsCases(files)
  const without = Array.map(Array.filter(suites.all, (s) => s.env.size === 0), (s) => s.name)
  const hasNoTypes = (suite: string): boolean => Array.contains(without, suite)

  const values = smallValues(grammar)
  const caseOf = (suite: string, type: string, text: string, code?: string): AllErrorsCase => ({ suite, type, text: new TextEncoder().encode(text), mode: "all", stream: false, untyped: hasNoTypes(suite), ...(code === undefined ? {} : { code }) })
  const fromTypes = yield* Effect.forEach(types, (t) => Effect.map(nameOfOwn(t.name), (suite) => Array.map(values, (text) => caseOf(suite, t.type, text))), { concurrency: 1 })
  const fromExamples = yield* Effect.forEach(known, (e) => Effect.map(nameOfOwn(e.name), (suite) => caseOf(suite, e.type, e.data, e.code)), { concurrency: 1 })
  const listed = list ? [...Array.map(MORE, (c) => caseOf(c.suite, c.type, c.text, c.code)), ...fromExamples, ...Array.flatten(fromTypes)] : []

  const coverage = coveringCodes<AllErrorsCase>(table, "values", [], (_, answers) => [
    ...codeRows(answers),
    // Lean gives no hints: a row counts when TypeScript's check has the hint too.
    ...Array.dedupe(Array.map(Array.flatMap(answers.others, ({ answer, against }) => hintsIn(against, said(answer))), codeRow)),
  ])
  const ref = at("spec/lean/.lake/build/bin/haus-ref")
  const rulelang = at("spec/lean/.lake/build/bin/haus-rulelang")
  const judge: Judge<AllErrorsCase> = {
    runners: [
      runner("lean", { input: TEXTS, question: () => Option.some({ args: (file) => ["--limits-batch", file], read: limitsLine }) }, ref),
      runner("lean-typed", { input: VALUES, question: (like) => (like.untyped ? Option.none() : Option.some({ args: (file) => ["--schema-batch", suites.types, file], read: valueLine(canonicalResult) })) }, ref),
      runner("lean-whole", { input: VALUES, question: () => Option.some({ args: (file) => [suites.manifest, file], read: wholeLine }) }, NODE, [`${import.meta.dirname}/lean-whole.ts`, rulelang, at("test-suite/rules/schemas")], [rulelang]),
    ],
    truth: oneTruth,
  }
  // Ours, not `root`'s: it only calls the package that is tested.
  const program = `${import.meta.dirname}/typescript.ts`
  return {
    mode: allErrorsMode(suites.all, generate, hasNoTypes, isStreamIn(suites.all, streamsIn), listed, checking(suites.all), list ? Option.some(coverage) : Option.none()),
    runners: {
      judge,
      // Python, Swift, the JVM and Roc have no such check.
      others: [
        runner("typescript", { input: FILE, question: () => Option.some({ args: (file) => [suites.manifest, file], read: issuesLine }) }, NODE, [program, root, "typescript", "all-errors"], [program, at("typescript/packages/haus/dist/index.js")]),
        runner("rust", checker, at("fuzz/schema-rust/target/release/check_runner")),
        runner("go", checker, at("fuzz/.build/go-runner")),
        runner("zig", checker, at("zig/zig-out/bin/zig-runner")),
        runner("ocaml", checker, at("ocaml/_build/default/fuzz/runner.exe")),
        runner("blood", checker, at("fuzz/.build/blood-runner")),
      ],
    },
  } satisfies Campaign<AllErrorsCase>
})
