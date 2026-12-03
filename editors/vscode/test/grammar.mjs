// Grammar tests for the TextMate grammars in syntaxes/.
//
//   node test/grammar.mjs            compare the fixtures with their snapshots
//   node test/grammar.mjs --update   rewrite the snapshots
//
// 1. Each file in test/fixtures is tokenized (a .md file with shiki's Markdown
//    grammar and our code block injection) and compared with its .snap file:
//    one line per token, its text and its innermost scope.
// 2. Every rule sample in the repository (test-suite/rules/schemas, spec-spike)
//    is tokenized, and no word or number in it may be left without a scope.
//
// It uses the TextMate engine of the website's shiki, which renders these same
// grammars on haus-fmt.org, so the extension needs no dependency for it. Install
// the website first: (cd ../../website && pnpm install).
import { createRequire } from "node:module"
import { readFileSync, readdirSync, writeFileSync, existsSync } from "node:fs"
import { fileURLToPath } from "node:url"
import { join } from "node:path"

const here = fileURLToPath(new URL(".", import.meta.url))
const repo = join(here, "../../..")
const update = process.argv.includes("--update")

const req = createRequire(join(repo, "website/package.json"))
const load = async (id) => {
  try {
    return await import(req.resolve(id))
  } catch {
    console.error(`grammar.mjs: can't load ${id} from website/node_modules; run (cd website && pnpm install) first`)
    process.exit(2)
  }
}
const { Registry, INITIAL } = await load("shiki/textmate")
const { createOnigurumaEngine } = await load("shiki/engine/oniguruma")
const engine = await createOnigurumaEngine(await load("shiki/wasm"))
const markdown = (await load("shiki/langs/markdown.mjs")).default

const syntax = (name) => JSON.parse(readFileSync(join(here, "../syntaxes", name), "utf8"))
const grammars = {
  "source.haus": syntax("haus.tmLanguage.json"),
  "source.haus.schema": syntax("haus-schema.tmLanguage.json"),
  "markdown.haus.codeblock": syntax("haus-markdown.tmLanguage.json"),
  ...Object.fromEntries(markdown.map((g) => [g.scopeName, g])),
}
const registry = new Registry({
  onigLib: { createOnigScanner: (p) => engine.createScanner(p), createOnigString: (s) => engine.createString(s) },
  loadGrammar: (scope) => grammars[scope] ?? null,
  getInjections: (scope) => (scope === "text.html.markdown" ? ["markdown.haus.codeblock"] : undefined),
})
const schemaGrammar = await registry.loadGrammar("source.haus.schema")
const markdownGrammar = await registry.loadGrammar("text.html.markdown")

/** Each line of `text` with its tokens: [line, [text, innermost scope][]]. */
const tokenize = (grammar, text) => {
  let stack = INITIAL
  return text.split("\n").map((line) => {
    const { tokens, ruleStack } = grammar.tokenizeLine(line, stack)
    stack = ruleStack
    return [line, tokens.map((t) => [line.slice(t.startIndex, t.endIndex), t.scopes.at(-1)])]
  })
}

const snapshot = (lines) =>
  lines
    .map(([line, tokens]) =>
      [`> ${line}`, ...tokens.filter(([text]) => text.trim()).map(([text, scope]) => `  ${JSON.stringify(text)} ${scope}`)].join("\n"),
    )
    .join("\n") + "\n"

let failures = 0
const fixtures = join(here, "fixtures")
for (const name of readdirSync(fixtures).filter((n) => !n.endsWith(".snap")).sort()) {
  const grammar = name.endsWith(".md") ? markdownGrammar : schemaGrammar
  const actual = snapshot(tokenize(grammar, readFileSync(join(fixtures, name), "utf8")))
  const snap = join(fixtures, `${name}.snap`)
  if (update) writeFileSync(snap, actual)
  else if (!existsSync(snap) || readFileSync(snap, "utf8") !== actual) {
    failures++
    console.error(`${name}: tokens differ from ${name}.snap (run with --update after checking them)`)
  }
}

const samples = [
  ...readdirSync(join(repo, "test-suite/rules/schemas"))
    .filter((n) => n.endsWith(".schema.haus"))
    .map((n) => join("test-suite/rules/schemas", n)),
  ...["spec-spike", "spec-spike/candidates"].flatMap((dir) =>
    readdirSync(join(repo, dir))
      .filter((n) => n.endsWith(".rules"))
      .map((n) => join(dir, n)),
  ),
]
for (const file of samples) {
  tokenize(schemaGrammar, readFileSync(join(repo, file), "utf8")).forEach(([, tokens], i) => {
    for (const [text, scope] of tokens) {
      if (/[A-Za-z0-9]/.test(text) && (scope === "source.haus.schema" || scope.startsWith("meta."))) {
        failures++
        console.error(`${file}:${i + 1}: ${JSON.stringify(text)} has no scope`)
      }
    }
  })
}

console.log(`${update ? "updated" : "checked"} the fixtures; ${samples.length} rule samples tokenized; ${failures} failures`)
process.exit(failures ? 1 : 0)
