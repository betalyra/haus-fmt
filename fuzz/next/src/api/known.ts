/** The known differences (../core/known.ts) in values built in code, imports and host strings. */
import { String } from "effect"
import type { Known } from "../core/known.ts"
import { BuiltCase } from "./built.ts"
import type { ImportCase } from "./imports.ts"
import type { StringCase } from "./strings.ts"

const line = (pattern: RegExp) => (c: BuiltCase): boolean => BuiltCase.$is("Host")(c) && pattern.test(c.shown)

export const KNOWN_BUILT: ReadonlyArray<Known<BuiltCase>> = [
  {
    example: 'a field of a record that was built, set to a longer or shorter scalar (`{ a: 1 }` to `{ a: 22222 }`)',
    why: "its length isn't the recorded one, so every writer, the hash, equality and order must say value-changed (spec §11, §7.2); only the number and the depth of the parts are looked at",
    runners: ["typescript"],
    like: line(/^changed (?:tag-)?record (?:longer|shorter) /),
  },
  {
    example: "{ f: undefined } written as { f: Any }",
    why: "it is written as `{}`, which the type itself rejects (missing-field); undefined is no value, so cannot-encode (spec §15)",
    runners: ["effect"],
    like: line(/^foreign field nothing "Any"/),
  },
]

export const KNOWN_IMPORTS: ReadonlyArray<Known<ImportCase>> = [
  {
    example: "the root option names the entry file itself (`root: a.schema.haus`)",
    why: "a file is no directory that contains the entry file, so import-outside-root (spec §13.3, The root)",
    runners: ["typescript", "effect", "go"],
    codes: { judge: "import-outside-root", says: "import-not-found" },
    like: ({ rootDir = "" }) => String.endsWith(".schema.haus")(rootDir),
  },
  {
    example: "a package found in a folder, whose schema.haus is a link or a folder",
    why: "one that is listed but is no regular file is package-path (spec §13.3, Spelling); given by its own folder, it is",
    runners: ["typescript", "effect"],
    codes: { judge: "package-path", says: "import-not-found" },
    like: ({ folders = [] }) => folders.length > 0,
  },
]

export const KNOWN_STRINGS: ReadonlyArray<Known<StringCase>> = []
