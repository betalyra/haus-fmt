/**
 * No error may show a part of a `Secret` (spec §15). A message with such a part in it is asked for again with the part
 * in disguise, of the same shape: if it is still there, it is a word of the binding's own ("the value is not shown").
 */
import { Array, Option, Record, String } from "effect"
import { disguise, mentionsSecret, secretParts } from "../../../src/secrets.ts"
import { said, type Said } from "../core/answer.ts"
import { type Answers, JUDGE } from "../core/judge.ts"
import { errorOf } from "./places.ts"
import type { Suite } from "./suites.ts"

/** A part of a secret, and who showed it in a message for the case that this one is a disguise of. */
export interface Shown {
  readonly part: string
  readonly by: ReadonlyArray<string>
  /** Written with escapes, a part can't be exchanged: what shows it then can't be a word of its own by chance. */
  readonly disguised: boolean
}

export const RULE = "no message shows a secret"

const messageOf = (s: Said): string => Option.getOrElse(Option.flatMap(errorOf(s), (e) => Option.fromUndefinedOr(e.message)), () => "")

/** Whether the runner, asked again, still shows it: then it was no word of the binding's own. */
export const isLeak = ({ part, by, disguised }: Shown, runner: string, got: Said): boolean => Array.contains(by, runner) && !(disguised && String.includes(part)(messageOf(got)))

interface Case {
  readonly type: string
  readonly text: string
}

/** The case again for each part of a secret that someone's message shows. */
export const suspects = ({ env }: Suite, c: Case, { judge, others }: Answers): ReadonlyArray<Case & { readonly shown: Shown }> => {
  if (!mentionsSecret(env, { ref: c.type })) return []
  const messages = Array.getSomes(Array.map(Array.prepend(others, { runner: JUDGE, answer: judge }), ({ runner, answer }) => Option.map(said(answer), (what) => ({ runner, message: messageOf(what) }))))
  const rejected = Array.filter(messages, ({ message }) => message !== "")
  if (Array.isReadonlyArrayEmpty(rejected)) return []
  const parts = Record.fromIterableWith(secretParts(env, c.type, c.text), (part) => [part, Array.map(Array.filter(rejected, ({ message }) => String.includes(part)(message)), (m) => m.runner)])
  return Array.map(Record.toEntries(Record.filter(parts, Array.isReadonlyArrayNonEmpty)), ([part, by]) => ({
    type: c.type,
    text: String.replaceAll(part, disguise(part))(c.text),
    shown: { part, by, disguised: String.includes(part)(c.text) },
  }))
}
