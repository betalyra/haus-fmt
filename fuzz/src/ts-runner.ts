/**
 * The TypeScript parser as a separate program, in the runner protocol of
 * fuzz/README.md: `node fuzz/src/ts-runner.ts [--stream | --canonical] DIR N`.
 * The differential fuzzer runs TypeScript in its own process; the timing
 * suite (timing.ts) runs every binding as a program of its own, to time it
 * and watch its memory, so it runs TypeScript through this.
 * `--stream-stdin` reads one stream from standard input through
 * `parseStream`, drops each value, and prints `ok COUNT` (the timing suite's
 * flat-memory check).
 */
import { readFileSync } from "node:fs"
import { join } from "node:path"
import { HausSyntaxError, parseStream } from "../../typescript/packages/haus/dist/index.js"
import { canonicalRunners, runners, type Result } from "./runners.ts"

const args = process.argv.slice(2)
const line = (r: Result): string =>
  r.ok ? `ok ${r.json}` : `err ${r.line} ${r.column} ${r.code ?? "unknown"} ${r.reason.replace(/\n/g, " ")}`

if (args.length === 1 && args[0] === "--stream-stdin") {
  let count = 0
  try {
    for await (const _ of parseStream(process.stdin)) count++
    process.stdout.write(`ok ${count}\n`)
  } catch (e) {
    if (e instanceof HausSyntaxError) process.stdout.write(line({ ok: false, line: e.line, column: e.column, reason: e.reason, code: e.code }) + "\n")
    else if (e instanceof TypeError) process.stdout.write("err 0 0 invalid-utf8 invalid UTF-8\n")
    else throw e
  }
} else {
  const [dir, n] = args.slice(-2)
  if (dir === undefined || n === undefined) throw new Error("usage: ts-runner.ts [--stream | --canonical] DIR N | --stream-stdin")
  const table = args.includes("--canonical") ? canonicalRunners : runners
  const name = args.includes("--stream") ? "ts-stream" : "typescript"
  const runner = table.find((r) => r.name === name)!
  const cases = Array.from({ length: Number(n) }, (_, i) => new Uint8Array(readFileSync(join(dir, `${String(i).padStart(5, "0")}.haus`))))
  process.stdout.write(runner.run(dir, cases).map(line).join("\n") + "\n")
}
