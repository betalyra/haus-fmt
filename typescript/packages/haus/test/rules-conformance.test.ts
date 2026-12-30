/**
 * The rules conformance suite (test-suite/rules/, test-suite/rules/formats.md, Appendix A): every section of every `.batch`
 * file through the TypeScript batch runner (fuzz/src/typescript/rule-runner.ts), its output compared line by line,
 * messages included, by the suite's own harness (test-suite/rules/check.ts). Runs the built package (dist/),
 * which the runner imports.
 */
import { spawnSync } from "node:child_process"
import { existsSync } from "node:fs"
import { join } from "node:path"
import { describe, expect, it } from "vitest"

const ROOT = join(import.meta.dirname, "../../../..")
const BATCH = join(import.meta.dirname, "../dist/rules/batch.js")

describe("rules: the conformance suite", () => {
  it("passes every section with the TypeScript runner", () => {
    expect(existsSync(BATCH), "build the package first (tsc -p tsconfig.build.json): the runner loads dist/").toBe(true)
    const p = spawnSync(process.execPath, [join(ROOT, "test-suite/rules/check.ts"), "--", process.execPath, join(ROOT, "fuzz/src/typescript/rule-runner.ts")], { cwd: ROOT, encoding: "utf8" })
    expect(p.status, `${p.stdout}\n${p.stderr}`).toBe(0)
    expect(p.stdout).toMatch(/: 0 failed \(0 of \d+ expected lines differ\)/)
  }, 120_000)
})
