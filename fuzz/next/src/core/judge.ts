/** What is right: Lean's answer. Everything else is compared with it, case by case. */
import { Array, Data, Option } from "effect"
import { Answer, type Said, said } from "./answer.ts"

/** The answers to one case: the judge's, and those of the runners under test, of which there is at least one. */
export interface Answers {
  readonly judge: Answer
  readonly others: Array.NonEmptyReadonlyArray<Named>
}
export interface Named {
  readonly runner: string
  readonly answer: Answer
}

/** One runner's mistake, by its kind alone. Two cases with equal mistakes fail in the same way. */
export interface Mistake {
  readonly runner: string
  readonly kind: Kind
}
export type Kind = "accepts" | "rejects" | "another result" | "another error" | "bad output"

export type Verdict = Data.TaggedEnum<{
  /** At least one runner said what the judge said, and none said anything else. */
  Agreed: { readonly said: Said; readonly runners: Array.NonEmptyReadonlyArray<string> }
  Wrong: { readonly mistakes: Array.NonEmptyReadonlyArray<Mistake> }
  /** The judge or every other runner gave no answer. A crash never agrees with anything, not even with the same crash. */
  NotCompared: {}
}>
export const Verdict = Data.taggedEnum<Verdict>()

export const JUDGE = "lean"

const unless = (same: boolean, kind: Kind): Option.Option<Kind> => (same ? Option.none() : Option.some(kind))

/** What is wrong with an answer when the judge gave `right`, or gave nothing. */
const wrongWith = (right: Option.Option<Said>): (answer: Answer) => Option.Option<Kind> => {
  const judged = (onAccepted: (result: string) => Option.Option<Kind>, onRejected: (error: string) => Option.Option<Kind>) =>
    Option.flatMap(right, Answer.$match({
      Accepted: (r) => onAccepted(r.result),
      Rejected: (r) => onRejected(r.error),
      BadOutput: () => Option.none(),
      NoAnswer: () => Option.none(),
      NotAsked: () => Option.none(),
    }))
  return Answer.$match({
    Accepted: ({ result }): Option.Option<Kind> => judged((r) => unless(r === result, "another result"), () => Option.some<Kind>("accepts")),
    Rejected: ({ error }) => judged(() => Option.some<Kind>("rejects"), (e) => unless(e === error, "another error")),
    BadOutput: () => Option.some<Kind>("bad output"),
    // The failure is a finding of its own, and the case counts as not compared.
    NoAnswer: () => Option.none(),
    NotAsked: () => Option.none(),
  })
}

export const verdict = ({ judge, others }: Answers): Verdict => {
  const right = said(judge)
  const wrong = wrongWith(right)
  const mistakes = Array.getSomes(Array.map(
    Array.prepend(others, { runner: JUDGE, answer: judge }),
    ({ runner, answer }) => Option.map(wrong(answer), (kind): Mistake => ({ runner, kind })),
  ))
  const agreeing = Array.getSomes(Array.map(others, ({ runner, answer }) => Option.as(said(answer), runner)))
  return Array.match(mistakes, {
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
