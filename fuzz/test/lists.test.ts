/** What a run with a complete list is held to, and the limit on memory, with real processes. */
import * as NodeServices from "@effect/platform-node/NodeServices"
import { assert, layer } from "@effect/vitest"
import { Array, Duration, Effect, FileSystem, Layer, Option, Predicate, Result } from "effect"
import { Answer } from "../src/core/answer.ts"
import { covering, spec } from "../src/coverage/spec.ts"
import { Gap, gapText } from "../src/coverage/tally.ts"
import { ruleLists } from "../src/modes/rule-lists.ts"
import { schemaLists } from "../src/modes/schema-lists.ts"
import { always, onlyJudge } from "../src/programs.ts"
import { NotGreen } from "../src/run/errors.ts"
import { Findings } from "../src/run/findings.ts"
import { fuzz, type Mode } from "../src/run/fuzz.ts"
import { Input } from "../src/run/input.ts"
import { memoryLimit } from "../src/run/memory.ts"
import { run } from "../src/run/process.ts"
import { Processes } from "../src/run/processes.ts"
import type { Runner } from "../src/run/runner.ts"
import { numbers, runner, settings } from "./fakes.ts"

const services = Layer.merge(NodeServices.layer, Processes.layerNode)
const temporary = Effect.flatMap(FileSystem.FileSystem, (fs) => fs.makeTempDirectoryScoped({ prefix: "haus-fuzz-" }))

const attempt = Effect.fn("attempt")(function* (mode: Mode<number>, runners: { readonly lean: Runner<number>; readonly go: Runner<number> }) {
  const dir = yield* temporary
  const context = yield* Layer.build(Findings.layer(dir))
  const end = yield* fuzz(mode, { judge: onlyJudge(runners.lean), others: [runners.go] }, { ...settings, count: 3 }).pipe(Effect.provide(context), Effect.result)
  const fs = yield* FileSystem.FileSystem
  const failures = yield* fs.readFileString(`${dir}/failures.txt`)
  const complaints = Result.match(end, { onSuccess: () => [], onFailure: (e) => (Predicate.isTagged(e, "NotGreen") ? NotGreen.make(e).complaints : ["it stopped"]) })
  return { complaints, failures }
})

layer(services, { excludeTestServices: true })("a run with a complete list", (it) => {
  const good = { lean: runner("lean", "none"), go: runner("go", "none") }

  it.effect("is red when the list misses a row of its table", () =>
    Effect.gen(function* () {
      const covers = (rows: ReadonlyArray<string>): Mode<number> => ({
        ...numbers,
        listed: [2, 4],
        coverage: { rows: (n, { judge }) => (Answer.$is("Accepted")(judge) ? [`${n}`] : []), gaps: (hits) => Array.map(Array.filter(rows, (row) => hits[row] === undefined), (row) => gapText(Gap.NeverHit({ row }))) },
      })
      const all = yield* attempt(covers(["2", "4"]), good)
      assert.deepStrictEqual(all, { complaints: [], failures: "" })
      const less = yield* attempt(covers(["2", "3", "5"]), good)
      assert.deepStrictEqual(less.complaints, ["never reached: 3", "never reached: 5"])
    }))

  it.effect("doesn't count a known difference, and complains when it is gone", () =>
    Effect.gen(function* () {
      /** Even or `not-even`; go says `odd` for 7. */
      const says = (name: string, code: string): Runner<number> => ({
        ...runner(name, "none"),
        program: { program: "/bin/sh", args: ["-c", `awk '$1 % 2 == 0 { print "ok"; next } $1 == 7 { print "${code}"; next } { print "not-even" }' "$1"`, "fake"] },
        asks: always(Input.Lines({ line: (n: number) => `${n}` }), {
          args: (path) => Array.of(path),
          read: (line) => Option.some(line === "ok" ? Answer.Accepted({ result: {} }) : Answer.Rejected({ error: Option.some({ code: line, line: 0, column: 0 }) })),
        }),
      })
      const mode: Mode<number> = { ...numbers, listed: [7], smaller: () => [], known: [{ example: "7", why: "a test", runners: ["go", "rust"], codes: { judge: "not-even", says: "odd" }, like: (n) => n === 7 }] }
      const known = yield* attempt(mode, { lean: says("lean", "not-even"), go: says("go", "odd") })
      assert.deepStrictEqual(known, { complaints: [], failures: "" })
      const another = yield* attempt(mode, { lean: says("lean", "not-even"), go: says("go", "strange") })
      assert.include(another.failures, "WRONG (go another code): number 7")
      const repaired = yield* attempt(mode, { lean: says("lean", "not-even"), go: says("go", "not-even") })
      assert.deepStrictEqual(repaired.complaints, ["no longer a difference, so take it out of the known ones: 7: go"])
      // Without the list nobody has looked.
      const random = yield* attempt({ ...mode, listed: [] }, { lean: says("lean", "not-even"), go: says("go", "not-even") })
      assert.deepStrictEqual(random.complaints, [])
    }))

  it.effect("stops a program that takes too much memory", () =>
    Effect.gen(function* () {
      const memory = yield* memoryLimit(200)
      const limits = { time: Duration.seconds(20), outputBytes: 1000, memory }
      const hungry = "const held = []; setInterval(() => held.push(Buffer.alloc(20_000_000, 1)), 5)"
      // The program that is hungry is a child of the one that was started.
      const end = yield* Effect.result(run({ program: "/bin/sh", args: ["-c", `"$0" -e "$1"; true`, process.execPath, hungry] }, limits))
      assert.isTrue(Result.isFailure(end) && Predicate.isTagged(end.failure, "RunFailed") && end.failure.failure._tag === "TooMuchMemory")
      const modest = yield* run({ program: process.execPath, args: ["-e", "setTimeout(() => console.log(1), 200)"] }, limits)
      assert.strictEqual(modest, "1\n")
    }))

  it.effect("has a definition of the grammar for every row, and says what is missing", () =>
    Effect.gen(function* () {
      const known = yield* spec
      const { gaps } = covering<string>(known, "schema", () => Option.none())
      const missing = gaps({}, [])
      assert.includeMembers([...missing], ["never reached: typedef", "never reached: package_module", "never reached: major"])
      assert.notInclude(missing, "never reached: code: codec-unreachable")
    }))

  it.effect("has as many cases as are written here: another number is another list", () =>
    Effect.gen(function* () {
      const [schemas, rules] = yield* Effect.all([schemaLists(true), ruleLists(true)], { concurrency: 1 })
      assert.deepStrictEqual([schemas.listed.length, rules.listed.length], [18155, 12315])
      const [less, none] = yield* Effect.all([schemaLists(false), ruleLists(false)], { concurrency: 1 })
      assert.deepStrictEqual([less.listed.length, none.listed.length, less.coverage, none.coverage], [0, 0, undefined, undefined])
    }))
})
