/** Asking Lean before a run, for what cases are made of. */
import { Array, Effect, Option, Path, Result } from "effect"
import { said, Said } from "../core/answer.ts"
import { readAnswers } from "../core/lines.ts"
import { Findings } from "../run/findings.ts"
import type { Batch } from "../run/input.ts"
import { writeCases } from "../run/input.ts"
import { run } from "../run/process.ts"
import type { Runner } from "../run/runner.ts"
import { valueLine } from "./lines.ts"
import { BadSchema } from "./suites.ts"

/** What Lean says after `ok` for each case, as it says it; none where Lean rejects it. The cases must be of one kind. */
export const results = Effect.fn("results")(function* <Case>(lean: Runner<Case>, cases: ReadonlyArray<Case>) {
  const { join } = yield* Path.Path
  const { folder } = yield* Findings
  if (!Array.isReadonlyArrayNonEmpty(cases)) return []
  const file = join(folder, "for-lean")
  yield* writeCases(lean.asks.input, cases satisfies Batch<Case>, file)
  const asked = yield* Effect.fromOption(lean.asks.question(Array.headNonEmpty(cases)), () => BadSchema.make({ message: "Lean has nothing for these cases" }))
  const failed = (why: string) => BadSchema.make({ message: `Lean can't make cases: ${why}` })
  const output = yield* run({ program: lean.program.program, args: [...lean.program.args, ...asked.args(file, cases.length)] }, { time: lean.limits.time(cases.length), outputBytes: lean.limits.outputBytes }).pipe(
    Effect.mapError((e) => failed(e._tag === "RunFailed" ? e.failure._tag : e.message)),
  )
  const answers = yield* Effect.fromResult(Result.mapError(readAnswers(output, cases.length, valueLine((text) => Option.some({ text }))), (f) => failed(f._tag)))
  return Array.map(answers, (answer) => Option.flatMap(said(answer), Said.$match({ Accepted: ({ result }) => Option.fromUndefinedOr(result["text"]), Rejected: () => Option.none() })))
}, Effect.scoped)
