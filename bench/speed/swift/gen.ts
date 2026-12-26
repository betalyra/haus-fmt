/**
 * The Swift types of the typed tasks. For each source with an exported corpus
 * this writes `Sources/haus-bench-speed/gen/<Source>.swift` from
 * `corpus/<source>.schema.json`, the JSON Schema that Go's and Python's types
 * are generated from, as a Swift programmer would write them for JSONDecoder,
 * and `gen/Types.swift`, which finds the type of a document's root:
 *
 *   String, Int, Float64, Bool   String, Int, Double, Bool
 *   Instant, Date                InstantText, DateText (Typed.swift): the text
 *   Any                          AnyPart (Typed.swift)
 *   an enum                      an enum with the JSON strings as raw values (`TaggedEnum` if a tag of
 *                                the haus schema is spelled otherwise)
 *   Maybe T, field?              T?
 *   Array T, Map V               [T], [String: V]
 *   a record                     a struct with Swift's own Codable conformance
 *   a variant by a member        an enum of the cases' structs, with a conformance for both formats
 *
 * Swift has the same types for haus and JSON. A source with a part it doesn't
 * read (a union told apart by its keys) is measured without them, and the
 * reason is printed.
 *
 *   node gen.ts     # after `bench convert`; HAUS_BENCH_OUT and HAUS_BENCH_SOURCES as the benchmark
 */
import { existsSync, mkdirSync, readdirSync, readFileSync, writeFileSync } from "node:fs"
import { join, resolve } from "node:path"
import { tagName } from "../../size/src/openapi.ts"

const here = import.meta.dirname
const out = process.env["HAUS_BENCH_OUT"] ?? resolve(here, "../../.out")
const gen = join(here, "Sources/haus-bench-speed/gen")

/** The JSON Schema that size/src/jsonschema.ts writes. */
interface Schema {
  readonly $ref?: string
  readonly type?: string | readonly string[]
  readonly format?: string
  readonly enum?: readonly (string | null)[]
  readonly const?: string
  readonly properties?: Readonly<Record<string, Schema>>
  readonly required?: readonly string[]
  readonly additionalProperties?: Schema
  readonly items?: Schema
  readonly anyOf?: readonly Schema[]
  readonly oneOf?: readonly Schema[]
  readonly allOf?: readonly Schema[]
  readonly discriminator?: { readonly propertyName: string }
}

/** `github-rest` → `GithubRest`. */
const pascal = (s: string) => s.split(/[^A-Za-z0-9]+/).filter(Boolean).map((w) => w[0]!.toUpperCase() + w.slice(1)).join("")

/** The Swift case for a tag, as haus names it (`caseName` in swift/Sources/Haus/Codable/Codable.swift): `HTTPError` → `httpError`. */
const caseName = (tag: string): string => {
  let upper = /^[A-Z]*/.exec(tag)![0].length
  if (upper > 1 && /[a-z]/.test(tag[upper] ?? "")) upper -= 1
  return tag.slice(0, upper).toLowerCase() + tag.slice(upper)
}

/** Names that Swift doesn't take as members, even in backticks. */
const NOT_MEMBERS: ReadonlySet<string> = new Set(["self", "Type", "Protocol", "init"])
/** Names that the generated code uses for something else. */
const NOT_TYPES: ReadonlySet<string> = new Set([
  "Any", "AnyPart", "Bool", "Codable", "CodingKey", "DateText", "Decoder", "Double", "Encoder", "InstantText", "Int", "Protocol", "Self", "String", "TaggedEnum", "Type",
])

const quote = (s: string) => JSON.stringify(s)

/** The Swift types of one source, in an enum of its name. */
class Types {
  readonly declarations: string[] = []
  private readonly expressions = new Map<string, string>()
  private readonly names = new Set(NOT_TYPES)
  private readonly definitions: Readonly<Record<string, Schema>>
  private readonly haus: string

  constructor(definitions: Readonly<Record<string, Schema>>, haus: string) {
    this.definitions = definitions
    this.haus = haus
  }

  private newName(base: string): string {
    let name = base
    for (let i = 2; this.names.has(name); i++) name = `${base}${i}`
    this.names.add(name)
    return name
  }

  /** The type of a definition: a declared one, or what it stands for. */
  definition(name: string): string {
    const known = this.expressions.get(name)
    if (known !== undefined) return known
    const schema = this.definitions[name]
    if (schema === undefined) throw new Error(`no definition ${name}`)
    const type = this.type(schema, name, name, () => false)
    this.expressions.set(name, type)
    return type
  }

  /**
   * The type of a schema. `name` is what a type declared for it is called,
   * `within` the definition it is in, and `noneAllowed` whether the haus
   * schema has a `Maybe Any` for a `{}` here, which the JSON Schema doesn't tell.
   */
  private type(s: Schema, name: string, within: string, noneAllowed: () => boolean): string {
    if (s.$ref !== undefined) return this.definition(s.$ref.replace("#/definitions/", ""))
    if (Object.keys(s).length === 0) return noneAllowed() ? "AnyPart?" : "AnyPart"
    if (s.anyOf !== undefined) {
      const item = this.type(s.anyOf[1]!, name, within, () => false)
      return item.endsWith("?") ? item : `${item}?`
    }
    if (Array.isArray(s.type)) return `${this.type({ ...s, type: s.type[0] }, name, within, () => false)}?`
    if (s.discriminator !== undefined) return this.variant(s, s.discriminator.propertyName, name, within)
    if (s.allOf !== undefined) throw new Error(`${name} is a union told apart by its keys`)
    switch (s.type) {
      case "string":
        if (s.enum !== undefined) return this.enumeration(s.enum.filter((x) => x !== null), name)
        return s.format === "date-time" ? "InstantText" : s.format === "date" ? "DateText" : "String"
      case "integer": return "Int"
      case "number": return "Double"
      case "boolean": return "Bool"
      case "array": return `[${this.type(s.items!, `${name}_item`, within, () => false)}]`
      case "object":
        if (s.additionalProperties !== undefined) return `[String: ${this.type(s.additionalProperties, `${name}_value`, within, () => false)}]`
        return this.record(s, name, within)
      default: throw new Error(`${name}: a schema gen.ts doesn't read: ${JSON.stringify(s).slice(0, 100)}`)
    }
  }

  /** Whether the haus schema gives the field `key` of the definition `within` the type `Maybe Any`. */
  private maybeAny(key: string, within: string): boolean {
    const start = this.haus.indexOf(`\ntype ${within} =`)
    const next = this.haus.indexOf("\ntype ", start + 1)
    const text = this.haus.slice(start, next < 0 ? undefined : next)
    const found = [...text.matchAll(/^\s*("?)([^\s"?:]+)\1\??: (Maybe )?Any,$/gm)].filter((m) => m[2] === key).map((m) => m[3] !== undefined)
    if (start < 0 || found.length === 0 || new Set(found).size !== 1) throw new Error(`${within}: can't tell whether ${key} is Any or Maybe Any`)
    return found[0]!
  }

  private record(s: Schema, base: string, within: string): string {
    const name = this.newName(base)
    const required = new Set(s.required)
    const fields = Object.entries(s.properties ?? {}).filter(([, p]) => p.const === undefined).map(([key, p]) => {
      const type = this.type(p, `${name}_${pascal(key)}`, within, () => this.maybeAny(key, within))
      const plain = /^[A-Za-z_][A-Za-z0-9_]*$/.test(key) && !NOT_MEMBERS.has(key)
      const member = plain ? key : `${/^[A-Za-z]/.test(key) ? "" : "_"}${key.replace(/^\+/, "plus").replace(/^-/, "minus").replace(/[^A-Za-z0-9_]/g, "_")}_`
      return { key, member, plain, type: required.has(key) || type.endsWith("?") ? type : `${type}?` }
    })
    if (new Set(fields.map((f) => f.member)).size !== fields.length) throw new Error(`${name}: two fields get the same Swift name`)
    this.declarations.push(
      `struct ${name}: Codable {\n` +
        fields.map((f) => `    let \`${f.member}\`: ${f.type}\n`).join("") +
        (fields.every((f) => f.plain) ? "" : `    enum CodingKeys: String, CodingKey {\n${fields.map((f) => `        case \`${f.member}\`${f.plain ? "" : ` = ${quote(f.key)}`}\n`).join("")}    }\n`) +
        "}\n",
    )
    return name
  }

  /** The cases of values: their Swift names, the JSON strings and the tags. */
  private cases(values: readonly string[], name: string) {
    const cases = values.map((value) => {
      const tag = tagName(value), swift = caseName(tag)
      return { value, tag, swift: NOT_MEMBERS.has(swift) ? `${swift}_` : swift }
    })
    if (new Set(cases.map((c) => c.swift)).size !== cases.length) throw new Error(`${name}: two values get the same Swift case`)
    return cases
  }

  private enumeration(values: readonly string[], base: string): string {
    const name = this.newName(base)
    const cases = this.cases(values, name)
    const same = cases.every((c) => c.tag === c.value)
    const list = cases.map((c) => `    case \`${c.swift}\` = ${quote(c.value)}\n`).join("")
    this.declarations.push(
      same
        ? `enum ${name}: String, Codable {\n${list}}\n`
        : `enum ${name}: String, TaggedEnum {\n${list}` +
          `    enum Tag: String {\n${cases.map((c) => `        case \`${c.swift}\` = ${quote(c.tag)}\n`).join("")}    }\n` +
          `    init(_ tag: Tag) {\n        switch tag {\n${cases.map((c) => `        case .\`${c.swift}\`: self = .\`${c.swift}\`\n`).join("")}        }\n    }\n` +
          `    var tag: Tag {\n        switch self {\n${cases.map((c) => `        case .\`${c.swift}\`: .\`${c.swift}\`\n`).join("")}        }\n    }\n}\n`,
    )
    return name
  }

  /**
   * An enum of the cases' structs. From haus it is read and written as Swift's
   * own conformance does (the case's name is the key of its payload, `_0`);
   * from JSON the member is read first, then the same object as the case's struct.
   */
  private variant(s: Schema, member: string, base: string, within: string): string {
    const name = this.newName(base)
    const branches = s.oneOf!
    const cases = this.cases(branches.map((b) => b.properties![member]!.const!), name)
      .map((c, i) => ({ ...c, payload: this.record(branches[i]!, `${name}_${c.tag}`, within) }))
    const each = (f: (c: (typeof cases)[number]) => string) => cases.map((c) => f(c)).join("")
    this.declarations.push(`enum ${name}: Codable {
${each((c) => `    case \`${c.swift}\`(${c.payload})\n`)}
    enum Tag: CodingKey {
${each((c) => `        case \`${c.swift}\`\n`)}    }
    enum Payload: CodingKey { case _0 }
    enum Member: String, CodingKey { case member = ${quote(member)} }
    enum Kind: String, Codable {
${each((c) => `        case \`${c.swift}\` = ${quote(c.value)}\n`)}    }

    init(from decoder: any Decoder) throws {
        if decoder.readsJSON {
            switch try decoder.container(keyedBy: Member.self).decode(Kind.self, forKey: .member) {
${each((c) => `            case .\`${c.swift}\`: self = .\`${c.swift}\`(try ${c.payload}(from: decoder))\n`)}            }
            return
        }
        let container = try decoder.container(keyedBy: Tag.self)
        guard let tag = container.allKeys.first else {
            throw DecodingError.dataCorrupted(.init(codingPath: decoder.codingPath, debugDescription: "no case of ${name}"))
        }
        let payload = try container.nestedContainer(keyedBy: Payload.self, forKey: tag)
        switch tag {
${each((c) => `        case .\`${c.swift}\`: self = .\`${c.swift}\`(try payload.decode(${c.payload}.self, forKey: ._0))\n`)}        }
    }

    func encode(to encoder: any Encoder) throws {
        if encoder.writesJSON {
            var container = encoder.container(keyedBy: Member.self)
            switch self {
${each((c) => `            case .\`${c.swift}\`(let payload):
                try container.encode(Kind.\`${c.swift}\`, forKey: .member)
                try payload.encode(to: encoder)\n`)}            }
            return
        }
        var container = encoder.container(keyedBy: Tag.self)
        switch self {
${each((c) => `        case .\`${c.swift}\`(let value):
            var payload = container.nestedContainer(keyedBy: Payload.self, forKey: .\`${c.swift}\`)
            try payload.encode(value, forKey: ._0)\n`)}        }
    }
}
`)
    return name
  }
}

mkdirSync(gen, { recursive: true })
const named = process.env["HAUS_BENCH_SOURCES"]?.split(",")
const sources = (named ?? (existsSync(out) ? readdirSync(out) : [])).filter((s) => s !== "gh-archive" && existsSync(join(out, s, "corpus/index.haus")))
const entries = sources.map((source) => {
  const corpus = join(out, source, "corpus")
  const file = join(gen, `${pascal(source)}.swift`)
  const start = `// Generated by gen.ts from ${source}.schema.json. Don't edit.\n`
  try {
    const { definitions } = JSON.parse(readFileSync(join(corpus, `${source}.schema.json`), "utf8")) as { definitions: Record<string, Schema> }
    const types = new Types(definitions, readFileSync(join(corpus, `${source}.schema.haus`), "utf8"))
    const roots = [...new Set([...readFileSync(join(corpus, "index.haus"), "utf8").matchAll(/^\s*root: "(\w+)",$/gm)].map((m) => m[1]!))]
    const documents = roots.map((r) => `        ${quote(r)}: { try Typed<${types.definition(r)}>($0, $1) },\n`).join("")
    writeFileSync(file, `${start}enum ${pascal(source)} {\n    static let types: [String: TypedReader] = [\n${documents}    ]\n\n${types.declarations.join("\n").replace(/^(?=.)/gm, "    ")}}\n`)
    console.log(`${source}: ${types.declarations.length} Swift types, ${roots.length} of them for documents`)
    return `    ${quote(source)}: ${pascal(source)}.types,\n`
  } catch (e) {
    const reason = (e as Error).message
    writeFileSync(file, `${start}// Not measured into Swift types: ${reason}\n`)
    console.log(`${source}: no Swift types: ${reason}`)
    return ""
  }
}).join("")
writeFileSync(
  join(gen, "Types.swift"),
  `// Generated by gen.ts. Don't edit.\n/// The Swift types of each source's documents, by the names of their types in the schema.\nlet swiftTypes: [String: [String: TypedReader]] = [\n${entries || "    :\n"}]\n`,
)
