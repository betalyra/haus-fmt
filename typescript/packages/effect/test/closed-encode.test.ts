/**
 * Encoding a closed record of a schema file (spec §15, "Encoding"): a field
 * it doesn't list is `unknown-field` at the field, in every encoder, although
 * Effect's own drops it; an open record leaves it out. As @haus-fmt/haus does
 * (its test/closed-encode.test.ts).
 */
import { describe, expect, it } from "@effect/vitest"
import { Effect, Exit, Option, Redacted, Result, Schema, SchemaTransformation, Stream } from "effect"
import * as Haus from "../src/index.js"
import { compileText, failureOf } from "./support.js"

const { schemas } = compileText(`type Root = closed { a: Int32, b?: Int32 }
type Empty = closed {}
type Open = { a: Int32, in?: Root }
type Case = < Box closed { w: Int32 } | Named Root | Odd closed { "_tag": Int32 } | Pair Root Int32 | Free { w: Int32 } | Wing {} >
type Nested = { list: Array Root, m: Map Root, o: Maybe Root, s?: Secret Root }
type Tree = closed { v: Int32, kids: Array Tree }`)
type Any = Schema.Codec<unknown>

const shown = (e: Haus.HausSchemaError | Haus.HausLimitsError): string => (e._tag === "HausSchemaError" ? `${e.code} ${e.place}` : e._tag)
/** What every encoder gives for `value`: the same outcome of all. */
const everyPath = (schema: Any, value: unknown, codecs: ReadonlyArray<Haus.AnyCodec> = []): string => {
  const reveal = { revealSecrets: true }
  const given = codecs as []
  const effects: ReadonlyArray<Effect.Effect<unknown, Haus.HausSchemaError | Haus.HausLimitsError>> = [
    Haus.encode(schema, ...given)(value, reveal),
    Haus.encode(schema, ...given)(value, { ...reveal, style: "minimised" }),
    Haus.encodeValue(schema, ...given)(value, reveal),
    Haus.toJson(schema, ...given)(value, reveal),
    Haus.toJsonValue(schema, ...given)(value, reveal),
    Stream.runCollect(Haus.encodeStream(schema, ...given)(Stream.make(value), reveal)),
    Stream.runCollect(Haus.encodeJsonLines(schema, ...given)(Stream.make(value), reveal)),
  ]
  // A stream's element is at `$[0]`.
  const outcome = (e: (typeof effects)[number], i: number) => (Exit.isSuccess(Effect.runSyncExit(e)) ? "ok" : i < 5 ? shown(failureOf(e)) : shown(failureOf(e)).replace("$[0]", "$"))
  return [...new Set(effects.map(outcome))].join(" | ")
}

describe("a field a closed record doesn't list", () => {
  it.each<[string, string, unknown, string]>([
    ["beside its fields", "Root", { a: 1, extra: 3 }, "unknown-field $.extra"],
    ["one that is undefined counts as missing", "Root", { a: 1, extra: undefined }, "ok"],
    ["`_tag` is a field like any other", "Root", { _tag: "Root", a: 1 }, "unknown-field $._tag"],
    ["no field at all", "Empty", { x: 1 }, "unknown-field $.x"],
    ["inside an open record", "Open", { a: 1, in: { a: 1, c: 1 } }, "unknown-field $.in.c"],
    ["a record case", "Case", { _tag: "Box", w: 1, h: 2 }, "unknown-field $.h"],
    ["a record case by name", "Case", { _tag: "Named", a: 1, c: 2 }, "unknown-field $.c"],
    ["an argument", "Case", { _tag: "Pair", values: [{ a: 1, c: 2 }, 1] }, "unknown-field $[0].c"],
    ["an item", "Nested", { list: [{ a: 1 }, { a: 1, c: 1 }], m: {}, o: Option.none() }, "unknown-field $.list[1].c"],
    ["a map's value", "Nested", { list: [], m: { k: { a: 1, c: 1 } }, o: Option.none() }, "unknown-field $.m.k.c"],
    ["Some's value", "Nested", { list: [], m: {}, o: Option.some({ a: 1, c: 1 }) }, "unknown-field $.o[0].c"],
    ["inside a Secret: at the secret", "Nested", { list: [], m: {}, o: Option.none(), s: Redacted.make({ a: 1, hunter2: 1 }) }, "invalid-secret $.s"],
    ["a recursive type", "Tree", { v: 1, kids: [{ v: 1, kids: [], up: 1 }] }, "unknown-field $.kids[0].up"],
    ["an open record leaves it out", "Open", { a: 1, extra: 3 }, "ok"],
    ["an open record case leaves it out", "Case", { _tag: "Free", w: 1, extra: 3 }, "ok"],
    ["another case's tag is that error", "Case", { _tag: 5, w: 1, h: 2 }, "cannot-encode $"],
  ])("%s: %s", (_, name, value, want) => expect(everyPath(schemas[name] as Any, value)).toBe(want))

  it("a payload nested beside its tag (it has no schema-based JSON form)", () => {
    const e = failureOf(Haus.encode(schemas.Case as Any)({ _tag: "Odd", value: { _tag: 1, x: 2 } }))
    expect(shown(e)).toBe("unknown-field $.x")
  })

  it("the error's words and its place in the host object; nothing of a secret's fields", () => {
    const value = { list: [], m: {}, o: Option.none() }
    const e = failureOf(Haus.encode(schemas.Nested as Any)({ ...value, o: Option.some({ a: 1, extra: 1 }) }))
    expect(e.message).toBe(`unexpected field "extra" in a closed record\n  at $.o.value.extra`)
    const secret = { ...value, s: Redacted.make({ a: 1, hunter2: 1 }) }
    expect(JSON.stringify(failureOf(Haus.encode(schemas.Nested as Any)(secret, { revealSecrets: true })))).not.toContain("hunter2")
    // Without revealSecrets, the secret is refused, as any is.
    expect(shown(failureOf(Haus.encode(schemas.Nested as Any)(secret)))).toBe("cannot-encode $.s")
  })

  it("what a codec's encode gives is held to it, in both forms of a codec", () => {
    const { schemas } = compileText("type Root = closed { a: Int32 }\ntype Nested = { list: Array Root }")
    const Root = schemas.Root as unknown as Haus.Named<Any, "./main#Root">
    const extra = (a: unknown) => ({ ...(a as object), extra: 1 })
    const pair = Haus.codec(Root, { decode: Result.succeed, encode: (a: unknown) => Result.succeed(extra(a)) })
    const built = Haus.codec(Root, (base) => base.pipe(Schema.decodeTo(Schema.Unknown, SchemaTransformation.transform<unknown, unknown>({ decode: (a) => a, encode: extra }))) as Any)
    const fine = Haus.codec(Root, { decode: Result.succeed, encode: (a: unknown) => Result.succeed({ a: (a as { a: number }).a }) })
    for (const codec of [pair, built]) {
      expect(everyPath(Root, { a: 1 }, [codec])).toBe("unknown-field $.extra")
      expect(everyPath(schemas.Nested as Any, { list: [{ a: 1 }] }, [codec])).toBe("unknown-field $.list[0].extra")
    }
    expect(everyPath(Root, { a: 1, extra: 1 }, [fine])).toBe("ok")
    expect(Effect.runSync(Haus.decode(Root, fine as never)("{ a: 1 }"))).toEqual({ a: 1 })
  })
})
