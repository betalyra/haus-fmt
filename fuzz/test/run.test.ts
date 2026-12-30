/** The fuzzer against runners that are broken on purpose, as real processes. */
import * as NodeServices from "@effect/platform-node/NodeServices"
import { assert, it, layer } from "@effect/vitest"
import { Array, Duration, Effect, Fiber, FileSystem, Layer, Number, Option, PlatformError, Predicate, Result, Schedule, String } from "effect"
import { ChildProcess } from "effect/process"
import { complaintText, Complaint } from "../src/core/report.ts"
import { Answer, Failure } from "../src/core/answer.ts"
import { NotGreen } from "../src/run/errors.ts"
import { Findings } from "../src/run/findings.ts"
import { fuzz, type Judge, type Mode, type Settings } from "../src/run/fuzz.ts"
import { run } from "../src/run/process.ts"
import { Processes } from "../src/run/processes.ts"
import type { Limits, Runner } from "../src/run/runner.ts"
import { command, type Fault, FAULTS, lean, numbers, runner, settings } from "./fakes.ts"

const services = Layer.merge(NodeServices.layer, Processes.layerNode)

type Others = Array.NonEmptyReadonlyArray<Runner<number>>

const temporary = Effect.flatMap(FileSystem.FileSystem, (fs) => fs.makeTempDirectoryScoped({ prefix: "haus-fuzz-" }))
const read = (file: string) => Effect.flatMap(FileSystem.FileSystem, (fs) => fs.readFileString(file))
const write = (file: string, text: string) => Effect.flatMap(FileSystem.FileSystem, (fs) => fs.writeFileString(file, text))

/** Runs `effect` holding the folder `dir`. */
const holding = (dir: string) => <A, E, R>(effect: Effect.Effect<A, E, R>) =>
  Effect.scoped(Effect.flatMap(Layer.build(Findings.layer(dir)), (context) => Effect.provide(effect, context)))

/** A run with these runners beside Lean: how it ended, why it isn't green, and what it wrote to failures.txt. */
const attempt = Effect.fn("attempt")(function* (others: Others, more: { readonly judge?: Judge<number>; readonly settings?: Partial<Settings>; readonly mode?: Mode<number> } = {}) {
  const dir = yield* temporary
  const end = yield* fuzz(more.mode ?? numbers, { judge: more.judge ?? lean(), others }, { ...settings, ...more.settings }).pipe(holding(dir), Effect.result)
  const failures = yield* read(`${dir}/failures.txt`)
  const complaints = Result.match(end, { onSuccess: () => [], onFailure: (e) => (Predicate.isTagged(e, "NotGreen") ? NotGreen.make(e).complaints : []) })
  return { dir, end, green: Result.isSuccess(end), complaints, failures }
})

/** The pids that a fake runner with a child wrote beside its cases. */
const pidsBeside = (file: string) => Effect.map(read(`${file}.pids`), (s) => Array.getSomes(Array.map(String.split(String.trim(s), " "), Number.parse)))
const waitForPids = (file: string) =>
  pidsBeside(file).pipe(Effect.filterOrFail((pids) => pids.length === 2, () => "not yet"), Effect.retry(Schedule.spaced("20 millis")), Effect.timeout("20 seconds"))
/** A killed process is there until the system has cleared it away: an end is waited for, 5 s at most. */
const bothAre = (alive: boolean, pids: ReadonlyArray<number>) =>
  Effect.flatMap(Processes, (p) => Effect.forEach(pids, p.isAlive, { concurrency: 1 })).pipe(
    Effect.repeat({ until: (are) => alive || !Array.contains(are, true), schedule: Schedule.spaced("20 millis"), times: 250 }),
    Effect.map((are) => assert.deepStrictEqual(are, [alive, alive])),
  )
const isThere = (file: string) => Effect.flatMap(FileSystem.FileSystem, (fs) => fs.exists(file))

/** Every way a runner can be broken: what the findings say, and other limits for it. */
const CAUGHT: ReadonlyArray<readonly [Fault, ReadonlyArray<string>, Partial<Limits>?]> = [
  ["wrong on 7", ["WRONG (go accepts): number 7"]],
  ["error text on 7", ["WRONG (go bad output): number 7", 'bad output "error: cannot open file"']],
  ["two lines swapped", ["not alone (go rejects): number 0 run by itself: nothing wrong", "WRONG (go accepts): number 1"]],
  ["a line too few", ["FAILED: go on number 0: 0 lines for 1 cases"]],
  ["a line too many", ["2 lines for 1 cases", "STOPPED: go"]],
  ["an empty line", ["2 lines for 1 cases"]],
  ["no end of line", ["stops in the middle of a line"]],
  ["not UTF-8", ["isn't UTF-8"]],
  ["says nothing", ["0 lines for 1 cases"]],
  ["prints forever", ["more than 1000000 bytes of output"]],
  ["exits 1 on 7", ["FAILED: go on number 7: exit 1"]],
  ["killed on 7", ["FAILED: go on number 7:", "SIGKILL"]],
  ["hangs on 7", ["FAILED: go on number 7: no answer within 0.5 s"], { time: () => Duration.millis(500) }],
  // Of 40 cases: 20 fail, 10 pass.
  ["exits 1 in a batch", ["FAILED: go on a batch of 20 cases, from number 0 on", "from number 20 on"]],
  ["exits 1 always", ["exit 1: no such library", "STOPPED: go: 20 failed runs"]],
  ["exits 1 after its answers", ["exit 1", "STOPPED: go"]],
  ["ignores SIGTERM and hangs", ["STOPPED: go", "no answer within 0.5 s"], { time: () => Duration.millis(500), hanging: Duration.seconds(1) }],
  ["hangs with a child", ["STOPPED: go"], { time: () => Duration.millis(500), hanging: Duration.seconds(1) }],
  ["leaves a child that holds its output", ["no answer within 0.5 s"], { time: () => Duration.millis(500), hanging: Duration.seconds(1) }],
]

layer(services, { excludeTestServices: true })("a run", (it) => {
  it.effect("is green when all agree", () =>
    Effect.gen(function* () {
      const got = yield* attempt([runner("go", "none"), runner("rust", "none")])
      assert.isTrue(got.green)
      assert.strictEqual(got.failures, "")
    }))

  Array.forEach(CAUGHT, ([fault, texts, limits]) =>
    it.effect(`catches a runner that is broken: ${fault}`, () =>
      Effect.gen(function* () {
        const got = yield* attempt([runner("go", fault, limits), runner("rust", "none")])
        assert.isNotEmpty(got.complaints)
        Array.forEach(texts, (text) => assert.include(got.failures, text))
        // And only that one.
        assert.notInclude(got.failures, "rust accepts")
        assert.notInclude(got.failures, ": rust")
        assert.notInclude(Array.join(got.complaints, "; "), "rust")
      })))

  it.effect("catches a Lean that is broken", () =>
    Effect.gen(function* () {
      const got = yield* attempt([runner("go", "none")], { judge: lean("two lines swapped") })
      assert.isNotEmpty(got.complaints)
    }))

  it.effect("doesn't take the same crash everywhere for agreement", () =>
    Effect.gen(function* () {
      const got = yield* attempt([runner("go", "exits 1 on 7")], { judge: lean("exits 1 on 7") })
      assert.include(got.complaints, complaintText(Complaint.PartlyCompared({ runner: "go", compared: 39, due: 40 })))
    }))

  it.effect("doesn't take the same bad line everywhere for agreement", () =>
    Effect.gen(function* () {
      const got = yield* attempt([runner("go", "error text on 7")], { judge: lean("error text on 7") })
      assert.isNotEmpty(got.complaints)
    }))

  it.effect("asks the listed cases first, and counts them", () =>
    Effect.gen(function* () {
      const got = yield* attempt([runner("go", "wrong on 7")], { mode: { ...numbers, listed: [7, 7], random: () => Array.range(8, 1000) }, settings: { count: 3, batch: 2 } })
      assert.include(got.complaints, "2 cases with a wrong answer")
      const green = yield* attempt([runner("go", "none")], { mode: { ...numbers, listed: [7, 7] } })
      assert.isTrue(green.green)
    }))

  it.effect("asks what follows from Lean's answers, and counts it", () =>
    Effect.gen(function* () {
      // For each even number up to 40, the number and 100 more.
      const mode: Mode<number> = {
        ...numbers,
        follow: (asked) => Array.chunksOf(Array.filterMap(asked, ([n, a]) => (n <= 40 && Answer.$is("Accepted")(a) ? Result.succeed(n + 100) : Result.failVoid)), 10),
      }
      const green = yield* attempt([runner("go", "none")], { mode })
      assert.isTrue(green.green)
      const got = yield* attempt([runner("go", "wrong on 107")], { mode: { ...mode, follow: (asked) => Array.map(mode.follow(asked), Array.map((n) => n + 1)), smaller: () => [] } })
      assert.include(got.failures, "WRONG (go accepts): number 107")
      assert.include(got.complaints, "1 cases with a wrong answer")
      // Of 40 cases and 20 that follow, one gets no answer.
      const lost = yield* attempt([runner("go", "exits 1 on 7")], { mode: { ...mode, random: () => Array.range(8, 1000), follow: (asked) => Array.map(mode.follow(asked), Array.map((n) => (n === 108 ? 7 : n))) } })
      assert.include(lost.complaints, complaintText(Complaint.PartlyCompared({ runner: "go", compared: 56, due: 57 })))
    }))

  it.effect("holds Lean to the spec, also when all agree with it", () =>
    Effect.gen(function* () {
      const got = yield* attempt([runner("go", "none")], { mode: { ...numbers, laws: (n) => (n > 20 ? ["the rule"] : []) } })
      assert.include(got.failures, "WRONG (lean breaks the rule): number 21")
      assert.include(got.failures, "smaller (lean breaks the rule): number 21")
      assert.include(got.complaints, "19 cases with a wrong answer")
    }))

  it.effect("lets a runner sit out a batch, but not every one", () =>
    Effect.gen(function* () {
      const go = runner("go", "none")
      const from = (n: number): Runner<number> => ({ ...go, asks: { ...go.asks, question: (like) => (like < n ? Option.none() : go.asks.question(like)) } })
      const half = yield* attempt([from(20)], { settings: { batch: 20 } })
      assert.isTrue(half.green)
      const never = yield* attempt([from(1000)])
      assert.deepStrictEqual(never.complaints, ["go was never compared"])
    }))

  it.effect("sees a mistake again that depends on the place in the batch", () =>
    Effect.gen(function* () {
      const everyway: Mode<number> = { ...numbers, again: (n) => [0, n], smaller: () => [] }
      const got = yield* attempt([runner("go", "wrong on 7")], { mode: everyway })
      assert.include(got.failures, "WRONG (go accepts): number 7")
      assert.notInclude(got.failures, "not alone")
    }))

  it.effect("makes a wrong case smaller, which fails in the same way", () =>
    Effect.gen(function* () {
      // Every odd number from 21 on is wrong; 7, which is smaller, is wrong for another runner.
      const got = yield* attempt([runner("go", "wrong above 20"), runner("rust", "wrong on 7")], { settings: { count: 100, batch: 100 } })
      assert.include(got.failures, "WRONG (go accepts): number 23")
      assert.include(got.failures, "smaller (go accepts): number 21")
      assert.notInclude(got.failures, "smaller (go accepts): number 7")
      assert.include(got.complaints, "41 cases with a wrong answer")
    }))

  it.effect("names every file that isn't there before it runs anything", () =>
    Effect.gen(function* () {
      const got = yield* attempt([{ ...runner("go", "none"), files: ["/nowhere/go", "/bin/sh", "/nowhere/lib"] }])
      assert.isTrue(Result.isFailure(got.end) && Predicate.isTagged(got.end.failure, "MissingFiles"))
      assert.include(`${got.end}`, "/nowhere/go, /nowhere/lib")
      const ran = yield* isThere(`${got.dir}/cases-0`)
      assert.isFalse(ran)
    }))

  it.effect("stops when the system can't run a program, which is no finding about a case", () =>
    Effect.gen(function* () {
      // It is there, but it can't be executed.
      const file = `${yield* temporary}/program`
      yield* write(file, "text")
      const got = yield* attempt([{ ...runner("go", "none"), files: [file], program: { program: file, args: [] } }])
      assert.isTrue(Result.isFailure(got.end) && Predicate.isTagged(got.end.failure, "CannotStart"))
      assert.strictEqual(got.failures, "")
    }))

  it.effect("catches a runner that is built again meanwhile", () =>
    Effect.gen(function* () {
      const file = `${yield* temporary}/program`
      yield* write(file, "old")
      const rebuilds: Runner<number> = { ...runner("go", "none"), files: [file], program: { program: "/bin/sh", args: ["-c", `echo another > "${file}"; awk '{ print ($1 % 2 == 0) ? "ok" : "no" }' "$1"`, "fake"] } }
      const got = yield* attempt([rebuilds])
      assert.include(got.failures, "CHANGED: go")
      assert.deepStrictEqual(got.complaints, ["1 findings"])
    }))

  it.effect("ends with an error when the disk is full", () =>
    Effect.gen(function* () {
      const fs = yield* FileSystem.FileSystem
      const full = PlatformError.systemError({ _tag: "Unknown", module: "FileSystem", method: "writeFile", description: "ENOSPC: no space left on device" })
      const on = (name: string) =>
        FileSystem.FileSystem.of({
          ...fs,
          writeFileString: (path, text, options) => (String.endsWith(name)(path) && text !== "" ? Effect.fail(full) : fs.writeFileString(path, text, options)),
        })
      const ends = yield* Effect.forEach(["cases-0", "failures.txt"], (name) => attempt([runner("go", "wrong on 7")]).pipe(Effect.provideService(FileSystem.FileSystem, on(name))), { concurrency: 1 })
      Array.forEach(ends, ({ end }) => assert.isTrue(Result.isFailure(end) && Predicate.isTagged(end.failure, "PlatformError")))
    }))
})

layer(services, { excludeTestServices: true })("no process stays behind", (it) => {
  const cases = Effect.gen(function* () {
    const dir = yield* temporary
    yield* write(`${dir}/cases`, "1\n2\n")
    return `${dir}/cases`
  })
  const limits = (time: Duration.Duration) => ({ time, outputBytes: 1000 })

  it.effect("after a time limit, also when it ignores SIGTERM", () =>
    Effect.gen(function* () {
      const file = yield* cases
      const end = yield* Effect.result(run(command("ignores SIGTERM and hangs", file), limits(Duration.seconds(1))))
      const isHung = Result.isFailure(end) && Predicate.isTagged(end.failure, "RunFailed") && Failure.guards.Hung(end.failure.failure)
      assert.isTrue(isHung)
      const pids = yield* pidsBeside(file)
      yield* bothAre(false, pids)
    }))

  it.effect("after a good end", () =>
    Effect.gen(function* () {
      const file = yield* cases
      const output = yield* run(command("leaves a child", file), limits(Duration.seconds(20)))
      assert.strictEqual(output, "no\nok\n")
      const pids = yield* pidsBeside(file)
      yield* bothAre(false, pids)
    }))

  it.effect("after an interruption, which also gives the folder back", () =>
    Effect.gen(function* () {
      const dir = yield* temporary
      const fiber = yield* Effect.forkChild(holding(dir)(fuzz(numbers, { judge: lean(), others: [runner("go", "ignores SIGTERM and hangs")] }, settings)))
      const pids = yield* waitForPids(`${dir}/cases-0`)
      yield* bothAre(true, pids)
      const held = yield* isThere(`${dir}/.running`)
      yield* Fiber.interrupt(fiber)
      yield* bothAre(false, pids)
      const stillHeld = yield* isThere(`${dir}/.running`)
      assert.deepStrictEqual([held, stillHeld], [true, false])
    }))

  Array.forEach(["SIGINT", "SIGTERM"] as const, (signal) =>
    it.effect(`after ${signal} to the program itself`, () =>
      Effect.gen(function* () {
        const dir = yield* temporary
        const main = yield* ChildProcess.make(process.execPath, [`${import.meta.dirname}/hanging-main.ts`, dir], { stdin: "ignore", stdout: "ignore", stderr: "ignore" })
        const pids = yield* waitForPids(`${dir}/cases-0`)
        yield* bothAre(true, pids)
        // To the program alone, not to its group.
        yield* Effect.sync(() => process.kill(main.pid, signal))
        const code = yield* main.exitCode
        assert.strictEqual(code, 130)
        yield* bothAre(false, pids)
      })))
})

layer(services, { excludeTestServices: true })("the folder", (it) => {
  it.effect("is for one run at a time", () =>
    Effect.gen(function* () {
      const dir = yield* temporary
      const second = yield* holding(dir)(Effect.result(holding(dir)(Effect.void)))
      assert.isTrue(Result.isFailure(second) && Predicate.isTagged(second.failure, "FolderInUse"))
      yield* holding(dir)(Effect.void)
    }))

  /** Other processes as the test wants them: 1234 is alive, or no process but this one is. */
  const with1234 = (alive: boolean) => Layer.succeed(Processes, { self: 4321, isAlive: (pid) => Effect.succeed(alive && pid === 1234) })
  const marks: ReadonlyArray<readonly [string, string, boolean, boolean]> = [
    ["a run that is alive", "1234", true, false],
    ["a run that was killed", "1234", false, true],
    ["nobody we can name, as another run may be writing it now", "", false, false],
    ["nobody we can name: no pid", "-1", false, false],
  ]
  Array.forEach(marks, ([whose, mark, alive, free]) =>
    it.effect(`is ${free ? "taken over" : "left alone"} when it is marked by ${whose}`, () =>
      Effect.gen(function* () {
        const dir = yield* temporary
        yield* write(`${dir}/.running`, mark)
        const processes = yield* Layer.build(with1234(alive))
        const inside = yield* holding(dir)(read(`${dir}/.running`)).pipe(Effect.provide(processes), Effect.result)
        assert.deepStrictEqual(Result.isSuccess(inside), free)
        // While it is held, the mark is ours.
        if (Result.isSuccess(inside)) assert.strictEqual(inside.success, "4321")
      })))

  it.effect("knows real processes", () =>
    Effect.gen(function* () {
      const processes = yield* Processes
      const ended = yield* run({ program: "/bin/sh", args: ["-c", "echo $$"] }, { time: Duration.seconds(20), outputBytes: 1000 })
      const pids = Array.appendAll([processes.self, 1], Array.getSomes([Number.parse(String.trim(ended))]))
      const alive = yield* Effect.forEach(pids, processes.isAlive, { concurrency: 1 })
      // Process 1 is another user's: the system says so, and that is an answer.
      assert.deepStrictEqual(alive, [true, true, false])
    }))
})

it("every fault is tried above", () => {
  const elsewhere: ReadonlyArray<Fault> = ["none", "wrong above 20", "wrong on 107", "leaves a child"]
  assert.deepStrictEqual(Array.difference(FAULTS, Array.appendAll(Array.map(CAUGHT, ([fault]) => fault), elsewhere)), [])
})
