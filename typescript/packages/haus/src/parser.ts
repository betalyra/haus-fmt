/**
 * The generic parser: `readValue` builds the `Value` tree from the `Reader`
 * (reader.ts), which is the one parser of the format. What it reads is
 * checked as it is read, so it builds values without the constructors'
 * checks (value.ts). `Parser` keeps the
 * entry points the rest of the package uses (whole files, stream items,
 * values inside schema files, number literals). Also the limits (spec §7).
 */
import { codePoints, unpairedSurrogate } from "./chars.js"
import { checkWellFormed, HausSyntaxError, limitsError, locate, START, type Origin } from "./errors.js"
import { ARGS, ARRAY, BYTES, CLOSE_ARGS, CLOSE_ARRAY, DEFAULT_LIMITS, NUMBER, PAYLOAD_RECORD, Reader, RECORD, STRING, type Limits } from "./reader.js"
import { uncheckedArr, uncheckedBytes, uncheckedNum, uncheckedRec, uncheckedStr, uncheckedVariant, type HRecord, type Measure, type Value } from "./value.js"

export { DEFAULT_LIMITS, longerThan, MAX_DEPTH, maxHexDigits, Reader, type Limits } from "./reader.js"

/**
 * The deepest nesting this binding supports (spec §7): 512 levels. The
 * parser, the schema decoders and encoders and the JSON mappings recurse, one
 * call (or a few) per level, so a `maxDepth` above this is rejected with a
 * RangeError when the limits are given, instead of overflowing the stack on
 * deep input. Measured to fit Node's default stack with room to spare (the
 * shallowest path, encoding with a schema, overflows near 750 levels).
 * Formatting, the canonical form and hashing don't recurse: any depth works.
 * The stack it needs at this depth: STACK_NEEDED_MB. JavaScript can't set
 * the stack it runs on, so on a smaller one (a worker thread's) a path that
 * runs out of stack before the depth limit fails with `nesting-too-deep`,
 * never with the engine's RangeError (spec §7).
 */
export const MAX_SUPPORTED_DEPTH = 512

/**
 * The stack, in MiB, that every path needs at MAX_SUPPORTED_DEPTH (spec §7),
 * as a worker thread's `resourceLimits.stackSizeMb` (of which Node keeps
 * 192 KiB for native code): measured with V8's interpreter frames, called
 * from 200 frames deep (test/stack.test.ts). The main thread's stack (about
 * 1 MiB of JavaScript stack) is enough. A worker with a smaller stack can
 * overflow on deep input: give it this much, or lower `maxDepth`. At
 * 512 KiB (Node: `stackSizeMb: 0.5`), every path works up to 128 levels;
 * at 1 MiB, up to 256 (the default limit).
 */
export const STACK_NEEDED_MB = 1.5

/**
 * Why `limits` can't be used, or undefined if they can: a `maxDepth` that
 * isn't a whole number from 0 to `max` (MAX_SUPPORTED_DEPTH; for JSON
 * nesting, `jsonDepth(MAX_SUPPORTED_DEPTH)`). The message names the maximum.
 */
export const limitsIssue = (limits: { readonly maxDepth?: number | undefined }, max: number = MAX_SUPPORTED_DEPTH, what = "nesting"): string | undefined => {
  const depth = limits.maxDepth
  if (depth === undefined || (Number.isInteger(depth) && depth >= 0 && depth <= max)) return undefined
  return depth > max
    ? `maxDepth ${depth} is above ${max}, the deepest ${what} this binding supports (spec §7)`
    : `maxDepth must be a whole number from 0 to ${max}, not ${depth}`
}

/** Throw a RangeError if `limits` can't be used (see `limitsIssue`). */
export const checkLimits = (limits: { readonly maxDepth?: number | undefined }, max?: number, what?: string): void => {
  const issue = limitsIssue(limits, max, what)
  if (issue !== undefined) throw limitsError(issue)
}

/**
 * `limits` with DEFAULT_LIMITS for the ones not given (an `undefined` field
 * counts as not given). Throws a RangeError for a `maxDepth` above
 * MAX_SUPPORTED_DEPTH (see `limitsIssue`).
 */
export const withDefaults = (limits: Partial<Limits>): Limits => {
  checkLimits(limits)
  return {
    maxDepth: limits.maxDepth ?? DEFAULT_LIMITS.maxDepth,
    maxNumberLength: limits.maxNumberLength ?? DEFAULT_LIMITS.maxNumberLength,
    maxExponent: limits.maxExponent ?? DEFAULT_LIMITS.maxExponent,
    maxTextLength: limits.maxTextLength ?? DEFAULT_LIMITS.maxTextLength,
  }
}

/**
 * A text given as a string, before it is parsed (spec §7.2): at most
 * `maxTextLength` characters, a byte order mark at its start not counted, else
 * `text-too-long` at its first one; and no unpaired surrogate, which has no
 * UTF-8 form: `invalid-utf8` at the first, unless more characters than the
 * limit stand before it.
 */
export const checkText = (text: string, { maxTextLength }: Pick<Limits, "maxTextLength">, origin: Origin = START): void => {
  const start = origin.offset === 0 && text.charCodeAt(0) === 0xfeff ? 1 : 0
  if (text.length - start > maxTextLength) {
    const unpaired = unpairedSurrogate(text)
    if (codePoints(unpaired < 0 ? text : text.slice(0, unpaired)) - start > maxTextLength) throw textTooLong(maxTextLength, locate(text, start, origin))
  }
  checkWellFormed(text, origin)
}

export const textTooLong = (max: number, at: Origin): HausSyntaxError =>
  new HausSyntaxError(`text longer than ${max} characters`, at.offset, at.line, at.column, "text-too-long")

// ── the Value tree ───────────────────────────────────────────

/** The value at the reader's position, as a `Value` tree (with `start`/`end` when the reader records locations). */
export const readValue = (r: Reader): Value => {
  if (!r.locations) return readAt(r)
  const start = r.pos
  const v = readAt(r)
  return Object.assign(v, { start, end: r.pos })
}

const readAt = (r: Reader): Value => {
  const kind = r.next()
  r.height = 0
  switch (kind) {
    case RECORD: return readRecord(r)
    case ARRAY: return readArray(r)
    case STRING: return uncheckedStr(r.string())
    case NUMBER: return uncheckedNum(r.number())
    case BYTES: return uncheckedBytes(r.bytes())
    default: return readVariantAfter(r, r.tag())
  }
}

/**
 * The measure (value.ts) of the container just read: the reader has counted
 * its values since `before`, and `parts` is the height of its highest part.
 * The container's own height is the one of the value read last now.
 */
const measured = (r: Reader, before: number, parts: number): Measure => {
  r.height = parts + 1
  return { size: r.valueCount - before, depth: parts + 1 }
}

/** At `{` (counted): the record, its fields in source order. */
const readRecord = (r: Reader): HRecord => {
  const before = r.valueCount - 1
  let height = 0
  r.openRecord()
  const fields = new Map<string, Value>()
  const keySpans = r.locations ? new Map<string, readonly [number, number]>() : undefined
  // A key seen before is a duplicate, reported at the key before its value is read (spec §8).
  for (let key = r.key(fields); key !== undefined; key = r.key(fields)) {
    keySpans?.set(key, [r.keyStart, r.keyEnd])
    fields.set(key, readValue(r))
    if (r.height > height) height = r.height
    r.endField()
  }
  return uncheckedRec(fields, keySpans, measured(r, before, height))
}

/** At `[` (counted): the array. */
const readArray = (r: Reader): Value => {
  const before = r.valueCount - 1
  let height = 0
  r.openList()
  const items: Value[] = []
  while (r.more(CLOSE_ARRAY)) {
    items.push(readValue(r))
    if (r.height > height) height = r.height
    r.endItem(CLOSE_ARRAY)
  }
  return uncheckedArr(items, measured(r, before, height))
}

/** After the tag (`r.tag()`) of a variant (counted): its payload, and the variant. */
export const readVariantAfter = (r: Reader, tag: string): Value => {
  switch (r.payload(tag)) {
    case ARGS: {
      const before = r.valueCount - 1
      let height = 0
      const args: Value[] = []
      do {
        args.push(readValue(r))
        if (r.height > height) height = r.height
        r.endItem(CLOSE_ARGS)
      } while (r.more(CLOSE_ARGS))
      // `Tag({ … })` is `Tag { … }` written longer: its height is the record's (spec §7).
      if (args.length === 1 && args[0]!.kind === "record") height--
      return uncheckedVariant(tag, args, measured(r, before, height))
    }
    case PAYLOAD_RECORD:
      return uncheckedVariant(tag, [readValue(r)])
    default:
      return uncheckedVariant(tag)
  }
}

/**
 * The parser's entry points over one complete piece of text. The streaming
 * reader cuts the input into pieces holding one value each; `parseAll`
 * runs over a whole file.
 */
export class Parser {
  private readonly r: Reader

  constructor(
    src: string,
    origin: Origin = START,
    limits: Limits = DEFAULT_LIMITS,
    /** Record source positions on every value (for editor tooling). */
    locations = false,
  ) {
    this.r = new Reader(src, origin, limits, locations)
  }

  /** With locations: [start, end) of every comment, in source order. */
  get comments(): [number, number][] {
    return this.r.comments
  }

  /**
   * The values read so far, nested ones included: a record payload `Tag { … }`
   * is a value of its own. For a single value, the size of its tree.
   */
  get valueCount(): number {
    return this.r.valueCount
  }

  /** A whole file: zero or more comma-separated values. */
  parseSequence(): Value[] {
    const r = this.r
    const out: Value[] = []
    r.begin()
    if (!r.atEnd()) {
      do out.push(r.guarded(() => readValue(r)))
      while (r.nextTop())
    }
    return out
  }

  /** Current UTF-16 offset in the source text. */
  get pos(): number {
    return this.r.pos
  }

  /**
   * The values of `parseSequence`, one at a time: each is given only once its
   * trailing `,` (or end of text) has been verified, before the trivia and
   * value of the next item are read (a stream checked item by item, spec §14).
   */
  *sequence(): Generator<Value, void, undefined> {
    const r = this.r
    r.begin()
    while (!r.atEnd()) {
      const value = r.guarded(() => readValue(r))
      const more = r.endTop()
      yield value
      if (!more) return
      r.skipSpacesAndComments()
    }
  }

  /**
   * Exactly one value surrounded by trivia, optionally followed by the ',' that
   * ends the text (used by the stream reader, which passes each item with its
   * comma). Fails as parseSequence fails on the same text: an empty item is
   * "expected a value, found ','", as in the whole text.
   */
  parseSingle(): Value {
    const r = this.r
    r.begin()
    const v = r.guarded(() => readValue(r))
    r.endSingle()
    return v
  }

  /**
   * One value starting exactly at `start` (no trivia before it), for values
   * inside other text, such as the arguments of a schema file's attributes.
   * Returns the value and the offset just after it.
   */
  valueAt(start: number): { readonly value: Value; readonly end: number } {
    this.r.pos = start
    const value = this.r.guarded(() => readValue(this.r))
    return { value, end: this.r.pos }
  }

  /** The whole text as one number literal, without trivia around it: its normalized text (spec §2). */
  parseNumberLiteral(): string {
    return this.r.numberLiteral()
  }

  /**
   * Whitespace and comments from `start`, as between values: the offset after
   * them. Schema files have the same (spec §14); a `/` that starts no comment
   * is left for the caller.
   */
  triviaEnd(start: number): number {
    return this.r.triviaEnd(start)
  }

  /** The `"…"` string at `start`, with the offset after it (spec §4): schema files' quoted keys (§14). */
  basicStringAt(start: number): { readonly value: string; readonly end: number } {
    return this.r.basicStringAt(start)
  }
}
