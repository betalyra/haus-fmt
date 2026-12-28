/** The schema decoders and encoders: a file with a line `SUITE TYPE HEX` for each case (../../../README.md, "Schema decoding"). */
import { Array, Effect, Option } from "effect"
import { Hex } from "effect/encoding"
import { Answer, answerText, said, Said } from "../core/answer.ts"
import type { ReadLine } from "../core/lines.ts"
import { codeRows, coveringCodes } from "../coverage/errors.ts"
import { spec } from "../coverage/spec.ts"
import { codeRow } from "../coverage/table.ts"
import { type Campaign, NODE, runner, under } from "../programs.ts"
import type { Judge } from "../run/fuzz.ts"
import { type Batch, Input } from "../run/input.ts"
import type { Asks, Question } from "../run/runner.ts"
import { canonicalResult, valueLine } from "./lines.ts"
import { errorOf } from "./places.ts"
import { kindOfSuite, schemaMode, type SchemaCase } from "./schema.ts"
import { checking } from "./second-opinion.ts"
import { isByPath, nameOfOwn, suitesOf } from "./suites.ts"
import { examples, smallTypes, smallValues } from "./value-lists.ts"

/** Its compiler takes more than 20 minutes for this one's chains of 300 types, so Roc's runner is built without it. */
export const ROC_WITHOUT = ["compiled"]

const FILE = Input.Lines<SchemaCase>({ line: (c) => `${c.suite} ${c.type} ${Hex.encode(c.text)}` })
const encoded = valueLine(canonicalResult)

/** `isWithout`: the schema files that the program doesn't have. */
export const asksOf = <Case extends { readonly suite: string }>(input: Input<Case>, question: (c: Case) => Question, isWithout: (suite: string) => boolean = () => false): Asks<Case> => ({
  input,
  question: (like) => (isWithout(like.suite) ? Option.none() : Option.some(question(like))),
})

const toFile = (args: ReadonlyArray<string>, read: ReadLine = encoded) => (): Question => ({ args: (file) => [...args, file], read })

/** Lean's own reading of the schema file. It prints no place but a rule's, and no result. */
export const wholeLine: ReadLine = (line) => {
  if (line === "ok") return Option.some(Answer.Accepted({ result: {} }))
  const found = /^err (\?|\$\S*) ([a-z][a-z0-9-]*)$/.exec(line)
  const [, path = "", code = ""] = found ?? []
  return found === null ? Option.none() : Option.some(Answer.Rejected({ error: Option.some({ code, line: 0, column: 0, ...(path === "?" ? {} : { path }) }) }))
}

/** Nothing but a text of one value is given to the decoder: another has the error of the text, and here only "no single value". */
const isNoValue = (s: Said): boolean => Option.exists(errorOf(s), (e) => e.code === "-")

/**
 * Lean twice: with the types that our script reads from a schema file with the TypeScript binding, as the old fuzzer
 * asks it, for the result and the place; and with those that Lean reads itself. They must agree on whether the value fits.
 */
export const agreedTruth = ([typed, whole = Answer.NotAsked()]: Batch<Answer>): Answer =>
  Option.match(Option.all([said(typed), said(whole)]), {
    onNone: () => (Option.isNone(said(typed)) ? typed : whole),
    onSome: ([t, w]) => (t._tag === w._tag || (isNoValue(t) && w._tag === "Rejected") ? t : Answer.Contradiction({ texts: [answerText(typed), answerText(whole)] })),
  })

export const schemaCampaign = Effect.fn("schemaCampaign")(function* (root: string, list: boolean) {
  const at = yield* under(root)
  const { grammar, catalogue, table } = yield* spec
  const known = list ? Array.filter(examples(catalogue), (e) => e.kind === "haus") : []
  const types = list ? smallTypes(grammar) : []
  const suites = yield* suitesOf(root, ["test-suite/schema", "fuzz/schema"], [...types, ...known])
  const fromTypes = yield* Effect.forEach(types, (t) => Effect.map(nameOfOwn(t.name), (suite) => Array.map(smallValues(grammar), (text): SchemaCase => ({ suite, type: t.type, text }))), { concurrency: 1 })
  const fromExamples = yield* Effect.forEach(known, (e) => Effect.map(nameOfOwn(e.name), (suite): SchemaCase => ({ suite, type: e.type, text: e.data, code: e.code })), { concurrency: 1 })

  const coverage = coveringCodes<SchemaCase>(table, "values", LEFT_TO_ALL_ERRORS, (_, answers) => codeRows(answers))
  const ref = at("spec/lean/.lake/build/bin/haus-ref")
  const rulelang = at("spec/lean/.lake/build/bin/haus-rulelang")
  const judge: Judge<SchemaCase> = {
    runners: [
      runner("lean", asksOf(FILE, toFile(["--schema-batch", suites.types])), ref),
      runner("lean-whole", asksOf(FILE, toFile([suites.manifest], wholeLine)), NODE, [`${import.meta.dirname}/lean-whole.ts`, rulelang, at("test-suite/rules/schemas")], [rulelang]),
    ],
    truth: agreedTruth,
  }
  // Ours, not `root`'s: it only calls the packages that are tested.
  const program = `${import.meta.dirname}/typescript.ts`
  const typescript = (name: string, file: string) => runner(name, asksOf(FILE, toFile([suites.manifest])), NODE, [program, root, name, "schema"], [program, at("fuzz/src/schema-runners.ts"), at(file)])
  const python = at("python/fuzz/schema_runner.py")
  const jvm = at("fuzz/.build/jvm-runner/lib")
  return {
    mode: schemaMode(suites.all, [...fromExamples, ...Array.flatten(fromTypes)], checking(suites.all), kindOfSuite(ROC_WITHOUT), list ? Option.some(coverage) : Option.none()),
    runners: {
      judge,
      others: [
        typescript("typescript", "typescript/packages/haus/dist/index.js"),
        typescript("typescript-codec", "typescript/packages/import/dist/generate.js"),
        typescript("effect", "typescript/packages/effect/dist/index.js"),
        // Code that is generated when they are built: only for the checkout's files.
        runner("rust", asksOf(FILE, toFile([]), isByPath), at("fuzz/schema-rust/target/release/schema_runner")),
        runner("roc", asksOf(FILE, toFile([]), (suite) => isByPath(suite) || Array.contains(ROC_WITHOUT, suite)), at("fuzz/.build/roc-schema-runner")),
        runner("rust-check", asksOf(FILE, toFile([])), at("fuzz/schema-rust/target/release/check_runner")),
        // Its program looks for schema files in two folders only.
        runner("python", asksOf(FILE, toFile([]), isByPath), at("python/.venv/bin/python"), [python], [python]),
        runner("go", asksOf(FILE, toFile(["--schema"])), at("fuzz/.build/go-runner")),
        runner("swift", asksOf(FILE, toFile(["--schema"])), at("fuzz/.build/swift-runner")),
        runner("jvm", asksOf(FILE, toFile(["--schema"])), at("fuzz/.build/jvm-runner/bin/jvm-runner"), [], [jvm]),
        runner("zig", asksOf(FILE, toFile(["--schema"])), at("zig/zig-out/bin/zig-runner")),
        runner("ocaml", asksOf(FILE, toFile(["--schema"])), at("ocaml/_build/default/fuzz/runner.exe")),
        runner("blood", asksOf(FILE, toFile(["--schema"])), at("fuzz/.build/blood-runner")),
      ],
    },
  } satisfies Campaign<SchemaCase>
})

/** Rows that the all-errors mode reaches (./all-errors-runners.ts), and this one can't. */
export const LEFT_TO_ALL_ERRORS = [
  { row: codeRow("not-one-value"), why: "the runners say only that it is no single value" },
  ...Array.map(["deprecated", "unlisted-field", "unlisted-tag"], (code) => ({ row: codeRow(code), why: "a hint: a decoder gives none" })),
]
