/** The subcommands for cost: node fuzz/src/main.ts timing|scaling|flat|worst [--quick] [--strict] [--runners A,B] [--cells A,B] [--root DIR] [--out DIR] */
import { Effect, Option, String } from "effect"
import { Command, Flag } from "effect/cli"
import { everywhere } from "../flags.ts"
import { Findings } from "../run/findings.ts"
import { cost, type CostMode } from "./cost.ts"
import { flat } from "./flat.ts"
import { type Chosen, scaling, timing } from "./growth.ts"
import { type Guard, guarding } from "./measuring.ts"
import { worst } from "./worst.ts"

const names = Option.match({ onNone: () => [], onSome: String.split(",") })

const subcommand = <E, R>(name: string, description: string, make: (guard: Guard, chosen: Chosen) => Effect.Effect<CostMode, E, R>) =>
  Command.make(name, {
    ...everywhere(name),
    runners: Flag.String("runners").pipe(Flag.withDescription("Only these, comma-separated; nobody judges, so Lean is one of them"), Flag.optional),
    quick: Flag.Boolean("quick").pipe(Flag.withDescription("Small inputs, for pull requests"), Flag.withDefault(false)),
    strict: Flag.Boolean("strict").pipe(Flag.withDescription("Red also when a known failure (fuzz/src/plain/known.ts) is gone"), Flag.withDefault(false)),
    timeout: Flag.Int("timeout").pipe(Flag.withDescription("Seconds of CPU time for each call; default: the mode's own"), Flag.optional),
    cells: Flag.String("cells").pipe(Flag.withDescription("Only the cells whose names start so, comma-separated"), Flag.optional),
  }, Effect.fn(name)(function* ({ root, quick, strict, timeout, ...f }) {
    const guard = yield* guarding()
    const mode = yield* make(guard, { root, quick, runners: names(f.runners), cells: names(f.cells), timeout: Option.map(timeout, (s) => s * 1000) })
    yield* cost(mode, { quick, strict })
  }, Effect.scoped)).pipe(
    Command.withDescription(description),
    Command.provide((f) => Findings.layer(f.out)),
  )

export const costCommands = [
  subcommand("timing", "Cost: hostile documents that grow; time and memory must grow no faster", timing),
  subcommand("scaling", "Cost: the scaling matrix, hostile schemas and rules that grow", scaling),
  subcommand("flat", "Cost: long streams, in memory that doesn't grow", flat),
  subcommand("worst", "Cost: the time and the memory of the dearest inputs", worst),
] as const
