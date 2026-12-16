/**
 * The TypeScript parser as a separate program, in the runner protocol of
 * fuzz/README.md: `node fuzz/src/ts-runner.ts [--stream | --canonical] DIR N`.
 * The differential fuzzer runs TypeScript in its own process; the timing
 * suite (timing.ts) runs every binding as a program of its own, to time it
 * and watch its memory, so it runs TypeScript through this.
 */
import { readFileSync } from "node:fs"
import { join } from "node:path"
import { canonicalRunners, runners, type Result } from "./runners.ts"

const args = process.argv.slice(2)
const [dir, n] = args.slice(-2)
if (dir === undefined || n === undefined) throw new Error("usage: ts-runner.ts [--stream | --canonical] DIR N")
const table = args.includes("--canonical") ? canonicalRunners : runners
const name = args.includes("--stream") ? "ts-stream" : "typescript"
const runner = table.find((r) => r.name === name)!

const cases = Array.from({ length: Number(n) }, (_, i) => new Uint8Array(readFileSync(join(dir, `${String(i).padStart(5, "0")}.haus`))))
const line = (r: Result): string =>
  r.ok ? `ok ${r.json}` : `err ${r.line} ${r.column} ${r.code ?? "unknown"} ${r.reason.replace(/\n/g, " ")}`
process.stdout.write(runner.run(dir, cases).map(line).join("\n") + "\n")
