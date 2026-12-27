/**
 * The tables of docs/benchmarks.md, from one run of bench/run.sh: for each
 * language, haus's time per document divided by its JSON libraries' (the
 * median over the run's rounds), and how much the rounds differ. Writes
 * between the page's `<!-- results -->` and `<!-- /results -->` lines; the rest
 * of the page is written by hand.
 *
 *   node bench/summary.ts bench/results/2026-12-15T1023Z-6836d40c1306
 *   node bench/summary.ts <run> --print     # the tables only, to the terminal
 *   node bench/summary.ts <run> <newer run>  # each language from the last run that measured it
 *                                            # (a run of some languages: remote.sh --langs)
 */
import { existsSync, readdirSync, readFileSync, writeFileSync } from "node:fs"
import { join } from "node:path"

interface Row {
  readonly group: "parse" | "typed" | "write"
  readonly input: "corpus" | "per doc"
  readonly format: "json" | "haus"
  readonly impl: string
  readonly mean_ms: number
  readonly us_per_doc: number
  readonly docs: number
}
interface Speed {
  readonly harness: string
  readonly machine: { readonly runtime: string }
  readonly rows: readonly Row[]
}
interface Run {
  readonly commit: string
  readonly started: string
  readonly machine: string
  readonly sources: readonly string[]
  readonly rounds: number
  readonly cpu: string | null
  readonly cpus: string | null
  readonly memory: string | null
  readonly toolchains: Readonly<Record<string, string | null>>
  /** The languages the run couldn't measure, and why. */
  readonly failed?: Readonly<Record<string, string>>
}

const LANGS = [
  ["typescript", "TypeScript"],
  ["rust", "Rust"],
  ["go", "Go"],
  ["python", "Python"],
  ["jvm", "Java / Kotlin"],
  ["zig", "Zig"],
  ["swift", "Swift"],
  ["ocaml", "OCaml"],
  ["roc", "Roc"],
  ["blood", "Blood"],
] as const

const args = process.argv.slice(2)
const flags = args.filter((a) => a.startsWith("--"))
const dirs = args.filter((a) => !a.startsWith("--"))
if (dirs.length === 0) throw new Error("usage: node bench/summary.ts <results directory>... [--print]")
const runOf = (dir: string) => JSON.parse(readFileSync(join(dir, "run.json"), "utf8")) as Run
const roundsOf = (dir: string) => readdirSync(dir).filter((d) => /^round-\d+$/.test(d)).sort()
/** The rounds that have results of `lang` for `source`: a language can fail in a later one. */
const roundsWith = (dir: string, source: string, lang: string) => roundsOf(dir).filter((r) => existsSync(join(dir, r, source, `speed-${lang}.json`)))
/** The last of the given runs that measured `lang`. */
const dirOf = (lang: string): string | undefined =>
  dirs.findLast((dir) => roundsOf(dir).some((r) => readdirSync(join(dir, r)).some((src) => existsSync(join(dir, r, src, `speed-${lang}.json`)))))
const load = (dir: string, round: string, source: string, lang: string): Speed =>
  JSON.parse(readFileSync(join(dir, round, source, `speed-${lang}.json`), "utf8")) as Speed

const median = (xs: readonly number[]): number => {
  const s = [...xs].sort((a, b) => a - b)
  const m = s.length >> 1
  return s.length % 2 === 1 ? s[m]! : (s[m - 1]! + s[m]!) / 2
}
/** A write that knows the schema: compared with the JSON writers that do too. */
const typedWrite = (impl: string) => /typed|Go types|fast-json-stringify/.test(impl)
/** Swift's Codable rows: compared only with each other, not with haus's value that has no Swift type. */
const swiftTypes = (impl: string) => impl.includes("Swift types")
/** The haus rows shown: one writer layout is enough (compact and minimised take the same time). */
const shown = (r: Row) => r.input === "per doc" && !r.impl.includes("compact")

const taskName = (h: Row): string =>
  h.group === "write" ? (typedWrite(h.impl) ? "write with the schema" : "write") : h.group === "typed" ? "parse with the schema" : "parse"

/** Each haus task against each JSON task of its group, per document; the ratio per round. */
const pairs = (dir: string, lang: string, source: string) => {
  const byRound = roundsWith(dir, source, lang).map((r) => load(dir, r, source, lang).rows)
  const first = byRound[0]!
  const out: { task: string; haus: string; json: string; ratios: number[]; usPerDoc: number }[] = []
  first.forEach((h, i) => {
    if (h.format !== "haus" || !shown(h)) return
    first.forEach((j, k) => {
      if (j.format !== "json" || j.input !== "per doc" || j.group !== h.group) return
      if (h.group === "write" && typedWrite(h.impl) !== typedWrite(j.impl)) return
      if (swiftTypes(h.impl) !== swiftTypes(j.impl)) return
      out.push({ task: taskName(h), haus: h.impl, json: j.impl, ratios: byRound.map((rows) => rows[i]!.mean_ms / rows[k]!.mean_ms), usPerDoc: h.us_per_doc })
    })
  })
  return out
}

/** A language without a JSON library to compare with: haus's µs per document, the median of the rounds. */
const alone = (dir: string, lang: string, source: string) => {
  const byRound = roundsWith(dir, source, lang).map((r) => load(dir, r, source, lang).rows)
  return byRound[0]!.flatMap((h, i) => (shown(h) ? [{ task: taskName(h), haus: h.impl, us: median(byRound.map((rows) => rows[i]!.us_per_doc)) }] : []))
}

/** How much the rounds differ: per task, the largest relative distance from the median of its rounds. */
const noise = (dir: string, lang: string): { median: number; p90: number } => {
  const d: number[] = []
  for (const source of runOf(dir).sources) {
    const byRound = roundsWith(dir, source, lang).map((r) => load(dir, r, source, lang).rows)
    byRound[0]!.forEach((_, i) => {
      const xs = byRound.map((rows) => rows[i]!.mean_ms)
      const m = median(xs)
      d.push(Math.max(...xs.map((x) => Math.abs(x / m - 1))))
    })
  }
  d.sort((a, b) => a - b)
  return { median: median(d), p90: d[Math.min(d.length - 1, Math.floor(d.length * 0.9))]! }
}

/** The tasks as the tables list them. */
const ORDER = ["parse", "parse with the schema", "write", "write with the schema"]
const ratio = (x: number) => `${x < 10 ? x.toFixed(2) : x.toFixed(1)}×`
const pct = (x: number) => `${(x * 100).toFixed(1)}%`
const model = (run: Run) => (run.cpu ?? "").split("\n").find((l) => l.startsWith("Model name:"))?.replace("Model name:", "").trim() ?? "unknown CPU"
const memory = (run: Run) => run.memory?.match(/(\d+) kB/) ? `${Math.round(Number(run.memory.match(/(\d+) kB/)![1]) / 1e6)} GB` : (run.memory ?? "")
const name = (dir: string) => dir.split("/").filter(Boolean).pop()!
const measured = LANGS.flatMap(([lang, title]) => { const dir = dirOf(lang); return dir === undefined ? [] : [{ lang, title, dir }] })
const used = dirs.filter((dir) => measured.some((l) => l.dir === dir))

/** A toolchain's version alone. Runs before 2026-12-28 list every release of Yojson, the installed one (the newest) last. */
const version = (v: string | null) =>
  (v ?? "?").trim().split("\n").at(-1)!.replace(/^(rustc|go version go|uv|Python|openjdk version) ?/, "").replace(/"/g, "").split(" ")[0]

const lines: string[] = []
for (const dir of used) {
  const run = runOf(dir)
  const langs = measured.filter((l) => l.dir === dir).map((l) => l.title)
  lines.push(
    `${used.length > 1 ? `**${langs.join(", ")}:** run` : "Run"} \`${run.started.slice(0, 16).replace("T", " ")} UTC\`, commit [\`${run.commit.slice(0, 12)}\`](https://github.com/betalyra/haus-fmt/commit/${run.commit}), on a ${run.machine} (${model(run)}, ${run.cpus ?? "?"} dedicated vCPUs, ${memory(run)}), ${roundsOf(dir).length} rounds. Raw results: [\`bench/results/${name(dir)}\`](https://github.com/betalyra/haus-fmt/tree/main/bench/results/${name(dir)}).`,
    "",
    `Toolchains: ${Object.entries(run.toolchains).map(([k, v]) => `${k} ${version(v)}`).join(", ")}.`,
    "",
  )
}
for (const { lang, title, dir } of measured) {
  const sources = runOf(dir).sources
  const n = noise(dir, lang)
  lines.push(`### ${title}`, "", `Rounds differ by ${pct(n.median)} for the median task, ${pct(n.p90)} at the 90th percentile.`, "")
  if (load(dir, roundsWith(dir, sources[0]!, lang)[0]!, sources[0]!, lang).rows.every((r) => r.format === "haus")) {
    lines.push("There is no JSON library to compare with: µs per document.", "")
    lines.push(`| Task | haus | ${sources.join(" | ")} |`, `|---|---|${sources.map(() => "---:").join("|")}|`)
    const bySource = sources.map((s) => alone(dir, lang, s))
    // A source can lack a task (Roc's typed ones), so the rows are those of all sources.
    const rows = new Map(bySource.flat().map((r) => [r.haus, r.task]))
    for (const [haus, task] of [...rows].sort((a, b) => ORDER.indexOf(a[1]) - ORDER.indexOf(b[1]))) {
      lines.push(`| ${task} | ${haus} | ${bySource.map((s) => s.find((r) => r.haus === haus)?.us.toFixed(2) ?? "").join(" | ")} |`)
    }
    lines.push("")
    continue
  }
  lines.push(`| Task | haus | against | ${sources.join(" | ")} |`, `|---|---|---|${sources.map(() => "---:").join("|")}|`)
  const bySource = sources.map((s) => pairs(dir, lang, s))
  bySource[0]!.forEach((p, i) => {
    const cells = bySource.map((ps) => {
      const q = ps[i]
      return q === undefined || q.haus !== p.haus || q.json !== p.json ? "" : ratio(median(q.ratios))
    })
    lines.push(`| ${p.task} | ${p.haus} | ${p.json} | ${cells.join(" | ")} |`)
  })
  lines.push("")
}
for (const [lang, title] of LANGS) {
  const reason = dirs.map((dir) => runOf(dir).failed?.[lang]).findLast((x) => x !== undefined)
  if (reason !== undefined && !measured.some((l) => l.lang === lang)) lines.push(`### ${title}`, "", `Not measured: ${reason}.`, "")
}
const tables = lines.join("\n")

if (flags.includes("--print")) {
  process.stdout.write(tables + "\n")
} else {
  const page = "docs/benchmarks.md"
  const text = readFileSync(page, "utf8")
  const start = "<!-- results -->", end = "<!-- /results -->"
  const a = text.indexOf(start), b = text.indexOf(end)
  if (a < 0 || b < a) throw new Error(`${page} has no ${start} … ${end} section`)
  writeFileSync(page, `${text.slice(0, a + start.length)}\n\n${tables}\n${text.slice(b)}`)
  process.stdout.write(`wrote the tables of ${page} from ${used.join(", ")}\n`)
}
