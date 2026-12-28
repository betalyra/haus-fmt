/**
 * The TypeScript packages as programs of their own, called as the other bindings' runners are. The calls are the old
 * fuzzer's (../../../src/schema-runners.ts, json-runners.ts, all-errors.ts), from ROOT, the checkout whose packages are tested.
 *
 *   node typescript.ts ROOT PACKAGE KIND MANIFEST FILE
 *
 * PACKAGE: typescript, typescript-codec (its compiled codecs against its generic path) or effect. KIND: schema, a mode of
 * the JSON converters, or all-errors. MANIFEST: the path of each schema file by the name in the lines of FILE.
 */
// The two modules by themselves: the whole package takes a second longer to load.
import * as NodeRuntime from "@effect/platform-node/NodeRuntime"
import * as NodeServices from "@effect/platform-node/NodeServices"
import { Array, Console, Effect, FileSystem, Formatter, Match, Option, Order, Path, Record, Schema, Stdio, String } from "effect"
import { Hex } from "effect/encoding"
import type { JsonCase, Mode } from "../../../src/json-cases.ts"
import type { SchemaCase } from "../../../src/schema-cases.ts"
import { reported } from "./program.ts"
import { Manifest } from "./suites.ts"

/** The call or a line of FILE isn't what it should be: exit 1, never an answer. */
class Unusable extends Schema.TaggedError<Unusable, { readonly brand: unique symbol }>()("Unusable", { message: Schema.String }) {}

const load = <A>(file: string, module: (url: string) => Promise<A>): Effect.Effect<A, Unusable> => Effect.tryPromise({ try: () => module(file), catch: (e) => Unusable.make({ message: `${file}: ${e}` }) })

interface Line {
  readonly suite: string
  readonly type: string
  /** `all` or `first`, for all-errors. */
  readonly mode: string
  readonly bytes: Uint8Array
}

const lineOf = (text: string): Effect.Effect<Line, Unusable> => {
  const fields = String.split(text, " ")
  const [suite, type, mode] = fields.length > 2 ? fields : ["-", "-"]
  return Effect.fromResult(Hex.decode(Array.lastNonEmpty(fields))).pipe(
    Effect.mapBoth({ onFailure: (e) => Unusable.make({ message: `${text}: ${e.message}` }), onSuccess: (bytes) => ({ suite: suite ?? "-", type: type ?? "-", mode: mode ?? "", bytes }) }),
  )
}

/** What the old runners give. */
interface Outcome {
  readonly kind: string
  readonly text?: string
  readonly place?: string
  readonly code?: string
  readonly reason?: string
}
type Texts = ReadonlyMap<string, string>
/** The parts of the two old files that are used. Their own types would bring all that those files use under this package's lint rules. */
interface SchemaRunners {
  readonly typescriptRunner: (texts: Texts) => SchemaRunner
  readonly effectRunner: (texts: Texts) => Promise<SchemaRunner>
  readonly codecRunner: (texts: Texts, folders: ReadonlyArray<string>, out: string) => Promise<SchemaRunner>
}
interface SchemaRunner {
  readonly run: (file: string, cases: ReadonlyArray<SchemaCase>) => ReadonlyArray<Outcome>
}
interface JsonRunners {
  readonly typescriptRunner: (texts: Texts) => JsonRunner
  readonly effectRunner: (texts: Texts) => Promise<JsonRunner>
}
interface JsonRunner {
  readonly run: (mode: Mode, file: string, cases: ReadonlyArray<JsonCase>) => ReadonlyArray<Outcome>
}

/** An outcome as a line. A crash isn't a line of the protocol. */
const outcomeLine = (o: Outcome): string =>
  String.replaceAll(/[\r\n]+/g, " ")(o.kind === "ok" ? `ok ${o.text}` : o.kind === "err" ? `err ${o.place ?? "$"} ${o.code ?? "-"} ${o.reason}` : `crash ${o.reason}`)

const decode = Option.liftThrowable((bytes: Uint8Array) => new TextDecoder("utf-8", { fatal: true, ignoreBOM: true }).decode(bytes))
const textOf = (bytes: Uint8Array): string => Option.getOrElse(decode(bytes), () => "")

const program = Effect.gen(function* () {
  const stdio = yield* Stdio.Stdio
  const fs = yield* FileSystem.FileSystem
  const { join, dirname } = yield* Path.Path
  const [root, pack, kind, manifest, file] = yield* stdio.args
  if (root === undefined || pack === undefined || kind === undefined || manifest === undefined || file === undefined) return yield* Unusable.make({ message: "usage: the head of values/typescript.ts" })
  const content = yield* fs.readFileString(file)
  const lines = yield* Effect.forEach(Array.initNonEmpty(String.split(content, "\n")), lineOf, { concurrency: 1 })

  // Only the schema files of these cases.
  const manifestText = yield* fs.readFileString(manifest)
  const paths = yield* Schema.decodeEffect(Manifest)(manifestText)
  const suites = Array.sort(Array.dedupe(Array.flatMap(lines, (l) => (l.suite === "-" ? [] : [l.suite]))), Order.String)
  const named = yield* Effect.forEach(suites, Effect.fn("text")(function* (name) {
    const path = yield* Effect.fromOption(Record.get(paths, name), () => Unusable.make({ message: `no schema file ${name}` }))
    const text = yield* fs.readFileString(path)
    return [name, text] as const
  }), { concurrency: 1 })
  const texts = new Map(named)

  const schema = Effect.fn("schema")(function* () {
    const old = yield* load(join(root, "fuzz/src/schema-runners.ts"), (url): Promise<SchemaRunners> => import(url))
    const cases = Array.map(lines, ({ suite, type, bytes }) => ({ suite, type, text: textOf(bytes) }))
    if (pack === "typescript") return Array.map(old.typescriptRunner(texts).run("", cases), outcomeLine)
    if (pack === "effect") {
      const runner = yield* Effect.promise(() => old.effectRunner(texts))
      return Array.map(runner.run("", cases), outcomeLine)
    }
    // It builds a module of each schema file in a folder, by the files' names: a number for each, as a path can be a name here.
    const dir = join(dirname(file), "codecs")
    yield* fs.makeDirectory(dir, { recursive: true })
    const before = yield* fs.readDirectory(dir)
    yield* Effect.forEach(before, (name) => fs.remove(join(dir, name)), { discard: true, concurrency: 1 })
    const numbers = Record.fromIterableWith(Array.map(suites, (name, i) => [name, `s${i}`] as const), (pair) => pair)
    const numbered = new Map(Array.map(Array.fromIterable(texts), ([name, text]) => [numbers[name] ?? name, text] as const))
    yield* Effect.forEach(numbered, ([name, text]) => fs.writeFileString(join(dir, `${name}.schema.haus`), text), { discard: true, concurrency: 1 })
    const runner = yield* Effect.promise(() => old.codecRunner(numbered, [dir], dir))
    return Array.map(runner.run("", Array.map(cases, (c) => ({ ...c, suite: numbers[c.suite] ?? c.suite }))), outcomeLine)
  })

  const json = Effect.fn("json")(function* (mode: Mode) {
    const old = yield* load(join(root, "fuzz/src/json-runners.ts"), (url): Promise<JsonRunners> => import(url))
    const cases = Array.map(lines, ({ suite, type, bytes }): JsonCase => ({ mode, suite, type, text: "", bytes }))
    const runner = pack === "effect" ? yield* Effect.promise(() => old.effectRunner(texts)) : old.typescriptRunner(texts)
    return Array.map(runner.run(mode, "", cases), outcomeLine)
  })

  const allErrors = Effect.fn("allErrors")(function* () {
    const haus = yield* load(join(root, "typescript/packages/haus/dist/index.js"), (url): Promise<typeof import("../../../../typescript/packages/haus/dist/index.js")> => import(url))
    const { hostText, toIssue } = yield* load(join(import.meta.dirname, "../../../src/all-errors-cases.ts"), (url): Promise<typeof import("../../../src/all-errors-cases.ts")> => import(url))
    const files = new Map(Array.map(Array.fromIterable(texts), ([name, text]) => [name, haus.parseSchemaFile(text)] as const))
    return yield* Effect.forEach(lines, ({ suite, type, mode, bytes }) =>
      Effect.map(Effect.fromOption(Option.fromUndefinedOr(files.get(suite)), () => Unusable.make({ message: `no schema file ${suite}` })), (schemaFile) =>
        `ok ${Formatter.formatJson(Array.map(haus.checkText(schemaFile, type, hostText(bytes), { first: mode === "first" }).issues, toIssue))}`), { concurrency: 1 })
  })

  const answers = yield* Match.value(kind).pipe(
    Match.when("schema", schema),
    Match.whenOr("write", "read", "haus-json-write", "haus-json-read", "import", json),
    Match.when("all-errors", allErrors),
    Match.orElse(() => Effect.fail(Unusable.make({ message: `unknown kind ${kind}` }))),
  )
  yield* Console.log(Array.join(answers, "\n"))
})

program.pipe(reported, Effect.provide(NodeServices.layer), NodeRuntime.runMain)
