/**
 * haus `Value` → the encoded JS shape an Effect schema expects.
 *
 * A schema is compiled once into a tree of small converter functions
 * (pattern matching on the schema AST happens here, at compile time). Per
 * value only those closures run, which keeps stream decoding fast. Effect's
 * own decoder then validates the result. Where the haus value decides the
 * error code (spec §17: a tag of a closed variant, a payload, a whole number,
 * a float too large) a converter fails with a ConversionError and its code;
 * elsewhere it falls back to a schema-less conversion and lets Effect report
 * the error with its path (errors.ts gives Effect's issues their codes).
 */
import {
  canonical, checkStdTime, DEFAULT_LIMITS, equals, floatValue as coreFloatValue, longerWritten, MAX_DEPTH, numberLimitIssue, payloadHint, quoteKey, quoteNames, quoteText, reaching, specialFloat, toFloat, uncheckedArr, uncheckedBytes, uncheckedNum,
  uncheckedRec, uncheckedStr, uncheckedVariant, unpairedSurrogate, type CasePayload, type ErrorCode, type FloatType, type HVariant, type StdTimeType, type Value,
} from "@haus-fmt/haus/internal"
import { h } from "@haus-fmt/haus/internal"
import { Array as Arr, BigDecimal, DateTime, Duration, Match, Option, Predicate, Redacted, SchemaAST } from "effect"

export type Converter = (value: Value) => unknown

type AST = SchemaAST.AST

/** Tag of the payload-less variant produced for unknown tags in an OpenUnion. */
export const UNKNOWN_TAG = "@unknown"

/** Annotation set by `Haus.Positional`: positional args may fill the struct's fields in order. */
export const POSITIONAL = "hausPositional"

/** Annotation set by `Haus.Date` & co.: a string written as a prelude tag, `Date("…")`. */
export const PRELUDE_TAG = "hausPreludeTag"

/** Annotation on `std/uuid#Uuid`'s tagged struct: bare string in schema-based JSON (spec §16.3). */
export const UUID = "hausUuid"

/** Annotation on a string schema: the value is a bare tag, `EUR` ↔ "EUR". */
export const BARE_TAG = "hausBareTag"

/** Annotation on a tagged struct `{ _tag, values }`: the variant's positional arguments are `values`. */
export const VALUES = "hausValues"

/**
 * Annotation on a tagged struct `{ _tag, value }`: the variant's record payload
 * is `value`, a struct of its own. A schema file's case whose record payload
 * lists a field named `_tag` (`< Odd { _tag: Int32 } >`): its fields can't go
 * beside the tag.
 */
export const NESTED = "hausNested"

/**
 * Annotation on a tagged struct without fields: the case takes a record all the
 * same, `Tag {}`. A schema file's `< Tag {} >`; without it, such a struct is the tag alone.
 */
export const EMPTY_RECORD = "hausEmptyRecord"

/** Annotation on a struct: a closed record `{| … |}`, other fields are an error. */
export const CLOSED = "hausClosed"

/** Annotation on a string schema: only a haus string, never a number or `Tag("…")` (a schema file's `String`). */
export const STRICT = "hausStrict"

/** Annotation on a string schema (`Haus.Decimal`): a haus number, as its exact normalized literal (`"19.90"`, `"1.5e3"`, `"-0"`). */
export const DECIMAL = "hausDecimal"

/** Annotation on an `Any` schema (`Haus.Any`): the value is the parsed haus `Value`, unchanged. */
export const VALUE = "hausValue"

/**
 * Annotation on a `Schema.Redacted` (a schema file's `Secret a`): the haus
 * type inside, for error messages that name it without the value.
 */
export const SECRET = "hausSecret"

/**
 * Annotation on a number schema: which haus number type it is. "Int" takes
 * whole numbers only (Int8 … UInt32), "Float32" rounds to binary32; without
 * it, a number schema is a Float64.
 */
export const NUMBER = "hausNumber"

export type NumberType = "Int" | FloatType

/**
 * Annotation on a named type's schema: its rule (spec/rules.md), a
 * `RuleCheck`. It runs on the haus value at the type's place, after the
 * value inside is converted (so errors inside come first) and before Effect
 * decodes it, so before any codec; and on the value encoded.
 */
export const RULE = "hausRule"

/**
 * A type's rule as `@haus-fmt/haus` runs it: a check of the haus value at the
 * type's place, which it decodes as `@haus-fmt/haus` does without codecs and
 * hands to the rule. Gives why the rule rejects it, or undefined (also for a
 * value not of the type's schema, which Effect reports).
 */
export interface RuleCheck {
  /** The id of the type whose rule it is. */
  readonly type: string
  /** The checks of a value and its parts share a `session`, in which each part is decoded once. */
  readonly check: (value: Value, session?: h.RuleSession) => string | undefined
}

/** Which type's rule rejected a value: the type's id. */
export interface RuleOf {
  readonly type: string
}

/**
 * Thrown during conversion; `decodeValue` turns it into a HausSchemaError
 * (a HausRuleRejected for a rule's rejection, which has `rule`, the type).
 * `code` is its error code (spec §17), `path` is where, as in Effect's issues
 * (decoding, a number on a variant is its argument; encoding, the keys of the
 * host object given to the encoder: an Option's content `value`, a payload's
 * arguments `values`, a positional argument's field).
 */
export class ConversionError {
  /** `hint`: a concrete fix (`wrong-payload`: what the tag's case takes); without one, the catalogue's. */
  constructor(
    readonly message: string, readonly code: ErrorCode, readonly path: ReadonlyArray<string | number> = [], readonly hint?: string, readonly rule?: RuleOf,
    /** For a value of another type: the type expected, without anything of the value. */
    readonly expected?: string,
  ) {}

  /** The same error, one step further out: at `key`. A value over the text limit is one as a whole, wherever that was found (spec §7.2). */
  within(key: string | number): ConversionError {
    return this.code === "text-too-long" ? this : new ConversionError(this.message, this.code, [key, ...this.path], this.hint, this.rule, this.expected)
  }

  /** The error of a value where the type holds a secret (spec §15): it may be that secret, so only its kind is named. */
  concealed(v: Value): ConversionError {
    return this.path.length > 0 || this.expected === undefined ? this
      : new ConversionError(`expected ${this.expected}, got ${h.kindOf(v)} ${NOT_SHOWN}`, this.code, [], undefined, undefined, this.expected)
  }
}

/** What an error says instead of the value where the type holds a secret. */
export const NOT_SHOWN = "(the type holds a Secret: the value is not shown)"

/** Convert the value at `key`: an error inside names its place. */
const at = <A>(key: string | number, f: () => A): A => {
  try {
    return f()
  } catch (e) {
    throw within(e, key)
  }
}

/**
 * `e`, thrown while converting the value at `key`: a conversion error one
 * step further out. For `catch` blocks of loops, which then need no closure
 * per value: the place is built only for an error, as it unwinds.
 */
const within = (e: unknown, key: string | number): unknown => (e instanceof ConversionError ? e.within(key) : e)

/** A short description of a value, for errors. */
const describe = (v: Value): string => {
  switch (v.kind) {
    case "string":
      return `a string "${quoteText(v.value)}"`
    case "number":
      return `the number ${quoteText(v.text)}`
    case "bytes":
      return "a byte string"
    case "array":
      return "an array"
    case "record":
      return "a record"
    case "variant":
      return v.args.length === 0 ? `the tag ${quoteText(v.tag)}` : `${quoteText(v.tag)} with ${v.args.length === 1 && v.args[0]!.kind === "record" ? "a record" : `${v.args.length} argument(s)`}`
  }
}

/**
 * A value the schema doesn't take (spec §15: no conversion between kinds).
 * An error here, rather than a schema-less conversion that a lenient Effect
 * schema might accept (a struct takes any object, a string literal any equal string).
 */
const mismatch = (expected: string, v: Value, code: ErrorCode = "type-mismatch", hint?: string): never => {
  throw new ConversionError(`expected ${expected}, got ${describe(v)}`, code, [], hint, undefined, expected)
}

/** A listed tag with another payload than its case takes (spec §15): the hint names the case. */
const wrongPayload = (expected: string, v: HVariant, takes: CasePayload): never => mismatch(expected, v, "wrong-payload", payloadHint(v.tag, takes))

/**
 * The code for a value that isn't one of these tags as a closed variant takes
 * them (spec §17, as the core decides): an unknown tag is `unknown-tag`, a
 * listed tag with another payload `wrong-payload`, anything else `type-mismatch`.
 */
const caseCode = (v: Value, tags: ReadonlyArray<string>): ErrorCode =>
  v.kind !== "variant" ? "type-mismatch" : tags.includes(v.tag) ? "wrong-payload" : "unknown-tag"

/** A value that is none of these tags of a closed variant (`Bool`, `Maybe`, an enum); `takes` is what a tag's case takes (default: no payload). */
const notCase = (expected: string, v: Value, tags: ReadonlyArray<string>, takes: (tag: string) => CasePayload = () => ({ kind: "none" })): never =>
  v.kind === "variant" && tags.includes(v.tag) ? wrongPayload(expected, v, takes(v.tag)) : mismatch(expected, v, caseCode(v, tags))

/** For an integer type: a number with a fraction or an exponent is `not-an-integer`, anything else a mismatch. */
const notInteger = (v: Value): never => mismatch("a whole number", v, v.kind === "number" ? "not-an-integer" : "type-mismatch")

const INTEGER = /^-?\d+$/

const BOOL_TAGS = ["True", "False"]
const MAYBE_TAGS = ["None", "Some"]

// ── value helpers ────────────────────────────────────────────

const variant = (v: Value, tag?: string, arity?: number): Option.Option<HVariant> =>
  v.kind === "variant" && (tag === undefined || v.tag === tag) && (arity === undefined || v.args.length === arity)
    ? Option.some(v)
    : Option.none()

/** A prelude scalar like `Instant("…")`: the tag with one string argument. */
const scalarString = (v: Value, tag?: string): Option.Option<string> =>
  variant(v, tag, 1).pipe(
    Option.flatMap(({ args: [arg] }) => (arg?.kind === "string" ? Option.some(arg.value) : Option.none())),
  )

// ── limits ───────────────────────────────────────────────────

/**
 * Limits for one conversion. Converters are plain closures shared by all
 * calls, so the entry points set these around each (synchronous) conversion.
 */
interface Guard {
  steps: number
  maxSteps: number
  /** The steps allowed besides `maxSteps`, for the characters of the value. */
  moreSteps: () => number
  /** The error of a conversion beyond `maxSteps`. */
  readonly overBudget: () => ConversionError
  depth: number
  /** Most nested converter calls (see `maxNesting`). */
  readonly maxNesting: number
  /** The call's limits, for numbers and raw values when encoding (spec §9.8); the text limit is the whole value's (`encoding`). */
  readonly limits: h.Limits
  /** Those for numbers, the defaults where the call gives none. */
  readonly maxNumberLength: number
  readonly maxExponent: number
  /** What the rules checked in this call decoded: each part once, however many rules are around it. */
  readonly rules: { session?: h.RuleSession }
  /** Encoding: write every secret in full (spec §15, "Encoding a secret"); off, a secret is `cannot-encode`. */
  readonly revealSecrets: boolean
  /** Encoding: check the rules (`cannot-encode`); off only when the value is decoded right after, which checks them. */
  readonly checkRules: boolean
}

/** Nested converter calls per level of a value: schema wrappers plus the value's own level. */
const NESTING_PER_LEVEL = 8
/**
 * Nested converter calls for values within `maxDepth` levels: at least 2048,
 * comfortably above the parser's default 256 levels. A guard against cycles
 * and runaway schemas: the depth itself is checked on the value (`checkDepth`).
 */
const maxNesting = (maxDepth: number): number => Math.max(2048, NESTING_PER_LEVEL * maxDepth)
/** Steps for each value that is converted (core §15, "The cost of decoding"): 1 for itself, 4 for the secrets around it, 96 for a rule. */
const STEPS_PER_VALUE = 101

/** The nesting limit of a call (spec §7): `maxDepth`, 256 by default. */
const depthOf = (limits: h.Limits): number => limits.maxDepth ?? MAX_DEPTH
/** The text limit of a call (spec §7.2): `maxTextLength`, 16 Mi by default. */
const textLimitOf = (limits: h.Limits): number => limits.maxTextLength ?? DEFAULT_LIMITS.maxTextLength

/**
 * The most values a value to encode may hold, counting a shared object each
 * time it is reached, as Effect's encoder visits it. Each is a character at
 * least when it is written, so more are over the text limit; where that is
 * lowered, the length of the value written decides.
 */
const encodeStepsOf = (limits: h.Limits): number => Math.max(DEFAULT_LIMITS.maxTextLength, textLimitOf(limits))

const conversionBudget = (): ConversionError => new ConversionError(`conversion budget of ${guard.maxSteps} steps exceeded`, "step-budget")
const NO_BUDGET: Guard = {
  steps: 0, maxSteps: Infinity, moreSteps: () => 0, overBudget: conversionBudget, depth: 0, maxNesting: maxNesting(MAX_DEPTH), limits: {}, maxNumberLength: DEFAULT_LIMITS.maxNumberLength, maxExponent: DEFAULT_LIMITS.maxExponent, rules: {}, revealSecrets: false, checkRules: true,
}
let guard: Guard = NO_BUDGET

/**
 * The engine's stack overflow: V8's and JavaScriptCore's RangeError "Maximum
 * call stack size exceeded", SpiderMonkey's InternalError "too much recursion"
 * (haus's own RangeErrors have a code).
 */
export const isStackOverflow = (e: unknown): boolean =>
  e instanceof Error && (e as { code?: unknown }).code === undefined && (e instanceof RangeError || e.name === "InternalError") && /call stack|recursion/i.test(e.message)

/**
 * Run `f` with a fresh budget of `maxSteps`, within `limits`. The engine's
 * stack overflow (on a small stack: JavaScript can't choose its own) is
 * `nesting-too-deep` (spec §7), not a RangeError.
 */
const guarded = <R>(limits: h.Limits, maxSteps: number, f: () => R, revealSecrets = false, checkRules = true, overBudget = conversionBudget): R => {
  const saved = guard
  guard = {
    steps: 0, maxSteps, moreSteps: () => 0, overBudget, depth: 0, maxNesting: maxNesting(depthOf(limits)), limits: { ...limits, maxTextLength: Infinity },
    maxNumberLength: limits.maxNumberLength ?? DEFAULT_LIMITS.maxNumberLength, maxExponent: limits.maxExponent ?? DEFAULT_LIMITS.maxExponent, rules: {}, revealSecrets, checkRules,
  }
  try {
    return f()
  } catch (e) {
    if (isStackOverflow(e)) throw new ConversionError("value nested too deep for the stack it runs on", "nesting-too-deep")
    throw e
  } finally {
    guard = saved
  }
}

const enter = () => {
  if (++guard.steps > guard.maxSteps) overSteps()
  if (guard.depth >= guard.maxNesting) throw new ConversionError(`value nested deeper than ${guard.maxNesting} levels (or cyclic)`, "nesting-too-deep")
  guard.depth++
}

const leave = () => {
  guard.depth--
}

/** `n` steps more, of the converter called. */
const spend = (n: number) => {
  if ((guard.steps += n) > guard.maxSteps) overSteps()
}

/** Over the steps for the values: those for the characters are added first, which are counted only here. */
const overSteps = () => {
  guard.maxSteps += guard.moreSteps()
  guard.moreSteps = () => 0
  if (guard.steps > guard.maxSteps) throw guard.overBudget()
}

/** Whether the parser counts `v` as a level of nesting: records, arrays and `Tag(…)`. */
const isNested = (v: Value): boolean => v.kind === "array" || v.kind === "record" || (v.kind === "variant" && v.args.length > 0)

/** A value's depth, recorded when it was built, against the limit of the call. */
const checkDepth = (value: Value, limits: h.Limits): void => {
  const maxDepth = depthOf(limits)
  if (value.depth > maxDepth) throw new ConversionError(`value nested deeper than ${maxDepth} levels`, "nesting-too-deep")
}

/**
 * Decode `value` with `convert`, within `limits`: a budget proportional to its
 * size, which counts a shared part each time it is reached, as decoding does.
 */
export const decoding = <R>(value: Value, limits: h.Limits, convert: (value: Value) => R): R => {
  checkDepth(value, limits)
  return guarded(limits, h.decodeSteps(value.size, 0), () => {
    guard.moreSteps = () => h.decodeSteps(0, value.textLength) - h.decodeSteps(0, 0)
    return convert(value)
  })
}

/** A value longer than the text limit, written out (spec §7.2): at the value given, wherever that was found. */
const tooLong = (limits: h.Limits): ConversionError =>
  new ConversionError(`the value is longer than ${textLimitOf(limits)} characters written out`, "text-too-long")

/**
 * Encode with `encode`, within `limits`: a value nested at most `maxDepth`
 * levels, as the parser reads it, and at most `maxTextLength` characters long
 * written out. A secret is written only with `revealSecrets` (spec §15).
 * Without `checkRules`, the rules are left to the decoding that follows.
 */
export const encoding = (limits: h.Limits, encode: () => Value, revealSecrets = false, checkRules = true): Value => {
  const value = guarded(limits, STEPS_PER_VALUE * encodeStepsOf(limits), encode, revealSecrets, checkRules, () => tooLong(limits))
  checkDepth(value, limits)
  if (longerWritten(value, textLimitOf(limits))) throw tooLong(limits)
  return value
}

// ── the value handed to Effect's encoder ─────────────────────

/**
 * Levels of objects a value to encode may nest, for a `maxDepth`: twice as
 * many plus 16, room for host objects around values (a Redacted, a
 * BigDecimal, a class around a field), and well below the ~1900 levels at
 * which Effect's encoder overflows Node's default stack. The value it
 * produces is then held to `maxDepth` itself (`encoding`).
 */
const hostLevelsOf = (maxDepth: number): number => 2 * maxDepth + 16

type Key = string | number

/**
 * Objects Effect's encoder doesn't walk into: binary data, dates, and
 * Effect's scalars, whose own properties hold caches (a BigDecimal's normal
 * form, which refers to itself) rather than values.
 */
const isOpaque = (o: object): boolean =>
  !isPlain(o) && (ArrayBuffer.isView(o) || o instanceof ArrayBuffer || o instanceof Date || o instanceof RegExp
    || BigDecimal.isBigDecimal(o) || DateTime.isDateTime(o) || Duration.isDuration(o))

/** An array or an object literal: the common case, told apart quickly. */
const isPlain = (o: object): boolean => {
  const proto = Object.getPrototypeOf(o)
  return proto === Object.prototype || proto === Array.prototype || proto === null
}

/** A Redacted, the one wrapper that adds no level (`isPlain` first: it is quicker). */
const isSecret = (o: object): o is Redacted.Redacted<unknown> => !isPlain(o) && Redacted.isRedacted(o)

/** A haus `Value` (in a `Haus.Any`, an Unknown's payload), whose levels count as the parser counts them. */
const isValueNode = (o: object): o is Value => {
  const v = o as { readonly kind?: unknown; readonly items?: unknown; readonly fields?: unknown; readonly args?: unknown }
  switch (v.kind) {
    case "array":
      return Array.isArray(v.items)
    case "record":
      return v.fields instanceof Map
    case "variant":
      return Array.isArray(v.args)
    default:
      return v.kind === "string" || v.kind === "number" || v.kind === "bytes"
  }
}

/** The levels an object adds below the one holding it: a haus value as the parser counts it, a Redacted none, other objects one. */
const levelsOf = (o: object): number => (isSecret(o) ? 0 : isValueNode(o) ? (isNested(o) ? 1 : 0) : 1)

/** Walk without the schema: everything reachable from the object (see `checkEncodable`). */
const GENERIC = Symbol("generic")

/** How an object is walked: by a structural node of the schema's type side, or without the schema. */
type Guide = SchemaAST.Objects | SchemaAST.Arrays | SchemaAST.Declaration | typeof GENERIC

/**
 * A child of an object, walked by `ast` (or without the schema). `flat`: it
 * adds no level (a variant's record payload; a class instance's fields,
 * walked on the instance itself).
 */
interface Edge {
  readonly value: unknown
  readonly key: Key | undefined
  readonly ast: AST | typeof GENERIC
  readonly flat?: boolean
}

const generic_ = (value: unknown, key: Key | undefined, flat?: boolean): Edge => ({ value, key, ast: GENERIC, ...(flat ? { flat } : {}) })

/** Own enumerable properties of `o`, but `skip`. */
const ownEdges = (o: object, skip: string): Edge[] => Object.keys(o).flatMap((k) => (k === skip ? [] : [generic_((o as Record<string, unknown>)[k], k)]))

/** Without the schema, the children of an object that isn't an array or an ordinary object: a Redacted's value, Map and Set entries, a haus value's. */
const genericEdges = (o: object): ReadonlyArray<Edge> | undefined => {
  if (isSecret(o)) {
    try {
      return [generic_(Redacted.value(o), undefined)]
    } catch {
      return [] // wiped
    }
  }
  if (o instanceof Map) return Array.from(o, ([k, x]): Edge[] => [generic_(k, undefined), generic_(x, typeof k === "string" || typeof k === "number" ? k : undefined)]).flat()
  if (o instanceof Set) return Array.from(o, (x): Edge => generic_(x, undefined))
  if (!isValueNode(o)) return undefined
  // The parser's levels: `[…]`, `{…}` and `Tag(…)` are one each, `Tag { … }` one in all.
  switch (o.kind) {
    case "array":
      return [...ownEdges(o, "items"), ...Array.from(o.items, (x, i): Edge => generic_(x, i))]
    case "record":
      return [...ownEdges(o, "fields"), ...Array.from(o.fields, ([k, x]): Edge => generic_(x, k))]
    case "variant": {
      const [first] = o.args
      const payload = o.args.length === 1 && typeof first === "object" && first !== null && isValueNode(first) && first.kind === "record"
      return [...ownEdges(o, "args"), ...Array.from(o.args, (x, i): Edge => generic_(x, i, payload))]
    }
    default:
      return ownEdges(o, "")
  }
}

/**
 * How Effect's encoder walks `value` at `ast` (its type side): the structural
 * node it applies, several for a union whose members the value's tag doesn't
 * tell apart (Effect may try each), none for a scalar. Union members are
 * those the tag allows. `Unknown`, `Any` (`Haus.Any`) and `object` are walked
 * without the schema, as the haus converter after Effect's encoder walks them.
 */
const guideOf = (ast: AST, value: object): Guide | ReadonlyArray<Guide> | undefined => {
  switch (ast._tag) {
    case "Objects":
    case "Arrays":
      return ast
    case "Suspend":
      return guideOf(ast.thunk(), value)
    case "Declaration":
      return ast.typeParameters.length > 0 ? ast : undefined
    case "Unknown":
    case "Any":
    case "ObjectKeyword":
      return GENERIC
    case "Union": {
      const tag = (value as { readonly _tag?: unknown })._tag
      const out: Guide[] = []
      for (const member of typeof tag === "string" ? membersFor(ast, tag) : ast.types) {
        const g = guideOf(member, value)
        if (isGuides(g)) out.push(...g)
        else if (g !== undefined) out.push(g)
      }
      return out.length === 0 ? undefined : out.length === 1 ? out[0] : out
    }
    default:
      return undefined
  }
}

/** The members of each union that may hold an object: those with a tag by it, and the others, with their places. */
const guidedMembers = new WeakMap<SchemaAST.Union, { readonly byTag: ReadonlyMap<string, ReadonlyArray<Member>>; readonly untagged: ReadonlyArray<Member> }>()
interface Member {
  readonly at: number
  readonly ast: AST
}

/** The members of a union that may hold an object with this tag, in their order: found without going through the others. */
const membersFor = (ast: SchemaAST.Union, tag: string): ReadonlyArray<AST> => {
  let known = guidedMembers.get(ast)
  if (known === undefined) {
    const byTag = new Map<string, Member[]>()
    const untagged: Member[] = []
    ast.types.forEach((member, i) => {
      if (member._tag === "Literal") return // no object
      const own = Option.getOrUndefined(tagOf(member))
      const list = own === undefined ? untagged : byTag.get(own) ?? []
      list.push({ at: i, ast: member })
      if (own !== undefined) byTag.set(own, list)
    })
    guidedMembers.set(ast, (known = { byTag, untagged }))
  }
  const tagged = known.byTag.get(tag) ?? []
  const found = known.untagged.length === 0 ? tagged : [...tagged, ...known.untagged].sort((a, b) => a.at - b.at)
  return found.map((m) => m.ast)
}

const isGuides = (g: Guide | ReadonlyArray<Guide> | undefined): g is ReadonlyArray<Guide> => Array.isArray(g)

/** The element type at index `i` of an array of `length` (none for an excess element, which Effect rejects without walking it). */
const elementAst = (ast: SchemaAST.Arrays, i: number, length: number): AST | undefined => {
  const { elements, rest } = ast
  if (i < elements.length) return elements[i]
  if (rest.length === 0) return undefined
  const restEnd = length - (rest.length - 1)
  return i < restEnd ? rest[0] : rest[1 + i - restEnd]
}

/** Iterate `o` if it is iterable (a Map, a Set, a Chunk, a HashMap…); nothing otherwise, which Effect rejects. */
const entriesOf = (o: object): ReadonlyArray<unknown> => (Symbol.iterator in o ? Array.from(o as Iterable<unknown>) : [])

/**
 * The children of a declaration with type parameters, as Effect's encoder
 * reaches them: a class instance's fields (on the instance itself), an
 * Option's value, a Redacted's value, the entries of a Map, Set, Chunk,
 * HashMap or HashSet. Other declarations (Exit, Cause, a user's) are walked
 * without the schema.
 */
const declarationEdges = (ast: SchemaAST.Declaration, o: object): ReadonlyArray<Edge> => {
  const [a, b] = ast.typeParameters as ReadonlyArray<AST>
  if (ast.annotations?.["~constructor"] !== undefined && ast.typeParameters.length === 1) return [{ value: o, key: undefined, ast: a!, flat: true }]
  switch (Option.getOrUndefined(declarationId(ast))) {
    case "effect/schema/Option":
      return Option.isOption(o) && Option.isSome(o) ? [{ value: o.value, key: "value", ast: a! }] : []
    case "effect/schema/Redacted":
      return isSecret(o) ? (genericEdges(o) ?? []).map((e) => ({ ...e, ast: a! })) : []
    case "effect/schema/ReadonlyMap":
    case "effect/schema/HashMap":
      return entriesOf(o).flatMap((entry): Edge[] => {
        if (!Array.isArray(entry)) return []
        const [k, x] = entry as [unknown, unknown]
        return [{ value: k, key: undefined, ast: a! }, { value: x, key: typeof k === "string" || typeof k === "number" ? k : undefined, ast: b! }]
      })
    case "effect/schema/ReadonlySet":
    case "effect/schema/HashSet":
    case "effect/schema/Chunk":
      return entriesOf(o).map((x): Edge => ({ value: x, key: undefined, ast: a! }))
    default:
      return [{ value: o, key: undefined, ast: GENERIC, flat: true }]
  }
}

/** A struct's fields by name, each with its place among them, and its tag. */
interface Fields {
  readonly places: ReadonlyMap<PropertyKey, number>
  readonly tag: string | undefined
}
const fieldsOfStruct = new WeakMap<SchemaAST.Objects, Fields>()
const structFields = (ast: SchemaAST.Objects): Fields => {
  let known = fieldsOfStruct.get(ast)
  if (known === undefined) {
    known = { places: new Map(ast.propertySignatures.map((p, i) => [typeof p.name === "number" ? String(p.name) : p.name, i])), tag: Option.getOrUndefined(tagOf(ast)) }
    fieldsOfStruct.set(ast, known)
  }
  return known
}

/** Fields that are looked up one by one, whatever the object holds. */
const FEW_FIELDS = 64

/**
 * The places of the fields that `o` has, in the schema's order; undefined where asking for each of the schema's
 * `count` fields takes no longer. So an object costs what it holds, not what its schema lists (spec §15).
 * `inherited`: also those of its classes (a getter), as Effect reads them.
 */
const heldPlaces = (o: object, places: ReadonlyMap<PropertyKey, number>, count: number, inherited: boolean): ReadonlyArray<number> | undefined => {
  if (count <= FEW_FIELDS) return undefined
  const held = new Set<number>()
  let keys = 0
  for (let from: object | null = o; from !== null && from !== Object.prototype; from = inherited ? Object.getPrototypeOf(from) as object | null : null) {
    const own = Reflect.ownKeys(from)
    if ((keys += own.length) * 2 >= count) return undefined
    for (const key of own) {
      const place = places.get(key)
      if (place !== undefined) held.add(place)
    }
  }
  return [...held].sort((a, b) => a - b)
}

/** A property of `o` with a value that a closed record (or record case, `_tag` its tag) doesn't list, or undefined. */
const unlistedField = (guide: Exclude<Guide, typeof GENERIC>, o: object): string | undefined => {
  if (guide._tag !== "Objects" || guide.annotations?.[CLOSED] !== true) return undefined
  const obj = o as Record<string, unknown>
  // Not of this case at all: Effect's encoder says so.
  const { places, tag } = structFields(guide)
  if (tag !== undefined && obj["_tag"] !== tag) return undefined
  return Object.keys(obj).find((k) => !places.has(k) && obj[k] !== undefined)
}

/** A child still to walk by another guide (a union's other members). */
interface Pending {
  readonly value: object
  readonly key: Key | undefined
  readonly flat: boolean
  readonly guide: Guide
}

/** An object being walked by a guide: where it is, how deep, its children, and what of it is counted so far. */
interface Frame {
  readonly node: object
  readonly guide: Guide
  readonly key: Key | undefined
  /** Levels from the root, this object's included. */
  readonly depth: number
  /** The children: an array's by index, an object's by key (`keys`, own keys without the schema; `props`, a struct's fields that it may have) or listed (`edges`), in that order. */
  readonly keys: ReadonlyArray<string> | undefined
  readonly props: ReadonlyArray<SchemaAST.PropertySignature> | undefined
  readonly edges: ReadonlyArray<Edge> | undefined
  readonly count: number
  next: number
  pending: Pending[] | undefined
  /** Whether it holds objects: only then can it be in a cycle, and is it remembered. */
  holdsObjects: boolean
  /** Values in it, counting a shared object each time it is reached. */
  size: number
  /** Most levels below it. */
  height: number
}

/** The guides an object is walked by (on the stack, or done): a list, nearly always of one. */
interface Open {
  readonly guide: Guide
  readonly next: Open | undefined
}
interface Done extends Open {
  readonly size: number
  readonly height: number
  readonly next: Done | undefined
}

const hasGuide = (list: Open | undefined, guide: Guide): boolean => {
  for (let at = list; at !== undefined; at = at.next) if (at.guide === guide) return true
  return false
}

const doneBy = (list: Done | undefined, guide: Guide): Done | undefined => {
  for (let at = list; at !== undefined; at = at.next) if (at.guide === guide) return at
  return undefined
}

/**
 * Check a value before Effect's encoder walks it with `ast` (the schema's
 * type side; spec §9.8). Effect's encoder has no budget: it visits an object
 * shared many times (a DAG) each time it is reached, so 30 levels of
 * `{ a: x, b: x }` cost 2^30 visits there, and it recurses into a cycle until
 * the stack overflows. This walk follows the schema as Effect's encoder does
 * (struct fields and index signatures, tuple and array elements, union
 * members by tag, recursion, the contents of classes, Options, Redacteds,
 * Maps, Sets, Chunks), visits each object once per schema node, remembering
 * how many values it holds and how deep it nests, and fails like `h.*` when
 * encoding:
 * - `text-too-long` for more values than characters fit in the text limit (at
 *   least 16 Mi), counting a shared object each time it is reached, as
 *   Effect's encoder visits them;
 * - `cyclic-value` for an object that contains itself along the schema;
 * - `nesting-too-deep` beyond `hostLevelsOf(maxDepth)` levels of objects.
 * Its work is bounded by the budget, and by the objects in the value: far
 * less for a DAG. Properties outside the schema aren't walked, so a
 * back-reference there (an entity's `parent`) is no error.
 *
 * Where the schema doesn't say how Effect reaches into a value, the walk
 * goes through everything reachable (own enumerable properties, Map and Set
 * entries, a Redacted's value, a haus value's parts): below `Unknown`, `Any`
 * and `object`, which the haus converter walks just as fully, and in
 * declarations it doesn't know (Exit, Cause, a user's `Schema.declare`). The
 * output of a transformation is made by its code while Effect encodes, so it
 * can't be checked here; the haus converter after Effect's encoder holds it
 * to the limits. Inside a Redacted, errors name the secret's place only
 * (spec §15).
 *
 * It also finds a field that a closed record of a schema file doesn't list
 * (`unknown-field`, spec §15): Effect's encoder would drop it. A property
 * that is `undefined` counts as missing. In a secret that is `invalid-secret`
 * at the secret, and left to its refusal without `revealSecrets`.
 */
export const checkEncodable = (js: unknown, ast: AST, limits: h.Limits, revealSecrets = false): void => {
  if (typeof js !== "object" || js === null || isOpaque(js)) return
  const maxSize = encodeStepsOf(limits)
  const maxDepth = depthOf(limits)
  const maxLevels = hostLevelsOf(maxDepth)
  const done = new Map<object, Done>()
  const open = new Map<object, Open>()
  const stack: Frame[] = []

  /** The place of the top object's `key`, stopping at a secret. */
  const path = (key: Key | undefined): ReadonlyArray<Key> => {
    const out: Key[] = []
    for (const frame of stack) {
      if (frame.key !== undefined) out.push(frame.key)
      if (isSecret(frame.node)) return out
    }
    if (key !== undefined) out.push(key)
    return out
  }
  const fail = (message: string, code: ErrorCode, key?: Key): never => {
    throw new ConversionError(message, code, path(key))
  }
  const tooLarge = () => {
    throw tooLong(limits)
  }
  const tooDeep = (key?: Key) => fail(`value nested deeper than ${maxLevels} levels of objects (twice maxDepth ${maxDepth}, plus 16)`, "nesting-too-deep", key)

  const push = (node: object, guide: Guide, key: Key | undefined, depth: number) => {
    if (depth > maxLevels) tooDeep(key)
    let edges: ReadonlyArray<Edge> | undefined
    let keys: ReadonlyArray<string> | undefined
    let props: ReadonlyArray<SchemaAST.PropertySignature> | undefined
    let count = 0
    if (guide === GENERIC) {
      if (Array.isArray(node)) count = node.length
      else if ((edges = genericEdges(node)) !== undefined) count = edges.length
      else count = (keys = Object.keys(node)).length
    } else if (guide._tag === "Arrays") count = Array.isArray(node) ? node.length : 0
    else if (guide._tag === "Objects") {
      const all = guide.propertySignatures
      const declared = structFields(guide).places
      props = heldPlaces(node, declared, all.length, true)?.map((i) => all[i]!) ?? all
      if (guide.indexSignatures.length > 0) {
        edges = Object.keys(node).flatMap((k) =>
          declared.has(k) ? [] : guide.indexSignatures.map((is): Edge => ({ value: (node as Record<string, unknown>)[k], key: k, ast: is.type })))
      }
      count = props.length + (edges?.length ?? 0)
    } else count = (edges = declarationEdges(guide, node)).length
    stack.push({ node, guide, key, depth, keys, props, edges, count, next: 0, pending: undefined, holdsObjects: false, size: 1, height: 0 })
  }

  // The root, below a frame of its own that counts nothing: a union may walk it more than once.
  stack.push({
    node: {}, guide: GENERIC, key: undefined, depth: 0, keys: undefined, props: undefined, edges: [{ value: js, key: undefined, ast }], count: 1, next: 0,
    pending: undefined, holdsObjects: false, size: 0, height: 0,
  })

  while (stack.length > 0) {
    const top = stack[stack.length - 1]!
    let value: object
    let key: Key | undefined
    let flat = false
    let guide: Guide
    const pending = top.pending?.pop()
    if (pending !== undefined) ({ value, key, flat, guide } = pending)
    else {
      if (top.next === top.count) {
        const other = typeof top.guide === "symbol" ? undefined : unlistedField(top.guide, top.node)
        if (other !== undefined) {
          const secret = stack.find((frame) => isSecret(frame.node))
          if (secret === undefined) fail(`unexpected field "${quoteText(other)}" in a closed record`, "unknown-field", other)
          if (revealSecrets) fail(secretMessage(secret!.guide as SchemaAST.Declaration), "invalid-secret")
        }
        stack.pop()
        // An object of primitives is walked again where it is shared: that costs no more than counting it.
        if (top.holdsObjects) {
          const below = open.get(top.node)!.next
          if (below === undefined) open.delete(top.node)
          else open.set(top.node, below)
          done.set(top.node, { guide: top.guide, size: top.size, height: top.height, next: done.get(top.node) })
        }
        const parent = stack[stack.length - 1]
        if (parent !== undefined) {
          parent.size += top.size
          parent.height = Math.max(parent.height, top.depth - parent.depth + top.height)
          if (parent.size > maxSize) tooLarge()
        }
        continue
      }
      const i = top.next++
      const node = top.node as Record<PropertyKey, unknown>
      let child: unknown
      let at: AST | typeof GENERIC | undefined
      const nprops = top.props?.length ?? 0
      if (i < nprops) {
        const { name, type } = top.props![i]!
        child = name in node ? node[name] : undefined
        key = typeof name === "symbol" ? undefined : name
        at = type
      } else if (top.edges !== undefined) {
        const e = top.edges[i - nprops]!
        child = e.value
        key = e.key
        at = e.ast
        flat = e.flat === true
      } else if (top.keys !== undefined) {
        key = top.keys[i]!
        child = node[key]
        at = GENERIC
      } else {
        key = i
        child = node[i]
        at = top.guide === GENERIC ? GENERIC : elementAst(top.guide as SchemaAST.Arrays, i, (node as unknown as ReadonlyArray<unknown>).length)
      }
      const g = typeof child !== "object" || child === null || at === undefined || isOpaque(child) ? undefined : at === GENERIC ? GENERIC : guideOf(at, child)
      if (g === undefined) {
        // A primitive, or an object where Effect doesn't look inside (a scalar's place, an excess element); an absent
        // field isn't written.
        if (child !== undefined && ++top.size > maxSize) tooLarge()
        continue
      }
      value = child as object
      if (isGuides(g)) {
        top.pending = g.slice(1).reverse().map((other): Pending => ({ value, key, flat, guide: other }))
        guide = g[0]!
      } else guide = g
    }
    // The objects below `top` on the stack each hold the one above: all of them are open.
    if (!top.holdsObjects) {
      top.holdsObjects = true
      open.set(top.node, { guide: top.guide, next: open.get(top.node) })
    }
    // Walked without the schema, an object on the stack (by any guide) leads back to itself.
    const guidesOpen = open.get(value)
    if (guidesOpen !== undefined && (hasGuide(guidesOpen, guide) || (guide === GENERIC && !flat))) {
      fail("cyclic value: an object contains itself", "cyclic-value", key)
    }
    const levels = flat ? 0 : levelsOf(value)
    const seen = doneBy(done.get(value), guide)
    if (seen === undefined) {
      push(value, guide, key, top.depth + levels)
      continue
    }
    if (top.depth + levels + seen.height > maxLevels) tooDeep(key)
    top.size += seen.size
    top.height = Math.max(top.height, levels + seen.height)
    if (top.size > maxSize) tooLarge()
  }
}

/** Schema-less conversion, used where the schema gives no guidance. */
const genericNode: Converter = Match.type<Value>().pipe(
  Match.discriminatorsExhaustive("kind")({
    string: (v) => v.value,
    bytes: (v) => v.bytes,
    // Exact, as spec §3 requires without a schema: whole numbers are bigints (whatever their
    // size, so the type never depends on the data), decimals BigDecimals (keeping their scale: 19.90).
    number: (v) => (/^-?\d+$/.test(v.text) ? BigInt(v.text) : BigDecimal.fromStringUnsafe(v.text)),
    array: (v) => v.items.map(generic),
    record: (v) => Object.fromEntries(Arr.map([...v.fields], ([k, x]) => [k, generic(x)])),
    variant: (v) =>
      Arr.match(v.args, {
        onEmpty: () => ({ _tag: v.tag }),
        onNonEmpty: (args) =>
          args.length === 1 && args[0].kind === "record"
            ? { _tag: v.tag, ...(generic(args[0]) as object) }
            : { _tag: v.tag, values: args.map(generic) },
      }),
  }),
)

/** Schema-less conversion, used where the schema gives no guidance. */
export const generic: Converter = (v) => {
  enter()
  try {
    return genericNode(v)
  } finally {
    leave()
  }
}

// ── AST helpers ──────────────────────────────────────────────

export const resolve = (ast: AST): AST => (ast._tag === "Suspend" ? resolve(ast.thunk()) : ast)

export const declarationId = (ast: SchemaAST.Declaration): Option.Option<unknown> =>
  Option.fromNullishOr((ast.annotations?.["representation"] as { readonly id?: unknown } | undefined)?.id)

/** Whether `ast` is a `Schema.Option`, a haus `Maybe`. */
const isMaybe = (ast: AST): boolean => ast._tag === "Declaration" && Option.contains(declarationId(ast), "effect/schema/Option")

/** Whether `ast` is a `Schema.Redacted`. */
export const isRedacted = (ast: AST): boolean => ast._tag === "Declaration" && Option.contains(declarationId(ast), "effect/schema/Redacted")

/**
 * The secrets of `ast`, a `Schema.Redacted`, directly around one another (at
 * most 128, core §14), and the schema of what the innermost holds. They are
 * converted in a loop: they are no levels of the value, so no call each.
 */
const secretsOf = (ast: SchemaAST.Declaration): { readonly count: number; readonly content: AST | undefined } => {
  let count = 1
  let content = ast.typeParameters[0]
  while (content !== undefined) {
    const next = resolve(content)
    if (next._tag !== "Declaration" || !isRedacted(next)) break
    count++
    content = next.typeParameters[0]
  }
  return { count, content }
}

/** The schemas a schema is made of, directly. */
const partsOf = (ast: AST): ReadonlyArray<AST> => {
  switch (ast._tag) {
    case "Suspend": return [ast.thunk()]
    case "Arrays": return [...ast.elements, ...ast.rest]
    case "Objects": return [...ast.propertySignatures.map((p) => p.type), ...ast.indexSignatures.map((i) => i.type)]
    case "Union": return ast.types
    case "Declaration": return ast.typeParameters
    default: return []
  }
}

/** Whether a secret stands in a schema, at any depth. */
export const holdsSecret: (ast: AST) => boolean = reaching<AST>(isRedacted, partsOf)

/** The schemas a schema is made of, and those it is decoded from. */
const partsAndSources = (ast: AST): ReadonlyArray<AST> => [...partsOf(ast), ...(ast.encoding ?? []).map((link) => link.to)]

/** Whether `ast` is a secret made of a plain value (`Schema.RedactedFromValue`): its encoded side, which the converters read, is none. */
const isMadeSecret = (ast: AST): boolean => ast.encoding !== undefined && isRedacted(ast) && !holdsSecret(SchemaAST.toEncoded(ast))

const reachesMadeSecret: (ast: AST) => boolean = reaching<AST>(isMadeSecret, partsAndSources)

/** The schemas that a value at one of `asts` may be read by: references followed, unions' members, an Option's content, what each is decoded from. */
const readers = (asts: ReadonlyArray<AST>): ReadonlySet<AST> => {
  const out = new Set(asts)
  for (const ast of out) {
    const more = ast._tag === "Suspend" || ast._tag === "Union" || (ast._tag === "Declaration" && !isRedacted(ast)) ? partsAndSources(ast) : (ast.encoding ?? []).map((link) => link.to)
    for (const next of more) out.add(next)
  }
  return out
}

/** The schemas at `key` of a value read by `ast`; an argument's place (JSON's, a number) may be any of the case's fields. */
const partsAt = (ast: AST, key: Key): ReadonlyArray<AST> => {
  if (ast._tag === "Arrays") return partsOf(ast)
  if (ast._tag !== "Objects") return []
  const own = ast.propertySignatures.find((p) => p.name === key)
  return own !== undefined ? [own.type] : typeof key === "number" ? partsOf(ast).flatMap((p) => [p, ...partsOf(p)]) : ast.indexSignatures.map((i) => i.type)
}

/** Errors about a value's size, which show nothing of it. */
const LIMIT_CODES: ReadonlySet<ErrorCode> = new Set<ErrorCode>(["nesting-too-deep", "text-too-long", "step-budget", "cyclic-value"])

/**
 * `e`, an error of converting a value that `schema` decodes, without the
 * value where that is a secret made of a plain one (`Schema.RedactedFromValue`):
 * the converters read the encoded side, where nothing says that it is one.
 * Inside the secret it is `invalid-secret` at its place, around it only the
 * type expected is named (spec §15).
 */
export const concealed = <E extends { readonly path: ReadonlyArray<Key>; readonly code: ErrorCode; readonly expected?: string | undefined }>(schema: AST, e: E): E | ConversionError => {
  if (LIMIT_CODES.has(e.code) || !reachesMadeSecret(schema)) return e
  let at = readers([schema])
  for (let i = 0; ; i++) {
    const secret = [...at].find(isMadeSecret)
    if (secret !== undefined) return new ConversionError(secretMessage(secret), "invalid-secret", e.path.slice(0, i))
    if (i === e.path.length) break
    at = readers([...at].flatMap((ast) => partsAt(ast, e.path[i]!)))
  }
  return e.expected !== undefined && [...at].some(reachesMadeSecret) ? new ConversionError(`expected ${e.expected} ${NOT_SHOWN}`, e.code, e.path) : e
}

/** Why an encoder writes no secret (spec §15, "Encoding a secret"). */
export const SECRET_REFUSED = "a secret is written only with revealSecrets: true (spec §15)"

/** What a secret's errors say instead of anything about its value (spec §15): its type. */
export const secretMessage = (ast: AST): string => {
  const type = ast.annotations?.[SECRET]
  return `expected ${typeof type === "string" ? type : "a valid value"} (a Secret: the value is not shown)`
}

/** The `_tag` literal of a tagged-struct AST. */
export const tagOf = (ast: AST): Option.Option<string> => {
  const a = resolve(ast)
  return a._tag === "Objects"
    ? Arr.findFirst(a.propertySignatures, (p) => p.name === "_tag").pipe(
      Option.flatMap(({ type }) =>
        type._tag === "Literal" && Predicate.isString(type.literal) ? Option.some(type.literal) : Option.none()),
    )
    : Option.none()
}

/**
 * Set an own property. Plain `out[key] = …` with key "__proto__" would
 * replace the object's prototype, letting data inject fields it doesn't
 * contain (`{ "__proto__": { role: "admin" } }` → `out.role === "admin"`).
 */
const setOwn = (out: Record<string, unknown>, key: string, value: unknown) => {
  Object.defineProperty(out, key, { value, enumerable: true, writable: true, configurable: true })
}

// ── compilation ──────────────────────────────────────────────

const cache = new WeakMap<AST, Converter>()

/** Compile an encoded-side AST into a converter (memoised; handles recursive schemas). */
export const compile = (ast: AST): Converter => {
  const cached = cache.get(ast)
  if (cached) return cached
  let compiled: Converter | undefined
  const lazy: Converter = (v) => {
    enter()
    try {
      return (compiled ??= compileNode(resolve(ast)))(v)
    } catch (e) {
      throw e instanceof ConversionError && holdsSecret(ast) ? e.concealed(v) : e
    } finally {
      leave()
    }
  }
  cache.set(ast, lazy)
  return lazy
}

/** `Haus.Any`: the parsed value as it is. */
const asValue: Converter = (v) => v

const compileNode = (ast: AST): Converter => {
  const convert = ast.annotations?.[VALUE] === true ? asValue : compileByTag(ast)
  const rule = ast.annotations?.[RULE] as RuleCheck | undefined
  if (rule === undefined) return convert
  return (v) => {
    const out = convert(v)
    let why: string | undefined
    try {
      why = rule.check(v, (guard.rules.session ??= h.ruleSession()))
    } catch (e) {
      // Not a value of the type's schema: Effect's decoder reports that, at its place.
      if (!h.isValueDecodeError(e)) throw e
    }
    if (why !== undefined) throw new ConversionError(why, "rule-rejected", [], undefined, { type: rule.type })
    return out
  }
}

const compileByTag: (ast: AST) => Converter = Match.type<AST>().pipe(
  Match.tag("String", "TemplateLiteral", compileString),
  Match.tag("Number", compileNumber),
  // Nothing but a number can be a bigint: anything else fails here, in the order of the value,
  // rather than after the conversion, behind errors further on (spec §15: the first error).
  Match.tag("BigInt", (): Converter => (v) => (v.kind === "number" && INTEGER.test(v.text) ? BigInt(v.text) : notInteger(v))),
  Match.tag("Boolean", (): Converter => (v) =>
    Option.isSome(variant(v, "True", 0)) ? true : Option.isSome(variant(v, "False", 0)) ? false : notCase("True or False", v, BOOL_TAGS)),
  // A literal takes exactly the value it is written as: `EUR` for "EUR", `"a b"` for "a b".
  Match.tag("Literal", (ast): Converter => {
    const written = literalValue(ast.literal)
    return (v) => (equals(v, written) ? ast.literal
      : written.kind === "variant" ? notCase(describe(written), v, [written.tag])
      : mismatch(describe(written), v))
  }),
  Match.tag("Enum", (): Converter => (v) =>
    Option.match(variant(v, undefined, 0), { onSome: (x) => x.tag, onNone: () => generic(v) })),
  Match.tag("Arrays", (ast): Converter => {
    const elements = ast.elements.map(compile)
    const rest = Arr.head(ast.rest).pipe(Option.map(compile), Option.getOrElse(() => generic))
    return (v) => (v.kind === "array" ? v.items.map((item, i) => at(i, () => (elements[i] ?? rest)(item))) : generic(v))
  }),
  Match.tag("Objects", compileObject),
  Match.tag("Union", compileUnion),
  Match.tag("Declaration", compileDeclaration),
  Match.orElse((): Converter => generic),
)

function compileString(ast: SchemaAST.String | SchemaAST.TemplateLiteral): Converter {
  const tag = ast.annotations?.[PRELUDE_TAG]
  // `Haus.Date` & co.: the type's own tag around a string, `Date("…")`.
  if (typeof tag === "string") return (v) => Option.getOrElse(scalarString(v, tag), () => mismatch(`${tag}("…")`, v))
  // `< >` (only ever a member of a union, which hands it bare tags).
  if (ast.annotations?.[BARE_TAG] === true) return (v) => (v.kind === "variant" && v.args.length === 0 ? v.tag : mismatch("a tag", v))
  if (ast.annotations?.[STRICT] === true) return (v) => (v.kind === "string" ? v.value : mismatch("a string", v))
  // `Decimal`: the literal exactly as parsed (normalized, spec §2), scale, exponent and `-0` included.
  if (ast.annotations?.[DECIMAL] === true) return (v) => (v.kind === "number" ? v.text : mismatch("a number (Decimal)", v))
  return (v) =>
    v.kind === "string" ? v.value
    : v.kind === "number" ? v.text // exact, for BigDecimalFromString, NumberFromString, …
    : Option.getOrElse(scalarString(v), () => generic(v))
}

/** The haus number type of a number schema (Float64 unless annotated). */
const numberType = (ast: AST): NumberType => {
  const t = ast.annotations?.[NUMBER]
  return t === "Int" || t === "Float32" ? t : "Float64"
}

/** Spec §15: Int* take whole numbers only (`-0` is 0); floats round to the nearest value, and a number too large is an error. */
function compileNumber(ast: SchemaAST.Number): Converter {
  const type = numberType(ast)
  if (type === "Int") return (v) => (v.kind === "number" && INTEGER.test(v.text) ? Number(v.text) + 0 : notInteger(v))
  return (v) =>
    v.kind === "number" ? (toFloat(v.text, type) ?? fail(`${describe(v)} is too large for ${type}`, "out-of-range"))
    : (specialFloat(v) ?? mismatch(`a number (${type})`, v))
}

const fail = (message: string, code: ErrorCode): never => {
  throw new ConversionError(message, code)
}

/**
 * A case with a record payload given something else (spec §15): no argument,
 * several, or one that isn't a record (`Circle(1.5)`) is the wrong payload,
 * at the variant.
 */
const notRecord = (v: HVariant, message: string): never => {
  throw new ConversionError(message, "wrong-payload", [], payloadHint(v.tag, { kind: "record" }))
}

function compileObject(ast: SchemaAST.Objects): Converter {
  const tag = tagOf(ast)
  // An optionalKey is a haus optional field (`name?: T`): missing stays missing.
  // Option is a haus Maybe: always written as None / Some(…). The two are never
  // converted into each other.
  const props = new Map(ast.propertySignatures.map((p) => [String(p.name), { convert: compile(p.type) }] as const))
  const positional = ast.propertySignatures.filter((p) => p.name !== "_tag").map((p) => String(p.name))
  const allowPositional = ast.annotations?.[POSITIONAL] === true
  /** The arguments that must be there: up to the last field that isn't optional. */
  const needed = ast.propertySignatures.filter((p) => p.name !== "_tag").reduce((n, p, i) => (SchemaAST.isOptional(p.type) ? n : i + 1), 0)
  const values = ast.annotations?.[VALUES] === true
  const nested = ast.annotations?.[NESTED] === true
  const closed = ast.annotations?.[CLOSED] === true
  const bare = positional.length === 0 && ast.annotations?.[EMPTY_RECORD] !== true
  // `Map v`: a record with an index signature converts every field with its value schema.
  const rest = Arr.head(ast.indexSignatures).pipe(Option.map((i) => compile(i.type)), Option.getOrElse(() => generic))
  // The number of arguments of `{ _tag, values }`: the length of its tuple.
  const arity = Arr.findFirst(ast.propertySignatures, (p) => p.name === "values").pipe(
    Option.map((p) => resolve(p.type)),
    Option.flatMap((t) => (t._tag === "Arrays" && t.rest.length === 0 ? Option.some(t.elements.length) : Option.none())),
    Option.getOrUndefined,
  )

  // Effect asks for a field with `in`: a schema's field `constructor` or `toString` must not find what every object inherits.
  const plain = !ast.propertySignatures.some((p) => p.name in Object.prototype)

  const shown = Option.match(tag, { onNone: () => "", onSome: quoteText })
  /** A record case as the data writes it, for messages: `Circle { r: … }`, at most 10 fields. */
  const recordForm = (): string => `${shown} { ${[...positional.slice(0, 10).map((n) => `${quoteKey(n)}: …`), ...(positional.length > 10 ? ["…"] : [])].join(", ")} }`

  /**
   * Fields of the value: a record for a struct; for a tagged struct, the
   * payload its variant takes (spec §15): none without fields, else one record.
   */
  const fieldsOf = (v: Value): ReadonlyArray<readonly [string, Value]> => {
    if (Option.isNone(tag)) return v.kind === "record" ? [...v.fields] : mismatch("a record", v)
    const name = tag.value
    if (v.kind !== "variant" || v.tag !== name) return mismatch(`the variant ${shown}`, v, v.kind === "variant" ? "unknown-tag" : "type-mismatch")
    // Point(1, 2) → { values: [1, 2] }, with as many arguments as the case lists (spec §15).
    if (values) return arity === undefined || v.args.length === arity ? [["values", uncheckedArr(v.args)]] : wrongPayload(`${shown} with ${arity} argument(s)`, v, { kind: "args", count: arity })
    const [first] = v.args
    if (nested) return v.args.length === 1 && first?.kind === "record" ? [["value", first]] : notRecord(v, `expected ${shown} { … }, got ${describe(v)}`) // Odd { _tag: 1 } → { value: { _tag: 1 } }
    if (bare) return v.args.length === 0 ? [] : wrongPayload(`${shown} without a payload`, v, { kind: "none" }) // Heartbeat
    if (v.args.length === 1 && first?.kind === "record") return [...first.fields] // Circle { radius: 5 }
    if (v.args.length === 0) return wrongPayload(recordForm(), v, { kind: "record" })
    // Point(1, 2) fills fields in declaration order, but only when the schema
    // opts in: otherwise reordering fields would silently swap values.
    if (!allowPositional) return notRecord(v, `'${shown}' has positional arguments; write ${recordForm()} or wrap its schema in Haus.Positional`)
    if (v.args.length > positional.length || v.args.length < needed) return wrongPayload(`${shown} with ${needed < positional.length ? `${needed} to ` : ""}${positional.length} argument(s)`, v, { kind: "args", count: positional.length })
    return v.args.map((arg, i) => [positional[i]!, arg] as const)
  }

  return (v) => {
    const out: Record<string, unknown> = plain ? {} : Object.create(null) as Record<string, unknown>
    if (Option.isSome(tag)) out["_tag"] = tag.value
    for (const [key, field] of fieldsOf(v)) {
      // A payload field `_tag` that the case doesn't list (its own `_tag` is the tag): an unlisted
      // field like any other, ignored by an open record. A plain record's or a map's `_tag` is data.
      if (key === "_tag" && Option.isSome(tag)) {
        if (closed) throw new ConversionError(`unexpected field "_tag" in a closed record`, "unknown-field", [key])
        continue
      }
      const prop = props.get(key)
      if (prop !== undefined) setOwn(out, key, at(key, () => prop.convert(field)))
      else if (closed) throw new ConversionError(`unexpected field "${quoteText(key)}" in a closed record`, "unknown-field", [key])
      else setOwn(out, key, at(key, () => rest(field))) // excess property: ignored by the decoder (records are open), or a Map entry
    }
    return out
  }
}

/** Members of nested unions, flattened: Union([Literals([…]), Unknown]). */
export const members = (ast: SchemaAST.Union): ReadonlyArray<AST> =>
  ast.types.flatMap((m) => {
    const r = resolve(m)
    return r._tag === "Union" ? members(r) : [r]
  })

function compileUnion(ast: SchemaAST.Union): Converter {
  const types = members(ast)
  // Variants are routed by tag: tagged-struct members and literals written as tags (`EUR`, `True`).
  const byTag = new Map<string, Converter>()
  // Literals written as other values (`"a b"`, `1`), with that value: found by it, never by trying each (spec §15).
  const literals: Array<readonly [Value, unknown]> = []
  const byLiteral = new Map<string, unknown>()
  for (const m of types) {
    Option.match(tagOf(m), {
      onSome: (t) => byTag.set(t, compile(m)),
      onNone: () => {
        if (m._tag !== "Literal") return
        const written = literalValue(m.literal)
        if (written.kind === "variant") byTag.set(written.tag, compile(m))
        else {
          literals.push([written, m.literal])
          if (!byLiteral.has(literalKey(written))) byLiteral.set(literalKey(written), m.literal)
        }
      },
    })
  }
  const open = byTag.has(UNKNOWN_TAG)
  // `< >`: any bare tag, as its name.
  const anyTag = types.find((m) => m._tag === "String" && m.annotations?.[BARE_TAG] === true)
  // Other members (Option, Boolean, string-encoded scalars, …), by value kind.
  const others = types.filter((m) => Option.isNone(tagOf(m)) && m._tag !== "Literal" && m !== anyTag)
  // Beside a member that says nothing of its values (`Unknown`, `object`, a program's own declaration), what one of
  // Effect's types doesn't take is that member's.
  const lenient = others.some((m) => m._tag === "Any" || m._tag === "Unknown" || m._tag === "ObjectKeyword" || (m._tag === "Declaration" && !isEffectType(m)))
  const member = (m: AST): Converter => (lenient && m._tag === "Declaration" && isScalarType(m) ? orElse(compile(m), generic) : compile(m))
  const forKind = (kinds: ReadonlyArray<AST["_tag"]>) =>
    Arr.findFirst(others, (m) => kinds.includes(resolve(m)._tag)).pipe(Option.map(member))
  const byKind = {
    string: forKind(["String", "TemplateLiteral"]),
    number: forKind(["Number", "BigInt", "Declaration", "String"]),
    bytes: forKind(["Declaration"]),
    array: forKind(["Arrays"]),
    record: forKind(["Objects"]),
    variant: Arr.head(others).pipe(Option.map(member)),
  }
  // A value no member takes: Effect's Any / Unknown take anything, otherwise it is an error.
  const tags = [...byTag.keys()].filter((t) => t !== UNKNOWN_TAG)
  // No members: a closed variant whose spreads copy no tag (`closed < ...E >`, E empty) takes no value.
  const none = types.length === 0
  const expected = [
    ...(open || anyTag || none ? ["a variant"] : tags.length > 0 ? [`one of the tags ${quoteNames(tags)}`] : []),
    ...literals.slice(0, 10).map(([written]) => describe(written)),
    ...(literals.length > 10 ? ["another literal"] : []),
    ...others.map((m) => `a value of ${resolve(m)._tag}`),
  ].join(" or ")
  const otherwise: Converter = others.some((m) => m.annotations?.[VALUE] === true) ? asValue
    : others.some((m) => m._tag === "Any" || m._tag === "Unknown") ? generic
    : (v) => mismatch(expected, v)
  return (v) => {
    if (v.kind === "variant") {
      const exact = byTag.get(v.tag)
      if (exact) return exact(v)
      if (anyTag && v.args.length === 0) return v.tag
      if (Option.isSome(byKind.variant)) return byKind.variant.value(v)
      if (open) return { _tag: UNKNOWN_TAG, tag: v.tag, value: v }
      // Closed: no member takes this tag.
      return mismatch(none ? "no tag (a closed variant with no tags)" : expected, v, tags.length > 0 || none ? "unknown-tag" : "type-mismatch")
    }
    if (byLiteral.size > 0 && (v.kind === "string" || v.kind === "number")) {
      const literal = byLiteral.get(literalKey(v))
      if (literal !== undefined) return literal
    }
    return Option.match(byKind[v.kind], { onSome: (convert) => convert(v), onNone: () => otherwise(v) })
  }
}

/** A string or a number as a key: the same for equal values (spec §2) only. */
const literalKey = (v: Value): string => (v.kind === "string" ? `"${v.value}` : canonical(v))

/** A std/time string that follows the profile (spec/std/time.md); anything else is an error, whatever the host type accepts. */
const stdTime = (type: StdTimeType, s: string): string => {
  const reason = checkStdTime(type, s)
  // The place of an invalid-time error is the tag's argument (spec §17), added where the error is reported.
  if (reason !== undefined) throw new ConversionError(reason, "invalid-time")
  return s
}

function compileDeclaration(ast: SchemaAST.Declaration): Converter {
  const id = Option.getOrUndefined(declarationId(ast))
  switch (id) {
    case "effect/schema/Uint8Array":
      return (v) => (v.kind === "bytes" ? v.bytes : mismatch("a byte string", v))
    case "effect/schema/BigDecimal":
      // Exact: never goes through a JS number.
      return (v) => (v.kind === "number" && !/[xb]/.test(v.text) ? BigDecimal.fromStringUnsafe(v.text) : mismatch("a number (BigDecimal)", v))
    case "effect/schema/DateTimeUtc":
      return (v) =>
        Option.match(scalarString(v, "Instant"), {
          onNone: () => mismatch('Instant("…")', v),
          onSome: (s) => Option.getOrElse(DateTime.make(stdTime("Instant", s)), () => s),
        })
    case "effect/schema/DateTimeZoned":
      return (v) =>
        Option.match(scalarString(v, "ZonedDateTime"), {
          onNone: () => mismatch('ZonedDateTime("…")', v),
          onSome: (s) => Option.getOrElse(DateTime.makeZonedFromString(stdTime("ZonedDateTime", s)), () => s),
        })
    case "effect/schema/Option": {
      const inner = Arr.head(ast.typeParameters).pipe(Option.map(compile), Option.getOrElse(() => generic))
      // The value inside is at "value", as in Effect's issues.
      return (v) =>
        Option.isSome(variant(v, "None", 0)) ? Option.none()
        : Option.match(variant(v, "Some", 1), {
          onSome: (s) => Option.some(at("value", () => inner(s.args[0]!))),
          onNone: () => notCase("None or Some(…)", v, MAYBE_TAGS, (tag) => (tag === "Some" ? { kind: "args", count: 1 } : { kind: "none" })),
        })
    }
    case "effect/schema/Redacted": {
      // `Secret a`: the value converted as `a`, in a Redacted. An error inside
      // is replaced by one at the secret's place that doesn't show the value.
      const { count, content } = secretsOf(ast)
      const inner = content === undefined ? generic : compile(content)
      const message = secretMessage(ast)
      return (v) => {
        spend(count - 1)
        try {
          let x = inner(v)
          for (let i = 0; i < count; i++) x = Redacted.make(x)
          return x
        } catch (e) {
          if (e instanceof ConversionError) throw new ConversionError(message, "invalid-secret")
          throw e
        }
      }
    }
    default:
      // Effect's other types (Duration, Chunk, HashMap, …) have no haus value. Effect knows its own by a key
      // (`"~effect/time/Duration"`), which a record of the data can have too: never handed to it.
      if (isEffectType(ast)) return (v) => mismatch(`a value of ${String(id).slice(EFFECT_TYPE.length)}, which haus data can't hold`, v)
      return generic
  }
}

/** How the ids of the types Effect declares start. */
const EFFECT_TYPE = "effect/schema/"

const isEffectType = (ast: SchemaAST.Declaration): boolean => String(Option.getOrUndefined(declarationId(ast))).startsWith(EFFECT_TYPE)

/** One of Effect's types but `Option` and `Redacted`, which hold a value of the schema's. */
const isScalarType = (ast: SchemaAST.Declaration): boolean => isEffectType(ast) && !isRedacted(ast) && !Option.contains(declarationId(ast), "effect/schema/Option")

/** `convert`, and `other` for a value of another kind. */
const orElse = (convert: Converter, other: Converter): Converter => (v) => {
  try {
    return convert(v)
  } catch (e) {
    if (e instanceof ConversionError && e.code === "type-mismatch") return other(v)
    throw e
  }
}

// ── encoding: JS (Effect's encoded form) → haus Value ────────
// Built with the core's constructors, which build only haus values (spec
// §11): what isn't one (a string with an unpaired surrogate, a schema's tag
// such as `lower`, a number that isn't finite) is their HausEncodeError, with
// its code, which `encodeValue` (index.ts) reports as a HausSchemaError.

export type Encoder = (js: unknown) => Value

const TAG_NAME = /^[A-Z][A-Za-z0-9_]*$/

// The values written, checked as the core's encoder checks them (spec §7,
// §11): against the limits of the call (`guard.limits`, the defaults for
// those not given), not the constructors' defaults, so that a value decoded
// with raised limits encodes again with them. Depth and length are those of
// the whole value once it is built (`encoding`).

/** Text with a UTF-8 form (spec §4): a string or a key. */
const writable = (s: string, what: "string" | "key"): string =>
  unpairedSurrogate(s) >= 0 ? fail(`a ${what} with an unpaired surrogate, which has no UTF-8 form`, "cannot-encode") : s

const vStr = (s: string): Value => uncheckedStr(writable(s, "string"))

/** `v`, whose number, if it is one, is within the number limits. */
const numberWithin = (v: Value): Value => {
  const issue = v.kind === "number" ? numberLimitIssue(v.text, guard) : undefined
  return issue === undefined ? v : fail(issue.reason, issue.code)
}

/** An integer's text (`-0` already written as 0), within the number limits. */
const vNum = (text: string): Value => numberWithin(uncheckedNum(text))

const vBytes = (data: Uint8Array): Value => uncheckedBytes(new Uint8Array(data))

const vArr = (items: readonly Value[]): Value => uncheckedArr(Object.freeze(items))

const vRec = (fields: ReadonlyMap<string, Value>): Value => {
  for (const k of fields.keys()) writable(k, "key")
  return uncheckedRec(fields)
}

const vVariant = (tag: string, args: readonly Value[] = []): Value => {
  if (!TAG_NAME.test(tag)) fail(`the tag '${quoteText(tag)}' is not [A-Z][A-Za-z0-9_]*`, "invalid-tag")
  return uncheckedVariant(tag, Object.freeze(args))
}

/** A float in its one spelling (spec §15), within the number limits; a Float32 as the nearest binary32 value. */
const floatValue = (n: number, type: FloatType = "Float64"): Value =>
  numberWithin(coreFloatValue(n, type) ?? fail(`${n} is too large for ${type}`, "cannot-encode"))

const numberValue = (n: number): Value => floatValue(n)

/** A number schema's writer: integers as decimal integers (`-0` as 0), floats in their one spelling. */
const numberWriter = (type: NumberType) => (n: number): Value => (type === "Int" ? vNum(String(n + 0)) : floatValue(n, type))

/** A literal: tag-like strings become tags (`"EUR"` → `EUR`), others stay strings. */
const literalValue = (js: unknown): Value =>
  typeof js === "string" ? (TAG_NAME.test(js) ? vVariant(js) : vStr(js))
  : typeof js === "number" ? numberValue(js)
  : typeof js === "boolean" ? vVariant(js ? "True" : "False")
  : encodeGeneric(js)

/**
 * Exact text of a BigDecimal, keeping its scale (7.90 stays "7.90"). A
 * negative scale, or a long run of leading zeros, is written with an exponent
 * and one digit before the point, as `1.5e3` decodes (value 15, scale -2):
 * not as `1500`, a different haus value (§2), and within the number limit.
 */
export const decimalText = ({ value, scale }: BigDecimal.BigDecimal): string => {
  const sign = value < 0n ? "-" : ""
  const digits = (value < 0n ? -value : value).toString()
  if (scale === 0) return sign + digits
  if (scale < 0 || scale - digits.length > 6) {
    const exponent = digits.length - 1 - scale
    return `${sign}${digits[0]}${digits.length > 1 ? `.${digits.slice(1)}` : ""}e${exponent}`
  }
  const padded = digits.padStart(scale + 1, "0")
  return `${sign}${padded.slice(0, -scale)}.${padded.slice(-scale)}`
}

/** A decimal's text as a number value: a number literal within the limits (spec §9.8), normalized as the parser would. */
const decimalValue = (text: string): Value => {
  try {
    return h.encode(h.Decimal, text as h.Infer<typeof h.Decimal>, guard.limits)
  } catch (e) {
    if (e instanceof h.HausEncodeError) throw new ConversionError(e.reason, e.code, e.path)
    throw e
  }
}

/** Schema-less conversion of plain JS data. */
export const encodeGeneric = (js: unknown): Value => {
  enter()
  try {
    return encodeGenericNode(js)
  } finally {
    leave()
  }
}

const encodeGenericNode = (js: unknown): Value => {
  if (typeof js === "string") return vStr(js)
  if (typeof js === "number") return numberValue(js)
  if (typeof js === "bigint") return vNum(js.toString())
  if (typeof js === "boolean") return vVariant(js ? "True" : "False")
  if (js instanceof Uint8Array) return vBytes(js)
  if (js === null || js === undefined) return vVariant("None")
  if (Array.isArray(js)) {
    const items = new Array<Value>(js.length)
    for (let i = 0; i < js.length; i++) {
      try {
        items[i] = encodeGeneric(js[i])
      } catch (e) {
        throw within(e, i)
      }
    }
    return vArr(items)
  }
  // Effect knows its own types by a key that a plain object of decoded data can have too.
  const host = !isPlain(js as object)
  if (host && Option.isOption(js)) {
    if (Option.isNone(js)) return vVariant("None")
    try {
      return vVariant("Some", [encodeGeneric(js.value)])
    } catch (e) {
      throw within(e, "value")
    }
  }
  if (host && BigDecimal.isBigDecimal(js)) return decimalValue(decimalText(js))
  if (host && DateTime.isDateTime(js)) return dateTimeValue(js)
  const tag = (js as { _tag?: unknown })._tag
  const tagged = typeof tag === "string" && TAG_NAME.test(tag)
  const fields = new Map<string, Value>()
  for (const [k, v] of Object.entries(js as Record<string, unknown>)) {
    if (v === undefined || (tagged && k === "_tag")) continue
    try {
      fields.set(k, encodeGeneric(v))
    } catch (e) {
      throw within(e, k)
    }
  }
  if (!tagged) return vRec(fields)
  return fields.size === 0 ? vVariant(tag) : vVariant(tag, [vRec(fields)])
}

/** Without a zero fraction: `…T09:00:00Z`, not `…T09:00:00.000Z` (the same instant, as written). */
const noZeroFraction = (iso: string) => iso.replace(/\.000(?=Z|[+-]\d{2}:\d{2})/, "")

/**
 * An Effect DateTime as std/time text: `DateTime.Utc` as an Instant,
 * `DateTime.Zoned` as a ZonedDateTime. A zone that is an offset is written in
 * brackets too (`…+01:00[+01:00]`), as std/time requires one zone. Text that
 * std/time doesn't accept (a year beyond 9999, an offset with seconds) is an
 * error, never written.
 */
export const dateTimeText = (d: DateTime.DateTime): { readonly type: "Instant" | "ZonedDateTime"; readonly text: string } => {
  const utc = noZeroFraction(DateTime.formatIso(d))
  if (!DateTime.isZoned(d)) return { type: "Instant", text: stdTimeText("Instant", utc) }
  const zone = DateTime.zoneToString(d.zone)
  // Effect rounds an offset with seconds (local mean time before 1900) when formatting, which
  // would move the instant: such a time is written in UTC, with its zone.
  const text = DateTime.zonedOffset(d) % 60_000 !== 0 ? `${utc}[${zone}]` : `${noZeroFraction(DateTime.formatIsoOffset(d))}[${zone}]`
  return { type: "ZonedDateTime", text: stdTimeText("ZonedDateTime", text) }
}

/** `text` when std/time accepts it as `type`, else a ConversionError. */
const stdTimeText = (type: StdTimeType, text: string): string => {
  const reason = checkStdTime(type, text)
  if (reason !== undefined) throw new ConversionError(`can't write ${type}("${quoteText(text)}"): ${reason}`, "cannot-encode")
  return text
}

const dateTimeValue = (d: DateTime.DateTime): Value => {
  const { type, text } = dateTimeText(d)
  return vVariant(type, [vStr(text)])
}

const encCache = new WeakMap<AST, Encoder>()

/** Compile an encoded-side AST into an encoder (memoised; handles recursive schemas). */
export const compileEncoder = (ast: AST): Encoder => {
  const cached = encCache.get(ast)
  if (cached) return cached
  let compiled: Encoder | undefined
  const lazy: Encoder = (js) => {
    enter()
    try {
      return (compiled ??= encodeNode(resolve(ast)))(js)
    } finally {
      leave()
    }
  }
  encCache.set(ast, lazy)
  return lazy
}

/**
 * `Haus.Any`: the value is written back unchanged, after the checks of the
 * core's `Any`: a haus value the parser could produce, within the limits.
 */
const encodeValue: Encoder = (js) => {
  try {
    return h.encode(h.Any, js as Value, guard.limits)
  } catch (e) {
    if (e instanceof h.HausEncodeError) throw new ConversionError(e.reason, e.code, e.path)
    throw e
  }
}

const encodeNode = (ast: AST): Encoder => {
  const encode = ast.annotations?.[VALUE] === true ? encodeValue : encodeByTag(ast)
  const rule = ast.annotations?.[RULE] as RuleCheck | undefined
  if (rule === undefined) return encode
  return (js) => {
    const v = encode(js)
    if (!guard.checkRules) return v
    let why: string | undefined
    try {
      why = rule.check(v, (guard.rules.session ??= h.ruleSession()))
    } catch (e) {
      // What was written is not a value of the type's schema (a tag `eur`): nothing else checks that here.
      // Its place in what was written, as a place in `js`.
      if (h.isValueDecodeError(e)) throw new ConversionError(e.reason, "cannot-encode", hostKeys(ast, js, e.path))
      throw e
    }
    if (why !== undefined) throw new ConversionError(why, "cannot-encode")
    return v
  }
}

const encodeByTag: (ast: AST) => Encoder = Match.type<AST>().pipe(
  Match.tag("String", "TemplateLiteral", (ast): Encoder => {
    const tag = ast.annotations?.[PRELUDE_TAG]
    const bare = ast.annotations?.[BARE_TAG] === true
    if (ast.annotations?.[DECIMAL] === true) return (js) => (typeof js === "string" ? decimalValue(js) : encodeGeneric(js))
    return (js) =>
      typeof js !== "string" ? encodeGeneric(js)
      : bare && TAG_NAME.test(js) ? vVariant(js)
      : typeof tag === "string" ? vVariant(tag, [vStr(js)])
      : vStr(js)
  }),
  Match.tag("Number", (ast): Encoder => {
    const write = numberWriter(numberType(ast))
    return (js) => (typeof js === "number" ? write(js) : encodeGeneric(js))
  }),
  Match.tag("BigInt", (): Encoder => (js) => (typeof js === "bigint" ? vNum(js.toString()) : encodeGeneric(js))),
  Match.tag("Boolean", (): Encoder => (js) => (typeof js === "boolean" ? vVariant(js ? "True" : "False") : encodeGeneric(js))),
  Match.tag("Literal", "Enum", (): Encoder => literalValue),
  Match.tag("Arrays", (ast): Encoder => {
    const elements = ast.elements.map(compileEncoder)
    const rest = Arr.head(ast.rest).pipe(Option.map(compileEncoder), Option.getOrElse(() => encodeGeneric))
    return (js) => (Array.isArray(js) ? vArr(js.map((x, i) => at(i, () => (elements[i] ?? rest)(x)))) : encodeGeneric(js))
  }),
  Match.tag("Objects", encodeObject),
  Match.tag("Union", encodeUnion),
  Match.tag("Declaration", encodeDeclaration),
  Match.orElse((): Encoder => encodeGeneric),
)

function encodeObject(ast: SchemaAST.Objects): Encoder {
  const tag = Option.getOrUndefined(tagOf(ast))
  const positional = ast.annotations?.[POSITIONAL] === true
  const values = ast.annotations?.[VALUES] === true
  const nested = ast.annotations?.[NESTED] === true
  // A tagged struct's `_tag` is its tag; a plain struct's `_tag` is a field like any other.
  const isField = (key: string) => tag === undefined || key !== "_tag"
  const props = ast.propertySignatures
    .filter((p) => isField(String(p.name)))
    .map((p) => {
      const encode = compileEncoder(p.type)
      // `Any` takes whatever Effect gives, `undefined` too, which is no value: left out, the type would miss its field.
      const needed = resolve(p.type).annotations?.[VALUE] === true && !SchemaAST.isOptional(p.type)
      return { name: String(p.name), encode, needed }
    })
  const declared = new Map(props.map((p, i) => [p.name, i] as const))
  const rest = Arr.head(ast.indexSignatures).pipe(Option.map((i) => compileEncoder(i.type)))
  const valuesProp = props.find((p) => p.name === "values")
  const valueProp = props.find((p) => p.name === "value")
  return (js) => {
    if (typeof js !== "object" || js === null) return encodeGeneric(js)
    const obj = js as Record<string, unknown>
    // The raw value of an unknown variant is written back as it was received,
    // after the same checks as an `Any` (spec §9.8).
    if (tag === UNKNOWN_TAG) return at("value", () => encodeValue(obj["value"]))
    if (values && tag !== undefined) {
      const items = valuesProp === undefined ? undefined : at("values", () => valuesProp.encode(obj["values"]))
      return vVariant(tag, items?.kind === "array" ? items.items : [])
    }
    if (nested && tag !== undefined) {
      const payload = valueProp === undefined ? undefined : at("value", () => valueProp.encode(obj["value"]))
      return payload?.kind === "record" ? vVariant(tag, [payload]) : fail(`'${quoteText(tag)}' takes a record payload, its value`, "cannot-encode")
    }
    const listed = heldPlaces(obj, declared, props.length, false)?.map((i) => props[i]!) ?? props
    for (const p of listed) if (p.needed && Object.hasOwn(obj, p.name) && obj[p.name] === undefined) at(p.name, () => fail("undefined is no haus value", "cannot-encode"))
    const present: { name: string; encode: Encoder }[] = listed.filter((p) => Object.hasOwn(obj, p.name) && obj[p.name] !== undefined)
    if (Option.isSome(rest)) {
      for (const key of Object.keys(obj)) {
        if (!declared.has(key) && isField(key) && obj[key] !== undefined) present.push({ name: key, encode: rest.value })
      }
    }
    // Errors at their place in the host object, the value given to the encoder: a field by
    // its name, a positional argument too (its field), as Effect's encoder names them.
    const field = (p: { readonly name: string; readonly encode: Encoder }): readonly [string, Value] => [p.name, at(p.name, () => p.encode(obj[p.name]))]
    if (tag === undefined) return vRec(new Map(present.map(field)))
    // A tag without fields takes no payload; one with fields always a record, `Tag {}` included (spec §15).
    if (props.length === 0 && Option.isNone(rest) && ast.annotations?.[EMPTY_RECORD] !== true) return vVariant(tag)
    if (positional) return vVariant(tag, present.map((p) => at(p.name, () => p.encode(obj[p.name]))))
    return vVariant(tag, [vRec(new Map(present.map(field)))])
  }
}

/** Whether `js` is a value of the untagged union member `m`, as `encodeUnion` picks one: by its kind. */
const fits = (js: unknown, m: AST): boolean => {
  switch (m._tag) {
    case "String":
    case "TemplateLiteral":
      return typeof js === "string"
    case "Number":
      return typeof js === "number"
    case "BigInt":
      return typeof js === "bigint"
    case "Boolean":
      return typeof js === "boolean"
    case "Arrays":
      return Array.isArray(js)
    case "Objects":
      return typeof js === "object" && js !== null && !Array.isArray(js) && Option.isNone(tagOf(m))
    case "Declaration": {
      const id = Option.getOrUndefined(declarationId(m))
      return id === "effect/schema/Option" ? Option.isOption(js)
        : id === "effect/schema/BigDecimal" ? BigDecimal.isBigDecimal(js)
        : id === "effect/schema/DateTimeUtc" || id === "effect/schema/DateTimeZoned" ? DateTime.isDateTime(js)
        : id === "effect/schema/Redacted" ? Redacted.isRedacted(js)
        : false
    }
    default:
      return false
  }
}

/**
 * A place in a host object to encode, `js`, and the same place in the haus
 * value written from it with the encoded-side `ast`, one into the other
 * (`to`): they differ where the host object has a level the haus value
 * doesn't, or names it otherwise, as Effect's encoder does:
 *
 *   host                                   haus
 *   an Option's content    .note.value     .note[0]
 *   a payload's arguments  .v.values[1]    .v[1]
 *   a positional argument  .pos.y          .pos[1]
 *   a payload `{ _tag, value: { … } }`     its fields, `.n.value.f` and `.n.f`
 *   an Unknown's value     .open.value[0]  .open[0]
 *
 * For an error only: one walk down the path, never on the way to success.
 * Inside an object it can't follow (a haus Value, a declaration), the rest of
 * the place as it is; the host place of a value inside a scalar (`Date("…")`
 * written from a string) is the scalar's.
 */
const translatePlace = (ast: AST, js: unknown, path: ReadonlyArray<Key>, to: "host" | "haus"): ReadonlyArray<Key> => {
  const host = to === "host"
  const out: Key[] = []
  let node: AST | undefined = ast
  let v = js
  let i = 0
  /** One step: `key` written out, `taken` keys of `path` read, to the value `value` of `next`. */
  const down = (key: Key | undefined, taken: number, next: AST | undefined, value: unknown) => {
    if (key !== undefined) out.push(key)
    i += taken
    node = next
    v = value
  }
  while (i < path.length && node !== undefined && typeof v === "object" && v !== null) {
    const n: AST = resolve(node)
    const k = path[i]!
    if (n.annotations?.[VALUE] === true) break
    if (n._tag === "Union") {
      const tag = (v as { _tag?: unknown })._tag
      node = members(n).find((m) => Option.contains(tagOf(m), tag)) ?? members(n).find((m) => fits(v, m))
      continue
    }
    // Where the schema says nothing, plain data as `encodeGeneric` writes it.
    const plain = n._tag === "Unknown" || n._tag === "Any" || n._tag === "ObjectKeyword"
    if ((n._tag === "Arrays" || plain) && Array.isArray(v) && typeof k === "number") {
      down(k, 1, plain ? n : elementAst(n as SchemaAST.Arrays, k, v.length), v[k])
      continue
    }
    if ((plain || (n._tag === "Declaration" && Option.contains(declarationId(n), "effect/schema/Option"))) && Option.isOption(v) && Option.isSome(v)) {
      if (k !== (host ? 0 : "value")) break
      down(host ? "value" : 0, 1, plain ? n : (n as SchemaAST.Declaration).typeParameters[0], v.value)
      continue
    }
    if (plain && typeof k === "string" && Object.getPrototypeOf(v) === Object.prototype) {
      down(k, 1, n, (v as Record<string, unknown>)[k])
      continue
    }
    if (n._tag !== "Objects" || Array.isArray(v)) break
    const obj = v as Record<string, unknown>
    const typeOf = (name: string): AST | undefined => n.propertySignatures.find((p) => p.name === name)?.type ?? n.indexSignatures[0]?.type
    const tag = Option.getOrUndefined(tagOf(n))
    const values = tag !== undefined && n.annotations?.[VALUES] === true
    const nested = tag !== undefined && n.annotations?.[NESTED] === true
    if (tag === UNKNOWN_TAG) {
      if (host) out.push("value")
      else if (k === "value") i++
      break
    }
    if (values && (host ? typeof k === "number" : k === "values")) down(host ? "values" : undefined, host ? 0 : 1, typeOf("values"), obj["values"])
    else if (nested && (host ? typeof k === "string" : k === "value")) down(host ? "value" : undefined, host ? 0 : 1, typeOf("value"), obj["value"])
    else if (tag !== undefined && n.annotations?.[POSITIONAL] === true) {
      const present = n.propertySignatures.map((p) => String(p.name)).filter((p) => p !== "_tag" && obj[p] !== undefined)
      const name = host ? (typeof k === "number" ? present[k] : undefined) : (typeof k === "string" && present.includes(k) ? k : undefined)
      if (name === undefined) break
      down(host ? name : present.indexOf(name), 1, typeOf(name), obj[name])
    } else if (typeof k === "string") down(k, 1, typeOf(k), obj[k])
    else break
  }
  return host && (typeof v !== "object" || v === null) ? out : [...out, ...path.slice(i)]
}

/**
 * Whether the case that `path` leads to, in what the encoded-side `ast`
 * decodes `input` to, has its payload under `value` (`NESTED`). The data
 * can't tell: it may have an unlisted field `value`. For an error only, as
 * `translatePlace`.
 */
export const isNestedCase = (ast: AST, input: Value, path: ReadonlyArray<Key>): boolean => {
  let node: AST | undefined = ast
  let v: Value | undefined = input
  /** The type `node` as `v` has it: of a union, the member of its tag or kind. */
  const here = (): AST | undefined => {
    const n = node === undefined ? undefined : resolve(node)
    if (n?._tag !== "Union") return n
    const tag = v?.kind === "variant" ? v.tag : undefined
    return members(n).find((m) =>
      tag !== undefined ? Option.contains(tagOf(m), tag) || (isMaybe(m) && (tag === "Some" || tag === "None"))
      : v?.kind === "array" ? m._tag === "Arrays"
      : v?.kind === "record" && m._tag === "Objects" && Option.isNone(tagOf(m)))
  }
  for (let i = 0; i < path.length; i++) {
    const n = here()
    const key = path[i]!
    if (n === undefined || v === undefined) return false
    if (n._tag === "Arrays" && v.kind === "array" && typeof key === "number") {
      node = elementAst(n, key, v.items.length)
      v = v.items[key]
    } else if (isMaybe(n) && v.kind === "variant") {
      node = (n as SchemaAST.Declaration).typeParameters[0]
      v = v.args[0]
    } else if (n._tag === "Objects" && (v.kind === "record" || v.kind === "variant")) {
      const [first] = v.kind === "variant" ? v.args : [v]
      const props = n.propertySignatures
      node = props.find((p) => p.name === key)?.type ?? n.indexSignatures[0]?.type
      if (n.annotations?.[NESTED] === true) v = first
      else if (v.kind === "variant" && n.annotations?.[VALUES] === true) {
        const at = path[++i]
        const list = node === undefined ? undefined : resolve(node)
        if (typeof at !== "number" || list?._tag !== "Arrays") return false
        node = elementAst(list, at, v.args.length)
        v = v.args[at]
      } else if (first?.kind === "record" && (v.kind === "record" || v.args.length === 1)) v = first.fields.get(String(key))
      else if (v.kind === "variant") v = v.args[props.filter((p) => p.name !== "_tag").findIndex((p) => p.name === key)]
    } else return false
  }
  return here()?.annotations?.[NESTED] === true
}

/** Where the place `path` in the haus value written from `js` (with the encoded-side `ast`) is in `js` (see `translatePlace`). */
const hostKeys = (ast: AST, js: unknown, path: ReadonlyArray<Key>): ReadonlyArray<Key> => translatePlace(ast, js, path, "host")

/**
 * Where the place `path` in the host object `js` is in the haus value
 * written from it with the encoded-side `ast` (see `translatePlace`): the
 * place an encoding error reports (spec §17), for errors found in the host object.
 */
export const hausKeys = (ast: AST, js: unknown, path: ReadonlyArray<Key>): ReadonlyArray<Key> => translatePlace(ast, js, path, "haus")

function encodeUnion(ast: SchemaAST.Union): Encoder {
  const types = members(ast)
  const byTag = new Map<string, Encoder>()
  for (const m of types) Option.match(tagOf(m), { onSome: (t) => byTag.set(t, compileEncoder(m)), onNone: () => undefined })
  const literals = new Set<unknown>(types.flatMap((m) => (m._tag === "Literal" ? [m.literal] : [])))
  const others = types.filter((m) => m._tag !== "Literal" && Option.isNone(tagOf(m)))
  return (js) => {
    const tag = typeof js === "object" && js !== null ? (js as { _tag?: unknown })._tag : undefined
    if (typeof tag === "string") {
      const byTagEncoder = byTag.get(tag)
      if (byTagEncoder) return byTagEncoder(js)
    }
    if (literals.has(js)) return literalValue(js)
    const member = others.find((m) => fits(js, m))
    return member ? compileEncoder(member)(js) : encodeGeneric(js)
  }
}

function encodeDeclaration(ast: SchemaAST.Declaration): Encoder {
  switch (Option.getOrUndefined(declarationId(ast))) {
    case "effect/schema/BigDecimal":
      return (js) => (BigDecimal.isBigDecimal(js) ? decimalValue(decimalText(js)) : encodeGeneric(js))
    case "effect/schema/DateTimeUtc":
    case "effect/schema/DateTimeZoned":
      return (js) => (DateTime.isDateTime(js) ? dateTimeValue(js) : encodeGeneric(js))
    case "effect/schema/Option": {
      const inner = Arr.head(ast.typeParameters).pipe(Option.map(compileEncoder), Option.getOrElse(() => encodeGeneric))
      return (js) =>
        Option.isOption(js) ? Option.match(js, { onNone: () => vVariant("None"), onSome: (x) => vVariant("Some", [at("value", () => inner(x))]) }) : encodeGeneric(js)
    }
    case "effect/schema/Redacted": {
      // Written in full only with `revealSecrets` (spec §15, "Encoding a secret"), and never shown in an error.
      const { count, content } = secretsOf(ast)
      const inner = content === undefined ? encodeGeneric : compileEncoder(content)
      const message = secretMessage(ast)
      const revealed = (js: unknown): unknown => {
        if (!Redacted.isRedacted(js)) throw new ConversionError("expected a Redacted (Redacted.make(…))", "cannot-encode")
        return Redacted.value(js)
      }
      return (js) => {
        let x = revealed(js)
        if (!guard.revealSecrets) throw new ConversionError(SECRET_REFUSED, "cannot-encode")
        spend(count - 1)
        try {
          for (let i = 1; i < count; i++) x = revealed(x)
          return inner(x)
        } catch (e) {
          if (e instanceof ConversionError) throw new ConversionError(message, "invalid-secret")
          throw e
        }
      }
    }
    default:
      return encodeGeneric
  }
}

// ── schema checks ────────────────────────────────────────────

/** What a union member looks like in haus, for members that contain further values. */
const containerKind = (m: AST): string | undefined => {
  const tag = Option.getOrUndefined(tagOf(m))
  if (tag !== undefined) return `variant ${tag}`
  if (m._tag === "Objects") return "record"
  if (m._tag === "Arrays") return "array"
  if (m._tag === "Declaration" && m.typeParameters.length > 0) return `declaration ${String(Option.getOrUndefined(declarationId(m)))}`
  return undefined
}

/**
 * Reject recursive schemas with ambiguous unions. Effect decodes a union by
 * trying its members in turn; when two members can both start matching the
 * same nested value (two untagged structs, two array types), a recursive
 * schema makes that exponential in the nesting depth: a small hostile input
 * can keep a server busy for hours. Members told apart by a `_tag` are fine;
 * a struct without one takes the tagged structs' objects and Options too (it
 * ignores what it doesn't list).
 */
export const checkSchema = (root: AST): void => {
  // Each schema once, those met on the way included: a loop, however long a chain of references is.
  const seen = new Set<AST>([root])
  let recursive = false
  const ambiguous = new Set<string>()
  for (const ast of seen) {
    if (ast._tag === "Suspend") recursive = true
    if (ast._tag === "Union") {
      const kinds = new Map<string, number>()
      for (const m of members(ast)) {
        const kind = containerKind(m)
        if (kind !== undefined) kinds.set(kind, (kinds.get(kind) ?? 0) + 1)
      }
      for (const [kind, n] of kinds) if (n > 1) ambiguous.add(`${n} members of kind ${kind}`)
      const tagged = [...kinds.keys()].find((kind) => (kind.startsWith("variant ") && kind !== `variant ${UNKNOWN_TAG}`) || kind === "declaration effect/schema/Option")
      if (tagged !== undefined && kinds.has("record")) ambiguous.add(`a record beside ${tagged}`)
    }
    for (const part of partsOf(ast)) seen.add(part)
  }
  if (recursive && ambiguous.size > 0) {
    throw new Error(
      `Haus: a recursive schema contains a union whose members can't be told apart (${[...ambiguous].join("; ")}). ` +
        "Decoding it takes exponential time on nested input. Give the members a _tag (Schema.TaggedStruct).",
    )
  }
}
