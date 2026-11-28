/**
 * The official packages built in (packages.md §3): their files byte for byte
 * those of extensions/<name>/, and their rules pass the test vectors
 * (extensions/<name>/profiles/<rule>.vectors.haus, packages.md §6).
 */
import { readFileSync } from "node:fs"
import { join } from "node:path"
import { describe, expect, it } from "vitest"
import { Codec, Package, Prelude, Result, Schema, Sources, Type as HausType, type Const, type HausError, type Type } from "../src/haus.js"
import { BBox, geo, LatLng } from "../src/geo.js"
import { Currency, money, Money } from "../src/money.js"
import { uuid, Uuid } from "../src/uuid.js"
import { canonical, checkText, formatPath, HausRuleRejectedError, parseAll, type Value } from "../src/index.js"

const EXTENSIONS = join(import.meta.dirname, "../../../../extensions")
const file = (name: string, path: string) => readFileSync(join(EXTENSIONS, name, path), "utf8")

describe("the built-in packages are the files of extensions/ (packages.md §3)", () => {
  for (const [name, pkg] of [["money", money], ["geo", geo], ["uuid", uuid]] as const) {
    it(`@haus-fmt/${name}: package.haus and schema.haus byte for byte`, () => {
      expect(pkg.manifest).toBe(file(name, "package.haus"))
      expect(pkg.schema).toBe(file(name, "schema.haus"))
    })
  }
})

const ok = <A>(r: Result<A, HausError>): A => {
  if (r._tag === "Failure") throw new Error(r.failure.message)
  return r.success
}

const SCHEMA = `import @haus-fmt/money (Money, Currency)
import @haus-fmt/geo (LatLng, BBox)
import @haus-fmt/uuid (Uuid)
type All = { m: Money, c: Currency, l: LatLng, b: BBox, u: Uuid }
type Money1 = Money
type Currency1 = Currency
type LatLng1 = LatLng
type BBox1 = BBox
type Uuid1 = Uuid`

const compile = (...packages: readonly Package[]) =>
  ok(Schema.compile(packages.reduce((s, p) => Sources.withPackage(s, p), ok(Sources.make("v.schema.haus", { "v.schema.haus": SCHEMA })))))

const HANDLES: Readonly<Record<string, Type>> = { Money, Currency, LatLng, BBox, Uuid }

/** A codec that accepts every value of its type (looser than any rule). */
const accepting = (type: Type) => Codec.make(type, { decode: (a: unknown) => Result.succeed(a), encode: (b: unknown) => Result.succeed(b) })

/** A codec that accepts every value of its type and gives a host value of another form: the default one in a wrapper. */
const reshaping = (type: Type) =>
  Codec.make(type, {
    decode: (a: unknown): Result<unknown, string> => Result.succeed({ wrapped: a }),
    encode: (b: unknown) => (typeof b === "object" && b !== null && "wrapped" in b ? Result.succeed(b.wrapped) : Result.fail("not a wrapped value")),
  })

/** `schema` with a codec of `make` for each type named in the vector's list `names`. */
const withCodecs = (schema: Schema, names: Value, make: (type: Type) => Codec<string, unknown, unknown, unknown>): Schema<{}, unknown> =>
  names.kind === "array" ? names.items.reduce<Schema<{}, unknown>>((acc, t) => ok(Schema.withCodec(acc, make(HANDLES[text(t)]!))), schema) : schema

const field = (v: Value, key: string): Value | undefined => (v.kind === "record" ? v.fields.get(key) : undefined)
const text = (v: Value | undefined): string => (v?.kind === "string" ? v.value : "")

for (const [name, rule] of [["money", "iso"], ["geo", "wgs84"], ["uuid", "rfc9562"]] as const) {
  describe(`the rule ${rule} of @haus-fmt/${name}: its vectors`, () => {
    const vectors = parseAll(file(name, `profiles/${rule}.vectors.haus`))
    const schema = compile()
    const shapeOnly = compile(Package.shapeOnly(name === "money" ? money : name === "geo" ? geo : uuid))
    for (const v of vectors) {
      if (v.kind !== "variant") throw new Error("a vector is Accept { … } or Reject { … }")
      const fields = v.args[0]!
      const type = HANDLES[text(field(fields, "type"))]!
      const value = text(field(fields, "value"))
      const note = text(field(fields, "note"))
      it(`${v.tag} ${type.name}: ${value}${note ? ` (${note})` : ""}`, () => {
        // Checking only (checkText, its rules on by default) accepts and rejects as decoding does, at the same place, with the same code.
        const errors = checkText(schema, `${type.name}1`, value).issues.filter((i) => i.severity === "error")
        // The schema file alone: the official packages' rules, built in, are checked too.
        expect(checkText(schema.file, `${type.name}1`, value).issues.filter((i) => i.severity === "error")).toEqual(errors)
        if (v.tag === "Accept") {
          expect(errors, canonical(v)).toEqual([])
          const output = text(field(fields, "output")) || value
          const decoded = ok(Schema.decode(schema, type)(value))
          expect(ok(Schema.stringify(schema, type)(decoded, { style: "compact" }))).toBe(output)
          // Codecs that give the types named host values of another form don't change what the rules see (packages.md §6).
          const reshaped = field(fields, "reshaped")
          if (reshaped !== undefined) {
            const s = withCodecs(schema, reshaped, reshaping)
            const again = ok(Schema.decode(s, type)(value))
            expect(ok(Schema.stringify(s, type)(again, { style: "compact" })), canonical(v)).toBe(output)
          }
          return
        }
        // The shape is valid, and the rule rejects it: rule-rejected, naming the rule and a type of its package.
        expect(Schema.decode(shapeOnly, type)(value)._tag).toBe("Success")
        expect(checkText(shapeOnly, `${type.name}1`, value).issues.filter((i) => i.severity === "error")).toEqual([])
        const rejected = Schema.decode(schema, type)(value)
        if (rejected._tag !== "Failure" || !(rejected.failure instanceof HausRuleRejectedError)) throw new Error(`expected rule-rejected, got ${JSON.stringify(rejected)}`)
        const failure = rejected.failure
        expect(failure.code).toBe("rule-rejected")
        expect(failure.rule).toBe(rule)
        expect(failure.type.startsWith(`@haus-fmt/${name}@1#`), failure.type).toBe(true)
        expect(failure.toJSON()).toMatchObject({ code: "rule-rejected", type: failure.type, rule, path: formatPath(failure.path) })
        expect(errors.map((i) => [i.code, i.path, i.type, i.rule]), canonical(v)).toEqual([["rule-rejected", formatPath(failure.path), failure.type, rule]])
        // A looser codec of the application's doesn't change that (spec §13.4): the same error.
        const looser = field(fields, "looser")
        if (looser !== undefined) {
          const again = Schema.decode(withCodecs(schema, looser, accepting), type)(value)
          expect(again._tag === "Failure" && again.failure, canonical(v)).toEqual(rejected._tag === "Failure" && rejected.failure)
        }
      })
    }
  })
}

describe("a rule is handed the value without codecs (packages.md §6)", () => {
  const point = Codec.make(LatLng, {
    decode: (p) => Result.succeed({ lat: p.values[0], lng: p.values[1] }),
    encode: (p: { readonly lat: number; readonly lng: number }) => Result.succeed({ _tag: "LatLng" as const, values: [p.lat, p.lng] as const }),
  })

  it("a codec for LatLng doesn't change what BBox's rule sees", () => {
    const schema = ok(Schema.withCodec(compile(), point))
    const box = ok(Schema.decode(schema, BBox)("BBox(LatLng(1, 2), LatLng(3, 4))"))
    expect(box).toEqual({ _tag: "BBox", values: [{ lat: 1, lng: 2 }, { lat: 3, lng: 4 }] })
    expect(ok(Schema.stringify(schema, BBox)(box, { style: "compact" }))).toBe("BBox(LatLng(1, 2), LatLng(3, 4))")
    const north = Schema.decode(schema, BBox)("BBox(LatLng(5, 2), LatLng(3, 4))")
    expect(north._tag === "Failure" && north.failure.code).toBe("rule-rejected")
    // Encoding: a box the rule rejects is cannot-encode.
    const written = Schema.stringify(schema, BBox)({ _tag: "BBox", values: [{ lat: 5, lng: 2 }, { lat: 3, lng: 4 }] })
    expect(written._tag === "Failure" && written.failure.code).toBe("cannot-encode")
  })

  it("Maybe, Map and Secret reach a rule as the plain library decodes them, also with codecs", () => {
    const seen: unknown[] = []
    const acme = ok(Package.make({
      manifest: `{ name: "@acme/box", version: "1.0.0", rules: { "Box": "box" } }`,
      schema: `type Box = { a: Maybe Int, m: Map Int, s: Secret String }`,
      rules: { Box: (v: unknown) => (seen.push(v), Result.void) },
    }))
    const sources = Sources.withPackage(ok(Sources.make("b.schema.haus", { "b.schema.haus": `import @acme/box (Box)\ntype Root = Box` })), acme)
    const schema = ok(Schema.compile(sources))
    const Root = HausType.make<Const<unknown>, "b#Root">("b#Root")
    const text = `{ a: Some(1), m: { x: 2 }, s: "hidden" }`
    ok(Schema.decode(schema, Root)(text))
    // A codec for an inner type: the rule still sees the value without it.
    const ints = Codec.make(Prelude.Int, { decode: (n) => Result.succeed(Number(n)), encode: (n: number) => Result.succeed(BigInt(n)) })
    ok(Schema.decode(ok(Schema.withCodec(schema, ints)), Root)(text))
    expect(seen).toHaveLength(2)
    for (const v of seen) {
      const box = v as { readonly a: unknown; readonly m: unknown; readonly s: { expose(): unknown } }
      expect(box.a).toEqual({ _tag: "Some", value: 1n })
      expect(box.m).toEqual(new Map([["x", 2n]]))
      expect(box.s.expose()).toBe("hidden")
    }
  })
})
