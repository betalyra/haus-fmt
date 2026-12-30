/**
 * Complete lists of small trees of schema files: every way in which up to three files import each other or one that isn't
 * there, every short path and list of names, links and roots in every place, packages with every name and version, and the
 * limits on files.
 */
import { Array, pipe, Record, String } from "effect"
import type { Entry, ImportCase } from "./imports.ts"

const file = (path: string, ...lines: ReadonlyArray<string>): Entry => ({ kind: "File", path: `${path}.schema.haus`, text: Array.join(Array.map(lines, (l) => `${l}\n`), "") })
const link = (path: string, target: string): Entry => ({ kind: "Link", path, target })

interface Tree extends Pick<ImportCase, "rootDir" | "packages" | "folders"> {
  /** The codes that it must get, or `ok`; none where only Lean says it. */
  readonly want?: ReadonlyArray<string>
  readonly entry?: string
}
const tree = (kind: string, files: ReadonlyArray<Entry>, { want, entry = "a.schema.haus", ...more }: Tree = {}): ImportCase => ({ kind, files, entry, several: (want?.length ?? 1) > 1, ...more, ...(want === undefined ? {} : { want }) })

// ── every graph of three files ───────────────────────────────

const FILES = ["a", "b", "c"]
/** `d` isn't there. */
const TARGETS = [...FILES, "d"]
type Graph = Record.ReadonlyRecord<string, ReadonlyArray<string>>

const subsets = (of: ReadonlyArray<string>): ReadonlyArray<ReadonlyArray<string>> => Array.reduce(of, [[]] as ReadonlyArray<ReadonlyArray<string>>, (some, x) => [...some, ...Array.map(some, (s) => [...s, x])])
const importsOf = (graph: Graph, from: string): ReadonlyArray<string> => graph[from] ?? []

const reached = (graph: Graph, from: ReadonlyArray<string>): ReadonlyArray<string> => {
  const more = Array.dedupe([...from, ...Array.flatMap(from, (f) => importsOf(graph, f))])
  return more.length === from.length ? from : reached(graph, more)
}
const isInCycle = (graph: Graph) => (f: string): boolean => Array.contains(reached(graph, importsOf(graph, f)), f)

/** A name for each file and the one that isn't there: `T` before its own. */
const typeOf = (f: string): string => `T${f}`
const fileOf = (graph: Graph) => (f: string): Entry => {
  const imports = importsOf(graph, f)
  // Its own type has the name that others import, so importing itself is no other mistake.
  const own = Array.filter(imports, (t) => t !== f)
  return file(f, ...Array.map(imports, (t) => `import ./${t} (${t === f ? "Self" : typeOf(t)})`), `type ${typeOf(f)} = { ${Array.join(["n: Int", ...Array.map(own, (t) => `${t}: ${typeOf(t)}`)], ", ")} }`)
}

const graphs: ReadonlyArray<ImportCase> = pipe(
  Array.flatMap(subsets(TARGETS), (a) => Array.flatMap(subsets(TARGETS), (b) => Array.map(subsets(TARGETS), (c): Graph => ({ a, b, c })))),
  // Of a file that nothing reaches the mistakes don't count: it has every one of them, or none.
  Array.filter((graph) => Array.every(FILES, (f) => Array.contains(reached(graph, ["a"]), f) || importsOf(graph, f).length % 4 === 0)),
  Array.map((graph) => {
    const files = Array.filter(reached(graph, ["a"]), (f) => f !== "d")
    const codes = [...(Array.some(files, isInCycle(graph)) ? ["import-cycle"] : []), ...(Array.contains(reached(graph, ["a"]), "d") ? ["import-not-found"] : [])]
    return tree("every graph of three files", Array.map(FILES, fileOf(graph)), { want: codes.length === 0 ? ["ok"] : codes })
  }),
)

// ── the entry file's id ──────────────────────────────────────

/** An entry file `a` has the id of `a.schema.haus` beside it, which is then an import of itself (spec/README.md §13.3). */
const entryIds: ReadonlyArray<ImportCase> = Array.flatMap(["a", "a.b", "a.haus"], (entry) => {
  const start = (...lines: ReadonlyArray<string>): Entry => ({ kind: "File", path: entry, text: Array.join(lines, "\n") })
  const same = file(entry, "type S = Int")
  const here = start(`import ./${entry} (S)`, "type Root = S")
  return [
    tree("the entry file's id", [here, same], { entry, want: ["import-cycle"] }),
    tree("the entry file's id", [here], { entry, want: ["import-not-found"] }),
    tree("the entry file's id", [here, { kind: "File", path: `${entry}.schema.haus/x`, text: "" }], { entry, want: ["import-not-found"] }),
    tree("the entry file's id", [here, { kind: "Link", path: `${entry}.schema.haus`, target: "c.schema.haus" }, file("c", "type S = Int")], { entry, want: ["import-not-found"] }),
    tree("the entry file's id", [start("import ./c (C)", "type Root = C"), file("c", `import ./${entry} (S)`, "type C = S"), same], { entry, want: ["import-cycle"] }),
    tree("the entry file's id", [start(`import ./x/${entry} (S)`, "type Root = S"), file(`x/${entry}`, "type S = Int")], { entry, want: ["ok"] }),
  ]
})

// ── names ────────────────────────────────────────────────────

const B = file("b", "type B = Int", "type Bb = String")
/** The names of one import, what else the file has, and what comes out. */
const names: ReadonlyArray<ImportCase> = Array.map(
  [
    ["(B)", [], ["ok"]],
    ["(B, Bb)", [], ["ok"]],
    ["(Bb, B)", [], ["ok"]],
    ["(X)", [], ["unknown-import"]],
    ["(B, X)", [], ["unknown-import"]],
    ["(B, B)", [], ["duplicate-import"]],
    ["(X, X)", [], ["unknown-import", "duplicate-import"]],
    ["()", [], ["unknown-import", "schema-syntax"]],
    ["(b)", [], ["schema-syntax"]],
    ["(B)", ["import ./b (B)"], ["duplicate-import"]],
    ["(B)", ["import ./b (Bb)"], ["ok"]],
    ["(B)", ["import ./c (B)"], ["duplicate-import"]],
    ["(B)", ["import ./c (C)"], ["ok"]],
    // `c` imports it, and can't give it on.
    ["(B)", ["import ./c (Bb)"], ["unknown-import"]],
    ["(B)", ["type B = Int"], ["duplicate-type"]],
    ["(Int)", [], ["unknown-import"]],
  ] as const,
  ([of, more, want]) => tree("names", [file("a", `import ./b ${of}`, ...more, "type Root = Int"), B, file("c", "import ./b (Bb)", "type B = Int", "type C = Bb")], { want }),
)

// ── paths, links and roots ───────────────────────────────────

const STEPS = [".", "..", "b", "B", "sub", "Sub", "", "b.", "b.schema.haus", "ünder", "x y"]
const paths: ReadonlyArray<string> = Array.flatMap(STEPS, (one) => [one, ...Array.flatMap(STEPS, (two) => [`${one}/${two}`, ...Array.map(STEPS, (three) => `${one}/${two}/${three}`)])])

const IN_FOLDERS: ReadonlyArray<Entry> = [file("w/b", "type B = Int"), file("w/x/b", "type B = Int"), file("w/x/sub/b", "type B = Int"), file("b", "type B = Int"), file("other/b", "type B = Int")]
const AT = "w/x/a.schema.haus"
const spelled: ReadonlyArray<ImportCase> = Array.map(paths, (path) => tree("every short path", [file("w/x/a", `import ${path} (B)`, "type Root = B"), ...IN_FOLDERS], { entry: AT, rootDir: "w" }))

const ROOTS = [undefined, "w", "w/x", "w/x/sub", "other", "w/x/a.schema.haus", "nothing/here", "to-w", "to-x"]
const roots: ReadonlyArray<ImportCase> = Array.flatMap(ROOTS, (rootDir) =>
  Array.flatMap(["./b", "../b", "../../b", "../../../b", "../x/b", "../../w/b", "../../other/b"], (path) =>
    Array.map([AT, "to-a.schema.haus", "to-x/a.schema.haus"], (entry) =>
      tree("every root", [file("w/x/a", `import ${path} (B)`, "type Root = B"), ...IN_FOLDERS, link("to-w", "w"), link("to-x", "w/x"), link("to-a.schema.haus", AT)], { entry, rootDir }))))

/** A link at one place of the way to a file, to the file or folder itself or to nothing. */
const links: ReadonlyArray<ImportCase> = Array.flatMap(["b.schema.haus", "real.schema.haus", "sub", "real", "gone", "l.schema.haus", "l", ".", "..", "../w"], (target) =>
  Array.flatMap(["./l", "./l/b", "./sub/l", "./sub/../l"], (path) =>
    Array.map(["l.schema.haus", "l", "sub/l.schema.haus"], (at) =>
      tree("every link", [file("w/a", `import ${path} (B)`, "type Root = B"), file("w/b", "type B = Int"), file("w/real", "type B = Int"), file("w/sub/b", "type B = Int"), file("w/real/b", "type B = Int"), link(`w/${at}`, target)], { entry: "w/a.schema.haus" }))))

/** What isn't a schema file, where one should be. That the entry file isn't there at all is for a binding to say in its language's way: Python's says FileNotFoundError. */
const others: ReadonlyArray<ImportCase> = [
  tree("no schema file", [{ kind: "File", path: "a.schema.haus/x", text: "" }], { want: ["import-not-found"] }),
  tree("no schema file", [file("a", "import ./b (B)", "type Root = B"), { kind: "File", path: "b.schema.haus/x", text: "" }], { want: ["import-not-found"] }),
  tree("no schema file", [file("a", "import ./b (B)", "type Root = B"), file("b", "type B =")], { want: ["schema-syntax"] }),
  tree("no schema file", [file("a", "import ./b (B)", "type Root = B"), file("b", "type B = C")], { want: ["unknown-type"] }),
  ...Array.map(["a.haus", "a b.schema.haus", "ä.schema.haus", "a#b.schema.haus", "-a.schema.haus", ".a.schema.haus", "x y/a.schema.haus"], (entry) => tree("the entry file's name", [{ kind: "File", path: entry, text: "type Root = Int\n" }], { entry })),
]

// ── packages ─────────────────────────────────────────────────

const pack = (dir: string, name = "@acme/p", version = "1.0.0", schema = "type P = Int\n"): Entry => ({ kind: "Package", dir, name, version, schema })
const using = (module: string, type = "P"): Entry => file("a", `import ${module} (${type})`, `type Root = ${type}`)

/** One package, given by its folder or found in one: every name, version and import of it. */
const PACKAGE_NAMES = ["@acme/p", "@Acme/p", "acme/p", "@acme", "@acme/", "@/p", "@acme/p/q", "@acme/..", "@acme/.p", "@acme/p.q", "@acme/-p", "@acme/1", "", "@haus-fmt/money", "@haus-fmt/other", `@acme/${String.repeat(208)("p")}`, `@acme/${String.repeat(209)("p")}`]
const VERSIONS = ["1.0.0", "1.2.3-a.1", "1.0.0+b", "1", "1.0", "01.0.0", "v1.0.0", "1.0.0-", "2.0.0", "0.0.0", "18446744073709551616.0.0", ""]
const MODULES = ["@acme/p", "@acme/p@1", "@acme/p@2", "@acme/p@01", "@acme/p@1.0", "@acme/p@", "@acme/q", "@acme/P", "@acme/p@18446744073709551616", "@haus-fmt/money", "@haus-fmt/other", "@acme/p.q"]
const GIVEN: ReadonlyArray<Pick<ImportCase, "packages" | "folders">> = [{ packages: ["v/p"] }, { folders: ["v"] }, { packages: ["v/p"], folders: ["v"] }]

const packages: ReadonlyArray<ImportCase> = [
  ...Array.flatMap(GIVEN, (given) => [
    ...Array.flatMap(PACKAGE_NAMES, (name) => Array.map(["@acme/p", "@haus-fmt/money"], (module) => tree("packages", [using(module, module === "@acme/p" ? "P" : "Money"), pack("v/p", name)], given))),
    ...Array.flatMap(VERSIONS, (version) => Array.map(["@acme/p", "@acme/p@1"], (module) => tree("packages", [using(module), pack("v/p", "@acme/p", version)], given))),
    ...Array.map(MODULES, (module) => tree("packages", [using(module), pack("v/p")], given)),
    // Its files: missing, spelled otherwise, or no plain files.
    ...Array.map(
      [
        [{ kind: "File", path: "v/p/package.haus", text: '{ name: "@acme/p", version: "1.0.0" }' }],
        [{ kind: "File", path: "v/p/schema.haus", text: "type P = Int\n" }],
        [{ kind: "File", path: "v/p/package.haus", text: '{ name: "@acme/p", version: "1.0.0" }' }, { kind: "File", path: "v/p/Schema.haus", text: "type P = Int\n" }],
        [{ kind: "File", path: "v/p/Package.haus", text: '{ name: "@acme/p", version: "1.0.0" }' }, { kind: "File", path: "v/p/schema.haus", text: "type P = Int\n" }],
        [pack("real"), link("v/p", "../real")],
        [pack("real"), link("v/p/package.haus", "../../real/package.haus"), link("v/p/schema.haus", "../../real/schema.haus")],
        [pack("real"), { kind: "File", path: "v/p/package.haus", text: '{ name: "@acme/p", version: "1.0.0" }' }, link("v/p/schema.haus", "../../real/schema.haus")],
        [{ kind: "File", path: "v/p/package.haus", text: '{ name: "@acme/p", version: "1.0.0" }' }, { kind: "File", path: "v/p/schema.haus/x", text: "" }],
        ...Array.map(["", "1", "{}", '{ name: "@acme/p" }', '{ version: "1.0.0" }', '{ name: 1, version: "1.0.0" }', '{ name: "@acme/p", version: "1.0.0", x: 1 }', '{ name: "@acme/p", version: "1.0.0", rules: {} }', '{ name: "@acme/p", version: "1.0.0" } 1', "{ name: "], (manifest) => [{ kind: "File", path: "v/p/package.haus", text: manifest }, { kind: "File", path: "v/p/schema.haus", text: "type P = Int\n" }] as const),
        ...Array.map([65_499, 65_500, 65_536, 65_537], (blanks) => [{ kind: "File", path: "v/p/package.haus", text: `{ name: "@acme/p", version: "1.0.0" }${String.repeat(blanks - 37)(" ")}` }, { kind: "File", path: "v/p/schema.haus", text: "type P = Int\n" }] as const),
      ] satisfies ReadonlyArray<ReadonlyArray<Entry>>,
      (files) => tree("a package's files", [using("@acme/p"), ...files], given),
    ),
    // What its schema imports.
    ...Array.map(["import ./x (X)", "import @acme/q (Q)", "import @acme/p (Pp)", "import @acme/r (R)", "import std/time (Date)", "import @haus-fmt/money (Money)"], (line) =>
      tree("a package's imports", [using("@acme/p"), pack("v/p", "@acme/p", "1.0.0", `${line}\ntype P = Int\n`), pack("v/q", "@acme/q", "1.0.0", "import @acme/p (P)\ntype Q = Int\n"), pack("v/r", "@acme/r", "1.0.0", "type R = Int\n"), file("v/p/x", "type X = Int")], given.packages === undefined ? given : { ...given, packages: ["v/p", "v/q", "v/r"] })),
    // A file of the build next to it, or in its folder.
    tree("into a package", [file("a", "import ./v/p/x (X)", "type Root = X"), pack("v/p"), file("v/p/x", "type X = Int")], { ...given, want: ["package-path"] }),
    tree("into a package", [pack("v/p"), using("@acme/p")], { ...given, entry: "v/p/schema.haus", want: ["ok"] }),
  ]),
  // Two packages of one name, that are the same or not, given in each way; imported or not.
  ...Array.flatMap(
    [pack("v/q"), pack("v/q", "@acme/p", "1.0.1"), pack("v/q", "@acme/p", "2.0.0"), pack("v/q", "@acme/p", "1.0.0", "type P = String\n"), pack("v/q", "@acme/q")],
    (other) =>
      Array.flatMap([{ packages: ["v/p", "v/q"] }, { packages: ["v/p", "v/p"] }, { packages: ["v/p"], folders: ["v"] }, { folders: ["v"] }, { folders: ["v", "v"] }], (given) =>
        Array.map([using("@acme/p"), file("a", "type Root = Int")], (entry) => tree("two packages", [entry, pack("v/p"), other], given))),
  ),
  tree("packages", [using("@acme/p")], { packages: ["v/p"] }),
  tree("packages", [using("@acme/p")], { folders: ["v"] }),
]

// ── limits ───────────────────────────────────────────────────

/** 256 schema files, the entry file included; 1 MiB for each; 4096 entries of a folder of packages. */
const star = (more: number): ImportCase =>
  tree("limits on files", [
    file("a", ...Array.map(Array.range(1, more), (i) => `import ./f${i} (F${i})`), "type Root = Int"),
    ...Array.map(Array.range(1, more), (i) => file(`f${i}`, `type F${i} = Int`)),
  ], { want: [more < 256 ? "ok" : "too-many-files"] })
const chain = (more: number): ImportCase =>
  tree("limits on files", [
    file("a", "import ./f1 (F1)", "type Root = F1"),
    ...Array.map(Array.range(1, more), (i) => (i === more ? file(`f${i}`, `type F${i} = Int`) : file(`f${i}`, `import ./f${i + 1} (F${i + 1})`, `type F${i} = F${i + 1}`))),
  ], { want: [more < 256 ? "ok" : "too-many-files"] })
const MIB = 1024 * 1024
const large = (bytes: number): Entry => ({ kind: "File", path: "b.schema.haus", text: String.padEnd(bytes)("type B = Int\n") })
const limits: ReadonlyArray<ImportCase> = [
  ...Array.flatMap([254, 255, 256], (more) => [star(more), chain(more)]),
  ...Array.map([MIB - 1, MIB, MIB + 1], (bytes) => tree("limits on files", [file("a", "import ./b (B)", "type Root = B"), large(bytes)], { want: [bytes <= MIB ? "ok" : "file-too-large"] })),
  ...Array.map([MIB, MIB + 1], (spaces) => tree("limits on files", [{ kind: "Large", path: "a.schema.haus", spaces }], { want: [spaces <= MIB ? "ok" : "file-too-large"] })),
  // One entry too many only: with 4096 Lean's model, which has a list for a disk, takes 14 s.
  tree("limits on files", [using("@acme/p"), pack("v/p"), ...Array.map(Array.range(2, 4097), (i): Entry => ({ kind: "File", path: `v/${i}`, text: "" }))], { folders: ["v"], want: ["too-many-files"] }),
]

export const importLists: ReadonlyArray<ImportCase> = [...graphs, ...entryIds, ...names, ...spelled, ...roots, ...links, ...others, ...packages, ...limits]
