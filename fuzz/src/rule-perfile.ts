/**
 * Times runners one worst-case file at a time: the slowest file per runner.
 *
 *   node fuzz/src/rule-perfile.ts OUT_DIR COUNT [--category pat-1024] [--seed 777] NAME=COMMAND…
 *
 * Writes each file to OUT_DIR/N (the batch format of test-suite/rules/formats.md, Appendix A,
 * one file), runs every runner on it alone and prints, per runner, the
 * slowest wall-clock time (process start included) and that file's number.
 */
import { mkdirSync, writeFileSync } from "node:fs"
import { join } from "node:path"
import { spawnSync } from "node:child_process"
import { parseArgs } from "node:util"
import { rng } from "./rule-gen.ts"
import { generateHostile, HOSTILE, type Category } from "./rule-hostile.ts"

const { values, positionals } = parseArgs({
  allowPositionals: true,
  options: { category: { type: "string", default: "pat-1024" }, seed: { type: "string", default: "777" } },
})
const [out, count, ...runners] = positionals
const category = values.category as Category
if (out === undefined || count === undefined || !HOSTILE.includes(category)) throw new Error("usage: rule-perfile.ts OUT_DIR COUNT [--category C] [--seed N] NAME=COMMAND…")

const hex = (s: string) => Buffer.from(s, "utf8").toString("hex")
const r = rng(Number(values.seed))
const parsed = runners.map((spec) => {
  const at = spec.indexOf("=")
  return { name: spec.slice(0, at), command: spec.slice(at + 1).split(" ") }
})
const worst = new Map<string, { ms: number; file: number }>()

for (let i = 0; i < Number(count); i++) {
  const f = generateHostile(r, category)
  const dir = join(out, String(i))
  mkdirSync(dir, { recursive: true })
  writeFileSync(join(dir, "00000.rules"), f.text)
  writeFileSync(join(dir, "00000.cases"), f.cases.map((c) => `${c.type} ${hex(c.s)}\n`).join(""))
  writeFileSync(join(dir, "00000.ref.json"), "null")
  for (const { name, command } of parsed) {
    const start = performance.now()
    spawnSync(command[0]!, [...command.slice(1), dir, "1"], { stdio: "ignore", timeout: 120_000 })
    const ms = Math.round(performance.now() - start)
    if (ms > (worst.get(name)?.ms ?? -1)) worst.set(name, { ms, file: i })
  }
}
for (const [name, { ms, file }] of worst) console.log(`${name}: slowest ${ms} ms (${join(out, String(file))})`)
