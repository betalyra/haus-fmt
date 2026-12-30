/**
 * The rule language on one schema file alone, as the batch format of the
 * differential runners reads it (test-suite/rules/formats.md, Appendix A): the file is read
 * by the schema file's parser, nothing it names is resolved, and the rules
 * are loaded with the load checks of rules.md §8. What the runner leaves out
 * of core §14 follows the appendix: imports are read for their syntax only, a
 * type defined twice is `rule-invalid`, a ruled type whose shape reaches a
 * type the file doesn't define (or a parameter the type doesn't have),
 * directly or through the types it names, is `rule-invalid`, and the errors
 * of comments, whitespace and strings are `schema-syntax`.
 *
 * A schema binding loads rules with its schemas instead (schema-file.ts).
 */
import { quoteText } from "../chars.js"
import { LoadCost } from "../load-cost.js"
import { formatPath, HausRuleRejectedError, HausSchemaFileError, HausSyntaxError, isValueDecodeError, type ErrorCode } from "../errors.js"
import * as h from "../schema.js"
import { compileSchemaFile, type CompiledSchemaFile } from "../schema-compile.js"
import { isBuiltin, parseSchemaSyntax, PRELUDE_ARITY, TEXT_SCHEMA_ID, typeCost, type SyntaxNode, type SyntaxType } from "../schema-file.js"
import { checkNested, compileRules, PlacedRuleError, type Arg, type CompileOptions, type Item, type Rules, type SingleCase, type TypeItem } from "./compile.js"

export { checkValue, LIMITS, type Rules } from "./compile.js"

/** The prelude's types without parameters, as the engine decodes them. */
const PRELUDE: Readonly<Record<string, h.AnySchema>> = {
  String: h.String, Bytes: h.Bytes, Bool: h.Bool, Any: h.Any, Int: h.Int, Decimal: h.Decimal, Float32: h.Float32, Float64: h.Float64,
  Int8: h.Int8, Int16: h.Int16, Int32: h.Int32, Int64: h.Int64, UInt8: h.UInt8, UInt16: h.UInt16, UInt32: h.UInt32, UInt64: h.UInt64,
}
/** The prelude's applied types an example's shape decodes (`(Maybe String)`, `(Array Int32)`, `(Map Float64)`). */
const APPLIED: Readonly<Record<string, (a: h.AnySchema) => h.AnySchema>> = { Maybe: h.Maybe, Array: h.Array, Map: h.Map }

/** The first of `xs` for which `f` gives a value, or undefined. */
const first = <A, B>(xs: readonly A[], f: (x: A) => B | undefined): B | undefined => {
  for (const x of xs) {
    const y = f(x)
    if (y !== undefined) return y
  }
  return undefined
}

/** The types of one file, by name, as written: what its binders and examples see. */
const shapes = (types: readonly SyntaxType[]) => {
  const local = new Map(types.map((t) => [t.name, t] as const))
  const casesOf = (t: SyntaxType) => (t.body.t === "variant" ? t.body.cases : [])
  type CaseNode = ReturnType<typeof casesOf>[number]
  /**
   * A variant's cases with its spreads copied in, in the written order (core §9): undefined when a spread doesn't
   * name a variant of the file, or spreads itself (core §14's errors, which the batch format leaves out).
   */
  const spreadCases = (t: SyntaxType, seen: ReadonlySet<string> = new Set()): readonly CaseNode[] | undefined => {
    if (t.body.t !== "variant") return undefined
    const { cases, spreads } = t.body
    const copied = spreads.map((sp) => {
      const target = local.get(sp.name)
      return target === undefined || seen.has(sp.name) ? undefined : spreadCases(target, new Set([...seen, t.name]))
    })
    if (copied.some((c) => c === undefined)) return undefined
    const at = (i: number) => spreads.flatMap((sp, j) => (sp.at === i ? copied[j]! : []))
    return [...cases.flatMap((c, i) => [...at(i), c]), ...at(cases.length)]
  }

  const argOf = (n: SyntaxNode): Arg => {
    if (n.t === "app" && (n.head === "Array" || n.head === "Map")) return { k: "collection" }
    if (n.t !== "name") return { k: "other" }
    if (n.name in PRELUDE) return { k: "prelude", name: n.name }
    const t = local.get(n.name)
    return t === undefined ? { k: "undefined", name: n.name } : { k: "named", name: n.name, single: () => single(t) }
  }
  /** A type's id, as `typeCost` has it. */
  const idOf = (t: SyntaxType): string => `${TEXT_SCHEMA_ID}#${t.name}`
  /** The one case of a type defined directly as a closed variant with one case, spreads counted (rules.md §4.2). */
  const single = (t: SyntaxType): SingleCase | undefined => {
    if (!t.direct || t.body.t !== "variant" || !t.body.closed) return undefined
    const cases = spreadCases(t)
    if (cases === undefined || cases.length !== 1) return undefined
    const [only] = cases
    return { id: idOf(t), tag: only!.tag, args: only!.args.map(argOf) }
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
    // A name that only leads back to itself (`type R = R`) is any value to the types that name it (test-suite/rules/formats.md, Appendix A).
    const chain = new Set([t])
    for (let u = t; u.body.t === "name"; chain.add(u)) {
      const next = local.get(u.body.name)
      if (next === undefined) break
      if (chain.has(next)) return h.Any
      u = next
    }
    let schema: h.AnySchema | undefined
    built.set(name, h.Recursive(name, () => schema!))
    schema = bodySchema(t)
    built.set(name, schema)
    return schema
  }
  const bodySchema = (t: SyntaxType): h.AnySchema => {
    if (t.body.t !== "variant") return nodeSchema(t.body)
    // Spreads copied in; one that can't be resolved (core §14 is left out here) takes any other tag.
    const spread = spreadCases(t)
    const closed = t.body.closed && spread !== undefined
    const cases = spread ?? casesOf(t)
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

  /**
   * The first name the type's shape reaches, directly or through the types it names, that the file doesn't define:
   * a type that is neither the file's nor the prelude's (a typo, an imported type), or a parameter the type doesn't
   * have (test-suite/rules/formats.md, Appendix A). Each type of the file is looked into once.
   */
  const unresolved = (t: SyntaxType): string | undefined => {
    const visited = new Set<string>()
    const named = (name: string): string | undefined => {
      if (isBuiltin(name) || name in PRELUDE_ARITY) return undefined
      const target = local.get(name)
      return target === undefined ? name : inType(target)
    }
    const inType = (u: SyntaxType): string | undefined => {
      if (visited.has(u.name)) return undefined
      visited.add(u.name)
      const params = new Set(u.params.map((p) => p.name))
      const inNode = (n: SyntaxNode): string | undefined => {
        switch (n.t) {
          case "name":
            return named(n.name)
          case "var":
            return params.has(n.name) ? undefined : n.name
          case "app":
            return named(n.head) ?? first(n.args, inNode)
          case "record":
            return first(n.spreads, (sp) => named(sp.name)) ?? first(n.fields, (f) => inNode(f.type))
          case "variant":
            return first(n.spreads, (sp) => named(sp.name)) ?? first(n.cases, (c) => first(c.args, inNode))
        }
      }
      return inNode(u.body)
    }
    return inType(t)
  }

  return (t: SyntaxType): TypeItem => ({
    k: "type",
    name: t.name,
    id: idOf(t),
    pos: t.pos,
    misplaced: t.params.length > 0 ? "has type parameters" : !t.direct ? "is not a variant written directly" : undefined,
    cases: new Map(casesOf(t).map((c) => [c.tag, c.args.map(argOf)] as const)),
    rule: t.rule,
    unresolved: t.rule === undefined ? undefined : unresolved(t),
    decodeExample: (value) => {
      try {
        return { value: h.decode(schemaOf(t.name), value) }
      } catch (e) {
        return { error: e instanceof Error ? e.message : String(e) }
      }
    },
  })
}

/**
 * The codes a batch runner reports: the rule language's (`number-too-long` for a number of a rule, rules.md §3.2),
 * and `schema-syntax` for every other error of reading (test-suite/rules/formats.md, Appendix A).
 */
const RULE_CODES: ReadonlySet<ErrorCode> = new Set<ErrorCode>(["schema-syntax", "number-too-long", "rule-invalid", "rule-too-large", "rule-example", "schema-too-large", "step-budget"])

export type Loaded = { readonly ok: true; readonly rules: Rules } | { readonly ok: false; readonly error: { readonly code: ErrorCode; readonly message: string } }

/** Reads one schema file's rules for the batch format: every load check, then a checker per type. Never reads a file itself. */
export function loadRules(text: string, options: Omit<CompileOptions, "cost"> = {}): Loaded {
  try {
    const { types, definitions } = parseSchemaSyntax(text)
    const typeItem = shapes(types)
    const items: Item[] = [...types.map(typeItem), ...definitions].sort((a, b) => a.pos - b.pos)
    // The file's types count in the same budget (core §14), where they resolve.
    const cost = typeCost(text) ?? new LoadCost(text.length)
    if (!(cost instanceof LoadCost)) return { ok: false, error: { code: cost.code, message: cost.reason } }
    const rules = compileRules(items, { ...options, cost })
    checkNested(items, rules.costs, cost)
    return { ok: true, rules }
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
  return why === undefined ? undefined : `"${quoteText(value)}" is not a valid ${type}: ${why}`
}

/**
 * What an `=TYPE HEX` line of the batch format gives (test-suite/rules/formats.md, Appendix A, "Whole values"): the value decodes, every
 * rule included; the type's own rule rejects it (at `$`); the rule of a part rejects it, at `path` (at `$` too, when
 * the rule is that of a type the type names: `type A = LatLng`); or another error, by its code.
 */
export type Whole =
  | { readonly k: "ok" }
  | { readonly k: "no"; readonly message: string }
  | { readonly k: "at"; readonly path: string; readonly message: string }
  | { readonly k: "err"; readonly code: ErrorCode }

/**
 * Whole values of one rules file's types, decoded as a schema binding decodes them (test-suite/rules/formats.md, Appendix A, "Whole
 * values"): the file compiled by the schema file's compiler (once, when first used), the text read as one document
 * and decoded with the type, default limits, no codecs, every rule checked inside out; the first error is the
 * answer. Nothing is imported: a file whose types name an import's fails to compile, and every value then gives
 * that error. Never reads a file itself.
 */
export function wholeValues(text: string): (type: string, value: string) => Whole {
  const compile = (): { readonly file: CompiledSchemaFile } | { readonly code: ErrorCode } => {
    try {
      return { file: compileSchemaFile(text) }
    } catch (e) {
      if (e instanceof HausSchemaFileError) return { code: e.code }
      throw e
    }
  }
  let compiled: ReturnType<typeof compile> | undefined
  return (type, value) => {
    compiled ??= compile()
    if ("code" in compiled) return { k: "err", code: compiled.code }
    const { file } = compiled
    // A generic type has no schema of its own: it is answered as a name no schema defines.
    const schema = file.schemas[type]
    if (schema === undefined) return { k: "err", code: "unknown-type" }
    try {
      h.parse(schema, value)
      return { k: "ok" }
    } catch (e) {
      if (e instanceof HausRuleRejectedError) {
        const own = e.path.length === 0 && e.type === file.file.definition(type)?.id
        return own ? { k: "no", message: e.reason } : { k: "at", path: formatPath(e.path), message: e.reason }
      }
      if (e instanceof HausSyntaxError || isValueDecodeError(e)) return { k: "err", code: e.code }
      throw e
    }
  }
}
