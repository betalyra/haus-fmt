/**
 * Does the fuzzer work? With HAUS_FUZZ_BROKEN="FAULT TEXT", the runner whose command has TEXT in it is spoilt in one
 * way by the old fuzzer's ../../src/broken.ts; ../../src/broken-table.ts tries every fault. A spoilt runner gets less
 * time, so that a hang is over soon.
 */
import { Array, Config, Duration, Effect, Option, String } from "effect"
import { NODE } from "./programs.ts"
import { NothingBroken } from "./run/errors.ts"
import type { Runners } from "./run/fuzz.ts"
import type { Runner } from "./run/runner.ts"

const SPOILER = `${import.meta.dirname}/../../src/broken.ts`

const isVictim = (text: string) => <Case>({ program }: Runner<Case>): boolean => String.includes(text)(Array.join([program.program, ...program.args], " "))

const spoil = (fault: string) => <Case>(runner: Runner<Case>): Runner<Case> => ({
  ...runner,
  program: { program: NODE, args: [SPOILER, fault, runner.program.program, ...runner.program.args] },
  files: Array.append(runner.files, SPOILER),
  limits: { ...runner.limits, time: () => Duration.seconds(5), hanging: Duration.seconds(20) },
})

export const spoilt = Effect.fn("spoilt")(function* <Case>({ judge, others }: Runners<Case>) {
  const setting = yield* Config.option(Config.String("HAUS_FUZZ_BROKEN"))
  if (Option.isNone(setting)) return { judge, others } satisfies Runners<Case>
  const [fault, victim] = String.split(setting.value, " ")
  const isIt = isVictim(victim ?? "")
  if (victim === undefined || !Array.some([...judge.runners, ...others], isIt)) {
    return yield* NothingBroken.make({ message: `HAUS_FUZZ_BROKEN="${setting.value}" breaks no runner of this run ("FAULT TEXT", with TEXT from its command)` })
  }
  const change = (runner: Runner<Case>) => (isIt(runner) ? spoil(fault)(runner) : runner)
  return { judge: { ...judge, runners: Array.map(judge.runners, change) }, others: Array.map(others, change) } satisfies Runners<Case>
})
