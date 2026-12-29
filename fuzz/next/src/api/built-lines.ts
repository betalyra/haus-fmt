/** The line for a value that is built (../../../README.md, "Values built in code"), as an answer. */
import { Array, Option, pipe, Result, String } from "effect"
import { Hex } from "effect/encoding"
import { allowed, facts } from "../../../src/build-gen.ts"
import { STEP_BUDGET } from "../../../src/step-budget.ts"
import { Answer, type Result as Parts } from "../core/answer.ts"
import type { ReadLine } from "../core/lines.ts"
import { BuiltCase } from "./built.ts"

const decode = Option.liftThrowable((bytes: Uint8Array) => new TextDecoder("utf-8", { fatal: true, ignoreBOM: true }).decode(bytes))
export const textOfHex = (hex: string): Option.Option<string> => pipe(Result.getSuccess(Hex.decode(hex)), Option.flatMap(decode))

const isCode = (text: string): boolean => /^[a-z][a-z0-9-]*$/.test(text) && text !== STEP_BUDGET
/** What a writer gave, or `!CODE`: a value that exists can always be written, so this is never what Lean says. */
const written = (name: string, part: string, read: (part: string) => Option.Option<string>): Option.Option<Parts> => {
  if (part === "-") return Option.some({})
  return Option.map(String.startsWith("!")(part) ? Option.liftPredicate(part, () => isCode(String.slice(1)(part))) : read(part), (text) => ({ [name]: text }))
}

/** The hash is left out where the platform has none (Swift on Linux); a value that Lean's writer can't read has no compact text from Lean. */
const HASH = "hash"
const accepted = ([canonical = "", hash = "", compact = "", encoded]: ReadonlyArray<string>): Option.Option<Answer> =>
  Option.map(
    Option.all([
      written("canonical form", canonical, textOfHex),
      written(HASH, hash, Option.liftPredicate((text: string) => /^[0-9a-f]{64}$/.test(text))),
      written("compact text", compact, textOfHex),
      encoded === undefined ? Option.some({}) : Option.map(Option.liftPredicate(encoded, isCode), (code) => ({ "encoded with the default limits": code })),
    ]),
    (parts) => Answer.Accepted({ result: Object.assign({}, ...parts) }),
  )

/** `ok CANONICAL HASH COMPACT [ENCODED]`, `ok OUTCOME`, `err [PLACE] CODE`, or `na`. */
export const builtAnswer: ReadLine = (line) => {
  if (line === "na" || line === "-") return Option.some(Answer.SitsOut())
  const [kind, ...rest] = String.split(line, " ")
  if (kind === "ok") return rest.length === 1 ? Option.map(Array.head(rest), (outcome) => Answer.Accepted({ result: { outcome } })) : rest.length === 3 || rest.length === 4 ? accepted(rest) : Option.none()
  const [first = "", second] = rest
  const [path, code] = second === undefined ? [undefined, first] : [first, second]
  return kind === "err" && isCode(code) && rest.length <= 2 ? Option.some(Answer.Rejected({ error: Option.some({ code, line: 0, column: 0, ...(path === undefined ? {} : { path }) }) })) : Option.none()
}

const isPlain = BuiltCase.$is("Plain")
const isInvalidNumber = (code: string): boolean => code === "invalid-number"
/**
 * Lean gets a number that is none as a text, where it may read a part of it: `0-` is `0` and then no comma. Whatever it
 * says, the text isn't one number.
 */
export const aboutLean = (c: BuiltCase, answer: Answer): Answer => {
  if (!isPlain(c) || !Answer.$is("Rejected")(answer)) return answer
  const codes = allowed(facts(c.tree))
  const isPart = Option.exists(answer.error, ({ code }) => !codes.has(code)) && Array.some(Array.fromIterable(codes), isInvalidNumber)
  return isPart ? Answer.Rejected({ error: Option.map(answer.error, (e) => ({ ...e, code: "invalid-number" })) }) : answer
}

/** Whose strings are texts: they can't be given a half character, and say `na`. */
const TEXTS_ONLY = ["rust", "swift", "roc", "blood"]
/** Has a platform without SHA-256. */
const NO_HASH = ["swift"]

/** What a binding may leave out, by its table; the program itself is never believed. */
export const about = (runner: string) => (c: BuiltCase, answer: Answer): Answer => {
  if (Answer.$is("SitsOut")(answer)) return isPlain(c) && Array.contains(TEXTS_ONLY, runner) && facts(c.tree).loneSurrogate ? answer : Answer.BadOutput({ line: "na" })
  const isWhole = !Answer.$is("Accepted")(answer) || BuiltCase.$is("Host")(c) || (answer.result["compact text"] !== undefined && answer.result["canonical form"] !== undefined && (answer.result[HASH] !== undefined || Array.contains(NO_HASH, runner)))
  return isWhole ? answer : Answer.BadOutput({ line: "a value that was built, and a writer without an answer" })
}
