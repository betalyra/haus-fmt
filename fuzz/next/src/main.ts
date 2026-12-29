/**
 * The new fuzzer, one subcommand for each mode:
 *
 *   node fuzz/next/src/main.ts time|parser|streams|canonical|format|schema-files|schema-lists|rules|rule-files|rule-lists|hostile|build|imports|strings|limits|big-limits
 *     [--count N] [--seed S] [--runners rust,go] [--root DIR] [--out DIR] [--jobs N]
 *   node fuzz/next/src/main.ts timing|scaling|flat|worst   (./cost/subcommands.ts)
 *
 * Exits 0 only when every runner was compared with Lean on every case, and nothing was found.
 */
// The two modules by themselves: the whole package takes a second longer to load.
import * as NodeRuntime from "@effect/platform-node/NodeRuntime"
import * as NodeServices from "@effect/platform-node/NodeServices"
import { Clock, Config, Console, Duration, Effect, Layer, Option, String } from "effect"
import { Command, Flag } from "effect/cli"
import { builtCampaign } from "./api/built-runners.ts"
import { importCampaign } from "./api/import-runners.ts"
import { stringRunners } from "./api/string-runners.ts"
import { stringMode } from "./api/strings.ts"
import { spoilt } from "./broken.ts"
import { costCommands } from "./cost/subcommands.ts"
import { everywhere } from "./flags.ts"
import { formatRunners } from "./modes/format-runners.ts"
import { format } from "./modes/format.ts"
import { bigLimitRunners, limitRunners } from "./modes/limits-runners.ts"
import { bigLimits, limits } from "./modes/limits.ts"
import { hostile, ruleFiles } from "./modes/rule-files.ts"
import { ruleLists } from "./modes/rule-lists.ts"
import { fileRunners, hostileRunners, valueRunners } from "./modes/rule-runners.ts"
import { rules } from "./modes/rules.ts"
import { schemaFiles } from "./modes/schema-files.ts"
import { schemaLists } from "./modes/schema-lists.ts"
import { schemaRunners } from "./modes/schema-runners.ts"
import { canonicalRunners, parserRunners, streamRunners } from "./modes/text-runners.ts"
import { canonicalMode, parserMode, streamMode } from "./modes/text.ts"
import { timeRunners } from "./modes/time-runners.ts"
import { time } from "./modes/time.ts"
import { type Campaign, choose } from "./programs.ts"
import { NotGreen } from "./run/errors.ts"
import { Findings } from "./run/findings.ts"
import { fuzz, type Mode, type Runners } from "./run/fuzz.ts"
import { Processes } from "./run/processes.ts"
import { allErrorsCampaign } from "./values/all-errors-runners.ts"
import { jsonCampaign } from "./values/json-runners.ts"
import { schemaCampaign } from "./values/schema-runners.ts"

const atLeastOne = (name: string) => Flag.Int(name).pipe(Flag.filter((n) => n >= 1, (n) => `1 or more, not ${n}`))

/** Every mode's flags; the size of a batch, how many runners run at once and the folder are the mode's own by default. */
const flags = (name: string, batch: number, jobs: number) => ({
  count: atLeastOne("count").pipe(Flag.withDescription("How many random cases"), Flag.withDefault(20_000)),
  seed: Flag.Int("seed").pipe(Flag.withDescription("Repeats a run; default: a new one"), Flag.optional),
  batch: atLeastOne("batch").pipe(Flag.withDescription("Cases for each run of a runner; no influence on which cases, but for modes whose batches are all of one kind: format, rules, hostile"), Flag.withDefault(batch)),
  ...everywhere(name),
  jobs: atLeastOne("jobs").pipe(Flag.withDescription("How many runners at once"), Flag.withDefault(jobs)),
  shrinkSeconds: Flag.Int("shrink-seconds").pipe(
    Flag.withDescription("Time for making findings smaller"),
    Flag.withFallbackConfig(Config.Int("HAUS_FUZZ_SHRINK_SECONDS")),
    Flag.withDefault(300),
  ),
  quick: Flag.Boolean("quick").pipe(Flag.withDescription("Only a fixed part of a very long complete list, which the report names: for pull requests"), Flag.withDefault(false)),
  noList: Flag.Boolean("no-list").pipe(Flag.withDescription("Only random cases, without the mode's complete list"), Flag.withDefault(false)),
})

/** A subcommand: the mode's cases (`list`: with its complete list), and its runners under a root. */
const subcommand = <Case, E, R, E2, R2>(
  name: string,
  batch: number,
  description: string,
  mode: (list: boolean) => Effect.Effect<Mode<Case>, E, R>,
  runners: (root: string) => Effect.Effect<Runners<Case>, E2, R2>,
  jobs?: number,
) => campaign(name, batch, description, (root, list): Effect.Effect<Campaign<Case>, E | E2, R | R2> => Effect.all({ runners: runners(root), mode: mode(list) }, { concurrency: 1 }), jobs)

/** A subcommand whose cases and runners are made of the same files. */
const campaign = <Case, E, R, E2 = never, R2 = never>(
  name: string,
  batch: number,
  description: string,
  make: (root: string, list: boolean, quick: boolean) => Effect.Effect<Campaign<Case, E2, R2>, E, R>,
  jobs = 3,
) =>
  Command.make(name, flags(name, batch, jobs), Effect.fn(name)(function* (f) {
    const { mode, runners, made } = yield* make(f.root, !f.noList, f.quick)
    const chosen = yield* choose(runners, Option.match(f.runners, { onNone: () => [], onSome: String.split(",") }))
    const tested = yield* spoilt(chosen)
    const now = yield* Clock.currentTimeMillis
    const seed = Option.getOrElse(f.seed, () => now % 1_000_000)
    yield* fuzz(mode, tested, { seed, count: f.count, batch: f.batch, jobs: f.jobs, shrinking: Duration.seconds(f.shrinkSeconds) }, made?.(seed, f.count))
  }, Effect.scoped)).pipe(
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
    campaign("json", 100_000, "The JSON forms, written and read, with a schema and without; as many random cases of each of six kinds", jsonCampaign),
    campaign("schema", 20_000, "Values decoded with a schema and encoded again", schemaCampaign),
    campaign("all-errors", 20_000, "Every error and hint of a value or a stream, and the first alone", allErrorsCampaign),
    subcommand("schema-files", 5000, "Random schema files: do they load, and with which code are they refused?", () => Effect.succeed(schemaFiles), schemaRunners),
    subcommand("schema-lists", 5000, "Every small schema file", schemaLists, schemaRunners),
    subcommand("rules", 5000, "Values of the official schemas, by every rule engine", () => rules, valueRunners),
    subcommand("rule-files", 500, "Random files of rules and their values, by every rule engine", () => Effect.succeed(ruleFiles), fileRunners),
    subcommand("rule-lists", 500, "Every small file of rules, and every operator with every edge number", ruleLists, fileRunners),
    subcommand("hostile", 4, "Files of rules that are made to cost much", () => Effect.succeed(hostile), hostileRunners),
    campaign("build", 5000, "Values built in code with every binding's constructors, and written", builtCampaign),
    campaign("imports", 1000, "Schema files that import each other, and packages, on disk", importCampaign),
    subcommand("strings", 20_000, "Text as the language's own string, also with half a character", (list) => Effect.succeed(stringMode(list)), stringRunners),
    subcommand("limits", 10_000, "The limits, each case with its own", (list) => Effect.succeed(limits(list)), limitRunners),
    // One runner at a time: each may take 4 GB.
    subcommand("big-limits", 1, "Texts around the limit of 16 Mi characters; --count 14 is all of them", () => Effect.succeed(bigLimits), bigLimitRunners, 1),
    ...costCommands,
  ]),
)

/** About the call or the machine, not about a case: one line says it. */
const stop = (e: { readonly _tag: string; readonly message: string }): Effect.Effect<never, NotGreen> =>
  Effect.andThen(Console.error(`${e._tag}: ${e.message}`), NotGreen.make({ complaints: [e.message] }))

Command.run(command, { version: "0.0.0" }).pipe(
  Effect.catchTags({ UnknownRunner: stop, NothingBroken: stop, MissingFiles: stop, CannotStart: stop, FolderInUse: stop, PlatformError: stop, ConfigError: stop, BadSchema: stop, UnreadableGrammar: stop }),
  Effect.provide(Layer.merge(NodeServices.layer, Processes.layerNode)),
  NodeRuntime.runMain,
)
