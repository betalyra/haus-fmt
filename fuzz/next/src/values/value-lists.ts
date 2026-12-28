/**
 * Complete lists for values with a schema: every small type that the grammar allows and that loads, with every small
 * value; and the examples of the catalogue of errors, whose codes are known.
 */
import { Array, Option, pipe, String } from "effect"
import { parseAll, type Value } from "../../../../typescript/packages/haus/dist/index.js"
import { write } from "../grammar/derivation.ts"
import { derivations, upTo } from "../grammar/list.ts"
import { loadingTypes } from "../grammar/schema-types.ts"
import { paramsIn } from "../grammar/type-errors.ts"
import type { Grammar } from "../grammar/w3c.ts"
import { withWords } from "../grammar/words.ts"
import type { OwnFile } from "./suites.ts"

/** With so many tokens a field, a case with one argument, a spread and an attribute are there. */
const TYPE_TOKENS = 5
/** With so many a record has a field, and a tag two arguments (`A(1,1)` has 6). */
const VALUE_TOKENS = 5

const VALUE_WORDS = withWords({ number: ["1", "1.5"], basic_string: ['"a"'], block_string: [], bytes: ['x"0a"'], ident: ["a", "b"], tag: ["A", "None", "Some"] })

/** Haus texts of one value each, of up to so many tokens. */
export const smallValues = (grammar: Grammar, tokens = VALUE_TOKENS): ReadonlyArray<string> => Array.map(Array.fromIterable(upTo(derivations(grammar, VALUE_WORDS)("value"), tokens)), write(" "))

export interface SmallType extends OwnFile {
  /** The definition to decode with. */
  readonly type: string
}

/** A schema file for each type. One with a parameter is used with `Int`. */
export const smallTypes = (grammar: Grammar): ReadonlyArray<SmallType> =>
  Array.map(Array.fromIterable(upTo(loadingTypes(grammar), TYPE_TOKENS)), ({ text, derivation }, i) => {
    const isGeneric = Option.exists(derivation, (d) => !Array.isReadonlyArrayEmpty(paramsIn(d)))
    return { name: `small-${String.padStart(3, "0")(`${i}`)}`, text: isGeneric ? `${text}type Used = T Int\n` : text, type: isGeneric ? "Used" : "T" }
  })

/** An example of the catalogue (spec/errors.haus) that is a value: `code` is what it is rejected with. */
export interface Example extends OwnFile {
  readonly code: string
  readonly kind: "haus" | "schema JSON" | "self-describing JSON"
  readonly type: string
  readonly data: string
}

const field = (v: Value, key: string): Option.Option<Value> => (v.kind === "record" ? Option.fromUndefinedOr(v.fields.get(key)) : Option.none())
const string = (v: Value): Option.Option<string> => (v.kind === "string" ? Option.some(v.value) : Option.none())

const exampleOf = (entry: Value): Option.Option<Example> => {
  const [code] = entry.kind === "variant" ? entry.args : []
  if (code === undefined) return Option.none()
  return Option.flatMap(Option.all([Option.flatMap(field(code, "code"), string), field(code, "example")]), ([name, example]) => {
    if (example.kind !== "variant") return Option.none()
    const [of] = example.args
    if (of === undefined) return Option.none()
    const [text, schema] = [(key: string) => Option.flatMap(field(of, key), string), Option.flatMap(field(of, "schema"), string)]
    const made = (kind: Example["kind"], file: Option.Option<string>, data: Option.Option<string>): Option.Option<Example> =>
      Option.map(Option.all([file, data]), ([t, d]) => ({ name: `example-${name}`, text: t, code: name, kind, type: "Root", data: d }))
    switch (example.tag) {
      case "Decode":
        return made("haus", schema, text("data"))
      case "SchemaJson":
        return made("schema JSON", schema, text("json"))
      case "HausJson":
        return made("self-describing JSON", Option.some("type Root = Any\n"), string(of))
      default:
        return Option.none()
    }
  })
}

export const examples = (catalogue: string): ReadonlyArray<Example> => pipe(parseAll(catalogue), Array.map(exampleOf), Array.getSomes)
