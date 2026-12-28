/**
 * The spec is for every language: a sentence that names a language or a
 * package manager is an example ("for example", "such as") or stands in a note
 * (a block that starts with `>`), and so requires nothing of that one alone.
 *
 *   node spec/scripts/names.ts    exit 1, with the sentences that do otherwise
 *
 * What one language does is in its own documentation; what is about publishing
 * a package is in that of `haus package check` (docs/cli.md).
 */
import { readFileSync } from "node:fs"
import { join, resolve } from "node:path"

const root = resolve(import.meta.dirname, "../..")
const FILES = ["spec/README.md", "spec/packages.md", "spec/rules.md", "spec/grammar.ebnf", "spec/std/time.md", "spec/errors.haus"]

const NAMES =
  /\b(?:JavaScript|TypeScript|Node\.js|Deno|Python|Rust|Swift|Java|JVM|Kotlin|Scala|Zig|OCaml|Haskell|Roc|Blood|Elixir|Ruby|PHP|npm|pnpm|yarn|Cargo|crates?|PyPI|pip|Maven|Gradle|Foundation|serde)\b|\bGo(?='s|,| program|`)|\.NET|C#|\bnode_modules\b|\bsite-packages\b|\bpackage\.json\b|\bpyproject\.toml\b/
const EXAMPLE = /\b(?:for example|such as|as in)\b/i

interface Text {
  readonly line: number
  readonly text: string
}

/** The paragraphs of a file: lines up to an empty one, or to one that starts a list item, a table row, a heading or a comment. */
const paragraphs = (file: string): readonly Text[] =>
  readFileSync(join(root, file), "utf8").split("\n").reduce<readonly Text[]>((all, line, i) => {
    const last = all.at(-1)
    const starts = !file.endsWith(".md") || line === "" || last?.text === "" || /^\s*(?:[-*|#>]|\d+\.|<!--)/.test(line)
    return last === undefined || starts ? [...all, { line: i + 1, text: line }] : [...all.slice(0, -1), { ...last, text: `${last.text} ${line.trim()}` }]
  }, [])

/** The sentences of a text; a full stop inside code or a name (`std.time`, `1.0`) ends none. */
const sentences = (text: string): readonly string[] => text.split(/(?<=[.:;](?:\)|\*\*)?)\s+(?=[A-Z*`(<|[])/)

const problems = FILES.flatMap((file) =>
  paragraphs(file)
    .filter(({ text }) => !/^\s*(?:>|\/\/)/.test(text))
    .flatMap(({ line, text }) => sentences(text).filter((s) => NAMES.test(s) && !EXAMPLE.test(s)).map((s) => `${file}:${line}: ${NAMES.exec(s)![0]}: ${s.trim().slice(0, 300)}`)))

for (const p of problems) console.error(p)
if (problems.length === 0) console.log("ok: every language and package manager named is an example")
else console.error(`${problems.length} sentences name a language or a package manager and are no example: say "for example" or "such as", move the sentence into a note, or say what holds for every language`)
process.exitCode = problems.length === 0 ? 0 : 1
