import { readFileSync } from "node:fs"
import { describe, expect, it } from "vitest"
import { fileURLToPath } from "node:url"
import { checkData, checkText, compileSchemaFile, formatPath, MAX_ERRORS, MAX_HINTS, parseSchemaFile, parseWithLocations, schemaFileAt, shownPath } from "../src/index.js"
import * as h from "../src/schema.js"
import { nodeFiles } from "../src/node.js"

const repo = (path: string) => fileURLToPath(new URL(`../../../../${path}`, import.meta.url))
const read = (path: string) => readFileSync(repo(path), "utf8")
/** Options for a schema file of the repo: the official packages are built in. */
const options = (path: string) => schemaFileAt(repo(path), nodeFiles).options

/** Issues as "severity text-at-location: message". */
const issues = (schema: string, data: string, type = "Root") =>
  checkData(parseSchemaFile(schema), type, parseWithLocations(data)).map((i) => `${i.severity} ${data.slice(i.start, i.end)}: ${i.message}`)

describe("checkData", () => {
  it("reports every error by default, and only the first with `first` (spec §14, \"Every error\")", () => {
    const file = parseSchemaFile("type Root = { a: Int, b: String, c: Array Int8, k: Secret { x: Int } }")
    const data = parseWithLocations(`{ nb: 1, a: "x", c: [1, 300, "y"], k: { x: "z" } }`)
    const all = checkData(file, "Root", data)
    expect(all.map((i) => `${i.severity} ${i.code}`)).toEqual([
      "error missing-field", "hint unlisted-field", "error type-mismatch", "error out-of-range", "error type-mismatch", "error invalid-secret",
    ])
    const first = checkData(file, "Root", data, { first: true })
    expect(first.filter((i) => i.severity === "error")).toHaveLength(1)
    // The first error is one of all of them.
    expect(all).toContainEqual(first.find((i) => i.severity === "error"))
    // A secret's error stays one error at the secret, in either mode.
    const secret = checkData(parseSchemaFile("type Root = { k: Secret { x: Int, y: Int } }"), "Root", parseWithLocations(`{ k: { x: "a", y: "b" } }`), { first: true })
    expect(secret.map((i) => i.code)).toEqual(["invalid-secret"])
  })

  it("accepts the examples", () => {
    for (const name of ["thread", "syntax-tour"]) {
      const path = `examples/${name}.schema.haus`
      const found = checkData(parseSchemaFile(read(path), options(path)), "Root", parseWithLocations(read(`examples/${name}.haus`)))
      expect(found.filter((i) => i.severity === "error")).toEqual([])
    }
  })

  it("reports errors at the wrong value", () => {
    const schema = `
      import std/time (Date)
      type Status = closed < Pending | Shipped { tracking: String } >
      type Root = { id: Int, qty: UInt8, day: Date, status: Status, tags: Array String }`
    expect(issues(schema, `{ id: "7", qty: 300, day: Date("2026-02-30"), status: Shiped, tags: ["a", 1] }`)).toEqual([
      `error "7": expected Int, found the string "7"`,
      `error 300: 300 is out of range for UInt8 (0 to 255)`,
      `error "2026-02-30": "2026-02-30" is not a valid Date: the month has no such day`,
      `error Shiped: Shiped is not allowed here: expected one of Pending, Shipped. Did you mean Shipped?`,
      `error 1: expected String, found the number 1`,
    ])
    // One error per missing field, each at the record (spec §14).
    expect(issues(schema, `{ id: 1 }`)).toEqual(["qty", "day", "status", "tags"].map((f) => `error {: missing field ${f}`))
  })

  it("quotes keys and text from the data as messages do (spec §9.2): escaped, at most 40 characters", () => {
    const long = "k".repeat(60)
    const found = issues(`type Root = closed { "a\\u{202E}b": Int, s: Int, "${long}x": Int }`, `{ "a\\u{202E}b": "\\u{2028}", "x\\u{202E}y\\u{85}": 1, "${long}": 1 }`).map((m) => m.slice(m.indexOf(": ") + 2))
    expect(found).toEqual([
      "missing field s",
      `missing field ${"k".repeat(39)}…`,
      `expected Int, found the string "\\u{2028}"`,
      `"x\\u{202E}y\\u{85}" is not a field of this closed record.`,
      `${"k".repeat(39)}… is not a field of this closed record. Did you mean ${"k".repeat(39)}…?`,
    ])
    for (const m of found) expect(m).not.toMatch(/[\u0080-\u009f\u2028\u2029\u202a-\u202e\u2066-\u2069]/)
  })

  it("quotes names of the schema and the tag alike: messages and hints, whatever the case takes (spec §9.2)", () => {
    const long = "T" + "a".repeat(60)
    const shown = `T${"a".repeat(38)}…`
    const schema = `
      type Root = closed < ${long} | R${long} { "a\\u{202E}b": Int } | P${long} Int Int >`
    const found = (data: string) => checkData(parseSchemaFile(schema), "Root", parseWithLocations(data)).flatMap((i) => [i.message, ...(i.hint === undefined ? [] : [i.hint])])
    expect(found(`${long}(1)`)).toEqual([`${shown} takes no payload`, `${shown} takes no payload: write \`${shown}\`.`])
    expect(found(`R${long}(1)`)[1]).toContain(`a record { "a\\u{202E}b": Int }: write`)
    expect(found(`P${long}(1)`)[0]).toBe(`PT${"a".repeat(37)}… takes 2 arguments (Int, Int), found 1`)
    expect(issues("type Root = Int", `X${long}`)).toEqual([`error X${long}: expected Int, found the tag XT${"a".repeat(37)}…`])
  })

  it("shows at most 200 characters of a type, whose text can be exponentially longer than its schema", () => {
    const levels = Array.from({ length: 18 }, (_, i) => `type F${i + 1} a = F${i} (P a a)`).join("\n")
    const file = parseSchemaFile(`type P a b = { l: a, r: b }\ntype F0 a = { v: Array a }\n${levels}\ntype Root = Array (F18 Int)`)
    const start = performance.now()
    const found = checkData(file, "Root", parseWithLocations(`[${"{ v: 5 }, ".repeat(MAX_ERRORS)}]`))
    // Written out, each message had 2 million characters.
    expect(performance.now() - start).toBeLessThan(1000)
    expect(found).toHaveLength(MAX_ERRORS)
    expect(found[0]!.message).toMatch(/^expected Array \(P \(P \(P .*…, found the number 5$/)
    expect(found[0]!.message.length).toBeLessThan(240)
    // A type within that is shown whole.
    expect(issues("type P a b = { l: a, r: b }\ntype Root = Map (P (Maybe Int) (Array < A | B >))", "1")).toEqual(["error 1: expected a record, found the number 1"].map((m) => m.replace("a record", "Map (P (Maybe Int) (Array (one of A, B)))")))
    // Many arguments, many fields: the first ones.
    const many = parseSchemaFile(`type Root = closed < T ${"Int ".repeat(500)} >`)
    const [wrong] = checkData(many, "Root", parseWithLocations("T(1)"))
    expect(wrong!.message).toBe(`T takes 500 arguments (${"Int, ".repeat(10)}…), found 1`)
    expect(wrong!.hint!.length).toBeLessThan(150)
  })

  it("suggests a name only among 100 or fewer, and none for a long one, without looking through it", () => {
    const fields = (n: number) => `closed { ${Array.from({ length: n }, (_, i) => `field${i}?: Int`).join(", ")} }`
    expect(issues(`type Root = ${fields(100)}`, "{ fielt7: 1 }")).toEqual(["error fielt7: fielt7 is not a field of this closed record. Did you mean field7?"])
    expect(issues(`type Root = ${fields(101)}`, "{ fielt7: 1 }")).toEqual(["error fielt7: fielt7 is not a field of this closed record."])
    const tags = (n: number) => `closed < ${Array.from({ length: n }, (_, i) => `Tag${i}`).join(" | ")} >`
    expect(issues(`type Root = ${tags(100)}`, "Tug7")[0]).toContain("Did you mean Tag7?")
    expect(issues(`type Root = ${tags(101)}`, "Tug7")[0]).not.toContain("Did you mean")
    // A key of 4 Mi characters was lowered once per field.
    const file = parseSchemaFile(`type Root = ${fields(1000)}`)
    const data = parseWithLocations(`{ ${"K".repeat(4 * 1024 * 1024).toLowerCase()}: 1 }`)
    const start = performance.now()
    expect(checkData(file, "Root", data).map((i) => i.code)).toEqual(["unknown-field"])
    expect(performance.now() - start).toBeLessThan(1000)
  })

  it("places: the path of every issue (spec §15)", () => {
    const schema = `
      import std/time (Date)
      type Root = { m: Map Int, a: Array (Maybe Int), d: Date, p: closed < P Int { x: Int } | C { r: Int } >, extra?: Int, q: Array C }
      type C = closed < C { r: Int } >`
    const report = checkText(parseSchemaFile(schema), "Root", `{ m: { "pt-BR": "x" }, a: [None, Some("y")], d: Date("2026-02-30"), p: C { r: "z" }, zz: 1, q: [C { s: 1 }] }`)
    expect(report.issues.map((i) => `${i.code} ${i.path}`)).toEqual([
      `type-mismatch $.m["pt-BR"]`, "type-mismatch $.a[1][0]", "invalid-time $.d[0]", "type-mismatch $.p.r", "unlisted-field $.zz", "missing-field $.q[0]", "unlisted-field $.q[0].s",
    ])
  })
})

describe("checkText", () => {
  const stream = parseSchemaFile("type Root = Stream String\ntype One = String")

  it("reads a stream item by item: the items' errors, then the syntax error that ends the check (spec §14)", () => {
    const report = checkText(stream, "Root", `1,\n"ok",\n"ok" "oops"`)
    expect(report.issues.map((i) => [i.code, i.path, i.line, i.column])).toEqual([["type-mismatch", "$[0]", undefined, undefined], ["missing-comma", undefined, 3, 6]])
    expect(checkText(stream, "Root", `1,\n"ok",\n"ok" "oops"`, { first: true }).issues.map((i) => i.code)).toEqual(["type-mismatch"])
  })

  it("a document's syntax error is its only issue", () => {
    expect(checkText(stream, "One", `1 2,`).issues.map((i) => [i.code, i.line, i.column])).toEqual([["missing-comma", 1, 3]])
  })

  it("an unpaired surrogate is the syntax error, after the items before it", () => {
    const report = checkText(stream, "Root", `1,\n"\uD800"`)
    expect(report.issues.map((i) => [i.code, i.path ?? i.line])).toEqual([["type-mismatch", "$[0]"], ["invalid-utf8", 2]])
  })

  it("stops after MAX_ERRORS errors, counting no hints, and says so", () => {
    const file = parseSchemaFile("type Root = Stream { id: Int }")
    const item = `{ a: 1, id: "x" },`
    const under = checkText(file, "Root", item.repeat(MAX_ERRORS))
    expect(under.stopped).toBe(false)
    expect(under.issues.filter((i) => i.severity === "error")).toHaveLength(MAX_ERRORS)
    expect(under.issues.filter((i) => i.severity === "hint")).toHaveLength(MAX_ERRORS)
    const over = checkText(file, "Root", item.repeat(MAX_ERRORS + 5))
    expect(over.stopped).toBe(true)
    expect(over.issues.filter((i) => i.severity === "error")).toHaveLength(MAX_ERRORS)
  })

  it("reports at most MAX_HINTS hints, counted apart from errors, and counts the rest (spec §14, schema.check.hints-cap)", () => {
    const file = parseSchemaFile("type Root = { id: Int }")
    const fields = Array.from({ length: MAX_HINTS + 300 }, (_, i) => `a${i}: 1`).join(", ")
    const report = checkText(file, "Root", `{ id: "x", ${fields} }`)
    expect(report.issues.filter((i) => i.severity === "hint")).toHaveLength(MAX_HINTS)
    expect(report.moreHints).toBe(300)
    // Hints never use up the cap of errors: the error is reported, and the check didn't stop.
    expect(report.issues.filter((i) => i.severity === "error").map((i) => i.code)).toEqual(["type-mismatch"])
    expect(report.stopped).toBe(false)
    // No hint inside a Secret counts.
    const secret = checkText(parseSchemaFile("type Root = { k: Secret { id: Int }, o: {} }"), "Root", `{ k: { ${fields.replace("a0: 1", "id: 1")} }, o: { b: 1 } }`)
    expect(secret.issues.map((i) => i.code)).toEqual(["unlisted-field"])
    expect(secret.moreHints).toBe(0)
  })

  it("counts nothing inside a Secret toward the caps, and checks on after it", () => {
    const bad = (n: number) => `"x", `.repeat(n)
    const file = parseSchemaFile("type Root = { k: Secret (Array Int), a: Array Int, b?: Int }")
    // More errors than the cap in the secret: one error, and the errors after it are found.
    const inside = checkText(file, "Root", `{ k: [${bad(MAX_ERRORS + 50)}], a: [${bad(3)}], b: "y" }`)
    expect(inside.issues.map((i) => `${i.code} ${i.path}`)).toEqual(["invalid-secret $.k", "type-mismatch $.a[0]", "type-mismatch $.a[1]", "type-mismatch $.a[2]", "type-mismatch $.b"])
    expect(inside.stopped).toBe(false)
    // At the cap with the secret's error: every error is reported, so the check didn't stop.
    const last = checkText(file, "Root", `{ a: [${bad(MAX_ERRORS - 1)}], k: [${bad(5)}] }`)
    expect(last.issues).toHaveLength(MAX_ERRORS)
    expect(last.issues.at(-1)!.code).toBe("invalid-secret")
    expect(last.stopped).toBe(false)
    // A secret in a secret, and the first error only.
    const nested = parseSchemaFile("type Root = { k: Secret { p: Secret Int, q: Int }, n: Int }")
    expect(checkText(nested, "Root", `{ k: { p: "a", q: "b" }, n: "c" }`).issues.map((i) => i.path)).toEqual(["$.k", "$.n"])
    expect(checkText(nested, "Root", `{ k: { p: "a", q: "b" }, n: "c" }`, { first: true }).issues.map((i) => i.path)).toEqual(["$.k"])
  })

  it("gives each issue's path whole, and shows long keys cut at 40 (spec §14, schema.check.shown-paths)", () => {
    const key = "k".repeat(41)
    const deep = "x\u202Ey".repeat(30)
    const report = checkText(parseSchemaFile("type Root = Map (Map Int)"), "Root", `{ ${key}: { "${"x\\u{202E}y".repeat(30)}": "no" } }`)
    const [issue] = report.issues
    expect(issue!.path).toBe(formatPath([key, deep]))
    expect(shownPath(issue!)).toBe(`$["${"k".repeat(39)}…"]["${"x\\u{202E}y".repeat(3)}x\\u{202E}…"]`)
    // A syntax error has no path.
    expect(shownPath(checkText(parseSchemaFile("type Root = Int"), "Root", "{").issues[0]!)).toBeUndefined()
  })

  it("open types: unknown fields and tags are hints; closed ones are errors", () => {
    const schema = `
      type Line = { product: String, quantity?: UInt8 }
      type Strict = closed { product: String }
      type Theme = < Light | Dark >
      type Root = { line: Line, strict: Strict, theme: Theme }`
    expect(issues(schema, `{ line: { product: "a", quantiy: 2 }, strict: { product: "b", extra: 1 }, theme: Sepia }`)).toEqual([
      "hint quantiy: quantiy is not in the schema; a reader ignores it. Did you mean quantity?",
      "error extra: extra is not a field of this closed record.",
      "hint Sepia: Sepia is not in the schema; a reader keeps it as an unknown value.",
    ])
  })

  it("< > means any tag: no hint for the tags it holds", () => {
    const schema = `
      type Currency = < >
      type Root = { currency: Currency }`
    expect(issues(schema, `{ currency: EUR }`)).toEqual([])
  })

  it("streams, positional payloads, Maybe and recursion", () => {
    const schema = `
      type Point = closed < Point Float64 Float64 >
      type Tree = closed < Node { value: Int, children: Array Tree } >
      type Item = { at: Point, tree: Tree, nick: Maybe String }
      type Root = Stream Item`
    expect(issues(schema, `{ at: Point(1, 2), tree: Node { value: 1, children: [] }, nick: None },\n{ at: Point(1), tree: Node { value: 1, children: [Node { value: "x", children: [] }] }, nick: "n" },`)).toEqual([
      "error Point(1): Point takes 2 arguments (Float64, Float64), found 1",
      `error "x": expected Int, found the string "x"`,
      `error "n": expected None or Some(…) (Maybe String), found the string "n"`,
    ])
  })

  it("a float literal too large for its type is out of range, as when decoding (spec §15)", () => {
    const schema = `type Root = { f64: Float64, f32: Float32 }`
    const codes = (data: string) => checkData(parseSchemaFile(schema), "Root", parseWithLocations(data)).map((i) => `${i.code} ${data.slice(i.start, i.end)}`)
    expect(codes(`{ f64: 1e400, f32: 1e39 }`)).toEqual(["out-of-range 1e400", "out-of-range 1e39"])
    expect(codes(`{ f64: -1.7976931348623159e308, f32: 3.4028236e38 }`)).toEqual(["out-of-range -1.7976931348623159e308", "out-of-range 3.4028236e38"])
    // The largest values, NaN and the infinities are fine; a tiny number rounds to zero.
    expect(codes(`{ f64: 1.7976931348623157e308, f32: 3.4028235e38 }`)).toEqual([])
    expect(codes(`{ f64: Infinity, f32: NaN }`)).toEqual([])
    expect(codes(`{ f64: 1e-400, f32: -1e-50 }`)).toEqual([])
    expect(issues(schema, `{ f64: 1e400, f32: 1 }`)).toEqual(["error 1e400: 1e400 is too large for Float64"])
  })

  it("a Decimal may be written in hex or binary: the same number (spec §2), decoded alike", () => {
    const schema = `type Root = { d: Decimal, e: Decimal, f: Decimal }`
    const data = `{ d: 0xFF, e: -0b101, f: 1_000.50 }`
    expect(issues(schema, data)).toEqual([])
    expect(h.decode(compileSchemaFile(schema).schemas.Root!, parseWithLocations(data)[0]!)).toEqual({ d: "255", e: "-5", f: "1000.50" })
    expect(issues(schema, `{ d: "0xFF", e: 1, f: 1 }`)).toEqual([`error "0xFF": expected Decimal, found the string "0xFF"`])
  })
})

describe("@deprecated hints (spec §14)", () => {
  const schema = `
    type Root = { lines: Array Line }
    type Line = { @deprecated("use quantity") count?: Int, quantity?: Int, shape?: Shape }
    type Shape = < Circle { r: Float64 } | @deprecated("use Circle") Round Float64 >
  `
  const located = (data: string) =>
    checkData(parseSchemaFile(schema), "Root", parseWithLocations(data)).map((i) => [i.severity, i.code, data.slice(i.start, i.end)])

  it("are at the field (its name in the data, as unlisted-field is) or at the tagged value's tag, wherever they are", () => {
    const data = `{ lines: [{ quantity: 1 }, { count: 2, extra: 1, shape: Round(1.5) }] }`
    expect(located(data)).toEqual([
      ["hint", "deprecated", "count"],
      ["hint", "unlisted-field", "extra"],
      ["hint", "deprecated", "Round"],
    ])
  })
})
