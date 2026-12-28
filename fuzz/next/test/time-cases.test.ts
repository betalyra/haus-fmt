/** The same seed gives the old fuzzer's cases, byte for byte. */
import * as NodeServices from "@effect/platform-node/NodeServices"
import { assert, layer } from "@effect/vitest"
import { Array, Crypto, Effect, Iterable } from "effect"
import { Hex } from "effect/encoding"
import { time } from "../src/modes/time.ts"

/** SHA-256 of the first 20,000 lines of the old mode's cases.txt, written by fuzz/src/time.ts of 8aaca8ba, before its generator had a file of its own. */
const OLD = [
  [7, "d4b6388a13e77b611f62d3006d3a3a65f551dc01c2ed437c09c355b9c12157e9"],
  [536646, "69ab08575473ce2cbf7c18326fd02afee38e0746836f93a493caa54094b35739"],
] as const

layer(NodeServices.layer)("std/time cases", (it) =>
  Array.forEach(OLD, ([seed, hash]) =>
    it.effect(`seed ${seed}`, () =>
      Effect.gen(function* () {
        const crypto = yield* Crypto.Crypto
        const lines = Array.map(Array.fromIterable(Iterable.take(time.cases(seed), 20_000)), (c) => `${time.write(c)}\n`)
        const digest = yield* crypto.digest("SHA-256", new TextEncoder().encode(Array.join(lines, "")))
        assert.strictEqual(Hex.encode(digest), hash)
      }))))
