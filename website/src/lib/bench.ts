/**
 * The benchmark results the Performance page shows, read from bench/results/
 * when the site is built: the newest speed run (bench/run.sh) and the newest
 * size run (bench/size.sh), haus files read with their schema
 * (bench/results.ts). Every number is haus relative to JSON, so 1 means
 * "the same as JSON"; the details page (docs/benchmarks.md) has the tables.
 */
import { existsSync, readdirSync } from "node:fs";
import { dirname, join } from "node:path";
import { openResults, roundFiles, type Round, type Row, type Run } from "../../../bench/results.ts";

/**
 * bench/, found from where the site is built (website/ or the repo root):
 * the bundled build moves this module, so its own URL doesn't lead there.
 */
const bench = (() => {
  for (let dir = process.cwd(); ; dir = dirname(dir)) {
    const candidate = join(dir, "bench");
    if (existsSync(join(candidate, "results"))) return candidate;
    if (dirname(dir) === dir) throw new Error(`bench/results not found above ${process.cwd()}`);
  }
})();
const results = join(bench, "results");
const files = openResults(join(bench, "results.schema.haus"));

/** One bar: haus relative to JSON (a ratio, 1 = the same), with what it is made of. */
export interface Ratio {
  readonly label: string;
  readonly value: number;
  /** The parts the value is the median or mean of, for the hover text. */
  readonly parts: readonly { readonly label: string; readonly value: number }[];
  readonly note?: string;
}

const LANGS: readonly (readonly [string, string])[] = [
  ["rust", "Rust"],
  ["go", "Go"],
  ["zig", "Zig"],
  ["jvm", "Java / Kotlin"],
  ["typescript", "TypeScript"],
  ["blood", "Blood"],
  ["swift", "Swift"],
  ["ocaml", "OCaml"],
  ["python", "Python"],
]; // Roc is measured too, but has no JSON library to compare with.
const SOURCES: Readonly<Record<string, string>> = {
  "github-rest": "API responses (GitHub)",
  stripe: "API objects (Stripe)",
  kubernetes: "Configuration (Kubernetes)",
  "vega-lite": "Chart specs (Vega-Lite)",
  bfcl: "LLM tool calls (BFCL)",
  geojson: "Numbers (GeoJSON countries)",
};
export const sourceName = (s: string) => SOURCES[s] ?? s;

/** The runs that have `file`, oldest first. */
const runsWith = (file: string) => readdirSync(results).filter((d) => existsSync(join(results, d, file))).sort();
const speedRuns = runsWith("run.haus");

interface Loaded {
  readonly run: Run;
  readonly rounds: readonly Round[];
}
const loaded = new Map<string, Loaded>();
/** A speed run and its rounds, read once. */
const load = (id: string): Loaded => {
  const known = loaded.get(id);
  if (known !== undefined) return known;
  const read = { run: files.run.read(join(results, id, "run.haus")), rounds: roundFiles(join(results, id)).map((path) => files.round.read(path)) };
  loaded.set(id, read);
  return read;
};
const median = (xs: readonly number[]) => {
  const s = [...xs].sort((a, b) => a - b);
  const m = s.length >> 1;
  return s.length % 2 === 1 ? s[m]! : (s[m - 1]! + s[m]!) / 2;
};
const geomean = (xs: readonly number[]) => Math.exp(xs.reduce((a, x) => a + Math.log(x), 0) / xs.length);

/** A write that knows the schema (typed): left out of the plain write. */
const typed = (impl: string) => /typed|Go types|fast-json-stringify/.test(impl);

/**
 * haus's row and the standard JSON library's, per document. Values without a type on both sides, but
 * for Swift: people read JSON there into their own types (Codable), so its rows are JSONDecoder's and
 * JSONEncoder's, not JSONSerialization's, which is many times slower on Linux.
 */
const pair = (rows: readonly Row[], lang: string, group: "Parse" | "Write"): { readonly h: Row; readonly j: Row } | undefined => {
  const picked = rows.filter(
    (r) =>
      r.input === "PerDoc" &&
      (lang === "swift"
        ? r.impl.includes("Swift types") && r.group === (group === "Parse" ? "Typed" : "Write")
        : r.group === group && !typed(r.impl) && !r.impl.includes("compact")),
  );
  const h = picked.find((r) => r.format === "Haus");
  const j = picked.find((r) => r.format === "Json");
  return h === undefined || j === undefined ? undefined : { h, j };
};

export interface SpeedRun {
  readonly id: string;
  readonly machine: string;
  readonly rounds: number;
  readonly sources: readonly string[];
  /** haus against the language's standard JSON library, per document: parse and write. */
  readonly parse: readonly Ratio[];
  readonly write: readonly Ratio[];
}

/**
 * The newest speed run that measured `lang`: a run can measure only some
 * languages (`remote.sh --langs`), and each language shows its newest numbers.
 */
const runFor = (lang: string): Loaded | undefined => {
  const id = speedRuns.findLast((id) => load(id).rounds.some((round) => [...round.sources.values()].some((source) => source.languages.has(lang))));
  return id === undefined ? undefined : load(id);
};
/** haus's row and the JSON library's in each round of a run that measured `lang` on `source`. */
const pairs = (own: Loaded, source: string, lang: string, group: "Parse" | "Write") =>
  own.rounds.flatMap((round) => pair(round.sources.get(source)?.languages.get(lang)?.rows ?? [], lang, group) ?? []);

/**
 * The newest speed run (its machine and rounds), and for each language its own newest run. For each language and task: per source, the median over
 * the rounds of haus's time over the standard JSON library's (the first JSON task
 * of the group, as each harness lists it); the bar is the median over the sources.
 */
export function speed(): SpeedRun | undefined {
  const id = speedRuns.at(-1);
  if (id === undefined) return undefined;
  const { run, rounds } = load(id);
  const ratios = (group: "Parse" | "Write"): Ratio[] =>
    LANGS.flatMap(([lang, label]) => {
      const parts: { label: string; value: number }[] = [];
      let against = "";
      const own = runFor(lang);
      if (own === undefined) return [];
      for (const source of own.run.sources) {
        const perRound = pairs(own, source, lang, group);
        if (perRound.length === 0) continue;
        against = perRound.at(-1)!.j.impl;
        parts.push({ label: sourceName(source), value: median(perRound.map((p) => p.h.mean_ms / p.j.mean_ms)) });
      }
      return parts.length === 0 ? [] : [{ label, value: median(parts.map((p) => p.value)), parts, note: against }];
    });
  return { id, machine: run.machine, rounds: rounds.length, sources: run.sources, parse: ratios("Parse"), write: ratios("Write") };
}

/** One language's time for one document, haus and its standard JSON library. */
export interface PerDoc {
  readonly label: string;
  readonly haus: number;
  readonly json: number;
  /** The JSON library, as the harness names it. */
  readonly against: string;
  /** Throughput, MB per second of each format's own text. */
  readonly hausMbs: number;
  readonly jsonMbs: number;
}

/**
 * Microseconds per document of one source (the median over the rounds), for
 * reading (`parse`) or writing (`write`): haus against the standard JSON library.
 */
export function perDocument(group: "parse" | "write", source = "github-rest"): { rows: PerDoc[]; docBytes: number } | undefined {
  if (speedRuns.length === 0) return undefined;
  let docBytes = 0;
  const rows = LANGS.flatMap(([lang, label]) => {
    const own = runFor(lang);
    if (own === undefined) return [];
    const pick = pairs(own, source, lang, group === "parse" ? "Parse" : "Write");
    if (pick.length === 0) return [];
    docBytes = pick.at(-1)!.j.bytes / pick.at(-1)!.j.docs;
    return [{
      label,
      haus: median(pick.map((p) => p.h.us_per_doc)),
      json: median(pick.map((p) => p.j.us_per_doc)),
      against: pick[0]!.j.impl,
      hausMbs: median(pick.map((p) => p.h.mb_s)),
      jsonMbs: median(pick.map((p) => p.j.mb_s)),
    }];
  });
  return { rows, docBytes };
}

export interface SizeRun {
  readonly id: string;
  readonly sources: readonly string[];
  /** Minified haus bytes over minified JSON bytes, per source. */
  readonly bytes: readonly Ratio[];
  /** The same, each document compressed with brotli at its lowest level measured (as servers compress on the fly); every codec and level in the tooltip. */
  readonly compressed: readonly Ratio[];
  /** Tokens of formatted haus over formatted JSON, per source: the geometric mean over the tokenizers. */
  readonly tokens: readonly Ratio[];
  /** The same for minified haus over minified JSON. */
  readonly tokensMin: readonly Ratio[];
  readonly tokenizers: readonly { readonly family: string; readonly repo: string; readonly vocab: number }[];
  /** The datasets: documents and their minified JSON size. */
  readonly datasets: readonly { readonly name: string; readonly label: string; readonly docs: number; readonly jsonBytes: number }[];
}

/** The newest size run (bench/size.sh). */
export function size(): SizeRun | undefined {
  const id = runsWith("size.haus").at(-1);
  if (id === undefined) return undefined;
  const run = files.sizes.read(join(results, id, "size.haus"));
  const bytes: Ratio[] = [];
  const compressed: Ratio[] = [];
  const tokens: Ratio[] = [];
  const tokensMin: Ratio[] = [];
  let tokenizers: { family: string; repo: string; vocab: number }[] = [];
  const datasets: { name: string; label: string; docs: number; jsonBytes: number }[] = [];
  for (const [source, s] of run.sources) {
    const j = s.bytes.get("json_min")!, h = s.bytes.get("haus_min")!;
    bytes.push({ label: sourceName(source), value: h.bytes / j.bytes, parts: [] });
    const codecs = s.codecs.map((name) => ({ label: name, value: h.perDoc.get(name)! / j.perDoc.get(name)! }));
    compressed.push({ label: sourceName(source), value: (codecs.find((x) => x.label.startsWith("brotli")) ?? codecs[0]!).value, parts: codecs });
    tokenizers = s.tokenizers.map((k) => ({ family: k.family, repo: k.repo, vocab: k.vocab }));
    datasets.push({ name: source, label: sourceName(source), docs: s.documents.length, jsonBytes: j.bytes });
    const tokensOf = (tokenizer: string, form: string) => {
      const column = s.forms.indexOf(form);
      return s.documents.reduce((sum, d) => sum + (d.tokens.get(tokenizer)?.[column] ?? 0), 0);
    };
    const ratios = (haus: string, json: string) => s.tokenizers.map((k) => ({ label: k.family, value: tokensOf(k.name, haus) / tokensOf(k.name, json) }));
    const pretty = ratios("haus_pretty", "json_pretty");
    const min = ratios("haus_min", "json_min");
    tokens.push({ label: sourceName(source), value: geomean(pretty.map((p) => p.value)), parts: pretty });
    tokensMin.push({ label: sourceName(source), value: geomean(min.map((p) => p.value)), parts: min });
  }
  return { id, sources: [...run.sources.keys()], bytes, compressed, tokens, tokensMin, tokenizers, datasets };
}
