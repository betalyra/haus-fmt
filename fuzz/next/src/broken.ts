/**
 * Does the fuzzer work? With HAUS_FUZZ_BROKEN="FAULT TEXT", the runner whose command has TEXT in it is spoilt in one
 * way by the old fuzzer's ../../src/broken.ts; ../../src/broken-table.ts tries every fault. A spoilt runner gets less
 * time, so that a hang is over soon.
 */
import { Array, Config, Duration, Effect, Option, Path, String } from "effect"
import { NothingBroken } from "./run/errors.ts"
import type { Runners } from "./run/fuzz.ts"
import type { Runner } from "./run/runner.ts"

const isVictim = (text: string) => (runner: Runner): boolean => {
  const { program, args } = runner.command("")
  return String.includes(text)(Array.join([program, ...args], " "))
}

const spoil = (spoiler: string, fault: string) => (runner: Runner): Runner => ({
  ...runner,
  command: (file) => {
    const { program, args } = runner.command(file)
    return { program: process.execPath, args: [spoiler, fault, program, ...args] }
  },
  files: Array.append(runner.files, spoiler),
  limits: { ...runner.limits, time: () => Duration.seconds(5), hanging: Duration.seconds(20) },
})

export const spoilt = Effect.fn("spoilt")(function* (runners: Runners) {
  const path = yield* Path.Path
  const setting = yield* Config.option(Config.String("HAUS_FUZZ_BROKEN"))
  if (Option.isNone(setting)) return runners
  const [fault, victim] = String.split(setting.value, " ")
  const isIt = isVictim(victim ?? "")
  if (victim === undefined || !Array.some([runners.judge, ...runners.others], isIt)) {
    return yield* NothingBroken.make({ message: `HAUS_FUZZ_BROKEN="${setting.value}" breaks no runner of this run ("FAULT TEXT", with TEXT from its command)` })
  }
  const change = (runner: Runner) => (isIt(runner) ? spoil(path.join(import.meta.dirname, "../../src/broken.ts"), fault)(runner) : runner)
  return { judge: change(runners.judge), others: Array.map(runners.others, change) } satisfies Runners
})
