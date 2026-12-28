/** Smaller texts to try: first the text of each smaller value, then the text without a part of it. Each is shorter, so shrinking ends. */
import { Array, Option, Order, pipe } from "effect"
import { parseJ, smallerJ, writeJ } from "../../../src/json-gen.ts"
import { smaller } from "../../../src/smaller-values.ts"
import { canonical, parseAll } from "../../../../typescript/packages/haus/dist/index.js"
import { cutText } from "../core/shrink.ts"

const shorter = (text: string, values: Iterable<string>): ReadonlyArray<string> =>
  pipe([...Array.sort(Array.fromIterable(values), Order.mapInput(Order.Number, (t: string) => t.length)), ...cutText(text)], Array.filter((t) => t.length < text.length), Array.dedupe)

const single = Option.liftThrowable((text: string) => {
  const [value, ...more] = parseAll(text)
  return more.length === 0 ? Option.fromUndefinedOr(value) : Option.none()
})

/** The value of a haus text that has one. */
export const valueOf = (text: string) => Option.flatten(single(text))

export const smallerHaus = (text: string): ReadonlyArray<string> =>
  shorter(text, Option.match(valueOf(text), { onNone: () => [], onSome: (v) => Array.map([v, ...smaller(v)], canonical) }))

export const smallerJson = (text: string): ReadonlyArray<string> =>
  shorter(text, Option.match(Option.fromUndefinedOr(parseJ(text)), { onNone: () => [], onSome: (j) => Array.map([j, ...smallerJ(j)], (x) => writeJ(x)) }))
