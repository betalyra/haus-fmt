/**
 * The numbers that a rule can only compare (spec/rules.md §6.6): each relation, with each edge value and each literal,
 * on both sides. As in ./operators.ts, what must come out is worked out here.
 */
import { Array, Iterable, Option, Record } from "effect"
import { compareDecimals, decimal } from "../../../src/rule-list.ts"
import { DECIMALS, EDGES, edgeOf, FLOATS, FRACTIONS } from "./edges.ts"
import { pairRow, RELATIONS } from "./operators.ts"
import { accepted, LOADS, NOTHING_NEW, refusedWith, rejected, type RuleCase, typeWith } from "./rule-case.ts"

interface Kind {
  readonly values: ReadonlyArray<string>
  /** The sign of value minus literal; none for NaN, which fails every condition. */
  readonly compare: (value: string, literal: string) => Option.Option<number>
  /** Whether a literal may be compared with it. */
  readonly takes: (literal: string) => boolean
}

const INTEGERS = Array.map(EDGES, (n) => `${n}`)
const isFraction = (literal: string): boolean => /\./.test(literal)
const LITERALS = [...INTEGERS, ...FRACTIONS, "18446744073709551616"]

const exact = (value: string, literal: string): Option.Option<number> => Option.some(compareDecimals(decimal(value), decimal(literal)))

const SPECIAL: Record.ReadonlyRecord<string, number> = { NaN: Number.NaN, Infinity: Number.POSITIVE_INFINITY, NegInfinity: Number.NEGATIVE_INFINITY }
const float = (round: (n: number) => number, largest: bigint, values: ReadonlyArray<string>): Kind => ({
  values: [...INTEGERS, ...values],
  compare: (value, literal) => {
    const [v, k] = [round(SPECIAL[value] ?? Number(value)), Number(literal)]
    return Number.isNaN(v) ? Option.none() : Option.some(v < k ? -1 : v > k ? 1 : 0)
  },
  // Only what the type holds exactly, or the literal would not be the number that is written.
  takes: (literal) => !isFraction(literal) && -largest <= BigInt(literal) && BigInt(literal) <= largest,
})
const isWhole = (literal: string): boolean => !isFraction(literal)

export const KINDS: Record.ReadonlyRecord<string, Kind> = {
  Int: { values: [...INTEGERS, "-0", "1000000000000000000000000000001"], compare: exact, takes: isWhole },
  UInt64: { values: [...Array.filter(INTEGERS, (n) => !/^-/.test(n)), "18446744073709551615"], compare: exact, takes: isWhole },
  Decimal: { values: [...INTEGERS, ...DECIMALS], compare: exact, takes: () => true },
  Float64: float((n) => n, 2n ** 53n, FLOATS),
  Float32: float(Math.fround, 2n ** 24n, Array.filter(FLOATS, (f) => !/e308/.test(f))),
}

/** An integer by the place it is near to; anything else is an edge by itself. */
export const placeOf = (text: string): string => (/^-?[1-9]\d*$|^0$/.test(text) ? edgeOf(BigInt(text)) : text)

const written = (operator: string, a: string, b: string): string =>
  operator === "in range" ? `${a} in ${b}..${b}` : operator === "in set" ? `${a} in {${b}}` : `${a} ${operator} ${b}`

interface Comparison {
  readonly kind: string
  readonly of: Kind
  readonly operator: string
  readonly left: boolean
  readonly value: string
  readonly literal: string
}

export const scalarFile = ({ kind, of: { compare, takes }, operator, left, value, literal }: Comparison): RuleCase => {
  const condition = left ? written(operator, "p", literal) : written(operator, literal, "p")
  const sign = Option.map(compare(value, literal), (s) => (left ? s : -s))
  return {
    text: typeWith(kind, "p", [`${condition} otherwise "m"`], "1"),
    cases: [{ type: "=T", s: `T(${value})` }],
    expect: Option.some(takes(literal) ? [LOADS, Option.exists(sign, RELATIONS[operator] ?? (() => false)) ? accepted(0) : rejected(0, "m")] : refusedWith("rule-invalid")),
    derivation: NOTHING_NEW,
    aims: [pairRow(operator, kind, placeOf(value)), pairRow(operator, "literal", placeOf(literal))],
  }
}

export const comparisons: Iterable<Comparison> = Iterable.flatMap(Record.toEntries(KINDS), ([kind, of]) =>
  Iterable.flatMap(Record.keys(RELATIONS), (operator) =>
    Iterable.flatMap(/^in/.test(operator) ? [true] : [true, false], (left) =>
      Iterable.flatMap(of.values, (value) => Iterable.map(LITERALS, (literal) => ({ kind, of, operator, left, value, literal }))))))
export const scalarFiles: Iterable<RuleCase> = Iterable.map(comparisons, scalarFile)
