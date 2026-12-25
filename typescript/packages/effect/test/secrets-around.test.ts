/**
 * Errors around a secret (spec §15): where a type holds a `Secret`, a value it doesn't accept may be that secret, its
 * wrapper forgotten. The error names the kind of the value only.
 */
import { describe, expect, it } from "@effect/vitest"
import { Effect, Option, type Schema } from "effect"
import * as Haus from "../src/index.js"
import { compileText } from "./support.js"

const TYPES = [
  "Secret String", "Maybe (Secret String)", "Array (Secret Int)", "Map (Secret String)", "{ k: Secret String }", "Result (Secret Int) (Secret Int)",
  "closed < A (Secret String) | B >", "< A (Secret String) | B { k: Secret Int } >", "Secret (Map Int)", "Maybe (Maybe (Secret Int))", "P (Secret Int)",
]
const VALUES = [
  `"SKX"`, `Skx`, `Skx(1)`, `Some(Skx("SKX"))`, `Some("SKX", 1)`, `None("SKX")`, `A("SKX", 1)`, `B("SKX")`, `B { k: "SKX" }`, `["SKX"]`, `[Skx]`, `{ k: Skx }`,
  `Ok("SKX")`, `Err(Skx)`, `987123`, `Some(987123)`, `x"beef"`, `Some(["SKX"])`,
]
const JSON_TEXTS = [`"SKX"`, `987123`, `["SKX"]`, `{"k":"SKX"}`, `{"_tag":"SKX"}`, `{"_tag":"A","values":["SKX","SKX"]}`, `{"_tag":"Some","value":"SKX"}`, `{"v":"SKX"}`]
const HOSTS = ["SKX", 987123, 987123n, ["SKX"], { k: "SKX" }, { _tag: "SKX" }, { _tag: "A", values: ["SKX"] }, Option.some("SKX"), { x: "SKX" }, { v: "SKX" }, { _tag: "B", k: "SKX" }]

describe("an error around a secret shows nothing of the value", () => {
  it.each(TYPES)("%s", (type) => {
    const { schemas } = compileText(`type P a = { v: a, w?: Array a }\ntype T = ${type}\n`)
    const T = schemas["T"]! as Schema.Codec<never>
    const shows = (input: unknown, run: Effect.Effect<unknown, { readonly message: string }>) => {
      const e = Effect.runSync(Effect.exit(run))
      if (e._tag === "Success") return
      const error = Effect.runSync(Effect.flip(run))
      expect(`${error.message} ${JSON.stringify(error)}`, `${type} given ${String(input)}`).not.toMatch(/skx|987123|beef/i)
    }
    for (const text of VALUES) shows(text, Haus.decode(T)(text))
    for (const json of JSON_TEXTS) shows(json, Haus.fromJson(T)(json))
    for (const host of HOSTS) {
      shows(host, Haus.encode(T)(host as never))
      shows(host, Haus.encode(T)(host as never, { revealSecrets: true }))
      shows(host, Haus.toJson(T)(host as never))
    }
  })
})
