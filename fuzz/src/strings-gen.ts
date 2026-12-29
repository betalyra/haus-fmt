/**
 * The texts of the string fuzzer (strings.ts, which says what they are). A file of its own because the new fuzzer
 * (../next/src/api/strings.ts) runs the same texts.
 */
import { file as hausFile, type Rng } from "./generate.ts"
import { schemaFile } from "./schema-check-gen.ts"

const utf8 = new TextDecoder("utf-8", { fatal: true, ignoreBOM: true })

const LONE = ["\ud800", "\udbff", "\udc00", "\udfff"]
const JSON_TEXTS = ['{"a": "x", "b": [1, 2.5, true, null]}', '"s"', '[{"k": "v"}, "😀"]', '{"": {"é": -0}}', "  1e5 ", '{"a":"\\u00e9"}']

export interface StringCase {
  readonly kind: "P" | "F" | "S" | "J" | "W"
  readonly text: string
}

/** Whether the text holds an unpaired surrogate. */
export const lone = (s: string) => /[\uD800-\uDBFF](?![\uDC00-\uDFFF])|(?<![\uD800-\uDBFF])[\uDC00-\uDFFF]/.test(s)

/** Lone surrogates put somewhere in `s`, none (a control case), or a pair (valid). */
function spoil(r: Rng, s: string): string {
  const units = s.split("")
  const n = r.chance(0.15) ? 0 : 1 + (r.chance(0.2) ? r.int(3) : 0)
  for (let i = 0; i < n; i++) {
    const at = r.int(units.length + 1)
    // Inside a string or comment, where a parser reads anything, or anywhere at all.
    const what = r.chance(0.15) ? ["\ud83d", "\ude00"] : [r.pick(LONE)]
    units.splice(at, 0, ...what)
  }
  return units.join("")
}

export function stringCase(r: Rng): StringCase {
  const x = r.int(10)
  if (x < 4) {
    const doc = hausFile(r)
    return { kind: r.chance(0.75) ? "P" : "F", text: spoil(r, doc) }
  }
  if (x < 6) {
    let text: string
    try {
      text = utf8.decode(schemaFile(r).bytes)
    } catch {
      // Not UTF-8 (the generator makes some): a file of its own instead.
      text = "type A = { s: String } // é"
    }
    return { kind: "S", text: spoil(r, text) }
  }
  if (x < 7) return { kind: "J", text: spoil(r, r.pick(JSON_TEXTS)) }
  return { kind: "W", text: spoil(r, r.pick(["", "a", "Tag", "Some", "x y", "é", "😀", "A_1", "ab"]).repeat(1 + r.int(2))) }
}
