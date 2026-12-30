/** The runners that take limits: a file with a line `DEPTH NUMBER EXPONENT TEXT KIND HEX` for each case, and a line for each answer (../../../src/limits.ts). */
import { Array, Duration, Effect, Number, Option, String } from "effect"
import { breaksOff, type Case, DEEPEST, line } from "../plain/limits-gen.ts"
import { Answer, type HausError, Said, said } from "../core/answer.ts"
import type { ReadLine } from "../core/lines.ts"
import { always, NODE, runner, under } from "../programs.ts"
import type { Judge, Runners } from "../run/fuzz.ts"
import { Input } from "../run/input.ts"
import { memoryLimit } from "../run/memory.ts"
import type { Limits } from "../run/runner.ts"
import { isPlaceOpen, type LimitCase, wanted } from "./limits.ts"

/** 0 for a place that isn't there. */
const numberAt = (found: RegExpMatchArray, i: number): number => Option.getOrElse(Number.parse(found[i] ?? ""), () => 0)

/** `ok CANONICAL`, `err PLACE CODE REASON` with a place in the text, a path, or both, or `skip`. */
export const limitLine: ReadLine = (text) => {
  if (String.startsWith("ok ")(text)) return Option.some(Answer.Accepted({ result: { "canonical form": String.slice(3)(text) } }))
  if (/^skip(?: |$)/.test(text)) return Option.some(Answer.SitsOut())
  return Option.map(String.match(/^err (\$[^\s:]*)?:?(?:(\d+):(\d+))? ([a-z][a-z0-9-]*)(?: |$)/)(text), (found) => {
    const [, path, , , code = ""] = found
    return Answer.Rejected({ error: Option.some({ code, line: numberAt(found, 2), column: numberAt(found, 3), details: path === undefined ? {} : { path } }) })
  })
}

const isText = Option.liftThrowable((bytes: Uint8Array) => new TextDecoder("utf-8", { fatal: true }).decode(bytes))
const isUtf8 = (c: Case): boolean => Option.isSome(isText(c.bytes))
const isJson = (c: Case): boolean => String.startsWith("json-")(c.kind)
const never = (): boolean => false
const notUtf8 = (...kinds: ReadonlyArray<Case["kind"]>) => (c: Case): boolean => Array.contains(kinds, c.kind) && !isUtf8(c)

/** The cases that a runner may skip, as its binding can't be given the limit or takes text where the bytes are none. All others it must answer. */
const SKIPS: { readonly [name in keyof typeof DEEPEST]: (c: Case) => boolean } = {
  lean: notUtf8("json-lines"),
  rust: notUtf8("json-import", "json-read"),
  typescript: notUtf8("parse", "json-import", "json-read"),
  python: never,
  // 0 means the default limit there.
  go: ({ limits }) => limits.depth === 0 || limits.number === 0 || limits.exponent === 0 || limits.text === 0,
  zig: never,
  swift: never,
  jvm: ({ limits }) => limits.number === 0 || limits.text === 0,
  // It reads and writes no JSON.
  ocaml: isJson,
  roc: notUtf8("json-import", "json-read", "json-lines"),
  blood: never,
}

/** Where Lean isn't asked, or can't be, only the case itself says what is right: a code, perhaps a place in the text, and no more. */
const isJudgedByLean = (c: LimitCase): boolean => c.withoutLean !== true && !SKIPS.lean(c)

/** What is compared of an error: its place only where the spec fixes it. */
const compared = (c: LimitCase, { code, line: at, column, details = {} }: HausError): HausError => {
  // A number over a limit that also breaks off (`1234.`) has either code, at the same place (spec §8).
  const either = isJson(c) && Array.contains(["number-too-long", "exponent-too-large"], code) && breaksOff(c, `${at}:${column}`)
  const known = { code: either ? "json-syntax" : code, details: isJudgedByLean(c) ? details : {} }
  const isPlaced = isJudgedByLean(c) || (c.want !== undefined && c.want !== "ok" && c.want.at !== undefined)
  return isPlaced && !isPlaceOpen(c.kind, code) ? { ...known, line: at, column } : { code: known.code, line: 0, column: 0, details: {} }
}

const about = (name: keyof typeof DEEPEST) => (c: LimitCase, answer: Answer): Answer => {
  const error = Option.flatMap(said(answer), Said.$match({ Accepted: () => Option.none(), Rejected: (r) => r.error }))
  // A depth that the binding doesn't support is refused whatever the input is (spec §7.3), and Lean supports all.
  if (c.limits.depth > DEEPEST[name]) return Option.exists(error, (e) => e.code === "unsupported-depth") ? Answer.SitsOut() : Answer.BadOutput({ line: "a depth that it doesn't support, and no unsupported-depth" })
  if (Answer.$is("SitsOut")(answer)) return SKIPS[name](c) ? answer : Answer.BadOutput({ line: "skip" })
  if (Answer.$is("Accepted")(answer)) return isJudgedByLean(c) ? answer : Answer.Accepted({ result: {} })
  return Option.match(error, { onNone: () => answer, onSome: (e) => Answer.Rejected({ error: Option.some(compared(c, e)) }) })
}

const LEAN_SKIPS: LimitCase = { kind: "parse", limits: { depth: 1, number: 1, exponent: 1, text: 1 }, bytes: new Uint8Array() }

/** Lean's answer, or what the case wants where Lean isn't asked. */
const truth: Judge<LimitCase>["truth"] = ([lean], c) =>
  Answer.$is("SitsOut")(lean) && c.want !== undefined ? wanted(c.want) : lean

const runners = Effect.fn("runners")(function* (root: string, limits: Partial<Limits> = {}) {
  const at = yield* under(root)
  const input = Input.Lines<LimitCase>({ line })
  const one = (name: keyof typeof DEEPEST, program: string, args: ReadonlyArray<string> = ["--limits"], files: ReadonlyArray<string> = []) => {
    const made = runner(name, always(input, { args: (file) => [file], read: limitLine, about: about(name) }), program, args, files)
    return { ...made, limits: { ...made.limits, ...limits } }
  }
  const typescript = at("fuzz/src/typescript/ts-runner.ts")
  const python = at("python/fuzz/runner.py")
  const lean = runner(
    "lean",
    always(Input.Lines<LimitCase>({ line: (c) => line(c.withoutLean === true ? LEAN_SKIPS : c) }), {
      args: (file) => [file],
      read: limitLine,
      about: (c: LimitCase, answer) => (c.withoutLean === true ? Answer.SitsOut() : about("lean")(c, answer)),
    }),
    at("spec/lean/.lake/build/bin/haus-ref"),
    ["--limits-batch"],
  )
  return {
    judge: { runners: [lean], truth },
    others: [
      one("rust", at("rust/target/release/examples/fuzz_runner")),
      one("typescript", NODE, [typescript, "--limits"], [typescript, at("typescript/packages/haus/dist/index.js")]),
      one("python", at("python/.venv/bin/python"), [python, "--limits"], [python]),
      one("go", at("fuzz/.build/go-runner")),
      one("zig", at("zig/zig-out/bin/zig-runner")),
      one("swift", at("fuzz/.build/swift-runner")),
      one("jvm", at("fuzz/.build/jvm-runner/bin/jvm-runner"), ["--limits"], [at("fuzz/.build/jvm-runner/lib")]),
      one("ocaml", at("ocaml/_build/default/fuzz/runner.exe")),
      one("roc", at("fuzz/.build/roc-runner")),
      one("blood", at("fuzz/.build/blood-runner")),
    ],
  } satisfies Runners<LimitCase>
})

export const limitRunners = (root: string) => runners(root)
/** For texts of 16 Mi characters, one at a time, with more time and memory. */
export const bigLimitRunners = Effect.fn("bigLimitRunners")(function* (root: string) {
  const memory = yield* memoryLimit(4096)
  return yield* runners(root, { time: () => Duration.seconds(60), memory })
})
