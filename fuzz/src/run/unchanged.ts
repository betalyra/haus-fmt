/** Watching the runners' files: a runner built again under a running fuzzer would be two programs with one name. */
import { Array, Effect, FileSystem, Option } from "effect"
import { Finding } from "../core/finding.ts"
import { MissingFiles } from "./errors.ts"
import { Findings } from "./findings.ts"

/** Size and time of change. */
const stamp = Effect.fn("stamp")(function* (file: string) {
  const fs = yield* FileSystem.FileSystem
  const info = yield* fs.stat(file)
  return `${info.size} ${Option.match(info.mtime, { onNone: () => "", onSome: (t) => t.toISOString() })}`
})

/** Fails, naming all of them, when files aren't there. `lookAgain` notes each that has changed since. */
export const watch = Effect.fn("watch")(function* (runners: ReadonlyArray<{ readonly name: string; readonly files: ReadonlyArray<string> }>) {
  const findings = yield* Findings
  const files = Array.flatMap(runners, (r) => Array.map(r.files, (file) => ({ runner: r.name, file })))
  const [before, missing] = yield* Effect.partition(files, (f) => stamp(f.file).pipe(Effect.mapBoth({ onFailure: () => f.file, onSuccess: (was) => ({ ...f, was }) })), { concurrency: 1 })
  if (Array.isArrayNonEmpty(missing)) return yield* MissingFiles.make({ files: missing })
  const lookAgain = Effect.forEach(before, Effect.fn("lookAgain")(function* ({ runner, file, was }) {
    const is = yield* stamp(file).pipe(Effect.orElseSucceed(() => "gone"))
    if (is !== was) yield* findings.note(Finding.Changed({ runner, file }))
  }), { discard: true, concurrency: 1 })
  return { lookAgain }
})
