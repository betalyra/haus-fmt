/**
 * The engine's schemas (schema.ts) of a checked schema file's types: each
 * type as the engine decodes and encodes it, with its rule (spec/rules.md §9)
 * and codecs (spec §13.4). `compileSchemaFile` (schema-compile.ts) builds a
 * file's schemas with it; the schema file's parser decodes a rule's examples
 * with the schemas without rules or codecs (rules.md §4.4).
 */
import { quoteText } from "./chars.js"
import { HausSchemaFileError } from "./errors.js"
import type { Uuid } from "./host.js"
import * as h from "./schema.js"
import type { Builtin, Case, Field, Instance, Type } from "./schema-file.js"
import { UUID_ID } from "./uuid.js"

const unwrapUuid = (base: h.AnySchema): h.AnySchema =>
  h.transform(
    base,
    (u: unknown) => (u as { readonly values: readonly [string] }).values[0] as Uuid,
    (s: unknown) => {
      if (typeof s !== "string") throw new Error(`expected a Uuid string, got ${s === null ? "null" : typeof s}`)
      return { _tag: "Uuid" as const, values: [s] as const }
    },
    { type: UUID_ID },
  )

/**
 * A codec (spec §13.4): the application's host type for the named type `id`
 * (`@haus-fmt/money@1#Currency`, the same id in every language), built from
 * the schema the type has without it. It runs after that schema, so it can
 * reject more values, never fewer, and it encodes back to that schema's values.
 */
export interface Codec {
  readonly id: string
  readonly apply: (base: h.AnySchema) => h.AnySchema
}

/** @internal A type's rule as the engine checks it: why it rejects the value its type's schema decoded, or undefined. */
export type RuleCheck = (value: unknown) => string | undefined

export const isEnum = (cases: readonly Case[]) => cases.length > 0 && cases.every((c) => c.payload.kind === "none")

const builtin = (name: Builtin): h.AnySchema => {
  switch (name) {
    case "String": return h.String
    case "Bytes": return h.Bytes
    case "Bool": return h.Bool
    case "Decimal": return h.Decimal
    case "Int": return h.Int
    case "Int8": return h.Int8
    case "Int16": return h.Int16
    case "Int32": return h.Int32
    case "Int64": return h.Int64
    case "UInt8": return h.UInt8
    case "UInt16": return h.UInt16
    case "UInt32": return h.UInt32
    case "UInt64": return h.UInt64
    case "Float32": return h.Float32
    case "Float64": return h.Float64
    case "Any": return h.Any
  }
}

/**
 * Whether a type reaches, through any of its parts, a type that has one of
 * `byId`'s codecs: only those are built again with codecs, the others are
 * shared with the schemas without codecs.
 */
const codecReach = (byId: ReadonlyMap<string, Codec>, unwrapHost: boolean): { readonly instance: (inst: Instance) => boolean; readonly type: (t: Type) => boolean } => {
  // Results of whole searches: a search that finds no codec finds none from anything it visited.
  const known = new Map<Instance | Type, boolean>()
  const search = (root: Instance | Type, visitRoot: (visitInstance: (i: Instance) => boolean, visitType: (t: Type) => boolean) => boolean): boolean => {
    const found = known.get(root)
    if (found !== undefined) return found
    const seen = new Set<Instance | Type>()
    const visitInstance = (i: Instance): boolean => {
      const k = known.get(i)
      if (k !== undefined) return k
      if (seen.has(i)) return false
      seen.add(i)
      return (i.args.length === 0 && (byId.has(i.definition.id) || (unwrapHost && i.definition.id === UUID_ID))) || visitType(i.body)
    }
    const visitType = (t: Type): boolean => {
      const k = known.get(t)
      if (k !== undefined) return k
      if (seen.has(t)) return false
      seen.add(t)
      switch (t.kind) {
        case "builtin": return byId.has(`prelude#${t.name}`)
        case "std": return byId.has(`std/time#${t.name}`)
        case "array": case "maybe": case "secret": return visitType(t.item)
        case "map": return visitType(t.value)
        case "record": return t.fields.some((f) => visitType(f.type))
        case "variant": return t.cases.some((c) =>
          c.payload.kind === "positional" ? c.payload.items.some(visitType)
          : c.payload.kind === "record" ? (c.payload.named ? visitType(c.payload.named) : c.payload.record.fields.some((f) => visitType(f.type)))
          : false)
        case "ref": return visitInstance(t.instance)
        case "param": return false
      }
    }
    const reaches = visitRoot(visitInstance, visitType)
    if (reaches) known.set(root, true)
    else for (const n of seen) known.set(n, false)
    return reaches
  }
  return {
    instance: (inst) => search(inst, (visitInstance) => visitInstance(inst)),
    type: (t) => search(t, (_, visitType) => visitType(t)),
  }
}

/**
 * A type with a rule whose parts have codecs (rules.md §2.3, spec §13.4): the
 * value is decoded with them (`schema`), and again without any (`checked`,
 * the type's schema without codecs, with its rule), which is what the rule is
 * handed. So an inner type's codec never changes what the rule sees. A value
 * the rule rejects is `rule-rejected` (encoding: `cannot-encode`).
 * (Encoding, the value written is decoded back for the rule.)
 */
const ruled = (schema: h.AnySchema, checked: h.AnySchema): h.AnySchema =>
  h.withStandard<unknown, Omit<h.AnySchema, "~standard">>({
    expected: schema.expected,
    json: schema.json,
    decode: (v, at) => {
      const host: unknown = schema.decode(v, at)
      checked.decode(v, at)
      return host
    },
    encode: (host, at) => {
      const v = schema.encode(host, at)
      checked.decode(v, at)
      return v
    },
  })

/**
 * A type's schema without codecs and with its rule, as `ruled` decodes a
 * value for its rule: each value it decoded and whose rule accepted it is
 * kept for the rest of the call (`Context.checked`), by input and depth. The
 * same input at the same depth decodes to the same value, so a ruled type
 * inside another, decoded for its own rule already, is not decoded again for
 * each ruled type around it (spec §7, "Work"). Only accepted values are kept,
 * so errors, and their order, are the same as without.
 */
const remembered = (schema: h.AnySchema): h.AnySchema => {
  const self: h.AnySchema = h.withStandard<unknown, Omit<h.AnySchema, "~standard">>({
    expected: schema.expected,
    json: schema.json,
    decode: (v, at) => {
      const checked = (at.context.checked ??= new Map())
      let byInput = checked.get(self)
      if (byInput === undefined) checked.set(self, (byInput = new Map()))
      const known = byInput.get(v)
      if (known !== undefined && known.depth === at.depth) return known.value
      const value: unknown = schema.decode(v, at)
      byInput.set(v, { depth: at.depth, value })
      return value
    },
    encode: (a, at) => schema.encode(a, at),
  })
  return self
}

/** A file's schemas, built with some codecs (or none). */
export interface Builder {
  readonly ref: (inst: Instance) => h.AnySchema
  readonly build: (t: Type) => h.AnySchema
}

/**
 * The schemas of a file's types with `byId`'s codecs. With codecs, `plain`
 * are the schemas without: a type whose parts have no codec is plain's, and a
 * type with a rule is handed the value the schemas without codecs decode
 * (`ruled`), from schemas of their own that keep what they decoded for the
 * call (`remember`, `remembered`).
 */
export const builder = (byId: ReadonlyMap<string, Codec>, ruleFor: (inst: Instance) => RuleCheck | undefined, plain: Builder | undefined, remember = false, unwrapHost = false): Builder => {
  const built = new Map<Instance, h.AnySchema>()
  const building = new Set<Instance>()
  const reaches = plain === undefined ? undefined : codecReach(byId, unwrapHost)
  /** With codecs: the schemas without, whose ruled types keep what they decoded for the call. Built when first needed. */
  let forRules: Builder | undefined
  const ruleSchema = (inst: Instance): h.AnySchema => (forRules ??= builder(new Map(), ruleFor, undefined, true, false)).ref(inst)
  /** The schema with the codec for `id` applied, if one is set. */
  const withCodec = (id: string, schema: h.AnySchema): h.AnySchema => byId.get(id)?.apply(schema) ?? schema

  const ref = (inst: Instance): h.AnySchema => {
    if (plain !== undefined && !reaches!.instance(inst)) return plain.ref(inst)
    const done = built.get(inst)
    if (done) return done
    // A back edge of a recursive type (the checker made sure it is guarded),
    // limited only by the call's nesting depth (spec §9.9).
    if (building.has(inst)) return h.Recursive(inst.key, () => built.get(inst)!)
    building.add(inst)
    // The rule on the value the schema decoded without codecs, then the default host unwrap (e.g. std/uuid#Uuid), then the type's codec.
    const rule = ruleFor(inst)
    let checked: h.AnySchema
    if (plain !== undefined && !reaches!.type(inst.body)) checked = plain.ref(inst)
    else {
      const body = build(inst.body)
      checked = rule === undefined ? body
        : plain !== undefined ? ruled(body, ruleSchema(inst))
        : remember ? remembered(h.ruleChecked(body, inst.definition.id, rule))
        : h.ruleChecked(body, inst.definition.id, rule)
      if (inst.args.length === 0 && inst.definition.id === UUID_ID) checked = h.withJson(checked, { kind: "uuid" })
    }
    const host = unwrapHost && inst.args.length === 0 && inst.definition.id === UUID_ID ? unwrapUuid(checked) : checked
    const schema = inst.args.length === 0 ? withCodec(inst.definition.id, host) : host
    building.delete(inst)
    built.set(inst, schema)
    return schema
  }

  /**
   * A record case by name (`Box BoxRec`, spec §15) puts the record's fields
   * beside `_tag`, where a codec's host type for the record can't go: a codec
   * for the record, or an alias of it, is `codec-unreachable` (§13.4).
   */
  const codecFreeRecord = (tag: string, named: Type): void => {
    for (let t = named; t.kind === "ref"; t = t.instance.body) {
      const { id } = t.instance.definition
      if (t.instance.args.length === 0 && byId.has(id)) {
        throw new HausSchemaFileError(`the codec for ${id} can't apply in the record case ${quoteText(tag)}: a record case's fields sit beside "_tag" in the host value (spec §15)`, 0, 1, 1, "codec-unreachable")
      }
    }
  }

  const fields = (fs: readonly Field[]): h.Fields =>
    Object.fromEntries(fs.map((f) => [f.key, f.optional ? h.Optional(build(f.type)) : build(f.type)]))

  // One schema per type object: arguments are shared, not copied, so a type written once can be
  // reached along exponentially many paths (`P a a` inside `P a a` …) and is built once.
  const builtTypes = new WeakMap<Type, h.AnySchema>()
  const build = (t: Type): h.AnySchema => {
    if (t.kind === "ref") return ref(t.instance)
    const known = builtTypes.get(t)
    if (known) return known
    const schema = plain !== undefined && !reaches!.type(t) ? plain.build(t) : buildNew(t)
    builtTypes.set(t, schema)
    return schema
  }
  const buildNew = (t: Exclude<Type, { kind: "ref" }>): h.AnySchema => {
    switch (t.kind) {
      // The prelude's and std/time's types take codecs too (spec §13.4): a codec for `prelude#Decimal` applies to every Decimal.
      case "builtin":
        return withCodec(`prelude#${t.name}`, builtin(t.name))
      case "std":
        return withCodec(`std/time#${t.name}`, t.name === "Date" ? h.Date : h.StdTime(t.name))
      case "array":
        return h.Array(build(t.item))
      case "map":
        return h.Map(build(t.value))
      case "maybe":
        return h.Maybe(build(t.item))
      case "secret":
        return h.Secret(build(t.item))
      case "record":
        return h.Record(fields(t.fields), { closed: t.closed })
      case "variant": {
        if (isEnum(t.cases) && !t.open) return h.Enum(...t.cases.map((c) => c.tag))
        // `< >` accepts any tag; a closed variant with no tags (`closed < ...E >`, E empty) accepts none.
        if (t.cases.length === 0) return t.open ? h.AnyTag : h.Enum<string[]>()
        const cases = Object.fromEntries(t.cases.map((c) => {
          switch (c.payload.kind) {
            case "none":
              return [c.tag, h.Unit]
            case "record":
              // A record case by name is the named record's schema (a Recursive
              // record while it is being built), so a record that reaches its own
              // case by name (`type C = { s: < S B > }`, `type B = C`) ends.
              if (c.payload.named) {
                codecFreeRecord(c.tag, c.payload.named)
                return [c.tag, build(c.payload.named)]
              }
              return [c.tag, h.Record(fields(c.payload.record.fields), { closed: c.payload.record.closed })]
            case "positional":
              return [c.tag, h.Tuple(...c.payload.items.map(build))]
          }
        }))
        return (t.open ? h.OpenVariant(cases) : h.Variant(cases))
      }
      case "param":
        throw new Error(`type parameter ${t.name} in a concrete type`)
    }
  }

  return { ref, build }
}
