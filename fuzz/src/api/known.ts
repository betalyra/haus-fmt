/** The known differences (../core/known.ts) in values built in code, imports and host strings. */
import type { Known } from "../core/known.ts"
import type { BuiltCase } from "./built.ts"
import type { ImportCase } from "./imports.ts"
import type { StringCase } from "./strings.ts"

export const KNOWN_BUILT: ReadonlyArray<Known<BuiltCase>> = []

export const KNOWN_IMPORTS: ReadonlyArray<Known<ImportCase>> = []

export const KNOWN_STRINGS: ReadonlyArray<Known<StringCase>> = []
