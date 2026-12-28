/**
 * Rows that no case reaches yet, each with its reason. The list may only get shorter: a row on it that is reached is a
 * complaint, and test/coverage.test.ts holds its length.
 */
import { Array } from "effect"
import { codeRow } from "./table.ts"
import type { Exception } from "./tally.ts"

const all = (why: string, rows: ReadonlyArray<string>): ReadonlyArray<Exception> => Array.map(rows, (row) => ({ row, why }))

export const EXCEPTIONS: ReadonlyArray<Exception> = [
  ...all("a case here is a text, and these bytes are none: the old parse mode has them (fuzz/src/generate.ts, short-texts.ts)", [codeRow("invalid-utf8")]),
  ...all("16 Mi characters for each runner: the old limits mode sets a lower limit instead (fuzz/src/limits.ts)", [codeRow("text-too-long")]),
  ...all("not the fault of a text: it comes when limits are set", [codeRow("unsupported-depth")]),
  ...all("the parse runners read a file of any number of values, and not strictly: only decoding and strict streams have these", Array.map(["not-one-value", "stream-truncated"], codeRow)),
  ...all("needs a tree of files or a package manager: the old imports mode has it (fuzz/src/imports.ts)", Array.map([
    "import-not-found", "import-outside-root", "import-cycle", "duplicate-package", "undeclared-package", "package-manifest", "package-version", "package-path",
    "package-name", "package-crate", "package-install-script", "package-files", "package-wrapper", "too-many-files", "file-too-large",
  ], codeRow)),
  ...all("needs a codec, which no text has", Array.map(["codec-unreachable", "unused-codec"], codeRow)),
  ...all("a warning or a hint: the runners print errors only", Array.map(["unknown-attribute", "deprecated", "spread-drops-rule", "uninhabited-type", "unlisted-field", "unlisted-tag"], codeRow)),
  ...all("found by tools that run examples; the runners only check their shape", [codeRow("rule-example")]),
  ...all("the grammar uses it in a comment only: the text is read as a `module`, and the lists have right and wrong names and versions", [
    "package_module", 'package_module: with "@" major', 'package_module: without "@" major',
    "segment", "segment: no [a-z0-9._-]", "segment: some [a-z0-9._-]",
    "major", 'major: "0"', "major: [1-9] [0-9] *", "major: no [0-9]", "major: some [0-9]",
  ]),
]
