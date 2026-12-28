/** The checkers of schema files (spec §14). Each reads a file with a line of hex for each case, and prints `ok` or `err [LINE COLUMN] CODE [REASON]`. Roc has none. */
import { Effect, Option, String } from "effect"
import { Hex } from "effect/encoding"
import { STEP_BUDGET } from "../../../src/step-budget.ts"
import { Answer } from "../core/answer.ts"
import type { ReadLine } from "../core/lines.ts"
import { always, NODE, onlyJudge, runner, under } from "../programs.ts"
import type { Runners } from "../run/fuzz.ts"
import { Input } from "../run/input.ts"

/** A schema file, whatever a mode knows about it. */
export interface SchemaText {
  readonly text: Uint8Array
}

/**
 * The places of these errors are informative (spec §8), so they are left out. `resolves`: the binding has the official
 * packages built in, and says `import-not-found` of any other, where Lean, which has no packages, says `import-unavailable`.
 */
const schemaLine = (resolves: boolean): ReadLine => (line) => {
  if (line === "ok") return Option.some(Answer.Accepted({ result: {} }))
  return Option.map(
    Option.filter(Option.flatMapNullishOr(String.match(/^err (?:\d+ \d+ )?([a-z][a-z0-9-]*)(?: |$)/)(line), ([, code]) => code), (code) => code !== STEP_BUDGET),
    (code) => Answer.Rejected({ error: Option.some({ code: resolves && code === "import-not-found" ? "import-unavailable" : code, line: 0, column: 0 }) }),
  )
}

export const schemaRunners = Effect.fn("schemaRunners")(function* (root: string) {
  const at = yield* under(root)
  const input = Input.Lines<SchemaText>({ line: (c) => Hex.encode(c.text) })
  const question = (resolves: boolean) => always(input, { args: (file) => [file], read: schemaLine(resolves) })
  const [alone, resolving] = [question(false), question(true)]
  // Ours, not `root`'s: it only calls the package that is tested.
  const typescript = `${import.meta.dirname}/schema-typescript.ts`
  const haus = at("typescript/packages/haus/dist/index.js")
  const effect = at("typescript/packages/effect/dist/schema-file.js")
  const python = at("python/fuzz/schema_check_runner.py")
  return {
    judge: onlyJudge(runner("lean", alone, at("spec/lean/.lake/build/bin/haus-ref"), ["--schema-check-batch"])),
    others: [
      runner("typescript", alone, NODE, [typescript, haus], [typescript, haus]),
      runner("effect", alone, NODE, [typescript, effect], [typescript, effect, haus]),
      runner("rust", alone, at("fuzz/schema-rust/target/release/schema_check_runner")),
      runner("python", resolving, at("python/.venv/bin/python"), [python], [python]),
      runner("go", resolving, at("fuzz/.build/go-runner"), ["--schema-check"]),
      runner("swift", resolving, at("fuzz/.build/swift-runner"), ["--schema-check"]),
      runner("jvm", resolving, at("fuzz/.build/jvm-runner/bin/jvm-runner"), ["--schema-check"], [at("fuzz/.build/jvm-runner/lib")]),
      runner("zig", alone, at("zig/zig-out/bin/zig-runner"), ["--schema-check"]),
      runner("ocaml", resolving, at("ocaml/_build/default/fuzz/runner.exe"), ["--schema-check"]),
      runner("blood", resolving, at("fuzz/.build/blood-runner"), ["--schema-check"]),
    ],
  } satisfies Runners<SchemaText>
})
