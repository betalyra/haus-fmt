/**
 * Packages and rules through the Effect binding (packages.md §3–§7,
 * rules.md): the official packages and the standard module std/uuid built
 * in, their rules always checked, before any codec and whatever the codecs;
 * a package's rules in its schema.haus, and a manifest with the field rules
 * of draft 0.2 refused; Sources and Package values from plain data; reading
 * as an Effect that needs Effect's `FileSystem`, compiling as one that needs
 * nothing.
 */
import { describe, expect, it } from "@effect/vitest"
import { ByteSize, Effect, Exit, FileSystem, Option, PlatformError, Redacted, Schema, SchemaTransformation } from "effect"
import { spawnSync } from "node:child_process"
import { mkdtempSync, symlinkSync, writeFileSync } from "node:fs"
import { tmpdir } from "node:os"
import { join } from "node:path"
import { geoTypes } from "../src/geo.js"
import * as Haus from "../src/index.js"
import { currencyAsString, money } from "../src/money.js"
import { netAsStrings } from "../src/net.js"
import { NodeFileSystem } from "@effect/platform-node"
import { uuidAsString } from "../src/uuid.js"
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
import std/uuid (Uuid)
type All = { m: Money, c: Currency, l: LatLng, b: BBox, u: Uuid }`

/** A codec for the named type `id` (a package's type, not an alias of it). */
const codecFor = (id: string, apply: (base: Schema.Top) => Schema.Top): Haus.AnyCodec => ({ [Haus.CodecTypeId]: [{ id, apply }] })

// ── the built-in rules, always checked ───────────────────────

describe("rules always checked (rules.md, packages.md §6)", () => {
  const { schemas } = compileText(ALL)
  const All = schemas.All!
  const ok = `{ m: Money(19.90, EUR), c: CHF, l: LatLng(38.7, -9.1), b: BBox(LatLng(1, 2), LatLng(3, 4)), u: Uuid("0190c7a8-5b6e-7d3f-9a41-6c2e8f1b0d57") }`

  it("checks every reached type with a rule, in any package's types, at its place", () => {
    expect(Exit.isSuccess(Effect.runSyncExit(Haus.decode(All)(ok)))).toBe(true)
    for (const [bad, place, type] of [
      [ok.replace("EUR", "Eur"), "$.m[1]", "@haus-fmt/money@1#Currency"],
      [ok.replace("CHF", "Chf"), "$.c", "@haus-fmt/money@1#Currency"],
      [ok.replace("38.7", "91"), "$.l", "@haus-fmt/geo@1#LatLng"],
      [ok.replace("LatLng(1, 2)", "LatLng(5, 2)"), "$.b", "@haus-fmt/geo@1#BBox"],
      [ok.replace("0190c7a8", "0190C7A8"), "$.u", "std/uuid#Uuid"],
    ] as const) {
      const e = failureOf(Haus.decode(All)(bad))
      expect(e).toMatchObject({ _tag: "HausRuleRejected", code: "rule-rejected", place, type })
      // Its JSON form has the member type (spec §17), and no rule.
      expect(Haus.errorJson(e)).not.toHaveProperty("rule")
    }
  })

  it("checks what is encoded too", () => {
    const value = Effect.runSync(Haus.decode(All)(ok)) as { readonly c: string }
    expect(failureOf(Haus.encode(All)({ ...value, c: "eur" }))).toMatchObject({ code: "cannot-encode", place: "$.c" })
  })

  it("is checked before the codecs, which only choose host types", () => {
    const typed = Effect.runSync(Haus.decode(All, currencyAsString, geoTypes, uuidAsString)(ok)) as { readonly u: string; readonly c: string }
    expect(typed.u).toBe("0190c7a8-5b6e-7d3f-9a41-6c2e8f1b0d57")
    expect(typed.c).toBe("CHF")
    expect(Effect.runSync(Haus.encode(All, currencyAsString, geoTypes, uuidAsString)(typed, { style: "compact" }))).toBe(ok)
    // The codecs carry no rules: the schema's rules still decide, whatever the codecs.
    expect(failureOf(Haus.decode(All, currencyAsString, geoTypes, uuidAsString)(ok.replace("0190c7a8", "0190C7A8")))).toMatchObject({ code: "rule-rejected", place: "$.u" })
    expect(failureOf(Haus.encode(All, currencyAsString, geoTypes, uuidAsString)({ ...typed, u: "0190C7A8-5B6E-7D3F-9A41-6C2E8F1B0D57" }))).toMatchObject({ code: "cannot-encode" })
    // An application's codec that accepts everything doesn't let a value through the rule.
    const C = compileText(`import @haus-fmt/money (Currency)\ntype C = Currency`).schemas.C as Haus.Named<Schema.Codec<unknown>, "@haus-fmt/money@1#Currency">
    const anything = Haus.codec(C, (base) => base)
    expect(failureOf(Haus.decode(C, anything)("Eur")).code).toBe("rule-rejected")
  })

  it("Haus.convert checks them too: a value decoded without codecs, given its codecs", () => {
    const M = compileText(`import @haus-fmt/money (Money)\ntype M = Money`).schemas.M!
    // The plain value a typed import could give, its currency one the rule rejects.
    const bad = { _tag: "Money", values: ["1.00", "Eur"] }
    const good = Effect.runSync(Haus.decode(M)("Money(1.00, EUR)"))
    // Without codecs, and with a codec for Currency, which runs after the rule.
    for (const convert of [Haus.convert(M), Haus.convert(M, currencyAsString)]) {
      const rejected = failureOf(convert(bad))
      if (!(rejected instanceof Haus.HausRuleRejected)) throw new Error(`expected a HausRuleRejected, got ${String(rejected)}`)
      expect(rejected).toMatchObject({ code: "rule-rejected", type: "@haus-fmt/money@1#Currency", place: "$[1]" })
      expect(Exit.isSuccess(Effect.runSyncExit(convert(good)))).toBe(true)
    }
  })

  it("Haus.convert: a rule's rejection inside a Secret is invalid-secret", () => {
    const S = compileText(`import @haus-fmt/money (Currency)\ntype S = { c: Secret Currency }`).schemas.S!
    expect(failureOf(Haus.convert(S)({ c: Redacted.make("Eur") }))).toMatchObject({ _tag: "HausSchemaError", code: "invalid-secret", place: "$.c" })
    expect(Exit.isSuccess(Effect.runSyncExit(Haus.convert(S)(Effect.runSync(Haus.decode(S)(`{ c: EUR }`)))))).toBe(true)
  })

  it("an official package can't be replaced: a differing copy is duplicate-package", () =>
    Effect.gen(function* () {
      const copy = yield* Haus.Package.make({ manifest: money.manifest, schema: `${money.schema}\ntype Extra = Int` })
      const e = yield* Effect.flip(compileTextEffect(ALL, { packages: [copy] }))
      expect(e).toMatchObject({ _tag: "HausCompileError", code: "duplicate-package" })
    }).pipe(Effect.runSync))

  it("std/time's rules come from its schema: a string they reject is invalid-time at the string", () => {
    const T = compileText(`import std/time (Date)\ntype T = { d: Date }`).schemas.T!
    expect(failureOf(Haus.decode(T)(`{ d: Date("2026-02-30") }`))).toMatchObject({ _tag: "HausSchemaError", code: "invalid-time" })
  })

  it("the former package @haus-fmt/uuid: import-not-found, which says to import std/uuid", () => {
    const e = failureOf(compileTextEffect(`import @haus-fmt/uuid (Uuid)\ntype U = Uuid`))
    expect(e).toMatchObject({ _tag: "HausCompileError", code: "import-not-found" })
    expect(e.message).toContain("import std/uuid (Uuid)")
    expect(e.hint).toContain("std/uuid")
  })
})

describe("a rule is handed @haus-fmt/haus's value, without codecs (rules.md §2.3)", () => {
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
})

// ── third-party packages: rules in schema.haus ───────────────

const CODES = {
  manifest: `{ name: "@acme/codes", version: "1.0.0" }`,
  schema: `type Code = < >\n  by "capital letters"\n  where tag is upper upper* otherwise "a Code is capital letters"\n  ok  EUR\n  bad Eur\ntype Label = String`,
}
const APP = `import @acme/codes (Code)\ntype Root = { code: Code }`

describe("a third-party package's rules (packages.md §6)", () => {
  it("are in its schema.haus, load with it and are always checked", () =>
    Effect.gen(function* () {
      const codes = yield* Haus.Package.make(CODES)
      const { schemas } = yield* compileTextEffect(APP, { packages: [codes] })
      expect(yield* Haus.decode(schemas.Root!)(`{ code: EUR }`)).toEqual({ code: "EUR" })
      const e = yield* Effect.flip(Haus.decode(schemas.Root!)(`{ code: Eur }`))
      expect(e).toMatchObject({ _tag: "HausRuleRejected", code: "rule-rejected", type: "@acme/codes@1#Code", place: "$.code", message: expect.stringContaining("a Code is capital letters") })
    }).pipe(Effect.runSync))

  it("a rule that doesn't load fails the compile, at the import", () =>
    Effect.gen(function* () {
      const broken = yield* Haus.Package.make({ ...CODES, schema: `type Code = closed < Code String >\n  by "t"\n  where Code(s): len(s) * len(s) > 0 otherwise "m"\n  ok  Code("a")\n  bad Code("")` })
      const e = yield* Effect.flip(compileTextEffect(APP, { packages: [broken] }))
      expect(e).toMatchObject({ _tag: "HausCompileError", code: "rule-invalid" })
      expect(e.message).toContain("@acme/codes")
    }).pipe(Effect.runSync))

  it("a manifest with the field rules of draft 0.2 is package-manifest, at compile", () =>
    Effect.gen(function* () {
      const old = yield* Haus.Package.make({ ...CODES, manifest: `{ name: "@acme/codes", version: "1.0.0", rules: { "Code": "upper" } }` })
      const e = yield* Effect.flip(compileTextEffect(APP, { packages: [old] }))
      expect(e).toMatchObject({ code: "package-manifest" })
      expect(e.message).toContain("rules")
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

  it.skipIf(process.platform === "win32")("a FileSystem that can't open without following a link reads nothing (no open that follows one)", async () =>
    Effect.gen(function* () {
      // lstat sees a regular file; were it opened as it is, a link put in its place since would be followed.
      let followed = false
      const noNoFollow = FileSystem.layerNoop({
        realPath: (path) => Effect.succeed(path),
        readDirectory: () => Effect.succeed(["note.schema.haus"]),
        lstat: (path) => Effect.succeed({ ...INFO, type: path.endsWith(".schema.haus") ? "File" : "Directory" }),
        open: (_path, options) => {
          if (options?.noFollow === true) return Effect.fail(PlatformError.badArgument({ module: "FileSystem", method: "open", description: "noFollow is not supported on this platform" }))
          followed = true
          return Effect.die("opened following links")
        },
      })
      const e = yield* Effect.flip(Haus.readSources("/app/note.schema.haus").pipe(Effect.provide(noNoFollow)))
      expect(e).toMatchObject({ _tag: "HausCompileError" })
      expect(followed).toBe(false)
    }).pipe(Effect.runPromise))

  it("stops at 16 MiB of files together (spec §13.3)", { timeout: 60_000 }, async () =>
    Effect.gen(function* () {
      const dir = mkdtempSync(join(tmpdir(), "haus-effect-"))
      const text = (type: string, size: number) => `type ${type} = Int\n//`.padEnd(size, "x")
      const imports = Array.from({ length: 15 }, (_, i) => `import ./f${i} (T${i})\n`).join("")
      const entry = `${imports}import ./last (L)\ntype Root = L`
      for (let i = 0; i < 15; i++) writeFileSync(join(dir, `f${i}.schema.haus`), text(`T${i}`, 1024 * 1024))
      writeFileSync(join(dir, "a.schema.haus"), entry)
      writeFileSync(join(dir, "last.schema.haus"), text("L", 1024 * 1024 - entry.length))
      expect((yield* Haus.readSources(join(dir, "a.schema.haus"))).files.size).toBe(17)
      writeFileSync(join(dir, "last.schema.haus"), text("L", 1024 * 1024 - entry.length + 1))
      const e = yield* Effect.flip(Haus.readSources(join(dir, "a.schema.haus")))
      expect(e.code).toBe("too-many-files")
      // The temporary directory stays: not its 16 MiB.
      for (let i = 0; i < 15; i++) writeFileSync(join(dir, `f${i}.schema.haus`), "")
    }).pipe(Effect.provide(NodeFileSystem.layer), Effect.runPromise))

  it.skipIf(process.platform === "win32")("NodeFileSystem: a FIFO, a link to /dev/zero or to a FIFO is not read and holds nothing up", { timeout: 5000 }, async () =>
    Effect.gen(function* () {
      const dir = mkdtempSync(join(tmpdir(), "haus-effect-special-"))
      expect(spawnSync("mkfifo", [join(dir, "fifo.schema.haus")]).status).toBe(0)
      symlinkSync("/dev/zero", join(dir, "zero.schema.haus"))
      symlinkSync(join(dir, "fifo.schema.haus"), join(dir, "to-fifo.schema.haus"))
      writeFileSync(join(dir, "app.schema.haus"), "import ./fifo (A)\ntype Root = A")
      for (const name of ["fifo", "zero", "to-fifo"]) {
        const e = yield* Effect.flip(Haus.readSources(join(dir, `${name}.schema.haus`)))
        expect(e).toMatchObject({ _tag: "HausCompileError" })
      }
      // Imported, the FIFO is an import that isn't there.
      const e = yield* Effect.flip(Effect.flatMap(Haus.readSources(join(dir, "app.schema.haus")), Haus.compile))
      expect(e).toMatchObject({ _tag: "HausCompileError" })
    }).pipe(Effect.provide(NodeFileSystem.layer), Effect.runPromise))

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

describe("@haus-fmt/net built in (packages.md §3)", () => {
  const { schemas } = compileText(`import @haus-fmt/net (Url, HttpUrl, Email, Ipv4, Ipv6, Ip)\ntype User = { home: Url, web: HttpUrl, mail: Email, v4: Ipv4, v6: Ipv6, at: Ip }`)
  const User = schemas.User!
  const ok = `{ home: Url("https://example.org/a?b#c"), web: HttpUrl("https://example.org/a?b#c"), mail: Email("jan@example.org"), v4: Ipv4("192.0.2.1"), v6: Ipv6("2001:db8::1"), at: Ip("::1") }`

  it("checks each type's rule, at its place, with or without the codecs", () => {
    for (const [bad, place, type] of [
      [ok.replace(`Url("https://`, `Url("//`), "$.home", "@haus-fmt/net@1#Url"],
      [ok.replace(`HttpUrl("https://`, `HttpUrl("http:`), "$.web", "@haus-fmt/net@1#HttpUrl"],
      [ok.replace(`HttpUrl("https://`, `HttpUrl("https://user@`), "$.web", "@haus-fmt/net@1#HttpUrl"],
      [ok.replace("jan@", "jan.@"), "$.mail", "@haus-fmt/net@1#Email"],
      [ok.replace("192.0.2.1", "192.0.2.01"), "$.v4", "@haus-fmt/net@1#Ipv4"],
      [ok.replace("2001:db8::1", "2001:db8::1%eth0"), "$.v6", "@haus-fmt/net@1#Ipv6"],
      [ok.replace(`Ip("::1")`, `Ip("localhost")`), "$.at", "@haus-fmt/net@1#Ip"],
    ] as const) {
      expect(failureOf(Haus.decode(User)(bad))).toMatchObject({ _tag: "HausRuleRejected", code: "rule-rejected", place, type })
      expect(failureOf(Haus.decode(User, netAsStrings)(bad))).toMatchObject({ code: "rule-rejected", place, type })
    }
  })

  it("netAsStrings gives each value as its text, and keeps it", () => {
    const typed = Effect.runSync(Haus.decode(User, netAsStrings)(ok)) as { readonly home: string; readonly web: string; readonly at: string }
    expect([typed.home, typed.web, typed.at]).toEqual(["https://example.org/a?b#c", "https://example.org/a?b#c", "::1"])
    expect(Effect.runSync(Haus.encode(User, netAsStrings)(typed, { style: "compact" }))).toBe(ok)
    expect(failureOf(Haus.encode(User, netAsStrings)({ ...typed, home: "example.org" }))).toMatchObject({ code: "cannot-encode", place: "$.home" })
    expect(failureOf(Haus.encode(User, netAsStrings)({ ...typed, web: "http:bla" }))).toMatchObject({ code: "cannot-encode", place: "$.web" })
  })
})
