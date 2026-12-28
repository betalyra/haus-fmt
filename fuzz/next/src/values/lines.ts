/** The lines of the runners that decode, encode and convert values (../../../README.md): `ok TEXT`, or `err PLACE CODE MESSAGE`. */
import { Array, Number, Option, pipe, String } from "effect"
import { Answer, type Result } from "../core/answer.ts"
import type { ReadLine } from "../core/lines.ts"

/** A path of spec §15, with the line and column after it where the error is one of the text, and a code of §17 or `-`: haus text that isn't one value. */
const ERROR = /^err (\$(?:\.[^\s.[\]":]+|\[\d+\]|\["(?:[^"\\]|\\.)*"\])*)(?::(\d+):(\d+))? (-|[a-z][a-z0-9-]*)(?: (.*))?$/s

/** An answer that is always a mistake of the binding's own (§14, §15), so it is no answer: also when every runner gives it. */
const OWN_MISTAKE = "step-budget"

const numberAt = (found: ReadonlyArray<string | undefined>, i: number): number => Option.getOrElse(Option.flatMap(Option.fromUndefinedOr(found[i]), Number.parse), () => 0)

/** `result` reads what follows `ok`: none if it isn't what it should be. */
export const valueLine = (result: (text: string) => Option.Option<Result>): ReadLine => (line) =>
  String.startsWith("ok ")(line)
    ? Option.map(result(String.slice(3)(line)), (parts) => Answer.Accepted({ result: parts }))
    : pipe(
      String.match(ERROR)(line),
      Option.flatMap((found) => Option.map(Array.get(found, 4), (code) => ({ code, path: found[1] ?? "$", line: numberAt(found, 2), column: numberAt(found, 3), message: found[5] ?? "" }))),
      Option.filter(({ code }) => code !== OWN_MISTAKE),
      Option.map((error) => Answer.Rejected({ error: Option.some(error) })),
    )

export const canonicalResult = (text: string): Option.Option<Result> => Option.some({ "canonical form": text })
