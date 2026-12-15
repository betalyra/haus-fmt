# Experiment: haus in WebAssembly, with and without SIMD

The question was whether a haus parser compiled from Rust to WebAssembly, with
simd128, beats or usefully complements the TypeScript parser and `JSON.parse`
in Node. The answer decides whether an optional `@haus-fmt/wasm` package is
worth building. This is an experiment, not a product. Nothing here ships, and
`@haus-fmt/haus` is unchanged.

**Short answer.** Whole-document parsing into JS values is not where
WebAssembly pays. It is 1.1 to 1.25× faster than the TypeScript parser and
still 1.9 to 2.6× slower than `JSON.parse`, because building the JS objects
takes about two thirds of the time. Work that stays inside WebAssembly is
another story:

- `check` is 3.8 to 4.6× faster than TypeScript, and 1.3 to 2× faster than `JSON.parse`.
- The canonical form, the hash and self-describing JSON are 1.4 to 3.6× faster than TypeScript.
- Reading a few fields through an index is 2.7 to 3.6× faster than TypeScript, and on par with or faster than `JSON.parse` plus the same reads.
- Numbers into a `Float64Array` are 3.7 to 5.2× faster than TypeScript, and about 1.75× faster than `JSON.parse` plus a walk.

SIMD makes no measurable difference on these corpora. Recommendation: build
`@haus-fmt/wasm` only as an optional package for (b) to (d), and not as a
faster `parse`. Details are [at the end](#recommendation).

## What was built

```
experiments/wasm-simd/
  Cargo.toml, Cargo.lock   a cdylib crate (its own workspace), rust/haus by path with its `hash` feature
  src/lib.rs               the exports: raw #[no_mangle] extern "C" functions over linear memory
  src/tape.rs              the tape parser: a copy of rust/haus/src/parser.rs that writes a flat u32 tape, not Values
  src/scan.rs              rust/haus's scanners (SWAR, 8 bytes in a u64), plus simd128 versions (16 bytes) behind features
  src/keys.rs              rust/haus's duplicate-key check, over borrowed keys
  build.sh                 builds dist/{scalar,autovec,simd,simd-digits}.wasm
  js/haus-wasm.ts          the JS side: loads a module, copies input in, reads tape, text, floats and errors out
  js/correctness.ts        every WASM result against the TypeScript parser's (corpora and test-suite/)
  js/speed.ts              the benchmark (tinybench, per document, as in bench/speed/ts)
  js/report.ts             the summary tables below, from results/*.json
  results/                 the two rounds measured (<source>.json, <source>.round2.json)
```

**Toolchain: raw exports, no wasm-bindgen.** The module exports plain functions
that take a length and flags. JS writes the input into a buffer the module
owns (`TextEncoder.encodeInto` for a string, `Uint8Array.set` for bytes),
calls the function, and reads the results straight out of `memory.buffer`:
the tape as a `Uint32Array` view, texts through `TextDecoder`, floats as a
`Float64Array` copy, and errors as code, line and column. Two reasons:

- It is the smallest toolchain. You need `rustup target add wasm32-unknown-unknown` and nothing else: no wasm-bindgen CLI matched to a crate version, and no wasm-pack.
- The boundary is explicit, so its cost can be measured on its own. That is one of the questions here.

**Two parsers inside each module:**

1. **The tape parser** (`src/tape.rs`). It is a copy of rust/haus's parser with
   every check kept, in the same order and with the same error codes. Its
   output is a pre-order tape of `u32` words, one node per value:
   - a number or string is `[kind, start, len]`, pointing into the input, or into an arena if it had escapes;
   - an array or record is `[kind | n << 4, next]`, where `next` lets a reader skip the whole subtree;
   - a variant is `[kind | n << 4, next, tag start, tag len]`.

   Keys stay borrowed from the input. When the input isn't ASCII, one pass
   turns the byte offsets into UTF-16 offsets, so JS can `slice` the string
   it already has instead of decoding each string.
2. **rust/haus itself** (`haus::parse_one_with`), for `canonical`, `hash`
   (`sha2`, the crate's optional `hash` feature) and `to_haus_json`, and as
   the reference.

**SIMD on and off, all from the same crate:**

| Module | Flags | The scanners |
|---|---|---|
| `scalar.wasm` | none | rust/haus's SWAR scanners: plain string text, identifiers, the UTF-16 count, 8 bytes in a u64 |
| `autovec.wasm` | `-C target-feature=+simd128` | the same code; only what LLVM vectorizes on its own |
| `simd.wasm` | `+simd128`, `--features explicit-simd` | `core::arch::wasm32` versions, 16 bytes at a time: the next stop byte of a string (`"` `\` controls DEL C2 E2, then the exact check), the end of an identifier, the UTF-16 count, the ASCII check |
| `simd-digits.wasm` | the same plus `--features simd-digits` | also the digit runs of numbers |

rust/haus is untouched. SIMD exists only in the experiment's copy of the
scanners, so `explicit-simd` changes the tape parser and nothing else. The
rust/haus paths (`parse_one`, canonical, hash, JSON) differ only between
`scalar` and `autovec`, and are measured with those two. Each module is about
205 KB, or 84 KB gzipped (rust/haus, sha2 and the writers included).

## How to run it

From the repository root (Node 26, pnpm, Rust 1.99 with `wasm32-unknown-unknown`):

```sh
pnpm --dir typescript install
pnpm --dir typescript --filter haus-bench run prepare-haus       # builds @haus-fmt/haus's dist/, which the scripts import
pnpm --dir typescript --filter haus-bench run fetch              # or HAUS_BENCH_DATA=<existing .data> for convert
pnpm --dir typescript --filter haus-bench run convert --sources github-rest,kubernetes,geojson

cd experiments/wasm-simd
pnpm install                       # tinybench, and @haus-fmt/haus linked from typescript/packages/haus
sh build.sh                        # dist/*.wasm
cargo test --release               # the tape parser against rust/haus on test-suite/, the scanners
node js/correctness.ts             # every result against the TypeScript parser's: "no differences"
node --expose-gc js/speed.ts       # about 5 minutes; HAUS_BENCH_QUICK=1 for a 30-second harness check
node js/report.ts                  # the tables below
```

`HAUS_BENCH_SOURCES=geojson` limits the sources. `HAUS_BENCH_TAG=round2`
writes a second round beside the first.

## Method

- **Harness.** tinybench 6.2.3, as in bench/speed/ts. Garbage is collected before each task, warm-up is on, and every task runs on every document of the source, one call per document. The time is for all of them, reported per document.
- **Settings.** 1 s per task after 0.25 s of warm-up: shorter than bench/'s 2 s, to stay within the time budget.
- **Inputs.** The same files as bench/: bench convert's export (minimised haus, minified JSON). All outputs are consumed into a checksum.
- **Machine and rounds.** Apple M1 Max, macOS, Node 26.13.1, two rounds. This laptop is **not the AMD EPYC server** of docs/benchmarks.md. Compare ratios within the same run, not times across machines.
- **Cost of copying in.** Every WASM task includes copying its input in. A JS string goes through `encodeInto`; the "from bytes" tasks copy bytes and validate UTF-8 inside. Every WASM task that gives a result in JS includes reading it out.
- **JS counterparts:**
  - (a) `JSON.parse` and the TS `parse`.
  - (b) TypeScript checks by parsing, so the TS side of `check` is `parse` itself. For the canonical form, `canonical(parse(t))`. For the hash, the TS `hash` (Web Crypto, async) and `canonical` plus node:crypto's sha256 (sync). For JSON, `toHausJson(parse(t))`.
  - (c) `JSON.parse` or `parse`, then the same number of fields read.
  - (d) `JSON.parse`, `parse` or the typed `h.parse` with the document's schema, then a walk into a `Float64Array`.
- **(c), the fields read.** Four scalar values per document, at 10%, 40%, 70% and 95% of its leaves in document order. The haus and JSON sides pick their own, the same way: their paths differ, since an enum is a tag in haus and a string in JSON. The WASM side parses to the tape, then one call looks up all four paths. Records are searched by key and arrays skipped by `next`. JS then gets four scalar `Value`s.
- **(d), the columns.** Every number inside the field `geometry` of each GeoJSON feature, in document order, into one `Float64Array`. Floats are parsed by Rust's `str::parse::<f64>`, which agrees with JS `Number` on every value (the correctness check compares them with `Object.is`). This extraction follows a path, not the schema. Syntax is fully checked, but a `geometry` holding a string where the schema says Float64 would not be rejected. A real schema-directed decoder would come from haus-build's Rust code compiled to WASM with a column sink. That was out of scope for the day. The "stream" variant reads bench's `all.haus`, all 177 features as one haus stream in one call, against `JSON.parse(all.json)`.

## Results

Times are µs per document from round 1 (`results/<source>.json`).

- "best WASM" is the fastest of the modules measured for that task.
- In the last column, italics mark tasks without a JSON counterpart. There, the number is only a yardstick against `JSON.parse` of the same documents.
- Round 2 (`results/<source>.round2.json`) gives the same picture. Its ratios are in [the table after these](#both-rounds).

### github-rest (532 documents, API responses)

| Task (µs per document) | JSON | TS | scalar | autovec | simd | simd-digits | best WASM vs TS | best WASM vs JSON.parse |
|---|---:|---:|---:|---:|---:|---:|---|---|
| (a) parse → TS Values | 2.97 | 8.99 | 7.54 | 7.76 | 7.52 | 7.52 | 1.20× faster | 2.53× slower |
| (a) the same, from bytes |  | 9.71 | 8.25 | 8.01 | 7.76 | 7.79 | 1.25× faster | _2.61× slower_ |
| (a) of which: tape only, no JS values |  |  | 2.33 | 2.41 | 2.28 | 2.24 |  | _1.33× faster_ |
| (a) rust/haus parse_one, no JS values |  |  | 5.42 | 5.54 |  |  |  | _1.83× slower_ |
| (a) floor: plain JS objects from the tape |  |  | 5.85 |  |  |  |  | _1.97× slower_ |
| (b) check (valid? which error) | 2.97 | 8.99 | 2.47 | 2.35 | 2.23 | 2.27 | 4.03× faster | 1.33× faster |
| (b) check, from bytes | 2.97 | 9.71 | 2.58 | 2.42 | 2.28 | 2.34 | 4.27× faster | 1.31× faster |
| (b) canonical form, text out |  | 19.46 | 9.21 | 8.88 |  |  | 2.19× faster | _2.99× slower_ |
| (b) canonical form, left in memory |  | 19.46 | 8.69 | 8.89 |  |  | 2.24× faster | _2.93× slower_ |
| (b) hash (sync node:crypto in TS) |  | 22.33 | 15.57 | 15.18 |  |  | 1.47× faster | _5.11× slower_ |
| (b) hash (TS's own `hash`, Web Crypto) |  | 38.98 | 15.57 | 15.18 |  |  | 2.57× faster | _5.11× slower_ |
| (b) haus → self-describing JSON |  | 35.27 | 16.96 | 16.49 |  |  | 2.14× faster | _5.55× slower_ |
| (c) 4 fields of a document | 3.10 | 9.00 | 3.06 | 3.22 | 2.89 | 3.11 | 3.12× faster | 1.07× faster |

Boundary (µs per document): a call 0.01, copying the text in (encodeInto) 0.15, copying bytes in 0.07; TS parse 8.99, JSON.parse 2.97.

### kubernetes (239 documents, configuration)

| Task (µs per document) | JSON | TS | scalar | autovec | simd | simd-digits | best WASM vs TS | best WASM vs JSON.parse |
|---|---:|---:|---:|---:|---:|---:|---|---|
| (a) parse → TS Values | 1.94 | 4.52 | 3.95 | 3.88 | 3.81 | 3.83 | 1.19× faster | 1.96× slower |
| (a) the same, from bytes |  | 4.72 | 4.25 | 4.01 | 3.94 | 4.09 | 1.20× faster | _2.03× slower_ |
| (a) of which: tape only, no JS values |  |  | 1.19 | 1.18 | 1.08 | 1.10 |  | _1.80× faster_ |
| (a) rust/haus parse_one, no JS values |  |  | 2.98 | 2.95 |  |  |  | _1.52× slower_ |
| (a) floor: plain JS objects from the tape |  |  | 4.37 |  |  |  |  | _2.25× slower_ |
| (b) check (valid? which error) | 1.94 | 4.52 | 1.16 | 1.17 | 1.14 | 1.08 | 4.17× faster | 1.79× faster |
| (b) check, from bytes | 1.94 | 4.72 | 1.11 | 1.12 | 1.03 | 1.04 | 4.57× faster | 1.89× faster |
| (b) canonical form, text out |  | 9.17 | 4.61 | 4.57 |  |  | 2.01× faster | _2.35× slower_ |
| (b) canonical form, left in memory |  | 9.17 | 4.72 | 4.40 |  |  | 2.08× faster | _2.27× slower_ |
| (b) hash (sync node:crypto in TS) |  | 10.39 | 6.99 | 6.61 |  |  | 1.57× faster | _3.40× slower_ |
| (b) hash (TS's own `hash`, Web Crypto) |  | 25.88 | 6.99 | 6.61 |  |  | 3.92× faster | _3.40× slower_ |
| (b) haus → self-describing JSON |  | 21.01 | 7.94 | 8.11 |  |  | 2.65× faster | _4.08× slower_ |
| (c) 4 fields of a document | 2.16 | 4.67 | 1.73 | 1.74 | 1.64 | 1.64 | 2.85× faster | 1.32× faster |

Boundary (µs per document): a call 0.03, copying the text in (encodeInto) 0.13, copying bytes in 0.06; TS parse 4.52, JSON.parse 1.94.

(The floor's 4.37 here is an outlier of round 1. Round 2 measured 2.83.)

### geojson (177 documents, number-heavy; every one has non-ASCII text)

| Task (µs per document) | JSON | TS | scalar | autovec | simd | simd-digits | best WASM vs TS | best WASM vs JSON.parse |
|---|---:|---:|---:|---:|---:|---:|---|---|
| (a) parse → TS Values | 25.98 | 56.57 | 49.08 | 51.41 | 54.48 | 56.94 | 1.15× faster | 1.89× slower |
| (a) the same, from bytes |  | 62.13 | 52.65 | 54.12 | 58.16 | 57.90 | 1.18× faster | _2.03× slower_ |
| (a) of which: tape only, no JS values |  |  | 18.44 | 17.99 | 18.76 | 28.88 |  | _1.44× faster_ |
| (a) rust/haus parse_one, no JS values |  |  | 31.06 | 30.61 |  |  |  | _1.18× slower_ |
| (a) floor: plain JS objects from the tape |  |  | 43.07 |  |  |  |  | _1.66× slower_ |
| (b) check (valid? which error) | 25.98 | 56.57 | 15.28 | 14.61 | 15.44 | 17.33 | 3.87× faster | 1.78× faster |
| (b) check, from bytes | 25.98 | 62.13 | 13.91 | 14.12 | 14.57 | 16.11 | 4.47× faster | 1.87× faster |
| (b) canonical form, text out |  | 162.77 | 48.05 | 48.05 |  |  | 3.39× faster | _1.85× slower_ |
| (b) canonical form, left in memory |  | 162.77 | 45.57 | 45.13 |  |  | 3.61× faster | _1.74× slower_ |
| (b) hash (sync node:crypto in TS) |  | 162.96 | 63.60 | 62.66 |  |  | 2.60× faster | _2.41× slower_ |
| (b) hash (TS's own `hash`, Web Crypto) |  | 180.18 | 63.60 | 62.66 |  |  | 2.88× faster | _2.41× slower_ |
| (b) haus → self-describing JSON |  | 241.97 | 86.65 | 87.59 |  |  | 2.79× faster | _3.34× slower_ |
| (c) 4 fields of a document | 25.09 | 55.46 | 15.87 | 16.28 | 19.90 | 20.24 | 3.49× faster | 1.58× faster |
| (d) geometry → Float64Array | 28.90 | 63.11 | 16.94 | 17.62 | 17.96 | 19.46 | 3.72× faster | 1.71× faster |
| (d) the same, TS typed (h.parse) | 28.90 | 47.39 | 16.94 | 17.62 | 17.96 | 19.46 | 2.80× faster | 1.71× faster |
| (d) the corpus as one stream → one Float64Array | 28.11 | 62.75 | 16.17 | 15.99 | 19.26 | 18.01 | 3.92× faster | 1.76× faster |
| (d) the same, TS typed (parseAll + h.decode) | 28.11 | 83.57 | 16.17 | 15.99 | 19.26 | 18.01 | 5.23× faster | 1.76× faster |

Boundary (µs per document): a call 0.03, copying the text in (encodeInto) 1.35, copying bytes in 0.18; TS parse 56.57, JSON.parse 25.98.

(The simd-digits tape-only 28.88 is a spike of round 1. Round 2 measured 20.24.)

### Both rounds

Best WASM module against TypeScript and against `JSON.parse`, as round 1 / round 2:

| Task | github-rest | kubernetes | geojson |
|---|---|---|---|
| (a) parse → TS Values, vs TS | 1.20× / 1.22× faster | 1.19× / 1.11× faster | 1.15× / 1.10× faster |
| (a) parse → TS Values, vs JSON.parse | 2.53× / 2.50× slower | 1.96× / 1.87× slower | 1.89× / 1.98× slower |
| (b) check, vs TS parse | 4.03× / 4.05× faster | 4.17× / 3.95× faster | 3.87× / 3.92× faster |
| (b) check, vs JSON.parse | 1.33× / 1.33× faster | 1.79× / 1.90× faster | 1.78× / 1.80× faster |
| (b) canonical, text out, vs TS | 2.19× / 2.14× faster | 2.01× / 1.89× faster | 3.39× / 3.30× faster |
| (b) hash, vs TS sync (node:crypto) | 1.47× / 1.42× faster | 1.57× / 1.51× faster | 2.60× / 2.60× faster |
| (b) haus → JSON, vs TS | 2.14× / 2.17× faster | 2.65× / 2.57× faster | 2.79× / 2.80× faster |
| (c) 4 fields, vs TS parse + read | 3.12× / 3.12× faster | 2.85× / 2.72× faster | 3.49× / 3.55× faster |
| (c) 4 fields, vs JSON.parse + read | 1.07× / 1.08× faster | 1.32× / 1.31× faster | 1.58× / 1.71× faster |
| (d) per document, vs JSON.parse + walk | | | 1.71× / 1.76× faster |
| (d) stream, vs JSON.parse + walk | | | 1.76× / 1.84× faster |

## What dominates the time

- **(a): building the JS objects, not parsing.** On github-rest the tape parser takes 2.3 µs per document and parse → TS Values takes 7.5 µs. The rest, about 70%, is JS creating `Map`s, `Value` instances and sliced strings from the tape.
  - That is the same work the TS parser does, which is why WASM wins only 1.1 to 1.25× over it.
  - Even the cheapest JS tree, plain objects with JS numbers (the "floor" row, which is not a haus mapping), is 1.4 to 2× slower than `JSON.parse`. V8 builds its objects natively, without crossing a boundary or walking a tape in JS.
  - So no WASM design can make a haus parse into JS values beat `JSON.parse` here.
- **The boundary itself is cheap.**
  - A call costs about 0.01 to 0.03 µs.
  - Copying a JS string in with `encodeInto` costs 0.1 to 0.15 µs for API and config documents (about 1 to 1.5 KB). For GeoJSON (4.7 KB, non-ASCII) it costs 1.35 µs, about 7% of the tape parse; copying bytes is 8× cheaper there.
  - Copying a result text out with `TextDecoder` is the gap between "canonical, text out" and "left in memory": 0.3 to 3 µs.
  - The cost is the objects, not the crossing.
- **Allocation, inside WASM too.**
  - rust/haus's own `parse_one` builds its `Value` tree in WASM and is 1.7 to 2.5× slower than the tape parser on the same input. The canonical form, hash and JSON are built on that tree, so they would get faster again if computed from the tape.
  - The tape parser alone, with no JS values, is 1.3 to 1.9× faster than `JSON.parse`, which also builds its objects. That is the speed available for anything that does not need a JS tree.
- **SIMD: nothing measurable.**
  - `autovec` ≈ `scalar`: within about ±5% both ways, run to run.
  - Explicit simd128 helps kubernetes' tape parse a little (1.08 against 1.16 to 1.19 µs in both rounds), is neutral on github-rest, and is slightly slower on geojson (18.5 to 19.7 against 18.1 to 18.4 µs). Doing digits 16 at a time (`simd-digits`) is slower on geojson in both rounds.
  - The reason is the documents. They are minimised: keys are short identifiers, strings are short (tens of bytes), numbers are 2 to 10 characters, and there is almost no whitespace. A 16-byte load per token costs about what it saves, and rust/haus's 8-byte SWAR scanners already handle the longer runs.
  - The time goes to per-token control flow, writing the tape and the duplicate-key check, which SIMD does not touch. SIMD would matter for long strings (block text, base64-like data) or pretty-printed input; none of the corpora has much of either.

## Correctness

`node js/correctness.ts` reported **no differences** for all four modules. It covers:

- **Every corpus document** (532 github-rest, 239 kubernetes, 177 geojson), from a JS string and from bytes. These match the TypeScript results exactly:
  - the Value tree (same canonical form and same minimised text, which keeps key order);
  - the plain-object floor;
  - `check` from the tape and rust/haus paths;
  - the canonical form, hash and `toHausJson`, each byte for byte;
  - the four fields read through the tape;
  - the geometry floats, per document and for the whole corpus as one stream. These were also checked against `JSON.parse` and against `h.parse` / `h.decode`, compared with `Object.is`.
- **4,740 broken copies of the corpus documents** (cut short, or with a `}` `,` `"` or line break inserted). The error code, line and column are the same as the TypeScript parser's. 1,198 copies were still valid; the rest cover 15 different codes. rust/haus gives the same codes.
- **test-suite/.**
  - The 34 valid files give the same values as `parseAll`, and the same canonical form, hash and JSON where a file has one value.
  - The 130 invalid files each give the expected code, from the tape parser, from rust/haus and from TypeScript, with the tape parser's line and column equal to TypeScript's.
- **The non-ASCII path.** All 177 geojson documents (country names) and 3 github-rest documents are non-ASCII, so the UTF-16 offset path is exercised on every geojson document.

`cargo test --release` also checks the tape parser against rust/haus on
test-suite/ (code and position) and the scanners natively. The simd128
scanners are checked only end to end, through the JS correctness run: there
is no WASM test runner here.

## Recommendation

**Build `@haus-fmt/wasm`, as an optional package, but only for work that
stays in WebAssembly. Do not pitch or ship it as a faster `parse`.**

| Use | Build it? | Why (numbers above) |
|---|---|---|
| `parse` into haus Values, replacing the TS parser | **No** | 1.1 to 1.25× faster than TS, at the cost of a 200 KB binary, async instantiation and a second implementation to keep in step. Still about 2× slower than `JSON.parse`. JS object creation is the limit. |
| `check` / validation (is it haus, which error, where) | **Yes** | 4× TS, 1.3 to 1.9× faster than `JSON.parse`. Useful for gateways, linters, upload validation and CI. |
| canonical form, `hash`, haus → JSON | **Yes** | 2 to 3.6× TS today, built on rust/haus's `Value` tree. Computing them from the tape would add more. The hash is synchronous, which the TS `hash` (Web Crypto) is not. |
| a lazy / indexed document (parse once, read a few paths) | **Yes, the strongest case** | 2.7 to 3.6× TS, and equal to or faster than `JSON.parse` + reads (1.07×, 1.3×, 1.6 to 1.7×). The bigger the document and the fewer the fields, the better. |
| numbers into typed arrays (columns) | **Yes, with a real schema-directed decoder** | 3.7 to 5.2× TS (typed or untyped), about 1.75× faster than `JSON.parse` + a walk, per document or as a stream. Worth doing with haus-build's generated Rust decoders compiled to WASM with a column sink, not with the path extraction used here. |
| SIMD (simd128) | **Not needed** | No measurable gain on these corpora. Build without it, or leave it on (Node, browsers and Deno all support it). It is not a selling point. |

Pitch: *"haus in WebAssembly: validate, hash and canonicalize without
building objects; read a few fields of a large document without parsing it
into JS; decode numeric data straight into typed arrays."* That is what the
numbers support. "Faster than JSON.parse" is true only for the tasks that
never build a JS tree, and it should be worded that way.

If it is built, two cheap wins from this experiment:

- compute canonical, hash and JSON from the tape, without rust/haus's `Value` tree;
- take `Uint8Array` input where the caller has bytes, since copying bytes in is 8× cheaper than `encodeInto` for non-ASCII text.

## What this did not do

- **Machine.** It ran on a laptop (M1 Max), not the benchmark server, for two rounds of 1 s per task. The ratios agree between rounds within the noise noted above, but single rows can spike: see the two outliers noted under the tables.
- **(d) is path-directed, not schema-directed.** The numbers under `geometry`, with full syntax checks but no type checks.
- **The other four sources** of bench/ (stripe, vega-lite, bfcl, gh-archive) were not measured.
- **Browsers** were not measured; only Node 26.
