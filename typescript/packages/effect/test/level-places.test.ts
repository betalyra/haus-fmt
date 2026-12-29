/**
 * A payload that lists `_tag` has a level in Effect's form that haus doesn't:
 * `{ _tag: "Odd", value: { _tag: 1 } }`. The data may have an unlisted field
 * `value` too, so which of the two a path means is the schema's to say, not
 * the data's (found by the differential fuzzer, seeds 70001 and 420006). So it
 * is for the arguments' level, `values`.
 */
import { describe, expect, it } from "@effect/vitest"
import { parse } from "@haus-fmt/haus/internal"
import { Effect, Exit, type Schema } from "effect"
import * as Haus from "../src/index.js"
import { compileText } from "./support.js"

const { schemas } = compileText(`
type Odd = < Odd { _tag: Int32, x?: { y: Int32 } } | Even >
type R = { x: Int32 }
type Pos = < Pos R | Two R R >
type Fields = < Fields { value: R, values: Array Int32 } >
type Deep = { a: Array (Maybe Odd), m: Map Pos }
`)

const placeOf = (type: string, text: string): string | undefined => {
  const exit = Effect.runSyncExit(Effect.flip(Haus.decodeValue(schemas[type] as Schema.Codec<unknown>)(parse(text))))
  if (Exit.isFailure(exit)) throw new Error(String(exit.cause))
  const { place } = exit.value as { readonly place?: string }
  return place
}

describe("places where the data has a field named like Effect's own level", () => {
  it.each([
    ["Odd", `Odd{_tag:A}`, "$._tag"],
    ["Odd", `Odd{_tag:A,value:1}`, "$._tag"],
    ["Odd", `Odd{_tag:1,value:{x:1},x:{y:A}}`, "$.x.y"],
    ["Odd", `Odd{value:1}`, "$"],
    ["Pos", `Pos{x:A}`, "$.x"],
    ["Pos", `Pos{x:A,values:[1]}`, "$.x"],
    ["Pos", `Pos{x:A,value:1}`, "$.x"],
    ["Pos", `Two({x:1},{x:A,values:1})`, "$[1].x"],
    ["Fields", `Fields{value:{x:A},values:[]}`, "$.value.x"],
    ["Fields", `Fields{value:{x:1},values:[1,A]}`, "$.values[1]"],
    ["Deep", `{a:[None,Some(Odd{_tag:A,value:1})],m:{}}`, "$.a[1][0]._tag"],
    ["Deep", `{a:[],m:{k:Pos{values:1,x:A}}}`, "$.m.k.x"],
  ])("%s: %s", (type, text, place) => {
    expect(placeOf(type, text)).toBe(place)
  })
})
