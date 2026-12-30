import { describe, expect, it } from "@effect/vitest"
import { BigDecimal, DateTime, Effect, Option, Schema, Stream } from "effect"
import * as Haus from "../src/index.js"

const Currency = Schema.Literals(["EUR", "USD", "GBP"])
const Money = Haus.Positional(Schema.TaggedStruct("Money", { amount: Schema.BigDecimal, currency: Currency }))

const UserCreated = Schema.TaggedStruct("UserCreated", { id: Schema.Number, email: Schema.String, at: Schema.DateTimeUtc })
const UserRenamed = Schema.TaggedStruct("UserRenamed", { id: Schema.Number, from: Schema.String, to: Schema.String })
const PaymentReceived = Schema.TaggedStruct("PaymentReceived", { id: Schema.Number, amount: Money })
const Heartbeat = Schema.TaggedStruct("Heartbeat", {})

/** The server only handles user events; everything else is Unknown. */
const ServerEvent = Haus.OpenUnion([UserCreated, UserRenamed])
const AppEvent = Schema.Union([UserCreated, UserRenamed, PaymentReceived, Heartbeat])

const Order = Schema.Struct({
  id: Schema.Number,
  total: Money,
  paid: Schema.Boolean,
  note: Schema.Option(Schema.String),
  tracking: Schema.optionalKey(Schema.String),
  coupon: Schema.OptionFromOptionalKey(Schema.String),
  tags: Schema.Array(Schema.String),
  origin: Haus.Positional(Schema.TaggedStruct("Point", { x: Schema.Number, y: Schema.Number })),
})

describe("decode", () => {
  it.effect("records, variants, exact decimals, Option and optional keys", () =>
    Effect.gen(function* () {
      const order = yield* Haus.decode(Order)(`{
        id: 1, total: Money(19.90, EUR), paid: True, note: Some("gift"),
        tags: ["a", "b"], origin: Point(1, 2), extra: "ignored",
      }`)
      expect(order.id).toBe(1)
      expect(BigDecimal.equals(order.total.amount, BigDecimal.fromStringUnsafe("19.90"))).toBe(true)
      expect(order.total.currency).toBe("EUR")
      expect(order.paid).toBe(true)
      expect(order.note).toEqual(Option.some("gift"))
      expect("tracking" in order).toBe(false)
      expect(order.coupon).toEqual(Option.none())
      expect(order.origin).toEqual({ _tag: "Point", x: 1, y: 2 })
    }))

  it.effect("a BigDecimal keeps its scale when encoded (spec §3), though BigDecimal.format drops it", () =>
    Effect.gen(function* () {
      const S = Schema.Struct({ amount: Schema.BigDecimal })
      const v = yield* Haus.decode(S)("{ amount: 19.90 }")
      expect(BigDecimal.format(v.amount)).toBe("19.9")
      expect(yield* Haus.encode(S, { style: "compact" })(v)).toBe("{ amount: 19.90 }")
    }))

  it.effect("without a schema, numbers stay exact (spec §3): every integer is a bigint, decimals BigDecimals", () =>
    Effect.gen(function* () {
      const v = (yield* Haus.decode(Schema.Unknown)("{ n: 42, id: 9007199254740993, total: 19.90 }")) as Record<string, unknown>
      expect(v.n).toBe(42n)
      expect(v.id).toBe(9007199254740993n)
      expect(BigDecimal.isBigDecimal(v.total) && BigDecimal.format(v.total)).toBe("19.9")
      expect(yield* Haus.encode(Schema.Unknown, { style: "compact" })(v)).toBe("{ n: 42, id: 9007199254740993, total: 19.90 }")
    }))

  it.effect("bytes decode to Uint8Array and back", () =>
    Effect.gen(function* () {
      const S = Schema.Struct({ key: Schema.Uint8Array })
      const v = yield* Haus.decode(S)('{ key: x"0b34 ff" }')
      expect(v.key).toEqual(Uint8Array.from([0x0b, 0x34, 0xff]))
      expect(yield* Haus.encode(S, { style: "compact" })(v)).toBe('{ key: x"0b34ff" }')
    }))

  it.effect("encodes in the minimised layout, and minimised streams (spec §11)", () =>
    Effect.gen(function* () {
      const S = Schema.Struct({ name: Schema.String, tags: Schema.Array(Schema.String) })
      const v = { name: "Ada\u2028", tags: ["a", "b"] }
      expect(yield* Haus.encode(S, { style: "minimised" })(v)).toBe('{name:"Ada\\u{2028}",tags:["a","b"]}')
      const chunks = yield* Stream.runCollect(Haus.encodeStream(S, { style: "minimised" })(Stream.make(v, v)))
      expect(chunks.join("")).toBe('{name:"Ada\\u{2028}",tags:["a","b"]},\n'.repeat(2))
    }))

  it.effect("an optional key is never None: missing and None are different things", () =>
    Effect.gen(function* () {
      const S = Schema.Struct({ tracking: Schema.optionalKey(Schema.String), note: Schema.Option(Schema.String) })
      expect(yield* Haus.decode(S)("{ note: None }")).toEqual({ note: Option.none() })
      const noneForString = yield* Effect.flip(Haus.decode(S)("{ tracking: None, note: None }"))
      expect(noneForString.message).toContain("Expected string")
      // A Maybe (Option) must be written: missing is not None.
      const missingOption = yield* Effect.flip(Haus.decode(S)("{}"))
      expect(missingOption.message).toContain("note")
    }))

  it.effect("decimals beyond float precision stay exact", () =>
    Effect.gen(function* () {
      const n = yield* Haus.decode(Schema.BigDecimal)("0.1000000000000000000000000001")
      expect(BigDecimal.equals(n, BigDecimal.fromStringUnsafe("0.1000000000000000000000000001"))).toBe(true)
      expect(BigDecimal.equals(n, BigDecimal.fromStringUnsafe("0.1"))).toBe(false)
    }))

  it.effect("instants become DateTime.Utc", () =>
    Effect.gen(function* () {
      const e = yield* Haus.decode(UserCreated)('UserCreated { id: 1, email: "a@b", at: Instant("2026-11-07T10:00:00Z") }')
      expect(DateTime.formatIso(e.at)).toBe("2026-11-07T10:00:00.000Z")
    }))

  it.effect("Haus.Decimal, Haus.Instant and Haus.ZonedDateTime keep the text: nothing is lost", () =>
    Effect.gen(function* () {
      const S = Schema.Struct({ d: Schema.Array(Haus.Decimal), i: Haus.Instant, z: Haus.ZonedDateTime })
      const text = '{ d: [-0, 15e2, 19.90, 0xFF], i: Instant("2026-11-07T10:00:00.250999+01:00"), z: ZonedDateTime("2026-11-07T10:00:00+01:00[+01:00]") }'
      const v = yield* Haus.decode(S)(text)
      expect(v.d).toEqual(["-0", "15e2", "19.90", "255"])
      expect(v.i).toBe("2026-11-07T10:00:00.250999+01:00")
      expect(yield* Haus.encode(S, { style: "compact" })(v)).toBe(text.replace("0xFF", "255"))
      // Strict make(): accepts exact normalized haus spellings only; non-normalized spellings are rejected.
      expect(yield* Haus.encode(S, { style: "compact" })({ ...v, d: [Haus.Decimal.make("1e5"), Haus.Decimal.make("1000")] })).toContain("d: [1e5, 1000]")
      expect(() => Haus.Decimal.make("1E+05")).toThrow()
      expect(() => Haus.Decimal.make("1_000")).toThrow()
      expect((yield* Effect.flip(Haus.encode(S)({ ...v, d: ["19,90" as Haus.Decimal] }))).message).toContain("number literal")
      expect((yield* Effect.flip(Haus.decode(S)(text.replace("19.90", '"19.90"')))).message).toContain("expected a number")
    }))

  it.effect("Haus.DecimalAsBigDecimal: a BigDecimal, without -0 and exponent notation", () =>
    Effect.gen(function* () {
      const S = Schema.Array(Haus.DecimalAsBigDecimal)
      const v = yield* Haus.decode(S)("[19.90, -0, 15e2, 1.5e-3]")
      expect(BigDecimal.isBigDecimal(v[0]) && v[0].scale).toBe(2)
      expect(yield* Haus.encode(S, { style: "compact" })(v)).toBe("[19.90, 0, 1.5e3, 0.0015]")
    }))

  it.effect("Haus.InstantAsDateTime and Haus.ZonedDateTimeAsDateTime: DateTimes, without the written offset", () =>
    Effect.gen(function* () {
      const S = Schema.Struct({ i: Haus.InstantAsDateTime, z: Haus.ZonedDateTimeAsDateTime })
      const v = yield* Haus.decode(S)('{ i: Instant("2026-11-07T10:00:00.250999+01:00"), z: ZonedDateTime("2026-11-07T10:00:00+01:00[+01:00]") }')
      expect(DateTime.formatIso(v.i)).toBe("2026-11-07T09:00:00.250Z")
      expect(yield* Haus.encode(S, { style: "compact" })(v))
        .toBe('{ i: Instant("2026-11-07T09:00:00.250Z"), z: ZonedDateTime("2026-11-07T10:00:00+01:00[+01:00]") }')
      const year10000 = { ...v, i: DateTime.makeUnsafe("+010000-01-01T00:00:00Z") }
      expect((yield* Effect.flip(Haus.encode(S)(year10000))).message).toContain("Instant")
      const unknownZone = '{ i: Instant("2026-11-07T10:00:00Z"), z: ZonedDateTime("2026-11-07T10:00:00+01:00[Europe/Atlantis]") }'
      const rejected = yield* Effect.flip(Haus.decode(S)(unknownZone))
      expect(rejected.message).toContain("Europe/Atlantis")
      // std/time accepts the zone, the codec's host type can't hold it (spec §13.4).
      expect(rejected).toMatchObject({ code: "codec-rejected" })
      expect((yield* Effect.flip(Haus.encode(S)(year10000))).code).toBe("cannot-encode")
    }))

  it.effect("Schema.DateTimeZoned with an offset zone writes the zone (std/time needs one)", () =>
    Effect.gen(function* () {
      const S = Schema.Struct({ z: Schema.DateTimeZoned })
      const text = '{ z: ZonedDateTime("2026-11-07T10:00:00-05:30[-05:30]") }'
      expect(yield* Haus.encode(S, { style: "compact" })(yield* Haus.decode(S)(text))).toBe(text)
      const lmt = '{ z: ZonedDateTime("1900-01-01T00:00:00-00:36[Europe/Lisbon]") }'
      // Local mean time has an offset with seconds: written in UTC rather than moved.
      expect(yield* Haus.encode(S, { style: "compact" })(yield* Haus.decode(S)(lmt))).toBe('{ z: ZonedDateTime("1900-01-01T00:36:00Z[Europe/Lisbon]") }')
    }))

  it.effect("open unions of literals: known tags as strings, others as Unknown", () =>
    Effect.gen(function* () {
      const OpenCurrency = Haus.OpenUnion([Schema.Literals(["EUR", "USD"])])
      const all = yield* Haus.decode(Schema.Array(OpenCurrency))("[EUR, CHF]")
      expect(all[0]).toBe("EUR")
      expect(all[1]).toMatchObject({ _tag: "@unknown", tag: "CHF" })
    }))

  it.effect("open unions keep unknown tags", () =>
    Effect.gen(function* () {
      const e = yield* Haus.decode(ServerEvent)("PaymentReceived { id: 1, amount: Money(1, EUR) }")
      expect(e._tag).toBe("@unknown")
      if (e._tag === "@unknown") expect(e.tag).toBe("PaymentReceived")
    }))
})

describe("design rules", () => {
  it.effect("positional payloads need Haus.Positional", () =>
    Effect.gen(function* () {
      const Point = Schema.TaggedStruct("Point", { x: Schema.Number, y: Schema.Number })
      const e = yield* Effect.flip(Haus.decode(Point)("Point(1, 2)"))
      expect(e.message).toContain("write Point { x: …, y: … } or wrap its schema in Haus.Positional")
      expect(yield* Haus.decode(Point)("Point { x: 1, y: 2 }")).toEqual({ _tag: "Point", x: 1, y: 2 })
      expect(yield* Haus.decode(Haus.Positional(Point))("Point(1, 2)")).toEqual({ _tag: "Point", x: 1, y: 2 })
    }))

  it.effect("Haus.Positional takes as many arguments as the struct has fields", () =>
    Effect.gen(function* () {
      const Point = Haus.Positional(Schema.TaggedStruct("Point", { x: Schema.Number, y: Schema.Number }))
      for (const text of ["Point(1, 2, 3)", "Point(1)"]) {
        const e = yield* Effect.flip(Haus.decode(Point)(text))
        expect(e.code, text).toBe("wrong-payload")
        expect(e.hint).toContain("Point takes 2 arguments")
      }
      // A last field that is optional may be left out, never one more given.
      const Pin = Haus.Positional(Schema.TaggedStruct("Pin", { x: Schema.Number, label: Schema.optionalKey(Schema.String) }))
      expect(yield* Haus.decode(Pin)("Pin(1)")).toEqual({ _tag: "Pin", x: 1 })
      expect(yield* Haus.decode(Pin)('Pin(1, "a")')).toEqual({ _tag: "Pin", x: 1, label: "a" })
      expect((yield* Effect.flip(Haus.decode(Pin)('Pin(1, "a", 2)'))).code).toBe("wrong-payload")
    }))

  it.effect("partial updates: optionalKey(Option(X)) keeps not given, None and Some apart", () =>
    Effect.gen(function* () {
      const UserUpdate = Schema.Struct({ nickname: Schema.optionalKey(Schema.Option(Schema.String)) })
      expect(yield* Haus.decode(UserUpdate)("{}")).toEqual({})
      expect(yield* Haus.decode(UserUpdate)("{ nickname: None }")).toEqual({ nickname: Option.none() })
      expect(yield* Haus.decode(UserUpdate)('{ nickname: Some("J") }')).toEqual({ nickname: Option.some("J") })
    }))

  it.effect("Number accepts NaN and infinities", () =>
    Effect.gen(function* () {
      expect(yield* Haus.decode(Schema.Array(Schema.Number))("[NaN, Infinity, NegInfinity]")).toEqual([NaN, Infinity, -Infinity])
    }))
})

describe("security", () => {
  it.effect("a __proto__ key can't inject fields", () =>
    Effect.gen(function* () {
      const S = Schema.Struct({ role: Schema.optionalKey(Schema.String) })
      const decoded = yield* Haus.decode(S)('{ "__proto__": { role: "admin" } }')
      expect("role" in decoded).toBe(false)
      expect(Object.getPrototypeOf(decoded)).toBe(Object.prototype)
    }))
})

describe("decodeStream", () => {
  const stream = (chunks: string[]) => Stream.fromIterable(chunks).pipe(Stream.toReadableStream())

  it.effect("decodes the repo's stream example, chunk by chunk", () =>
    Effect.gen(function* () {
      const text = yield* Effect.promise(() => import("node:fs/promises").then((fs) => fs.readFile(new URL("../../../../examples/events.haus", import.meta.url), "utf8")))
      const chunks = text.match(/[\s\S]{1,7}/g) ?? []

      const server = yield* Stream.runCollect(Haus.decodeStream(ServerEvent)(stream(chunks)))
      expect(server.map((e) => (e._tag === "@unknown" ? `?${e.tag}` : e._tag))).toEqual(["UserCreated", "UserRenamed", "?PaymentReceived", "?Heartbeat"])

      const app = yield* Stream.runCollect(Haus.decodeStream(AppEvent)(stream(chunks)))
      expect(app.map((e) => e._tag)).toEqual(["UserCreated", "UserRenamed", "PaymentReceived", "Heartbeat"])
    }))

  it.effect("errors carry the element index", () =>
    Effect.gen(function* () {
      const error = yield* Stream.runCollect(Haus.decodeStream(AppEvent)(stream(["Heartbeat, UserRenamed { id: 1 },"]))).pipe(Effect.flip)
      expect(error._tag).toBe("HausSchemaError")
      if (error._tag === "HausSchemaError") expect(error.index).toBe(1)
    }))

  it.effect("syntax errors are HausParseErrors; what an iterable throws is a HausSourceError", () =>
    Effect.gen(function* () {
      const error = yield* Stream.runCollect(Haus.decodeStream(AppEvent)(["Heartbeat, {"])).pipe(Effect.flip)
      expect(error._tag).toBe("HausParseError")
      const bug = new Error("boom")
      async function* broken() {
        yield "Heartbeat,"
        throw bug
      }
      const failed = yield* Stream.runCollect(Haus.decodeStream(AppEvent)(broken())).pipe(Effect.flip)
      expect(failed).toMatchObject({ _tag: "HausSourceError", message: "the source failed: boom" })
      expect(failed._tag === "HausSourceError" && failed.cause).toBe(bug)
    }))

  const bytes = (text: string, ...more: ReadonlyArray<number>) => Uint8Array.from([...new TextEncoder().encode(text), ...more])
  /** What a stream gives, in order: its values, then its error's code (a source's own error as it is) or `end`. */
  const events = <E>(source: Stream.Stream<string | Uint8Array, E>) =>
    Effect.gen(function* () {
      const got: Array<unknown> = []
      yield* Stream.runForEach(Haus.decodeStream(Schema.Finite)(source), (n) => Effect.sync(() => got.push(n))).pipe(
        Effect.match({ onFailure: (e) => got.push(typeof e === "object" && e !== null && "code" in e ? e.code : e), onSuccess: () => got.push("end") }),
      )
      return got
    })

  it.effect("values completed before the source fails, or before a later error, come before it", () =>
    Effect.gen(function* () {
      expect(yield* events(Stream.concat(Stream.make("1, 2, 3"), Stream.fail("source failed")))).toEqual([1, 2, "source failed"])
      const input = bytes("1, [2 3], ", 0xff)
      expect(yield* events(Stream.make(input))).toEqual([1, "missing-comma"])
      expect(yield* events(Stream.fromIterable([...input].map((b) => Uint8Array.of(b))))).toEqual([1, "missing-comma"])
      expect(yield* events(Stream.make(bytes("1, 2, ", 0xff)))).toEqual([1, 2, "invalid-utf8"])
      // An item that parses and doesn't decode comes before the syntax error of a later one.
      expect(yield* events(Stream.make("1, \"x\", [2 3],"))).toEqual([1, "type-mismatch"])
      const lines: Array<number> = []
      const e = yield* Stream.runForEach(Haus.decodeJsonLines(Schema.Finite)([bytes("1\n2\n", 0xff)]), (n) => Effect.sync(() => lines.push(n))).pipe(Effect.flip)
      expect([...lines, "code" in e ? e.code : e]).toEqual([1, 2, "invalid-utf8"])
    }))

  it.live("a finished value comes as soon as its comma has arrived, from a source that then stays silent", () =>
    Effect.gen(function* () {
      for (const chunk of ["1,", "1,\n", bytes("1,"), bytes("1,\"", 0xe2)]) {
        const first = yield* Haus.decodeStream(Schema.Finite)(Stream.concat(Stream.make(chunk), Stream.never)).pipe(Stream.take(1), Stream.runCollect, Effect.timeout("5 seconds"))
        expect([...first]).toEqual([1])
      }
    }))
})

describe("errors", () => {
  it.effect.each([
    { schema: Order, src: "{ id: \"1\" }", tag: "HausSchemaError", message: "expected a number", code: "type-mismatch" },
    { schema: AppEvent, src: "Refunded { id: 1 }", tag: "HausSchemaError", message: "", code: "unknown-tag" },
    { schema: Money, src: "Money(19.99, CHF)", tag: "HausSchemaError", message: 'got the tag CHF\n  at ["currency"]', code: "unknown-tag" },
    { schema: Schema.Boolean, src: "true", tag: "HausParseError", message: "booleans are the variants True / False", code: "boolean-literal" },
    { schema: Schema.Number, src: "1, 2", tag: "HausSchemaError", message: "exactly one value", code: "not-one-value" },
  ] as const)("$src", ({ schema, src, tag, message, code }) =>
    Effect.gen(function* () {
      const error = yield* Effect.flip(Haus.decode(schema as Schema.Top as Schema.Codec<unknown>)(src))
      expect(error._tag).toBe(tag)
      expect(error.message).toContain(message)
      expect(error.code).toBe(code)
      expect(error.docs).toBe(`https://haus-fmt.org/docs/errors#${code}`)
      expect(Haus.errorJson(error)).toMatchObject({ code, hint: error.hint, docs: error.docs })
    }))
})

describe("encode", () => {
  it.effect("writes haus that decodes back to the same value", () =>
    Effect.gen(function* () {
      const src = `{
        id: 1, total: Money(19.90, EUR), paid: True, note: Some("gift"),
        tags: ["a", "b"], origin: Point(1, 2), coupon: Some("X"),
      }`
      const order = yield* Haus.decode(Order)(src)
      const text = yield* Haus.encode(Order)(order)
      expect(text).toBe(
        '{\n  id: 1,\n  total: Money(19.90, EUR),\n  paid: True,\n  note: Some("gift"),\n  coupon: "X",\n  tags: ["a", "b"],\n  origin: Point(1, 2),\n}',
      )
      expect(yield* Haus.decode(Order)(text)).toEqual(order)
    }))

  it.effect("DateTime, Unknown passthrough and open literals", () =>
    Effect.gen(function* () {
      const created = yield* Haus.decode(UserCreated)('UserCreated { id: 1, email: "a@b", at: Instant("2026-11-07T10:00:00Z") }')
      expect(yield* Haus.encode(UserCreated, { style: "compact" })(created)).toBe('UserCreated { id: 1, email: "a@b", at: Instant("2026-11-07T10:00:00Z") }')
      const events = yield* Haus.decode(Schema.Array(ServerEvent))("[Refunded { id: 7 }]")
      expect(yield* Haus.encode(Schema.Array(ServerEvent), { style: "compact" })(events)).toBe("[Refunded { id: 7 }]")
      const OpenCurrency = Haus.OpenUnion([Schema.Literals(["EUR", "USD"])])
      const all = yield* Haus.decode(Schema.Array(OpenCurrency))("[EUR, CHF]")
      expect(yield* Haus.encode(Schema.Array(OpenCurrency), { style: "compact" })(all)).toBe("[EUR, CHF]")
    }))

  it.effect("Haus.Date keeps the Date(…) tag in both directions", () =>
    Effect.gen(function* () {
      const S = Schema.Struct({ day: Haus.Date })
      const v = yield* Haus.decode(S)('{ day: Date("2026-11-07") }')
      expect(v).toEqual({ day: "2026-11-07" })
      expect(yield* Haus.encode(S, { style: "compact" })(v)).toBe('{ day: Date("2026-11-07") }')
      expect((yield* Effect.flip(Haus.decode(S)('{ day: Date("07.11.2026") }')))._tag).toBe("HausSchemaError")
    }))

  it.effect("encodeStream: comma-terminated chunks that decode back", () =>
    Effect.gen(function* () {
      const events = [{ _tag: "Heartbeat" as const }, { _tag: "UserRenamed" as const, id: 1, from: "a", to: "b" }]
      const chunks = yield* Stream.runCollect(Haus.encodeStream(AppEvent)(Stream.fromIterable(events)))
      expect(chunks.join("")).toBe('Heartbeat,\nUserRenamed { id: 1, from: "a", to: "b" },\n')
      const back = yield* Stream.runCollect(Haus.decodeStream(AppEvent)([chunks.join("")]))
      expect(back).toEqual(events)
    }))

  it.effect("schema violations fail with HausSchemaError", () =>
    Effect.gen(function* () {
      const e = yield* Effect.flip(Haus.encode(Order)({ id: "x" } as never))
      expect(e._tag).toBe("HausSchemaError")
    }))
})
