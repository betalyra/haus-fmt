/** Values built in code, imports and host strings: the same seed gives the old fuzzer's cases, who judges what, and what is never let through. Needs no runner. */
import * as NodeServices from "@effect/platform-node/NodeServices"
import { assert, describe, it, layer } from "@effect/vitest"
import { Array, Crypto, Effect, FileSystem, Formatter, Iterable, Option, Path, Record, String } from "effect"
import { Hex } from "effect/encoding"
import { buildCase, line, type Tree } from "../../src/build-gen.ts"
import { Rng } from "../../src/generate.ts"
import { importCase } from "../../src/imports-gen.ts"
import { DEFAULTS } from "../../src/limits-gen.ts"
import { Answer, Said } from "../src/core/answer.ts"
import { Comparison } from "../src/core/judge.ts"
import { about, aboutLean, builtAnswer } from "../src/api/built-lines.ts"
import { builtLists } from "../src/api/built-lists.ts"
import { BuiltCase, builtLine, builtMode, leanQuestion, rejected, wanted } from "../src/api/built.ts"
import { hostCases } from "../src/api/host-cases.ts"
import { importLists } from "../src/api/import-lists.ts"
import { importAnswer } from "../src/api/import-runners.ts"
import { type ImportCase, importMode, typesOf } from "../src/api/imports.ts"
import { KNOWN_BUILT, KNOWN_IMPORTS } from "../src/api/known.ts"
import { stringAnswer } from "../src/api/string-runners.ts"
import { leanLine, stringLine, stringMode, wanted as wantedString } from "../src/api/strings.ts"
import { type Batch, Input, writeCases } from "../src/run/input.ts"

/** SHA-256 of the old modes' cases at f12cb0c0, a line for each: 20,000 of `--build` and `--strings` as their runners get them, and 5000 trees of `--imports` as JSON. */
const OLD = [
  { seed: 7, build: "9a2a605ebc51aa0b3b24354df221900696ad974d1d1765299a337dc1370a119e", imports: "e5469bb5d1b9a10622678ec0b41688366ce9f8b9f1d8abf6fc07d9147471badf", strings: "276f5b337a59cd8735b6d15e2a0d7b9129895f5833058975ce9641722342e9dc" },
  { seed: 536646, build: "19c4f0d77bb7f52f67a0ea337d3ab171ce8aa83b38cc4844773c1a186c638107", imports: "3abfce088fce8083b70d44d8f2337838f871c2f80c76a9da603d19c09b90b366", strings: "874d3b9ff1228909bfff9c1ea0ccc646b858828e0769652a4445a83b724e94f9" },
] as const

const hash = Effect.fn("hash")(function* (lines: Iterable<string>) {
  const crypto = yield* Crypto.Crypto
  const digest = yield* crypto.digest("SHA-256", new TextEncoder().encode(Array.join(Array.map(Array.fromIterable(lines), (l) => `${l}\n`), "")))
  return Hex.encode(digest)
})

const built = builtMode([], Option.none())
const imports = importMode([], Option.none())
const strings = stringMode(false)

layer(NodeServices.layer)("the cases of", (test) => {
  Array.forEach(OLD, (old) => {
    test.effect(`build, seed ${old.seed}`, () =>
      Effect.gen(function* () {
        const now = yield* hash(Iterable.map(Iterable.take(built.random(old.seed, 1), 20_000), builtLine))
        assert.strictEqual(now, old.build)
      }))
    test.effect(`imports, seed ${old.seed}: the generator's trees, and the mode's are the same`, () =>
      Effect.gen(function* () {
        const rng = new Rng(old.seed)
        const trees = Array.makeBy(5000, () => importCase(rng))
        const now = yield* hash(Array.map(trees, (t) => Formatter.formatJson(t)))
        assert.strictEqual(now, old.imports)
        const mine = Array.fromIterable(Iterable.take(imports.random(old.seed, 1), 5000))
        assert.deepStrictEqual(Array.map(mine, (c) => [c.entry, c.rootDir, c.several, c.files.length]), Array.map(trees, (t) => [t.entry, t.rootDir, t.suspects > 1, t.files.length]))
      }))
    test.effect(`strings, seed ${old.seed}`, () =>
      Effect.gen(function* () {
        const now = yield* hash(Iterable.map(Iterable.take(strings.random(old.seed, 1), 20_000), stringLine))
        assert.strictEqual(now, old.strings)
      }))
  })

  test.effect("a tree of files is written with its folders, links and blanks, a new one each time", () =>
    Effect.scoped(Effect.gen(function* () {
      const fs = yield* FileSystem.FileSystem
      const { join } = yield* Path.Path
      const dir = yield* fs.makeTempDirectoryScoped({ prefix: "haus-fuzz-" })
      const input = Input.Trees<string>({
        entries: (c) => [{ path: "a/b.txt", text: c }, { path: "blank", spaces: 3 }, { path: "empty", folder: true }, { path: "a/l", link: "../blank" }],
        line: (c, folder) => `${c} ${folder}`,
      })
      const cases: Batch<string> = ["x", "y"]
      const write = Effect.andThen(writeCases(input, cases, join(dir, "cases")), fs.readFileString(join(dir, "cases")))
      const [one, two] = [yield* write, yield* write]
      assert.notStrictEqual(one, two)
      const [, folder = ""] = String.split(String.split(one, "\n")[1] ?? "", " ")
      const texts = yield* Effect.forEach(["a/b.txt", "a/l"], (path) => fs.readFileString(join(folder, path)), { concurrency: 1 })
      assert.deepStrictEqual(texts, ["y", "   "])
      const target = yield* fs.readLink(join(folder, "a/l"))
      assert.strictEqual(target, "../blank")
      const isThere = yield* fs.exists(join(folder, "empty"))
      assert.isTrue(isThere)
    })))
})

const isRight = Comparison.$is("Right")
const isBeyond = Comparison.$is("Beyond")
const isWrong = Comparison.$is("Wrong")
const isBad = Answer.$is("BadOutput")
const num = (text: string): Tree => ({ k: "n", text })
const tag = (name: string): Tree => ({ k: "v", tag: name, args: [] })
const plain = (tree: Tree): BuiltCase => BuiltCase.Plain({ kind: "", tree })
const accepted = (result: Record.ReadonlyRecord<string, string>): Said => Said.Accepted({ result })

describe("build", () => {
  const against = (c: BuiltCase, judge: Said, got: Said) => built.compare?.(c, judge, "go", got) ?? Comparison.Right()
  const HALF: Tree = { k: "s", s: "\ud800" }
  it("Lean is asked all that it can read, and nothing else", () => {
    const kindOf = (tree: Tree): string => Option.match(leanQuestion(plain(tree)), { onNone: () => "-", onSome: (q) => String.split(q, " ")[0] ?? "" })
    assert.deepStrictEqual(Array.map([num("1"), num("01"), num(" 1"), num("NaN"), HALF, tag("lower"), tag("\ud800")], kindOf), ["write", "write", "-", "-", "-", "json-read", "-"])
  })
  it("where it has no word, the value has a mistake, and the answers are counted apart", () => {
    const cases = Array.map(Array.fromIterable(Iterable.take(built.random(7, 1), 5000)), (c) => [Option.isNone(leanQuestion(c)), Option.isSome(wanted(c))] as const)
    assert.isTrue(Array.every(cases, ([isAlone, isKnown]) => !isAlone || isKnown))
    assert.isTrue(isBeyond(against(plain(HALF), rejected("cannot-encode"), rejected("cannot-encode"))))
    assert.isTrue(isWrong(against(plain(HALF), rejected("cannot-encode"), rejected("invalid-tag"))))
    assert.isTrue(isWrong(against(plain(HALF), rejected("cannot-encode"), accepted({}))))
  })
  it("of several mistakes another than Lean's is counted apart, and one that isn't there is wrong", () => {
    const two = plain({ k: "a", items: [num("01"), { k: "r", fields: [["a", num("1")], ["a", num("1")]] }] })
    assert.isTrue(isRight(against(two, rejected("duplicate-key"), rejected("duplicate-key"))))
    assert.isTrue(isBeyond(against(two, rejected("duplicate-key"), rejected("invalid-number"))))
    assert.isTrue(isWrong(against(two, rejected("duplicate-key"), rejected("cannot-encode"))))
    assert.isTrue(isWrong(against(plain(num("01")), rejected("invalid-number"), rejected("duplicate-key"))))
  })
  it("Lean must say what the value's mistakes and limits are", () => {
    assert.isEmpty(built.laws(plain(num("01")), rejected("invalid-number")))
    assert.isNotEmpty(built.laws(plain(num("01")), accepted({})))
    assert.isNotEmpty(built.laws(plain(num("1")), rejected("invalid-number")))
    // `0-` is a number and then something else, to a reader.
    assert.deepStrictEqual(aboutLean(plain(num("0-")), rejected("missing-comma")), rejected("invalid-number"))
    assert.deepStrictEqual(aboutLean(plain({ k: "a", items: [] }), rejected("missing-comma")), rejected("missing-comma"))
  })
  it("a compact text that Lean's writer can't read has to be the canonical form but for blanks", () => {
    const c = BuiltCase.Limited({ kind: "", tree: num("1"), parts: DEFAULTS, outer: DEFAULTS })
    const judge = accepted({ "canonical form": "[1,2]" })
    assert.isTrue(isBeyond(against(c, judge, accepted({ "canonical form": "[1,2]", "compact text": "[1, 2]" }))))
    assert.isTrue(isWrong(against(c, judge, accepted({ "canonical form": "[1,2]", "compact text": "[1, 3]" }))))
    assert.isTrue(isWrong(against(c, judge, accepted({ "canonical form": "[1,3]", "compact text": "[1, 2]" }))))
  })
  const HASH = String.repeat(64)("0")
  it("lines", () => {
    assert.deepStrictEqual(builtAnswer(`ok 31 ${HASH} 31`), Option.some(accepted({ "canonical form": "1", hash: HASH, "compact text": "1" })))
    assert.deepStrictEqual(builtAnswer("err $.a cannot-encode"), Option.some(rejected("cannot-encode", "$.a")))
    // A value that exists can be written, so this is never what Lean gives.
    assert.deepStrictEqual(builtAnswer(`ok !cannot-encode ${HASH} 31`), Option.some(accepted({ "canonical form": "!cannot-encode", hash: HASH, "compact text": "1" })))
    Array.forEach(["", "ok", "ok 3 x 31", `ok ff ${HASH} 31`, "crash x", "err", "err step-budget", "err $ step-budget", `ok 31 ${HASH}`, "error: cannot open file"], (l) => assert.deepStrictEqual(builtAnswer(l), Option.none(), l))
  })
  it("only a binding whose strings are texts may say that it can't be given one, and only then", () => {
    const [na, whole] = [Answer.SitsOut(), accepted({ "canonical form": "1", "compact text": "1" })]
    assert.deepStrictEqual(Array.map([about("rust")(plain(HALF), na), about("rust")(plain(num("1")), na), about("go")(plain(HALF), na)], isBad), [false, true, true])
    // Without a hash: Swift on Linux.
    assert.deepStrictEqual(Array.map(["swift", "go"], (name) => isBad(about(name)(plain(num("1")), whole))), [false, true])
  })
  it("smaller values are smaller", () => {
    const c = plain({ k: "a", items: [num("12"), { k: "r", fields: [["a", num("1")]] }] })
    const sizes = Array.map(built.smaller(c), (s) => builtLine(s).length)
    assert.isNotEmpty(sizes)
    assert.isTrue(Array.every(sizes, (n) => n < builtLine(c).length))
  })
  it("the lists: how many, each once", () => {
    const lines = Array.map([...builtLists, ...hostCases], builtLine)
    assert.strictEqual(lines.length, 10_631)
    // The same number is on two lists of numbers, and a short text is also a tag.
    assert.isAbove(Array.dedupe(lines).length, 10_000)
  })
  it("a changed value may go unnoticed, but one that contains itself may not, and none may crash", () => {
    const judged = (line: string, got: Said) => Option.map(Array.findFirst(hostCases, (c) => builtLine(c) === line), (c) => built.compare?.(c, Option.getOrThrow(wanted(c)), "typescript", got))
    const says = (code: string) => Said.Rejected({ error: Option.some({ code, line: 0, column: 0, path: "$" }) })
    const done = accepted({ outcome: "done" })
    assert.isTrue(Option.exists(judged("changed record longer itself canonical", done), (x) => x !== undefined && isBeyond(x)))
    assert.isTrue(Option.exists(judged("changed record longer itself canonical", says("value-changed")), (x) => x !== undefined && isBeyond(x)))
    assert.isTrue(Option.exists(judged("changed record longer itself canonical", says("crash")), (x) => x !== undefined && isWrong(x)))
    assert.isTrue(Option.exists(judged("changed record self itself canonical", done), (x) => x !== undefined && isWrong(x)))
  })
  it("no difference is known", () => assert.isEmpty(KNOWN_BUILT))
  it("the random cases are the generator's", () => {
    const rng = new Rng(3)
    assert.deepStrictEqual(Array.map(Array.fromIterable(Iterable.take(built.random(3, 1), 100)), builtLine), Array.makeBy(100, () => line(buildCase(rng))))
  })
})

describe("imports", () => {
  const files: ImportCase["files"] = [{ kind: "File", path: "x/a.schema.haus", text: "import ./b (B, C)\ntype Root = B\ntype A = C\n" }]
  const c: ImportCase = { kind: "", files, entry: "x/a.schema.haus", several: false }
  const against = (of: ImportCase, judge: Said, got: Said) => imports.compare?.(of, judge, "go", got) ?? Comparison.Right()
  const code = (name: string) => Said.Rejected({ error: Option.some({ code: name, line: 0, column: 0 }) })
  it("the entry file's types are read from its text, also through links", () => {
    const names = Option.some({ "own types": "A,Root", "imported types": "B,C" })
    assert.deepStrictEqual(typesOf(c), names)
    assert.deepStrictEqual(typesOf({ ...c, files: [...files, { kind: "Link", path: "l", target: "x" }, { kind: "Link", path: "x/m", target: "../l/a.schema.haus" }], entry: "l/m" }), names)
    assert.deepStrictEqual(typesOf({ ...c, files: [{ kind: "Link", path: "l", target: "l" }], entry: "l" }), Option.none())
  })
  it("Lean says whether it loads and with which packages; the names are counted apart", () => {
    const lean = accepted({ packages: "-" })
    const types = { "own types": "A,Root", "imported types": "B,C" }
    assert.isTrue(isBeyond(against(c, lean, accepted(types))))
    assert.isTrue(isBeyond(against(c, lean, accepted({ ...types, packages: "-" }))))
    assert.isTrue(isWrong(against(c, lean, accepted({ ...types, packages: "@acme/p@1.0.0" }))))
    assert.isTrue(isWrong(against(c, lean, accepted({ ...types, "own types": "A" }))))
    assert.isTrue(isWrong(against(c, lean, accepted({}))))
    assert.isTrue(isWrong(against(c, lean, code("import-cycle"))))
  })
  it("another code counts apart only where there may be several mistakes", () => {
    assert.isTrue(isRight(against(c, code("import-cycle"), code("import-cycle"))))
    assert.isTrue(isWrong(against(c, code("import-cycle"), code("import-not-found"))))
    assert.isTrue(isBeyond(against({ ...c, several: true }, code("import-cycle"), code("import-not-found"))))
    assert.isTrue(isWrong(against({ ...c, several: true }, code("import-cycle"), accepted({}))))
  })
  it("lines", () => {
    assert.deepStrictEqual(importAnswer("ok A,B -"), Option.some(accepted({ "own types": "A,B", "imported types": "-" })))
    assert.deepStrictEqual(importAnswer("err $ import-cycle"), Option.some(code("import-cycle")))
    Array.forEach(["ok", "ok A", "crash x", "err", "", "err step-budget", "ok A - - -", "skip x"], (l) => assert.deepStrictEqual(importAnswer(l), Option.none(), l))
  })
  it("the lists", () => {
    const counts = Record.map(Array.groupBy(importLists, (t) => t.kind), Array.length)
    assert.strictEqual(counts["every graph of three files"], 2192)
    assert.strictEqual(counts["every short path"], 1463)
    assert.isEmpty(KNOWN_IMPORTS)
  })
})

describe("strings", () => {
  const of = (kind: "P" | "F" | "S" | "J" | "W", text: string) => ({ kind, text, isListed: false })
  const at = (code: string, line = 0, column = 0) => Said.Rejected({ error: Option.some({ code, line, column }) })
  const against = (c: ReturnType<typeof of>, judge: Said, got: Said) => strings.compare?.(c, judge, "python", got) ?? Comparison.Right()
  it("half a character is refused at its place, whatever comes before", () => {
    assert.deepStrictEqual(wantedString(of("P", "]\n😀\ud800")), Option.some(at("invalid-utf8", 2, 2)))
    assert.deepStrictEqual(wantedString(of("P", "\ufeff\udc00")), Option.some(at("invalid-utf8", 1, 2)))
    assert.deepStrictEqual(wantedString(of("P", "😀")), Option.none())
    assert.deepStrictEqual(wantedString(of("W", "\ud800")), Option.some(accepted({ "as a string": "!cannot-encode", "as a key": "!cannot-encode", "as a tag": "!invalid-tag" })))
  })
  it("it is never counted as agreement with Lean, which isn't asked", () => {
    const c = of("P", "\ud800")
    assert.strictEqual(leanLine(c), leanLine(of("S", "")))
    assert.isTrue(isBeyond(against(c, at("invalid-utf8", 1, 1), at("invalid-utf8", 1, 1))))
    assert.isTrue(isWrong(against(c, at("invalid-utf8", 1, 1), at("expected-value", 1, 1))))
    // It may have no place, but no wrong one.
    assert.isTrue(isWrong(against(c, at("invalid-utf8", 1, 1), at("invalid-utf8", 1, 2))))
    assert.isTrue(isBeyond(against(of("J", "\ud800"), at("invalid-utf8", 1, 1), at("invalid-utf8"))))
  })
  it("places count for haus text, and for JSON where one is given", () => {
    assert.isTrue(isWrong(against(of("P", "]"), at("unexpected-closer", 1, 1), at("unexpected-closer", 1, 2))))
    assert.isTrue(isRight(against(of("J", "]"), at("json-syntax", 1, 1), at("json-syntax"))))
    assert.isTrue(isWrong(against(of("J", "]"), at("json-syntax", 1, 1), at("json-syntax", 1, 2))))
    assert.isTrue(isRight(against(of("S", "]"), at("schema-syntax"), at("schema-syntax", 1, 2))))
    assert.isTrue(isBeyond(against(of("S", "]"), at("schema-syntax"), at("unknown-type", 1, 2))))
    assert.isTrue(isWrong(against(of("S", "]"), at("schema-syntax"), accepted({}))))
  })
  it("lines", () => {
    assert.deepStrictEqual(stringAnswer("P")("ok 31,32"), Option.some(accepted({ "canonical forms": "1,2" })))
    assert.deepStrictEqual(stringAnswer("P")("ok -"), Option.some(accepted({ "canonical forms": "" })))
    assert.deepStrictEqual(stringAnswer("P")("err 1 2 invalid-utf8"), Option.some(at("invalid-utf8", 1, 2)))
    Array.forEach(["ok", "ok ff", "skip", "err", "crash x", "err 1 invalid-utf8", "err 1 2 step-budget"], (l) => assert.deepStrictEqual(stringAnswer("P")(l), Option.none(), l))
    assert.deepStrictEqual(stringAnswer("S")("ok"), Option.some(accepted({})))
    Array.forEach(["ok ok ok ok", "ok ok/ok/ok ok/ok/ok", "ok"], (l) => assert.deepStrictEqual(stringAnswer("W")(l), Option.none(), l))
  })
})
