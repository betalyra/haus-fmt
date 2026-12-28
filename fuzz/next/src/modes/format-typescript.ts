/**
 * The TypeScript formatter and value writer as a program of its own, called as the other bindings' runners are. DIST is
 * the built haus package to test, its absolute path.
 *
 *   node format-typescript.ts DIST --format|--write STYLE --indent N --width N [--stream] DIR N
 */
// The two modules by themselves: the whole package takes a second longer to load.
import * as NodeRuntime from "@effect/platform-node/NodeRuntime"
import * as NodeServices from "@effect/platform-node/NodeServices"
import { Array, Console, Effect, FileSystem, Formatter, Match, Option, Path, Schema, Stdio, String } from "effect"

type Haus = typeof import("../../../../typescript/packages/haus/dist/index.js")

/** The call isn't what it should be, or the package failed with an error that isn't haus's: exit 1, never an answer. */
class Unusable extends Schema.TaggedError<Unusable, { readonly brand: unique symbol }>()("Unusable", { message: Schema.String }) {}

/** The text isn't haus: the line that says so is the answer. */
class Rejected extends Schema.TaggedError<Rejected, { readonly brand: unique symbol }>()("Rejected", { line: Schema.String }) {}

const Style = Schema.Literals(["pretty", "compact", "minimised"])
const Call = Schema.Struct({ mode: Schema.Literals(["--format", "--write"]), style: Style, indent: Schema.FiniteFromString, width: Schema.FiniteFromString, cases: Schema.FiniteFromString })
type Call = typeof Call.Type & { readonly stream: boolean }

/** The line for one text; an error of haus is one too. */
const line = (haus: Haus, { mode, style, indent, width, stream }: Call) => (bytes: Uint8Array): Effect.Effect<string, Unusable> => {
  const options = { style, indent, width }
  const result = (text: string): unknown =>
    Match.value(mode).pipe(
      Match.when("--format", () => {
        const { values, comments } = haus.parseDocument(text)
        return haus.format(values, { ...options, stream, source: text, comments })
      }),
      Match.when("--write", () => {
        const values = haus.parseAll(text)
        return { values: Array.map(values, (v) => haus.stringify(v, options)), file: haus.format(values, { ...options, stream }) }
      }),
      Match.exhaustive,
    )
  const decode = Option.liftThrowable((b: Uint8Array) => new TextDecoder("utf-8", { fatal: true, ignoreBOM: true }).decode(b))
  return Option.match(decode(bytes), {
    onNone: () => Effect.succeed("err 0 0 invalid-utf8 invalid UTF-8"),
    onSome: (text) =>
      Effect.try({
        try: () => `ok ${Formatter.formatJson(result(text))}`,
        catch: (e) =>
          e instanceof haus.HausSyntaxError
            ? Rejected.make({ line: `err ${e.line} ${e.column} ${e.code} ${String.replaceAll("\n", " ")(e.reason)}` })
            : Unusable.make({ message: `${e}` }),
      }).pipe(Effect.catchTag("Rejected", (e) => Effect.succeed(e.line))),
  })
}

const program = Effect.gen(function* () {
  const stdio = yield* Stdio.Stdio
  const fs = yield* FileSystem.FileSystem
  const { join } = yield* Path.Path
  const [dist, mode, style, , indent, , width, ...rest] = yield* stdio.args
  const [cases, dir, flag] = Array.reverse(rest)
  if (dist === undefined || dir === undefined) return yield* Unusable.make({ message: "usage: the head of format-typescript.ts" })
  const call = yield* Schema.decodeUnknownEffect(Call)({ mode, style, indent, width, cases })
  const haus = yield* Effect.tryPromise({ try: (): Promise<Haus> => import(dist), catch: (e) => Unusable.make({ message: `${e}` }) })
  const answers = yield* Effect.forEach(Array.makeBy(call.cases, (i) => `${String.padStart(5, "0")(`${i}`)}.haus`), (file) =>
    Effect.flatMap(fs.readFile(join(dir, file)), line(haus, { ...call, stream: flag === "--stream" })), { concurrency: 1 })
  yield* Console.log(Array.join(answers, "\n"))
})

program.pipe(Effect.provide(NodeServices.layer), NodeRuntime.runMain)
