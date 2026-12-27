/**
 * Schemas in code: describe the expected shape once, get a TypeScript type
 * and a decoder from the generic haus `Value` tree into plain JS values.
 *
 *   import * as h from "@haus-fmt/haus/schema"
 *   const User = h.Record({ id: h.Int, name: h.String })
 *   type User = h.Infer<typeof User>
 *   const user = h.parse(User, text)
 *
 * Decoding never loses precision silently: `Int` is a bigint of any size,
 * `Int32` etc. are JS numbers in their range, `Decimal` keeps the exact literal text.
 *
 * Every schema also encodes: `h.stringify(User, user)` writes haus text,
 * `h.encodeStream(Event, events)` writes a stream. `h.toJson(User, user)`
 * and `h.fromJson(User, json)` write and read schema-based JSON (spec §16.3).
 *
 * Decoding is linear in the input whatever the schema (spec §9.8): variants
 * dispatch on the tag, depth is limited, and every call has a work budget.
 * Types that contain themselves are declared with `h.Recursive`.
 */
import { cutType, quoteKey, quoteNames, quoteText, TAG, unpairedSurrogate } from "./chars.js"
import { argsOf, decodeTooDeep, encodeTooDeep, causeMessage, guardStack, HausCodecRejectedError, HausDecodeError, HausEncodeError, HausRuleRejectedError, isStackOverflow, isValueDecodeError, payloadHint, placed, START, type CasePayload, type ErrorCode, type ErrorDetails, type Origin, type Path } from "./errors.js"
import { format, stringify as stringifyValue, stringifyAt, type FormatOptions } from "./format.js"
import { INTEGER, normalizeNumber, numberLimitIssue } from "./number.js"
import { checkLimits, checkText, DEFAULT_LIMITS, Parser, withDefaults, type Limits as ValueLimits } from "./parser.js"
import { placeInText } from "./places.js"
import { readStream, type ChunkSource, type ItemReader } from "./stream.js"
import { checkStdTime, type StdTimeType } from "./std-time.js"
import type { Date as HausDate, Decimal as DecimalHost, Instant as InstantHost, StdTimeHost } from "./host.js"
import { floatValue, specialFloat, toFloat, type FloatType } from "./float.js"
import { isValue, longerWritten, uncheckedArr, uncheckedBytes, uncheckedNum, uncheckedRec, uncheckedStr, uncheckedVariant, type HNumber, type HRecord, type HVariant, type Value } from "./value.js"
import { issuesOf, type StandardSchemaV1 } from "./standard.js"
import { decodeCompiled, decodeItem, encodeCompiled, unknownOf } from "./codec.js"
import { defineOwn } from "./own.js"
import { codecOf, optimize as markOptimized, readerFor, writerFor } from "./codegen.js"
import { atJsonPlace, jsonTextLimits, placeInJson, parseJson, Place, readJson, readLines, stringifyJson, type Json, type JsonLinesOptions, type JsonPlaces } from "./json.js"
import { fromSchemaBasedJson, toSchemaBasedJson, type JsonCase, type JsonRecordType, type JsonType } from "./json-schema-based.js"
import { reaching } from "./reach.js"
import { Secret as SecretValue } from "./secret.js"

export type { Json, JsonType, Value }

// ── core ─────────────────────────────────────────────────────

export { errorCode, errorJson, formatPath, HausCodecRejectedError, HausDecodeError, HausEncodeError, HausRuleRejectedError, isValueDecodeError, type ErrorCode, type ErrorJson, type Path } from "./errors.js"

/**
 * Limits for one decode or encode call. They hold whatever the schema looks
 * like, so a mistake in a schema (or a hostile input meeting a recursive one)
 * ends in an error instead of exhausting CPU, memory or the stack.
 */
export interface Limits extends Partial<ValueLimits> {
  /**
   * Deepest nesting of values (default 256, the parser's limit), at most
   * MAX_SUPPORTED_DEPTH (512): a larger one is a RangeError naming it.
   */
  readonly maxDepth?: number
  /**
   * Encoding: write every `Secret` in full (spec §15, "Encoding a secret").
   * Off by default: a secret is then refused, `cannot-encode` at the secret,
   * so a secret leaves the program only by its choice.
   */
  readonly revealSecrets?: boolean
  // The parser's limits (maxNumberLength, maxExponent, maxTextLength, default
  // DEFAULT_LIMITS) apply when `parse` reads the text, and to the value an
  // encoder builds (spec §7): its numbers, its depth and its length.
}

const DEFAULT_MAX_DEPTH = 256
/**
 * The most steps that a schema which loads takes to decode a value (spec §15, "The cost of decoding"): 101 for each
 * value in it (1 to visit it, 4 `Secret`s, 96 operations of a rule), 65 for each character, and a fixed allowance.
 */
const [STEPS_PER_VALUE, STEPS_PER_CHARACTER, SPARE_STEPS] = [101, 65, 1024]

/** @internal The state of one decode or encode call, shared by every place in it. */
export interface Context {
  readonly mode: "decode" | "encode"
  /** The parser's limits, for raw values. */
  readonly values: ValueLimits
  readonly maxDepth: number
  /** The steps that the input allows (decoding), or that a value within the text limit takes (compiled writers). */
  maxSteps: number
  steps: number
  /** Those of `steps` that rules took. */
  ruleSteps: number
  /** Decoding a value: what its characters allow besides, counted when the steps of its values are used up. */
  moreSteps: (() => number) | undefined
  /** Per `h.Recursive`: how deeply it is nested, and the value it was last entered with. */
  readonly recursion: Map<object, { depth: number; current: unknown }>
  /** Encoding: the objects being encoded on the current path, to detect cycles. */
  readonly ancestors: Set<object>
  /** Encoding: write secrets in full (`Limits.revealSecrets`). */
  readonly revealSecrets: boolean
  /**
   * Encoding: the value each object was encoded to, per schema. An object the
   * program shares between places is encoded once, and the value shares its
   * part as the objects do, its length counted as written (spec §7): a DAG over
   * the text limit fails with `text-too-long`, instead of expanding.
   */
  readonly encoded: WeakMap<object, Map<object, Value>>
  /**
   * With codecs, per codec-free schema of a type with a rule (schema-build.ts):
   * the values it already decoded and its rule accepted in this call, by
   * input, with the depth they were decoded at. A ruled type inside another
   * is then decoded for its rule once, not again for each ruled type around
   * it (spec §7, "Work"). Made on first use.
   */
  checked?: Map<object, Map<unknown, { readonly depth: number; readonly value: unknown }>>
}

/**
 * Where a schema is applied: the path (linked to its parent and only turned
 * into an array when an error is reported), the depth, and the limits shared
 * by the whole call. Schemas receive it and pass `at.child(key)` down.
 */
export class At {
  private constructor(
    private readonly ctx: Context,
    private readonly parent: At | undefined,
    private readonly key: string | number | undefined,
    readonly depth: number,
    /** The place of a tag's only argument (`argument`). */
    private readonly shared = false,
  ) {}

  /** @internal */
  static root(ctx: Context, key?: string | number): At {
    return new At(ctx, undefined, key, 0)
  }

  /**
   * @internal A place `depth` levels down, without its path: for the compiled
   * codecs (codec.ts), whose errors are all reported again by the generic path.
   */
  static nested(ctx: Context, depth: number): At {
    return new At(ctx, undefined, undefined, depth)
  }

  /** The position of a child value. Fails beyond the depth limit. */
  child(key: string | number): At {
    if (this.depth >= this.ctx.maxDepth) this.reject("nesting-too-deep", `nesting deeper than ${this.ctx.maxDepth} levels`, { key })
    return new At(this.ctx, this, key, this.depth + 1)
  }

  /** The position of a tag's only argument: a child, but a record there is `Tag { … }`, on the tag's own level (`record`). */
  argument(key: string | number): At {
    if (this.depth >= this.ctx.maxDepth) this.reject("nesting-too-deep", `nesting deeper than ${this.ctx.maxDepth} levels`, { key })
    return new At(this.ctx, this, key, this.depth + 1, true)
  }

  /** The place of the record that is here, for its fields: as a tag's only argument it shares the tag's level (spec §7.3). */
  record(): At {
    return this.shared ? new At(this.ctx, this.parent, this.key, this.depth - 1) : this
  }

  /**
   * The record payload of `Tag { … }`: the same nesting level as the variant,
   * as the parser counts it (one level for `Tag {`).
   */
  payload(key: string | number): At {
    return new At(this.ctx, this, key, this.depth)
  }

  /** Opening a container here: fails if it would nest deeper than the limit, as in the parser. */
  open(): void {
    if (this.depth >= this.ctx.maxDepth) this.reject("nesting-too-deep", `nesting deeper than ${this.ctx.maxDepth} levels`)
  }

  /** @internal The call's nesting limit (spec §7), for checking raw values. */
  get maxDepth(): number {
    return this.ctx.maxDepth
  }

  /** @internal The state of the whole call. */
  get context(): Context {
    return this.ctx
  }

  /** The parser's limits for this call, for checking raw values (spec §9.8). */
  get limits(): ValueLimits {
    return this.ctx.values
  }

  /** Count one step of decoding (spec §15, "The cost of decoding"). */
  step(): void {
    if (++this.ctx.steps > this.ctx.maxSteps) this.meter()
  }

  /**
   * @internal Fails with `step-budget` when more steps were taken than the input allows. No schema that loads needs
   * more: it is a mistake in this package, or in a codec that decodes a value twice (spec §9, item 8).
   */
  meter(): void {
    const { ctx } = this
    if (ctx.steps <= ctx.maxSteps) return
    ctx.maxSteps += ctx.moreSteps?.() ?? 0
    ctx.moreSteps = undefined
    if (ctx.steps > ctx.maxSteps) this.reject("step-budget", `more than ${ctx.maxSteps} steps, the most that decoding this input may take`)
  }

  /** @internal The place of the value given to the call: `$`, or `$[i]` for item i of a stream. */
  top(): At {
    let at: At = this
    while (at.parent !== undefined) at = at.parent
    return at
  }

  path(): Path {
    const out: (string | number)[] = []
    for (let at: At | undefined = this; at; at = at.parent) if (at.key !== undefined) out.push(at.key)
    return out.reverse()
  }

  /**
   * Fail here (or at the child `childKey`), for schemas written by hand: the
   * code is `type-mismatch` when decoding and `cannot-encode` when encoding.
   * `reject` takes the code.
   */
  fail(reason: string, childKey?: string | number): never {
    return this.reject(this.ctx.mode === "decode" ? "type-mismatch" : "cannot-encode", reason, childKey === undefined ? {} : { key: childKey })
  }

  /** Fail here (or at the child `details.key`) with an error code (spec §17). */
  reject(code: ErrorCode, reason: string, details: ErrorDetails & { readonly key?: string | number | undefined } = {}): never {
    const { key, ...rest } = details
    const path = key === undefined ? this.path() : [...this.path(), key]
    throw this.ctx.mode === "decode" ? new HausDecodeError(reason, path, code, rest) : new HausEncodeError(reason, path, code, rest)
  }

  /**
   * The type's rule rejects the value here (spec/rules.md §9.5): when decoding
   * `rule-rejected`, with the type's id; when encoding `cannot-encode`.
   * `reason` is the rule's message.
   */
  ruleRejected(type: string, reason: string): never {
    if (this.ctx.mode !== "decode") return this.reject("cannot-encode", reason)
    throw new HausRuleRejectedError(reason, this.path(), type)
  }

  /**
   * A codec rejects the value here (spec §13.4): when decoding
   * `codec-rejected`, with the type's id and the value the codec failed with
   * (`cause`), whose message is the error's; when encoding `cannot-encode`.
   */
  codecRejected(type: string, cause: unknown): never {
    if (this.ctx.mode !== "decode") return this.reject("cannot-encode", causeMessage(cause))
    throw new HausCodecRejectedError(causeMessage(cause), this.path(), type, cause)
  }

  /** @internal Bookkeeping for `h.Recursive`. */
  recursion(schema: object) {
    return recursionOf(this.ctx, schema)
  }

  /** Encoding: is `value` an object currently being encoded further up? */
  isEncoding(value: unknown): boolean {
    return typeof value === "object" && value !== null && this.ctx.ancestors.has(value)
  }

  /** Encoding: run `f` with `obj` marked as being encoded; a cycle back to it fails. */
  enter<R>(obj: unknown, f: () => R): R {
    if (typeof obj !== "object" || obj === null) return f()
    if (this.ctx.ancestors.has(obj)) this.reject("cyclic-value", "cyclic value: an object contains itself")
    this.ctx.ancestors.add(obj)
    try {
      return f()
    } finally {
      this.ctx.ancestors.delete(obj)
    }
  }
}

const NOTHING = Symbol("nothing")

/** @internal Per `h.Recursive` in a call: how deeply it is nested, and the value it was last entered with. */
export const recursionOf = (ctx: Context, schema: object): { depth: number; current: unknown } => {
  let state = ctx.recursion.get(schema)
  if (!state) ctx.recursion.set(schema, (state = { depth: 0, current: NOTHING }))
  return state
}

/** @internal */
export const context = (mode: "decode" | "encode", maxSteps: number, limits: Limits): Context => ({
  mode,
  values: withDefaults(limits),
  maxDepth: limits.maxDepth ?? DEFAULT_MAX_DEPTH,
  maxSteps,
  steps: 0,
  ruleSteps: 0,
  moreSteps: undefined,
  recursion: new Map(),
  ancestors: new Set(),
  revealSecrets: limits.revealSecrets === true,
  encoded: new WeakMap(),
})

/**
 * @internal What the checks of the rules of one value share (`CompiledSchemaFile.ruleOf`): a part decoded for its own
 * rule is not decoded again for each rule around it (spec §15, "The cost of decoding"). The value's depth is the
 * caller's to check. Keep one for a value, not for all of a stream: it holds what was decoded.
 */
export type RuleSession = Context
/** @internal */
export const ruleSession = (): RuleSession => ({ ...context("decode", Infinity, {}), maxDepth: Infinity })

/**
 * Encoding `a` with `schema` at `at` (spec §7, §15): an object encoded before
 * with the same schema gives the same value again (`Context.encoded`).
 */
export const encodeShared = (schema: object, a: unknown, at: At, ctx: Context, encode: () => Value): Value => {
  if (typeof a !== "object" || a === null) return encode()
  let bySchema = ctx.encoded.get(a)
  const known = bySchema?.get(schema)
  if (known !== undefined) {
    if (placeOf(known, at).depth + known.depth > ctx.maxDepth) at.reject("nesting-too-deep", `nesting deeper than ${ctx.maxDepth} levels`)
    return known
  }
  const v = encode()
  if (bySchema === undefined) ctx.encoded.set(a, (bySchema = new Map()))
  bySchema.set(schema, v)
  return v
}

/** Where `v` is, at `at`, for the levels it adds. */
const placeOf = (v: Value, at: At): At => (v.kind === "record" ? at.record() : at)

/** A container, as the parser counts levels: an array, a record, or a variant with arguments (empty or not). */
const isContainer = (v: Value): boolean => v.kind === "array" || v.kind === "record" || (v.kind === "variant" && v.args.length > 0)

/**
 * Decoding a value that exists: its size was recorded when it was built (spec §7), and the budget is proportional to
 * it and its length.
 */
const decodeAt = (value: Value, limits: Limits, key?: string | number): At => {
  const ctx = decodeContext(limits, value.size, 0)
  ctx.moreSteps = () => STEPS_PER_CHARACTER * value.textLength
  const at = At.root(ctx, key)
  // A value deeper than the call's limit (one parsed with a larger one): its recorded depth says so at once (spec §7, §9.8).
  if (value.depth > at.maxDepth) at.reject("nesting-too-deep", `value nested deeper than ${at.maxDepth} levels`)
  return at
}

/** @internal The most steps that decoding `size` values, of `length` characters together, may take. */
export const decodeSteps = (size: number, length: number): number => STEPS_PER_VALUE * size + STEPS_PER_CHARACTER * length + SPARE_STEPS

/** @internal The state of a decode call over `size` values read from `length` characters. */
export const decodeContext = (limits: Limits, size: number, length: number): Context => context("decode", decodeSteps(size, length), limits)

/** @internal The state of an encode call. The text limit bounds its work, as an object shared between places is encoded once. */
export const encodeContext = (limits: Limits): Context => context("encode", Infinity, limits)

const encodeAt = (limits: Limits, key?: string | number): At => At.root(encodeContext(limits), key)

/**
 * `schema.decode(value, at)` from an entry point: the engine's stack overflow
 * (a small stack, JavaScript can't choose its own) is `nesting-too-deep` at
 * `at` (spec §7), not a RangeError.
 */
const decodeFrom = <A>(schema: Schema<A>, value: Value, at: At): A => guardStack(() => schema.decode(value, at), decodeTooDeep(at.path()), () => isContainer(value))

/** `schema.encode(value, at)` from an entry point, as `decodeFrom`: a value longer than the text limit is `text-too-long` at `at` (spec §7.2). */
const encodeFrom = <A>(schema: Schema<A>, value: A, at: At): Value => {
  const v = guardStack(() => schema.encode(value, at), encodeTooDeep(at.path()), () => typeof value === "object" && value !== null)
  const max = at.limits.maxTextLength
  return longerWritten(v, max) ? at.reject("text-too-long", `the value is longer than ${max} characters written out`) : v
}

/**
 * Every schema is also a Standard Schema (standard.ts), so it plugs into
 * libraries that accept one. Its input is haus: a text holding exactly one
 * value, or a parsed `Value`.
 */
export interface Schema<A> extends StandardSchemaV1<string | Value, A> {
  /** Human-readable description used in error messages. */
  readonly expected: string
  readonly decode: (value: Value, at: At) => A
  readonly encode: (value: A, at: At) => Value
  /**
   * Set by `h.Optional`: as a record field, it may be missing (`name?: T`).
   * A missing field stays missing in the decoded object; it never becomes
   * `None` or any other value (spec §1).
   */
  readonly optional?: true | undefined
  /**
   * The schema-based JSON form of the type (spec §16.3), for `h.toJson` and
   * `h.fromJson`. Every schema of this module has one; a schema written by
   * hand without one has no schema-based JSON form.
   */
  readonly json?: JsonType | undefined
}

/** The schema-based JSON form of a schema: its own, or none. */
export const jsonType = (schema: AnySchema): JsonType => schema.json ?? { kind: "none", expected: schema.expected }

export type Infer<S> = S extends Schema<infer A> ? A : never

/** Any schema; schemas both produce and consume their type, so `Schema<unknown>` won't do as a bound. */
// eslint-disable-next-line @typescript-eslint/no-explicit-any
export type AnySchema = Schema<any>

const describe = (v: Value): string => {
  switch (v.kind) {
    case "number": return `number ${quoteText(v.text)}`
    case "string": return `string "${quoteText(v.value)}"`
    case "bytes": return `bytes (${v.bytes.length})`
    case "array": return "array"
    case "record": return "record"
    case "variant": return `variant ${quoteText(v.tag)}`
  }
}

/** A short description of a JS value for encode errors. Never calls the value's own methods. */
const describeJs = (value: unknown): string => {
  switch (typeof value) {
    case "string": return `"${quoteText(value)}"`
    case "number":
    case "bigint":
    case "boolean":
    case "undefined": return String(value)
    case "symbol": return "a symbol"
    case "function": return "a function"
    default: return value === null ? "null" : Array.isArray(value) ? `an array of ${value.length}` : "an object"
  }
}

const mismatch = (expected: string, v: Value, at: At, code: ErrorCode = "type-mismatch", hint?: string): never =>
  at.reject(code, `expected ${expected}, found ${describe(v)}`, { expected, found: describe(v), ...(hint === undefined ? {} : { hint }) })

/** A schema, or the arguments of a case: the copies of a case share that list, which is looked at once. */
type SchemaNode = AnySchema | readonly AnySchema[]
const isSchemaList = (s: SchemaNode): s is readonly AnySchema[] => globalThis.Array.isArray(s)
/** The schemas that `s` applies to a value or its parts. */
const partsOf = (s: SchemaNode): readonly SchemaNode[] => {
  if (isSchemaList(s)) return s
  const shape = shapeOf(s)
  switch (shape?.kind) {
    case "array": return [shape.item]
    case "map": return [shape.value]
    case "maybe": case "secret": case "refine": case "transform": return [shape.inner]
    case "record": return shape.entries.map(([, field]) => field)
    case "variant": return [...shape.cases().values()].flatMap((c): readonly SchemaNode[] => (c.kind === "unit" ? [] : [c.kind === "tuple" ? c.items : c.schema]))
    case "recursive": return [shape.body()]
    default: return []
  }
}
/** Whether a `Secret` stands in what `s` describes, at any depth. */
const holdsSecret = reaching<SchemaNode>((s) => !isSchemaList(s) && shapeOf(s)?.kind === "secret", partsOf)

/** A value's kind alone. */
export const kindOf = (v: Value): string => (v.kind === "array" ? "an array" : v.kind === "bytes" ? "bytes" : `a ${v.kind}`)

/**
 * Where `s` is expected and `v` isn't one of its values. One that isn't written as the type says may be a secret
 * whose wrapper was forgotten: where `s` holds a secret, the error names only the value's kind (spec §15), and
 * `detailed` isn't asked.
 */
const mismatchOf = (s: AnySchema, expected: string, v: Value, at: At, code: ErrorCode = "type-mismatch", detailed: () => never = () => mismatch(expected, v, at, code)): never =>
  holdsSecret(s) ? at.reject(code, `expected ${expected}, found ${kindOf(v)} (the type holds a Secret: the value is not shown)`, { expected, found: kindOf(v) }) : detailed()

/** As `mismatchOf`, encoding: `value` isn't a host value of `s`. */
const invalidOf = (s: AnySchema, expected: string, value: unknown, at: At): never => {
  if (!holdsSecret(s)) return invalid(expected, value, at)
  const found = ["string", "number", "bigint", "boolean"].includes(typeof value) ? `a ${typeof value}` : describeJs(value)
  return at.reject("cannot-encode", `expected ${expected}, got ${found} (the type holds a Secret: the value is not shown)`, { expected, found })
}

/**
 * For a closed variant with these tags (`Bool`, `Maybe`, an enum): an unknown
 * tag is `unknown-tag`, a known one with the wrong payload `wrong-payload`
 * (its hint says what the tag's case takes: `takes`, or no payload), anything
 * else a mismatch.
 */
const notCase = (expected: string, v: Value, at: At, tags: ReadonlySet<string>, takes: (tag: string) => CasePayload = () => ({ kind: "none" })): never =>
  v.kind !== "variant" ? mismatch(expected, v, at)
  : tags.has(v.tag) ? mismatch(expected, v, at, "wrong-payload", payloadHint(v.tag, takes(v.tag)))
  : mismatch(expected, v, at, "unknown-tag")

/** The code of `notCase`. */
const caseCode = (v: Value, tags: ReadonlySet<string>): ErrorCode => (v.kind !== "variant" ? "type-mismatch" : tags.has(v.tag) ? "wrong-payload" : "unknown-tag")

const BOOL_TAGS: ReadonlySet<string> = new Set(["True", "False"])
const MAYBE_TAGS: ReadonlySet<string> = new Set(["None", "Some"])

/** For an integer type: a number with a fraction or an exponent is `not-an-integer`, anything else a mismatch. */
const notInteger = (expected: string, v: Value, at: At): never => mismatch(expected, v, at, v.kind === "number" ? "not-an-integer" : "type-mismatch")

/** The `~standard` property of a schema: validate haus text or a parsed Value. */
const standard = <A>(self: () => Schema<A>): StandardSchemaV1.Props<string | Value, A> => ({
  version: 1,
  vendor: "haus",
  validate: (input) => {
    try {
      if (typeof input === "string") return { value: parse(self(), input) }
      if (isValue(input)) return { value: decode(self(), input) }
      return { issues: [{ message: "expected haus text or a parsed haus Value" }] }
    } catch (e) {
      return issuesOf(e)
    }
  },
})

/** A schema written by hand (`expected`, `decode`, `encode`), made a Standard Schema too. */
export const withStandard = <A, S extends Omit<Schema<A>, "~standard">>(schema: S & Omit<Schema<A>, "~standard">): S & Schema<A> => {
  const self = { ...schema, "~standard": standard(() => self) } as S & Schema<A>
  return self
}

/**
 * Options of a codec written by hand (`h.refine`, `h.transform`): the id of
 * the type the codec is for, which its rejections carry (`codec-rejected`'s
 * `type`, spec §17). Without one, the schema's name for what it expects
 * (`schema.expected`).
 */
export interface CodecOptions {
  readonly type?: string
}

/** Where a type's rule counts the steps it takes (spec §15, "The cost of decoding"). */
export interface Meter { steps: number }

/** `schema` with `check` beyond it: what `check` rejects is `reject`ed, decoding and encoding. */
const refined = <A>(schema: Schema<A>, check: (value: A, meter: Meter) => string | undefined, reject: (at: At, why: string) => never): Schema<A> =>
  shaped(withStandard<A, Omit<Schema<A>, "~standard">>({
    expected: schema.expected,
    json: schema.json,
    decode: (v, at) => {
      const a = schema.decode(v, at)
      const { context } = at
      const { steps } = context
      const why = check(a, context)
      context.ruleSteps += context.steps - steps
      at.meter()
      return why === undefined ? a : reject(at, why)
    },
    // As decoding: the schema first, then the check.
    encode: (a, at) => {
      const v = schema.encode(a, at)
      const why = check(a, at.context)
      return why === undefined ? v : reject(at, why)
    },
  }), { kind: "refine", inner: schema, check: check as (a: never, meter: Meter) => string | undefined })

/**
 * `schema` with a check beyond it, as a codec adds one (spec §13.4): a value
 * that `check` rejects is an error when decoding (`codec-rejected`: the
 * schema accepted it, the codec doesn't, with `options.type` and the reason
 * as its cause) and when encoding (`cannot-encode`). `check` returns
 * undefined, or why it rejects the value. Accepted values are written as
 * `schema` writes them.
 *
 *   const Currency = h.refine(h.AnyTag, (c) => (typeof c === "string" && /^[A-Z]{3}$/.test(c) ? undefined : "three letters A–Z"))
 */
export const refine = <A>(schema: Schema<A>, check: (value: A) => string | undefined, options: CodecOptions = {}): Schema<A> =>
  refined(schema, (a) => check(a), (at, why) => at.codecRejected(options.type ?? schema.expected, why))

/**
 * @internal `schema` with its type's rule (spec/rules.md §9): a value `check`
 * rejects is `rule-rejected` with the type's id, and `cannot-encode` when
 * encoding.
 */
export const ruleChecked = <A>(schema: Schema<A>, type: string, check: (value: A, meter: Meter) => string | undefined): Schema<A> =>
  refined(schema, check, (at, why) => at.ruleRejected(type, why))

/** @internal Returns `schema` with a different schema-based JSON form (e.g. `std/uuid#Uuid` as a bare string, §16.3), preserving its shape. */
export const withJson = <A>(schema: Schema<A>, json: JsonType): Schema<A> => {
  const copy: Schema<A> = withStandard<A, Omit<Schema<A>, "~standard">>({
    expected: schema.expected,
    json,
    decode: schema.decode,
    encode: schema.encode,
  })
  const s = shapeOf(schema)
  return s !== undefined ? shaped(copy, s) : copy
}

/**
 * @internal What a codec's function throws to fail with a value of its own
 * (a Result's failure): `h.transform` reports `cause`, not this wrapper.
 */
export class CodecFailure {
  constructor(readonly cause: unknown) {}
}

/** Runs a codec's function; what it throws (other than haus's own errors and a stack overflow) is `onError` with it, unwrapped. */
const attempt = <T>(f: () => T, onError: (cause: unknown) => never): T => {
  try {
    return f()
  } catch (e) {
    if (isValueDecodeError(e) || e instanceof HausEncodeError || isStackOverflow(e)) throw e
    return onError(e instanceof CodecFailure ? e.cause : e)
  }
}

/**
 * `schema` with another host type, as a codec chooses one (spec §13.4):
 * `decode` turns what `schema` decoded into the host value, and `encode` turns
 * a host value back into one that `schema` encodes. Like `h.refine`, it runs
 * after `schema`, so it can reject more values, never fewer: when `decode`
 * throws, the value is `codec-rejected` at its place, with `options.type`
 * and what was thrown as its cause (the message is the error's); when
 * `encode` throws, `cannot-encode`.
 *
 * Decoding what `encode` gave must give the same value (decode, encode,
 * decode is the same as decode), and `decode` must not change what a value
 * means. A host type that keeps less than the value (a `Date` forgets the
 * offset) changes what is written back: say so where it is offered.
 *
 *   // A URL object; "not a url" is codec-rejected (new URL throws). Written back as its href.
 *   const Link = h.transform(h.String, (s) => new URL(s), (u) => u.href)
 */
export const transform = <A, B>(schema: Schema<A>, decode: (value: A) => B, encode: (value: B) => A, options: CodecOptions = {}): Schema<B> =>
  shaped(withStandard<B, Omit<Schema<B>, "~standard">>({
    expected: schema.expected,
    json: schema.json,
    decode: (v, at) => {
      const a = schema.decode(v, at)
      return attempt(() => decode(a), (cause) => at.codecRejected(options.type ?? schema.expected, cause))
    },
    encode: (b, at) => schema.encode(attempt(() => encode(b), (cause) => at.reject("cannot-encode", causeMessage(cause))), at),
  }), { kind: "transform", inner: schema, decode: decode as (a: never) => unknown, encode: encode as (b: never) => unknown })

// ── shapes, for the compiled codecs ──────────────────────────

/**
 * @internal What a schema of this module is, so that codec.ts can compile a
 * reader and a writer for it that do what its `decode` and `encode` do.
 * Schemas written by hand have none: the compiled codecs call their own
 * `decode` and `encode`.
 */
export type Shape =
  | { readonly kind: "string" | "int" | "decimal" | "bool" | "bytes" | "any" | "anyTag" }
  | { readonly kind: "smallInt"; readonly min: number; readonly max: number }
  | { readonly kind: "bigInt"; readonly min: bigint; readonly max: bigint }
  | { readonly kind: "float"; readonly name: FloatType }
  | {
    readonly kind: "tagged"
    readonly tag: string
    readonly format: RegExp
    readonly convert: (s: string) => unknown
    readonly toText: (a: never) => string
  }
  | { readonly kind: "array"; readonly item: AnySchema }
  | { readonly kind: "map"; readonly value: AnySchema }
  | { readonly kind: "maybe"; readonly inner: AnySchema; readonly none: Maybe<never> }
  | { readonly kind: "record"; readonly entries: ReadonlyArray<readonly [string, AnySchema]>; readonly closed: boolean }
  | { readonly kind: "variant"; readonly open: boolean; readonly cases: () => ReadonlyMap<string, CaseShape> }
  | { readonly kind: "enum"; readonly tags: ReadonlySet<string> }
  | { readonly kind: "secret"; readonly inner: AnySchema }
  | { readonly kind: "refine"; readonly inner: AnySchema; readonly check: (a: never, meter: Meter) => string | undefined }
  | { readonly kind: "transform"; readonly inner: AnySchema; readonly decode: (a: never) => unknown; readonly encode: (b: never) => unknown }
  | {
    readonly kind: "recursive"
    /** The key of its bookkeeping (`recursionOf`). */
    readonly self: object
    readonly body: () => AnySchema
    readonly maxDepth: number
  }

/**
 * @internal A variant's case as it is decoded: no payload, a record payload
 * (`schema` has the shape of a record, or of a Recursive that is one; its
 * fields nested in `value` when one is named `_tag`), positional arguments,
 * or one value.
 */
export type CaseShape =
  | { readonly kind: "unit" }
  | { readonly kind: "record"; readonly schema: AnySchema; readonly nests: boolean }
  | { readonly kind: "tuple"; readonly items: readonly AnySchema[] }
  | { readonly kind: "value"; readonly schema: AnySchema }

/** A schema's shape, with the functions it was registered with (a copy that replaces them is another schema). */
interface Registered {
  readonly shape: Shape
  readonly decode: unknown
  readonly encode: unknown
  readonly decodeRecord: unknown
  readonly encodeRecord: unknown
}

const shapes = new WeakMap<object, Registered>()

/** Registers `schema` as having `shape`, and returns it. */
const shaped = <S extends AnySchema>(schema: S, shape: Shape): S => {
  const { decode, encode, decodeRecord, encodeRecord } = schema as Partial<RecordSchema<unknown>>
  shapes.set(schema, { shape, decode, encode, decodeRecord, encodeRecord })
  return schema
}

/**
 * @internal The shape of a schema of this module, or undefined for one
 * written by hand (or a copy of one of this module's whose functions were
 * replaced: `{ ...h.String, decode }`).
 */
export const shapeOf = (schema: AnySchema): Shape | undefined => {
  const r = shapes.get(schema)
  if (r === undefined) return undefined
  const s = schema as Partial<RecordSchema<unknown>>
  return r.decode === s.decode && r.encode === s.encode && r.decodeRecord === s.decodeRecord && r.encodeRecord === s.encodeRecord ? r.shape : undefined
}

/** A schema from its decoder and encoder; every application counts one step. */
const make = <A>(expected: string, decode: (value: Value, at: At) => A, encode: (value: A, at: At) => Value, json: JsonType, shape: Shape): Schema<A> => {
  const self: Schema<A> = {
  "~standard": standard(() => self),
  expected,
  json,
  decode: (v, at) => {
    at.step()
    return decode(v, at)
  },
  encode: (a, at) => {
    at.step()
    return encodeShared(self, a, at, at.context, () => encode(a, at))
  },
  }
  return shaped(self, shape)
}

const invalid = (what: string, value: unknown, at: At, code: ErrorCode = "cannot-encode"): never =>
  at.reject(code, `expected ${what}, got ${describeJs(value)}`, { expected: what, found: describeJs(value) })

// ── scalars ──────────────────────────────────────────────────

const string_ = make(
  "String",
  (v, p) => (v.kind === "string" ? v.value : mismatch("String", v, p)),
  (s, p) => (typeof s === "string" ? uncheckedStr(writable(s, "string", p)) : invalid("a string", s, p)),
  { kind: "string" },
  { kind: "string" },
)

/**
 * A string or key of the application's data, as haus text: one with an
 * unpaired surrogate has no UTF-8 form (spec §4), `cannot-encode` at `at`.
 */
const writable = (s: string, what: "string" | "key", at: At): string => {
  if (unpairedSurrogate(s) >= 0) return at.reject("cannot-encode", `a ${what} with an unpaired surrogate, which has no UTF-8 form`)
  return s
}

const short = (text: string) => quoteText(text)
/** A type's description inside a record's, at most 80 characters. */
const brief = (text: string) => cutType(text, 80)

/** The fields a record's description lists; the rest are `…`. */
const MAX_FIELDS_SHOWN = 10

/** A record type in messages: `{ id: Int, name?: String | _ }`, its keys quoted, at most MAX_TYPE_SHOWN characters. */
const recordExpected = (entries: readonly (readonly [string, AnySchema])[], closed: boolean): string => {
  const fields = entries.slice(0, MAX_FIELDS_SHOWN).map(([k, s]) => `${quoteKey(k)}${s.optional ? "?" : ""}: ${brief(s.expected)}`)
  return cutType(`{ ${[...fields, ...(entries.length > MAX_FIELDS_SHOWN ? ["…"] : [])].join(", ")}${closed ? "" : " | _"} }`)
}

/**
 * An integer as a number value, always decimal (spec §11): one longer than
 * the number limit of the reader written for can't be written (spec §7).
 */
const integer = (text: string, at: At): HNumber =>
  text.length > at.limits.maxNumberLength ? at.reject("number-too-long", `number literal longer than ${at.limits.maxNumberLength} characters`) : uncheckedNum(text)

/** `v`, whose number, if it is one, is within the call's limits (spec §9.8). */
const within = <V extends Value>(v: V, at: At): V => {
  const issue = v.kind === "number" ? numberLimitIssue(v.text, at.limits) : undefined
  return issue === undefined ? v : at.reject(issue.code, issue.reason)
}

/** Any integer, as a bigint (the prelude's arbitrary-size `Int`). */
const int = make(
  "Int",
  (v, p) => (v.kind === "number" && INTEGER.test(v.text) ? BigInt(v.text) : notInteger("Int", v, p)),
  (n, p) => (typeof n === "bigint" ? integer(n.toString(), p) : invalid("a bigint", n, p)),
  { kind: "integer", quoted: true },
  { kind: "int" },
)

/** A bounded integer as a JS number (Int8 … UInt32). Out of range is an error. */
const smallInt = (name: string, min: number, max: number) =>
  make(name, (v, p) => {
    if (v.kind !== "number" || !INTEGER.test(v.text)) return notInteger(name, v, p)
    const n = Number(v.text) + 0 // exact within these ranges (a longer literal is out of range anyway); + 0 turns -0 into 0
    return n >= min && n <= max ? n : p.reject("out-of-range", `${short(v.text)} is out of range for ${name} (${min} to ${max})`, { expected: `${name} (${min} to ${max})`, found: short(v.text) })
  }, (n, p) => (typeof n === "number" && Number.isInteger(n) && n >= min && n <= max ? integer(String(n), p) : invalid(`an integer from ${min} to ${max}`, n, p)), { kind: "integer", quoted: false }, { kind: "smallInt", min, max })

/** A bounded integer as a bigint (Int64, UInt64). Out of range is an error. */
const bigInt = (name: string, min: bigint, max: bigint) =>
  make(name, (v, p) => {
    if (v.kind !== "number" || !INTEGER.test(v.text)) return notInteger(name, v, p)
    const n = BigInt(v.text)
    return n >= min && n <= max ? n : p.reject("out-of-range", `${short(v.text)} is out of range for ${name} (${min} to ${max})`, { expected: `${name} (${min} to ${max})`, found: short(v.text) })
  }, (n, p) => (typeof n === "bigint" && n >= min && n <= max ? integer(n.toString(), p) : invalid(`a bigint from ${min} to ${max}`, n, p)), { kind: "integer", quoted: true, bounded: true }, { kind: "bigInt", min, max })

const int8 = smallInt("Int8", -128, 127)
const int16 = smallInt("Int16", -32768, 32767)
const int32 = smallInt("Int32", -2147483648, 2147483647)
const uint8 = smallInt("UInt8", 0, 255)
const uint16 = smallInt("UInt16", 0, 65535)
const uint32 = smallInt("UInt32", 0, 4294967295)
const int64 = bigInt("Int64", -(2n ** 63n), 2n ** 63n - 1n)
const uint64 = bigInt("UInt64", 0n, 2n ** 64n - 1n)

/** @deprecated Use `Int`, which is a bigint of any size. */
const bigint_ = int

/**
 * Binary floating point (spec §15): the nearest value, too large is an error.
 * Also `NaN`, `Infinity`, `NegInfinity` (prelude). Written in one spelling:
 * the fewest digits that read back as the same value.
 */
const float = (name: FloatType) => make(
  name,
  (v, p) =>
    v.kind === "number" ? (toFloat(v.text, name) ?? p.reject("out-of-range", `${short(v.text)} is too large for ${name}`, { expected: name, found: short(v.text) }))
    : (specialFloat(v) ?? mismatch(name, v, p)),
  (n, p) => (typeof n === "number" ? within(floatValue(n, name) ?? invalid(`a number within the range of ${name}`, n, p), p) : invalid("a number", n, p)),
  { kind: "float" },
  { kind: "float", name },
)

const float64 = float("Float64")
/** A binary32 value, as a JS number (an exact `Math.fround` value). */
const float32 = float("Float32")

/**
 * Exact decimal, returned as its normalized literal text (e.g. "19.90",
 * "1.5e3"): any number, scale and exponent kept. Pass it to a decimal library.
 */
const decimal: Schema<DecimalHost> = make(
  "Decimal",
  (v, p) => (v.kind === "number" ? (v.text as DecimalHost) : mismatch("Decimal", v, p)),
  (d, p) => numberFromText(d, 'a decimal string like "19.90"', p),
  { kind: "decimal" },
  { kind: "decimal" },
)

/**
 * A number given as literal text (a `Decimal`, a number in a raw value) as a
 * number value: normalized as the parser would (`1E5` → `1e5`, `0xFF` →
 * `255`), and within the call's limits (spec §9.8).
 */
const numberFromText = (text: unknown, expected: string, at: At): HNumber => {
  const normalized = typeof text === "string" ? normalizeNumber(text, at.limits) : undefined
  if (normalized === undefined) return invalid(expected, text, at)
  return within(uncheckedNum(normalized), at)
}

const bool = make(
  "Bool",
  (v, p) =>
    v.kind === "variant" && v.args.length === 0 && (v.tag === "True" || v.tag === "False")
      ? v.tag === "True"
      : notCase("Bool (True | False)", v, p, BOOL_TAGS),
  (b, p) => (typeof b === "boolean" ? uncheckedVariant(b ? "True" : "False") : invalid("a boolean", b, p)),
  { kind: "bool" },
  { kind: "bool" },
)

/** A byte string, `x"0b34ff"`, as a Uint8Array. */
const bytes_ = make(
  "Bytes",
  (v, p) => (v.kind === "bytes" ? v.bytes : mismatch("Bytes", v, p)),
  (b, p) =>
    b instanceof Uint8Array ? uncheckedBytes(b) : invalid("a Uint8Array", b, p),
  { kind: "bytes" },
  { kind: "bytes" },
)

/** A prelude scalar: `Tag("text")` where the text must match `format`. */
const taggedString = <A>(tag: string, format: RegExp, convert: (s: string) => A | undefined, toText: (a: A) => string) =>
  make(tag, (v, p) => {
    if (v.kind !== "variant" || v.tag !== tag) return mismatch(`${tag}("…")`, v, p)
    const arg = v.args[0]
    if (v.args.length !== 1 || arg?.kind !== "string") return mismatch(`${tag}("…")`, v, p)
    const out = format.test(arg.value) ? convert(arg.value) : undefined
    if (out === undefined) return p.reject("invalid-time", `invalid ${tag} "${quoteText(arg.value)}"`, { key: 0 })
    return out
  }, (a, p) => {
    const text = toText(a)
    if (typeof text !== "string" || !format.test(text) || convert(text) === undefined) return invalid(`a valid ${tag}`, text, p)
    p.open() // `Date("…")`: a payload is a level
    return uncheckedVariant(tag, [uncheckedStr(text)])
  }, { kind: "time", tag }, { kind: "tagged", tag, format, convert, toText: toText as (a: never) => string })

/** `Date("2026-11-07")`, returned as the validated ISO string (branded `Date`). */
const date: Schema<HausDate> = taggedString("Date", /^\d{4}-\d{2}-\d{2}$/, (s) => (checkStdTime("Date", s) === undefined ? (s as HausDate) : undefined), (s) => s)

/**
 * Any std/time type as its validated text (branded), exactly as written:
 * `Time("09:30:00")` → "09:30:00", `Duration("PT48H")` → "PT48H". Encoding
 * writes it back unchanged, offsets and fractions included.
 */
export const StdTime = <T extends StdTimeType>(type: T): Schema<StdTimeHost[T]> =>
  taggedString(type, /^/, (s) => (checkStdTime(type, s) === undefined ? (s as StdTimeHost[T]) : undefined), (s) => s)

/** `Instant("2026-11-07T10:00:00.250+01:00")` → "2026-11-07T10:00:00.250+01:00", as written. For a JS Date, `h.InstantAsDate`. */
const instant: Schema<InstantHost> = StdTime("Instant")

/**
 * `Instant("2026-11-07T10:00:00Z")` as a JS Date, for applications that want
 * one: `h.Instant` with `h.transform`. Lossy (spec §13.4): a Date keeps the
 * instant in milliseconds, not the offset or the fraction as written, so
 * `Instant("…10:00:00.250+01:00")` is written back as
 * `Instant("…09:00:00.250Z")`, a different haus value with another hash.
 * `h.Instant` keeps the text.
 */
export const InstantAsDate: Schema<globalThis.Date> = transform(
  instant,
  (s) => new globalThis.Date(s),
  (d) => {
    if (!(d instanceof globalThis.Date) || isNaN(d.getTime())) throw new Error(`expected a valid Date, got ${describeJs(d)}`)
    return d.toISOString() as InstantHost
  },
)

export {
  bigint_ as BigInt,
  bool as Bool,
  bytes_ as Bytes,
  date as Date,
  decimal as Decimal,
  float32 as Float32,
  float64 as Float64,
  instant as Instant,
  int as Int,
  int8 as Int8,
  int16 as Int16,
  int32 as Int32,
  int64 as Int64,
  string_ as String,
  uint8 as UInt8,
  uint16 as UInt16,
  uint32 as UInt32,
  uint64 as UInt64,
}

// ── containers ───────────────────────────────────────────────

const array_ = <A>(item: Schema<A>): Schema<readonly A[]> => {
  const expected = cutType(`Array ${item.expected}`)
  const self: Schema<readonly A[]> = make<readonly A[]>(
    expected,
    (v, p) => (v.kind === "array" ? v.items.map((x, i) => item.decode(x, p.child(i))) : mismatchOf(self, expected, v, p)),
    (xs, p) => {
      if (!Array.isArray(xs)) return invalidOf(self, "an array", xs, p)
      p.open()
      return p.enter(xs, () => uncheckedArr((xs as readonly A[]).map((x, i) => item.encode(x, p.child(i)))))
    },
    { kind: "array", item: jsonType(item) },
    { kind: "array", item },
  )
  return self
}

export { array_ as Array }

/**
 * A record used as a dictionary: any string keys, one value type
 * (`Map v` in the prelude). `{ en: "Hello", "pt-BR": "Olá" }` →
 * `Map { "en" => "Hello", "pt-BR" => "Olá" }`. A JS Map, so keys like
 * `__proto__` are plain data.
 */
const map_ = <A>(value: Schema<A>): Schema<ReadonlyMap<string, A>> => {
  const self: Schema<ReadonlyMap<string, A>> = make<ReadonlyMap<string, A>>(
    cutType(`Map ${value.expected}`),
    (v, at) => {
      const p = at.record()
      if (v.kind !== "record") return mismatchOf(self, `Map ${value.expected} (a record)`, v, p)
      const out = new Map<string, A>()
      for (const [k, x] of v.fields) out.set(k, value.decode(x, p.child(k)))
      return out
    },
    (m, at) => {
      const p = at.record()
      if (!(m instanceof Map)) return invalidOf(self, "a Map", m, p)
      p.open()
      return p.enter(m, () => uncheckedRec(new Map([...m].map(([k, x]) => {
        if (typeof k !== "string") return invalidOf(self, "string keys", k, p)
        return [writable(k, "key", p), value.encode(x, p.child(k))] as const
      }))))
    },
    { kind: "map", value: jsonType(value) },
    { kind: "map", value },
  )
  return self
}

export { map_ as Map }

/**
 * `Maybe a`: `None` → `{ _tag: "None" }`, `Some(x)` → `{ _tag: "Some", value: x }`,
 * like every other variant with one argument. Tagged, never `x | null`, so
 * that `Maybe (Maybe Int)` keeps `None` and `Some(None)` apart. Always written
 * out in the data: `Maybe` is an ordinary variant, and a missing field is not
 * `None` (use `h.Optional`: `h.Optional(h.Maybe(T))` has three states, key
 * missing, None and Some).
 *
 *   const note = h.parse(h.Maybe(h.String), `Some("gift")`)   // { _tag: "Some", value: "gift" }
 *   h.Maybe.toNullable(note)                                   // "gift"
 *   h.stringify(h.Maybe(h.String), h.Maybe.none)               // "None"
 */
export type Maybe<A> = { readonly _tag: "None" } | { readonly _tag: "Some"; readonly value: A }

const none: Maybe<never> = Object.freeze({ _tag: "None" })

const isMaybe = (u: unknown): u is Maybe<unknown> =>
  typeof u === "object" && u !== null &&
  ((u as { _tag?: unknown })._tag === "None" || ((u as { _tag?: unknown })._tag === "Some" && Object.hasOwn(u, "value")))

const maybe_ = <A>(inner: Schema<A>): Schema<Maybe<A>> => {
  const self: Schema<Maybe<A>> = make<Maybe<A>>(
    cutType(`Maybe ${inner.expected}`),
    (v, p) => {
      if (v.kind === "variant" && v.tag === "None" && v.args.length === 0) return none
      if (v.kind === "variant" && v.tag === "Some" && v.args.length === 1) return { _tag: "Some", value: inner.decode(v.args[0]!, p.argument(0)) }
      const expected = `None | Some(${inner.expected})`
      return mismatchOf(self, expected, v, p, caseCode(v, MAYBE_TAGS), () => notCase(expected, v, p, MAYBE_TAGS, (tag) => (tag === "Some" ? argsOf([inner], (s) => s.expected) : { kind: "none" })))
    },
    (a, p) => {
      if (!isMaybe(a)) return invalidOf(self, `a Maybe ({ _tag: "None" } or { _tag: "Some", value })`, a, p)
      if (a._tag === "None") return uncheckedVariant("None")
      return p.enter(a, () => uncheckedVariant("Some", [inner.encode((a as { readonly value: A }).value, p.argument(0))]))
    },
    { kind: "maybe", item: jsonType(inner) },
    { kind: "maybe", inner, none },
  )
  return self
}

export const Maybe = Object.assign(maybe_, {
  /** `None`. */
  none,
  /** `Some(value)`. */
  some: <A>(value: A): Maybe<A> => ({ _tag: "Some", value }),
  /** `Some(value)` for a value, `None` for null and undefined. */
  fromNullable: <A>(value: A | null | undefined): Maybe<A> => (value === null || value === undefined ? none : { _tag: "Some", value }),
  /** The value of a `Some`, or null for `None`. Collapses `Some(None)` and `None` of a nested Maybe: use it at the edge only. */
  toNullable: <A>(m: Maybe<A>): A | null => (m._tag === "Some" ? m.value : null),
  /** The value of a `Some`, or `orElse()` for `None`. */
  getOrElse: <A, B>(m: Maybe<A>, orElse: () => B): A | B => (m._tag === "Some" ? m.value : orElse()),
  /** Whether `u` is a Maybe: `{ _tag: "None" }` or `{ _tag: "Some", value }`. */
  is: isMaybe,
})

/**
 * A record field that may be missing: `name?: T` in a schema. In the decoded
 * object the key is then absent (`name?: T` in TypeScript); when encoding, an
 * absent key (or `undefined`) leaves the field out. Only meaningful as a
 * record field.
 *
 *   h.Record({ name: h.String, nickname: h.Optional(h.String) })
 *   // { name: "Ada" } and { name: "Ada", nickname: "ada" } are both valid
 *
 * For a partial update that can also clear a value, combine it with Maybe:
 * `h.Optional(h.Maybe(h.String))` reads a missing key (not given), `None`
 * (`{ _tag: "None" }`: clear) and `Some(x)` (`{ _tag: "Some", value: x }`: set).
 */
export const Optional = <A>(inner: Schema<A>): OptionalSchema<A> => {
  const self: OptionalSchema<A> = { ...inner, "~standard": standard(() => self), optional: true }
  // The same decoder and encoder as `inner`: the same shape, if it has one.
  const shape = shapeOf(inner)
  return shape === undefined ? self : shaped(self, shape)
}

export interface OptionalSchema<A> extends Schema<A> {
  readonly optional: true
}

// ── records ──────────────────────────────────────────────────

export type Fields = Readonly<Record<string, AnySchema>>
type OptionalKeys<F extends Fields> = { [K in keyof F]: F[K] extends { readonly optional: true } ? K : never }[keyof F]
type Simplify<T> = { [K in keyof T]: T[K] } & {}
/** Required fields as `key: T`, `h.Optional` fields as `key?: T`. */
export type RecordOf<F extends Fields> = Simplify<
  { readonly [K in Exclude<keyof F, OptionalKeys<F>>]: Infer<F[K]> } & { readonly [K in OptionalKeys<F>]?: Infer<F[K]> }
>

export interface RecordSchema<A> extends Schema<A> {
  readonly kind: "record"
  /** The record's field names, in order. */
  readonly keys: ReadonlyArray<string>
  readonly decodeRecord: (value: HRecord, at: At) => A
  readonly encodeRecord: (value: A, at: At) => HRecord
}

/** A type with no more fields than this is gone through whole for each record. */
const FEW_FIELDS = 32

/**
 * A record with these fields. Open by default: extra fields are ignored, so
 * a newer sender can add fields without breaking this reader; encoding leaves
 * them out. `{ closed: true }` rejects unknown fields instead, decoding and
 * encoding (an object's own enumerable properties; one that is `undefined`
 * counts as missing).
 */
const record_ = <F extends Fields>(fields: F, options: { closed?: boolean } = {}): RecordSchema<RecordOf<F>> => {
  const entries = Object.entries(fields)
  // Field types shortened: records nested in records (P a a inside P a a …) would otherwise double the text at every level.
  const expected = recordExpected(entries, options.closed === true)
  // The fields by name, and how many are required: made when first needed.
  let index: ReadonlyMap<string, number> | undefined
  let required = -1
  /**
   * The fields to go through for a record that has the names `names`: all of them; or for one with few of many,
   * those it has, when none that is required is missing, so that a type of a thousand optional fields costs a small
   * record nothing (spec §15, "The cost of decoding").
   */
  const fieldsFor = (count: number, names: Iterable<string>): typeof entries => {
    if (entries.length <= 2 * count) return entries
    index ??= new globalThis.Map(entries.map(([key], i) => [key, i]))
    if (required < 0) required = entries.filter(([, schema]) => !schema.optional).length
    const found: number[] = []
    let missing = required
    for (const name of names) {
      const i = index.get(name)
      if (i === undefined) continue
      found.push(i)
      if (!entries[i]![1].optional) missing--
    }
    return missing > 0 ? entries : found.sort((a, b) => a - b).map((i) => entries[i]!)
  }
  const unknownField = (key: string, at: At): never => at.reject("unknown-field", `unexpected field '${quoteText(key)}' (record is closed)`, { key })
  const decodeRecord = (v: HRecord, at: At) => {
    const out: Record<string, unknown> = {}
    for (const [key, schema] of entries.length <= FEW_FIELDS ? entries : fieldsFor(v.fields.size, v.fields.keys())) {
      const field = v.fields.get(key)
      if (field !== undefined) setOwn(out, key, schema.decode(field, at.child(key)))
      else if (!schema.optional) at.reject("missing-field", `missing field '${quoteText(key)}'`, { expected: `the field '${quoteText(key)}'` })
    }
    if (options.closed) {
      for (const key of v.fields.keys()) {
        if (!Object.hasOwn(fields, key)) unknownField(key, at)
      }
    }
    return out as RecordOf<F>
  }
  const encodeRecord = (a: RecordOf<F>, at: At): HRecord => {
    if (typeof a !== "object" || a === null) return invalidOf(self, "an object", a, at)
    at.open()
    return at.enter(a, () => {
      const out = new Map<string, Value>()
      const names = entries.length <= FEW_FIELDS ? undefined : Object.getOwnPropertyNames(a)
      for (const [key, schema] of names === undefined ? entries : fieldsFor(names.length, names)) {
        const value = Object.hasOwn(a, key) ? (a as Record<string, unknown>)[key] : undefined
        // An optional field without a value is left out; nothing is written in its place.
        if (schema.optional && value === undefined) continue
        out.set(key, schema.encode(value, at.child(key)))
      }
      if (options.closed) {
        for (const key of Object.keys(a)) {
          if (!Object.hasOwn(fields, key) && (a as Record<string, unknown>)[key] !== undefined) unknownField(key, at)
        }
      }
      return uncheckedRec(out)
    })
  }
  const json: JsonRecordType = { kind: "record", fields: new globalThis.Map(entries.map(([k, s]) => [k, jsonType(s)])), closed: options.closed ?? false }
  const self: RecordSchema<RecordOf<F>> = {
    "~standard": standard(() => self),
    kind: "record",
    keys: entries.map(([k]) => k),
    expected,
    json,
    decodeRecord,
    encodeRecord,
    decode: (v, at) => {
      at.step()
      return v.kind === "record" ? decodeRecord(v, at.record()) : mismatchOf(self, "record", v, at)
    },
    encode: (a, at) => {
      at.step()
      return encodeShared(self, a, at, at.context, () => encodeRecord(a, at.record()))
    },
  }
  return shaped(self, { kind: "record", entries, closed: options.closed ?? false })
}

/**
 * A new own property: defineProperty, so that a field named "__proto__" (or
 * any name the prototype chain has, maybe as a setter or read-only) can't
 * replace the object's prototype or be refused. Hot: a name the chain doesn't
 * have is assigned, which makes the same property and is much faster.
 */
const setOwn = (out: Record<string, unknown>, key: string, value: unknown): void => {
  if (key in out) defineOwn(out, key, value)
  else out[key] = value
}

export { record_ as Record }

// ── variants ─────────────────────────────────────────────────

/** A case without payload: `Heartbeat`. */
export const Unit: { readonly kind: "unit" } = { kind: "unit" }

/** A case with positional payload: `Point(1, 2)` → `{ _tag: "Point", values: [1, 2] }`. */
export const Tuple = <const S extends readonly AnySchema[]>(...items: S) => ({ kind: "tuple" as const, items })

export type TupleSchema<S extends readonly AnySchema[]> = { readonly kind: "tuple"; readonly items: S }

// eslint-disable-next-line @typescript-eslint/no-explicit-any
type Case = typeof Unit | RecordSchema<any> | TupleSchema<readonly AnySchema[]> | AnySchema
type Cases = Readonly<Record<string, Case>>

/**
 * The decoded form of each case:
 *   Unit          → { _tag }
 *   Record({...}) → { _tag, ...fields }        (`Circle { radius: 5 }`)
 *                   { _tag, value: { ...fields } } when one of the fields is
 *                   named `_tag`, which can't go beside the tag (`Odd { _tag: 1 }`)
 *                   A `Recursive` whose schema is a record is a record case too,
 *                   as a named record is in a schema file (spec §15).
 *   Tuple(a, b)   → { _tag, values: [a, b] }    (`Point(1, 2)`)
 *   any schema    → { _tag, value }             (`Ok("done")`)
 */
export type CaseOf<T extends string, C> =
  C extends typeof Unit ? { readonly _tag: T }
  : C extends RecordSchema<infer A> | RecursiveRecord<infer A> ? ("_tag" extends keyof A ? { readonly _tag: T; readonly value: A } : { readonly _tag: T } & A)
  : C extends TupleSchema<infer S> ? { readonly _tag: T; readonly values: { readonly [I in keyof S]: Infer<S[I]> } }
  : C extends Schema<infer A> ? { readonly _tag: T; readonly value: A }
  : never

export type VariantOf<C extends Cases> = { [T in keyof C & string]: CaseOf<T, C[T]> }[keyof C & string]

/** A tag an open variant doesn't know. The raw value is kept for logging or forwarding. */
export interface Unknown {
  readonly _tag: "@unknown"
  readonly tag: string
  readonly value: HVariant
}

/** Whether `u` is an `Unknown` (to encode: its raw value, after `checkedValue`). */
const isUnknown = (u: unknown): u is { readonly _tag: "@unknown"; readonly value: unknown } =>
  typeof u === "object" && u !== null && (u as { readonly _tag?: unknown })._tag === "@unknown"

// eslint-disable-next-line @typescript-eslint/no-explicit-any
const isRecordSchema = (c: Case): c is RecordSchema<any> => "kind" in c && c.kind === "record"
const isTuple = (c: Case): c is TupleSchema<readonly AnySchema[]> => "kind" in c && c.kind === "tuple"

/** A record payload with a field named `_tag`: its fields can't go beside the tag, so they are nested, `{ _tag, value: { … } }`. */
// eslint-disable-next-line @typescript-eslint/no-explicit-any
const nestsPayload = (c: RecordSchema<any>): boolean => c.keys.includes("_tag")

/** A record case's type for hints, without the open record's `| _`: `{ r: Float64 }`. */
// eslint-disable-next-line @typescript-eslint/no-explicit-any
const recordType = (c: RecordSchema<any>): string => c.expected.replace(/ \| _ \}$/, " }")

/** The place of argument `i` of a tag's `n`. */
const argumentAt = (at: At, i: number, n: number): At => (n === 1 ? at.argument(i) : at.child(i))

/** A variant's payload as an error describes it: `no payload`, `1 argument (a number)`, `a record`. */
const payloadFound = (v: HVariant): string =>
  v.args.length === 0 ? "no payload"
  : v.args.length === 1 && v.args[0]!.kind === "record" ? "a record"
  : v.args.length === 1 ? `1 argument (${describe(v.args[0]!)})`
  : `${v.args.length} arguments`

/** A list of tags for error messages, shortened for very large variants. */
const tagList = (tags: readonly string[]) => (tags.length > 10 ? `${quoteNames(tags.slice(0, 10), " | ")} | … (${tags.length} tags)` : quoteNames(tags, " | "))

/**
 * A case as it is used: a `Recursive` whose schema is a record is a record
 * case (spec §15: a case with one argument of a record type), entered through
 * the `Recursive`. Decided when the variant is first used, since the
 * `Recursive` may not be built yet when the variant is made.
 */
const caseOf = (c: Case): Case => recordBodies.get(c)?.() ?? c

const variantSchema = <C extends Cases, A>(cases: C, open: boolean): Schema<A> => {
  const tags = Object.keys(cases)
  const expected = `< ${tagList(tags)}${open ? " | _" : ""} >`
  const written = Object.entries(cases)
  // Dispatch is one hash lookup on the tag: never "try each case and backtrack".
  let resolved: Map<string, Case> | undefined
  const byTag = (): Map<string, Case> => (resolved ??= new Map(written.map(([tag, c]) => [tag, caseOf(c)])))
  const jsonOf = (): JsonType => ({ kind: "variant", open, cases: new Map([...byTag()].map(([tag, c]) => [tag, jsonCase(c)])) })
  let lazyJson: JsonType | undefined
  // With a Recursive among the cases, the form is known once it is built: a lazy link (the same object every time).
  const json: JsonType = written.some(([, c]) => recordBodies.has(c)) ? { kind: "lazy", get: () => (lazyJson ??= jsonOf()) } : jsonOf()
  const self: Schema<A> = make<A>(expected, (v, at) => {
    if (v.kind !== "variant") return mismatchOf(self, expected, v, at)
    const c = byTag().get(v.tag)
    if (c === undefined) {
      if (open) return unknownOf(v) as A
      const listed = `one of ${tagList(tags)}`
      return mismatchOf(self, listed, v, at, "unknown-tag", () => at.reject("unknown-tag", `unknown tag '${quoteText(v.tag)}', expected ${listed}`, { expected: listed, found: quoteText(v.tag) }))
    }
    const wrong = (shape: string, takes: CasePayload): never =>
      mismatchOf(self, `${shape} for the tag`, v, at, "wrong-payload", () => at.reject("wrong-payload", `'${quoteText(v.tag)}' expects ${shape}, found ${payloadFound(v)}`, { expected: shape, found: payloadFound(v), hint: payloadHint(v.tag, takes) }))
    const arity = (n: number, shape: string, takes: () => CasePayload) => {
      if (v.args.length !== n) wrong(shape, takes())
    }
    if (c === Unit) {
      arity(0, "no payload", () => ({ kind: "none" }))
      return { _tag: v.tag } as A
    }
    if (isRecordSchema(c)) {
      // One argument that is a record: `Circle(1.5)` is the wrong payload, at the variant (spec §15).
      const [arg] = v.args
      if (v.args.length !== 1 || arg?.kind !== "record") return wrong("a record payload", { kind: "record", type: recordType(c) })
      const out = c.decodeRecord(arg, at) as Record<string, unknown>
      if (nestsPayload(c)) return { _tag: v.tag, value: out } as A
      // Spreading defines each property, as `setOwn` does: a field named `__proto__` stays a field.
      return { _tag: v.tag, ...out } as A
    }
    if (isTuple(c)) {
      arity(c.items.length, `${c.items.length} argument(s)`, () => argsOf(c.items, (s) => s.expected))
      return { _tag: v.tag, values: c.items.map((s, i) => s.decode(v.args[i]!, argumentAt(at, i, c.items.length))) } as A
    }
    arity(1, "one argument", () => argsOf([c as AnySchema], (s) => s.expected))
    return { _tag: v.tag, value: (c as AnySchema).decode(v.args[0]!, at.argument(0)) } as A
  }, (a, at) => {
    const obj = a as { _tag?: unknown; tag?: unknown; value?: unknown; values?: unknown }
    if (typeof obj !== "object" || obj === null || typeof obj._tag !== "string") return invalidOf(self, "an object with a _tag", a, at)
    // Unknown variants are written back as they were received, after checking
    // that what's there really is a haus value within the limits.
    if (open && isUnknown(obj)) {
      const raw = checkedValue(obj.value, at)
      // An unknown value is one whose tag the variant doesn't list (spec §15).
      if (raw.kind !== "variant") return invalid("a variant", raw, at)
      if (byTag().has(raw.tag)) return invalid(`a tag the variant doesn't list (${quoteText(raw.tag)} is one of its cases)`, raw.tag, at)
      return raw
    }
    const c = byTag().get(obj._tag)
    if (c === undefined) return invalidOf(self, `one of ${tagList(tags)}`, obj._tag, at)
    if (c === Unit) return uncheckedVariant(obj._tag)
    return at.enter(obj, () => {
      const tag = obj._tag as string
      if (isRecordSchema(c)) {
        if (nestsPayload(c)) return uncheckedVariant(tag, [c.encodeRecord(obj.value, at)])
        const { _tag, ...fields } = obj as Record<string, unknown>
        return uncheckedVariant(tag, [c.encodeRecord(fields, at)])
      }
      if (isTuple(c)) {
        const values = obj.values
        if (!Array.isArray(values) || values.length !== c.items.length) return invalid(`${c.items.length} values`, values, at)
        return uncheckedVariant(tag, c.items.map((s, i) => s.encode(values[i], argumentAt(at, i, c.items.length))))
      }
      return uncheckedVariant(tag, [(c as AnySchema).encode(obj.value, at.argument(0))])
    })
  }, json, { kind: "variant", open, cases: () => new Map(written.map(([tag, c]) => [tag, caseShape(c)])) })
  return self
}

/**
 * A case as the compiled codecs see it (`CaseShape`), as `caseOf` decides it:
 * a Recursive whose body is a record (through other Recursives) is a record
 * case. Through the Recursives' shapes, not `recordBodies`: a build that
 * fails here fails again on first use, as it would have (see `Recursive`).
 */
const caseShape = (c: Case): CaseShape => {
  if (c === Unit) return { kind: "unit" }
  if (isTuple(c)) return { kind: "tuple", items: c.items }
  const seen = new Set<object>()
  for (let x: Case = c; ;) {
    // eslint-disable-next-line @typescript-eslint/no-explicit-any
    if (isRecordSchema(x)) return { kind: "record", schema: c as AnySchema, nests: nestsPayload(x as RecordSchema<any>) }
    const shape = shapeOf(x as AnySchema)
    if (shape?.kind !== "recursive" || seen.has(x)) return { kind: "value", schema: c as AnySchema }
    seen.add(x)
    x = shape.body()
  }
}

/** The JSON forms of a case's arguments: made once for a list, which the copies of a case share. */
const jsonLists = new WeakMap<readonly AnySchema[], readonly JsonType[]>()
const jsonTypes = (items: readonly AnySchema[]): readonly JsonType[] => {
  let made = jsonLists.get(items)
  if (made === undefined) jsonLists.set(items, (made = items.map(jsonType)))
  return made
}

/** The schema-based JSON form of a variant case: a record payload's fields go beside `_tag`, other payloads are positional. */
const jsonCase = (c: Case): JsonCase => {
  if (c === Unit) return { kind: "unit" }
  if (isRecordSchema(c)) return c.json?.kind === "record" ? { kind: "record", record: c.json } : { kind: "positional", items: [jsonType(c)] }
  if (isTuple(c)) return { kind: "positional", items: jsonTypes(c.items) }
  return { kind: "positional", items: [jsonType(c as AnySchema)] }
}

/**
 * A raw `Value` handed to the encoder (an `Any`, an Unknown's payload): a
 * haus value (one the constructors built or a reader read, spec §11), within
 * the call's limits (spec §9, items 5 and 8): its depth here, and its
 * numbers; its length counts in the whole value's. It is written back as it
 * is.
 */
export const checkedValue = (raw: unknown, at: At): Value => {
  at.step()
  if (!isValue(raw)) return invalid("a haus value", raw, at)
  const place = placeOf(raw, at)
  if (place.depth + raw.depth > at.maxDepth) at.reject("nesting-too-deep", `value nested deeper than ${at.maxDepth} levels`)
  checkParts(raw, place, new Map())
  return raw
}

/**
 * Every number in `v` is within the call's limits. A container that several share is looked at once; one changed by a
 * cast, to hold something that is no value or to hold itself, is found here too.
 */
const checkParts = (v: Value, at: At, seen: Map<Value, "open" | "done">): void => {
  if (!isValue(v)) return invalid("a haus value", v, at)
  if (v.kind === "number") {
    const issue = numberLimitIssue(v.text, at.limits)
    if (issue !== undefined) at.reject(issue.code, issue.reason)
    return
  }
  if (!isContainer(v)) return
  const state = seen.get(v)
  if (state === "open") at.reject("cyclic-value", "cyclic value: a value contains itself")
  if (state !== undefined) return
  seen.set(v, "open")
  if (v.kind === "record") for (const [k, x] of v.fields) checkParts(x, at.child(k), seen)
  else if (v.kind === "array") v.items.forEach((x, i) => checkParts(x, at.child(i), seen))
  // `Tag { … }` is one level, as in the parser; `Tag(a, b)` nests its arguments.
  else if (v.kind === "variant") v.args.forEach((x, i) => checkParts(x, v.args.length === 1 && x.kind === "record" ? at.payload(i) : at.child(i), seen))
  seen.set(v, "done")
}

/** A closed variant: any other tag is an error. */
export const Variant = <const C extends Cases>(cases: C): Schema<VariantOf<C>> => variantSchema(cases, false)

/** An open variant (`< A | B | _ >`): other tags decode as `Unknown` instead of failing. */
export const OpenVariant = <const C extends Cases>(cases: C): Schema<VariantOf<C> | Unknown> => variantSchema(cases, true)

/** Shorthand for a closed variant of payload-less tags, decoded to string literals. */
export const Enum = <const T extends readonly string[]>(...tags: T): Schema<T[number]> => enumOf(tags)

/** @internal `Enum` of a list of tags of any length: a call takes only so many arguments. */
export const enumOf = <const T extends readonly string[]>(tags: T): Schema<T[number]> => {
  const known = new Set<string>(tags)
  return make(
    `< ${tagList(tags)} >`,
    (v, at) =>
      v.kind === "variant" && v.args.length === 0 && known.has(v.tag)
        ? (v.tag as T[number])
        : notCase(`one of ${tagList(tags)}`, v, at, known),
    (t, at) => (typeof t === "string" && known.has(t) ? uncheckedVariant(t) : invalid(`one of ${tagList(tags)}`, t, at)),
    { kind: "variant", open: false, cases: new Map(tags.map((t) => [t, { kind: "unit" }])) },
    { kind: "enum", tags: known },
  )
}

/**
 * `< >`, a variant with any tags (spec §15): every value is an unknown one. A
 * tag without payload decodes to its name (`EUR` → "EUR"); any other value
 * to an `Unknown` that keeps it exactly.
 */
export const AnyTag: Schema<string | Unknown> = make(
  "< >",
  (v, at) => (v.kind !== "variant" ? mismatch("a variant", v, at) : v.args.length === 0 ? v.tag : unknownOf(v)),
  (a, at) =>
    typeof a === "string" ? (TAG.test(a) ? uncheckedVariant(a) : invalid("a tag name", a, at))
    : isUnknown(a) ? checkedValue(a.value, at)
    : invalid("a tag name or an Unknown", a, at),
  { kind: "variant", open: true, cases: new Map() },
  { kind: "anyTag" },
)

// ── Any and Secret ───────────────────────────────────────────

/**
 * `Any` (spec §15): any value, kept exactly as parsed, as the generic haus
 * `Value` tree. For a payload this schema passes on without knowing its
 * shape. Encoding writes it back unchanged, after checking that it is a haus
 * value within the limits. Treat its content as untrusted data.
 */
const any_: Schema<Value> = make("Any", (v) => v, (a, at) => checkedValue(a, at), { kind: "any" }, { kind: "any" })

export { any_ as Any }

/**
 * `f`, for the secret at `at` of type `expected`. A secret's own errors give
 * its place and its type, never the value or any part of it (spec §15):
 * errors from inside (including paths, which may hold map keys from the
 * data) are replaced by one at the secret's place.
 */
const concealed = <R>(expected: string, at: At, f: () => R): R => {
  try {
    return f()
  } catch (e) {
    if (isValueDecodeError(e) || e instanceof HausEncodeError) at.reject("invalid-secret", `expected ${expected} (a Secret: the value is not shown)`, { expected })
    throw e
  }
}

/**
 * `Secret a` (spec §15): the same data as `a`, decoded into a `Secret` that
 * shows `<redacted>` when printed, logged or converted to JSON; `expose()`
 * gives the value out. Errors never contain the value. Encode a
 * `h.Secret.make(value)` (or `new Secret(value)`).
 *
 *   const Config = h.Record({ apiKey: h.Secret(h.String) })
 *   const config = h.parse(Config, text)
 *   String(config.apiKey)    // "<redacted>"
 *   config.apiKey.expose()   // "sk-…"
 */
export const Secret = Object.assign(
  <A>(inner: Schema<A>): Schema<SecretValue<A>> =>
    make(
      cutType(`Secret ${inner.expected}`),
      (v, at) => new SecretValue(concealed(inner.expected, at, () => inner.decode(v, at))),
      (s, at) =>
        // Not even a short description of what was given instead: it may be the secret itself.
        !(s instanceof SecretValue) ? at.reject("cannot-encode", `expected a Secret (Secret.make(…)), got ${s === null ? "null" : Array.isArray(s) ? "an array" : typeof s}`)
        // Refused unless the program chose to write it (spec §15, "Encoding a secret").
        : !at.context.revealSecrets ? at.reject("cannot-encode", `a Secret ${inner.expected} is not written without revealSecrets (the value is not shown)`, { expected: `revealSecrets: true` })
        : concealed(inner.expected, at, () => inner.encode(s.expose(), at)),
      { kind: "secret", item: jsonType(inner), expected: inner.expected },
      { kind: "secret", inner },
    ),
  {
    /** A secret holding `value`, to encode. */
    make: SecretValue.make,
    /** Whether `u` is a Secret. */
    is: SecretValue.is,
  },
)

/** A decoded `Secret a`: `expose()` gives the value; printing it shows `<redacted>`. */
export type Secret<A> = SecretValue<A>

// ── recursion ────────────────────────────────────────────────

export interface RecursiveOptions {
  /**
   * How deeply this type may be nested in itself. By default only the call's
   * nesting depth limit (`Limits.maxDepth`, 256) applies, so every binding
   * accepts the same values (spec §9.9); set a smaller limit here for a type
   * whose values should stay shallower.
   */
  readonly maxDepth?: number
}

/**
 * A `Recursive` whose schema is a record (`h.Recursive<Node>("Node", (self) =>
 * h.Record({ … }))`): as the payload of a variant case, it is a record case,
 * `{ _tag, ...fields }`, as a named record is in a schema file (spec §15).
 * Annotate such a schema as `h.RecursiveRecord<A>` rather than `h.Schema<A>`
 * so that the case's type says so too.
 */
export interface RecursiveRecord<A> extends Schema<A> {
  /** Type-level only: the schema of this Recursive is a record. */
  readonly [recordBody]: A
}
declare const recordBody: unique symbol

/** For each Recursive: its schema as a record case, if it is a record (through other Recursives). */
// eslint-disable-next-line @typescript-eslint/no-explicit-any
const recordBodies = new WeakMap<object, () => RecordSchema<any> | undefined>()

/**
 * A type that contains itself, such as a tree or a comment thread. Schemas
 * can't refer to themselves otherwise, so recursion is always visible.
 *
 *   interface Tree { readonly name: string; readonly children: readonly Tree[] }
 *   const Tree: h.Schema<Tree> = h.Recursive<Tree>("Tree", (self) =>
 *     h.Record({ name: h.String, children: h.Array(self) }))
 *
 * Every cycle must pass through a record field, array element or variant
 * payload ("guarded"), so each level consumes one level of the input. A
 * schema that refers to itself directly, or decodes or encodes the same value
 * with itself again, fails instead of looping.
 *
 * A Recursive whose schema is a record (`h.RecursiveRecord`) is a record
 * case as the one payload of a variant case, as a named record is in a
 * schema file (spec §15).
 */
export function Recursive<A>(name: string, build: (self: Schema<A>) => RecordSchema<A> | RecursiveRecord<A>, options?: RecursiveOptions): RecursiveRecord<A>
export function Recursive<A>(name: string, build: (self: Schema<A>) => Schema<A>, options?: RecursiveOptions): Schema<A>
export function Recursive<A>(name: string, build: (self: Schema<A>) => Schema<A>, options: RecursiveOptions = {}): Schema<A> {
  // Each level consumes a level of the value, so the call's depth limit bounds it too.
  const maxDepth = options.maxDepth ?? Infinity
  let body: Schema<A> | undefined
  let building = false
  // Built on first use, so it may refer to schemas defined after it (mutual recursion).
  const force = (): Schema<A> => {
    if (body) return body
    if (building) throw new Error(`h.Recursive("${name}"): used while it is being built`)
    building = true
    const built = build(self)
    if (built === self) throw new Error(`h.Recursive("${name}"): the schema is only itself (unguarded recursion)`)
    return (body = built)
  }
  const run = <R>(value: unknown, at: At, f: (body: Schema<A>) => R): R => {
    at.step()
    const b = force()
    const state = at.recursion(self)
    if (state.current === value) {
      // Entering again with the very value we're inside: an object that
      // contains itself, or a schema that consumed nothing in between.
      if (at.isEncoding(value)) at.reject("cyclic-value", "cyclic value: an object contains itself")
      at.reject("unguarded-recursion", `unguarded recursion in ${name}: it applies itself to the same value again`)
    }
    if (state.depth >= maxDepth) at.reject("nesting-too-deep", `${name} nested deeper than ${maxDepth} levels`)
    const saved = state.current
    state.depth++
    state.current = value
    try {
      return f(b)
    } finally {
      state.depth--
      state.current = saved
    }
  }
  let target: JsonType | undefined
  const self: Schema<A> = {
    "~standard": standard(() => self),
    expected: name,
    // The same object every time, so that a recursive type's JSON form is a finite graph.
    json: { kind: "lazy", get: () => (target ??= jsonType(force())) },
    decode: (v, at) => run(v, at, (b) => b.decode(v, at)),
    encode: (a, at) => run(a, at, (b) => b.encode(a, at)),
  }
  /** The record this Recursive's body is, as a record case (a RecordSchema, or another Recursive that is one). */
  const recordOf = (body: Schema<A>) => (isRecordSchema(body) ? (body as RecordSchema<A>) : recordBodies.get(body)?.())
  // For the compiled codecs, which build the body before the first use: a
  // failed build is tried again on that use, so it fails as it would have.
  const tryForce = (): Schema<A> => {
    try {
      return force()
    } catch (e) {
      building = false
      throw e
    }
  }
  const shape: Shape = { kind: "recursive", self, body: tryForce, maxDepth }
  shaped(self, shape)
  // As a record case: the record's own decodeRecord and encodeRecord, entered through this
  // Recursive (its depth and cycle checks). Decided once, when first asked, after it is built.
  let asRecord: RecordSchema<A> | null | undefined
  let resolving = false
  recordBodies.set(self, () => {
    if (asRecord !== undefined) return asRecord ?? undefined
    // Recursives that are only each other (unguarded, so never decoded): not a record.
    if (resolving) return undefined
    resolving = true
    try {
      const record = recordOf(force())
      asRecord = record === undefined ? null : shaped<RecordSchema<A>>({
        ...self,
        kind: "record",
        expected: record.expected,
        keys: record.keys,
        json: record.json,
        decodeRecord: (v, at) => run(v, at, () => record.decodeRecord(v, at)),
        encodeRecord: (a, at) => run(a, at, () => record.encodeRecord(a, at)),
      }, shape)
    } finally {
      resolving = false
    }
    return asRecord ?? undefined
  })
  return self
}

// ── entry points ─────────────────────────────────────────────

export const decode = <A>(schema: Schema<A>, value: Value, limits: Limits = {}): A => decodeFrom(schema, value, decodeAt(value, limits))

/**
 * Options of the typed entry points (`parse`, `stringify`, `formatAll`,
 * `encodeStream`, `decodeStream`): the limits.
 *
 * Each schema's codecs are compiled once, on first use: decoding then reads
 * straight from the text into the values, and compact or minimised writing
 * writes straight from them, with closures (no `eval`); for a schema marked
 * by `optimize`, with generated code. The values, texts and errors are those
 * of the generic path (parse to a `Value`, then decode; encode to a `Value`,
 * then format), which also runs again to report any error.
 */
export type Options = Limits

/**
 * Mark a schema as read or written very often, so that `parse`,
 * `stringify`, `formatAll`, `encodeStream` and `decodeStream` use generated
 * code for it: a function per record, array, variant…, with a fixed object
 * shape per record and keys as constant text. For one type, or a few, used
 * over and over that is about 5-25% faster than the default (closures
 * shared by all schemas). Don't mark many types that are each used a few
 * times: every type gets functions of its own (444 GitHub API types: 6,600
 * functions, 6 MB of source), made at first use, and each must be used
 * often before the engine optimizes it, while the shared closures are
 * optimized after a few values of any type. A full garbage collection can
 * also drop the optimized code of a type whose values are all gone, and a
 * type used rarely takes long to get it back. On GitHub's 444 types,
 * marking all of them reads about 0.8× as fast as the closures.
 *
 * Returns the same schema, now marked (every later use of it, anywhere, is
 * optimized); marking it again changes nothing. The code is the one
 * @haus-fmt/import built ahead (its `optimize` option, which marks the types
 * it lists itself; `h.optimize` adds a type they reach), else it is made at
 * first use with `new Function`, which needs `eval` (not under a content
 * security policy without 'unsafe-eval'); where neither is there, the
 * schema keeps the closures. Values, texts and errors are the same on every
 * path.
 *
 *   const Issue = h.optimize(schemas.Issue)
 *   for (const text of texts) h.parse(Issue, text)
 */
export const optimize = <S extends AnySchema>(schema: S): S => {
  markOptimized(schema)
  return schema
}

/**
 * Parse a text holding exactly one value and decode it. With the schema's
 * compiled reader when it has one (see `Options`).
 */
export const parse = <A>(schema: Schema<A>, text: string, options: Options = {}): A => {
  checkText(text, { maxTextLength: options.maxTextLength ?? DEFAULT_LIMITS.maxTextLength })
  const read = readerFor(schema, codecOf(options))
  const decoded = read === undefined ? undefined : decodeCompiled(read, text, options)
  // Undefined: not compiled, or anything at all is wrong; the generic path reports it.
  if (decoded !== undefined) return decoded.value as A
  return parseGeneric(schema, text, options)
}

/** `parse` on the generic path: the `Value` tree first, then the schema's `decode`. */
const parseGeneric = <A>(schema: Schema<A>, text: string, limits: Limits): A => {
  const parser = new Parser(text, START, withDefaults(limits))
  const values = parser.parseSequence()
  if (values.length !== 1) throw new HausDecodeError(`expected exactly one value, found ${values.length}`, [], "not-one-value", { expected: "one value", found: `${values.length} values` }, placeInText(text, [], "not-one-value"))
  // Hot: the parser counted the values as it read them (a tree, within the same depth limit), so they needn't be counted again.
  return placed(() => decodeFrom(schema, values[0]!, At.root(decodeContext(limits, parser.valueCount, text.length))), (path, code) => placeInText(text, path, code, limits))
}

/**
 * Parse and decode a stream; each element's errors carry its index in the
 * path. Limits apply per element. Each item is read by the schema's compiled
 * reader (see `Options`) when it can be; one it can't is parsed (all
 * the items of a chunk are, before any is decoded) and decoded on the
 * generic path when it is its turn, so errors come as they always did.
 */
export async function* decodeStream<A>(schema: Schema<A>, source: ChunkSource, options: Options = {}): AsyncGenerator<A, void, undefined> {
  /** An item, or its value and where it is, to decode in its turn. */
  type Item = { readonly decoded: true; readonly value: A } | { readonly decoded: false; readonly value: Value; readonly text: string; readonly origin: Origin }
  const read = readerFor(schema, codecOf(options))
  const items: ItemReader<Item> = {
    text: (text, origin, limits) => {
      const done = read === undefined ? undefined : decodeItem(read, text, origin, options)
      return done !== undefined ? { decoded: true, value: done.value as A } : { decoded: false, value: new Parser(text, origin, limits).parseSingle(), text, origin }
    },
    value: (value, text, origin) => ({ decoded: false, value, text, origin }),
  }
  let i = 0
  for await (const item of readStream(source, { limits: options }, items)) {
    yield item.decoded ? item.value
      : placed(() => decodeFrom(schema, item.value, decodeAt(item.value, options, i)), (path, code) => placeInText(item.text, path.slice(1), code, options, item.origin))
    i++
  }
}

/** Encode a typed value into a haus `Value`. */
export const encode = <A>(schema: Schema<A>, value: A, limits: Limits = {}): Value => encodeFrom(schema, value, encodeAt(limits))

/**
 * `value` as one line of compact or minimised text by the schema's compiled
 * writer, or undefined: another layout, not compiled, or anything wrong (the
 * generic path then reports it). A `source` to keep spellings from is the
 * formatter's.
 */
const lineCompiled = (schema: AnySchema, value: unknown, options: FormatOptions & Options, style: FormatOptions["style"]): string | undefined => {
  if (options.source !== undefined || (style !== "compact" && style !== "minimised")) return undefined
  const write = writerFor(schema, codecOf(options))
  return write === undefined ? undefined : encodeCompiled(write, value, options, style)
}

/** Encode and write as haus text in the standard format (no trailing newline). */
export const stringify = <A>(schema: Schema<A>, value: A, options: FormatOptions & Options = {}): string =>
  lineCompiled(schema, value, options, options.style) ?? stringifyValue(encode(schema, value, options), options)

/**
 * Encode several values as a file, as `format` writes it: a single value
 * without a comma (with `stream`, with one), more than one each followed by
 * a comma.
 */
export const formatAll = <A>(schema: Schema<A>, values: Iterable<A>, options: FormatOptions & Options = {}): string => {
  checkLimits(options)
  const all = [...values]
  const lines = all.map((v) => lineCompiled(schema, v, options, options.style))
  if (lines.every((l) => l !== undefined)) return lines.length === 1 && options.stream !== true ? `${lines[0]}\n` : lines.map((l) => `${l},\n`).join("")
  return format(all.map((v, i) => encodeFrom(schema, v, encodeAt(options, i))), options)
}

/**
 * Encode values one at a time as stream chunks, each ending in ",\n", e.g.
 * to write them to a response or a log file as they are produced.
 */
export async function* encodeStream<A>(
  schema: Schema<A>,
  values: AsyncIterable<A> | Iterable<A>,
  options: FormatOptions & Options = {},
): AsyncGenerator<string, void, undefined> {
  let i = 0
  // Streams default to compact: one item per line.
  const layout: FormatOptions & Options = { style: "compact", ...options }
  for await (const v of values) {
    // Value i's errors are at `$[i]`, the writer's too.
    yield (lineCompiled(schema, v, layout, layout.style) ?? stringifyAt(encodeFrom(schema, v, encodeAt(options, i)), layout, [i])) + ",\n"
    i++
  }
}

// ── JSON (spec §16.3) ────────────────────────────────────────

/**
 * The schema-based JSON of a value (spec §16.3), as a JSON value: what a JSON
 * consumer expects, with the schema saying what JSON can't (that a string is
 * a date or a decimal). `Int`, `Int64` and `UInt64` are strings, `Bytes`
 * base64, a `Maybe` `null` or its value (tagged when its value can be
 * `null`), closed enums strings, other variants `{ "_tag": …, … }`.
 */
export const toJsonValue = <A>(schema: Schema<A>, value: A, limits: Limits = {}): Json =>
  toSchemaBasedJson(jsonType(schema), encode(schema, value, limits), limits)

/**
 * The schema-based JSON text of a value (spec §16.3), compact.
 *
 *   h.toJson(User, { id: 1, name: "Ada", note: h.Maybe.none })   // '{"id":1,"name":"Ada","note":null}'
 */
export const toJson = <A>(schema: Schema<A>, value: A, limits: Limits = {}): string => stringifyJson(toJsonValue(schema, value, limits))

/**
 * Decode a value read from JSON by `read`; an error the schema finds (a
 * range, a std/time text, a codec) is reported at its place in the JSON
 * (spec §16.3 "Places"), as the reader's own errors are. `skip`: steps of
 * the error's path before the value's own (a JSON Lines line's index).
 */
const decodeRead = <A>(decodeIt: () => A, read: (places: JsonPlaces) => Value, skip = 0): A => {
  try {
    return decodeIt()
  } catch (e) {
    throw isValueDecodeError(e) ? atJsonPlace(e, read, skip) : e
  }
}

/** Read the schema-based JSON of a value (spec §16.3) from a JSON value. Throws HausDecodeError, at its place in the JSON. */
export const fromJsonValue = <A>(schema: Schema<A>, json: Json, limits: Limits = {}): A => {
  const type = jsonType(schema)
  const read = (places?: JsonPlaces) => fromSchemaBasedJson(type, json, limits, Place.root(), places)
  const value = read()
  return decodeRead(() => decode(schema, value, limits), read)
}

/**
 * Read schema-based JSON text (spec §16.3) with a schema: the forms `h.toJson`
 * writes, with the rules of decoding haus (an open record ignores members
 * it doesn't list, an integer type takes only whole numbers, a float type
 * rounds…). Throws HausSyntaxError for text that isn't I-JSON, and
 * HausDecodeError for JSON that doesn't fit the schema.
 */
export const fromJson = <A>(schema: Schema<A>, text: string, limits: Limits = {}): A =>
  placed(() => fromJsonValue(schema, parseJson(text, jsonTextLimits(withDefaults(limits))), limits), (path, code) => placeInJson(text, path, code, limits))

/**
 * Read a JSON Lines stream (one schema-based JSON text per line, spec §16) and
 * decode each value as soon as its line is complete. Errors name the line's
 * index. Limits apply per value.
 */
export async function* decodeJsonLines<A>(
  schema: Schema<A>,
  source: ChunkSource,
  options: Limits & Omit<JsonLinesOptions, "limits"> = {},
): AsyncGenerator<A, void, undefined> {
  const type = jsonType(schema)
  const limits = withDefaults(options)
  yield* readLines(source, { ...options, limits: options }, (text, origin, i) => {
    const json = readJson(text, jsonTextLimits(limits), origin)
    const read = (places?: JsonPlaces) => fromSchemaBasedJson(type, json, options, Place.root(i), places)
    return placed(() => {
      const value = read()
      return decodeRead(() => decodeFrom(schema, value, decodeAt(value, options, i)), read, 1)
    }, (path, code) => placeInJson(text, path.slice(1), code, options, origin))
  })
}

/** Encode values as JSON Lines of their schema-based JSON (spec §16): one line per value, each ending in a line feed. */
export async function* encodeJsonLines<A>(
  schema: Schema<A>,
  values: AsyncIterable<A> | Iterable<A>,
  limits: Limits = {},
): AsyncGenerator<string, void, undefined> {
  const type = jsonType(schema)
  let i = 0
  for await (const v of values) {
    const place = Place.root(i)
    yield stringifyJson(toSchemaBasedJson(type, encodeFrom(schema, v, encodeAt(limits, i++)), limits, place)) + "\n"
  }
}
