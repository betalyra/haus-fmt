/** The flags that every subcommand has. */
import { Config } from "effect"
import { Flag } from "effect/cli"

export const everywhere = (name: string) => ({
  runners: Flag.String("runners").pipe(Flag.withDescription("Only these, comma-separated; Lean always judges"), Flag.optional),
  root: Flag.String("root").pipe(
    Flag.withDescription("The checkout whose built runners are tested; default: this one"),
    Flag.withFallbackConfig(Config.String("HAUS_FUZZ_ROOT")),
    Flag.withDefault(`${import.meta.dirname}/../../..`),
  ),
  out: Flag.String("out").pipe(Flag.withDescription("The run's folder, for this run alone"), Flag.withDefault(`fuzz/.out/next-${name}`)),
})
