/** Which places of errors are compared. The only place that knows an exception. */
import { Array, Option } from "effect"
import type { HausError } from "./answer.ts"

/**
 * Codes whose place is informative (spec §8, positions.error.invalid-utf8: "The conformance suites and the fuzzer compare
 * its code only"). The place of every other error in haus text is part of the specification (positions.error.normative).
 */
const INFORMATIVE: ReadonlyArray<string> = ["invalid-utf8"]

export const comparedPlace = ({ code, line, column, path = "" }: HausError): Option.Option<string> =>
  Array.contains(INFORMATIVE, code) ? Option.none() : Option.some(`${path}:${line}:${column}`)
