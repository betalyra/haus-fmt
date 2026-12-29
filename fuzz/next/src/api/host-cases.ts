/**
 * What only a program can do to a value, and no text: change it after it was built, let it contain itself, give the
 * constructors and encoders something that is no value, set codecs. Each is a line `WHAT ARGUMENTS` for the programs that
 * know it (./host-typescript.ts, ./host.py). Lean has no model of a host's objects, so what must come out is the spec's
 * word, named with each kind.
 */
import { Array, Formatter, Option } from "effect"
import { Hex } from "effect/encoding"
import { DEFAULTS } from "../../../src/limits-gen.ts"
import { Said } from "../core/answer.ts"
import { BuiltCase, MAY_PASS, rejected } from "./built.ts"

const TYPESCRIPT = ["typescript"]
const PYTHON = ["python"]
const ALL = ["typescript", "effect", "python"]

/** A line for the programs: words, and texts, which are put in hex. */
interface Line {
  readonly words: ReadonlyArray<string>
  readonly texts?: ReadonlyArray<string>
}
const written = ({ words, texts = [] }: Line) => ({
  line: Array.join([...words, ...Array.map(texts, (text) => Hex.encode(new TextEncoder().encode(text)))], " "),
  shown: Array.join([...words, ...Array.map(texts, (text) => Formatter.formatJson(text))], " "),
})
const host = (kind: string, line: Line, runners: ReadonlyArray<string>, code: string, places: Array.NonEmptyReadonlyArray<string> = ["$"]): BuiltCase =>
  BuiltCase.Host({ kind, ...written(line), runners, want: rejected(code, Array.headNonEmpty(places)), places })
const fine = (kind: string, line: Line, runners: ReadonlyArray<string>, outcome = "done"): BuiltCase =>
  BuiltCase.Host({ kind, ...written(line), runners, want: Said.Accepted({ result: { outcome } }), places: [] })

// ── values changed after they were built (§11, "Values don't change") ──

/** What takes a value, and the place that it names: of the second of two values for `file` and `hash-all` (§11, §12). */
const WRITERS: ReadonlyArray<readonly [name: string, place: string]> = [
  ["canonical", "$"], ["hash", "$"], ["pretty", "$"], ["compact", "$"], ["minimised", "$"], ["json", "$"], ["equals", "$"], ["compare", "$"], ["file", "$[1]"], ["hash-all", "$[1]"],
]
/** How long and how deep the container is afterwards: longer or shorter, or endless. */
const CHANGES = ["add", "remove", "longer", "shorter", "deeper", "self"]
/** `[1, "x"]`, `{ a: 1, b: "x" }`, `T(1, "x")`, `T { a: 1, b: "x" }`. */
const SHAPES = ["array", "record", "tag", "tag-record"]

/**
 * TypeScript's constructors freeze arrays, so there only the fields of a record can be changed; an array that was parsed
 * can be, but has no recorded length (§7.2). Only a value that contains itself has no text, so only that must be refused.
 */
const changers = (shape: string, change: string): ReadonlyArray<string> => (shape === "record" || shape === "tag-record" || change === "self" ? [...TYPESCRIPT, ...PYTHON] : PYTHON)

const changed: ReadonlyArray<BuiltCase> = Array.flatMap(SHAPES, (shape) =>
  Array.flatMap(CHANGES, (change) =>
    Array.flatMap(["itself", "inside"], (where) =>
      Array.map(WRITERS, ([writer, place]) => host(change === "self" ? "changed to contain itself (§11)" : MAY_PASS, { words: ["changed", shape, change, where, writer] }, changers(shape, change), "value-changed", [place])))))

// ── parts in more than one place (§7.2) ──────────────────────

/** `[]`, and then a container that holds the one before twice: what each step adds to twice the length of its canonical form. */
const DOUBLED: ReadonlyArray<readonly [shape: string, more: number]> = [["array", 3], ["record", 7], ["tag", 4], ["tag-record", 8]]
const lengthOf = (steps: number, more: number): number => (steps === 0 ? 2 : 2 * lengthOf(steps - 1, more) + more)
/** The most steps within the default text limit, which counts two characters more than the canonical form has. */
const mostSteps = (more: number, steps = 0): number => (lengthOf(steps + 1, more) + 2 > DEFAULTS.text ? steps : mostSteps(more, steps + 1))

const SHARED = "a part in many places, at the default text limit (§7.2)"
const doubled: ReadonlyArray<BuiltCase> = Array.flatMap(DOUBLED, ([shape, more]) => {
  const most = mostSteps(more)
  const line = (steps: number): Line => ({ words: ["doubled", shape, `${steps}`] })
  return [fine(SHARED, line(most), [...TYPESCRIPT, ...PYTHON], `${lengthOf(most, more)}`), host(SHARED, line(most + 1), [...TYPESCRIPT, ...PYTHON], "text-too-long")]
})

// ── objects that contain themselves (§15) ────────────────────

/** A type that leads back to itself: how a value of it holds another, an end, and the steps to the one inside. */
const LOOPS: ReadonlyArray<{ readonly type: string; readonly end: string; readonly around: (inner: string) => string; readonly steps: ReadonlyArray<string> }> = [
  { type: "Array T", end: "[]", around: (inner) => `[${inner}]`, steps: [".next", "[0]"] },
  { type: "Maybe T", end: "None", around: (inner) => `Some(${inner})`, steps: [".next", "[0]"] },
  { type: "Map T", end: "{}", around: (inner) => `{ k: ${inner} }`, steps: [".next", ".k"] },
  // A record payload has its fields at the tag's place.
  { type: "< End | More T >", end: "End", around: (inner) => `More(${inner})`, steps: [".next"] },
  { type: "< End | More { t: T } >", end: "End", around: (inner) => `More { t: ${inner} }`, steps: [".next", ".t"] },
]

/** A chain of `n`: 0, 1, …; the last has `n: 9`, and a program puts the first in its place. */
const chain = (length: number, end: string, around: (inner: string) => string, n = 0): string =>
  n === length ? `{ n: 9, next: ${end} }` : `{ n: ${n}, next: ${around(chain(length, end, around, n + 1))} }`

/** Each value on the way round contains itself, and the spec doesn't say which of them is named: any place on the first two rounds. */
const placesOf = (steps: ReadonlyArray<string>, length: number): Array.NonEmptyReadonlyArray<string> => {
  const way: ReadonlyArray<string> = Array.flatten(Array.replicate(steps, 2 * (length + 1)))
  return ["$", ...Array.map(way, (_, i) => `$${Array.join(Array.take(way, i + 1), "")}`)]
}

const cyclic: ReadonlyArray<BuiltCase> = Array.flatMap(LOOPS, ({ type, end, around, steps }) =>
  Array.map([1, 2, 3], (length) => host("contains itself (§15)", { words: ["cyclic"], texts: [type, chain(length, end, around)] }, ALL, "cyclic-value", placesOf(steps, length))))

// ── what is no value, or none of the type (§11, §15) ─────────

/** `nothing`: undefined or None. `text`: a string that is no number, time or tag. */
const FOREIGN = ["nothing", "object", "function", "list", "text", "half-character"]
/** Types, each with a value of it. */
const TYPES: ReadonlyArray<readonly [type: string, value: string]> = [
  ["Int", "1"], ["UInt8", "1"], ["Int64", "1"], ["Float64", "1"], ["Decimal", "1"], ["String", '"a"'], ["Bool", "True"], ["Bytes", 'x"00"'], ["Array Int", "[1]"], ["Map Int", "{ k: 1 }"], ["Maybe Int", "None"], ["{ a: Int }", "{ a: 1 }"], ["< A | B Int >", "A"], ["Any", "1"],
]
/** An object of the program has the wrong type, or a wrong part: no field `a`, or one that is no `Int`. */
const INSIDE: ReadonlyArray<readonly [type: string, step: string]> = [["{ a: Int }", ".a"], ["Map Int", ".inside"]]
const isOf = (type: string, foreign: string): boolean =>
  (type === "String" && foreign === "text") || (type === "Array Int" && foreign === "list")
const wrongFor = (type: string): ReadonlyArray<string> => Array.filter(FOREIGN, (what) => !isOf(type, what))
const PLACED: ReadonlyArray<readonly [where: string, place: string]> = [["itself", "$"], ["field", "$.f"], ["item", "$[1]"]]
const CONSTRUCTORS = ["number", "string", "bytes", "array", "record", "variant"]

const foreign: ReadonlyArray<BuiltCase> = [
  ...Array.flatMap(CONSTRUCTORS, (constructor) => Array.map(["nothing", "object", "function"], (what) => host("no value, given to a constructor (§11)", { words: ["construct", constructor, what] }, [...TYPESCRIPT, ...PYTHON], "cannot-encode"))),
  ...Array.flatMap(TYPES, ([type, value]) =>
    Array.flatMap(wrongFor(type), (what) =>
      Array.map(PLACED, ([where, place]) =>
        host("a host value that the type can't write (§15)", { words: ["foreign", where, what], texts: [type, value] }, ALL, "cannot-encode", [place, ...Array.map(Array.filter(INSIDE, ([of]) => of === type), ([, step]) => `${place}${step}`)])))),
]

// ── codecs (§13.4) ───────────────────────────────────────────

/** Where the codec's type `Code` is in `Root`, the value with `"no"` there, which the codec rejects, and the place. */
const CODED: ReadonlyArray<{ readonly type: string; readonly value: string; readonly place: string }> = [
  { type: "Code", value: '"no"', place: "$" },
  { type: "{ c: Code }", value: '{ c: "no" }', place: "$.c" },
  { type: "Array Code", value: '["yes", "no"]', place: "$[1]" },
  { type: "Map Code", value: '{ k: "no" }', place: "$.k" },
  { type: "Maybe Code", value: 'Some("no")', place: "$[0]" },
  { type: "< P Code >", value: 'P("no")', place: "$[0]" },
  { type: "< P { c: Code } >", value: 'P { c: "no" }', place: "$.c" },
]

const CODECS = "codecs (§13.4, packages.md §7)"
/** `rejects`: the codec takes nothing. */
const codec = (what: string, schema: string, value: string): Line => ({ words: ["codec", what], texts: [schema, value] })
const codecs: ReadonlyArray<BuiltCase> = [
  ...Array.flatMap(CODED, ({ type, value, place }) => {
    const schema = `type Code = String\ntype Root = ${type}`
    return [
      host(CODECS, codec("reads", schema, value), ALL, "codec-rejected", [place]),
      host(CODECS, codec("writes", schema, value), ALL, "cannot-encode", [place]),
      fine(CODECS, codec("both", schema, value), ALL),
    ]
  }),
  // The rule comes before the codec, and inside a `Secret` neither is named.
  host(CODECS, codec("rejects", 'type Code = closed < C String >\n  by "three letters"\n  where C(s): s is lower*3 otherwise "not three letters"\n  ok C("yes")\n  bad C("no")\ntype Root = { c: Code }', '{ c: C("no") }'), ALL, "rule-rejected", ["$.c"]),
  host(CODECS, codec("rejects", "type Code = String\ntype Root = { c: Secret Code }", '{ c: "no" }'), ALL, "invalid-secret", ["$.c"]),
  // `Outer` has a codec too, which rejects as well.
  host(CODECS, codec("inner", "type Code = String\ntype Outer = { c: Code }\ntype Root = Outer", '{ c: "no" }'), ALL, "codec-rejected", ["$.c"]),
  // @haus-fmt/effect takes codecs of a schema's own types only.
  host(CODECS, codec("unused", "type Root = { c: Int }", "{ c: 1 }"), [...TYPESCRIPT, ...PYTHON], "unused-codec"),
  // Python's host value of such a case has a place for the record, so its codec runs.
  host(CODECS, codec("rejects", "type Code = { w: Int }\ntype Root = < Box Code >", "Box { w: 1 }"), [...TYPESCRIPT, "effect"], "codec-unreachable"),
]

export const hostCases: ReadonlyArray<BuiltCase> = [...changed, ...doubled, ...cyclic, ...foreign, ...codecs]
/** The runners that have some. */
export const hasHostCases = (runners: ReadonlyArray<string>): boolean => Option.isSome(Array.findFirst(runners, (r) => Array.contains(ALL, r)))
