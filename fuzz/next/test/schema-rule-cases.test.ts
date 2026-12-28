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
    files: "63d3a14855c3358b271d73cdd293f4ff1226503fb79293a7bb9c94a8c4c971e2",
    hostile: "26ce2f487fcee18a542d99695aaa4b704eb424154ed7114a150b181c6c606e5a",
    schemas: "1c45883fe563d6556b0abde660b037e0d9e2df19377d07a5b808bcec1b267e99",
    limits: "8eb5bbfa0266d2817aec1d30697442d07e471f10228ee17bdc9d9f3f3a0a879a",
  },
  536646: {
    rules: "d750a137f8a4b3d729b6300e3e294f0120ac3d44f8a7672d457058eec9e75dfd",
    files: "0158be51243221761c9d069cc2a10936cd6fbfe8c09b6c02261c28fa2c3478ef",
    hostile: "2d421b814641b6d21e0c6dae6a1c2405d279d4eda1a252844e179ca348dac40f",
    schemas: "db5bd9ef26162f793637c430a86616b50bf22993bb01d6f2a349de072ead4aa5",
    limits: "56d36c6baf6e7710a410c2bac28c35cb5aff6e3acb4b556fe2bb240facaf982d",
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
