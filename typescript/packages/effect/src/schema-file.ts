/**
 * Effect schemas from haus schema files (`.schema.haus`).
 *
 *   const { text, options } = schemaFileAt(path, nodeFiles)   // @haus-fmt/haus/internal, @haus-fmt/haus/node
 *   const { schemas } = Haus.compileSchemaFile(text, options)
 *   const order = yield* Haus.decode(schemas.Order)(data)
 *
 * and the matching TypeScript declarations, for typed imports of schema files
 * (`schemaDeclarations`). Both follow the same mapping:
 *
 *   String → string            Int, Int64, UInt64 → bigint     other Int*, Float* → number
 *   Decimal → string ("19.90") Bool → boolean                   Bytes → Uint8Array
 *   Maybe a → Option<A>        Array a → readonly A[]           Map v → { [key: string]: V }
 *   { a: T, b?: T }            → { readonly a: T; readonly b?: T }   (closed { … } rejects other fields)
 *   < Debug | Info >           → "Debug" | "Info"                     (only tags without payload)
 *   < Circle { r: Float64 } | Empty > → { _tag: "Circle"; r: number } | { _tag: "Empty" }
 *   < Point Float64 Float64 > → { _tag: "Point"; values: readonly [number, number] }
 *   < Odd { _tag: Int32 } >   → { _tag: "Odd"; value: { _tag: number } } (a payload with a field _tag: nested)
 *   open variants              → … | Unknown                          (other tags kept as raw values)
 *   < >                        → string | Unknown                     (any tag: bare tags as their name)
 *   std/time types → string, the text as written
 *   Any → Haus.Value (Haus.Any: the parsed value, unchanged)
 *   Secret a → Redacted<A> (Schema.Redacted: shows <redacted>; errors never show the value)
 *
 * Attributes don't change the schemas (spec §15); `@deprecated` becomes a
 * JSDoc `@deprecated` in the declarations.
 *
 * Every default keeps the value (spec §13.4). Codecs (codec.ts) replace named
 * types: `fromSchemaFile(file, { codecs })` builds the schemas with their
 * types, and the declarations make every type a function of the codecs'
 * types (`Root<C>`, through `Lookup`). The lossy host types of Effect are
 * codecs too: `Haus.decimalAsBigDecimal` (`prelude#Decimal`),
 * `Haus.instantAsDateTime` and `Haus.zonedDateTimeAsDateTime`.
 */
import {
  buildingCost, definitionDoc, deprecatedDoc, describeType, nameCounter, nodesOf, parseSchemaFile, partsOf as typesIn, quoteText, reaching, writtenTypes, type Builtin, type Case, type Definition, type Field, type Instance, type ParseSchemaOptions,
  type Payload, type SchemaFile, type StdType, type Type, type TypeNode,
} from "@haus-fmt/haus/internal"
import { Schema } from "effect"
import { applyCodec, entries, idOf, listedOnly, setId, type AnyCodec, type CodecEntry, type Named } from "./codec.js"
import { BARE_TAG, CLOSED, EMPTY_RECORD, NESTED, NUMBER, RULE, SECRET, STRICT, UUID, VALUES, type RuleCheck } from "./convert.js"
import { CODE, HausConfigError, schemaErrorOf } from "./errors.js"
import { unwrapUuid, UUID_ID } from "./uuid.js"

// Circular import: only used when a schema file is compiled, after both modules have loaded.
import * as Haus from "./index.js"

export interface CompiledSchemaFile {
  readonly file: SchemaFile
  /** Effect schemas of the file's non-generic types, by name. Which types each holds is only known at run time, so any codec is accepted. */
  readonly schemas: Readonly<Record<string, Schema.Codec<unknown> & { readonly "~haus.ids"?: string }>>
  /** Types that describe a whole file as a stream of values (`type Events = Stream Event`). */
  readonly streams: ReadonlySet<string>
}

export type { RuleCheck }

export interface FromSchemaFileOptions {
  /** Codecs whose types replace the named types they target. */
  readonly codecs?: ReadonlyArray<AnyCodec>
  /** The rules to check, by type id (`Haus.compile` gives every rule of the schema): on the haus value, before Effect decodes it (so before any codec). */
  readonly rules?: ReadonlyMap<string, RuleCheck>
}

/**
 * @internal Parse a schema file and build Effect schemas for its types,
 * without their rules: for tests and tools. Programs compile `Sources`
 * (`Haus.compile`), which checks the rules. Throws HausSchemaFileError.
 */
export const compileSchemaFile = (text: string, options: ParseSchemaOptions = {}): CompiledSchemaFile =>
  fromSchemaFile(parseSchemaFile(text, options))

const stdId = (name: StdType) => `std/time#${name}`

const isEnum = (cases: readonly Case[]) => cases.length > 0 && cases.every((c) => c.payload.kind === "none")

/**
 * Whether a case's record payload has a field named `_tag`, which can't go
 * beside the tag: its fields are then nested, `{ _tag: "Odd", value: { _tag: 1 } }`.
 */
const nestsPayload = (fs: readonly Field[]) => fs.some((f) => f.key === "_tag")

const INTS: Partial<Record<Builtin, readonly [number, number]>> = {
  Int8: [-128, 127],
  Int16: [-32768, 32767],
  Int32: [-2147483648, 2147483647],
  UInt8: [0, 255],
  UInt16: [0, 65535],
  UInt32: [0, 4294967295],
}

/**
 * A whole number in range, as a JS number: `1e2` and `1.0` are not whole
 * numbers (spec §15). The converter only gives whole numbers, so one that
 * isn't a safe integer is out of range.
 */
const smallInt = ([minimum, maximum]: readonly [number, number]) =>
  Schema.Number.annotate({ [NUMBER]: "Int" }).check(Schema.isInt({ [CODE]: "out-of-range" }), Schema.isBetween({ minimum, maximum }))

/** A schema file's `String`: only a haus string. */
const strictString = Schema.String.annotate({ [STRICT]: true })

const builtin = (name: Builtin): Schema.Top => {
  const range = INTS[name]
  if (range) return smallInt(range)
  switch (name) {
    case "String":
      return strictString
    case "Bytes":
      return Schema.Uint8Array
    case "Bool":
      return Schema.Boolean
    case "Decimal":
      return Haus.Decimal
    case "Int":
      return Schema.BigInt
    case "Int64":
      return Schema.BigInt.check(Schema.isBetweenBigInt({ minimum: -(2n ** 63n), maximum: 2n ** 63n - 1n }))
    case "UInt64":
      return Schema.BigInt.check(Schema.isBetweenBigInt({ minimum: 0n, maximum: 2n ** 64n - 1n }))
    case "Float32":
      return Haus.Float32
    case "Any":
      return Haus.Any
    default:
      // @effect-diagnostics-next-line schemaNumber:off -- Float64 includes NaN and the infinities (spec §15)
      return Schema.Number
  }
}

/** The id codecs use for a type of the prelude: `prelude#Int`. */
const preludeId = <N extends Builtin>(name: N): `prelude#${N}` => `prelude#${name}`

const preludeSchemas = new Map<Builtin, Schema.Top>()

/**
 * The schema of a type of the prelude, as schema files decode it: the target
 * of a codec for it (spec §13.4), which then applies to every one of its
 * values, in the types of packages too.
 *
 *   const Ints = Haus.codec(Haus.prelude("Int"), (base) => base.pipe(Schema.check(...)))
 *
 * `Decimal` is `Haus.Decimal`.
 */
export const prelude = <N extends Builtin>(name: N): Named<Schema.Top, `prelude#${N}`> => {
  let s = preludeSchemas.get(name)
  if (s === undefined) {
    // A schema of its own (annotate makes a new one), so that its id is not on a schema shared with other uses.
    s = name === "Decimal" ? Haus.Decimal : setId(builtin(name).annotate({}), preludeId(name))
    preludeSchemas.set(name, s)
  }
  return s as Named<Schema.Top, `prelude#${N}`>
}

/** `< >`, any tag: a bare tag decodes to its name, other tags to Unknown. */
const AnyTag = Schema.String.annotate({ [BARE_TAG]: true })

/** Where a schema came from: so that `withCodecs` can build it again with codecs (and the same rules). */
const sources = new WeakMap<object, { readonly file: SchemaFile; readonly name: string; readonly rules: ReadonlyMap<string, RuleCheck> | undefined }>()
const rebuilt = new WeakMap<SchemaFile, Map<string, CompiledSchemaFile>>()
const entryIds = new WeakMap<CodecEntry, number>()
let nextEntry = 0

/**
 * `schema` with codecs: built again from its schema file, with the codecs'
 * types for the named types they target (cached). A named type's own schema
 * (`Haus.Date`, a type of a schema file) takes its codec directly.
 */
export const withCodecs = (schema: Schema.Top, codecs: ReadonlyArray<AnyCodec>): Schema.Top => {
  const byId = entries(codecs)
  const source = sources.get(schema)
  if (!source) {
    const own = byId.get(idOf(schema) ?? "")
    if (own) return applyCodec(own, schema)
    throw new HausConfigError({ message: "Haus: codecs apply to schemas of .schema.haus files (and Haus.Date & co.); this schema has no schema file" })
  }
  const key = [...byId.values()].map((e) => {
    let n = entryIds.get(e)
    if (n === undefined) entryIds.set(e, (n = nextEntry++))
    return n
  }).sort().join(",")
  let cache = rebuilt.get(source.file)
  if (!cache) rebuilt.set(source.file, (cache = new Map()))
  let compiled = cache.get(key)
  if (!compiled) {
    if (cache.size > 64) cache.clear()
    compiled = fromSchemaFile(source.file, source.rules === undefined ? { codecs } : { codecs, rules: source.rules })
    cache.set(key, compiled)
  }
  return compiled.schemas[source.name]!
}

/** Whether a closed record stands in a type, at any depth and through names. */
const holdsClosed = reaching<TypeNode>((t) => "kind" in t && t.kind === "record" && t.closed, nodesOf)

/** Types inside each other built in one go; deeper ones are suspended schemas, as those of recursive types are. Effect goes through a schema recursively. */
const MAX_BUILT_DEPTH = 64

/** Build Effect schemas for an already checked schema file. */
export const fromSchemaFile = (file: SchemaFile, options: FromSchemaFileOptions = {}): CompiledSchemaFile => {
  const byId = options.codecs ? entries(options.codecs) : new Map<string, CodecEntry>()
  const built = new Map<Instance, Schema.Top>()
  const building = new Set<Instance>()
  /** The meter of building them (spec §14, "A meter for loading"). */
  const cost = buildingCost(file)

  /** A named type with its codec, if there is one. */
  const named = (id: string, base: Schema.Top): Schema.Top => {
    const c = byId.get(id)
    return c ? applyCodec(c, base) : base
  }

  /**
   * A named type with its rule, if it has one: run on the haus
   * value (convert.ts), as `@haus-fmt/haus` decodes it without codecs, before
   * Effect decodes it, and on the value encoded. A value it rejects is
   * `rule-rejected` (encoding: `cannot-encode`) with the rule's reason and the type's id
   * (rules.md §9.5, spec §17).
   */
  const checked = (id: string, base: Schema.Top): Schema.Top => {
    const rule = options.rules?.get(id)
    return rule === undefined ? base : base.annotate({ [RULE]: rule })
  }

  const std = (name: StdType): Schema.Top => named(stdId(name), Haus[name])

  const ref = (inst: Instance): Schema.Top => {
    const done = built.get(inst)
    if (done) return done
    // A back edge of a recursive type.
    if (building.has(inst)) return Schema.suspend(() => built.get(inst)!)
    building.add(inst)
    const schema = measured(() => {
      const base = build(inst.body).annotate({ identifier: inst.key })
      // Codecs and rules target named types without arguments, by id: the rule first, on what the type's schema decoded (packages.md §6).
      if (inst.args.length > 0) return base
      const ruled = checked(inst.definition.id, base)
      const host = inst.definition.id === UUID_ID ? unwrapUuid(ruled.annotate({ [UUID]: true })) : ruled
      // Asked only for a codec's type: it goes through all that the type reaches.
      return named(inst.definition.id, setId(byId.has(inst.definition.id) && holdsClosed(inst) ? listedOnly(host) : host, inst.definition.id))
    })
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
   * that targets the record, or an alias of it, is an error there (§13.4):
   * a HausSchemaError with the code `codec-unreachable`, thrown when the codecs are given.
   */
  const codecFreeRecord = (tag: string, t: Type): void => {
    if (byId.size === 0 || t.kind !== "ref" || !nameHasCodec(t.instance)) return
    let inst = t.instance
    while (!hasCodec(inst) && inst.body.kind === "ref") inst = inst.body.instance
    throw schemaErrorOf(`the codec for ${inst.definition.id} can't apply in the record case ${quoteText(tag)}: a record case's fields sit beside "_tag" in the host value (spec §15)`, "codec-unreachable")
  }

  const fields = (fs: readonly Field[], field: (f: Field) => Schema.Top = (f) => build(f.type)): Schema.Struct.Fields => {
    cost.step(fs.length)
    return Object.fromEntries(fs.map((f) => [f.key, f.optional ? Schema.optionalKey(field(f)) : field(f)]))
  }

  /**
   * The fields of a record case by name, built once per record. A record
   * that reaches its own case by name (`type C = { s: < S B > }`, `type B =
   * C`) gets the fields of the case inside it as suspended schemas.
   */
  const caseFields = new Map<Extract<Type, { kind: "record" }>, ReadonlyMap<string, Schema.Top>>()
  const buildingCase = new Set<Type>()
  const namedCaseFields = (record: Extract<Type, { kind: "record" }>): Schema.Struct.Fields => {
    if (buildingCase.has(record)) return fields(record.fields, (f) => Schema.suspend(() => caseFields.get(record)!.get(f.key)!))
    if (!caseFields.has(record)) {
      buildingCase.add(record)
      caseFields.set(record, new Map(record.fields.map((f) => [f.key, build(f.type)])))
      buildingCase.delete(record)
    }
    const done = caseFields.get(record)!
    return fields(record.fields, (f) => part(done.get(f.key)!))
  }

  /** Each type once: spreads bring one to many places. */
  const builtTypes = new Map<Type, Schema.Top>()
  /** Types to build when those around them are: names, and types that spreads put inside each other, nest as deep as the schema is long. */
  const later: Type[] = []
  let depth = 0
  /** How many schemas nest in each one built, and in the parts found so far of the one being built. */
  const heights = new Map<Schema.Top, number>()
  let tallest = 0
  const measured = (make: () => Schema.Top): Schema.Top => {
    const around = tallest
    tallest = 0
    const schema = make()
    heights.set(schema, tallest + 1)
    tallest = around
    return schema
  }
  /** `schema` as a part of another one: suspended where too many nest in it. */
  const part = (schema: Schema.Top): Schema.Top => {
    const height = heights.get(schema) ?? 0
    if (height >= MAX_BUILT_DEPTH) return Schema.suspend(() => schema)
    tallest = Math.max(tallest, height)
    return schema
  }
  const build = (t: Type): Schema.Top => {
    const known = t.kind === "ref" ? built.get(t.instance) : builtTypes.get(t)
    if (known !== undefined) return part(known)
    if (depth >= MAX_BUILT_DEPTH && t.kind !== "builtin" && t.kind !== "std") {
      later.push(t)
      return Schema.suspend(() => build(t))
    }
    depth++
    const schema = t.kind === "ref" ? ref(t.instance) : measured(() => buildNew(t))
    depth--
    if (t.kind !== "ref") builtTypes.set(t, schema)
    return part(schema)
  }
  const buildNew = (t: Exclude<Type, { kind: "ref" }>): Schema.Top => {
    cost.step(1 + (t.kind === "variant" ? t.cases.length : 0))
    switch (t.kind) {
      case "builtin":
        // Every type of the prelude is a named type that codecs can replace (Haus.decimalAsBigDecimal, spec §13.4).
        return named(preludeId(t.name), builtin(t.name))
      case "std":
        return std(t.name)
      case "array":
        return Schema.Array(build(t.item))
      case "map":
        return Schema.Record(Schema.String, build(t.value))
      case "maybe":
        return Schema.Option(build(t.item))
      case "secret":
        // The haus type, for errors that name it without showing the value.
        return Schema.Redacted(build(t.item)).annotate({ [SECRET]: describeType(t.item) })
      case "record": {
        const s = Schema.Struct(fields(t.fields))
        return t.closed ? s.annotate({ [CLOSED]: true }) : s
      }
      case "variant": {
        if (isEnum(t.cases)) {
          const literals = Schema.Literals(t.cases.map((c) => c.tag))
          return t.open ? Haus.OpenUnion([literals]) : literals
        }
        const members = t.cases.map((c): Schema.Top => {
          let member = builtCases.get(c)
          if (member === undefined) builtCases.set(c, (member = measured(() => buildCase(c))))
          tallest = Math.max(tallest, heights.get(member)!)
          return member
        })
        if (t.open) return Haus.OpenUnion(members.length === 0 ? [AnyTag] : members)
        return members.length === 1 ? members[0]! : Schema.Union(members)
      }
      case "param":
        throw new Error(`type parameter ${t.name} in a concrete type`)
    }
  }
  /** Each case once: a spread copies it to other variants. */
  const builtCases = new Map<Case, Schema.Top>()
  const buildCase = (c: Case): Schema.Top => {
    switch (c.payload.kind) {
      case "none":
        return Schema.TaggedStruct(c.tag, {})
      case "record": {
        const { record, named: as } = c.payload
        if (as) codecFreeRecord(c.tag, as)
        const closed = (s: Schema.Top) => (record.closed ? s.annotate({ [CLOSED]: true }) : s)
        const fs = as ? namedCaseFields(record) : fields(record.fields)
        // A payload with a field `_tag` can't put its fields beside the tag: they go in `value`.
        if (nestsPayload(record.fields)) return Schema.TaggedStruct(c.tag, { value: closed(Schema.Struct(fs)) }).annotate({ [NESTED]: true })
        const struct = closed(Schema.TaggedStruct(c.tag, fs))
        return record.fields.length === 0 ? struct.annotate({ [EMPTY_RECORD]: true }) : struct
      }
      case "positional":
        cost.step(c.payload.items.length)
        return Schema.TaggedStruct(c.tag, { values: Schema.Tuple(c.payload.items.map((t) => build(t))) }).annotate({ [VALUES]: true })
    }
  }

  const schemas: Record<string, Schema.Codec<unknown>> = {}
  const streams = new Set<string>()
  cost.metered(() => {
    for (const d of file.definitions) if (d.params.length === 0) ref(d.template) // generic types have no schema of their own
    for (let t = later.pop(); t !== undefined; t = later.pop()) build(t)
  })
  for (const d of file.definitions) {
    if (d.params.length > 0) continue
    const schema = ref(d.template)
    if (!options.codecs) sources.set(schema, { file, name: d.name, rules: options.rules })
    Object.defineProperty(schemas, d.name, { value: schema as Schema.Codec<unknown>, enumerable: true })
    if (d.template.stream) streams.add(d.name)
  }
  return { file, schemas, streams }
}

// ── TypeScript declarations ──────────────────────────────────

export interface DeclarationOptions {
  /** Module specifier to import Effect's types from (default "effect"). */
  readonly effect?: string
  /** Module specifier to import this package's types from (default "@haus-fmt/effect"). */
  readonly haus?: string
}

const KEY = /^[A-Za-z_$][A-Za-z0-9_$]*$/
const prop = (k: string) => (KEY.test(k) ? k : JSON.stringify(k))

/** JSDoc for a definition: its comment and its haus source, and `@deprecated` when it is (the core's). */
export { definitionDoc }

/** The TypeScript type of a prelude type's values, without a codec. */
const builtinType = (name: Builtin): string => {
  switch (name) {
    case "String":
      return "string"
    case "Decimal":
      return "Haus$.Decimal"
    case "Bytes":
      return "globalThis.Uint8Array"
    case "Bool":
      return "boolean"
    case "Int":
    case "Int64":
    case "UInt64":
      return "bigint"
    case "Any":
      return "Haus$.Value"
    default:
      return "number"
  }
}

/** The codec map parameter of every declared type. `$` can't appear in haus names, so it never clashes. */
const C = "C$"

/** Ids of the named types a type contains, at any depth (codecs may replace them), its own first. */
const idsIn = (d: Definition, counted: (id: string, extra?: number) => string): readonly string[] => {
  const ids = new Set([d.id])
  const found = (id: string) => void (ids.has(id) || ids.add(counted(id)))
  const seen = new Set<Type>([d.template.body])
  for (const t of seen) {
    if (t.kind === "builtin") found(preludeId(t.name))
    else if (t.kind === "std") found(stdId(t.name))
    else if (t.kind === "ref") {
      if (t.instance.args.length === 0) found(t.instance.definition.id)
      for (const a of t.instance.args) seen.add(a)
    }
    for (const part of typesIn(t)) seen.add(part)
    counted("", 2) // each definition goes through all that it reaches
  }
  return [...ids]
}

/**
 * A TypeScript module declaring the file's types (`export type Order<C$ = {}> = …`)
 * and their Effect schemas (`export declare const Order: Haus.Named<…>`).
 *
 * Every type takes the map of codec types `C$` (id → type, see
 * `Haus.Lookup`); without codecs it is `{}`: the types of the schema.
 * Imported types are declared here too (not exported), so the module needs
 * no other schema module. Generic types are declared as generic type
 * aliases.
 */
export const schemaDeclarations = (file: SchemaFile, options: DeclarationOptions = {}): string => {
  const used = new Set<string>()

  // Every definition the file's types refer to, and the large types that spreads bring to several places (as the core's).
  const { definitions: defs, shared } = writtenTypes(file.definitions)
  const counted = nameCounter()
  const sharedNames = new Map([...shared].map((t, i) => [t, `Shared$${i + 1}`] as const))

  // Names: the file's own and imported types keep theirs; other files' types get a suffix if needed.
  const names = new Map<Definition, string>()
  const taken = new Set<string>()
  for (const d of file.definitions) names.set(d, d.name), taken.add(d.name)
  for (const [name, d] of file.imported) names.set(d, name), taken.add(name)
  for (const d of defs) {
    if (names.has(d)) continue
    let n = d.name
    for (let i = 1; taken.has(n); i++) n = `${d.name}$${i}`
    names.set(d, n)
    taken.add(n)
  }

  const paramName = (p: string) => {
    const n = p[0]!.toUpperCase() + p.slice(1)
    return taken.has(n) ? `${n}_` : n
  }

  const unknownType = "Haus$.Unknown"

  const nameOf = (inst: Instance): string => `${names.get(inst.definition) ?? inst.definition.name}<${[...inst.args.map(print), C].join(", ")}>`
  /** A record case's payload: its fields beside the tag, or, where the record has a name, that (it may be the type itself). */
  const recordCase = (tag: string, { named, record: r }: Extract<Payload, { kind: "record" }>): string => {
    const name = named?.kind === "ref" ? nameOf(named.instance) : sharedNames.has(r) ? `${sharedNames.get(r)!}<${C}>` : undefined
    if (nestsPayload(r.fields)) return `{ ${tag}; readonly value: ${name ?? record(r.fields)} }`
    return name === undefined ? `{ ${[tag, ...fieldList(r.fields)].join("; ")} }` : `{ ${tag} } & ${name}`
  }
  const print = (t: Type): string => (sharedNames.has(t) ? `${sharedNames.get(t)!}<${C}>` : written(t))
  const written = (t: Type): string => {
    switch (t.kind) {
      case "builtin":
        // Every type of the prelude can have a codec (spec §13.4).
        return `Haus$.Lookup<${C}, ${JSON.stringify(preludeId(t.name))}, ${builtinType(t.name)}>`
      case "std":
        return `Haus$.Lookup<${C}, ${JSON.stringify(stdId(t.name))}, Haus$.${t.name}>`
      case "array":
        return `ReadonlyArray<${print(t.item)}>`
      case "map":
        return `{ readonly [key: string]: ${print(t.value)} }`
      case "maybe":
        return used.add("Option"), `Option$.Option<${print(t.item)}>`
      case "secret":
        return used.add("Redacted"), `Redacted$.Redacted<${print(t.item)}>`
      case "record":
        return record(t.fields)
      case "variant": {
        if (t.cases.length === 0 && t.open) return `string | ${unknownType}`
        const cases = isEnum(t.cases)
          ? t.cases.map((c) => deprecatedDoc(c.attributes) + JSON.stringify(counted(c.tag)))
          : t.cases.map((c) => {
            const tag = `${deprecatedDoc(c.attributes)}readonly _tag: ${JSON.stringify(counted(c.tag))}`
            switch (c.payload.kind) {
              case "none":
                return `{ ${tag} }`
              case "record":
                return recordCase(tag, c.payload)
              case "positional":
                return `{ ${tag}; readonly values: readonly [${c.payload.items.map(print).join(", ")}] }`
            }
          })
        return [...cases, ...(t.open ? [unknownType] : [])].join(" | ") || "never"
      }
      case "ref":
        return nameOf(t.instance)
      case "param":
        return paramName(t.name)
    }
  }
  const fieldList = (fs: readonly Field[]) => fs.map((f) => `${deprecatedDoc(f.attributes)}readonly ${prop(counted(f.key))}${f.optional ? "?" : ""}: ${print(f.type)}`)
  const record = (fs: readonly Field[]) => (fs.length === 0 ? "{}" : `{ ${fieldList(fs).join("; ")} }`)

  const own = new Set(file.definitions)
  const out: string[] = []
  for (const d of defs) {
    const name = names.get(d)!
    const exported = own.has(d) ? "export " : ""
    const stream = d.template.stream ? "A stream: a file of values of this type.\n\n" : ""
    const from = own.has(d) ? "" : `From ${d.module ?? "another file"} (${d.id}).\n\n`
    const params = [...d.params.map(paramName), `${C} = {}`].join(", ")
    const body = d.id === UUID_ID ? "Haus$.Uuid" : print(d.template.body)
    // Codecs replace named types without arguments.
    const type = d.params.length === 0 ? `Haus$.Lookup<${C}, ${JSON.stringify(d.id)}, ${body}>` : body
    out.push(`${definitionDoc(d, from + stream)}${exported}type ${name}<${params}> = ${type};\n`)
    if (own.has(d) && d.params.length === 0) {
      used.add("Schema")
      const ids = idsIn(d, counted).map((id) => JSON.stringify(id)).join(" | ")
      out.push(`interface ${name}$F extends Haus$.TypeLambda { readonly type: ${name}<this["C"]> }\n`)
      out.push(`${definitionDoc(d, `The Effect schema of ${d.name}.\n\n`)}export declare const ${name}: Haus$.Named<Schema$.Codec<${name}>, ${JSON.stringify(d.id)}, ${name}$F, ${ids}>;\n`)
    }
  }
  for (const [t, name] of sharedNames) out.push(`type ${name}<${C} = {}> = ${written(t)};\n`)
  const imports = [...used].sort().map((n) => `${n} as ${n}$`)
  const head = (imports.length ? `import type { ${imports.join(", ")} } from ${JSON.stringify(options.effect ?? "effect")};\n` : "") +
    `import type * as Haus$ from ${JSON.stringify(options.haus ?? "@haus-fmt/effect")};\n`
  return head + out.join("")
}
