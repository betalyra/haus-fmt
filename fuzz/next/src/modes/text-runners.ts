/**
 * The runners that read haus text: `program [MODE] DIR N`, for the files 00000.haus, 00001.haus, … in DIR, with a line
 * for each (../../../README.md, "The line formats").
 */
import { Effect, Option } from "effect"
import { Hex } from "effect/encoding"
import { Answer, answerText, type HausError, said, Said } from "../core/answer.ts"
import type { ReadLine } from "../core/lines.ts"
import { limitsLine, textLine } from "../core/text-lines.ts"
import { stringsText, valuesText } from "../core/values.ts"
import { NODE, onlyJudge, runner, under } from "../programs.ts"
import type { Judge, Runners } from "../run/fuzz.ts"
import { type Batch, Input } from "../run/input.ts"
import type { Question } from "../run/runner.ts"

const FILES = Input.Files<Uint8Array>({ bytes: (text) => text })

const question = (mode: ReadonlyArray<string>, read: ReadLine): Question<Uint8Array> => ({
  input: FILES,
  args: (dir, cases) => [...mode, dir, `${cases.length}`],
  read,
})

/** Every binding's text runner, asked `q`. */
const bindings = (at: (path: string) => string, q: Question<Uint8Array>): Batch<ReturnType<typeof runner<Uint8Array>>> => {
  const typescript = at("fuzz/src/ts-runner.ts")
  const python = at("python/fuzz/runner.py")
  return [
    runner("rust", q, at("rust/target/release/examples/fuzz_runner")),
    runner("roc", q, at("fuzz/.build/roc-runner")),
    runner("typescript", q, NODE, [typescript], [typescript, at("fuzz/src/runners.ts"), at("typescript/packages/haus/dist/index.js")]),
    runner("python", q, at("python/.venv/bin/python"), [python], [python]),
    runner("go", q, at("fuzz/.build/go-runner")),
    runner("swift", q, at("fuzz/.build/swift-runner")),
    runner("jvm", q, at("fuzz/.build/jvm-runner/bin/jvm-runner"), [], [at("fuzz/.build/jvm-runner/lib")]),
    runner("zig", q, at("zig/zig-out/bin/zig-runner")),
    runner("ocaml", q, at("ocaml/_build/default/fuzz/runner.exe")),
    runner("blood", q, at("fuzz/.build/blood-runner")),
  ]
}

const LEAN = "spec/lean/.lake/build/bin/haus-ref"
const values = textLine("values", valuesText)
const canonical = textLine("canonical form", stringsText)

export const parserRunners = Effect.fn("parserRunners")(function* (root: string) {
  const at = yield* under(root)
  return { judge: onlyJudge(runner("lean", question(["--batch"], values), at(LEAN))), others: bindings(at, question([], values)) } satisfies Runners<Uint8Array>
})

export const canonicalRunners = Effect.fn("canonicalRunners")(function* (root: string) {
  const at = yield* under(root)
  return {
    judge: onlyJudge(runner("lean", question(["--canonical-batch"], canonical), at(LEAN))),
    others: bindings(at, question(["--canonical"], canonical)),
  } satisfies Runners<Uint8Array>
})

/** Lean's stream reader, with the default limits (spec §7): it says which error comes first, but not the values in our form. */
const leanStream: Question<Uint8Array> = {
  input: Input.Lines({ line: (text) => `256 1000 6144 16777216 stream ${Hex.encode(text)}` }),
  args: (file) => ["--limits-batch", file],
  read: limitsLine,
}

const isInvalidUtf8 = (e: HausError): boolean => e.code === "invalid-utf8"

/**
 * What a stream reader must give, from Lean's answers for the whole text and for the stream. They are the same but in one
 * case: a stream reader comes to the errors of the items before an invalid byte first (spec §6, "In order"). Any other
 * difference is Lean's own mistake.
 */
export const streamTruth = ([whole, streamed = Answer.NotAsked()]: Batch<Answer>): Answer => {
  const contradiction = Answer.Contradiction({ texts: [answerText(whole), answerText(streamed)] })
  return Option.match(Option.all([said(whole), said(streamed)]), {
    onNone: () => (Option.isNone(said(whole)) ? whole : streamed),
    onSome: ([w, s]) =>
      Said.$match(w, {
        Accepted: () => (Said.$is("Accepted")(s) ? whole : contradiction),
        Rejected: ({ error }) =>
          Said.$match(s, {
            Accepted: () => contradiction,
            Rejected: (r) => (Option.exists(error, isInvalidUtf8) || answerText(whole) === answerText(r) ? streamed : contradiction),
          }),
      }),
  })
}

export const streamRunners = Effect.fn("streamRunners")(function* (root: string) {
  const at = yield* under(root)
  const judge: Judge<Uint8Array> = { runners: [runner("lean", question(["--batch"], values), at(LEAN)), runner("lean-stream", leanStream, at(LEAN))], truth: streamTruth }
  return { judge, others: bindings(at, question(["--stream"], values)) } satisfies Runners<Uint8Array>
})
