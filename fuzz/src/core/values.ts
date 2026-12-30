/** The values that a runner prints in the suite's JSON encoding (test-suite/README.md), in one form. */
import { Array, Formatter, Option, Order, pipe, Predicate, Record, Schema } from "effect"

const parse = Schema.decodeUnknownOption(Schema.fromJsonString(Schema.Unknown))

/**
 * The value with the keys of its objects in order, which a runner may print in any. None for what the encoding never
 * has: a number, true, false or null stand in it as texts and tags, so a bare one is the runner's own mistake.
 */
const sorted = (x: unknown): Option.Option<unknown> => {
  if (Predicate.isString(x)) return Option.some(x)
  if (Array.isArray(x)) return Option.all(Array.map(x, sorted))
  if (!Predicate.isObject(x)) return Option.none()
  return pipe(
    Record.toEntries(x),
    Array.sort(Order.mapInput(Order.String, ([key]: readonly [string, unknown]) => key)),
    Array.map(([key, value]) => Option.map(sorted(value), (v) => [key, v] as const)),
    Option.all,
    Option.map(Record.fromEntries),
  )
}

/** The values as one text: equal texts are equal values. */
export const valuesText = (json: string): Option.Option<string> =>
  pipe(parse(json), Option.filter(Array.isArray), Option.flatMap(sorted), Option.map((values) => Formatter.formatJson(values)))

/** A JSON array of strings, as one text. */
export const stringsText = (json: string): Option.Option<string> =>
  pipe(parse(json), Option.filter(Schema.is(Schema.Array(Schema.String))), Option.map((texts) => Formatter.formatJson(texts)))
