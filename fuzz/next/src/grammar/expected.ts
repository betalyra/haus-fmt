/** What is known about a case before anyone is asked. Lean stays the judge: this says whether Lean and the grammar agree. */
import { Array, Data, Option } from "effect"
import type { Derivation } from "./derivation.ts"

export type Expected = Data.TaggedEnum<{
  Right: {}
  /** Rejected with one of these codes: one when there is one mistake. None: only that it is wrong is known. */
  Wrong: { readonly codes: ReadonlyArray<string> }
  /** The grammar alone doesn't say. */
  Open: {}
}>
export const Expected = Data.taggedEnum<Expected>()

/** A text to read, whole: haus, or a schema file. */
export interface TextCase {
  readonly text: string
  readonly expected: Expected
  /** How the text came out of the grammar, if it did. */
  readonly derivation: Option.Option<Derivation>
  /** Rows of the coverage table that the case was made for. */
  readonly aims?: ReadonlyArray<string>
  /** What was done to a right text to make it wrong. */
  readonly mistake?: string
}

export const isRight = (c: { readonly expected: Expected }): boolean => c.expected._tag === "Right"

/** Mistakes that were counted, as what to expect. */
export const wrongIfAny = (codes: ReadonlyArray<string>): Expected => (Array.isReadonlyArrayEmpty(codes) ? Expected.Right() : Expected.Wrong({ codes: Array.dedupe(codes) }))

/** Whether an answer (none: accepted, else the code) is what was expected. */
export const fits = (expected: Expected, answer: Option.Option<string>): boolean =>
  Expected.$match(expected, {
    Right: () => Option.isNone(answer),
    Wrong: ({ codes }) => Option.exists(answer, (code) => Array.isReadonlyArrayEmpty(codes) || Array.contains(codes, code)),
    Open: () => true,
  })
