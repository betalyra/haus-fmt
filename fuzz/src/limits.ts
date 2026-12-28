/**
 * The limits of spec §7, each case with limits of its own. The other modes
 * run with the default limits only, so a limit that is checked too late, not
 * at all, or counted wrong goes unseen there.
 *
 *   node fuzz/src/limits.ts [--runners lean,go,…] [--count N] [--seed S] [--big] [--out DIR] [--program NAME=PATH]
 *
 * First a complete list: every limit at 0, 1, 2, 3, around its default and
 * at the largest value, with inputs exactly at the limit and one beyond.
 * Then the short JSON texts of json-texts.ts with the default limits, for the
 * line and column of errors, which the other modes that read JSON leave out.
 * Then N random values, each with a limit at its size or one below. `--big`
 * runs only texts around 16 Mi characters, one at a time, under a limit of
 * time and memory. `--program` puts another build of a runner in its place,
 * such as one of older sources.
 *
 * A runner reads lines `DEPTH NUMBERLENGTH EXPONENT TEXTLENGTH KIND HEX`:
 *
 * | Kind | Does |
 * |---|---|
 * | `parse` | reads one haus value |
 * | `stream` | reads a stream, in pieces |
 * | `json-read` | reads self-describing JSON (§16.2) |
 * | `json-import` | imports JSON (§16.1) |
 * | `json-lines` | reads self-describing JSON Lines |
 * | `write` | reads one value with the default limits, and encodes it as an `Any` with the case's |
 *
 * and prints `ok` with the canonical forms, a comma between two; `err PLACE
 * CODE REASON`, PLACE being LINE:COLUMN for `parse` and `stream`, else a
 * path, and after it `:LINE:COLUMN` where the error has one; or `skip` when
 * its binding can't be given the limits, or takes text where the bytes are none.
 *
 * What is right is worked out here, from how each case was made; Lean, which
 * takes any limits, must agree. A supported depth (§7.3) is each binding's own.
 */
import { mkdirSync, writeFileSync } from "node:fs"
import { join } from "node:path"
import { parseArgs } from "node:util"
import { eachOutcome } from "./batch.ts"
import { claimFolder } from "./folder.ts"
import { input, Rng } from "./generate.ts"
import { jsonTexts } from "./json-texts.ts"
import { shortTexts } from "./short-texts.ts"
import { runWatched, stopWatching, watchMemory } from "./measure.ts"
import { BLOOD, GO, JVM, OCAML, SWIFT, ZIG } from "./runners.ts"
import { attempted, runProgram, timeoutFor } from "./spawn.ts"

export const KINDS = ["parse", "stream", "json-read", "json-import", "json-lines", "write"] as const
export type Kind = (typeof KINDS)[number]

export interface Limits {
  readonly depth: number
  readonly number: number
  readonly exponent: number
  readonly text: number
}
export const DEFAULTS: Limits = { depth: 256, number: 1000, exponent: 6144, text: 16 * 1024 * 1024 }
/** The largest limit that every binding can be given: some hold them in 32 bits. */
const LARGEST = 2 ** 31 - 1

/** What must come out: `ok`, or an error's code and, where the case knows it, its place in the text. */
export type Want = "ok" | { readonly code: string; readonly at?: string }

export interface Case {
  readonly kind: Kind
  readonly limits: Limits
  readonly bytes: Uint8Array
  /** Undefined where only Lean says it. */
  readonly want?: Want | undefined
}

export type Outcome =
  | { readonly kind: "ok"; readonly text: string }
  | { readonly kind: "err"; readonly code: string; readonly path?: string | undefined; readonly at?: string | undefined; readonly reason: string }
  | { readonly kind: "skip" }
  | { readonly kind: "crash"; readonly reason: string }

export interface Runner {
  readonly name: string
  readonly command: readonly string[]
  /** The deepest nesting it supports, as it documents it (§7.3). */
  readonly deepest: number
}

const root = new URL("../..", import.meta.url).pathname
export const RUNNERS: readonly Runner[] = [
  { name: "lean", command: [join(root, "spec/lean/.lake/build/bin/haus-ref"), "--limits-batch"], deepest: Infinity },
  { name: "rust", command: [join(root, "rust/target/release/examples/fuzz_runner"), "--limits"], deepest: 256 },
  { name: "typescript", command: [process.execPath, join(root, "fuzz/src/ts-runner.ts"), "--limits"], deepest: 512 },
  { name: "python", command: [join(root, "python/.venv/bin/python"), join(root, "python/fuzz/runner.py"), "--limits"], deepest: 512 },
  { name: "go", command: [GO, "--limits"], deepest: 10_000 },
  { name: "zig", command: [ZIG, "--limits"], deepest: 256 },
  { name: "swift", command: [SWIFT, "--limits"], deepest: 256 },
  { name: "jvm", command: [JVM, "--limits"], deepest: 256 },
  { name: "ocaml", command: [OCAML, "--limits"], deepest: 100_000 },
  { name: "roc", command: [join(root, "fuzz/.build/roc-runner"), "--limits"], deepest: 1024 },
  { name: "blood", command: [BLOOD, "--limits"], deepest: 256 },
]

// ── values ───────────────────────────────────────────────────

/** A value as it is written: `T({ a: 1 })` and `T { a: 1 }` are two of these. */
export type Tree =
  | { readonly k: "number"; readonly literal: string }
  | { readonly k: "string"; readonly text: string }
  | { readonly k: "array"; readonly items: readonly Tree[] }
  | { readonly k: "record"; readonly fields: readonly (readonly [string, Tree])[] }
  | { readonly k: "tag"; readonly tag: string; readonly args: readonly Tree[]; readonly braces?: boolean }

const num = (literal: string): Tree => ({ k: "number", literal })
const str = (text: string): Tree => ({ k: "string", text })
const arr = (...items: Tree[]): Tree => ({ k: "array", items })
const rec = (fields: Record<string, Tree>): Tree => ({ k: "record", fields: Object.entries(fields) })
const tag = (tag: string, ...args: Tree[]): Tree => ({ k: "tag", tag, args })
const braces = (tag: string, fields: Record<string, Tree>): Tree => ({ k: "tag", tag, args: [rec(fields)], braces: true })

/** The parts of a value, the payload's record of `T { … }` and `T({ … })` counted as its tag's level (§7.3). */
const parts = (t: Tree): readonly Tree[] => {
  switch (t.k) {
    case "number":
    case "string": return []
    case "array": return t.items
    case "record": return t.fields.map(([, v]) => v)
    case "tag": return t.args.length === 1 && t.args[0]!.k === "record" ? parts(t.args[0]!) : t.args
  }
}

/** Each value of a tree with its depth in it, the outermost first. Without recursion: a tree may be 100,000 deep. */
function* walk(t: Tree): Generator<readonly [Tree, number]> {
  const open: [Tree, number][] = [[t, 0]]
  for (let next = open.pop(); next !== undefined; next = open.pop()) {
    yield next
    for (const p of parts(next[0])) open.push([p, next[1] + 1])
  }
}

/** The depth of a value (§7.3): an empty container is a level too. */
export const depthOf = (t: Tree): number => Math.max(...walk(t).map(([x, d]) => (x.k === "array" || x.k === "record" || (x.k === "tag" && x.args.length > 0) ? d + 1 : d)))

const literals = (t: Tree): string[] => [...walk(t)].flatMap(([x]) => (x.k === "number" ? [x.literal] : []))

/** The normalized literal (§2), whatever its length. */
export const normalized = (literal: string): string => {
  const sign = literal.startsWith("-") ? "-" : ""
  const body = literal.slice(sign.length).replaceAll("_", "")
  if (/^0[xb]/.test(body)) return sign + BigInt(body)
  const [digits, exponent] = body.split(/[eE]/)
  if (exponent === undefined) return sign + digits
  const size = exponent.replace(/^[+-]/, "").replace(/^0+(?=\d)/, "")
  return `${sign}${digits}e${exponent.startsWith("-") && size !== "0" ? "-" : ""}${size}`
}

/** How a container is written: what stands before, between and after its parts, and the names before them. */
type Written = readonly [before: string, parts: readonly Tree[], between: string, after: string, names?: readonly string[]]
/** A tree as text, `form` for each value of it. Without recursion, as `walk`. */
const written = (t: Tree, form: (t: Tree) => Written | string): string => {
  let out = ""
  const open: (Tree | string)[] = [t]
  for (let next = open.pop(); next !== undefined; next = open.pop()) {
    if (typeof next === "string") {
      out += next
      continue
    }
    const f = form(next)
    if (typeof f === "string") {
      out += f
      continue
    }
    const [before, items, between, after, names] = f
    out += before
    open.push(after, ...items.flatMap((x, i) => [...(i === 0 ? [] : [between]), names?.[i] ?? "", x]).reverse())
  }
  return out
}

/** The haus text, as the tree says. */
export const hausText = (t: Tree): string =>
  written(t, (x) => {
    switch (x.k) {
      case "number": return x.literal
      case "string": return JSON.stringify(x.text)
      case "array": return ["[", x.items, ", ", "]"]
      case "record": return x.fields.length === 0 ? "{}" : ["{ ", x.fields.map(([, v]) => v), ", ", " }", x.fields.map(([k]) => `${k}: `)]
      case "tag": return x.args.length === 0 ? x.tag : x.braces ? [`${x.tag} `, x.args, "", ""] : [`${x.tag}(`, x.args, ", ", ")"]
    }
  })

/** The canonical form (§12) of a tree whose keys are in order, and whose strings hold only letters and emoji. */
export const canonicalText = (t: Tree): string =>
  written(t, (x) => {
    switch (x.k) {
      case "number": return normalized(x.literal)
      case "string": return `"${x.text}"`
      case "array": return ["[", x.items, ",", "]"]
      case "record": return ["{", x.fields.map(([, v]) => v), ",", "}", x.fields.map(([k]) => `${k}:`)]
      case "tag": return x.args.length === 0 ? x.tag : x.args.length === 1 && x.args[0]!.k === "record" ? [x.tag, x.args, "", ""] : [`${x.tag}(`, x.args, ",", ")"]
    }
  })

/** Self-describing JSON (§16.2), without its envelope. */
const described = (t: Tree): string =>
  written(t, (x) => {
    switch (x.k) {
      case "number": return `{"_num":"${normalized(x.literal)}"}`
      case "string": return JSON.stringify(x.text)
      case "array": return ["[", x.items, ",", "]"]
      case "record": return ['{"_rec":{', x.fields.map(([, v]) => v), ",", "}}", x.fields.map(([k]) => `"${k}":`)]
      case "tag": return x.args.length === 0 ? `{"_tag":"${x.tag}"}` : [`{"_tag":"${x.tag}","_args":[`, x.args, ",", "]}"]
    }
  })
const envelope = (value: string): string => `{"_haus":1,"_value":${value}}`
const hausJson = (t: Tree): string => envelope(described(t))

/** The JSON whose import (§16.1) is the value: only for trees without tags. */
const plainJson = (t: Tree): string =>
  written(t, (x) => {
    switch (x.k) {
      case "number": return x.literal
      case "string": return JSON.stringify(x.text)
      case "array": return ["[", x.items, ", ", "]"]
      case "record": return ["{", x.fields.map(([, v]) => v), ", ", "}", x.fields.map(([k]) => `"${k}": `)]
      case "tag": throw new Error("no tag in imported JSON")
    }
  })

// ── what is right ────────────────────────────────────────────

const BOM = "\uFEFF"
const characters = (s: string): number => s.length - (s.match(/[\uD800-\uDBFF][\uDC00-\uDFFF]/g)?.length ?? 0)
/** The characters a text limit counts (§7.2): a byte order mark at the start isn't one. */
export const counted = (s: string): number => characters(s.startsWith(BOM) ? s.slice(1) : s)

/** The line and column (§8) of the character at `index`. */
export const place = (s: string, index: number): string => {
  const before = s.slice(0, index).split("\n")
  return `${before.length}:${characters(before.at(-1)!) + 1}`
}
const start = (s: string): number => (s.startsWith(BOM) ? 1 : 0)

/** The most hex digits of a literal for a number limit (§7): the largest h with 16^h ≤ 10^(n-1). */
export const hexDigits = (n: number): number => {
  if (n === 0) return 0
  const most = 10n ** BigInt(n - 1)
  let h = Math.max(0, Math.floor((n - 1) / 1.2041199826559248) - 2)
  while (16n ** BigInt(h + 1) <= most) h++
  return h
}

/** The code of a literal over the number limits, read as it is written. */
const overNumber = (literal: string, l: Limits): string | undefined => {
  if (literal.length > l.number) return "number-too-long"
  const hex = /^-?0x(.*)$/.exec(literal)
  if (hex) return hex[1]!.replaceAll("_", "").length > (l.number > 2000 ? Infinity : hexDigits(l.number)) ? "number-too-long" : undefined
  const exponent = /^-?0b/.test(literal) ? undefined : /[eE][+-]?(.*)$/.exec(literal)?.[1]
  return exponent !== undefined && BigInt(exponent.replaceAll("_", "")) > BigInt(l.exponent) ? "exponent-too-large" : undefined
}

/** The first number of `text`, the literals of `t` in order, that is over a limit, with its place. */
const firstOver = (t: Tree, text: string, l: Limits): Want => {
  const inOrder = [...text.matchAll(/(?<![A-Za-z0-9_"😀])-?\d[0-9A-Za-z_.+-]*/gu)]
  for (const m of inOrder.slice(0, literals(t).length)) {
    const code = overNumber(m[0], l)
    if (code !== undefined) return { code, at: place(text, m.index) }
  }
  return "ok"
}

/** The first bracket of `text`, which has none in a string, that opens a level too many. */
const firstDeep = (text: string, l: Limits): Want => {
  let open = 0
  for (let i = 0; i < text.length; i++) {
    if ("[{(".includes(text[i]!) && ++open > l.depth) return { code: "nesting-too-deep", at: place(text, i) }
    if ("]})".includes(text[i]!)) open--
  }
  return "ok"
}

/** What a value of the tree `t`, written as `text` for the kind, must give. At most one limit besides the text's is passed. */
export const wanted = (kind: Kind, t: Tree, text: string, l: Limits): Want => {
  if (kind === "write") {
    if (characters(canonicalText(t)) + 2 > l.text) return { code: "text-too-long" }
    const over = literals(t).map((n) => overNumber(normalized(n), l)).find((c) => c !== undefined)
    return over !== undefined ? { code: over } : depthOf(t) > l.depth ? { code: "nesting-too-deep" } : "ok"
  }
  if (counted(text) > l.text) return { code: "text-too-long", at: place(text, start(text)) }
  if (kind === "parse" || kind === "stream") return ((deep) => (deep === "ok" ? firstOver(t, text, l) : deep))(firstDeep(text, l))
  if (depthOf(t) > l.depth) return { code: "nesting-too-deep" }
  if (kind === "json-import") return firstOver(t, text, l)
  // The version of the envelope is a number token too.
  if (l.number === 0) return { code: "number-too-long", at: place(text, text.indexOf('"_haus":1') + 8) }
  const over = literals(t).map((n) => overNumber(normalized(n), l)).find((c) => c !== undefined)
  return over === undefined ? "ok" : { code: over }
}

const utf8 = (s: string): Uint8Array => new Uint8Array(Buffer.from(s, "utf8"))
const limits = (l: Partial<Limits>): Limits => ({ ...DEFAULTS, ...l })

/** A tree in every kind that can hold it. */
const everyKind = (t: Tree, l: Partial<Limits>): Case[] => {
  const all = limits(l)
  const one = (kind: Kind, text: string): Case => ({ kind, limits: all, bytes: utf8(text), want: wanted(kind, t, text, all) })
  const text = hausText(t)
  const json = [...walk(t)].every(([x]) => x.k !== "tag" && (x.k !== "number" || /^-?(0|[1-9]\d*)(\.\d+)?([eE][+-]?\d+)?$/.test(x.literal)))
  return [
    one("parse", text), one("stream", text), one("json-read", hausJson(t)), one("json-lines", hausJson(t)),
    ...(json ? [one("json-import", plainJson(t))] : []),
    // Only what the default limits let in can be written with others.
    ...(wanted("parse", t, text, DEFAULTS) === "ok" ? [one("write", text)] : []),
  ]
}

// ── the complete list ────────────────────────────────────────

/** One more level around a value, in every way there is. */
const LINKS: readonly ((x: Tree) => Tree)[] = [
  (x) => arr(x), (x) => arr(num("1"), x), (x) => rec({ a: x }), (x) => tag("T", x), (x) => tag("T", num("1"), x), (x) => braces("T", { a: x }), (x) => tag("T", rec({ a: x })),
]
const BOTTOMS: readonly Tree[] = [num("1"), str("a"), tag("T"), arr(), rec({}), braces("T", {}), tag("T", rec({})), tag("T", num("1")), tag("T", arr())]
const deep = (link: (x: Tree) => Tree, bottom: Tree, n: number): Tree => Array.from({ length: n }).reduce((x: Tree) => link(x), bottom)

const depthCases = (): Case[] => [
  // Every shape at the smallest limits, from one below to two above.
  ...[0, 1, 2, 3].flatMap((depth) =>
    LINKS.flatMap((link) => BOTTOMS.flatMap((b) => [depth - 2, depth - 1, depth, depth + 1].filter((n) => n >= 0).flatMap((n) => everyKind(deep(link, b, n), { depth }))))),
  // Around the default one, and where bindings end.
  ...[[255, 254, 255, 256], [256, 255, 256, 257], [257, 256, 257], [512, 512, 513], [513, 1], [1024, 1024, 1025], [1025, 1]].flatMap(([depth, ...ns]) =>
    LINKS.flatMap((link) => ns.flatMap((n) => everyKind(deep(link, num("1"), n!), { depth: depth! })))),
  ...LINKS.flatMap((link) => everyKind(deep(link, num("1"), 257), {})),
  ...[10_000, 10_001, 100_000, 100_001, LARGEST].flatMap((depth) => everyKind(arr(num("1")), { depth })),
]

/** The deepest values the bindings with the largest supported depths take. */
const deepestCases = (): Case[] =>
  [10_000, 100_000].flatMap((depth) =>
    [arr, (x: Tree) => braces("T", { a: x })].flatMap((link) => [depth, depth + 1].flatMap((n) => everyKind(deep(link, num("1"), n), { depth }).filter((c) => c.kind !== "write"))))

/** Literals of exactly `n` characters, of every spelling. */
const literalsOf = (n: number): string[] => {
  const filled = (head: string, tail = ""): string[] => (n > head.length + tail.length || (n === head.length + tail.length && /\d$/.test(head + tail)) ? [head + "1".repeat(n - head.length - tail.length) + tail] : [])
  const separated = `1_1${"_1".repeat(Math.max(0, (n - 3) >> 1))}`
  return [
    ...filled("1"), ...filled("-"), ...filled("1."), ...filled("-1."), ...filled("", "e1"), ...filled("", "e-1"), ...filled("-", "E+1"), ...filled("1.", "e0001"),
    ...filled("0x"), ...filled("-0x"), ...filled("0x000"), ...filled("0b"), ...filled("-0b"),
    ...(n >= 3 && n % 2 === 1 ? [separated] : []),
  ].filter((s) => s.length === n && /^-?(0x[0-9a-f]+|0b[01]+|\d[\d_]*(\.\d+)?([eE][+-]?\d+)?)$/.test(s))
}

/** The number of `n` hex digits, plain and with everything that isn't counted as one. */
const hexOf = (n: number): string[] => (n === 0 ? [] : [`0x${"f".repeat(n)}`, `-0x${"f".repeat(n)}`, `0x${"0".repeat(n)}`, `0x${"0".repeat(n - 1)}1`, `0x${"F_".repeat(n - 1)}F`])

const numberCases = (): Case[] => {
  const holders: readonly ((n: string) => Tree)[] = [num, (n) => arr(num("0"), num(n)), (n) => rec({ a: num(n) }), (n) => tag("T", num(n))]
  return [
    ...[0, 1, 2, 3, 4, 5, 8, 999, 1000, 1001].flatMap((number) =>
      [number - 1, number, number + 1].filter((n) => n > 0).flatMap((n) => literalsOf(n).flatMap((s) => holders.filter((h) => h === num || number > 0).flatMap((h) => everyKind(h(s), { number }))))),
    // The hex digit limit follows the number limit, at every small one.
    ...[...Array.from({ length: 60 }, (_, i) => i), 999, 1000, 1001].flatMap((number) =>
      [hexDigits(number), hexDigits(number) + 1].flatMap((h) => hexOf(h).flatMap((s) => everyKind(num(s), { number })))),
    // No limit of numbers for what is none.
    ...[str("12345"), tag("T"), str("1e9999")].flatMap((t) => everyKind(t, { number: 0, exponent: 0 })),
    ...[num("1".repeat(1001)), num(`0x${"f".repeat(830)}`), num("1".repeat(20_000))].flatMap((t) => everyKind(t, { number: LARGEST })),
  ]
}

const exponentCases = (): Case[] => {
  const spellings = (e: string): string[] => [`1e${e}`, `1e-${e}`, `-1.5E+${e}`, `1.50e-000${e}`]
  return [
    ...[0, 1, 2, 3, 9, 10, 6143, 6144, 6145].flatMap((exponent) =>
      [exponent - 1, exponent, exponent + 1].filter((e) => e >= 0).flatMap((e) => spellings(String(e)).flatMap((s) => [num(s), arr(num("0"), num(s))].flatMap((t) => everyKind(t, { exponent }))))),
    ...["2147483647", "2147483648", "4294967296", "18446744073709551616", "9".repeat(900)].flatMap((e) => spellings(e).flatMap((s) => [{ exponent: LARGEST }, {}].flatMap((l) => everyKind(num(s), l)))),
    // A hex literal has no exponent.
    ...everyKind(num("0x1e9"), { exponent: 0 }),
  ]
}

/** Values whose texts count something each: blanks, comments, emoji, a byte order mark, line breaks. `V` is where the value stands. */
const AROUND = ["V", " V", "V ", "\tV\n", "V\r\n", `${BOM}V`, `${BOM} V `, "// é\nV", "/* 😀😀 */V", "V // 😀", `${BOM}/*😀*/ V`, "V,", " V , "]
const JSON_AROUND = ["V", " V ", "V\n", "\r\nV", `${BOM}V`, `${BOM}\n V`]
const TEXT_VALUES: readonly Tree[] = [num("1"), num("-1_0"), str(""), str("abc"), str("😀"), str("a😀b"), tag("T"), arr(num("1"), num("2")), rec({ a: num("1"), b: str("😀") }), braces("T", { a: num("1") }), tag("T", str("é"))]

/** Texts of one item each, with every token and way out of one that a stream reader counts by itself (§6). */
const TOKENS = [
  '"""\r\n"""', '["""\r\n""", """\r\n"""]', '""" \t\n  a\n  """', '"""\r\n  😀\r\n  """', '"""\n\\"""\n"""', '"""\n"" "\n"""', '"\\"\\\\"', '"\\u{1F600}\\n"', 'x"0aFF"', 'x""', '[x"", ""]',
  "/* a /* 😀 */ * / **/1", "//\r\n1", "1// a\r\n", "[1 /**/, 2\t]", 'Tax("a", x"00")', '{ a: "", "b c": T { x: "😀" } }',
]

const around = (n: number): number[] => [...new Set([0, 1, 2, 3, n - 2, n - 1, n, n + 1])].filter((x) => x >= 0)

const textCases = (): Case[] => {
  const whole = (kind: Kind, value: string, spelling: string): Case[] => {
    const text = spelling.replace("V", () => value)
    return around(counted(text)).map((n): Case => ({
      kind, limits: limits({ text: n }), bytes: utf8(text),
      // A stream counts each item: only the text of one item without a comma is counted whole (streamCases has the others).
      want: counted(text) > n ? { code: "text-too-long", at: place(text, start(text)) } : "ok",
    }))
  }
  return [
    ...TEXT_VALUES.flatMap((t) => [
      ...AROUND.flatMap((a) => [...whole("parse", hausText(t), a), ...(a.includes(",") ? [] : whole("stream", hausText(t), a))]),
      ...JSON_AROUND.flatMap((a) => whole("json-read", hausJson(t), a)),
      ...([...walk(t)].some(([x]) => x.k === "tag" || (x.k === "number" && x.literal.includes("_"))) ? [] : JSON_AROUND.flatMap((a) => whole("json-import", plainJson(t), a))),
      // What is built is measured by its canonical form and two more (§7.2), however it was written.
      ...around(characters(canonicalText(t)) + 2).flatMap((n) => everyKind(t, { text: n }).filter((c) => c.kind === "write")),
    ]),
    ...TOKENS.flatMap((text) => (["parse", "stream"] as const).flatMap((kind) => whole(kind, text, "V"))),
    ...[DEFAULTS.text - 1, DEFAULTS.text, DEFAULTS.text + 1, LARGEST].flatMap((n) => TEXT_VALUES.flatMap((t) => everyKind(t, { text: n }))),
  ]
}

/** The first of the `items`, a comma or a line break between two, that has more characters than the limit. */
const firstLong = (items: readonly string[], text: number): Want => {
  const whole = items.join("")
  let index = 0
  for (const [i, item] of items.entries()) {
    const body = i === 0 && item.startsWith(BOM) ? item.slice(1) : item
    const chars = characters(body.replace(/(,|\r?\n|\r)$/, ""))
    if (chars > text) return { code: "text-too-long", at: place(whole, index + item.length - body.length) }
    index += item.length
  }
  return "ok"
}

const streamCases = (): Case[] => {
  const STREAMS: readonly (readonly string[])[] = [
    ["1,", "22,", "333"], ["333,", "1"], ["1,", "\n 234,", "\n"], [`${BOM}12,`, "123,"], ['"😀",', ' "😀😀"'], ["1,", " /* 😀 */ 2,", "    "], ["1,", "// a\n"], [" 1 ,", " 1 ,"],
  ]
  const line = (s: string) => envelope(JSON.stringify(s))
  const LINES: readonly (readonly string[])[] = [
    [`${line("a")}\n`, `${line("abc")}\n`], [`${line("a")}\r\n`, `${line("ab")}\r`], [`${BOM}${line("a")}\n`, line("ab")], [`${line("😀😀")}\n`, ` ${line("a")} \n`], [line("a")],
  ]
  const every = (kind: Kind, items: readonly string[]): Case[] =>
    [...new Set(items.flatMap((i) => around(characters(i))))].map((n) => ({ kind, limits: limits({ text: n }), bytes: utf8(items.join("")), want: firstLong(items, n) }))
  return [
    // A trailing line feed isn't an end of an item in haus: only of a line of JSON.
    ...STREAMS.filter((s) => !s.at(-1)!.endsWith("\n")).flatMap((s) => every("stream", s)),
    ...[0, 1, 2, 3, 4, 5, 6].flatMap((n) => [["1,", "\n 234,", "\n"], ["1,", "// a\n"]].map((s): Case => ({ kind: "stream", limits: limits({ text: n }), bytes: utf8(s.join("")) }))),
    ...LINES.flatMap((s) => every("json-lines", s)),
    // Lines count from 0 in the place, whatever the limit.
    ...[{ number: 2 }, { exponent: 1 }, { depth: 0 }].flatMap((l) =>
      ["1000", "1e5", "[1]"].map((v): Case => ({ kind: "json-lines", limits: limits(l), bytes: utf8(`${line("a")}\n${envelope(v.startsWith("[") ? "[]" : `{"_num":"${v}"}`)}\n`) }))),
  ]
}

/** Texts without a value, and with one, for limits a binding must refuse before it reads anything. */
const emptyCases = (): Case[] => {
  const texts = ["", BOM, " ", "\n", `${BOM}\n`, "1", "[[1]]", "[", envelope('"a"'), `${envelope('"a"')}\n`]
  const depths = [...new Set(RUNNERS.map((r) => r.deepest).filter(Number.isFinite))].flatMap((d) => [d, d + 1])
  return [
    ...KINDS.filter((k) => k !== "write").flatMap((kind) =>
      texts.flatMap((t) => [...depths.map((depth) => ({ depth })), { depth: LARGEST }, {}, { text: 0 }, { text: 1 }, { number: 0 }, { depth: 0 }].map((l): Case => ({ kind, limits: limits(l), bytes: utf8(t) })))),
    ...depths.flatMap((depth) => ["1", "T", '""', "[]"].map((t): Case => ({ kind: "write", limits: limits({ depth }), bytes: utf8(t), want: "ok" }))),
  ]
}

/** Two mistakes, where the spec says which is reported: the text limit is first (§7.2), after an item's end, and after an invalid byte within it. */
const orderCases = (): Case[] => {
  const one = (kind: Kind, l: Partial<Limits>, text: string | Uint8Array, want: Want): Case => ({ kind, limits: limits(l), bytes: typeof text === "string" ? utf8(text) : text, want })
  const long = { code: "text-too-long", at: "1:1" }
  const bad = (s: string, after = ""): Uint8Array => new Uint8Array([...utf8(s), 0xff, ...utf8(after)])
  const [a, invalid] = [envelope('"a"'), { code: "invalid-utf8" }]
  const small = { depth: 1, number: 1, exponent: 1 }
  return [
    ...(["parse", "stream", "json-import", "json-read", "json-lines"] as const).flatMap((k) => [
      one(k, { ...small, text: 5 }, "[[[1000]]]", long), one(k, { text: 5 }, bad("123456"), long), one(k, { text: 5 }, bad("12345"), invalid),
      one(k, { text: 5 }, bad("12345", "678"), invalid), one(k, { text: 5 }, bad("😀😀😀😀😀"), invalid), one(k, { text: 5 }, bad("😀😀😀😀😀😀"), long),
      one(k, { text: 5 }, bad(`${BOM}12345`), invalid), one(k, { text: 5 }, bad(`${BOM}123456`), { ...long, at: "1:2" }), one(k, { text: 0 }, bad(""), invalid), one(k, { text: 0 }, bad("1"), long),
    ]),
    one("parse", { text: 5 }, "[1,,2,3,4]", long), one("stream", { text: 5 }, "[1,,2,3,4]", long), one("parse", { text: 5 }, "[1}xxxx", long),
    one("stream", { text: 5 }, "[1}xxxx", { code: "unexpected-closer", at: "1:3" }), one("stream", { text: 1 }, "[1}xxxx", long), one("stream", { text: 5 }, "1,\n 1234567", { ...long, at: "1:3" }),
    one("stream", { number: 2, text: 5 }, "123, 1234567", { code: "number-too-long", at: "1:1" }), one("json-lines", { text: a.length }, `${a}\n${" ".repeat(a.length + 1)}\n`, { ...long, at: "2:1" }),
    one("json-lines", { text: a.length }, `${a}\n${a} \r\n`, { ...long, at: "2:1" }), one("json-lines", { text: a.length }, `${a}\r\n{\n${a} \n`, { code: "json-syntax" }),
    // An empty line's error is where its text would be: after a byte order mark in column 2.
    one("json-lines", {}, "\n", { code: "json-syntax", at: "1:1" }), one("json-lines", {}, `${BOM}\n`, { code: "json-syntax", at: "1:2" }), one("json-lines", {}, `${a}\n\n`, { code: "json-syntax", at: "2:1" }),
  ]
}

/** The complete list, each case once. */
export const completeList = (): Case[] =>
  [...new Map([...emptyCases(), ...orderCases(), ...depthCases(), ...numberCases(), ...exponentCases(), ...textCases(), ...streamCases()].map((c) => [line(c), c])).values()]

// ── random cases ─────────────────────────────────────────────

const randomLiteral = (rng: Rng): string =>
  rng.pick([() => rng.pick(literalsOf(1 + rng.int(12))), () => `${rng.int(99)}e${rng.pick(["", "-", "+"])}${rng.int(200)}`, () => String(rng.int(100_000)), () => rng.pick(hexOf(1 + rng.int(9)))])()

const randomTree = (rng: Rng, room: number): Tree => {
  const some = (n: number) => Array.from({ length: rng.int(n) }, () => randomTree(rng, room - 1))
  const fields = () => Object.fromEntries(some(3).map((x, i) => ["abc"[i]!, x]))
  const leaves = [() => num(randomLiteral(rng)), () => str(rng.pick(["", "a", "😀", "a😀b", "éé"])), () => tag(rng.pick(["T", "None"]))]
  const containers = [() => arr(...some(4)), () => rec(fields()), () => tag("T", ...some(3)), () => braces("T", fields())]
  return rng.pick(room === 0 || rng.int(4) === 0 ? leaves : containers)()
}

/**
 * The short texts, also after the quotes that open a block string, as streams
 * with a text limit around their length: which characters count, and where an
 * item ends that is wrong, is seen in such texts only.
 */
export const shortStreamCases = (): Case[] =>
  [[], [0x22, 0x22, 0x22]].flatMap((opening) =>
    shortTexts().flatMap((text) => [1, 2, 3, 4, 5].map((n): Case => ({ kind: "stream", limits: limits({ text: n }), bytes: new Uint8Array([...opening, ...text]) }))))

/** The short JSON texts, read in each of the three ways. */
export const jsonTextCases = (): Case[] =>
  jsonTexts().flatMap((text) => (["json-import", "json-read", "json-lines"] as const).map((kind): Case => ({ kind, limits: DEFAULTS, bytes: utf8(text) })))

/** One of a value's sizes as its limit, or one less, everything else as by default; and texts of the parser's fuzzer (generate.ts) with a small text limit. */
export const randomCase = (rng: Rng): Case[] => {
  if (rng.int(4) === 0) {
    const bytes = input(rng, [])
    return (["parse", "stream"] as const).map((kind) => ({ kind, limits: limits({ text: 1 + rng.int(bytes.length + 2) }), bytes }))
  }
  const t = randomTree(rng, 1 + rng.int(6))
  const less = rng.int(2)
  // A limit of 0 is in the complete list, and more than one binding can't be given it.
  const largest = (sizes: readonly number[]) => Math.max(1 + less, ...sizes)
  const written = literals(t).filter(() => rng.int(2) === 0)
  const exponents = literals(t).flatMap((n) => (/^-?0[xb]/.test(n) ? [] : [Number(/[eE][+-]?(\d+)$/.exec(n)?.[1] ?? 0)]))
  return rng.pick([
    () => everyKind(t, { depth: Math.max(1, depthOf(t) - less) }),
    () => everyKind(t, { depth: 1 + rng.int(5) }),
    () => everyKind(t, { number: largest(written.map((n) => n.length)) - less }),
    () => everyKind(t, { exponent: largest(exponents) - less }),
    () => everyKind(t, { text: Math.max(1, characters(rng.pick([hausText, canonicalText, hausJson])(t)) + rng.int(4) - 1) }),
    () => everyKind(t, { text: 1 + rng.int(characters(hausText(t)) + 3), number: 1 + rng.int(3) }).filter((c) => c.want !== "ok" && c.want!.code === "text-too-long" && c.kind !== "write"),
  ])()
}

// ── running and comparing ────────────────────────────────────

export const line = (c: Case): string => `${c.limits.depth} ${c.limits.number} ${c.limits.exponent} ${c.limits.text} ${c.kind} ${Buffer.from(c.bytes).toString("hex")}`

export const readOutcome = (l: string): Outcome => {
  if (l.startsWith("ok")) return { kind: "ok", text: l.slice(3) }
  if (l.startsWith("skip")) return { kind: "skip" }
  const m = /^err (?:(\$[^\s:]*)(?::(\d+:\d+))?|(\d+:\d+)) (-|[a-z][a-z0-9-]*) ?(.*)$/s.exec(l)
  return m ? { kind: "err", path: m[1], at: m[2] ?? m[3], code: m[4]!, reason: m[5]! } : { kind: "crash", reason: l.slice(0, 200) }
}

/** What the runner must give: limits it doesn't support are refused whatever the input is (§7.3). */
export const wantOf = (r: Pick<Runner, "deepest">, c: Case): Want | undefined => (c.limits.depth > r.deepest ? { code: "unsupported-depth" } : c.want)

/** The places that the spec leaves open: of a byte that isn't UTF-8 (§8), of limits, and in JSON and in a value built, of what is nested too deep (§16). */
const openPlace = (kind: Kind, code: string): boolean => code === "invalid-utf8" || code === "unsupported-depth" || (code === "nesting-too-deep" && kind !== "parse" && kind !== "stream")

/** Whether a JSON number that breaks off starts at `at` (LINE:COLUMN) in the case's text. */
export const breaksOff = (c: Pick<Case, "bytes">, at: string | undefined): boolean => {
  const [line, column] = (at ?? "0:0").split(":").map(Number)
  const from = [...(Buffer.from(c.bytes).toString("utf8").split("\n")[line! - 1] ?? "")].slice(column! - 1).join("")
  return /^(?:-(?!\d)|-?(?:0|[1-9]\d*)(?:\.(?!\d)|(?:\.\d+)?[eE](?!\d|[+-]\d)))/.test(from)
}

/** Why `got` is wrong, or undefined: against what the case wants, and against `lean`, where it has the runner's limits. */
export const wrong = (r: Pick<Runner, "deepest">, c: Case, got: Outcome, lean: Outcome | undefined): string | undefined => {
  if (got.kind === "skip") return undefined
  if (got.kind === "crash") return got.reason
  const want = wantOf(r, c)
  const code = got.kind === "ok" ? "ok" : got.code
  const wantCode = want === undefined ? undefined : want === "ok" ? "ok" : want.code
  if (wantCode !== undefined && code !== wantCode) return `${code}, not ${wantCode}`
  if (got.kind === "err" && want !== undefined && want !== "ok" && want.at !== undefined && got.at !== undefined && got.at !== want.at && !openPlace(c.kind, code)) return `${code} at ${got.at}, not at ${want.at}`
  if (lean === undefined || c.limits.depth > r.deepest) return undefined
  if (lean.kind === "crash" || lean.kind === "skip") return undefined
  if (got.kind === "ok") return lean.kind === "ok" ? (got.text === lean.text ? undefined : `ok ${got.text.slice(0, 80)}, Lean: ok ${lean.text.slice(0, 80)}`) : `ok, Lean: ${lean.code}`
  if (lean.kind === "ok") return `${code}, Lean: ok`
  // A JSON number over a limit that also breaks off (`1234.`) has either code, at the same place (§8).
  const eitherCode = c.kind.startsWith("json-") && [code, lean.code].includes("json-syntax") && [code, lean.code].some((x) => x === "number-too-long" || x === "exponent-too-large") && got.at === lean.at && breaksOff(c, got.at)
  if (code !== lean.code && !eitherCode) return `${code}, Lean: ${lean.code}`
  // Lean's constructors have no place; an error in JSON text is at `$` or at its line's index.
  if (openPlace(c.kind, code) || c.kind === "write") return undefined
  if (c.kind === "parse" || c.kind === "stream") return got.at === lean.at ? undefined : `${code} at ${got.at}, Lean: at ${lean.at}`
  const samePath = got.path === lean.path || (got.at !== undefined && got.path === "$" && /^\$\[\d+\]$/.test(lean.path ?? ""))
  if (!samePath) return `${code} at ${got.path}, Lean: at ${lean.path}`
  // An error of the text has a line and column; one of the form (`haus-json-form`) has its path only.
  return got.at === lean.at || got.at === undefined ? undefined : `${code} at ${got.at}, Lean: at ${lean.at ?? "no line and column"}`
}

const run = (r: Runner, dir: string, cases: readonly Case[]): Outcome[] =>
  eachOutcome<Case, Outcome>(cases, (some) => {
    const file = join(dir, `${r.name}.txt`)
    writeFileSync(file, some.map((c) => line(c) + "\n").join(""))
    return attempted(runProgram(r.name, r.command[0]!, [...r.command.slice(1), file], timeoutFor(some.length, 120_000)), some.length, readOutcome)
  }, (why) => ({ kind: "crash", reason: `CRASH (${why})` }))

const shown = (c: Case): string => {
  const text = Buffer.from(c.bytes).toString("utf8")
  const l = (Object.keys(DEFAULTS) as (keyof Limits)[]).filter((k) => c.limits[k] !== DEFAULTS[k]).map((k) => `${k} ${c.limits[k]}`).join(", ")
  return `${c.kind} ${text.length > 160 ? `${JSON.stringify(text.slice(0, 160))}… (${c.bytes.length} bytes)` : JSON.stringify(text)} with ${l || "the default limits"}`
}

/** Runs the cases, and prints each kind of difference once, with its smallest case. Returns how many there are. */
function compare(what: string, runners: readonly Runner[], dir: string, cases: readonly Case[]): number {
  const began = Date.now()
  const outcomes = new Map(runners.map((r) => [r.name, run(r, dir, cases)]))
  const lean = outcomes.get("lean")
  const found = new Map<string, { readonly c: Case; readonly why: string; readonly n: number }>()
  const unplaced = new Map<string, number>()
  let skipped = 0
  for (const r of runners) {
    for (const [i, got] of outcomes.get(r.name)!.entries()) {
      const c = cases[i]!
      if (got.kind === "skip") skipped++
      const want = wantOf(r, c)
      if (r.name !== "lean" && got.kind === "err" && got.at === undefined && want !== undefined && want !== "ok" && want.at !== undefined && !openPlace(c.kind, got.code)) unplaced.set(r.name, (unplaced.get(r.name) ?? 0) + 1)
      const why = wrong(r, c, got, r.name === "lean" ? undefined : lean?.[i])
      if (why === undefined) continue
      const key = `${r.name} ${c.kind} ${why.replace(/\d+:\d+|"[^"]*"|\[\d+\]/g, "…")}`
      const before = found.get(key)
      found.set(key, { ...(before === undefined || c.bytes.length < before.c.bytes.length ? { c, why } : before), n: (before?.n ?? 0) + 1 })
    }
  }
  console.log(`${what}: ${cases.length} cases through ${runners.length} runners in ${((Date.now() - began) / 1000).toFixed(1)} s, ${skipped} skipped (limits or bytes a binding can't be given, or no JSON)`)
  for (const [name, n] of unplaced) console.log(`  note: ${name} gives no line and column for ${n} errors in JSON text (spec §16)`)
  for (const [key, f] of found) console.log(`WRONG ${key.split(" ")[0]}: ${f.why}\n  ${shown(f.c)}${f.n > 1 ? `\n  and ${f.n - 1} more like it` : ""}`)
  return found.size
}

// ── texts of 16 Mi characters ────────────────────────────────

const bigCases = (): (readonly [string, () => Case])[] => {
  const n = DEFAULTS.text
  const one = (kind: Kind, text: () => string, want: Want, l: Partial<Limits> = {}) => (): Case => ({ kind, limits: limits(l), bytes: utf8(text()), want })
  const long = (at = "1:1"): Want => ({ code: "text-too-long", at })
  const blanks = (value: string, chars: number) => value + " ".repeat(chars - value.length)
  const a = envelope('"a"')
  return [
    ...(["parse", "stream", "json-import"] as const).flatMap((k) => [[`${k}, at the limit`, one(k, () => blanks("1", n), "ok")], [`${k}, one more`, one(k, () => blanks("1", n + 1), long())]] as const),
    ["parse, one more after a byte order mark", one("parse", () => BOM + blanks("1", n + 1), long("1:2"))],
    ["parse, at the limit after a byte order mark", one("parse", () => BOM + blanks("1", n), "ok")],
    ["parse, one more with a limit of one more", one("parse", () => blanks("1", n + 1), "ok", { text: n + 1 })],
    ["parse, emoji of more than 16 Mi UTF-16 units", one("parse", () => `/*${"😀".repeat(n / 2 + 1)}*/1`, "ok")],
    ["json-lines, at the limit in the second line", one("json-lines", () => `${a}\n${blanks(a, n)}\r\n`, "ok")],
    ["json-lines, one more in the second line", one("json-lines", () => `${a}\n${blanks(a, n + 1)}\n`, long("2:1"))],
    ["write, at the limit", one("write", () => `"${"a".repeat(n - 4)}"`, "ok")],
    ["write, one more", one("write", () => `"${"a".repeat(n - 3)}"`, { code: "text-too-long" })],
  ]
}

const [BIG_SECONDS, BIG_MB] = [60, 4096]

/** Each big text alone, through each runner under a limit of time and memory. Without Lean, whose characters take 24 bytes each. */
async function big(runners: readonly Runner[], dir: string): Promise<number> {
  if (!(await watchMemory())) throw new Error("limits.ts --big: the memory of a program can't be read here, so nothing would stop a runner that takes too much")
  let failures = 0
  try {
    for (const [name, make] of bigCases()) {
      const c = make()
      const file = join(dir, "big.txt")
      writeFileSync(file, `${line(c)}\n`)
      const results: string[] = []
      for (const r of runners.filter((r) => r.name !== "lean")) {
        const p = await runWatched(r.command[0]!, [...r.command.slice(1), file], BIG_SECONDS * 1000, BIG_MB)
        const got: Outcome = p.killed ? { kind: "crash", reason: `killed: over the limit of ${p.killed === "time" ? `${BIG_SECONDS} s` : `${BIG_MB} MB`}` } : p.status === 0 && p.lines === 1 ? readOutcome(p.stdout.trimEnd()) : { kind: "crash", reason: `exit ${p.status} ${p.signal ?? ""} ${p.stderr.slice(0, 200)}` }
        const why = wrong(r, c, got, undefined)
        results.push(`${r.name} ${got.kind === "skip" ? "-" : `${(p.ms / 1000).toFixed(1)} s ${p.peakMb ?? "?"} MB`}`)
        if (why === undefined) continue
        failures++
        console.log(`WRONG ${r.name}: ${name}: ${why}`)
      }
      console.log(`${name}: ${results.join(", ")}`)
    }
  } finally {
    writeFileSync(join(dir, "big.txt"), "")
    stopWatching()
  }
  return failures
}

// ── run ──────────────────────────────────────────────────────

async function main(): Promise<number> {
  const { values: args } = parseArgs({
    options: {
      count: { type: "string", default: "1000" },
      seed: { type: "string", default: String(Date.now() % 1_000_000) },
      runners: { type: "string", default: RUNNERS.map((r) => r.name).filter((n) => n !== "blood").join(",") },
      out: { type: "string", default: "fuzz/.out/limits" },
      big: { type: "boolean", default: false },
      program: { type: "string", multiple: true, default: [] },
    },
  })
  const names = args.runners.split(",")
  const unknown = names.filter((n) => !RUNNERS.some((r) => r.name === n))
  if (unknown.length > 0) throw new Error(`unknown runner ${unknown.join(", ")} (${RUNNERS.map((r) => r.name).join(", ")})`)
  const programs = new Map(args.program.map((p) => [p.slice(0, p.indexOf("=")), p.slice(p.indexOf("=") + 1)]))
  const runners = RUNNERS.filter((r) => names.includes(r.name)).map((r) => (programs.has(r.name) ? { ...r, command: [programs.get(r.name)!, ...r.command.slice(1)] } : r))
  claimFolder(args.out)
  mkdirSync(args.out, { recursive: true })
  if (args.big) return big(runners, args.out)
  const rng = new Rng(Number(args.seed))
  const random = Array.from({ length: Number(args.count) }, () => randomCase(rng)).flat()
  const found =
    compare("the complete list", runners, args.out, completeList()) +
    compare("short texts as streams", runners, args.out, shortStreamCases()) +
    compare("short JSON texts", runners, args.out, jsonTextCases()) +
    // Lean's parser takes a call for each level: it isn't asked about the deepest.
    compare("the deepest values", runners.filter((r) => r.name !== "lean"), args.out, deepestCases()) +
    compare(`random, seed ${args.seed}`, runners, args.out, random)
  console.log(found === 0 ? "no differences" : `${found} kinds of differences`)
  return found
}

if (import.meta.main) process.exitCode = (await main()) === 0 ? 0 : 1
