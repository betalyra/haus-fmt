/**
 * The batch runner of the differential rule fuzz (fuzz/src/typescript/rule-runner.ts, test-suite/rules/formats.md, Appendix A) on one file,
 * `@TYPE` and `=TYPE` lines included. Runs the built package (dist/), which the runner imports.
 */
import { spawnSync } from "node:child_process"
import { existsSync, mkdtempSync, writeFileSync } from "node:fs"
import { tmpdir } from "node:os"
import { join } from "node:path"
import { describe, expect, it } from "vitest"

const RUNNER = join(import.meta.dirname, "../../../../fuzz/src/typescript/rule-runner.ts")
const COMPILE = join(import.meta.dirname, "../dist/rules/batch.js")
const hex = (s: string) => Buffer.from(s, "utf8").toString("hex")

const RULES = `pattern code = {c: upper*3} where c != "XXX" otherwise "not XXX"

type C = < >
  by "t"
  where tag is code | "X" {d: digit*2 in 10..20} otherwise "no code"
  ok EUR
  bad Eur

type T = closed < T String >
  by "t"
  where T(s): s is "a" otherwise "m"
  ok T("a")
  bad T("b")

type Pt = closed < Pt Float64 Float64 >
  by "t"
  where Pt(x, _): x >= 0 otherwise "x"
  ok Pt(0, 0)
  bad Pt(-1, 0)

type Box = closed < Box Pt Pt >
  by "t"
  where Box(Pt(a, _), Pt(b, _)): a <= b otherwise "order"
  ok Box(Pt(0, 0), Pt(1, 0))
  bad Box(Pt(1, 0), Pt(0, 0))
`

/** Each case line, and the verdict the runner gives for it (without the file's and the case's numbers). */
const CASES: readonly (readonly [string, string])[] = [
  [`@C ${hex("EUR")}`, "ok"],
  [`@C ${hex("XXX")}`, `no ${hex("not XXX")}`],
  [`@C ${hex("X15")}`, "ok"],
  [`@C ${hex("X99")}`, `no ${hex("no code")}`],
  [`@C ${hex("Eu")}`, `no ${hex("no code")}`],
  // No length first in a tag clause.
  [`@C ${hex("A".repeat(300))}`, `no ${hex("no code")}`],
  [`@C `, `no ${hex("no code")}`],
  // C(s) has a payload: the tag clause rejects it.
  [`C ${hex("EUR")}`, `no ${hex("no code")}`],
  // T has no tag clause: every tag passes.
  [`@T ${hex("whatever")}`, "ok"],
  [`T ${hex("a")}`, "ok"],
  [`T ${hex("b")}`, `no ${hex("m")}`],
  [`@Z ${hex("A")}`, `no ${hex("not a type of these rules")}`],
  [`@C 4`, "err bad-hex"],
  // Whole values: haus text decoded with the type, every rule included, inside out.
  [`=Box ${hex("Box(Pt(0, 0), Pt(1, 0))")}`, "ok"],
  [`=Box ${hex("Box(Pt(1, 0), Pt(-0, 0))")}`, `no ${hex("order")}`],
  [`=Box ${hex("Box(Pt(0, 0), Pt(-1, 0))")}`, `at $[1] ${hex("x")}`],
  [`=Pt ${hex("Pt(NaN, 0)")}`, `no ${hex("x")}`],
  [`=Pt ${hex("Pt(0)")}`, "err wrong-payload"],
  [`=T ${hex('T("a"')}`, "err unclosed-bracket"],
  [`=C ${hex("EUR(1)")}`, `no ${hex("no code")}`],
  [`=Z ${hex("Z")}`, `no ${hex("not a type of these rules")}`],
]

describe("rules: the batch runner", () => {
  it("tests @TYPE lines through the type's tag clause only, and =TYPE lines as whole values", () => {
    expect(existsSync(COMPILE), "build the package first (tsc -p tsconfig.build.json): the runner loads dist/").toBe(true)
    const dir = mkdtempSync(join(tmpdir(), "rule-runner-"))
    writeFileSync(join(dir, "00000.rules"), RULES)
    writeFileSync(join(dir, "00000.cases"), CASES.map(([line]) => `${line}\n`).join(""))
    const p = spawnSync(process.execPath, [RUNNER, dir, "1"], { encoding: "utf8" })
    expect(p.status, p.stderr).toBe(0)
    expect(p.stdout.split("\n").filter((l) => l !== "")).toEqual(["00000 load ok", ...CASES.map(([, verdict], i) => `00000 ${i} ${verdict}`)])
  })
})
