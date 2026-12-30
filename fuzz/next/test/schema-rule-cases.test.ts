/** The same seed gives the old fuzzer's schema files, files of rules, values and limits, byte for byte. */
import * as NodeServices from "@effect/platform-node/NodeServices"
import { assert, layer } from "@effect/vitest"
import { Array, Crypto, Effect, Iterable, Option } from "effect"
import { Hex } from "effect/encoding"
import { line } from "../../src/limits-gen.ts"
import { limits } from "../src/modes/limits.ts"
import { hostile, type RuleFile, ruleFiles } from "../src/modes/rule-files.ts"
import { rules } from "../src/modes/rules.ts"
import { schemaFiles } from "../src/modes/schema-files.ts"
import type { Mode } from "../src/run/fuzz.ts"

/**
 * SHA-256 of a line for each case, by seed; all by the old fuzzer at 611357b3. Rules: 1000 values of each schema, from the
 * old mode's own files. Files: 2000. Worst cases: 100, in batches of 4. Schema files: 5000, each with the file before its
 * mistake. Limits: 10,000.
 */
const OLD = {
  7: {
    rules: "48b30fb02b3aef0efde2fa813f18f0fdc5a9756686968e8fc635e01501c41fd1",
    files: "236a4c756b976a6fcfa85a1415cd2661be1240513dfb880f50829cffb28b40ec",
    hostile: "bec61cedc41f41f663754bcb2af6cf8edd61e8da94b8774ade0c3f7fe96d3e69",
    schemas: "1c45883fe563d6556b0abde660b037e0d9e2df19377d07a5b808bcec1b267e99",
    limits: "fd41def8835ea29a28c4f15349836714a92a3f7f1c6ef1e8e4bccae101dae08a",
  },
  536646: {
    rules: "d750a137f8a4b3d729b6300e3e294f0120ac3d44f8a7672d457058eec9e75dfd",
    files: "a53e71bea99b456a8cd366ac6f787158cc4b829b25eb9a8c20c2ee0dc1a41283",
    hostile: "2f5367ceb63f921ea126c28dcc0e0ba89bcd570aa1c69aee88cadeeec5411f68",
    schemas: "db5bd9ef26162f793637c430a86616b50bf22993bb01d6f2a349de072ead4aa5",
    limits: "5ee6509718bafbb3a68eb00a2bd4983639d2e370d1aa313121b4057ef67538f0",
  },
} as const
const LIMITS_LIST = "e620b4a258031dadc0c695397831af50bacc0d004c66ff4ce05178fa09b2c848"

const hash = Effect.fn("hash")(function* (lines: Iterable<string>) {
  const crypto = yield* Crypto.Crypto
  const digest = yield* crypto.digest("SHA-256", new TextEncoder().encode(Array.join(Array.map(Array.fromIterable(lines), (line) => `${line}\n`), "")))
  return Hex.encode(digest)
})
const first = <Case>(mode: Mode<Case>, seed: number, batch: number, count: number, write: (c: Case) => string) => hash(Iterable.map(Iterable.take(mode.random(seed, batch), count), write))

const file = ({ text, cases }: RuleFile): string => Array.join(Array.map([text, ...Array.map(cases, (c) => `${c.type} ${c.s}`)], Hex.encode), " ")

layer(NodeServices.layer)("the cases of", (it) => {
  Array.forEach([7, 536646] as const, (seed) =>
    it.effect(`every mode, seed ${seed}`, () =>
      Effect.gen(function* () {
        const values = yield* rules
        const now = yield* Effect.all({
          rules: first(values, seed, 1000, 5000, (v) => `${v.suite} =${v.type} ${Hex.encode(v.text)}`),
          files: first(ruleFiles, seed, 500, 2000, file),
          hostile: first(hostile, seed, 4, 100, file),
          schemas: first(schemaFiles, seed, 1000, 5000, ({ text, next }) => Option.match(next, { onNone: () => `${Hex.encode(text)} -`, onSome: (file) => `${Hex.encode(file)} ${Hex.encode(text)}` })),
          limits: first(limits(false), seed, 1000, 10_000, line),
        }, { concurrency: 1 })
        assert.deepStrictEqual(now, OLD[seed])
      })))

  it.effect("the list of limits, and after it the deepest values", () =>
    Effect.gen(function* () {
      const { listed } = limits(true)
      const others = Array.filter(listed, (c) => c.withoutLean !== true)
      const now = yield* hash(Array.map(others, line))
      assert.strictEqual(now, LIMITS_LIST)
      assert.strictEqual(listed.length - others.length, 36)
      assert.isEmpty(limits(false).listed)
    }))
})
