/** Something the run must not be green with. */
import { Array, Data, String } from "effect"
import { answerText, type Failure, failureText } from "./answer.ts"
import { type Answers, JUDGE, type Mistake, type Named } from "./judge.ts"

type Mistakes = ReadonlyArray<Mistake>

/** Cases are held as the text a person reads. */
export type Finding = Data.TaggedEnum<{
  Wrong: { readonly case: string; readonly mistakes: Mistakes; readonly answers: Answers }
  /** A case of an earlier `Wrong`, made smaller; it fails in the same way. */
  Smaller: { readonly case: string; readonly mistakes: Mistakes }
  /** The case of an earlier `Wrong` run again by itself, with another verdict. */
  NotAlone: { readonly case: string; readonly mistakes: Mistakes; readonly alone: Mistakes }
  /** The smallest part of a batch that still fails: one case, or several whose parts pass (or weren't tried). */
  RunFailed: { readonly runner: string; readonly failure: Failure; readonly cases: number; readonly first: string }
  /** The runner used up its budget of failed runs. */
  Stopped: { readonly runner: string; readonly failedRuns: number; readonly hangingSeconds: number; readonly last: Failure }
  /** What an input costs grows too fast, is too much, or wasn't measured (../cost). */
  Costly: { readonly runner: string; readonly cell: string; readonly why: string }
  /** The runner was built again during the run: its answers are of two programs. */
  Changed: { readonly runner: string; readonly file: string }
}>
export const Finding = Data.taggedEnum<Finding>()

const mistakesText: (mistakes: Mistakes) => string = Array.match({
  onEmpty: () => "nothing wrong",
  onNonEmpty: (mistakes) => Array.join(Array.map(mistakes, (m) => `${m.runner} ${m.kind}`), ", "),
})

const answerLine = ({ runner, answer }: Named): string => `\n  ${String.padEnd(10)(runner)} ${answerText(answer)}`

export const findingText: (f: Finding) => string = Finding.$match({
  Wrong: (f) => `WRONG (${mistakesText(f.mistakes)}): ${f.case}${Array.join(Array.map(Array.prepend(f.answers.others, { runner: JUDGE, answer: f.answers.judge }), answerLine), "")}`,
  Smaller: (f) => `smaller (${mistakesText(f.mistakes)}): ${f.case}`,
  NotAlone: (f) => `not alone (${mistakesText(f.mistakes)}): ${f.case} run by itself: ${mistakesText(f.alone)}`,
  RunFailed: (f) =>
    f.cases === 1
      ? `FAILED: ${f.runner} on ${f.first}: ${failureText(f.failure)}`
      : `FAILED: ${f.runner} on a batch of ${f.cases} cases, from ${f.first} on, but on no smaller part that was tried: ${failureText(f.failure)}`,
  Stopped: (f) => `STOPPED: ${f.runner}: ${f.failedRuns} failed runs, ${f.hangingSeconds} s without an answer; the last: ${failureText(f.last)}`,
  Costly: (f) => `COSTLY: ${f.runner} ${f.cell}: ${f.why}`,
  Changed: (f) => `CHANGED: ${f.runner}: ${f.file} was replaced during the run; run again`,
})
