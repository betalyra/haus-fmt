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
import type { LoadCost } from "./load-cost.js"
import * as h from "./schema.js"
import type { Builtin } from "./schema-names.js"
import { Instance, isTypeList, nodesOf, type Case, type Field, type Type, type TypeNode } from "./schema-types.js"
import { reaching } from "./reach.js"
import { run, sub, type Task } from "./task.js"
import type { RuleCheck } from "./rules/compile.js"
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

export type { RuleCheck }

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
 * Whether a type or an instance reaches, through any of its parts, a type that has one of `byId`'s codecs: only
 * those are built again with codecs, the others are shared with the schemas without codecs.
 */
const codecReach = (byId: ReadonlyMap<string, Codec>, unwrapHost: boolean): ((root: Instance | Type) => boolean) =>
  reaching<TypeNode>(
    (x) =>
      isTypeList(x) ? false
      : x instanceof Instance ? x.args.length === 0 && (byId.has(x.definition.id) || (unwrapHost && x.definition.id === UUID_ID))
      : x.kind === "builtin" ? byId.has(`prelude#${x.name}`)
      : x.kind === "std" && byId.has(`std/time#${x.name}`),
    nodesOf,
  )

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
      // It is this package that decodes the shape twice: only the steps of the rules count again.
      const { context } = at
      const { steps, maxSteps, ruleSteps } = context
      context.maxSteps = Infinity
      checked.decode(v, at)
      context.maxSteps = maxSteps
      context.steps = steps + context.ruleSteps - ruleSteps
      at.meter()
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
 * same input decodes to the same value, within the nesting limit where it is
 * no deeper than before, so a ruled type inside another, decoded for its own
 * rule already, is not decoded again for each ruled type around it (spec §15,
 * "The cost of decoding"). Only accepted values are kept, so errors, and
 * their order, are the same as without.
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
      // What is within the nesting limit at a depth is within it at a smaller one, and at any where there is no limit.
      if (known !== undefined && (known.depth >= at.depth || at.maxDepth === Infinity)) return known.value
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
export const builder = (byId: ReadonlyMap<string, Codec>, ruleFor: (inst: Instance) => RuleCheck | undefined, plain: Builder | undefined, cost: LoadCost, remember = false, unwrapHost = false): Builder => {
  const built = new Map<Instance, h.AnySchema>()
  const building = new Set<Instance>()
  const reaches = plain === undefined ? undefined : codecReach(byId, unwrapHost)
  /** With codecs: the schemas without, whose ruled types keep what they decoded for the call. Built when first needed. */
  let forRules: Builder | undefined
  const ruleSchema = (inst: Instance): h.AnySchema => (forRules ??= builder(new Map(), ruleFor, undefined, cost, true, false)).ref(inst)
  /** The schema with the codec for `id` applied, if one is set. */
  const withCodec = (id: string, schema: h.AnySchema): h.AnySchema => byId.get(id)?.apply(schema) ?? schema

  // Tasks (`run`): types refer to each other in chains of any length.
  const ref = (inst: Instance): h.AnySchema => built.get(inst) ?? cost.metered(() => run(refT(inst)))
  const build = (t: Type): h.AnySchema => cost.metered(() => run(buildT(t)))
  function* refT(inst: Instance): Task<h.AnySchema> {
    const done = built.get(inst)
    if (done) return done
    if (plain !== undefined && !reaches!(inst)) return plain.ref(inst)
    // A back edge of a recursive type (the checker made sure it is guarded),
    // limited only by the call's nesting depth (spec §9.9).
    if (building.has(inst)) return h.Recursive(inst.key, () => built.get(inst)!)
    building.add(inst)
    // The rule on the value the schema decoded without codecs, then the default host unwrap (e.g. std/uuid#Uuid), then the type's codec.
    const rule = ruleFor(inst)
    let checked: h.AnySchema
    if (plain !== undefined && !reaches!(inst.body)) checked = plain.ref(inst)
    else {
      const body = yield* sub(buildT(inst.body))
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

  const hasCodec = (inst: Instance): boolean => inst.args.length === 0 && byId.has(inst.definition.id)
  /** Whether a type, or one that its names lead through, has a codec. */
  const nameHasCodec = reaching<Instance>(hasCodec, ({ body }) => (body.kind === "ref" ? [body.instance] : []))
  /**
   * A record case by name (`Box BoxRec`, spec §15) puts the record's fields
   * beside `_tag`, where a codec's host type for the record can't go: a codec
   * for the record, or an alias of it, is `codec-unreachable` (§13.4).
   */
  const codecFreeRecord = (tag: string, named: Type): void => {
    if (byId.size === 0 || named.kind !== "ref" || !nameHasCodec(named.instance)) return
    let inst = named.instance
    while (!hasCodec(inst) && inst.body.kind === "ref") inst = inst.body.instance
    throw new HausSchemaFileError(`the codec for ${inst.definition.id} can't apply in the record case ${quoteText(tag)}: a record case's fields sit beside "_tag" in the host value (spec §15)`, 0, 1, 1, "codec-unreachable")
  }

  function* fieldsT(fs: readonly Field[]): Task<h.Fields> {
    cost.step(fs.length)
    const out: [string, h.AnySchema][] = []
    for (const f of fs) {
      const type = known(f.type) ?? (yield* sub(buildT(f.type)))
      out.push([f.key, f.optional ? h.Optional(type) : type])
    }
    return Object.fromEntries(out)
  }

  // One schema per type object: arguments are shared, not copied, so a type written once can be
  // reached along exponentially many paths (`P a a` inside `P a a` …) and is built once.
  const builtTypes = new Map<Type, h.AnySchema>()
  /** The same for the arguments of a case, which its copies share. */
  const builtLists = new Map<readonly Type[], readonly h.AnySchema[]>()
  const known = (t: Type): h.AnySchema | undefined => (t.kind === "ref" ? built.get(t.instance) : builtTypes.get(t))
  function* buildT(t: Type): Task<h.AnySchema> {
    if (t.kind === "ref") return yield* refT(t.instance)
    const before = builtTypes.get(t)
    if (before) return before
    const schema = plain !== undefined && !reaches!(t) ? plain.build(t) : yield* buildNew(t)
    builtTypes.set(t, schema)
    return schema
  }
  function* buildNew(t: Exclude<Type, { kind: "ref" }>): Task<h.AnySchema> {
    cost.step(1)
    switch (t.kind) {
      // The prelude's and std/time's types take codecs too (spec §13.4): a codec for `prelude#Decimal` applies to every Decimal.
      case "builtin":
        return withCodec(`prelude#${t.name}`, builtin(t.name))
      case "std":
        return withCodec(`std/time#${t.name}`, t.name === "Date" ? h.Date : h.StdTime(t.name))
      case "array":
        return h.Array(yield* sub(buildT(t.item)))
      case "map":
        return h.Map(yield* sub(buildT(t.value)))
      case "maybe":
        return h.Maybe(yield* sub(buildT(t.item)))
      case "secret":
        return h.Secret(yield* sub(buildT(t.item)))
      case "record":
        return h.Record(yield* fieldsT(t.fields), { closed: t.closed })
      case "variant": {
        cost.step(t.cases.length)
        if (isEnum(t.cases) && !t.open) return h.enumOf(t.cases.map((c) => c.tag))
        // `< >` accepts any tag; a closed variant with no tags (`closed < ...E >`, E empty) accepts none.
        if (t.cases.length === 0) return t.open ? h.AnyTag : h.Enum<string[]>()
        const cases: [string, Parameters<typeof h.Variant>[0][string]][] = []
        for (const c of t.cases) {
          const { payload } = c
          if (payload.kind === "none") cases.push([c.tag, h.Unit])
          else if (payload.kind === "positional") {
            let items = builtLists.get(payload.items)
            if (items === undefined) {
              cost.step(payload.items.length)
              const made: h.AnySchema[] = []
              for (const x of payload.items) made.push(known(x) ?? (yield* sub(buildT(x))))
              builtLists.set(payload.items, (items = made))
            }
            cases.push([c.tag, { kind: "tuple", items }]) // `h.Tuple` takes no more than a call's arguments
          } else if (payload.named === undefined) cases.push([c.tag, yield* sub(buildT(payload.record))]) // once, also where a spread copied the case
          else {
            // A record case by name is the named record's schema (a Recursive record while it is being built), so
            // a record that reaches its own case by name (`type C = { s: < S B > }`, `type B = C`) ends.
            codecFreeRecord(c.tag, payload.named)
            cases.push([c.tag, yield* sub(buildT(payload.named))])
          }
        }
        return (t.open ? h.OpenVariant : h.Variant)(Object.fromEntries(cases))
      }
      case "param":
        throw new Error(`type parameter ${t.name} in a concrete type`)
    }
  }

  return { ref, build }
}
