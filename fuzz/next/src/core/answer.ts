/** What a runner gave for one case, and every way in which a run of it can fail. */
import { Data, Formatter, Option, Schema, String } from "effect"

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

/** What the runner said. `result` and `error` are compared as texts; std/time has neither, there both are "". */
export type Said = Data.TaggedEnum<{
  Accepted: { readonly result: string }
  Rejected: { readonly error: string }
}>

export type Answer =
  | Said
  | Data.TaggedEnum<{
    /** A line that isn't one of the protocol's: never a rejection. */
    BadOutput: { readonly line: string }
    /** The runner fails on this case, also when it gets it alone. */
    NoAnswer: { readonly failure: Failure }
    /** The runner was stopped before it got this case. */
    NotAsked: {}
  }>
export const Answer = Data.taggedEnum<Answer>()

/** What was said, if anything: a crash, a hang or a bad line says nothing. */
export const said: (a: Answer) => Option.Option<Said> = Answer.$match({
  Accepted: (a) => Option.some<Said>(a),
  Rejected: (a) => Option.some<Said>(a),
  BadOutput: () => Option.none(),
  NoAnswer: () => Option.none(),
  NotAsked: () => Option.none(),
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

export const answerText: (a: Answer) => string = Answer.$match({
  Accepted: (a) => String.trimEnd(`ok ${a.result}`),
  Rejected: (a) => String.trimEnd(`no ${a.error}`),
  BadOutput: (a) => `bad output ${Formatter.formatJson(String.takeLeft(a.line, 200))}`,
  NoAnswer: (a) => failureText(a.failure),
  NotAsked: () => "not asked: the runner was stopped",
})
