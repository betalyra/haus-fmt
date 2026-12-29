/** Long streams through the stream readers, whose memory has to stay flat (../../../src/flat.ts). */
import { Array, Effect, Option } from "effect"
import { FLAT_HEAD, FLAT_STREAMS, flatColumns, type FlatSettings, flatSettingsOf, flatTop, judgingFlat } from "../../../src/flat.ts"
import { knownFor } from "../../../src/matrix-tools.ts"
import { fmtMs, fmtSize, runWatched } from "../../../src/measure.ts"
import type { Chosen } from "./growth.ts"
import { commandOf, filesOf, spoiling, textBindings, wanted, withHeap } from "./commands.ts"
import type { CostMode, Program } from "./cost.ts"
import { ofFlat } from "./judgement.ts"
import { answering, type Guard } from "./measuring.ts"

/** One stream reader on each kind of stream. */
export const flatProgram = (guard: Guard, runner: string, [program, ...args]: Array.NonEmptyReadonlyArray<string>, s: FlatSettings, isWanted: (cell: string) => boolean): Program => {
  const cells = Array.filter(Array.map(FLAT_STREAMS, (kind) => ({ kind, id: `flat/${kind}` })), ({ id }) => isWanted(id))
  return {
    runner,
    cells: Array.map(cells, (c) => c.id),
    open: Effect.succeed((cell) =>
      Effect.map(
        answering(judgingFlat(Option.match(Array.findFirst(cells, (c) => c.id === cell), { onNone: () => "values", onSome: (c) => c.kind }), s), (stream) =>
          guard((signal) => runWatched(program, [...args, "--stream-stdin"], s.timeoutMs, s.rssMb, (stdin) => stream.feed(stdin), signal))),
        (row) => ({ judgement: ofFlat(row), columns: flatColumns(row) }),
      )),
  }
}

export const flat = Effect.fn("flat")(function* (guard: Guard, { root, runners, cells, quick, timeout }: Chosen) {
  const settings = flatSettingsOf(flatTop(quick), ...Option.toArray(Option.map(timeout, (ms) => ms / 1000)))
  const all = yield* textBindings(root, runners)
  const readers = Array.filter(all, (b) => b.stdin === true)
  const without = Array.filter(all, (b) => b.stdin !== true)
  const spoil = yield* spoiling(Array.map(readers, commandOf))
  return {
    name: "flat",
    about: `streams of ${Array.join(Array.map(settings.sizes, fmtSize), ", ")}, made as they are read; limits ${fmtMs(settings.timeoutMs)} and ${settings.rssMb} MB; bad: the peak grows by more than ${settings.slackMb} MB from the second (the first warms up) to the last`,
    head: FLAT_HEAD,
    runners: Array.map(all, (b) => ({ name: b.name, files: filesOf([commandOf(b)]) })),
    // In a heap of 128 MB a JVM's reader that keeps what it read runs out of it; its own choice says nothing.
    programs: Array.map(readers, (b) => flatProgram(guard, b.name, withHeap(b.name, "128m")(spoil(commandOf(b))), settings, wanted(cells))),
    satOut: Array.map(without, (b) => ({ runner: b.name, cell: "flat/*", why: "no --stream-stdin" })),
    known: (runner, cell) => Option.fromUndefinedOr(knownFor(runner, cell)),
  } satisfies CostMode
})
