/**
 * The depth limit in JSON, tried completely instead of by chance: every way a
 * value holds another one (the types of fuzz/schema/depth.schema.haus), with
 * every kind of value at the bottom, a little below the limit, at it and
 * above it. The limit is that of the haus value (spec §7.3, §16), which JSON
 * writes with more or fewer brackets.
 */
import type { JsonCase } from "./json-runners.ts"

const [SUITE, TYPE] = ["depth", "Node"]
const LIMIT = 256

/** A record with `X` in it, and how many levels it puts around `X`. */
const LINKS: readonly (readonly [string, number])[] = [
  ["{ record: X }", 1],
  ["{ maybe: Some(X) }", 1],
  ["{ array: [X] }", 2],
  ["{ map: { k: X } }", 2],
  ["{ variant: Fields { node: X } }", 2],
  ["{ variant: Named(X) }", 1],
  ["{ variant: Two(1, X) }", 2],
]
const BOTTOMS: readonly string[] = [
  "{}", "{ int: 1 }", "{ decimal: 1.5 }", "{ bytes: x\"00\" }", "{ date: Date(\"2026-01-01\") }", "{ uuid: Uuid(\"01890a5d-ac96-774b-bcce-b302099a8057\") }", "{ tag: A }",
  "{ maybe: None }", "{ maybe: Some({}) }", "{ array: [] }", "{ array: [{}] }", "{ map: {} }", "{ map: { k: {} } }", "{ variant: Unit }", "{ variant: Named({}) }", "{ variant: Two(1, {}) }",
  "{ any: 1 }", "{ any: [] }", "{ any: {} }", "{ any: T }", "{ any: [[1]] }", "{ any: T(1) }", "{ any: T { a: 1 } }", "{ any: { a: [] } }",
]
const MARK = 7654321

/**
 * The cases of a mode: haus texts to write as JSON, or the same values as
 * JSON to read. `write` gives the JSON of haus texts of the type, from which
 * the deep JSON is put together.
 */
export function depthCases(mode: "write" | "read", write: (texts: readonly string[]) => readonly string[]): JsonCase[] {
  const hole = `{ int: ${MARK} }`
  const forms = (texts: readonly string[]) => (mode === "write" ? texts : write(texts))
  const inside = forms([hole])[0]!
  const links = forms(LINKS.map(([link]) => link.replace("X", hole)))
  const bottoms = forms(BOTTOMS)
  // The bottoms have 1 to 3 levels of their own: from all below the limit to all above it.
  return links.flatMap((link, i) => {
    const around = holder(link, inside)
    const most = Math.floor(LIMIT / LINKS[i]![1])
    return [4, 3, 2, 1, 0, -1].flatMap((less) =>
      bottoms.map((bottom): JsonCase => ({ mode, suite: SUITE, type: TYPE, text: Array.from({ length: most - less }).reduce((x: string) => around(x), bottom) })))
  })
}

/** `link` as a function of what stands where it has `inside`. The JSON of a record payload has the record's members beside its `_tag`. */
function holder(link: string, inside: string): (x: string) => string {
  const [before, after] = link.split(inside)
  if (after !== undefined) return (x) => before + x + after
  const [head, tail] = link.split(inside.slice(1))
  if (tail === undefined) throw new Error(`json-depth.ts: ${inside} isn't in ${link}`)
  return (x) => (x === "{}" ? `${head!.replace(/, ?$/, "")}}` : head + x.slice(1)) + tail
}
