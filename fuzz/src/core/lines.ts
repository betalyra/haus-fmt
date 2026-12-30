/** From a runner's output to its answers: exactly one line for each case, or the run failed. */
import { Array, identity, Option, Result, String } from "effect"
import { Answer, Failure } from "./answer.ts"

/** Reads one line of a mode's protocol; none for a line that isn't in it. */
export type ReadLine = (line: string) => Option.Option<Answer>
/** Makes one line for each case of a protocol that has more, or fewer. A line that it can't place stays, and is then none that can be read. */
export type Arrange = (lines: ReadonlyArray<string>) => ReadonlyArray<string>

/** The lines, without what follows the last line end. An empty line counts: a runner that prints one is out of step. */
const linesOf = (output: string): Result.Result<ReadonlyArray<string>, Failure> => {
  const parts = String.split(output, "\n")
  return String.isEmpty(Array.lastNonEmpty(parts)) ? Result.succeed(Array.initNonEmpty(parts)) : Result.fail(Failure.make({ _tag: "CutOff" }))
}

export const readAnswers = (output: string, cases: number, read: ReadLine, arrange: Arrange = identity): Result.Result<ReadonlyArray<Answer>, Failure> =>
  linesOf(output).pipe(
    Result.map(arrange),
    Result.filterOrFail(
      (lines) => lines.length === cases,
      (lines) => Failure.make({ _tag: "WrongLineCount", lines: lines.length, cases }),
    ),
    Result.map(Array.map((line) => Option.getOrElse(read(line), () => Answer.BadOutput({ line })))),
  )
