/** What only a program can do to values (./host-cases.ts), with @haus-fmt/haus and with @haus-fmt/effect. Each gives a line, or fails with an error that has a code. */
import { Array, Effect, Match, Record, Result, Schema, String } from "effect"
import { Hex } from "effect/encoding"

export type Haus = typeof import("../../../../typescript/packages/haus/dist/index.js")
export type HausEffect = typeof import("../../../../typescript/packages/effect/dist/index.js")
export type Value = ReturnType<Haus["parse"]>

/** An error of the package's own, with what it says of itself. */
export class Refused extends Schema.TaggedError<Refused, { readonly brand: unique symbol }>()("Refused", { code: Schema.String, place: Schema.String, line: Schema.Finite, column: Schema.Finite }) {}
/** The call isn't what it should be, or the package failed with an error that isn't haus's: exit 1, never an answer. */
export class Unusable extends Schema.TaggedError<Unusable, { readonly brand: unique symbol }>()("Unusable", { message: Schema.String }) {}

const HasCode = Schema.Struct({
  code: Schema.String,
  /** The Effect package's errors. */
  place: Schema.optionalKey(Schema.String),
  path: Schema.optionalKey(Schema.Array(Schema.Union([Schema.String, Schema.Finite]))),
  line: Schema.optionalKey(Schema.Finite),
  column: Schema.optionalKey(Schema.Finite),
})
const hasCode = Schema.is(HasCode)

/** A thrown or failed thing as an error with a code. */
export const refusal = (haus: Haus) => (e: unknown): Refused | Unusable =>
  hasCode(e) ? Refused.make({ code: e.code, place: e.place ?? haus.formatPath(e.path ?? []), line: e.line ?? 0, column: e.column ?? 0 }) : Unusable.make({ message: `${e}` })
export const attempting = (haus: Haus) => <A>(f: () => A): Effect.Effect<A, Refused | Unusable> => Effect.try({ try: f, catch: refusal(haus) })

const unknown = (what: string): Effect.Effect<never, Unusable> => Effect.fail(Unusable.make({ message: `unknown ${what}` }))

// ── one way to call the two packages ─────────────────────────

/** A codec of the type with this id, whose host value is the type's own. */
interface OwnCodec {
  readonly id: string
  readonly reads: (value: unknown) => boolean
  readonly writes: (value: unknown) => boolean
}
interface Root {
  readonly decode: (text: string) => Effect.Effect<unknown, Refused | Unusable>
  /** The canonical form of what is written. */
  readonly encode: (value: unknown) => Effect.Effect<string, Refused | Unusable>
  /** The codes of its warnings. */
  readonly warnings: ReadonlyArray<string>
}
/** The type `Root` of a schema file. */
type Compile = (schema: string, codecs?: ReadonlyArray<OwnCodec>) => Effect.Effect<Root, Refused | Unusable>

const FILE = "main.schema.haus"
const idOf = (type: string): string => `./main#${type}`

/** The two packages' results, which are the same data. */
type Outcome<A> = { readonly _tag: "Success"; readonly success: A } | { readonly _tag: "Failure"; readonly failure: unknown }
interface Compiled {
  readonly types: Record.ReadonlyRecord<string, unknown>
  readonly warnings: ReadonlyArray<{ readonly code: string }>
}
/** The parts that are called here. Their own types follow the schema, which only a program has that knows it. */
interface Calls {
  readonly Sources: { readonly make: (entry: string, files: Record.ReadonlyRecord<string, string>) => Outcome<unknown> }
  readonly Schema: {
    readonly compile: (sources: unknown) => Outcome<Compiled>
    readonly withCodec: (schema: Compiled, codec: unknown) => Outcome<Compiled>
    readonly decode: (schema: Compiled, type: unknown) => (text: string) => Outcome<unknown>
    readonly encode: (schema: Compiled, type: unknown) => (value: unknown) => Outcome<Value>
  }
  readonly Codec: { readonly make: (type: unknown, pair: Pair) => unknown }
  readonly Result: { readonly succeed: (value: unknown) => unknown; readonly fail: (why: string) => unknown }
}
interface Pair {
  readonly decode: (value: unknown) => unknown
  readonly encode: (value: unknown) => unknown
}
const pairOf = ({ succeed, fail }: Calls["Result"], { reads, writes }: OwnCodec): Pair => ({
  decode: (value) => (reads(value) ? succeed(value) : fail("not this one")),
  encode: (value) => (writes(value) ? succeed(value) : fail("not this one")),
})

export const typescript = (haus: Haus, calls: Calls): Compile => {
  const result = <A>(f: () => Outcome<A>): Effect.Effect<A, Refused | Unusable> =>
    Effect.flatMap(attempting(haus)(f), (r) => (r._tag === "Success" ? Effect.succeed(r.success) : Effect.fail(refusal(haus)(r.failure))))
  return Effect.fn("typescript")(function* (text, codecs = []) {
    const { Sources, Schema: S, Codec, Result: R } = calls
    const sources = yield* result(() => Sources.make(FILE, { [FILE]: text }))
    const plain = yield* result(() => S.compile(sources))
    const schema = yield* Effect.reduce(codecs, () => plain, (before, codec) => result(() => S.withCodec(before, Codec.make({ _tag: "Type", id: codec.id }, pairOf(R, codec)))))
    const type = schema.types["Root"]
    return {
      decode: (value) => result(() => S.decode(schema, type)(value)),
      encode: (value) => Effect.map(result(() => S.encode(schema, type)(value)), haus.canonical),
      warnings: Array.map(schema.warnings, (w) => w.code),
    }
  })
}

/** The Effect that the package under test uses, which may be another copy than ours: its programs are run with it. */
interface ItsEffect {
  readonly runSync: (program: unknown) => Outcome<unknown>
  readonly result: (program: unknown) => unknown
}
interface EffectCalls {
  readonly Sources: { readonly make: (entry: string, files: Record.ReadonlyRecord<string, string>) => unknown }
  readonly compile: (sources: unknown) => unknown
  readonly codec: (type: unknown, pair: Pair) => unknown
  readonly decode: (type: unknown, ...codecs: ReadonlyArray<unknown>) => (text: string) => unknown
  readonly encodeValue: (type: unknown, ...codecs: ReadonlyArray<unknown>) => (value: unknown) => unknown
}
const HasSchemas = Schema.Struct({ schemas: Schema.Record(Schema.String, Schema.Unknown) })

export const effect = (haus: Haus, calls: EffectCalls, its: ItsEffect, itsResult: Calls["Result"]): Compile => {
  const run = (f: () => unknown): Effect.Effect<unknown, Refused | Unusable> =>
    Effect.flatMap(attempting(haus)(() => its.runSync(its.result(f()))), (r) => (r._tag === "Success" ? Effect.succeed(r.success) : Effect.fail(refusal(haus)(r.failure))))
  return Effect.fn("effect")(function* (text, codecs = []) {
    const sources = yield* run(() => calls.Sources.make(FILE, { [FILE]: text }))
    const compiled = yield* run(() => calls.compile(sources))
    const { schemas } = yield* Schema.decodeUnknownEffect(HasSchemas)(compiled).pipe(Effect.mapError((e) => Unusable.make({ message: e.message })))
    const own = yield* attempting(haus)(() => Array.map(codecs, (codec) => calls.codec(schemas[String.replace("./main#", "")(codec.id)], pairOf(itsResult, codec))))
    const isValue = (x: unknown): x is Value => haus.isValue(x)
    return {
      decode: (value) => run(() => calls.decode(schemas["Root"], ...own)(value)),
      encode: (value) => Effect.flatMap(run(() => calls.encodeValue(schemas["Root"], ...own)(value)), (v) => (isValue(v) ? Effect.succeed(haus.canonical(v)) : unknown("result of encodeValue"))),
      warnings: [],
    }
  })
}

// ── what the lines ask ───────────────────────────────────────

const DONE = "ok done"

const isObject = (x: unknown): x is Record<string, unknown> => typeof x === "object" && x !== null
const entriesOf = (holder: Record<string, unknown>): ReadonlyArray<readonly [unknown, unknown]> => (holder instanceof Map ? Array.fromIterable(holder) : Record.toEntries(holder))
const isLast = (x: unknown): x is Record<string, unknown> => isObject(x) && `${x["n"]}` === "9"
const put = (holder: object, key: unknown, value: unknown): void => {
  if (holder instanceof Map) holder.set(key, value)
  else Object.assign(holder, { [`${key}`]: value })
}
/** Ties the end of a chain to its start: `root` in the place of the object with `n: 9`; or, where that object is a tag's payload with the tag in it, the first such object as its `next`. */
const tie = (root: unknown, holder: unknown, tagged?: unknown): void => {
  if (!isObject(holder)) return
  const first = tagged ?? ("_tag" in holder && "n" in holder ? holder : undefined)
  if (isLast(holder)) {
    holder["next"] = first
    return
  }
  Array.forEach(entriesOf(holder), ([key, value]) => {
    if (!isLast(value) || "_tag" in value) return tie(root, value, first)
    put(holder, key, root)
  })
}

class Opaque {
  readonly inside = 1
}
const FOREIGN: Record.ReadonlyRecord<string, unknown> = { nothing: undefined, object: new Opaque(), function: () => 1, list: [new Opaque()], text: "x", "half-character": "\ud800" }

/** `Root` with a type in its place, a host value of it, and that value with another in the place. */
const placed = (where: string, type: string, value: string): { readonly schema: string; readonly around: (x: unknown) => unknown; readonly text: string } => {
  if (where === "field") return { schema: `type Root = { f: ${type} }`, around: (x) => ({ f: x }), text: `{ f: ${value} }` }
  if (where === "item") return { schema: `type Root = Array (${type})`, around: (x) => [x], text: `[${value}]` }
  return { schema: `type Root = ${type}`, around: (x) => x, text: value }
}

const foreign = (compile: Compile) => Effect.fn("foreign")(function* (where: string, what: string, type: string, value: string) {
  const { schema, around, text } = placed(where, type, value)
  const root = yield* compile(schema)
  const host = yield* root.decode(text)
  // The value of the type itself has to pass.
  yield* root.encode(host)
  const wrong = around(FOREIGN[what])
  yield* root.encode(where === "item" && Array.isArray(host) && Array.isArray(wrong) ? [...host, ...wrong] : wrong)
  return DONE
})

const cyclic = (compile: Compile) => Effect.fn("cyclic")(function* (type: string, value: string) {
  const root = yield* compile(`type T = { n: Int, next: ${type} }\ntype Root = T`)
  const host = yield* root.decode(value)
  tie(host, host)
  yield* root.encode(host)
  return DONE
})

const isNo = (value: unknown): boolean => value === "no"
const always = (): boolean => true
const never = (): boolean => false

const isRight = (value: unknown): boolean => !isNo(value)

/** The codecs of a line: what they read and write. */
const codecsOf = (what: string): ReadonlyArray<OwnCodec> => {
  const mine = (reads: OwnCodec["reads"], writes: OwnCodec["writes"], type = "Code"): OwnCodec => ({ id: idOf(type), reads, writes })
  return Match.value(what).pipe(
    Match.when("reads", () => [mine(isRight, always)]),
    Match.when("writes", () => [mine(always, isRight)]),
    Match.when("both", () => [mine(always, always)]),
    Match.when("unused", () => [mine(never, never, "Nope")]),
    Match.when("inner", () => [mine(never, always), mine(never, always, "Outer")]),
    Match.orElse(() => [mine(never, always)]),
  )
}

const codec = (compile: Compile) => Effect.fn("codec")(function* (what: string, schema: string, value: string) {
  const root = yield* compile(schema, codecsOf(what))
  if (Array.isReadonlyArrayNonEmpty(root.warnings)) return `err $ ${Array.headNonEmpty(root.warnings)}`
  const host = yield* root.decode(value)
  if (what !== "writes" && what !== "both") return DONE
  const plain = yield* compile(schema)
  const [written, expected] = yield* Effect.all([root.encode(host), Effect.flatMap(plain.decode(value), plain.encode)], { concurrency: 1 })
  return written === expected ? DONE : "ok another-value"
})

/** Constructors whose parts were changed since: TypeScript keeps no code from it that casts. */
const changedValue = (haus: Haus, shape: string, change: string, where: string): Value => {
  const { num, str, arr, rec, variant, parse } = haus
  if (shape === "array" || shape === "tag") {
    const inner = `${shape === "tag" ? "T(" : "["}1, "x"${shape === "tag" ? ")" : "]"}`
    const whole = parse(where === "inside" ? `[${inner}]` : inner)
    const part = where === "inside" && whole.kind === "array" ? whole.items[0] ?? whole : whole
    const parts = (part.kind === "array" ? part.items : part.kind === "variant" ? part.args : []) as Array<Value>
    parts[0] = whole
    return whole
  }
  const record = rec([["a", num("1")], ["b", str("x")]])
  const part = shape === "tag-record" ? variant("T", [record]) : record
  const whole = where === "inside" ? arr([part]) : part
  const fields = record.fields as Map<string, Value>
  Match.value(change).pipe(
    Match.when("add", () => fields.set("c", num("3"))),
    Match.when("remove", () => fields.delete("a")),
    Match.when("longer", () => fields.set("a", num("22222"))),
    Match.when("shorter", () => fields.set("b", str(""))),
    Match.when("deeper", () => fields.set("a", arr([arr([num("1")])]))),
    Match.orElse(() => fields.set("a", whole)),
  )
  return whole
}

/** The length of the canonical form of a container that holds the one before twice, so many times. */
const doubled = (haus: Haus) => (shape: string, steps: string): Effect.Effect<string, Refused | Unusable> => {
  const { arr, canonical, rec, variant } = haus
  const both = (v: Value): Value =>
    Match.value(shape).pipe(
      Match.when("array", () => arr([v, v])),
      Match.when("record", () => rec([["a", v], ["b", v]])),
      Match.when("tag", () => variant("T", [v, v])),
      Match.orElse(() => variant("T", [rec([["a", v], ["b", v]])])),
    )
  const times = (n: number, v: Value): Value => (n === 0 ? v : times(n - 1, both(v)))
  return Effect.map(attempting(haus)(() => canonical(times(Number(steps), arr([])))), (text) => `ok ${text.length}`)
}

/** What takes a value. A hash comes later. */
const writer = (haus: Haus, name: string, v: Value): unknown => {
  const { canonical, compare, equals, format, hash, hashAll, num, stringify, toHausJson } = haus
  return Match.value(name).pipe(
    Match.when("canonical", () => canonical(v)),
    Match.when("hash", () => hash(v)),
    Match.whenOr("pretty", "compact", "minimised", (style) => stringify(v, { style })),
    Match.when("json", () => toHausJson(v)),
    Match.when("equals", () => equals(v, v)),
    Match.when("compare", () => compare(num("1"), v)),
    Match.when("file", () => format([num("1"), v])),
    Match.when("hash-all", () => hashAll([num("1"), v])),
    Match.orElse(() => undefined),
  )
}

const changed = (haus: Haus) => Effect.fn("changed")(function* (shape: string, change: string, where: string, name: string) {
  const value = yield* attempting(haus)(() => changedValue(haus, shape, change, where))
  yield* Effect.tryPromise({ try: () => Promise.resolve(writer(haus, name, value)), catch: refusal(haus) }).pipe(Effect.catchDefect((e) => Effect.fail(refusal(haus)(e))))
  return DONE
})

const constructing = (haus: Haus) => (constructor: string, what: string): Effect.Effect<string, Refused | Unusable> => {
  // What a caller without types can do.
  const x = FOREIGN[what] as never
  const { arr, bytes, num, rec, str, variant } = haus
  return Effect.as(attempting(haus)(() =>
    Match.value(constructor).pipe(
      Match.when("number", () => num(x)),
      Match.when("string", () => str(x)),
      Match.when("bytes", () => bytes(x)),
      Match.when("array", () => arr([x])),
      Match.when("record", () => rec([["a", x]])),
      Match.orElse(() => variant("A", [x])),
    )), DONE)
}

const text = (hex: string): Effect.Effect<string, Unusable> =>
  Effect.fromResult(Result.mapBoth(Hex.decode(hex), { onFailure: (e) => Unusable.make({ message: e.message }), onSuccess: (bytes) => new TextDecoder().decode(bytes) }))
const texts = (one: string, two: string) => Effect.all([text(one), text(two)], { concurrency: 1 })

/** The answer to a line of ./host-cases.ts. */
export const hostLine = (haus: Haus, compile: Compile) => (line: string): Effect.Effect<string, Refused | Unusable> => {
  const [what = "", a = "", b = "", c = "", d = ""] = String.split(line, " ")
  return Match.value(what).pipe(
    Match.when("changed", () => changed(haus)(a, b, c, d)),
    Match.when("doubled", () => doubled(haus)(a, b)),
    Match.when("construct", () => constructing(haus)(a, b)),
    Match.when("cyclic", () => Effect.flatMap(texts(a, b), ([type, value]) => cyclic(compile)(type, value))),
    Match.when("foreign", () => Effect.flatMap(texts(c, d), ([type, value]) => foreign(compile)(a, b, type, value))),
    Match.when("codec", () => Effect.flatMap(texts(b, c), ([schema, value]) => codec(compile)(a, schema, value))),
    Match.orElse(() => unknown(`line ${line}`)),
  )
}
