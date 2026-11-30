/**
 * Packages and their rules through the Effect binding (packages.md §3–§7,
 * D3/D4/D7 of the packages round): the official packages built in with their
 * rules on by default, checked before any codec and whatever the codecs;
 * `missing-rule` at compile for a reached type whose rule the program
 * doesn't implement; `Package.shapeOnly` and `Package.withRule`; Sources and
 * Package values from plain data; reading as an Effect that needs Effect's
 * `FileSystem`, compiling as one that needs nothing.
 */
import { canonical, parseAll, type Value } from "@haus-fmt/haus/internal"
import { describe, expect, it } from "@effect/vitest"
import { ByteSize, Effect, Exit, FileSystem, Layer, Option, Result, Schema, SchemaTransformation } from "effect"
import { readFileSync } from "node:fs"
import { join } from "node:path"
import { geo, wgs84Types } from "../src/geo.js"
import * as Haus from "../src/index.js"
import { currencyAsString, money } from "../src/money.js"
import { NodeFileSystem } from "@effect/platform-node"
import { uuid, uuidAsString } from "../src/uuid.js"
import { compileText, compileTextEffect, failureOf } from "./support.js"

const REPO = join(import.meta.dirname, "../../../..")
const EXTENSIONS = join(REPO, "extensions")

/** File information with nothing but its type to say. */
const INFO: FileSystem.File.Info = {
  type: "File", mtime: Option.none(), atime: Option.none(), birthtime: Option.none(), dev: 1n, ino: Option.none(), mode: 0o644,
  nlink: Option.none(), uid: Option.none(), gid: Option.none(), rdev: Option.none(), size: ByteSize.bytes(0), blksize: Option.none(), blocks: Option.none(),
}

const ALL = `import @haus-fmt/money (Money, Currency)
import @haus-fmt/geo (LatLng, BBox)
import @haus-fmt/uuid (Uuid)
type All = { m: Money, c: Currency, l: LatLng, b: BBox, u: Uuid }`

/** The official packages' types, as their own named Effect schemas (from a schema that imports them). */
const typesOf = (packages: readonly Haus.PackageType[] = []) => {
  const text = `${ALL}\ntype M = Money\ntype C = Currency\ntype L = LatLng\ntype B = BBox\ntype U = Uuid`
  const { schemas } = compileText(text, { packages })
  return { Money: schemas.M!, Currency: schemas.C!, LatLng: schemas.L!, BBox: schemas.B!, Uuid: schemas.U! } as Readonly<Record<string, Schema.Codec<unknown>>>
}

/** A codec for the named type `id` (a package's type, not an alias of it). */
const codecFor = (id: string, apply: (base: Schema.Top) => Schema.Top): Haus.AnyCodec => ({ [Haus.CodecTypeId]: [{ id, apply }] })

const field = (v: Value, key: string): Value | undefined => (v.kind === "record" ? v.fields.get(key) : undefined)
const text = (v: Value | undefined): string => (v?.kind === "string" ? v.value : "")

// ── the official packages' rules, on by default ──────────────

for (const [name, rule, pkg] of [["money", "iso", money], ["geo", "wgs84", geo], ["uuid", "rfc9562", uuid]] as const) {
  describe(`the rule ${rule} of @haus-fmt/${name}, on by default: its vectors`, () => {
    const vectors = parseAll(readFileSync(join(EXTENSIONS, name, `rules/${rule}.vectors.haus`), "utf8"))
    const checked = typesOf()
    const shapeOnly = typesOf([Haus.Package.shapeOnly(pkg)])
    for (const v of vectors) {
      if (v.kind !== "variant") throw new Error("a vector is Accept { … } or Reject { … }")
      const fields = v.args[0]!
      const type = text(field(fields, "type"))
      const value = text(field(fields, "value"))
      const note = text(field(fields, "note"))
      it(`${v.tag} ${type}: ${value}${note ? ` (${note})` : ""}`, () => {
        const schema = checked[type]!
        /** A codec for each type of the package the vector names in `key`, built by `apply`. */
        const codecsOf = (key: string, apply: (base: Schema.Top) => Schema.Top) => {
          const names = field(fields, key)
          return names?.kind === "array" ? Haus.codecs(...names.items.map((t) => codecFor(`@haus-fmt/${name}@1#${text(t)}`, apply))) : undefined
        }
        if (v.tag === "Accept") {
          const output = text(field(fields, "output")) || value
          const decoded = Effect.runSync(Haus.decode(schema)(value))
          expect(Effect.runSync(Haus.encode(schema)(decoded, { style: "compact" }))).toBe(output)
          // Codecs that give the types named host values of another form (a wrapper) don't change what the rules see (packages.md §6).
          const reshaped = codecsOf("reshaped", (base) =>
            base.pipe(Schema.decodeTo(Schema.Unknown, SchemaTransformation.transform({ decode: (a: unknown): unknown => ({ wrapped: a }), encode: (b: unknown) => (b as { readonly wrapped: unknown }).wrapped }))))
          if (reshaped !== undefined) {
            const again = Effect.runSync(Haus.decode(schema, reshaped)(value))
            expect(Effect.runSync(Haus.encode(schema, reshaped)(again, { style: "compact" })), canonical(v)).toBe(output)
          }
          return
        }
        // The shape is valid (shape-only, it decodes), and the rule rejects it: rule-rejected, naming the rule and a type of its package.
        expect(Exit.isSuccess(Effect.runSyncExit(Haus.decode(shapeOnly[type]!)(value)))).toBe(true)
        const rejected = failureOf(Haus.decode(schema)(value))
        if (!(rejected instanceof Haus.HausRuleRejected)) throw new Error(`expected a HausRuleRejected, got ${String(rejected)}`)
        expect(rejected.code).toBe("rule-rejected")
        expect(rejected.rule).toBe(rule)
        expect(rejected.type.startsWith(`@haus-fmt/${name}@1#`), rejected.type).toBe(true)
        expect(rejected.toJSON()).toMatchObject({ code: "rule-rejected", path: rejected.place, type: rejected.type, rule })
        // A looser codec of the application's doesn't change that: the rule runs before any codec, the same error.
        const looser = codecsOf("looser", (base) => base)
        if (looser !== undefined) {
          const again = failureOf(Haus.decode(schema, looser)(value)) as Haus.HausRuleRejected
          expect({ code: again.code, place: again.place, message: again.message, type: again.type, rule: again.rule }, canonical(v)).toEqual({ code: rejected.code, place: rejected.place, message: rejected.message, type: rejected.type, rule })
        }
      })
    }
  })
}

describe("rules on by default (packages.md §6)", () => {
  const { schemas } = compileText(ALL)
  const All = schemas.All!
  const ok = `{ m: Money(19.90, EUR), c: CHF, l: LatLng(38.7, -9.1), b: BBox(LatLng(1, 2), LatLng(3, 4)), u: Uuid("0190c7a8-5b6e-7d3f-9a41-6c2e8f1b0d57") }`

  it("checks every reached type of an official package, in any package's types, at its place", () => {
    expect(Exit.isSuccess(Effect.runSyncExit(Haus.decode(All)(ok)))).toBe(true)
    for (const [bad, place] of [
      [ok.replace("EUR", "Eur"), "$.m[1]"],
      [ok.replace("CHF", "Chf"), "$.c"],
      [ok.replace("38.7", "91"), "$.l"],
      [ok.replace("LatLng(1, 2)", "LatLng(5, 2)"), "$.b"],
      [ok.replace("0190c7a8", "0190C7A8"), "$.u"],
    ] as const) {
      expect(failureOf(Haus.decode(All)(bad))).toMatchObject({ _tag: "HausRuleRejected", code: "rule-rejected", place })
    }
  })

  it("checks what is encoded too", () => {
    const value = Effect.runSync(Haus.decode(All)(ok)) as { readonly c: string }
    expect(failureOf(Haus.encode(All)({ ...value, c: "eur" }))).toMatchObject({ code: "cannot-encode", place: "$.c" })
  })

  it("is checked before the codecs, which only choose host types", () => {
    const typed = Effect.runSync(Haus.decode(All, currencyAsString, wgs84Types, uuidAsString)(ok)) as { readonly u: string; readonly c: string }
    expect(typed.u).toBe("0190c7a8-5b6e-7d3f-9a41-6c2e8f1b0d57")
    expect(typed.c).toBe("CHF")
    // An application's codec that accepts everything doesn't let a value through the rule (D3).
    const C = compileText(`import @haus-fmt/money (Currency)\ntype C = Currency`).schemas.C as Haus.Named<Schema.Codec<unknown>, "@haus-fmt/money@1#Currency">
    const anything = Haus.codec(C, (base) => base)
    expect(failureOf(Haus.decode(C, anything)("Eur")).code).toBe("rule-rejected")
  })

  it("Haus.convert checks them too: a value decoded without codecs, given its codecs", () => {
    const M = compileText(`import @haus-fmt/money (Money)\ntype M = Money`).schemas.M!
    const loose = compileText(`import @haus-fmt/money (Money)\ntype M = Money`, { packages: [Haus.Package.shapeOnly(money)] }).schemas.M!
    // The same plain value as a typed import gives it, its currency one the rule iso rejects.
    const bad = Effect.runSync(Haus.decode(loose)("Money(1.00, Eur)"))
    const good = Effect.runSync(Haus.decode(M)("Money(1.00, EUR)"))
    // Without codecs, and with a codec for Currency, which runs after the rule.
    for (const convert of [Haus.convert(M), Haus.convert(M, currencyAsString)]) {
      const rejected = failureOf(convert(bad))
      if (!(rejected instanceof Haus.HausRuleRejected)) throw new Error(`expected a HausRuleRejected, got ${String(rejected)}`)
      expect(rejected).toMatchObject({ code: "rule-rejected", type: "@haus-fmt/money@1#Currency", rule: "iso", place: "$[1]" })
      expect(Exit.isSuccess(Effect.runSyncExit(convert(good)))).toBe(true)
    }
    // Shape-only, the package's rule is off: the value passes.
    expect(Effect.runSync(Haus.convert(loose)(bad))).toEqual(bad)
  })

  it("Haus.convert: a rule's rejection inside a Secret is invalid-secret", () => {
    const S = compileText(`import @haus-fmt/money (Currency)\ntype S = { c: Secret Currency }`).schemas.S!
    const loose = compileText(`import @haus-fmt/money (Currency)\ntype S = { c: Secret Currency }`, { packages: [Haus.Package.shapeOnly(money)] }).schemas.S!
    const bad = Effect.runSync(Haus.decode(loose)(`{ c: Eur }`))
    expect(failureOf(Haus.convert(S)(bad))).toMatchObject({ _tag: "HausSchemaError", code: "invalid-secret", place: "$.c" })
    expect(Exit.isSuccess(Effect.runSyncExit(Haus.convert(S)(Effect.runSync(Haus.decode(S)(`{ c: EUR }`)))))).toBe(true)
  })

  it("shape-only: the program takes an official package without its rule (packages.md §7)", () => {
    const loose = compileText(ALL, { packages: [Haus.Package.shapeOnly(money)] }).schemas.All!
    expect(Exit.isSuccess(Effect.runSyncExit(Haus.decode(loose)(ok.replace("EUR", "Eur"))))).toBe(true)
    // Only that package: the others are still checked.
    expect(failureOf(Haus.decode(loose)(ok.replace("38.7", "91"))).code).toBe("rule-rejected")
  })

  it("an official package can't be replaced: a differing copy is duplicate-package", () =>
    Effect.gen(function* () {
      const copy = yield* Haus.Package.make({ manifest: money.manifest, schema: `${money.schema}\ntype Extra = Int` })
      const e = yield* Effect.flip(compileTextEffect(ALL, { packages: [copy] }))
      expect(e).toMatchObject({ _tag: "HausCompileError", code: "duplicate-package" })
    }).pipe(Effect.runSync))
})

describe("a rule is handed @haus-fmt/haus's value, without codecs (packages.md §6)", () => {
  it("a codec for LatLng doesn't change what BBox's rule sees", () => {
    const { schemas } = compileText(`import @haus-fmt/geo (BBox)\ntype B = BBox`)
    const point = codecFor("@haus-fmt/geo@1#LatLng", (base) =>
      base.pipe(Schema.decodeTo(
        Schema.Struct({ lat: Schema.Finite, lng: Schema.Finite }),
        SchemaTransformation.transform({
          decode: (p: unknown) => {
            const [lat, lng] = (p as { readonly values: readonly [number, number] }).values
            return { lat, lng }
          },
          encode: ({ lat, lng }: { readonly lat: number; readonly lng: number }): unknown => ({ _tag: "LatLng" as const, values: [lat, lng] as const }),
        }),
      )))
    const box = Effect.runSync(Haus.decode(schemas.B!, point)("BBox(LatLng(1, 2), LatLng(3, 4))"))
    expect(box).toEqual({ _tag: "BBox", values: [{ lat: 1, lng: 2 }, { lat: 3, lng: 4 }] })
    expect(Effect.runSync(Haus.encode(schemas.B!, point)(box, { style: "compact" }))).toBe("BBox(LatLng(1, 2), LatLng(3, 4))")
    expect(failureOf(Haus.decode(schemas.B!, point)("BBox(LatLng(5, 2), LatLng(3, 4))")).code).toBe("rule-rejected")
    expect(failureOf(Haus.encode(schemas.B!, point)({ _tag: "BBox", values: [{ lat: 5, lng: 2 }, { lat: 3, lng: 4 }] }))).toMatchObject({ code: "cannot-encode" })
  })

  it("Maybe, Map and Secret reach a rule as @haus-fmt/haus decodes them, not as Option, a record and Redacted", () =>
    Effect.gen(function* () {
      const seen: unknown[] = []
      const box = yield* Haus.Package.make({
        manifest: `{ name: "@acme/box", version: "1.0.0", rules: { "Box": "box" } }`,
        schema: "type Box = { a: Maybe Int, m: Map Int, s: Secret String }",
        rules: { Box: (v: unknown) => (seen.push(v), Result.succeed(undefined)) },
      })
      const { schemas } = yield* compileTextEffect(`import @acme/box (Box)\ntype Root = Box`, { packages: [box] })
      const decoded = yield* Haus.decode(schemas.Root!)(`{ a: Some(1), m: { x: 2 }, s: "hidden" }`)
      expect((decoded as { readonly a: unknown }).a).toEqual(Option.some(1n))
      expect(seen).toHaveLength(1)
      const plain = seen[0] as { readonly a: unknown; readonly m: unknown; readonly s: { expose(): unknown } }
      expect(plain.a).toEqual({ _tag: "Some", value: 1n })
      expect(plain.m).toEqual(new Map([["x", 2n]]))
      expect(plain.s.expose()).toBe("hidden")
    }).pipe(Effect.runSync))
})

// ── third-party packages: missing-rule, shapeOnly, withRule ──

const CODES = { manifest: `{ name: "@acme/codes", version: "1.0.0", rules: { "Code": "upper" } }`, schema: "type Code = < >\ntype Label = String" }
const APP = `import @acme/codes (Code)\ntype Root = { code: Code }`

describe("a third-party package's rules (packages.md §7)", () => {
  it("missing-rule at compile, once per reached type, when the program has no implementation", () =>
    Effect.gen(function* () {
      const codes = yield* Haus.Package.make(CODES)
      const e = yield* Effect.flip(compileTextEffect(APP, { packages: [codes] }))
      expect(e._tag).toBe("HausCompileError")
      expect(e).toMatchObject({ code: "missing-rule" })
      expect(e.message).toContain("@acme/codes@1#Code")
      expect(e.message).toContain("shapeOnly")
      // A rule of a type the schema doesn't reach is not required.
      const label = yield* compileTextEffect(`import @acme/codes (Label)\ntype Root = { label: Label }`, { packages: [codes] })
      expect([...label.packages.keys()]).toContain("@acme/codes")
    }).pipe(Effect.runSync))

  it("shapeOnly: compiles, the type checked for its shape only", () =>
    Effect.gen(function* () {
      const codes = Haus.Package.shapeOnly(yield* Haus.Package.make(CODES))
      const { schemas } = yield* compileTextEffect(APP, { packages: [codes] })
      expect(yield* Haus.decode(schemas.Root!)(`{ code: "abc" }`).pipe(Effect.flip, Effect.map((e) => e.code))).toBe("type-mismatch")
      expect(yield* Haus.decode(schemas.Root!)(`{ code: Lower }`)).toEqual({ code: "Lower" })
    }).pipe(Effect.runSync))

  it("withRule: the program's implementation, a Rule (Effect's Result does), checked as an official rule is", () =>
    Effect.gen(function* () {
      const upper: Haus.Rule = (code) => (typeof code === "string" && /^[A-Z]+$/.test(code) ? Result.succeed(undefined) : Result.fail("a Code is capital letters"))
      const codes = yield* Haus.Package.make(CODES).pipe(Effect.flatMap(Haus.Package.withRule("Code", upper)))
      const { schemas } = yield* compileTextEffect(APP, { packages: [codes] })
      expect(yield* Haus.decode(schemas.Root!)(`{ code: EUR }`)).toEqual({ code: "EUR" })
      const e = yield* Effect.flip(Haus.decode(schemas.Root!)(`{ code: Eur }`))
      expect(e).toMatchObject({ _tag: "HausRuleRejected", code: "rule-rejected", type: "@acme/codes@1#Code", rule: "upper", place: "$.code", message: expect.stringContaining("a Code is capital letters") })
      // The rules given with the data are the same thing.
      const bundled = yield* Haus.Package.make({ ...CODES, rules: { Code: upper } })
      const again = yield* compileTextEffect(APP, { packages: [bundled] })
      expect((yield* Effect.flip(Haus.decode(again.schemas.Root!)(`{ code: Eur }`))).code).toBe("rule-rejected")
    }).pipe(Effect.runSync))

  it("a rule for a type the manifest gives none is a HausConfigError", () =>
    Effect.gen(function* () {
      const codes = yield* Haus.Package.make(CODES)
      const e = yield* Effect.flip(Haus.Package.withRule(codes, "Label", () => Result.succeed(undefined)))
      expect(e._tag).toBe("HausConfigError")
      expect(e.message).toContain("Label")
    }).pipe(Effect.runSync))

  it("a broken rules field is package-manifest, at compile", () =>
    Effect.gen(function* () {
      const broken = yield* Haus.Package.make({ manifest: `{ name: "@acme/codes", version: "1.0.0", rules: { "Nope": "upper" } }`, schema: CODES.schema })
      expect(yield* Effect.flip(compileTextEffect(APP, { packages: [broken] }))).toMatchObject({ code: "package-manifest" })
      // A manifest that isn't one fails when the package is made.
      expect(yield* Effect.flip(Haus.Package.make({ manifest: "{ name: 1 }", schema: "" }))).toMatchObject({ _tag: "HausCompileError", code: "package-manifest" })
    }).pipe(Effect.runSync))
})

// ── values, reading, compiling ───────────────────────────────

describe("Sources and Package values; reading and compiling", () => {
  it("Sources.make: from plain data, with the checks of reading but the file system's", () =>
    Effect.gen(function* () {
      const sources = yield* Haus.Sources.make("app/order.schema.haus", { "app/order.schema.haus": "import ./common (Tag)\ntype Order = { tag: Tag }", "app/common.schema.haus": "type Tag = String" })
      const { schemas } = yield* Haus.compile(sources)
      expect(yield* Haus.decode(schemas.Order!)(`{ tag: "a" }`)).toEqual({ tag: "a" })
      expect(yield* Effect.flip(Haus.Sources.make("x.schema.haus", { "../x.schema.haus": "" }))).toMatchObject({ _tag: "HausCompileError", code: "import-not-found" })
    }).pipe(Effect.runSync))

  it("a schema file's error is a HausCompileError at its line and column", () => {
    const e = failureOf(compileTextEffect("type A = {\n  a: Nope\n}"))
    expect(e).toMatchObject({ _tag: "HausCompileError", line: 2 })
    expect(Haus.errorJson(e)).toMatchObject({ code: e.code, line: 2, docs: expect.stringContaining(e.code) })
  })

  it("reading needs Effect's FileSystem; NodeFileSystem reads with the core's file rules", async () =>
    Effect.gen(function* () {
      const sources = yield* Haus.readSources(join(REPO, "examples/syntax-tour.schema.haus"))
      const { schemas, packages } = yield* Haus.compile(sources)
      expect(schemas.Root).toBeDefined()
      expect([...packages.keys()]).toContain("@haus-fmt/money")
      const pkg = yield* Haus.readPackage(join(EXTENSIONS, "money"))
      expect(pkg.name).toBe("@haus-fmt/money")
      const missing = yield* Effect.flip(Haus.readSources(join(REPO, "no-such.schema.haus")))
      expect(missing).toMatchObject({ _tag: "HausCompileError", code: "import-not-found" })
    }).pipe(Effect.provide(NodeFileSystem.layer), Effect.runPromise))

  it("a FileSystem of one's own: a link at the last name is not followed, whatever the file system", async () =>
    Effect.gen(function* () {
      // The entry file's directory lists it, but lstat says it is a link: it is never opened.
      const links = FileSystem.layerNoop({
        realPath: (path) => Effect.succeed(path),
        readDirectory: () => Effect.succeed(["note.schema.haus"]),
        lstat: (path) => Effect.succeed({ ...INFO, type: path.endsWith(".schema.haus") ? "SymbolicLink" : "Directory" }),
      })
      const e = yield* Effect.flip(Haus.readSources("/app/note.schema.haus").pipe(Effect.provide(links)))
      expect(e).toMatchObject({ _tag: "HausCompileError", code: "import-not-found" })
    }).pipe(Effect.runPromise))

  it("sources from anywhere: @haus-fmt/haus's Sources.read with a Files, compiled here", async () =>
    Effect.gen(function* () {
      const core = yield* Effect.promise(() => import("@haus-fmt/haus"))
      const files = core.Files.fromMap({ "note.schema.haus": "import ./text (Text)\ntype Note = { text: Text }", "text.schema.haus": "type Text = String" })
      const sources = yield* Effect.promise(() => core.Sources.read("note.schema.haus", files))
      if (sources._tag === "Failure") return yield* Effect.die(sources.failure)
      const { schemas } = yield* Haus.compile(sources.success)
      expect(yield* Haus.decode(schemas.Note!)(`{ text: "hi" }`)).toEqual({ text: "hi" })
    }).pipe(Effect.runPromise))

  it("fromSchema: the Effect schemas of a schema @haus-fmt/haus compiled, with its rules", async () => {
    const core = await import("@haus-fmt/haus")
    const sources = core.Sources.make("a.schema.haus", { "a.schema.haus": "import @haus-fmt/money (Currency)\ntype C = Currency" })
    const schema = core.Result.flatMap(sources, core.Schema.compile)
    if (schema._tag === "Failure") throw schema.failure
    const { schemas } = Haus.fromSchema(schema.success)
    expect(failureOf(Haus.decode(schemas.C!)("Eur")).code).toBe("rule-rejected")
  })
})
