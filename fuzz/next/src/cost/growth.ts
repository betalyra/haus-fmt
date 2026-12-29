/** Growing inputs, whose time and memory have to grow as they do: the timing families, and the scaling matrix. */
import { Array, Effect, FileSystem, Option, Path, Record, Ref } from "effect"
import { document, FAMILIES, isRun, series, settingsOf, sizesOf } from "../../../src/families.ts"
import { knownFor, type Place, prepare, selected, seriesOf, settingsFor, tiny, wayOf, withinMost } from "../../../src/matrix-tools.ts"
import { type Case, ending, fastest, fmtMs, judging, type Result, RESULT_HEAD, resultColumns, type Run, type Series, type Settings, Target } from "../../../src/measure.ts"
import { cellId } from "../../../src/scaling.ts"
import { type Binding, MODES } from "../../../src/timing-runners.ts"
import { under } from "../programs.ts"
import { Findings } from "../run/findings.ts"
import { calledBy, type Command, commandOf, filesOf, type Spoil, spoiling, textBindings, wanted, withHeap } from "./commands.ts"
import { type CostMode, type Judged, NoBaseline, type Program } from "./cost.ts"
import { ofGrowth } from "./judgement.ts"
import { answering, type Guard } from "./measuring.ts"

/** A cell's inputs, and what else is asked of its result. */
export interface GrowthCell {
  readonly id: string
  readonly series: Series
  readonly and?: (r: Result) => Result
}

const judged = (r: Result, failed: ReadonlyArray<Run>): Judged => ({
  judgement: ofGrowth(r, failed),
  columns: [...resultColumns(r), Array.join(r.notes, "; ")],
  stopped: r.stopped === true,
})
const HEAD = [...RESULT_HEAD, "notes"]

/** One program on series of growing inputs. Its baseline is what `start` takes, a tiny input. */
export const growthProgram = (guard: Guard, runner: string, program: string, settings: Settings, start: Case, cells: ReadonlyArray<GrowthCell>): Program => ({
  runner,
  cells: Array.map(cells, (c) => c.id),
  open: Effect.gen(function* () {
    const target = new Target(program, settings)
    const timed = <A>(measure: () => Promise<A>) => guard((signal) => {
      target.signal = signal
      return measure()
    })
    const bad = yield* timed(() => target.measureBaseline(start))
    if (bad !== undefined) return yield* NoBaseline.make({ message: bad.killed === undefined ? ending(bad) : `killed for its ${bad.killed === "time" ? "time" : "memory"}` })
    const byId = Record.fromIterableWith(cells, (c) => [c.id, c])
    return Effect.fn("measure")(function* (id: string) {
      const cell = byId[id]
      if (cell === undefined) return yield* Effect.die(`no cell ${id}`)
      const failed = yield* Ref.make<ReadonlyArray<Run>>([])
      const result = yield* answering(judging(target, cell.series), (ask) =>
        Effect.tap(timed(() => fastest(target, cell.series, ask)), (m) => ("failed" in m ? Ref.update(failed, Array.append(m.failed)) : Effect.void)))
      const runs = yield* Ref.get(failed)
      return judged(cell.and?.(result) ?? result, runs)
    })
  }),
})

const limits = (s: Settings): string =>
  `limits ${fmtMs(s.timeoutMs)} and ${s.rssMb} MB for each call; bad: two ratios in a row above ${s.threshold.toFixed(1)}, judged from ${s.floorMs} ms and ${s.memFloorMb} MB on`

/** For the inputs: a folder of its own in the run's, gone at the end. */
export const inputFolder = Effect.fn("inputFolder")(function* () {
  const fs = yield* FileSystem.FileSystem
  const path = yield* Path.Path
  const { folder } = yield* Findings
  return yield* fs.makeTempDirectoryScoped({ directory: path.resolve(folder), prefix: "inputs-" })
})

export interface Chosen {
  readonly root: string
  readonly runners: ReadonlyArray<string>
  /** Only the cells whose name starts so. */
  readonly cells: ReadonlyArray<string>
  readonly quick: boolean
  /** The time limit of each call in ms, in place of the mode's. */
  readonly timeout: Option.Option<number>
}

/** Hostile documents through the parser, the canonical form and the stream reader. A cell is `mode/family`. */
export const timing = Effect.fn("timing")(function* (guard: Guard, { root, runners, cells, quick, timeout }: Chosen) {
  const usual = settingsOf(false, quick)
  const settings: Settings = { ...usual, timeoutMs: Option.getOrElse(timeout, () => usual.timeoutMs) }
  const dir = yield* inputFolder()
  const plain = yield* textBindings(root, runners)
  const spoil = yield* spoiling(Array.map(plain, commandOf))
  const isWanted = wanted(cells)
  const programs = Array.flatMap(plain, (b) => {
    const binding = calledBy(b, spoil(commandOf(b)))
    return Array.flatMap(MODES, (mode): ReadonlyArray<Program> => {
      if (binding.modes[mode] === undefined) return []
      const families = Array.filter(FAMILIES, (f) => isWanted(`${mode}/${f.name}`) && isRun(mode, f, quick, false))
      return [growthProgram(guard, b.name, binding.program, settings, document(binding, mode, "0", dir), Array.map(families, (f) => ({ id: `${mode}/${f.name}`, series: series(binding, mode, f, settings, sizesOf(quick), dir) })))]
    })
  })
  return {
    name: "timing",
    about: limits(settings),
    head: HEAD,
    runners: Array.map(plain, (b) => ({ name: b.name, files: filesOf([commandOf(b)]) })),
    programs,
    satOut: Array.flatMap(plain, (b) => Array.map(Array.filter(MODES, (m) => b.modes[m] === undefined), (m) => ({ runner: b.name, cell: `${m}/*`, why: "the runner has no such mode" }))),
    known: () => Option.none(),
  } satisfies CostMode
})

/** The runners find a schema file by a path from their checkout, wherever it is: so many steps up end at the root of the file system, and the whole path follows (../values/suites.ts). */
const FAR_DOWN = `/${Array.join(Array.makeBy(40, () => "no-such-folder"), "/")}`

/** The programs of one binding: a cell belongs to the one that has its baseline. */
const matrixPrograms = (guard: Guard, at: Place, b: Binding, only: ReadonlyArray<string>, spoil: Spoil, quick: boolean, usual: Settings, root: string) => {
  const ways = Array.map(selected(Array.isReadonlyArrayEmpty(only) ? undefined : only), (cell) => ({ cell, id: cellId(cell), way: wayOf(cell, b, root) }))
  const settings = settingsFor(b.name, usual)
  const change = (command: ReadonlyArray<string>): Command => (Array.isReadonlyArrayNonEmpty(command) ? withHeap(b.name, "2g")(spoil(command)) : [b.program])
  const run = Array.flatMap(ways, ({ cell, id, way }) => ("none" in way ? [] : [{ cell, id, way: { ...way, command: change(way.command) } }]))
  return {
    satOut: Array.flatMap(ways, ({ id, way }) => ("none" in way ? [{ runner: b.name, cell: id, why: way.none }] : [])),
    commands: Array.flatMap(ways, ({ way }) => ("none" in way ? [] : [way.command])),
    programs: Array.map(Record.values(Array.groupBy(run, (r) => r.way.key)), (group): Program => {
      const { tool, command } = group[0].way
      return growthProgram(guard, b.name, command[0], settings, prepare(at, command, tool, tiny(tool)), Array.map(group, ({ cell, id }) => ({ id, series: seriesOf(at, cell, command, tool, quick), and: (r) => withinMost(cell, quick, r) })))
    }),
  }
}

/** Hostile schemas and rules, generated as construct × shape × operation. */
export const scaling = Effect.fn("scaling")(function* (guard: Guard, { root, runners, cells, quick, timeout }: Chosen) {
  const usual = settingsOf(true, quick)
  const settings: Settings = { ...usual, timeoutMs: Option.getOrElse(timeout, () => usual.timeoutMs) }
  const at = yield* under(root)
  const dir = yield* inputFolder()
  const inputs: Place = { root: FAR_DOWN, dir, made: 0 }
  const bindings = yield* textBindings(root, runners)
  const parts = (spoil: Spoil) => Array.map(bindings, (b) => ({ name: b.name, ...matrixPrograms(guard, inputs, b, cells, spoil, quick, settings, at(".")) }))
  const spoil = yield* spoiling(Array.flatMap(parts((c) => c), (p) => p.commands))
  const all = parts(spoil)
  return {
    name: "scaling",
    about: limits(settings),
    head: HEAD,
    runners: Array.map(all, (p) => ({ name: p.name, files: filesOf(p.commands) })),
    programs: Array.flatMap(all, (p) => p.programs),
    satOut: Array.flatMap(all, (p) => p.satOut),
    known: (runner, cell) => Option.fromUndefinedOr(knownFor(runner, cell)),
  } satisfies CostMode
})
