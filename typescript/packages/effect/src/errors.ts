/**
 * The errors of the Effect adapter, with the error codes of spec §17.
 *
 * Every error has a `code` (stable, the same in every binding), a `hint`, a
 * `docs` link and a JSON form (`toJSON()`, `Haus.errorJson`) that is the
 * core's: `{ code, message, line?, column?, path?, expected?, found?, hint, docs }`.
 * Errors of the core keep their codes; the issues of Effect's own decoder are
 * given the code the core would report for the same value (see `issueError`).
 */
import {
  causeMessage, ERROR_CODES, errorDocs, errorHint, errorJson as coreErrorJson, formatPath, HausConfigError as CoreConfigError, HausSyntaxError, messageKey, messagePath, parseAll, quoteText, type ErrorCode, type ErrorJson,
  type HausError as CoreHausError, type Path, type Position, type Value,
} from "@haus-fmt/haus/internal"
import { Data, Option, Schema, SchemaAST, SchemaIssue } from "effect"
import { ConversionError, holdsSecret, isRedacted, NOT_SHOWN, SECRET_REFUSED, secretMessage } from "./convert.js"

/** The error codes of spec §17. */
const Code = Schema.Literals(Object.keys(ERROR_CODES) as ReadonlyArray<ErrorCode>)

/** What every error says beyond its message (spec §17). */
const details = {
  /** The error's code (spec §17): stable, the same in every binding. */
  code: Code,
  /** What can be done about it: the catalogue's fix for the code, unless the error knows a better one. */
  hint: Schema.String,
  /** What should be there, e.g. `','` or `Int`. */
  expected: Schema.optionalKey(Schema.String),
  /** What is there instead. */
  found: Schema.optionalKey(Schema.String),
}

/** Where a value stands in the text it was read from (spec §8): set by the decoders that take a text whole. */
const position = {
  line: Schema.optionalKey(Schema.Int),
  column: Schema.optionalKey(Schema.Int),
}

/** `line` and `column`, where set. */
const positionOf = (e: { readonly line?: number; readonly column?: number }) => (e.line !== undefined && e.column !== undefined ? { line: e.line, column: e.column } : {})

/** `expected` and `found`, where set. */
const detailsJson = (e: { readonly expected?: string; readonly found?: string }) => ({
  ...(e.expected !== undefined ? { expected: e.expected } : {}),
  ...(e.found !== undefined ? { found: e.found } : {}),
})

/**
 * The text is not valid haus (or not valid JSON). `line` and `column` are
 * left out where the position isn't known: invalid UTF-8 in a byte stream.
 */
export class HausParseError extends Schema.TaggedError<HausParseError, { readonly brand: unique symbol }>()("HausParseError", {
  message: Schema.String,
  line: Schema.optionalKey(Schema.Int),
  column: Schema.optionalKey(Schema.Int),
  ...details,
}) {
  /** `https://haus-fmt.org/docs/errors#<code>` */
  get docs(): string {
    return errorDocs(this.code)
  }

  /** The JSON form of spec §17: `{ code, message, line?, column?, expected?, found?, hint, docs }`. */
  override toJSON(): ErrorJson {
    if (this.line === undefined || this.column === undefined) {
      return { code: this.code, message: this.message, ...detailsJson(this), hint: this.hint, docs: this.docs }
    }
    const position = ` at ${this.line}:${this.column}`
    const message = this.message.endsWith(position) ? this.message.slice(0, -position.length) : this.message
    return { code: this.code, message, line: this.line, column: this.column, ...detailsJson(this), hint: this.hint, docs: this.docs }
  }
}

/**
 * Valid haus, but it doesn't match the schema (or a value can't be encoded).
 * `line` and `column` are where the value stands in the text it was read
 * from (`Haus.decode`, `Haus.fromJson`); a value given as a value has none,
 * nor has an element of a stream, whose text is gone.
 * `index` is set for stream elements, whose `place` then starts with it (`$[3].price`).
 * Encoding, `path` is where in the host object given to the encoder, and the
 * message ends with it as a place: `at $.order.items[3].price`, `at
 * $.order.note.value.price` for an Option's content (whose `place`, in the
 * haus value written, is `$.order.note[0].price`).
 */
export class HausSchemaError extends Schema.TaggedError<HausSchemaError, { readonly brand: unique symbol }>()("HausSchemaError", {
  message: Schema.String,
  index: Schema.optionalKey(Schema.Int),
  /**
   * Where in the decoded value the error is (see `locateIssue`); encoding, in the host object
   * given to the encoder (an Option's content `value`, a payload's arguments `values`): field names and array indexes.
   */
  path: Schema.optionalKey(Schema.Array(Schema.Union([Schema.String, Schema.Int]))),
  /** Where in the haus value the error is (read, or written), as spec §17 writes it: `$.items[2].price`, `$.point[1]` for an argument. */
  place: Schema.optionalKey(Schema.String),
  ...position,
  ...details,
}) {
  /** `https://haus-fmt.org/docs/errors#<code>` */
  get docs(): string {
    return errorDocs(this.code)
  }

  /** The JSON form of spec §17: `{ code, message, line?, column?, path?, expected?, found?, hint, docs }`, and the `index` of a stream element. */
  override toJSON(): ErrorJson & { readonly index?: number } {
    // Without the path the message ends with: decoding, Effect's; encoding, the place in the host object.
    const at = this.path === undefined ? undefined : [`\n  at ${effectPath(this.path)}`, `\n  at ${hostPlace(this.path, this.index)}`].find((s) => this.message.endsWith(s))
    const message = at === undefined ? this.message : this.message.slice(0, -at.length)
    return {
      code: this.code,
      message,
      ...positionOf(this),
      ...(this.place !== undefined ? { path: this.place } : {}),
      ...detailsJson(this),
      hint: this.hint,
      docs: this.docs,
      ...(this.index !== undefined ? { index: this.index } : {}),
    }
  }
}

/**
 * Limits that can't be used (spec §7): a `maxDepth` above `MAX_SUPPORTED_DEPTH`
 * (512), or not a whole number. The message names the maximum. Its code is
 * `unsupported-depth`.
 */
export class HausLimitsError extends Schema.TaggedError<HausLimitsError, { readonly brand: unique symbol }>()("HausLimitsError", {
  message: Schema.String,
  ...details,
}) {
  /** `https://haus-fmt.org/docs/errors#<code>` */
  get docs(): string {
    return errorDocs(this.code)
  }

  /** The JSON form of spec §17: `{ code, message, hint, docs }`. */
  override toJSON(): ErrorJson {
    return { code: this.code, message: this.message, ...detailsJson(this), hint: this.hint, docs: this.docs }
  }
}

/**
 * `rule-rejected` (spec/rules.md §9.5): a value its type's shape accepts and
 * the type's rule rejects. `type` is the id of the type whose rule it is
 * (`@haus-fmt/geo@1#LatLng`), `place` where it is in the haus value
 * (`$.total[1]`) and `path` in the decoded value; the message is the rule's.
 * Programs tell rejections apart by `type`. Inside a `Secret` a
 * rule's rejection is a HausSchemaError `invalid-secret` instead; when
 * encoding, `cannot-encode`.
 */
export class HausRuleRejected extends Schema.TaggedError<HausRuleRejected, { readonly brand: unique symbol }>()("HausRuleRejected", {
  message: Schema.String,
  /** The id of the type whose rule it is. */
  type: Schema.String,
  /** Where in the decoded value: field names and array indexes. */
  path: Schema.Array(Schema.Union([Schema.String, Schema.Int])),
  /** Where in the haus value, as spec §17 writes it: `$.total[1]`. */
  place: Schema.String,
  index: Schema.optionalKey(Schema.Int),
  /** Where it stands in the text it was read from, as for a HausSchemaError. */
  ...position,
  code: Schema.Literal("rule-rejected"),
  hint: Schema.String,
}) {
  /** `https://haus-fmt.org/docs/errors#rule-rejected` */
  get docs(): string {
    return errorDocs(this.code)
  }

  /** The JSON form of spec §17: `{ code, message, line?, column?, path, type, hint, docs }`, and the `index` of a stream element. */
  override toJSON(): ErrorJson & { readonly index?: number } {
    return {
      code: this.code,
      message: this.message,
      ...positionOf(this),
      path: this.place,
      type: this.type,
      hint: this.hint,
      docs: this.docs,
      ...(this.index !== undefined ? { index: this.index } : {}),
    }
  }
}

/** The fields of a HausCodecRejected. */
interface CodecRejectedFields<E> {
  readonly message: string
  /** The id of the type the codec is set for. */
  readonly type: string
  /** Where in the decoded value: field names and array indexes. */
  readonly path: ReadonlyArray<string | number>
  /** Where in the haus value, as spec §17 writes it. */
  readonly place: string
  readonly index?: number
  /** Where it stands in the text it was read from, as for a HausSchemaError. */
  readonly line?: number
  readonly column?: number
  /** The application's own error the codec failed with, kept as it is. */
  readonly cause: E
  readonly code: "codec-rejected"
  readonly hint: string
}

/**
 * `codec-rejected` (spec §13.4): a value its type's schema (its rules
 * included) accepts and the application's codec for the type rejects.
 * `type` is the id the codec is set for, `cause` the application's own error
 * the codec failed with (`E`: typed for a codec written as a typed pair,
 * `unknown` for one built from the base schema, where it is Effect's issue);
 * the message comes from it. Inside a `Secret` it is a HausSchemaError
 * `invalid-secret` instead; when encoding, `cannot-encode`.
 */
export class HausCodecRejected<E = unknown> extends Data.TaggedError("HausCodecRejected")<CodecRejectedFields<E>> {
  /** `https://haus-fmt.org/docs/errors#codec-rejected` */
  get docs(): string {
    return errorDocs(this.code)
  }

  /** The JSON form of spec §17: `{ code, message, line?, column?, path, type, hint, docs }`. The cause is a host value: no member. */
  override toJSON(): ErrorJson & { readonly index?: number } {
    return {
      code: this.code,
      message: this.message,
      ...positionOf(this),
      path: this.place,
      type: this.type,
      hint: this.hint,
      docs: this.docs,
      ...(this.index !== undefined ? { index: this.index } : {}),
    }
  }
}

/**
 * The errors of reading data: text that isn't haus (HausParseError), a value
 * that doesn't fit the schema (HausSchemaError), limits that can't be used
 * (HausLimitsError), and a rule's rejection (HausRuleRejected). A
 * codec's rejection (HausCodecRejected) comes with the codecs' error types.
 */
export type HausError = HausParseError | HausSchemaError | HausLimitsError | HausRuleRejected

/** The errors of a value read: a HausSchemaError, or a rule's or a codec's rejection, at a place. */
export type ValueError = HausSchemaError | HausRuleRejected | HausCodecRejected<unknown>

/** Whether `e` is an error of a value read (`ValueError`). */
export const isValueError = (e: unknown): e is ValueError => e instanceof HausSchemaError || e instanceof HausRuleRejected || e instanceof HausCodecRejected

/**
 * A schema that can't be read or compiled (spec §13, §14, packages.md): a
 * schema file's error, at its `line` and `column` (in the file the message
 * names); or an error of the package layer, without a place: a file or
 * package that can't be read, a manifest, two packages with one name, an
 * official package replaced.
 */
export class HausCompileError extends Schema.TaggedError<HausCompileError, { readonly brand: unique symbol }>()("HausCompileError", {
  message: Schema.String,
  line: Schema.optionalKey(Schema.Int),
  column: Schema.optionalKey(Schema.Int),
  ...details,
}) {
  /** `https://haus-fmt.org/docs/errors#<code>` */
  get docs(): string {
    return errorDocs(this.code)
  }

  /** The JSON form of spec §17: `{ code, message, line?, column?, hint, docs }`. */
  override toJSON(): ErrorJson {
    return {
      code: this.code,
      message: this.message,
      ...(this.line !== undefined && this.column !== undefined ? { line: this.line, column: this.column } : {}),
      ...detailsJson(this),
      hint: this.hint,
      docs: this.docs,
    }
  }
}

/**
 * A mistake in the program's configuration, not in the data (packages.md
 * §7): two codecs for one type, a codec for something that takes none, a type the
 * schema doesn't have. Reading and compiling a schema fail with it; `Haus.codec`
 * and the functions that take codecs throw it, when the decoder is built. It has
 * no code of the catalogue.
 */
export class HausConfigError extends Schema.TaggedError<HausConfigError, { readonly brand: unique symbol }>()("HausConfigError", {
  message: Schema.String,
}) {}

/**
 * The source of a stream failed while it was read (a client gone, a
 * connection reset): a web `ReadableStream` or an async iterable, whose errors
 * have no type. An Effect Stream fails with its own error instead. `cause`
 * is the source's error, kept as it is; the message shows at most 256
 * characters of its own, escaped. Nothing is wrong with the data, so it has no code of the catalogue.
 */
export class HausSourceError extends Data.TaggedError("HausSourceError")<{ readonly message: string; readonly cause: unknown }> {
  /** Its tag and message. The cause is a host value: no member. */
  override toJSON(): { readonly _tag: "HausSourceError"; readonly message: string } {
    return { _tag: this._tag, message: this.message }
  }
}

/** The error of a source that failed with `cause`. */
export const sourceError = (cause: unknown): HausSourceError =>
  new HausSourceError({ message: `the source failed: ${quoteText(messageOf(cause), 256)}`, cause })

/** `causeMessage`, for whatever a source throws: an object without a text form too. */
const messageOf = (cause: unknown): string => {
  try {
    return causeMessage(cause)
  } catch {
    return "an unknown error"
  }
}

/** An error of the core's read or compile step as this package's: a schema file's at its place, a configuration mistake as such. */
export const compileErrorOf = (e: CoreHausError): HausCompileError | HausConfigError =>
  e instanceof CoreConfigError ? new HausConfigError({ message: e.reason })
  : e instanceof HausSyntaxError ? new HausCompileError({ message: e.reason, line: e.line, column: e.column, ...withCode(e.code, e) })
  : new HausCompileError({ message: e.reason, ...withCode(e.code, "hint" in e ? { hint: e.hint } : {}) })

/**
 * The JSON form of an error (spec §17), for tools and agents:
 *
 *   { code, message, line?, column?, path?, expected?, found?, hint, docs }
 *
 * For the errors of this package (`HausError`, `HausCompileError`) and of the
 * core; undefined for anything else (`HausConfigError` and `HausSourceError` have no code).
 */
export const errorJson = (e: unknown): ErrorJson | undefined =>
  e instanceof HausParseError || e instanceof HausSchemaError || e instanceof HausLimitsError || e instanceof HausCompileError || e instanceof HausRuleRejected || e instanceof HausCodecRejected ? e.toJSON() : coreErrorJson(e)

// ── building errors ──────────────────────────────────────────

/** The fields of an error with a code: the hint of the catalogue unless one is given. */
const withCode = (code: ErrorCode, d: { readonly hint?: string; readonly expected?: string | undefined; readonly found?: string | undefined } = {}) => ({
  code,
  hint: d.hint ?? errorHint(code),
  ...(d.expected !== undefined ? { expected: d.expected } : {}),
  ...(d.found !== undefined ? { found: d.found } : {}),
})

/** A syntax error of the core (haus or JSON text) as a HausParseError. */
export const parseError = (e: HausSyntaxError): HausParseError =>
  new HausParseError({ message: e.message, line: e.line, column: e.column, ...withCode(e.code, e) })

/** Invalid UTF-8 in a byte stream (the platform's decoder doesn't say where): no line or column. */
export const invalidUtf8Error = (): HausParseError => new HausParseError({ message: "invalid UTF-8", ...withCode("invalid-utf8") })

/** A HausLimitsError (spec §7). */
export const limitsError = (message: string): HausLimitsError => new HausLimitsError({ message, ...withCode("unsupported-depth") })

/** A HausSchemaError without a place in a value (`not-one-value`, …), at a position in the text if it has one. */
export const schemaErrorOf = (message: string, code: ErrorCode, position: Partial<Position> = {}): HausSchemaError => new HausSchemaError({ message, ...positionOf(position), ...withCode(code) })

/**
 * The same error for the stream element `index`: its place starts with the
 * element's index (spec §15, `$[3].price`); `path` stays the one in the element.
 */
export const atIndex = <X extends ValueError>(e: X, index: number): X => {
  if (!(e instanceof HausSchemaError)) return rejectionAt(e as HausRuleRejected | HausCodecRejected, `$[${index}]${(e as HausRuleRejected).place.slice(1)}`, index) as X
  // A message that ends with the place in the host object (encoding) names the element too.
  const at = e.path === undefined ? undefined : `\n  at ${hostPlace(e.path, e.index)}`
  const message = at !== undefined && e.message.endsWith(at) ? `${e.message.slice(0, -at.length)}\n  at ${hostPlace(e.path!, index)}` : e.message
  return new HausSchemaError({ ...fieldsOf(e), message, ...(e.place !== undefined ? { place: `$[${index}]${e.place.slice(1)}` } : {}), index }) as X
}

/** A place in the host object given to an encoder, as a place (`$.order.note.value`), in the stream element `index`. */
const hostPlace = (path: ReadonlyArray<Key>, index: number | undefined): string => {
  const place = messagePath(path)
  return index === undefined ? place : `$[${index}]${place.slice(1)}`
}

/** A rule's or a codec's rejection at another place (and the index of a stream element, or its position in the text). */
const rejectionAt = (e: HausRuleRejected | HausCodecRejected, place: string, index = e.index, position: Partial<Position> = {}): HausRuleRejected | HausCodecRejected => {
  const at = { message: e.message, type: e.type, path: e.path, place, ...(index !== undefined ? { index } : {}), ...positionOf(position), hint: e.hint }
  return e instanceof HausRuleRejected ? new HausRuleRejected({ ...at, code: e.code }) : new HausCodecRejected({ ...at, cause: e.cause, code: e.code })
}

/** A rule's rejection (spec/rules.md §9.5) at `path` in the decoded value, decoding `input`. */
export const ruleRejected = (message: string, type: string, path: ReadonlyArray<Key>, input: Decoding | undefined): HausRuleRejected =>
  new HausRuleRejected({ message, type, path: [...path], place: formatPath(input === undefined ? path : hausPath(input, path, "rule-rejected")), code: "rule-rejected", hint: errorHint("rule-rejected") })

/** A place as spec §17 writes it (`formatPath`) read back as a path; undefined for anything else. */
const parsePlace = (place: string): Path | undefined => {
  if (!place.startsWith("$")) return undefined
  const out: Array<string | number> = []
  for (let i = 1; i < place.length;) {
    const rest = place.slice(i)
    const step = /^\.([a-z_]\w*)/.exec(rest) ?? /^\[(\d+)\]/.exec(rest)
    if (step !== null) {
      out.push(step[0].startsWith(".") ? step[1]! : Number(step[1]))
      i += step[0].length
      continue
    }
    if (!rest.startsWith(`["`)) return undefined
    let j = 2
    while (j < rest.length && rest[j] !== `"`) j += rest[j] === "\\" ? 2 : 1
    if (rest[j + 1] !== "]") return undefined
    // Escaped, a key can be longer than the text it was read from.
    const [key] = parseAll(rest.slice(1, j + 1), { maxTextLength: Infinity })
    if (key?.kind !== "string") return undefined
    out.push(key.value)
    i += j + 2
  }
  return out
}

/**
 * The same error, decoding a value read from JSON, at its place in the JSON
 * (spec §16.3 "Places"): `locate` turns the place in the value into one in
 * the JSON. `path` stays the one in the decoded value.
 */
export const inJson = <X extends ValueError>(e: X, locate: (path: Path) => Path): X => {
  const path = e.place === undefined ? undefined : parsePlace(e.place)
  if (path === undefined) return e
  const place = formatPath(locate(path))
  return (e instanceof HausSchemaError ? new HausSchemaError({ ...fieldsOf(e), place }) : rejectionAt(e as HausRuleRejected | HausCodecRejected, place)) as X
}

/**
 * The same error with its position in the text the value was read from, which
 * `find` gives for the error's place there and its code (the core's
 * `placeInText`, `placeInJson`); as it is where there is none.
 */
export const inText = <X extends ValueError>(e: X, find: (path: Path, code: ErrorCode) => Position | undefined): X => {
  const path = e.place === undefined ? undefined : parsePlace(e.place)
  const position = path === undefined ? undefined : find(path, e.code)
  if (position === undefined) return e
  return (e instanceof HausSchemaError ? new HausSchemaError({ ...fieldsOf(e), ...positionOf(position) }) : rejectionAt(e as HausRuleRejected | HausCodecRejected, (e as HausRuleRejected).place, undefined, position)) as X
}

const fieldsOf = (e: HausSchemaError) => ({
  message: e.message,
  ...(e.path !== undefined ? { path: e.path } : {}),
  ...(e.place !== undefined ? { place: e.place } : {}),
  ...withCode(e.code, e),
})

type Key = string | number

/** A path as Effect writes it in messages: `["items"][2]`, its keys as haus shows them (spec §9.2: escaped, at most 40 characters). */
const effectPath = (path: ReadonlyArray<Key>) => path.map((k) => (typeof k === "number" ? `[${k}]` : messageKey(k))).join("")

/**
 * Encoding: the place in the haus value written of a place in the host object
 * given to the encoder (`hausKeys`, convert.ts): `.note.value` is `.note[0]`.
 */
export interface Encoding {
  readonly hausPlace: (path: ReadonlyArray<Key>) => Path
}

/**
 * Decoding: the haus value read, and whether the case that a path in the
 * decoded value leads to has a level of its own for its payload (`isNestedCase`,
 * convert.ts), which only the schema tells.
 */
export interface Decoding {
  readonly input: Value
  readonly nested: (path: ReadonlyArray<Key>) => boolean
}

/**
 * Where an error's `path` leads: decoding, into the decoded value, and its
 * place into the haus value read; encoding (an `Encoding`, or nothing), into
 * the host object given to the encoder.
 */
export type Source = Decoding | Encoding | undefined

const isEncoding = (source: Source): source is Encoding | undefined => source === undefined || "hausPlace" in source

/** What is read, decoding. */
const inputOf = (source: Source): Decoding | undefined => (isEncoding(source) ? undefined : source)

/**
 * An error at `path` (where in the decoded value, as Effect's issues have it),
 * with its place in the haus value: decoding, in the value read (see
 * `hausPath`), with Effect's path in the message (`["items"][2]`). Encoding,
 * `path` is where in the host object given to the encoder, and the message
 * ends with it as haus writes places (`$.order.items[3].price`), as the
 * core's encoding errors do; the place is in the value written (spec §17),
 * the same but where the host object has a level of its own (`.note.value`
 * is `.note[0]`, see `hausKeys`).
 */
const located = (message: string, code: ErrorCode, path: ReadonlyArray<Key>, source: Source, d: { readonly expected?: string; readonly found?: string; readonly hint?: string } = {}) => {
  const encoding = isEncoding(source)
  const place = source === undefined ? path : encoding ? source.hausPlace(path) : hausPath(source, path, code)
  return new HausSchemaError({
    message: path.length === 0 ? message : `${message}\n  at ${encoding ? messagePath(path) : effectPath(path)}`,
    ...(path.length === 0 ? {} : { path: [...path] }),
    place: formatPath(place),
    ...withCode(code, d),
  })
}

/** A conversion error (convert.ts), decoding or encoding (see `Source`): a rule's rejection is a HausRuleRejected. */
export const conversionError = (e: ConversionError, source?: Source): HausSchemaError | HausRuleRejected =>
  e.rule !== undefined && e.code === "rule-rejected"
    ? ruleRejected(e.message, e.rule.type, e.path, inputOf(source))
    : located(e.message, e.code, e.path, source, e.hint === undefined ? {} : { hint: e.hint })

/** An error of the core's JSON mapping (spec §16): its path is already a place in the haus value. */
export const jsonError = (e: { readonly reason: string; readonly code: ErrorCode; readonly path: Path; readonly expected?: string; readonly found?: string }): HausSchemaError =>
  new HausSchemaError({
    message: e.path.length === 0 ? e.reason : `${e.reason}\n  at ${effectPath(e.path)}`,
    ...(e.path.length === 0 ? {} : { path: [...e.path] }),
    place: formatPath(e.path),
    ...withCode(e.code, e),
  })

// ── places ───────────────────────────────────────────────────

/**
 * Where an error at the Effect path `path` is in the haus value `input`, as
 * the core reports it (spec §17): a record payload's fields are the variant's
 * own (`Circle { r }` → `$.r`), `{ values: [x, y] }` and `Some(x)` are
 * arguments (`$[1]`, `$[0]`), a missing field is the record's place, and an
 * invalid std/time text is the tag's argument (`$.on[0]`).
 */
export const hausPath = ({ input, nested }: Decoding, path: ReadonlyArray<Key>, code: ErrorCode): Path => {
  const keys = code === "missing-field" ? path.slice(0, -1) : path
  const out: Array<Key> = []
  let v: Value | undefined = input
  for (let i = 0; i < keys.length; i++) {
    const key = keys[i]!
    if (v === undefined) {
      out.push(key)
      continue
    }
    const here: Value = v
    v = undefined
    if (here.kind === "array" && typeof key === "number") (out.push(key), (v = here.items[key]))
    else if (here.kind === "record") (out.push(key), (v = here.fields.get(String(key))))
    else if (here.kind === "variant") {
      const [first] = here.args
      const next = keys[i + 1]
      const payload = here.args.length === 1 && first!.kind === "record" ? first! : undefined
      if (here.tag === "Some" && here.args.length === 1 && key === "value") (out.push(0), (v = first))
      else if (typeof key === "number") (out.push(key), (v = here.args[key]))
      // A payload with a field `_tag`, `{ value: { … } }`, is the record itself; it may have a field `value` too.
      else if (payload !== undefined && key === "value" && nested(keys.slice(0, i))) v = payload
      else if (payload?.fields.has(key)) (out.push(key), (v = payload.fields.get(key)))
      else if (key === "values" && typeof next === "number") (out.push(next), (v = here.args[next]), i++)
      else out.push(key)
    } else out.push(key)
  }
  if (code === "invalid-time" && v?.kind === "variant") out.push(0)
  return out
}

// ── Effect's issues ──────────────────────────────────────────

/** Annotation on a filter or an issue: its error code (spec §17), e.g. `invalid-time` for the std/time checks. */
export const CODE = "hausCode"

/** The annotation of a built-in codec's own check: `codec-rejected` (spec §13.4). Internal. */
export const CODEC_REJECTED = { [CODE]: "codec-rejected" } as const

/** Annotation on a codec's rejection (an issue): the id of the codec's type (codec.ts). */
export const CODEC_TYPE = "hausCodecType"

/** Annotation on a codec's rejection: the application's own error the codec failed with. */
export const CAUSE = "hausCause"

/** A codec's rejection in an issue (codec.ts marks them): where, the codec's type, its cause and message. */
const codecRejection = (issue: unknown): { readonly path: ReadonlyArray<Key>; readonly type: string; readonly cause: unknown; readonly message: string } | undefined => {
  const path: Array<Key> = []
  for (const node of firstIssues(issue)) {
    path.push(...keysOf(node))
    const type = node.annotations?.[CODEC_TYPE]
    if (typeof type === "string") {
      const cause = node.annotations?.[CAUSE]
      const message = node.annotations?.["message"]
      return { path, type, cause, message: typeof message === "string" ? message : causeMessage(cause) }
    }
  }
  return undefined
}

/** The parts of an Effect schema issue read here. */
interface IssueNode {
  readonly _tag?: string
  readonly path?: ReadonlyArray<PropertyKey>
  readonly issue?: unknown
  readonly issues?: ReadonlyArray<unknown>
  readonly ast?: SchemaAST.AST
  readonly filter?: SchemaAST.Filter<unknown>
  readonly annotations?: { readonly [key: string]: unknown }
}

/** An issue, its first nested issue, and so on: the way to the first error. */
function* firstIssues(issue: unknown): Generator<IssueNode> {
  let node = issue as IssueNode | undefined
  for (let i = 0; node && i < 1000; i++) {
    yield node
    node = (node.issue ?? node.issues?.[0]) as IssueNode | undefined
  }
}

const keysOf = (node: IssueNode): ReadonlyArray<Key> => (node.path ?? []).filter((k): k is Key => typeof k === "string" || typeof k === "number")

/** The path of the first issue: the keys of nested Pointer issues. */
export const issuePath = (issue: unknown): ReadonlyArray<Key> => [...firstIssues(issue)].flatMap(keysOf)

/** Effect's range checks: a number outside them is `out-of-range`. */
const RANGE = /^effect\/schema\/is(Between|GreaterThan|GreaterThanOrEqualTo|LessThan|LessThanOrEqualTo)(BigInt|BigDecimal|Date)?$/

const isCode = (u: unknown): u is ErrorCode => typeof u === "string" && Object.hasOwn(ERROR_CODES, u)

/**
 * The code of a failed check: its own (`Haus.Date` & co., the integer types
 * of schema files), else by the check: `isInt` is `not-an-integer`, the range
 * checks `out-of-range`, any other `type-mismatch` (a value the type doesn't accept).
 */
const filterCode = (filter: SchemaAST.Filter<unknown> | undefined): ErrorCode => {
  const own = filter?.annotations?.[CODE]
  if (isCode(own)) return own
  const id = (filter?.annotations?.["representation"] as { readonly id?: unknown } | undefined)?.id
  if (id === "effect/schema/isInt") return "not-an-integer"
  return typeof id === "string" && RANGE.test(id) ? "out-of-range" : "type-mismatch"
}

/** The code of the first issue, and the path to it (missing keys included). */
const classify = (issue: unknown): { readonly code: ErrorCode; readonly path: ReadonlyArray<Key> } => {
  const path: Array<Key> = []
  for (const node of firstIssues(issue)) {
    path.push(...keysOf(node))
    switch (node._tag) {
      case "Filter":
        return { code: filterCode(node.filter), path }
      case "MissingKey":
        return { code: typeof path.at(-1) === "number" ? "type-mismatch" : "missing-field", path }
      case "UnexpectedKey":
        return { code: typeof path.at(-1) === "number" ? "type-mismatch" : "unknown-field", path }
      case "InvalidValue": {
        const own = node.annotations?.[CODE]
        return { code: isCode(own) ? own : "type-mismatch", path }
      }
      case "InvalidType":
      case "Forbidden":
      case "OneOf":
        return { code: "type-mismatch", path }
      default:
        if (node.issue === undefined && (node.issues?.length ?? 0) === 0) return { code: "type-mismatch", path }
    }
  }
  return { code: "type-mismatch", path }
}

/**
 * An issue inside a `Schema.Redacted` (a `Secret`): its place, and a message
 * naming the type. Effect's own message there never shows the value, but
 * doesn't name the type either (spec §15 asks for both).
 */
const secretIssue = (issue: unknown): Option.Option<{ readonly path: ReadonlyArray<Key>; readonly message: string }> => {
  const path: Array<Key> = []
  for (const node of firstIssues(issue)) {
    if (node.ast && isRedacted(node.ast)) return Option.some({ path, message: secretMessage(node.ast) })
    path.push(...keysOf(node))
  }
  return Option.none()
}

/**
 * Whether the first issue is of a schema that holds a secret (spec §15): the value may be that secret, its wrapper
 * forgotten, and Effect's message shows it.
 */
const aroundSecret = (issue: unknown): boolean => {
  let of: SchemaAST.AST | undefined
  for (const node of firstIssues(issue)) of = node.ast ?? of
  return of !== undefined && holdsSecret(of)
}

const issuesOf = SchemaIssue.makeFormatterStandardSchemaV1()

/** Effect's messages at the place of the first issue, without the place, in which Effect writes keys of the data whole and unescaped (spec §9.2). */
export const issueMessage = (issue: SchemaIssue.Issue): string => {
  const { issues } = issuesOf(issue)
  const path = issues[0]?.path ?? []
  const here = issues.filter((i) => (i.path ?? []).length === path.length && path.every((key, k) => i.path![k] === key))
  return [...new Set(here.map((i) => i.message))].slice(0, 10).join("\n")
}

/** Effect's message up to the value: `Expected { … }, got `. */
const EXPECTED = /^Expected [^\n]*?(?=, got )/

/**
 * An Effect schema error as a HausSchemaError, with the code the core gives
 * the same value (spec §17): decoding `input`, or encoding (`cannot-encode`).
 * Anything inside a Secret is `invalid-secret`, at the secret's place; when
 * `refusing`, an encoder without `revealSecrets`, `cannot-encode`.
 */
export const issueError = (e: { readonly issue: SchemaIssue.Issue }, source: Source, mode: "decode" | "encode", refusing = false): HausSchemaError | HausCodecRejected =>
  Option.match(secretIssue(e.issue), {
    onSome: ({ path, message }) => (refusing ? located(SECRET_REFUSED, "cannot-encode", path, source) : located(message, "invalid-secret", path, source)),
    onNone: () => {
      const rejected = mode === "decode" ? codecRejection(e.issue) : undefined
      if (rejected !== undefined) {
        const { path, type, cause, message } = rejected
        const input = inputOf(source)
        return new HausCodecRejected({ message, type, path: [...path], place: formatPath(input === undefined ? path : hausPath(input, path, "codec-rejected")), cause, code: "codec-rejected", hint: errorHint("codec-rejected") })
      }
      const { code, path } = classify(e.issue)
      const message = issueMessage(e.issue)
      const reason = code !== "missing-field" && aroundSecret(e.issue) ? `${EXPECTED.exec(message)?.[0] ?? "Unexpected value"} ${NOT_SHOWN}` : message
      // Encoding, only what `listedOnly` finds has a code of its own (spec §15).
      return located(reason, mode === "encode" && code !== "unknown-field" && code !== "invalid-secret" ? "cannot-encode" : code, path, source)
    },
  })
