/**
 * What a writer of a schema's types needs so that its text doesn't grow beyond the schema: the definitions in the
 * order they are met, and the types that stand in several places. A spread copies fields that refer to the types they
 * had (spec §14, "The compiled schema"), so `{ a: { ...R }, b: { ...R } }`, again and again, writes a type an
 * exponential number of times if each place writes it out.
 */
import { payloadTypes, type Definition, type Type } from "./schema-types.js"

/** A type of at most this many parts is written out wherever it stands, which reads better than a name. */
const SMALL = 64

/** The types directly in a type as it is written: a name with its arguments, and not what the name stands for. */
const writtenIn = (t: Type): readonly Type[] => {
  switch (t.kind) {
    case "ref": return t.instance.args
    case "array": case "maybe": case "secret": return [t.item]
    case "map": return [t.value]
    case "record": return t.fields.map((f) => f.type)
    case "variant": return t.cases.flatMap(payloadTypes)
    default: return []
  }
}

export interface WrittenTypes {
  /** The definitions given and those they refer to, each before those met in it. */
  readonly definitions: readonly Definition[]
  /** The records and variants that stand in several places and are too large to write out in each. */
  readonly shared: ReadonlySet<Type>
}

/** Looks at each type once, in loops: names, and types inside each other through spreads, go as deep as the schema is long. */
export const writtenTypes = (roots: readonly Definition[]): WrittenTypes => {
  const definitions = new Set<Definition>()
  const uses = new Map<Type, number>()
  const bodies: Type[] = []
  const work: (Definition | Type)[] = [...roots].reverse()
  const later = (xs: readonly (Definition | Type)[]) => {
    for (let i = xs.length - 1; i >= 0; i--) work.push(xs[i]!)
  }
  while (work.length > 0) {
    const x = work.pop()!
    if (!("kind" in x)) {
      if (definitions.has(x)) continue
      definitions.add(x)
      const { body } = x.template
      bodies.push(body)
      work.push(body)
      continue
    }
    const before = uses.get(x) ?? 0
    uses.set(x, before + 1)
    if (before > 0) continue
    if (x.kind === "ref") work.push(x.instance.definition)
    later(writtenIn(x))
  }

  // The parts of each type as it is written, those inside it first.
  const shared = new Set<Type>()
  const size = new Map<Type, number>()
  const open: Type[] = [...bodies]
  while (open.length > 0) {
    const t = open[open.length - 1]!
    const parts = writtenIn(t)
    const missing = size.has(t) ? [] : parts.filter((p) => !size.has(p))
    if (missing.length > 0) {
      for (const p of missing) open.push(p)
      continue
    }
    open.pop()
    if (size.has(t)) continue
    let n = 1 + (t.kind === "variant" ? t.cases.length : 0)
    for (const p of parts) n += size.get(p)!
    const named = n > SMALL && uses.get(t)! > 1 && (t.kind === "record" || t.kind === "variant")
    if (named) shared.add(t)
    size.set(t, named ? 1 : n)
  }
  return { definitions: [...definitions], shared }
}
