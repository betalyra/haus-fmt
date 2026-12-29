/**
 * Lean on values built in code, in the lines of the bindings' programs (../../../README.md, "Values built in code"). Its
 * program has the constructors (spec/lean/Haus/Built.lean) for values that it reads from a text, so it is asked in up to
 * three ways, and this program puts its answers together:
 *
 *   node lean-built.ts HAUS-REF FILE
 *
 * FILE has a line for each case: `KIND DEPTH,NUMBER,EXPONENT,TEXT ENCODES HEX`, KIND being one of `--limits-batch`
 * (`write`, `parse` or `json-read`), or `-`. It prints `err CODE`; or `ok CANONICAL HASH COMPACT`, the first and the last
 * in hex, the last `-` when the value is over the default limits, which Lean's writer reads with; with `encodes` also what
 * a reader with the default limits says: `ok` or the code. For `-` it prints `-`.
 *
 * The hash is the platform's SHA-256 of Lean's canonical form.
 */
// The two modules by themselves: the whole package takes a second longer to load.
import * as NodeRuntime from "@effect/platform-node/NodeRuntime"
import * as NodeServices from "@effect/platform-node/NodeServices"
import { Array, Console, Crypto, Duration, Effect, FileSystem, Option, Path, Record, Schema, Stdio, String } from "effect"
import { Hex } from "effect/encoding"
import { run } from "../run/process.ts"
import { reported } from "../values/program.ts"

/** The call or a line isn't what it should be: exit 1, never an answer. */
class Unusable extends Schema.TaggedError<Unusable, { readonly brand: unique symbol }>()("Unusable", { message: Schema.String }) {}

interface Asked {
  readonly at: number
  readonly kind: string
  readonly limits: string
  readonly encodes: boolean
  readonly hex: string
}

const askedOf = (line: string, at: number): Option.Option<Asked> => {
  const [kind = "", limits = "", encodes, hex = ""] = String.split(line, " ")
  return line === "-" ? Option.none() : Option.some({ at, kind, limits: String.replaceAll(",", " ")(limits), encodes: encodes === "encodes", hex })
}

/** What Lean says of a case: the canonical form, or the code of the error. */
type Read = { readonly text: string } | { readonly code: string }
/** `err PLACE CODE REASON`: a place in the text, or a path, whose names may have blanks in them. */
const ERROR = /^err (?:\d+:\d+|\$(?:\.[^\s.[\]":]+|\[\d+\]|\["(?:[^"\\]|\\.)*"\])*(?::\d+:\d+)?) ([a-z][a-z0-9-]*) /
const read = (line: string): Effect.Effect<Read, Unusable> => {
  if (String.startsWith("ok ")(line)) return Effect.succeed({ text: String.slice(3)(line) })
  const [, code] = ERROR.exec(line) ?? []
  return code === undefined ? Effect.fail(Unusable.make({ message: `haus-ref said ${line}` })) : Effect.succeed({ code })
}

const Written = Schema.fromJsonString(Schema.Struct({ values: Schema.Tuple([Schema.String]) }))
const DEFAULTS = "256 1000 6144 16777216"
const encode = (text: string): Uint8Array => new TextEncoder().encode(text)
const hexOf = (text: string): string => Hex.encode(encode(text))

const program = Effect.scoped(Effect.gen(function* () {
  const stdio = yield* Stdio.Stdio
  const fs = yield* FileSystem.FileSystem
  const crypto = yield* Crypto.Crypto
  const { join } = yield* Path.Path
  const [ref, file] = yield* stdio.args
  if (ref === undefined || file === undefined) return yield* Unusable.make({ message: "usage: lean-built.ts HAUS-REF FILE" })
  const content = yield* fs.readFileString(file)
  const lines: ReadonlyArray<string> = Array.initNonEmpty(String.split(content, "\n"))
  const asked: ReadonlyArray<Asked> = Array.getSomes(Array.map(lines, askedOf))
  const dir = yield* fs.makeTempDirectoryScoped({ prefix: "haus-lean-built-" })

  // The fuzzer's own limits end this program and what it started.
  const lean = Effect.fn("lean")(function* (args: ReadonlyArray<string>, cases: number) {
    if (cases === 0) return Array.empty<string>()
    const output = yield* run({ program: ref, args }, { time: Duration.hours(1), outputBytes: 2 ** 28 })
    const got: ReadonlyArray<string> = Array.initNonEmpty(String.split(output, "\n"))
    return got.length === cases ? got : yield* Unusable.make({ message: `haus-ref ${args[0]}: ${got.length} lines for ${cases} cases` })
  })
  const batch = Effect.fn("batch")(function* (name: string, questions: ReadonlyArray<string>) {
    const path = join(dir, name)
    yield* fs.writeFileString(path, Array.join(Array.map(questions, (q) => `${q}\n`), ""))
    const got = yield* lean(["--limits-batch", path], questions.length)
    return yield* Effect.forEach(got, read, { concurrency: 1 })
  })

  const answers: ReadonlyArray<Read> = yield* batch("asked", Array.map(asked, ({ kind, limits, hex }) => `${limits} ${kind} ${hex}`))
  const pairs: ReadonlyArray<readonly [Asked, Read]> = Array.zip(asked, answers)
  const built = Array.flatMap(pairs, ([a, answer]) => ("text" in answer ? [{ ...a, text: answer.text }] : []))
  const again: ReadonlyArray<Read> = yield* batch("again", Array.map(built, ({ text }) => `${DEFAULTS} parse ${hexOf(text)}`))
  const both = Array.zipWith(built, again, (b, later) => ({ ...b, later: "code" in later ? later.code : "ok" }))

  // The writer keeps the order of the keys, so it gets the text of the case and not the canonical form.
  const small = Array.filter(both, (b) => b.later === "ok")
  const texts = join(dir, "texts")
  yield* fs.makeDirectory(texts)
  yield* Effect.forEach(small, ({ hex }, i) => Effect.flatMap(Effect.fromResult(Hex.decode(hex)), (bytes) => fs.writeFile(join(texts, `${String.padStart(5, "0")(`${i}`)}.haus`), bytes)), { concurrency: 64, discard: true })
  const layouts = yield* lean(["--write-batch", "compact", texts, `${small.length}`], small.length)
  const written = yield* Effect.forEach(layouts, (line) => Effect.map(Schema.decodeEffect(Written)(String.slice(3)(line)), ({ values: [compact] }) => compact), { concurrency: 1 })
  const compacts = Record.fromIterableWith(Array.zip(small, written), ([{ at }, compact]) => [`${at}`, hexOf(compact)])

  const oks: ReadonlyArray<readonly [string, string]> = yield* Effect.forEach(both, Effect.fn("ok")(function* ({ at, text, later, encodes }) {
    const digest = yield* crypto.digest("SHA-256", encode(text))
    return [`${at}`, `ok ${hexOf(text)} ${Hex.encode(digest)} ${compacts[`${at}`] ?? "-"}${encodes ? ` ${later}` : ""}`] as const
  }), { concurrency: 1 })
  const errors: ReadonlyArray<readonly [string, string]> = Array.flatMap(pairs, ([{ at }, answer]) => ("code" in answer ? [[`${at}`, `err ${answer.code}`] as const] : []))
  const byPlace = Record.fromEntries([...oks, ...errors])
  yield* Console.log(Array.join(Array.map(lines, (_, i) => byPlace[`${i}`] ?? "-"), "\n"))
}))

program.pipe(reported, Effect.provide(NodeServices.layer), NodeRuntime.runMain)
