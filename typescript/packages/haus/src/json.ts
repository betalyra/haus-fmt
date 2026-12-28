/**
 * JSON (spec §16): a strict I-JSON reader that keeps every number exactly as
 * written, a writer, and the two forms that need no schema:
 *
 *   importJson('{"total": 19.90, "ok": true}')   // any JSON read as haus (§16.1): { total: 19.90, ok: True }
 *   toHausJson(value)                            // self-describing JSON (§16.2): {"_haus":1,"_value":{"_rec":{"total":{"_num":"19.90"}}}}
 *   fromHausJson(text)                           // and back, to an equal value
 *
 * Schema-based JSON with a schema type (§16.3) is in json-schema-based.ts,
 * and in `h.toJson` / `h.fromJson` for schemas.
 */
import { codePoints, hex4, isBidiControl, quoteText, TAG } from "./chars.js"
import { decodeTooDeep, encodeTooDeep, errorCode, guardStack, HausDecodeError, HausEncodeError, HausSyntaxError, locate, START, type ErrorCode, type ErrorDetails, type Origin, type Path, type Position, type Problem, type ValueDecodeError } from "./errors.js"
import { toHex } from "./format.js"
import { isNormalizedNumber, numberLimitIssue } from "./number.js"
import { defineOwn } from "./own.js"
import { checkLimits, checkText, DEFAULT_LIMITS, MAX_DEPTH, MAX_SUPPORTED_DEPTH, withDefaults, type Limits } from "./parser.js"
import { texts, type ChunkSource } from "./stream.js"
import { isContainer, uncheckedArr, uncheckedBytes, uncheckedNum, uncheckedRec, uncheckedStr, uncheckedVariant, type Value } from "./value.js"
import { checkUnchanged } from "./written.js"

// ── the JSON data model ──────────────────────────────────────

/**
 * A JSON number, exactly as written (`"19.90"`, `"1E+05"`): never rounded
 * through a binary float. `JSON.stringify` writes it exactly where the engine
 * has `JSON.rawJSON`; `stringifyJson` always does.
 */
export class JsonNumber {
  constructor(
    /** The literal, in JSON's number syntax. */
    readonly text: string,
  ) {}

  toJSON(): unknown {
    const raw = (JSON as { readonly rawJSON?: (text: string) => unknown }).rawJSON
    if (raw === undefined) throw new Error("JsonNumber: this engine has no JSON.rawJSON; write the JSON with stringifyJson")
    return raw(this.text)
  }
}

/**
 * A JSON value. Objects have own properties only (a member named
 * `__proto__` is data), arrays are arrays, numbers are `JsonNumber`s.
 */
export type Json = null | boolean | string | JsonNumber | readonly Json[] | JsonObject

export interface JsonObject {
  readonly [key: string]: Json
}

/** Whether `j` is a JSON object (not null, an array or a number). */
export const isJsonObject = (j: Json): j is JsonObject => typeof j === "object" && j !== null && !Array.isArray(j) && !(j instanceof JsonNumber)

/** An object with these members, in this order. A member named `__proto__` is an own property, never the prototype. */
export const jsonObject = (entries: Iterable<readonly [string, Json]>): JsonObject => {
  const out = Object.create(null) as Record<string, Json>
  for (const [k, v] of entries) defineOwn(out, k, v)
  return out
}

/**
 * Whether two JSON values are the same data (spec §16): member order and
 * whitespace don't matter, numbers compare by their text.
 */
export const equalsJson = (a: Json, b: Json): boolean => {
  // The pairs still to compare: JSON can be nested deeper than the stack is.
  const left: (readonly [Json, Json])[] = [[a, b]]
  for (let pair = left.pop(); pair !== undefined; pair = left.pop()) {
    const [x, y] = pair
    if (x === null || typeof x !== "object" || y === null || typeof y !== "object") {
      if (x !== y) return false
    } else if (x instanceof JsonNumber || y instanceof JsonNumber) {
      if (!(x instanceof JsonNumber && y instanceof JsonNumber && x.text === y.text)) return false
    } else if (Array.isArray(x) || Array.isArray(y)) {
      if (!(Array.isArray(x) && Array.isArray(y)) || x.length !== y.length) return false
      for (let i = 0; i < x.length; i++) left.push([x[i] as Json, y[i] as Json])
    } else {
      const [p, q] = [x as JsonObject, y as JsonObject]
      const keys = Object.keys(p)
      if (keys.length !== Object.keys(q).length) return false
      for (const k of keys) {
        if (!Object.hasOwn(q, k)) return false
        left.push([p[k]!, q[k]!])
      }
    }
  }
  return true
}

// ── reading ──────────────────────────────────────────────────

/** A JSON number literal (RFC 8259). */
const JSON_NUMBER = /-?(?:0|[1-9]\d*)(?:\.\d+)?(?:[eE][+-]?\d+)?/y
/** The start of a number's fraction or exponent. */
const NUMBER_PART = /\.|[eE][+-]?/y
const WHOLE_JSON_NUMBER = /^-?(?:0|[1-9]\d*)(?:\.\d+)?(?:[eE][+-]?\d+)?$/

/** Whether `text` is one JSON number literal. */
export const isJsonNumber = (text: string): boolean => WHOLE_JSON_NUMBER.test(text)

/** Why a JSON number literal is beyond the limits of §7 (its length, its exponent), or undefined. */
export const jsonNumberIssue = (text: string, limits: Limits): Problem | undefined => {
  if (text.length > limits.maxNumberLength) return { code: "number-too-long", reason: `number literal longer than ${limits.maxNumberLength} characters` }
  const exponent = /[eE][+-]?0*(\d+)$/.exec(text)?.[1]
  if (exponent !== undefined && (exponent.length > 15 || Number(exponent) > limits.maxExponent)) return { code: "exponent-too-large", reason: `exponent larger than ${limits.maxExponent}` }
  return undefined
}

/** The normalized haus literal (spec §2) of a JSON number literal: `1E+05` → `1e5`, `1e-0` → `1e0`. */
export const normalizeJsonNumber = (text: string): string => {
  const m = /^(-?[\d.]+)(?:[eE]([+-]?)0*(\d+))?$/.exec(text)
  if (!m) throw new Error(`not a JSON number: ${text}`)
  const [, mantissa, sign, exponent] = m
  return exponent === undefined ? mantissa! : `${mantissa}e${sign === "-" && exponent !== "0" ? "-" : ""}${exponent}`
}

const short = (s: string) => `"${quoteText(s)}"`

/**
 * What JSON writers escape besides what JSON.stringify does (spec §16): DEL,
 * C1, the bidi controls, and the line and paragraph separators U+2028 and
 * U+2029. The self-describing reader rejects the first three raw (§4), but
 * accepts the separators.
 */
const DISPLAY_CONTROL = /[\u007f-\u009f\u202a-\u202e\u2066-\u2069\u2028\u2029]/
const DISPLAY_CONTROLS = new RegExp(DISPLAY_CONTROL.source, "g")

/**
 * Recursive descent over one JSON text (RFC 8259) restricted to I-JSON
 * (RFC 7493): no duplicate member names, no unpaired surrogates, and the
 * limits of spec §7 (nesting, number literals, string lengths). With
 * `rejectControls` (self-describing JSON, §16), also no raw DEL, C1 or bidi
 * controls in strings and member names.
 */
class Reader {
  private pos = 0
  /** Whether an array or object was opened. */
  private nested = false

  constructor(
    private readonly src: string,
    private readonly limits: Limits,
    private readonly origin: Origin,
    private readonly rejectControls: boolean,
  ) {}

  document(): Json {
    this.space()
    // The engine's stack overflow is `nesting-too-deep` where the reader got to (spec §7).
    const value = guardStack(() => this.value(0), (reason) => {
      const p = locate(this.src, this.pos, this.origin)
      return new HausSyntaxError(`JSON: ${reason}`, p.offset, p.line, p.column, "nesting-too-deep")
    }, () => this.nested)
    this.space()
    if (this.pos < this.src.length) this.fail("json-syntax", `unexpected ${this.found()} after the JSON value`, this.pos, { expected: "the end of the JSON text", found: this.found() })
    return value
  }

  /**
   * The offset of the value at `path` (a member's name, where the error is
   * about the member itself), or of the innermost one on the way to it. One
   * pass: what is not on the path is read and dropped.
   */
  offsetOf(path: Path, code: ErrorCode): number {
    this.space()
    for (let i = 0; ;) {
      const at = this.pos
      const step = path[i]
      const open = this.src[at]
      if (typeof step === "number" ? open !== "[" : typeof step === "string" ? open !== "{" : true) return at
      this.open(i)
      for (let n = 0; ; n++) {
        if (this.src[this.pos] === "]" || this.src[this.pos] === "}") return at
        const start = this.pos
        const name = open === "{" ? this.string() : n
        if (open === "{") {
          this.space()
          this.pos++ // the colon
          this.space()
        }
        if (name === step) {
          if (++i === path.length && (code === "unknown-field" || code === "unexpected-member")) return start
          break
        }
        this.value(i + 1)
        this.space()
        if (this.src[this.pos] === ",") this.pos++
        this.space()
      }
    }
  }

  private fail(code: ErrorCode, reason: string, at = this.pos, details?: ErrorDetails): never {
    const p = locate(this.src, at, this.origin)
    throw new HausSyntaxError(`JSON: ${reason}`, p.offset, p.line, p.column, code, details)
  }

  private found(at = this.pos): string {
    if (at >= this.src.length) return "end of input"
    const c = this.src.codePointAt(at)!
    return c < 0x20 ? `U+${hex4(c)}` : `'${quoteText(String.fromCodePoint(c))}'`
  }

  private space() {
    for (;;) {
      const c = this.src.charCodeAt(this.pos)
      if (c === 32 || c === 9 || c === 10 || c === 13) this.pos++
      else return
    }
  }

  private value(depth: number): Json {
    switch (this.src[this.pos]) {
      case "{":
        return this.object(depth)
      case "[":
        return this.array(depth)
      case '"':
        return this.string()
      case "t":
        return this.word("true", true)
      case "f":
        return this.word("false", false)
      case "n":
        return this.word("null", null)
      default:
        return this.number()
    }
  }

  private word<T extends Json>(word: string, value: T): T {
    if (!this.src.startsWith(word, this.pos)) this.fail("json-syntax", `unexpected ${this.found()}`, this.pos, { expected: "a JSON value", found: this.found() })
    this.pos += word.length
    return value
  }

  private number(): JsonNumber {
    JSON_NUMBER.lastIndex = this.pos
    const text = JSON_NUMBER.exec(this.src)?.[0]
    if (text === undefined) this.fail("json-syntax", `unexpected ${this.found()}`, this.pos, { expected: "a JSON value", found: this.found() })
    const issue = jsonNumberIssue(text, this.limits)
    if (issue !== undefined) this.fail(issue.code, issue.reason)
    const after = this.src[this.pos + text.length]
    // A fraction or an exponent begins but has no digit: the number breaks off, an error at its first character (spec §8).
    // After an exponent there is neither, and after a fraction no other: what follows is another token.
    if ((after === "." && !/[.eE]/.test(text)) || ((after === "e" || after === "E") && !/[eE]/.test(text))) {
      NUMBER_PART.lastIndex = this.pos + text.length
      NUMBER_PART.test(this.src)
      const found = this.found(NUMBER_PART.lastIndex)
      this.fail("json-syntax", `invalid number: expected a digit, found ${found}`, this.pos, { expected: "a digit", found })
    }
    this.pos += text.length
    return new JsonNumber(text)
  }

  private open(depth: number) {
    if (depth >= this.limits.maxDepth) this.fail("nesting-too-deep", `nesting deeper than ${this.limits.maxDepth} levels`)
    this.nested = true
    this.pos++
    this.space()
  }

  private array(depth: number): Json[] {
    this.open(depth)
    const out: Json[] = []
    if (this.src[this.pos] === "]") {
      this.pos++
      return out
    }
    for (;;) {
      this.space()
      out.push(this.value(depth + 1))
      this.space()
      const c = this.src[this.pos]
      if (c !== "," && c !== "]") this.fail("json-syntax", `expected ',' or ']', found ${this.found()}`, this.pos, { expected: "',' or ']'", found: this.found() })
      this.pos++
      if (c === "]") return out
    }
  }

  private object(depth: number): JsonObject {
    this.open(depth)
    const out = Object.create(null) as Record<string, Json>
    if (this.src[this.pos] === "}") {
      this.pos++
      return out
    }
    for (;;) {
      this.space()
      const at = this.pos
      if (this.src[this.pos] !== '"') this.fail("json-syntax", `expected a member name, found ${this.found()}`, this.pos, { expected: "a member name", found: this.found() })
      const key = this.string()
      // I-JSON: member names are unique. A hash lookup, so this stays linear.
      if (Object.hasOwn(out, key)) this.fail("duplicate-key", `duplicate member name ${short(key)}`, at)
      this.space()
      if (this.src[this.pos] !== ":") this.fail("json-syntax", `expected ':', found ${this.found()}`, this.pos, { expected: "':'", found: this.found() })
      this.pos++
      this.space()
      defineOwn(out, key, this.value(depth + 1))
      this.space()
      const c = this.src[this.pos]
      if (c !== "," && c !== "}") this.fail("json-syntax", `expected ',' or '}', found ${this.found()}`, this.pos, { expected: "',' or '}'", found: this.found() })
      this.pos++
      if (c === "}") return out
    }
  }

  private string(): string {
    const open = this.pos++
    let out = ""
    let start = this.pos
    for (;;) {
      if (this.pos >= this.src.length) this.fail("unterminated-string", "unterminated string", open)
      const c = this.src.charCodeAt(this.pos)
      if (c === 34) {
        out += this.src.slice(start, this.pos++)
        break
      }
      if (c === 92) {
        out += this.src.slice(start, this.pos)
        out += this.escape()
        start = this.pos
      } else if (c < 0x20) {
        this.fail("control-character", `raw control character U+${hex4(c)} in a string (write it as \\u${hex4(c)})`)
      } else if (this.rejectControls && (c === 0x7f || (c >= 0x80 && c <= 0x9f) || isBidiControl(c))) {
        // Self-describing JSON is written by haus tools only, which escape these (§16).
        if (isBidiControl(c)) this.fail("bidi-control", `raw bidi control U+${hex4(c)} in a string (write it as \\u${hex4(c)})`)
        this.fail("control-character", `raw control character U+${hex4(c)} in a string (write it as \\u${hex4(c)})`)
      } else if (c >= 0xd800 && c <= 0xdfff) {
        const d = this.src.charCodeAt(this.pos + 1)
        if (c > 0xdbff || !(d >= 0xdc00 && d <= 0xdfff)) this.fail("unpaired-surrogate", `unpaired surrogate U+${hex4(c)}`)
        this.pos += 2
      } else {
        this.pos++
      }
    }
    return out
  }

  /** The four hex digits of the `\u` escape at `at`. */
  private hex(at: number): number {
    const digits = this.src.slice(at + 2, at + 6)
    if (!/^[0-9A-Fa-f]{4}$/.test(digits)) this.fail("invalid-unicode-escape", "expected four hex digits after \\u", at)
    return parseInt(digits, 16)
  }

  private escape(): string {
    const at = this.pos
    const e = this.src[at + 1]
    this.pos += 2
    switch (e) {
      case '"': return '"'
      case "\\": return "\\"
      case "/": return "/"
      case "b": return "\b"
      case "f": return "\f"
      case "n": return "\n"
      case "r": return "\r"
      case "t": return "\t"
      case "u": {
        const hi = this.hex(at)
        this.pos = at + 6
        if (hi < 0xd800 || hi > 0xdfff) return String.fromCharCode(hi)
        // I-JSON: a surrogate escape must be half of a pair, high then low.
        if (hi <= 0xdbff && this.src.startsWith("\\u", this.pos)) {
          const lo = this.hex(this.pos)
          if (lo >= 0xdc00 && lo <= 0xdfff) {
            this.pos += 6
            return String.fromCharCode(hi, lo)
          }
        }
        return this.fail("unpaired-surrogate", `unpaired surrogate \\u${hex4(hi)}`, at)
      }
      default: {
        const after = this.src.codePointAt(at + 1)
        return this.fail("invalid-escape", `invalid escape \\${after === undefined ? "" : quoteText(String.fromCodePoint(after))}`, at)
      }
    }
  }
}

/**
 * Read one JSON text within `limits` (`maxDepth` counts JSON's arrays and
 * objects), starting at `origin`. `rejectControls`: raw DEL, C1 and bidi
 * controls in strings are errors, as in self-describing JSON (§16).
 */
export const readJson = (text: string, limits: Limits, origin: Origin = START, rejectControls = false): Json => {
  checkText(text, limits, origin)
  // A leading byte order mark is ignored, as in haus (spec §4).
  if (origin.offset === 0 && text.charCodeAt(0) === 0xfeff) return new Reader(text.slice(1), limits, { offset: 1, line: 1, column: 2 }, rejectControls).document()
  return new Reader(text, limits, origin, rejectControls).document()
}

/**
 * Where the error `code` at `path` is in the JSON text `text`, which starts
 * at `origin` and was read within `limits` (a haus value's): the place in the
 * JSON that `atJsonPlace` gives, as line and column, found after a failure
 * as `placeInText` finds one in haus text. Undefined when the text doesn't
 * lead there.
 */
export const placeInJson = (text: string, path: Path, code: ErrorCode, limits: Partial<Limits> = {}, origin: Origin = START): Position | undefined => {
  try {
    const skipped = origin.offset === 0 && text.charCodeAt(0) === 0xfeff ? 1 : 0
    const start = locate(text, skipped, origin)
    const json = text.slice(skipped)
    return locate(json, new Reader(json, jsonTextLimits(withDefaults(limits)), start, false).offsetOf(path, code), start)
  } catch {
    // The error is reported without a place, never replaced by one of looking for it.
    return undefined
  }
}

/**
 * Read one JSON text, strictly: RFC 8259 restricted to I-JSON (RFC 7493),
 * within the limits of spec §7 (`maxDepth` counts arrays and objects, at most
 * `hausJsonDepth(MAX_SUPPORTED_DEPTH)`, 2050). Numbers keep their exact text.
 * Throws HausSyntaxError, with line and column; a RangeError for a larger
 * `maxDepth`.
 */
export const parseJson = (text: string, limits: Partial<Limits> = {}): Json => readJson(text, withJsonDefaults(limits))

/** `withDefaults` for raw JSON, whose `maxDepth` counts JSON levels: at most `hausJsonDepth(MAX_SUPPORTED_DEPTH)`. */
const withJsonDefaults = (limits: Partial<Limits>): Limits => {
  const { maxDepth, ...rest } = limits
  checkLimits({ maxDepth }, hausJsonDepth(MAX_SUPPORTED_DEPTH), "JSON nesting")
  return { ...withDefaults(rest), maxDepth: maxDepth ?? MAX_DEPTH }
}

/**
 * How deeply schema-based JSON may nest to hold a value of `maxDepth` haus
 * levels (spec §16): it takes up to four JSON levels for one haus level
 * (`Tag { … }` of an unknown tag is `{"_tag": …, "_args": [{"_rec": {…}}]}`).
 * The haus value is then held to `maxDepth` itself.
 */
export const jsonDepth = (maxDepth: number): number => 4 * maxDepth + 1

/** How deeply self-describing JSON may nest for `maxDepth` haus levels: `jsonDepth`, and one more for the envelope. */
export const hausJsonDepth = (maxDepth: number): number => jsonDepth(maxDepth) + 1

/** `limits` for reading the schema-based JSON text of values within them (see `jsonDepth`). */
export const jsonTextLimits = (limits: Limits): Limits => ({ ...limits, maxDepth: jsonDepth(limits.maxDepth) })

/** `limits` for reading the self-describing JSON text of values within them (see `hausJsonDepth`). */
const hausJsonTextLimits = (limits: Limits): Limits => ({ ...limits, maxDepth: hausJsonDepth(limits.maxDepth) })




// ── writing ──────────────────────────────────────────────────

const LONE_SURROGATE = /\p{Cs}/u

const escapeControl = (c: string) => `\\u${c.charCodeAt(0).toString(16).padStart(4, "0")}`

/**
 * A JSON string literal, with DEL, C1, bidi controls, U+2028 and U+2029 escaped besides
 * what JSON escapes (spec §16), so it can't display differently from what it
 * holds. A string with an unpaired surrogate has none (I-JSON).
 */
const quoteJson = (s: string, path: () => Path): string => {
  if (LONE_SURROGATE.test(s)) throw new HausEncodeError("a string with an unpaired surrogate has no JSON form (I-JSON)", path(), "no-json-form")
  const quoted = JSON.stringify(s)
  return DISPLAY_CONTROL.test(quoted) ? quoted.replace(DISPLAY_CONTROLS, escapeControl) : quoted
}

/**
 * JSON text for a JSON value, compact (no whitespace). Numbers are written
 * exactly as their text; DEL, C1, bidi controls, U+2028 and U+2029 are escaped. Throws HausEncodeError for what isn't JSON or
 * I-JSON: a number that isn't a JSON literal, an unpaired surrogate, a cycle.
 * Iterative, with a stack of what is left to write, so any depth works.
 */
export const stringifyJson = (json: Json): string => {
  const out: string[] = []
  /** What is left to write: JSON values, text, and the end of a container (which leaves `open`). */
  type Work = { readonly json: Json } | { readonly text: string } | { readonly close: string; readonly container: object }
  const work: Work[] = [{ json }]
  /** The containers being written, to detect a cycle. */
  const open = new Set<object>()
  const enter = (container: object, close: string) => {
    if (open.has(container)) throw new HausEncodeError("JSON contains itself (cyclic)", [], "cyclic-value")
    open.add(container)
    work.push({ close, container })
  }
  while (work.length > 0) {
    const w = work.pop()!
    if ("text" in w) {
      out.push(w.text)
      continue
    }
    if ("close" in w) {
      out.push(w.close)
      open.delete(w.container)
      continue
    }
    const j = w.json
    if (j === null) out.push("null")
    else if (j === true || j === false) out.push(String(j))
    else if (typeof j === "string") out.push(quoteJson(j, () => []))
    else if (j instanceof JsonNumber) {
      if (!WHOLE_JSON_NUMBER.test(j.text)) throw new HausEncodeError(`not a JSON number: ${short(j.text)}`, [], "cannot-encode")
      out.push(j.text)
    } else if (Array.isArray(j)) {
      out.push("[")
      enter(j, "]")
      for (let i = j.length - 1; i >= 0; i--) {
        work.push({ json: j[i] as Json })
        if (i > 0) work.push({ text: "," })
      }
    } else if (typeof j === "object") {
      out.push("{")
      enter(j, "}")
      const keys = Object.keys(j)
      for (let i = keys.length - 1; i >= 0; i--) {
        work.push({ json: (j as JsonObject)[keys[i]!]! }, { text: `${i > 0 ? "," : ""}${quoteJson(keys[i]!, () => [])}:` })
      }
    } else {
      throw new HausEncodeError(`not a JSON value: ${typeof j}`, [], "cannot-encode")
    }
  }
  return out.join("")
}

// ── places, for errors ───────────────────────────────────────

/** Where a conversion is: linked to its parent, and turned into a Path only for an error. */
export class Place {
  private constructor(
    private readonly parent: Place | undefined,
    private readonly key: string | number | undefined,
  ) {}

  static root(key?: string | number): Place {
    return new Place(undefined, key)
  }

  child(key: string | number): Place {
    return new Place(this, key)
  }

  path(): Path {
    const out: (string | number)[] = []
    for (let p: Place | undefined = this; p; p = p.parent) if (p.key !== undefined) out.push(p.key)
    return out.reverse()
  }
}

/** The part of `v` one step of a haus path names (spec §15): an item, a field, an argument, a record case's field. */
const stepInto = (v: Value, step: string | number): Value | undefined => {
  if (v.kind === "array") return typeof step === "number" ? v.items[step] : undefined
  if (v.kind === "record") return typeof step === "string" ? v.fields.get(step) : undefined
  if (v.kind !== "variant") return undefined
  if (typeof step === "number") return v.args[step]
  const [payload] = v.args
  return v.args.length === 1 && payload?.kind === "record" ? payload.fields.get(step) : undefined
}

/**
 * Where each value read from JSON is in the JSON (spec §16.3 "Places"). A
 * reader given one notes the place of every value it makes; `locate` then
 * turns the place of an error found later in the haus value (a range, a
 * std/time text, a codec), a path in the value, into its place in the JSON.
 */
export class JsonPlaces {
  private readonly places = new WeakMap<Value, Place>()

  /** `v`, noted at `place` unless it has a place already (a Maybe's `Some(x)` written as `x` shares x's place). */
  note<V extends Value>(v: V, place: Place): V {
    if (!this.places.has(v)) this.places.set(v, place)
    return v
  }

  /** The place in the JSON of the part of `value` at the haus path `path`: the deepest of its values on the way that has one. */
  locate(value: Value, path: Path): Path {
    let best = this.places.get(value)
    let v: Value | undefined = value
    for (const step of path) {
      v = stepInto(v, step)
      if (v === undefined) break
      best = this.places.get(v) ?? best
    }
    return best?.path() ?? [...path]
  }
}

/**
 * `e`, an error decoding a value read from JSON, at its place in the JSON:
 * `read` reads the JSON again, noting places (reading is deterministic, so
 * nothing is noted while the value decodes without an error). `skip` steps
 * of `e`'s path come before the value's own (a JSON Lines line's index),
 * and the value's places start with them already.
 */
export const atJsonPlace = <E>(e: ValueDecodeError<E>, read: (places: JsonPlaces) => Value, skip = 0): ValueDecodeError<E> => {
  const places = new JsonPlaces()
  return e.at(places.locate(read(places), e.path.slice(skip)))
}

/** A short description of a JSON value, for errors. */
export const describeJson = (j: Json): string =>
  j === null ? "null"
  : typeof j === "boolean" ? String(j)
  : typeof j === "string" ? `the string ${short(j)}`
  : j instanceof JsonNumber ? `the number ${quoteText(j.text)}`
  : Array.isArray(j) ? "an array"
  : "an object"

/** A JSON number as a haus number (its normalized literal), checked against the limits. */
export const numberOfJson = (n: JsonNumber, limits: Limits, place: Place) => {
  if (!WHOLE_JSON_NUMBER.test(n.text)) throw new HausDecodeError(`not a JSON number: ${short(n.text)}`, place.path(), "invalid-number")
  const issue = jsonNumberIssue(n.text, limits)
  if (issue !== undefined) throw new HausDecodeError(issue.reason, place.path(), issue.code)
  return uncheckedNum(normalizeJsonNumber(n.text))
}

/** A JSON string as a haus string. */
export const stringOfJson = (s: string, place: Place) => {
  if (LONE_SURROGATE.test(s)) throw new HausDecodeError("a string with an unpaired surrogate", place.path(), "unpaired-surrogate")
  return uncheckedStr(s)
}

// ── §16.1: JSON import ───────────────────────────────────────

/** JSON as a haus value (spec §16.1): objects → records, `true`/`false` → `True`/`False`, `null` → `None`, numbers exact. */
const imported = (j: Json, limits: Limits, depth: number, place: Place, places?: JsonPlaces): Value => {
  const v = importedHere(j, limits, depth, place, places)
  return places ? places.note(v, place) : v
}

/** Whether a JSON value holds others: an array or an object. */
export const isNested = (j: Json): boolean => Array.isArray(j) || isJsonObject(j)

const importedHere = (j: Json, limits: Limits, depth: number, place: Place, places: JsonPlaces | undefined): Value => {
  if (j === null) return uncheckedVariant("None")
  if (j === true || j === false) return uncheckedVariant(j ? "True" : "False")
  if (typeof j === "string") return stringOfJson(j, place)
  if (j instanceof JsonNumber) return numberOfJson(j, limits, place)
  if (depth >= limits.maxDepth) throw new HausDecodeError(`nesting deeper than ${limits.maxDepth} levels`, place.path(), "nesting-too-deep")
  if (Array.isArray(j)) return uncheckedArr(j.map((x, i) => imported(x, limits, depth + 1, place.child(i), places)))
  if (typeof j !== "object") throw new HausDecodeError(`not a JSON value: ${typeof j}`, place.path(), "type-mismatch")
  return uncheckedRec(new Map(Object.keys(j).map((k) => [k, imported((j as JsonObject)[k]!, limits, depth + 1, place.child(k), places)])))
}

/**
 * JSON imported as a haus value (§16.1), from a place inside a larger
 * conversion. The engine's stack overflow is `nesting-too-deep` at `place` (spec §7).
 */
export const importedValue = (j: Json, limits: Limits, place: Place, places?: JsonPlaces): Value =>
  guardStack(() => imported(j, limits, 0, place, places), decodeTooDeep(place.path()), () => isNested(j))

/**
 * Import JSON text as a haus value, without a schema (spec §16.1): an object
 * as a record, an array as an array, a string as a string, a number as a
 * number with its literal normalized (`1E+05` → `1e5`, `19.90` stays
 * `19.90`), `true`/`false` as `True`/`False` and `null` as `None`. Nothing
 * in the data is special: `{"_tag": "Circle"}` is a record. It only reads.
 */
export const importJson = (text: string, limits: Partial<Limits> = {}): Value => {
  const l = withDefaults(limits)
  return importedValue(readJson(text, l), l, Place.root())
}

/** `importJson` for a JSON value that is already parsed. */
export const importJsonValue = (json: Json, limits: Partial<Limits> = {}): Value => importedValue(json, withDefaults(limits), Place.root())

// ── §16.2: self-describing JSON ──────────────────────────────

const LOWER_HEX = /^(?:[0-9a-f]{2})*$/

/** The version of self-describing JSON, `_haus` in the envelope. */
const VERSION = "1"

/**
 * The self-describing JSON of a value (spec §16.2), without the envelope (as
 * inside schema-based JSON): strings and arrays as themselves,
 * `{"_num": "19.90"}`, `{"_bytes": "0b34"}`, `{"_rec": {…}}`,
 * `{"_tag": "Circle", "_args": […]}`. Total (spec §11): a value is within
 * the limits it was built with, so no limit is checked; only the safety net
 * (`value-changed`, written.ts).
 */
export const hausJsonOf = (value: Value, place: Place): Json => {
  const write = (v: Value, at: Place): Json => {
    switch (v.kind) {
      case "string":
        return v.value
      case "number":
        return jsonObject([["_num", v.text]])
      case "bytes":
        return jsonObject([["_bytes", toHex(v.bytes)]])
      case "array":
        return v.items.map((x, i) => write(x, at.child(i)))
      case "record":
        return jsonObject([["_rec", jsonObject([...v.fields].map(([k, x]) => [k, write(x, at.child(k))] as const))]])
      case "variant":
        if (v.args.length === 0) return jsonObject([["_tag", v.tag]])
        return jsonObject([["_tag", v.tag], ["_args", v.args.map((x, i) => write(x, at.child(i)))]])
    }
  }
  checkUnchanged(value, place.path())
  // The engine's stack overflow is `nesting-too-deep` at `place` (spec §7): only for a value deeper than this binding supports.
  return guardStack(() => write(value, place), encodeTooDeep(place.path()), () => isContainer(value))
}

/** A haus value from its self-describing JSON without the envelope (spec §16.2, as inside schema-based JSON); any other JSON is an error. */
export const valueOfHausJson = (json: Json, limits: Limits, place: Place, places?: JsonPlaces): Value => {
  const fail = (reason: string, at: Place, code: ErrorCode = "haus-json-form"): never => {
    throw new HausDecodeError(reason, at.path(), code)
  }
  const read = (j: Json, depth: number, at: Place, payload: boolean): Value => {
    const v = readHere(j, depth, at, payload)
    return places ? places.note(v, at) : v
  }
  // Errors are at their place in the JSON (spec §16.3 "Places"): a "_num" or "_bytes" that
  // isn't one at that member, a value as a whole (its tag, its form) at the value.
  const readHere = (j: Json, depth: number, at: Place, payload: boolean): Value => {
    const open = () => {
      if (!payload && depth >= limits.maxDepth) fail(`nesting deeper than ${limits.maxDepth} levels`, at, "nesting-too-deep")
    }
    const inner = payload ? depth : depth + 1
    if (typeof j === "string") return stringOfJson(j, at)
    if (Array.isArray(j)) {
      open()
      return uncheckedArr(j.map((x, i) => read(x, inner, at.child(i), false)))
    }
    if (!isJsonObject(j)) return fail(`not a self-describing form: ${describeJson(j)} (numbers are {"_num": "…"}, True is {"_tag": "True"}, None is {"_tag": "None"})`, at)
    const keys = Object.keys(j)
    const only = (...names: string[]) => keys.length === names.length && names.every((n) => Object.hasOwn(j, n))
    if (only("_num")) {
      const text = j["_num"]
      if (typeof text !== "string" || !isNormalizedNumber(text)) return fail(`"_num" must be a normalized number literal (spec §2), like "19.90" or "1e5"`, at.child("_num"), "haus-json-number")
      const issue = numberLimitIssue(text, limits)
      return issue === undefined ? uncheckedNum(text) : fail(issue.reason, at.child("_num"), issue.code)
    }
    if (only("_bytes")) {
      const hex = j["_bytes"]
      if (typeof hex !== "string" || !LOWER_HEX.test(hex)) return fail(`"_bytes" must be two lowercase hex digits per byte`, at.child("_bytes"), "haus-json-bytes")
      const out = new Uint8Array(hex.length / 2)
      for (let i = 0; i < out.length; i++) out[i] = parseInt(hex.slice(2 * i, 2 * i + 2), 16)
      return uncheckedBytes(out)
    }
    if (only("_rec")) {
      const fields = j["_rec"]!
      const members = at.child("_rec")
      if (!isJsonObject(fields)) return fail(`"_rec" must be an object`, members)
      open()
      return uncheckedRec(new Map(Object.keys(fields).map((k) => [k, read(fields[k]!, inner, members.child(k), false)] as const)))
    }
    if (only("_tag") || only("_tag", "_args")) {
      const tag = j["_tag"]
      // The tag first (a string that is a tag, spec §16.3), then "_args".
      if (typeof tag !== "string" || !TAG.test(tag)) {
        return fail(typeof tag === "string" ? `"_tag" must be a tag name ([A-Z][A-Za-z0-9_]*)` : `"_tag" must be a string, found ${describeJson(tag!)}`, at, "invalid-tag")
      }
      if (!Object.hasOwn(j, "_args")) return uncheckedVariant(tag)
      const args = j["_args"]!
      const items = at.child("_args")
      if (!Array.isArray(args) || args.length === 0) return fail(`"_args" must be a non-empty array (a tag without arguments has no "_args")`, items)
      open()
      const single = args.length === 1 && isJsonObject(args[0]!) && Object.hasOwn(args[0], "_rec")
      return uncheckedVariant(tag, args.map((x, i) => read(x, depth + 1, items.child(i), single)))
    }
    const members = keys.slice(0, 5).map((k) => short(k)).join(", ")
    return fail(`not a self-describing form: an object with the members ${members}${keys.length > 5 ? ", …" : ""} (expected {"_num"}, {"_bytes"}, {"_rec"} or {"_tag"[, "_args"]})`, at)
  }
  // The engine's stack overflow is `nesting-too-deep` at `place` (spec §7).
  return guardStack(() => read(json, 0, place, false), decodeTooDeep(place.path()), () => isNested(json))
}

/** The envelope of self-describing JSON (spec §16.2): `{"_haus": 1, "_value": …}`. */
const envelope = (value: Json): JsonObject => jsonObject([["_haus", new JsonNumber(VERSION)], ["_value", value]])

/** The value in an envelope (spec §16.2), the envelope itself at `place`; the value is at its member `_value`. */
const unwrap = (json: Json, place: Place): Json => {
  const isEnvelope = isJsonObject(json) && Object.keys(json).length === 2 && Object.hasOwn(json, "_haus") && Object.hasOwn(json, "_value")
  if (!isEnvelope) {
    throw new HausDecodeError(`not self-describing JSON: expected the envelope {"_haus": 1, "_value": …}, found ${describeJson(json)}`, place.path(), "haus-json-form")
  }
  const version = json["_haus"]!
  if (!(version instanceof JsonNumber && version.text === VERSION)) {
    throw new HausDecodeError(`self-describing JSON of version ${describeJson(version)}: this reader reads version 1 ("_haus": 1)`, place.child("_haus").path(), "haus-json-version")
  }
  return json["_value"]!
}

/** The self-describing JSON of a value (spec §16.2), as a JSON value: the envelope. */
export const toHausJsonValue = (value: Value): Json => envelope(hausJsonOf(value, Place.root()))

/**
 * The self-describing JSON text of a value (spec §16.2),
 * `{"_haus":1,"_value":…}`: every haus value has one, and reading it gives
 * an equal value (§2). For carrying haus through systems that only store
 * JSON.
 */
export const toHausJson = (value: Value): string => stringifyJson(toHausJsonValue(value))

/**
 * A haus value from its self-describing JSON value (the envelope). Anything
 * that isn't exactly a self-describing form is a HausDecodeError. A parsed
 * value can't tell raw controls from escaped ones; `fromHausJson` rejects
 * raw ones.
 */
export const fromHausJsonValue = (json: Json, limits: Partial<Limits> = {}): Value => {
  const place = Place.root()
  return valueOfHausJson(unwrap(json, place), withDefaults(limits), place.child("_value"))
}

/**
 * Read self-describing JSON text (spec §16.2): exactly what `toHausJson`
 * writes. A text without the envelope, a `_haus` other than 1, a bare number,
 * `true`, `false`, `null`, a `_num` that isn't a normalized literal, an
 * object with other members, or a raw DEL, C1 or bidi control is an error.
 */
export const fromHausJson = (text: string, limits: Partial<Limits> = {}): Value => {
  const l = withDefaults(limits)
  const place = Place.root()
  return valueOfHausJson(unwrap(readJson(text, hausJsonTextLimits(l), START, true), place), l, place.child("_value"))
}

// ── JSON Lines (spec §16: a stream is one JSON text per value) ─

export interface JsonLinesOptions {
  /** Limits per line (spec §7, §16); unspecified ones use the defaults. `maxTextLength` counts a line without its end. */
  readonly limits?: Partial<Limits>
  /**
   * Require a line feed after the last value. A stream that ends without one
   * is reported as truncated instead of yielding a possibly cut-off last
   * value. Recommended for network streams. Default: false.
   */
  readonly requireTerminator?: boolean
}

/**
 * The lines of a JSON Lines stream, each read as it is completed: `read`
 * gets a line's text, where it starts and its index. Memory stays bounded
 * by the longest line.
 */
export async function* readLines<T>(
  source: ChunkSource,
  options: JsonLinesOptions,
  read: (text: string, origin: Origin, index: number) => T,
): AsyncGenerator<T, void, undefined> {
  let pending: string[] = []
  /** The characters in `pending`. */
  let held = 0
  let origin: Origin = START
  let index = 0
  const limits = { maxTextLength: options.limits?.maxTextLength ?? DEFAULT_LIMITS.maxTextLength }
  const line = (whole: string): T => {
    const bom = origin.offset === 0 && whole.charCodeAt(0) === 0xfeff
    const at = bom ? { offset: 1, line: 1, column: 2 } : origin
    // A carriage return before the line feed belongs to the line's end.
    const text = whole.slice(bom ? 1 : 0, whole.endsWith("\r") ? -1 : undefined)
    checkText(text, limits, at)
    // A byte order mark at the very start is ignored; at the start of a later line, as an
    // empty line, it is no JSON text (spec §16, "Streams"): errors that name the line.
    if (text === "") throw new HausSyntaxError(`JSON Lines: line ${origin.line} is empty (every line holds one JSON text)`, at.offset, at.line, at.column, "json-syntax")
    if (text.charCodeAt(0) === 0xfeff) {
      throw new HausSyntaxError(`JSON Lines: a byte order mark at the start of line ${origin.line} (only the stream may start with one)`, at.offset, at.line, at.column, "json-syntax")
    }
    const value = read(text, at, index++)
    origin = { offset: origin.offset + whole.length + 1, line: origin.line + 1, column: 1 }
    return value
  }
  /** Whether the open line starts the stream with a byte order mark, which isn't counted. */
  const marked = () => origin.offset === 0 && pending[0]?.charCodeAt(0) === 0xfeff
  const push = function* (chunk: string): Generator<T> {
    let start = 0
    for (let nl = chunk.indexOf("\n"); nl >= 0; nl = chunk.indexOf("\n", start)) {
      const text = pending.length === 0 ? chunk.slice(start, nl) : pending.join("") + chunk.slice(start, nl)
      pending = []
      held = 0
      start = nl + 1
      yield line(text)
    }
    if (start === chunk.length) return
    pending.push(chunk.slice(start))
    // An open line is held only up to the limit, a byte order mark and a carriage return that may be its end aside.
    held += codePoints(chunk) - (start === 0 ? 0 : codePoints(chunk.slice(0, start)))
    if (held - (marked() ? 1 : 0) - (chunk.endsWith("\r") ? 1 : 0) > limits.maxTextLength) line(pending.join(""))
  }
  try {
    for await (const text of texts(source)) yield* push(text)
  } catch (error) {
    // Before a byte that isn't UTF-8, a carriage return is no line end: it is counted.
    if (errorCode(error) === "invalid-utf8") {
      const [text, at] = marked() ? [pending.join("").slice(1), { offset: 1, line: 1, column: 2 }] : [pending.join(""), origin]
      checkText(text, limits, at)
    }
    throw error
  }
  // A byte order mark alone is no line.
  if (held > (marked() ? 1 : 0)) {
    if (options.requireTerminator) {
      throw new HausSyntaxError("JSON Lines: the stream ended without a line feed after the last value (truncated?)", origin.offset, origin.line, origin.column, "stream-truncated")
    }
    yield line(pending.join(""))
  }
}

/**
 * Read a JSON Lines stream (one JSON text per line, spec §16) as JSON
 * values, each as soon as its line is complete. A fetch body, a Node stream
 * or any (async) iterable of text or UTF-8 chunks.
 */
export const parseJsonLines = (source: ChunkSource, options: JsonLinesOptions = {}): AsyncGenerator<Json, void, undefined> => {
  const limits = withJsonDefaults(options.limits ?? {})
  return readLines(source, options, (text, origin) => readJson(text, limits, origin))
}

/** Import a JSON Lines stream as haus values, without a schema (§16.1). Errors name the line's index. */
export const importJsonLines = (source: ChunkSource, options: JsonLinesOptions = {}): AsyncGenerator<Value, void, undefined> => {
  const limits = withDefaults(options.limits ?? {})
  return readLines(source, options, (text, origin, i) => importedValue(readJson(text, limits, origin), limits, Place.root(i)))
}

/** Read a JSON Lines stream of self-describing JSON (§16.2), an envelope per line, as haus values. Errors name the line's index. */
export const fromHausJsonLines = (source: ChunkSource, options: JsonLinesOptions = {}): AsyncGenerator<Value, void, undefined> => {
  const limits = withDefaults(options.limits ?? {})
  return readLines(source, options, (text, origin, i) => {
    const place = Place.root(i)
    return valueOfHausJson(unwrap(readJson(text, hausJsonTextLimits(limits), origin, true), place), limits, place.child("_value"))
  })
}

/** Write values as JSON Lines of their self-describing JSON (§16.2): an envelope per line, each ending in a line feed. */
export async function* toHausJsonLines(values: AsyncIterable<Value> | Iterable<Value>): AsyncGenerator<string, void, undefined> {
  let i = 0
  for await (const v of values) yield stringifyJson(envelope(hausJsonOf(v, Place.root(i++)))) + "\n"
}
