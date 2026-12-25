/** `Secret a`, `Any` and attributes (spec §14, §15), and the `#haus` directive (§10). */
import { format, inspect } from "node:util"
import { describe, expect, it } from "vitest"
import {
  canonical, checkData, compileSchemaFile, deprecation, equals, hoverAt, hoverContext, hoverMarkdown, hoverText, MAX_ERRORS, parse, parseAll,
  arr, num, parseSchemaFile, parseWithLocations, rec, schemaDeclarations, Secret, str, StreamReader, variant, withoutAttributes, type HausSchemaFileError, type RecordType, type Value, type VariantType,
} from "../src/index.js"
import * as h from "../src/schema.js"

const SECRET = "hunter2-ZQXJ9WVK"

/** The error a call throws. */
const thrown = (f: () => unknown): Error => {
  try {
    f()
  } catch (e) {
    return e as Error
  }
  throw new Error("expected an error")
}

/** No part of the secret: not the whole, not a piece of 4 characters or more. */
const expectNoPartOf = (secret: string, text: string) => {
  for (let i = 0; i + 4 <= secret.length; i++) expect(text).not.toContain(secret.slice(i, i + 4))
}

describe("Secret", () => {
  it("hides its value when printed, logged, inspected or converted to JSON", () => {
    const s = new Secret(SECRET)
    expect(String(s)).toBe("<redacted>")
    expect(`${s}`).toBe("<redacted>")
    expect(s.toString()).toBe("<redacted>")
    expect(JSON.stringify({ key: s })).toBe('{"key":"<redacted>"}')
    expect(inspect(s)).toBe("Secret(<redacted>)")
    expect(inspect({ nested: [s] }, { depth: 10 })).not.toContain(SECRET)
    expect(Object.keys(s)).toEqual([])
    expect({ ...s }).toEqual({})
    expect(Object.prototype.toString.call(s)).toBe("[object Secret]")
  })

  it("hides its value wherever it is held, from every way the host shows or copies a value", () => {
    const text = "sk-ZQXJ9WVK"
    const secret = h.Secret.make(text)
    class Holder {
      readonly #hidden: unknown
      constructor(readonly shown: unknown) {
        this.#hidden = shown
      }
      same = () => this.#hidden === this.shown
    }
    const held: readonly unknown[] = [
      secret, [[secret]], { a: { b: { c: { d: secret } } } }, new Map([[secret, secret]]), new Set([secret]), new Holder(secret),
      new Error("failed", { cause: secret }), Object.create(secret), Promise.resolve(secret), h.Secret.make({ deep: [text] }),
    ]
    const shown: ReadonlyArray<(v: unknown) => unknown> = [
      (v) => v, (v) => String(v), (v) => `${v as string}`, (v) => JSON.stringify(v), (v) => ({ ...(v as object) }), (v) => Object.assign({}, v), (v) => structuredClone(v),
      (v) => format("%s %o %O %j", v, v, v, v), (v) => Reflect.ownKeys(v as object), (v) => Object.getOwnPropertyDescriptors(v),
    ]
    for (const v of held) {
      for (const show of shown) {
        let out: unknown
        try {
          out = show(v)
        } catch (e) {
          out = e
        }
        for (const customInspect of [true, false]) expect(inspect(out, { depth: 12, showHidden: true, customInspect })).not.toContain("ZQXJ")
        if (typeof out === "string") expect(out).not.toContain("ZQXJ")
      }
    }
  })

  it("gives the value out only through expose()", () => {
    expect(new Secret(SECRET).expose()).toBe(SECRET)
    expect(Secret.make(42n).expose()).toBe(42n)
    expect(h.Secret.make("x")).toBeInstanceOf(Secret)
    expect(h.Secret.is(h.Secret.make("x"))).toBe(true)
    expect(h.Secret.is("x")).toBe(false)
  })

  it("decodes what its type decodes, and encodes it back unchanged with revealSecrets only (spec §15)", () => {
    const Config = h.Record({ key: h.Secret(h.String), pin: h.Optional(h.Secret(h.Int)) })
    const config = h.parse(Config, `{ key: "${SECRET}", pin: 1234 }`)
    expect(config.key).toBeInstanceOf(Secret)
    expect(config.key.expose()).toBe(SECRET)
    expect(config.pin?.expose()).toBe(1234n)
    const reveal = { style: "compact", revealSecrets: true } as const
    expect(h.stringify(Config, config, reveal)).toBe(`{ key: "${SECRET}", pin: 1234 }`)
    expect(h.stringify(Config, { key: h.Secret.make("new") }, reveal)).toBe('{ key: "new" }')
    // Without the option, refused at the secret, in an error that doesn't show it; on every path.
    for (const style of ["compact", "minimised", "pretty"] as const) {
      const e = thrown(() => h.stringify(Config, config, { style }))
      expect(e).toMatchObject({ code: "cannot-encode", path: ["key"] })
      expect(e.message).not.toContain(SECRET)
    }
    expect(() => h.toJson(Config, config)).toThrow(expect.objectContaining({ code: "cannot-encode" }))
  })

  it("leaves the value out of decode errors: only the place and the type", () => {
    const cases: [h.AnySchema, string][] = [
      [h.Record({ key: h.Secret(h.Int) }), `{ key: "${SECRET}" }`],
      [h.Record({ key: h.Secret(h.String) }), "{ key: 98765432 }"],
      [h.Record({ key: h.Secret(h.UInt8) }), "{ key: 9876543210 }"],
      [h.Record({ key: h.Secret(h.Array(h.Int)) }), `{ key: [1, "${SECRET}"] }`],
      [h.Record({ key: h.Secret(h.Map(h.Int)) }), `{ key: { "${SECRET}": "x" } }`],
      [h.Record({ key: h.Secret(h.Record({ a: h.Int }, { closed: true })) }), `{ key: { a: 1, ${SECRET.replace("-", "_").toLowerCase()}: 2 } }`],
      [h.Record({ key: h.Secret(h.Variant({ A: h.Unit })) }), `{ key: Hunter2Zqxj }`],
      [h.Record({ key: h.Secret(h.Date) }), `{ key: Date("${SECRET}") }`],
      [h.Record({ key: h.Secret(h.Decimal) }), `{ key: x"${"ab".repeat(8)}" }`],
    ]
    for (const [schema, text] of cases) {
      const e = thrown(() => h.parse(schema, text))
      expect(e).toBeInstanceOf(h.HausDecodeError)
      const err = e as h.HausDecodeError
      expect(err.path).toEqual(["key"])
      expect(err.message).toMatch(/^expected .* \(a Secret: the value is not shown\) at \$\.key$/)
      for (const secret of [SECRET, SECRET.replace("-", "_").toLowerCase(), "98765432", "9876543210", "Hunter2Zqxj", "abababab"]) {
        expectNoPartOf(secret, err.message)
      }
    }
  })

  it("leaves the value out of Standard Schema issues", () => {
    const result = h.Record({ key: h.Secret(h.Int) })["~standard"].validate(`{ key: "${SECRET}" }`)
    expect("issues" in result && result.issues).toBeTruthy()
    expectNoPartOf(SECRET, JSON.stringify(result))
  })

  it("leaves the value out of encode errors", () => {
    const Config = h.Record({ key: h.Secret(h.UInt8) })
    const wrong = thrown(() => h.encode(Config, { key: h.Secret.make(98765432) }, { revealSecrets: true }))
    expect(wrong).toBeInstanceOf(h.HausEncodeError)
    expect(wrong).toMatchObject({ code: "invalid-secret" })
    expect(wrong.message).toBe("expected UInt8 (a Secret: the value is not shown) at $.key")
    // A bare value where a Secret belongs: not quoted either.
    const bare = thrown(() => h.encode(h.Record({ key: h.Secret(h.String) }), { key: SECRET } as never))
    expect(bare.message).toBe("expected a Secret (Secret.make(…)), got string at $.key")
  })

  it("comes from Secret in schema files", () => {
    const { schemas } = compileSchemaFile(`type Root = { key: Secret String, keys: Array (Secret Int) }`)
    const root = h.parse(schemas.Root!, `{ key: "${SECRET}", keys: [1, 2] }`) as { key: Secret<string>; keys: Secret<bigint>[] }
    expect(root.key.expose()).toBe(SECRET)
    expect(root.keys.map((k) => k.expose())).toEqual([1n, 2n])
    expect(JSON.stringify(root)).toBe('{"key":"<redacted>","keys":["<redacted>","<redacted>"]}')
    const e = thrown(() => h.parse(schemas.Root!, `{ key: "a", keys: [1, "${SECRET}"] }`))
    expect(e.message).toBe("expected Int (a Secret: the value is not shown) at $.keys[1]")
  })
})

describe("Any", () => {
  const texts = ["1", "0x10", "-0", '"text"', 'x"00ff"', '[1, "a", None]', "{ b: 1, a: [Some({ c: 19.90 })] }", 'Invoice { total: 19.90, lines: [Line(1, "A1")] }']

  it("decodes to the parsed value, unchanged, and encodes it back", () => {
    for (const text of texts) {
      const value = parse(text)
      const decoded = h.decode(h.Any, value)
      expect(decoded).toBe(value)
      expect(equals(h.encode(h.Any, decoded), value)).toBe(true)
      expect(canonical(h.parse(h.Any, text))).toBe(canonical(value))
    }
  })

  it("round-trips through a schema file", () => {
    const { schemas } = compileSchemaFile(`type Root = { kind: String, payload: Any }`)
    const text = '{ kind: "x", payload: Order { id: 0xFF, total: 19.90, tags: [A, B("c")] } }'
    const root = h.parse(schemas.Root!, text) as { payload: Value }
    expect(root.payload.kind).toBe("variant")
    expect(h.stringify(schemas.Root!, root, { style: "compact" })).toBe('{ kind: "x", payload: Order { id: 255, total: 19.90, tags: [A, B("c")] } }')
  })

  it("checks a value before writing it: a value, within the limits", () => {
    const notValues: unknown[] = [
      { kind: "number", text: "1" },
      { kind: "variant", tag: "lower", args: [] },
      { kind: "record", fields: { a: 1 } },
      { kind: "array", items: [{ kind: "nope" }] },
      "plain string",
      undefined,
    ]
    for (const value of notValues) expect(() => h.encode(h.Any, value as Value)).toThrow(expect.objectContaining({ code: "cannot-encode" }))
    // A value parsed with larger limits is checked against the encoder's (spec §7).
    expect(() => h.encode(h.Any, parse("1e99999", { maxExponent: 99999 }))).toThrow(expect.objectContaining({ code: "exponent-too-large" }))
    const deep: Value = parse(`${"[".repeat(300)}1${"]".repeat(300)}`, { maxDepth: 300 })
    expect(() => h.encode(h.Any, deep)).toThrow(/deeper than 256 levels/)
  })

  it("writes a value built in code back as it is: its numbers are normalized when it is built", () => {
    const n = (text: string) => h.encode(h.Any, num(text))
    expect(n("1E5")).toEqual(parse("1e5"))
    expect(n("1e+05")).toEqual(parse("1e5"))
    expect(n("0xFF")).toEqual(parse("255"))
    expect(n("1_000.50")).toEqual(parse("1000.50"))
    expect(n("-0")).toEqual(parse("-0"))
    const value = rec({ a: arr([str("a")]), b: num("1E2") })
    expect(h.encode(h.Any, value)).toBe(value)
    expect(h.stringify(h.Any, value, { style: "compact" })).toBe('{ a: ["a"], b: 1e2 }')
  })

  it("encodes every value the parser produced again, under the same limits", () => {
    // 829 hex digits, the most a hex literal may have: 999 decimal digits, written in decimal.
    const hex = "0x" + "f".repeat(829)
    const big = parse(hex)
    expect(big.kind === "number" && big.text.length).toBe(999)
    expect(h.encode(h.Any, big)).toBe(big)
    expect(h.stringify(h.Any, big)).toBe((16n ** 829n - 1n).toString())
    expect(h.encode(h.Any, parse("-0x" + "f".repeat(829)))).toEqual(parse("-0x" + "F".repeat(829)))
    // Raised limits: parsed with them, encoded with them.
    const limits = { maxNumberLength: 3000, maxExponent: 9000, maxStringLength: 10 }
    for (const text of ["1".repeat(2500), "0x" + "f".repeat(2000), "1e9000", '"0123456789"']) {
      const value = parse(text, limits)
      expect(h.encode(h.Any, value, limits)).toBe(value)
      expect(h.parse(h.Any, text, limits)).toEqual(value)
    }
    expect(() => h.encode(h.Any, parse("1e9000", limits))).toThrow(/exponent larger than 6144/)
    expect(() => h.encode(h.Any, parse("1".repeat(2500), limits))).toThrow(/number literal longer than 1000/)
    expect(() => h.encode(h.Any, parse('"0123456789"'), { maxStringLength: 9 })).toThrow(/string longer than 9/)
    expect(() => h.parse(h.Any, "1e9000")).toThrow(/exponent larger/)
    // Lowered limits: a hex literal has at most as many hex digits as fit in decimal.
    const small = { maxNumberLength: 20 }
    const fits = parse("0xFFFFFFFFFFFFFFF", small)
    expect(h.encode(h.Any, fits, small)).toBe(fits)
    expect(() => parse("0xFFFFFFFFFFFFFFFF", small)).toThrow(/more than 15 hex digits/)
    // Integers are written in decimal: one longer than the limit can't be written for that reader.
    expect(h.stringify(h.Any, fits, small)).toBe("1152921504606846975")
    expect(h.stringify(h.Int, 10n ** 19n, small)).toBe("10000000000000000000")
    expect(() => h.stringify(h.Int, 10n ** 20n, small)).toThrow(/number literal longer than 20/)
    expect(h.stringify(h.Int, 2n ** 72n - 1n)).toBe("4722366482869645213695")
    // Decimal takes the same literals and limits.
    expect(h.encode(h.Decimal, "1E5" as h.Infer<typeof h.Decimal>)).toEqual({ kind: "number", text: "1e5" })
    expect(h.encode(h.Decimal, "1".repeat(2500) as h.Infer<typeof h.Decimal>, limits)).toEqual({ kind: "number", text: "1".repeat(2500) })
    expect(() => h.encode(h.Decimal, "1".repeat(2500) as h.Infer<typeof h.Decimal>)).toThrow(/longer than 1000/)
  })

  // A DAG of depth 64 would expand to 2^64 nodes: the node limit (spec §7)
  // ends it before any work, its shared parts counted once each.
  const shared = (depth: number): Value => {
    let v: Value = num("1")
    for (let i = 0; i < depth; i++) v = arr([v, v])
    return v
  }

  it("bounds the work for values that share parts: the node limit", () => {
    expect(() => h.encode(h.Any, shared(64))).toThrow(expect.objectContaining({ code: "too-many-nodes", path: [] }))
    // 2^11 - 1 nodes: within a limit of that many, and not one fewer.
    expect(h.encode(h.Any, shared(10), { maxNodes: 2047 }).kind).toBe("array")
    expect(() => h.encode(h.Any, shared(10), { maxNodes: 2046 })).toThrow(expect.objectContaining({ code: "too-many-nodes" }))
    expect(() => h.stringify(h.Any, shared(10), { maxNodes: 2046 })).toThrow(expect.objectContaining({ code: "too-many-nodes" }))
  })

  it("bounds the work for values that share parts: the step budget", () => {
    expect(() => h.encode(h.Any, shared(10), { maxSteps: 1000 })).toThrow(/encode budget of 1000 steps exceeded/)
    expect(h.encode(h.Any, shared(10), { maxSteps: 4096 }).kind).toBe("array")
  })
})

describe("attributes", () => {
  const schema = `
    // A client.
    @deprecated("use Customer")
    type Client = { id: Int, @deprecated("use email") mail?: String, email?: String }
    type Shape = < Circle { r: Float64 } | @deprecated Square { side: Float64 } >
    type Base = { @deprecated("gone") old?: Int }
    type Person = { ...Base, name: String }
    type Kinds = < ...Shape | Dot >
    @since("2.0") type Later = { @example(1, [True], { a: "b" }) n: Int }`

  it("are kept for tools on definitions, fields and cases, also through spreads", () => {
    const file = parseSchemaFile(schema)
    const client = file.definition("Client")!
    expect(deprecation(client.attributes)).toBe("use Customer")
    expect(client.doc).toBe("A client.")
    expect(client.source.startsWith("// A client.\n    @deprecated(")).toBe(true)
    const body = (name: string) => file.definition(name)!.template.body
    const fields = (name: string) => (body(name) as RecordType).fields
    expect(deprecation(fields("Client").find((f) => f.key === "mail")!.attributes)).toBe("use email")
    expect(deprecation(fields("Client").find((f) => f.key === "email")!.attributes)).toBeUndefined()
    expect(deprecation(fields("Person").find((f) => f.key === "old")!.attributes)).toBe("gone")
    const cases = (body("Kinds") as VariantType).cases
    expect(deprecation(cases.find((c) => c.tag === "Square")!.attributes)).toBe("")
    const later = file.definition("Later")!
    expect(later.attributes.map((a) => a.name)).toEqual(["since"])
  })

  it("warn about attributes this version doesn't define", () => {
    const file = parseSchemaFile(schema)
    expect(file.warnings.map((w) => [w.message.split(":")[0], schema.slice(w.offset, w.end), w.line])).toEqual([
      ["unknown attribute @since", '@since("2.0")', 9],
      ["unknown attribute @example", '@example(1, [True], { a: "b" })', 9],
    ])
    expect(parseSchemaFile(`@deprecated type A = Int`).warnings).toEqual([])
  })

  it("warnings are placed in one pass over the file: in order, by code points, after line breaks of each kind", () => {
    const text = `\ufeff@a type A = Int // 😀\r\n/* 😀 */ @b type B = { @c x: Int, "😀": A, @d y: Int }\n\n@e type C = Int`
    expect(parseSchemaFile(text).warnings.map((w) => [w.message.slice(18, 20), w.offset, w.line, w.column])).toEqual([
      ["@a", text.indexOf("@a"), 1, 2],
      ["@b", text.indexOf("@b"), 2, 9],
      ["@c", text.indexOf("@c"), 2, 23],
      ["@d", text.indexOf("@d"), 2, 42],
      ["@e", text.indexOf("@e"), 4, 1],
    ])
    // Counting lines from the start for each warning took 12 s.
    const many = Array.from({ length: 20_000 }, (_, i) => `@since("1") type T${i} = Int`).join("\n")
    const start = performance.now()
    const { warnings } = parseSchemaFile(many)
    expect(performance.now() - start).toBeLessThan(3000)
    expect([warnings.length, warnings.at(-1)!.line, warnings.at(-1)!.column]).toEqual([20_000, 20_000, 1])
  })

  it("texts of a schema file in its errors and warnings are escaped and cut at 40 characters (spec §9.2)", () => {
    const messageOf = (text: string): string => {
      try {
        return parseSchemaFile(text).warnings.map((w) => w.message).join("\n")
      } catch (e) {
        return (e as HausSchemaFileError).reason
      }
    }
    const long = "x".repeat(100)
    const hostile = "a\\u{1B}[2J\\u{202E}\\u{2028}\\u{9B}"
    expect(messageOf(`type A = { "${hostile}": Int, "${hostile}": Int }`)).toBe(`field "${hostile}" appears twice`)
    expect(messageOf(`@deprecated("${hostile}") type Old = Int\ntype A = Old`)).toBe(`Old is deprecated: ${hostile}`)
    expect(messageOf(`@deprecated("${long}") type Old = Int\ntype A = Old`)).toBe(`Old is deprecated: ${"x".repeat(39)}…`)
    for (const text of [
      `type A = { ${long}: Int, ${long}: Int }`, `type A = < T${long} | T${long} >`, `type A = B${long}`, `type A = { a: ${long} }`, `type A${long} = Int\ntype A${long} = Int`, `type A${long} a = Array a\ntype B = A${long}`,
      `type A ${long} ${long} = Int`, `type A = { ...B${long} }`, `type B${long} = Int\ntype A = { ...B${long} }`, `type A${long} = { ...A${long} }`, `type A${long} = A${long}`, `@${long} type A = Int`, `@deprecated type D${long} = Int\ntype A = D${long}`,
      `import std/${long} (A)`, `import ./${long} (A)`, `import std/time (A${long})`, `import std/uuid (A${long})`, `import @a/${long}@1.2 (A)`, `type T${long} a = < X (T${long} (Array a)) >`, `type S${long} = Stream Int\ntype A = { s: S${long} }`,
      `type A = < T${long} { _tag: Int } >`, `type A = { ...${long} }`, `type A${long} ${Array.from({ length: 50 }, (_, i) => `p${i}`).join(" ")} = Int\ntype B = A${long}`,
    ]) {
      const message = messageOf(text)
      expect(message, text.slice(0, 60)).not.toBe("")
      expect(message).not.toContain("x".repeat(40))
      expect(message.length).toBeLessThan(320)
    }
  })

  it("accept an attribute this version doesn't define as it is, even twice", () => {
    const text = `type A = { @since("1.2") @since("1.3") x: Int }`
    const file = parseSchemaFile(text)
    const [field] = (file.definition("A")!.template.body as RecordType).fields
    expect(field!.attributes).toEqual([
      { name: "since", args: [{ kind: "string", value: "1.2" }] },
      { name: "since", args: [{ kind: "string", value: "1.3" }] },
    ])
    expect(file.warnings.map((w) => [w.kind, text.slice(w.offset, w.end)])).toEqual([
      ["unknown-attribute", '@since("1.2")'],
      ["unknown-attribute", '@since("1.3")'],
    ])
    // Also when the arguments differ from anything this version would take.
    expect(() => parseSchemaFile(`@since(1) @since(True, [2]) type B = < @x @x X >`)).not.toThrow()
  })

  it("warn at each use of a deprecated type, once per place", () => {
    const text = [
      `import ./old (Legacy)`,
      `@deprecated("use Customer") type Client = { id: Int }`,
      `type Order = { client: Client, others: Array (Maybe Client), legacy: Legacy }`,
      `type Big = { ...Order, n: Int }`,
      `type Bigger = { ...Big, more: Client }`,
      `type Event = < Placed { by: Client } | Gone >`,
      `type All = < ...Event | Other >`,
      `@deprecated type Older = { client: Client }`,
      `type Pair a = { a: a }`,
      `type Uses = Pair Client`,
      `type Spread = { ...Client }`,
    ].join("\n")
    const resolver = { resolve: () => ({ key: "old", id: "old", text: `@deprecated type Legacy = Int` }) }
    const file = parseSchemaFile(text, { resolver })
    expect(file.warnings.map((w) => [w.kind, w.line, text.slice(w.offset, w.end), w.message])).toEqual([
      ["deprecated", 3, "Client", "Client is deprecated: use Customer"],
      ["deprecated", 3, "Client", "Client is deprecated: use Customer"],
      ["deprecated", 3, "Legacy", "Legacy is deprecated"],
      ["deprecated", 5, "Client", "Client is deprecated: use Customer"],
      ["deprecated", 6, "Client", "Client is deprecated: use Customer"],
      ["deprecated", 10, "Client", "Client is deprecated: use Customer"],
      ["deprecated", 11, "Client", "Client is deprecated: use Customer"],
    ])
    // Warnings are in source order, unknown attributes among them.
    const mixed = parseSchemaFile(`@deprecated type A = Int\ntype B = { @since("2") b: A }`).warnings
    expect(mixed.map((w) => w.kind)).toEqual(["unknown-attribute", "deprecated"])
  })

  it("warn about a record case with no schema-based JSON form (no-json-form), without failing", () => {
    const text = [
      `type Rec = { _tag: Int32 }`,
      `type Alias = Rec`,
      `type Box a = { _args: a }`,
      `type Base = { _tag: String }`,
      `type E = < Inline { _tag: Int32 } | Paren ({ _args: Int32 }) | Named Rec | Aliased Alias | Applied (Box Int32) | Spread { ...Base } | Fine { tag: Int32 } | Pos Int32 Rec >`,
      `type F = < ...E | Other >`,
      `type G a = < Gen { _tag: a } >`,
      `type H = G Int32`,
      `type I = G String`,
    ].join("\n")
    const file = parseSchemaFile(text)
    expect(file.warnings.map((w) => [w.kind, w.line, text.slice(w.offset, w.end)])).toEqual([
      ["no-json-form", 5, "Inline"],
      ["no-json-form", 5, "Paren"],
      ["no-json-form", 5, "Named"],
      ["no-json-form", 5, "Aliased"],
      ["no-json-form", 5, "Applied"],
      ["no-json-form", 5, "Spread"],
      ["no-json-form", 7, "Gen"],
    ])
    expect(file.warnings[0]!.message).toBe("Inline has no schema-based JSON form: its record has a field named _tag, which that form uses itself. Rename the field, or use self-describing JSON")
    expect(file.warnings[1]!.message).toMatch(/field named _args/)
    // Only cases written in this file: an imported one is warned about in its own file.
    const resolver = { resolve: () => ({ key: "other", id: "other", text: `type V = < X { _tag: Int32 } >` }) }
    expect(parseSchemaFile(`import ./other (V)\ntype W = < ...V | Y >`, { resolver }).warnings).toEqual([])
    // A field anywhere else, or a type parameter's record, is fine.
    expect(parseSchemaFile(`type A = { _tag: Int32 }\ntype B c = < C (Array A) | D c >\ntype K = B A`).warnings).toEqual([])
  })

  it("are rejected where they are malformed", () => {
    const rejected: [string, RegExp][] = [
      [`type A = { @deprecated(1) x: Int }`, /@deprecated takes no argument or one string/],
      [`@deprecated("a", "b") type A = Int`, /@deprecated takes no argument or one string/],
      [`type A = { @deprecated @deprecated("x") x: Int }`, /@deprecated appears twice/],
      [`type A = { @deprecated ("x") x: Int }`, /no space is allowed between @deprecated and '\('/],
      [`type A = { @deprecated/* */("x") x: Int }`, /no space is allowed/],
      [`type B = { x: Int }\ntype A = { @deprecated ...B }`, /can't be put on a spread/],
      [`type B = < X >\ntype A = < @deprecated ...B >`, /can't be put on a spread/],
      [`@deprecated import std/time (Date)`, /a type definition after the attribute/],
      [`type A = { @deprecated }`, /a field name after the attribute/],
      [`type A = { @deprecated() x: Int }`, /needs at least one value/],
      [`type A = { @deprecated("x" x: Int }`, /expected ',' or '\)'/],
      [`type A = { @Deprecated x: Int }`, /expected an attribute name/],
      [`type A = { @example([1, ) x: Int }`, /expected a value/],
    ]
    for (const [text, message] of rejected) expect(() => parseSchemaFile(text), text).toThrow(message)
    // Comments and a trailing comma between the arguments are fine.
    expect(() => parseSchemaFile(`type A = { @example(1, /* two */ 2,) x: Int }`)).not.toThrow()
  })

  it("don't change decoding", () => {
    const text = `{ id: 1, mail: "a@b.c" }`
    const withAttributes = compileSchemaFile(schema).schemas.Client!
    const stripped = withoutAttributes(schema)
    expect(stripped).not.toContain("@")
    expect(stripped.length).toBe(schema.length)
    expect(h.parse(compileSchemaFile(stripped).schemas.Client!, text)).toEqual(h.parse(withAttributes, text))
  })

  it("become JSDoc @deprecated in declarations", () => {
    const d = schemaDeclarations(parseSchemaFile(schema))
    expect(d).toContain(" * @deprecated use Customer\n */\nexport type Client<H$ = {}> = ")
    expect(d).toContain(`/** @deprecated use email */ readonly mail?: h$.Host<H$, "prelude#String", string>`)
    expect(d).toContain('/** @deprecated */ readonly _tag: "Square"')
    expect(d).toContain(`/** @deprecated gone */ readonly old?: h$.Host<H$, "prelude#Int", bigint>`)
    expect(schemaDeclarations(parseSchemaFile(`type L = closed < A | @deprecated("*/ no") B >`))).toContain('"A" | /** @deprecated *\\/ no */ "B"')
  })

  it("make checkData hint at deprecated fields and tags the data uses", () => {
    const issues = (type: string, data: string) =>
      checkData(parseSchemaFile(schema), type, parseWithLocations(data)).map((i) => `${i.severity} ${data.slice(i.start, i.end)}: ${i.message}`)
    expect(issues("Client", `{ id: 1, mail: "a" }`)).toEqual(["hint mail: mail is deprecated: use email"])
    expect(issues("Client", `{ id: 1, email: "a" }`)).toEqual([])
    expect(issues("Shape", `Square { side: 1 }`)).toEqual(["hint Square: Square is deprecated"])
    expect(issues("Kinds", `Square { side: 1 }`)).toEqual(["hint Square: Square is deprecated"])
    expect(issues("Person", `{ name: "a", old: 1 }`)).toEqual(["hint old: old is deprecated: gone"])
  })
})

describe("Secret and Any in tools", () => {
  const schema = `type Root = { name: String, key: Secret String, pin?: Secret Int, extra: Any, keys: Secret (Map Int) }`
  const file = parseSchemaFile(schema)

  it("declare Secret<T> and Value", () => {
    const d = schemaDeclarations(file)
    expect(d).toContain(
      `readonly key: h$.Secret<h$.Host<H$, "prelude#String", string>>; readonly pin?: h$.Secret<h$.Host<H$, "prelude#Int", bigint>>; readonly extra: h$.Host<H$, "prelude#Any", h$.Value>; readonly keys: h$.Secret<ReadonlyMap<string, h$.Host<H$, "prelude#Int", bigint>>>`,
    )
  })

  it("checkData masks values inside a Secret", () => {
    const data = `{ name: "a", key: 98765432, pin: "${SECRET}", extra: Whatever(1), keys: { "${SECRET}": "x", ok: 1 } }`
    const issues = checkData(file, "Root", parseWithLocations(data))
    expect(issues.map((i) => `${i.severity} ${data.slice(i.start, i.end).slice(0, 8)}: ${i.message}`)).toEqual([
      "error 98765432: expected String (a Secret: the value is not shown)",
      `error "${SECRET.slice(0, 7)}: expected Int (a Secret: the value is not shown)`,
      `error { "${SECRET.slice(0, 5)}: expected Map Int (a Secret: the value is not shown)`,
    ])
    for (const i of issues) expectNoPartOf(SECRET, i.message), expectNoPartOf("98765432", i.message)
  })

  it("hover masks values inside a Secret also after more errors than a check reports", () => {
    const file = parseSchemaFile("type Root = { a: Array Int, k: { deep: Secret { pin: Int } } }")
    const data = `{ a: [${`"x", `.repeat(MAX_ERRORS + 1)}], k: { deep: { pin: 1234 } } }`
    const info = hoverAt(hoverContext(data, { file, type: "Root" }), data.indexOf("1234"))!
    expect(info.secret).toBe(true)
    expect(hoverText(info) + hoverMarkdown(info)).not.toContain("1234")
  })

  it("hover masks values inside a Secret", () => {
    const data = `{ name: "a", key: "${SECRET}", pin: 1234567, extra: 1, keys: { a: 7 } }`
    const ctx = hoverContext(data, { file, type: "Root" })
    const key = hoverAt(ctx, data.indexOf(SECRET))!
    expect(key.secret).toBe(true)
    expect(key.schema?.type).toBe("Secret String")
    expect(hoverMarkdown(key)).not.toContain("character")
    expect(hoverMarkdown(key)).toContain("**secret** (the value is not shown)")
    const pin = hoverAt(ctx, data.indexOf("1234567"))!
    expect(pin.note).toBeUndefined()
    expect(pin.inferred).toBeUndefined()
    for (const text of [hoverMarkdown(pin), hoverText(pin)]) expect(text).not.toContain("1234567")
    // Inside a secret, also below the value the schema names.
    const inner = hoverAt(ctx, data.indexOf("7 }"))!
    expect(inner.secret).toBe(true)
    expect(hoverMarkdown(inner)).not.toContain("number 7")
    // The key itself.
    expect(hoverAt(ctx, data.indexOf("key"))!.secret).toBe(true)
    expect(hoverAt(ctx, data.indexOf("name"))!.secret).toBeUndefined()
  })
})

describe("#haus version directive (spec §10)", () => {
  const message = /needs a newer version of haus/

  it("is reported as needing a newer version", () => {
    expect(() => parse("#haus 2\n{ a: 1 }")).toThrow(message)
    expect(() => parseAll("#haus 2\n{ a: 1 }")).toThrow(message)
    expect(() => parseAll("﻿#haus 2\n1")).toThrow(message)
    expect(() => parseWithLocations("#haus")).toThrow(message)
  })

  it("is reported by the stream reader too", () => {
    const reader = new StreamReader()
    expect(() => {
      reader.push("﻿#haus 2\n1,")
      reader.end()
    }).toThrow(message)
  })

  it("is still an error, and other # stay ordinary syntax errors", () => {
    expect(() => parseAll("#hello")).toThrow(/expected a value, found '#'/)
    expect(() => parseAll("1,\n#haus 2")).toThrow(/expected a value, found '#'/)
    expect(() => parseAll(" #haus 2")).toThrow(/expected a value, found '#'/)
  })
})

describe("raw values are checked like the parser counts them (spec §7, §9.8)", () => {
  it("counts Tag { … } as one nesting level, so any parsed value re-encodes", () => {
    const text = "T{a:".repeat(255) + "1" + "}".repeat(255)
    const value = h.parse(h.Any, text)
    expect(canonical(h.encode(h.Any, value))).toBe(canonical(parse(text)))
  })

  it("rejects an empty container nested deeper than the parser allows", () => {
    // 257 levels, an empty array innermost: constructors refuse it, an encoder with the default limits too.
    let deep: Value = arr([])
    for (let i = 0; i < 255; i++) deep = arr([deep])
    expect(() => arr([deep])).toThrow(expect.objectContaining({ code: "nesting-too-deep" }))
    const parsed = parse(`${"[".repeat(257)}${"]".repeat(257)}`, { maxDepth: 257 })
    expect(() => h.encode(h.Any, parsed)).toThrow(h.HausEncodeError)
  })

  it("rejects an unknown value whose tag the variant lists", () => {
    const Shape = h.OpenVariant({ Circle: h.Record({ r: h.Float64 }) })
    expect(() => h.encode(Shape, { _tag: "@unknown", tag: "Circle", value: variant("Circle", [num("1")]) } as never)).toThrow(h.HausEncodeError)
    expect(canonical(h.encode(Shape, { _tag: "@unknown", tag: "Square", value: variant("Square") } as never))).toBe("Square")
  })
})
