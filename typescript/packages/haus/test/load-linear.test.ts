/**
 * Loading a schema and checking data take time linear in the text and the load cost, whatever the schema's shape
 * (spec §14, "The work of loading"; §15, "The cost of decoding"): schemas of many small parts of two kinds, each kind
 * read once for every one of the other if it is done naively. The times are bounds far above what they take, and far
 * below what the naive way took.
 */
import { afterEach, describe, expect, it, vi } from "vitest"
import { compileReport, h, checkData, checkText, compileSchemaFile, fromSchemaFile, parse, parseSchemaFile, parseWithLocations, Schema, schemaDeclarations, schemaOutline, Sources, type ModuleResolver } from "../src/index.js"
import { LoadCost } from "../src/load-cost.js"
import { cpuSeconds } from "./cpu.js"

const list = (n: number, f: (i: number) => string, separator = "") => Array.from({ length: n }, (_, i) => f(i)).join(separator)
/** A type with a rule on one string, which `T("1")` passes and `T("a")` doesn't. */
const ruled = (name: string, conditions: string, ok = "1", bad = "a") =>
  `type ${name} = closed < ${name} String > by "b" where ${name}(s): ${conditions} ok ${name}("${ok}") bad ${name}("${bad}")\n`
const outcome = (f: () => unknown): string => {
  try {
    f()
    return "ok"
  } catch (e) {
    return (e as { readonly code?: string }).code ?? String(e)
  }
}

describe("the work of loading", () => {
  it.each([
    ["40,000 definitions on one line", () => list(40_000, (i) => `type A${i} = Int`, " ")],
    ["8,000 spreads of a type at the end of 8,000 names", () => `type A0 = < X >\n` + list(8000, (i) => `type A${i + 1} = A${i}\n`) + list(8000, (i) => `type S${i} = < ...A8000 | Y >\n`)],
    ["10,000 spreads of a case with 10,000 arguments", () => `type V = < A${" Int".repeat(10_000)} >\n` + list(10_000, (i) => `type S${i} = < ...V | B S${i} >\n`)],
    ["the length of a long literal in 2,500 rules", () => `fn n() = len("${"x".repeat(600_000)}")\n` + list(2500, (i) => ruled(`T${i}`, `n() > 0, s != "a"`))],
    ["a part repeated no times, in a named pattern of 2,500 rules", () => `pattern p = {x: "1"} ("${"y".repeat(40)}")*0 where x == "1"\n` + list(2500, (i) => ruled(`T${i}`, "s is p"))],
    ["12,000 instances of a type with 12,000 spreads of no field", () => `type E = {}\ntype G a = { ${"...E, ".repeat(12_000)}x: a }\n` + list(12_000, (i) => `type A${i} = G B${i}\ntype B${i} = Int\n`)],
    ["12,000 instances of a type with 12,000 spreads of no case", () => `type E = < >\ntype G a = < ${"...E | ".repeat(12_000)}X a >\n` + list(12_000, (i) => `type A${i} = G B${i}\ntype B${i} = Int\n`)],
    ["40,000 parameters, each in a case of its own", () => `type G ${list(40_000, (i) => `p${i}`, " ")} = < ${list(40_000, (i) => `C${i} p${i}`, " | ")} >\n`],
    ["20,000 instances of a type with a long name", () => `type ${"G".repeat(90_000)} a = Int\ntype H a = { x: ${"G".repeat(90_000)} a }\n` + list(20_000, (i) => `type A${i} = H B${i}\ntype B${i} = Int\n`)],
    ["20,000 calls of a function with a long name, in an argument that isn't needed", () => `fn ${"g".repeat(200_000)}(x) = x\nfn h(x) = ${"g".repeat(200_000)}(x)\nfn f(x) = 1\n` + ruled("T", `f(${list(20_000, (i) => `h(${i})`, " + ")}) == 1, s == "1"`)],
    ["a set of 1000 runs in 14,000 patterns", () => `chars c = ${list(1000, (i) => `"${String.fromCodePoint(0x4e00 + 2 * i)}"`, " | ")}\n` + list(14_000, (i) => `pattern p${i} = c\n`)],
    ["90 clauses of 90 captures that may be empty, each before an optional character", () => `type T = closed < ${list(90, (i) => `C${i} String`, " | ")} > by "b"\n` + list(90, (i) => ` where C${i}(s): s is ${list(90, (j) => `{c${j}: "${String.fromCodePoint(0x4e00 + 2 * j)}"?} "${String.fromCodePoint(0x4e01 + 2 * j)}"?`, " ")}\n`) + ` ok C0("") bad C0("a")\n`],
    ["10,000 uses of a type with 100,000 attributes", () => `${"@a ".repeat(100_000)}type D = Int\ntype R = { ${list(10_000, (i) => `f${i}: D`, ", ")} }`],
  ])("%s", (_, schema) => {
    const text = schema()
    expect(cpuSeconds(() => expect(outcome(() => compileSchemaFile(text))).toBe("ok"))).toBeLessThan(5)
  }, 60_000)

  it("what is repeated no times counts before anything is made of it (rules.md §7.3)", () => {
    const refused = [`("a"*0..99999999999)*0 "1"`, `("${"a".repeat(1_000_000)}")*0 "1"`, `"1" ${`(${`"a"*255 `.repeat(4)})*0 `.repeat(4000)}`]
    for (const pattern of refused) expect(cpuSeconds(() => expect(outcome(() => compileSchemaFile(ruled("T", `s is ${pattern}`)))).toBe("schema-too-large"))).toBeLessThan(1)
    const { schemas } = compileSchemaFile(ruled("T", `s is ("a"*0..200)*0 "1"`))
    expect(["1", "a", "a1", ""].map((s) => outcome(() => h.parse(schemas["T"]!, `T("${s}")`)))).toEqual(["ok", "rule-rejected", "rule-rejected", "rule-rejected"])
  })

  it("more examples, spreads, arguments and tags than a call takes arguments", () => {
    expect(outcome(() => parseSchemaFile(`type T = < A > by "b" where tag is upper ok ${"A,".repeat(200_000)}A bad Ab\n`))).toBe("ok")
    expect(schemaOutline(`type T = { ${"...R,".repeat(200_000)} }\n`).uses.length).toBe(200_000)
    expect(outcome(() => compileSchemaFile(`type T = < T ${"Int ".repeat(200_000)}>\n`))).toBe("ok")
    expect(outcome(() => compileSchemaFile(`type T = closed < ${list(130_000, (i) => `T${i}`, "|")} >\n`))).toBe("ok")
  }, 60_000)
})

describe("captures that may be empty", () => {
  it("each edge crosses the captures between its ends, also many of them", () => {
    const parts = list(40, (i) => `{c${i}: "${String.fromCodePoint(0x4e00 + 2 * i)}"?} "${String.fromCodePoint(0x4e01 + 2 * i)}"?`, " ")
    // Each capture is that character where the text has it, else empty, however far apart the characters are.
    const { schemas } = compileSchemaFile(ruled("T", `s is ${parts}, c3 == "\u4e06", c4 == "", c39 == "\u4e4e"`, "", ""))
    const verdict = (s: string) => outcome(() => h.parse(schemas["T"]!, `T("${s}")`))
    expect(["\u4e06\u4e4e", "\u4e01\u4e06\u4e07\u4e4d\u4e4e\u4e4f", "\u4e06", "\u4e4e", "\u4e06\u4e08\u4e4e", "\u4e4e\u4e06"].map(verdict)).toEqual(["ok", "ok", "rule-rejected", "rule-rejected", "rule-rejected", "rule-rejected"])
  })
})

describe("the meter of loading (spec §14)", () => {
  afterEach(() => vi.restoreAllMocks())
  /** With so few steps allowed, whatever the schema, a small one loads. */
  const allow = (steps: number) => vi.spyOn(LoadCost.prototype, "allowed").mockReturnValue(steps)

  it.each([
    ["names", `type A = { ${list(300, (i) => `f${i}: Int`, ", ")} }`],
    ["spreads", `type E = {}\ntype A = { ${"...E, ".repeat(300)} }`],
    ["instances", `type G a = { x: a, y: a }\n${list(60, (i) => `type A${i} = G B${i} type B${i} = Int `)}`],
    ["terms", `fn no(x) = 1\n${ruled("A", `no(len(s)${" + 1".repeat(200)}) == 1, s != "a"`)}`],
    ["calls", `fn no(x) = 1\nfn f(x) = x + 1\n${ruled("A", `no(${list(60, (i) => `f(${i})`, " + ")}) == 1, s != "a"`)}`],
    ["character sets", `chars c = ${list(100, (i) => `"${String.fromCodePoint(0x4e00 + 2 * i)}"`, " | ")}\ntype A = Int`],
    ["named patterns", `pattern p = {x: "1"}\n${ruled("A", `s is p${` ""`.repeat(400)}`)}`],
    ["positions", ruled("A", `s is "1" "b"*0..200`)],
    ["ambiguity", ruled("A", `s is digit* "1" digit*20`, "1".repeat(21), "")],
    ["examples", ruled("A", "s is digit*", "1".repeat(500))],
  ])("counts %s", (_, text) => {
    expect(outcome(() => compileSchemaFile(text))).toBe("ok")
    allow(400)
    expect(outcome(() => parseSchemaFile(`type E = {}\ntype G a = { ...E, x: a }\ntype A = G Int\n${ruled("T", "s is digit*3, len(s) > 0", "123")}`))).toBe("ok")
    expect(() => parseSchemaFile(text)).toThrow(expect.objectContaining({ code: "step-budget", message: expect.stringContaining("a mistake in the binding, please report it") }))
  })

  it("counts building the schemas, and says where loading stopped", () => {
    const file = parseSchemaFile(`type A = { ${list(300, (i) => `f${i}: Int`, ", ")} }`)
    allow(100)
    expect(outcome(() => fromSchemaFile(file))).toBe("step-budget")
    expect(() => parseSchemaFile(`type A = Int\ntype B = { ${list(300, (i) => `f${i}: Int`, ", ")} }`)).toThrow(expect.objectContaining({ line: 2 }))
    expect(() => parseSchemaFile(`type A = Int\n\n${ruled("B", `s is "1" "b"*0..200`)}`)).toThrow(expect.objectContaining({ line: 3 }))
  })
})

describe("the work of checking", () => {
  it("the length of a default is not counted for each value (rules.md §7.2, literals of the schema)", () => {
    const { schemas } = compileSchemaFile(`type T = closed < T String > by "b" where T(s): s is {x: "1"}? "2", len(x ?? "${"q".repeat(300_000)}") != 7, x ?? "${"q".repeat(300_000)}" != "${"q".repeat(299_999)}r" ok T("2") bad T("")\ntype R = Array T\n`)
    const values = parse(`[${"T(\"2\"),".repeat(20_000)}]`)
    expect(cpuSeconds(() => h.decode(schemas["R"]!, values))).toBeLessThan(3)
  }, 60_000)

  it("a value inside many ruled types is decoded once for their rules", () => {
    const depth = 250
    const nest = (k: number, inner = `"x"`): string => (k < 0 ? inner : `N${k}(${nest(k - 1, inner)}, 1)`)
    const { file } = compileSchemaFile(list(depth, (i) =>
      `type N${i} = closed < N${i} ${i === 0 ? "(Array Int)" : `N${i - 1}`} Int > by "b" where N${i}(_, n): n > 0 ok N${i}(${nest(i - 1, "[]")}, 1) bad N${i}(${nest(i - 1, "[]")}, 0)\n`))
    const values = parseWithLocations(nest(depth - 1, `[${"1,".repeat(50_000)}]`))
    expect(cpuSeconds(() => expect(checkData(file, `N${depth - 1}`, values)).toEqual([]))).toBeLessThan(3)
    expect(checkData(file, "N2", parseWithLocations(nest(2, "[]").replace("N0([], 1)", "N0([], 0)")))).toMatchObject([{ code: "rule-rejected", path: "$[0][0]", type: "./schema#N0" }])
  }, 60_000)

  it("characters are code points in the count of steps", () => {
    const smile = "\u{1F600}"
    const { schemas } = compileSchemaFile(`chars c = "a" | "${smile}"\n` + ruled("T", `s is c* "a" c*30`, `a${smile.repeat(30)}`, ""))
    const text = `T("${smile.repeat(5000)}a${smile.repeat(30)}")`
    expect(outcome(() => h.decode(schemas["T"]!, parse(text)))).toBe("ok")
    expect(outcome(() => h.parse(schemas["T"]!, text))).toBe("ok")
  })
})

describe("verdicts", () => {
  it.each(["constructor", "toString", "valueOf", "hasOwnProperty", "__proto__"])("a character set, a pattern or a function may be named %s, as other names", (name) => {
    expect(outcome(() => compileSchemaFile(`chars ${name} = "1"\n` + ruled("T", `s is ${name}`)))).toBe("ok")
    expect(outcome(() => compileSchemaFile(`pattern ${name} = "1"\n` + ruled("T", `s is ${name}`)))).toBe("ok")
    expect(outcome(() => compileSchemaFile(`fn ${name}(x) = x\n` + ruled("T", `${name}(len(s)) == 1`, "1", "12")))).toBe("ok")
    expect(outcome(() => compileSchemaFile(ruled("T", `s is ${name}`)))).toBe("rule-invalid")
    expect(outcome(() => compileSchemaFile(ruled("T", `${name}(1) > 0`)))).toBe("rule-invalid")
  })

  it("defaults and literals of the schema compare by their characters", () => {
    const { schemas } = compileSchemaFile(ruled("T", `s is {x: "1"}? {y: "2"*}, x ?? "zz" == "zz", x ?? "zz" in {"a", "zz"}, len(x ?? "ab") == 2, "a" != "b", len("abc") == 3, len(y ?? "q") < 3`, "2", "1"))
    const verdict = (s: string) => outcome(() => h.parse(schemas["T"]!, `T("${s}")`))
    expect(["", "2", "22", "222", "1", "12"].map(verdict)).toEqual(["ok", "ok", "ok", "rule-rejected", "rule-rejected", "rule-rejected"])
  })

  it("a tag clause rejects a payload, also an empty record and in a case that a spread copied (rules.md §9.1)", () => {
    const { file, schemas } = compileSchemaFile(`type A = < T { a?: Int } | W Int >\ntype B = < ...A | U > by "b" where tag is upper ok U bad Ub\n`)
    for (const text of ["T {}", "T { a: 1 }", "W(1)"]) {
      expect(outcome(() => h.parse(schemas["B"]!, text)), text).toBe("rule-rejected")
      expect(checkText(file, "B", text).issues.map((i) => i.code), text).toEqual(["rule-rejected"])
    }
    expect(outcome(() => h.parse(schemas["B"]!, "U"))).toBe("ok")
  })

  it("an unlisted tag isn't shown where the type holds a secret: it may be the secret (spec §15)", () => {
    const { file } = compileSchemaFile("type T = < Key (Secret String) | Listed >\n")
    const [issue] = checkText(file, "T", "Hunter2").issues
    expect(issue).toMatchObject({ severity: "hint", code: "unlisted-tag", path: "$", start: 0, end: 1 })
    expect(JSON.stringify(issue)).not.toMatch(/hunter/i)
  })

  it("the doc comment and source of a definition are its own, with others on the line", () => {
    const { definitions } = parseSchemaFile("// one\n// two\n@deprecated type A = Int type B = Int // after\ntype C = Int\n\n// far\n\n// four\ntype D = Int")
    expect(definitions.map((d) => [d.doc, d.source])).toEqual([
      ["one\ntwo", "// one\n// two\n@deprecated type A = Int"],
      ["", "type B = Int"],
      ["", "type C = Int"],
      ["four", "// four\ntype D = Int"],
    ])
  })
})

describe("declarations", () => {
  const typeOf = (declarations: string, name: string) => new RegExp(`type ${name.replace("$", "\\$")}<H\\$ = \\{\\}> = (.*);`).exec(declarations)?.[1]

  it("a large type that spreads bring to several places is written once", () => {
    const diamond = (n: number) => `type R0 = { x: Int }\n` + list(n, (i) => `type R${i + 1} = { a: { ...R${i} }, b: { ...R${i} } }\n`)
    // A small one is written out in each place.
    expect(typeOf(schemaDeclarations(parseSchemaFile(diamond(1))), "R1")).toBe(`{ readonly a: { readonly x: h$.Host<H$, "prelude#Int", bigint> }; readonly b: { readonly x: h$.Host<H$, "prelude#Int", bigint> } }`)
    const large = schemaDeclarations(parseSchemaFile(diamond(128)))
    expect(large.length).toBeLessThan(500_000)
    expect(typeOf(large, "R128")).toMatch(/ readonly a: Shared\$\d+<H\$>[ ;]/)
    expect(typeOf(large, "Shared$1")).toMatch(/^\{ readonly a: /)
    expect(large).not.toContain("export type Shared$")
  })

  it("follows references in loops, and names a record that is a case of itself", () => {
    const chain = parseSchemaFile(list(30_000, (i) => `type C${i} = { x?: C${i + 1} }\n`) + "type C30000 = Int\n")
    expect(typeOf(schemaDeclarations(chain), "C0")).toBe(`{ readonly x?: h$.Host<H$, "./schema#C1", C1<H$>> }`)
    expect(typeOf(schemaDeclarations(parseSchemaFile("type C = { s?: < S C > }")), "C")).toBe(`{ readonly s?: { readonly _tag: "S" } & C<H$> | h$.Unknown }`)
  })

  it("refuses a schema whose names would fill too much text", () => {
    const text = `type R = { "${"k".repeat(200_000)}": Int }\n` + list(1000, (i) => `type S${i} = { ...R }\n`)
    expect(() => schemaDeclarations(parseSchemaFile(text))).toThrow("the declarations of this schema would be too long")
  })
})

describe("what a loaded schema says", () => {
  const files: Record<string, string> = {
    "./a": `import ./b (Old)\ntype A = { x: Old, @since y: Int }\n`,
    "./b": `@deprecated type Old = Int\ntype Loop = { l: Loop }\n`,
  }
  const resolver: ModuleResolver = { resolve: (module) => ({ key: module, id: module, text: files[module]! }) }

  it("warnings file by file, the entry file's first (spec §14)", () => {
    const file = parseSchemaFile(`import ./a (A)\ntype Root = { @new a: A }\n`, { resolver })
    expect(file.files.map((f) => [f.id, f.warningCount, f.warnings.map((w) => `${w.code} ${w.line}:${w.column}`)])).toEqual([
      ["./schema", 1, ["unknown-attribute 2:15"]],
      ["./b", 1, ["uninhabited-type 2:6"]],
      ["./a", 2, ["deprecated 2:15", "unknown-attribute 2:20"]],
    ])
    expect(file.warnings).toBe(file.files[0]!.warnings)
  })

  it("at most 200 warnings for all files together, the others counted", () => {
    const many = (n: number) => `type M = { ${list(n, (i) => `@x f${i}: Int`, ", ")} }\n`
    const file = parseSchemaFile(`import ./m (M)\ntype Root = { ${list(150, (i) => `@x f${i}: M`, ", ")} }\n`, { resolver: { resolve: () => ({ key: "m", id: "./m", text: many(100) }) } })
    expect(file.files.map((f) => [f.warnings.length, f.warningCount])).toEqual([[150, 150], [50, 100]])
  })

  it("the compile report, in lines sorted (test-suite/rules/formats.md, Appendix B)", () => {
    const report = compileReport(parseSchemaFile(`import ./a (A)\ntype Root = { a: A }\n`, { resolver }))
    expect(report).toBe("cost 384 12 0\ntype ./a#A 5 0\ntype ./b#Loop 3 0\ntype ./b#Old 1 0\ntype ./schema#Root 3 0")
    expect(() => compileReport({} as never)).toThrow(TypeError)
  })
})

describe("Schema.compile", () => {
  it("looks at each generic type once, not at each of its possible uses", () => {
    // Each type names the one before twice, with other arguments: 2ⁿ instances, if a type without parameters asked for them.
    const chain = (n: number) => `import std/time (Date)\ntype P a b = { x?: a, y?: b, on?: Date }\ntype D0 a = { v?: a }\n${list(n, (i) => `type D${i + 1} a = { l?: D${i} (P a Int), r?: D${i} (P Int a) }`, "\n")}\ntype Root = { d: D2 Int }\n`
    const sources = Sources.make("x.schema.haus", { "x.schema.haus": chain(100) })
    if (sources._tag === "Failure") throw sources.failure
    expect(Schema.compile(sources.success)._tag).toBe("Success")
  })
})
