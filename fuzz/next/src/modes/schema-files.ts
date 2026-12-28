/**
 * Schema files (spec §14): does each load, and if it has one mistake, with which code is it refused? The files are the old
 * fuzzer's: its generator, unchanged. A file with one mistake comes after the same file without it, and has only one if
 * Lean accepts that.
 */
import { Array, Iterable, Option } from "effect"
import { Rng } from "../../../src/generate.ts"
import { schemaFile } from "../../../src/schema-check-gen.ts"
import { Answer } from "../core/answer.ts"
import { cuts } from "../core/shrink.ts"
import type { Mode } from "../run/fuzz.ts"
import type { SchemaText } from "./schema-runners.ts"
import { showText } from "./text.ts"

interface Generated extends SchemaText {
  readonly kind: "random" | "before a mistake" | "one mistake" | "several mistakes"
  /** The file with one mistake more, to ask about next. */
  readonly next: Option.Option<Uint8Array>
}

/** The runners skip an empty line. */
const notEmpty = (text: Uint8Array): Uint8Array => (text.length === 0 ? Uint8Array.of(0x20) : text)

const next = ([{ next: text }, answer]: readonly [Generated, Answer]): ReadonlyArray<Generated> =>
  Array.map(Option.toArray(text), (t) => ({ text: t, kind: Answer.$is("Accepted")(answer) ? "one mistake" : "several mistakes", next: Option.none() }))

export const schemaFiles: Mode<Generated> = {
  name: "schema file",
  listed: [],
  random: (seed) => {
    const rng = new Rng(seed)
    return Iterable.makeBy((): Generated => {
      const { bytes, base } = schemaFile(rng)
      const text = notEmpty(bytes)
      return base === undefined ? { text, kind: "random", next: Option.none() } : { text: notEmpty(base), kind: "before a mistake", next: Option.some(text) }
    })
  },
  show: (c) => `${c.kind} ${showText(c.text)}`,
  kind: (c) => c.kind,
  again: Array.of,
  open: (c) => c.kind !== "one mistake",
  // A part of a file with one mistake may have more, and then its code is open.
  smaller: (c) => (c.kind === "one mistake" ? [] : Array.map(Array.filter(cuts(Array.fromIterable(c.text)), (some) => some.length > 0), (some) => ({ text: Uint8Array.from(some), kind: c.kind, next: Option.none() }))),
  laws: () => [],
  follow: (asked) => Array.match(Array.flatMap(asked, next), { onEmpty: () => [], onNonEmpty: (cases) => [cases] }),
}
