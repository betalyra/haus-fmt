/**
 * Files of rules: do they load, and what does each say to its values? Random files, a few of them made to cost much; and
 * those by themselves. The files are the old fuzzer's: its generators, unchanged.
 */
import { Array, Formatter, Iterable, Option, pipe, String } from "effect"
import { generateFile, type GenFile, type RefFile, rng } from "../../../src/rule-gen.ts"
import { generateHostile, HOSTILE } from "../../../src/rule-hostile.ts"
import { linesFor } from "../../../src/rule-ref.ts"
import type { Said } from "../core/answer.ts"
import { cuts } from "../core/shrink.ts"
import type { RuleCase } from "../grammar/rule-case.ts"
import type { Mode } from "../run/fuzz.ts"
import { linesOf } from "./rule-lines.ts"

export interface RuleFile extends RuleCase {
  /** What the report counts it under. */
  readonly kind: string
  /** What its patterns and conditions mean, for the reference below. */
  readonly meaning?: RefFile
}

/** A file of an old generator. */
export const ofOld = (kind: string, { text, cases, ref, expect }: GenFile): RuleFile => ({
  kind, text, cases, expect: Option.fromUndefinedOr(expect), derivation: Option.none(), ...(ref === undefined ? {} : { meaning: ref }),
})

/** Worst-case files run to megabytes. The seed brings them back. */
const LONGEST = 4000
export const shorten = (text: string): string => (text.length > LONGEST ? `${String.takeLeft(LONGEST)(text)}… (${text.length} characters)` : text)

export const showFile = ({ kind, mistake, text, cases }: RuleFile): string =>
  `${kind}${mistake === undefined ? "" : ` (${mistake})`} ${Formatter.formatJson(shorten(text))}, values ${shorten(Array.join(Array.map(cases, (c) => `${c.type} ${Formatter.formatJson(c.s)}`), ", "))}`

const isName = /^type (\w+)/

/** Fewer values, or without one definition or one condition. What was known about the whole says nothing about a part. */
export const smallerFiles = (file: RuleFile): ReadonlyArray<RuleFile> => {
  const part = (text: string, cases: RuleFile["cases"]): RuleFile => ({ kind: file.kind, text, cases, expect: Option.none(), derivation: Option.none() })
  const definitions = String.split(String.trimEnd(file.text), "\n\n")
  const without = Array.map(definitions, (gone, i) => {
    const name = Option.getOrElse(Option.flatMapNullishOr(String.match(isName)(gone), ([, n]) => n), () => "")
    return part(`${Array.join(Array.remove(definitions, i), "\n\n")}\n`, Array.filter(file.cases, (c) => String.replace(/^[@=]/, "")(c.type) !== name))
  })
  const lines = String.split(file.text, "\n")
  const conditions = Array.flatMap(lines, (line, i) => (/^ {4}.* otherwise "[^"]*",$/.test(line) ? [part(Array.join(Array.remove(lines, i), "\n"), file.cases)] : []))
  return [...(definitions.length > 1 ? without : []), ...Array.map(cuts(file.cases), (cases) => part(file.text, cases)), ...conditions]
}

const isSkip = String.endsWith("skip")

/**
 * What a naive reference (../../../src/rule-ref.ts) makes of a file whose meaning the generator knows: every way of
 * reading each text, one after the other. It judges about half of the random files, and finds only the ambiguities of short
 * texts, so where Lean refuses a file for one, it has no say.
 */
const againstReference = (meaning: RefFile, cases: RuleFile["cases"], said: Said): ReadonlyArray<string> => {
  const [load = "", ...verdicts] = linesFor(meaning, cases)
  const [leanLoad = "", ...leanVerdicts] = linesOf(said)
  if (isSkip(load) || leanLoad === "load err rule-too-large") return []
  if (load !== leanLoad) return load === "load ok" && leanLoad === "load err rule-invalid" ? [] : ["the reference's verdict on the file"]
  return Array.every(verdicts, (v, i) => isSkip(v) || v === leanVerdicts[i]) ? [] : ["the reference's verdict on a value"]
}

const COMMON = {
  listed: [],
  show: showFile,
  kind: (f: RuleFile) => f.kind,
  again: Array.of<RuleFile>,
  follow: () => [],
}

/** Of a run's files, so many are worst-case ones. */
const HOSTILE_SHARE = 0.02

export const ruleFiles: Mode<RuleFile> = {
  name: "rule file",
  ...COMMON,
  random: (seed) => {
    const r = rng(seed)
    return Iterable.makeBy(() => (r.chance(HOSTILE_SHARE) ? ofOld("worst case", generateHostile(r, r.pick(HOSTILE))) : ofOld("rules", generateFile(r))))
  },
  // The structure of a worst case is what makes it one.
  smaller: (f) => (f.kind === "rules" ? smallerFiles(f) : []),
  laws: ({ meaning, cases }, said) => (meaning === undefined ? [] : againstReference(meaning, cases, said)),
}

/** Files at and beyond the limits of spec/rules.md §7, a batch of each category in turn. */
export const hostile: Mode<RuleFile> = {
  name: "worst-case rule file",
  ...COMMON,
  random: (seed, batch) => {
    const r = rng(seed)
    return pipe(Iterable.forever(HOSTILE), Iterable.flatMap((category) => Iterable.makeBy(() => ofOld(category, generateHostile(r, category)), { length: batch })))
  },
  smaller: () => [],
  laws: () => [],
}
