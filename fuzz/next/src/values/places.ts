/** Errors at another place than Lean's: which of several mistakes a reader names first is open (spec §15), so they may both be right. */
import { Equal, Option } from "effect"
import { type HausError, Said } from "../core/answer.ts"
import { compared, Comparison } from "../core/judge.ts"
import { comparedPlace } from "../core/place.ts"

/** The error of an answer that is one. */
export const errorOf: (said: Said) => Option.Option<HausError> = Said.$match({ Accepted: () => Option.none(), Rejected: (r) => r.error })

/** The usual comparison, but for two errors at different places, on which `elsewhere` decides. */
export const comparedBut = (elsewhere: (judge: HausError, got: HausError) => Comparison) => (judge: Said, got: Said): Comparison =>
  Option.match(Option.all([errorOf(judge), errorOf(got)]), {
    onNone: () => compared(judge, got),
    onSome: ([right, error]) => (Equal.equals(comparedPlace(right), comparedPlace(error)) ? compared(judge, got) : elsewhere(right, error)),
  })
