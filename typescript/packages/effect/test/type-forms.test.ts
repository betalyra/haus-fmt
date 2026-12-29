/**
 * Types of schema files that Effect's schemas alone don't tell apart (found by the fuzzer's complete lists of types):
 * a case without a payload and one with an empty record, a Maybe inside itself and its other names.
 */
import { describe, expect, it } from "@effect/vitest"
import { canonical, errorCode, parseAll } from "@haus-fmt/haus/internal"
import { Effect, Option, type Schema } from "effect"
import * as Haus from "../src/index.js"
import { compileText, failureOf } from "./support.js"

const typeOf = (schema: string, name: string): Schema.Codec<unknown> => compileText(schema).schemas[name]!
const value = (text: string) => parseAll(text)[0]!
const code = (e: { readonly code?: unknown }) => e.code ?? errorCode(e)

describe("a case with an empty record", () => {
  const T = typeOf("type T = < A {} | B >\n", "T")

  it("takes a record, and is written with it", () => {
    expect(Effect.runSync(Haus.decodeValue(T)(value("A {}")))).toEqual({ _tag: "A" })
    expect(Effect.runSync(Haus.decodeValue(T)(value("A { x: 1 }")))).toEqual({ _tag: "A" })
    expect(canonical(Effect.runSync(Haus.encodeValue(T)({ _tag: "A" })))).toBe("A{}")
    expect(canonical(Effect.runSync(Haus.encodeValue(T)({ _tag: "B" })))).toBe("B")
  })

  it("doesn't take the tag alone; a case without a payload takes no record", () => {
    expect(code(failureOf(Haus.decodeValue(T)(value("A"))))).toBe("wrong-payload")
    expect(code(failureOf(Haus.decodeValue(T)(value("A(1)"))))).toBe("wrong-payload")
    expect(code(failureOf(Haus.decodeValue(T)(value("B {}"))))).toBe("wrong-payload")
  })

  it("closed, and by name", () => {
    const schema = "type Closed = < A closed {} >\ntype E = {}\ntype Named = < A E >\n"
    expect(canonical(Effect.runSync(Haus.encodeValue(typeOf(schema, "Named"))({ _tag: "A" })))).toBe("A{}")
    expect(canonical(Effect.runSync(Haus.encodeValue(typeOf(schema, "Closed"))({ _tag: "A" })))).toBe("A{}")
    expect(code(failureOf(Haus.decodeValue(typeOf(schema, "Closed"))(value("A { x: 1 }"))))).toBe("unknown-field")
    expect(code(failureOf(Haus.decodeValue(typeOf(schema, "Named"))(value("A"))))).toBe("wrong-payload")
  })
})

describe("a Maybe inside itself (spec §16.3)", () => {
  // Every Maybe of the cycle is tagged, whatever name the type is reached by.
  const own: ReadonlyArray<readonly [string, string]> = [
    ["type T = Maybe T\n", "T"],
    ["type T = Maybe T\ntype Used = T\n", "Used"],
    ["type T = Maybe T\ntype Two = T\ntype Used = Two\n", "Used"],
    ["type T a = Maybe (T a)\ntype Used = T Int\n", "Used"],
    ["type T = Maybe U\ntype U = Maybe T\ntype Used = U\n", "Used"],
  ]
  it.each(own)("%s", (schema, name) => {
    const T = typeOf(schema, name)
    expect(JSON.parse(Effect.runSync(Haus.toJson(T)(Option.none())))).toEqual({ _tag: "None" })
    expect(JSON.parse(Effect.runSync(Haus.toJson(T)(Option.some(Option.none()))))).toEqual({ _tag: "Some", value: { _tag: "None" } })
    expect(Effect.runSync(Haus.fromJson(T)(`{"_tag":"None"}`))).toEqual(Option.none())
    expect(code(failureOf(Haus.fromJson(T)("null")))).toBe("type-mismatch")
  })

  it("a Maybe around it uses null", () => {
    for (const schema of ["type T = Maybe T\ntype Used = Maybe T\n", "type T = Maybe T\ntype U = T\ntype Used = Maybe U\n"]) {
      expect(Effect.runSync(Haus.toJson(typeOf(schema, "Used"))(Option.none()))).toBe("null")
    }
  })
})

describe("undefined where a type wants an Any (spec §15)", () => {
  const T = typeOf("type T = { f: Any }\n", "T")
  it("is no value, and not a missing field, unless the field is optional", () => {
    const failure = failureOf(Haus.encodeValue(T)({ f: undefined }))
    expect(`${code(failure)} ${"place" in failure ? failure.place : ""}`).toBe("cannot-encode $.f")
    expect(canonical(Effect.runSync(Haus.encodeValue(typeOf("type O = { f?: Any }\n", "O"))({ f: undefined })))).toBe("{}")
  })
})
