/** JSON as haus, for pasting: read with the type that the schema has for the place (schema-based JSON, spec §16.3), or as plain data (§16.1). */
import {
  canBeNull, canonical, describeType, format, formatShownPath, fromSchemaBasedJson, HausDecodeError, HausSyntaxError, importJsonValue, isHausError, parseAll, parseJson, typeAt,
  uncheckedArr, uncheckedRec, uncheckedVariant, type HRecord, type Json, type JsonObject, type JsonRecordType, type JsonType, type Type, type Value,
} from "@haus-fmt/haus/internal"
import type { Compiled, SchemaLink } from "./schemas.js"

export interface FromJson {
  readonly text: string
  /** The type it was read as; undefined: as plain data. */
  readonly type?: string
  /** The type that the JSON should have been read as, and doesn't fit. */
  readonly misfit?: string
  /** What is wrong first, and where: `expected an object with "_tag" at $.total`. Nothing of the data but names. */
  readonly reason?: string
}

interface JsonItems {
  readonly items: readonly Json[]
  readonly lines: boolean
}

/** One JSON text, or JSON Lines: a JSON text on each line. Undefined for anything else. */
function jsonIn(text: string): JsonItems | undefined {
  try {
    return { items: [parseJson(text)], lines: false }
  } catch (e) {
    if (!isHausError(e)) throw e
  }
  const lines = text.split("\n").filter((l) => l.trim() !== "")
  if (lines.length < 2) return undefined
  try {
    return { items: lines.map((l) => parseJson(l)), lines: true }
  } catch (e) {
    if (isHausError(e)) return undefined
    throw e
  }
}

/** What a chain of recursive types, secrets and `Maybe`s written as `null` leads to, and the value there. */
function through(type: JsonType, value: Value): readonly [JsonType, Value] {
  if (type.kind === "lazy") return through(type.get(), value)
  if (type.kind === "secret") return through(type.item, value)
  return [type, value]
}

/**
 * `value`, read from `json` as `type`, with the members that an open record
 * of the type doesn't list, as plain data. A reader leaves them out (spec
 * §16.3); whoever pastes would lose them without a word.
 */
function withUnlisted(type: JsonType, json: Json, read: Value): Value {
  const [t, value] = through(type, read)
  const fields = (r: JsonRecordType, o: JsonObject, v: HRecord, skip?: string): Value =>
    uncheckedRec(new Map(Object.keys(o).filter((k) => k !== skip).map((k) => {
      const field = r.fields.get(k)
      return [k, field === undefined ? importJsonValue(o[k]!) : withUnlisted(field, o[k]!, v.fields.get(k)!)] as const
    })))
  if (t.kind === "array" && value.kind === "array") return uncheckedArr(value.items.map((v, i) => withUnlisted(t.item, (json as readonly Json[])[i]!, v)))
  if (t.kind === "map" && value.kind === "record") return uncheckedRec(new Map([...value.fields].map(([k, v]) => [k, withUnlisted(t.value, (json as JsonObject)[k]!, v)])))
  if (t.kind === "record" && value.kind === "record") return fields(t, json as JsonObject, value)
  if (value.kind !== "variant" || value.args.length === 0) return value
  // `Some`: the value itself, or tagged where that could be `null` too.
  if (t.kind === "maybe") return uncheckedVariant("Some", [withUnlisted(t.item, canBeNull(t.item) ? (json as JsonObject)["value"]! : json, value.args[0]!)])
  const c = t.kind === "variant" ? t.cases.get(value.tag) : undefined
  if (c?.kind === "record") return uncheckedVariant(value.tag, [fields(c.record, json as JsonObject, value.args[0] as HRecord, "_tag")])
  if (c?.kind !== "positional") return value
  const args = c.items.length === 1 ? [(json as JsonObject)["value"]!] : (json as JsonObject)["values"] as readonly Json[]
  return uncheckedVariant(value.tag, value.args.map((v, i) => withUnlisted(c.items[i]!, args[i]!, v)))
}

type Read = { readonly values: readonly Value[] } | { readonly reason: string }

/** What is wrong and where, without the value found there. */
const reasonOf = (e: HausDecodeError, path: HausDecodeError["path"]): string =>
  `${e.expected !== undefined && e.code === "type-mismatch" ? `expected ${e.expected}` : e.reason.split(", found ")[0]} at ${formatShownPath(path)}`

/** The JSON values as values of `type`, or why one isn't. */
function readAs(type: JsonType, items: readonly Json[], several: boolean): Read {
  let at = 0
  try {
    return { values: items.map((j, i) => ((at = i), withUnlisted(type, j, fromSchemaBasedJson(type, j)))) }
  } catch (e) {
    if (e instanceof HausDecodeError) return { reason: reasonOf(e, several ? [at, ...e.path] : e.path) }
    throw e
  }
}

/** The type to read JSON as. */
interface Target {
  readonly type: JsonType
  readonly name: string
  readonly stream: boolean
}

/** The items to read for a target: a stream's are a list in JSON, too. */
function itemsFor({ items, lines }: JsonItems, { stream, type }: Pick<Target, "stream" | "type">): { readonly items: readonly Json[]; readonly several: boolean } {
  const [first] = items
  const list = stream && !lines && Array.isArray(first) && type.kind !== "array" ? (first as readonly Json[]) : undefined
  return { items: list ?? items, several: lines || list !== undefined }
}

const same = (text: string, values: readonly Value[]): boolean => {
  try {
    const written = parseAll(text)
    return written.length === values.length && written.every((v, i) => canonical(v) === canonical(values[i]!))
  } catch (e) {
    if (e instanceof HausSyntaxError) return false
    throw e
  }
}

/** The type that the schema in use has for the place. */
function targetAt(text: string, offset: number, schema: SchemaLink & Compiled): Target | undefined {
  const type: Type | undefined = typeAt(schema, text, offset)
  if (type === undefined) return undefined
  const template = schema.file.definition(schema.type)?.template
  const top = type === template?.body
  // A type of the file is known by its name, not by what it is defined as.
  return { type: schema.schema.engine().schemaOfType(type).json!, name: top && type.kind !== "ref" ? schema.type : describeType(type), stream: top && template.stream }
}

/**
 * The haus text for `json`, to put in place of `range` in a data text;
 * undefined if it isn't JSON. It is read as the type the schema in
 * use has for the place, else as plain data. With `offer`, also
 * undefined where the JSON is haus already and means the same.
 */
export function fromJson(text: string, range: { readonly start: number; readonly end: number }, json: string, schema?: SchemaLink & Compiled, offer = false): FromJson | undefined {
  const found = jsonIn(json)
  if (found === undefined) return undefined
  const { start, end } = range
  const target = schema && targetAt(text.slice(0, start) + text.slice(end), start, schema)
  const { items, several } = target === undefined ? { items: found.items, several: found.lines } : itemsFor(found, target)
  const read = target && readAs(target.type, items, several)
  let values: readonly Value[]
  try {
    values = read !== undefined && "values" in read ? read.values : items.map((j) => importJsonValue(j))
  } catch (e) {
    // Over a limit: a string haus can't hold, or too deep.
    if (isHausError(e)) return undefined
    throw e
  }
  if (offer && same(json, values)) return undefined

  const after = /^\s*,/.test(text.slice(end))
  const written = format(values, { stream: target?.stream === true || values.length > 1 }).trimEnd()
  const indent = /^[ \t]*/.exec(text.slice(text.lastIndexOf("\n", start - 1) + 1, start))![0]
  // A text block's closing quotes move with its lines, so its text stays the same.
  const placed = (after ? written.replace(/,$/, "") : written).replace(/\n(?!\n)/g, `\n${indent}`)
  return {
    text: placed,
    ...(read === undefined ? {} : "values" in read ? { type: target!.name } : { misfit: target!.name, reason: read.reason }),
  }
}
