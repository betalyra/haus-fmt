# Experiment: making JavaScript objects faster in the TypeScript parser

A one-day spike (2026-12-15). It measures how much each of a few techniques speeds up turning haus text into JavaScript objects, alone and combined, in the plain TypeScript binding. Nothing in `typescript/packages/haus` was changed. The parts that were changed are copied here and given switches: the `Reader`, the generic `readValue`, and the read side of the code generator. Everything else is imported from the package's built `dist/`.

## Decision (2026-12-15)

- **No `Value` redesign.** haus puts safety, security and human friendliness first; performance never at their cost. Records as plain objects (T3) would break key order for integer-like keys (`"1"` moves first), safety against `__proto__` keys, immutability (values are frozen) and validity by construction (`str` checks Unicode). The variant that keeps all of them (null-prototype, frozen, order kept) keeps almost none of the gain. Generic values may get ergonomic helpers on top of the current model instead.
- **Next:** numbers from their digits in the typed readers (T8), and finding out why `h.optimize`'s generated code is slower than the default closures on varied data. The rest is not worth doing.

## In short

- **Two premises of the brief were already out of date.**
  - **T1 (strings as slices) is already in the package.** The reader returns `src.slice(a, b)` for strings and keys without escapes.
  - **T5 (one-pass, schema-directed decoding) is also already in the package.** `h.parse` reads straight from the text into the final objects with compiled closures (`codec.ts`). It falls back to parsing a `Value` and decoding it (the two-pass path) only to report errors. `h.optimize` adds generated code with one object literal per record (`codegen.ts`). The two-pass path, measured on its own, is 1.5–2× slower than today's `h.parse`. So that saving has already been made.
- **No API-compatible change to the generic parser helps on every source.**
  - On GeoJSON (the same record shape over and over), key reuse (T6) and the key cache (T2) give +30% and +7%. Together with T1 and T4 that is +36%.
  - On GitHub, where nearly every document is another type, the same changes cost 13–28%. On Kubernetes they cost 5–15%.
- **The one change that helps everywhere on the generic path is lighter values (T3).** That means plain objects or pairs instead of `Map`s, and no wrapper per string or size/depth bookkeeping. It gains +13–49%, but it changes the `Value` API.
- **On the typed path, the gains are numbers made straight from the digits (T8) and the key cache, on number-heavy, map-heavy data.**
  - GeoJSON: T5 with T1+T2+T4/T8 is +27–35% over today's `h.parse`, which brings it from 1.65× to 1.26× JSON.parse. JSON.parse + Ajv is 1.01×.
  - Kubernetes: +6%.
  - GitHub: this generator loses 2×, because it doesn't share code between the 444 root types. The package's own generated code loses there too (0.70×).
- **Measured and not worth doing:**
  - Lazy numbers (T4): ±0.
  - Eager `Number()` on every number: −2 to −12%.
  - Per-key-list object factories (T7): −7 to −17%.
  - Null-prototype records: worse than `{}`.
  - Replacing the sticky regexes with a char-table loop (T1/T9): −14% on GitHub's long URLs, ±0 to +4% elsewhere.

## What was measured

| | Technique | Where | Switch |
|---|---|---|---|
| T1 | strings and identifiers found by a `charCodeAt` loop over a 128-entry class table (T9) instead of the sticky regexes, and returned as the slice directly. Slices themselves are already there: `basicString` returns `"" + slice`. | `src/reader.ts` | `Flags.scan` |
| T2 | a key cache: keys and tags without escapes go through a global table (4096 slots, keys ≤ 64 characters) keyed by a hash of their text. A hit returns the same, internalized string, as V8's JSON.parse does. A miss stores a flat copy, so a document isn't kept alive by a slice. | `src/reader.ts` `cached` | `Flags.keyCache` |
| T3 | lighter generic values: strings as JS strings, arrays as JS arrays, numbers as a small object with the exact text, variants as `{ tag, args }`, bytes as `Uint8Array`, and no size/depth per container. Records come in three forms: `{}`, `Object.create(null)`, or flat pairs `[k0, v0, k1, v1, …]`. | `src/generic.ts` | `values` |
| T4 | numbers on demand: the source span is kept and the text made on first access ("lazy"). For comparison, "eager" keeps the text plus `Number(text)`. | `src/generic.ts` | `numbers` |
| T5 | one-pass, schema-directed decoding by a generator: a copy of `codegen.ts`'s read side, driven by the copied reader. Every leaf (String, Int, Float64, Bool, enums, std/time tags, Maybe of them) is read in place, with no call per leaf. It returns exactly what `h.parse` returns, and falls back to the package's generic path on any error, as `codec.ts` does. | `src/typed.ts` | `TYPED_VARIANTS` |
| T6 | homogeneous key reuse ("map feedback"): each place in the tree (a record's field, an array's items) remembers the key list of the last record read there. The next record's keys are compared in place against it (`Reader.keyMatches`), and its strings are reused with no scan, no new string, and no duplicate check while they match. | `src/generic.ts` `Site` | `keyReuse` |
| T7 | build each record at its closing brace: values are buffered, then the object is made by a `new Function` factory per key list (`b => ({ k0: b[0], … })`), so it has one hidden class. On T3 `{}` only. | `src/generic.ts` | `factory` |
| T8 | numbers straight from the digits on the typed path. Float64 is `m / 10^f` when there are ≤ 15 significant digits and ≤ 22 decimals, since both are exact and the one division rounds correctly. Int is `BigInt(n)` for ≤ 15 digits. Anything else takes the text. | `src/reader.ts` `fastFloat`, `fastInt` | `fastNumbers` |

Skipped, from the second list of techniques:

- **`indexOf` hops to the next quote.** Every character of a string must still be checked for control and bidirectional characters (spec §4), so a hop would mean a second pass. The sticky regex already scans natively.
- **Flattening the input.** The documents come from `readFileSync` and are already flat.
- **T10 (arrays with `push`, not `new Array(n)`).** The package and every variant already build arrays with `push`.
- **Smi accumulation for the generic path.** Generic numbers stay exact text (spec §2), so there was nothing to apply it to. T4 eager measures what converting costs instead.

## Method

The corpora are bench's exported corpora (`bench convert`): github-rest (532 documents, 444 root types), kubernetes (239), and geojson (177, almost all coordinates). Each was measured per document, as `bench/speed/ts` does: tinybench, every document once per iteration, 500 ms warm-up and 1500 ms measured, with garbage collected before each task.

- **One process per variant and source** (`src/run.ts` spawns `src/bench.ts`). No variant's type feedback or optimized code can shape another's. JSON.parse is measured in the same process, and every ratio is to that process's own JSON.parse, which absorbs drift on a shared machine.
- **Gain** is the baseline's ratio over the variant's (above 1 means faster). The generic baseline is `base`: the copied parser with every switch off, which matches `package parse` within 1–4%. The typed baseline is the package's `h.parse` with its default closures.
- **The typed JSON baselines** are `bench/speed/ts/validators.ts`'s Ajv and Zod validators, built from the same JSON Schema.
- **Two rounds** were run on an M1 Max laptop with Node v26.13.1, and another agent may have been benchmarking at the same time. They agree within 10% on every variant but one: T5 + T2 on github-rest (0.46× and 0.36×), which is slow in both rounds anyway. The row "all but T7" was added after the two rounds and measured twice right after them.

```sh
node src/check.ts 300                       # correctness (results/check.json)
node src/run.ts 1 1500 500                  # one round, ~7 min (results/round-1.{json,md})
node src/summary.ts 1 2                     # rounds side by side (results/summary.md)
node --expose-gc src/bench.ts typed geojson "T5 + T1 + T2 + T4/T8"   # one variant
```

These run from `experiments/ts-objects/`, after `pnpm --dir typescript --filter haus-bench run prepare-haus` and `convert`. `results/round-quick.*` is a 100 ms smoke run of the harness; ignore it.

## Results

Each cell is round 1 / round 2. "× JSON.parse" is the time per document over JSON.parse's (lower is better). "gain" is over the baseline (higher is better). Per source, with µs per document: `results/summary.md`.

### Generic parse (text → value tree, no schema); baseline `base`

| Variant | github-rest: × JSON.parse | kubernetes: × JSON.parse | geojson: × JSON.parse | github-rest: gain | kubernetes: gain | geojson: gain |
|---|---:|---:|---:|---:|---:|---:|
| package parse | 2.70 / 2.72 | 1.87 / 1.87 | 1.93 / 1.96 | 1.02 / 0.99 | 1.04 / 1.02 | 0.98 / 0.96 |
| base (copy, switches off) | 2.74 / 2.69 | 1.95 / 1.90 | 1.89 / 1.88 | 1.00 / 1.00 | 1.00 / 1.00 | 1.00 / 1.00 |
| T1 scan | 3.12 / 3.14 | 1.95 / 1.88 | 1.83 / 1.89 | 0.88 / 0.86 | 1.00 / 1.01 | 1.04 / 1.00 |
| T2 key cache | 3.21 / 3.13 | 1.90 / 1.88 | 1.75 / 1.77 | 0.85 / 0.86 | 1.03 / 1.01 | 1.08 / 1.06 |
| T6 key reuse | 3.31 / 3.08 | 2.18 / 2.23 | 1.48 / 1.42 | 0.83 / 0.87 | 0.89 / 0.85 | 1.28 / 1.32 |
| T4 lazy numbers | 2.73 / 2.68 | 2.04 / 1.99 | 1.88 / 1.89 | 1.01 / 1.00 | 0.96 / 0.95 | 1.01 / 1.00 |
| T4 eager numbers (cost) | 2.76 / 2.76 | 2.01 / 1.94 | 2.09 / 2.14 | 0.99 / 0.98 | 0.97 / 0.98 | 0.91 / 0.88 |
| T3 light, `{}` | 2.42 / 2.27 | 1.52 / 1.54 | 1.58 / 1.57 | 1.13 / 1.18 | 1.29 / 1.23 | 1.20 / 1.20 |
| T3 light, null-proto | 2.72 / 2.70 | 1.76 / 1.80 | 1.74 / 1.72 | 1.01 / 1.00 | 1.11 / 1.06 | 1.09 / 1.09 |
| T3 light, pairs | 2.50 / 2.58 | 1.31 / 1.33 | 1.76 / 1.80 | 1.10 / 1.04 | 1.49 / 1.42 | 1.07 / 1.05 |
| T7 factory (on T3 `{}`) | 3.30 / 3.21 | 2.10 / 2.10 | 2.06 / 2.07 | 0.83 / 0.84 | 0.93 / 0.90 | 0.92 / 0.91 |
| API-compatible: T1+T2+T6+T4 lazy | 3.75 / 3.73 | 2.05 / 2.07 | 1.39 / 1.39 | 0.73 / 0.72 | 0.95 / 0.92 | 1.36 / 1.36 |
| all but T7: T1+T2+T3`{}`+T4 lazy+T6 | 3.66 / 3.65 | 1.64 / 1.69 | 1.08 / 1.11 | 0.75 / 0.74 | 1.19 / 1.12 | 1.75 / 1.70 |
| all: T1+T2+T3`{}`+T4 lazy+T6+T7 | 3.88 / 3.79 | 2.28 / 2.28 | 1.12 / 1.11 | 0.71 / 0.71 | 0.86 / 0.83 | 1.70 / 1.70 |

### Typed parse (text → the objects `h.parse` returns); baseline `package h.parse (closures)`

| Variant | github-rest: × JSON.parse | kubernetes: × JSON.parse | geojson: × JSON.parse | github-rest: gain | kubernetes: gain | geojson: gain |
|---|---:|---:|---:|---:|---:|---:|
| JSON.parse + Ajv | 1.81 / 1.79 | 2.01 / 2.02 | 1.01 / 1.01 | 1.58 / 1.54 | 0.95 / 0.94 | 1.66 / 1.61 |
| JSON.parse + Zod | 2.77 / 2.84 | 4.45 / 4.47 | 1.98 / 1.99 | 1.03 / 0.97 | 0.43 / 0.42 | 0.85 / 0.82 |
| package generic path (two passes: Value tree, then decode) | 4.34 / 4.29 | 3.95 / 3.88 | 2.55 / 2.58 | 0.66 / 0.64 | 0.49 / 0.49 | 0.66 / 0.63 |
| **package h.parse (closures, one pass)** | 2.86 / 2.76 | 1.92 / 1.89 | 1.68 / 1.63 | 1.00 / 1.00 | 1.00 / 1.00 | 1.00 / 1.00 |
| package generated (`h.optimize`, one pass) | 3.96 / 3.99 | 1.84 / 1.88 | 1.73 / 1.65 | 0.72 / 0.69 | 1.04 / 1.00 | 0.97 / 0.99 |
| T5 one pass, leaves in place | 5.68 / 5.70 | 2.05 / 2.01 | 1.65 / 1.63 | 0.50 / 0.48 | 0.93 / 0.94 | 1.02 / 1.00 |
| T5 + T1 scan | 6.27 / 6.15 | 1.95 / 1.95 | 1.58 / 1.55 | 0.46 / 0.45 | 0.99 / 0.97 | 1.06 / 1.05 |
| T5 + T2 key cache | 6.18 / 7.63 | 2.05 / 1.88 | 1.48 / 1.51 | 0.46 / 0.36 | 0.94 / 1.00 | 1.13 / 1.08 |
| T5 + T4/T8 numbers from digits | 5.72 / 5.76 | 1.84 / 1.92 | 1.48 / 1.47 | 0.50 / 0.48 | 1.04 / 0.98 | 1.13 / 1.11 |
| T5 + T1 + T2 + T4/T8 | 6.30 / 6.25 | 1.81 / 1.79 | 1.24 / 1.28 | 0.45 / 0.44 | 1.06 / 1.06 | 1.35 / 1.27 |

### Reading the numbers

- **The workload decides.**
  - GeoJSON repeats one record shape (`properties`, about 160 keys) and is mostly coordinates. Anything that remembers keys (T2, T6) or skips the number text (T8) pays off there.
  - GitHub's documents are each another type with mostly long strings. There, per-shape state is overhead, and the native sticky regex beats a JS loop on long URLs. That is T1's −14%.
  - Kubernetes is small records with few repeats, and only lighter objects help it.
- **Allocation itself is cheap in V8, and building the objects in their final form is what counts.**
  - Lazy numbers (T4) save a short string but make the number object bigger: net ±0.
  - The key cache saves an allocation but hashes every key: a gain only where keys repeat often.
  - Lighter values (T3) remove the wrapper objects, the `Map`s and the size/depth pass over every container's children, which is the one change that pays everywhere. Pairs suit Kubernetes' small records; `{}` suits GitHub.
- **Factories per key list (T7) lose everywhere.** The cost is a call through a megamorphic site to one of many factories, plus finding the factory (a joined-key lookup when the list changed). V8 already gives `{}` built in the same key order one hidden class.
- **On the typed path, the existing one-pass closures are hard to beat on a many-types workload.**
  - Generated code, the package's (`h.optimize`) or this one, has a function per type that runs once per document, which is cold code. The package documents this ("for many types each used a few times, the default … is as fast or faster").
  - This generator is worse on GitHub (0.5×) because it generates each root type's code anew, without codegen's reuse across roots, and inlined leaves make every function larger.
  - Its numbers on GitHub therefore don't show what T1/T2/T8 would do inside the closures.

## Correctness

`node src/check.ts 300` writes `results/check.json`. No differences were found.

- **Generic, every variant:**
  - All 948 corpus documents give the same value as the package's `parse`. Records have the same fields in the same order, and numbers the same text.
  - All 164 conformance files (`test-suite/valid`, `test-suite/invalid`) give the same outcome: the same value, or the same error class, code, message, offset, line and column.
  - So do 900 mutated corpus documents (one character deleted, replaced or inserted at a seeded random place; 367 of them rejected).
- **Typed, every T5 variant on each source:**
  - Every document gives the same result as `h.parse`. The comparison covers prototypes, own keys in order, Map entries in order, bigints, `Object.is` numbers, the frozen `None`, and haus Values inside `Any`.
  - No document fell back to the generic path, and every root schema was generated.
  - 300 mutated documents per source (137–143 rejected) give the same value or the same error (class, code, message, path, position).
  - T5 hands every error to the package's generic path, as `codec.ts` does, so its errors are the package's by construction.
- **The check finds differences when they exist.** On `{a: 1, "1": [x"ff", Some(2.50)], b: "s"}` it reports that T3 `{}`, T3 null-proto, T7 and "all" give the fields in another order (`"1"` first). That is a real breakage of object-based records, described below. The corpora have no integer-like keys, so it doesn't show there.

## What it would take to bring each into the real parser

| | Cost and what it changes | Verdict |
|---|---|---|
| T8 numbers from digits (typed Float64, Int) | Small and local: two reader methods (`fastFloat`, `fastInt`) and their use in the Float64/Int/smallInt closures in `codec.ts` and in `codegen.ts`. No API change. Exactness is by construction: it is the classic exact fast path, and everything else takes `Number(text)` / `BigInt(text)` as today. Wants a fuzz target against `Number(text)`. Float32 keeps its exact rounding path. | Do it. +11–13% on GeoJSON typed, neutral elsewhere. |
| T2 key cache | Medium. It is a global cache, so memory is held across parses (bounded: 4096 keys ≤ 64 chars, internalized copies, no document kept alive). It hashes every key. | Only together with a way to switch it off for heterogeneous data. Gains on repeated keys (GeoJSON +7%, typed `Map` keys +8–13%), costs 14% on GitHub generic. |
| T6 key reuse | Medium: per-site state in the parser, kept across parses. Duplicate keys are still detected, because a match means the keys are distinct; that is checked. | As T2: +28–32% on homogeneous data, −11% to −17% on heterogeneous. An adaptive version (stop matching at a site after misses) is not measured. |
| T3 light values | Large and breaking. `Value` is a set of frozen classes with `kind`, `size` and `depth`. The writers use size/depth for the node limit and to detect a value changed after it was built (`value-changed`), and `isValue`, `equals`, `canonical`, `hash`, `format`, the JSON mappings, `Any` in typed values, the effect binding and every test read them. Light values would need size/depth recomputed by the writers (one extra walk). Records as `{}` change field order for integer-like keys (`"1"` comes first; spec records keep order) and need care with `__proto__`. Pairs keep order but are awkward to read. Null-prototype objects are dictionary-mode in V8 and slower than `{}`. | The largest gain on the generic path that is the same on every source (+13–49%), but only as a deliberate redesign of the `Value` model (pre-1.0, so allowed). Don't do it piecemeal. |
| T4 lazy numbers | Small: a getter, and it keeps the whole source text alive for as long as any number lives. | Don't: ±0. |
| T4 eager `Number()` | | Don't: −2% to −12%. |
| T1 table-driven scan | Small. | Don't: −14% on long strings, ±0 to +4% elsewhere. The regexes stay. |
| T5 generator (leaves in place) | The package already has one-pass decoding, both closures and generated code. Inlining leaves gives nothing on top (geojson 1.00–1.02×, kubernetes 0.93×). | Nothing to bring. The two-pass path is already avoided wherever it can be. |
| T7 per-key-list factories | Medium. | Don't: −7% to −17%. |

## Recommendation, in order of gain per effort

1. **Numbers from digits for Float64 and Int (T8) in the package's closures and generated readers.** It is small, local and API-compatible. On number-heavy typed data it gives +11–13% (GeoJSON), and it is neutral elsewhere. It is the cheapest real gain found. Measure it inside the closures, since here it was measured on top of T5 only.
2. **Lighter generic values (T3), as a deliberate change to the `Value` model before 1.0.** It is the only change on the generic path that gains on all three sources (+13–29% with `{}`, up to +49% with pairs on Kubernetes). Combined with key reuse it brings GeoJSON from 1.9× to 1.1× JSON.parse. It is a large, breaking change: decide the representation first (order-preserving: pairs, or `{}` plus a key list), then the writers' limits without stored size/depth.
3. **Key cache and key reuse (T2, T6), only behind an adaptive switch** that turns them off where keys don't repeat. They give +6% to +36% on homogeneous data (GeoJSON) and −5% to −28% on heterogeneous data (GitHub, Kubernetes). Worth a follow-up spike on adaptivity before any product change.
4. **Not worth doing:** a table-driven scan in place of the sticky regexes (T1/T9), lazy or eager numbers (T4), per-key-list factories (T7), null-prototype records, and a further generator for one-pass decoding (T5). The two-pass cost the brief describes is already gone from `h.parse`.

Where the remaining typed gap to JSON.parse + Ajv likely sits was **not measured** here: GitHub's `Int` values decode to `BigInt` (an allocation each), every present nullable value is a `{ _tag: "Some", value }` object, maps are `Map`s, and `Instant`s go through a regex and a conversion. Those are API decisions, not parser speed. A measurement of each would be the next step.

## Not done, and caveats

- **Laptop numbers.** These were measured on an M1 Max, possibly with another agent's benchmark running. The ratios to an in-process JSON.parse and the two agreeing rounds limit, but don't remove, that noise.
- **T5 shares no code across root types.** That is why it loses on GitHub. Shapes it doesn't generate (Secret, refinements, transforms, Recursive, BigInt ranges, open variants, AnyTag, positional cases) take `h.parse`. None occurs in these corpora.
- **T8 is typed only.** Generic numbers stay exact text (spec §2).
- **T2/T6 are only half-explored.** The adaptive variant isn't built, and the cache's hit rate isn't reported.
