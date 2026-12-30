/** The pairs that count: an operator, where its number comes from, and the edge that the number is near to. */
import { Array, Record } from "effect"
import { DECIMALS, FRACTIONS, FLOATS, PLACES } from "./edges.ts"
import { OPERATORS, pairRow, RELATIONS, SOURCES } from "./operators.ts"

const rows = (operators: ReadonlyArray<string>, kind: string, places: ReadonlyArray<string>): ReadonlyArray<string> =>
  Array.flatMap(operators, (operator) => Array.map(places, (place) => pairRow(operator, kind, place)))

const placesOf = (holds: (n: bigint) => boolean): ReadonlyArray<string> => Array.map(Array.filter(PLACES, (p) => Array.some(p.numbers, holds)), (p) => p.name)
const everywhere = placesOf(() => true)
const relations = Record.keys(RELATIONS)

export const PAIR_ROWS: ReadonlyArray<string> = Array.dedupe([
  ...Array.flatMap(Record.toEntries(SOURCES), ([kind, { holds }]) => rows(OPERATORS, kind, placesOf(holds))),
  ...rows(relations, "literal", FRACTIONS),
  ...rows(relations, "Int", [...everywhere, "-0"]),
  ...rows(relations, "UInt64", placesOf((n) => n >= 0n)),
  ...rows(relations, "Decimal", [...everywhere, ...DECIMALS]),
  ...rows(relations, "Float64", [...everywhere, ...FLOATS]),
  // 1.8e308 is no Float32.
  ...rows(relations, "Float32", [...everywhere, ...Array.filter(FLOATS, (f) => !/e308/.test(f))]),
])
