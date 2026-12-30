/** What is right: Lean's answer. Everything else is compared with it, case by case. */
import { Array, Data, Equal, Option, Record } from "effect"
import { Answer, type HausError, type Result, Said, said } from "./answer.ts"
import { comparedPlace } from "./place.ts"

/** The answers to one case: the judge's, and those of the runners under test, of which there is at least one. */
export interface Answers {
  readonly judge: Answer
  readonly others: Array.NonEmptyReadonlyArray<Named>
  /** Rules of the spec that the judge's own answer breaks (a mode's `laws`). */
  readonly broken: ReadonlyArray<string>
}
export interface Named {
  readonly runner: string
  readonly answer: Answer
  /** How it compares with the judge's; if left out, as `compared` says. */
  readonly against?: Comparison
}

/** An answer held against the judge's. */
export type Comparison = Data.TaggedEnum<{
  Right: {}
  /** Not contradicted by the judge, who has no word on a part of it. `why` says which part, and who had a word instead: the report counts these apart. */
  Beyond: { readonly why: string }
  /** Wrong, and known to be: a difference that waits for its repair (./known.ts). The report counts these apart too. */
  Known: { readonly row: string }
  Wrong: { readonly kind: Kind }
}>
export const Comparison = Data.taggedEnum<Comparison>()

/** One runner's mistake, by its kind alone. Two cases with equal mistakes fail in the same way. */
export interface Mistake {
  readonly runner: string
  readonly kind: Kind
}
export type Kind = "accepts" | "rejects" | "no result" | `another ${string}` | `breaks ${string}` | "bad output" | "contradicts itself"

export type Verdict = Data.TaggedEnum<{
  /** At least one runner said what the judge said, and none said anything else. */
  Agreed: { readonly said: Said; readonly runners: Array.NonEmptyReadonlyArray<string> }
  Wrong: { readonly mistakes: Array.NonEmptyReadonlyArray<Mistake> }
  /** The judge or every other runner gave no answer. A crash never agrees with anything, not even with the same crash. */
  NotCompared: {}
}>
export const Verdict = Data.taggedEnum<Verdict>()

export const JUDGE = "lean"

/** The first part of `got` that isn't as in `right`. A runner may give fewer parts than the judge, but not none. */
const wrongResult = (right: Result, got: Result): Option.Option<Kind> =>
  Record.isEmptyReadonlyRecord(got) && !Record.isEmptyReadonlyRecord(right)
    ? Option.some("no result")
    : Option.map(
      Array.findFirst(Record.keys(got), (part) => !Equal.equals(Record.get(right, part), Record.get(got, part))),
      (part): Kind => `another ${part}`,
    )

const wrongError = (right: Option.Option<HausError>, got: Option.Option<HausError>): Option.Option<Kind> => {
  const isOther = <A>(of: (e: HausError) => A) => !Equal.equals(Option.map(right, of), Option.map(got, of))
  if (isOther((e) => e.code)) return Option.some("another code")
  if (isOther(comparedPlace)) return Option.some("another place")
  const details = (error: Option.Option<HausError>): Result => Option.getOrElse(Option.flatMapNullishOr(error, (e) => e.details), () => ({}))
  return wrongResult(details(right), details(got))
}

/** What is wrong with an answer when the judge said `right`. */
const wrongWith = (right: Said, open: boolean): (got: Said) => Option.Option<Kind> =>
  Said.$match(right, {
    Accepted: ({ result }) => Said.$match({ Accepted: (got) => wrongResult(result, got.result), Rejected: () => Option.some<Kind>("rejects") }),
    Rejected: ({ error }) => Said.$match({ Accepted: () => Option.some<Kind>("accepts"), Rejected: (got) => (open ? Option.none() : wrongError(error, got.error)) }),
  })

/**
 * The usual comparison: the same result, or the same error at the same place. `open`: the case may have several mistakes,
 * and which of them is reported is open (spec §17), so of an error only that there is one is compared.
 */
export const compared = (right: Said, got: Said, open = false): Comparison =>
  Option.match(wrongWith(right, open)(got), { onNone: () => Comparison.Right(), onSome: (kind) => Comparison.Wrong({ kind }) })

/** What is wrong with an answer. When the judge said nothing, only what is wrong by itself. */
const wrong = (right: Option.Option<Said>, against?: Comparison): (answer: Answer) => Option.Option<Kind> => {
  const compare = Option.match(right, {
    onNone: () => () => Option.none<Kind>(),
    onSome: (said) => (against === undefined ? wrongWith(said, false) : () => (Comparison.$is("Wrong")(against) ? Option.some(against.kind) : Option.none())),
  })
  return Answer.$match({
    Accepted: (got) => compare(got),
    Rejected: (got) => compare(got),
    BadOutput: () => Option.some<Kind>("bad output"),
    Contradiction: () => Option.some<Kind>("contradicts itself"),
    // The failure is a finding of its own, and the case counts as not compared.
    NoAnswer: () => Option.none(),
    NotAsked: () => Option.none(),
    SitsOut: () => Option.none(),
  })
}

export const verdict = ({ judge, others, broken }: Answers): Verdict => {
  const right = said(judge)
  const lawless = Array.map(broken, (law): Mistake => ({ runner: JUDGE, kind: `breaks ${law}` }))
  const differing = Array.getSomes(Array.map(
    Array.prepend(others, { runner: JUDGE, answer: judge }),
    ({ runner, answer, against }: Named) => Option.map(wrong(right, against)(answer), (kind): Mistake => ({ runner, kind })),
  ))
  const agreeing = Array.getSomes(Array.map(others, ({ runner, answer }) => Option.as(said(answer), runner)))
  return Array.match(Array.appendAll(differing, lawless), {
    onNonEmpty: (found) => Verdict.Wrong({ mistakes: found }),
    onEmpty: () =>
      Option.match(Option.all([right, Option.liftPredicate(agreeing, Array.isArrayNonEmpty)]), {
        onNone: () => Verdict.NotCompared(),
        onSome: ([what, runners]) => Verdict.Agreed({ said: what, runners }),
      }),
  })
}

export const mistakesIn: (v: Verdict) => ReadonlyArray<Mistake> = Verdict.$match({
  Agreed: () => [],
  Wrong: (v) => v.mistakes,
  NotCompared: () => [],
})
