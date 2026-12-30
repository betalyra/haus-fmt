import { describe, expect, it } from "@effect/vitest"
import { Effect } from "effect"
import { compileSchemaFile, format, inferenceProblems, inferSchema, MAX_INFERENCE_PROBLEMS, parse, parseAll, parseDocument, parseWithLocations, stringify, infer, printShape } from "../src/index.js"
import * as h from "../src/schema.js"
import { suiteJson } from "./suite-json.js"
import { decode, fixtures, repoFile, schemaText } from "./haus.js"

const files = [
  ...fixtures("valid").map(({ name, bytes }) => ({ name, bytes })),
  ...["syntax-tour.haus", "events.haus", "person.haus", "thread.haus", "filesystem.haus", "settings-ui.haus", "user-update.haus"].map((name) => ({ name, bytes: repoFile(name) })),
]

describe("format: the stream option (spec §11)", () => {
  const one = "// log\nPaged { n: 1 } // first"
  const styles = [
    ["pretty", "// log\nPaged {\n  n: 1,\n}, // first\n"],
    ["compact", "Paged { n: 1 },\n"],
    ["minimised", "Paged{n:1},\n"],
  ] as const
  it.each(styles)("%s: a comma after a single value", (style, want) => {
    const { values, comments } = parseDocument(one)
    expect(format(values, { style, stream: true, source: one, comments })).toBe(want)
    // From values: the same, without the comments.
    expect(format(parseAll(one), { style, stream: true })).toBe(want.replace("// log\n", "").replace(" // first", ""))
    // Without it, none.
    expect(format(parseAll(one), { style })).not.toMatch(/,\n$/)
  })
  it("more than one value, or none, are written as without it; stringify ignores it", () => {
    for (const style of ["pretty", "compact", "minimised"] as const) {
      expect(format(parseAll("1, Paged { n: 1 }"), { style, stream: true })).toBe(format(parseAll("1, Paged { n: 1 }"), { style }))
      expect(format([], { style, stream: true })).toBe("")
      expect(stringify(parseAll("[1]")[0]!, { style, stream: true })).toBe(stringify(parseAll("[1]")[0]!, { style }))
    }
  })
  it("the schema writer of a file takes it too", () => {
    const Paged = h.Record({ n: h.Int32 })
    for (const style of ["pretty", "compact", "minimised", undefined] as const) {
      const opts = style === undefined ? {} : { style }
      expect(h.formatAll(Paged, [{ n: 1 }], { ...opts, stream: true })).toMatch(/,\n$/)
      expect(h.formatAll(Paged, [{ n: 1 }], opts)).not.toMatch(/,\n$/)
      expect(h.formatAll(Paged, [{ n: 1 }, { n: 2 }], { ...opts, stream: true })).toBe(h.formatAll(Paged, [{ n: 1 }, { n: 2 }], opts))
    }
  })
})

describe("format: round trip and idempotence", () => {
  it.effect.each(files)("$name", ({ bytes }) =>
    Effect.gen(function* () {
      const src = yield* decode(bytes)
      const values = parseAll(src)
      for (const out of [format(values), format(parseWithLocations(src), { source: src })]) {
        // Same data after formatting…
        expect(parseAll(out).map(suiteJson)).toEqual(values.map(suiteJson))
        // …and formatting the output again changes nothing.
        expect(format(parseWithLocations(out), { source: out })).toBe(out)
      }
    }))
})

describe("format: comments are kept", () => {
  const withComments = (src: string) => {
    const { values, comments } = parseDocument(src)
    return { out: format(values, { source: src, comments }), values, comments }
  }
  const commentTexts = (src: string) => {
    const { comments } = parseDocument(src)
    // The output has LF line endings, in comments too.
    return comments.map(([s, e]) => src.slice(s, e).replaceAll("\r", ""))
  }

  it.effect.each(files)("$name", ({ bytes }) =>
    Effect.gen(function* () {
      const src = yield* decode(bytes)
      const { out, values } = withComments(src)
      expect(parseAll(out).map(suiteJson)).toEqual(values.map(suiteJson))
      expect(commentTexts(out)).toEqual(commentTexts(src))
      expect(withComments(out).out).toBe(out)
    }))

  it("places leading, trailing and dangling comments", () => {
    const src = `// header

{
  // about name
  name: "Jan", // trailing
  /* inline */ age: 3,

  tags: [
    1, // one
    // end of list
  ],
  // end of record
}
`
    expect(withComments(src).out).toBe(`// header

{
  // about name
  name: "Jan", // trailing
  /* inline */
  age: 3,

  tags: [
    1, // one
    // end of list
  ],
  // end of record
}
`)
  })

  it("keeps a block comment after an entry", () => {
    expect(withComments("{ a: 1 /* why */, b: 2 }").out).toBe("{\n  a: 1, /* why */\n  b: 2,\n}\n")
  })

  it("keeps a comment-only file", () => {
    expect(withComments("// nothing\n").out).toBe("// nothing\n")
  })
})

describe("format: pretty (default)", () => {
  const fmt = (src: string) => format(parseAll(src))

  it("puts every record entry on its own line, keeps short scalar arrays and positional payloads inline", () => {
    expect(fmt('Person { name: "John Doe", tags: ["a"], price: Money(7.90, EUR), empty: {}, none: [] },')).toBe(
      'Person {\n  name: "John Doe",\n  tags: ["a"],\n  price: Money(7.90, EUR),\n  empty: {},\n  none: [],\n}\n',
    )
  })

  it("writes streams with a comma after every item and a blank line between multi-line items", () => {
    expect(fmt("A, B { x: 1 }, C")).toBe("A,\nB {\n  x: 1,\n},\n\nC,\n")
  })

  it("quotes keys only when needed and escapes minimally", () => {
    expect(fmt('{ "content-type": "a\\"b", ok: "\\u{202E}" }')).toBe('{\n  "content-type": "a\\"b",\n  ok: "\\u{202E}",\n}\n')
  })

  it("uses block strings for multi-line text, escaping quote runs", () => {
    const src = '{ text: "line 1\\nsay \\"\\"\\"hi\\"\\"\\"\\n" }'
    const out = fmt(src)
    expect(out).toBe('{\n  text: """\n    line 1\n    say \\"""hi\\"""\n\n    """,\n}\n')
    expect(parseAll(out).map(suiteJson)).toEqual(parseAll(src).map(suiteJson))
  })

  it("ends no block-string line in a space or tab: the last one is an escape (spec §11)", () => {
    const value = parse(String.raw`"a \nb  \n   \nc\t\n\t\nd \t\ne"`)
    expect(format([value])).toBe('"""\n  a\\u{20}\n  b \\u{20}\n    \\u{20}\n  c\\t\n  \\t\n  d \\t\n  e\n  """\n')
    expect(parse(format([value]).replace(/[ \t]+$/gm, ""))).toEqual(value)
  })

  it("writes U+2028 and U+2029 as escapes in every layout, also in a kept spelling (spec §11)", () => {
    const src = String.raw`{ "k\u{2028}": "a\u{2029}", b: "x\u{2028}\ny" }`
    const { values, comments } = parseDocument(src)
    for (const style of ["pretty", "compact", "minimised"] as const) {
      for (const out of [format(values, { style, source: src, comments }), format(parseAll(src), { style })]) {
        expect(out).not.toMatch(/[\u2028\u2029]/)
        expect(parseAll(out).map(suiteJson)).toEqual(parseAll(src).map(suiteJson))
      }
    }
    expect(format(values, { style: "minimised", source: src })).toBe(String.raw`{"k\u{2028}":"a\u{2029}",b:"x\u{2028}\ny"}` + "\n")
  })

  it("breaks a long positional payload", () => {
    expect(format(parseAll('Pair("aaaaaaaaaaaaaaaaaaaa", "bbbbbbbbbbbbbbbbbbbb")'), { width: 30 })).toBe(
      'Pair(\n  "aaaaaaaaaaaaaaaaaaaa",\n  "bbbbbbbbbbbbbbbbbbbb",\n)\n',
    )
  })

  it("keeps the original spelling of numbers and strings when given the source", () => {
    const src = '{a:0xFF,b:1_000,c:"\\u{41}"}'
    expect(format(parseWithLocations(src), { source: src })).toBe('{\n  a: 0xFF,\n  b: 1_000,\n  c: "\\u{41}",\n}\n')
    expect(format(parseAll(src))).toBe('{\n  a: 255,\n  b: 1000,\n  c: "A",\n}\n')
  })
})

describe("format: compact (one item per line)", () => {
  it.effect.each(files)("$name round-trips with one item per line", ({ bytes }) =>
    Effect.gen(function* () {
      const values = parseAll(yield* decode(bytes))
      const out = format(values, { style: "compact" })
      expect(parseAll(out).map(suiteJson)).toEqual(values.map(suiteJson))
      expect(format(parseAll(out), { style: "compact" })).toBe(out)
      expect(out.split("\n").filter(Boolean)).toHaveLength(values.length)
    }))

  it("writes each item on one readable line", () => {
    expect(format(parseAll('Person { name: "John Doe", age: 30, type: Engineer }, Person { name: "Jane", text: """\n  a\n  b\n  """ }'), { style: "compact" })).toBe(
      'Person { name: "John Doe", age: 30, type: Engineer },\nPerson { name: "Jane", text: "a\\nb" },\n',
    )
  })

  it("stringify", () => {
    expect(stringify(parseAll('{ a: [1, 2], b: Some("y"), c: {} }')[0]!, { style: "compact" })).toBe('{ a: [1, 2], b: Some("y"), c: {} }')
  })
})

describe("format: minimised (compact without whitespace)", () => {
  it("writes the spec's example", () => {
    const src = 'Person { name: "John Doe", age: 30, type: Engineer }, Person { name: "Jane Smith", age: 28, type: Designer }'
    expect(format(parseAll(src), { style: "minimised" })).toBe('Person{name:"John Doe",age:30,type:Engineer},\nPerson{name:"Jane Smith",age:28,type:Designer},\n')
  })

  it("keeps spellings, drops comments", () => {
    const src = '// c\n{ a: 1_000, /* c */ b: 0xFf, c: x"9f86 d081", d: Pair(1, [2, 3]), e: Tag { x: {} } } // c\n'
    const { values, comments } = parseDocument(src)
    expect(format(values, { style: "minimised", source: src, comments })).toBe('{a:1_000,b:0xFf,c:x"9f86 d081",d:Pair(1,[2,3]),e:Tag{x:{}}}\n')
  })

  it("writes values with no source text as compact does", () => {
    const v = parse('{ a: 1_000, b: 0xFF, c: x"0B 34", d: "a\\nb", "x-y": [] }')
    expect(stringify(v, { style: "minimised" })).toBe('{a:1000,b:255,c:x"0b34",d:"a\\nb","x-y":[]}')
    expect(stringify(v, { style: "minimised" })).toBe(stringify(v, { style: "compact" }).replace(/(?<=[,:{]) | (?=})/g, ""))
  })
})

describe("infer", () => {
  it("unifies variants seen at the same position", () => {
    const values = parseAll('Person { name: "John", age: 30, type: Engineer }, Person { name: "Jane", age: 28, type: Designer }')
    const { root } = infer(values)
    expect(printShape(root)).toBe("< Person { name: String, age: Int, type: < Engineer | Designer > } >")
  })

  it("handles deep nesting and names std/time types", () => {
    const values = parseAll(`
      A { jobs: [Job { from: Date("2020-01-01"), to: None, pay: Money(1.50, EUR), role: Dev { langs: [Rust] } }] },
      A { jobs: [Job { from: Date("2021-01-01"), to: Some(Date("2022-01-01")), pay: Money(2, GBP), role: Ops { oncall: True } }] },
    `)
    expect(printShape(infer(values).root, { width: 200 })).toBe(
      "< A { jobs: Array < Job { from: Date, to: Maybe Date, pay: Money, role: < Dev { langs: Array < Rust > } | Ops { oncall: Bool } > } > } >",
    )
  })

  it("marks fields missing somewhere as optional, detects Bool, Maybe and Decimal", () => {
    const values = parseAll("{ a: 1, ok: True, n: None }, { a: 1.5, ok: False, n: Some(2), extra: [\"x\"] }")
    expect(printShape(infer(values).root)).toBe("{ a: Decimal, ok: Bool, n: Maybe Int, extra?: Array String }")
  })

  it("maps every value to the shape of its position", () => {
    const values = parseAll("{ type: Engineer }, { type: Designer }")
    const { shapeOf } = infer(values)
    const first = values[0]!
    const type = first.kind === "record" ? first.fields.get("type")! : first
    expect(printShape(shapeOf.get(type)!)).toBe("< Engineer | Designer >")
  })

  it("writes a schema document", () => {
    expect(schemaText(parseAll("A, B"))).toContain("type Root = Stream Item")
  })
})

describe("infer: where no schema type fits, inference fails", () => {
  const problems = (text: string) => {
    const r = inferSchema(parseAll(text))
    if (r._tag === "Success") throw new Error(`expected a failure, got:\n${r.success}`)
    return r.failure.problems.map((p) => `${p.kind} ${p.path}`)
  }

  it("several kinds at one position, wherever it is", () => {
    expect(problems('12, "12n"')).toEqual(["mixed-kinds $[*]"])
    expect(problems('[12, "12n"]')).toEqual(["mixed-kinds $[*]"])
    expect(problems('{ error: "x" }, { error: True }')).toEqual(["mixed-kinds $[*].error"])
    expect(problems('{ m: { "pt-BR": 1 } }, { m: { "pt-BR": "a" } }')).toEqual(['mixed-kinds $[*].m["pt-BR"]'])
    expect(problems('[Pair(1, "a"), Pair("b", 2.5)]')).toEqual(["mixed-kinds $[*][0]", "mixed-kinds $[*][1]"])
    expect(problems("[Box { v: [1] }, Box { v: Red }]")).toEqual(["mixed-kinds $[*].v"])
    expect(problems('[Some(1), Some("a")]')).toEqual(["mixed-kinds $[*][0]"])
  })

  it("names the kinds and suggests a variant", () => {
    const r = inferSchema(parseAll('{ id: 12 }, { id: "12n" }'))
    expect(r._tag === "Failure" && r.failure.problems[0]!.message).toBe(
      "String and Int seen here; a schema has no untagged unions: use a variant, e.g. < Text String | Num Int >",
    )
    expect(r._tag === "Failure" && r.failure.message).toBe(
      "no schema fits this data as it is:\n  $[*].id: String and Int seen here; a schema has no untagged unions: use a variant, e.g. < Text String | Num Int >",
    )
  })

  it("gives at most MAX_INFERENCE_PROBLEMS problems, counts the rest, and cuts long keys in their paths", () => {
    const fields = Array.from({ length: MAX_INFERENCE_PROBLEMS + 50 }, (_, i) => `a${i}: [1, "x"]`).join(", ")
    const r = inferSchema(parseAll(`{ ${fields} }`))
    if (r._tag === "Success") throw new Error("expected a failure")
    expect(r.failure.problems).toHaveLength(MAX_INFERENCE_PROBLEMS)
    expect(r.failure.more).toBe(50)
    expect(r.failure.message).toContain("…and 50 more not shown")
    expect(problems(`{ ${"k".repeat(60)}: [1, "x"] }`)).toEqual([`mixed-kinds $["${"k".repeat(39)}…"][*]`])
  })

  it("a tag seen in several payload forms", () => {
    expect(problems("[A, A(1)]")).toEqual(["tag-forms $[*]"])
    expect(problems("[P(1), P(1, 2)]")).toEqual(["tag-forms $[*]"])
    expect(problems('[A, A(1), B { x: 1 }, B, C("c")]')).toEqual(["tag-forms $[*]", "tag-forms $[*]"])
  })

  it("nothing to infer from: an empty array, a Maybe only seen as None", () => {
    // Not a conflict: the schema is written, with a comment at each place to fill in.
    const gaps = (text: string) => inferenceProblems(infer(parseAll(text))).map((p) => `${p.kind} ${p.path}`)
    expect(gaps("[]")).toEqual(["no-element $[*]"])
    expect(gaps("{ tags: [], next: None }")).toEqual(["no-element $.tags[*]", "only-none $.next"])
    expect(gaps("[None, None]")).toEqual(["only-none $[*]"])
    const schema = schemaText(parseAll("{ tags: [], next: None }"))
    expect(schema).toContain("tags: Array Any,  // no element seen: replace Any with the element type")
    expect(schema).toContain("next: Maybe Any,  // only None seen: replace Any with the type in Some")
    expect(schemaText([])).toContain("type Root = Stream Item")
  })

  it("every problem at once, shallow ones first, each position once, inside recursive types too", () => {
    const mixed = '{ a: [1, "x"], b: { c: [] } }, { a: [], b: { c: [] }, d: None }'
    expect(inferenceProblems(infer(parseAll(mixed))).map((p) => `${p.kind} ${p.path}`)).toEqual([
      "only-none $[*].d",
      "mixed-kinds $[*].a[*]",
      "no-element $[*].b.c[*]",
    ])
    // Only the conflict keeps the data from having a schema.
    expect(problems(mixed)).toEqual(["mixed-kinds $[*].a[*]"])
    // A Comment nested in a Comment shares one shape: one problem, at its shortest path.
    expect(problems('Comment { text: "a", replies: [Comment { text: 1, replies: [] }] }')).toEqual(["mixed-kinds $.text"])
  })

  it("what isn't a conflict still infers", () => {
    expect(schemaText(parseAll("[1, 2.5]"))).toContain("Array Decimal")
    expect(schemaText(parseAll("[None, Some(1)]"))).toContain("Array (Maybe Int)")
    expect(schemaText(parseAll("{ a: 1 }, { a: 2, b: [Red] }, { a: 3, b: [Green] }"))).toContain("b?: Array < Red | Green >")
  })
})

describe("infer with allowAny: positions holding several kinds", () => {
  // A schema has no untagged unions: such a position is `Any`, with a comment
  // at the end of its line naming the kinds and suggesting a variant.
  const body = (text: string) => schemaText(parseAll(text), { allowAny: true }).replace(/^(\/\/.*\n)+\n/, "")
  const loads = (text: string) => {
    const values = parseAll(text)
    const schema = compileSchemaFile(schemaText(values, { allowAny: true })).schemas[values.length > 1 ? "Item" : "Root"]!
    for (const v of values) h.decode(schema, v)
  }

  it("at the top level", () => {
    expect(body('12, "12n"')).toBe(
      "type Item =\n  Any  // String | Int: use a variant, e.g. < Text String | Num Int >\n\ntype Root = Stream Item\n",
    )
    loads('12, "12n"')
  })

  it("as an array element", () => {
    expect(body('[12, "12n"]')).toBe("type Root =\n  Array Any  // String | Int: use a variant, e.g. < Text String | Num Int >\n")
    loads('[12, "12n"]')
  })

  it("as a record field: the record breaks so the comment sits on the field's line", () => {
    expect(body('{ id: 12, name: "a" }, { id: "12n", name: "b" }')).toBe(
      "type Item =\n  {\n    id: Any,  // String | Int: use a variant, e.g. < Text String | Num Int >\n    name: String,\n  }\n\ntype Root = Stream Item\n",
    )
    loads('{ id: 12, name: "a" }, { id: "12n", name: "b" }')
    loads('[{ a: { b: [1, x"00"] } }]')
  })

  it("in a variant payload", () => {
    expect(body('[Pair(1, "a"), Pair("b", 2.5), Box { v: [1] }, Box { v: Red }, None]')).toBe(
      [
        "type Root =",
        "  Array <",
        "    | Pair Any Any  // String | Int: use a variant, e.g. < Text String | Num Int >; String | Decimal: use a variant, e.g. < Text String | Num Decimal >",
        "    | Box {",
        "        v: Any,  // Array … | Red: use a variant, e.g. < List (Array …) | Red >",
        "      }",
        "    | None",
        "  >",
        "",
      ].join("\n"),
    )
    loads('[Pair(1, "a"), Pair("b", 2.5), Box { v: [1] }, Box { v: Red }, None]')
  })

  it("names records, tags and Maybe among the kinds", () => {
    expect(printShape(infer(parseAll('[{ a: 1 }, Some(1), "x"]')).root)).toBe(
      "Array Any  // String | { … } | Some …: use a variant, e.g. < Text String | Rec { … } | Some … >",
    )
    loads('[{ a: 1 }, Some(1), "x"]')
  })

  it("where no value was seen: Any, with a comment", () => {
    expect(body("[]")).toBe("type Root =\n  Array Any  // no element seen: replace Any with the element type\n")
    loads("[]")
    expect(body("[None, None]")).toBe("type Root =\n  Array (Maybe Any)  // only None seen: replace Any with the type in Some\n")
    loads("[None, None]")
    expect(body("{ a: [], b: None }")).toBe(
      [
        "type Root =",
        "  {",
        "    a: Array Any,  // no element seen: replace Any with the element type",
        "    b: Maybe Any,  // only None seen: replace Any with the type in Some",
        "  }",
        "",
      ].join("\n"),
    )
    loads("{ a: [], b: None }")
  })

  it("a tag seen with several payload forms is left out of the (open) variant", () => {
    const note = "which no one case takes: left out, so this open variant reads it as an unknown value"
    expect(body("[A, A(1)]")).toBe(`type Root =\n  Array < >  // A seen as A and A(1 value), ${note}\n`)
    loads("[A, A(1)]")
    expect(body('[A, A(1), B { x: 1 }, B(1, 2), B, C("c")]')).toBe(
      [
        "type Root =",
        `  Array <  // A seen as A and A(1 value), ${note}; B seen as B, B { … } and B(2 values), ${note}`,
        "    | C String",
        "  >",
        "",
      ].join("\n"),
    )
    loads('[A, A(1), B { x: 1 }, B(1, 2), B, C("c")]')
    expect(body("[P(1), P(1, 2)]")).toBe(`type Root =\n  Array < >  // P seen as P(1 value) and P(2 values), ${note}\n`)
    loads("[P(1), P(1, 2)]")
  })
})

describe("format options are taken literally (spec §11)", () => {
  const pretty = (text: string, options: { indent?: number; width?: number }) => format(parseAll(text), options)
  it("indent and width 0 mean 0", () => {
    expect(pretty("{ a: { b: [1] } }", { indent: 0 })).toBe("{\na: {\nb: [1],\n},\n}\n")
    expect(pretty("Point(1, 2)", { width: 0 })).toBe("Point(\n  1,\n  2,\n)\n")
    expect(pretty("[1, 2]", { width: 0 })).toBe("[\n  1,\n  2,\n]\n")
    expect(pretty("Point(1, 2)", { indent: 0, width: 0 })).toBe("Point(\n1,\n2,\n)\n")
    expect(pretty("{ a: Point(1, 2) }", { width: 0 })).toBe("{\n  a: Point(\n    1,\n    2,\n  ),\n}\n")
  })

  it.each([{ width: -1 }, { indent: -1 }, { indent: -2, width: 40 }, { indent: 1.5 }, { width: 0.5 }, { width: NaN }, { indent: Infinity }])(
    "rejects %j, a misuse (no §17 code)",
    (options) => {
      expect(() => pretty("{ a: Point(1, 2) }", options)).toThrow(RangeError)
      expect(() => stringify(parse("{ a: Point(1, 2) }"), options)).toThrow(/must be a whole number of at least 0/)
    },
  )
})
