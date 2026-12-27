/** What a stranger's data can do to a server that decodes it with this package, beyond what the core's own tests cover. */
import { describe, expect, it } from "@effect/vitest"
import { Effect, Redacted, Result, Schema, Stream } from "effect"
import * as Haus from "../src/index.js"
import { compileText, failureOf } from "./support.js"

const SECRET = "hunter2-secret"

describe("data can't pose as a value of Effect's own types", () => {
  const data = `{ "~effect/BigDecimal": 1, "~effect/time/DateTime": 1, "~effect/DateTime": 1, "~effect/time/Duration": 1, _tag: "Zoned" }`

  it.each([
    ["BigDecimal", Schema.BigDecimal],
    ["DateTimeUtc", Schema.DateTimeUtc],
    ["DateTimeZoned", Schema.DateTimeZoned],
    ["Duration", Schema.Duration],
    ["Uint8Array", Schema.Uint8Array],
  ])("%s", (_, schema) => {
    expect(failureOf(Haus.decode(schema as Schema.Codec<unknown>)(data))).toMatchObject({ _tag: "HausSchemaError", code: "type-mismatch", place: "$" })
  })

  it("beside Schema.Unknown in a union, what they don't take is still Unknown's", () => {
    expect(Effect.runSync(Haus.decode(Schema.Union([Schema.Uint8Array, Schema.Unknown]))("1"))).toBe(1n)
    expect(Effect.runSync(Haus.decode(Schema.Union([Schema.Duration, Schema.Unknown]))("A"))).toEqual({ _tag: "A" })
  })

  it.each([`{ "~effect/BigDecimal": 1 }`, `Utc { "~effect/DateTime": 1, "~effect/time/DateTime": 1 }`])("%s decoded without a schema is written back", (text) => {
    const back = Haus.decode(Schema.Unknown)(text).pipe(Effect.flatMap((v) => Haus.encode(Schema.Unknown, { style: "compact" })(v)))
    expect(Effect.runSync(back)).toBe(text)
  })
})

describe("fields named as what every object inherits", () => {
  const { schemas } = compileText(`type Opt = { constructor?: String, toString?: Any }\ntype Req = { valueOf: Any }\ntype Case = < A { constructor?: String } >\n`)

  it("missing, they are missing", () => {
    expect(Object.keys(Effect.runSync(Haus.decode(schemas["Opt"]!)("{}")) as object)).toEqual([])
    expect(Effect.runSync(Haus.fromJson(schemas["Opt"]!)("{}"))).toEqual({})
    expect(Effect.runSync(Haus.decode(schemas["Case"]!)("A {}"))).toEqual({ _tag: "A" })
    expect(failureOf(Haus.decode(schemas["Req"]!)("{}"))).toMatchObject({ code: "missing-field", place: "$" })
  })

  it("given, they are data", () => {
    expect(Effect.runSync(Haus.decode(schemas["Opt"]!)(`{ constructor: "x" }`))).toEqual({ constructor: "x" })
  })
})

describe("the work grows with the data, not with the schema", () => {
  it("a literal is found, not looked for: 80 million comparisons if each were tried", () => {
    const words = Schema.Array(Schema.Literals(Array.from({ length: 4000 }, (_, i) => `word-${i}`)))
    const numbers = Schema.Array(Schema.Literals(Array.from({ length: 4000 }, (_, i) => i + 0.5)))
    const start = performance.now()
    expect(Effect.runSync(Haus.decode(words)(`[${Array(20_000).fill(`"word-3999"`).join(",")}]`))).toHaveLength(20_000)
    expect(Effect.runSync(Haus.decode(numbers)(`[${Array(20_000).fill("3999.5").join(",")}]`)).at(-1)).toBe(3999.5)
    expect(performance.now() - start).toBeLessThan(3000)
    expect(failureOf(Haus.decode(words)(`["word-4000"]`))).toMatchObject({ code: "type-mismatch", place: "$[0]" })
    expect(failureOf(Haus.decode(numbers)(`["0.5"]`))).toMatchObject({ code: "type-mismatch" })
  }, 60_000)

  const text = Schema.String.check(Schema.isMinLength(5))
  it.each([
    ["a tagged struct", (n: Schema.Codec<unknown>) => Schema.Union([Schema.TaggedStruct("Foo", { value: n }), Schema.Struct({ value: n }), text])],
    ["an Option", (n: Schema.Codec<unknown>) => Schema.Union([Schema.Option(n), Schema.Struct({ value: n }), text])],
  ])("a recursive union of a struct and %s, which Effect would both try at each level, is refused", (_, union) => {
    const N: Schema.Codec<unknown> = union(Schema.suspend(() => N)) as unknown as Schema.Codec<unknown>
    expect(() => Haus.decode(N)).toThrow(/can't be told apart/)
  })

  it("a recursive union of tagged structs, an open one too, is not", () => {
    const N: Schema.Codec<unknown> = Haus.OpenUnion([Schema.TaggedStruct("Foo", { value: Schema.suspend(() => N) }), Schema.TaggedStruct("End", {})]) as unknown as Schema.Codec<unknown>
    expect(Effect.runSync(Haus.decode(N)("Foo { value: End }"))).toEqual({ _tag: "Foo", value: { _tag: "End" } })
  })
})

describe("errors", () => {
  it("a key that is longer escaped than the text limit gives an error, not a defect", () => {
    const e = failureOf(Haus.fromJson(Schema.Record(Schema.String, Schema.Number))(`{ "${"\u2028".repeat(2_200_000)}": "x" }`))
    expect(e).toMatchObject({ code: "type-mismatch" })
    expect(e.message.length).toBeLessThan(200)
  })

  it("a message with several issues shows no key of the data whole or raw", () => {
    const Two = Schema.Record(Schema.String, Schema.Union([Schema.Struct({ a: Schema.Int }), Schema.Struct({ b: Schema.Int })]))
    const long = failureOf(Haus.decode(Two)(`{ ${"k".repeat(100_000)}: { a: 1.5, b: 1.5 } }`))
    expect(long.code).toBe("not-an-integer")
    expect(long.message.length).toBeLessThan(200)
    expect(failureOf(Haus.decode(Two)(`{ "\\u{202E}": { a: 1.5, b: 1.5 } }`)).message).not.toContain("\u202e")
  })

  it("a codec's type whose value the schema rejects has the schema's error, not codec-rejected (spec §13.4)", () => {
    const { schemas } = compileText("type N = { v: Int32 }\ntype R = { first: N, second?: N }\n")
    const wrapped = Haus.codec(schemas["N"]!, { decode: (n: unknown) => Result.succeed({ n }), encode: (w: { n: unknown }) => Result.succeed(w.n) })
    const refusing = Haus.codec(schemas["N"]!, (base) => base.pipe(Schema.check(Schema.makeFilter(() => "not today"))))
    for (const codec of [wrapped, refusing]) {
      const decode = Haus.decode(schemas["R"]!, codec as never)
      expect(failureOf(decode("{ first: { v: 99999999999 } }"))).toMatchObject({ _tag: "HausSchemaError", code: "out-of-range", place: "$.first.v" })
      expect(failureOf(decode("{ first: {} }"))).toMatchObject({ _tag: "HausSchemaError", code: "missing-field", place: "$.first" })
    }
    // The first error is the codec's: a later one of the schema doesn't replace it.
    expect(failureOf(Haus.decode(schemas["R"]!, refusing as never)("{ first: { v: 1 }, second: {} }"))).toMatchObject({ _tag: "HausCodecRejected", place: "$.first", message: "not today" })
  })
})

describe("Schema.RedactedFromValue: errors show nothing of the value", () => {
  const Key = Schema.RedactedFromValue(Schema.Number)
  const shown = (e: Haus.HausError) => `${e.message} ${JSON.stringify(e)} ${String(e)}`

  it.each([
    ["itself", Key, `"${SECRET}"`, "invalid-secret", "$"],
    ["a field", Schema.Struct({ k: Key }), `{ k: "${SECRET}" }`, "invalid-secret", "$.k"],
    ["a map", Schema.Record(Schema.String, Key), `{ k: "${SECRET}" }`, "invalid-secret", "$.k"],
    ["an Option", Schema.Struct({ k: Schema.Option(Key) }), `{ k: Some("${SECRET}") }`, "invalid-secret", "$.k"],
    ["around it", Schema.Array(Schema.Struct({ k: Key })), `["${SECRET}"]`, "type-mismatch", "$[0]"],
  ])("%s", (_, schema, text, code, place) => {
    const e = failureOf(Haus.decode(schema as Schema.Codec<unknown>)(text))
    expect(e).toMatchObject({ code, place })
    expect(shown(e)).not.toContain(SECRET)
  })

  it("from JSON", () => {
    const e = failureOf(Haus.fromJson(Schema.Struct({ k: Key }))(`{ "k": "${SECRET}" }`))
    expect(e).toMatchObject({ code: "invalid-secret", place: "$.k" })
    expect(shown(e)).not.toContain(SECRET)
  })

  it("encoding", () => {
    const e = failureOf(Haus.encode(Schema.Struct({ k: Schema.RedactedFromValue(Haus.Float32) }))({ k: Redacted.make(1.234e39) }))
    expect(shown(e)).not.toContain("1.234")
  })

  it("a field beside it keeps its message", () => {
    expect(failureOf(Haus.decode(Schema.Struct({ k: Key, n: Schema.Number }))(`{ k: 1, n: "x" }`)).message).toContain(`got a string "x"`)
  })
})

describe("a stream's source is closed when the decoding ends", () => {
  const Item = Schema.Struct({ a: Schema.Number })
  /** One chunk, then a client that stalls. */
  const stalling = {
    effect: (closed: () => void, chunk: string) => Stream.make(chunk).pipe(Stream.concat(Stream.never), Stream.ensuring(Effect.sync(closed))),
    web: (closed: () => void, chunk: string) => {
      let first = true
      return new ReadableStream<Uint8Array>({
        pull: (c) => {
          if (!first) return new Promise(() => {})
          first = false
          c.enqueue(new TextEncoder().encode(chunk))
          return undefined
        },
        cancel: closed,
      })
    },
  }

  for (const kind of ["effect", "web"] as const) {
    it.live.each([
      ["interrupted while it waits", "{ a: 1 },", Stream.runDrain],
      ["at an error", `{ a: "x" },`, Stream.runDrain],
      ["when enough is taken", "{ a: 1 },", (s: Stream.Stream<unknown, unknown>) => Stream.runDrain(Stream.take(s, 1))],
    ] as const)(`${kind}: %s`, ([, chunk, run]) =>
      Effect.gen(function* () {
        let closed = 0
        const source = stalling[kind](() => void closed++, chunk) as Stream.Stream<string>
        yield* Effect.exit(run(Haus.decodeStream(Item)(source)).pipe(Effect.timeout(50)))
        yield* Effect.sleep(20)
        expect(closed).toBe(1)
      }))
  }
})

describe("a source that fails", () => {
  const gone = new Error("client gone")
  const encode = (text: string) => new TextEncoder().encode(text)
  const sources = {
    web: (chunks: ReadonlyArray<string>, error: unknown) => {
      let i = 0
      return new ReadableStream<Uint8Array>({ pull: (c) => (i < chunks.length ? c.enqueue(encode(chunks[i++]!)) : c.error(error)) }, { highWaterMark: 0 })
    },
    iterable: async function* (chunks: ReadonlyArray<string>, error: unknown) {
      for (const chunk of chunks) yield encode(chunk)
      throw error
    },
  }
  /** The values, then the error. */
  const events = <E>(stream: Stream.Stream<unknown, E>) =>
    Effect.gen(function* () {
      const got: unknown[] = []
      yield* Stream.runForEach(stream, (x) => Effect.sync(() => void got.push(x))).pipe(Effect.catch((e) => Effect.sync(() => void got.push(e))))
      return got
    })

  for (const kind of ["web", "iterable"] as const) {
    it.live(`${kind}: a HausSourceError with its cause, after the values complete before it; an open one is dropped`, () =>
      Effect.gen(function* () {
        for (const requireTerminator of [false, true]) {
          const options = { requireTerminator }
          const values = yield* events(Haus.decodeStream(Schema.Finite)(sources[kind](["1, 2", ", 3"], gone), options))
          expect(values).toMatchObject([1, 2, { _tag: "HausSourceError", message: "the source failed: client gone" }])
          expect((values[2] as Haus.HausSourceError).cause).toBe(gone)
          expect(yield* events(Haus.decodeJsonLines(Schema.Finite)(sources[kind](["1\n2", "\n3"], gone), options))).toMatchObject([1, 2, { _tag: "HausSourceError" }])
        }
        // An error in a value complete before it comes first.
        expect(yield* events(Haus.decodeStream(Schema.Finite)(sources[kind](["1, A, 3"], gone)))).toMatchObject([1, { code: "type-mismatch" }])
        expect(yield* events(Haus.decodeStream(Schema.Finite)(sources[kind](["1, [2 3], 4"], gone)))).toMatchObject([1, { code: "missing-comma" }])
      }))
  }

  it.live("the message is bounded and escaped, whatever is thrown; the JSON form has no cause", () =>
    Effect.gen(function* () {
      const long = (yield* events(Haus.decodeStream(Schema.Finite)(sources.web([], new Error("\u202e" + "x".repeat(100_000))))))[0] as Haus.HausSourceError
      expect(long.message.length).toBeLessThan(300)
      expect(long.message).not.toContain("\u202e")
      expect(JSON.parse(JSON.stringify(long))).toEqual({ _tag: "HausSourceError", message: long.message })
      expect(Haus.errorJson(long)).toBeUndefined()
      for (const thrown of [undefined, null, Object.create(null)]) {
        expect(yield* events(Haus.decodeStream(Schema.Finite)(sources.iterable([], thrown)))).toMatchObject([{ _tag: "HausSourceError" }])
      }
    }))

  it.live("an Effect Stream fails with its own error", () =>
    Effect.gen(function* () {
      expect(yield* events(Haus.decodeStream(Schema.Finite)(Stream.concat(Stream.make("1, 2"), Stream.fail("mine"))))).toEqual([1, "mine"])
    }))

  it.live("a web stream is cancelled once, and one read to its end not at all", () =>
    Effect.gen(function* () {
      for (const [chunk, expected] of [["1,", 0], ["A,", 1]] as const) {
        let cancelled = 0
        let given = false
        const source = new ReadableStream<Uint8Array>({
          pull: (c) => (given ? c.close() : ((given = true), c.enqueue(encode(chunk)))),
          cancel: () => void cancelled++,
        }, { highWaterMark: 0 })
        yield* events(Haus.decodeStream(Schema.Finite)(source))
        expect([cancelled, source.locked]).toEqual([expected, false])
      }
    }))
})

describe("requireTerminator", () => {
  const codes = (stream: Stream.Stream<unknown, Haus.HausError | Haus.HausSourceError>) =>
    Stream.runCollect(stream).pipe(Effect.match({ onSuccess: (xs) => Array.from(xs), onFailure: (e) => ("code" in e ? e.code : e._tag) }))

  it.effect("a last value without its comma, or line feed, may be cut off: stream-truncated", () =>
    Effect.gen(function* () {
      const values = Haus.decodeStream(Schema.Finite)
      const lines = Haus.decodeJsonLines(Schema.Finite)
      const required = { requireTerminator: true }
      expect(yield* codes(values(["1, 12"]))).toEqual([1, 12])
      expect(yield* codes(values(["1, 12"], required))).toBe("stream-truncated")
      expect(yield* codes(values(["1, 123, // end"], required))).toEqual([1, 123])
      expect(yield* codes(values(Stream.make("1, 12"), required))).toBe("stream-truncated")
      expect(yield* codes(lines(["1\n12"]))).toEqual([1, 12])
      expect(yield* codes(lines(["1\n12"], required))).toBe("stream-truncated")
      expect(yield* codes(lines(["1\n123\n"], required))).toEqual([1, 123])
      // The limits beside it still hold.
      expect(yield* codes(values(["1, [[1]],"], { ...required, maxDepth: 1 }))).toBe("nesting-too-deep")
    }))
})
