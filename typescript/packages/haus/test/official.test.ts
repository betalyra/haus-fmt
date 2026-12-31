/**
 * The built-in texts (packages.md §3, core §13.2): the official packages'
 * files byte for byte those of extensions/<name>/, the standard modules'
 * schemas those of spec/std/; their rules load, run their examples, and are
 * handed values without codecs. Their rules themselves are tested by the
 * rules suite (test-suite/rules/, rules-suite.test.ts).
 */
import { readFileSync } from "node:fs"
import { join } from "node:path"
import { describe, expect, it } from "vitest"
import { Codec, Result, Schema, Sources, type HausError } from "../src/haus.js"
import { BBox, geo, LatLng } from "../src/geo.js"
import { money } from "../src/money.js"
import { HttpUrl, net, Url } from "../src/net.js"
import { STD_TIME_SCHEMA, STD_UUID_SCHEMA } from "../src/official-texts.js"
import { loadRules } from "../src/rules/batch.js"

const ROOT = join(import.meta.dirname, "../../../..")
const file = (path: string) => readFileSync(join(ROOT, path), "utf8")

describe("the built-in texts are the files they copy (packages.md §3, core §13.2)", () => {
  for (const [name, pkg] of [["money", money], ["geo", geo], ["net", net]] as const) {
    it(`@haus-fmt/${name}: package.haus and schema.haus byte for byte`, () => {
      expect(pkg.manifest).toBe(file(`extensions/${name}/package.haus`))
      expect(pkg.schema).toBe(file(`extensions/${name}/schema.haus`))
    })
  }
  for (const [name, text] of [["time", STD_TIME_SCHEMA], ["uuid", STD_UUID_SCHEMA]] as const) {
    it(`std/${name}: its schema byte for byte`, () => expect(text).toBe(file(`spec/std/${name}.schema.haus`)))
  }
})

describe("their rules load, and every example passes (rules.md §10)", () => {
  for (const [name, text] of [["@haus-fmt/money", money.schema], ["@haus-fmt/geo", geo.schema], ["@haus-fmt/net", net.schema], ["std/time", STD_TIME_SCHEMA], ["std/uuid", STD_UUID_SCHEMA]] as const) {
    it(name, () => expect(loadRules(text, { runExamples: true }).ok).toBe(true))
  }
})

const ok = <A>(r: Result<A, HausError>): A => {
  if (r._tag === "Failure") throw new Error(r.failure.message)
  return r.success
}

describe("a rule is handed the value without codecs (rules.md §2.3)", () => {
  const point = Codec.make(LatLng, {
    decode: (p) => Result.succeed({ lat: p.values[0], lng: p.values[1] }),
    encode: (p: { readonly lat: number; readonly lng: number }) => Result.succeed({ _tag: "LatLng" as const, values: [p.lat, p.lng] as const }),
  })
  const schema = ok(Schema.compile(ok(Sources.make("v.schema.haus", { "v.schema.haus": "import @haus-fmt/geo (LatLng, BBox)\ntype Root = BBox" }))))

  it("a codec for LatLng doesn't change what BBox's rule sees", () => {
    const withPoints = ok(Schema.withCodec(schema, point))
    const box = ok(Schema.decode(withPoints, BBox)("BBox(LatLng(1, 2), LatLng(3, 4))"))
    expect(box).toEqual({ _tag: "BBox", values: [{ lat: 1, lng: 2 }, { lat: 3, lng: 4 }] })
    expect(ok(Schema.stringify(withPoints, BBox)(box, { style: "compact" }))).toBe("BBox(LatLng(1, 2), LatLng(3, 4))")
    const north = Schema.decode(withPoints, BBox)("BBox(LatLng(5, 2), LatLng(3, 4))")
    expect(north._tag === "Failure" && north.failure).toMatchObject({ code: "rule-rejected", type: "@haus-fmt/geo@1#BBox" })
    // A corner is checked by LatLng's own rule first, at its place.
    const corner = Schema.decode(withPoints, BBox)("BBox(LatLng(91, 2), LatLng(3, 4))")
    expect(corner._tag === "Failure" && corner.failure).toMatchObject({ code: "rule-rejected", type: "@haus-fmt/geo@1#LatLng", path: [0] })
    // Encoding: a box the rule rejects is cannot-encode.
    const written = Schema.stringify(withPoints, BBox)({ _tag: "BBox", values: [{ lat: 5, lng: 2 }, { lat: 3, lng: 4 }] })
    expect(written._tag === "Failure" && written.failure.code).toBe("cannot-encode")
  })
})

describe("@haus-fmt/net is built in: imported by name, its rules checked", () => {
  const schema = ok(Schema.compile(ok(Sources.make("v.schema.haus", { "v.schema.haus": "import @haus-fmt/net (Url, HttpUrl, Email, Ip)\ntype Root = { home: HttpUrl, other: Url, mail: Email, at: Ip }" }))))

  it("decodes a value its rules accept, and rejects one they don't, with the type's id", () => {
    expect(ok(Schema.decode(schema, Url)(`Url("https://example.org/a?b#c")`))).toEqual({ _tag: "Url", values: ["https://example.org/a?b#c"] })
    expect(ok(Schema.decode(schema, Url)(`Url("http:bla")`))).toEqual({ _tag: "Url", values: ["http:bla"] })
    const bad = Schema.decode(schema, Url)(`Url("example.org")`)
    expect(bad._tag === "Failure" && bad.failure).toMatchObject({ code: "rule-rejected", type: "@haus-fmt/net@1#Url" })
    const written = Schema.stringify(schema, Url)({ _tag: "Url", values: ["//example.org"] })
    expect(written._tag === "Failure" && written.failure.code).toBe("cannot-encode")

    expect(ok(Schema.decode(schema, HttpUrl)(`HttpUrl("hTTpS://example.org/a?b#c")`))).toEqual({ _tag: "HttpUrl", values: ["hTTpS://example.org/a?b#c"] })
    for (const s of ["http:bla", "https://", "http://user:pass@example.org/", "javascript:alert(1)"]) {
      const badHttp = Schema.decode(schema, HttpUrl)(`HttpUrl("${s}")`)
      expect(badHttp._tag === "Failure" && badHttp.failure).toMatchObject({ code: "rule-rejected", type: "@haus-fmt/net@1#HttpUrl" })
    }
    const writtenHttp = Schema.stringify(schema, HttpUrl)({ _tag: "HttpUrl", values: ["http:bla"] })
    expect(writtenHttp._tag === "Failure" && writtenHttp.failure.code).toBe("cannot-encode")
  })
})
