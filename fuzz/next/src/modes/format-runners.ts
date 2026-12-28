/**
 * The formatters and value writers: `program --format STYLE --indent N --width N [--stream] DIR N`, and the same with
 * `--write` (../../../README.md, "The line formats"). A binding without a writer sits those questions out.
 */
import { Array, Effect, Formatter, Option, pipe, Record, Schema } from "effect"
import type { Result } from "../core/answer.ts"
import { resultLine, textLine } from "../core/text-lines.ts"
import { NODE, onlyJudge, runner, under } from "../programs.ts"
import type { Runners } from "../run/fuzz.ts"
import { Input } from "../run/input.ts"
import type { Asks, Question } from "../run/runner.ts"
import { FormatCase, type Layout, type Style } from "./format.ts"

const FILES = Input.Files<FormatCase>({ bytes: (c) => c.text })

/** What a writer gives besides each value alone: the whole file, or all values as a stream, a comma after each. */
type Part = "file" | "stream"

const asked = (args: ReadonlyArray<string>, { stream }: Layout, read: Question["read"]): Question => ({
  args: (dir, cases) => [...args, ...(stream ? ["--stream"] : []), dir, `${cases}`],
  read,
})

const formatted = textLine("text", Schema.decodeUnknownOption(Schema.fromJsonString(Schema.String)))

const Written = Schema.Struct({
  values: Schema.Array(Schema.String),
  file: Schema.optionalKey(Schema.NullOr(Schema.String)),
  stream: Schema.optionalKey(Schema.NullOr(Schema.String)),
})
const decodeWritten = Schema.decodeUnknownOption(Schema.fromJsonString(Written))

/** The parts that were written. All in `gives` must be there: a writer that stops giving one isn't compared on less. */
const written = (gives: ReadonlyArray<Part>, more: (values: ReadonlyArray<string>) => Result = () => ({})) =>
  resultLine((json) =>
    Option.flatMap(decodeWritten(json), ({ values, file, stream }) => {
      const parts: Result = { ...Record.getSomes({ file: Option.fromNullishOr(file), stream: Option.fromNullishOr(stream) }), ...more(values) }
      return Array.every(gives, (part) => Record.has(parts, part)) ? Option.some({ values: Formatter.formatJson(values), ...parts }) : Option.none()
    }))

const options = ({ style, indent, width }: Layout): ReadonlyArray<string> => [style, "--indent", `${indent}`, "--width", `${width}`]

const format = ({ layout }: { readonly layout: Layout }): Option.Option<Question> => Option.some(asked(["--format", ...options(layout)], layout, formatted))

const asks = (formats: (c: { readonly layout: Layout }) => Option.Option<Question>, writes: (layout: Layout) => Option.Option<Question>): Asks<FormatCase> => ({
  input: FILES,
  question: FormatCase.$match({ Document: formats, Again: formats, Values: ({ layout }) => writes(layout) }),
})

/** Formats and writes in every layout. */
const everything = asks(format, (layout) => Option.some(asked(["--write", ...options(layout)], layout, written(["file"]))))

/** A writer without a pretty layout. */
const plainWriter = (gives: Record.ReadonlyRecord<Exclude<Style, "pretty">, ReadonlyArray<Part>>) => (layout: Layout): Option.Option<Question> =>
  layout.style === "pretty" ? Option.none() : Option.some(asked(["--write", layout.style], layout, written(gives[layout.style])))

const LEAN: Asks<FormatCase> = asks(
  ({ layout }) => Option.some(asked(["--format-batch", layout.style, `${layout.indent}`, `${layout.width}`], layout, formatted)),
  (layout) =>
    Option.some(asked(
      ["--write-batch", ...(layout.style === "pretty" ? ["pretty", `${layout.indent}`, `${layout.width}`] : [layout.style])],
      layout,
      // What writers that always write a stream must give.
      written(["file"], (values) => ({ stream: pipe(values, Array.map((v) => `${v},\n`), Array.join("")) })),
    )),
)

export const formatRunners = Effect.fn("formatRunners")(function* (root: string) {
  const at = yield* under(root)
  // Ours, not `root`'s: it only calls the package that is tested.
  const typescript = `${import.meta.dirname}/format-typescript.ts`
  const haus = at("typescript/packages/haus/dist/index.js")
  const python = at("python/fuzz/runner.py")
  return {
    judge: onlyJudge(runner("lean", LEAN, at("spec/lean/.lake/build/bin/haus-ref"))),
    others: [
      runner("typescript", everything, NODE, [typescript, haus], [typescript, haus]),
      runner("rust", asks(format, plainWriter({ compact: ["file", "stream"], minimised: [] })), at("rust/target/release/examples/fuzz_runner")),
      // It has no formatter.
      runner("roc", asks(() => Option.none(), plainWriter({ compact: ["stream"], minimised: ["stream"] })), at("fuzz/.build/roc-runner")),
      runner("python", everything, at("python/.venv/bin/python"), [python], [python]),
      runner("go", everything, at("fuzz/.build/go-runner")),
      runner("swift", everything, at("fuzz/.build/swift-runner")),
      runner("jvm", everything, at("fuzz/.build/jvm-runner/bin/jvm-runner"), [], [at("fuzz/.build/jvm-runner/lib")]),
      runner("zig", everything, at("zig/zig-out/bin/zig-runner")),
      runner("ocaml", everything, at("ocaml/_build/default/fuzz/runner.exe")),
      runner("blood", everything, at("fuzz/.build/blood-runner")),
    ],
  } satisfies Runners<FormatCase>
})
