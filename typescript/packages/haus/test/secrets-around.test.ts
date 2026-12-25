/**
 * Errors around a secret (spec §15, "Secrets"): where a type holds a `Secret`, a value it doesn't accept may be that
 * secret, its wrapper forgotten. Every reader, checker and encoder names the kind of the value only.
 */
import { describe, expect, it } from "vitest"
import { checkText, compileSchemaFile, errorJson, h, parse } from "../src/index.js"

const TYPES = [
  "Secret String", "Maybe (Secret String)", "Array (Secret Int)", "Map (Array (Secret Int))", "{ k: Secret String }", "closed { k: Secret Int }",
  "Result (Secret Int) (Secret Int)", "closed < A (Secret String) | B >", "< A (Secret String) | B { k: Secret Int } >", "Secret (Map Int)", "Maybe (Maybe (Secret Int))", "P (Secret Int)",
]
const TEXTS = [
  `"SKX"`, `Skx`, `Skx(1)`, `Some(Skx("SKX"))`, `Some("SKX", 1)`, `None("SKX")`, `A("SKX", 1)`, `B("SKX")`, `B { k: "SKX" }`, `["SKX"]`, `[Skx]`, `{ k: Skx }`,
  `Ok("SKX")`, `Err(Skx)`, `987123`, `Some(987123)`, `x"beef"`, `Some(["SKX"])`,
]
const JSON_TEXTS = [
  `"SKX"`, `987123`, `["SKX"]`, `{"k":"SKX"}`, `{"k":["SKX"]}`, `{"_tag":"SKX"}`, `{"_tag":"A","value":["SKX"]}`, `{"_tag":"A","values":["SKX","SKX"]}`,
  `{"_tag":"B","k":"SKX"}`, `{"_tag":"Some","value":"SKX"}`, `{"_tag":"Err","value":"SKX"}`, `{"v":"SKX"}`, `[["SKX"]]`, `{"x":"SKX"}`,
]
const HOSTS = [
  "SKX", 987123, 987123n, ["SKX"], { k: "SKX" }, { _tag: "SKX" }, { _tag: "A", values: ["SKX"] }, { _tag: "Some", value: "SKX" }, new Map([["x", "SKX"]]),
  new Map([["x", ["SKX"]]]), { v: "SKX" }, { _tag: "B", k: "SKX" },
]

/** What an error of `f` says, in its message and in its JSON form; nothing when it succeeds. */
const said = (f: () => unknown): string => {
  try {
    f()
    return ""
  } catch (e) {
    return `${(e as Error).message} ${JSON.stringify(errorJson(e))}`
  }
}

describe("an error around a secret shows nothing of the value", () => {
  it.each(TYPES)("%s", (type) => {
    const { file, schemas } = compileSchemaFile(`type P a = { v: a, w?: Array a }\ntype T = ${type}\n`)
    const T = schemas["T"]!
    const shows = (what: string, input: unknown, text: string) => expect(text, `${what} ${String(input)}`).not.toMatch(/skx|987123|beef/i)
    for (const text of TEXTS) {
      shows("parse", text, said(() => h.parse(T, text)))
      shows("decode", text, said(() => h.decode(T, parse(text))))
      shows("check", text, JSON.stringify(checkText(file, "T", text).issues))
    }
    for (const json of JSON_TEXTS) shows("JSON", json, said(() => h.fromJson(T, json)))
    for (const host of HOSTS) {
      for (const limits of [{}, { revealSecrets: true }]) {
        shows("encode", host, said(() => h.encode(T, host, limits)))
        shows("stringify", host, said(() => h.stringify(T, host, limits)))
        shows("toJson", host, said(() => h.toJson(T, host, limits)))
      }
    }
  })

  it("the kind of the value is named", () => {
    const { schemas } = compileSchemaFile("type T = Maybe (Secret String)\n")
    expect(said(() => h.parse(schemas["T"]!, `"SKX"`))).toContain("found a string (the type holds a Secret: the value is not shown)")
    expect(said(() => h.encode(schemas["T"]!, "SKX"))).toContain("got a string (the type holds a Secret: the value is not shown)")
  })
})
