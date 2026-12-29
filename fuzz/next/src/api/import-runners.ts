/** The programs that load a schema file from disk: `program --imports FILE` (../../../README.md, "Relative imports"). Roc, OCaml and Blood read no files. */
import { Array, Effect, Option, Record, String } from "effect"
import { codeRows, coveringCodes } from "../coverage/errors.ts"
import { spec } from "../coverage/spec.ts"
import { codeRow } from "../coverage/table.ts"
import { STEP_BUDGET } from "../../../src/step-budget.ts"
import { Answer } from "../core/answer.ts"
import type { ReadLine } from "../core/lines.ts"
import { always, type Campaign, NODE, onlyJudge, runner, under } from "../programs.ts"
import type { Coverage } from "../run/fuzz.ts"
import { Input } from "../run/input.ts"
import type { Asks, Question } from "../run/runner.ts"
import { importLists } from "./import-lists.ts"
import { hasPackages, type ImportCase, importLine, importMode, importTrees, isListed, leanLine } from "./imports.ts"

const refused = (line: string): Option.Option<Answer> => {
  const [, code] = /^err (?:\S+ )?([a-z][a-z0-9-]*)$/.exec(line) ?? []
  return code === undefined || code === STEP_BUDGET ? Option.none() : Option.some(Answer.Rejected({ error: Option.some({ code, line: 0, column: 0 }) }))
}

/** `ok OWN IMPORTED [PACKAGES]`, or `err [PLACE] CODE`: places in schema files are informative (spec §8). */
export const importAnswer: ReadLine = (line) => {
  const [ok, own, imported, packages, ...more] = String.split(line, " ")
  if (ok !== "ok") return refused(line)
  return own === undefined || imported === undefined || more.length > 0 ? Option.none() : Option.some(Answer.Accepted({ result: { "own types": own, "imported types": imported, ...(packages === undefined ? {} : { packages }) } }))
}

/** `ok [PACKAGE, …]`. A tree that Lean can't read, `bad …`, or one that it has no model of, `skip …`, is a mistake of ours. */
const leanAnswer: ReadLine = (line) => {
  const [, packages] = /^ok \[(.*)\]$/.exec(line) ?? []
  return packages === undefined ? refused(line) : Option.some(Answer.Accepted({ result: { packages: packages === "" ? "-" : String.replaceAll(", ", ",")(packages) } }))
}

const TREES = Input.Trees<ImportCase>({ entries: importTrees, line: importLine })
const question = (args: ReadonlyArray<string>): Question => ({ args: (file) => [...args, file], read: importAnswer })

/** The bindings' own programs give no packages to a build. */
const alone = (args: ReadonlyArray<string>): Asks<ImportCase> => ({ input: TREES, question: (like) => Option.liftPredicate(question(args), () => !hasPackages(like)) })
/** With packages, another program where there is one (./host.py). */
const both = (args: ReadonlyArray<string>, packages: ReadonlyArray<string>): Asks<ImportCase> => ({ input: TREES, question: (like) => Option.some(question(hasPackages(like) ? packages : args)) })

const WITH_PACKAGES = ["typescript", "effect", "python"]
const OF_PACKAGES = Array.map(["duplicate-package", "package-manifest"], (code) => ({ row: codeRow(code), why: "no runner of this run is given packages" }))

export const importCampaign = Effect.fn("importCampaign")(function* (root: string, list: boolean) {
  const at = yield* under(root)
  const { table } = yield* spec
  const rows: Coverage<ImportCase>["rows"] = (c, answers) => (isListed(c) ? codeRows(answers) : [])
  const coverage: Coverage<ImportCase> = {
    rows,
    gaps: (hits, runners) => {
      const isGiven = Array.isArrayNonEmpty(Array.intersection(runners, WITH_PACKAGES))
      return coveringCodes<ImportCase>(table, "files", isGiven ? [] : OF_PACKAGES, rows).gaps(isGiven ? hits : Record.filter(hits, (_, row) => !Array.some(OF_PACKAGES, (p) => p.row === row)), runners)
    },
  }
  // Ours, not `root`'s: they only call the packages that are tested.
  const [typescript, host] = [`${import.meta.dirname}/typescript.ts`, `${import.meta.dirname}/host.py`]
  const [haus, effect, api] = [at("typescript/packages/haus/dist/node.js"), at("typescript/packages/effect/dist/index.js"), at("python/fuzz/api_runner.py")]
  return {
    mode: importMode(list ? importLists : [], list ? Option.some(coverage) : Option.none()),
    runners: {
      judge: onlyJudge(runner("lean", always(Input.Lines({ line: leanLine }), { args: (file) => ["--packages-batch", file], read: leanAnswer }), at("spec/lean/.lake/build/bin/haus-ref"))),
      others: [
        runner("typescript", both([], []), NODE, [typescript, root, "typescript", "imports"], [typescript, haus]),
        runner("effect", both([], []), NODE, [typescript, root, "effect", "imports"], [typescript, haus, effect]),
        runner("rust", alone([]), at("fuzz/schema-rust/target/release/import_runner")),
        runner("python", both([api, "--imports"], [host, "--imports"]), at("python/.venv/bin/python"), [], [api, host]),
        runner("go", alone(["--imports"]), at("fuzz/.build/go-runner")),
        runner("jvm", alone(["--imports"]), at("fuzz/.build/jvm-runner/bin/jvm-runner"), [], [at("fuzz/.build/jvm-runner/lib")]),
        runner("zig", alone(["--imports"]), at("zig/zig-out/bin/zig-runner")),
        runner("swift", alone(["--imports"]), at("fuzz/.build/swift-runner")),
      ],
    },
  } satisfies Campaign<ImportCase>
})
