/** The known differences (../core/known.ts) in values and JSON. */
import { Array } from "effect"
import type { Known } from "../core/known.ts"

interface KnownValue extends Omit<Known<never>, "like"> {
  /** The modes whose lists have it. */
  readonly modes: ReadonlyArray<string>
  /** What the schema file's text has in it. */
  readonly schema: RegExp
  /** Only for these types of it; default: all. */
  readonly types?: ReadonlyArray<string>
}

/** The file of ./json-runners.ts, `NO_FORM`. */
const NO_FORM = /^type Odd = < Odd \{ _tag: Int \} \| Args/

export const KNOWN: ReadonlyArray<KnownValue> = [
  { example: "type T = < A {} >", why: "a tag with an empty record is taken for one without payload: `A` is accepted and `A{}` rejected", runners: ["effect"], modes: ["schema", "json"], schema: /^type T = < A \{ \} >$/m },
  { example: "type T a = Maybe (T a)", why: "a Maybe that leads back to itself is `null` in JSON under another name of it, where it must be tagged (spec §16.3)", runners: ["effect"], modes: ["json"], schema: /^type T a = Maybe \( T a \)$/m },
  { example: "a value without a JSON form in a tag's argument", why: "reported at the tag (`$.a[1]`), not at its own place (`$.a[1][0]`, spec §16.3)", runners: ["zig", "blood"], modes: ["json"], schema: NO_FORM, types: ["Held"] },
  { example: "a value without a JSON form in a Secret", why: "`no-json-form`, not `invalid-secret` (spec §15)", runners: ["zig"], modes: ["json"], schema: NO_FORM, types: ["Hidden", "Kept"] },
]

/** Those of a mode, whose cases have a schema file and a type of it; none for a case that is about something else. */
export const knownIn = <Case>(mode: string, of: (c: Case) => { readonly schema: string; readonly type: string }): ReadonlyArray<Known<Case>> =>
  Array.map(Array.filter(KNOWN, (k) => Array.contains(k.modes, mode)), ({ example, why, runners, schema, types }) => ({
    example,
    why,
    runners,
    like: (c) => {
      const at = of(c)
      return schema.test(at.schema) && (types === undefined || Array.contains(types, at.type))
    },
  }))
