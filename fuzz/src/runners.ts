/**
 * The parsers under test. Each gets a directory of cases (00000.haus, …) and
 * returns one result per case. TypeScript runs in this process; the others
 * are the binaries built by build.sh.
 */
import { mkdirSync, rmSync, writeFileSync } from "node:fs"
import { join } from "node:path"
import { canonical, errorCode, HausSyntaxError, parseAll, parseStream } from "../../typescript/packages/haus/dist/index.js"
import { runProgram, timeoutFor } from "./spawn.ts"

/** An error has the error code of spec §17 when its runner reports codes (`code` undefined otherwise). */
export type Result =
  | { readonly ok: true; readonly json: string }
  | { readonly ok: false; readonly line: number; readonly column: number; readonly reason: string; readonly code?: string }

export interface Runner {
  readonly name: string
  run(dir: string, cases: readonly Uint8Array[]): Result[]
}

/**
 * How a separate program prints an error: `err LINE COLUMN REASON`, or with
 * `codes`, `err LINE COLUMN CODE REASON` (the code of spec §17). A binding
 * that reports codes sets it, and its codes are then compared with the
 * other runners' (main.ts).
 */
export interface Format {
  readonly codes?: boolean
}

const root = new URL("../..", import.meta.url).pathname
/** The Go runner (fuzz/go): every fuzzer's modes in one program. */
export const GO = join(root, "fuzz/.build/go-runner")
/** The Swift runner (fuzz/swift-runner): the parser, stream reader, canonical form and formatters. */
export const SWIFT = join(root, "fuzz/.build/swift-runner")
/** The JVM runner (fuzz/jvm, installed by Gradle into fuzz/.build/jvm-runner): the parser's, formatter's, JSON and std/time fuzzers' modes. */
export const JVM = join(root, "fuzz/.build/jvm-runner/bin/jvm-runner")
/** The Zig runner (zig/test/fuzz_runner.zig, built by `zig build fuzz-runner`): the parser, stream reader, canonical form, formatter and writers. */
export const ZIG = join(root, "zig/zig-out/bin/zig-runner")
/** The OCaml runner (ocaml/fuzz/runner.ml, a clean-room test implementation built by dune): the parser, stream reader, canonical form, formatter and writers. */
export const OCAML = join(root, "ocaml/_build/default/fuzz/runner.exe")
/** The Blood runner (blood/fuzz, built by `blood build haus.fuzz.main`): the parser, stream reader, canonical form, formatter and writers. */
export const BLOOD = join(root, "fuzz/.build/blood-runner")

/** JSON with object keys sorted, so field order doesn't matter. */
export function normalize(json: string): string {
  const sort = (x: unknown): unknown =>
    Array.isArray(x) ? x.map(sort)
    : x !== null && typeof x === "object" ? Object.fromEntries(Object.entries(x).sort(([a], [b]) => (a < b ? -1 : a > b ? 1 : 0)).map(([k, v]) => [k, sort(v)]))
    : x
  return JSON.stringify(sort(JSON.parse(json)))
}

function parseLine(line: string, format: Format): Result {
  if (line.startsWith("ok ")) return { ok: true, json: normalize(line.slice(3)) }
  if (format.codes) {
    const m = /^err (\d+) (\d+) ([a-z0-9-]+) ?(.*)$/s.exec(line)
    if (!m) throw new Error(`unexpected runner output (expected err LINE COLUMN CODE REASON): ${line.slice(0, 200)}`)
    return { ok: false, line: Number(m[1]), column: Number(m[2]), code: m[3]!, reason: m[4]! }
  }
  const m = /^err (\d+) (\d+) ?(.*)$/s.exec(line)
  if (!m) throw new Error(`unexpected runner output: ${line.slice(0, 200)}`)
  return { ok: false, line: Number(m[1]), column: Number(m[2]), reason: m[3]! }
}

/** How long a runner may take for a batch of cases, and for one case, before
 * it counts as hung: a hang is then reported, with its case, like a crash. */
const BATCH_TIMEOUT = 300_000
const CASE_TIMEOUT = 20_000

/** A runner that is a separate program: `program [...args] DIR N`. */
function external(name: string, program: string, args: readonly string[] = [], format: Format = {}): Runner {
  return {
    name,
    run(dir, cases) {
      const p = runProgram(name, program, [...args, dir, String(cases.length)], timeoutFor(cases.length, BATCH_TIMEOUT))
      // A crash or a hang is a finding: run the cases one by one to see which one it is.
      if (p.hung) console.error(`${name}: running the ${cases.length} cases one by one`)
      if (p.status !== 0) {
        const alone = cases.map((c) => this.runOne(dir, c))
        // Each passes alone: the failure needs the batch, and is reported at its first case.
        return alone.some((r) => !r.ok && r.line < 0) ? alone : [{ ok: false, line: -1, column: -1, reason: `CRASH only in a batch of ${cases.length} cases: ${(p.stderr || String(p.signal)).trim().slice(0, 200)}` }, ...alone.slice(1)]
      }
      const lines = p.stdout.split("\n").filter((l) => l !== "")
      if (lines.length !== cases.length) throw new Error(`${name}: ${lines.length} results for ${cases.length} cases`)
      return lines.map((l) => {
        try {
          return parseLine(l, format)
        } catch (e) {
          throw new Error(`${name}: ${(e as Error).message}`)
        }
      })
    },
    runOne(dir: string, bytes: Uint8Array): Result {
      const single = `${dir}-single`
      rmSync(single, { recursive: true, force: true })
      mkdirSync(single, { recursive: true })
      writeFileSync(join(single, "00000.haus"), bytes)
      const p = runProgram(name, program, [...args, single, "1"], CASE_TIMEOUT)
      if (p.hung) return { ok: false, line: -1, column: -1, reason: `HANG: no answer within ${CASE_TIMEOUT / 1000} s` }
      if (p.status !== 0) return { ok: false, line: -1, column: -1, reason: `CRASH: ${(p.stderr || String(p.signal)).trim().split("\n").slice(0, 3).join(" ")}` }
      return parseLine(p.stdout.trim(), format)
    },
  } as Runner & { runOne(dir: string, bytes: Uint8Array): Result }
}

/** The suite's JSON encoding (test-suite/README.md). */
function suiteJson(v: any): unknown {
  switch (v.kind) {
    case "string": return v.value
    case "number": return { num: v.text }
    case "bytes": return { bytes: Buffer.from(v.bytes).toString("hex") }
    case "array": return v.items.map(suiteJson)
    case "record": return { rec: Object.fromEntries([...v.fields].map(([k, x]: [string, unknown]) => [k, suiteJson(x)])) }
    case "variant": return v.args.length ? { tag: v.tag, args: v.args.map(suiteJson) } : { tag: v.tag }
  }
}

const utf8 = new TextDecoder("utf-8", { fatal: true, ignoreBOM: true })

class InvalidUtf8 extends Error {}
/** The text of `bytes`; what the decoder throws isn't mistaken for a mistake of the parser. */
const decoded = (bytes: Uint8Array): string => {
  try {
    return utf8.decode(bytes)
  } catch {
    throw new InvalidUtf8()
  }
}

/** Runs `parse` and turns its outcome into a result; an error that isn't haus's own is a crash. */
function result(parse: () => unknown[], encode: (v: any) => unknown = suiteJson): Result {
  try {
    return { ok: true, json: normalize(JSON.stringify(parse().map(encode))) }
  } catch (e) {
    if (e instanceof HausSyntaxError) return { ok: false, line: e.line, column: e.column, reason: e.reason, code: e.code }
    if (e instanceof InvalidUtf8 || errorCode(e) === "invalid-utf8") return { ok: false, line: 0, column: 0, reason: "invalid UTF-8", code: "invalid-utf8" }
    return { ok: false, line: -1, column: -1, reason: `CRASH: ${e}` }
  }
}

const typescript: Runner = {
  name: "typescript",
  run: (_dir, cases) => cases.map((bytes) => result(() => parseAll(decoded(bytes)))),
}

/**
 * The chunks of case `i`, the same in every runner: chunk k has size
 * SIZES[(i + k) % 7], so cuts fall inside escapes, comments and UTF-8 sequences.
 */
export function chunks(bytes: Uint8Array, i: number): Uint8Array[] {
  const SIZES = [1, 2, 3, 5, 8, 13, 64]
  const out: Uint8Array[] = []
  for (let at = 0, k = 0; at < bytes.length; k++) {
    const end = Math.min(bytes.length, at + SIZES[(i + k) % 7]!)
    out.push(bytes.subarray(at, end))
    at = end
  }
  return out
}

/** `parseStream` on the chunks of case `i` (ts-runner.ts `--stream`: it is asynchronous, so it runs as a program of its own). */
export async function typescriptStreamed(bytes: Uint8Array, i: number): Promise<Result> {
  const values: unknown[] = []
  let failure: { readonly error: unknown } | undefined
  try {
    for await (const v of parseStream(ReadableStream.from(chunks(bytes, i)))) values.push(v)
  } catch (error) {
    failure = { error }
  }
  return result(() => {
    if (failure !== undefined) throw failure.error
    return values
  })
}

export const runners: readonly Runner[] = [
  external("lean", join(root, "spec/lean/.lake/build/bin/haus-ref"), ["--batch"], { codes: true }),
  external("rust", join(root, "rust/target/release/examples/fuzz_runner"), [], { codes: true }),
  external("roc", join(root, "fuzz/.build/roc-runner"), [], { codes: true }),
  typescript,
  external("python", join(root, "python/.venv/bin/python"), [join(root, "python/fuzz/runner.py")], { codes: true }),
  external("go", GO, [], { codes: true }),
  external("swift", SWIFT, [], { codes: true }),
  external("jvm", JVM, [], { codes: true }),
  // The stream readers, on the same inputs in chunks: they must give what parsing the whole input gives.
  external("rust-stream", join(root, "rust/target/release/examples/fuzz_runner"), ["--stream"], { codes: true }),
  external("roc-stream", join(root, "fuzz/.build/roc-runner"), ["--stream"], { codes: true }),
  external("ts-stream", process.execPath, [join(root, "fuzz/src/ts-runner.ts"), "--stream"], { codes: true }),
  external("python-stream", join(root, "python/.venv/bin/python"), [join(root, "python/fuzz/runner.py"), "--stream"], { codes: true }),
  external("go-stream", GO, ["--stream"], { codes: true }),
  external("swift-stream", SWIFT, ["--stream"], { codes: true }),
  external("jvm-stream", JVM, ["--stream"], { codes: true }),
  external("zig", ZIG, [], { codes: true }),
  external("zig-stream", ZIG, ["--stream"], { codes: true }),
  external("ocaml", OCAML, [], { codes: true }),
  external("ocaml-stream", OCAML, ["--stream"], { codes: true }),
  external("blood", BLOOD, [], { codes: true }),
  external("blood-stream", BLOOD, ["--stream"], { codes: true }),
]

/**
 * The canonical form (spec §12) of every value, by each binding: the same
 * inputs must give the same text everywhere (`main.ts --canonical`).
 */
export const canonicalRunners: readonly Runner[] = [
  external("lean", join(root, "spec/lean/.lake/build/bin/haus-ref"), ["--canonical-batch"], { codes: true }),
  external("rust", join(root, "rust/target/release/examples/fuzz_runner"), ["--canonical"], { codes: true }),
  external("roc", join(root, "fuzz/.build/roc-runner"), ["--canonical"], { codes: true }),
  { name: "typescript", run: (_dir, cases) => cases.map((bytes) => result(() => parseAll(decoded(bytes)), canonical)) },
  external("python", join(root, "python/.venv/bin/python"), [join(root, "python/fuzz/runner.py"), "--canonical"], { codes: true }),
  external("go", GO, ["--canonical"], { codes: true }),
  external("swift", SWIFT, ["--canonical"], { codes: true }),
  external("jvm", JVM, ["--canonical"], { codes: true }),
  external("zig", ZIG, ["--canonical"], { codes: true }),
  external("ocaml", OCAML, ["--canonical"], { codes: true }),
  external("blood", BLOOD, ["--canonical"], { codes: true }),
]

/** The runners in use: the parsers, or with `--canonical` the canonical forms. */
let active: readonly Runner[] = runners
export const useCanonical = () => {
  active = canonicalRunners
}
export const activeRunners = () => active
/** Only the named runners (`--runners lean,go`; a parser's name selects its stream reader too). */
export const selectRunners = (names: readonly string[]) => {
  const of = (n: string) => active.filter((r) => r.name === n || r.name === `${n}-stream` || (n === "typescript" && r.name === "ts-stream"))
  const unknown = names.filter((n) => of(n).length === 0)
  if (unknown.length > 0) throw new Error(`unknown runner ${unknown.join(", ")} (${active.map((r) => r.name).join(", ")})`)
  active = active.filter((r) => names.some((n) => r.name === n || r.name === `${n}-stream` || (n === "typescript" && r.name === "ts-stream")))
}

/** Writes the cases to `dir` and runs every runner in use on them: results[case][runner]. */
export function runAll(dir: string, cases: readonly Uint8Array[]): Result[][] {
  rmSync(dir, { recursive: true, force: true })
  mkdirSync(dir, { recursive: true })
  cases.forEach((c, i) => writeFileSync(join(dir, `${String(i).padStart(5, "0")}.haus`), c))
  const byRunner = active.map((r) => r.run(dir, cases))
  return cases.map((_, i) => byRunner.map((rs) => rs[i]!))
}
