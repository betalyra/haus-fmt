/**
 * Values built in code (spec §11, "Values built in code"; §7.2, §7.3): built with a binding's constructors, then written.
 * The random cases are the old fuzzer's: its generator, unchanged (../../../src/build-gen.ts). Before them come complete
 * lists, and what no text can have: values that contain themselves or were changed, foreign objects, codecs.
 *
 * Lean judges what it can read: the value as haus text, or as self-describing JSON when a tag is none. Of the rest it has
 * no word, and what is right is then what spec §11 says, worked out here or by `facts`; this is counted apart.
 */
import { Array, Data, Formatter, Iterable, Option, Order, pipe, String } from "effect"
import { Hex } from "effect/encoding"
import { allowed, buildCase, facts, line, maxDepth, normalized, places, render, smallerTrees, type Tree } from "../../../src/build-gen.ts"
import { Rng } from "../../../src/generate.ts"
import { DEFAULTS, type Limits } from "../../../src/limits-gen.ts"
import { type HausError, Said } from "../core/answer.ts"
import { compared, Comparison } from "../core/judge.ts"
import type { Coverage, Mode } from "../run/fuzz.ts"
import { errorOf } from "../values/places.ts"
import { KNOWN_BUILT } from "./known.ts"

export type BuiltCase = Data.TaggedEnum<{
  /** Built with the default limits. */
  Plain: { readonly kind: string; readonly tree: Tree }
  /** Built with other limits: the parts with `parts`, the outermost container with `outer`, equal parts one object. Then encoded as an `Any` with the default limits. */
  Limited: { readonly kind: string; readonly tree: Tree; readonly parts: Limits; readonly outer: Limits }
  /** Something done to values of the program's language, which only some bindings' programs know (./typescript.ts, ./host.py). */
  Host: {
    readonly kind: string
    readonly line: string
    /** The line as a person reads it. */
    readonly shown: string
    readonly runners: ReadonlyArray<string>
    /** What spec §11, §13.4 or §15 says of it, and where the place may be another: `places`. */
    readonly want: Said
    readonly places: ReadonlyArray<string>
  }
}>
export const BuiltCase = Data.taggedEnum<BuiltCase>()

const RANDOM = "random values"

// ── as lines ─────────────────────────────────────────────────

const limitsText = ({ depth, number, exponent, text }: Limits): string => `${depth},${number},${exponent},${text}`

/** What the bindings' programs get: the old fuzzer's instructions (../../../src/build.ts), and for the others a word before them. */
export const builtLine: (c: BuiltCase) => string = BuiltCase.$match({
  Plain: ({ tree }) => line(tree),
  Limited: ({ tree, parts, outer }) => `limited ${limitsText(parts)} ${limitsText(outer)} ${line(tree)}`,
  Host: (c) => c.line,
})

const hex = (text: string): string => Hex.encode(new TextEncoder().encode(text))

/** A literal in one token, so that a text with it in the literal's place holds nothing else there. */
const isToken = (text: string): boolean => /^-?[0-9][0-9A-Za-z_.+-]*$/.test(text)
const isTag = (text: string): boolean => /^[A-Z][A-Za-z0-9_]*$/.test(text)
const numbersIn = (t: Tree): ReadonlyArray<string> => Array.flatMap(places(t), ({ node }) => (node.k === "n" ? [node.text] : []))
const tagsIn = (t: Tree): ReadonlyArray<string> => Array.flatMap(places(t), ({ node }) => (node.k === "v" ? [node.tag] : []))

/** The number as Lean gets it. A reader measures a literal as it is written, and a constructor its normalized form (§11): one that is long only as written is normalized before, by the TypeScript binding. */
const LONG = 800
const shortened = (t: Tree): Tree => {
  switch (t.k) {
    case "n":
      return t.text.length > LONG ? { k: "n", text: normalized(t.text) ?? t.text } : t
    case "a":
      return { k: "a", items: Array.map(t.items, shortened) }
    case "r":
      return { k: "r", fields: Array.map(t.fields, ([key, value]) => [key, shortened(value)] as const) }
    case "v":
      return { k: "v", tag: t.tag, args: Array.map(t.args, shortened) }
    default:
      return t
  }
}

/** Haus text of a value whose strings, keys and tags are texts; `render` leaves out what is over the default limits. */
const textOf = (t: Tree): string => {
  switch (t.k) {
    case "n":
      return t.text
    case "a":
      return `[${Array.join(Array.map(t.items, textOf), ",")}]`
    case "r":
      return `{${Array.join(Array.map(t.fields, ([key, value]) => `${Option.getOrElse(Option.fromUndefinedOr(render({ k: "s", s: key })), () => "")}:${textOf(value)}`), ",")}}`
    case "v":
      return t.args.length === 0 ? t.tag : t.args.length === 1 && t.args[0]?.k === "r" ? `${t.tag}${textOf(t.args[0])}` : `${t.tag}(${Array.join(Array.map(t.args, textOf), ",")})`
    default:
      return Option.getOrElse(Option.fromUndefinedOr(render(t)), () => "")
  }
}

/** A JSON string with every unit but ASCII's as an escape. */
const quoted = (text: string): string => pipe(
    String.split(Formatter.formatJson(text), ""),
    Array.map((unit) => (/[ -~]/.test(unit) ? unit : Option.match(String.charCodeAt(unit, 0), { onNone: () => "", onSome: (code) => `\\u${String.padStart(4, "0")(code.toString(16))}` }))),
    Array.join(""),
  )

/** Self-describing JSON (§16.2), which can hold a tag that is none. A number that isn't one is left to the text. */
const jsonOf = (t: Tree): string => {
  switch (t.k) {
    case "n":
      return `{"_num":${Formatter.formatJson(normalized(t.text) ?? "0")}}`
    case "s":
      return quoted(t.s)
    case "b":
      return `{"_bytes":"${t.hex}"}`
    case "a":
      return `[${Array.join(Array.map(t.items, jsonOf), ",")}]`
    case "r":
      return `{"_rec":{${Array.join(Array.map(t.fields, ([key, value]) => `${quoted(key)}:${jsonOf(value)}`), ",")}}}`
    case "v":
      return `{"_tag":${quoted(t.tag)}${t.args.length === 0 ? "" : `,"_args":[${Array.join(Array.map(t.args, jsonOf), ",")}]`}}`
  }
}

const isLeans = (literals: ReadonlyArray<string>): boolean => Array.every(literals, (text) => normalized(text) !== undefined || isToken(text))

/**
 * What Lean is asked (./lean-built.ts): `KIND LIMITS ENCODES HEX`, a line of `haus-ref --limits-batch` nearly; none where
 * it has no word: a string of the host that is no text, or a number's text that isn't one token (`" 1"`, `NaN`).
 */
export const leanQuestion: (c: BuiltCase) => Option.Option<string> = BuiltCase.$match({
  Plain: ({ tree }) => {
    if (facts(tree).loneSurrogate) return Option.none()
    if (!Array.every(tagsIn(tree), isTag)) return Option.some(`json-read ${limitsText(DEFAULTS)} - ${hex(`{"_haus":1,"_value":${jsonOf(tree)}}`)}`)
    return isLeans(numbersIn(tree)) ? Option.some(`write ${limitsText(DEFAULTS)} - ${hex(textOf(shortened(tree)))}`) : Option.none()
  },
  // `write` reads with the default limits before it builds, so a value over them is read with its own.
  Limited: ({ tree, parts, outer }) => {
    const isSmall = parts.depth <= DEFAULTS.depth && parts.number <= DEFAULTS.number && parts.exponent <= DEFAULTS.exponent
    const both: Limits = { ...parts, depth: Math.min(parts.depth + 1, outer.depth) }
    return Option.some(`${isSmall ? "write" : "parse"} ${limitsText(isSmall ? parts : both)} encodes ${hex(textOf(tree))}`)
  },
  Host: () => Option.none(),
})

// ── what is right ────────────────────────────────────────────

const error = (code: string, path?: string): Said => Said.Rejected({ error: Option.some({ code, line: 0, column: 0, ...(path === undefined ? {} : { path }) }) })
export const rejected = error

/** The codes that the value may be refused with (§11, §17); none if it must be built. Only Lean knows it for other limits. */
const codesOf: (c: BuiltCase) => ReadonlyArray<string> = BuiltCase.$match({
  Plain: ({ tree }) => Array.fromIterable(allowed(facts(tree))),
  Limited: () => [],
  Host: () => [],
})

/** What the spec says of a case that Lean has no word on. Every such value has a mistake. */
export const wanted: (c: BuiltCase) => Option.Option<Said> = BuiltCase.$match({
  Plain: (c) => Option.map(Array.head(codesOf(BuiltCase.Plain(c))), (code) => error(code)),
  Limited: () => Option.none(),
  Host: ({ want }) => Option.some(want),
})

export const SURROGATE = "a value with an unpaired surrogate, which Lean can't hold: spec §11 says that it is refused, and with which codes"
const NO_TOKEN = "a number's text that is no token (`\" 1\"`, `NaN`), which Lean can't be asked: spec §11 says invalid-number"
const SEVERAL = "another code than lean's for a value with several mistakes: spec §11 allows each of them"
const NORMALIZED = "a number whose literal is long as it is written: the TypeScript binding normalized it before Lean read it"
/** The kind of the values changed in a way that a binding need not notice (§11): it must only end. */
export const MAY_PASS = "changed after it was built, which may go unnoticed (§11)"
const UNNOTICED = "a changed value that is written: spec §11 asks only that it ends without a crash"
const LARGE = "a compact text over the default limits, which Lean's writer can't read: it must be the canonical form but for blanks"

/** Why the spec's word is taken and not Lean's; none where Lean was asked. */
const without = (c: BuiltCase): Option.Option<string> =>
  Option.isSome(leanQuestion(c))
    ? Option.none()
    : Option.some(BuiltCase.$match(c, { Plain: ({ tree }) => (facts(tree).loneSurrogate ? SURROGATE : NO_TOKEN), Limited: () => "", Host: ({ kind }) => `${kind}: no model of it in Lean, the spec says what is right` }))

const isLongAsWritten = BuiltCase.$match({ Plain: ({ tree }) => Array.some(numbersIn(tree), (text) => text.length > LONG && (normalized(text) ?? text) !== text), Limited: () => false, Host: () => false })

const beyondLean = (c: BuiltCase): Comparison =>
  Option.match(Option.orElse(without(c), () => (isLongAsWritten(c) ? Option.some(NORMALIZED) : Option.none())), { onNone: () => Comparison.Right(), onSome: (why) => Comparison.Beyond({ why }) })

const isAnotherMistake = (c: BuiltCase, judge: HausError, got: HausError): boolean =>
  BuiltCase.$match(c, {
    Plain: () => got.code !== judge.code && Array.contains(codesOf(c), got.code),
    Limited: () => false,
    Host: ({ places: all }) => got.code === judge.code && Array.contains(all, got.path ?? "$"),
  })

/** Lean gives no compact text of a value over the default limits. */
const withoutBlanks = (c: BuiltCase, judge: Said, got: Said): Option.Option<Comparison> => {
  if (!BuiltCase.$is("Limited")(c) || judge._tag === "Rejected" || got._tag === "Rejected" || judge.result["compact text"] !== undefined) return Option.none()
  const { "compact text": compact = "", ...rest } = got.result
  const comparison = compared(judge, Said.Accepted({ result: rest }))
  if (!Comparison.$is("Right")(comparison)) return Option.some(comparison)
  return Option.some(String.replaceAll(/\s+/g, "")(compact) === judge.result["canonical form"] ? Comparison.Beyond({ why: LARGE }) : Comparison.Wrong({ kind: "another compact text" }))
}

const compare = (c: BuiltCase, judge: Said, got: Said): Comparison =>
  Option.getOrElse(withoutBlanks(c, judge, got), () => {
    const comparison = compared(judge, got)
    if (Comparison.$is("Right")(comparison)) return beyondLean(c)
    if (c.kind === MAY_PASS && got._tag === "Accepted") return Comparison.Beyond({ why: UNNOTICED })
    return Option.match(Option.all([errorOf(judge), errorOf(got)]), {
      onNone: () => comparison,
      onSome: ([right, error]) => (isAnotherMistake(c, right, error) ? Option.match(without(c), { onNone: () => Comparison.Beyond({ why: SEVERAL }), onSome: (why) => Comparison.Beyond({ why }) }) : comparison),
    })
  })

/** Whether Lean's answer is what the tree's mistakes and limits say. */
const isAsKnown = (c: BuiltCase, judge: Said): boolean => {
  if (!BuiltCase.$is("Plain")(c)) return true
  const codes = codesOf(c)
  return Said.$match(judge, { Accepted: () => Array.isReadonlyArrayEmpty(codes), Rejected: ({ error }) => Option.exists(error, (e) => Array.contains(codes, e.code)) })
}

// ── the mode ─────────────────────────────────────────────────

const LONGEST = 600
const cut = (text: string): string => (text.length > LONGEST ? `${String.takeLeft(text, LONGEST)}… (${text.length} characters)` : text)
/** A tree as a person reads it: as haus text, but for strings that are none. */
const showTree = (tree: Tree): string => cut(Option.getOrElse(Option.fromUndefinedOr(facts(tree).loneSurrogate ? undefined : textOf(tree)), () => Formatter.formatJson(tree)))
const show = (c: BuiltCase): string =>
  BuiltCase.$match(c, {
    Plain: ({ kind, tree }) => `${kind}: ${showTree(tree)}   (${cut(line(tree))})`,
    Limited: ({ kind, tree, parts, outer }) => `${kind}: ${showTree(tree)}, its parts with the limits ${limitsText(parts)}, itself with ${limitsText(outer)}`,
    Host: ({ kind, shown }) => `${kind}: ${shown}`,
  })

const shorter = (tree: Tree): ReadonlyArray<Tree> => {
  const size = line(tree).length
  return pipe(smallerTrees(tree), Array.map((t) => ({ t, size: line(t).length })), Array.filter((s) => s.size < size), Array.sort(Order.mapInput(Order.Number, (s: { readonly size: number }) => s.size)), Array.map(({ t }) => t))
}
/** A chain of a thousand levels has a thousand smaller ones, a level each: half of it first. */
const halves = (tree: Tree): ReadonlyArray<Tree> => {
  const depth = maxDepth(tree)
  return depth < 40 ? [] : Array.take(Array.filter(Array.map(places(tree), ({ node }) => node), (node) => maxDepth(node) <= depth >> 1), 1)
}

/** Whether a case is of the lists, which alone fill the coverage table. */
export const isListed = (c: BuiltCase): boolean => c.kind !== RANDOM

export const builtMode = (listed: ReadonlyArray<BuiltCase>, coverage: Option.Option<Coverage<BuiltCase>>): Mode<BuiltCase> => ({
  name: "built value",
  listed,
  random: (seed) => {
    const rng = new Rng(seed)
    return Iterable.makeBy(() => BuiltCase.Plain({ kind: RANDOM, tree: buildCase(rng) }))
  },
  show,
  kind: (c) => c.kind,
  again: Array.of,
  smaller: BuiltCase.$match({
    Plain: ({ kind, tree }) => Array.map([...halves(tree), ...shorter(tree)], (t) => BuiltCase.Plain({ kind, tree: t })),
    Limited: (c) => Array.map(shorter(c.tree), (tree) => BuiltCase.Limited({ kind: c.kind, tree, parts: c.parts, outer: c.outer })),
    Host: () => [],
  }),
  laws: (c, judge) => (isAsKnown(c, judge) ? [] : ["what spec §11 says of the value's mistakes and limits"]),
  follow: () => [],
  // Which runners have a program for it.
  apart: (c) => `${c._tag} ${BuiltCase.$is("Host")(c) ? Array.join(c.runners, ",") : ""}`,
  compare: (c, judge, _, got) => compare(c, judge, got),
  known: KNOWN_BUILT,
  ...Option.match(coverage, { onNone: () => ({}), onSome: (table) => ({ coverage: table }) }),
})
