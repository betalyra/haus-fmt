import { parseSchemaFile } from "@haus-fmt/haus/internal"
import { describe, expect, it } from "vitest"
import { suggestAt, type Completion } from "../src/index.js"
import { compileAlone } from "../src/schemas.js"
import { cursor } from "./cursor.js"

const now = new Date(2026, 11, 27, 16, 40)

const home = `[
  { room: "Kitchen", device: Light { brightness: 80 }, at: Date("2026-11-08") },
  { room: "Hall", device: Lock { locked: True, "left side": True }, at: Date("2026-11-09") },
  { room: "Hall", device: Light { brightness: 20 }, note: "This is a long text that nobody wants to write twice.", at: Date("2026-11-09") },
`
const all = (marked: string, schema?: { file: ReturnType<typeof parseSchemaFile>; type: string }): Completion[] => {
  const [text, offset] = cursor(marked)
  return suggestAt(text, offset, { schema, now })
}
/** What the file itself suggests (not the snippets offered everywhere). */
const own = (marked: string) => all(marked).filter((c) => c.kind !== "snippet").map((c) => c.label)

describe("suggestions without a schema", () => {
  it("the keys of similar records, without the ones already there", () => {
    expect(own(`${home}  { |`)).toEqual(["room", "device", "at", "note"])
    expect(own(`${home}  { room: "Bath", |`)).toEqual(["device", "at", "note"])
    expect(own(`${home}  { | room: "Bath" }]`)).toEqual(["device", "at", "note"])
    expect(own(`${home}  { "|": 1 }]`)).toEqual(["room", "device", "at", "note"])
    expect(own(`${home}  { device: Lock { |`)).toEqual(["locked", "left side"])
    expect(all(`${home}  { device: Lock { |`)[1]!.insertText).toBe('"left side": ')
    // The colon is there.
    expect(all(`${home}  { ro|: 1`)[0]!.insertText).toBe("room")
  })

  it("not the value that stands right after the cursor", () => {
    expect(own('[{ a: "x" }, { a: | "y" }]')).toEqual(['"x"'])
  })

  it("tags with their payloads, and short values, the most frequent first", () => {
    expect(own(`${home}  { device: |`)).toEqual(["Light {…}", "Lock {…}"])
    expect(own(`${home}  { room: |`)).toEqual(['"Hall"', '"Kitchen"'])
    expect(own(`${home}  { room: "|" }`)).toEqual(["Hall", "Kitchen"])
    expect(own(`${home}  { device: Light { brightness: |`)).toEqual(["80", "20"])
    // A long text is no name.
    expect(own(`${home}  { note: |`)).toEqual([])
  })

  it("a tag's payload is like the same tag's anywhere", () => {
    expect(own('{ a: Money(1, EUR), b: [Money(2, |')).toEqual(["EUR"])
    expect(own('{ tree: Node { left: Leaf, value: "x" }, more: [Node { |')).toEqual(["left", "value"])
  })

  it("the next item as a skeleton with the fields all have", () => {
    const [item] = all(`${home}  |\n]`)
    expect(item).toMatchObject({ label: "{ room, device, at }", insertText: '{ room: "$1", device: $2, at: Date("$3") }' })
    expect(all('Up { host: "a" },\nUp { host: "b", ms: 3 },\n|')[0]).toMatchObject({ label: "Up {…}", insertText: 'Up { host: "$1" }' })
    expect(all("[Point(1, \"a\"), |")[0]).toMatchObject({ label: "Point(…)", insertText: 'Point($1, "$2")' })
    expect(all("[{ a: 1, b: 1, c: 1, d: 1, e: 1 }, |")[0]!.insertText).toBe("{\n  a: $1,\n  b: $2,\n  c: $3,\n  d: $4,\n  e: $5,\n}")
  })

  it("the text of the file is no snippet", () => {
    expect(all('[{ "$x}": "$1" }, { |')[0]!.insertText).toBe('"\\$x\\}": ')
    expect(all('[{ a: "$1" }, { a: |')[0]!.insertText).toBe('"\\$1"')
  })

  it("values to start from, with today's date", () => {
    const start = (marked: string) => Object.fromEntries(all(marked).filter((c) => c.kind === "snippet").map((c) => [c.label, c.insertText]))
    expect(start("{ a: |")).toMatchObject({ "Date(…)": 'Date("${1:2026-12-27}")', "Money(…)": "Money(${1:0.00}, ${2:EUR})", True: "True" })
    expect(start("{ a: |")["Duration(…)"]).toBeDefined()
    expect(start("{ a: |")["text block"]).toBe('"""\n  $0\n  """')
    expect(start("|")).toEqual({})
    expect(all('{ a: Date("|") }').map((c) => c.label)).toEqual(["2026-12-27"])
  })

  it("nothing in comments and text, and after a finished value", () => {
    for (const text of ["{ a: 1 |", "// |", "/* |", '{ a: """ |', '{ a: x"|', "{ a: Shipped |", "{ a |"]) expect(all(text)).toEqual([])
  })
})

describe("suggestions with a schema", () => {
  const file = parseSchemaFile(`
    import std/time (Date)
    type Root = Stream User
    type User = { name: String, age?: UInt8, password: Secret String, login: Secret Login, tags: Map String, plan: Plan, extra?: Any, born: Date }
    type Login = { user: String, pin: Int }
    type Plan = < Free | Paid { by: String } | Key (Secret String) >
  `)
  const schema = { file, type: "Root" }
  const data = `{ name: "Ada", age: 36, password: "hunter2", login: { user: "ada", pin: 1234 }, tags: { team: "red" }, plan: Paid { by: "Bob" }, other: "seen", extra: Hidden("x"), born: Date("2026-01-01") },
{ plan: Key("swordfish") },
`
  const labels = (marked: string) => all(`${data}${marked}`, schema).map((c) => c.label)

  it("the schema's fields in its order, the required ones first", () => {
    const fields = all(`${data}{ |`, schema).sort((a, b) => (a.sortText < b.sortText ? -1 : 1)).map((c) => c.label)
    expect(fields).toEqual(["name", "password", "login", "tags", "plan", "born", "age?", "extra?"])
  })

  it("the file's values where the schema leaves them open", () => {
    expect(labels("{ name: |")).toEqual(['"…"', '"Ada"', "text block"])
    expect(labels("{ age: |")).toEqual(["36"])
    expect(labels("{ tags: { |")).toEqual(["team"])
    expect(labels("{ tags: { team: |")).toContain('"red"')
    expect(labels("{ plan: |")).toEqual(["Free", "Paid {…}", "Key(…)"])
    expect(labels('{ born: Date("|")')).toEqual(["2026-12-27", "2026-01-01"])
  })

  it("never a value of a Secret, and nothing where the schema says nothing", () => {
    const shown = JSON.stringify(
      ["{ password: |", '{ password: "|"', "{ login: |", "{ login: { user: |", '{ login: { user: "|"', "{ login: { pin: |", "{ plan: Key(|", '{ plan: Key("|"', "{ other: |", "{ extra: Key(|", "{ extra: |"].flatMap((t) => all(data + t, schema)),
    )
    for (const secret of ["hunter2", "ada", "1234", "swordfish", "seen"]) expect(shown).not.toContain(secret)
  })

  it("no Secret either where an open bracket or quote moves it to another place", () => {
    const file = parseSchemaFile("type Root = Stream User\ntype User = { names: Array String, password: Secret String, tags: Map String, extra?: Any }")
    const labels = (marked: string) => all(marked, { file, type: "Root" }).map((c) => c.label)
    const rest = 'password: "hunter2", tags: { team: "red" } },\n{ names: ["Ada"], password: "swordfish", tags: {} }'
    expect(labels(`{ names: [|${rest}`)).toEqual(['"…"', '"Ada"', "text block"])
    expect(labels(`{ names: [\n  ${rest},\n{ names: [|`)).not.toContain('"hunter2"')
    expect(labels(`{ password: | extra: ${rest}`)).toEqual(['"…"'])
    // The quote left open turns the text of the next string into a key.
    expect(labels('{ tags: { | } },\n{ tags: { a: "x }, password: "hunter2: 1" }')).toEqual(["a"])
  })
})

describe("examples of a rule", () => {
  const { file } = compileAlone(`import @haus-fmt/net (Email)
type Root = { mail: Email, more: Array Email, key: Secret Email, code: Maybe Code }
type Code = closed < Code String | Any >
  by "three letters"
  where Code(c): len(c) == 3 otherwise "write three letters"
  ok Code("A$C"), Any
  bad Code("A")
`)
  const labels = (marked: string) => all(marked, { file, type: "Root" }).map((c) => c.label)

  it("are suggested where a value of its type goes", () => {
    expect(labels("{ mail: |")[0]).toBe("Email(…)")
    expect(labels("{ mail: |")).toContain('Email("jan@example.org")')
    expect(labels("{ more: [|")).toContain('Email("jan@example.org")')
    expect(labels("{ mail: |").length).toBeLessThanOrEqual(6)
    // Not again what is suggested anyway; and the text is no snippet.
    expect(labels("{ code: Some(|")).toEqual(["Code(…)", "Any", 'Code("A$C")'])
    expect(all("{ code: Some(|", { file, type: "Root" })[2]!.insertText).toBe('Code("A\\$C")')
  })

  it("never for a secret: one could pass for a real value", () => {
    expect(labels("{ key: |")).toEqual(["Email(…)"])
  })
})
