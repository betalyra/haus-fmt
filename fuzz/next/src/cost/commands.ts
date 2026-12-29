/** The commands of the runners under test: which of them run, with how much heap, and one broken on purpose. */
import { Array, Config, Effect, Option, String } from "effect"
import { type Binding, bindings } from "../../../src/timing-runners.ts"
import { NODE, under } from "../programs.ts"
import { NothingBroken, UnknownRunner } from "../run/errors.ts"

export type Command = Array.NonEmptyReadonlyArray<string>

const SPOILER = `${import.meta.dirname}/../../../src/broken-cost.ts`

/** What makes one runner's command another with HAUS_FUZZ_BROKEN="FAULT TEXT": the one with TEXT in it (../../../src/broken-cost.ts). */
export const spoiling = Effect.fn("spoiling")(function* (commands: ReadonlyArray<ReadonlyArray<string>>) {
  const setting = yield* Config.option(Config.String("HAUS_FUZZ_BROKEN"))
  if (Option.isNone(setting)) return (command: Command): Command => command
  const [fault, victim = ""] = String.split(setting.value, " ")
  const isIt = (command: ReadonlyArray<string>) => victim !== "" && String.includes(victim)(Array.join(command, " "))
  if (!Array.some(commands, isIt)) return yield* NothingBroken.make({ message: `HAUS_FUZZ_BROKEN="${setting.value}" breaks no runner of this run ("FAULT TEXT", with TEXT from its command)` })
  return (command: Command): Command => (isIt(command) ? [NODE, SPOILER, fault, ...command] : command)
})
export type Spoil = Effect.Success<ReturnType<typeof spoiling>>

/** A JVM takes a quarter of the machine's memory before it collects much. With a heap of its own size it runs out of it instead. */
export const withHeap = (binding: string, heap: string) => (command: Command): Command =>
  binding === "jvm" ? ["/usr/bin/env", `JAVA_TOOL_OPTIONS=-Xmx${heap}`, ...command] : command

/** The files that a command names. */
export const filesOf = (commands: ReadonlyArray<ReadonlyArray<string>>): ReadonlyArray<string> => Array.dedupe(Array.filter(Array.flatten(commands), String.startsWith("/")))

/** Those with these names, or all for none. */
export const named = Effect.fn("named")(function* <A>(all: ReadonlyArray<A>, nameOf: (a: A) => string, names: ReadonlyArray<string>) {
  const known = Array.map(all, nameOf)
  const unknown = Array.difference(names, known)
  if (Array.isArrayNonEmpty(unknown)) return yield* UnknownRunner.make({ message: `no runner ${Array.join(unknown, ", ")} (${Array.join(known, ", ")})` })
  return Array.isReadonlyArrayEmpty(names) ? all : Array.filter(all, (a) => Array.contains(names, nameOf(a)))
})

/** The runners of a checkout, as the modes that read haus text call them. */
export const textBindings = Effect.fn("textBindings")(function* (root: string, names: ReadonlyArray<string>) {
  const at = yield* under(root)
  return yield* named(bindings(at(".")), (b) => b.name, names)
})
export const commandOf = ({ program, prefix = [] }: Binding): Command => [program, ...prefix]
/** The binding with another command. */
export const calledBy = (binding: Binding, [program, ...prefix]: Command): Binding => ({ ...binding, program, prefix })

/** Those cells whose names start with one of these; all for none. Asking for one that isn't there is a mistake. */
export const wanted = (only: ReadonlyArray<string>) => (cell: string): boolean => Array.isReadonlyArrayEmpty(only) || Array.some(only, (o) => String.startsWith(o)(cell))
