/** The programs under test, built by `sh fuzz/build.sh` and found under a checkout of this repository, and choosing among them. */
import { Array, Duration, Effect, Option, Path } from "effect"
import type { Answer } from "./core/answer.ts"
import { UnknownRunner } from "./run/errors.ts"
import type { Judge, Made, Mode, Runners } from "./run/fuzz.ts"
import type { Batch, Input } from "./run/input.ts"
import type { Asks, Limits, Question, Runner } from "./run/runner.ts"

/** The Node that runs this, for runners and spoilers that are TypeScript. */
export const NODE = process.execPath

export const LIMITS: Limits = {
  // It is there to end a program that hangs, not to judge its speed: Lean needs 20 s for some lists on a busy machine.
  time: (cases) => Duration.millis(60_000 + cases),
  outputBytes: 2 ** 28,
  // Finding one case that breaks a runner in a batch of 100,000 takes about 17.
  failedRuns: 40,
  hanging: Duration.minutes(10),
}

/** A runner that `asks` a program. `files`: what the program needs besides itself. */
export const runner = <Case>(name: string, asks: Asks<Case>, program: string, args: ReadonlyArray<string> = [], files: ReadonlyArray<string> = []): Runner<Case> => ({
  name,
  program: { program, args },
  files: [program, ...files],
  asks,
  limits: LIMITS,
})

/** The same question for every case. */
export const always = <Case>(input: Input<Case>, question: Question<Case>): Asks<Case> => ({ input, question: () => Option.some(question) })

/** Lean asked in one way: its answer is the truth. */
export const onlyJudge = <Case>(lean: Runner<Case>): Judge<Case> => ({ runners: [lean], truth: (answers: Batch<Answer>) => Array.headNonEmpty(answers) })

/** What a subcommand runs. */
export interface Campaign<Case, E = never, R = never> {
  readonly mode: Mode<Case>
  readonly runners: Runners<Case>
  /** The random cases of a seed, where a plain function can't make them. */
  readonly made?: (seed: number, count: number) => Made<Case, E, R>
}

/** Paths under `root`. */
export const under = Effect.fn("under")(function* (root: string) {
  const path = yield* Path.Path
  const absolute = path.resolve(root)
  return (file: string) => path.join(absolute, file)
})

/** The runners with these names, or all for none. Lean always judges, so naming it changes nothing. */
export const choose = Effect.fn("choose")(function* <Case>({ judge, others }: Runners<Case>, names: ReadonlyArray<string>) {
  const known = ["lean", ...Array.map(others, (r) => r.name)]
  const unknown = Array.difference(names, known)
  if (Array.isArrayNonEmpty(unknown)) return yield* UnknownRunner.make({ message: `no runner ${Array.join(unknown, ", ")} (${Array.join(known, ", ")})` })
  const chosen = Array.isReadonlyArrayEmpty(names) ? others : Array.filter(others, (r) => Array.contains(names, r.name))
  if (!Array.isReadonlyArrayNonEmpty(chosen)) return yield* UnknownRunner.make({ message: "nothing to compare with lean: name another runner" })
  return { judge, others: chosen } satisfies Runners<Case>
})
