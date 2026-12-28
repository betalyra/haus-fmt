/**
 * The TypeScript checker as a program of its own, as the other bindings are. DIST is the built haus package to test,
 * its absolute path.
 *
 *   node time-typescript.ts DIST FILE
 */
// The two modules by themselves: the whole package takes a second longer to load.
import * as NodeRuntime from "@effect/platform-node/NodeRuntime"
import * as NodeServices from "@effect/platform-node/NodeServices"
import { Array, Console, Effect, FileSystem, Option, Result, Schema, Stdio, String } from "effect"
import { Hex } from "effect/encoding"

type Haus = typeof import("../../../../typescript/packages/haus/dist/index.js")

/** The call or a line of the file isn't what it should be: exit 1, never an answer. */
class Unusable extends Schema.TaggedError<Unusable, { readonly brand: unique symbol }>()("Unusable", { message: Schema.String }) {}

const answer = (haus: Haus) => (line: string): Effect.Effect<string, Unusable> =>
  Effect.gen(function* () {
    const [name, hex] = String.split(line, " ")
    const type = yield* Effect.fromOption(Array.findFirst(haus.STD_TIME_TYPES, (t) => t === name), () => Unusable.make({ message: `unknown type in ${line}` }))
    const text = yield* Effect.fromResult(Result.mapError(Hex.decodeString(hex ?? ""), (e) => Unusable.make({ message: e.message })))
    return Option.match(Option.fromUndefinedOr(haus.checkStdTime(type, text)), { onNone: () => "ok", onSome: () => "no" })
  })

const program = Effect.gen(function* () {
  const stdio = yield* Stdio.Stdio
  const fs = yield* FileSystem.FileSystem
  const [dist, file] = yield* stdio.args
  if (dist === undefined || file === undefined) return yield* Unusable.make({ message: "usage: time-typescript.ts DIST FILE" })
  const haus = yield* Effect.tryPromise({ try: (): Promise<Haus> => import(dist), catch: (e) => Unusable.make({ message: `${e}` }) })
  const content = yield* fs.readFileString(file)
  const answers = yield* Effect.forEach(Array.initNonEmpty(String.split(content, "\n")), answer(haus), { concurrency: 1 })
  yield* Console.log(Array.join(answers, "\n"))
})

program.pipe(Effect.provide(NodeServices.layer), NodeRuntime.runMain)
