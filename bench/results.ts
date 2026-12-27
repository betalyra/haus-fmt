/**
 * The result files of bench/results/, read and written with their schema
 * (results.schema.haus; its types in TypeScript: results.types.ts). Used by
 * to-haus.ts, summary.ts and the website's build (website/src/lib/bench.ts),
 * which bundles this module: the schema's path is therefore an argument.
 */
import { Schema, Sources, type HausError, type Result, type Type, type TypeLambda, type TypeOf } from "@haus-fmt/haus"
import { existsSync, readdirSync, readFileSync } from "node:fs"
import { basename, join } from "node:path"
import type { Round$, Run$, Sizes$, Worst$ } from "./results.types.ts"

export type { Cell, Round, Row, Run, Sizes, SourceSize, SourceSpeed, Speed, Worst } from "./results.types.ts"

/** One kind of file: `F`'s type in the program, haus text on disk. */
export interface ResultsFile<A> {
  readonly read: (path: string) => A
  readonly parse: (text: string) => A
  /** The file's text; throws for a value the schema doesn't allow. */
  readonly text: (value: A) => string
}

export interface Results {
  readonly run: ResultsFile<TypeOf<Run$, {}>>
  readonly round: ResultsFile<TypeOf<Round$, {}>>
  readonly sizes: ResultsFile<TypeOf<Sizes$, {}>>
  readonly worst: ResultsFile<TypeOf<Worst$, {}>>
}

const orThrow = <A>(what: string, r: Result<A, HausError>): A => {
  if (r._tag === "Failure") throw new Error(`${what}: ${r.failure.message}`, { cause: r.failure })
  return r.success
}

/** The compiled schema of the results, from the path of results.schema.haus. */
export const compileResults = (schemaPath: string): Schema => {
  const entry = basename(schemaPath)
  const sources = orThrow(schemaPath, Sources.make(entry, { [entry]: readFileSync(schemaPath, "utf8") }))
  return orThrow(schemaPath, Schema.compile(sources))
}

/** Readers and writers of the result files, from the path of results.schema.haus. */
export const openResults = (schemaPath: string): Results => {
  const schema = compileResults(schemaPath)
  const file = <F extends TypeLambda>(name: string): ResultsFile<TypeOf<F, {}>> => {
    const type = schema.types[name] as Type<F>
    const parse = (what: string, text: string) => orThrow(what, Schema.decode(schema, type)(text)) as TypeOf<F, {}>
    return {
      read: (path) => parse(path, readFileSync(path, "utf8")),
      parse: (text) => parse(name, text),
      text: (value) => `${orThrow(name, Schema.stringify(schema, type, value as never))}\n`,
    }
  }
  return { run: file<Run$>("Run"), round: file<Round$>("Round"), sizes: file<Sizes$>("Sizes"), worst: file<Worst$>("Worst") }
}

/** The files of a run's rounds, in order: `<run>/round-1/speed.haus`, … */
export const roundFiles = (dir: string): readonly string[] =>
  readdirSync(dir)
    .filter((d) => /^round-\d+$/.test(d))
    .sort((a, b) => Number(a.slice(6)) - Number(b.slice(6)))
    .map((d) => join(dir, d, "speed.haus"))
    .filter((path) => existsSync(path))
