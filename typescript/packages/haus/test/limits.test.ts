/**
 * The deepest nesting the binding supports (spec §7): every path works at
 * MAX_SUPPORTED_DEPTH, and a larger configured `maxDepth` is a RangeError
 * naming the maximum, not a stack overflow on deep input.
 */
import { describe, expect, it } from "vitest"
import { Files, Package, Sources, type HausError, type Result } from "../src/haus.js"
import * as h from "../src/schema.js"
import {
  arr, canonical, compileSchemaFile, format, fromHausJson, fromHausJsonLines, fromHausJsonValue, hash, hausJsonDepth, HausSyntaxError, importJson, importJsonLines, importJsonValue, jsonDepth,
  JsonNumber, jsonObject, MAX_SUPPORTED_DEPTH, parse, parseAll, parseDocument, parseJson, parseJsonLines, parseSchemaFile, parseStream, parseWithLocations, rec, schemaOutline, StreamReader, stringify,
  stringifyJson, toHausJson, toHausJsonLines, toHausJsonValue, variant, withoutAttributes, type Json, type Value,
} from "../src/index.js"
import { maxHexDigits } from "../src/reader.js"
import { uncheckedArr, uncheckedRec, uncheckedVariant } from "../src/value.js"

const MAX = MAX_SUPPORTED_DEPTH
const limits = { maxDepth: MAX }

/** `n` levels of arrays, as text and as a value (made as a reader with larger limits makes it: constructors stop at 256, spec §7). */
const nested = (n: number) => "[".repeat(n) + "]".repeat(n)
const nestedValue = (n: number): Value => Array.from({ length: n - 1 }).reduce<Value>((inner) => uncheckedArr([inner]), uncheckedArr([]))
/** `n` levels of `T { a: … }`: one level each in haus, four in self-describing JSON. */
const tagged = (n: number) => "T { a: ".repeat(n) + "1" + " }".repeat(n)

type Nest = readonly Nest[]
const Nest: h.Schema<Nest> = h.Recursive<Nest>("Nest", (self) => h.Array(self))
const nestedArray = (n: number): Nest => Array.from({ length: n - 1 }).reduce<Nest>((inner) => [inner], [])
interface Tree { readonly _tag: "Node"; readonly kids: readonly Tree[] }
const Tree: h.Schema<Tree> = h.Recursive<Tree>("Tree", (self) => h.Variant({ Node: h.Record({ kids: h.Array(self) }) }))
/** `n` nodes: 2n levels (a `Node { … }` and its array). */
const tree = (n: number): Tree => Array.from({ length: n - 1 }).reduce<Tree>((inner) => ({ _tag: "Node", kids: [inner] }), { _tag: "Node", kids: [] })

/** Deep equality of plain data without recursion in the test runner (vitest's `toEqual` overflows at these depths). */
const same = (a: unknown, b: unknown): boolean => JSON.stringify(a) === JSON.stringify(b)

const collect = async <A>(xs: AsyncIterable<A>): Promise<A[]> => {
  const out: A[] = []
  for await (const x of xs) out.push(x)
  return out
}

const errorOf = async (f: () => unknown): Promise<Error> => {
  try {
    await f()
  } catch (e) {
    return e as Error
  }
  throw new Error("expected an error")
}

describe("MAX_SUPPORTED_DEPTH", () => {
  it("is 512", () => {
    expect(MAX).toBe(512)
  })

  it("parses at it, as text, with locations and as a stream", async () => {
    expect(parse(nested(MAX), limits).kind).toBe("array")
    expect(parse(tagged(MAX), limits).kind).toBe("variant")
    expect(parse("A(".repeat(MAX) + "1" + ")".repeat(MAX), limits).kind).toBe("variant")
    expect(parseWithLocations(nested(MAX), limits)).toHaveLength(1)
    const reader = new StreamReader({ limits })
    expect(reader.push(`${tagged(MAX)},`)).toHaveLength(1)
    expect(await collect(parseStream([nested(MAX), ",", nested(MAX)], { limits }))).toHaveLength(2)
    expect(() => parse(nested(MAX + 1), limits)).toThrow(`nesting deeper than ${MAX} levels`)
  })

  it("formats, writes canonically and hashes at it", async () => {
    const value = parse(tagged(MAX), limits)
    expect(stringify(value, { style: "compact" })).toBe(tagged(MAX))
    expect(canonical(parse(stringify(value), limits))).toBe(canonical(value))
    const { values, comments } = parseDocument(`// deep\n${tagged(MAX)}`, limits)
    expect(format(values, { source: `// deep\n${tagged(MAX)}`, comments })).toContain("// deep")
    // Writers apply no limits (spec §11): a value parsed with larger limits is written as it is.
    expect(stringify(value, { style: "minimised" })).toBe(tagged(MAX).replaceAll(" ", ""))
    expect(canonical(value)).toBe("T{a:".repeat(MAX) + "1" + "}".repeat(MAX))
    expect(await hash(value)).toMatch(/^[0-9a-f]{64}$/)
  })

  it("decodes and encodes with a schema at it", async () => {
    expect(same(h.decode(Nest, nestedValue(MAX), limits), nestedArray(MAX))).toBe(true)
    expect(same(h.parse(Nest, nested(MAX), limits), nestedArray(MAX))).toBe(true)
    expect(canonical(h.encode(Nest, nestedArray(MAX), limits))).toBe(canonical(nestedValue(MAX)))
    expect(h.stringify(Nest, nestedArray(MAX), { style: "compact", ...limits })).toBe(nested(MAX))
    expect(same(h.parse(Tree, h.stringify(Tree, tree(MAX / 2), limits), limits), tree(MAX / 2))).toBe(true)
    expect(same(await collect(h.decodeStream(Tree, [`${h.stringify(Tree, tree(MAX / 2), { style: "compact", ...limits })},`], limits)), [tree(MAX / 2)])).toBe(true)
    expect(await collect(h.encodeStream(Nest, [nestedArray(MAX)], limits))).toEqual([`${nested(MAX)},\n`])
    expect(() => h.encode(Nest, nestedArray(MAX + 1), limits)).toThrow(`deeper than ${MAX} levels`)
    expect(() => h.decode(Nest, nestedValue(MAX + 1), limits)).toThrow(`deeper than ${MAX} levels`)
  })

  it("maps to and from JSON at it: schema-based, self-describing (2050 JSON levels) and import", async () => {
    const json = h.toJson(Tree, tree(MAX / 2), limits)
    expect(same(h.fromJson(Tree, json, limits), tree(MAX / 2))).toBe(true)
    expect(same(h.fromJsonValue(Tree, h.toJsonValue(Tree, tree(MAX / 2), limits), limits), tree(MAX / 2))).toBe(true)
    expect(same(await collect(h.decodeJsonLines(Tree, [`${json}\n`], limits)), [tree(MAX / 2)])).toBe(true)
    expect(await collect(h.encodeJsonLines(Tree, [tree(MAX / 2)], limits))).toEqual([`${json}\n`])

    const value = parse(tagged(MAX), limits)
    const self = toHausJson(value)
    expect(self.startsWith('{"_haus":1,"_value":' + '{"_tag":"T","_args":[{"_rec":{"a":'.repeat(2))).toBe(true)
    expect(canonical(fromHausJson(self, limits))).toBe(canonical(value))
    expect(canonical(fromHausJsonValue(toHausJsonValue(value), limits))).toBe(canonical(value))
    const lines = await collect(toHausJsonLines([value]))
    expect((await collect(fromHausJsonLines(lines, { limits }))).map((v) => canonical(v))).toEqual([canonical(value)])
    // An array at every level: one JSON level each, and the envelope.
    const arrays = `{"_haus":1,"_value":${nested(MAX)}}`
    expect(canonical(fromHausJson(arrays, limits))).toBe(nested(MAX))
    expect(() => fromHausJson(`{"_haus":1,"_value":${nested(hausJsonDepth(MAX))}}`, limits)).toThrow(`nesting deeper than ${hausJsonDepth(MAX)} levels`)

    expect(canonical(importJson(nested(MAX), limits))).toBe(nested(MAX))
    expect(canonical(importJsonValue(parseJson(nested(MAX), limits), limits))).toBe(nested(MAX))
    expect((await collect(importJsonLines([`${nested(MAX)}\n`], { limits }))).map((v) => canonical(v))).toEqual([nested(MAX)])
    // Raw JSON counts its own levels: up to hausJsonDepth(MAX), as self-describing JSON needs.
    const deepest = nested(hausJsonDepth(MAX))
    expect(stringifyJson(parseJson(deepest, { maxDepth: hausJsonDepth(MAX) }))).toBe(deepest)
    expect(await collect(parseJsonLines([deepest], { limits: { maxDepth: hausJsonDepth(MAX) } }))).toHaveLength(1)
    expect(jsonDepth(MAX)).toBe(2049)
  })

  it("formatting, the canonical form and JSON writing don't recurse: values of any depth", () => {
    // Deeper than constructors build (spec §7): made as the readers make values, which record their depth.
    const deep = Array.from({ length: 20_000 }).reduce<Value>((inner) => uncheckedVariant("T", [uncheckedRec(new Map([["a", inner]]))]), uncheckedArr([]))
    // Writers take any depth they are given (they don't use the call stack); the canonical form has no depth limit.
    expect(stringify(deep, { style: "compact" })).toHaveLength(20_000 * "T { a:  }".length + 2)
    expect(canonical(deep)).toHaveLength(20_000 * "T{a:}".length + 2)
    // 2001 levels, one bracket per line but the innermost `[]`.
    expect(stringify(Array.from({ length: 2_000 }).reduce<Value>((inner) => uncheckedArr([inner]), uncheckedArr([]))).split("\n")).toHaveLength(4_001)
    const json = Array.from({ length: 20_000 }).reduce<Json>((inner) => [inner], [])
    expect(stringifyJson(json)).toBe(nested(20_001))
  })

  it("JSON that contains itself is an error, not an endless loop", () => {
    const cyclic: Json[] = []
    cyclic.push(cyclic)
    expect(() => stringifyJson(cyclic)).toThrow("JSON contains itself")
    const shared: Json = ["x"]
    expect(stringifyJson([shared, shared])).toBe('[["x"],["x"]]')
  })
})

describe("a maxDepth above MAX_SUPPORTED_DEPTH", () => {
  const over = { maxDepth: MAX + 1 }
  const message = "maxDepth 513 is above 512, the deepest nesting this binding supports (spec §7)"

  it("is a RangeError naming the maximum, wherever limits are given", async () => {
    const calls: (() => unknown)[] = [
      () => parseAll("[]", over),
      () => parse("[]", over),
      () => parseWithLocations("[]", over),
      () => parseDocument("[]", over),
      () => new StreamReader({ limits: over }),
      () => collect(parseStream(["[]"], { limits: over })),
      () => h.decode(Nest, arr([]), over),
      () => h.parse(Nest, "[]", over),
      () => h.encode(Nest, [], over),
      () => h.stringify(Nest, [], over),
      () => h.formatAll(Nest, [], over),
      () => collect(h.decodeStream(Nest, ["[],"], over)),
      () => collect(h.encodeStream(Nest, [[]], over)),
      () => h.toJson(Nest, [], over),
      () => h.toJsonValue(Nest, [], over),
      () => h.fromJson(Nest, "[]", over),
      () => h.fromJsonValue(Nest, [], over),
      () => collect(h.decodeJsonLines(Nest, ["[]\n"], over)),
      () => collect(h.encodeJsonLines(Nest, [[]], over)),
      () => importJson("[]", over),
      () => importJsonValue([], over),
      () => collect(importJsonLines(["[]\n"], { limits: over })),
      () => fromHausJson(`{"_haus":1,"_value":[]}`, over),
      () => fromHausJsonValue(jsonObject([["_haus", new JsonNumber("1")], ["_value", []]]), over),
      () => collect(fromHausJsonLines([`{"_haus":1,"_value":[]}\n`], { limits: over })),
    ]
    for (const call of calls) {
      const e = await errorOf(call)
      expect(e).toBeInstanceOf(RangeError)
      expect(e.message).toBe(message)
    }
  })

  it("raw JSON is limited to hausJsonDepth(MAX_SUPPORTED_DEPTH) JSON levels", async () => {
    const jsonOver = { maxDepth: hausJsonDepth(MAX) + 1 }
    const jsonMessage = "maxDepth 2051 is above 2050, the deepest JSON nesting this binding supports (spec §7)"
    for (const call of [() => parseJson("[]", jsonOver), () => collect(parseJsonLines(["[]"], { limits: jsonOver }))]) {
      const e = await errorOf(call)
      expect(e).toBeInstanceOf(RangeError)
      expect(e.message).toBe(jsonMessage)
    }
  })

  it("so is a maxDepth that isn't a whole number", () => {
    for (const maxDepth of [-1, 1.5, Number.NaN, Number.POSITIVE_INFINITY]) {
      expect(() => parseAll("[]", { maxDepth })).toThrow(RangeError)
    }
    expect(() => parseAll("[]", { maxDepth: Number.NaN })).toThrow("maxDepth must be a whole number from 0 to 512, not NaN")
  })
})

describe("the text limit is the only limit of length (spec §7.2, §16)", () => {
  const codeOf = (f: () => unknown): string | undefined => {
    try {
      f()
    } catch (e) {
      return (e as { code?: string }).code
    }
    return undefined
  }
  const lines = (text: string) => [`${text}\n`]

  it("of JSON text it counts the characters as written, escapes included", async () => {
    const text = `"${"\\u00e9".repeat(4)}"`
    const envelope = `{"_haus": 1, "_value": ${text}}`
    const readers: [string, string, (json: string, limits: { maxTextLength: number }) => unknown][] = [
      ["parseJson", text, parseJson],
      ["import", text, importJson],
      ["self-describing", envelope, fromHausJson],
      ["schema-based", text, (j, limits) => h.fromJson(h.String, j, limits)],
    ]
    for (const [name, json, read] of readers) {
      expect([name, codeOf(() => read(json, { maxTextLength: json.length }))]).toEqual([name, undefined])
      expect([name, codeOf(() => read(json, { maxTextLength: json.length - 1 }))]).toEqual([name, "text-too-long"])
    }
    expect(await collect(importJsonLines(lines(text), { limits: { maxTextLength: text.length } }))).toHaveLength(1)
    const over = { maxTextLength: text.length - 1 }
    expect(await errorOf(() => collect(importJsonLines(lines(text), { limits: over })))).toMatchObject({ code: "text-too-long", line: 1, column: 1 })
    expect(await errorOf(() => collect(h.decodeJsonLines(h.String, lines(text), over)))).toMatchObject({ code: "text-too-long" })
  })

  it("an open line of JSON Lines is refused as soon as it is over the limit", async () => {
    const max = { maxTextLength: 25 }
    const readers: [string, (source: Iterable<string>) => AsyncIterable<unknown>][] = [
      ["parseJsonLines", (source) => parseJsonLines(source, { limits: max })],
      ["decodeJsonLines", (source) => h.decodeJsonLines(h.Int, source, max)],
    ]
    for (const [name, read] of readers) {
      let given = 0
      const source = (function* () {
        for (; given < 1000; given++) yield "1".repeat(10)
      })()
      expect([name, await errorOf(() => collect(read(source)))]).toMatchObject([name, { code: "text-too-long", line: 1, column: 1 }])
      expect([name, given < 5]).toEqual([name, true])
    }
  })

  it("a line of JSON Lines over the default limit is read with a larger one", async () => {
    const chunk = "x".repeat(2 ** 20)
    const source = ['"', ...Array.from({ length: 17 }, () => chunk), '"\n']
    expect(await errorOf(() => collect(h.decodeJsonLines(h.String, source)))).toMatchObject({ code: "text-too-long" })
    const [value] = await collect(h.decodeJsonLines(h.String, source, { maxTextLength: 18 * 2 ** 20 }))
    expect((value as string).length).toBe(17 * 2 ** 20)
  })

  it("strings, keys, tags and byte strings have none of their own", () => {
    const long = "k".repeat(1000)
    const limits = { maxTextLength: 6000 }
    const text = `{ ${long}: T${long}, b: x"${"00".repeat(1000)}", s: "${long}" }`
    expect(canonical(parse(text, limits))).toBe(canonical(parse(text)))
  })

  it("a JSON string that is a number is limited as a number", () => {
    const long = "123456789"
    expect(h.fromJson(h.Decimal, `"${long}"`)).toBe(long)
    expect(canonical(fromHausJson(`{"_haus": 1, "_value": {"_num": "${long}"}}`))).toBe(long)
    expect(codeOf(() => h.fromJson(h.Decimal, `"${long}"`, { maxNumberLength: 8 }))).toBe("number-too-long")
    expect(h.fromJson(h.Int64, `"${long}"`)).toBe(123456789n)
  })
})

describe("an empty record, array or payload is a level, built in code as parsed (spec §7)", () => {
  const two = { maxDepth: 2 }
  const empty = new Map<string, Value>()
  // Each needs three levels: an empty container innermost.
  const built: [string, Value][] = [
    ["[[[]]]", arr([arr([arr([])])])],
    ["{ a: { b: {} } }", rec(new Map([["a", rec(new Map([["b", rec(empty)]]))]]))],
    ["A(B(C {}))", variant("A", [variant("B", [variant("C", [rec(empty)])])])],
    ["A([{}])", variant("A", [arr([rec(empty)])])],
  ]

  it.each(built)("%s: parsing, checks and the recorded depth agree", (text, value) => {
    expect(() => parse(text, two)).toThrow(expect.objectContaining({ code: "nesting-too-deep" }))
    expect(() => parse(text, { maxDepth: 3 })).not.toThrow()
    expect(canonical(parse(text))).toBe(canonical(value))
    // The depth a value records when it is built is the one parsing counts (spec §7).
    expect(value.depth).toBe(3)
    expect(parse(text).depth).toBe(3)
    // Decoding a value built in code, and writing it raw (Any).
    for (const f of [() => h.decode(h.Any, value, two), () => h.encode(h.Any, value, two)]) {
      expect(f).toThrow(expect.objectContaining({ code: "nesting-too-deep" }))
    }
    expect(() => h.decode(h.Any, value, { maxDepth: 3 })).not.toThrow()
    expect(() => h.encode(h.Any, value, { maxDepth: 3 })).not.toThrow()
  })

  it("schemas encode an empty array, record or record payload as a level", () => {
    const Arrays = h.Array(h.Array(h.Array(h.Int32)))
    expect(() => h.encode(Arrays, [[[]]], two)).toThrow(expect.objectContaining({ code: "nesting-too-deep" }))
    expect(() => h.encode(Arrays, [[]], two)).not.toThrow()
    const Records = h.Record({ a: h.Record({ b: h.Record({}) }) })
    expect(() => h.encode(Records, { a: { b: {} } }, two)).toThrow(expect.objectContaining({ code: "nesting-too-deep" }))
    expect(() => h.encode(Records, { a: { b: {} } }, { maxDepth: 3 })).not.toThrow()
    const Payloads = h.Array(h.Array(h.Variant({ C: h.Record({}) })))
    expect(() => h.encode(Payloads, [[{ _tag: "C" as const }]], two)).toThrow(expect.objectContaining({ code: "nesting-too-deep" }))
    expect(() => h.encode(Payloads, [[{ _tag: "C" as const }]], { maxDepth: 3 })).not.toThrow()
  })
})

describe("a schema of more than 1 MiB is file-too-large (spec §13.3), in a file or given as text", () => {
  const MiB = 1024 * 1024
  /** A schema of `bytes` bytes: a type after a long comment, `fill` its characters. */
  const schema = (bytes: number, fill = "x"): string => {
    const start = "type T = Int\n// "
    const width = new TextEncoder().encode(fill).length
    const left = bytes - start.length
    return start + fill.repeat(Math.floor(left / width)) + "x".repeat(left % width)
  }
  const manifest = `{ name: "@acme/big", version: "1.0.0" }`
  const resolver = (text: string) => ({ resolver: { resolve: () => ({ key: "b", id: "./b", text }) } })
  const importing = "import ./b (T)\ntype U = T"
  const failed = (r: Result<unknown, HausError>) => {
    if (r._tag === "Failure") throw r.failure
  }
  it.each<[string, (text: string) => unknown]>([
    ["parseSchemaFile", (text) => parseSchemaFile(text)],
    ["compileSchemaFile", (text) => compileSchemaFile(text)],
    ["an import, from a resolver of the program", (text) => parseSchemaFile(importing, resolver(text))],
    ["schemaOutline", (text) => schemaOutline(text)],
    ["withoutAttributes", (text) => withoutAttributes(text)],
    ["Sources.make", (text) => failed(Sources.make("a.schema.haus", { "a.schema.haus": text }))],
    ["Sources.make, a file it imports", (text) => failed(Sources.make("a.schema.haus", { "a.schema.haus": importing, "b.schema.haus": text }))],
    ["Sources.readSync", (text) => failed(Sources.readSync("a.schema.haus", Files.fromMap({ "a.schema.haus": text })))],
    ["Package.make", (text) => failed(Package.make({ manifest, schema: text }))],
  ])("%s: exactly 1 MiB, one byte more", async (_, load) => {
    for (const fill of ["x", "é", "😀"]) {
      load(schema(MiB, fill))
      expect(await errorOf(() => load(schema(MiB + 1, fill)))).toMatchObject({ code: "file-too-large" })
    }
  })

  it("schemaOutline and withoutAttributes refuse text without a UTF-8 form, as the parser of schema files does", async () => {
    for (const load of [parseSchemaFile, schemaOutline, withoutAttributes]) {
      expect(await errorOf(() => load("// \uD800\ntype T = Int"))).toMatchObject({ code: "invalid-utf8" })
    }
  })

  it("is checked before anything is parsed", async () => {
    expect(await errorOf(() => parseSchemaFile(`/* ${"x".repeat(MiB)}`))).toMatchObject({ code: "file-too-large", line: 1, column: 1 })
  })
})

describe("the hex digit limit (spec §7)", () => {
  it("is the largest h with 16^h ≤ 10^(n − 1)", () => {
    for (let n = 1, power = 1n; n <= 3000; n++, power *= 10n) {
      const h = maxHexDigits(n)
      expect(1n << BigInt(4 * h) <= power && power < 1n << BigInt(4 * (h + 1)), String(n)).toBe(true)
    }
    expect(maxHexDigits(1000)).toBe(829)
  })

  it("has no largest number limit", () => {
    for (const maxNumberLength of [300_000_000, 5_000_000_001, Number.MAX_SAFE_INTEGER, Infinity]) expect(parse("0xff", { maxNumberLength })).toEqual(parse("255"))
  })
})
