---
title: Speed against JSON
description: How fast each haus binding parses and writes, measured against the JSON libraries of its language on the same real documents.
---

haus aims to be about as fast as JSON in each language. This page shows where each binding stands, against the JSON libraries people use in that language, on the same documents, on the same machine.

## What is measured

Each number is **haus's time divided by JSON's**, per document. Below 1, haus is faster; above 1, it is slower. A ratio is the median over the run's rounds.

- **parse**: text to the language's generic values (`JSON.parse` against haus's parser, `serde_json::Value` against `haus::Value`, and so on).
- **parse with the schema**: text to checked, typed values. The JSON side parses and then validates against a JSON Schema of the same data (Zod, Ajv, TypeBox), or decodes into types generated from it (Go structs, Swift `Codable` types, pydantic, msgspec).
- **write**: generic values to minimised text (or canonical form for Python, which also sorts keys).
- **write with the schema**: typed values to text, against JSON writers compiled from the schema (fast-json-stringify, Go structs, Swift `Codable` types, pydantic, msgspec).

haus does more than a JSON parser on every value: it rejects duplicate keys and invalid Unicode, keeps numbers exact, and checks its limits. The JSON libraries here skip most of that, so parity is the goal, not a win.

The documents are real and openly licensed:

| Dataset | What it is | Documents |
|---|---|---:|
| `github-rest` | example responses of GitHub's REST API: many small nested records | 619 |
| `kubernetes` | the manifests of kubernetes/examples: configuration, deep nesting | 240 |
| `geojson` | Natural Earth's country outlines: long arrays of numbers | 177 |

They run on a Hetzner Cloud server with dedicated vCPUs that exists only for the run, with every toolchain pinned. The [benchmark README](https://github.com/betalyra/haus-fmt/tree/main/bench) has the details of each dataset and each task.

## What the numbers say

- **Rust** is close to serde_json: 1.13–1.19× to parse, 0.74–1.00× to write.
- **Go** is faster than `encoding/json` at every task (0.19–0.81×). goccy/go-json is faster at parsing two of the three datasets (0.76–1.47×) and at parsing with the schema (1.01–1.84×); haus writes faster than it (0.30–0.51×), except with the schema on `github-rest` (1.34×).
- **Java / Kotlin** is at parity with Jackson to parse (0.78–1.15×) and faster to write (0.68–0.81×). The canonical form (members sorted) is as fast as Jackson writing with sorted members, or faster.
- **Zig** is faster than `std.json` at both: 0.18–0.40× to parse, 0.60–0.73× to write.
- **Swift** with your own `Codable` types is close to Foundation's `JSONDecoder` (0.85–1.13×) and `JSONEncoder` (1.02–1.14×). Without types, it is far faster than `JSONSerialization`, which is slow on Linux, where this ran.
- **OCaml** is faster than Yojson: 0.39–0.74× to parse, 0.21–0.77× to write.
- **Blood** takes 2.1–2.4× as long as its `std.json` to parse and 1.3–1.7× to write. Both are fast: its haus parser is one of the fastest here.
- **TypeScript** takes 2.4–3.7× as long as `JSON.parse` and 1.5–2.9× as long as `JSON.stringify`; both are built into the JavaScript engine in C++. With a schema, it reads about as fast as Zod or faster (0.57–1.09×) and takes 1.3–2.5× as long as Ajv; it writes at 0.41–1.38× fast-json-stringify's time.
- **Python** uses its native core, written in Rust. It takes 1.6–2.0× as long as the standard `json` module to parse (orjson is 2.8–3.8× faster than haus) and writes faster than it (0.47–0.62×). Parsing with the schema runs in the native core too: 0.47–1.78× pydantic's time, 2.5–5.1× msgspec's. Writing with the schema still checks the types in Python, so pydantic (4–21× faster) and msgspec (38–54× faster) are well ahead there; moving that into the native core is next.
- **Roc** has no JSON library to compare with, so its table gives microseconds per document. It is the slowest binding.

## Results

<!-- results -->

Run `2026-12-27 10:59 UTC`, commit [`e13fefe47fa8`](https://github.com/betalyra/haus-fmt/commit/e13fefe47fa85dab7a50a0deeb0390d7d6d9db5c), on a hetzner ccx23 fsn1 (AMD EPYC-Milan Processor, 4 dedicated vCPUs, 16 GB), 2 rounds. Raw results: [`bench/results/2026-12-27T1059Z-e13fefe47fa8`](https://github.com/betalyra/haus-fmt/tree/main/bench/results/2026-12-27T1059Z-e13fefe47fa8).

Toolchains: node v26.13.1, pnpm 12.4.1, java 25.0.5.1, zig 0.17.1, swift 6.4.2, ocaml 5.4.0, yojson 3.0.0, roc 0.1.0, blood 0.0.23, rustc 1.99.0, go 1.27.4, uv 0.13.8, python 3.14.10, python_core native.

### TypeScript

Rounds differ by 0.9% for the median task, 2.3% at the 90th percentile.

| Task | haus | against | github-rest | kubernetes | geojson |
|---|---|---|---:|---:|---:|
| parse | haus parse | JSON.parse | 3.73× | 2.81× | 2.40× |
| parse with the schema | haus parse + decode (h.parse) | JSON.parse + Zod | 1.09× | 0.57× | 1.05× |
| parse with the schema | haus parse + decode (h.parse) | JSON.parse + Ajv | 2.52× | 1.30× | 2.06× |
| parse with the schema | haus parse + decode (h.parse) | JSON.parse + TypeBox | 2.05× | 1.10× | 2.20× |
| write | haus stringify minimised | JSON.stringify | 2.88× | 2.89× | 1.45× |
| write with the schema | haus h.stringify minimised (typed) | fast-json-stringify | 1.32× | 0.41× | 1.38× |

### Rust

Rounds differ by 0.5% for the median task, 1.4% at the 90th percentile.

| Task | haus | against | github-rest | kubernetes | geojson |
|---|---|---|---:|---:|---:|
| parse | haus::parse | serde_json::from_str (Value) | 1.13× | 1.19× | 1.19× |
| write | haus::to_string_minimised | serde_json::to_string | 1.00× | 0.94× | 0.74× |

### Go

Rounds differ by 0.4% for the median task, 1.2% at the 90th percentile.

| Task | haus | against | github-rest | kubernetes | geojson |
|---|---|---|---:|---:|---:|
| parse | haus.Parse | encoding/json Unmarshal into any | 0.35× | 0.27× | 0.33× |
| parse | haus.Parse | goccy/go-json Unmarshal into any | 1.15× | 0.76× | 1.47× |
| parse with the schema | haus Type.Parse (haus.Parse + Type.Decode) | encoding/json Unmarshal into the Go types | 0.81× | 0.47× | 0.43× |
| parse with the schema | haus Type.Parse (haus.Parse + Type.Decode) | goccy/go-json Unmarshal into the Go types | 1.84× | 1.01× | 1.57× |
| write | haus.FormatValue (minimised) | encoding/json Marshal of any | 0.23× | 0.22× | 0.19× |
| write | haus.FormatValue (minimised) | goccy/go-json Marshal of any | 0.51× | 0.38× | 0.30× |
| write with the schema | haus Type.Format minimised (typed: Type.Encode + FormatValue in one pass) | encoding/json Marshal of the Go types | 0.57× | 0.46× | 0.24× |
| write with the schema | haus Type.Format minimised (typed: Type.Encode + FormatValue in one pass) | goccy/go-json Marshal of the Go types | 1.34× | 0.59× | 0.56× |

### Python

Rounds differ by 0.8% for the median task, 3.2% at the 90th percentile.

| Task | haus | against | github-rest | kubernetes | geojson |
|---|---|---|---:|---:|---:|
| parse | haus.parse | json.loads | 1.93× | 2.02× | 1.59× |
| parse | haus.parse | orjson.loads | 3.41× | 3.80× | 2.76× |
| parse with the schema | SchemaType.parse | pydantic TypeAdapter.validate_json (strict) | 1.55× | 0.47× | 1.78× |
| parse with the schema | SchemaType.parse | msgspec.json.Decoder(type).decode | 5.09× | 2.52× | 2.48× |
| write | haus.canonical | json.dumps | 0.62× | 0.47× | 0.49× |
| write | haus.canonical | orjson.dumps | 6.03× | 4.50× | 4.53× |
| write with the schema | SchemaType.canonical (typed) | pydantic TypeAdapter.dump_json (typed) | 11.1× | 4.16× | 21.4× |
| write with the schema | SchemaType.canonical (typed) | msgspec.json.Encoder.encode (typed) | 38.0× | 54.2× | 48.4× |

### Java / Kotlin

Rounds differ by 0.7% for the median task, 3.5% at the 90th percentile.

| Task | haus | against | github-rest | kubernetes | geojson |
|---|---|---|---:|---:|---:|
| parse | Haus.parse | ObjectMapper.readTree (JsonNode) | 1.15× | 0.78× | 0.81× |
| write | Haus.write (minimised) | ObjectMapper.writeValueAsString | 0.68× | 0.81× | 0.69× |
| write | Haus.write (minimised) | ObjectMapper.writeValueAsString (members sorted) | 0.43× | 0.58× | 0.49× |
| write | Haus.canonical | ObjectMapper.writeValueAsString | 1.08× | 0.84× | 1.45× |
| write | Haus.canonical | ObjectMapper.writeValueAsString (members sorted) | 0.69× | 0.60× | 1.02× |

### Zig

Rounds differ by 0.3% for the median task, 0.7% at the 90th percentile.

| Task | haus | against | github-rest | kubernetes | geojson |
|---|---|---|---:|---:|---:|
| parse | haus.parse | std.json.parseFromSlice (Value) | 0.40× | 0.37× | 0.18× |
| write | haus.stringify minimised | std.json.Stringify.valueAlloc | 0.60× | 0.73× | 0.72× |

### Swift

Rounds differ by 0.7% for the median task, 1.4% at the 90th percentile.

| Task | haus | against | github-rest | kubernetes | geojson |
|---|---|---|---:|---:|---:|
| parse | parse | JSONSerialization.jsonObject | 0.26× | 0.16× | 0.18× |
| parse with the schema | parse + SchemaType.decode into the Swift types | JSONDecoder into the Swift types | 1.13× | 1.06× | 0.85× |
| write | stringify minimised | JSONSerialization.data | 0.03× | 0.03× | 0.03× |
| write with the schema | SchemaType.encode of the Swift types + stringify minimised (typed) | JSONEncoder of the Swift types (typed) | 1.02× | 1.14× | 1.06× |

### OCaml

Rounds differ by 0.4% for the median task, 1.3% at the 90th percentile.

| Task | haus | against | github-rest | kubernetes | geojson |
|---|---|---|---:|---:|---:|
| parse | Parser.parse | Yojson.Safe.from_string | 0.57× | 0.39× | 0.74× |
| write | Layout.write minimised | Yojson.Safe.to_string | 0.52× | 0.77× | 0.21× |

### Roc

Rounds differ by 0.4% for the median task, 0.9% at the 90th percentile.

There is no JSON library to compare with: µs per document.

| Task | haus | github-rest | kubernetes | geojson |
|---|---|---:|---:|---:|
| parse | Value.parse | 15.55 | 7.73 | 137.25 |
| parse with the schema | Decode.one + generated decoder |  | 18.62 | 205.13 |
| write | Encode.minimised | 21.64 | 8.01 | 123.97 |
| write with the schema | generated encoder + Encode.minimised (typed) |  | 32.33 | 377.32 |

### Blood

Rounds differ by 0.4% for the median task, 2.3% at the 90th percentile.

| Task | haus | against | github-rest | kubernetes | geojson |
|---|---|---|---:|---:|---:|
| parse | haus.parse | std.json.decode (Value) | 2.21× | 2.09× | 2.36× |
| write | haus.stringify minimised | std.json.encode | 1.74× | 1.58× | 1.31× |

<!-- /results -->

## Run it yourself

```sh
bench/run.sh                    # on your machine, with the toolchains of bench/Dockerfile
bench/remote.sh --rounds 2      # on a fresh Hetzner server (needs a Hetzner Cloud API token)
node bench/summary.ts bench/results/<run>   # this page's tables from a run
```

Numbers from a laptop vary with what else runs on it; the ones on this page come from `bench/remote.sh`.
