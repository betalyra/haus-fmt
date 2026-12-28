/** The std/time runners. Each reads a file with a line `TYPE HEX` for each case, and prints `ok` or `no`. */
import { Array, Effect, Match, Option } from "effect"
import { Hex } from "effect/encoding"
import type { Case } from "../../../src/time-gen.ts"
import { Answer } from "../core/answer.ts"
import { NODE, onlyJudge, runner, under } from "../programs.ts"
import type { Runners } from "../run/fuzz.ts"
import { Input } from "../run/input.ts"
import type { Question } from "../run/runner.ts"

export const timeLine = Match.type<string>().pipe(
  Match.when("ok", () => Answer.Accepted({ result: {} })),
  Match.when("no", () => Answer.Rejected({ error: Option.none() })),
  Match.option,
)

export const writeTime = (c: Case): string => `${c.type} ${Hex.encode(c.text)}`

const question: Question<Case> = {
  input: Input.Lines({ line: writeTime }),
  args: (path) => Array.of(path),
  read: timeLine,
}

export const timeRunners = Effect.fn("timeRunners")(function* (root: string) {
  const at = yield* under(root)
  // Ours, not `root`'s: it only calls the package that is tested.
  const typescript = `${import.meta.dirname}/time-typescript.ts`
  const haus = at("typescript/packages/haus/dist/index.js")
  const python = at("python/fuzz/time_runner.py")
  const schema = at("test-suite/rules/schemas/std-time.schema.haus")
  return {
    judge: onlyJudge(runner("lean", question, at("spec/lean/.lake/build/bin/haus-ref"), ["--time-batch"])),
    others: [
      runner("typescript", question, NODE, [typescript, haus], [typescript, haus]),
      runner("rust", question, at("rust/target/release/examples/time_runner")),
      runner("roc", question, at("fuzz/.build/roc-time-runner")),
      runner("python", question, at("python/.venv/bin/python"), [python], [python]),
      runner("go", question, at("fuzz/.build/go-runner"), ["--time"]),
      runner("swift", question, at("fuzz/.build/swift-runner"), ["--time"]),
      runner("jvm", question, at("fuzz/.build/jvm-runner/bin/jvm-runner"), ["--time"], [at("fuzz/.build/jvm-runner/lib")]),
      runner("zig", question, at("zig/zig-out/bin/zig-runner"), ["--time"]),
      // The rule language on the suite's std/time schema, which is not the checker of the `rust` runner.
      runner("rules-rust", question, at("rust/target/release/examples/rule_runner"), ["--time", schema], [schema]),
    ],
  } satisfies Runners<Case>
})
