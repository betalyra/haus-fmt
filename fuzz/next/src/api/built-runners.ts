/** The programs that build values: `program --build FILE`, with a line for each case (../../../README.md, "Values built in code"). OCaml's has none. */
import { Array, Effect, Option, Record } from "effect"
import { codeRows, coveringCodes } from "../coverage/errors.ts"
import { spec } from "../coverage/spec.ts"
import { codeRow } from "../coverage/table.ts"
import { Answer } from "../core/answer.ts"
import { type Campaign, NODE, runner, under } from "../programs.ts"
import type { Coverage } from "../run/fuzz.ts"
import { Input } from "../run/input.ts"
import type { Asks, Question } from "../run/runner.ts"
import { about, aboutLean, builtAnswer } from "./built-lines.ts"
import { builtLists } from "./built-lists.ts"
import { BuiltCase, builtLine, builtMode, isListed, leanQuestion, wanted } from "./built.ts"
import { hasHostCases, hostCases } from "./host-cases.ts"

const LINES = Input.Lines<BuiltCase>({ line: builtLine })
const LEANS = Input.Lines<BuiltCase>({ line: (c) => Option.getOrElse(leanQuestion(c), () => "-") })

const question = (name: string, args: ReadonlyArray<string>): Question<BuiltCase> => ({ args: (file) => [...args, file], read: builtAnswer, about: about(name) })

/** Values with the default limits are all that the bindings' own programs know. */
const plain = (name: string, args: ReadonlyArray<string>): Asks<BuiltCase> => ({ input: LINES, question: (like) => Option.liftPredicate(question(name, args), () => BuiltCase.$is("Plain")(like)) })

/** Those with a program of this fuzzer (./typescript.ts, ./host.py) have more, but for the cases that say otherwise. */
const withHost = (name: string, forPlain: Option.Option<ReadonlyArray<string>>, others: ReadonlyArray<string>, hasLimits = true): Asks<BuiltCase> => ({
  input: LINES,
  question: BuiltCase.$match({
    Plain: () => Option.map(forPlain, (args) => question(name, args)),
    Limited: () => Option.liftPredicate(question(name, others), () => hasLimits),
    Host: ({ runners }) => Option.liftPredicate(question(name, others), () => Array.contains(runners, name)),
  }),
})

/** `step-budget` is always a binding's own mistake (§15), so no case can have it: a program that says it gave no answer. */
const NEVER = [{ row: codeRow("step-budget"), why: "always a mistake of the binding" }]
/** Only a program can make these, and only some runners have one. */
const OF_HOSTS = Array.map(["codec-rejected", "cyclic-value", "value-changed", "unused-codec", "codec-unreachable"], (code) => ({ row: codeRow(code), why: "no runner of this run can have it" }))

export const builtCampaign = Effect.fn("builtCampaign")(function* (root: string, list: boolean) {
  const at = yield* under(root)
  const { table } = yield* spec
  const rows: Coverage<BuiltCase>["rows"] = (c, answers) => (isListed(c) ? codeRows(answers) : [])
  const coverage: Coverage<BuiltCase> = { rows, gaps: (hits, runners) => coveringCodes<BuiltCase>(table, "built", hasHostCases(runners) ? NEVER : [...NEVER, ...OF_HOSTS], rows).gaps(Record.filter(hits, (_, row) => hasHostCases(runners) || !Array.some(OF_HOSTS, (h) => h.row === row)), runners) }
  const ref = at("spec/lean/.lake/build/bin/haus-ref")
  const leans = `${import.meta.dirname}/lean-built.ts`
  // Ours, not `root`'s: they only call the packages that are tested.
  const [typescript, host] = [`${import.meta.dirname}/typescript.ts`, `${import.meta.dirname}/host.py`]
  const api = at("python/fuzz/api_runner.py")
  const haus = at("typescript/packages/haus/dist/index.js")
  return {
    mode: builtMode(list ? [...builtLists, ...hostCases] : [], list ? Option.some(coverage) : Option.none()),
    runners: {
      judge: {
        runners: [runner("lean", { input: LEANS, question: () => Option.some({ args: (file) => [file], read: builtAnswer, about: aboutLean }) }, NODE, [leans, ref], [leans, ref])],
        // Where Lean isn't asked, the spec's word (./built.ts).
        truth: ([lean], c) => (Answer.$is("SitsOut")(lean) ? Option.getOrElse(wanted(c), () => lean) : lean),
      },
      others: [
        runner("typescript", withHost("typescript", Option.some([]), []), NODE, [typescript, root, "typescript", "build"], [typescript, haus]),
        // It has the values of the one above, and no constructors of its own: only the list has something for it.
        ...(list ? [runner("effect", withHost("effect", Option.none(), [], false), NODE, [typescript, root, "effect", "build"], [typescript, haus, at("typescript/packages/effect/dist/index.js")])] : []),
        runner("rust", plain("rust", []), at("fuzz/schema-rust/target/release/build_runner")),
        runner("python", withHost("python", Option.some([api, "--build"]), [host, "--build"]), at("python/.venv/bin/python"), [], [api, host]),
        runner("go", plain("go", ["--build"]), at("fuzz/.build/go-runner")),
        runner("jvm", plain("jvm", ["--build"]), at("fuzz/.build/jvm-runner/bin/jvm-runner"), [], [at("fuzz/.build/jvm-runner/lib")]),
        // The C ABI's builders, and Zig's own constructors.
        runner("zig", plain("zig", ["--build"]), at("zig/zig-out/bin/zig-runner")),
        runner("zig-value", plain("zig-value", ["--build-value"]), at("zig/zig-out/bin/zig-runner")),
        runner("swift", plain("swift", ["--build"]), at("fuzz/.build/swift-runner")),
        runner("roc", plain("roc", ["--build"]), at("fuzz/.build/roc-runner")),
        runner("blood", plain("blood", ["--build"]), at("fuzz/.build/blood-runner")),
      ],
    },
  } satisfies Campaign<BuiltCase>
})
