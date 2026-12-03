/**
 * Rule-language spike: the value a rule sees. A rule is checked on the value
 * the type's schema decoded, free of codecs (packages.md §6, D14), so the
 * interpreter takes what `@haus-fmt/haus`'s schema engine decodes: a variant
 * case as `{ _tag, values }`, a `< >` tag as its name (or an `Unknown`), a
 * `Float64` as the float its literal rounds to, a `Decimal` as its literal
 * text, an `Int64` as a bigint. Examples are decoded the same way, by the
 * shapes of the rules file.
 */
import { parseAll } from "../index.js"
import { Package, ruleTypes } from "../package.js"
import { Result } from "../result.js"
import * as h from "../schema.js"
import type { Shape } from "./syntax.js"

/**
 * `pkg` with the rules of a rules file in place of its own implementations,
 * for every type its manifest gives a rule (a test and benchmark switch: the
 * default implementations are unchanged). `own` is a type's own rule on the
 * value its schema decoded; the schema engine checks the parts first.
 */
export const withRules = (pkg: Package, own: (type: string, value: unknown) => string | undefined): Package =>
  [...ruleTypes(pkg.rulesField).keys()].reduce((p, type) => {
    const r = Package.withRule(p, type, (value: unknown) => {
      const why = own(type, value)
      return why === undefined ? Result.void : Result.fail(why)
    })
    if (r._tag === "Failure") throw r.failure
    return r.success
  }, pkg)

const PRELUDE: Readonly<Record<string, h.AnySchema>> = {
  String: h.String, Bytes: h.Bytes, Bool: h.Bool, Int: h.Int, Decimal: h.Decimal, Float32: h.Float32, Float64: h.Float64,
  Int8: h.Int8, Int16: h.Int16, Int32: h.Int32, Int64: h.Int64, UInt8: h.UInt8, UInt16: h.UInt16, UInt32: h.UInt32, UInt64: h.UInt64,
}

/** The engine's schema for a type of the rules file, by its shape: shape only, no rule. */
export function shapeSchema(shapes: ReadonlyMap<string, Shape>, name: string): h.AnySchema {
  const prelude = PRELUDE[name]
  if (prelude !== undefined) return prelude
  const shape = shapes.get(name)
  if (shape === undefined) throw new Error(`no type ${name}`)
  // `< >` takes any tag; `closed < >` has no value at all.
  if (shape.cases.size === 0) return shape.closed ? h.Variant(Object.fromEntries<h.AnySchema>([])) : h.AnyTag
  const cases = Object.fromEntries([...shape.cases].map(([tag, args]) => [tag, args.length === 0 ? h.Unit : h.Tuple(...args.map((a) => argumentSchema(shapes, a)))]))
  return shape.closed && !shape.open ? h.Variant(cases) : h.OpenVariant(cases)
}

/** The prelude's applied types the spike decodes (`(Maybe String)`, `(Array Int32)`, `(Map Float64)`). */
const APPLIED: Readonly<Record<string, (a: h.AnySchema) => h.AnySchema>> = { Maybe: h.Maybe, Array: h.Array, Map: h.Map }

/**
 * A case argument's type as the shape wrote it: a type name, or a core
 * `atom` in parentheses with prelude applications. Record and variant types
 * and parameters, which a rule never reads (only `_` takes them), are
 * decoded as any value by the spike.
 */
function argumentSchema(shapes: ReadonlyMap<string, Shape>, text: string): h.AnySchema {
  const tokens = text.match(/[A-Za-z_][A-Za-z0-9_]*|\S/g) ?? []
  let i = 0
  const skipBalanced = (): h.AnySchema => {
    const close: Record<string, string> = { "(": ")", "{": "}", "<": ">" }
    const stack = [close[tokens[i++]!]!]
    while (stack.length > 0 && i < tokens.length) {
      const t = tokens[i++]!
      if (t in close) stack.push(close[t]!)
      else if (t === stack[stack.length - 1]) stack.pop()
    }
    return h.Any
  }
  const atom = (): h.AnySchema => {
    const t = tokens[i]!
    if (t === "closed") return i++, atom()
    if (t === "{" || t === "<") return skipBalanced()
    if (t === "(") {
      i++
      const inner = type()
      i++ // ")"
      return inner
    }
    i++
    return /^[a-z]/.test(t) ? h.Any : shapeSchema(shapes, t)
  }
  // type ::= type_name ( ws atom )+ | atom
  const type = (): h.AnySchema => {
    const head = tokens[i]!
    if (!/^[A-Z]/.test(head) || tokens[i + 1] === ")" || tokens[i + 1] === undefined) return atom()
    i++
    const args: h.AnySchema[] = []
    while (i < tokens.length && tokens[i] !== ")") args.push(atom())
    // Another application (a generic type of the file, `Result a b`): not modelled, any value.
    const applied = APPLIED[head]
    return applied !== undefined && args.length === 1 ? applied(args[0]!) : h.Any
  }
  return type()
}

/** An example's haus text decoded by its type's shape, or why it doesn't decode. */
export function decodeExample(shapes: ReadonlyMap<string, Shape>, type: string, text: string): { readonly value: unknown } | { readonly error: string } {
  try {
    const values = parseAll(text)
    if (values.length !== 1) return { error: `${JSON.stringify(text)} is not one value` }
    return { value: h.decode(shapeSchema(shapes, type), values[0]!) }
  } catch (e) {
    return { error: e instanceof Error ? e.message : String(e) }
  }
}
