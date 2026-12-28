/** The lines of the runners that read haus text (../../../README.md, "The line formats"): `ok JSON`, or `err LINE COLUMN CODE REASON`. */
import { Array, Number, Option, String } from "effect"
import { Answer, type HausError, type Result, type Said } from "./answer.ts"
import type { ReadLine } from "./lines.ts"

const errorFrom = (pattern: RegExp) => (line: string): Option.Option<HausError> =>
  Option.flatMap(String.match(pattern)(line), (found) =>
    Option.all({
      line: Option.flatMap(Array.get(found, 1), Number.parse),
      column: Option.flatMap(Array.get(found, 2), Number.parse),
      code: Array.get(found, 3),
    }))

const reading = (error: (line: string) => Option.Option<HausError>, ok: (rest: string) => Option.Option<Said>): ReadLine => (line) =>
  String.startsWith("ok ")(line)
    ? ok(String.slice(3)(line))
    : Option.map(error(line), (e) => Answer.Rejected({ error: Option.some(e) }))

/** `result` reads the JSON after `ok`: none if it isn't what it should be. */
export const resultLine = (result: (json: string) => Option.Option<Result>): ReadLine =>
  reading(errorFrom(/^err (\d+) (\d+) ([a-z][a-z0-9-]*)(?: |$)/), (rest) => Option.map(result(rest), (parts) => Answer.Accepted({ result: parts })))

/** A result of one part; `normal` gives it in one form. */
export const textLine = (part: string, normal: (json: string) => Option.Option<string>): ReadLine =>
  resultLine((json) => Option.map(normal(json), (text) => ({ [part]: text })))

/** The line of `--limits` (../../../src/limits.ts) for haus text: the place is `LINE:COLUMN`, and the canonical forms after `ok` aren't used. */
export const limitsLine: ReadLine = reading(errorFrom(/^err (\d+):(\d+) ([a-z][a-z0-9-]*)(?: |$)/), () => Option.some(Answer.Accepted({ result: {} })))
