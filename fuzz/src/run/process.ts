/**
 * One run of a program: its output, or why there is none. It has a time limit and an output limit. However the run
 * ends (limit, error, Ctrl-C), the program's whole process group is killed with SIGKILL, which can't be ignored.
 *
 * The only file that uses Effect's process module, which is marked unstable.
 */
import { Array, Duration, Effect, type PlatformError, Predicate, pipe, Stream, String } from "effect"
import { ChildProcess, type ChildProcessSpawner } from "effect/process"
import { Failure } from "../core/answer.ts"
import { CannotStart, RunFailed } from "./errors.ts"

/** What runs the programs. */
export type Spawner = ChildProcessSpawner.ChildProcessSpawner

/** Of a program and all it has started. */
export interface MemoryLimit {
  readonly megabytes: number
  /** What a process and its children hold now (./memory.ts). */
  readonly of: (pid: number) => Effect.Effect<number, CannotStart>
}

export interface Command {
  readonly program: string
  readonly args: ReadonlyArray<string>
}

const fail = (failure: Failure): RunFailed => RunFailed.make({ failure })

/** Effect keeps what the system said in the cause; for a signal, its name is there only. */
const causeText = (e: PlatformError.PlatformError): string => (Predicate.isError(e.cause) ? e.cause.message : e.message)

/** The start of what a program says on standard error, in one line; the rest is read and dropped. */
const firstWords = (stderr: Stream.Stream<Uint8Array, PlatformError.PlatformError>): Effect.Effect<string> =>
  stderr.pipe(
    Stream.decodeText(),
    Stream.runFold(() => "", (words, text) => (words.length < 2000 ? words + text : words)),
    Effect.map((words) => pipe(words, String.trim, String.split("\n"), Array.take(3), Array.join(" | "), String.takeLeft(300))),
    Effect.orElseSucceed(() => ""),
  )

const bytesOf = (stdout: Stream.Stream<Uint8Array, PlatformError.PlatformError>, limit: number): Effect.Effect<Uint8Array, RunFailed> =>
  stdout.pipe(
    Stream.mapError((e) => fail(Failure.make({ _tag: "Unreadable", why: causeText(e) }))),
    Stream.mapAccumEffect(() => 0, (before, chunk) => {
      const bytes = before + chunk.length
      return bytes > limit ? Effect.fail(fail(Failure.make({ _tag: "TooMuchOutput", bytes: limit }))) : Effect.succeed([bytes, [chunk]] as const)
    }),
    Stream.mkUint8Array,
  )

const text = (bytes: Uint8Array): Effect.Effect<string, RunFailed> =>
  Effect.try({ try: () => new TextDecoder("utf-8", { fatal: true, ignoreBOM: true }).decode(bytes), catch: () => fail(Failure.make({ _tag: "NotUtf8" })) })

/** Fails once the process holds too much; it never ends by itself. */
const watch = (pid: number, { megabytes, of }: MemoryLimit): Effect.Effect<never, CannotStart | RunFailed> =>
  of(pid).pipe(
    Effect.filterOrFail((held) => held <= megabytes, () => fail(Failure.make({ _tag: "TooMuchMemory", megabytes }))),
    Effect.andThen(Effect.sleep("25 millis")),
    Effect.forever,
  )

/** Runs `command` to its end and gives its standard output. Any exit but 0 is a failure, whatever it printed before. */
export const run = Effect.fn("run")(
  function* (command: Command, { outputBytes, memory }: { readonly time: Duration.Duration; readonly outputBytes: number; readonly memory?: MemoryLimit }) {
    const handle = yield* ChildProcess.make(command.program, command.args, { extendEnv: true, stdin: "ignore", killSignal: "SIGKILL" }).pipe(
      Effect.mapError((e) => CannotStart.make({ message: causeText(e) })),
    )
    const ends = Effect.all({
      bytes: bytesOf(handle.stdout, outputBytes),
      stderr: firstWords(handle.stderr),
      // It fails when a signal ended the program. That is told once standard error has been read.
      exit: Effect.result(handle.exitCode),
    }, { concurrency: "unbounded" })
    const { bytes, stderr, exit } = yield* memory === undefined ? ends : Effect.raceFirst(ends, watch(handle.pid, memory))
    const code = yield* Effect.fromResult(exit).pipe(Effect.mapError((e) => fail(Failure.make({ _tag: "Killed", how: causeText(e), stderr }))))
    return code === 0 ? yield* text(bytes) : yield* fail(Failure.make({ _tag: "Exited", code, stderr }))
  },
  // Closing the scope kills what is left of the process group, before the time limit reports.
  Effect.scoped,
  (effect, _, { time }) => Effect.timeoutOrElse(effect, { duration: time, orElse: () => Effect.fail(fail(Failure.make({ _tag: "Hung", seconds: Duration.toSeconds(time) }))) }),
)
