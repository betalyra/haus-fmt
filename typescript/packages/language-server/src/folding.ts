/** What can be folded: brackets, block strings and comments over several lines, runs of line comments, and a schema's imports. */
import { tokens } from "@haus-fmt/haus/internal"

export interface Fold {
  /** Its first and last line, from 0. */
  readonly start: number
  readonly end: number
  readonly kind: "region" | "comment" | "imports"
}

const CLOSES: Readonly<Record<string, string>> = { "}": "{", "]": "[", ")": "(", ">": "<" }

/** The folds of any data or schema text, at most `limit` of them (the outermost), by their first line. */
export function foldsOf(text: string, language: "haus" | "haus-schema" = "haus", limit = 5000): Fold[] {
  const folds: (Fold & { readonly depth: number })[] = []
  const add = (start: number, end: number, kind: Fold["kind"], depth: number) => {
    if (end > start) folds.push({ start, end, kind, depth })
  }
  const open: { readonly bracket: string; readonly line: number }[] = []
  let line = 0
  let lineBreak = text.indexOf("\n")
  /** The line of `offset`; asked in order. */
  const lineOf = (offset: number): number => {
    for (; lineBreak >= 0 && lineBreak < offset; lineBreak = text.indexOf("\n", lineBreak + 1)) line++
    return line
  }
  /** A run of line comments, or of imports, on lines that follow each other. */
  let run: { readonly kind: "comment" | "imports"; readonly start: number; end: number } | undefined
  const endRun = () => {
    if (run !== undefined) add(run.start, run.end, run.kind, open.length)
    run = undefined
  }
  /** Lines the last import spans. */
  let importing = false
  let lastLine = -1
  for (const t of tokens(text)) {
    const start = lineOf(t.start)
    const first = start !== lastLine
    if (t.kind === "comment" && text.startsWith("//", t.start)) {
      if (first && run?.kind === "comment" && run.end === start - 1) run.end = start
      else if (first && run?.kind !== "imports") (endRun(), (run = { kind: "comment", start, end: start }))
      lastLine = start
      continue
    }
    const end = t.kind === "comment" || t.kind === "block" ? lineOf(t.end) : start
    if (language === "haus-schema" && open.length === 0 && first && t.kind === "word") {
      importing = text.slice(t.start, t.end) === "import"
      if (importing && run?.kind !== "imports") (endRun(), (run = { kind: "imports", start, end }))
      else if (!importing) endRun()
    } else if (run?.kind === "comment") endRun()
    if (importing && run?.kind === "imports") run.end = end
    lastLine = end
    if (t.kind === "comment" || t.kind === "block") {
      // The closing `"""` stays in view.
      if (t.closed) add(start, t.kind === "block" ? end - 1 : end, t.kind === "block" ? "region" : "comment", open.length)
      continue
    }
    if (t.kind !== "punct") continue
    const c = text[t.start]!
    if (c === "{" || c === "[" || c === "(" || (c === "<" && language === "haus-schema")) open.push({ bracket: c, line: start })
    const bracket = CLOSES[c]
    if (bracket === undefined) continue
    // A `<` of a comparison closes nothing.
    if (c !== ">") while (open.at(-1)?.bracket === "<") open.pop()
    if (open.at(-1)?.bracket !== bracket) continue
    // The closing bracket's line stays in view.
    add(open.pop()!.line, start - 1, "region", open.length)
  }
  endRun()
  const kept = folds.length <= limit ? folds : folds.sort((a, b) => a.depth - b.depth).slice(0, limit)
  return kept.sort((a, b) => a.start - b.start || b.end - a.end).map(({ start, end, kind }) => ({ start, end, kind }))
}
