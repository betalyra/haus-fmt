/** The types of a checked schema file (spec §14), as schema-resolve.ts makes them and bindings and tools read them. */
import type { RuleCheck } from "./rules/compile.js"
import type { Builtin, StdType } from "./schema-names.js"
import type { Value } from "./value.js"

export type Type =
  | { readonly kind: "builtin"; readonly name: Builtin }
  | { readonly kind: "std"; readonly name: StdType }
  | { readonly kind: "array"; readonly item: Type }
  | { readonly kind: "map"; readonly value: Type }
  | { readonly kind: "maybe"; readonly item: Type }
  /** `Secret a`: the same data as `a`, hidden on the host side (spec §15). */
  | { readonly kind: "secret"; readonly item: Type }
  | RecordType
  | VariantType
  | { readonly kind: "ref"; readonly instance: Instance }
  /** A type parameter, only in the template of a generic type. */
  | { readonly kind: "param"; readonly name: string }

/**
 * An attribute written before a type, field or tag: `@deprecated("use email")`.
 * Metadata for tools; decoding never depends on it (spec §14, §15).
 */
export interface Attribute {
  readonly name: string
  readonly args: readonly Value[]
}

/** The attributes this version defines (spec §14). Others are accepted, without meaning, with a warning. */
export const ATTRIBUTES = ["deprecated"] as const

export const isDefinedAttribute = (name: string): name is (typeof ATTRIBUTES)[number] => (ATTRIBUTES as readonly string[]).includes(name)

/**
 * `@deprecated` among `attributes`: its message ("" when it has none), or
 * undefined when there is no `@deprecated`.
 */
export const deprecation = (attributes: readonly Attribute[] | undefined): string | undefined => {
  if (attributes === undefined || attributes.length === 0) return undefined
  // Looked for once: a type, field or tag may have thousands of attributes, and as many uses.
  let d = deprecated.get(attributes)
  if (d === undefined) deprecated.set(attributes, (d = attributes.find((a) => a.name === "deprecated") ?? "none"))
  if (d === "none") return undefined
  const [message] = d.args
  return message?.kind === "string" ? message.value : ""
}
const deprecated = new WeakMap<readonly Attribute[], Attribute | "none">()

/** What tools say about `name` (as they show it) when `attributes` mark it `@deprecated`: "name is deprecated: why", the text whole (it is short, and holds nothing to escape: §14); undefined when they don't. */
export const deprecationNote = (name: string, attributes: readonly Attribute[] | undefined): string | undefined => {
  const why = deprecation(attributes)
  return why === undefined ? undefined : `${name} is deprecated${why ? `: ${why}` : ""}`
}

export interface Field {
  readonly key: string
  readonly optional: boolean
  readonly type: Type
  /** Its attributes (a spread copies them with the field). Never read when decoding. */
  readonly attributes?: readonly Attribute[]
}

export interface RecordType {
  readonly kind: "record"
  readonly fields: readonly Field[]
  /** `closed { … }`: other fields are an error. Records are open otherwise (other fields are ignored). */
  readonly closed: boolean
}

/**
 * What a case takes. A case with one argument whose type is a record is a
 * record case (spec §15), however the record is written: `Box { w: Int32 }`,
 * `Box ({ w: Int32 })`, `Box BoxRec` with `type BoxRec = { w: Int32 }` (through
 * any aliases) or `Found (Page Int32)` with `type Page a = { … }` all give
 * `record`. A type parameter is never a record, even where its argument is
 * one: `Ok a` of `Result` and `Box a` of `type GenBox a = < Box a >` stay
 * `positional`.
 */
export type Payload =
  | { readonly kind: "none" }
  | {
      readonly kind: "record"
      readonly record: RecordType
      /** The argument as written when it names the record (`BoxRec`, `Page Int32`): a reference, whose chain of aliases ends in `record`. */
      readonly named?: Type
    }
  | { readonly kind: "positional"; readonly items: readonly Type[] }

export interface Case {
  readonly tag: string
  readonly payload: Payload
  /** Its attributes (a spread copies them with the case). Never read when decoding. */
  readonly attributes?: readonly Attribute[]
}

export interface VariantType {
  readonly kind: "variant"
  readonly cases: readonly Case[]
  /** Not `closed`: other tags are accepted as unknown values. */
  readonly open: boolean
}

/**
 * A named type applied to its arguments: `Comment`, `List Int`. Type
 * references point here, which is how recursive types are represented.
 */
export class Instance {
  private made: Type | undefined
  private followed: Instance | undefined

  constructor(
    readonly definition: Definition,
    readonly args: readonly Type[],
    readonly key: string,
    /** `type Events = Stream Event`: the file is a stream of `body`. */
    readonly stream: boolean,
    /** Makes the body; let go once it is made, with all that it holds. */
    private make: (() => Type) | undefined,
  ) {}

  get name(): string {
    return this.definition.name
  }

  /** The type it is defined as, with its arguments in place of the parameters. */
  get body(): Type {
    if (this.made === undefined) {
      this.made = this.make!()
      this.make = undefined
    }
    return this.made
  }

  /** The type it names: itself, or where its body is only another name, the one that leads to. A chain of names is followed once. */
  get named(): Instance {
    const chain: Instance[] = []
    let inst: Instance = this
    while (inst.followed === undefined) {
      chain.push(inst)
      const { body } = inst
      if (body.kind !== "ref") break
      inst = body.instance
    }
    const last = inst.followed ?? inst
    for (const x of chain) x.followed = last
    return last
  }

  /** What it stands for, through names: a type that is no name. */
  get target(): Type {
    return this.named.body
  }
}

export interface Definition {
  readonly name: string
  /**
   * The type's identity, the same in every language: `@haus-fmt/money@1#Money`
   * for a type of a schema package, `<id>#Name` for a file with an id, or
   * just the name.
   */
  readonly id: string
  /** The identity of the file that defines it; undefined for the file being parsed when it has no id. */
  readonly module: string | undefined
  readonly params: readonly string[]
  /** The `//` comment lines just above the definition. */
  readonly doc: string
  /** The definition's source text, with its comment and attributes. */
  readonly source: string
  /** Its attributes, such as `@deprecated("use Customer")`. */
  readonly attributes: readonly Attribute[]
  readonly offset: number
  /**
   * The type for non-generic definitions; for generic ones the template,
   * with `param` types for the parameters.
   */
  readonly template: Instance
  /**
   * @internal The type's rule in the rule language (spec/rules.md), compiled:
   * on the value its shape decoded (without codecs, its parts checked), why
   * it rejects it, or undefined. Absent for a type without a rule.
   */
  readonly rule?: RuleCheck
  /** The `ok` examples of its rule, each as the schema writes it: values to suggest. Absent for a type without a rule. */
  readonly examples?: readonly string[]
}

/** The types in a case's payload. */
export const payloadTypes = (c: Case): readonly Type[] =>
  c.payload.kind === "positional" ? c.payload.items : c.payload.kind === "record" ? [c.payload.named ?? c.payload.record] : []

/** The types a type is made of, directly: a name is the type it is defined as, a named record case its name. */
export const partsOf = (t: Type): readonly Type[] => {
  switch (t.kind) {
    case "ref": return [t.instance.body]
    case "array": case "maybe": case "secret": return [t.item]
    case "map": return [t.value]
    case "record": return t.fields.map((f) => f.type)
    case "variant": return t.cases.flatMap(payloadTypes)
    default: return []
  }
}

/**
 * @internal A node of the graph of types: a type, an instance, or the arguments of a case. A spread copies a case
 * and not its arguments, so the copies share that list: as a node of its own it is looked at once, and not again
 * for each copy (spec §14, "The work of loading").
 */
export type TypeNode = Type | Instance | readonly Type[]
export const isTypeList = (x: TypeNode): x is readonly Type[] => Array.isArray(x)

/** @internal The node a case's payload is, if it has one. */
export const payloadNode = (c: Case): TypeNode | undefined =>
  c.payload.kind === "positional" ? c.payload.items : c.payload.kind === "record" ? c.payload.named ?? c.payload.record : undefined

/** @internal The nodes directly in a node. */
export const nodesOf = (x: TypeNode): readonly TypeNode[] => {
  if (x instanceof Instance) return [x.body]
  if (isTypeList(x)) return x
  if (x.kind === "ref") return [x.instance]
  // Not `flatMap`, which would take the lists apart.
  if (x.kind === "variant") return x.cases.map(payloadNode).filter((p) => p !== undefined)
  return partsOf(x)
}
