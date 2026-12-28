/** The cases of the schema fuzzer (schema.ts, and ../next): a random value, or a near miss of one, for a type of the schema files. */
import type { Rng } from "./generate.ts"
import type { Generator } from "./schema-gen.ts"

/** `text`: a value's haus text, to decode with the type of the suite's schema file. */
export interface SchemaCase {
  readonly suite: string
  readonly type: string
  readonly text: string
}
/** A type that a case can name. */
export interface Entry {
  readonly suite: string
  readonly type: string
}

/** `generators`: one for each schema file. */
export const schemaCase = (rng: Rng, entries: readonly Entry[], generators: ReadonlyMap<string, Generator>): SchemaCase => {
  const e = rng.pick(entries)
  const deep = rng.chance(0.04) ? rng.pick([8, 30, 60, 100, 126, 200, 254, 300]) : 0
  const miss = rng.chance(0.55) ? 0 : rng.pick([0.03, 0.08, 0.2])
  const text = generators.get(e.suite)!.value(rng, { ref: e.type }, { miss, maxDepth: rng.pick([1, 2, 3, 4, 6]), deep })
  return { suite: e.suite, type: e.type, text }
}
