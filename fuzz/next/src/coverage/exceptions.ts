/**
 * Rows that no case reaches yet, each with its reason. The list may only get shorter: a row on it that is reached is a
 * complaint, and test/coverage.test.ts holds its length.
 */
import { Array } from "effect"
import { codeRow } from "./table.ts"
import type { Exception } from "./tally.ts"

const all = (why: string, rows: ReadonlyArray<string>): ReadonlyArray<Exception> => Array.map(rows, (row) => ({ row, why }))

export const EXCEPTIONS: ReadonlyArray<Exception> = [
  ...all("the parse runners read a file of any number of values, and not strictly: only strict streams have it", [codeRow("stream-truncated")]),
  ...all("needs a tree of files or a package manager: the old imports mode has it (fuzz/src/imports.ts)", Array.map([
    "import-not-found", "import-outside-root", "import-cycle", "duplicate-package", "package-manifest", "package-path",
    "too-many-files", "file-too-large",
  ], codeRow)),
  ...all("needs a codec, which no text has", Array.map(["codec-unreachable", "unused-codec"], codeRow)),
  ...all("a warning about a schema file: the runners print errors only", Array.map(["unknown-attribute", "spread-drops-rule", "uninhabited-type"], codeRow)),
  ...all("found by tools that run examples; the runners only check their shape", [codeRow("rule-example")]),
]
