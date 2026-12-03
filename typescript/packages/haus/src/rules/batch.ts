/**
 * The rule language on one schema file alone, as the batch format of the
 * differential runners reads it (spec/rules.md Appendix A): the file is read
 * by the schema file's parser, nothing it names is resolved, and the rules
 * are loaded with the load checks of rules.md §8. What the runner leaves out
 * of core §14 follows the appendix: imports are read for their syntax only, a
 * type defined twice is `rule-invalid`, a case argument naming a type the file
 * doesn't define is `rule-invalid`, and the errors of comments, whitespace
 * and strings are `schema-syntax`.
 *
 * A schema binding loads rules with its schemas instead (schema-file.ts).
 */
import { HausSchemaFileError, type ErrorCode } from "../errors.js"
import * as h from "../schema.js"
import { parseSchemaSyntax, type SyntaxNode, type SyntaxType } from "../schema-file.js"
import { compileRules, PlacedRuleError, type Arg, type CompileOptions, type Item, type Rules, type SingleCase, type TypeItem } from "./compile.js"

export { checkValue, LIMITS, type Rules } from "./compile.js"

/** The prelude's types without parameters, as the engine decodes them. */
const PRELUDE: Readonly<Record<string, h.AnySchema>> = {
  String: h.String, Bytes: h.Bytes, Bool: h.Bool, Any: h.Any, Int: h.Int, Decimal: h.Decimal, Float32: h.Float32, Float64: h.Float64,
  Int8: h.Int8, Int16: h.Int16, Int32: h.Int32, Int64: h.Int64, UInt8: h.UInt8, UInt16: h.UInt16, UInt32: h.UInt32, UInt64: h.UInt64,
}
/** The prelude's applied types an example's shape decodes (`(Maybe String)`, `(Array Int32)`, `(Map Float64)`). */
const APPLIED: Readonly<Record<string, (a: h.AnySchema) => h.AnySchema>> = { Maybe: h.Maybe, Array: h.Array, Map: h.Map }

/** The types of one file, by name, as written: what its binders and examples see. */
const shapes = (types: readonly SyntaxType[]) => {
  const local = new Map(types.map((t) => [t.name, t] as const))
  const casesOf = (t: SyntaxType) => (t.body.t === "variant" ? t.body.cases : [])

  const argOf = (n: SyntaxNode): Arg => {
    if (n.t !== "name") return { k: "other" }
    if (n.name in PRELUDE) return { k: "prelude", name: n.name }
    const t = local.get(n.name)
    return t === undefined ? { k: "undefined", name: n.name } : { k: "named", name: n.name, single: () => single(t) }
  }
  const single = (t: SyntaxType): SingleCase | undefined => {
    if (!t.direct || t.body.t !== "variant" || !t.body.closed || t.body.spreads.length > 0 || t.body.cases.length !== 1) return undefined
    const [only] = t.body.cases
    return { tag: only!.tag, args: only!.args.map(argOf) }
  }

  // An example's shape: each type of the file as the engine decodes it, rules not applied. Record types, inline
  // variants, parameters and other applications, which a rule never reads (only `_` skips them), are any value.
  const built = new Map<string, h.AnySchema>()
  const schemaOf = (name: string): h.AnySchema => {
    const prelude = PRELUDE[name]
    if (prelude !== undefined) return prelude
    const known = built.get(name)
    if (known !== undefined) return known
    const t = local.get(name)
    if (t === undefined) throw new Error(`no type ${name}`)
    let schema: h.AnySchema | undefined
    built.set(name, h.Recursive(name, () => schema!))
    schema = bodySchema(t)
    built.set(name, schema)
    return schema
  }
  const bodySchema = (t: SyntaxType): h.AnySchema => {
    if (t.body.t !== "variant") return nodeSchema(t.body)
    const { closed } = t.body
    const cases = casesOf(t)
    // `< >` takes any tag; `closed < >` has no value at all.
    if (cases.length === 0) return closed ? h.Variant(Object.fromEntries<h.AnySchema>([])) : h.AnyTag
    const schemas = Object.fromEntries(cases.map((c) => [c.tag, c.args.length === 0 ? h.Unit : h.Tuple(...c.args.map(nodeSchema))]))
    return closed ? h.Variant(schemas) : h.OpenVariant(schemas)
  }
  const nodeSchema = (n: SyntaxNode): h.AnySchema => {
    if (n.t === "name") return schemaOf(n.name)
    if (n.t !== "app") return h.Any
    const applied = APPLIED[n.head]
    return applied !== undefined && n.args.length === 1 ? applied(nodeSchema(n.args[0]!)) : h.Any
  }

  return (t: SyntaxType): TypeItem => ({
    k: "type",
    name: t.name,
    pos: t.pos,
    misplaced: t.params.length > 0 ? "has type parameters" : !t.direct ? "is not a variant written directly" : undefined,
    cases: new Map(casesOf(t).map((c) => [c.tag, c.args.map(argOf)] as const)),
    rule: t.rule,
    decodeExample: (value) => {
      try {
        return { value: h.decode(schemaOf(t.name), value) }
      } catch (e) {
        return { error: e instanceof Error ? e.message : String(e) }
      }
    },
  })
}

/** The codes a batch runner reports: the rule language's, and `schema-syntax` for every other error of reading (rules.md Appendix A). */
const RULE_CODES: ReadonlySet<ErrorCode> = new Set<ErrorCode>(["schema-syntax", "rule-invalid", "rule-too-large", "rule-example"])

export type Loaded = { readonly ok: true; readonly rules: Rules } | { readonly ok: false; readonly error: { readonly code: ErrorCode; readonly message: string } }

/** Reads one schema file's rules for the batch format: every load check, then a checker per type. Never reads a file itself. */
export function loadRules(text: string, options: CompileOptions = {}): Loaded {
  try {
    const { types, definitions } = parseSchemaSyntax(text)
    const typeItem = shapes(types)
    const items: Item[] = [...types.map(typeItem), ...definitions].sort((a, b) => a.pos - b.pos)
    return { ok: true, rules: compileRules(items, options) }
  } catch (e) {
    if (e instanceof PlacedRuleError) return { ok: false, error: { code: e.code, message: e.message } }
    if (e instanceof HausSchemaFileError) return { ok: false, error: { code: RULE_CODES.has(e.code) ? e.code : "schema-syntax", message: e.message } }
    throw e
  }
}

/** Why the type's own rule rejects a value its schema decoded (its parts already checked), or undefined. */
export const checkOwn = (rules: Rules, type: string, value: unknown): string | undefined => rules.types.get(type)?.own?.(value)

/** Why the type's tag clause rejects the value without payload whose tag is `tag`, or undefined (also without a tag clause). */
export const checkTag = (rules: Rules, type: string, tag: string): string | undefined => rules.types.get(type)?.tag?.(tag)

/** Why `text` is not a valid value of the type `type` with one string argument, or undefined (the signature of `checkStdTime`). */
export function checkRule(rules: Rules, type: string, value: string): string | undefined {
  const own = rules.types.get(type)?.own
  if (own === undefined) return `${type} has no rule`
  const why = own({ _tag: type, values: [value] })
  return why === undefined ? undefined : `${JSON.stringify(value)} is not a valid ${type}: ${why}`
}
