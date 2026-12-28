/** std/time: does a text fit a type (spec/std/time.md)? The cases are the old fuzzer's: its generator, unchanged. */
import { Array, Formatter, Iterable } from "effect"
import { Rng } from "../../../src/generate.ts"
import { type Case, generate } from "../../../src/time-gen.ts"
import { cutText } from "../core/shrink.ts"
import { type Mode, NO_MORE } from "../run/fuzz.ts"

export const time: Mode<Case> = {
  name: "std/time",
  listed: [],
  // The old generator draws from a random generator with a state: to read the cases a second time, ask for them again.
  random: (seed) => {
    const rng = new Rng(seed)
    return Iterable.makeBy(() => generate(rng))
  },
  show: (c) => `${c.type}(${Formatter.formatJson(c.text)})`,
  kind: (c) => c.type,
  again: Array.of,
  ...NO_MORE,
  smaller: (c) => Array.map(cutText(c.text), (text) => ({ type: c.type, text })),
}
