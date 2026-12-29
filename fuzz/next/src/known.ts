/**
 * Differences between a binding and Lean that are found, not yet repaired, and not counted as findings. An entry says on
 * which inputs, by which runners, and with which two codes. A run with a complete list complains about one that no longer
 * differs, so the list gets shorter by itself. Today there is none.
 */
import type { Known } from "./core/known.ts"
import type { SchemaText } from "./modes/schema-runners.ts"

export const KNOWN_SCHEMAS: ReadonlyArray<Known<SchemaText>> = []
