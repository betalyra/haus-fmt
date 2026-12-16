/**
 * The rule language in schema files, end to end (spec/rules.md): a rule in an
 * application's own schema and in a package's, checked by every decoder
 * (haus text, a parsed value, schema-based JSON, check-only), `rule-rejected`
 * at the type's place inside records, arrays and nested variants, before the
 * type's codec, `cannot-encode` when encoding, `invalid-secret` inside a
 * Secret; and the load checks through the schema file's parser (rules.md §8).
 */
import { describe, expect, it } from "vitest"
import { checkText, Codec, compileSchemaFile, errorJson, HausSchemaFileError, Package, parseAll, parseSchemaFile, Result, Schema, Sources, TypeHandle, type Const, type HausError } from "../src/index.js"
import * as h from "../src/schema.js"

const ok = <A>(r: Result<A, unknown>): A => {
  if (r._tag === "Failure") throw r.failure
  return r.success
}

const APP = `import @acme/geo (LatLng, BBox)

chars hex = digit | "a".."f"
pattern code = {c: upper*3} where c != "XXX" otherwise "XXX is no code"
fn small(n) = n <= 9

// A preference of this application (rules.md §2.1): at most 9 passengers.
type Passengers = closed < Passengers Int32 >
  by "this shop"
  where Passengers(n): n >= 1 otherwise "at least one passenger", small(n) otherwise "at most 9 passengers"
  ok Passengers(2)
  bad Passengers(10)

type Sku = closed < Sku String >
  by "this shop"
  where Sku(s): s is code "-" hex*4 otherwise "not a SKU"
  ok Sku("ABC-00ff")
  bad Sku("abc")

type Currency = < >
  by "ISO 4217, the form of a code"
  where tag is upper*3 otherwise "three capital letters"
  ok EUR
  bad Eur

type Shape = < Dot LatLng | Box BBox | Labelled { label: String, at: Shape } >
type Line = { sku: Sku, qty: Passengers, price: Currency }
type Order = { lines: Array Line, where: Maybe Shape, spot?: LatLng, secret?: Secret Sku }
`

const GEO = `type LatLng = closed < LatLng Float64 Float64 >
  by "WGS 84, degrees, latitude first"
  where LatLng(lat, lng):
    lat in -90..90                            otherwise "the latitude is out of range",
    lng in -180..180                          otherwise "the longitude is out of range"
  ok  LatLng(38.7223, -9.1393)
  bad LatLng(91, 0)

type BBox = closed < BBox LatLng LatLng >
  by "RFC 7946, section 5"
  where BBox(LatLng(south, _), LatLng(north, _)):
    south <= north                            otherwise "the south edge is north of the north edge"
  ok  BBox(LatLng(0, 170), LatLng(10, -170))
  bad BBox(LatLng(10, 0), LatLng(0, 0))
`

const geo = ok(Package.make({ manifest: `{ name: "@acme/geo", version: "1.0.0" }`, schema: GEO }))
const compile = (app = APP) => Schema.compile(Sources.withPackage(ok(Sources.make("app.schema.haus", { "app.schema.haus": app })), geo))
const schema = ok(compile())
const Order = TypeHandle.make("./app#Order")
const LatLngId = "@acme/geo@1#LatLng"

/** The failure of a decode as `code path type message`, or "ok". */
const outcome = (r: Result<unknown, HausError>): string => {
  if (r._tag === "Success") return "ok"
  const e = r.failure as HausError & { readonly path?: readonly (string | number)[]; readonly type?: string }
  return [e.code, e.path === undefined ? "" : `$${e.path.map((k) => (typeof k === "number" ? `[${k}]` : `.${k}`)).join("")}`, e.type ?? "", e.reason].join(" | ")
}

const order = (lines: string, where = "None", more = "") => `{ lines: [${lines}], where: ${where}${more} }`
const line = (sku = `Sku("ABC-0001")`, qty = "Passengers(2)", price = "EUR") => `{ sku: ${sku}, qty: ${qty}, price: ${price} }`

describe("rules in schema files: decoding", () => {
  it("accepts what every rule accepts", () => {
    expect(outcome(Schema.decode(schema, Order, order(`${line()}, ${line(`Sku("ZZZ-abcd")`, "Passengers(9)", "USD")}`, "Some(Box(BBox(LatLng(0, 170), LatLng(10, -170))))")))).toBe("ok")
  })
  it("rejects with rule-rejected at the type's place, with its id and the rule's message", () => {
    expect(outcome(Schema.decode(schema, Order, order(`${line()}, ${line(undefined, "Passengers(10)")}`)))).toBe("rule-rejected | $.lines[1].qty | ./app#Passengers | at most 9 passengers")
    expect(outcome(Schema.decode(schema, Order, order(line(undefined, "Passengers(0)"))))).toBe("rule-rejected | $.lines[0].qty | ./app#Passengers | at least one passenger")
    expect(outcome(Schema.decode(schema, Order, order(line(`Sku("XXX-0001")`))))).toBe("rule-rejected | $.lines[0].sku | ./app#Sku | XXX is no code")
    expect(outcome(Schema.decode(schema, Order, order(line(`Sku("ABC-00FF")`))))).toBe("rule-rejected | $.lines[0].sku | ./app#Sku | not a SKU")
    expect(outcome(Schema.decode(schema, Order, order(line(undefined, undefined, "Eur"))))).toBe("rule-rejected | $.lines[0].price | ./app#Currency | three capital letters")
    // A value with a payload fails a tag clause.
    expect(outcome(Schema.decode(schema, Order, order(line(undefined, undefined, "EUR(1)"))))).toBe("rule-rejected | $.lines[0].price | ./app#Currency | three capital letters")
  })
  it("checks a package's rules, inside nested variants, parts first", () => {
    // Some(x) and each case's argument are steps of their own (spec §15): `$.where[0][0]` is Dot's point.
    expect(outcome(Schema.decode(schema, Order, order("", "Some(Dot(LatLng(91, 0)))")))).toBe(`rule-rejected | $.where[0][0] | ${LatLngId} | the latitude is out of range`)
    expect(outcome(Schema.decode(schema, Order, order("", "Some(Box(BBox(LatLng(10, 0), LatLng(0, 0))))")))).toBe("rule-rejected | $.where[0][0] | @acme/geo@1#BBox | the south edge is north of the north edge")
    // A corner's own rule first (rules.md §9.1): the error is at the corner.
    expect(outcome(Schema.decode(schema, Order, order("", "Some(Box(BBox(LatLng(10, 0), LatLng(0, 181))))")))).toBe(`rule-rejected | $.where[0][0][1] | ${LatLngId} | the longitude is out of range`)
    expect(outcome(Schema.decode(schema, Order, order("", 'Some(Labelled { label: "x", at: Labelled { label: "y", at: Dot(LatLng(0, NaN)) } })')))).toBe(`rule-rejected | $.where[0].at.at[0] | ${LatLngId} | the longitude is out of range`)
    expect(outcome(Schema.decode(schema, Order, order("", "None", ", spot: LatLng(-90.5, 0)")))).toBe(`rule-rejected | $.spot | ${LatLngId} | the latitude is out of range`)
  })
  it("doesn't check a value whose shape fails (rules.md §9.1)", () => {
    expect(outcome(Schema.decode(schema, Order, order(line(undefined, "Passengers(1.5)"))))).toMatch(/^not-an-integer \| \$\.lines\[0\]\.qty\[0\]/)
  })
  it("checks a parsed value and a stream's items", () => {
    const value = parseAll(order(line(undefined, "Passengers(10)")))[0]!
    expect(outcome(Schema.decodeValue(schema, Order, value))).toBe("rule-rejected | $.lines[0].qty | ./app#Passengers | at most 9 passengers")
    const log = ok(Schema.compile(Sources.withPackage(ok(Sources.make("log.schema.haus", { "log.schema.haus": `import @acme/geo (LatLng)\ntype Log = Stream LatLng` })), geo)))
    expect(outcome(Schema.decode(log, TypeHandle.stream("./log#Log"), "LatLng(1, 2),\nLatLng(1, 200),\n"))).toBe(`rule-rejected | $[1] | ${LatLngId} | the longitude is out of range`)
  })
  it("gives the error's JSON form with the type and no rule name", () => {
    const r = Schema.decode(schema, Order, order(line(undefined, "Passengers(10)")))
    expect(r._tag === "Failure" ? errorJson(r.failure) : undefined).toEqual({
      code: "rule-rejected", message: "at most 9 passengers", path: "$.lines[0].qty", type: "./app#Passengers",
      hint: expect.any(String), docs: "https://haus-fmt.org/docs/errors#rule-rejected",
    })
  })
  it("reports invalid-secret inside a Secret, with nothing of the value", () => {
    const r = Schema.decode(schema, Order, order("", "None", `, secret: Sku("abc")`))
    expect(outcome(r)).toMatch(/^invalid-secret \| \$\.secret \|  \| /)
    expect(JSON.stringify(r._tag === "Failure" ? errorJson(r.failure) : {})).not.toContain("abc")
  })
})

describe("rules in schema files: encoding, JSON, check-only", () => {
  it("refuses to encode a value its rule rejects (cannot-encode at the type)", () => {
    const value = { lines: [{ sku: { _tag: "Sku", values: ["ABC-0001"] }, qty: { _tag: "Passengers", values: [12] }, price: "EUR" }], where: { _tag: "None" } }
    expect(outcome(Schema.encode(schema, Order, value as never))).toMatch(/^cannot-encode \| \$\.lines\[0\]\.qty \|  \| at most 9 passengers/)
    expect(outcome(Schema.toJson(schema, Order, value as never))).toMatch(/^cannot-encode \| \$\.lines\[0\]\.qty/)
  })
  it("checks rules when reading schema-based JSON, at the value's place in the JSON (rules.md §9.5)", () => {
    const json = (qty: number, at = "null") => `{"lines": [{"sku": {"_tag": "Sku", "value": "ABC-0001"}, "qty": {"_tag": "Passengers", "value": ${qty}}, "price": {"_tag": "EUR"}}], "where": ${at}}`
    expect(outcome(Schema.fromJson(schema, Order, json(3)))).toBe("ok")
    expect(outcome(Schema.fromJson(schema, Order, json(10)))).toBe("rule-rejected | $.lines[0].qty | ./app#Passengers | at most 9 passengers")
    expect(outcome(Schema.fromJson(schema, Order, json(3, `{"_tag": "Box", "value": {"_tag": "BBox", "values": [{"_tag": "LatLng", "values": [1, 2]}, {"_tag": "LatLng", "values": [1, 200]}]}}`))))
      .toBe(`rule-rejected | $.where.value.values[1] | ${LatLngId} | the longitude is out of range`)
  })
  it("checks rules in check-only mode, with the same errors as decoding", () => {
    const report = checkText(schema, "Order", order(`${line(undefined, "Passengers(10)")}, ${line(`Sku("nope")`, undefined, "Eur")}`, "Some(Dot(LatLng(0, 999)))"))
    expect(report.issues.map((i) => `${i.code} ${i.path} ${i.type} ${i.message}`)).toEqual([
      "rule-rejected $.lines[0].qty ./app#Passengers at most 9 passengers",
      "rule-rejected $.lines[1].sku ./app#Sku not a SKU",
      "rule-rejected $.lines[1].price ./app#Currency three capital letters",
      `rule-rejected $.where[0][0] ${LatLngId} the longitude is out of range`,
    ])
  })
  it("checks a schema file's own rules in check-only mode without a compile", () => {
    const file = parseSchemaFile(`type Small = closed < Small Int8 > by "t" where Small(n): n < 5 otherwise "small" ok Small(1) bad Small(5)\ntype Root = Array Small`)
    expect(checkText(file, "Root", "[Small(1), Small(7)]").issues.map((i) => `${i.code} ${i.path} ${i.type}`)).toEqual(["rule-rejected $[1] ./schema#Small"])
  })
})

describe("rules in schema files: codecs", () => {
  it("runs the rule before the type's codec, on the value the shape decoded", () => {
    const seen: unknown[] = []
    type Shaped = { readonly _tag: "LatLng"; readonly values: readonly [number, number] }
    const asPair = Codec.make(TypeHandle.make<Const<Shaped>>(LatLngId), {
      decode: (v) => (seen.push(v), Result.succeed({ lat: v.values[0], lng: v.values[1] })),
      encode: (p) => Result.succeed<Shaped>({ _tag: "LatLng", values: [p.lat, p.lng] }),
    })
    const withCodec = ok(Schema.withCodec(schema, asPair))
    // The codec never sees a value the rule rejects.
    expect(outcome(Schema.decode(withCodec, Order, order("", "Some(Dot(LatLng(91, 0)))")))).toBe(`rule-rejected | $.where[0][0] | ${LatLngId} | the latitude is out of range`)
    expect(seen).toEqual([])
    // The outer rule (BBox) sees its corners as the shape decoded them, whatever the codec made of them.
    expect(outcome(Schema.decode(withCodec, Order, order("", "Some(Box(BBox(LatLng(10, 0), LatLng(0, 0))))")))).toBe("rule-rejected | $.where[0][0] | @acme/geo@1#BBox | the south edge is north of the north edge")
    const r = Schema.decode(withCodec, Order, order("", "Some(Box(BBox(LatLng(0, 0), LatLng(10, 0))))"))
    expect(r._tag === "Success" ? (r.success as { readonly where: unknown }).where : r).toEqual({
      _tag: "Some", value: { _tag: "Box", values: [{ _tag: "BBox", values: [{ lat: 0, lng: 0 }, { lat: 10, lng: 0 }] }] },
    })
  })
})

describe("rules in schema files: nested ruled types with codecs (spec §7, \"Work\")", () => {
  const NODE = `type Node = closed < Node Int64 (Array Node) >
  by "a tree of counts"
  where Node(n, _): n in 0..9 otherwise "a count is a digit"
  ok  Node(1, [])
  bad Node(10, [])
`
  type Node<N> = { readonly _tag: "Node"; readonly values: readonly [N, readonly Node<N>[]] }
  const plain = ok(Schema.compile(ok(Sources.make("app.schema.haus", { "app.schema.haus": NODE }))))
  // Int64 as a JS number: every Node reaches a codec, so each rule is handed the value decoded without it.
  const asNumber = Codec.make(TypeHandle.make<Const<bigint>>("prelude#Int64"), {
    decode: (n) => Result.succeed(Number(n)),
    encode: (n: number) => Result.succeed(BigInt(n)),
  })
  const coded = ok(Schema.withCodec(plain, asNumber))
  const NodeT = TypeHandle.make("./app#Node")
  const DEEP = { maxDepth: 512 }
  /** `depth` Nodes of 1, each the one child of the one before, around Nodes of `leaves`. */
  const chain = <N>(depth: number, leaves: readonly number[], n: (x: number) => N): Node<N> => {
    let x: Node<N> = { _tag: "Node", values: [n(1), leaves.map((l) => ({ _tag: "Node", values: [n(l), []] }))] }
    for (let i = 1; i < depth; i++) x = { _tag: "Node", values: [n(1), [x]] }
    return x
  }

  it("decodes a ruled type inside another for its rule once, not again for each ruled type around it", () => {
    // 160 ruled Nodes over 500 more: within the default step budgets, as without a codec
    // (before, each Node decoded everything inside it again for its rule).
    const x = chain(160, Array(500).fill(2), BigInt)
    const text = ok(Schema.stringify(plain, NodeT, x as never, DEEP))
    const json = ok(Schema.toJson(plain, NodeT, x as never, DEEP))
    const y = chain(160, Array(500).fill(2), Number)
    expect(ok(Schema.decode(coded, NodeT, text, DEEP))).toEqual(y)
    expect(ok(Schema.fromJson(coded, NodeT, json, DEEP))).toEqual(y)
    // Encoding decodes the value written back for the rules: within 16 steps per value too.
    const budget = { ...DEEP, maxSteps: 16 * 3 * (160 + 501) + 1024 }
    for (const [s, v] of [[plain, x], [coded, y]] as const) {
      expect(ok(Schema.stringify(s, NodeT, v as never, budget))).toBe(text)
      expect(ok(Schema.toJson(s, NodeT, v as never, budget))).toBe(json)
    }
  })

  it("rejects a rule failing deep inside the same with and without codecs", () => {
    const bad = `${"Node(1, [".repeat(39)}Node(1, [Node(2, []), Node(12, [])])${"])".repeat(39)}`
    const goodJson = ok(Schema.toJson(plain, NodeT, chain(40, [2, 3], BigInt) as never, DEEP))
    const badJson = goodJson.replace('"3"', '"12"')
    expect(badJson).not.toBe(goodJson)
    // The 39 Nodes around the one with the leaves, then its second leaf.
    const at = (step: string) => `$${step.repeat(39)}[1][1]`
    for (const s of [plain, coded]) {
      expect(outcome(Schema.decode(s, NodeT, bad, DEEP))).toBe(`rule-rejected | ${at("[1][0]")} | ./app#Node | a count is a digit`)
      expect(outcome(Schema.fromJson(s, NodeT, badJson, DEEP))).toBe(`rule-rejected | ${at(".values[1][0]").replace(/\[1\]\[1\]$/, ".values[1][1]")} | ./app#Node | a count is a digit`)
    }
    // Host values whose second leaf is written Node(12, []): cannot-encode at the same place.
    for (const [s, v] of [[plain, chain(40, [2, 12], BigInt)], [coded, chain(40, [2, 12], Number)]] as const) {
      expect(outcome(Schema.encode(s, NodeT, v as never, DEEP))).toBe(`cannot-encode | ${at("[1][0]")} |  | a count is a digit`)
      expect(outcome(Schema.toJson(s, NodeT, v as never, DEEP))).toBe(`cannot-encode | ${at("[1][0]")} |  | a count is a digit`)
    }
  })
})

/** The error of loading `text` as a schema file: `code line:column`, or "ok". */
const load = (text: string): string => {
  try {
    compileSchemaFile(text)
    return "ok"
  } catch (e) {
    if (e instanceof HausSchemaFileError) return `${e.code} ${e.line}:${e.column}`
    throw e
  }
}

describe("rules in schema files: loading (rules.md §8)", () => {
  const T = (where: string, name = "T") => `type ${name} = closed < ${name} String > by "t" where ${name}(s): ${where} ok ${name}("a") bad ${name}("b")`
  it("reads rules beside the core's productions, comments and attributes included", () => {
    expect(load(`/* a block comment */ type A = { x: Int } // a line comment\n${T('s is "a" /* here too */')}\n@deprecated type B = < B >`)).toBe("ok")
    expect(load(`${T('s is p', "U")}\npattern p = "a"`)).toBe("rule-invalid 1:1")
  })
  it("gives each error at its definition, the first definition's first, after any syntax error", () => {
    // At the `ok` where an operand is expected.
    expect(load(`type A = Int\n${T("len(s) > 0 and")}`)).toBe("schema-syntax 2:64")
    expect(load(`fn f() = 1\n${T("x > 0")}\npattern p = "a" | "a"`)).toBe("rule-invalid 2:1")
    expect(load(`${T("len(s) > 0")}\npattern p = "a" | "a"\nfn g() = 1`)).toBe("rule-invalid 2:1")
    expect(load(`${T("len(s) > 0")}\nfn g() = 1`)).toBe("rule-invalid 2:1")
    expect(load(`type T = closed < T String > by "t" where T(s): len(s) > 0 ok T(1) bad T("b")`)).toBe("rule-invalid 1:1")
    expect(load(`type T = closed < T String > by "t" where T(s): len(s) > 0 ok T(007) bad T("b")`)).toBe("schema-syntax 1:65")
  })
  it("reports a word of the rule language as a type parameter as schema-syntax (rules.md §3.1)", () => {
    expect(load(`type T in = { x: in }`)).toBe("schema-syntax 1:8")
    expect(load(`type T = { x: digit }`)).toBe("schema-syntax 1:15")
    expect(load(`type T a = { x: a }`)).toBe("ok")
  })
  it("reports closed < > once the whole file is read", () => {
    expect(load(`type E = closed < >`)).toBe("closed-empty-variant 1:17")
    expect(load(`type E = closed < >\ntype F = = `)).toBe("schema-syntax 2:10")
  })
  it("reports a rule that can't stand where it is written", () => {
    expect(load(`type T = (closed < T String >) by "t" where T(s): len(s) > 0 ok T("a") bad T("b")`)).toBe("rule-invalid 1:1")
    expect(load(`type T a = closed < T a > by "t" where T(_): 1 > 0 ok T("a") bad T("b")`)).toBe("rule-invalid 1:1")
    expect(load(`type L = LatLng\ntype LatLng = closed < LatLng Float64 Float64 >\ntype B = closed < B L > by "t" where B(LatLng(a, _)): a > 0 ok B(LatLng(1, 0)) bad B(LatLng(0, 0))`)).toBe("rule-invalid 3:1")
  })
  it("reports an imported file's rule error at the import, with its place there (spec §13.3)", () => {
    const r = Schema.compile(ok(Sources.make("app.schema.haus", { "app.schema.haus": "import ./lib (T)\ntype R = T", "lib.schema.haus": `fn unused() = 1\n${T("len(s) > 0")}` })))
    expect(r._tag === "Failure" ? `${r.failure.code} ${(r.failure as HausSchemaFileError).line}:${(r.failure as HausSchemaFileError).column} ${r.failure.reason}` : "ok")
      .toBe("rule-invalid 1:1 ./lib (1:1): no definition calls the function unused")
    const bad = ok(Package.make({ manifest: `{ name: "@acme/bad", version: "1.0.0" }`, schema: `type X = closed < X String > by "t" where X(s): s is "a" | "a" ok X("a") bad X("b")` }))
    const p = Schema.compile(Sources.withPackage(ok(Sources.make("app.schema.haus", { "app.schema.haus": "import @acme/bad (X)\ntype R = X" })), bad))
    expect(p._tag === "Failure" ? `${p.failure.code} ${p.failure.reason}` : "ok").toMatch(/^rule-invalid @acme\/bad \(1:1\): .*ambiguous/)
  })
  it("loads a schema without rules exactly as before", () => {
    const plain = compileSchemaFile("type Root = { by: Int, tag: < A | B >, len: Array String }")
    expect(h.decode(plain.schemas["Root"]!, parseAll(`{ by: 1, tag: A, len: [""] }`)[0]!)).toEqual({ by: 1n, tag: { _tag: "A" }, len: [""] })
  })
})
