/** What a runner gave for one case, and every way in which a run of it can fail. */
import { Array, Data, Formatter, Option, Record, Schema, String } from "effect"

/** Why a run of a runner on a batch counts for nothing. */
export const Failure = Schema.TaggedUnion({
  Exited: { code: Schema.Int, stderr: Schema.String },
  /** Ended by a signal that wasn't ours. */
  Killed: { how: Schema.String, stderr: Schema.String },
  Hung: { seconds: Schema.Finite },
  TooMuchOutput: { bytes: Schema.Int },
  TooMuchMemory: { megabytes: Schema.Int },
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

/** An error with its code (spec §17) and its place: in the text (§8), in the value (§15), or in both, as in JSON (§16.3). */
export interface HausError {
  readonly code: string
  /** 0 and 0 when the error has no place in the text. */
  readonly line: number
  readonly column: number
  /** Where in the value: `$.items[2]`. */
  readonly path?: string
  /** What the runner says of it. It may show a secret, so nothing prints it: modes only look for one in it. */
  readonly message?: string
  /** What else is compared, by name: a rule's message. */
  readonly details?: Result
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
  TooMuchMemory: (f) => `more than ${f.megabytes} MB of memory`,
  Unreadable: (f) => `unreadable output: ${f.why}`,
  NotUtf8: () => "output that isn't UTF-8",
  CutOff: () => "output that stops in the middle of a line",
  WrongLineCount: (f) => `${f.lines} lines for ${f.cases} cases`,
})

const resultText = (result: Result): string => Array.join(Record.values(Record.map(result, (text) => ` ${text}`)), "")

const placeText = ({ path, line, column }: HausError): string => Array.join([...Array.fromNullishOr(path), ...(line === 0 ? [] : [`${line}:${column}`])], ":")
const errorText = (e: HausError): string => Array.join(["err", ...Array.filter([placeText(e)], String.isNonEmpty), e.code], " ") + resultText(e.details ?? {})

export const answerText: (a: Answer) => string = Answer.$match({
  Accepted: (a) => `ok${resultText(a.result)}`,
  Rejected: (a) => Option.match(a.error, { onNone: () => "no", onSome: errorText }),
  BadOutput: (a) => `bad output ${Formatter.formatJson(String.takeLeft(a.line, 200))}`,
  Contradiction: (a) => `contradicts itself: ${Array.join(a.texts, " / ")}`,
  NoAnswer: (a) => failureText(a.failure),
  NotAsked: () => "not asked: the runner was stopped",
  SitsOut: () => "sits out",
})
