/** The first text of a new data file: the smallest value of its type, with every required field. */
import {
  deprecation, format, HausSyntaxError, parse, timeText, uncheckedArr, uncheckedBytes, uncheckedNum, uncheckedRec, uncheckedStr, uncheckedVariant,
  type Case, type Instance, type SchemaFile, type Type, type Value,
} from "@haus-fmt/haus/internal"

/** At most this many types are looked at: a type can be exponentially larger than its schema. Fields after that are left out. */
const MAX_LOOKED_AT = 5000

const EMPTY: ReadonlyMap<string, Value> = new Map()

/** A value for a rule's `ok` example, as the schema writes it. */
const exampleOf = (inst: Instance): Value | undefined => {
  const [text] = inst.named.definition.examples ?? []
  return text === undefined ? undefined : parse(text)
}

/** Makes the smallest values of types. */
class Smallest {
  private left = MAX_LOOKED_AT
  /** The types around the one being written: a value of one of them inside itself would not end. */
  private readonly around = new Set<Instance>()

  constructor(private readonly now: Date) {}

  /** A value of `type`; undefined if it has none that ends here. In a `Secret`, never an example: it could pass for a real one. */
  value(type: Type, secret = false): Value | undefined {
    if (--this.left < 0) return undefined
    switch (type.kind) {
      case "builtin":
        switch (type.name) {
          case "String": return uncheckedStr("")
          case "Bytes": return uncheckedBytes(new Uint8Array())
          case "Bool": return uncheckedVariant("False")
          case "Any": return uncheckedVariant("None")
          case "Decimal": return uncheckedNum("0.00")
          case "Float32": case "Float64": return uncheckedNum("0.0")
          default: return uncheckedNum("0")
        }
      case "std": return uncheckedVariant(type.name, [uncheckedStr(timeText(type.name, this.now))])
      case "array": return uncheckedArr([])
      case "map": return uncheckedRec(EMPTY)
      case "maybe": return uncheckedVariant("None")
      case "secret": return this.value(type.item, true)
      case "record": return this.record(type.fields, secret)
      case "variant": return this.variant(type.cases, type.open, secret)
      case "ref": return this.named(type.instance, secret)
      case "param": return undefined
    }
  }

  private named(inst: Instance, secret: boolean): Value | undefined {
    const example = secret ? undefined : exampleOf(inst)
    if (example !== undefined) return example
    if (this.around.has(inst)) return undefined
    this.around.add(inst)
    const value = this.value(inst.body, secret)
    this.around.delete(inst)
    return value
  }

  private record(fields: readonly { readonly key: string; readonly optional: boolean; readonly type: Type }[], secret: boolean): Value | undefined {
    const out = new Map<string, Value>()
    for (const f of fields) {
      if (f.optional) continue
      const value = this.value(f.type, secret)
      if (value !== undefined) out.set(f.key, value)
      else if (this.left >= 0) return undefined
    }
    return uncheckedRec(out)
  }

  /** The first case that has a value, those that aren't deprecated before the others. */
  private variant(cases: readonly Case[], open: boolean, secret: boolean): Value | undefined {
    if (cases.length === 0) return open ? uncheckedVariant("Tag") : undefined
    const old = (c: Case) => (deprecation(c.attributes) === undefined ? 0 : 1)
    for (const { tag, payload } of [...cases].sort((a, b) => old(a) - old(b))) {
      if (payload.kind === "none") return uncheckedVariant(tag)
      const args = payload.kind === "record" ? [payload.named === undefined ? this.record(payload.record.fields, secret) : this.value(payload.named, secret)]
        : payload.items.map((t) => this.value(t, secret))
      if (args.every((a) => a !== undefined)) return uncheckedVariant(tag, args)
    }
    return undefined
  }
}

/**
 * The text of a new data file of type `typeName`: a value with every
 * required field, an item of a stream. Empty strings, zeros and first cases
 * where the schema says no more, a rule's first `ok` example, times of now.
 * Undefined for a type without a value that ends.
 */
export function newFile(file: SchemaFile, typeName: string, now: Date = new Date()): string | undefined {
  const definition = file.definition(typeName)
  if (definition === undefined || definition.params.length > 0) return undefined
  const { stream, body } = definition.template
  const smallest = new Smallest(now)
  // The type's own rule has examples too; a stream has none.
  const value = stream ? smallest.value(body) : smallest.value({ kind: "ref", instance: definition.template })
  if (value === undefined) return undefined
  const text = format([value], { stream })
  try {
    parse(text)
    return text
  } catch (e) {
    // Deeper than haus allows, or too long.
    if (e instanceof HausSyntaxError) return undefined
    throw e
  }
}
