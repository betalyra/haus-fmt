/**
 * The schema files whose types the cases of the value modes name. A runner knows most of them by name: they are in the
 * checkout that it was built from. It reads others when a case names one by its path, which not every runner can.
 */
import { Array, Duration, Effect, FileSystem, Option, Order, Path, Predicate, Record, Schema, String } from "effect"
import type { Env, Type } from "../../../src/schema-gen.ts"
import { failureText } from "../core/answer.ts"
import { NODE, under } from "../programs.ts"
import { Findings } from "../run/findings.ts"
import { run } from "../run/process.ts"

export interface Suite {
  /** What a case calls it: the file's name, or a path (`ownSuite`), both without `.schema.haus`. */
  readonly name: string
  readonly file: string
  readonly text: string
  /** Its types by name, as spec/lean/scripts/schema-types.ts resolves them; empty for a file with rules or streams, which that script doesn't take. */
  readonly env: Env
}

/** The schema files of a run, and the two files that tell the programs of them. */
export interface Suites {
  readonly all: ReadonlyArray<Suite>
  /** The types, for Lean. */
  readonly types: string
  /** The path of each file by the suite's name, for the programs of this folder. */
  readonly manifest: string
}

/** A schema file that only this run has. */
export interface OwnFile {
  readonly name: string
  readonly text: string
}

/** A definition of a stream, with its name. */
export const STREAM = /^type ([A-Z]\w*) = Stream /gm
export const streamsIn = (text: string): ReadonlyArray<string> => Array.map(Array.fromIterable(String.matchAll(STREAM)(text)), (found) => found[1] ?? "")

/** Known by its path alone. */
export const isByPath = (suite: string): boolean => String.includes("/")(suite)

/** 10,001 types take longer than a run has: the suites have it, and every binding runs it there (../../../README.md). */
const LEFT_OUT = "many-types"

const isType = (x: unknown): x is Type => Predicate.isObject(x)
const Resolved = Schema.fromJsonString(Schema.Struct({
  suites: Schema.Array(Schema.Struct({
    name: Schema.String,
    defs: Schema.optionalKey(Schema.Array(Schema.Tuple([Schema.String, Schema.declare(isType)]))),
    error: Schema.optionalKey(Schema.String),
  })),
}))

/** A schema file of the checkout, or of the lists, that can't be read: nothing was tested then. */
export class BadSchema extends Schema.TaggedError<BadSchema, { readonly brand: unique symbol }>()("BadSchema", { message: Schema.String }) {}

const EXTENSION = ".schema.haus"
const nameOf = String.replace(EXTENSION, "")
export const Manifest = Schema.fromJsonString(Schema.Record(Schema.String, Schema.String))

/** The schema files in `folders` of the checkout `root`, those in `untyped` without their types, and `own` ones, which are written to the run's folder. */
export const suitesOf = Effect.fn("suitesOf")(function* (root: string, folders: ReadonlyArray<string>, own: ReadonlyArray<OwnFile>, untyped: ReadonlyArray<string> = []) {
  const fs = yield* FileSystem.FileSystem
  const path = yield* Path.Path
  const { folder } = yield* Findings
  const at = yield* under(root)
  const mine = path.resolve(folder, "schemas")

  /** The files of one folder, with their types. */
  const read = Effect.fn("read")(function* (dir: string, name: (file: string) => string) {
    const names = yield* fs.readDirectory(dir)
    const files = Array.filter(Array.sort(names, Order.String), (n) => String.endsWith(EXTENSION)(n) && nameOf(n) !== LEFT_OUT)
    const output = yield* run({ program: NODE, args: [at("spec/lean/scripts/schema-types.ts"), dir] }, { time: Duration.minutes(2), outputBytes: 2 ** 28 }).pipe(
      Effect.mapError((e) => BadSchema.make({ message: `the types of ${dir} can't be worked out: ${e._tag === "RunFailed" ? failureText(e.failure) : e.message}` })),
    )
    const { suites } = yield* Schema.decodeEffect(Resolved)(output).pipe(Effect.mapError((e) => BadSchema.make({ message: `the types of ${dir}: ${e.message}` })))
    const types = Record.fromIterableWith(suites, (s) => [s.name, s])
    return yield* Effect.forEach(files, Effect.fn("file")(function* (n) {
      const file = path.join(dir, n)
      const text = yield* fs.readFileString(file)
      const { defs, error = "no types" } = types[nameOf(n)] ?? {}
      if (defs === undefined) return yield* BadSchema.make({ message: `${file} is rejected: ${error}` })
      return { name: name(nameOf(n)), file, text, env: new Map(defs) } satisfies Suite
    }), { concurrency: 1 })
  })

  const readUntyped = Effect.fn("readUntyped")(function* (dir: string) {
    const names = yield* fs.readDirectory(dir)
    return yield* Effect.forEach(Array.filter(Array.sort(names, Order.String), String.endsWith(EXTENSION)), (n) =>
      Effect.map(fs.readFileString(path.join(dir, n)), (text): Suite => ({ name: nameOf(n), file: path.join(dir, n), text, env: new Map() })), { concurrency: 1 })
  })

  yield* fs.makeDirectory(mine, { recursive: true })
  yield* Effect.forEach(own, (f) => fs.writeFileString(path.join(mine, `${f.name}${EXTENSION}`), f.text), { discard: true, concurrency: 1 })
  const known = yield* Effect.forEach(folders, (f) => read(at(f), (n) => n), { concurrency: 1 })
  const more = yield* Effect.forEach(untyped, (f) => readUntyped(at(f)), { concurrency: 1 })
  const extra = Array.isReadonlyArrayEmpty(own) ? [] : yield* read(mine, (n) => ownSuite(path, mine, n))
  // A run before this one in the same folder may have left others.
  const wanted = Record.fromIterableWith(own, (f) => [ownSuite(path, mine, f.name), true])
  const all = [...Array.flatten(known), ...Array.flatten(more), ...Array.filter(extra, (s) => Record.has(wanted, s.name))]

  const types = path.join(folder, "types.json")
  const manifest = path.join(folder, "suites.json")
  const typesJson = yield* Schema.encodeEffect(Resolved)({ suites: Array.map(all, (s) => ({ name: s.name, defs: Array.fromIterable(s.env) })) })
  const manifestJson = yield* Schema.encodeEffect(Manifest)(Record.fromIterableWith(all, (s) => [s.name, s.file]))
  yield* fs.writeFileString(types, typesJson)
  yield* fs.writeFileString(manifest, manifestJson)
  return { all, types, manifest } satisfies Suites
})

/**
 * The runners take a path from `test-suite/schema`, which some look for in the checkout they were built from and others
 * in the folder they are started in. From either, so many steps up end at the root of the file system.
 */
const UP = String.repeat(40)("../")
const ownSuite = (path: Path.Path, folder: string, name: string): string => `${UP}${String.slice(1)(path.join(folder, name))}`

/** How a case calls a file of the run's own. */
export const nameOfOwn = Effect.fn("nameOfOwn")(function* (name: string) {
  const path = yield* Path.Path
  const { folder } = yield* Findings
  return ownSuite(path, path.resolve(folder, "schemas"), name)
})

/** The types that a case can name: definitions without parameters. */
export const entriesOf = (suites: ReadonlyArray<Suite>): ReadonlyArray<{ readonly suite: string; readonly type: string }> =>
  Array.flatMap(suites, (s) => Array.map(Array.filter(Array.fromIterable(s.env.keys()), (type) => /^[A-Z][A-Za-z0-9_]*$/.test(type)), (type) => ({ suite: s.name, type })))

export const suiteNamed = (suites: ReadonlyArray<Suite>, name: string): Option.Option<Suite> => Array.findFirst(suites, (s) => s.name === name)
