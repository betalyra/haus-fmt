/**
 * The new fuzzer. One mode so far, std/time:
 *
 *   node fuzz/next/src/main.ts [--count N] [--seed S] [--runners rust,go] [--root DIR] [--out DIR] [--jobs N]
 *
 * Exits 0 only when every runner was compared with Lean on every case, and nothing was found.
 */
// The two modules by themselves: the whole package takes a second longer to load.
import * as NodeRuntime from "@effect/platform-node/NodeRuntime"
import * as NodeServices from "@effect/platform-node/NodeServices"
import { Clock, Config, Console, Duration, Effect, Option, String } from "effect"
import { Command, Flag } from "effect/cli"
import { spoilt } from "./broken.ts"
import { time } from "./modes/time.ts"
import { NotGreen } from "./run/errors.ts"
import { Findings } from "./run/findings.ts"
import { fuzz } from "./run/fuzz.ts"
import { choose } from "./runners.ts"

const atLeastOne = (name: string) => Flag.Int(name).pipe(Flag.filter((n) => n >= 1, (n) => `1 or more, not ${n}`))

const flags = {
  count: atLeastOne("count").pipe(Flag.withDescription("How many cases"), Flag.withDefault(20_000)),
  seed: Flag.Int("seed").pipe(Flag.withDescription("Repeats a run; default: a new one"), Flag.optional),
  batch: atLeastOne("batch").pipe(Flag.withDescription("Cases for each run of a runner; no influence on which cases"), Flag.withDefault(100_000)),
  runners: Flag.String("runners").pipe(Flag.withDescription("Only these, comma-separated; Lean always judges"), Flag.optional),
  root: Flag.String("root").pipe(
    Flag.withDescription("The checkout whose built runners are tested; default: this one"),
    Flag.withFallbackConfig(Config.String("HAUS_FUZZ_ROOT")),
    Flag.withDefault(`${import.meta.dirname}/../../..`),
  ),
  out: Flag.String("out").pipe(Flag.withDescription("The run's folder, for this run alone"), Flag.withDefault("fuzz/.out/next-time")),
  jobs: atLeastOne("jobs").pipe(Flag.withDescription("How many runners at once"), Flag.withDefault(3)),
  shrinkSeconds: Flag.Int("shrink-seconds").pipe(
    Flag.withDescription("Time for making findings smaller"),
    Flag.withFallbackConfig(Config.Int("HAUS_FUZZ_SHRINK_SECONDS")),
    Flag.withDefault(300),
  ),
}

const command = Command.make("fuzz", flags, Effect.fn("main")(function* (f) {
  const names = Option.match(f.runners, { onNone: () => [], onSome: String.split(",") })
  const chosen = yield* choose(f.root, names)
  const runners = yield* spoilt(chosen)
  const now = yield* Clock.currentTimeMillis
  const seed = Option.getOrElse(f.seed, () => now % 1_000_000)
  yield* fuzz(time, runners, { seed, count: f.count, batch: f.batch, jobs: f.jobs, shrinking: Duration.seconds(f.shrinkSeconds) })
})).pipe(Command.provide((f) => Findings.layer(f.out)))

/** About the call or the machine, not about a case: one line says it. */
const stop = (e: { readonly _tag: string; readonly message: string }): Effect.Effect<never, NotGreen> =>
  Effect.andThen(Console.error(`${e._tag}: ${e.message}`), NotGreen.make({ complaints: [e.message] }))

Command.run(command, { version: "0.0.0" }).pipe(
  Effect.catchTags({ UnknownRunner: stop, NothingBroken: stop, MissingFiles: stop, CannotStart: stop, FolderInUse: stop, PlatformError: stop, ConfigError: stop }),
  Effect.provide(NodeServices.layer),
  NodeRuntime.runMain,
)
