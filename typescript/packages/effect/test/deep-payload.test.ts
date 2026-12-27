/**
 * Decoding and encoding take time linear in the text however deep it is nested (spec §9.8): the same payload takes
 * about as long inside 200 levels as inside one or three. Copying the rest of the value at each level takes many times
 * as long, and only here: a document of ordinary depth hides it, and nesting without a payload has nothing to copy.
 * Reading and writing without a schema are @haus-fmt/haus's (its deep-payload.test.ts).
 */
import { parse } from "@haus-fmt/haus/internal"
import { Effect } from "effect"
import { describe, expect, it } from "vitest"
import * as Haus from "../src/index.js"
import { compileText } from "./support.js"

/** How many times longer the deep value may take. The levels themselves cost a little; copying the payload in each gives 15 and more. */
const RATIO = 8
/** How many times the two are timed; the best of each counts. */
const TRIES = 8
/**
 * The least time that counts for the shallow value, in milliseconds: an operation that shares its parts takes a few
 * microseconds, and 200 levels alone, without a payload, more than a millisecond on a slow machine.
 */
const FLOOR = 0.5

const { schemas } = compileText(`type Nested = < L (Array Nested) | R { a: Nested } | Ones (Array Int) | Lines (Array String) >\ntype Raw = Any\n`)

const ones = `[${"1,".repeat(20_000)}1]`
/** Copying their text costs more than reading it, as for ones copying the items does. */
const lines = `[${`"${"x".repeat(10_000)}",`.repeat(100)}""]`

/** A payload inside levels of records, arrays and variants: `open` is repeated once, or `deep` times. */
interface Nesting {
  readonly open: string
  readonly close: string
  readonly deep: number
  readonly payload: string
  readonly type: "Nested" | "Raw"
}
const nestings: readonly (readonly [string, Nesting])[] = [
  ["ones in arrays", { open: "[", close: "]", deep: 199, payload: ones, type: "Raw" }],
  ["ones in all kinds", { open: "L([R { a: ", close: " }])", deep: 66, payload: `Ones(${ones})`, type: "Nested" }],
  ["lines in all kinds", { open: "L([R { a: ", close: " }])", deep: 66, payload: `Lines(${lines})`, type: "Nested" }],
]

/** `run` on `make(deep)` takes at most RATIO times what it takes on `make(1)`. */
const expectSameTime = <T>(deep: number, make: (levels: number) => T, run: (input: T) => Effect.Effect<unknown, unknown>) => {
  const [few, many] = [make(1), make(deep)]
  const time = (input: T) => {
    const start = performance.now()
    Effect.runSync(run(input))
    return performance.now() - start
  }
  // Neither counts before its code is compiled.
  time(few)
  time(many)
  let [shallow, nested] = [Infinity, Infinity]
  for (let i = 0; i < TRIES; i++) {
    shallow = Math.min(shallow, time(few))
    nested = Math.min(nested, time(many))
    if (i > 0 && nested < RATIO * Math.max(shallow, FLOOR)) break
  }
  expect(nested / Math.max(shallow, FLOOR)).toBeLessThan(RATIO)
}

describe.each(nestings)("200 levels around a large payload: %s", (name, n) => {
  const text = (levels: number) => n.open.repeat(levels) + n.payload + n.close.repeat(levels)
  const value = (levels: number) => parse(text(levels))
  const type = schemas[n.type]!
  const decoded = (levels: number) => Effect.runSync(Haus.decode(type)(text(levels)))
  const same = <T>(make: (levels: number) => T, run: (input: T) => Effect.Effect<unknown, unknown>) => () => expectSameTime(n.deep, make, run)

  it("decode", same(text, Haus.decode(type)))
  it("decodeValue", same(value, Haus.decodeValue(type)))
  // The indentation of 200 levels before each one would be most of the text.
  if (name.startsWith("lines")) it("encode", same(decoded, Haus.encode(type)))
  it("encode, compact", same(decoded, Haus.encode(type, { style: "compact" })))
  it("encode, minimised", same(decoded, Haus.encode(type, { style: "minimised" })))
  it("encodeValue", same(decoded, Haus.encodeValue(type)))
  it("toJson", same(decoded, Haus.toJson(type)))
  it("fromJson", same((levels) => Effect.runSync(Haus.toJson(type)(decoded(levels))), Haus.fromJson(type)))
})
