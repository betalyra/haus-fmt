/**
 * A TypeScript checker of schema files as a program of its own, called as the other bindings' runners are. MODULE is the
 * built module to test, its absolute path: it has `compileSchemaFile`. FILE has a line of hex for each schema file.
 *
 *   node schema-typescript.ts MODULE FILE
 */
// The two modules by themselves: the whole package takes a second longer to load.
import * as NodeRuntime from "@effect/platform-node/NodeRuntime"
import * as NodeServices from "@effect/platform-node/NodeServices"
import { Array, Console, Effect, FileSystem, Option, Result, Schema, Stdio, String } from "effect"
import { Hex } from "effect/encoding"

type Haus = typeof import("../../../../typescript/packages/haus/dist/index.js")
type Checker = Pick<Haus, "compileSchemaFile">

/** The call or a line of the file isn't what it should be, or the package failed with an error that isn't haus's: exit 1, never an answer. */
class Unusable extends Schema.TaggedError<Unusable, { readonly brand: unique symbol }>()("Unusable", { message: Schema.String }) {}

/** The file isn't a schema: the line that says so is the answer. */
class Rejected extends Schema.TaggedError<Rejected, { readonly brand: unique symbol }>()("Rejected", { line: Schema.String }) {}

const decode = Option.liftThrowable((b: Uint8Array) => new TextDecoder("utf-8", { fatal: true, ignoreBOM: true }).decode(b))
const HasCode = Schema.Struct({ code: Schema.String })

const answer = ({ compileSchemaFile }: Checker) => (line: string): Effect.Effect<string, Unusable> =>
  Effect.gen(function* () {
    const bytes = yield* Effect.fromResult(Result.mapError(Hex.decode(line), (e) => Unusable.make({ message: e.message })))
    const text = decode(bytes)
    if (Option.isNone(text)) return "err invalid-utf8"
    return yield* Effect.try({
      try: () => {
        compileSchemaFile(text.value)
        return "ok"
      },
      catch: (e) => (Schema.is(HasCode)(e) ? Rejected.make({ line: `err ${e.code}` }) : Unusable.make({ message: `${e}` })),
    }).pipe(Effect.catchTag("Rejected", (e) => Effect.succeed(e.line)))
  })

const program = Effect.gen(function* () {
  const stdio = yield* Stdio.Stdio
  const fs = yield* FileSystem.FileSystem
  const [module, file] = yield* stdio.args
  if (module === undefined || file === undefined) return yield* Unusable.make({ message: "usage: schema-typescript.ts MODULE FILE" })
  const checker = yield* Effect.tryPromise({ try: (): Promise<Checker> => import(module), catch: (e) => Unusable.make({ message: `${e}` }) })
  const content = yield* fs.readFileString(file)
  const answers = yield* Effect.forEach(Array.initNonEmpty(String.split(content, "\n")), answer(checker), { concurrency: 1 })
  yield* Console.log(Array.join(answers, "\n"))
})

program.pipe(Effect.provide(NodeServices.layer), NodeRuntime.runMain)
