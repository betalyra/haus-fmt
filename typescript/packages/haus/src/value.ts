/**
 * The haus data model (spec §1, §2), and the constructors that build it in
 * code. A `Value` is always a valid haus value within the limits it was built
 * with (spec §7, §11): building one is the only step that can fail, and what
 * takes a value (the writers, `canonical`, `equals`, `hash`, `compare`) can't.
 *
 *   Value.record({ id: Value.number("0xFF"), status: Value.variant("Shipped"), tags: Value.array([Value.string("new")]) })
 *   // Success: { id: 255, status: Shipped, tags: ["new"] }
 *
 *   Value.number("01")       // Failure: HausEncodeError invalid-number
 *   Value.variant("lower")   // Failure: HausEncodeError invalid-tag
 *
 * Each container records its *size* (itself and every value inside it, each
 * counted as often as it is written: a part shared by two places counts
 * twice) and its *depth* (spec §7), when it is built. A value that would be
 * longer than the text limit written out (x(n+1) = [x(n), x(n)]) is refused
 * where it is built (`text-too-long`), so every value that exists is writable.
 *
 * Values are read-only (spec §11, "Values don't change"): their types are
 * readonly, the arrays inside them frozen. Changing one anyway (a cast, a
 * Map's `set`) is a programming error; the writers notice it from the
 * recorded sizes and throw `value-changed` instead of hanging or writing
 * something else.
 */
import { BARE_KEY, quotedLength, quoteText, TAG, unpairedSurrogate } from "./chars.js"
import { HausEncodeError, type ErrorCode } from "./errors.js"
import { canonicalNumber, literalLimitIssue, numberLimitIssue } from "./number.js"
import { withDefaults } from "./parser.js"
import { DEFAULT_LIMITS, type Limits } from "./reader.js"
import { attempt, Result } from "./result.js"

/** The mark of a value the constructors built: an object literal is not a `Value`. Type-level only. */
declare const built: unique symbol

/**
 * The haus data model, exactly as written in the source. No schema has been
 * applied: numbers are their normalized literal text (spec §2), and variants
 * are generic. Build one with the `Value` constructors; narrow it by `kind`.
 */
export type Value = HNumber | HString | HBytes | HArray | HRecord | HVariant

/**
 * Source positions, only set when parsing with locations (editor tooling).
 * Offsets are UTF-16 indexes into the parsed text, `end` exclusive.
 */
export interface Located {
  readonly start?: number
  readonly end?: number
}

/** What every value has: source positions when parsed with them, its size and depth (spec §7), and the mark of a built value. */
interface Built extends Located {
  readonly [built]: true
  /** The values it is written as: itself and every value inside it, each as often as it is written (spec §7). 1 for a scalar. */
  readonly size: number
  /** The levels it needs, as values built in code count them (spec §7): 0 for a scalar, one more than its deepest part for a container. */
  readonly depth: number
  /** Its length (spec §7.2): the characters of its canonical form, and 2 for the comma and line break that may follow it. */
  readonly textLength: number
}

export interface HNumber extends Built {
  readonly kind: "number"
  /**
   * The normalized literal (spec §2): digit separators removed, hex and
   * binary literals as decimal integers, no `+` or `E`. Example: "19.90",
   * "-1e10", "255".
   */
  readonly text: string
}

export interface HString extends Built {
  readonly kind: "string"
  readonly value: string
}

/** A byte string, written `x"0b34ff"`. */
export interface HBytes extends Built {
  readonly kind: "bytes"
  readonly bytes: Uint8Array
}

export interface HArray extends Built {
  readonly kind: "array"
  readonly items: readonly Value[]
}

export interface HRecord extends Built {
  readonly kind: "record"
  /** Fields in source order. */
  readonly fields: ReadonlyMap<string, Value>
  /** With locations: where each key starts and ends. */
  readonly keySpans?: ReadonlyMap<string, readonly [start: number, end: number]>
}

export interface HVariant extends Built {
  readonly kind: "variant"
  readonly tag: string
  /** Empty for a bare tag. `Tag { ... }` has a single record arg. */
  readonly args: readonly Value[]
}

// ── the runtime classes ──────────────────────────────────────
// Plain data with a prototype: what `isValue` recognizes. Not exported from
// the package, so only the constructors and the readers make one.

/**
 * Whether a value's length (`textLength`) is over `max`. Most values are far below: a bound that takes no look at a
 * string's characters says so.
 */
export const longerWritten = (v: Value, max: number): boolean => (v as unknown as Node).atMost > max && v.textLength > max

/** The most characters that a character of a string takes when it is escaped: `\u{202E}`. */
const ESCAPED = 8

/** The lengths that were asked for, so that a part shared by several values is measured once. Most values are never asked. */
const lengths = new WeakMap<Node, number>()
const remembered = (node: Node, measure: () => number): number => {
  const before = lengths.get(node)
  if (before !== undefined) return before
  const length = measure()
  lengths.set(node, length)
  return length
}

abstract class Node {
  /** At least `textLength`. */
  abstract readonly atMost: number
  abstract readonly textLength: number
  declare readonly [built]: true
  declare start?: number
  declare end?: number
}

/** The comma and the line break that may follow a value (spec §7.2). */
const AFTER = 2

abstract class Scalar extends Node {
  get size(): number {
    return 1
  }
  get depth(): number {
    return 0
  }
}

class NumberNode extends Scalar implements HNumber {
  declare readonly kind: "number"
  declare readonly text: string
  constructor(text: string) {
    super()
    this.kind = "number"
    this.text = text
  }
  get atMost(): number {
    return this.textLength
  }
  get textLength(): number {
    return this.text.length + AFTER
  }
}

/** Strings up to this length are measured again each time. */
const SHORT = 100

class StringNode extends Scalar implements HString {
  declare readonly kind: "string"
  declare readonly value: string
  constructor(value: string) {
    super()
    this.kind = "string"
    this.value = value
  }
  get atMost(): number {
    return ESCAPED * this.value.length + 2 + AFTER
  }
  get textLength(): number {
    const { value } = this
    return AFTER + (value.length <= SHORT ? quotedLength(value) : remembered(this, () => quotedLength(value)))
  }
}

class BytesNode extends Scalar implements HBytes {
  declare readonly kind: "bytes"
  declare readonly bytes: Uint8Array
  constructor(bytes: Uint8Array) {
    super()
    this.kind = "bytes"
    this.bytes = bytes
  }
  get atMost(): number {
    return this.textLength
  }
  get textLength(): number {
    return 3 + 2 * this.bytes.length + AFTER // x"…"
  }
}

/** The size and the depth of a container (spec §7). */
export interface Measure {
  readonly size: number
  readonly depth: number
}

/** The measure of a container with these parts. */
const measureOf = (parts: Iterable<Value>): Measure => {
  let size = 1
  let depth = 1
  for (const part of parts) {
    size += part.size
    if (part.depth >= depth) depth = part.depth + 1
  }
  return { size, depth }
}

/** The measure of a variant: no payload is no level, and `Tag { … }` is one, the record's: the shorter spelling (spec §7). */
const variantMeasure = (args: readonly Value[]): Measure => {
  const [first] = args
  if (first === undefined) return NO_PAYLOAD
  return args.length === 1 && first.kind === "record" ? { size: first.size + 1, depth: first.depth } : measureOf(args)
}
const NO_PAYLOAD: Measure = { size: 1, depth: 0 }

/** An array, a record or a variant: its size is one plus those of its parts, its depth one more than the deepest part's (spec §7). */
abstract class Container extends Node {
  readonly size: number
  readonly depth: number
  /** `atMost`, once it is worked out: 0 before. Private, as a frozen value can still keep it, and equal values stay equal in every field. */
  #bound = 0
  constructor({ size, depth }: Measure) {
    super()
    this.size = size
    this.depth = depth
  }
  /** The value's parts. */
  protected abstract parts(): Iterable<Value>
  /** At least the characters of the canonical form, without those of the parts and the commas after them. */
  protected abstract ownAtMost(): number
  /** The characters of the canonical form. */
  protected abstract canonicalLength(): number
  private worstLength(): number {
    let length = this.ownAtMost()
    for (const p of this.parts()) length += (p as unknown as Node).atMost
    return length
  }
  get atMost(): number {
    return this.#bound || (this.#bound = this.worstLength())
  }
  get textLength(): number {
    return AFTER + remembered(this, () => this.canonicalLength())
  }
}

/** The characters of `parts` with a bracket on each side and commas between them. */
const listLength = (parts: Iterable<Value>, count: number): number => {
  let length = 1 + Math.max(count, 1)
  for (const p of parts) length += p.textLength - AFTER
  return length
}

class ArrayNode extends Container implements HArray {
  declare readonly kind: "array"
  declare readonly items: readonly Value[]
  constructor(items: readonly Value[], measure = measureOf(items)) {
    super(measure)
    this.kind = "array"
    this.items = items
  }
  protected parts(): Iterable<Value> {
    return this.items
  }
  protected ownAtMost(): number {
    return 2 + AFTER
  }
  protected canonicalLength(): number {
    return listLength(this.items, this.items.length)
  }
}

class RecordNode extends Container implements HRecord {
  declare readonly kind: "record"
  declare readonly fields: ReadonlyMap<string, Value>
  declare readonly keySpans?: ReadonlyMap<string, readonly [start: number, end: number]>
  constructor(fields: ReadonlyMap<string, Value>, measure = measureOf(fields.values())) {
    super(measure)
    this.kind = "record"
    this.fields = fields
  }
  protected parts(): Iterable<Value> {
    return this.fields.values()
  }
  protected ownAtMost(): number {
    let length = 2 + AFTER
    for (const key of this.fields.keys()) length += ESCAPED * key.length + 3
    return length
  }
  protected canonicalLength(): number {
    let length = listLength(this.fields.values(), this.fields.size)
    for (const key of this.fields.keys()) length += 1 + (BARE_KEY.test(key) ? key.length : quotedLength(key))
    return length
  }
}

class VariantNode extends Container implements HVariant {
  declare readonly kind: "variant"
  declare readonly tag: string
  declare readonly args: readonly Value[]
  constructor(tag: string, args: readonly Value[], measure = variantMeasure(args)) {
    super(measure)
    this.kind = "variant"
    this.tag = tag
    this.args = args
  }
  protected parts(): Iterable<Value> {
    return this.args
  }
  protected ownAtMost(): number {
    return this.tag.length + 2 + AFTER
  }
  protected canonicalLength(): number {
    const { tag, args } = this
    const [first] = args
    return tag.length + (first === undefined ? 0 : args.length === 1 && first.kind === "record" ? first.textLength - AFTER : listLength(args, args.length))
  }
}

/**
 * Whether `x` is a value: one the constructors built or a reader read (not
 * an object that only looks like one). A value of another copy of this
 * package, or one passed through `structuredClone`, is not.
 */
export const isValue = (x: unknown): x is Value => x instanceof Node

/** Whether `v` is a container (spec §7): an array, a record, or a variant with a payload. */
export const isContainer = (v: Value): v is HArray | HRecord | HVariant =>
  v.kind === "array" || v.kind === "record" || (v.kind === "variant" && v.args.length > 0)

// ── the constructors (spec §11, "Values built in code") ──────
// These throw HausEncodeError; the `Value` namespace below gives Results. Each is made for limits (spec §7.2),
// the default ones for the constructors exported.

const NO_ARGS: readonly Value[] = Object.freeze([])

const rejected = (reason: string, code: ErrorCode): never => {
  throw new HausEncodeError(reason, [], code)
}

/** A value built here, within the text limit (spec §7.2, "Length"), and frozen, so that plain assignment can't change it. */
const sealed = <V extends Value>(v: V, { maxTextLength }: Limits): V => {
  if (longerWritten(v, maxTextLength)) rejected(`the value is longer than ${maxTextLength} characters written out`, "text-too-long")
  return Object.freeze(v)
}

/** Text with a UTF-8 form: a string without an unpaired surrogate (spec §4), else `cannot-encode`. */
const text = (s: unknown, what: "string" | "key"): string => {
  if (typeof s !== "string") return rejected(`a ${what} must be a string, not ${typeof s}`, "cannot-encode")
  if (unpairedSurrogate(s) >= 0) return rejected(`a ${what} with an unpaired surrogate, which has no UTF-8 form`, "cannot-encode")
  return s
}

/** Something where a value belongs that isn't one (an object that only looks like one is none): `cannot-encode`. */
const notAValue = (where: string): never => rejected(`${where} is not a haus value (build one with the Value constructors)`, "cannot-encode")

/** A part given to a container: a value, or a Result of building one (its failure is the container's). */
export type Part<V extends Value = Value> = V | Result<V, HausEncodeError>

/** The value of a part: a failed Result's error is thrown, as the container's. */
const partValue = (p: unknown, where: string): Value => {
  if (isValue(p)) return p
  if (Result.isResult(p)) {
    if (p._tag === "Failure") throw p.failure
    if (isValue(p.success)) return p.success
  }
  return notAValue(where)
}

/** `items` copied and frozen, each a value. */
const values = (items: Iterable<Part>, what: "item" | "argument"): readonly Value[] => {
  if (typeof items !== "object" || items === null || !(Symbol.iterator in items)) return rejected(`the ${what}s must be an array or another iterable`, "cannot-encode")
  return Object.freeze(Array.from(items, (x, i) => partValue(x, `${what} ${i}`)))
}

/** A container built here, within the depth and text limits (spec §7). */
const within = <V extends HArray | HRecord | HVariant>(v: V, limits: Limits): V => {
  if (v.depth > limits.maxDepth) rejected(`value nested deeper than ${limits.maxDepth} levels`, "nesting-too-deep")
  return sealed(v, limits)
}

/**
 * A number (spec §2), from the text of a number literal in any spelling,
 * normalized as the parser normalizes it: `num("1E+05").text` is "1e5",
 * `num("0xFF").text` "255", `num("1_000")` "1000". A JS number or bigint is
 * taken by its text (`num(1)`, `num(10n ** 30n)`). Text that isn't one
 * number literal (`"01"`, `"NaN"`, `""`, `" 1"`) is `invalid-number`; one
 * beyond the number limits, on its normalized literal, `number-too-long` or
 * `exponent-too-large` (spec §7). Throws HausEncodeError.
 */
const numWithin = (limits: Limits) => (literal: string | number | bigint): HNumber => {
  const source = typeof literal === "number" || typeof literal === "bigint" ? String(literal) : literal
  if (typeof source !== "string") return rejected(`the text of a number must be a string, not ${typeof literal}`, "cannot-encode")
  const certain = literalLimitIssue(source, limits)
  if (certain !== undefined) rejected(certain.reason, certain.code)
  const normalized = canonicalNumber(source) ?? rejected(`'${quoteText(source)}' is not a number literal`, "invalid-number")
  const issue = numberLimitIssue(normalized, limits)
  if (issue !== undefined) rejected(issue.reason, issue.code)
  return sealed(new NumberNode(normalized), limits)
}
export const num = numWithin(DEFAULT_LIMITS)

/** A string. One with an unpaired surrogate has no UTF-8 form (spec §4): `cannot-encode`. Throws HausEncodeError. */
const strWithin = (limits: Limits) => (s: string): HString => sealed(new StringNode(text(s, "string")), limits)
export const str = strWithin(DEFAULT_LIMITS)

/**
 * A byte string, `x"0b34ff"`: a copy of `data`, so changing `data` later
 * doesn't change the value. Anything but a Uint8Array is `cannot-encode`.
 * Throws HausEncodeError.
 */
const bytesWithin = (limits: Limits) => (data: Uint8Array): HBytes => {
  if (!(data instanceof Uint8Array)) return rejected("a byte string must be a Uint8Array", "cannot-encode")
  return sealed(new BytesNode(new Uint8Array(data)), limits)
}
export const bytes = bytesWithin(DEFAULT_LIMITS)

/** An array of values, copied (and frozen). An item that isn't a value is `cannot-encode`. Throws HausEncodeError. */
const arrWithin = (limits: Limits) => (items: Iterable<Part>): HArray => within(new ArrayNode(values(items, "item")), limits)
export const arr = arrWithin(DEFAULT_LIMITS)

/**
 * A record, its fields in the order given: a `Map`, `[key, value]` pairs or
 * a plain object, copied. A key given twice is `duplicate-key`; a key with
 * an unpaired surrogate or a field that isn't a value is `cannot-encode`.
 * Throws HausEncodeError.
 *
 *   rec({ id: num("1"), name: str("Ada") })
 *   rec([["x-y", num("1")]])
 */
const recWithin = (limits: Limits) => (fields: Iterable<readonly [string, Part]> | Readonly<Record<string, Part>>): HRecord => {
  if (typeof fields !== "object" || fields === null) return rejected("the fields of a record must be a Map, [key, value] pairs or an object", "cannot-encode")
  const entries = Symbol.iterator in fields ? (fields as Iterable<readonly [string, Part]>) : Object.entries(fields)
  const out = new Map<string, Value>()
  for (const [k, v] of entries) {
    const key = text(k, "key")
    const value = partValue(v, `the field '${quoteText(key)}'`)
    // One lookup: a key seen before leaves the size as it was.
    const size = out.size
    out.set(key, value)
    if (out.size === size) rejected(`duplicate key '${quoteText(key)}'`, "duplicate-key")
  }
  return within(new RecordNode(out), limits)
}
export const rec = recWithin(DEFAULT_LIMITS)

/**
 * A variant: a tag (`[A-Z][A-Za-z0-9_]*`, spec §4) and its payload, none
 * (`variant("None")`), one record (`variant("Circle", [rec({ r: num("1") })])`,
 * written `Circle { r: 1 }`) or positional arguments (`variant("Point",
 * [num("1"), num("2")])`). The arguments are copied (and frozen). A tag that
 * isn't one is `invalid-tag` (one with an unpaired surrogate too: the tag is
 * checked before it is encoded, spec §11); a tag that isn't a string, or an argument that isn't a
 * value, is `cannot-encode`. Throws HausEncodeError.
 */
const variantWithin = (limits: Limits) => (tag: string, args: Iterable<Part> = NO_ARGS): HVariant => {
  if (typeof tag !== "string") rejected(`a tag must be a string, not ${typeof tag}`, "cannot-encode")
  if (!TAG.test(tag)) rejected(`the tag '${quoteText(tag)}' is not [A-Z][A-Za-z0-9_]*`, "invalid-tag")
  const parts = args === NO_ARGS ? NO_ARGS : values(args, "argument")
  return parts.length === 0 ? sealed(new VariantNode(tag, NO_ARGS), limits) : within(new VariantNode(tag, parts), limits)
}
export const variant = variantWithin(DEFAULT_LIMITS)

const isEncodeError = (e: unknown): e is HausEncodeError => e instanceof HausEncodeError

/** The constructors of values built in code (spec §11), each giving a Result. */
export interface ValueConstructors {
  /** A number from a literal in any spelling (normalized), or a JS number or bigint by its text. */
  readonly number: (literal: string | number | bigint) => Result<HNumber, HausEncodeError>
  /** A string. */
  readonly string: (s: string) => Result<HString, HausEncodeError>
  /** A byte string, a copy of `data`. */
  readonly bytes: (data: Uint8Array) => Result<HBytes, HausEncodeError>
  /** An array. */
  readonly array: (items: Iterable<Part>) => Result<HArray, HausEncodeError>
  /** A record, from a Map, `[key, value]` pairs or a plain object. */
  readonly record: (fields: Iterable<readonly [string, Part]> | Readonly<Record<string, Part>>) => Result<HRecord, HausEncodeError>
  /** A variant: a tag and its arguments (one record for `Tag { … }`). */
  readonly variant: (tag: string, args?: Iterable<Part>) => Result<HVariant, HausEncodeError>
}

const constructors = (limits: Limits): ValueConstructors => {
  const [num, str, bytes, arr, rec, variant] = [numWithin(limits), strWithin(limits), bytesWithin(limits), arrWithin(limits), recWithin(limits), variantWithin(limits)]
  return {
    number: (literal) => attempt(() => num(literal), isEncodeError),
    string: (s) => attempt(() => str(s), isEncodeError),
    bytes: (data) => attempt(() => bytes(data), isEncodeError),
    array: (items) => attempt(() => arr(items), isEncodeError),
    record: (fields) => attempt(() => rec(fields), isEncodeError),
    variant: (tag, args) => attempt(() => variant(tag, args), isEncodeError),
  }
}

/**
 * The constructors of values built in code (spec §11), each giving a Result:
 * the value, or the mistake with its code (spec §17). Children may be values
 * or the Results of building them; the first failure is the container's.
 *
 *   Value.record({ id: Value.number(1), status: Value.variant("Paid") })   // Result<HRecord, HausEncodeError>
 *   Value.number("0xFF")      // Success: 255
 *   Value.variant("lower")    // Failure: invalid-tag
 */
export const Value = Object.freeze({
  ...constructors(DEFAULT_LIMITS),
  /**
   * The constructors with other limits than the default ones (spec §7.2), for values that readers with those limits
   * accept. A part keeps the limits it was built with. A `maxDepth` above MAX_SUPPORTED_DEPTH is a RangeError.
   *
   *   const Large = Value.withLimits({ maxNumberLength: 5000 })
   *   Large.number("1".repeat(2000))   // Success
   */
  withLimits: (limits: Partial<Limits>): ValueConstructors => Object.freeze(constructors(withDefaults(limits))),
  /** Whether `x` is a value built by these constructors or read by a reader. */
  is: isValue,
})

// ── for the readers: values already checked ──────────────────
// Not exported from the package. The parser, the JSON readers and the
// encoders build values from what they have read and checked, so they skip
// the constructors' checks and copies; sizes and depths are recorded all the
// same: those given (`measure`, by the parser, which counts as it reads), or
// those worked out from the parts.

export const uncheckedNum = (normalized: string): HNumber => new NumberNode(normalized)
export const uncheckedStr = (s: string): HString => new StringNode(s)
export const uncheckedBytes = (data: Uint8Array): HBytes => new BytesNode(data)
export const uncheckedArr = (items: readonly Value[], measure?: Measure): HArray => new ArrayNode(items, measure)
export const uncheckedVariant = (tag: string, args: readonly Value[] = NO_ARGS, measure?: Measure): HVariant => new VariantNode(tag, args, measure)
export const uncheckedRec = (fields: ReadonlyMap<string, Value>, keySpans?: ReadonlyMap<string, readonly [number, number]>, measure?: Measure): HRecord => {
  const r = new RecordNode(fields, measure)
  if (keySpans !== undefined) (r as { keySpans?: typeof keySpans }).keySpans = keySpans
  return r
}
