/**
 * Lean's own reading of a schema file, with a line for each case: `haus-rulelang` decodes whole values (`=TYPE HEX`,
 * test-suite/rules/formats.md, Appendix A) with the types and rules that it read from the file's text itself. It takes the cases by
 * schema file and prints them so; this program puts them in and out of that order.
 *
 *   node lean-whole.ts HAUS-RULELANG RULES MANIFEST FILE
 *
 * RULES is the folder with std/time and std/uuid as schema files (test-suite/rules/schemas): this Lean program has no
 * imports, so an import of the two is replaced by their definitions. An error in them is `rule-rejected` then, also
 * where a decoder says `invalid-time`.
 *
 * FILE has lines `SUITE TYPE HEX` (more fields between are left out). It prints `ok`, or `err PLACE CODE`, with `?` for a
 * place that Lean doesn't print.
 */
// The two modules by themselves: the whole package takes a second longer to load.
import * as NodeRuntime from "@effect/platform-node/NodeRuntime"
import * as NodeServices from "@effect/platform-node/NodeServices"
import { Array, Console, Duration, Effect, FileSystem, flow, Option, Path, pipe, Record, Schema, Stdio, String } from "effect"
import { run } from "../run/process.ts"
import { reported } from "./program.ts"
import { Manifest, STREAM, streamsIn } from "./suites.ts"

/** The call or a line isn't what it should be: exit 1, never an answer. */
class Unusable extends Schema.TaggedError<Unusable, { readonly brand: unique symbol }>()("Unusable", { message: Schema.String }) {}

interface Line {
  readonly at: number
  readonly suite: string
  readonly type: string
  readonly hex: string
}

const lineOf = (text: string, at: number): Line => {
  const [suite = "", type = "", ...rest] = String.split(text, " ")
  return { at, suite, type, hex: Option.getOrElse(Array.last(rest), () => "") }
}

/** The message of a type that isn't there, which would look like a rule's. */
const NO_TYPE = "6e6f7420612074797065206f662074686573652072756c6573"

const answerOf = (line: string): Effect.Effect<string, Unusable> => {
  const [, , verdict, a = "", b = ""] = String.split(line, " ")
  if (verdict === "ok") return Effect.succeed("ok")
  if (verdict === "no" && a !== NO_TYPE) return Effect.succeed("err $ rule-rejected")
  if (verdict === "at" && b !== "") return Effect.succeed(`err ${a} rule-rejected`)
  return verdict === "err" && a !== "" ? Effect.succeed(`err ? ${a}`) : Effect.fail(Unusable.make({ message: `haus-rulelang said ${line}` }))
}

const number = (i: number): string => String.padStart(5, "0")(`${i}`)

/**
 * Lean decodes only single values here, so a stream's items are given as an array: they have the same places (`$[2].x`).
 * The line break ends a comment.
 */
const withoutStreams = String.replaceAll(STREAM, "type $1 = Array ")
const question = (streams: ReadonlyArray<string>) => ({ type, hex }: Line): string => `=${type} ${Array.contains(streams, type) ? `5b${hex}0a5d` : hex}\n`

const instead = (of: RegExp, definitions: string) => (text: string): string => Array.join(String.split(text, of), definitions)

const program = Effect.scoped(Effect.gen(function* () {
  const stdio = yield* Stdio.Stdio
  const fs = yield* FileSystem.FileSystem
  const { join } = yield* Path.Path
  const [rulelang, rules, manifest, file] = yield* stdio.args
  if (rulelang === undefined || rules === undefined || manifest === undefined || file === undefined) return yield* Unusable.make({ message: "usage: lean-whole.ts HAUS-RULELANG RULES MANIFEST FILE" })
  const [content, manifestText] = yield* Effect.all([fs.readFileString(file), fs.readFileString(manifest)], { concurrency: 1 })
  const paths = yield* Schema.decodeEffect(Manifest)(manifestText)
  const groups = pipe(Array.initNonEmpty(String.split(content, "\n")), Array.map(lineOf), Array.groupBy((l) => l.suite), Record.toEntries)
  const [time, uuid] = yield* Effect.all([fs.readFileString(join(rules, "std-time.schema.haus")), fs.readFileString(join(rules, "std-uuid.schema.haus"))], { concurrency: 1 })
  const withoutImports = flow(instead(/^import std\/time \([^)]*\)$/m, time), instead(/^import std\/uuid \([^)]*\)$/m, uuid))
  const dir = yield* fs.makeTempDirectoryScoped({ prefix: "haus-lean-whole-" })
  yield* Effect.forEach(groups, Effect.fn("group")(function* ([suite, lines], k) {
    const path = yield* Effect.fromOption(Record.get(paths, suite), () => Unusable.make({ message: `no schema file ${suite}` }))
    const text = yield* fs.readFileString(path)
    yield* fs.writeFileString(join(dir, `${number(k)}.rules`), withoutStreams(withoutImports(text)))
    yield* fs.writeFileString(join(dir, `${number(k)}.cases`), Array.join(Array.map(lines, question(streamsIn(text))), ""))
  }), { discard: true, concurrency: 16 })
  // The fuzzer's own limits end this program and what it started.
  const output = yield* run({ program: rulelang, args: [dir, `${groups.length}`] }, { time: Duration.hours(1), outputBytes: 2 ** 28 })
  const lines = Array.initNonEmpty(String.split(output, "\n"))
  const isLoad = (l: string): boolean => /^\d+ load /.test(l)
  const verdicts = Array.filter(lines, (l) => !isLoad(l))
  const refused = Array.filter(lines, (l) => isLoad(l) && !String.endsWith(" ok")(l))
  const cases = Array.flatMap(groups, ([, some]) => some)
  if (!Array.isReadonlyArrayEmpty(refused) || verdicts.length !== cases.length) {
    return yield* Unusable.make({ message: `haus-rulelang gave ${verdicts.length} verdicts for ${cases.length} cases; ${Array.join(refused, "; ")}` })
  }
  const answers = yield* Effect.forEach(verdicts, answerOf, { concurrency: 1 })
  const byPlace = Record.fromIterableWith(Array.zip(cases, answers), ([c, answer]) => [`${c.at}`, answer])
  yield* Console.log(Array.join(Array.makeBy(cases.length, (i) => byPlace[`${i}`] ?? "lost"), "\n"))
}))

program.pipe(reported, Effect.provide(NodeServices.layer), NodeRuntime.runMain)
