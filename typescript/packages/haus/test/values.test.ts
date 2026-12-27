/**
 * Values built in code (spec §7, §11, §12; test-suite/README.md, "Values
 * built in code"): checked when built, with the code of the mistake; sizes
 * and depths recorded; the writers, the canonical form, hashing, equality and
 * order total; the safety net `value-changed`.
 */
import { describe, expect, it } from "vitest"
import * as haus from "../src/haus.js"
import { Result, Value, type HausError } from "../src/haus.js"
import { arr, canonical, format, num, parse, rec, str, stringify, variant, type HRecord } from "../src/index.js"
import * as h from "../src/schema.js"
import { withCodec } from "../src/codegen.js"
import { cpuSeconds } from "./cpu.js"

/** The code of a failed Result (or "ok"). */
const codeOf = (r: Result<unknown, HausError>): string | undefined => (r._tag === "Failure" ? r.failure.code ?? "config" : "ok")

/** The characters of the canonical form of `doubling(n)`, `[…]` around two of the one before. */
const canonicalLength = (n: number): number => (n === 0 ? canonical(okValue(doubling(0))).length : 2 * canonicalLength(n - 1) + 3)
const okValue = (r: Result<haus.Value, unknown>): haus.Value => {
  if (r._tag !== "Success") throw new Error("expected a value")
  return r.success
}
/** x0 = [], x(n+1) = [xn, xn]: size 2^(n+1) - 1, n + 1 levels. */
const doubling = (n: number): Result<haus.HArray, haus.HausEncodeError> => {
  let x: Result<haus.HArray, haus.HausEncodeError> = Value.array([])
  for (let i = 0; i < n && x._tag === "Success"; i++) x = Value.array([x.success, x.success])
  return x
}

describe("constructors check what they are given, with the code of the mistake (spec §11)", () => {
  it("the value itself", () => {
    expect(codeOf(Value.variant("lower"))).toBe("invalid-tag")
    expect(codeOf(Value.variant("T\uD800"))).toBe("invalid-tag")
    expect(codeOf(Value.number("01"))).toBe("invalid-number")
    expect(codeOf(Value.number("NaN"))).toBe("invalid-number")
    expect(codeOf(Value.number(Number.NaN))).toBe("invalid-number")
    expect(codeOf(Value.record([["a", num(1)], ["a", num(2)]]))).toBe("duplicate-key")
    expect(codeOf(Value.string("a\uD800"))).toBe("cannot-encode")
    expect(codeOf(Value.record({ "\uDC00": num(1) }))).toBe("cannot-encode")
    // @ts-expect-error: an object that only looks like a value
    expect(codeOf(Value.array([{ kind: "number", text: "1" }]))).toBe("cannot-encode")
  })

  it("other limits, given by the program (spec §7.2)", () => {
    const Large = Value.withLimits({ maxNumberLength: 2000, maxExponent: 10_000, maxDepth: 300, maxTextLength: 20_000_000 })
    const long = "1".repeat(1001)
    const deep = (make: typeof Value.array, n: number) => {
      let v = make([])
      for (let i = 1; i < n; i++) v = make([v])
      return v
    }
    const text = "x".repeat(17_000_000)
    for (const [build, code] of [
      [(v) => v.number(long), "number-too-long"], [(v) => v.number(`0x${"f".repeat(1000)}`), "number-too-long"], [(v) => v.number("1e7000"), "exponent-too-large"],
      [(v) => v.string(text), "text-too-long"], [(v) => v.bytes(new Uint8Array(9_000_000)), "text-too-long"], [(v) => v.record({ [text]: num(1) }), "text-too-long"],
      [(v) => v.variant(`T${text}`), "text-too-long"], [(v) => deep(v.array, 257), "nesting-too-deep"],
    ] as readonly (readonly [(v: haus.ValueConstructors) => Result<haus.Value, HausError>, string])[]) {
      expect(codeOf(build(Value))).toBe(code)
      expect(codeOf(build(Large))).toBe("ok")
    }
    expect(codeOf(deep(Large.array, 301))).toBe("nesting-too-deep")
    // Smaller ones too; a limit not given is the default; a part keeps those it was built with.
    const Small = Value.withLimits({ maxNumberLength: 5 })
    expect(codeOf(Small.number("123456"))).toBe("number-too-long")
    expect(codeOf(Small.string("123456"))).toBe("ok")
    expect(codeOf(Small.array([Value.number("123456")]))).toBe("ok")
    // As every function that takes limits.
    expect(() => Value.withLimits({ maxDepth: 1000 })).toThrow(RangeError)
  })

  it("the default limits of spec §7, each one past them", () => {
    const max = 16 * 1024 * 1024
    // The length is that of the canonical form, and 2 (spec §7.2): two quotes here, `x""` for bytes, `{:1}` for a record.
    expect(codeOf(Value.string("x".repeat(max - 4)))).toBe("ok")
    expect(codeOf(Value.string("x".repeat(max - 3)))).toBe("text-too-long")
    expect(codeOf(Value.string("\n".repeat(max / 2 - 1)))).toBe("text-too-long")
    expect(codeOf(Value.bytes(new Uint8Array(max / 2 - 3)))).toBe("ok")
    expect(codeOf(Value.bytes(new Uint8Array(max / 2 - 2)))).toBe("text-too-long")
    expect(codeOf(Value.record({ ["k".repeat(max - 6)]: num(1) }))).toBe("ok")
    expect(codeOf(Value.record({ ["k".repeat(max - 5)]: num(1) }))).toBe("text-too-long")
    expect(codeOf(Value.variant("T".repeat(max - 2)))).toBe("ok")
    expect(codeOf(Value.variant("T".repeat(max - 1)))).toBe("text-too-long")
    expect(codeOf(Value.number(`1${"0".repeat(1000)}`))).toBe("number-too-long")
    expect(codeOf(Value.number(`1${"0".repeat(999)}`))).toBe("ok")
    expect(codeOf(Value.number(`0x${"f".repeat(840)}`))).toBe("number-too-long")
    expect(codeOf(Value.number("1e6145"))).toBe("exponent-too-large")
    expect(codeOf(Value.number("1e6144"))).toBe("ok")
    // 257 levels, counted as for values built in code: a record payload is one level.
    let deep: Result<haus.Value, haus.HausEncodeError> = Value.number(1)
    for (let i = 0; i < 256; i++) deep = i % 2 === 0 ? Value.array([deep]) : Value.variant("T", [Value.record({ a: deep })])
    expect(codeOf(deep)).toBe("ok")
    expect(deep._tag === "Success" && deep.success.depth).toBe(256)
    expect(codeOf(Value.array([deep]))).toBe("nesting-too-deep")
  })

  it("a hex or binary number over the number limit is refused before it is converted; at the limit its decimal form decides (spec §7)", () => {
    // 16^830 has 1000 digits, 16^831 1002; a sign is a character, leading zeros and `_` aren't.
    expect(codeOf(Value.number(`0x1${"0".repeat(830)}`))).toBe("ok")
    expect(codeOf(Value.number(`-0x1${"0".repeat(830)}`))).toBe("number-too-long")
    expect(codeOf(Value.number(`-0x1${"0".repeat(829)}`))).toBe("ok")
    expect(codeOf(Value.number(`0x1${"0".repeat(831)}`))).toBe("number-too-long")
    expect(codeOf(Value.number(`0x${"0".repeat(5000)}1${"_0".repeat(830)}`))).toBe("ok")
    // The largest number of 1000 digits, and the next one, in both forms; and around the bound checked without converting.
    const max = 10n ** 1000n
    for (const radix of [16, 2]) {
      const literal = (n: bigint) => `${n < 0n ? "-" : ""}0${radix === 16 ? "x" : "b"}${(n < 0n ? -n : n).toString(radix)}`
      expect(codeOf(Value.number(literal(max - 1n)))).toBe("ok")
      expect(codeOf(Value.number(literal(max)))).toBe("number-too-long")
      expect(codeOf(Value.number(literal(1n - max / 10n)))).toBe("ok")
      expect(codeOf(Value.number(literal(-max / 10n)))).toBe("number-too-long")
      for (let bits = 3300n; bits < 3340n; bits++) {
        for (const n of [(1n << bits) - 1n, 1n << bits]) expect(codeOf(Value.number(literal(n))), `${radix} ${bits}`).toBe(n < max ? "ok" : "number-too-long")
      }
    }
    const n = 4 * 1024 * 1024
    const long = [`0x${"f".repeat(n)}`, `-0x${"f_".repeat(n / 2)}f`, `0b${"1".repeat(n)}`]
    // Converting the first alone takes over 1.5 s.
    expect(cpuSeconds(() => expect(long.map((text) => codeOf(Value.number(text)))).toEqual(long.map(() => "number-too-long")))).toBeLessThan(1)
    // Not a number at all, however long.
    for (const text of [`0x${"f".repeat(n)}g`, `0x${"f".repeat(n)}_`, `0x_${"f".repeat(n)}`, `0b${"1".repeat(n)}2`]) expect(codeOf(Value.number(text))).toBe("invalid-number")
  })

  it("text-too-long where a value whose parts share each other is built", () => {
    // `[x,x]` has twice the characters of x, and 3.
    const x21 = doubling(21)
    expect(x21._tag === "Success" && x21.success.textLength).toBe(canonicalLength(21) + 2)
    expect(codeOf(doubling(22))).toBe("text-too-long")
  })

  it("a part's failure is the container's", () => {
    expect(codeOf(Value.record({ a: Value.array([Value.variant("x")]) }))).toBe("invalid-tag")
    const ok = Value.record({ id: Value.number(1), status: Value.variant("Paid") })
    expect(Result.flatMap(ok, (v) => haus.stringify(v, { style: "compact" }))).toEqual(Result.succeed("{ id: 1, status: Paid }"))
  })
})

describe("each container records its size and depth (spec §7)", () => {
  it("as written out: a shared part counts each time", () => {
    const one = num(1)
    expect(variant("T", [rec({ a: one })]).size).toBe(3)
    expect(variant("T", [one, num(2)]).size).toBe(3)
    expect(arr([arr([one])]).size).toBe(3)
    const pair = arr([one, one])
    expect(arr([pair, pair]).size).toBe(7)
    // `Tag { … }` is one level, `Tag({ … })` parsed is two, but they are one value (spec §7).
    expect(variant("Some", [rec({ a: one })]).depth).toBe(1)
    expect(parse("Some({ a: 1 })").depth).toBe(1)
    expect(arr([]).depth).toBe(1)
    expect(variant("A", [variant("B", [one])]).depth).toBe(2)
    expect(one.size).toBe(1)
    expect(one.depth).toBe(0)
    // Parsed values record them too.
    expect(parse("[[1], { a: T { b: [] } }]").size).toBe(7)
  })
})

describe("what takes a value is total (spec §11, §12)", () => {
  it("a value at every default limit is written and read back by a reader with the default limits", async () => {
    let deep: Result<haus.Value, haus.HausEncodeError> = Value.number(`9${"9".repeat(999)}`)
    for (let i = 0; i < 255; i++) deep = Value.array([deep])
    expect(deep._tag).toBe("Success")
    const v = (deep as haus.Success<haus.Value>).success
    for (const style of ["pretty", "compact", "minimised"] as const) {
      const back = Result.flatMap(haus.stringify(v, { style }), (text) => haus.parse(text))
      expect(back._tag === "Success" && haus.equals(back.success, v)).toBe(true)
    }
    expect(haus.canonical(v)).toHaveLength(1000 + 2 * 255)
    expect(await haus.hash(v)).toMatch(/^[0-9a-f]{64}$/)
    expect(await haus.hashAll([v])).toBe(await haus.hash(v))
    expect(haus.compare(v, v)).toBe(0)
    expect(haus.toHausJson(v).startsWith('{"_haus":1')).toBe(true)
  })

  it("options are checked when they are made, so writing can't fail on them", () => {
    expect(codeOf(haus.WriteOptions.make({ indent: -1 }))).toBe("config")
    expect(codeOf(haus.WriteOptions.make({ width: 1.5 }))).toBe("config")
    const o = haus.WriteOptions.make({ indent: 4 })
    expect(Result.flatMap(o, (options) => haus.stringify(rec({ a: arr([num(1), num(2)]) }), options))).toEqual(Result.succeed("{\n    a: [1, 2],\n}"))
  })

  it("pretty text over the text limit is a failure, and formatted text in every layout (spec §11, Sizes)", () => {
    const v = arr([arr([arr([num(1)])])])
    expect(codeOf(haus.stringify(v, { maxTextLength: 3 }))).toBe("text-too-long")
    expect(codeOf(haus.format([v, v], { maxTextLength: 3 }))).toBe("text-too-long")
    expect(haus.stringify(v, { style: "compact", maxTextLength: 3 })).toEqual(Result.succeed("[[[1]]]"))
    for (const style of ["pretty", "compact", "minimised"] as const) expect(codeOf(haus.formatText("[[[1]]]", { style, maxTextLength: 3 }))).toBe("text-too-long")
    expect(codeOf(haus.formatText("[[[1", { maxTextLength: 3 }))).toBe("unclosed-bracket")
  })
})

describe("the safety net: a value changed after it was built (spec §11)", () => {
  it("an array that contains itself: value-changed, never a hang", async () => {
    const parsed = parse("[[1], 2]")
    // A parsed array isn't frozen: a cast reaches it.
    const items = (parsed as unknown as { items: haus.Value[] }).items
    items.push(parsed)
    for (const write of [() => haus.stringify(parsed), () => haus.canonical(parsed), () => haus.toHausJson(parsed), () => haus.equals(parsed, parsed), () => haus.hash(parsed)]) {
      expect(write).toThrow(expect.objectContaining({ code: "value-changed" }))
    }
  })

  it("an element added to a record's Map: value-changed", () => {
    const r = rec({ a: num(1) })
    ;(r.fields as Map<string, haus.Value>).set("b", num(2))
    expect(() => haus.stringify(r)).toThrow(expect.objectContaining({ code: "value-changed", path: [] }))
    expect(() => haus.hashAll([num(1), r])).toThrow(expect.objectContaining({ code: "value-changed", path: [1] }))
  })

  it("on one line (compact, minimised, checked as it is written): the same error as in the other layouts", () => {
    const cases: Record<string, () => haus.Value> = {
      "contains itself": () => {
        const v = parse("[[1], 2]")
        ;(v as unknown as { items: haus.Value[] }).items.push(v)
        return v
      },
      "a field added": () => {
        const v = rec({ a: num(1), b: arr([num(2)]) })
        ;(v.fields as Map<string, haus.Value>).set("c", num(3))
        return v
      },
      "a field removed": () => {
        const v = rec({ a: num(1), b: arr([num(2)]) })
        ;(v.fields as Map<string, haus.Value>).delete("a")
        return v
      },
      // As many values as it was built with, one level deeper.
      "deeper, the same size": () => {
        const v = parse("[[1], 2, 3]")
        const items = (v as unknown as { items: haus.Value[] }).items
        items.splice(0, 3, parse("[[1]]"), num(2))
        return v
      },
      "deeper inside a payload": () => {
        const v = parse("Some(Tag { a: [1], b: 2 })")
        const inner = (v as unknown as { args: haus.Value[] }).args[0]! as unknown as { args: HRecord[] }
        ;(inner.args[0]!.fields as Map<string, haus.Value>).set("b", parse("[[2]]"))
        ;(inner.args[0]!.fields as Map<string, haus.Value>).delete("a")
        return v
      },
    }
    const thrown = (f: () => unknown) => {
      try {
        f()
      } catch (e) {
        return { error: e, message: (e as Error).message, code: (e as { code?: string }).code, path: (e as { path?: unknown }).path }
      }
      return undefined
    }
    for (const [name, make] of Object.entries(cases)) {
      const { error: _p, ...pretty } = thrown(() => stringify(make()))!
      const { error: _q, ...prettyFile } = thrown(() => format([num(1), make()]))!
      expect(pretty.code, name).toBe("value-changed")
      expect(prettyFile.path, name).toEqual([1])
      for (const style of ["compact", "minimised"] as const) {
        const { error: _e, ...one } = thrown(() => stringify(make(), { style }))!
        expect(one, `${name}, ${style}`).toEqual(pretty)
        const { error: _f, ...inFile } = thrown(() => format([num(1), make()], { style }))!
        expect(inFile, `${name}, ${style}, in a file`).toEqual(prettyFile)
      }
    }
    // Unchanged values on one line are written as before.
    expect(stringify(parse("Some(Tag { a: [1, [2]], b: x\"ff\" })"), { style: "minimised" })).toBe('Some(Tag{a:[1,[2]],b:x"ff"})')
  })

  it("constructors freeze what they build: a plain assignment changes nothing", () => {
    const a = arr([num(1)])
    expect(() => (a.items as haus.Value[]).push(num(2))).toThrow(TypeError)
    expect(Object.isFrozen(str("x"))).toBe(true)
  })
})

describe("encoding the program's objects (spec §7, §15)", () => {
  type Nest = readonly Nest[]
  const Nest: h.Schema<Nest> = h.Recursive<Nest>("Nest", (self) => h.Array(self))

  it("objects that share each other: the value shares them too, and text-too-long at $", () => {
    let x: Nest = []
    for (let i = 0; i < 20; i++) x = [x, x]
    const v = h.encode(Nest, x)
    expect(v.size).toBe(2 ** 21 - 1)
    let y: Nest = []
    for (let i = 0; i < 26; i++) y = [y, y]
    expect(() => h.encode(Nest, y)).toThrow(expect.objectContaining({ code: "text-too-long", path: [] }))
  })

  it("an object that contains itself: cyclic-value", () => {
    const loop: Nest[] = []
    loop.push(loop)
    expect(() => h.encode(Nest, loop)).toThrow(expect.objectContaining({ code: "cyclic-value" }))
  })

  it("within the text limit, on the canonical form and 2 characters: text-too-long", () => {
    expect(h.encode(h.String, "abcd", { maxTextLength: 8 }).kind).toBe("string")
    expect(() => h.encode(h.String, "abcde", { maxTextLength: 8 })).toThrow(expect.objectContaining({ code: "text-too-long", path: [] }))
    expect(() => h.encode(h.Map(h.Int32), new Map([["abcde", 1]]), { maxTextLength: 10 })).toThrow(expect.objectContaining({ code: "text-too-long", path: [] }))
    expect(h.encode(h.Bytes, new Uint8Array(2), { maxTextLength: 9 }).kind).toBe("bytes")
    expect(() => h.encode(h.Bytes, new Uint8Array(2), { maxTextLength: 8 })).toThrow(expect.objectContaining({ code: "text-too-long" }))
  })

  it("every writer path checks it too", () => {
    const Doc = h.Record({ m: h.Map(h.Int32), s: h.String, b: h.Bytes })
    const ok = { m: new Map([["abcd", 1]]), s: "abcd", b: new Uint8Array(2) }
    const canonical = '{b:x"0000",m:{abcd:1},s:"abcd"}'
    // The compact and minimised writers: the generic path, the compiled closures and the generated code.
    for (const choice of ["generic", "closures", "generated"] as const) {
      for (const style of ["compact", "minimised"] as const) {
        const within = withCodec({ maxTextLength: canonical.length + 2, style }, choice)
        expect(h.stringify(Doc, ok, within), `${choice} ${style}`).toBe(style === "compact" ? `{ m: { abcd: 1 }, s: "abcd", b: x"0000" }` : `{m:{abcd:1},s:"abcd",b:x"0000"}`)
        const below = withCodec({ maxTextLength: canonical.length + 1, style }, choice)
        expect(() => h.stringify(Doc, ok, below), `${choice} ${style}`).toThrow(expect.objectContaining({ code: "text-too-long", path: [] }))
      }
    }
  })
})
