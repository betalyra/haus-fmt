---
title: Speed against JSON
description: How fast each haus binding parses and writes, measured against the JSON libraries of its language on the same real documents.
---

haus aims to be about as fast as JSON in each language. This page shows where each binding stands: TypeScript, Rust, Go, Python, Java / Kotlin and Zig, each against the JSON libraries people use in that language, on the same documents, on the same machine.

## What is measured

Each number is **haus's time divided by JSON's**, per document. Below 1, haus is faster; above 1, it is slower. A ratio is the median over the run's rounds.

- **parse**: text to the language's generic values (`JSON.parse` against haus's parser, `serde_json::Value` against `haus::Value`, and so on).
- **parse with the schema**: text to checked, typed values. The JSON side parses and then validates against a JSON Schema of the same data (Zod, Ajv, TypeBox), or decodes into types generated from it (Go structs, pydantic, msgspec).
- **write**: generic values to compact text.
- **write with the schema**: typed values to text, against JSON writers compiled from the schema (fast-json-stringify, Go structs, pydantic, msgspec).

haus does more than a JSON parser on every value: it rejects duplicate keys and invalid Unicode, keeps numbers exact, and checks its limits. The JSON libraries here skip most of that, so parity is the goal, not a win.

The documents are real and openly licensed:

| Dataset | What it is | Documents |
|---|---|---:|
| `github-rest` | example responses of GitHub's REST API: many small nested records | 619 |
| `kubernetes` | the manifests of kubernetes/examples: configuration, deep nesting | 240 |
| `geojson` | Natural Earth's country outlines: long arrays of numbers | 177 |

They run on a Hetzner Cloud server with dedicated vCPUs that exists only for the run, with every toolchain pinned. The [benchmark README](https://github.com/betalyra/haus-fmt/tree/main/bench) has the details of each dataset and each task.

## What the numbers say

- **Rust** is close to serde_json: 1.2–1.3× to parse, at parity or faster to write.
- **Go** is faster than `encoding/json` at every task, and close to goccy/go-json. Parsing with the schema is its slowest task against goccy: 1.0–1.8×, most on number-heavy data.
- **Java / Kotlin** is at parity with Jackson: 0.83–1.03× to parse, 0.83–1.02× to write. The canonical form (members sorted) is about as fast as Jackson writing with sorted members.
- **Zig** parses faster than `std.json` (0.35–0.67×). It writes at 0.91–1.19×, and 1.77× on number-heavy data, where haus writes every number exactly.
- **TypeScript** is 2.4–3.6× slower to parse than `JSON.parse` and 1.3–3.2× slower to write than `JSON.stringify`; both are built into the JavaScript engine in C++. With a schema, it is about as fast as Zod and 1.5–2.5× slower than Ajv to read, and from 2.4× faster to 1.5× slower than fast-json-stringify to write. Its ratios move between runs more than the other bindings' do.
- **Python** uses its native core, written in Rust. It parses in 1.4–1.8× the time of the standard `json` module (orjson is 2.7–4.0× faster) and writes faster than it (0.40–0.65×). Parsing with the schema runs in the native core too: from 1.8× faster than pydantic to 1.9× slower, 2.8–4.5× slower than msgspec. Writing with the schema still checks the types in Python, so msgspec and pydantic are well ahead there; moving that into the native core is next.

## Results

<!-- results -->

**Rust, Go, Java / Kotlin, Zig:** run `2026-12-15 17:39 UTC`, commit [`b938a12974c2`](https://github.com/betalyra/haus-fmt/commit/b938a12974c2e75367008bede1973359b2d4c3d0), on a hetzner ccx23 fsn1 (AMD EPYC-Milan Processor, 4 dedicated vCPUs, 16 GB), 2 rounds. Raw results: [`bench/results/2026-12-15T1739Z-b938a12974c2`](https://github.com/betalyra/haus-fmt/tree/main/bench/results/2026-12-15T1739Z-b938a12974c2).

Toolchains: node v26.13.1, pnpm 12.4.1, java 25.0.5.1, zig 0.17.1, rustc 1.99.0, go 1.27.4, uv 0.13.8, python 3.14.10, python_core native.

**TypeScript, Python:** run `2026-12-15 20:52 UTC`, commit [`a27b8f620bd1`](https://github.com/betalyra/haus-fmt/commit/a27b8f620bd1fff568729e2c6b105281d7c784da), on a hetzner ccx23 fsn1 (AMD EPYC-Milan Processor, 4 dedicated vCPUs, 16 GB), 2 rounds. Raw results: [`bench/results/2026-12-15T2052Z-a27b8f620bd1`](https://github.com/betalyra/haus-fmt/tree/main/bench/results/2026-12-15T2052Z-a27b8f620bd1).

Toolchains: node v26.13.1, pnpm 12.4.1, java 25.0.5.1, zig 0.17.1, rustc 1.99.0, go 1.27.4, uv 0.13.8, python 3.14.10, python_core native.

### TypeScript

Rounds differ by 0.7% for the median task, 11.0% at the 90th percentile.

| Task | haus | against | github-rest | kubernetes | geojson |
|---|---|---|---:|---:|---:|
| parse | haus parse | JSON.parse | 3.61× | 2.36× | 2.48× |
| parse with the schema | haus parse + decode (h.parse) | JSON.parse + Zod | 1.13× | 0.67× | 1.03× |
| parse with the schema | haus parse + decode (h.parse) | JSON.parse + Ajv | 2.46× | 1.52× | 1.99× |
| parse with the schema | haus parse + decode (h.parse) | JSON.parse + TypeBox | 2.08× | 1.30× | 2.14× |
| write | haus stringify minimised | JSON.stringify | 3.03× | 3.19× | 1.27× |
| write with the schema | haus h.stringify minimised (typed) | fast-json-stringify | 1.25× | 0.42× | 1.50× |

### Rust

Rounds differ by 1.8% for the median task, 7.1% at the 90th percentile.

| Task | haus | against | github-rest | kubernetes | geojson |
|---|---|---|---:|---:|---:|
| parse | haus::parse | serde_json::from_str (Value) | 1.24× | 1.30× | 1.29× |
| write | haus::to_string_minimised | serde_json::to_string | 1.02× | 1.08× | 0.66× |

### Go

Rounds differ by 1.3% for the median task, 3.4% at the 90th percentile.

| Task | haus | against | github-rest | kubernetes | geojson |
|---|---|---|---:|---:|---:|
| parse | haus.Parse | encoding/json Unmarshal into any | 0.38× | 0.28× | 0.40× |
| parse | haus.Parse | goccy/go-json Unmarshal into any | 1.26× | 0.79× | 1.65× |
| parse with the schema | haus Type.Parse (haus.Parse + Type.Decode) | encoding/json Unmarshal into the Go types | 0.85× | 0.48× | 0.55× |
| parse with the schema | haus Type.Parse (haus.Parse + Type.Decode) | goccy/go-json Unmarshal into the Go types | 1.62× | 1.00× | 1.83× |
| write | haus.FormatValue (minimised) | encoding/json Marshal of any | 0.21× | 0.22× | 0.16× |
| write | haus.FormatValue (minimised) | goccy/go-json Marshal of any | 0.52× | 0.37× | 0.25× |
| write with the schema | haus Type.Format minimised (typed: Type.Encode + FormatValue in one pass) | encoding/json Marshal of the Go types | 0.55× | 0.43× | 0.36× |
| write with the schema | haus Type.Format minimised (typed: Type.Encode + FormatValue in one pass) | goccy/go-json Marshal of the Go types | 1.27× | 0.56× | 0.80× |

### Python

Rounds differ by 0.6% for the median task, 2.2% at the 90th percentile.

| Task | haus | against | github-rest | kubernetes | geojson |
|---|---|---|---:|---:|---:|
| parse | haus.parse | json.loads | 1.84× | 1.83× | 1.41× |
| parse | haus.parse | orjson.loads | 3.19× | 4.01× | 2.74× |
| parse with the schema | SchemaType.parse | pydantic TypeAdapter.validate_json (strict) | 1.56× | 0.55× | 1.85× |
| parse with the schema | SchemaType.parse | msgspec.json.Decoder(type).decode | 4.51× | 2.82× | 2.77× |
| write | haus.canonical | json.dumps | 0.65× | 0.41× | 0.40× |
| write | haus.canonical | orjson.dumps | 6.22× | 4.16× | 3.52× |
| write with the schema | SchemaType.canonical (typed) | pydantic TypeAdapter.dump_json (typed) | 8.78× | 3.95× | 18.8× |
| write with the schema | SchemaType.canonical (typed) | msgspec.json.Encoder.encode (typed) | 28.8× | 52.3× | 42.8× |

### Java / Kotlin

Rounds differ by 3.9% for the median task, 7.9% at the 90th percentile.

| Task | haus | against | github-rest | kubernetes | geojson |
|---|---|---|---:|---:|---:|
| parse | Haus.parse | ObjectMapper.readTree (JsonNode) | 1.03× | 0.83× | 0.91× |
| write | Haus.write (minimised) | ObjectMapper.writeValueAsString | 0.98× | 1.02× | 0.83× |
| write | Haus.write (minimised) | ObjectMapper.writeValueAsString (members sorted) | 0.58× | 0.72× | 0.60× |
| write | Haus.canonical | ObjectMapper.writeValueAsString | 1.41× | 1.17× | 1.84× |
| write | Haus.canonical | ObjectMapper.writeValueAsString (members sorted) | 0.84× | 0.83× | 1.32× |

### Zig

Rounds differ by 0.9% for the median task, 6.6% at the 90th percentile.

| Task | haus | against | github-rest | kubernetes | geojson |
|---|---|---|---:|---:|---:|
| parse | haus.parse | std.json.parseFromSlice (Value) | 0.61× | 0.67× | 0.35× |
| write | haus.stringify minimised | std.json.Stringify.valueAlloc | 1.19× | 0.91× | 1.77× |

<!-- /results -->

## Run it yourself

```sh
bench/run.sh                    # on your machine, with the toolchains of bench/Dockerfile
bench/remote.sh --rounds 2      # on a fresh Hetzner server (needs a Hetzner Cloud API token)
node bench/summary.ts bench/results/<run>   # this page's tables from a run
```

Numbers from a laptop vary with what else runs on it; the ones on this page come from `bench/remote.sh`.
