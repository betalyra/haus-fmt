/** The known differences (../core/known.ts) in values and JSON. */
import { Array } from "effect"
import type { Known } from "../core/known.ts"

export interface KnownValue extends Omit<Known<never>, "like"> {
  /** The modes whose lists have it. */
  readonly modes: ReadonlyArray<string>
  /** What the schema file's text has in it. */
  readonly schema: RegExp
  /** Only for these types of it; default: all. */
  readonly types?: ReadonlyArray<string>
}

/** Today there is none. */
export const KNOWN: ReadonlyArray<KnownValue> = []

/** Those of a mode, whose cases have a schema file and a type of it; none for a case that is about something else. */
export const knownIn = <Case>(mode: string, of: (c: Case) => { readonly schema: string; readonly type: string }, known: ReadonlyArray<KnownValue> = KNOWN): ReadonlyArray<Known<Case>> =>
  Array.map(Array.filter(known, (k) => Array.contains(k.modes, mode)), ({ example, why, runners, schema, types }) => ({
    example,
    why,
    runners,
    like: (c) => {
      const at = of(c)
      return schema.test(at.schema) && (types === undefined || Array.contains(types, at.type))
    },
  }))
