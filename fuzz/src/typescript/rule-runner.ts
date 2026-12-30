/**
 * The TypeScript binding's runner for the differential rule fuzz (test-suite/rules/formats.md,
 * Appendix A, the batch format):
 *
 *   node fuzz/src/typescript/rule-runner.ts DIR N
 *
 * For each k in 0…N−1 (five digits): DIR/k.rules and DIR/k.cases in, then on
 * standard output `k load ok` or `k load err CODE`, and after `load ok` one
 * line per case: `k i ok` or `k i no HEX` (the message as hex of its UTF-8).
 * A case `@TYPE HEX` tests a tag without payload through TYPE's tag clause;
 * a case `=TYPE HEX` a whole value, haus text decoded with TYPE by the
 * binding's decoder, every rule included: `k i ok`, `k i no HEX`,
 * `k i at PATH HEX` (a part's rule) or `k i err CODE`.
 * An internal error is written to standard error and leaves no line for that
 * k, so the harness reports it as a crash.
 */
import { readFileSync } from "node:fs"
import { join } from "node:path"
import { checkOwn, checkTag, loadRules, wholeValues, type Rules, type Whole } from "../../../typescript/packages/haus/dist/rules/batch.js"

const [dir, count] = [process.argv[2], Number(process.argv[3])]
if (dir === undefined || !Number.isInteger(count)) {
  console.error("usage: node fuzz/src/typescript/rule-runner.ts DIR N")
  process.exit(2)
}

const hex = (s: string) => Buffer.from(s, "utf8").toString("hex")
// A byte order mark is a character like any other here: kept, never dropped.
const utf8 = new TextDecoder("utf-8", { fatal: true, ignoreBOM: true })

/** A case's string from its hex, or the error the format gives for it. */
const argument = (h: string): { readonly s: string } | { readonly err: string } => {
  if (!/^(?:[0-9a-f]{2})*$/.test(h)) return { err: "bad-hex" }
  try {
    return { s: utf8.decode(Buffer.from(h, "hex")) }
  } catch {
    return { err: "invalid-utf8" }
  }
}

/**
 * The verdict lines for one file's cases (blank lines skipped and not counted). `TYPE HEX` tests the value
 * `TYPE(s)`; `@TYPE HEX` the value without payload whose tag is `s`, through the type's tag clause only;
 * `=TYPE HEX` the haus text `s` as a whole value of the type.
 */
function cases(k: string, rules: Rules, whole: (type: string, value: string) => Whole, text: string): string[] {
  return text.split("\n").filter((l) => l.trim() !== "").map((line, i) => {
    const [first = "", h = ""] = line.split(" ")
    const mark = first[0]
    const type = mark === "@" || mark === "=" ? first.slice(1) : first
    const a = argument(h)
    if ("err" in a) return `${k} ${i} err ${a.err}`
    if (!rules.types.has(type)) return `${k} ${i} no ${hex("not a type of these rules")}`
    if (mark === "=") return `${k} ${i} ${wholeLine(whole(type, a.s))}`
    const why = mark === "@" ? checkTag(rules, type, a.s) : checkOwn(rules, type, { _tag: type, values: [a.s] })
    return why === undefined ? `${k} ${i} ok` : `${k} ${i} no ${hex(why)}`
  })
}

/** The verdict of an `=TYPE HEX` line, after `k i`. */
const wholeLine = (w: Whole): string =>
  w.k === "ok" ? "ok" : w.k === "no" ? `no ${hex(w.message)}` : w.k === "at" ? `at ${w.path} ${hex(w.message)}` : `err ${w.code}`

// A reader that stops early closes the pipe: exit quietly.
process.stdout.on("error", (e: NodeJS.ErrnoException) => (e.code === "EPIPE" ? process.exit(0) : process.exit(1)))

const out: string[] = []
const flush = () => process.stdout.write(out.splice(0).map((l) => `${l}\n`).join(""))
for (let n = 0; n < count; n++) {
  const k = String(n).padStart(5, "0")
  let source: Buffer
  let caseText: string
  try {
    source = readFileSync(join(dir, `${k}.rules`))
    caseText = readFileSync(join(dir, `${k}.cases`), "utf8")
  } catch (e) {
    // A file that can't be read: what was read so far, then failure.
    flush()
    console.error(`${k}: ${e instanceof Error ? e.message : String(e)}`)
    process.exit(1)
  }
  let text: string
  try {
    text = utf8.decode(source)
  } catch {
    // A rules file that isn't UTF-8 (Appendix A).
    out.push(`${k} load err invalid-utf8`)
    continue
  }
  try {
    const compiled = loadRules(text)
    out.push(...(compiled.ok ? [`${k} load ok`, ...cases(k, compiled.rules, wholeValues(text), caseText)] : [`${k} load err ${compiled.error.code}`]))
  } catch (e) {
    console.error(`${k}: ${e instanceof Error ? e.stack : String(e)}`)
  }
}
flush()
