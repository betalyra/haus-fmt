/**
 * The numbers that every list with numbers takes: where a fast path of some language ends. fuzz/src/plain/rule-list.ts has
 * most of them (`SIGNED`); added here are the limits of a capture (18 digits) and of `len` (2^24), and 2^63 and beyond.
 */
import { Array, BigInt, Option, Order } from "effect"
import { SIGNED } from "../plain/rule-list.ts"

export const MAX = 2n ** 63n - 1n
export const MIN = -(2n ** 63n)
/** The largest integer that 18 digits spell. */
export const CAPTURE = 10n ** 18n - 1n

/** The places that numbers are near to. All others are small. */
const ANCHORS = [["2^24", 2n ** 24n], ["2^31", 2n ** 31n], ["2^32", 2n ** 32n], ["2^53", 2n ** 53n], ["10^18", 10n ** 18n], ["2^62", 2n ** 62n], ["2^63", 2n ** 63n]] as const

const around = (n: bigint): ReadonlyArray<bigint> => Array.flatMap([n - 1n, n, n + 1n], (v) => [v, -v])

export const EDGES: ReadonlyArray<bigint> = Array.sort(
  Array.dedupe([...SIGNED, ...around(2n ** 24n), ...around(10n ** 18n), ...around(2n ** 63n)]),
  Order.BigInt,
)

/** How near counts as near: a remainder goes wrong some way before 2^53 (2^53 - 49 is an edge of its own). */
const NEAR = 50n

/** The place an integer is near to, with its sign: "0", "small", "-2^53". */
export const edgeOf = (n: bigint): string => {
  if (n === 0n) return "0"
  const place = Array.findFirst(ANCHORS, ([, at]) => BigInt.abs(BigInt.abs(n) - at) <= NEAR)
  return `${n < 0n ? "-" : ""}${Option.match(place, { onNone: () => "small", onSome: ([name]) => name })}`
}

/** Every place, with numbers that are near to it: by these, and not by `EDGES`, the coverage table knows what a kind of operand can hold. */
export const PLACES: ReadonlyArray<{ readonly name: string; readonly numbers: ReadonlyArray<bigint> }> = [
  { name: "0", numbers: [0n] },
  { name: "small", numbers: [1n] },
  { name: "-small", numbers: [-1n] },
  ...Array.flatMap(ANCHORS, ([name, at]) => [{ name, numbers: [at - 1n, at, at + 1n] }, { name: `-${name}`, numbers: [1n - at, -at, -at - 1n] }]),
]

/** Decimals and floats: exponents at their limit, zeros with a sign and a scale, neighbours that a float can't tell apart. */
export const DECIMALS: ReadonlyArray<string> = ["-0", "0.0", "0e6144", "1.0", "1.50", "-2.5", "0.1", "0.10000000000000001", "9007199254740992.5", "1e6144", "-1e6144", "1e-6144"]
export const FLOATS: ReadonlyArray<string> = ["NaN", "Infinity", "NegInfinity", "-0", "0.1", "1.5", "5e-324", "1.7976931348623157e308"]
/** As literals of the rule language, which have no exponent. */
export const FRACTIONS: ReadonlyArray<string> = ["0.0", "1.0", "0.1", "0.10000000000000001", "9007199254740992.5"]
