/**
 * The formatters and the value writers (spec §11). A document is formatted in the three layouts; what Lean makes of it is
 * formatted again; and its values are written without their source. The documents are the old fuzzer's: its generator,
 * unchanged.
 */
import { Array, Data, Effect, Equal, Iterable, Option, pipe, Record } from "effect"
import { formatInput } from "../../../src/format-gen.ts"
import { Rng } from "../../../src/generate.ts"
import { Answer, said, Said } from "../core/answer.ts"
import { cuts } from "../core/shrink.ts"
import type { Mode } from "../run/fuzz.ts"
import { brokenByFormatting, brokenByWriting, isPrettyWithoutComments } from "./format-laws.ts"
import { showText, suiteFiles } from "./text.ts"

export type Style = "pretty" | "compact" | "minimised"

export interface Layout {
  readonly style: Style
  readonly indent: number
  readonly width: number
  /** Written as a stream: a comma after a single item too. */
  readonly stream: boolean
}

/** A question to the formatters and writers. A batch has the same one, with the same layout, for many texts. */
export type FormatCase = Data.TaggedEnum<{
  /** Format a document. `before`: what Lean said for the layout asked before. */
  Document: { readonly text: Uint8Array; readonly layout: Layout; readonly before: Option.Option<Answer> }
  /** Format what Lean made of `source` in the style `from`. `must`: what has to come out; `minimised`: what to ask next. */
  Again: { readonly text: Uint8Array; readonly layout: Layout; readonly from: Style; readonly source: Uint8Array; readonly must: Option.Option<string>; readonly minimised: Option.Option<string> }
  /** Write the document's values, each alone and all together. */
  Values: { readonly text: Uint8Array; readonly layout: Layout; readonly before: Option.Option<Answer> }
}>
export const FormatCase = Data.taggedEnum<FormatCase>()

/** Layouts that aren't the default one, for some of the batches. */
const OPTIONS = [{ indent: 4, width: 40 }, { indent: 1, width: 100 }, { indent: 2, width: 20 }, { indent: 8, width: 60 }, { indent: 0, width: 0 }]
const DEFAULT = { indent: 2, width: 80 }

const encode = (text: string): Uint8Array => new TextEncoder().encode(text)
const decode = (bytes: Uint8Array): string => new TextDecoder("utf-8", { ignoreBOM: true }).decode(bytes)

/** The part of an accepted answer that is the formatted text. */
const textOf = (answer: Answer): Option.Option<string> =>
  Option.flatMap(said(answer), Said.$match({ Accepted: ({ result }) => Record.get(result, "text"), Rejected: () => Option.none() }))

const kind: (c: FormatCase) => string = FormatCase.$match({
  Document: (c) => `format ${c.layout.style}`,
  Again: (c) => `${c.from} → ${c.layout.style}`,
  Values: (c) => `write ${c.layout.style}`,
})

/** The questions that follow from one answer: the next layout, the values, and the same text once more. */
const next = ([asked, answer]: readonly [FormatCase, Answer]): ReadonlyArray<FormatCase> =>
  FormatCase.$match(asked, {
    Document: ({ text, layout, before }) => {
      const styled = (style: Style): Layout => ({ ...layout, style })
      const again = Array.map(Option.toArray(textOf(answer)), (out) =>
        FormatCase.Again({ text: encode(out), layout, from: layout.style, source: text, must: Option.some(out), minimised: Option.none() }))
      switch (layout.style) {
        case "pretty":
          return [
            FormatCase.Document({ text, layout: styled("compact"), before: Option.some(answer) }),
            ...Array.map(["pretty", "compact", "minimised"] as const, (style) => FormatCase.Values({ text, layout: styled(style), before: Option.some(answer) })),
            ...again,
          ]
        case "compact":
          return [FormatCase.Document({ text, layout: styled("minimised"), before: Option.some(answer) }), ...again]
        case "minimised": {
          const compact = Option.flatMap(before, textOf)
          return [
            ...Array.map(Option.toArray(compact), (out) => FormatCase.Again({ text: encode(out), layout: styled("pretty"), from: "compact", source: text, must: Option.none(), minimised: textOf(answer) })),
            ...again,
          ]
        }
      }
    },
    Again: ({ layout, source, minimised }) =>
      Array.map(Option.toArray(minimised), (out) =>
        FormatCase.Again({ text: encode(out), layout, from: "minimised", source, must: textOf(answer), minimised: Option.none() })),
    Values: () => [],
  })

/** Whether a document is haus, and its error, don't depend on the layout. */
const sameAsBefore = (before: Option.Option<Answer>, now: Said): ReadonlyArray<string> => {
  const error = Said.$match({ Accepted: () => Option.none(), Rejected: (r) => Option.some(r.error) })
  const same = Option.match(Option.flatMap(before, said), { onNone: () => true, onSome: (was) => Equal.equals(error(was), error(now)) })
  return same ? [] : ["the same error in every layout"]
}

const laws = (c: FormatCase, now: Said): ReadonlyArray<string> =>
  Said.$match(now, {
    Rejected: () => FormatCase.$match(c, { Document: ({ before }) => sameAsBefore(before, now), Values: ({ before }) => sameAsBefore(before, now), Again: () => ["what a layout writes is haus"] }),
    Accepted: ({ result }) => {
      const text = Option.getOrElse(Record.get(result, "text"), () => "")
      return FormatCase.$match(c, {
        Document: (d) => [...sameAsBefore(d.before, now), ...brokenByFormatting(decode(d.text), text, d.layout)],
        Values: (v) => [...sameAsBefore(v.before, now), ...brokenByWriting(decode(v.text), result, v.layout)],
        Again: (a) => [
          ...(Option.exists(a.must, (must) => must !== text) ? [a.from === a.layout.style ? "formatting again changes nothing" : "minimised → pretty is compact → pretty"] : []),
          ...(a.from === a.layout.style || isPrettyWithoutComments(decode(a.source), text, a.layout) ? [] : [`${a.from} → pretty is pretty without comments`]),
        ],
      })
    },
  })

/** The case with a smaller text, which Lean hasn't seen: nothing is known of it, so only a difference between runners, or a rule of one layout, can show again. */
const withText = (text: Uint8Array): (c: FormatCase) => FormatCase =>
  FormatCase.$match({
    Document: (c) => FormatCase.Document({ ...c, text, before: Option.none() }),
    Again: (c) => FormatCase.Again({ ...c, text, source: text, must: Option.none(), minimised: Option.none() }),
    Values: (c) => FormatCase.Values({ ...c, text, before: Option.none() }),
  })

const layoutText = ({ indent, width, stream }: Layout): string => `(indent ${indent}, width ${width}${stream ? ", stream" : ""})`

const formatMode = (seeds: ReadonlyArray<Uint8Array>): Mode<FormatCase> => ({
  name: "format",
  listed: [],
  // The old generator draws from a random generator with a state: the layout of a batch, and then its documents. Every fourth batch, the second first, is written as a stream.
  random: (seed, batch) => {
    const rng = new Rng(seed)
    return pipe(
      Iterable.makeBy((k) => k),
      Iterable.flatMap((k) => {
        const layout: Layout = { style: "pretty", ...(rng.chance(0.7) ? DEFAULT : rng.pick(OPTIONS)), stream: k % 4 === 1 }
        return Iterable.makeBy(() => FormatCase.Document({ text: formatInput(rng, seeds), layout, before: Option.none() }), { length: batch })
      }),
    )
  },
  show: (c) => `${kind(c)} ${layoutText(c.layout)} ${showText(c.text)}`,
  kind,
  again: Array.of,
  smaller: (c) => Array.map(cuts(Array.fromIterable(c.text)), (some) => withText(Uint8Array.from(some))(c)),
  laws,
  // Questions of one kind and layout make a batch.
  follow: (asked) => pipe(asked, Array.flatMap(next), Array.groupBy(kind), Record.values),
})

export const format = Effect.map(suiteFiles(["valid", "format/cases", "format/examples"]), formatMode)
