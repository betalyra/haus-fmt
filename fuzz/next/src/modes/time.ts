/**
 * std/time: does a text fit a type (spec/std/time.md)? One line in, `TYPE HEX`; `ok` or `no` out. The cases are the
 * old fuzzer's: its generator, unchanged.
 */
import { Array, Formatter, Iterable, Match } from "effect"
import { Hex } from "effect/encoding"
import { Rng } from "../../../src/generate.ts"
import { type Case, generate } from "../../../src/time-gen.ts"
import { Answer } from "../core/answer.ts"
import { cuts } from "../core/shrink.ts"
import type { Mode } from "../run/fuzz.ts"

export const time: Mode<Case> = {
  name: "std/time",
  // The old generator draws from a random generator with a state: to read the cases a second time, ask for them again.
  cases: (seed) => {
    const rng = new Rng(seed)
    return Iterable.makeBy(() => generate(rng))
  },
  write: (c) => `${c.type} ${Hex.encode(c.text)}`,
  read: Match.type<string>().pipe(
    Match.when("ok", () => Answer.Accepted({ result: "" })),
    Match.when("no", () => Answer.Rejected({ error: "" })),
    Match.option,
  ),
  show: (c) => `${c.type}(${Formatter.formatJson(c.text)})`,
  kind: (c) => c.type,
  smaller: (c) => Array.map(cuts(c.text), (text) => ({ type: c.type, text })),
}
