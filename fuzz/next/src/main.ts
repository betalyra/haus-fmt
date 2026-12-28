/**
 * The new fuzzer, one subcommand for each mode:
 *
 *   node fuzz/next/src/main.ts time|parser|streams|canonical|format
 *     [--count N] [--seed S] [--runners rust,go] [--root DIR] [--out DIR] [--jobs N]
 *
 * Exits 0 only when every runner was compared with Lean on every case, and nothing was found.
 */
// The two modules by themselves: the whole package takes a second longer to load.
import * as NodeRuntime from "@effect/platform-node/NodeRuntime"
import * as NodeServices from "@effect/platform-node/NodeServices"
import { Clock, Config, Console, Duration, Effect, Layer, Option, String } from "effect"
import { Command, Flag } from "effect/cli"
import { spoilt } from "./broken.ts"
import { formatRunners } from "./modes/format-runners.ts"
import { format } from "./modes/format.ts"
import { canonicalRunners, parserRunners, streamRunners } from "./modes/text-runners.ts"
import { canonicalMode, parserMode, streamMode } from "./modes/text.ts"
import { timeRunners } from "./modes/time-runners.ts"
import { time } from "./modes/time.ts"
import { choose } from "./programs.ts"
import { NotGreen } from "./run/errors.ts"
import { Findings } from "./run/findings.ts"
import { fuzz, type Mode, type Runners } from "./run/fuzz.ts"
import { Processes } from "./run/processes.ts"

const atLeastOne = (name: string) => Flag.Int(name).pipe(Flag.filter((n) => n >= 1, (n) => `1 or more, not ${n}`))

/** Every mode's flags; the size of a batch and the folder are the mode's own by default. */
const flags = (name: string, batch: number) => ({
  count: atLeastOne("count").pipe(Flag.withDescription("How many random cases"), Flag.withDefault(20_000)),
  seed: Flag.Int("seed").pipe(Flag.withDescription("Repeats a run; default: a new one"), Flag.optional),
  batch: atLeastOne("batch").pipe(Flag.withDescription("Cases for each run of a runner; no influence on which cases, but for format, where a batch has one layout"), Flag.withDefault(batch)),
  runners: Flag.String("runners").pipe(Flag.withDescription("Only these, comma-separated; Lean always judges"), Flag.optional),
  root: Flag.String("root").pipe(
    Flag.withDescription("The checkout whose built runners are tested; default: this one"),
    Flag.withFallbackConfig(Config.String("HAUS_FUZZ_ROOT")),
    Flag.withDefault(`${import.meta.dirname}/../../..`),
  ),
  out: Flag.String("out").pipe(Flag.withDescription("The run's folder, for this run alone"), Flag.withDefault(`fuzz/.out/next-${name}`)),
  jobs: atLeastOne("jobs").pipe(Flag.withDescription("How many runners at once"), Flag.withDefault(3)),
  shrinkSeconds: Flag.Int("shrink-seconds").pipe(
    Flag.withDescription("Time for making findings smaller"),
    Flag.withFallbackConfig(Config.Int("HAUS_FUZZ_SHRINK_SECONDS")),
    Flag.withDefault(300),
  ),
  noList: Flag.Boolean("no-list").pipe(Flag.withDescription("Only random cases, without the mode's complete list"), Flag.withDefault(false)),
})

/** A subcommand: the mode's cases (`list`: with its complete list), and its runners under a root. */
const subcommand = <Case, E, R, E2, R2>(
  name: string,
  batch: number,
  description: string,
  mode: (list: boolean) => Effect.Effect<Mode<Case>, E, R>,
  runners: (root: string) => Effect.Effect<Runners<Case>, E2, R2>,
) =>
  Command.make(name, flags(name, batch), Effect.fn(name)(function* (f) {
    const all = yield* runners(f.root)
    const chosen = yield* choose(all, Option.match(f.runners, { onNone: () => [], onSome: String.split(",") }))
    const tested = yield* spoilt(chosen)
    const cases = yield* mode(!f.noList)
    const now = yield* Clock.currentTimeMillis
    const seed = Option.getOrElse(f.seed, () => now % 1_000_000)
    yield* fuzz(cases, tested, { seed, count: f.count, batch: f.batch, jobs: f.jobs, shrinking: Duration.seconds(f.shrinkSeconds) })
  })).pipe(
    Command.withDescription(description),
    Command.provide((f) => Findings.layer(f.out)),
  )

const command = Command.make("fuzz").pipe(
  Command.withDescription("The same cases through every binding, compared with Lean"),
  Command.withSubcommands([
    subcommand("time", 100_000, "std/time: does a text fit a type?", () => Effect.succeed(time), timeRunners),
    subcommand("parser", 5000, "The parsers: values, or the error's code and place", parserMode, parserRunners),
    subcommand("streams", 5000, "The stream readers, on the parser's cases in pieces", streamMode, streamRunners),
    subcommand("canonical", 5000, "The canonical form of every value", () => canonicalMode, canonicalRunners),
    subcommand("format", 1000, "The formatters and value writers, in every layout", () => format, formatRunners),
  ]),
)

/** About the call or the machine, not about a case: one line says it. */
const stop = (e: { readonly _tag: string; readonly message: string }): Effect.Effect<never, NotGreen> =>
  Effect.andThen(Console.error(`${e._tag}: ${e.message}`), NotGreen.make({ complaints: [e.message] }))

Command.run(command, { version: "0.0.0" }).pipe(
  Effect.catchTags({ UnknownRunner: stop, NothingBroken: stop, MissingFiles: stop, CannotStart: stop, FolderInUse: stop, PlatformError: stop, ConfigError: stop }),
  Effect.provide(Layer.merge(NodeServices.layer, Processes.layerNode)),
  NodeRuntime.runMain,
)
