/** Reads spec/grammar.ebnf, written in the W3C's notation (as in the XML spec), as data. */
import { Array, Data, Option, Order, pipe, Record, Result, String } from "effect"

/** What a definition says. `row` names one way through it, as the coverage table shows it: `prep: "?"`. */
export type Expr = Data.TaggedEnum<{
  Nothing: {}
  Text: { readonly text: string }
  /** One character of a set. */
  Chars: { readonly set: RegExp }
  Ref: { readonly name: string }
  Then: { readonly first: Expr; readonly rest: Expr }
  /** `a | b`, and `a?` as "with" or "without". */
  Choice: { readonly options: ReadonlyArray<Way> }
  /** `a*`: its rows are for no `a`, and for at least one. */
  Many: { readonly of: Expr; readonly none: string; readonly some: string }
}>
export interface Way {
  readonly row: string
  readonly expr: Expr
}
export const Expr = Data.taggedEnum<Expr>()

export type Grammar = Record.ReadonlyRecord<string, Expr>

/** The text that isn't in the notation. */
export interface NotAGrammar {
  readonly near: string
}

type Tokens = ReadonlyArray<string>
type Read = Result.Result<readonly [Expr, Tokens], NotAGrammar>

/** A comment; a string (no escapes in it: `"\"` is a backslash); a set; a character; a name; a sign; anything else, a mistake. */
const TOKEN = /\(\*[\s\S]*?\*\)|"[^"]*"|'[^']*'|\[\^[^\]]*\]|\[ \\t\]|\[[^\s\]][^\]]*\]|#x[0-9A-F]+|[A-Za-z_]\w*|::=|[()[\]|?*+]|\S/g

const tokensOf = (text: string): Tokens =>
  pipe(Array.fromIterable(String.matchAll(TOKEN)(text)), Array.map((m) => m[0]), Array.filter((t) => !String.startsWith("(*")(t)))

const character = (code: string): string => globalThis.String.fromCodePoint(Number.parseInt(String.slice(2)(code), 16))

/** `[^ \t#x0A(]` as a RegExp for one character. Only `\t` is an escape: another backslash stands for itself. */
const setOf = (token: string): RegExp =>
  new RegExp(`^${pipe(token, String.replace(/\\(?!t)/g, "\\\\"), String.replace(/#x([0-9A-F]+)/g, "\\u{$1}"))}$`, "u")

const near = (tokens: Tokens): NotAGrammar => ({ near: Array.join(Array.take(tokens, 8), " ") })
const sequence = (parts: ReadonlyArray<Expr>): Expr =>
  Array.match(parts, {
    onEmpty: () => Expr.Nothing(),
    onNonEmpty: (some) => Array.reduce(Array.reverse(Array.initNonEmpty(some)), Array.lastNonEmpty(some), (rest, first) => Expr.Then({ first, rest })),
  })

/** Reads the right side of a definition; `of` is its name and `refer` finds the definition that a name means here. */
const reader = (of: string, refer: (name: string) => string) => {
  const source = (from: Tokens, to: Tokens): string => Array.join(Array.dropRight(from, to.length), " ")
  const optional = (what: string, expr: Expr): Expr =>
    Expr.Choice({ options: [{ row: `${of}: with ${what}`, expr }, { row: `${of}: without ${what}`, expr: Expr.Nothing() }] })
  const many = (what: string, expr: Expr): Expr => Expr.Many({ of: expr, none: `${of}: no ${what}`, some: `${of}: some ${what}` })

  const inside = (close: string, make: (what: string, expr: Expr) => Expr) => (tokens: Tokens): Read =>
    Result.flatMap(choice(tokens), ([expr, rest]) =>
      rest[0] === close ? Result.succeed([make(source(tokens, rest), expr), Array.drop(rest, 1)] as const) : Result.fail(near(tokens)))

  const primary = (tokens: Tokens): Read => {
    const [token = "", ...rest] = tokens
    if (token === "(") return inside(")", (_, expr) => expr)(rest)
    if (token === "[") return inside("]", optional)(rest)
    if (/^["']./.test(token)) return Result.succeed([Expr.Text({ text: String.slice(1, -1)(token) }), rest])
    if (/^#x/.test(token)) return Result.succeed([Expr.Text({ text: character(token) }), rest])
    if (/^\[/.test(token)) return Result.succeed([Expr.Chars({ set: setOf(token) }), rest])
    if (/^[A-Za-z_]/.test(token)) return Result.succeed([Expr.Ref({ name: refer(token) }), rest])
    return Result.fail(near(tokens))
  }

  const item = (tokens: Tokens): Read =>
    Result.map(primary(tokens), ([expr, rest]): readonly [Expr, Tokens] => {
      const what = source(tokens, rest)
      const after = Array.drop(rest, 1)
      switch (rest[0]) {
        case "?": return [optional(what, expr), after]
        case "*": return [many(what, expr), after]
        case "+": return [Expr.Then({ first: expr, rest: many(`more ${what}`, expr) }), after]
        default: return [expr, rest]
      }
    })

  const items = (tokens: Tokens, before: ReadonlyArray<Expr>): Read =>
    Option.match(Array.head(tokens), {
      onNone: () => Result.succeed([sequence(before), tokens]),
      onSome: (next) => /^[|)\]]$/.test(next)
        ? Result.succeed([sequence(before), tokens])
        : Result.flatMap(item(tokens), ([expr, rest]) => items(rest, Array.append(before, expr))),
    })

  const ways = (tokens: Tokens, before: ReadonlyArray<Way>): Result.Result<readonly [ReadonlyArray<Way>, Tokens], NotAGrammar> =>
    Result.flatMap(items(tokens, []), ([expr, rest]) => {
      const all = Array.append(before, { row: `${of}: ${source(tokens, rest)}`, expr })
      return rest[0] === "|" ? ways(Array.drop(rest, 1), all) : Result.succeed([all, rest] as const)
    })

  const choice = (tokens: Tokens): Read =>
    Result.map(ways(tokens, []), ([options, rest]): readonly [Expr, Tokens] =>
      [Array.match(options, { onEmpty: () => Expr.Nothing(), onNonEmpty: (some) => (some.length === 1 ? some[0].expr : Expr.Choice({ options: some })) }), rest])

  return (tokens: Tokens): Result.Result<Expr, NotAGrammar> =>
    Result.flatMap(choice(tokens), ([expr, rest]) => (Array.isReadonlyArrayEmpty(rest) ? Result.succeed(expr) : Result.fail(near(rest))))
}

/**
 * The definitions by their names. The grammar has two called `field`, of data and of types: the second is `field_2`, and
 * a name means the definition that is nearest to where it is used.
 */
export const readGrammar = (text: string): Result.Result<Grammar, NotAGrammar> => {
  const tokens = tokensOf(text)
  const starts = Array.getSomes(Array.map(tokens, (t, i) => (t === "::=" ? Option.some(i - 1) : Option.none())))
  const names = Array.map(starts, (i) => tokens[i] ?? "")
  const keys = Array.map(names, (name, k) => {
    const earlier = Array.countBy(Array.take(names, k), (n) => n === name)
    return earlier === 0 ? name : `${name}_${earlier + 1}`
  })
  const refer = (k: number) => (name: string): string =>
    pipe(
      Array.zip(names, keys),
      Array.map(([n, key], i) => ({ n, key, away: Math.abs(i - k) })),
      Array.filter((d) => d.n === name),
      Array.sortWith((d) => d.away, Order.Number),
      Array.head,
      Option.match({ onNone: () => name, onSome: (d) => d.key }),
    )
  const definitions = Array.map(keys, (key, k) => {
    const body = Array.drop(Array.take(tokens, starts[k + 1] ?? tokens.length), (starts[k] ?? 0) + 2)
    return Result.map(reader(key, refer(k))(body), (expr) => [key, expr] as const)
  })
  return Result.map(Result.all(definitions), Record.fromEntries)
}

/** `[ \t]`: between two tokens it is no part of either. */
export const isBlank = (expr: Expr): boolean => expr._tag === "Chars" && expr.set.source === "^[ \\t]$"

/** What an expression holds, itself first; names are not followed. */
export const parts = (expr: Expr): ReadonlyArray<Expr> =>
  Array.prepend(Expr.$match(expr, {
    Nothing: () => [],
    Text: () => [],
    Chars: () => [],
    Ref: () => [],
    Then: ({ first, rest }) => [...parts(first), ...parts(rest)],
    Choice: ({ options }) => Array.flatMap(options, (o) => parts(o.expr)),
    Many: ({ of }) => parts(of),
  }), expr)

/** Every row that a definition can hit: the definition itself, and each way through it. */
export const rowsIn = (name: string, expr: Expr): ReadonlyArray<string> =>
  Array.dedupe(Array.prepend(Array.flatMap(parts(expr), (e) =>
    e._tag === "Choice" ? Array.map(e.options, (o) => o.row) : e._tag === "Many" ? [e.none, e.some] : []), name))

export const partsOf = (grammar: Grammar, name: string): ReadonlyArray<Expr> =>
  Option.match(Record.get(grammar, name), { onNone: () => [], onSome: parts })

/** The definitions that `start` leads to, without looking into those of `leaves`. */
export const reached = (grammar: Grammar, leaves: ReadonlyArray<string>) => (start: string): ReadonlyArray<string> => {
  const refs = (name: string): ReadonlyArray<string> =>
    Array.contains(leaves, name) ? [] : Array.flatMap(partsOf(grammar, name), (e) => (e._tag === "Ref" ? [e.name] : []))
  const grow = (known: ReadonlyArray<string>, fresh: ReadonlyArray<string>): ReadonlyArray<string> => {
    const next = Array.difference(Array.dedupe(Array.flatMap(fresh, refs)), known)
    return Array.isReadonlyArrayEmpty(next) ? known : grow([...known, ...next], next)
  }
  return grow([start], [start])
}
