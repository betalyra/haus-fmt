/** How much memory a program holds, as the old fuzzer reads it (../../../src/memory.ts): for the limit of a run on hostile cases. */
import { Effect } from "effect"
import { memoryReader } from "../../../src/memory.ts"
import { CannotStart } from "./errors.ts"
import type { MemoryLimit } from "./process.ts"

/** Without a reader nothing would stop a program that takes too much, so the run stops instead. */
const unreadable = CannotStart.make({ message: "the memory of a program can't be read here, and hostile cases need a limit on it" })

/** A reader that lasts as long as the scope, and what it says of a program, in megabytes. */
export const memoryReading = Effect.fn("memoryReading")(function* () {
  const reader = yield* Effect.acquireRelease(
    Effect.promise(memoryReader).pipe(Effect.filterOrFail((r) => r !== undefined, () => unreadable)),
    (r) => Effect.sync(r.close),
  )
  const of = (pid: number) =>
    Effect.promise(() => reader.read(pid)).pipe(
      Effect.timeoutOrElse({ duration: "10 seconds", orElse: () => Effect.fail(unreadable) }),
      // Below 0: the reader has ended. 0: the program has.
      Effect.filterOrFail(({ now }) => now >= 0, () => unreadable),
      Effect.map(({ now }) => now / 1024),
    )
  return { reader, of }
})

/** A limit of so many megabytes; the reader lasts as long as the scope. */
export const memoryLimit = Effect.fn("memoryLimit")(function* (megabytes: number) {
  const { of } = yield* memoryReading()
  return { megabytes, of } satisfies MemoryLimit
})
