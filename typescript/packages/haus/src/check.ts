/**
 * Check data against a schema file, for editors and `haus check`: every
 * problem with its position, in one linear pass over the data.
 *
 *   const file = parseSchemaFile(schemaText)
 *   const issues = checkData(file, "Root", parseWithLocations(dataText))
 *
 * Errors are values the schema doesn't allow. Hints are fields and tags an
 * open type doesn't list: allowed (a reader ignores them, or reads the tag as
 * unknown), but maybe a typo, so editors mark them gently; and fields and
 * tags the schema marks `@deprecated` (spec §14).
 *
 * Values of a `Secret` type are never shown (spec §15): a problem inside one
 * is reported as one error at the secret, with its type and not its value.
 */
import { cutType, MAX_TYPE_SHOWN, quoteKey, quoteNames, quoteText } from "./chars.js"
import { deprecationNote, partsOf, Instance, type Case, type Field, type RecordType, type SchemaFile, type StdType, type Type, type VariantType } from "./schema-file.js"
import { argsOf, checkWellFormed, formatShownPath, HausSyntaxError, isValueDecodeError, payloadHint, type CasePayload, type ErrorCode, type Path } from "./errors.js"
import { checkRules, fileCheckRules, Schema, type CheckRules } from "./compile.js"
import { Parser, checkText as checkTextLimit, withDefaults, type Limits } from "./parser.js"
import { toFloat } from "./float.js"
import { reaching } from "./reach.js"
import { kindOf, ruleSession, type RuleSession } from "./schema.js"
import { overlongItem } from "./stream.js"
import { checkStdTime } from "./std-time.js"
import type { HRecord, HVariant, Value } from "./value.js"

export interface CheckIssue {
  readonly severity: "error" | "hint"
  /** Its code (spec §17), e.g. `missing-field`, or `unlisted-field` for a hint. */
  readonly code: ErrorCode
  readonly message: string
  /** A concrete fix, where the checker knows one (`wrong-payload`: what the tag's case takes); otherwise the catalogue's fix for the code applies. */
  readonly hint?: string
  /** `rule-rejected`: the id of the type whose rule rejected the value (spec/rules.md §9.5). */
  readonly type?: string
  /**
   * The place of a problem with the data (spec §15): `$.items[2].price`, each key cut at 40 characters (spec §14).
   * None for a syntax or limit error of the text.
   */
  readonly path?: string
  /** The steps of `path`, its keys whole. */
  readonly steps?: Path
  /** For a syntax or limit error of the text (`checkText`): its line and column (spec §8). */
  readonly line?: number
  readonly column?: number
  /** UTF-16 offsets into the data text, `end` exclusive. */
  readonly start: number
  readonly end: number
}

/** A check stops after this many errors (hints don't count) and says so (spec §14, "Every error"). */
export const MAX_ERRORS = 200
/**
 * A check reports at most this many hints, counted apart from the errors (spec §14, schema.check.hints-cap): it
 * goes on checking, and counts the hints it leaves out (`CheckReport.moreHints`).
 */
export const MAX_HINTS = 200

/** An issue at the place `steps` (copied). */
const placed = (issue: Omit<CheckIssue, "path" | "steps">, steps: Path): CheckIssue => ({ ...issue, path: formatShownPath(steps), steps })

const RANGES: Record<string, readonly [bigint, bigint]> = {
  Int8: [-(2n ** 7n), 2n ** 7n - 1n],
  Int16: [-(2n ** 15n), 2n ** 15n - 1n],
  Int32: [-(2n ** 31n), 2n ** 31n - 1n],
  Int64: [-(2n ** 63n), 2n ** 63n - 1n],
  UInt8: [0n, 2n ** 8n - 1n],
  UInt16: [0n, 2n ** 16n - 1n],
  UInt32: [0n, 2n ** 32n - 1n],
  UInt64: [0n, 2n ** 64n - 1n],
}

/** The integer value of a number literal, if it is a whole number. */
function integer(text: string): bigint | undefined {
  const t = text.replaceAll("_", "")
  const negative = t.startsWith("-")
  const body = negative ? t.slice(1) : t
  if (!/^(0x[0-9a-fA-F]+|0b[01]+|\d+)$/.test(body)) return undefined
  const n = BigInt(body)
  return negative ? -n : n
}

/** Edit distance, for "did you mean". Short strings only (MAX_WORD). */
function distance(a: string, b: string): number {
  let prev = Array.from({ length: b.length + 1 }, (_, i) => i)
  for (let i = 1; i <= a.length; i++) {
    const cur = [i]
    for (let j = 1; j <= b.length; j++) cur[j] = Math.min(prev[j]! + 1, cur[j - 1]! + 1, prev[j - 1]! + (a[i - 1] === b[j - 1] ? 0 : 1))
    prev = cur
  }
  return prev[b.length]!
}

/** A type that lists more names than this gets no suggestions: comparing a name with each of them costs too much for a hint. */
const MAX_COMPARED = 100
/** A longer name gets no suggestion: checked before anything is made of it (a key can be 16 Mi characters). */
const MAX_WORD = 64

/** The closest of the type's `names` to `word`, within two edits: ` Did you mean quantity?`, or nothing. */
const suggest = (word: string, names: readonly string[], show: (candidate: string) => string): string => {
  if (word.length > MAX_WORD || names.length > MAX_COMPARED) return ""
  const lower = word.toLowerCase()
  let best: string | undefined
  let bestDistance = 3
  for (const c of names) {
    if (Math.abs(c.length - word.length) > 2) continue
    const d = distance(lower, c.toLowerCase())
    if (d < bestDistance) (best = c), (bestDistance = d)
  }
  return best === undefined ? "" : ` Did you mean ${show(best)}?`
}

/** Whether a `Secret` stands in a type, at any depth and through names. */
const holdsSecret = reaching<Type | Instance>((t) => !(t instanceof Instance) && t.kind === "secret", (t) => (t instanceof Instance ? [t.body] : t.kind === "ref" ? [t.instance] : partsOf(t)))

/** The cases of a variant by tag, and the fields of a record by key: made once for each type, whatever a value has of them. */
const casesByTag = new WeakMap<VariantType, ReadonlyMap<string, Case>>()
const casesOf = (t: VariantType): ReadonlyMap<string, Case> => {
  let cases = casesByTag.get(t)
  if (cases === undefined) casesByTag.set(t, (cases = new Map(t.cases.map((c) => [c.tag, c]))))
  return cases
}
interface Fields { readonly known: ReadonlyMap<string, Field>; readonly required: readonly Field[] }
const fieldsByKey = new WeakMap<RecordType, Fields>()
const fieldsOf = (t: RecordType): Fields => {
  let fields = fieldsByKey.get(t)
  if (fields === undefined) fieldsByKey.set(t, (fields = { known: new Map(t.fields.map((f) => [f.key, f])), required: t.fields.filter((f) => !f.optional) }))
  return fields
}

/** A short description of a value, for messages. */
function found(v: Value): string {
  switch (v.kind) {
    case "string":
      return v.value.length > 20 ? "a string" : `the string "${quoteText(v.value)}"`
    case "number":
      return `the number ${v.text.length > 20 ? v.text.slice(0, 20) + "…" : v.text}`
    case "bytes":
      return "bytes"
    case "array":
      return "an array"
    case "record":
      return "a record"
    case "variant":
      return `the tag ${quoteText(v.tag)}`
  }
}

/**
 * The parts of a type's description, in order. A generator, so that a caller
 * stops where it has shown enough: written out, a type can be exponentially
 * larger than its schema (`P a a` applied to itself again and again).
 */
function* typeParts(t: Type): Generator<string> {
  switch (t.kind) {
    case "builtin":
    case "std":
      return yield t.name
    case "array":
      yield "Array "
      return yield* atomParts(t.item)
    case "map":
      yield "Map "
      return yield* atomParts(t.value)
    case "maybe":
      yield "Maybe "
      return yield* atomParts(t.item)
    case "secret":
      yield "Secret "
      return yield* atomParts(t.item)
    case "record":
      return yield "a record"
    case "variant":
      return yield tags(t)
    case "ref":
      yield quoteText(t.instance.name)
      for (const arg of t.instance.args) {
        yield " "
        yield* atomParts(arg)
      }
      return
    case "param":
      return yield quoteText(t.name)
  }
}

/** A type as an argument: in parentheses, unless it is one word. */
function* atomParts(t: Type): Generator<string> {
  const word = t.kind === "builtin" || t.kind === "std" || t.kind === "param" || (t.kind === "ref" && t.instance.args.length === 0)
  if (word) return yield* typeParts(t)
  yield "("
  yield* typeParts(t)
  yield ")"
}

/** A short description of a type, for messages: at most MAX_TYPE_SHOWN characters, a longer one cut with `…`. */
function describe(t: Type): string {
  let out = ""
  for (const part of typeParts(t)) {
    out += part
    if (out.length > MAX_TYPE_SHOWN) return cutType(out)
  }
  return out
}

/** A record type's fields, as in the schema: `{ r: Float64, label?: String }` (long ones shortened). */
const recordFields = (r: RecordType): string => {
  const shown = r.fields.slice(0, 6).map((f) => `${quoteKey(f.key)}${f.optional ? "?" : ""}: ${describe(f.type)}`)
  return shown.length === 0 ? "{}" : `{ ${[...shown, ...(r.fields.length > 6 ? ["…"] : [])].join(", ")} }`
}

/** A short description of a type, as in the schema: `Array Line`, `Maybe Int`, `one of A, B` (at most MAX_TYPE_SHOWN characters). */
export const describeType = (t: Type): string => describe(t)

const tags = (v: VariantType) => (v.cases.length === 0 ? "any tag" : `one of ${quoteNames(v.cases.slice(0, 7).map((c) => c.tag), ", ", 6)}`)

/** How to check (`checkData`, `checkText`). */
export interface CheckOptions {
  /**
   * Called for every value with the type the schema expects there (as
   * written: `Comment`, not its body). `secret` is true for a value of a
   * `Secret` type and the values inside it, which tools should not show.
   * A secret's value is passed twice: with its `Secret` type, then with the type inside.
   */
  readonly onValue?: (value: Value, type: Type, secret: boolean) => void
  /**
   * Stop at the first error (`haus check --first`), with the hints found
   * before it. By default every error is reported (spec §14, "Every error"),
   * up to MAX_ERRORS errors per check (hints don't count).
   */
  readonly first?: boolean
  /**
   * The rules to check (rules.md, packages.md §6), on by default: those of
   * the schema's types, its packages' and standard modules' included
   * (`checkRules(schema)`, or for a schema file alone its own). For a named
   * type, its id and a check of the value at its place, decoded without
   * codecs as decoding does, or undefined when the type has no rule. A value
   * of the right shape that a rule rejects is `rule-rejected` at the type's
   * place, with the type's id, inside a `Secret` `invalid-secret` at the
   * secret, as when decoding.
   */
  readonly rules?: CheckRules
}

/** What `checkData` and `checkText` check with: a compiled schema or a schema file alone (their rules checked alike). */
export type CheckSchema = SchemaFile | Schema<unknown, unknown>

/** The schema file of `schema`, and the rules to check: those given, else its own. */
const checkedWith = <O extends CheckOptions>(schema: CheckSchema, options: O): { readonly file: SchemaFile; readonly options: O } =>
  Schema.is(schema)
    ? { file: schema.file, options: options.rules === undefined ? { ...options, rules: checkRules(schema) } : options }
    : { file: schema, options: options.rules === undefined ? { ...options, rules: fileCheckRules(schema) } : options }

/**
 * What a check found: the issues, as a set (their order is not specified, spec §14), whether it stopped at
 * MAX_ERRORS with more to check, and how many hints it found past MAX_HINTS and left out. A tool says both
 * (`4900 more hints not shown`, spec §14).
 */
export interface CheckReport {
  readonly issues: readonly CheckIssue[]
  /** The check stopped after MAX_ERRORS errors: the data has more. */
  readonly stopped: boolean
  /** Hints found past MAX_HINTS, not in `issues` (the check went on for errors). */
  readonly moreHints: number
}

/**
 * Check parsed values (with locations, see `parseWithLocations`) against
 * type `typeName` of a compiled schema (`Schema.compile`) or a schema file,
 * its packages' rules included (packages.md §6). A Stream type checks every
 * value; any other type expects exactly one. To check a text (a stream item
 * by item, with its syntax error), use `checkText`.
 */
export function checkData(schema: CheckSchema, typeName: string, values: readonly Value[], checkOptions: CheckOptions = {}): CheckIssue[] {
  const { file, options } = checkedWith(schema, checkOptions)
  const walk = walker(file, typeName, options)
  if (walk === undefined) return rootIssues(file, typeName)
  walk.document(values)
  return walk.issues
}

/**
 * Check a data text against type `typeName` of a schema file, as `haus
 * check` does (spec §14, "Every error"). A `Stream` type is read item by
 * item, each item parsed then checked, so a syntax or limit error ends the
 * check after the errors of the items before it; any other type is parsed
 * whole first, and a syntax error is its only issue. A syntax or limit
 * error is an issue with its `line` and `column` and no `path`. The
 * packages' rules are checked as `checkData` checks them.
 */
export function checkText(schema: CheckSchema, typeName: string, text: string, checkOptions: CheckOptions & { readonly limits?: Partial<Limits> } = {}): CheckReport {
  const { file, options } = checkedWith(schema, checkOptions)
  const walk = walker(file, typeName, options)
  if (walk === undefined) return { issues: rootIssues(file, typeName), stopped: false, moreHints: 0 }
  const limits = withDefaults(options.limits ?? {})
  const parser = new Parser(text, undefined, limits, true)
  // An unpaired surrogate has no UTF-8 form: a syntax error at its place (the items before it are read and checked).
  const surrogate = wellFormedError(text)
  try {
    if (!walk.stream) {
      checkTextLimit(text, limits)
      walk.document(parser.parseSequence())
    } else {
      let i = 0
      // The text limit is each item's (spec §7.2): an item over it is found before it is parsed.
      const overlong = overlongItem(text, limits)
      if (overlong !== undefined && overlong.offset <= parser.pos + (text.charCodeAt(0) === 0xfeff ? 1 : 0)) throw overlong
      for (const item of parser.sequence()) {
        // There is more: at the cap, the check says it stopped.
        if (walk.halt()) break
        if (surrogate !== undefined && parser.pos > surrogate.offset) throw surrogate
        walk.item(item, i++)
        if (options.first && walk.halt()) break
        if (overlong !== undefined && overlong.offset <= parser.pos) throw overlong
      }
      if (surrogate !== undefined && !(options.first && walk.halt())) throw surrogate
    }
  } catch (e) {
    if (!(e instanceof HausSyntaxError)) throw e
    walk.syntax(surrogate !== undefined && surrogate.offset <= e.offset ? surrogate : e)
  }
  return { issues: walk.issues, stopped: walk.stopped(), moreHints: walk.moreHints() }
}

const wellFormedError = (text: string): HausSyntaxError | undefined => {
  try {
    checkWellFormed(text)
    return undefined
  } catch (e) {
    if (e instanceof HausSyntaxError) return e
    throw e
  }
}

/** The issue of a type that can't describe a whole file: none in the schema, or one with parameters. */
const rootIssues = (file: SchemaFile, typeName: string): CheckIssue[] => [
  file.definition(typeName) === undefined
    ? { severity: "error", code: "unknown-type", message: `the schema has no type ${quoteText(typeName)}`, path: "$", start: 0, end: 1 }
    : { severity: "error", code: "wrong-arity", message: `${quoteText(typeName)} needs arguments, so it can't describe a whole file`, path: "$", start: 0, end: 1 },
]

interface Walk {
  /** What was found so far. */
  readonly issues: CheckIssue[]
  /** Whether the type is a `Stream`. */
  readonly stream: boolean
  /** The values of a whole text: every item of a stream, else exactly one. */
  readonly document: (values: readonly Value[]) => void
  /** The item at `index` of a stream. */
  readonly item: (value: Value, index: number) => void
  /** A syntax or limit error of the text: the last issue. */
  readonly syntax: (e: HausSyntaxError) => void
  /** Whether nothing more is checked, asked when there is more: at the cap (the check then says it stopped), or after the first error when asked to. */
  readonly halt: () => boolean
  /** Whether the check stopped at the cap with more to check. */
  readonly stopped: () => boolean
  /** The hints found past MAX_HINTS, not reported. */
  readonly moreHints: () => number
}

function walker(file: SchemaFile, typeName: string, options: CheckOptions): Walk | undefined {
  const definition = file.definition(typeName)
  if (!definition || definition.params.length > 0) return undefined
  const root: Instance = definition.template
  const issues: CheckIssue[] = []
  /** The place being checked (spec §15): keys and indexes from `$`. */
  const path: (string | number)[] = []
  let errors = 0
  let hints = 0
  let moreHints = 0
  let capped = false
  /** How many `Secret`s the value being checked is inside. */
  let hidden = 0
  /** Every problem met, also those inside a `Secret`, which are counted here only: whether a value is right so far. */
  let problems = 0
  /** What the rules of the document, or of the stream's item, decoded so far: each part once (spec §15). */
  let session: RuleSession | undefined

  const done = (): boolean => errors >= MAX_ERRORS || (options.first === true && errors > 0)
  /** Whether nothing more is checked; at the cap, the check says it stopped. */
  const halt = (): boolean => {
    if (errors >= MAX_ERRORS) capped = true
    return done()
  }
  const report = (severity: CheckIssue["severity"], code: ErrorCode, message: string | (() => string), start = 0, end = start + 1, hint?: string) => {
    if (halt()) return
    if (severity === "error") problems++
    // Inside a Secret, nothing is made or counted toward a cap: the secret reports one error for all of it.
    if (hidden > 0) return
    if (severity === "error") errors++
    // Past the cap of hints, a hint is counted, not made (its message neither).
    else if (hints >= MAX_HINTS) return void moreHints++
    else hints++
    const text = typeof message === "string" ? message : message()
    issues.push(placed({ severity, code, message: text, ...(hint === undefined ? {} : { hint }), start, end: Math.max(end, start + 1) }, [...path]))
  }
  /** `f` one step further in: a field's key, or an index. */
  const inside = (step: string | number, f: () => void): void => {
    path.push(step)
    f()
    path.pop()
  }
  /** A known tag with another payload than its case takes: the hint names the case. */
  const wrongPayload = (v: HVariant, message: string, takes: CasePayload): void => report("error", "wrong-payload", message, ...at(v), payloadHint(v.tag, takes))
  const at = (v: Value) => [v.start ?? 0, v.end ?? (v.start ?? 0) + 1] as const
  const mismatch = (v: Value, t: Type, code: ErrorCode = "type-mismatch", hint?: string) => report("error", code, () => `expected ${describe(t)}, found ${found(v)}`, ...at(v), hint)
  /** Where `t` holds a secret, an error about `v` names only its kind: it may be the secret, without what is around it (spec §15). Whether that was reported. */
  const concealed = (v: Value, t: Type, code: ErrorCode): boolean => {
    if (!holdsSecret(t)) return false
    report("error", code, () => `expected ${describe(t)}, found ${kindOf(v)} (the type holds a Secret: the value is not shown)`, v.start ?? 0)
    return true
  }
  const mismatchOf = (v: Value, t: Type): void => {
    if (!concealed(v, t, "type-mismatch")) mismatch(v, t)
  }
  /** For a closed variant with these tags (`Bool`, `Maybe`): an unknown tag, a known one with the wrong payload, or another kind of value. */
  const notCase = (v: Value, tags: readonly string[]): ErrorCode =>
    v.kind !== "variant" ? "type-mismatch" : tags.includes(v.tag) ? "wrong-payload" : "unknown-tag"
  const tagSpan = (v: HVariant) => [v.start ?? 0, (v.start ?? 0) + v.tag.length] as const

  const resolve = (t: Type): Type => {
    return t.kind === "ref" ? t.instance.target : t
  }

  /**
   * A value whose shape is right, checked by the rule of the type it is, `inst`, which is no other name: a rule
   * stands only where a variant is written (rules.md §2.2). A rejection is `rule-rejected` at its place, with the
   * type's id (rules.md §9.5); inside a `Secret`, `invalid-secret`.
   */
  const rules = (v: Value, inst: Instance): void => {
    const rule = options.rules?.(inst)
    if (rule === undefined) return
    let why: string | undefined
    try {
      why = rule.check(v, (session ??= ruleSession()))
    } catch (e) {
      if (isValueDecodeError(e)) return // not of the shape: reported already
      throw e
    }
    if (why === undefined || halt()) return
    problems++
    // Inside a Secret, `invalid-secret` at the secret (below).
    if (hidden > 0) return
    errors++
    const [start, end] = at(v)
    issues.push(placed({ severity: "error", code: "rule-rejected", message: why, type: rule.type, start, end: Math.max(end, start + 1) }, [...path]))
  }

  const check = (v: Value, type: Type): void => {
    const before = problems
    checkShape(v, type)
    if (options.rules !== undefined && type.kind === "ref" && problems === before && !halt()) rules(v, type.instance.named)
  }

  /** A value of the type checked: its body, then the type's own rule. */
  const checkRoot = (v: Value): void => {
    const before = problems
    check(v, root.body)
    if (options.rules !== undefined && problems === before && !halt()) rules(v, root.named)
  }

  const checkShape = (v: Value, type: Type): void => {
    const t = resolve(type)
    options.onValue?.(v, type, hidden > 0 || t.kind === "secret")
    // A caller told about each value hears of all of them, past the errors reported too: which ones are secret, above all (hover.ts).
    if (options.onValue === undefined && halt()) return
    switch (t.kind) {
      case "builtin":
        return builtin(v, t.name, type)
      case "std":
        return std(v, t.name, type)
      case "array":
        if (v.kind !== "array") return mismatchOf(v, type)
        v.items.forEach((item, i) => inside(i, () => check(item, t.item)))
        return
      case "map":
        if (v.kind !== "record") return mismatchOf(v, type)
        for (const [key, x] of v.fields) inside(key, () => check(x, t.value))
        return
      case "maybe":
        if (v.kind === "variant" && v.tag === "None" && v.args.length === 0) return
        if (v.kind === "variant" && v.tag === "Some" && v.args.length === 1) return inside(0, () => check(v.args[0]!, t.item))
        if (concealed(v, type, notCase(v, ["None", "Some"]))) return
        return v.kind === "variant" && (v.tag === "None" || v.tag === "Some")
          ? wrongPayload(v, `expected None or Some(…) (${describe(type)}), found ${found(v)}`, v.tag === "None" ? { kind: "none" } : argsOf([t.item], describe))
          : report("error", notCase(v, ["None", "Some"]), `expected None or Some(…) (${describe(type)}), found ${found(v)}`, ...at(v))
      case "secret": {
        // Anything wrong inside is one error here, without the value (messages quote values, keys and tags of the
        // data): no hint, no error of its own, and none of them counts toward the caps.
        const before = problems
        hidden++
        try {
          check(v, t.item)
        } finally {
          hidden--
        }
        if (problems > before) report("error", "invalid-secret", () => `expected ${describe(t.item)} (a Secret: the value is not shown)`, ...at(v))
        return
      }
      case "record":
        if (v.kind !== "record") return mismatchOf(v, type)
        return record(v, t)
      case "variant":
        return variant(v, t, type)
      case "ref":
      case "param":
        return
    }
  }

  const builtin = (v: Value, name: string, type: Type): void => {
    switch (name) {
      case "Any":
        return
      case "String":
        if (v.kind !== "string") mismatch(v, type)
        return
      case "Bytes":
        if (v.kind !== "bytes") mismatch(v, type)
        return
      case "Bool":
        if (v.kind !== "variant" || (v.tag !== "True" && v.tag !== "False") || v.args.length > 0) mismatch(v, type, notCase(v, ["True", "False"]), v.kind === "variant" && (v.tag === "True" || v.tag === "False") ? payloadHint(v.tag, { kind: "none" }) : undefined)
        return
      case "Float32":
      case "Float64":
        if (v.kind === "variant" && ["NaN", "Infinity", "NegInfinity"].includes(v.tag) && v.args.length === 0) return
        if (v.kind !== "number") return mismatch(v, type)
        // Rounded to the nearest value; a number too large for the type is an error (spec §15).
        if (toFloat(v.text, name) === undefined) report("error", "out-of-range", `${quoteText(v.text)} is too large for ${name}`, ...at(v))
        return
      case "Decimal":
        // Any number: `0xFF` is 255, as the parser reads it (spec §2), and decodes as such.
        if (v.kind !== "number") mismatch(v, type)
        return
      default: {
        if (v.kind !== "number") return mismatch(v, type)
        const n = integer(v.text)
        if (n === undefined) return report("error", "not-an-integer", `expected a whole number (${name}), found ${quoteText(v.text)}`, ...at(v))
        const range = RANGES[name]
        if (range && (n < range[0] || n > range[1])) report("error", "out-of-range", `${quoteText(v.text)} is out of range for ${name} (${range[0]} to ${range[1]})`, ...at(v))
      }
    }
  }

  const std = (v: Value, name: StdType, type: Type): void => {
    if (v.kind !== "variant" || v.tag !== name) return mismatch(v, type)
    const [arg] = v.args
    if (v.args.length !== 1 || arg!.kind !== "string") return report("error", "type-mismatch", `write ${name}("…") with one string`, ...at(v))
    // std/time's rules, from its schema (std-time.ts); a rejection is invalid-time at the string (core §15).
    const reason = checkStdTime(name, arg!.value)
    if (reason !== undefined) inside(0, () => report("error", "invalid-time", reason, ...at(arg!)))
  }

  const record = (v: HRecord, t: RecordType): void => {
    const { known, required } = fieldsOf(t)
    // Each missing field is an error of its own, at the record (spec §14, "Every error").
    const start = v.start ?? 0
    for (const f of required) {
      if (v.fields.has(f.key)) continue
      report("error", "missing-field", () => `missing field ${quoteKey(f.key)}`, start, start + 1)
      if (hidden > 0 || done()) break // no more of them is reported, and a type can list a great many
    }
    for (const [key, x] of v.fields) {
      const f = known.get(key)
      if (f) {
        const note = deprecationNote(quoteKey(key), f.attributes)
        inside(key, () => {
          if (note !== undefined) report("hint", "deprecated", note, ...(v.keySpans?.get(key) ?? at(x)))
          check(x, f.type)
        })
        continue
      }
      const [keyStart, keyEnd] = v.keySpans?.get(key) ?? at(x)
      // Made only for an issue reported (past the caps, none is).
      const hint = () => suggest(key, known.size > MAX_COMPARED ? [] : [...known.keys()].filter((k) => !v.fields.has(k)), quoteKey)
      inside(key, () =>
        t.closed
          ? report("error", "unknown-field", () => `${quoteKey(key)} is not a field of this closed record.${hint()}`, keyStart, keyEnd)
          : report("hint", "unlisted-field", () => `${quoteKey(key)} is not in the schema; a reader ignores it.${hint()}`, keyStart, keyEnd),
      )
    }
  }

  const variant = (v: Value, t: VariantType, type: Type): void => {
    if (v.kind !== "variant") return mismatchOf(v, type)
    const c = casesOf(t).get(v.tag)
    if (!c) {
      const hint = () => suggest(v.tag, t.cases.length > MAX_COMPARED ? [] : t.cases.map((x) => x.tag), quoteText)
      // `< >` lists no tags: any tag is meant, so there is nothing to hint.
      if (t.open) {
        if (t.cases.length === 0) return
        // Where the type holds a secret, the tag may be it, written without its case (`Hunter2` for `Key("Hunter2")`).
        if (holdsSecret(type)) report("hint", "unlisted-tag", "this tag is not in the schema; a reader keeps it as an unknown value.", v.start ?? 0)
        else report("hint", "unlisted-tag", () => `${quoteText(v.tag)} is not in the schema; a reader keeps it as an unknown value.${hint()}`, ...tagSpan(v))
      }
      else if (!concealed(v, type, "unknown-tag")) report("error", "unknown-tag", () => `${quoteText(v.tag)} is not allowed here: expected ${tags(t)}.${hint()}`, ...tagSpan(v))
      return
    }
    const note = deprecationNote(quoteText(v.tag), c.attributes)
    if (note !== undefined) report("hint", "deprecated", note, ...tagSpan(v))
    const [first] = v.args
    switch (c.payload.kind) {
      case "none":
        if (v.args.length > 0 && !concealed(v, type, "wrong-payload")) wrongPayload(v, `${quoteText(v.tag)} takes no payload`, { kind: "none" })
        return
      case "record":
        // One argument that is a record: `Circle(1.5)` is the wrong payload, at the variant (spec §15).
        if ((v.args.length !== 1 || first!.kind !== "record") && concealed(v, type, "wrong-payload")) return
        if (v.args.length !== 1 || first!.kind !== "record") return wrongPayload(v, `${quoteText(v.tag)} takes one argument, a record`, { kind: "record", type: recordFields(c.payload.record) })
        return record(first!, c.payload.record)
      case "positional": {
        const items = c.payload.items
        if (v.args.length !== items.length) {
          if (concealed(v, type, "wrong-payload")) return
          const takes = argsOf(items, describe)
          return wrongPayload(v, `${quoteText(v.tag)} takes ${items.length} argument${items.length === 1 ? "" : "s"} (${takes.types}), found ${v.args.length}`, takes)
        }
        v.args.forEach((arg, i) => inside(i, () => check(arg, items[i]!)))
      }
    }
  }

  const item = (v: Value, index: number): void => {
    session = undefined
    inside(index, () => check(v, root.body))
  }
  return {
    issues,
    stream: root.stream,
    item,
    document: (values) => {
      if (root.stream) values.forEach(item)
      else if (values.length !== 1) {
        const extra = values[1]
        report("error", "not-one-value", `expected one value (${quoteText(typeName)} is not a Stream), found ${values.length}`, ...(extra ? at(extra) : [0, 1] as const))
      } else checkRoot(values[0]!)
    },
    syntax: (e) => {
      if (halt()) return
      errors++
      issues.push({ severity: "error", code: e.code, message: e.reason, ...(e.hint === undefined ? {} : { hint: e.hint }), line: e.line, column: e.column, start: e.offset, end: e.offset + 1 })
    },
    halt,
    stopped: () => capped,
    moreHints: () => moreHints,
  }
}
