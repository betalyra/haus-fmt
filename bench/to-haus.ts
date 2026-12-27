/**
 * Turns what the benchmark's programs write (JSON) into the result files of
 * bench/results/ (haus), checked against results.schema.haus. The programs
 * measure JSON libraries and know nothing of haus's schemas; bench/run.sh,
 * size.sh and worst.sh run this after them.
 *
 *   node bench/to-haus.ts run run.json run.haus
 *   node bench/to-haus.ts round <out> speed.haus [--sources a,b] [--langs x,y]   # <out>/<source>/speed-<lang>.json
 *   node bench/to-haus.ts sizes <out> size.haus     # <out>/run.json, <out>/<source>/tokens.json and compression.json
 *   node bench/to-haus.ts worst worst.json worst.haus
 *   node bench/to-haus.ts types                     # results.types.ts, after a change of the schema
 */
import { schemaDeclarations } from "@haus-fmt/haus/internal"
import { existsSync, mkdirSync, readdirSync, readFileSync, writeFileSync } from "node:fs"
import { dirname, join } from "node:path"
import { isDeepStrictEqual, parseArgs } from "node:util"
import { compileResults, openResults, type Cell, type Round, type Row, type Run, type Sizes, type SourceSize, type ResultsFile, type SourceSpeed, type Speed, type Worst } from "./results.ts"
import type { CompressionOut, SpeedOut, SpeedRow, TokensOut } from "./size/src/results.ts"

const schemaPath = join(import.meta.dirname, "results.schema.haus")
const json = <A>(...path: string[]): A => JSON.parse(readFileSync(join(...path), "utf8")) as A

const mapOf = <A>(o: Readonly<Record<string, A>>): ReadonlyMap<string, A> => new Map(Object.entries(o))
const mapped = <A, B>(o: Readonly<Record<string, A>>, f: (a: A) => B): ReadonlyMap<string, B> => new Map(Object.entries(o).map(([k, v]) => [k, f(v)]))
/** The members that aren't null: the schema leaves out what isn't known. */
const known = <A>(o: Readonly<Record<string, A | null>>): Record<string, A> => Object.fromEntries(Object.entries(o).filter((e): e is [string, A] => e[1] !== null))
/** Every program must have read the same documents, or its numbers can't be compared. */
const sameDocuments = (what: string, a: readonly string[], b: readonly string[]): void => {
  if (a.length !== b.length || a.some((id, i) => id !== b[i])) throw new Error(`${what}: not the documents of the others`)
}

// ── run ──────────────────────────────────────────────────────

interface RunJson extends Omit<Run, "toolchains" | "failed" | "cpu" | "cpus" | "memory" | "kernel"> {
  readonly cpu: string | null
  readonly cpus: string | null
  readonly memory: string | null
  readonly kernel: string | null
  readonly toolchains: Readonly<Record<string, string | null>>
  readonly failed?: Readonly<Record<string, string>>
}
const run = ({ cpu, cpus, memory, kernel, toolchains, failed, ...r }: RunJson): Run => ({
  ...r,
  ...known({ cpu, cpus, memory, kernel }),
  toolchains: mapOf(known(toolchains)),
  ...(failed === undefined ? {} : { failed: mapOf(failed) }),
})

// ── round ────────────────────────────────────────────────────

const GROUP = { parse: "Parse", typed: "Typed", write: "Write" } as const
const INPUT = { corpus: "Corpus", "per doc": "PerDoc" } as const
const FORMAT = { json: "Json", haus: "Haus" } as const
const row = (r: SpeedRow): Row => ({ ...r, group: GROUP[r.group], input: INPUT[r.input], format: FORMAT[r.format] })

const speed = ({ lang: _, documents: __, typedBaselines: t, rows, checksum, ...s }: SpeedOut): Speed => {
  const { versions, mutated, rejected, roundTrip, ...counts } = t ?? {}
  return {
    ...s,
    ...(t === undefined ? {} : {
      typedBaselines: {
        ...counts,
        versions: mapOf(t.versions),
        ...(mutated === undefined ? {} : { mutated: mapOf(mutated) }),
        rejected: mapOf(t.rejected),
        ...(roundTrip === undefined ? {} : { roundTrip: mapOf(roundTrip) }),
      } as Speed["typedBaselines"] & {},
    }),
    rows: rows.map(row),
    checksum: BigInt(checksum),
  }
}

const sourceSpeed = (dir: string, langs: readonly string[] | undefined): SourceSpeed => {
  const measured = readdirSync(dir).flatMap((f) => /^speed-([a-z]+)\.json$/.exec(f)?.[1] ?? []).filter((l) => l !== "failed").sort()
  const outs = (langs ?? measured).map((lang) => [lang, json<SpeedOut>(dir, `speed-${lang}.json`)] as const)
  const documents = outs[0]?.[1].documents ?? []
  for (const [lang, out] of outs) sameDocuments(`${dir}/speed-${lang}.json`, out.documents, documents)
  return { documents, languages: new Map(outs.map(([lang, out]) => [lang, speed(out)])) }
}
const round = (out: string, sources: readonly string[], langs: readonly string[] | undefined): Round => ({
  sources: new Map(sources.map((source) => [source, sourceSpeed(join(out, source), langs)])),
})

// ── sizes ────────────────────────────────────────────────────

const sourceSize = (dir: string): SourceSize => {
  const t = json<TokensOut>(dir, "tokens.json")
  const c = json<CompressionOut>(dir, "compression.json")
  sameDocuments(`${dir}/compression.json`, c.documents, t.documents)
  const counts = Object.entries(t.counts)
  const forms = Object.keys(counts[0]?.[1] ?? {}) as (keyof TokensOut["counts"][string])[]
  return {
    runtime: c.runtime,
    codecs: c.codecs,
    bytes: mapped(c.forms, (f) => ({ ...f, perDoc: mapOf(f.perDoc), stream: mapOf(f.stream) })),
    tokenizers: t.tokenizers,
    streamTokens: mapped(t.stream, mapOf),
    forms,
    documents: t.documents.map((id, i) => ({ id, tokens: new Map(counts.map(([tokenizer, byForm]) => [tokenizer, forms.map((form) => byForm[form][i]!)])) })),
  }
}
const sizes = (out: string): Sizes => {
  const { sources, commit, started, finished, node } = json<Omit<Sizes, "sources"> & { readonly sources: readonly string[] }>(out, "run.json")
  return { commit, started, finished, node, sources: new Map(sources.map((source) => [source, sourceSize(join(out, source))])) }
}

// ── worst ────────────────────────────────────────────────────

interface WorstJson {
  readonly limits: Worst["limits"]
  readonly cells: Readonly<Record<string, string>>
  readonly rows: readonly { readonly runner: string; readonly cell: string; readonly size: number; readonly ms: number; readonly mb: number; readonly steps: number; readonly note?: string }[]
}
const worst = ({ limits, cells, rows }: WorstJson): Worst => ({
  limits,
  cells: Object.entries(cells).map(([name, about]): Cell => ({
    name,
    about,
    runs: new Map(rows.filter((r) => r.cell === name).map(({ runner, cell: _, steps, ...r }) => [runner, { ...r, steps: BigInt(steps) }])),
  })),
})

// ── the command line ─────────────────────────────────────────

const { positionals: [command, from, to], values: options } = parseArgs({
  allowPositionals: true,
  options: { sources: { type: "string" }, langs: { type: "string" } },
})
const subdirectories = (dir: string) => readdirSync(dir, { withFileTypes: true }).filter((d) => d.isDirectory()).map((d) => d.name).sort()

/** The value's text, read back: encoding leaves out members that the schema doesn't have, and no number may get lost. */
const checked = <A>(file: ResultsFile<A>, value: A): string => {
  const text = file.text(value)
  if (!isDeepStrictEqual(file.parse(text), value)) throw new Error(`${from}: has members that results.schema.haus doesn't have`)
  return text
}
/** The text of the file asked for; undefined for an unknown command. */
const convert = (): string | undefined => {
  const results = openResults(schemaPath)
  switch (command) {
    case "run": return checked(results.run, run(json(from!)))
    case "round": return checked(results.round, round(from!, options.sources?.split(",") ?? subdirectories(from!), options.langs?.split(",").filter((l) => l !== "")))
    case "sizes": return checked(results.sizes, sizes(from!))
    case "worst": return checked(results.worst, worst(json(from!)))
  }
}

if (command === "types") {
  // The declarations without their comments, which repeat the schema.
  const types = schemaDeclarations(compileResults(schemaPath).file).replace(/\/\*\*[\s\S]*?\*\/\n/g, "")
  writeFileSync(join(import.meta.dirname, "results.types.ts"), `// Generated from results.schema.haus: node bench/to-haus.ts types\n${types}`)
} else {
  const written = from === undefined || to === undefined ? undefined : convert()
  if (written === undefined) throw new Error("usage: node bench/to-haus.ts run|round|sizes|worst <from> <to.haus>, or types")
  if (!existsSync(dirname(to!))) mkdirSync(dirname(to!), { recursive: true })
  writeFileSync(to!, written)
}
