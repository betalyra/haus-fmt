/** The rule-language runners, `RUNNER DIR N` (test-suite/rules/formats.md, Appendix A): each reads files of rules and values, DIR/00000.rules and DIR/00000.cases, … */
import { Array, Duration, Effect } from "effect"
import { Hex } from "effect/encoding"
import { always, NODE, onlyJudge, runner, under } from "../programs.ts"
import type { Runners } from "../run/fuzz.ts"
import { type Batch, Input } from "../run/input.ts"
import { memoryLimit } from "../run/memory.ts"
import type { Asks, Limits } from "../run/runner.ts"
import type { Tried } from "../grammar/rule-case.ts"
import { byFile, byValue, fileKey, fileLine, valueLine, wantsAll } from "./rule-lines.ts"
import type { RuleFile } from "./rule-files.ts"
import type { Value } from "./rules.ts"

const tried = ({ type, s }: Tried): string => `${type} ${Hex.encode(s)}\n`
const files = (all: ReadonlyArray<{ readonly text: string; readonly cases: ReadonlyArray<Tried> }>) =>
  Array.flatMap(all, ({ text, cases }, k) => [[`${fileKey(k)}.rules`, text], [`${fileKey(k)}.cases`, Array.join(Array.map(cases, tried), "")]] as const)

const args = (dir: string, count: number): ReadonlyArray<string> => [dir, `${count}`]

const FILES: Asks<RuleFile> = always(Input.Folder<RuleFile>({ texts: files }), { args, read: fileLine, arrange: byFile, about: (c, answer) => wantsAll(c.cases.length, answer) })

/** Values of one schema to a file. A batch has one schema, but for a finding that is made smaller, which has one too. */
const PER_FILE = 1000
const VALUES: Asks<Value> = always(
  Input.Folder<Value>({
    texts: (cases: Batch<Value>) => files(Array.map(Array.chunksOf(cases, PER_FILE), (some) => ({ text: some[0].schema, cases: Array.map(some, (v) => ({ type: `=${v.type}`, s: v.text })) }))),
  }),
  { args: (dir, count) => args(dir, Math.ceil(count / PER_FILE)), read: valueLine, arrange: byValue },
)

/** The hungriest runners (Lean, Node, the JVM) take 200 to 350 on a worst-case file. */
const MEGABYTES = 1024

/** The runners, each with time for so many cases. All have a limit on memory too, as some cases of every mode are made to cost much. */
const ruleRunners = Effect.fn("ruleRunners")(function* <Case>(root: string, asks: Asks<Case>, time: (cases: number) => Duration.Duration) {
  const at = yield* under(root)
  const memory = yield* memoryLimit(MEGABYTES)
  const one = (name: string, program: string, before: ReadonlyArray<string> = [], more: ReadonlyArray<string> = []) => {
    const made = runner(name, asks, program, before, more)
    const limits: Limits = { ...made.limits, time, memory }
    return { ...made, limits }
  }
  const typescript = at("fuzz/src/typescript/rule-runner.ts")
  const python = at("python/fuzz/rule_runner.py")
  const jvm = at("jvm/scripts/rule-runner.sh")
  // Rust's load side and Roc's engine, one after the other.
  const roc = [at("rust/target/release/examples/rule_compile"), at("fuzz/.build/roc-rules-runner")]
  return {
    judge: onlyJudge(one("lean", at("spec/lean/.lake/build/bin/haus-rulelang"))),
    others: [
      one("typescript", NODE, [typescript], [typescript, at("typescript/packages/haus/dist/rules/batch.js")]),
      one("rust", at("rust/target/release/examples/rule_runner")),
      one("python", at("python/.venv/bin/python"), [python], [python]),
      one("go", at("fuzz/.build/go-rule-runner")),
      one("zig", at("zig/zig-out/bin/haus-rule-runner")),
      one("swift", at("fuzz/.build/swift-rule-runner")),
      one("jvm", "/bin/sh", [jvm], [jvm, at("jvm/haus/build/classes/java/main"), at("jvm/haus/build/classes/java/test")]),
      one("ocaml", at("ocaml/_build/default/fuzz/rule_runner.exe")),
      one("roc", "/bin/sh", ["-c", '"$0" "$2" "$3" | "$1" "$2" "$3"', ...roc], roc),
      one("blood", at("fuzz/.build/blood-runner"), ["--rules"]),
    ],
  } satisfies Runners<Case>
})

const seconds = (base: number, each: number) => (cases: number): Duration.Duration => Duration.seconds(base + each * cases)

/** For files of which a few are made to cost much. */
export const fileRunners = (root: string) => ruleRunners(root, FILES, seconds(30, 0.4))
/** For files that all are. */
export const hostileRunners = (root: string) => ruleRunners(root, FILES, seconds(30, 10))
export const valueRunners = (root: string) => ruleRunners(root, VALUES, seconds(30, 0.01))
