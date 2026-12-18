/**
 * Encoding errors point into the host object: `path` and the end of the
 * message name the place in the value given to the encoder
 * (`$.order.items[3].price`, an Option's content as `.value`, a payload's
 * arguments as `.values[1]`, a positional argument by its field), wherever the
 * error is found: by Effect's encoder, by the conversion to haus after it, or
 * by a type's rule on the value written. `place` (and the JSON form's `path`)
 * is the place in the haus value written, as spec §17 and every binding
 * report it: the same, but where the host object has a level of its own.
 */
import { describe, expect, it } from "@effect/vitest"
import { BigDecimal, Effect, Option, Schema, SchemaIssue, SchemaTransformation, Stream } from "effect"
import { arr, formatPath, str } from "@haus-fmt/haus/internal"
import * as Haus from "../src/index.js"
import { money } from "../src/money.js"
import { compileText } from "./support.js"

type Failure = { readonly _tag: string; readonly code: string; readonly message: string; readonly path?: ReadonlyArray<string | number>; readonly place?: string }

/** The error of encoding `value`, which must fail. */
const failure = <A>(encode: (value: A) => Effect.Effect<unknown, unknown, never>, value: unknown): Failure =>
  Effect.runSync(Effect.flip(encode(value as A))) as Failure

/** The code, the place in the host object (`path`, which the message ends with) and the place in the haus value. */
const at = (e: Failure & { readonly index?: number }) => {
  const path = formatPath(e.path ?? [])
  const host = e.index === undefined ? path : `$[${e.index}]${path.slice(1)}`
  expect(e.message.endsWith(`\n  at ${host}`), e.message).toBe(e.path !== undefined)
  return [e.code, host, e.place]
}

const Item = Schema.Struct({ price: Schema.Finite, tags: Schema.Array(Schema.String) })
const Root = Schema.Struct({
  order: Schema.Struct({
    items: Schema.Array(Item),
    extra: Schema.Record(Schema.String, Haus.Float32),
    note: Schema.Option(Schema.Struct({ f: Haus.Float32, s: Schema.String })),
    shape: Schema.Union([Schema.TaggedStruct("Circle", { r: Haus.Float32 }), Schema.TaggedStruct("Square", { s: Haus.Float32 })]),
    pos: Haus.Positional(Schema.TaggedStruct("Point", { x: Haus.Float32, y: Haus.Float32 })),
    any: Schema.Option(Haus.Any),
    open: Haus.OpenUnion([Schema.TaggedStruct("A", {})]),
    raw: Schema.Unknown,
  }),
})
type Order = (typeof Root.Type)["order"]
const good: Order = {
  items: [{ price: 1, tags: [] }],
  extra: { a: 1 },
  note: Option.none(),
  shape: { _tag: "Circle", r: 1 },
  pos: { _tag: "Point", x: 1, y: 2 },
  any: Option.none(),
  open: { _tag: "A" },
  raw: null,
}
const encodeRoot = (value: unknown) => Haus.encode(Root)(value as typeof Root.Type, { limits: { maxStringLength: 10 } })
const withOrder = (order: Partial<Record<keyof Order, unknown>>) => ({ order: { ...good, ...order } })

describe("encoding errors name their place in the host object", () => {
  it("the value encodes", () => {
    expect(Effect.runSync(Effect.exit(encodeRoot({ order: good })))._tag).toBe("Success")
  })

  it.each([
    // Found by Effect's encoder.
    ["a record field", { items: [...Array(3).fill(good.items[0]), { price: "x", tags: [] }] }, "$.order.items[3].price", "$.order.items[3].price"],
    ["an array element", { items: [{ price: 1, tags: ["a", 3] }] }, "$.order.items[0].tags[1]", "$.order.items[0].tags[1]"],
    ["a map value", { extra: { a: 1, b: "x" } }, "$.order.extra.b", "$.order.extra.b"],
    ["an Option's content", { note: Option.some({ f: 1, s: 2 }) }, "$.order.note.value.s", "$.order.note[0].s"],
    ["a variant's field", { shape: { _tag: "Square", s: "x" } }, "$.order.shape.s", "$.order.shape.s"],
    ["a positional argument", { pos: { _tag: "Point", x: 1, y: "x" } }, "$.order.pos.y", "$.order.pos[1]"],
    // Found by the conversion to haus (a Float32 too large, a string with no UTF-8 form, beyond the limits).
    ["a record field", { items: [{ price: 1, tags: ["\ud800"] }] }, "$.order.items[0].tags[0]", "$.order.items[0].tags[0]"],
    ["a map value", { extra: { a: 1, b: 1e39 } }, "$.order.extra.b", "$.order.extra.b"],
    ["an Option's content", { note: Option.some({ f: 1e39, s: "" }) }, "$.order.note.value.f", "$.order.note[0].f"],
    ["an Option's content", { note: Option.some({ f: 1, s: "\ud800" }) }, "$.order.note.value.s", "$.order.note[0].s"],
    ["a variant's field", { shape: { _tag: "Square", s: 1e39 } }, "$.order.shape.s", "$.order.shape.s"],
    ["a positional argument", { pos: { _tag: "Point", x: 1, y: 1e39 } }, "$.order.pos.y", "$.order.pos[1]"],
    // Inside a haus Value (Haus.Any, an Unknown's value), the place in that value.
    ["a haus Value in an Option", { any: Option.some(arr([str("x".repeat(20))])) }, "$.order.any.value[0]", "$.order.any[0][0]"],
    ["an Unknown's value", { open: { _tag: "@unknown", tag: "B", value: arr([str("x".repeat(20))]) } }, "$.order.open.value[0]", "$.order.open[0]"],
    // Below Schema.Unknown, where the schema says nothing: plain data.
    ["plain data", { raw: { deep: [{ s: "ok" }, { s: "x".repeat(20) }] } }, "$.order.raw.deep[1].s", "$.order.raw.deep[1].s"],
    ["plain data", { raw: [Option.some("x".repeat(20))] }, "$.order.raw[0].value", "$.order.raw[0][0]"],
    ["plain data", { raw: { _tag: "Wrap", inner: "x".repeat(20) } }, "$.order.raw.inner", "$.order.raw.inner"],
  ])("%s: %j", (_, order, host, place) => {
    const e = failure(encodeRoot, withOrder(order))
    expect(e._tag).toBe("HausSchemaError")
    expect(at(e).slice(1)).toEqual([host, place])
  })

  it("`path` is the place in the host object as keys; the JSON form has the place in the haus value and the message without the path", () => {
    const e = failure(encodeRoot, withOrder({ pos: { _tag: "Point", x: 1, y: 1e39 } }))
    expect([e.path, e.place]).toEqual([["order", "pos", "y"], "$.order.pos[1]"])
    expect(e.message).toBe("1e+39 is too large for Float32\n  at $.order.pos.y")
    expect(Haus.errorJson(e)).toEqual({
      code: "cannot-encode",
      message: "1e+39 is too large for Float32",
      path: "$.order.pos[1]",
      hint: expect.any(String),
      docs: "https://haus-fmt.org/docs/errors#cannot-encode",
    })
  })

  it("with several problems, the first one found", () => {
    const e = failure(encodeRoot, withOrder({ items: [{ price: 1, tags: [] }, { price: "x", tags: [] }, { price: "y", tags: [] }] }))
    expect(at(e)).toEqual(["cannot-encode", "$.order.items[1].price", "$.order.items[1].price"])
  })

  it("a stream item's places start with its index, in the message too", () => {
    const S = Schema.Struct({ price: Schema.Finite, sizes: Schema.Array(Schema.Option(Haus.Float32)) })
    const values = Stream.make(...Array(3).fill({ price: 1, sizes: [] }), { price: 1, sizes: [Option.some(1e39)] })
    const e = Effect.runSync(Effect.flip(Stream.runCollect(Haus.encodeStream(S)(values)))) as Failure & { readonly index?: number }
    expect([...at(e), e.index, e.path]).toEqual(["cannot-encode", "$[3].sizes[0].value", "$[3].sizes[0][0]", 3, ["sizes", 0, "value"]])
    expect(Haus.errorJson(e)).toMatchObject({ message: "1e+39 is too large for Float32", path: "$[3].sizes[0][0]", index: 3 })
  })

  it("the README's example", () => {
    const Order = Schema.Struct({ items: Schema.Array(Schema.Struct({ price: Schema.Finite })), note: Schema.Option(Schema.Struct({ weight: Haus.Float32 })) })
    const error = failure(Haus.encode(Order), { items: [{ price: 1 }, { price: "2" }], note: Option.none() })
    expect(error.message).toBe("Expected number\n  at $.items[1].price")
    const big = failure(Haus.encode(Order), { items: [], note: Option.some({ weight: 1e39 }) })
    expect([big.message, big.path, big.place]).toEqual(["1e+39 is too large for Float32\n  at $.note.value.weight", ["note", "value", "weight"], "$.note[0].weight"])
  })

  it("the error at the root has no place in its message", () => {
    const e = failure((v: number) => Haus.encode(Haus.Float32)(v), 1e39)
    expect([e.place, e.path, e.message]).toEqual(["$", undefined, "1e+39 is too large for Float32"])
  })
})

describe("schema files: Maybe, variants, rules and codecs", () => {
  const { schemas } = compileText(`import @haus-fmt/money (Money)
type Root = { order: Order }
type Order = { lines: Array Line, s: Maybe Item, v: Shape, n: < Wrap { _tag: Float32 } > }
type Line = { total: Money, note: Maybe Money }
type Item = { price: Float32 }
type Shape = < Circle { r: Float32 } | Pt Float32 Float32 >`)
  const R = schemas.Root as Schema.Codec<unknown>
  const line = { total: { _tag: "Money", values: ["1", "EUR"] }, note: Option.none() }
  const ok = { lines: [line], s: Option.none(), v: { _tag: "Circle", r: 1 }, n: { _tag: "Wrap", value: { _tag: 1 } } }
  const encodeR = (value: unknown) => Haus.encode(R)(value)
  const withOrder = (order: object) => ({ order: { ...ok, ...order } })

  it("the value encodes", () => {
    expect(Effect.runSync(Effect.exit(encodeR({ order: ok })))._tag).toBe("Success")
  })

  it.each([
    ["Maybe's content", { s: Option.some({ price: 1e39 }) }, "$.order.s.value.price", "$.order.s[0].price"],
    ["Maybe's content", { s: Option.some({ price: "x" }) }, "$.order.s.value.price", "$.order.s[0].price"],
    ["a record case's field", { v: { _tag: "Circle", r: 1e39 } }, "$.order.v.r", "$.order.v.r"],
    ["a positional case's argument", { v: { _tag: "Pt", values: [1, 1e39] } }, "$.order.v.values[1]", "$.order.v[1]"],
    ["a positional case's argument", { v: { _tag: "Pt", values: [1, "x"] } }, "$.order.v.values[1]", "$.order.v[1]"],
    ["a payload with a field _tag", { n: { _tag: "Wrap", value: { _tag: 1e39 } } }, "$.order.n.value._tag", "$.order.n._tag"],
    ["a payload with a field _tag", { n: { _tag: "Wrap", value: { _tag: "x" } } }, "$.order.n.value._tag", "$.order.n._tag"],
    // A type's rule, on the value written.
    ["a rule's place inside its type", { lines: [line, { ...line, note: Option.some({ _tag: "Money", values: ["1", "eur"] }) }] }, "$.order.lines[1].note.value.values[1]", "$.order.lines[1].note[0][1]"],
    ["a rule's rejection, at its type", { lines: [line, { ...line, total: { _tag: "Money", values: ["1", "Eur"] } }] }, "$.order.lines[1].total.values[1]", "$.order.lines[1].total[1]"],
  ])("%s: %j", (_, order, host, place) => {
    expect(at(failure(encodeR, withOrder(order)))).toEqual(["cannot-encode", host, place])
  })

  it("a type's rule finds what was written inside it isn't of its schema: the place inside, in the host object", () => {
    // `Code` (any tag) writes a string that is no tag as a string; only `Pair`'s rule, which reads its value, finds it.
    const { schemas } = compileText(`type Code = < >
type Pair = closed < Pair Int32 Code >
  by "this shop"
  where Pair(n, _): n >= 1 otherwise "at least 1"
  ok Pair(1, A)
  bad Pair(0, A)
type Shelf = < Shelf { slot: Pair } >
type Root = { p: Maybe Shelf, q: Array Pair }`)
    const encode = (value: unknown) => Haus.encode(schemas.Root as Schema.Codec<unknown>)(value)
    const pair = (n: number, c: string) => ({ _tag: "Pair", values: [n, c] })
    const ok = { p: Option.some({ _tag: "Shelf", slot: pair(1, "A") }), q: [pair(1, "B")] }
    expect(Effect.runSync(Effect.exit(encode(ok)))._tag).toBe("Success")
    expect(at(failure(encode, { ...ok, p: Option.some({ _tag: "Shelf", slot: pair(1, "a") }) }))).toEqual(["cannot-encode", "$.p.value.slot.values[1]", "$.p[0].slot[1]"])
    expect(at(failure(encode, { ...ok, q: [pair(1, "B"), pair(1, "b")] }))).toEqual(["cannot-encode", "$.q[1].values[1]", "$.q[1][1]"])
    expect(at(failure(encode, { ...ok, q: [pair(1, "B"), pair(0, "B")] }))).toEqual(["cannot-encode", "$.q[1]", "$.q[1]"])
  })

  it("a codec's value: down to it in the host object, inside it in the form the codec writes", () => {
    type Money = { readonly _tag: "Money"; readonly values: readonly [string, string] }
    const Money = compileText(money.schema, { id: "@haus-fmt/money@1" }).schemas.Money as unknown as Haus.Named<Schema.Codec<Money>, "@haus-fmt/money@1#Money">
    const Cents = Schema.Struct({ minor: Schema.BigInt, currency: Schema.String })
    const cents = Haus.codec(Money, (base) =>
      base.pipe(Schema.decodeTo(Cents, SchemaTransformation.transformEffect({
        decode: ({ values: [text, currency] }) => Effect.succeed({ minor: BigDecimal.scale(BigDecimal.fromStringUnsafe(text), 2).value, currency }),
        encode: ({ minor, currency }) =>
          minor < 0n
            ? Effect.fail(new SchemaIssue.InvalidValue({ message: "no negative amounts" }))
            : Effect.succeed({ _tag: "Money" as const, values: [String(minor), currency] as const }),
      }))))
    const Root = R as unknown as Haus.Named<Schema.Codec<unknown>, "app#Root", never, "app#Root" | "@haus-fmt/money@1#Money">
    const encode = (value: unknown) => Haus.encode(Root, cents)(value as never)
    const centsLine = { total: { minor: 100n, currency: "EUR" }, note: Option.none() }
    expect(Effect.runSync(Effect.exit(encode({ order: { ...ok, lines: [centsLine] } })))._tag).toBe("Success")
    // The codec's value fails a rule: inside it, the place in what the codec wrote.
    expect(at(failure(encode, { order: { ...ok, lines: [centsLine, { ...centsLine, note: Option.some({ minor: 1n, currency: "eur" }) }] } })))
      .toEqual(["cannot-encode", "$.order.lines[1].note.value.values[1]", "$.order.lines[1].note[0][1]"])
    // The codec's field of the wrong type: Effect's encoder finds it in the host object (the haus value has no place for it).
    expect(at(failure(encode, { order: { ...ok, lines: [centsLine, { ...centsLine, total: { minor: "1", currency: "EUR" } }] } })))
      .toEqual(["cannot-encode", "$.order.lines[1].total.minor", "$.order.lines[1].total.minor"])
    // The codec refuses the value: at the codec's value.
    expect(at(failure(encode, { order: { ...ok, lines: [centsLine, { ...centsLine, total: { minor: -1n, currency: "EUR" } }] } })))
      .toEqual(["cannot-encode", "$.order.lines[1].total", "$.order.lines[1].total"])
  })
})
