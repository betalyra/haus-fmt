/**
 * Values of the official schemas (spec/packages.md §6), and of rules that cost as much as they may, each decoded with
 * its schema: is it accepted, or which rule rejects it, where, and with what message? The values are the old fuzzer's:
 * its generator, unchanged.
 */
import { Array, Effect, FileSystem, Formatter, Iterable } from "effect"
import { Rng } from "../../../src/generate.ts"
import { generate, type Suite, SUITES } from "../../../src/rules-gen.ts"
import { cutText } from "../core/shrink.ts"
import { type Mode, NO_MORE } from "../run/fuzz.ts"

/** Haus text, and the type of the schema that it should be. */
export interface Value {
  readonly suite: string
  readonly schema: string
  readonly type: string
  readonly text: string
}

const ROOT = `${import.meta.dirname}/../../../..`

const rulesMode = (suites: ReadonlyArray<{ readonly suite: Suite; readonly schema: string }>): Mode<Value> => ({
  name: "rules",
  listed: [],
  // A batch of each schema in turn. Each has a random generator of its own, so N batches of all are the old mode's first cases of each.
  random: (seed, batch) => {
    const each = Array.map(suites, ({ suite, schema }) => {
      const rng = new Rng(seed * 31 + suite.name.length)
      return (): Value => ({ suite: suite.name, schema, ...generate(rng, suite) })
    })
    return Iterable.flatMap(Iterable.forever(each), (next) => Iterable.makeBy(next, { length: batch }))
  },
  show: (v) => `${v.suite} =${v.type} ${Formatter.formatJson(v.text)}`,
  kind: (v) => v.type,
  again: Array.of,
  ...NO_MORE,
  smaller: (v) => Array.map(cutText(v.text), (text) => ({ ...v, text })),
})

export const rules = Effect.gen(function* () {
  const fs = yield* FileSystem.FileSystem
  const suites = yield* Effect.forEach(SUITES, (suite) => Effect.map(fs.readFileString(`${ROOT}/${suite.folder}/${suite.name}.schema.haus`), (schema) => ({ suite, schema })), { concurrency: 1 })
  return rulesMode(suites)
})
