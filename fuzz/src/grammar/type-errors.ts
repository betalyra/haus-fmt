/**
 * What is wrong with a type that follows the grammar (spec/README.md §14): the names in scope, their arguments, spreads,
 * double fields and tags, and recursion. Only as much as the small schema files of ./schema-types.ts can get wrong.
 */
import { Array, Option, Record } from "effect"
import type { Derivation } from "./derivation.ts"

/** What a name in scope stands for: how many arguments it takes, and what a spread of it copies. */
export interface Named {
  readonly arity: number
  readonly fields?: ReadonlyArray<string>
  readonly tags?: ReadonlyArray<string>
}
/** `self` is the type being defined: its name, and its parameters. */
export interface Scope {
  readonly names: Record.ReadonlyRecord<string, Named>
  readonly self: string
  readonly params: ReadonlyArray<string>
}

/** The definitions of the grammar that are looked for here. A name that the grammar no longer has would find nothing, and hide a mistake: a test compares them. */
export const LOOKED_FOR = ["alt", "atom", "attribute", "case", "field_type", "ident", "key", "member", "param", "record_type", "spread", "tag", "type", "type_name", "variant_type"] as const
type Of = (typeof LOOKED_FOR)[number]

/** What was made of `of` right here, not inside another definition. */
const children = (of: Of) => (parts: Derivation): ReadonlyArray<Derivation> =>
  Array.flatMap(parts, (p) => (p._tag === "Inside" && p.of === of ? [p.parts] : []))
const words = (of: Of) => (parts: Derivation): ReadonlyArray<string> => Array.flatMap(parts, (p) => (p._tag === "Token" && p.of === of ? [p.text] : []))
/** Whether a part was made of one of these. */
const is = (of: string, ...some: ReadonlyArray<Of>): boolean => Array.some(some, (one) => one === of)
const says = (sign: string) => (parts: Derivation): boolean => Array.some(parts, (p) => p._tag === "Token" && p.of === "" && p.text === sign)

const hasDouble = (names: ReadonlyArray<string>): boolean => Array.dedupe(names).length < names.length
const when = (condition: boolean, code: string): ReadonlyArray<string> => (condition ? [code] : [])

/** The parameters written anywhere in it. */
export const paramsIn = (parts: Derivation): ReadonlyArray<string> =>
  Array.dedupe(Array.flatMap(parts, (p) => (p._tag === "Inside" ? paramsIn(p.parts) : p._tag === "Token" && is(p.of, "param") ? [p.text] : [])))

/** The type or atom without the parentheses around it. */
const bare = (parts: Derivation): Derivation =>
  Option.match(Array.head([...children("type")(parts), ...(Array.isReadonlyArrayEmpty(words("type_name")(parts)) ? children("atom")(parts) : [])]), {
    onNone: () => parts,
    onSome: bare,
  })

/** The codes of every mistake in what was made of `type`, in no order. */
export const typeErrors = (scope: Scope) => (whole: Derivation): ReadonlyArray<string> => {
  const [root] = Array.map(children("type")(whole), bare)
  const selfIs = (kind: Of): boolean => root !== undefined && !Array.isReadonlyArrayEmpty(children(kind)(root))

  const name = (of: string, args: ReadonlyArray<Derivation>): ReadonlyArray<string> => {
    const arity = of === scope.self ? Option.some(scope.params.length) : Option.map(Record.get(scope.names, of), (n) => n.arity)
    // An argument that wraps a parameter makes a larger instance each time around.
    const grows = of === scope.self && Array.some(args, (a) => !Array.isReadonlyArrayEmpty(paramsIn(a)) && Array.isReadonlyArrayEmpty(words("param")(bare(a))))
    return Option.match(arity, {
      onNone: () => ["unknown-type"],
      onSome: (n) => [...when(n !== args.length, "wrong-arity"), ...when(grows, "growing-recursion")],
    })
  }

  /** What a spread copies into a record or a variant, or its mistake. */
  const spread = (kind: "fields" | "tags") => (parts: Derivation): { readonly copied: ReadonlyArray<string>; readonly codes: ReadonlyArray<string> } => {
    const [of = ""] = words("type_name")(parts)
    if (of === scope.self) {
      const spreads = selfIs(kind === "fields" ? "record_type" : "variant_type") && Array.isReadonlyArrayEmpty(scope.params)
      return { copied: [], codes: spreads ? ["spread-cycle"] : ["invalid-spread", "spread-cycle"] }
    }
    return Option.match(Record.get(scope.names, of), {
      onNone: () => ({ copied: [], codes: ["unknown-type"] }),
      onSome: (n) => ({ copied: n[kind] ?? [], codes: when(n[kind] === undefined, "invalid-spread") }),
    })
  }

  const list = (kind: "fields" | "tags", items: ReadonlyArray<Derivation>, own: (item: Derivation) => ReadonlyArray<string>): ReadonlyArray<string> => {
    const spreads = Array.map(Array.flatMap(items, children("spread")), spread(kind))
    const names = [...Array.flatMap(items, own), ...Array.flatMap(spreads, (s) => s.copied)]
    return [
      ...Array.flatMap(items, (item) => when(hasDouble(words("attribute")(item)), "attribute-twice")),
      ...Array.flatMap(spreads, (s) => s.codes),
      ...when(hasDouble(names), kind === "fields" ? "duplicate-field" : "duplicate-tag"),
    ]
  }
  const record = (parts: Derivation): ReadonlyArray<string> =>
    list("fields", children("member")(parts), (m) => Array.flatMap(Array.flatMap(children("field_type")(m), children("key")), words("ident")))
  const variant = (parts: Derivation, closed: boolean): ReadonlyArray<string> => {
    const alts = children("alt")(parts)
    return [...when(closed && Array.isReadonlyArrayEmpty(alts), "closed-empty-variant"), ...list("tags", alts, (a) => Array.flatMap(children("case")(a), words("tag")))]
  }

  const within = (parts: Derivation): ReadonlyArray<string> => [
    ...Array.flatMap(words("param")(parts), (p) => when(!Array.contains(scope.params, p), "unknown-parameter")),
    ...Array.flatMap(children("record_type")(parts), record),
    ...Array.flatMap(children("variant_type")(parts), (v) => variant(v, says("closed")(parts))),
    ...Array.flatMap(parts, (p) => (p._tag !== "Inside" || is(p.of, "spread") ? [] : [
      ...(is(p.of, "type", "atom") ? Array.flatMap(words("type_name")(p.parts), (n) => name(n, children("atom")(p.parts))) : []),
      ...within(p.parts),
    ])),
  ]
  const unguarded = root !== undefined && Array.contains(words("type_name")(root), scope.self)
  return Array.dedupe([...when(unguarded, "unguarded-recursion"), ...within(whole)])
}
