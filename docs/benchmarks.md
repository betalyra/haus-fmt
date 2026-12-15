---
title: Speed against JSON
description: How fast each haus binding parses and writes, measured against the JSON libraries of its language on the same real documents.
---

haus aims to be about as fast as JSON in each language. This page shows where each binding stands: TypeScript, Rust, Go and Python, each against the JSON libraries people use in that language, on the same documents, on the same machine.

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

- **Rust** is close to serde_json: 1.2–1.3× to parse, at parity to write.
- **Go** is faster than `encoding/json` at every task, and close to goccy/go-json. Parsing with the schema is its slowest task against goccy, on number-heavy data most of all.
- **TypeScript** is 2.7–3.8× slower to parse than `JSON.parse`, which is built into the JavaScript engine in C++. With a schema, it is about as fast as Zod and 1.3–2.8× slower than Ajv. Its parse times vary between rounds more than the other bindings' do.
- **Python** is 8× slower to parse than the standard `json` module, and 15× slower than orjson. This binding is pure Python, measured as a reference; json, orjson, pydantic and msgspec are compiled code. A Python binding that wraps the Rust implementation is planned, and that is the one to compare with them.

## Results

<!-- results -->

Run `2026-12-15 10:23 UTC`, commit [`6836d40c1306`](https://github.com/betalyra/haus-fmt/commit/6836d40c13065e506c12914c576e4c76d1a55663), on a hetzner ccx23 fsn1 (AMD EPYC-Milan Processor, 4 dedicated vCPUs, 16 GB), 2 rounds. Raw results: [`bench/results/2026-12-15T1023Z-6836d40c1306`](https://github.com/betalyra/haus-fmt/tree/main/bench/results/2026-12-15T1023Z-6836d40c1306).

Toolchains: node v26.13.1, pnpm 12.4.1, rustc 1.99.0, go 1.27.4, uv 0.13.8, python 3.14.10.

### TypeScript

Rounds differ by 0.9% for the median task, 7.6% at the 90th percentile.

| Task | haus | against | github-rest | kubernetes | geojson |
|---|---|---|---:|---:|---:|
| parse | haus parse | JSON.parse | 3.83× | 2.66× | 2.71× |
| parse with the schema | haus parse + decode (h.parse) | JSON.parse + Zod | 1.38× | 0.68× | 1.14× |
| parse with the schema | haus parse + decode (h.parse) | JSON.parse + Ajv | 2.79× | 1.53× | 2.26× |
| parse with the schema | haus parse + decode (h.parse) | JSON.parse + TypeBox | 2.35× | 1.29× | 2.43× |
| write | haus stringify minimised | JSON.stringify | 3.53× | 4.70× | 2.07× |
| write with the schema | haus h.stringify minimised (typed) | fast-json-stringify | 1.59× | 0.51× | 2.10× |

### Rust

Rounds differ by 0.3% for the median task, 0.8% at the 90th percentile.

| Task | haus | against | github-rest | kubernetes | geojson |
|---|---|---|---:|---:|---:|
| parse | haus::parse | serde_json::from_str (Value) | 1.20× | 1.27× | 1.24× |
| write | haus::to_string_minimised | serde_json::to_string | 1.08× | 1.19× | 0.84× |

### Go

Rounds differ by 0.8% for the median task, 1.9% at the 90th percentile.

| Task | haus | against | github-rest | kubernetes | geojson |
|---|---|---|---:|---:|---:|
| parse | haus.Parse | encoding/json Unmarshal into any | 0.42× | 0.31× | 0.42× |
| parse | haus.Parse | goccy/go-json Unmarshal into any | 1.35× | 0.89× | 1.60× |
| parse with the schema | haus Type.Parse (haus.Parse + Type.Decode) | encoding/json Unmarshal into the Go types | 0.92× | 0.51× | 0.74× |
| parse with the schema | haus Type.Parse (haus.Parse + Type.Decode) | goccy/go-json Unmarshal into the Go types | 1.87× | 1.02× | 2.28× |
| write | haus.FormatValue (minimised) | encoding/json Marshal of any | 0.27× | 0.22× | 0.23× |
| write | haus.FormatValue (minimised) | goccy/go-json Marshal of any | 0.62× | 0.34× | 0.34× |
| write with the schema | haus Type.Format minimised (typed: Type.Encode + FormatValue in one pass) | encoding/json Marshal of the Go types | 0.59× | 0.41× | 0.61× |
| write with the schema | haus Type.Format minimised (typed: Type.Encode + FormatValue in one pass) | goccy/go-json Marshal of the Go types | 1.41× | 0.57× | 1.39× |

### Python

Rounds differ by 1.0% for the median task, 2.4% at the 90th percentile.

| Task | haus | against | github-rest | kubernetes | geojson |
|---|---|---|---:|---:|---:|
| parse | haus.parse | json.loads | 8.20× | 8.20× | 7.90× |
| parse | haus.parse | orjson.loads | 15.8× | 15.0× | 14.9× |
| parse with the schema | SchemaType.parse | pydantic TypeAdapter.validate_json (strict) | 7.40× | 3.61× | 10.9× |
| parse with the schema | SchemaType.parse | msgspec.json.Decoder(type).decode | 22.6× | 16.6× | 15.8× |
| write | haus.canonical | json.dumps | 2.76× | 3.37× | 1.87× |
| write | haus.canonical | orjson.dumps | 25.6× | 30.8× | 16.0× |
| write with the schema | SchemaType.canonical (typed) | pydantic TypeAdapter.dump_json (typed) | 11.8× | 5.20× | 21.1× |
| write with the schema | SchemaType.canonical (typed) | msgspec.json.Encoder.encode (typed) | 42.0× | 66.8× | 52.2× |

<!-- /results -->

## Run it yourself

```sh
bench/run.sh                    # on your machine, with the toolchains of bench/Dockerfile
bench/remote.sh --rounds 2      # on a fresh Hetzner server (needs a Hetzner Cloud API token)
node bench/summary.ts bench/results/<run>   # this page's tables from a run
```

Numbers from a laptop vary with what else runs on it; the ones on this page come from `bench/remote.sh`.
