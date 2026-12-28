/** What a runner gave for one case, and every way in which a run of it can fail. */
import { Array, Data, Formatter, Option, Record, Schema, String } from "effect"

/** Why a run of a runner on a batch counts for nothing. */
export const Failure = Schema.TaggedUnion({
  Exited: { code: Schema.Int, stderr: Schema.String },
  /** Ended by a signal that wasn't ours. */
  Killed: { how: Schema.String, stderr: Schema.String },
  Hung: { seconds: Schema.Finite },
  TooMuchOutput: { bytes: Schema.Int },
  /** Its output couldn't be read to the end. */
  Unreadable: { why: Schema.String },
  NotUtf8: {},
  /** The output stops in the middle of a line. */
  CutOff: {},
  WrongLineCount: { lines: Schema.Int, cases: Schema.Int },
})
export type Failure = typeof Failure.Type

/** The parts of a result by their names, each in a form in which equal means the same. std/time has none. */
export type Result = Record.ReadonlyRecord<string, string>

/** An error with its code (spec §17) and its place (§8). */
export interface HausError {
  readonly code: string
  readonly line: number
  readonly column: number
}

/** What the runner said. std/time says no more than "no": there is no error then. */
export type Said = Data.TaggedEnum<{
  Accepted: { readonly result: Result }
  Rejected: { readonly error: Option.Option<HausError> }
}>
export const Said = Data.taggedEnum<Said>()

export type Answer =
  | Said
  | Data.TaggedEnum<{
    /** A line that isn't one of the protocol's: never a rejection. */
    BadOutput: { readonly line: string }
    /** Two answers of the judge that can't both be right (a mode's `truth`). */
    Contradiction: { readonly texts: ReadonlyArray<string> }
    /** The runner fails on this case, also when it gets it alone. */
    NoAnswer: { readonly failure: Failure }
    /** The runner was stopped before it got this case. */
    NotAsked: {}
    /** The binding has nothing for such a case: its table of runners says so, never the runner itself. */
    SitsOut: {}
  }>
export const Answer = Data.taggedEnum<Answer>()

/** What was said, if anything: a crash, a hang or a bad line says nothing. */
export const said: (a: Answer) => Option.Option<Said> = Answer.$match({
  Accepted: (a) => Option.some<Said>(a),
  Rejected: (a) => Option.some<Said>(a),
  BadOutput: () => Option.none(),
  Contradiction: () => Option.none(),
  NoAnswer: () => Option.none(),
  NotAsked: () => Option.none(),
  SitsOut: () => Option.none(),
})

const withStderr = (what: string, stderr: string): string => (String.isEmpty(stderr) ? what : `${what}: ${stderr}`)

export const failureText = Failure.match({
  Exited: (f) => withStderr(`exit ${f.code}`, f.stderr),
  Killed: (f) => withStderr(f.how, f.stderr),
  Hung: (f) => `no answer within ${f.seconds} s`,
  TooMuchOutput: (f) => `more than ${f.bytes} bytes of output`,
  Unreadable: (f) => `unreadable output: ${f.why}`,
  NotUtf8: () => "output that isn't UTF-8",
  CutOff: () => "output that stops in the middle of a line",
  WrongLineCount: (f) => `${f.lines} lines for ${f.cases} cases`,
})

const resultText = (result: Result): string => Array.join(Record.values(Record.map(result, (text) => ` ${text}`)), "")

export const answerText: (a: Answer) => string = Answer.$match({
  Accepted: (a) => `ok${resultText(a.result)}`,
  Rejected: (a) => Option.match(a.error, { onNone: () => "no", onSome: (e) => `err ${e.line}:${e.column} ${e.code}` }),
  BadOutput: (a) => `bad output ${Formatter.formatJson(String.takeLeft(a.line, 200))}`,
  Contradiction: (a) => `contradicts itself: ${Array.join(a.texts, " / ")}`,
  NoAnswer: (a) => failureText(a.failure),
  NotAsked: () => "not asked: the runner was stopped",
  SitsOut: () => "sits out",
})
