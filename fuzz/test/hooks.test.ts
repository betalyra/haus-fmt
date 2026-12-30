/** What a mode may ask of the core besides plain comparing (`apart`, `compare`, `askAgain`, `coverage`, made cases), with the fake runners. */
import * as NodeServices from "@effect/platform-node/NodeServices"
import { assert, layer } from "@effect/vitest"
import { Array, Effect, FileSystem, Iterable, Layer, Option, Predicate, Record, Result, Stream } from "effect"
import { Answer } from "../src/core/answer.ts"
import { Comparison } from "../src/core/judge.ts"
import { NotGreen } from "../src/run/errors.ts"
import { Findings } from "../src/run/findings.ts"
import { fuzz, type Mode } from "../src/run/fuzz.ts"
import { Processes } from "../src/run/processes.ts"
import type { Runner } from "../src/run/runner.ts"
import { lean, numbers, runner, settings } from "./fakes.ts"

const attempt = Effect.fn("attempt")(function* (mode: Mode<number>, go: Runner<number>, made?: ReadonlyArray<number>) {
  const fs = yield* FileSystem.FileSystem
  const dir = yield* fs.makeTempDirectoryScoped({ prefix: "haus-fuzz-" })
  const context = yield* Layer.build(Findings.layer(dir))
  const cases = made === undefined ? undefined : { count: made.length, cases: Stream.fromIterable(made) }
  const end = yield* fuzz(mode, { judge: lean(), others: [go] }, settings, cases).pipe(Effect.provide(context), Effect.result)
  const failures = yield* fs.readFileString(`${dir}/failures.txt`)
  return { failures, complaints: Result.match(end, { onSuccess: () => [], onFailure: (e) => (Predicate.isTagged(e, "NotGreen") ? NotGreen.make(e).complaints : ["it stopped"]) }) }
})

layer(Layer.merge(NodeServices.layer, Processes.layerNode), { excludeTestServices: true })("a mode", (it) => {
  it.effect("decides what a difference is, and what it counts apart", () =>
    Effect.gen(function* () {
      const beyond = yield* attempt({ ...numbers, compare: () => Comparison.Beyond({ why: "something" }) }, runner("go", "wrong on 7"))
      assert.deepStrictEqual(beyond, { failures: "", complaints: [] })
      const wrong = yield* attempt({ ...numbers, compare: (n) => (n === 8 ? Comparison.Wrong({ kind: "another place" }) : Comparison.Right()) }, runner("go", "none"))
      assert.include(wrong.failures, "WRONG (go another place): number 8")
      // It has no say on a line that isn't an answer.
      const bad = yield* attempt({ ...numbers, compare: () => Comparison.Right() }, runner("go", "error text on 7"))
      assert.include(bad.failures, "WRONG (go bad output): number 7")
    }))

  it.effect("keeps cases apart, so that a runner can sit some out", () =>
    Effect.gen(function* () {
      const go = runner("go", "none")
      const onlyEven: Runner<number> = { ...go, asks: { ...go.asks, question: (like) => (like % 2 === 0 ? go.asks.question(like) : Option.none()) } }
      const apart = yield* attempt({ ...numbers, apart: (n) => `${n % 2}` }, onlyEven)
      assert.deepStrictEqual(apart.complaints, [])
      const wrong = yield* attempt({ ...numbers, apart: (n) => `${n % 2}` }, runner("go", "wrong on 7"))
      assert.include(wrong.failures, "WRONG (go accepts): number 7")
    }))

  it.effect("asks again because of what a runner said", () =>
    Effect.gen(function* () {
      // 7 is asked again as 107, where this one is wrong.
      const mode: Mode<number> = {
        ...numbers,
        askAgain: (asked) => {
          const again = Array.flatMap(asked, ([n, row]) => (n === 7 && Array.every(row.others, (o) => Answer.$is("Rejected")(o.answer)) ? [107] : []))
          return Array.isArrayNonEmpty(again) ? [again] : []
        },
      }
      const got = yield* attempt(mode, runner("go", "wrong on 107"))
      assert.include(got.failures, "WRONG (go accepts): number 107")
      const right = yield* attempt(mode, runner("go", "none"))
      assert.deepStrictEqual(right.complaints, [])
    }))

  it.effect("must reach its rows", () =>
    Effect.gen(function* () {
      const rows = (wanted: string): Mode<number> => ({ ...numbers, coverage: { rows: (n) => [`row ${n % 3}`], gaps: (hits, runners) => (Record.has(hits, wanted) ? [] : [`${Array.join(runners, ", ")} never reached ${wanted}`]) } })
      const reached = yield* attempt(rows("row 2"), runner("go", "none"))
      assert.deepStrictEqual(reached.complaints, [])
      const missed = yield* attempt(rows("row 3"), runner("go", "none"))
      assert.deepStrictEqual(missed.complaints, ["go never reached row 3"])
    }))

  it.effect("draws no more cases than it asks about", () =>
    Effect.gen(function* () {
      const drawn: Array<number> = []
      const random = () => Iterable.map(Iterable.range(0), (n) => {
        drawn.push(n)
        return n
      })
      const got = yield* attempt({ ...numbers, random }, runner("go", "none"))
      assert.deepStrictEqual(got.complaints, [])
      assert.isAtMost(drawn.length, settings.count + settings.batch)
    }))

  it.effect("may have its random cases made for it, and none may be lost", () =>
    Effect.gen(function* () {
      const green = yield* attempt({ ...numbers, random: () => [] }, runner("go", "none"), [1, 2, 3])
      assert.deepStrictEqual(green.complaints, [])
      const lost = yield* attempt({ ...numbers, random: () => [1] }, runner("go", "none"))
      assert.include(lost.complaints, "1 cases instead of 40")
    }))
})
