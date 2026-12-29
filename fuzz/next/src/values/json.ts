/**
 * The JSON forms of a value (spec §16), written and read, with a schema and without. The random cases are the old
 * fuzzer's: its generators, unchanged, five kinds one after the other. Before them come complete lists.
 */
import { Array, Effect, Formatter, HashMap, Option, Order, pipe, Stream, String } from "effect"
import { Hex } from "effect/encoding"
import { type Rng } from "../../../src/generate.ts"
import { jsonCases, type JsonCase as OldCase, type Mode as OldKind } from "../../../src/json-cases.ts"
import { type J, Num, Obj, parseJ, PlainGen, single, writeJ } from "../../../src/json-gen.ts"
import { jsonTexts } from "../../../src/json-texts.ts"
import { Generator } from "../../../src/schema-gen.ts"
import { type HausError, said, Said } from "../core/answer.ts"
import { type Answers, compared, Comparison } from "../core/judge.ts"
import { cuts } from "../core/shrink.ts"
import type { Coverage, Mode } from "../run/fuzz.ts"
import { knownIn } from "./known.ts"
import { comparedBut, errorOf } from "./places.ts"
import { AS_THE_CATALOGUE, byName, isAsKnown, showSuite } from "./schema.ts"
import { type Check, hasMistake } from "./second-opinion.ts"
import { smallerHaus, smallerJson } from "./shrink.ts"
import { entriesOf, isByPath, type Suite } from "./suites.ts"

/** The old five, and the three of the runners' `--limits`, which say the line and column of an error too: here always with the default limits. */
export type Kind = OldKind | "text json-read" | "text json-import" | "text json-lines"

export interface JsonCase {
  readonly kind: Kind
  /** `-` for the forms without a schema, and so is the type. */
  readonly suite: string
  readonly type: string
  /** Haus text for the kinds that write, and JSON for those that read. */
  readonly text: Uint8Array
  /** It has one mistake at most, so its place is compared too. */
  readonly single?: boolean
  /** The code that the catalogue of errors gives for it. */
  readonly code?: string
  /** The case without the member that Lean named before, and the errors that runners named in place of that one. */
  readonly instead?: ReadonlyArray<Claim>
  /** The canonical form that has to come out: it is the JSON that Lean wrote for this value. */
  readonly must?: string
}

interface Claim {
  readonly runner: string
  readonly code: string
  readonly path: string
}

const encode = (text: string): Uint8Array => new TextEncoder().encode(text)
const decode = Option.liftThrowable((bytes: Uint8Array) => new TextDecoder("utf-8", { fatal: true, ignoreBOM: true }).decode(bytes))

export const isTyped = (kind: Kind): boolean => kind === "write" || kind === "read"
export const isWriting = (kind: Kind): boolean => kind === "write" || kind === "haus-json-write"
export const limitsKind = (kind: Kind): Option.Option<string> => (String.startsWith("text ")(kind) ? Option.some(String.slice(5)(kind)) : Option.none())

// ── JSON in one form ─────────────────────────────────────────

/** Its text, with the members of each object in the order of their texts. */
const ordered = (j: J): string => {
  if (j instanceof Obj) return `{${Array.join(Array.sort(Array.map(j.members, ([key, value]) => `${writeJ(key)}:${ordered(value)}`), Order.String), ",")}}`
  if (j === null || typeof j !== "object" || j instanceof Num) return writeJ(j)
  return `[${Array.join(Array.map(j, ordered), ",")}]`
}

/** JSON as one text, itself JSON: the same for the same data. The order of members doesn't count, a number is what is written. None for what is no JSON. */
export const jsonText = (text: string): Option.Option<string> => Option.map(Option.fromUndefinedOr(parseJ(text)), ordered)

// ── the cases ────────────────────────────────────────────────

export const haus = (text: string): JsonCase => ({ kind: "haus-json-write", suite: "-", type: "-", text: encode(text) })
export const typedCase = (kind: "write" | "read", suite: string, type: string, text: string, more: Partial<JsonCase> = {}): JsonCase => ({ kind, suite, type, text: encode(text), ...more })
export const untyped = (kind: Exclude<Kind, "write" | "read">, text: string, more: Partial<JsonCase> = {}): JsonCase => ({ kind, suite: "-", type: "-", text: encode(text), ...more })

const fromOld = (c: OldCase): JsonCase => ({ kind: c.mode, suite: c.suite, type: c.type, text: c.bytes ?? encode(c.text), single: c.slip === true })

/** Every short text, most of them wrong, read in each of the three ways: they show which place an error in the text has. */
export const shortTexts = (three: boolean): ReadonlyArray<JsonCase> =>
  Array.flatMap(jsonTexts(three), (text) => Array.map(["text json-import", "text json-read", "text json-lines"] as const, (kind) => untyped(kind, text)))

/** The old fuzzer asks for so many cases at once. The generators draw one after the other from one stream of random numbers, and for `read` Lean's JSON decides what comes next, so this decides which cases a seed gives. */
const ROUND = 4000
const KINDS: ReadonlyArray<OldKind> = ["write", "read", "haus-json-write", "haus-json-read", "import"]

/** A few lines of self-describing JSON, each of them right or wrong; ends of lines of each kind, the last one sometimes missing; empty lines, and a byte order mark, which only the first line may have. */
const linesOf = (rng: Rng, texts: ReadonlyArray<string>): string => {
  const ends = ["\n", "\n", "\n", "\r\n", "\n\n"]
  const lines = Array.map(texts, (t) => `${rng.chance(0.03) ? "\ufeff" : ""}${String.replaceAll(/[\r\n]+/g, " ")(t)}${rng.pick(ends)}`)
  return rng.chance(0.3) ? String.trimEnd(Array.join(lines, "")) : Array.join(lines, "")
}

/** `writing`: what Lean writes for cases of `write`. */
export const randomCases = <E, R>(suites: ReadonlyArray<Suite>, seeds: ReadonlyArray<string>, writing: (cases: ReadonlyArray<JsonCase>) => Effect.Effect<ReadonlyArray<Option.Option<string>>, E, R>) => (rng: Rng, count: number): Stream.Stream<JsonCase, E, R> => {
  const known = Array.filter(suites, (s) => !isByPath(s.name))
  const { generate, readSources, readCases } = jsonCases(rng, {
    entries: entriesOf(known),
    hausGen: new Map(Array.map(known, (s) => [s.name, new Generator(s.env)] as const)),
    plainGen: new Map(Array.map(known, (s) => [s.name, new PlainGen(s.env)] as const)),
    seeds: Array.filter(seeds, (text) => single(text) !== undefined),
  })
  const rounds = Array.makeBy(Math.ceil(count / ROUND), (i) => Math.min(ROUND, count - i * ROUND))
  const old = Effect.fn("old")(function* (kind: OldKind, n: number) {
    if (kind !== "read") return Array.map(generate(kind, n), fromOld)
    const sources = readSources(n)
    const written = yield* writing(Array.map(sources, fromOld))
    return Array.map(readCases(n, sources, Array.map(written, Option.getOrUndefined)), fromOld)
  })
  const lines = (n: number): ReadonlyArray<JsonCase> => Array.makeBy(n, () => untyped("text json-lines", linesOf(rng, Array.map(generate("haus-json-read", 1 + rng.int(4)), (c) => c.text))))
  return Stream.concat(
    Stream.fromIterable(Array.flatMap(KINDS, (kind) => Array.map(rounds, (n) => ({ kind, n })))).pipe(Stream.mapEffect(({ kind, n }) => old(kind, n))),
    Stream.fromIterable(rounds).pipe(Stream.map(lines)),
  ).pipe(Stream.flatMap((cases) => Stream.fromIterable(cases)))
}
/** The kinds that `randomCases` has `count` cases of each. */
export const RANDOM_KINDS = KINDS.length + 1

// ── comparing ────────────────────────────────────────────────

const CONFIRMED = "another of the value's mistakes than lean's, which TypeScript's check finds too"
const ANOTHER = "an error at another place than lean's in JSON with several mistakes: the place is there, but nobody says whether it is wrong"
const ASKED_AGAIN = "an error at another place than lean's `unexpected-member`: asked again without that member, to see whether lean names the same then"
const IN_THE_TEXT = "an error at another place than lean's in a text that is no JSON: nobody says whether it is wrong there"

/** Where JSON nests too deep is informative (spec §16.3), when it isn't one mistake of the text. */
const isDeep = ({ code }: HausError): boolean => code === "nesting-too-deep"
/** The value of a stream that the error is in: its line in JSON Lines. */
const itemOf = ({ line }: HausError): number => line

/** The steps of a place: `.name`, `["name"]` or `[1]`. */
const STEP = /\.([^\s.[\]":]+)|\[(\d+)\]|\["((?:[^"\\]|\\.)*)"\]/g

const isItems = (j: J): j is ReadonlyArray<J> => Array.isArray(j)

const stepsOf = (path: string) => Array.fromIterable(String.matchAll(STEP)(path))
/** A character as JSON writes it with escapes: above U+FFFF as two. */
const unicodeEscape = (code: number): string => {
  const units = code < 0x10000 ? [code] : [0xd800 + ((code - 0x10000) >> 10), 0xdc00 + ((code - 0x10000) & 0x3ff)]
  return Array.join(Array.map(units, (unit) => `\\u${String.padStart(4, "0")(unit.toString(16))}`), "")
}
/** The JSON string for a name in quotes: a place is written with haus's escapes, and `\u{0}` isn't one of JSON's. */
const inJson = (quoted: string): string =>
  `"${Array.join(Array.map(Array.fromIterable(String.matchAll(/\\u\{([0-9A-Fa-f]+)\}|\\.|[^\\]+/gs)(quoted)), ([part, code]) => (code === undefined ? part : unicodeEscape(parseInt(code, 16)))), "")}"`
/** The name that a step means; none for an index. */
const nameOf = ([, name, , quoted]: RegExpMatchArray): Option.Option<J> => Option.fromUndefinedOr(name ?? (quoted === undefined ? undefined : parseJ(inJson(quoted))))

/** JSON without the member at a place; none if there is no such member. */
const without = (j: J, steps: ReadonlyArray<RegExpMatchArray>): Option.Option<J> => {
  const [step, ...rest] = steps
  if (step === undefined) return Option.none()
  const isHere = (key: J, i: number): boolean => Option.match(nameOf(step), { onNone: () => step[2] === `${i}`, onSome: (name) => key === name })
  if (j instanceof Obj) {
    if (rest.length === 0) return Array.some(j.members, ([key], i) => isHere(key, i)) ? Option.some(new Obj(Array.filter(j.members, ([key], i) => !isHere(key, i)))) : Option.none()
    return Option.map(Option.all(Array.map(j.members, ([key, value], i) => (isHere(key, i) ? Option.map(without(value, rest), (v) => [key, v] as const) : Option.some([key, value] as const)))), (members) => new Obj(members))
  }
  return isItems(j) && rest.length > 0 ? Option.all(Array.map(j, (value, i) => (step[2] === `${i}` ? without(value, rest) : Option.some(value)))) : Option.none()
}

/** Whether JSON has something at the place. A name may be there twice, and a long one is cut in a place. */
export const isThere = (j: J, path: string): boolean => {
  if (String.includes("…")(path)) return true
  const steps = stepsOf(path)
  const found = Array.reduce(steps, [j] as ReadonlyArray<J>, (from, step) =>
    Array.flatMap(from, (at): ReadonlyArray<J> => {
      if (at instanceof Obj) return Array.flatMap(at.members, ([key, value]) => (Option.contains(nameOf(step), key) ? [value] : []))
      return isItems(at) && step[2] !== undefined ? Array.fromOption(Array.get(at, Number(step[2]))) : []
    }))
  return !Array.isReadonlyArrayEmpty(found)
}

/** The JSON without the member that Lean says must not be there. */
const withoutMember = (c: JsonCase, right: HausError): Option.Option<string> =>
  c.kind !== "read" || right.code !== "unexpected-member"
    ? Option.none()
    : pipe(decode(c.text), Option.flatMap((text) => Option.fromUndefinedOr(parseJ(text))), Option.flatMap((j) => without(j, stepsOf(right.path ?? "$"))), Option.map((j) => writeJ(j)))

/** The case again without the member that Lean named, for the runners that named another error. It is smaller, so this ends. */
const askedAgain = ([c, { judge, others }]: readonly [JsonCase, Answers]): ReadonlyArray<JsonCase> => {
  const claims = Array.flatMap(others, ({ runner, answer, against }): ReadonlyArray<Claim> =>
    against !== undefined && against._tag === "Beyond" && against.why === ASKED_AGAIN
      ? Array.map(Option.toArray(Option.flatMap(said(answer), errorOf)), ({ code, path = "$" }) => ({ runner, code, path }))
      : [])
  if (claims.length === 0) return []
  return Array.map(Option.toArray(Option.flatMap(Option.flatMap(said(judge), errorOf), (right) => withoutMember(c, right))), (text) => ({ kind: c.kind, suite: c.suite, type: c.type, text: encode(text), instead: claims }))
}

/** Without the member that Lean named, a runner must name the error again that it named in its place: then Lean, asked too, says whether it is one. */
const isKept = (claims: ReadonlyArray<Claim>, runner: string, got: Said): boolean =>
  Option.match(Array.findFirst(claims, (claim) => claim.runner === runner), {
    onNone: () => true,
    onSome: ({ code, path }) => Option.exists(errorOf(got), (e) => e.code === code && (e.path ?? "$") === path),
  })

/** What a place is in: JSON, and for JSON Lines the list of what its lines hold, as a place there starts with the line's index. */
const jsonOf = (kind: JsonCase["kind"], text: string): Option.Option<J> => {
  if (kind !== "text json-lines") return Option.fromUndefinedOr(parseJ(text))
  const lines = String.split("\n")(text)
  return Option.all(Array.map(Array.filter(lines, (line) => String.trim(line) !== ""), (line) => Option.fromUndefinedOr(parseJ(line))))
}

/** An error at another place than Lean's, where the case may have several mistakes. */
const elsewhere = (check: Check, c: JsonCase, right: HausError, error: HausError): Comparison => {
  const wrong = Comparison.Wrong({ kind: "another place" })
  // The places of a value that is written are the haus value's.
  if (c.kind === "write") {
    if (hasMistake(check(c.suite, c.type, c.text), error.code, error.path ?? "$")) return Comparison.Beyond({ why: CONFIRMED })
    // The check knows the schema, not what has no JSON form (§16.3): inside a Secret that is `invalid-secret`.
    return error.code === "no-json-form" || (error.code === "invalid-secret" && right.code === "invalid-secret") ? Comparison.Beyond({ why: ANOTHER }) : wrong
  }
  const j = Option.flatMap(decode(c.text), (text) => jsonOf(c.kind, String.replace(/^\ufeff/, "")(text)))
  return Option.match(j, {
    onNone: () => Comparison.Beyond({ why: IN_THE_TEXT }),
    onSome: (value) => (isThere(value, error.path ?? "$") ? Comparison.Beyond({ why: Option.isSome(withoutMember(c, right)) ? ASKED_AGAIN : ANOTHER }) : wrong),
  })
}

const compareJson = (check: Check, c: JsonCase, judge: Said, got: Said): Comparison =>
  comparedBut((right, error) => {
    if (isDeep(right) && isDeep(error)) return Comparison.Right()
    // The first error comes from the first line that has one.
    if (c.single === true || (c.kind === "text json-lines" && itemOf(right) !== itemOf(error))) return compared(judge, got)
    return elsewhere(check, c, right, error)
  })(judge, got)

export const jsonMode = (suites: ReadonlyArray<Suite>, listed: ReadonlyArray<JsonCase>, leftOut: Option.Option<string>, check: Check, apart: (suite: string) => string, coverage: Option.Option<Coverage<JsonCase>>): Mode<JsonCase> => {
  const named = byName(suites)
  const schemaText = (suite: string): string => Option.match(HashMap.get(named, suite), { onNone: () => "", onSome: (s) => s.text })
  const show = (text: Uint8Array): string => Option.match(decode(text), { onNone: () => `x"${Hex.encode(text)}"`, onSome: (t) => Formatter.formatJson(t) })
  return {
    name: "JSON",
    listed,
    ...Option.match(leftOut, { onNone: () => ({}), onSome: (what) => ({ leftOut: what }) }),
    // They come from `randomCases`.
    random: () => [],
    show: (c) => `${c.kind} ${c.instead === undefined ? "" : "(again without a member) "}${isTyped(c.kind) ? `${showSuite(named, c.suite)} ${c.type} ` : ""}${show(c.text)}`,
    kind: (c) => c.kind,
    again: Array.of,
    // A smaller case may have a second mistake, so its place says nothing.
    smaller: (c) => {
      const smaller = Option.match(decode(c.text), {
        onNone: () => Array.map(cuts(Array.fromIterable(c.text)), (some) => Uint8Array.from(some)),
        onSome: (text) => Array.map(isWriting(c.kind) ? smallerHaus(text) : smallerJson(text), encode),
      })
      return Array.map(Array.filter(smaller, (text) => isTyped(c.kind) || Option.isSome(limitsKind(c.kind)) || text.length > 0), (text) => ({ kind: c.kind, suite: c.suite, type: c.type, text }))
    },
    laws: (c, judge) => [
      ...(isAsKnown(c.code, judge) ? [] : [AS_THE_CATALOGUE]),
      ...(c.must === undefined || Said.$match(judge, { Accepted: ({ result }) => result["canonical form"] === c.must, Rejected: () => false }) ? [] : ["what is written reads back as the same value"]),
    ],
    follow: () => [],
    askAgain: (asked) => Array.match(Array.flatMap(asked, askedAgain), { onEmpty: () => [], onNonEmpty: (again) => [again] }),
    apart: (c) => `${c.kind} ${isTyped(c.kind) ? apart(c.suite) : ""}`,
    compare: (c, judge, runner, got) => (isKept(c.instead ?? [], runner, got) ? compareJson(check, c, judge, got) : Comparison.Wrong({ kind: "another error" })),
    known: knownIn("json", (c) => ({ schema: schemaText(c.suite), type: c.type })),
    ...Option.match(coverage, { onNone: () => ({}), onSome: (table) => ({ coverage: table }) }),
  }
}
