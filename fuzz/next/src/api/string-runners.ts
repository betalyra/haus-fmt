/** The programs that take a text as their language's string: `program --strings FILE`, a line `KIND HEX` for each case, in units of UTF-16 (../../../README.md, "String APIs"). The other bindings' strings are UTF-8 or bytes. */
import { Array, Effect, Formatter, Option, pipe, Schema, String } from "effect"
import { Hex } from "effect/encoding"
import { STEP_BUDGET } from "../../../src/step-budget.ts"
import { Answer, said, Said } from "../core/answer.ts"
import type { ReadLine } from "../core/lines.ts"
import { limitsLine, textLine } from "../core/text-lines.ts"
import { NODE, runner, under } from "../programs.ts"
import type { Judge, Runners } from "../run/fuzz.ts"
import { Input } from "../run/input.ts"
import type { Asks, Question } from "../run/runner.ts"
import { textOfHex } from "./built-lines.ts"
import { leanLine, type StringCase, stringLine, tagOutcome, wanted } from "./strings.ts"

type Kind = StringCase["kind"]
const accepted = (part: string) => (text: string): Answer => Answer.Accepted({ result: { [part]: text } })

const rejected = (line: string): Option.Option<Answer> => {
  const [, at = "0", column = "0", code] = /^err (?:(\d+) (\d+) )?([a-z][a-z0-9-]*)$/.exec(line) ?? []
  return code === undefined || code === STEP_BUDGET ? Option.none() : Option.some(Answer.Rejected({ error: Option.some({ code, line: Number(at), column: Number(column) }) }))
}

const VALUES = "canonical forms"
/** Each writer's outcome, `ok` or a code; or the constructor's, `!CODE`. */
const OUTCOME = /^(?:![a-z][a-z0-9-]*|[a-z][a-z0-9-]*\/[a-z][a-z0-9-]*\/[a-z][a-z0-9-]*)$/

/** What follows `ok ` for each kind; for a schema file nothing does. No value has an empty text, but a file with none has. */
const readers: { readonly [K in Kind]: (rest: string) => Option.Option<Answer> } = {
  P: (rest) => Option.map(rest === "-" ? Option.some(Array.empty<string>()) : rest === "" ? Option.none() : Option.all(Array.map(String.split(rest, ","), textOfHex)), (texts) => accepted(VALUES)(Array.join(texts, ","))),
  F: (rest) => Option.map(textOfHex(rest), accepted("text")),
  S: () => Option.none(),
  J: (rest) => Option.map(textOfHex(rest), accepted(VALUES)),
  W: (rest) => {
    const [string = "", key = "", tag = "", ...more] = String.split(rest, " ")
    return more.length === 0 && Array.every([string, key, tag], (o) => OUTCOME.test(o)) ? Option.some(Answer.Accepted({ result: { "as a string": string, "as a key": key, "as a tag": tag } })) : Option.none()
  },
}
export const stringAnswer = (kind: Kind): ReadLine => (line) => (line === "ok" ? Option.liftPredicate(Answer.Accepted({ result: {} }), () => kind === "S") : String.startsWith("ok ")(line) ? readers[kind](String.slice(3)(line)) : rejected(line))

const LINES = Input.Lines<StringCase>({ line: stringLine })
const strings = (args: ReadonlyArray<string>, kinds: ReadonlyArray<Kind> = ["P", "F", "S", "J", "W"]): Asks<StringCase> => ({
  input: LINES,
  question: ({ kind }) => Option.liftPredicate({ args: (file: string) => [...args, file], read: stringAnswer(kind) } satisfies Question, () => Array.contains(kinds, kind)),
})

// ── Lean ─────────────────────────────────────────────────────

/** Half a character is nothing that Lean could be given: its answer to the line in the case's place isn't used. */
const orNothing = (c: StringCase, answer: Answer): Answer => (Option.isSome(wanted(c)) ? Answer.SitsOut() : answer)

const values: ReadLine = (line) => (String.startsWith("ok ")(line) || line === "ok" ? Option.some(accepted(VALUES)(String.slice(3)(line))) : limitsLine(line))
/** `err $ CODE REASON` or `err $:LINE:COLUMN CODE REASON`. */
const json: ReadLine = (line) =>
  String.startsWith("ok ")(line)
    ? values(line)
    : Option.map(Option.fromNullishOr(/^err \$[^\s:]*(?::(\d+):(\d+))? ([a-z][a-z0-9-]*)(?: |$)/.exec(line)), ([, at = "0", column = "0", code = ""]) => Answer.Rejected({ error: Option.some({ code, line: Number(at), column: Number(column) }) }))
const codeOf = (answer: Answer): Option.Option<string> => pipe(said(answer), Option.flatMap(Said.$match({ Accepted: () => Option.none(), Rejected: (r) => r.error })), Option.map((e) => e.code))
/** Whether a text is a tag, as an answer about the three values that are made of it. */
const aboutTag = (c: StringCase, answer: Answer): Answer => orNothing(c, Option.isSome(said(answer)) ? Answer.Accepted({ result: tagOutcome(codeOf(answer)) }) : answer)

const byLine = (read: ReadLine, about: Question<StringCase>["about"] = orNothing): Question<StringCase> => ({ args: (file) => ["--limits-batch", file], read, about })
const LEAN: Asks<StringCase> = {
  input: Input.Lines({ line: leanLine }),
  question: ({ kind }) => (kind === "P" ? Option.some(byLine(values)) : kind === "J" ? Option.some(byLine(json)) : kind === "W" ? Option.some(byLine(json, aboutTag)) : Option.none()),
}

const bytes = (c: StringCase): Uint8Array => new TextEncoder().encode(Option.isSome(wanted(c)) ? "" : c.text)
const formatted = textLine("text", Schema.decodeUnknownOption(Schema.fromJsonString(Schema.String)))
const LEAN_FORMAT: Asks<StringCase> = {
  input: Input.Files({ bytes }),
  question: ({ kind }) => Option.liftPredicate({ args: (dir: string, cases: number) => ["--format-batch", "pretty", "2", "80", dir, `${cases}`], read: formatted, about: orNothing } satisfies Question<StringCase>, () => kind === "F"),
}
const schema: ReadLine = (line) => (line === "ok" ? Option.some(Answer.Accepted({ result: {} })) : Option.map(Option.fromNullishOr(/^err ([a-z][a-z0-9-]*)(?: |$)/.exec(line)), ([, code = ""]) => Answer.Rejected({ error: Option.some({ code, line: 0, column: 0 }) })))
/** Its program skips an empty line, and an empty file is what a file with a blank is. */
const LEAN_SCHEMA: Asks<StringCase> = {
  input: Input.Lines({ line: (c) => Hex.encode(bytes(c)) || "20" }),
  question: ({ kind }) => Option.liftPredicate({ args: (file: string) => ["--schema-check-batch", file], read: schema, about: orNothing } satisfies Question<StringCase>, () => kind === "S"),
}

export const stringRunners = Effect.fn("stringRunners")(function* (root: string) {
  const at = yield* under(root)
  const ref = at("spec/lean/.lake/build/bin/haus-ref")
  const judge: Judge<StringCase> = {
    runners: [runner("lean", LEAN, ref), runner("lean-format", LEAN_FORMAT, ref), runner("lean-schema", LEAN_SCHEMA, ref)],
    // The one that was asked, or the spec's word where none could be. A failure of any stays one.
    truth: (answers, c) => Option.getOrElse(Array.findFirst(answers, (a) => !Answer.$is("SitsOut")(a)), () => Option.getOrElse(wanted(c), () => Answer.Contradiction({ texts: [`nobody judges ${Formatter.formatJson(c.text)}`] }))),
  }
  // Ours, not `root`'s: it only calls the packages that are tested.
  const typescript = `${import.meta.dirname}/typescript.ts`
  const haus = at("typescript/packages/haus/dist/index.js")
  const python = at("python/fuzz/api_runner.py")
  return {
    judge,
    others: [
      runner("typescript", strings([]), NODE, [typescript, root, "typescript", "strings"], [typescript, haus]),
      // Its own is the builder of schemas; it reads text with the package above.
      runner("effect", strings([], ["S"]), NODE, [typescript, root, "effect", "strings"], [typescript, haus, at("typescript/packages/effect/dist/schema-file.js")]),
      runner("python", strings(["--strings"]), at("python/.venv/bin/python"), [python], [python]),
      runner("jvm", strings(["--strings"]), at("fuzz/.build/jvm-runner/bin/jvm-runner"), [], [at("fuzz/.build/jvm-runner/lib")]),
    ],
  } satisfies Runners<StringCase>
})
