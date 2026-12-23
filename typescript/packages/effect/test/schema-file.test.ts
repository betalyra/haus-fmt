import { HausSchemaFileError, parseSchemaFile, Sources } from "@haus-fmt/haus/internal"
import { nodeFiles } from "@haus-fmt/haus/node"
import { describe, expect, it } from "@effect/vitest"
import { DateTime, Effect, Exit, Option, Schema } from "effect"
import { readFileSync } from "node:fs"
import { fileURLToPath } from "node:url"
import * as Haus from "../src/index.js"
import { compileText } from "./support.js"

const repo = (path: string) => fileURLToPath(new URL(`../../../../${path}`, import.meta.url))
const read = (path: string) => readFileSync(repo(path), "utf8")
/** A schema file of the repo, read (synchronously, with `@haus-fmt/haus`'s `nodeFiles`) and compiled (the official packages are built in). */
const compileFile = (path: string) => {
  const sources = Sources.readSync(repo(path), nodeFiles)
  if (sources._tag === "Failure") throw sources.failure
  return Effect.runSync(Haus.compile(sources.success))
}

const compile = (text: string) => compileText(text).schemas
const decodeWith = (text: string, name: string, data: string) => Effect.runSyncExit(Haus.decode(compile(text)[name]!)(data))
const decoded = (text: string, name: string, data: string): any => {
  const exit = decodeWith(text, name, data)
  if (Exit.isFailure(exit)) throw new Error(String(exit.cause))
  return exit.value
}
const thrown = (f: () => unknown): unknown => {
  try {
    f()
  } catch (e) {
    return e
  }
  throw new Error("expected an error")
}
const schemaError = (text: string) => {
  try {
    parseSchemaFile(text)
  } catch (e) {
    if (e instanceof HausSchemaFileError) return e.message
    throw e
  }
  return "no error"
}

describe("schema files", () => {
  it("compile a record that reaches its own record case by name (found by the schema-file fuzzer)", () => {
    const schema = "type C = { s: < S B | N >, o?: < T B > }\ntype B = C"
    const v = decoded(schema, "C", "{ s: S { s: S { s: N }, o: T { s: N } } }")
    expect(v.s._tag).toBe("S")
    expect(v.s.s._tag).toBe("S")
    expect(v.s.o._tag).toBe("T")
    expect(Exit.isFailure(decodeWith(schema, "C", "{ s: S { s: 1 } }"))).toBe(true)
  })

  it("decode the examples with their schemas", () => {
    const thread = decoded(read("examples/thread.schema.haus"), "Root", read("examples/thread.haus"))
    expect(thread._tag).toBe("Comment")
    expect(typeof thread.likes).toBe("bigint")
    expect(thread.at).toBe("2026-11-01T09:00:00Z")
    expect(thread.replies[0]._tag).toBe("Comment")

    const tour = Effect.runSync(Haus.decode(compileFile("examples/syntax-tour.schema.haus").schemas.Root!)(read("examples/syntax-tour.haus"))) as any
    expect(typeof tour.price).toBe("string")
    expect(Option.isOption(tour.timeout)).toBe(true)
    expect(tour).not.toHaveProperty("owner")
  })

  it("maps the prelude and std modules", () => {
    const schema = `
      import std/time (Date, Instant)
      type Money = closed < Money Decimal Currency >
      type Currency = < >
      type Root = {
        name: String, n: Int, small: UInt8, f: Float64, d: Decimal, ok: Bool, raw: Bytes,
        day: Date, at: Instant, price: Money, nick: Maybe String, tags: Map Int, note?: String,
      }`
    const v = decoded(schema, "Root", `{
      name: "a", n: 12345678901234567890, small: 255, f: 1.5, d: 19.90, ok: True, raw: x"ff00",
      day: Date("2026-11-08"), at: Instant("2026-11-08T10:00:00Z"), price: Money(19.90, EUR),
      nick: Some("x"), tags: { a: 1, b: 2 },
    }`)
    expect(v.n).toBe(12345678901234567890n)
    expect(v.small).toBe(255)
    expect(v.d).toBe("19.90")
    expect(v.at).toBe("2026-11-08T10:00:00Z")
    expect(v.raw).toEqual(new Uint8Array([255, 0]))
    expect(v.day).toBe("2026-11-08")
    expect(v.price).toEqual({ _tag: "Money", values: ["19.90", "EUR"] })
    expect(v.nick).toEqual(Option.some("x"))
    expect(v.tags).toEqual({ a: 1n, b: 2n })
    expect(Exit.isFailure(decodeWith(schema.replace("small: UInt8", "small: Int8"), "Root", "{ small: 255 }"))).toBe(true)
  })

  it("the defaults keep the value: Decimal and std/time types are their text (spec §13.4)", () => {
    const schema = `import std/time (Instant, ZonedDateTime)
type Root = { d: Array Decimal, i: Instant, z: ZonedDateTime }`
    const s = compile(schema).Root!
    const text = `{ d: [-0, 15e2, 1.5e-3, 19.90, -0.00e-5], i: Instant("2026-11-13T10:00:00.123456789+01:00"), z: ZonedDateTime("2026-11-07T10:00:00+01:00[Europe/Atlantis]") }`
    const v = Effect.runSync(Haus.decode(s)(text)) as any
    expect(v.d).toEqual(["-0", "15e2", "1.5e-3", "19.90", "-0.00e-5"])
    expect(Effect.runSync(Haus.encode(s, { style: "compact" })(v))).toBe(text)
    // Text that isn't one number literal is never written.
    const bad = Effect.runSyncExit(Haus.encode(s)({ ...v, d: ["19,90"] }))
    expect(Exit.isFailure(bad)).toBe(true)
  })

  it("the lossy Effect types are codecs: Instant and ZonedDateTime as DateTime", () => {
    const schema = `import std/time (Instant, ZonedDateTime)
type Root = { i: Instant, z: ZonedDateTime }`
    const s = compile(schema).Root!
    // A group: this schema (typed loosely here) doesn't say which types it contains.
    const dateTimes = Haus.codecs(Haus.instantAsDateTime, Haus.zonedDateTimeAsDateTime)
    const roundTrip = (text: string) =>
      Effect.runSync(Effect.flatMap(Haus.decode(s, dateTimes)(text), (v) => Haus.encode(s, dateTimes)(v, { style: "compact" })))
    const v = Effect.runSync(Haus.decode(s, dateTimes)(`{ i: Instant("2026-11-07T10:00:00Z"), z: ZonedDateTime("2026-11-07T10:00:00+01:00[Europe/Berlin]") }`)) as any
    expect(DateTime.isDateTime(v.i) && DateTime.isUtc(v.i)).toBe(true)
    expect(DateTime.isDateTime(v.z) && DateTime.isZoned(v.z)).toBe(true)
    // What they drop: digits below the millisecond, the offset and fraction as written.
    expect(roundTrip(`{ i: Instant("2026-11-13T10:00:00.250999+01:00"), z: ZonedDateTime("2026-11-07T10:00:00.000+01:00[Europe/Berlin]") }`))
      .toBe(`{ i: Instant("2026-11-13T09:00:00.250Z"), z: ZonedDateTime("2026-11-07T10:00:00+01:00[Europe/Berlin]") }`)
    // A zone that is an offset keeps its brackets: what is written is always valid.
    expect(roundTrip(`{ i: Instant("2026-11-07T10:00:00Z"), z: ZonedDateTime("2026-11-07T10:00:00+01:00[+01:00]") }`))
      .toBe(`{ i: Instant("2026-11-07T10:00:00Z"), z: ZonedDateTime("2026-11-07T10:00:00+01:00[+01:00]") }`)
    // A zone Intl doesn't know is an error (std/time alone accepts it).
    expect(Exit.isFailure(Effect.runSyncExit(Haus.decode(s, dateTimes)(`{ i: Instant("2026-11-07T10:00:00Z"), z: ZonedDateTime("2026-11-07T10:00:00+01:00[Europe/Atlantis]") }`)))).toBe(true)
    // A DateTime std/time can't write is an encoding error, never invalid haus.
    const far = { i: DateTime.makeUnsafe("+012026-01-01T00:00:00Z"), z: DateTime.makeZonedUnsafe(0, { timeZone: "Europe/Berlin" }) }
    expect(Exit.isFailure(Effect.runSyncExit(Haus.encode(s, dateTimes)(far as any)))).toBe(true)
  })

  it("Int is a bigint of any size and writes back unchanged", () => {
    const text = "340282366920938463463374607431768211457" // 2^128 + 1
    const Root = compile("type Root = Int").Root!
    const v = Effect.runSync(Haus.decode(Root)(text))
    expect(v).toBe(2n ** 128n + 1n)
    expect(Effect.runSync(Haus.encode(Root)(v))).toBe(text)
  })

  it("variants: enums, payloads, positional values, open variants", () => {
    const schema = `
      type Level = closed < Debug | Info >
      type Shape = closed < Circle { r: Float64 } | Point Float64 Float64 | Empty >
      type Theme = < Light | Dark >
      type Root = { level: Level, shapes: Array Shape, theme: Theme }`
    const v = decoded(schema, "Root", `{ level: Info, shapes: [Circle { r: 1 }, Point(1, 2), Empty], theme: Sepia }`)
    expect(v.level).toBe("Info")
    expect(v.shapes).toEqual([{ _tag: "Circle", r: 1 }, { _tag: "Point", values: [1, 2] }, { _tag: "Empty" }])
    expect(v.theme).toMatchObject({ _tag: "@unknown", tag: "Sepia" })
    expect(Exit.isFailure(decodeWith(schema, "Root", `{ level: Trace, shapes: [], theme: Light }`))).toBe(true)
  })

  it("a case whose one argument names a record is a record case (spec §15)", () => {
    const { schemas } = compileText(`
      type Rec = { w: Int32, tags?: Array String }
      type Alias = Rec
      type Alias2 = Alias
      type Page a = { w: a, tags?: Array String }
      type Inline = < Box { w: Int32, tags?: Array String } | Empty >
      type Paren = < Box ({ w: Int32, tags?: Array String }) | Empty >
      type Named = < Box Rec | Empty >
      type Chain = < Box Alias2 | Empty >
      type Applied = < Box (Page Int32) | Empty >
      type Id a = a
      type ById = < Box (Id Rec) | Empty >
      type GenBox a = < Box a | Empty >
      type Gen = GenBox Rec`)
    const run = <A>(e: Effect.Effect<A, unknown>) => Effect.runSync(e)
    for (const text of [`Box { w: 1 }`, `Box({ w: 1, tags: ["a"] })`, `Box { w: 1, extra: 2 }`, `Empty`]) {
      const value = (name: string) => run(Haus.decode(schemas[name]!)(text))
      const json = (name: string) => run(Haus.toJson(schemas[name]!)(value(name)))
      for (const name of ["Paren", "Named", "Chain", "Applied", "ById"]) {
        expect(value(name), `${name}: ${text}`).toEqual(value("Inline"))
        expect(json(name), `${name}: ${text}`).toBe(json("Inline"))
        expect(run(Haus.fromJson(schemas[name]!)(json("Inline")))).toEqual(value("Inline"))
      }
    }
    expect(run(Haus.toJson(schemas.Named!)({ _tag: "Box", w: 1 }))).toBe(`{"_tag":"Box","w":1}`)
    // A type parameter is never a record, even where its argument is one.
    const gen = run(Haus.decode(schemas.Gen!)(`Box { w: 1 }`))
    expect(gen).toEqual({ _tag: "Box", values: [{ w: 1 }] })
    expect(run(Haus.toJson(schemas.Gen!)(gen))).toBe(`{"_tag":"Box","value":{"w":1}}`)
    // A codec can't give the record another host type where its fields sit beside `_tag`.
    const toNumber = Haus.codec(schemas.Rec as Haus.Named<Schema.Codec<{ readonly w: number }>, "Rec">, (base) => base)
    for (const name of ["Named", "Chain", "ById"]) {
      const e = thrown(() => Haus.decode(schemas[name]!, toNumber as never))
      expect(e).toBeInstanceOf(Haus.HausSchemaError)
      expect(e).toMatchObject({ code: "codec-unreachable", message: expect.stringContaining("the codec for ./main#Rec can't apply in the record case Box") })
    }
  })

  it("encodes back to the same text", () => {
    const schema = `
      type Money = closed < Money Decimal < > >
      type Shape = closed < Circle { r: Float64 } | Point Float64 Float64 | Empty >
      type Root = { shapes: Array Shape, price: Money, tags: Map Decimal }`
    const s = compile(schema).Root!
    const text = `{ shapes: [Circle { r: 1 }, Point(1, 2), Empty], price: Money(19.90, EUR), tags: { a: 1.50 } }`
    const v = Effect.runSync(Haus.decode(s)(text))
    expect(Effect.runSync(Haus.encode(s, { style: "compact" })(v))).toBe(text)
  })

  it("closed records reject other fields; open ones ignore them", () => {
    const schema = `type Closed = closed { a: Int }\ntype Open = { a: Int }`
    expect(Exit.isFailure(decodeWith(schema, "Closed", "{ a: 1, b: 2 }"))).toBe(true)
    expect(decoded(schema, "Open", "{ a: 1, b: 2 }")).toEqual({ a: 1n })
  })

  it("spread: composing variants and records", () => {
    const { schemas, streams } = compileFile("examples/syntax-tour.schema.haus")
    expect(streams.has("ServerEvents")).toBe(true)
    const app = Effect.runSync(Haus.decode(schemas.AppEvent!)("Heartbeat"))
    expect(app).toEqual({ _tag: "Heartbeat" })
    const unknown = Effect.runSync(Haus.decode(schemas.ServerEvents!)("PaymentReceived { id: 1, amount: Money(1, EUR) }"))
    expect(unknown).toMatchObject({ _tag: "@unknown", tag: "PaymentReceived" })
  })

  it("open by default, closed on request; a spread type's own closed decides, not what it copies", () => {
    const schema = `
      type Status = < Pending | Done >
      type Fixed = closed < Pending | Done >
      type Base = < A >
      type ClosedBase = closed < A >
      type Both = closed < ...Base | B >
      type Some = < ...ClosedBase | B >
      type Ent = { a: Int }
      type R1 = closed { ...Ent, b: Int }
      type R2 = { b: Int, ...Ent }`
    expect(decoded(schema, "Status", "Archived")).toMatchObject({ _tag: "@unknown", tag: "Archived" })
    expect(Exit.isFailure(decodeWith(schema, "Fixed", "Archived"))).toBe(true)
    expect(decoded(schema, "Both", "A")).toBe("A")
    expect(Exit.isFailure(decodeWith(schema, "Both", "C"))).toBe(true)
    expect(decoded(schema, "Some", "C")).toMatchObject({ tag: "C" })
    expect(Exit.isFailure(decodeWith(schema, "R1", "{ a: 1, b: 2, c: 3 }"))).toBe(true)
    expect(decoded(schema, "R2", "{ a: 1, b: 2, c: 3 }")).toEqual({ b: 2n, a: 1n })
  })

  it("generic and recursive types", () => {
    const schema = `
      type List a = closed < Nil | Cons a (List a) >
      type Tree = closed < Node { value: Int, children: Array Tree } >
      type Root = { list: List String, tree: Tree, result: Result String Int }`
    const v = decoded(schema, "Root", `{ list: Cons("a", Cons("b", Nil)), tree: Node { value: 1, children: [Node { value: 2, children: [] }] }, result: Ok(1) }`)
    expect(v.list).toEqual({ _tag: "Cons", values: ["a", { _tag: "Cons", values: ["b", { _tag: "Nil" }] }] })
    expect(v.tree.children[0].value).toBe(2n)
    expect(v.result).toEqual({ _tag: "Ok", values: [1n] })
  })

  it("reports errors with positions", () => {
    expect(schemaError("type A = B")).toBe("unknown type B at 1:10")
    expect(schemaError("type A = Date")).toContain("import std/time (Date)")
    expect(schemaError("type A = B\ntype B = A")).toContain("refers to itself without a record")
    expect(schemaError("type T a = < L a | N (T (Array a)) >")).toContain("passes its parameter a to itself inside a bigger type")
    expect(schemaError("type A = { a: Int, a: String }")).toContain("field a appears twice")
    expect(schemaError("type A = < X | X >")).toContain("tag X appears twice")
    expect(schemaError("type A = Maybe")).toContain("needs 1 argument")
    expect(schemaError("type E = < A >\ntype B = < ...E | A >")).toContain("tag A appears twice (from ...E)")
    expect(schemaError("type E = { x: Int }\ntype B = < ...E >")).toContain("E is not a variant")
    expect(schemaError("type A = < X | ...B >\ntype B = < Y | ...A >")).toContain("spreads itself")
    expect(schemaError("type P a = < A a >\ntype B = < ...P >")).toContain("only a type without parameters can be spread")
    expect(schemaError("type E r = < A | ...r >")).toContain("row parameters (...r) aren't supported")
    expect(schemaError("type S = Stream Int\ntype R = { s: S }")).toContain("a stream can only be the whole file")
    expect(schemaError("import std/time (Dat)")).toContain("std/time has no type Dat")
    expect(schemaError("import other/x (A)")).toContain("expected a module like std/time, @org/name or ./file")
    expect(schemaError("import .x (A)")).toContain("unknown module .x")
    expect(schemaError("type A = < X | >")).toContain("expected a tag or ...Name after '|'")
    expect(schemaError("import @haus-fmt/money (Money)")).toContain("no module resolver")
    expect(schemaError("type A = { d: Date(1) }")).toContain("expected")
    expect(schemaError("type A = { x: _ }")).toContain("open by default")
    expect(schemaError("type A = < X | ... >")).toContain("a type name after '...'")
    expect(schemaError("type A = closed < >")).toContain("needs at least one tag")
    expect(schemaError("type A = {| a: Int |}")).toContain("write closed { … }")
    expect(schemaError("type A = " + "(".repeat(500) + "Int" + ")".repeat(500))).toContain("nested deeper")
  })

  it("prints TypeScript declarations", () => {
    const path = "examples/syntax-tour.schema.haus"
    const d = Haus.schemaDeclarations(compileFile(path).file)
    // The entry file's id is its path from the build's root (spec §13.3, "Identity").
    expect(d).toContain(`export type Level<C$ = {}> = Haus$.Lookup<C$, "./syntax-tour#Level", "Debug" | "Info" | "Warn" | "Error">;`)
    expect(d).toContain(`export declare const Root: Haus$.Named<Schema$.Codec<Root>, "./syntax-tour#Root", Root$F, `)
    expect(d).toContain(`interface Root$F extends Haus$.TypeLambda { readonly type: Root<this["C"]> }`)
    // Every type of the prelude can have a codec (spec §13.4).
    expect(d).toContain(`readonly timeout: Option$.Option<Haus$.Lookup<C$, "prelude#Int", bigint>>`)
    expect(d).toContain(`readonly owner?: Haus$.Lookup<C$, "prelude#String", string>`)
    // Imported types are declared too, with their ids.
    expect(d).toContain(`type Money<C$ = {}> = Haus$.Lookup<C$, "@haus-fmt/money@1#Money", { readonly _tag: "Money"; readonly values: readonly [Haus$.Lookup<C$, "prelude#Decimal", Haus$.Decimal>, Currency<C$>] }>;`)
    expect(d).not.toContain("BigDecimal")
    expect(d).not.toContain("DateTime$")
    expect(d).toContain(`"@haus-fmt/money@1#Money"`)
    expect(d).toContain(`Haus$.Lookup<C$, "std/time#Date", Haus$.Date>`)
    const g = Haus.schemaDeclarations(parseSchemaFile("type List a = closed < Nil | Cons a (List a) >"))
    expect(g).toContain(`export type List<A, C$ = {}> = { readonly _tag: "Nil" } | { readonly _tag: "Cons"; readonly values: readonly [A, List<A, C$>] };`)
  })
})

describe("error locations", () => {
  it("leads to the value that failed", async () => {
    const { parseWithLocations } = await import("@haus-fmt/haus/internal")
    const schema = `type Root = { items: Array < Point Int Int | Box { size: Int } > , m: Maybe Int }`
    const cases: [string, string][] = [
      [`{ items: [Point(1, "x")], m: None }`, `"x"`],
      [`{ items: [Box { size: "big" }], m: None }`, `"big"`],
      [`{ items: [], m: Some("no") }`, `"no"`],
    ]
    for (const [data, bad] of cases) {
      const exit = decodeWith(schema, "Root", data)
      if (Exit.isSuccess(exit)) throw new Error("expected failure")
      const error = (exit.cause as any).reasons?.[0]?.error ?? (exit.cause as any).failures?.[0] ?? (exit.cause as any).error
      const [value] = parseWithLocations(data)
      const at = Haus.locateIssue(value!, error.path ?? [])
      expect(data.slice(at.start, at.end)).toBe(bad)
    }
  })
})

describe("standard modules", () => {
  it("std/time follows the profile, whatever the host type accepts", () => {
    const schema = `import std/time (Date, Instant, Duration)\ntype Root = { d: Date, i: Instant, p: Duration }`
    const ok = decoded(schema, "Root", `{ d: Date("2024-02-29"), i: Instant("2026-11-09T14:30:00+01:00"), p: Duration("PT1H30M") }`)
    expect(ok.i).toBe("2026-11-09T14:30:00+01:00")
    for (const bad of [`d: Date("2026-02-29")`, `i: Instant("2016-12-31T23:59:60Z")`, `i: Instant("2026-11-09 14:30:00Z")`, `p: Duration("PT")`]) {
      const data = `{ d: Date("2024-02-29"), i: Instant("2026-11-09T14:30:00Z"), p: Duration("PT1S"), ${bad} }`
      expect(Exit.isFailure(decodeWith(schema, "Root", data))).toBe(true)
    }
  })

  it("the checker knows exactly the types of spec/std", async () => {
    const { STD_MODULES } = await import("@haus-fmt/haus/internal")
    for (const [module, names] of Object.entries(STD_MODULES)) {
      const file = parseSchemaFile(read(`spec/${module}.schema.haus`))
      expect(file.definitions.map((d) => d.name)).toEqual(names)
    }
  })
})

describe("decodeStream from an Effect Stream", () => {
  it.effect("decodes chunks and passes source errors through", () =>
    Effect.gen(function* () {
      const { Stream, Data } = yield* Effect.promise(() => import("effect"))
      const Item = compile("type Item = { n: Int }").Item!
      const chunks = Stream.fromIterable(["{ n: 1 },\n{ n", ": 2 },\n"]).pipe(Stream.map((s) => new TextEncoder().encode(s)))
      const items = yield* Stream.runCollect(Haus.decodeStream(Item)(chunks))
      expect([...items]).toEqual([{ n: 1n }, { n: 2n }])

      class ReadError extends Data.TaggedError("ReadError")<{}> {}
      const failing = Stream.concat(Stream.make("{ n: 1 },"), Stream.fail(new ReadError()))
      const error = yield* Effect.flip(Stream.runCollect(Haus.decodeStream(Item)(failing)))
      expect(error).toBeInstanceOf(ReadError)
    }))
})
