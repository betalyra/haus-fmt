/**
 * The benchmark results the Performance page shows, read from bench/results/
 * when the site is built: the newest speed run (bench/run.sh) and the newest
 * size run (bench/size.sh). Every number is haus relative to JSON, so 1 means
 * "the same as JSON"; the details page (docs/benchmarks.md) has the tables.
 */
import { existsSync, readdirSync, readFileSync } from "node:fs";
import { dirname, join } from "node:path";

/**
 * bench/results/, found from where the site is built (website/ or the repo root):
 * the bundled build moves this module, so its own URL doesn't lead there.
 */
const results = (() => {
  for (let dir = process.cwd(); ; dir = dirname(dir)) {
    const candidate = join(dir, "bench", "results");
    if (existsSync(candidate)) return candidate;
    if (dirname(dir) === dir) throw new Error(`bench/results not found above ${process.cwd()}`);
  }
})();

interface SpeedRow {
  readonly group: "parse" | "typed" | "write";
  readonly input: "corpus" | "per doc";
  readonly format: "json" | "haus";
  readonly impl: string;
  readonly mean_ms: number;
}
interface FormCompression {
  readonly bytes: number;
  readonly perDoc: Readonly<Record<string, number>>;
}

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

const json = <T>(...path: string[]): T => JSON.parse(readFileSync(join(results, ...path), "utf8")) as T;
const runs = (size: boolean) =>
  existsSync(results)
    ? readdirSync(results)
        .filter((d) => d.startsWith("size-") === size && existsSync(join(results, d, "run.json")))
        .sort()
    : [];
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
const pair = <R extends SpeedRow>(rows: readonly R[], lang: string, group: "parse" | "write"): { readonly h: R; readonly j: R } | undefined => {
  const picked = rows.filter(
    (r) =>
      r.input === "per doc" &&
      (lang === "swift"
        ? r.impl.includes("Swift types") && r.group === (group === "parse" ? "typed" : "write")
        : r.group === group && !typed(r.impl) && !r.impl.includes("compact")),
  );
  const h = picked.find((r) => r.format === "haus");
  const j = picked.find((r) => r.format === "json");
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
const runFor = (lang: string): string | undefined =>
  runs(false).findLast((id) =>
    readdirSync(join(results, id)).some((round) => /^round-\d+$/.test(round) && readdirSync(join(results, id, round)).some((source) => existsSync(join(results, id, round, source, `speed-${lang}.json`)))),
  );
const roundsOf = (id: string) => readdirSync(join(results, id)).filter((d) => /^round-\d+$/.test(d));

/**
 * The newest speed run (its machine and rounds), and for each language its own newest run. For each language and task: per source, the median over
 * the rounds of haus's time over the standard JSON library's (the first JSON task
 * of the group, as each harness lists it); the bar is the median over the sources.
 */
export function speed(): SpeedRun | undefined {
  const id = runs(false).at(-1);
  if (id === undefined) return undefined;
  const run = json<{ machine: string; sources: string[] }>(id, "run.json");
  const rounds = roundsOf(id);
  const ratios = (group: "parse" | "write"): Ratio[] =>
    LANGS.flatMap(([lang, label]) => {
      const parts: { label: string; value: number }[] = [];
      let against = "";
      const own = runFor(lang);
      if (own === undefined) return [];
      for (const source of json<{ sources: string[] }>(own, "run.json").sources) {
        const perRound = roundsOf(own).flatMap((round) => {
          const file = join(results, own, round, source, `speed-${lang}.json`);
          if (!existsSync(file)) return [];
          const p = pair((JSON.parse(readFileSync(file, "utf8")) as { rows: SpeedRow[] }).rows, lang, group);
          if (p === undefined) return [];
          against = p.j.impl;
          return [p.h.mean_ms / p.j.mean_ms];
        });
        if (perRound.length > 0) parts.push({ label: sourceName(source), value: median(perRound) });
      }
      return parts.length === 0 ? [] : [{ label, value: median(parts.map((p) => p.value)), parts, note: against }];
    });
  return { id, machine: run.machine, rounds: rounds.length, sources: run.sources, parse: ratios("parse"), write: ratios("write") };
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
  if (runs(false).length === 0) return undefined;
  let docBytes = 0;
  const rows = LANGS.flatMap(([lang, label]) => {
    const own = runFor(lang);
    if (own === undefined) return [];
    const pick = roundsOf(own).flatMap((round) => {
      const file = join(results, own, round, source, `speed-${lang}.json`);
      if (!existsSync(file)) return [];
      const all = (JSON.parse(readFileSync(file, "utf8")) as { rows: (SpeedRow & { us_per_doc: number; mb_s: number; bytes: number; docs: number })[] }).rows;
      const p = pair(all, lang, group);
      if (p === undefined) return [];
      docBytes = p.j.bytes / p.j.docs;
      return [p];
    });
    if (pick.length === 0) return [];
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
  const id = runs(true).at(-1);
  if (id === undefined) return undefined;
  const run = json<{ sources: string[] }>(id, "run.json");
  const bytes: Ratio[] = [];
  const compressed: Ratio[] = [];
  const tokens: Ratio[] = [];
  const tokensMin: Ratio[] = [];
  let tokenizers: { family: string; repo: string; vocab: number }[] = [];
  const datasets: { name: string; label: string; docs: number; jsonBytes: number }[] = [];
  for (const source of run.sources) {
    const c = json<{ codecs: string[]; forms: Record<string, FormCompression> }>(id, source, "compression.json");
    const j = c.forms["json_min"]!, h = c.forms["haus_min"]!;
    bytes.push({ label: sourceName(source), value: h.bytes / j.bytes, parts: [] });
    const codecs = c.codecs.map((name) => ({ label: name, value: h.perDoc[name]! / j.perDoc[name]! }));
    compressed.push({ label: sourceName(source), value: (codecs.find((x) => x.label.startsWith("brotli")) ?? codecs[0]!).value, parts: codecs });
    const t = json<{ tokenizers: { name: string; family: string; repo: string; vocab: number }[]; documents: string[]; counts: Record<string, Record<string, number[]>> }>(id, source, "tokens.json");
    tokenizers = t.tokenizers.map((k) => ({ family: k.family, repo: k.repo, vocab: k.vocab }));
    datasets.push({ name: source, label: sourceName(source), docs: t.documents.length, jsonBytes: j.bytes });
    const sum = (xs: readonly number[] | undefined) => (xs ?? []).reduce((a, x) => a + x, 0);
    const ratios = (haus: string, json: string) =>
      t.tokenizers.map((k) => ({ label: k.family, value: sum(t.counts[k.name]?.[haus]) / sum(t.counts[k.name]?.[json]) }));
    const pretty = ratios("haus_pretty", "json_pretty");
    const min = ratios("haus_min", "json_min");
    tokens.push({ label: sourceName(source), value: geomean(pretty.map((p) => p.value)), parts: pretty });
    tokensMin.push({ label: sourceName(source), value: geomean(min.map((p) => p.value)), parts: min });
  }
  return { id, sources: run.sources, bytes, compressed, tokens, tokensMin, tokenizers, datasets };
}
