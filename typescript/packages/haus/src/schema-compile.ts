/**
 * Schemas from schema files: the types of a `.schema.haus` file as haus
 * schemas (schema.ts), which are also Standard Schemas.
 *
 *   const { text, options } = readSchemaFile(path)   // from @haus-fmt/haus/node
 *   const { schemas } = compileSchemaFile(text, options)
 *   const order = h.parse(schemas.Order, data)
 *
 * and the matching TypeScript declarations (`schemaDeclarations`), for typed
 * imports of schema files. Both follow the same mapping, close to the plain
 * view of data without a schema:
 *
 *   String → string             Int, Int64, UInt64 → bigint                    Int8 … UInt32 → number
 *   Decimal → string ("19.90")  Float32, Float64 → number                     Bool → boolean
 *   Bytes → Uint8Array          Array a → readonly A[]
 *   Maybe a → Maybe<A>: { _tag: "None" } | { _tag: "Some"; value: A }   (tagged, like other variants)
 *   Map v → ReadonlyMap<string, V>                                            std/time types → string (as written)
 *   { a: T, b?: T } → { readonly a: T; readonly b?: T }                       (closed { … } rejects other fields)
 *   < Debug | Info > → "Debug" | "Info"                                       (closed, only tags without payload)
 *   < Circle { r: Float64 } | Empty > → { _tag: "Circle"; r: number } | { _tag: "Empty" }
 *   < Point Float64 Float64 > → { _tag: "Point"; values: readonly [number, number] }
 *   < Odd { _tag: Int32 } > → { _tag: "Odd"; value: { _tag: number } }        (a payload with a field _tag: nested)
 *   open variants → … | Unknown                                               (other tags kept as raw values)
 *   < > → string | Unknown                                                    (any tag: a bare tag as its name)
 *   Any → Value (the parsed value, unchanged)                                 Secret a → Secret<A> (shows <redacted>; expose())
 *
 * Attributes don't change the schemas (spec §15). `@deprecated` becomes a
 * JSDoc `@deprecated` in the declarations.
 *
 * Codecs (spec §13.4) choose another host type for named types, by id:
 *
 *   compileSchemaFile(text, { ...options, codecs: [instantAsDate] })
 */
import { groupSchemas } from "./codegen.js"
import { unusedCodecs, type CodecWarning } from "./codec-ids.js"
import { HausConfigError, HausRuleRejectedError } from "./errors.js"
import * as h from "./schema.js"
import { builder, isEnum, type Builder, type Codec, type RuleCheck } from "./schema-build.js"
import { buildingCost, deprecation, parseSchemaFile, type Attribute, type Builtin, type Definition, type Field, type Instance, type ParseSchemaOptions, type Payload, type SchemaFile, type Type } from "./schema-file.js"
import { writtenTypes } from "./shared-types.js"
import { UUID_ID } from "./uuid.js"
import type { Value } from "./value.js"

export type { Codec, RuleCheck } from "./schema-build.js"

export interface CompiledSchemaFile {
  readonly file: SchemaFile
  /** Schemas of the file's non-generic types, by name. */
  readonly schemas: Readonly<Record<string, h.Schema<unknown>>>
  /** Types that describe a whole file as a stream of values (`type Events = Stream Event`). */
  readonly streams: ReadonlySet<string>
  /**
   * Warnings about the codecs given (spec §13.4): `unused-codec` for each
   * codec whose id no type has (`@haus-fmt/money@2#Money` when the schema
   * imports major 1), which never runs. The warnings of the schema text
   * itself are `file.warnings`.
   */
  readonly warnings: readonly CodecWarning[]
  /** The schema of any instance of the file's types (an imported package's type too), with its rules and codecs. */
  readonly schemaOf: (inst: Instance) => h.AnySchema
  /** @internal The schema of any type written in the file (`Array Line`): for tools that read data at a place inside a value. */
  readonly schemaOfType: (type: Type) => h.AnySchema
  /**
   * @internal The rule of a type, if it has one, as a check of the haus
   * value at the type's place: the value decoded by the type's schema
   * without codecs (rules.md §2.3), and the rule run on that. Gives why
   * the rule rejects it, or undefined; a value not of the type's schema at all
   * is a HausDecodeError. For libraries built on this one (Effect), whose
   * rules see this decoding.
   */
  readonly ruleOf: (inst: Instance) => RuleOfValue | undefined
}

/** @internal Why a type's rule rejects a value, or undefined. The checks of one value and its parts share a `session`, in which each part is decoded once. */
export type RuleOfValue = (value: Value, session?: h.RuleSession) => string | undefined

export interface FromSchemaFileOptions {
  /**
   * Codecs, applied wherever their type occurs, inside imported packages too,
   * and to the prelude's and std/time's types (`prelude#Decimal`,
   * `std/time#Instant`). A codec for an id no type has never runs: the
   * warning `unused-codec`; two for one type are an error.
   *
   * An outer codec (for `Money`) is given the host value of a part that has a
   * codec of its own (your `Currency` host type), as built inside out
   * (spec §13.4).
   */
  readonly codecs?: readonly Codec[] | undefined
}

export interface CompileOptions extends ParseSchemaOptions, FromSchemaFileOptions {}

/** Parse a schema file and build haus schemas for its types. Throws HausSchemaFileError. */
export const compileSchemaFile = (text: string, options: CompileOptions = {}): CompiledSchemaFile =>
  fromSchemaFile(parseSchemaFile(text, options), options)

/** The codecs by id; two for one type are an error. */
const codecsById = (codecs: readonly Codec[]): ReadonlyMap<string, Codec> => {
  const byId = new Map<string, Codec>()
  for (const c of codecs) {
    if (byId.has(c.id)) throw new Error(`two codecs for ${c.id}`)
    byId.set(c.id, c)
  }
  return byId
}

/** Build haus schemas for an already checked schema file. */
export const fromSchemaFile = (file: SchemaFile, options: FromSchemaFileOptions = {}): CompiledSchemaFile => {
  const byId = codecsById(options.codecs ?? [])
  // Rules and codecs target named types without arguments, by id.
  const ruleFor = (inst: Instance): RuleCheck | undefined => (inst.args.length === 0 ? inst.definition.rule : undefined)
  const cost = buildingCost(file)
  // The schemas without codecs or host unwraps: what every rule is handed (rules.md §2.3).
  const plain = builder(new Map(), ruleFor, undefined, cost, false, false)
  const engine = byId.size === 0 && !file.typeIds.has(UUID_ID) ? plain : builder(byId, ruleFor, plain, cost, false, true)

  // As `plain`, but a part decoded for its own rule is kept for the rules around it (`RuleSession`).
  let remembering: Builder | undefined
  const ruleOf = (inst: Instance): RuleOfValue | undefined => {
    if (ruleFor(inst) === undefined) return undefined
    const schema = (remembering ??= builder(new Map(), ruleFor, undefined, cost, true)).ref(inst)
    return (value, session = h.ruleSession()) => {
      try {
        schema.decode(value, h.At.nested(session, 0))
        return undefined
      } catch (e) {
        if (e instanceof HausRuleRejectedError && e.type === inst.definition.id && e.path.length === 0) return e.reason
        throw e
      }
    }
  }

  const schemas: Record<string, h.Schema<unknown>> = {}
  const streams = new Set<string>()
  for (const d of file.definitions) {
    if (d.params.length > 0) continue // generic types have no schema of their own
    Object.defineProperty(schemas, d.name, { value: engine.ref(d.template), enumerable: true })
    if (d.template.stream) streams.add(d.name)
  }
  // Generated together when one of them is first used (codegen.ts).
  groupSchemas(schemas)
  return { file, schemas, streams, warnings: unusedCodecs(file, byId.keys()), schemaOf: engine.ref, schemaOfType: engine.build, ruleOf }
}

// ── TypeScript declarations ──────────────────────────────────

const KEY = /^[A-Za-z_$][A-Za-z0-9_$]*$/
const prop = (k: string) => (KEY.test(k) ? k : JSON.stringify(k))
const escapeDoc = (text: string) => text.replaceAll("*/", "*\\/")
const comment = (body: string) => `/**\n * ${escapeDoc(body).split("\n").join("\n * ")}\n */\n`

/** The JSDoc tag for `@deprecated` attributes, or "". */
const deprecatedTag = (attributes: readonly Attribute[] | undefined): string => {
  const message = deprecation(attributes)
  return message === undefined ? "" : `@deprecated${message ? ` ${message}` : ""}`
}

/** An inline JSDoc `/** @deprecated … *\/ ` for a deprecated field or case, or "". */
export const deprecatedDoc = (attributes: readonly Attribute[] | undefined): string => {
  const tag = deprecatedTag(attributes)
  return tag ? `/** ${escapeDoc(tag)} */ ` : ""
}

/** JSDoc for a definition: its comment and its haus source, and `@deprecated` when it is. */
export const definitionDoc = (d: Definition, extra = ""): string => {
  const tag = deprecatedTag(d.attributes)
  return comment(`${extra}${"```haus-schema\n"}${d.source}\n${"```"}${tag ? `\n${tag}` : ""}`)
}

/** The most characters of names that declarations write: long names, copied by many spreads, can be far longer than the schema. */
const MAX_NAMES_WRITTEN = 64 * 1024 * 1024

/**
 * Counts the names a generator writes (`extra`: other work, counted with them), and refuses a schema whose code would
 * be too long: its own limit, not one of haus (spec §14, "Generated code").
 */
export const nameCounter = (): ((name: string, extra?: number) => string) => {
  let written = 0
  return (name, extra = 0) => {
    written += name.length + extra
    if (written > MAX_NAMES_WRITTEN) throw new HausConfigError("the declarations of this schema would be too long: its types repeat too many names")
    return name
  }
}

export interface DeclarationOptions {
  /** Module specifier to import this package's types from (default "@haus-fmt/haus"). */
  readonly haus?: string
}

/** As `Schema.declarations` and @haus-fmt/import write a module. */
export interface ModuleOptions extends DeclarationOptions {
  /** Whether the handles are made in the module (a `.ts` file, which a program runs) or only declared (for a module made another way). Default: declared. */
  readonly handles?: "made" | "declared"
}

/**
 * A TypeScript module declaring the file's types and their handles:
 *
 *   export type Order<H$ = {}> = { readonly placed: h$.Host<H$, "std/time#Instant", string>; … }
 *   export interface Order$ extends h$.TypeLambda { readonly type: h$.Host<this["hosts"], "./app/order#Order", Order<this["hosts"]>> }
 *   export declare const Order: h$.Type<Order$, "./app/order#Order">
 *
 * Each type takes the codecs' host types `H$` (by type id), so that
 * `Schema.decode(schema, Order)` with a codec for `std/time#Instant` gives
 * its host type wherever an `Instant` is. Imported types are declared too
 * (not exported), so the module needs no other schema module. Generic types
 * are generic type aliases, `H$` first. A stream type has a `StreamType`. A
 * large record or variant that spreads bring to several places is a type of its
 * own (`Shared$1`, not exported). With `handles: "made"` the module makes the
 * handles: `export const Order: h$.Type<…> = h$.Type.make("./app/order#Order")`.
 */
export const schemaDeclarations = (file: SchemaFile, options: ModuleOptions = {}): string => {
  const made = options.handles === "made"
  const { definitions: defs, shared } = writtenTypes(file.definitions)
  const counted = nameCounter()

  // The file's own and imported types keep their names; other files' types get a suffix if needed.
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
  // `$` stands in no type name of a schema, so these are free.
  const sharedNames = new Map([...shared].map((t, i) => [t, `Shared$${i + 1}`] as const))
  const paramName = (p: string) => {
    const n = p[0]!.toUpperCase() + p.slice(1)
    return taken.has(n) ? `${n}_` : n
  }

  /** `type` as the host type of a codec for `id` would replace it. */
  const host = (id: string, type: string) => `h$.Host<H$, ${JSON.stringify(id)}, ${type}>`
  const builtinType = (name: Builtin): string => {
    switch (name) {
      case "String": return "string"
      case "Decimal": return "h$.Decimal"
      case "Bytes": return "Uint8Array"
      case "Bool": return "boolean"
      case "Int": case "Int64": case "UInt64": return "bigint"
      case "Any": return "h$.Value"
      default: return "number"
    }
  }
  const nameOf = (inst: Instance): string => {
    const name = names.get(inst.definition) ?? inst.definition.name
    return inst.args.length > 0 ? `${name}<H$, ${inst.args.map(print).join(", ")}>` : `${name}<H$>`
  }
  /** A record case's payload: its fields beside the tag, or, where the record has a name, that (it may be the type itself). */
  const recordCase = (tag: string, { named, record: r }: Extract<Payload, { kind: "record" }>): string => {
    const name = named?.kind === "ref" ? nameOf(named.instance) : sharedNames.has(r) ? `${sharedNames.get(r)!}<H$>` : undefined
    // A payload with a field `_tag` is nested (h.Variant): its fields can't go beside the tag.
    if (r.fields.some((f) => f.key === "_tag")) return `{ ${tag}; readonly value: ${name ?? record(r.fields)} }`
    return name === undefined ? `{ ${[tag, ...fieldList(r.fields)].join("; ")} }` : `{ ${tag} } & ${name}`
  }
  const print = (t: Type): string => (sharedNames.has(t) ? `${sharedNames.get(t)!}<H$>` : written(t))
  const written = (t: Type): string => {
    switch (t.kind) {
      case "builtin":
        return host(`prelude#${t.name}`, builtinType(t.name))
      case "std":
        return host(`std/time#${t.name}`, `h$.${t.name}`)
      case "array":
        return `ReadonlyArray<${print(t.item)}>`
      case "map":
        return `ReadonlyMap<string, ${print(t.value)}>`
      case "maybe":
        return `h$.Maybe<${print(t.item)}>`
      case "secret":
        return `h$.Secret<${print(t.item)}>`
      case "record":
        return record(t.fields)
      case "variant": {
        if (isEnum(t.cases) && !t.open) return t.cases.map((c) => deprecatedDoc(c.attributes) + JSON.stringify(counted(c.tag))).join(" | ")
        if (t.cases.length === 0) return t.open ? "string | h$.Unknown" : "never"
        const cases = t.cases.map((c) => {
          const tag = `${deprecatedDoc(c.attributes)}readonly _tag: ${JSON.stringify(counted(c.tag))}`
          switch (c.payload.kind) {
            case "none": return `{ ${tag} }`
            case "record": return recordCase(tag, c.payload)
            case "positional": return `{ ${tag}; readonly values: readonly [${c.payload.items.map(print).join(", ")}] }`
          }
        })
        return [...cases, ...(t.open ? ["h$.Unknown"] : [])].join(" | ") || "never"
      }
      case "ref": {
        const d = t.instance.definition
        // A codec applies to a named type without arguments (spec §13.4), not to a stream.
        return t.instance.args.length > 0 || d.template.stream ? nameOf(t.instance) : host(d.id, nameOf(t.instance))
      }
      case "param":
        return paramName(t.name)
    }
  }
  const fieldList = (fs: readonly Field[]) => fs.map((f) => `${deprecatedDoc(f.attributes)}readonly ${prop(counted(f.key))}${f.optional ? "?" : ""}: ${print(f.type)}`)
  const record = (fs: readonly Field[]) => (fs.length === 0 ? "{}" : `{ ${fieldList(fs).join("; ")} }`)

  const own = new Set(file.definitions)
  const out: string[] = [`import ${made ? "" : "type "}* as h$ from ${JSON.stringify(options.haus ?? "@haus-fmt/haus")};\n`]
  for (const d of defs) {
    const name = names.get(d)!
    const exported = own.has(d) ? "export " : ""
    const stream = d.template.stream ? "A stream: a file of values of this type.\n\n" : ""
    const from = own.has(d) ? "" : `From ${d.module ?? "another file"} (${d.id}).\n\n`
    const params = d.params.length ? `<H$, ${d.params.map(paramName).join(", ")}>` : "<H$ = {}>"
    const body = d.id === UUID_ID ? "h$.Uuid" : print(d.template.body)
    out.push(`${definitionDoc(d, from + stream)}${exported}type ${name}${params} = ${body};\n`)
    if (own.has(d) && d.params.length === 0) {
      const id = JSON.stringify(d.id)
      const lambda = d.template.stream ? `${name}<this["hosts"]>` : `h$.Host<this["hosts"], ${id}, ${name}<this["hosts"]>>`
      out.push(`/** The type function of ${d.name}: its type with the codecs' host types. */\nexport interface ${name}$ extends h$.TypeLambda { readonly type: ${lambda} }\n`)
      const handle = `${name}: h$.${d.template.stream ? "StreamType" : "Type"}<${name}$, ${id}>`
      out.push(`${definitionDoc(d, `The handle of ${d.name}${d.template.stream ? ", a stream" : ""}.\n\n`)}export ${made ? `const ${handle} = /* @__PURE__ */ h$.Type.${d.template.stream ? "stream" : "make"}(${id})` : `declare const ${handle}`};\n`)
    }
  }
  for (const [t, name] of sharedNames) out.push(`type ${name}<H$ = {}> = ${written(t)};\n`)
  return out.join("")
}
