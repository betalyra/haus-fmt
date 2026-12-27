/**
 * Codecs: the application's choice of a host type for a named haus type.
 *
 *   import * as money from "@haus-fmt/money/schema.haus"
 *
 *   const cents = Haus.codec(money.Money, (base) =>
 *     base.pipe(Schema.decodeTo(Cents, SchemaTransformation.transform({ decode: toCents, encode: fromCents }))))
 *
 *   const order = yield* Haus.decode(Root, cents)(text)   // order.total: Cents
 *   const plain = yield* Haus.decode(Root)(text)          // order.total: { _tag: "Money", values: ["19.90", …] }
 *
 * A codec is an ordinary Effect schema built from the type's base schema
 * (what haus decodes without codecs). It runs after the base, so it can add
 * checks and change the type, but data that the schema rejects stays
 * rejected, and the haus text never changes. Codecs find their type by its
 * id (`@haus-fmt/money@1#Money`), the same in every language.
 */
import { causeMessage, MAX_SUPPORTED_DEPTH } from "@haus-fmt/haus/internal"
import { Effect, Result, Schema, SchemaIssue, SchemaTransformation } from "effect"
import { checkEncodable, ConversionError } from "./convert.js"
import { CAUSE, CODE, CODEC_TYPE, type HausCodecRejected } from "./errors.js"

// ── type-level plumbing ──────────────────────────────────────

/**
 * A type family: the type of a schema-file type for a map of codec types by
 * id (`{ "@haus-fmt/money@1#Money": Cents }`). Generated declarations define
 * one per type; `Kind` applies it.
 */
export interface TypeLambda {
  readonly C: unknown
  readonly type: unknown
}

export type Kind<F extends TypeLambda, C> = (F & { readonly C: C })["type"]

/** The codec's type for `Id` in the map `C`, else the generic type `D`. Used by generated declarations. */
export type Lookup<C, Id extends string, D> = Id extends keyof C ? C[Id] : D

/**
 * Phantom type information of a named type's schema (never present at
 * runtime): its id, its type family and the ids of the named types it
 * contains, which codecs may replace.
 */
export interface NamedInfo<Id extends string, F extends TypeLambda, Ids extends string> {
  readonly "~haus.id"?: Id
  readonly "~haus.family"?: F
  readonly "~haus.ids"?: Ids
}

/** A named type's schema: the Effect schema plus its phantom type information. */
export type Named<S extends Schema.Top, Id extends string, F extends TypeLambda = never, Ids extends string = Id> = S & NamedInfo<Id, F, Ids>

// ── codecs ───────────────────────────────────────────────────

export const CodecTypeId: unique symbol = Symbol.for("@haus-fmt/effect/Codec")

export interface CodecEntry {
  readonly id: string
  readonly apply: (base: Schema.Top) => Schema.Top
}

/**
 * Host types for named types: `M` maps ids to the types codecs produce.
 * `Target` is the id of a single codec (checked against the schema it is
 * used with); groups have `never`. `E` is what the codecs' `decode`s fail
 * with: a decoder with the codecs fails with `HausCodecRejected<E>`.
 */
export interface Codec<M = {}, Target extends string = string, E = never> {
  readonly [CodecTypeId]: ReadonlyArray<CodecEntry>
  readonly "~haus.map"?: M
  readonly "~haus.target"?: Target
  readonly "~haus.errors"?: E
}

export type AnyCodec = Codec<any, any, any>

export const isCodec = (u: unknown): u is AnyCodec => typeof u === "object" && u !== null && CodecTypeId in u

/** Ids of named schemas, registered when they are built (schema files, std/time). */
const ids = new WeakMap<object, string>()

/** @internal */
export const setId = <S extends object>(schema: S, id: string): S => {
  ids.set(schema, id)
  return schema
}

/** The id of a named type's schema (`@haus-fmt/money@1#Money`, `std/time#Date`), if it has one. */
export const idOf = (schema: Schema.Top): string | undefined => ids.get(schema)

type IdOf<S> = S extends { readonly "~haus.id"?: infer Id } ? (NonNullable<Id> extends infer I extends string ? I : string) : string

/**
 * A codec as a typed pair: `decode` turns the value the type's schema
 * decoded (`A`) into the host value (`B`), or fails with an error of the
 * application's (`E`); `encode` turns a host value back. Effect's `Result`
 * (`Result.succeed`, `Result.fail`).
 */
export interface CodecPair<A, B, E> {
  readonly decode: (a: A) => Result.Result<B, E>
  readonly encode: (b: B) => Result.Result<A, unknown>
}

/**
 * The issue of a codec's rejection: marked with the codec's type id and the
 * application's error, which `issueError` gives back as a HausCodecRejected
 * (at the codec's type's place).
 */
const rejection = (id: string, cause: unknown, message: string = causeMessage(cause)): SchemaIssue.Issue =>
  new SchemaIssue.InvalidValue({ message, [CODE]: "codec-rejected", [CODEC_TYPE]: id, [CAUSE]: cause })

/** Any host value: the codec's own `decode` makes it, nothing else checks it. */
const host = Schema.declare((_: unknown): _ is unknown => true)

/** A typed pair as a codec's schema, on the base schema: `decode`'s failure a codec's rejection, `encode`'s `cannot-encode`. */
const fromPair = (id: string, pair: CodecPair<unknown, unknown, unknown>) => (base: Schema.Top): Schema.Top =>
  (base as Schema.Codec<unknown>).pipe(
    Schema.decodeTo(
      host,
      SchemaTransformation.transformEffect({
        decode: (a: unknown) => {
          const r = pair.decode(a)
          return Result.isSuccess(r) ? Effect.succeed(r.success) : Effect.fail(rejection(id, r.failure))
        },
        encode: (b: unknown) => {
          const r = pair.encode(b)
          return Result.isSuccess(r) ? Effect.succeed(r.success) : Effect.fail(new SchemaIssue.InvalidValue({ message: causeMessage(r.failure) }))
        },
      }),
    ),
  )

/**
 * The base schema of a type that holds a closed record, for a codec: what
 * the codec's `encode` gives is checked for fields the record doesn't list
 * (spec §15), which Effect's encoder of the base would drop. The program's
 * own values are checked before Effect encodes them (`checkEncodable`).
 */
export const listedOnly = (base: Schema.Top): Schema.Top =>
  (base as Schema.Codec<unknown>).pipe(
    Schema.decodeTo(
      host,
      SchemaTransformation.transformEffect({
        decode: (a: unknown) => Effect.succeed(a),
        encode: (a: unknown) => {
          try {
            checkEncodable(a, base.ast, { maxDepth: MAX_SUPPORTED_DEPTH, maxTextLength: Infinity }, true)
            return Effect.succeed(a)
          } catch (e) {
            if (!(e instanceof ConversionError)) throw e
            const issue = new SchemaIssue.InvalidValue({ message: e.message, [CODE]: e.code })
            return Effect.fail(e.path.length === 0 ? issue : new SchemaIssue.Pointer(e.path, issue))
          }
        },
      }),
    ),
  )

/**
 * A codec built from the base schema, its rejections marked as the codec's
 * (spec §13.4): an issue of its decoding that isn't an inner codec's
 * already is `codec-rejected` with its type id, the issue as its cause.
 */
const marked = (id: string, f: (base: Schema.Top) => Schema.Top) => (base: Schema.Top): Schema.Top =>
  f(base).pipe(
    Schema.catchDecoding((issue) => Effect.fail(isCodecRejection(issue) ? issue : rejection(id, issue, issueMessage(issue)))),
  )

/** Whether an issue holds a codec's rejection (an inner codec's, or a typed pair's). */
const isCodecRejection = (issue: unknown): boolean => {
  let node = issue as { readonly issue?: unknown; readonly issues?: ReadonlyArray<unknown>; readonly annotations?: { readonly [key: string]: unknown } } | undefined
  for (let i = 0; node && i < 1000; i++) {
    if (typeof node.annotations?.[CODEC_TYPE] === "string") return true
    node = (node.issue ?? node.issues?.[0]) as typeof node
  }
  return false
}

/** The message of an issue of a codec built from the base schema: Effect's. */
const issueMessage = (issue: SchemaIssue.Issue): string => String(issue)

/**
 * A codec for the named type `target`, in one of two forms:
 *
 * - a typed pair, `{ decode, encode }` with Effect's `Result`: `decode`
 *   receives what the type's schema decoded and fails with an error of your
 *   own (`E`), which a decoder with the codec gives back as the `cause` of a
 *   `HausCodecRejected<E>`, typed, in its error channel;
 * - `f`, building the host type's schema from the type's base schema. It must
 *   keep the encoded side (build on `base`, e.g. with `Schema.decodeTo`,
 *   `Schema.check`, `Schema.brand`). Its rejections are `HausCodecRejected`
 *   with Effect's issue as the cause (`unknown`).
 *
 *   class UnsupportedCurrency extends Data.TaggedError("UnsupportedCurrency")<{ readonly currency: string }> {}
 *   const shopCurrency = Haus.codec(Currency, {
 *     decode: (c) => (SHOP.has(c) ? Result.succeed(c as "EUR" | "USD") : Result.fail(new UnsupportedCurrency({ currency: c }))),
 *     encode: Result.succeed,
 *   })
 */
export function codec<S extends Schema.Top, B, E = never>(target: S, pair: CodecPair<S["Type"], B, E>): Codec<{ readonly [K in IdOf<S>]: B }, IdOf<S>, E>
export function codec<S extends Schema.Top, T extends Schema.Codec<any, S["Encoded"], any, any>>(target: S, f: (base: S) => T): Codec<{ readonly [K in IdOf<S>]: T["Type"] }, IdOf<S>, unknown>
export function codec(target: Schema.Top, how: ((base: Schema.Top) => Schema.Top) | CodecPair<unknown, unknown, unknown>): AnyCodec {
  const id = idOf(target)
  if (id === undefined) {
    throw new Error("Haus.codec: the target must be a named type's schema (from a .schema.haus file, or Haus.Date & co.)")
  }
  return { [CodecTypeId]: [{ id, apply: typeof how === "function" ? how : fromPair(id, how) }] }
}

/** A codec applied to its type's base schema, its rejections marked as the codec's (`codec-rejected`, with its type id). */
export const applyCodec = (entry: CodecEntry, base: Schema.Top): Schema.Top => marked(entry.id, entry.apply)(base)

type Merge<C extends ReadonlyArray<AnyCodec>> = C extends readonly [infer H, ...infer R extends ReadonlyArray<AnyCodec>]
  ? (H extends Codec<infer M, any, any> ? M : {}) & Merge<R>
  : {}

/** The map of host types by id for a list of codecs. */
export type CodecMap<C extends ReadonlyArray<AnyCodec>> = Merge<C>

/** What the decoders of a list of codecs fail with (`never` for none). */
export type CodecErrors<C extends ReadonlyArray<AnyCodec>> = C[number] extends infer K ? (K extends Codec<any, any, infer E> ? E : never) : never

/** The codecs' rejections in a decoder's error channel: none without codecs that can fail. */
export type CodecRejectedOf<C extends ReadonlyArray<AnyCodec>> = [CodecErrors<C>] extends [never] ? never : HausCodecRejected<CodecErrors<C>>

/**
 * Several codecs as one (e.g. all of a library's codecs). Unlike a single
 * codec, a group may contain codecs for types a schema doesn't use.
 */
export const codecs = <const C extends ReadonlyArray<AnyCodec>>(...members: C): Codec<CodecMap<C>, never, CodecErrors<C>> => ({
  [CodecTypeId]: members.flatMap((c) => c[CodecTypeId]),
})

/** The entries of a list of codecs, by id; two codecs for one type are an error. */
export const entries = (list: ReadonlyArray<AnyCodec>): ReadonlyMap<string, CodecEntry> => {
  const byId = new Map<string, CodecEntry>()
  for (const c of list) {
    for (const e of c[CodecTypeId]) {
      if (byId.has(e.id)) throw new Error(`Haus: two codecs for ${e.id}`)
      byId.set(e.id, e)
    }
  }
  return byId
}

/** Shown when a codec is passed for a type the schema doesn't contain. */
export interface NotInSchema<Id extends string> {
  readonly "~haus.error": `the schema contains no type ${Id}`
}

type IdsOf<S> = S extends { readonly "~haus.ids"?: infer Ids } ? (NonNullable<Ids> extends infer I extends string ? I : never) : never

/** Each single codec must target a type the schema contains; groups may contain others. */
export type Checked<S, C extends ReadonlyArray<AnyCodec>> = {
  readonly [K in keyof C]: C[K] extends Codec<any, infer Target, any>
    ? [Target] extends [never] ? C[K] : Target extends IdsOf<S> ? C[K] : NotInSchema<Target>
    : C[K]
}

/** The decoded type of `S` with the codecs `C`. */
export type Decoded<S extends Schema.Top, C extends ReadonlyArray<AnyCodec>> = C extends readonly []
  ? S["Type"]
  : S extends { readonly "~haus.family"?: infer F }
    ? NonNullable<F> extends infer G extends TypeLambda ? ([G] extends [never] ? S["Type"] : Kind<G, CodecMap<C>>) : S["Type"]
  : S["Type"]
