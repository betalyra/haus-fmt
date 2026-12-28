/** The same seed gives the old fuzzer's cases, byte for byte. */
import * as NodeServices from "@effect/platform-node/NodeServices"
import { assert, layer } from "@effect/vitest"
import { Array, Crypto, Effect, Iterable } from "effect"
import { Hex } from "effect/encoding"
import { format } from "../src/modes/format.ts"
import { canonicalMode, parserMode, streamMode } from "../src/modes/text.ts"
import { writeTime } from "../src/modes/time-runners.ts"
import { time } from "../src/modes/time.ts"
import type { Mode } from "../src/run/fuzz.ts"

/** SHA-256 of the first 20,000 cases, a line for each: std/time's from the old mode's cases.txt, the texts from the old generators, in hex; both at 8aaca8ba. */
const TIMES = [
  [7, "d4b6388a13e77b611f62d3006d3a3a65f551dc01c2ed437c09c355b9c12157e9"],
  [536646, "69ab08575473ce2cbf7c18326fd02afee38e0746836f93a493caa54094b35739"],
] as const
const TEXTS = [
  [7, "a2e690d30d73ab079e1044d4f1b965d6ace7fc1a849390b77cf2ac0d19aa1849"],
  [536646, "9832c8b06e171ea1b9a5fd51fbff38b3a4deee5d7c3483200ed3dc94cd0701dc"],
] as const
/** Of 5000 documents, in batches of 1000: indentation, width, whether a stream, and the text in hex. */
const DOCUMENTS = [
  [7, "060f754037615e9531aa75bce93c6fb956d29b25638f185fb1a68e796f5dca5b"],
  [536646, "c6065d27e278ee04639017b9d4adf7072cc873ec8bac830302f8daff3cd96513"],
] as const
const SHORT_TEXTS = "b491d019d6b2f7fbdb312ee6f257e679df3c235e4bdcdee2e1ab3d4099720a78"

const hash = Effect.fn("hash")(function* (lines: Iterable<string>) {
  const crypto = yield* Crypto.Crypto
  const text = Array.join(Array.map(Array.fromIterable(lines), (line) => `${line}\n`), "")
  const digest = yield* crypto.digest("SHA-256", new TextEncoder().encode(text))
  return Hex.encode(digest)
})
const first = <Case>(mode: Mode<Case>, seed: number, write: (c: Case) => string, count = 20_000) => hash(Iterable.map(Iterable.take(mode.random(seed, 1000), count), write))
const hex = (bytes: Uint8Array): string => Hex.encode(bytes)

layer(NodeServices.layer)("the cases of", (it) => {
  Array.forEach(TIMES, ([seed, old]) =>
    it.effect(`std/time, seed ${seed}`, () =>
      Effect.gen(function* () {
        const now = yield* first(time, seed, writeTime)
        assert.strictEqual(now, old)
      })))

  Array.forEach(TEXTS, ([seed, old]) =>
    it.effect(`the text modes, seed ${seed}`, () =>
      Effect.gen(function* () {
        const modes = yield* Effect.all([parserMode(true), streamMode(true), canonicalMode], { concurrency: 1 })
        const now = yield* Effect.forEach(modes, (mode) => first(mode, seed, hex), { concurrency: 1 })
        assert.deepStrictEqual(now, [old, old, old])
      })))

  Array.forEach(DOCUMENTS, ([seed, old]) =>
    it.effect(`format, seed ${seed}`, () =>
      Effect.gen(function* () {
        const mode = yield* format
        const now = yield* first(mode, seed, ({ text, layout }) => `${layout.indent} ${layout.width} ${layout.stream} ${hex(text)}`, 5000)
        assert.strictEqual(now, old)
      })))

  it.effect("the list of short texts", () =>
    Effect.gen(function* () {
      const modes = yield* Effect.all([parserMode(true), streamMode(true)], { concurrency: 1 })
      const now = yield* Effect.forEach(modes, (mode) => hash(Array.map(mode.listed, hex)), { concurrency: 1 })
      assert.deepStrictEqual(now, [SHORT_TEXTS, SHORT_TEXTS])
      const without = yield* parserMode(false)
      assert.isEmpty(without.listed)
    }))
})
