/** The cost modes against runners whose cost is broken on purpose, as real processes. */
import * as NodeServices from "@effect/platform-node/NodeServices"
import { assert, layer } from "@effect/vitest"
import { Array, Effect, Fiber, FileSystem, Layer, Number, Option, Predicate, Record, Result, Schedule, String } from "effect"
import { settingsOf } from "../src/plain/families.ts"
import { flatSettingsOf } from "../src/plain/flat.ts"
import type { Series, Settings } from "../src/plain/measure.ts"
import { cost, type CostMode, type Program } from "../src/cost/cost.ts"
import { flatProgram } from "../src/cost/flat.ts"
import { growthProgram } from "../src/cost/growth.ts"
import { type Guard, guarding } from "../src/cost/measuring.ts"
import { Findings } from "../src/run/findings.ts"
import { Processes } from "../src/run/processes.ts"

const services = Layer.merge(NodeServices.layer, Processes.layerNode)

/** Takes so many ms of CPU time. */
const BURN = "const burn = (ms) => { const c = process.cpuUsage(); for (;;) { const { user, system } = process.cpuUsage(c); if ((user + system) / 1000 > ms) return; for (let i = 0; i < 1e4; i++) Math.sqrt(i) } }"
/** Takes CPU time until the process has had so many ms of it. */
const BURNT = "const burnt = (ms) => { const { user, system } = process.cpuUsage(); burn(ms - (user + system) / 1000) }"
/** Holds so many MB. */
const HOLD = "const hold = (mb) => Array.from({ length: mb }, () => Buffer.alloc(1 << 20, 1))"
const js = (body: string) => `${BURN}; ${BURNT}; ${HOLD}; const x = Number(process.argv[1]); ${body}`

/** Runners that get a number, 0 for the baseline and then 1, 2, 4 and 8. */
const SCRIPTS = {
  linear: js("burn(40 * x); console.log('ok')"),
  quadratic: js("burn(30 * x * x); console.log('ok')"),
  // Its time grows as its input does, however slowly the machine hands out memory: what it took for that is part of the burning.
  "quadratic memory": js("hold(35 * x * x); burnt(150 * x); console.log('ok')"),
  "a memory hog": js("hold(x > 3 ? 2000 : 1); burn(30 * x); console.log('ok')"),
  "crashes at a size": js("if (x > 3) { console.error('boom'); process.exit(1) } burn(40 * x); console.log('ok')"),
  "hangs at a size": js("if (x > 3) burn(1e9); burn(40 * x); console.log('ok')"),
  "prints nothing": js("burn(40 * x)"),
  "a wrong answer": js("burn(40 * x); console.log('err no-such-code')"),
  "always fails": js("process.exit(3)"),
  "does nothing": js("console.log('ok')"),
} as const
type Fault = keyof typeof SCRIPTS

const LIMITS: Settings = { ...settingsOf(true, true), timeoutMs: 2500, rssMb: 1200 }
const at = (x: number) => ({ label: `${x}`, x, make: () => ({ bytes: x, write: () => [`${x}`] }) })
const series: Series = { inputs: Array.map([1, 2, 4, 8], at), outcome: (r) => (r.lines === 1 ? String.trim(r.stdout) : undefined), expected: ["ok"], strict: {} }
/** `NODE -e SCRIPT X`. */
const calling = (script: string) => {
  const one = (x: number) => ({ ...at(x), make: () => ({ bytes: x, write: () => ["-e", script, `${x}`] }) })
  return { start: one(0).make(), series: { ...series, inputs: Array.map([1, 2, 4, 8], one), at: one } satisfies Series }
}
const fake = (fault: Fault, more: ReadonlyArray<string> = []) => (guard: Guard): Program => {
  const { start, series } = calling(SCRIPTS[fault])
  return growthProgram(guard, "go", process.execPath, LIMITS, start, Array.map(["cell", ...more], (id) => ({ id, series })))
}

const modeOf = (program: Program, files: ReadonlyArray<string> = [process.execPath]): CostMode => ({
  name: "test", about: "", head: [], runners: [{ name: "go", files }], programs: [program], satOut: [], known: () => Option.none(),
})
const temporary = Effect.flatMap(FileSystem.FileSystem, (fs) => fs.makeTempDirectoryScoped({ prefix: "haus-fuzz-" }))
const read = (file: string) => Effect.flatMap(FileSystem.FileSystem, (fs) => fs.readFileString(file))

const running = Effect.fn("running")(function* (dir: string, make: (guard: Guard) => Program, files?: ReadonlyArray<string>) {
  const context = yield* Layer.build(Findings.layer(dir))
  const guard = yield* guarding()
  yield* cost(modeOf(make(guard), files), { quick: true, strict: false }).pipe(Effect.provide(context))
}, Effect.scoped)
const attempt = Effect.fn("attempt")(function* (make: (guard: Guard) => Program, files?: ReadonlyArray<string>) {
  const dir = yield* temporary
  const end = yield* Effect.result(running(dir, make, files))
  const failures = yield* read(`${dir}/failures.txt`)
  return { failures, end }
})

/** What the findings say of each. */
const CAUGHT: Readonly<Record<Exclude<Fault, "linear" | "does nothing" | "always fails">, RegExp>> = {
  quadratic: /COSTLY: go cell: .*\(ratios [34]\.\d, [34]\.\d\)/,
  "quadratic memory": /COSTLY: go cell: memory /,
  "a memory hog": /COSTLY: go cell: 4: killed above 1200 MB/,
  "crashes at a size": /COSTLY: go cell: 4: exit 1 .*boom/,
  "hangs at a size": /COSTLY: go cell: 4: no answer within 2\.5 s/,
  "prints nothing": /COSTLY: go cell: 1: exit 0/,
  "a wrong answer": /COSTLY: go cell: 1: exit 0|COSTLY: go cell: 1: gives err no-such-code/,
}

layer(services, { excludeTestServices: true })("the cost of a runner", (it) => {
  it.effect("linear is green", () => Effect.map(attempt(fake("linear")), ({ end, failures }) => assert.deepStrictEqual([failures, Result.isSuccess(end)], ["", true])))

  Array.forEach(Record.toEntries(CAUGHT), ([fault, says]) =>
    it.effect(`${fault} is caught`, () =>
      Effect.map(attempt(fake(fault)), ({ end, failures }) => {
        assert.isTrue(Result.isFailure(end) && Predicate.isTagged(end.failure, "NotGreen"))
        assert.match(failures, says)
      })))

  it.effect("one that fails on nothing has no baseline, and its cells are missing", () =>
    Effect.map(attempt(fake("always fails", ["other"])), ({ end, failures }) => {
      assert.match(failures, /COSTLY: go cell and 1 more: no baseline: exit 3/)
      assert.include(Result.isFailure(end) ? `${end.failure.message}` + ("complaints" in end.failure ? Array.join(end.failure.complaints, "; ") : "") : "", "0 of 2 cells measured; go: no cell was measured")
    }))

  it.effect("one that does no work isn't fine", () => Effect.map(attempt(fake("does nothing")), ({ end }) => assert.isTrue(Result.isFailure(end))))

  it.effect("one that isn't there stops the run", () =>
    Effect.gen(function* () {
      const dir = yield* temporary
      const { end } = yield* attempt(fake("linear"), [`${dir}/no-such-runner`])
      assert.isTrue(Result.isFailure(end) && Predicate.isTagged(end.failure, "MissingFiles"))
    }))

  /** Readers of a stream that refuse it, but only at its end. */
  const REFUSES = "err 1 1 invalid-utf8"
  const READERS = {
    "keeps nothing": ["/bin/sh", "-c", `cat > /dev/null; echo "${REFUSES}"`],
    "keeps its input": [process.execPath, "-e", `const kept = []; process.stdin.on("data", (b) => kept.push(Buffer.from(b))); process.stdin.on("end", () => console.log("${REFUSES}"))`, "--"],
  } as const
  const reader = (what: keyof typeof READERS) => (guard: Guard): Program => flatProgram(guard, "go", READERS[what], flatSettingsOf(2 ** 28, 60), (cell) => cell === "flat/continuation")
  it.effect("a stream reader that keeps nothing is green, one that keeps its input is caught", () =>
    Effect.gen(function* () {
      const good = yield* attempt(reader("keeps nothing"))
      assert.deepStrictEqual([good.failures, Result.isSuccess(good.end)], ["", true])
      const bad = yield* attempt(reader("keeps its input"))
      assert.match(bad.failures, /COSTLY: go flat\/continuation: peak .* grew \d+ MB/)
    }))

  it.effect("an interruption kills the runner and its child", () =>
    Effect.gen(function* () {
      const dir = yield* temporary
      const file = `${dir}/pids`
      const { start } = calling("")
      const shell = (script: string) => ({ ...start, write: () => ["-c", script, "fake", file] })
      const hanging = { label: "1", x: 1, make: () => shell(`trap '' TERM INT HUP; sleep 1000 & echo "$$ $!" > "$1"; while :; do sleep 1; done`) }
      const program = (guard: Guard) => growthProgram(guard, "go", "/bin/sh", LIMITS, shell(":"), [{ id: "cell", series: { ...series, inputs: [hanging] } }])
      const fiber = yield* Effect.forkChild(running(`${dir}/run`, program))
      const pids = yield* read(file).pipe(
        Effect.map((text) => Array.getSomes(Array.map(String.split(String.trim(text), " "), Number.parse))),
        Effect.filterOrFail((all) => all.length === 2, () => "not yet"),
        Effect.retry(Schedule.spaced("20 millis")),
        Effect.timeout("20 seconds"),
      )
      const { isAlive } = yield* Processes
      const before = yield* Effect.forEach(pids, isAlive, { concurrency: 1 })
      yield* Fiber.interrupt(fiber)
      yield* Effect.sleep("200 millis")
      const after = yield* Effect.forEach(pids, isAlive, { concurrency: 1 })
      assert.deepStrictEqual([before, after], [[true, true], [false, false]])
    }))
})
