/** Files of the rule language with values to check, in the batch format of test-suite/rules/formats.md, Appendix A. */
import { Array, Option, String } from "effect"
import { Hex } from "effect/encoding"
import type { Derivation } from "./derivation.ts"

/** `T` with a text is the value `T(text)`; `=T` with haus text is that whole value. */
export interface Tried {
  readonly type: string
  readonly s: string
}

export interface RuleCase {
  readonly text: string
  readonly cases: ReadonlyArray<Tried>
  /** The lines a runner must print, without the file's number, where they are known without an engine. */
  readonly expect: Option.Option<ReadonlyArray<string>>
  readonly derivation: Option.Option<Derivation>
  /** Rows of the coverage table that the case was made for. */
  readonly aims?: ReadonlyArray<string>
  readonly mistake?: string
}

/** For files that take no way through the grammar that ./rule-lists.ts doesn't take: the coverage table needn't read them. */
export const NOTHING_NEW: Option.Option<Derivation> = Option.some([])

/** The codes in a runner's lines for one file: of loading it, or of its values. A rule that says no is `rule-rejected`. */
export const codesIn = (lines: ReadonlyArray<string>): ReadonlyArray<string> =>
  Array.dedupe(Array.flatMap(lines, (line) => {
    const [, second = "", third = "", code = ""] = String.split(" ")(`0 ${line}`)
    if (second === "load") return third === "err" ? [code] : []
    return third === "err" ? [code] : third === "no" || third === "at" ? ["rule-rejected"] : []
  }))

export const LOADS = "load ok"
export const refusedWith = (code: string): ReadonlyArray<string> => [`load err ${code}`]

/** The line of a value that the rule accepts, or rejects with this message. */
export const accepted = (i: number): string => `${i} ok`
export const rejected = (i: number, message: string): string => `${i} no ${Hex.encode(message)}`

/** A type `T` with one clause and what its rule needs. The examples are only checked for their shape (§4.4). */
export const typeWith = (args: string, binder: string, conditions: ReadonlyArray<string>, example: string): string =>
  `type T = closed < T ${args} >\n  by "test"\n  where T(${binder}): ${Array.join(conditions, ", ")}\n  ok T(${example})\n  bad T(${example})\n`

/** Every text of up to `longest` of these letters, the short ones first. */
export const textsOf = (letters: ReadonlyArray<string>, longest: number): ReadonlyArray<string> =>
  Array.flatten(Array.scan(Array.range(1, longest), [""], (shorter: ReadonlyArray<string>) => Array.flatMap(shorter, (t) => Array.map(letters, (l) => t + l))))
