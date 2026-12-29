/**
 * The TypeScript packages as programs of their own, called as the other bindings' runners are, for what takes no bytes.
 *
 *   node typescript.ts ROOT PACKAGE KIND FILE
 *
 * ROOT is the checkout whose packages are tested. PACKAGE: typescript or effect. KIND: `build`, `imports` or `strings`,
 * with a line of FILE for each case (./built.ts, ./imports.ts, ./strings.ts).
 */
// The two modules by themselves: the whole package takes a second longer to load.
import * as NodeRuntime from "@effect/platform-node/NodeRuntime"
import * as NodeServices from "@effect/platform-node/NodeServices"
import { Array, Console, Effect, FileSystem, Match, Order, Path, Record, Result, Stdio, String } from "effect"
import { Hex } from "effect/encoding"
import { fromUtf16Hex, fromWtf8Hex } from "../../../src/host-hex.ts"
import { reported } from "../values/program.ts"
import { attempting, effect, type Haus, type HausEffect, hostLine, refusal, Refused, typescript, Unusable, type Value } from "./host-typescript.ts"

const load = <A>(file: string, module: (url: string) => Promise<A>): Effect.Effect<A, Unusable> => Effect.tryPromise({ try: () => module(file), catch: (e) => Unusable.make({ message: `${file}: ${e}` }) })

const hex = (text: string): string => Hex.encode(new TextEncoder().encode(text))
const text = (of: string): Effect.Effect<string, Unusable> => Effect.fromResult(Result.mapBoth(Hex.decode(of), { onFailure: (e) => Unusable.make({ message: e.message }), onSuccess: (bytes) => new TextDecoder().decode(bytes) }))

type Line = (line: string) => Effect.Effect<string, Refused | Unusable>

/** The places of a schema file's errors are informative (spec §8). */
const errorLine = (kind: string, e: Refused): string => (kind === "imports" ? `err ${e.code}` : `err ${e.place} ${e.code}`)
/** What a writer gave, or `!CODE`. */
const orCode = (one: Effect.Effect<string, Refused | Unusable>): Effect.Effect<string, Unusable> => Effect.catchTag(one, "Refused", (e) => Effect.succeed(`!${e.code}`))
const hashOf = (haus: Haus, v: Value): Effect.Effect<string, Refused | Unusable> => Effect.tryPromise({ try: () => haus.hash(v), catch: refusal(haus) })

// ── build ────────────────────────────────────────────────────

interface Constructors {
  readonly number: (text: string) => Value
  readonly string: (text: string) => Value
  readonly bytes: (data: Uint8Array) => Value
  readonly array: (items: ReadonlyArray<Value>) => Value
  readonly record: (fields: ReadonlyArray<readonly [string, Value]>) => Value
  readonly variant: (tag: string, args: ReadonlyArray<Value>) => Value
}

/** A failure of the package, thrown as its other functions throw theirs. */
const rethrown = (e: unknown): never => {
  throw e
}

const defaults = ({ num, str, bytes, arr, rec, variant }: Haus): Constructors => ({ number: num, string: str, bytes, array: arr, record: rec, variant })

const limitsOf = (numbers: string) => {
  const [maxDepth = 0, maxNumberLength = 0, maxExponent = 0, maxTextLength = 0] = Array.map(String.split(numbers, ","), Number)
  return { maxDepth, maxNumberLength, maxExponent, maxTextLength }
}

/** The constructors with limits give a Result; its failure is thrown here, as the others throw theirs. */
const withLimits = (haus: Haus, numbers: string): Constructors => {
  const of = haus.Value.withLimits(limitsOf(numbers))
  const getOrThrow = <A, E>(r: ReturnType<typeof haus.Result.succeed<A>> | ReturnType<typeof haus.Result.fail<E>>): A => haus.Result.match(r, { onSuccess: (a: A) => a, onFailure: rethrown })
  return {
    number: (x) => getOrThrow(of.number(x)),
    string: (x) => getOrThrow(of.string(x)),
    bytes: (x) => getOrThrow(of.bytes(x)),
    array: (x) => getOrThrow(of.array(x)),
    record: (x) => getOrThrow(of.record(x)),
    variant: (tag, args) => getOrThrow(of.variant(tag, args)),
  }
}

/** A value from its instructions, the parts first: the outermost by `outer`, the parts by `parts`, and equal ones only once. */
const built = (tokens: ReadonlyArray<string>, outer: Constructors, parts: Constructors): Value => {
  const known = new Map<string, Value>()
  const list = <A>(count: number, item: (at: number) => readonly [A, number], from: number, before: ReadonlyArray<A> = []): readonly [ReadonlyArray<A>, number] => {
    if (count === 0) return [before, from]
    const [next, end] = item(from)
    return list(count - 1, item, end, Array.append(before, next))
  }
  const make = (at: number, by: Constructors): readonly [Value, number] => {
    const [kind = "", a = "", b = ""] = String.split(tokens[at] ?? "", ":")
    const part = (from: number): readonly [Value, number] => {
      const [value, end] = make(from, parts)
      const name = Array.join(Array.take(Array.drop(tokens, from), end - from), " ")
      const same = known.get(name) ?? value
      known.set(name, same)
      return [same, end]
    }
    switch (kind) {
      case "n":
        return [by.number(fromWtf8Hex(a)), at + 1]
      case "s":
        return [by.string(fromWtf8Hex(a)), at + 1]
      case "b":
        return [by.bytes(Result.getOrThrow(Hex.decode(a))), at + 1]
      case "a": {
        const [items, end] = list(Number(a), part, at + 1)
        return [by.array(items), end]
      }
      case "r": {
        const [fields, end] = list(Number(a), (from) => {
          const [value, after] = part(from + 1)
          return [[fromWtf8Hex(String.slice(2)(tokens[from] ?? "")), value] as const, after] as const
        }, at + 1)
        return [by.record(fields), end]
      }
      default: {
        const [args, end] = list(Number(b), part, at + 1)
        return [by.variant(fromWtf8Hex(a), args), end]
      }
    }
  }
  const [value] = make(0, outer)
  return value
}

/** The canonical form, the hash and the compact text. */
const written = (haus: Haus, v: Value): Effect.Effect<ReadonlyArray<string>, Unusable> => {
  const attempt = attempting(haus)
  return Effect.forEach([Effect.map(attempt(() => haus.canonical(v)), hex), hashOf(haus, v), Effect.map(attempt(() => haus.stringify(v, { style: "compact" })), hex)], orCode, { concurrency: 1 })
}

const buildLine = (haus: Haus): Line => {
  const attempt = attempting(haus)
  const own = defaults(haus)
  const { Any, encode } = haus.h
  const line = Effect.fn("buildLine")(function* (line: string) {
    const tokens = String.split(line, " ")
    const [first = "", parts = "", outer = "", ...rest] = tokens
    if (first !== "limited") {
      const value = yield* attempt(() => built(tokens, own, own))
      const texts = yield* written(haus, value)
      return `ok ${Array.join(texts, " ")}`
    }
    const value = yield* attempt(() => built(rest, withLimits(haus, outer), withLimits(haus, parts)))
    const texts = yield* written(haus, value)
    const encoded = yield* attempt(() => encode(Any, value)).pipe(Effect.as("ok"), Effect.catchTag("Refused", (e) => Effect.succeed(e.code)))
    return `ok ${Array.join(texts, " ")} ${encoded}`
  })
  // Which constructor names the place is informative (§11).
  return (l) => Effect.catchTag(line(l), "Refused", (e) => Effect.succeed(`err ${e.code}`))
}

const isHost = (line: string): boolean => /^(?:changed|doubled|construct|cyclic|foreign|codec) /.test(line)

// ── imports ──────────────────────────────────────────────────

const names = (of: Iterable<string>): string => {
  const sorted = Array.sort(Array.fromIterable(of), Order.String)
  return Array.isReadonlyArrayEmpty(sorted) ? "-" : Array.join(sorted, ",")
}

/** `ENTRY ROOT`, or `packages ENTRY ROOT PACKAGES FOLDERS`: paths in hex, a comma between two, `-` for none. */
const pathsOf = Effect.fn("pathsOf")(function* (line: string) {
  const [entry = "", root = "-", packages = "-", folders = "-"] = String.split(String.replace(/^packages /, "")(line), " ")
  const all = (list: string) => (list === "-" ? Effect.succeed(Array.empty<string>()) : Effect.forEach(String.split(list, ","), text, { concurrency: 1 }))
  const [path, given, inFolders, top] = yield* Effect.all([text(entry), all(packages), all(folders), all(root)], { concurrency: 1 })
  return { path, options: { packages: given, folders: inFolders, ...(top[0] === undefined ? {} : { root: top[0] }) } }
})

interface Loaded {
  readonly file: { readonly definitions: ReadonlyArray<{ readonly name: string }>; readonly imported: ReadonlyMap<string, unknown> }
  readonly packages: ReadonlyMap<string, { readonly name: string; readonly version: string }>
}
const loadedLine = ({ file, packages }: Loaded): string =>
  `ok ${names(Array.map(file.definitions, (d) => d.name))} ${names(file.imported.keys())} ${names(Array.map(Array.fromIterable(packages.values()), (p) => `${p.name}@${p.version}`))}`

const importLine = (haus: Haus, { nodeFiles }: typeof import("../../../../typescript/packages/haus/dist/node.js")): Line => {
  const { Result: R, Schema: S, Sources } = haus
  return Effect.fn("importLine")(function* (line) {
    const { path, options } = yield* pathsOf(line)
    const schema = yield* attempting(haus)(() => R.match(R.flatMap(Sources.readSync(path, nodeFiles, options), S.compile), { onSuccess: (s) => s, onFailure: rethrown }))
    return loadedLine(schema)
  })
}

type ItsEffect = typeof Effect
type ItsFiles = typeof import("@effect/platform-node/NodeFileSystem")
type EffectSchemaFile = typeof import("../../../../typescript/packages/effect/dist/schema-file.js")
type Paths = Effect.Success<ReturnType<typeof pathsOf>>
/** The files read and compiled by the Effect package, with the copy of Effect that it uses. */
const loaded = (its: ItsEffect, files: ItsFiles, { compile, readSources }: HausEffect) => (path: string, options: Paths["options"]): Promise<Result.Result<Loaded, unknown>> =>
  // This is where that copy's programs start.
  // @effect-diagnostics-next-line strictEffectProvide:off
  readSources(path, options).pipe(its.flatMap(compile), its.map(({ compiled, packages }) => ({ file: compiled.file, packages })), its.provide(files.layer), its.result, its.runPromise)

// ── strings ──────────────────────────────────────────────────

const placedLine = (e: Refused): string => `err ${e.line} ${e.column} ${e.code}`

const stringLine = (haus: Haus): Line => {
  const attempt = attempting(haus)
  const outcomes = (make: () => Value): Effect.Effect<string, Unusable> =>
    attempt(make).pipe(
      Effect.flatMap((v) => Effect.map(written(haus, v), (all) => Array.join(Array.map(all, (one) => (String.startsWith("!")(one) ? String.slice(1)(one) : "ok")), "/"))),
      Effect.catchTag("Refused", (e) => Effect.succeed(`!${e.code}`)),
    )
  return (line) => {
    const [kind = "", units = ""] = String.split(line, " ")
    const s = fromUtf16Hex(units)
    return Match.value(kind).pipe(
      Match.when("P", () => attempt(() => `ok ${Array.join(Array.map(haus.parseAll(s), (v) => hex(haus.canonical(v))), ",") || "-"}`)),
      Match.when("F", () =>
        attempt(() => {
          const { values, comments } = haus.parseDocument(s)
          return `ok ${hex(haus.format(values, { style: "pretty", source: s, comments }))}`
        })),
      Match.when("S", () => Effect.as(attempt(() => haus.compileSchemaFile(s)), "ok")),
      Match.when("J", () => attempt(() => `ok ${hex(haus.canonical(haus.importJson(s)))}`)),
      Match.orElse(() => Effect.map(Effect.forEach([() => haus.str(s), () => haus.rec([[s, haus.num("1")]]), () => haus.variant(s)], outcomes, { concurrency: 1 }), (all) => `ok ${Array.join(all, " ")}`)),
      Effect.catchTag("Refused", (e) => Effect.succeed(placedLine(e))),
    )
  }
}

// ── the program ──────────────────────────────────────────────

const program = Effect.gen(function* () {
  const stdio = yield* Stdio.Stdio
  const fs = yield* FileSystem.FileSystem
  const { join } = yield* Path.Path
  const [root, pack, kind, file] = yield* stdio.args
  if (root === undefined || pack === undefined || kind === undefined || file === undefined) return yield* Unusable.make({ message: "usage: the head of api/typescript.ts" })
  const at = (path: string): string => join(root, "typescript/packages", path)
  const haus = yield* load(at("haus/dist/index.js"), (url): Promise<Haus> => import(url))

  const ofEffect = Effect.fn("ofEffect")(function* () {
    const its = yield* load(at("effect/node_modules/effect/dist/Effect.js"), (url): Promise<ItsEffect> => import(url))
    const itsResult = yield* load(at("effect/node_modules/effect/dist/Result.js"), (url): Promise<typeof Result> => import(url))
    const itsFiles = yield* load(at("effect/node_modules/@effect/platform-node/dist/NodeFileSystem.js"), (url): Promise<ItsFiles> => import(url))
    const calls = yield* load(at("effect/dist/index.js"), (url): Promise<HausEffect> => import(url))
    const { compileSchemaFile } = yield* load(at("effect/dist/schema-file.js"), (url): Promise<EffectSchemaFile> => import(url))
    const imports: Line = Effect.fn("imports")(function* (line) {
      const { path, options } = yield* pathsOf(line)
      const got = yield* Effect.promise(() => loaded(its, itsFiles, calls)(path, options))
      return itsResult.isSuccess(got) ? loadedLine(got.success) : yield* refusal(haus)(got.failure)
    })
    const strings: Line = (line) => attempting(haus)(() => compileSchemaFile(fromUtf16Hex(String.slice(2)(line)))).pipe(Effect.as("ok"), Effect.catchTag("Refused", (e) => Effect.succeed(placedLine(e))))
    return { build: hostLine(haus, effect(haus, calls as never, its as never, itsResult as never)), imports, strings }
  })
  const ofTypescript = Effect.fn("ofTypescript")(function* () {
    const node = yield* load(at("haus/dist/node.js"), (url): Promise<typeof import("../../../../typescript/packages/haus/dist/node.js")> => import(url))
    const [host, value] = [hostLine(haus, typescript(haus, haus as never)), buildLine(haus)]
    const build: Line = (line) => (isHost(line) ? host(line) : value(line))
    return { build, imports: importLine(haus, node), strings: stringLine(haus) }
  })

  const lines: Record.ReadonlyRecord<string, Line> = yield* pack === "effect" ? ofEffect() : ofTypescript()
  const answer = yield* Effect.fromOption(Record.get(lines, kind), () => Unusable.make({ message: `unknown kind ${kind}` }))
  const content = yield* fs.readFileString(file)
  const answers = yield* Effect.forEach(Array.initNonEmpty(String.split(content, "\n")), (line) => Effect.catchTag(answer(line), "Refused", (e) => Effect.succeed(errorLine(kind, e))), { concurrency: 1 })
  yield* Console.log(Array.join(answers, "\n"))
})

program.pipe(reported, Effect.provide(NodeServices.layer), NodeRuntime.runMain)
