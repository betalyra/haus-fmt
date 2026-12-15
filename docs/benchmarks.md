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
- **Go** is faster than `encoding/json` at every task, and close to goccy/go-json. Parsing with the schema is its slowest task against goccy, on number-heavy data most of all.
- **Java / Kotlin** is at parity with Jackson: 0.84–1.04× to parse, 0.78–1.01× to write. The canonical form (members sorted) is about as fast as Jackson writing with sorted members.
- **Zig** parses faster than `std.json` (0.35–0.67×). It writes at 0.92–1.24×, and 1.84× on number-heavy data, where haus writes every number exactly.
- **TypeScript** is 2.3–3.5× slower to parse than `JSON.parse` and 1.7–4.5× slower to write than `JSON.stringify`; both are built into the JavaScript engine in C++. With a schema, it is about as fast as Zod and 1.5–2.5× slower than Ajv. Its ratios move between runs more than the other bindings' do: the previous run measured 2.7–3.8× to parse.
- **Python** uses its native core, written in Rust: 1.5–1.9× slower to parse than the standard `json` module and 2.6–3.7× slower than orjson; it writes faster than `json` (0.40–0.66×). Parsing and writing with the schema still check the types in Python, so msgspec and pydantic are well ahead there; moving that into the native core is next.

## Results

<!-- results -->

Run `2026-12-15 14:37 UTC`, commit [`530f1aac2137`](https://github.com/betalyra/haus-fmt/commit/530f1aac2137ea1d0de7eb3050c33a91132ec83e), on a hetzner ccx23 fsn1 (AMD EPYC-Milan Processor, 4 dedicated vCPUs, 16 GB), 2 rounds. Raw results: [`bench/results/2026-12-15T1437Z-530f1aac2137`](https://github.com/betalyra/haus-fmt/tree/main/bench/results/2026-12-15T1437Z-530f1aac2137).

Toolchains: node v26.13.1, pnpm 12.4.1, java 25.0.5.1, zig 0.17.1, rustc 1.99.0, go 1.27.4, uv 0.13.8, python 3.14.10, python_core native.

### TypeScript

Rounds differ by 0.6% for the median task, 3.4% at the 90th percentile.

| Task | haus | against | github-rest | kubernetes | geojson |
|---|---|---|---:|---:|---:|
| parse | haus parse | JSON.parse | 3.50× | 2.36× | 2.60× |
| parse with the schema | haus parse + decode (h.parse) | JSON.parse + Zod | 1.26× | 0.66× | 1.11× |
| parse with the schema | haus parse + decode (h.parse) | JSON.parse + Ajv | 2.47× | 1.53× | 2.19× |
| parse with the schema | haus parse + decode (h.parse) | JSON.parse + TypeBox | 2.05× | 1.29× | 2.34× |
| write | haus stringify minimised | JSON.stringify | 3.89× | 4.45× | 1.72× |
| write with the schema | haus h.stringify minimised (typed) | fast-json-stringify | 1.36× | 0.54× | 1.84× |

### Rust

Rounds differ by 0.6% for the median task, 2.3% at the 90th percentile.

| Task | haus | against | github-rest | kubernetes | geojson |
|---|---|---|---:|---:|---:|
| parse | haus::parse | serde_json::from_str (Value) | 1.22× | 1.27× | 1.32× |
| write | haus::to_string_minimised | serde_json::to_string | 0.98× | 1.02× | 0.74× |

### Go

Rounds differ by 0.4% for the median task, 1.5% at the 90th percentile.

| Task | haus | against | github-rest | kubernetes | geojson |
|---|---|---|---:|---:|---:|
| parse | haus.Parse | encoding/json Unmarshal into any | 0.41× | 0.29× | 0.38× |
| parse | haus.Parse | goccy/go-json Unmarshal into any | 1.34× | 0.82× | 1.66× |
| parse with the schema | haus Type.Parse (haus.Parse + Type.Decode) | encoding/json Unmarshal into the Go types | 0.89× | 0.48× | 0.65× |
| parse with the schema | haus Type.Parse (haus.Parse + Type.Decode) | goccy/go-json Unmarshal into the Go types | 2.00× | 1.01× | 2.16× |
| write | haus.FormatValue (minimised) | encoding/json Marshal of any | 0.25× | 0.21× | 0.18× |
| write | haus.FormatValue (minimised) | goccy/go-json Marshal of any | 0.56× | 0.36× | 0.27× |
| write with the schema | haus Type.Format minimised (typed: Type.Encode + FormatValue in one pass) | encoding/json Marshal of the Go types | 0.59× | 0.44× | 0.59× |
| write with the schema | haus Type.Format minimised (typed: Type.Encode + FormatValue in one pass) | goccy/go-json Marshal of the Go types | 1.36× | 0.57× | 1.32× |

### Python

Rounds differ by 0.6% for the median task, 2.5% at the 90th percentile.

| Task | haus | against | github-rest | kubernetes | geojson |
|---|---|---|---:|---:|---:|
| parse | haus.parse | json.loads | 1.85× | 1.83× | 1.45× |
| parse | haus.parse | orjson.loads | 3.27× | 3.71× | 2.56× |
| parse with the schema | SchemaType.parse | pydantic TypeAdapter.validate_json (strict) | 3.40× | 1.73× | 4.85× |
| parse with the schema | SchemaType.parse | msgspec.json.Decoder(type).decode | 10.1× | 8.67× | 6.78× |
| write | haus.canonical | json.dumps | 0.66× | 0.42× | 0.40× |
| write | haus.canonical | orjson.dumps | 6.33× | 4.12× | 3.56× |
| write with the schema | SchemaType.canonical (typed) | pydantic TypeAdapter.dump_json (typed) | 8.75× | 4.03× | 18.9× |
| write with the schema | SchemaType.canonical (typed) | msgspec.json.Encoder.encode (typed) | 29.2× | 53.3× | 44.6× |

### Java / Kotlin

Rounds differ by 0.8% for the median task, 2.3% at the 90th percentile.

| Task | haus | against | github-rest | kubernetes | geojson |
|---|---|---|---:|---:|---:|
| parse | Haus.parse | ObjectMapper.readTree (JsonNode) | 1.04× | 0.84× | 0.90× |
| write | Haus.write (minimised) | ObjectMapper.writeValueAsString | 1.01× | 1.01× | 0.78× |
| write | Haus.write (minimised) | ObjectMapper.writeValueAsString (members sorted) | 0.65× | 0.71× | 0.55× |
| write | Haus.canonical | ObjectMapper.writeValueAsString | 1.36× | 1.19× | 1.55× |
| write | Haus.canonical | ObjectMapper.writeValueAsString (members sorted) | 0.88× | 0.84× | 1.10× |

### Zig

Rounds differ by 0.3% for the median task, 0.8% at the 90th percentile.

| Task | haus | against | github-rest | kubernetes | geojson |
|---|---|---|---:|---:|---:|
| parse | haus.parse | std.json.parseFromSlice (Value) | 0.61× | 0.67× | 0.35× |
| write | haus.stringify minimised | std.json.Stringify.valueAlloc | 1.24× | 0.92× | 1.84× |

<!-- /results -->

## Run it yourself

```sh
bench/run.sh                    # on your machine, with the toolchains of bench/Dockerfile
bench/remote.sh --rounds 2      # on a fresh Hetzner server (needs a Hetzner Cloud API token)
node bench/summary.ts bench/results/<run>   # this page's tables from a run
```

Numbers from a laptop vary with what else runs on it; the ones on this page come from `bench/remote.sh`.
