/** The run's folder: held by this run alone, with every finding written to `failures.txt` as soon as it is found. */
import { Console, Context, Effect, FileSystem, Layer, Number, Option, Path, type PlatformError, Predicate, Ref } from "effect"
import { type Finding, findingText } from "../core/finding.ts"
import { FolderInUse } from "./errors.ts"

/** Signal 0 only asks whether the process is there. EPERM: it is, and someone else's. */
const isAlive = (pid: number): Effect.Effect<boolean> =>
  Effect.try({ try: () => process.kill(pid, 0), catch: (e) => Predicate.hasProperty(e, "code") && e.code === "EPERM" }).pipe(Effect.match({ onFailure: (isOthers) => isOthers, onSuccess: () => true }))

/** Holds `dir` until the scope closes, with the same mark as the old fuzzer (../../../src/folder.ts), so neither gets in the other's way. */
const hold = Effect.fn("hold")(function* (dir: string) {
  const fs = yield* FileSystem.FileSystem
  const path = yield* Path.Path
  const mark = path.join(dir, ".running")
  const write = fs.writeFileString(mark, `${process.pid}`, { flag: "wx" })
  const takeOver = Effect.gen(function* () {
    const written = yield* fs.readFileString(mark)
    const other = Option.filter(Number.parse(written), (pid) => pid > 0)
    // No number: the other run may be writing it just now.
    const inUse = yield* Option.match(other, { onNone: () => Effect.succeed(true), onSome: isAlive })
    if (inUse) return yield* FolderInUse.make({ message: `${dir} is in use by another run; give this one its own with --out, or delete ${mark}` })
    // Left behind by a run that was killed.
    yield* fs.remove(mark)
    yield* write
  })
  yield* fs.makeDirectory(dir, { recursive: true })
  yield* Effect.acquireRelease(
    Effect.catchIf(write, (e) => e.reason._tag === "AlreadyExists", () => takeOver),
    () => Effect.ignore(fs.remove(mark)),
  )
})

interface FindingsShape {
  /** Where the runners' cases go. */
  readonly folder: string
  readonly note: (finding: Finding) => Effect.Effect<void, PlatformError.PlatformError>
  readonly count: Effect.Effect<number>
}

export class Findings extends Context.Service<Findings, FindingsShape>()("haus-fuzz-next/run/findings") {
  static readonly layer = (dir: string) =>
    Layer.effect(
      Findings,
      Effect.gen(function* () {
        const fs = yield* FileSystem.FileSystem
        const path = yield* Path.Path
        const file = path.join(dir, "failures.txt")
        yield* hold(dir)
        yield* fs.writeFileString(file, "")
        const count = yield* Ref.make(0)
        const note = Effect.fn("Findings.note")(function* (finding: Finding) {
          const text = findingText(finding)
          // Counted and shown first: a full disk must not hide it.
          yield* Ref.update(count, Number.increment)
          yield* Console.error(text)
          yield* fs.writeFileString(file, `${text}\n`, { flag: "a" })
        })
        return Findings.of({ folder: dir, note, count: Ref.get(count) })
      }),
    )
}
