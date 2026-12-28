/** The std/time runners: programs built by `sh fuzz/build.sh`, found under `root`, a checkout of this repository. */
import { Array, Duration, Effect, Path } from "effect"
import { UnknownRunner } from "./run/errors.ts"
import type { Runners } from "./run/fuzz.ts"
import type { Limits, Runner } from "./run/runner.ts"

const LIMITS: Limits = {
  // The slowest takes 2 s for 100,000 cases on a laptop; most of the 20 s are for a slow start on a busy machine.
  time: (cases) => Duration.millis(20_000 + cases),
  outputBytes: 2 ** 28,
  // Finding one case that breaks a runner in a batch of 100,000 takes about 17.
  failedRuns: 40,
  hanging: Duration.minutes(10),
}

/** A program that takes the file of cases as its last argument. `files`: what it needs besides itself. */
const program = (name: string, path: string, args: ReadonlyArray<string> = [], files: ReadonlyArray<string> = []): Runner => ({
  name,
  command: (file) => ({ program: path, args: Array.append(args, file) }),
  files: [path, ...files],
  limits: LIMITS,
})

const table = (root: string, join: (...parts: ReadonlyArray<string>) => string): Runners => {
  const at = (path: string) => join(root, path)
  // Ours, not `root`'s: it only calls the package that is tested.
  const typescript = join(import.meta.dirname, "modes/time-typescript.ts")
  const haus = at("typescript/packages/haus/dist/index.js")
  const python = at("python/fuzz/time_runner.py")
  const schema = at("test-suite/rules/schemas/std-time.schema.haus")
  return {
    judge: program("lean", at("spec/lean/.lake/build/bin/haus-ref"), ["--time-batch"]),
    others: [
      program("typescript", process.execPath, [typescript, haus], [typescript, haus]),
      program("rust", at("rust/target/release/examples/time_runner")),
      program("roc", at("fuzz/.build/roc-time-runner")),
      program("python", at("python/.venv/bin/python"), [python], [python]),
      program("go", at("fuzz/.build/go-runner"), ["--time"]),
      program("swift", at("fuzz/.build/swift-runner"), ["--time"]),
      program("jvm", at("fuzz/.build/jvm-runner/bin/jvm-runner"), ["--time"], [at("fuzz/.build/jvm-runner/lib")]),
      program("zig", at("zig/zig-out/bin/zig-runner"), ["--time"]),
      // The rule language on the suite's std/time schema, which is not the checker of the `rust` runner.
      program("rules-rust", at("rust/target/release/examples/rule_runner"), ["--time", schema], [schema]),
    ],
  }
}

/** Those with these names, or all for none. Lean always judges, so naming it changes nothing. */
export const choose = Effect.fn("choose")(function* (root: string, names: ReadonlyArray<string>) {
  const path = yield* Path.Path
  const { judge, others } = table(path.resolve(root), path.join)
  const known = Array.map([judge, ...others], (r) => r.name)
  const unknown = Array.difference(names, known)
  if (Array.isArrayNonEmpty(unknown)) return yield* UnknownRunner.make({ message: `no runner ${Array.join(unknown, ", ")} (${Array.join(known, ", ")})` })
  const chosen = Array.isReadonlyArrayEmpty(names) ? others : Array.filter(others, (r) => Array.contains(names, r.name))
  if (!Array.isReadonlyArrayNonEmpty(chosen)) return yield* UnknownRunner.make({ message: `nothing to compare with ${judge.name}: name another runner` })
  return { judge, others: chosen } satisfies Runners
})
