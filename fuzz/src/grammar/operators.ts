/**
 * Every operator of the rule language with every pair of edge numbers, for each kind of operand (spec/rules.md §6). What
 * each file must give is worked out here, with whole numbers of any size, and by no engine.
 */
import { Array, Iterable, Option, Record } from "effect"
import { CAPTURE, EDGES, edgeOf, MAX, MIN } from "./edges.ts"
import { accepted, LOADS, NOTHING_NEW, refusedWith, rejected, type RuleCase, type Tried, typeWith } from "./rule-case.ts"

const mod = (v: bigint, k: bigint): bigint => ((v % k) + k) % k
const ARITHMETIC: Record.ReadonlyRecord<string, (v: bigint, w: bigint) => bigint> = {
  "+": (v, w) => v + w,
  "-": (v, w) => v - w,
  "*": (v, w) => v * w,
  div: (v, w) => (v - mod(v, w)) / w,
  mod,
}
/** Whether it holds, by the sign of the difference. */
export const RELATIONS: Record.ReadonlyRecord<string, (sign: number) => boolean> = {
  "==": (sign) => sign === 0,
  "!=": (sign) => sign !== 0,
  "<": (sign) => sign < 0,
  "<=": (sign) => sign <= 0,
  ">": (sign) => sign > 0,
  ">=": (sign) => sign >= 0,
  "in range": (sign) => sign === 0,
  "in set": (sign) => sign === 0,
}
export const OPERATORS: ReadonlyArray<string> = [...Record.keys(ARITHMETIC), ...Record.keys(RELATIONS)]
const signOf = (v: bigint, w: bigint): number => (v < w ? -1 : v > w ? 1 : 0)

/** Where the operand that isn't a literal gets its number from. */
interface Source {
  readonly args: string
  readonly binder: string
  /** What is written for the operand, and the conditions before it. */
  readonly operand: (v: bigint) => string
  readonly before: ReadonlyArray<string>
  /** The first arguments of a value that brings `v`. */
  readonly brings: (v: bigint) => string
  /** The interval that §6.5 gives the operand. */
  readonly interval: (v: bigint) => readonly [bigint, bigint]
  /** The numbers it can bring. */
  readonly holds: (v: bigint) => boolean
}

const digits = `digit*1..18 in 0..${CAPTURE}`
const integer = (type: string, lo: bigint, hi: bigint): Source => ({
  args: type, binder: "n", operand: () => "n", before: [], brings: (v) => `${v}`, interval: () => [lo, hi], holds: (v) => lo <= v && v <= hi,
})
const inText = (source: Pick<Source, "operand" | "before" | "brings" | "interval" | "holds">): Source => ({ args: "String", binder: "s", ...source })

const least = (v: bigint, w: bigint): bigint => (v < w ? v : w)
const most = (v: bigint, w: bigint): bigint => (v > w ? v : w)
/** Whether a literal can be written: its digits must fit 64 bits before the minus (§6.5). */
const written = (v: bigint): boolean => -MAX <= v && v <= MAX

export const SOURCES: Record.ReadonlyRecord<string, Source> = {
  Int32: integer("Int32", -(2n ** 31n), 2n ** 31n - 1n),
  UInt32: integer("UInt32", 0n, 2n ** 32n - 1n),
  Int64: integer("Int64", MIN, MAX),
  capture: inText({ operand: () => "x", before: [`s is {x: ${digits}}`], brings: (v) => `"${v}"`, interval: () => [0n, CAPTURE], holds: (v) => 0n <= v && v <= CAPTURE }),
  // The capture takes no part, so the number comes from the rule itself.
  default: inText({ operand: (v) => `(x ?? ${v})`, before: [`s is {x: ${digits}}?`], brings: () => '""', interval: (v) => [least(0n, v), most(CAPTURE, v)], holds: written }),
  literal: inText({ operand: (v) => `${v}`, before: [], brings: () => '""', interval: (v) => [v, v], holds: written }),
}

/** `v op k`, or with the sides exchanged `k op v`. */
export interface Pair {
  readonly source: string
  readonly operator: string
  readonly left: boolean
  readonly v: bigint
  readonly k: bigint
}

/** The row for a number at an operator: what the coverage table counts pairs by. */
export const pairRow = (operator: string, kind: string, place: string): string => `pair: ${operator}, ${kind}, ${place}`

/** `div` and `mod` take a positive literal on the right, and `*` a literal: what else they get is refused for its kind (§6.2). */
const allowed = ({ operator, left, k }: Pair): boolean => (operator !== "div" && operator !== "mod") || (left && k > 0n)

const expression = ({ operator, left, k }: Pair, operand: string): string => {
  const [a, b] = left ? [operand, `${k}`] : [`${k}`, operand]
  return operator === "in range" ? `${a} in ${b}..${b}` : operator === "in set" ? `${a} in {${b}}` : `${a} ${operator} ${b}`
}

/** The interval of a calculation, from those of its operands: at the corners, or 0..k-1 for `mod`. */
const intervalOf = (pair: Pair, [lo, hi]: readonly [bigint, bigint]): readonly [bigint, bigint] => {
  const { operator, left, k } = pair
  if (operator === "mod") return [0n, k - 1n]
  const compute = ARITHMETIC[operator] ?? (() => 0n)
  const [a, b] = [left ? compute(lo, k) : compute(k, lo), left ? compute(hi, k) : compute(k, hi)]
  return [least(a, b), most(a, b)]
}
const fits = ([lo, hi]: readonly [bigint, bigint]): boolean => MIN <= lo && hi <= MAX

/** One file for one pair. The value brings the right result and the one beside it, so a condition that is skipped is caught too. */
const fileOf = (pair: Pair, source: Source): RuleCase => {
  const { operator, left, v, k } = pair
  const compute = ARITHMETIC[operator]
  const text = expression(pair, source.operand(v))
  const interval = source.interval(v)
  // The numbers of a set are in no calculation: -2^63 may be one of them, though its digits alone are too large.
  const loads = allowed(pair) && (operator === "in set" ? fits([k, k]) : written(k)) && (compute === undefined || fits(intervalOf(pair, interval)))
  const result = compute === undefined || !allowed(pair) ? 0n : left ? compute(v, k) : compute(k, v)
  const other = result === MAX ? result - 1n : result + 1n
  const holds = (RELATIONS[operator] ?? (() => false))(left ? signOf(v, k) : signOf(k, v))
  const value = (r: bigint): Tried => ({ type: "=T", s: `T(${source.brings(v)}, ${r})` })
  const cases = loads && compute !== undefined ? [value(result), value(other)] : [value(0n)]
  const lines = compute === undefined ? [holds ? accepted(0) : rejected(0, "m")] : [accepted(0), rejected(1, "m")]
  return {
    text: typeWith(`${source.args} Int64`, `${source.binder}, r`, [...source.before, `${compute === undefined ? text : `(${text}) == r`} otherwise "m"`], `${source.brings(source.holds(1n) ? 1n : v)}, 0`),
    cases,
    expect: Option.some(loads ? [LOADS, ...lines] : refusedWith("rule-invalid")),
    derivation: NOTHING_NEW,
    aims: [pairRow(operator, pair.source, edgeOf(v)), pairRow(operator, "literal", edgeOf(k))],
  }
}

/** A set, a range and `??` have no literal on the left that would say more than a comparison does. */
const flips = (operator: string): boolean => !Array.contains(["div", "mod", "in range", "in set"], operator)

/** Each operator, each source, each edge number that the source can bring, each edge number as a literal, on each side. */
export const operatorPairs: Iterable<Pair> = Iterable.flatMap(Record.toEntries(SOURCES), ([source, { holds }]) =>
  Iterable.flatMap(OPERATORS, (operator) =>
    Iterable.flatMap(flips(operator) ? [true, false] : [true], (left) =>
      Iterable.flatMap(Array.filter(EDGES, holds), (v) => Iterable.map(EDGES, (k): Pair => ({ source, operator, left, v, k }))))))

export const operatorFile = (pair: Pair): ReadonlyArray<RuleCase> => Option.match(Record.get(SOURCES, pair.source), { onNone: () => [], onSome: (source) => [fileOf(pair, source)] })
export const operatorFiles: Iterable<RuleCase> = Iterable.flatMap(operatorPairs, operatorFile)
