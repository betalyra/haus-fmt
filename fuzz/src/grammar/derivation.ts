/** How a text comes out of the grammar: made by a list (./list.ts) or found in a text (./read.ts), it looks the same. */
import { Array, Data, String } from "effect"

export type Part = Data.TaggedEnum<{
  /** The way taken at a choice, by its row. */
  Took: { readonly row: string }
  /** One token. `of` is the definition whose word it is, or "" for a sign or a keyword; `rows` are those inside the word. */
  Token: { readonly text: string; readonly of: string; readonly rows: ReadonlyArray<string> }
  /** Where blanks may stand, or must (`needed`): `text` is "" until it is written. */
  Gap: { readonly sameLine: boolean; readonly needed: boolean; readonly text: string; readonly rows: ReadonlyArray<string> }
  /** A definition, and what was made of it. */
  Inside: { readonly of: string; readonly parts: Derivation }
}>
export type Derivation = ReadonlyArray<Part>
export type Leaf = Extract<Part, { readonly _tag: "Token" | "Gap" }>
export const Part = Data.taggedEnum<Part>()

/** The tokens, and the gaps between them. */
export const leaves = (derivation: Derivation): ReadonlyArray<Leaf> =>
  Array.flatMap(derivation, Part.$match({
    Took: () => [],
    Token: (t): ReadonlyArray<Leaf> => [t],
    Gap: (g) => [g],
    Inside: (i) => leaves(i.parts),
  }))

const allRows = (derivation: Derivation): ReadonlyArray<string> =>
  Array.flatMap(derivation, Part.$match({
    Took: (t) => [t.row],
    Token: (t) => (t.of === "" ? [] : [t.of, ...t.rows]),
    Gap: (g) => g.rows,
    Inside: (i) => [i.of, ...allRows(i.parts)],
  }))

/** The rows of the coverage table that it hits, each once. */
export const rowsOf = (derivation: Derivation): ReadonlyArray<string> => Array.dedupe(allRows(derivation))

/** The parts that were made of one definition, wherever they are; those inside another of the same too. */
export const insides = (of: string) => (derivation: Derivation): ReadonlyArray<Derivation> =>
  Array.flatMap(derivation, (p) => (p._tag === "Inside" ? [...(p.of === of ? [p.parts] : []), ...insides(of)(p.parts)] : []))

/** Joins the tokens. `gap` is written where the grammar allows blanks, and a blank where it wants one or where two words would become one. */
export const write = (gap: string) => (derivation: Derivation): string =>
  Array.reduce(leaves(derivation), { text: "", apart: false, needed: false }, (made, leaf) => {
    if (leaf._tag === "Gap") return leaf.sameLine ? made : { ...made, apart: true, needed: made.needed || leaf.needed }
    const touching = /\w$/.test(made.text) && /^\w/.test(leaf.text)
    const between = !made.apart || String.isEmpty(made.text) ? "" : String.isEmpty(gap) && (touching || made.needed) ? " " : gap
    return { text: `${made.text}${between}${leaf.text}`, apart: false, needed: false }
  }).text
