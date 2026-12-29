/**
 * What the dearest inputs cost near the limits of the spec: the time for a step, the memory for a character
 * (../../../src/worst-cells.ts). There is no word yet on how much is too much, so its numbers are only shown. A runner
 * that gives no answer, or a wrong one, is bad.
 */
import { Array, Effect, FileSystem, Option, Path, Record } from "effect"
import { fmtMs, fmtSize, type Run, runWatched } from "../../../src/measure.ts"
import { DATA, faster, HEAD as COLUMNS, LOAD, measuring, problem, type Question, shown, TINY, worstCommands, worstFiles, type WorstSettings, worstSettingsOf } from "../../../src/worst-cells.ts"
import { under } from "../programs.ts"
import { type Command, filesOf, named, spoiling, wanted } from "./commands.ts"
import { type CostMode, NoBaseline, type Program } from "./cost.ts"
import { type Chosen, inputFolder } from "./growth.ts"
import { ofWorst } from "./judgement.ts"
import { answering, type Guard } from "./measuring.ts"

export const WORST_CELLS: ReadonlyArray<string> = [...Record.keys(DATA), ...Record.keys(LOAD)]

/** `problem` finds fault only with the lines that are there. */
const complete = ({ data }: Question, r: Run): Run => {
  const due = data === undefined ? 1 : 2
  return r.killed === undefined && r.status === 0 && r.lines !== due ? { ...r, stdout: `${r.lines} lines instead of ${due}` } : r
}

/** One rule runner on the cells; `dir` is where it finds its files. */
export const worstProgram = Effect.fn("worstProgram")(function* (guard: Guard, runner: string, [program, ...args]: Command, dir: string, s: WorstSettings, cells: ReadonlyArray<string>) {
  const fs = yield* FileSystem.FileSystem
  const { join } = yield* Path.Path
  const ask = Effect.fn("ask")(function* (question: Question) {
    yield* Effect.forEach(Record.toEntries(worstFiles(question)), ([name, text]) => fs.writeFileString(join(dir, name), text), { discard: true, concurrency: 1 })
    const r = yield* guard((signal) => faster(() => runWatched(program, [...args, dir, "1"], s.limitMs, s.rssMb, undefined, signal)))
    return complete(question, r)
  }, Effect.orDie)
  return {
    runner,
    cells,
    open: Effect.gen(function* () {
      const base = yield* ask(TINY)
      const bad = problem(base, s)
      if (bad !== undefined) return yield* NoBaseline.make({ message: bad })
      return (cell: string) => Effect.map(answering(measuring(runner, cell, base, s), ask), (row) => ({ judgement: ofWorst(row), columns: Array.drop(shown(row), 2) }))
    }),
  } satisfies Program
})

export const worst = Effect.fn("worst")(function* (guard: Guard, { root, runners, cells, quick, timeout }: Chosen) {
  const settings = worstSettingsOf(quick, undefined, ...Option.toArray(Option.map(timeout, (ms) => ms / 1000)))
  const at = yield* under(root)
  const dir = yield* inputFolder()
  const all = yield* named(Record.toEntries(worstCommands(at("."))), ([name]) => name, runners)
  const spoil = yield* spoiling(Array.map(all, ([, command]) => command))
  const chosen = Array.filter(WORST_CELLS, wanted(cells))
  const commands = Array.flatMap(all, ([name, command]) => (Array.isReadonlyArrayNonEmpty(command) ? [{ name, command: spoil(command) }] : []))
  return {
    name: "worst",
    about: `texts up to ${fmtSize(settings.most)}, or until a run takes ${fmtMs(settings.enough)}; limits ${fmtMs(settings.limitMs)} and ${settings.rssMb} MB; the numbers are only shown, bad is no answer or a wrong one`,
    head: Array.drop(COLUMNS, 2),
    runners: Array.map(all, ([name, command]) => ({ name, files: filesOf([command]) })),
    programs: yield* Effect.forEach(commands, ({ name, command }) => worstProgram(guard, name, command, dir, settings, chosen), { concurrency: 1 }),
    satOut: [],
    known: () => Option.none(),
  } satisfies CostMode
})
