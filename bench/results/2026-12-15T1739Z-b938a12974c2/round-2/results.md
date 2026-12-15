# haus vs JSON: github-rest

Source: https://github.com/github/rest-api-description @ `c9c95fe34ced`, `descriptions-next/api.github.com/api.github.com.2026-03-10.json` (MIT). Category: ApiResponses.
714 example responses; 619 documents (skipped: 50 same JSON as another example, 45 not an object or array).
Round trip: **532 documents measured**, 87 excluded (they don't match the source's own schema).

Most common reasons for exclusion:

| Reason | Documents |
|---|---:|
| required field `type` missing | 7 |
| required field `id` missing | 6 |
| expected a string | 6 |
| required field `exclude_metadata` missing | 6 |
| expected a number | 4 |
| expected an object | 4 |
| required field `prebuild_availability` missing | 4 |
| required field `checks` missing | 4 |
| required field `archived_by` missing | 4 |
| an integer with a fraction or exponent | 3 |

Schema (`github-rest.schema.haus`), types reachable from the documents:

| Type | Count |
|---|---:|
| string | 2933 |
| record | 1100 |
| maybe | 863 |
| int | 762 |
| array | 745 |
| bool | 729 |
| enum | 659 |
| Instant | 345 |
| float | 77 |
| any | 70 |
| map | 33 |
| Date | 12 |
| variant | 3 |

Unions reachable from the documents (oneOf/anyOf, each converted once): 3 closed variants (3 by an OpenAPI discriminator, 0 by a const property, 0 by required keys), 49 `Any` (no discriminator: 32 oneOf, 17 anyOf). In the whole schema (every named type converted): 1 closed variants (1 by an OpenAPI discriminator, 0 by a const property, 0 by required keys), 187 `Any` (no discriminator: 169 oneOf, 18 anyOf).

Converter decisions: record: 1112; Maybe: 868; enum: 660; Any: oneOf without a discriminator: 32; record (allOf): 5; Any: allOf of something other than records: 1; Map Any (free-form object): 16; Any: anyOf without a discriminator: 17; Map: 17; Any: no type: 3; spread: 4; variant (discriminated union): 3; Any: discriminated union with a case that isn't a record: 1. Members kept that the schema doesn't list: 388.

## Size (bytes, UTF-8)

| Comparison | haus | JSON | total | median | geomean | docs where haus is larger |
|---|---:|---:|---:|---:|---:|---:|
| haus minimised / JSON minified (idiomatic, enums as tags) | 791545 | 813290 | 0.973 (−2.7%) | 0.968 | 0.964 | 13% |
| haus compact / JSON minified | 828555 | 813290 | 1.019 (+1.9%) | 1.020 | 1.035 | 92% |
| haus pretty / JSON pretty (2 spaces) | 929039 | 945288 | 0.983 (−1.7%) | 0.978 | 0.984 | 20% |
| haus minimised, enums as strings / JSON minified | 793031 | 813290 | 0.975 (−2.5%) | 0.971 | 0.970 | 16% |
| haus pretty, enums as strings / JSON pretty | 930525 | 945288 | 0.984 (−1.6%) | 0.980 | 0.989 | 22% |
| plain haus minimised (no schema) / JSON minified | 779092 | 813290 | 0.958 (−4.2%) | 0.948 | 0.942 | 0% |
| plain haus pretty (no schema) / JSON pretty | 914324 | 945288 | 0.967 (−3.3%) | 0.962 | 0.963 | 3% |
| typed haus / plain haus, minimised (what the schema's types cost or save) | 791545 | 779092 | 1.016 (+1.6%) | 1.011 | 1.024 | 61% |

## The documents as one stream

All documents as one file: JSON Lines (minified JSON, one per line) against a haus stream (minimised, every item followed by `,` and a line feed; spec §6, §11).

| Measure | haus stream | plain haus stream | JSON Lines | haus / JSON | plain / JSON |
|---|---:|---:|---:|---:|---:|
| bytes | 792609 | 780156 | 813822 | 0.974 (−2.6%) | 0.959 (−4.1%) |

## Speed

Each language's own benchmark, on the same documents (the files convert exports to `corpus/`): parse (text → the binding's generic value), typed (parse and decode with the document's schema; in TypeScript also JSON.parse + a validator of the same schema, in Go also encoding/json and goccy/go-json into Go types generated from it, in Python pydantic and msgspec models of it), write (value → text; in TypeScript also typed: fast-json-stringify, h.stringify; in Go typed: the Go types, Type.Format; in Python typed: pydantic, msgspec, SchemaType.canonical; on the JVM typed: SchemaType.encode + Haus.write, and the canonical form beside Jackson writing members sorted; in Zig typed: decoding.encode + stringify). MB/s is against each format's own bytes; "vs JSON" says how much faster or slower haus is than the language's plain JSON task of the same input (its parse for parse and typed, its write for write: JSON.parse and JSON.stringify, serde_json, encoding/json into and from `any`, json.loads and json.dumps, Jackson, std.json into and from `std.json.Value`), "≈ equal" within 5%.

haus in each language (MB/s of haus text; faster or slower than the language's JSON task of the same input):

| Task | Input | TypeScript MB/s | TypeScript vs JSON | Rust MB/s | Rust vs JSON | Go MB/s | Go vs JSON | Python MB/s | Python vs JSON | JVM MB/s | JVM vs JSON | Zig MB/s | Zig vs JSON |
|---|---|---:|---:|---:|---|---:|---:|---:|---:|---:|---|---:|---:|
| parse | corpus | 120.8 | 3.1× slower | 235.2 | 1.16× slower | 270.0 | 2.7× faster | 84.0 | 1.83× slower | 470.4 | ≈ equal | 249.9 | 1.76× faster |
| parse | per doc | 123.0 | 3.7× slower | 228.9 | 1.23× slower | 249.6 | 2.6× faster | 87.2 | 1.90× slower | 446.8 | ≈ equal | 351.0 | 1.64× faster |
| typed | corpus | 64.9 | 5.7× slower | 88.1 | 3.1× slower | 195.6 | 1.98× faster | 41.5 | 3.7× slower | 258.0 | 1.88× slower | 125.3 | 1.14× slower |
| typed | per doc | 83.2 | 5.5× slower | 88.5 | 3.2× slower | 180.7 | 1.90× faster | 67.3 | 2.5× slower | 273.4 | 1.70× slower | 146.2 | 1.46× slower |
| write minimised | corpus | 161.4 | 2.4× slower | 902.9 | 1.27× slower | 790.3 | 3.4× faster |  |  | 480.2 | 1.31× faster | 275.6 | 1.32× slower |
| write minimised | per doc | 234.6 | 3.6× slower | 954.3 | ≈ equal | 728.6 | 5.0× faster |  |  | 563.3 | ≈ equal | 338.7 | 1.21× slower |
| write compact | per doc | 246.2 | 3.6× slower | 1057.7 | ≈ equal | 732.7 | 4.8× faster |  |  | 561.1 | ≈ equal | 324.7 | 1.33× slower |
| write canonical | corpus |  |  |  |  |  |  | 223.6 | 1.16× slower |  |  |  |  |
| write canonical | per doc |  |  |  |  |  |  | 285.8 | 1.44× faster | 390.1 | 1.43× slower |  |  |

### TypeScript

AMD EPYC-Milan Processor (4 cores, 15 GB), linux 6.8.0-155-generic x64, node 26.13.1, GC between tasks: yes. tinybench 6.2.3, 2000 ms per task after 500 ms warm-up.
JSON.parse → JSON.stringify changed the text of 6 documents (numbers a JS number can't hold exactly).

| Task | Input | Implementation | MB/s | µs / doc | ops/s | mean ms | p75 ms | p99 ms | vs JSON |
|---|---|---|---:|---:|---:|---:|---:|---:|---|
| parse | corpus | JSON.parse | 381.3 | 4.01 | 472.0 | 2.134 | 2.133 | 3.320 | baseline |
| parse | corpus | haus parseAll | 120.8 | 12.33 | 165.7 | 6.561 | 5.922 | 25.043 | 3.1× slower |
| parse | per doc | JSON.parse | 468.9 | 3.26 | 580.1 | 1.734 | 1.736 | 2.455 | baseline |
| parse | per doc | haus parse | 123.0 | 12.10 | 167.1 | 6.436 | 5.976 | 14.509 | 3.7× slower |
| typed | corpus | JSON.parse + Zod | 75.0 | 20.40 | 94.2 | 10.854 | 11.149 | 17.985 | 5.1× slower |
| typed | corpus | JSON.parse + Ajv | 153.6 | 9.96 | 191.5 | 5.297 | 5.543 | 8.188 | 2.5× slower |
| typed | corpus | JSON.parse + TypeBox | 139.8 | 10.94 | 173.0 | 5.822 | 5.888 | 8.686 | 2.7× slower |
| typed | corpus | haus parseAll + decode | 64.9 | 22.96 | 85.0 | 12.213 | 13.620 | 20.181 | 5.7× slower |
| typed | per doc | JSON.parse + Zod | 94.9 | 16.11 | 117.7 | 8.573 | 8.883 | 12.487 | 4.9× slower |
| typed | per doc | JSON.parse + Ajv | 285.0 | 5.36 | 352.4 | 2.854 | 2.873 | 3.793 | 1.65× slower |
| typed | per doc | JSON.parse + TypeBox | 220.9 | 6.92 | 273.8 | 3.682 | 3.816 | 4.891 | 2.1× slower |
| typed | per doc | haus parse + decode (h.parse) | 83.2 | 17.88 | 112.4 | 9.513 | 8.723 | 18.103 | 5.5× slower |
| write | corpus | JSON.stringify | 390.8 | 3.91 | 485.0 | 2.082 | 2.087 | 3.118 | baseline |
| write | corpus | fast-json-stringify | 107.7 | 13.67 | 138.8 | 7.270 | 7.470 | 9.741 | 3.5× slower |
| write | corpus | haus format minimised | 161.4 | 9.23 | 209.5 | 4.911 | 4.658 | 7.285 | 2.4× slower |
| write | corpus | haus h.stringify minimised (typed) | 114.9 | 12.48 | 156.4 | 6.641 | 6.165 | 10.843 | 3.2× slower |
| write | per doc | JSON.stringify | 866.4 | 1.76 | 1090.7 | 0.939 | 0.971 | 2.145 | baseline |
| write | per doc | fast-json-stringify | 138.6 | 10.61 | 184.2 | 5.643 | 6.545 | 8.592 | 6.0× slower |
| write | per doc | haus stringify minimised | 234.6 | 6.34 | 301.2 | 3.374 | 3.418 | 4.262 | 3.6× slower |
| write | per doc | haus h.stringify minimised (typed) | 123.4 | 11.60 | 163.3 | 6.174 | 6.123 | 8.040 | 6.6× slower |
| write | per doc | haus stringify compact | 246.2 | 6.32 | 302.7 | 3.365 | 3.463 | 4.566 | 3.6× slower |

haus typed against JSON with the same schema (TypeScript): the validators and the writer are built from the JSON Schema convert derives from the haus schema (`corpus/<source>.schema.json`). Before timing, every validator accepted every document and rejected 5 mutated (type), 5 mutated (missing), 5 mutated (enum), 5 mutated (format); the typed haus write writes other text than the document (members in the schema's order, members it doesn't list dropped) for 176 documents, fast-json-stringify writes other text than JSON.stringify for 246. zod 4.6.7, ajv 8.20.0, ajv-formats 3.0.1, typebox 1.4.4, fast-json-stringify 7.3.1.

| Task | Input | haus | JSON | JSON MB/s | haus MB/s | haus vs JSON |
|---|---|---|---|---:|---:|---:|
| typed (parse + check) | corpus | haus parseAll + decode | JSON.parse | 381.3 | 64.9 | 5.7× slower |
| typed (parse + check) | corpus | haus parseAll + decode | JSON.parse + Zod | 75.0 | 64.9 | 1.13× slower |
| typed (parse + check) | corpus | haus parseAll + decode | JSON.parse + Ajv | 153.6 | 64.9 | 2.3× slower |
| typed (parse + check) | corpus | haus parseAll + decode | JSON.parse + TypeBox | 139.8 | 64.9 | 2.1× slower |
| typed (parse + check) | per doc | haus parse + decode (h.parse) | JSON.parse | 468.9 | 83.2 | 5.5× slower |
| typed (parse + check) | per doc | haus parse + decode (h.parse) | JSON.parse + Zod | 94.9 | 83.2 | 1.11× slower |
| typed (parse + check) | per doc | haus parse + decode (h.parse) | JSON.parse + Ajv | 285.0 | 83.2 | 3.3× slower |
| typed (parse + check) | per doc | haus parse + decode (h.parse) | JSON.parse + TypeBox | 220.9 | 83.2 | 2.6× slower |
| typed write | corpus | haus h.stringify minimised (typed) | JSON.stringify | 390.8 | 114.9 | 3.2× slower |
| typed write | corpus | haus h.stringify minimised (typed) | fast-json-stringify | 107.7 | 114.9 | 1.09× faster |
| typed write | per doc | haus h.stringify minimised (typed) | JSON.stringify | 866.4 | 123.4 | 6.6× slower |
| typed write | per doc | haus h.stringify minimised (typed) | fast-json-stringify | 138.6 | 123.4 | 1.09× slower |

### Rust

AMD EPYC-Milan Processor (4 cores, 15 GB), linux 6.8.0-155-generic x64, rustc 1.99.0 (b940084d7 2026-09-28). criterion 0.8.2, 3000 ms per task after 1000 ms warm-up.
p75 and p99 are over criterion's samples (each the mean of a batch of calls). serde_json's `Value` wrote 0 documents back as another document (numbers in another spelling; it also sorts members, which isn't counted).

| Task | Input | Implementation | MB/s | µs / doc | ops/s | mean ms | p75 ms | p99 ms | vs JSON |
|---|---|---|---:|---:|---:|---:|---:|---:|---|
| parse | corpus | serde_json::from_str (Value) | 279.7 | 5.47 | 343.7 | 2.910 | 2.921 | 2.981 | baseline |
| parse | corpus | haus::parse | 235.2 | 6.33 | 296.7 | 3.370 | 3.407 | 3.480 | 1.16× slower |
| parse | per doc | serde_json::from_str (Value) | 289.4 | 5.28 | 355.8 | 2.810 | 2.816 | 3.013 | baseline |
| parse | per doc | haus::parse | 228.9 | 6.50 | 289.1 | 3.458 | 3.454 | 3.660 | 1.23× slower |
| typed | corpus | haus::parse + Schema::decode | 88.1 | 16.92 | 111.1 | 9.000 | 9.068 | 9.275 | 3.1× slower |
| typed | per doc | haus::parse + Schema::decode | 88.5 | 16.82 | 111.8 | 8.946 | 8.923 | 11.034 | 3.2× slower |
| write | corpus | serde_json::to_string | 1180.7 | 1.30 | 1450.8 | 0.689 | 0.701 | 0.715 | baseline |
| write | corpus | haus::to_string_minimised (stream) | 902.9 | 1.65 | 1139.2 | 0.878 | 0.887 | 0.946 | 1.27× slower |
| write | per doc | serde_json::to_string | 998.7 | 1.53 | 1228.0 | 0.814 | 0.825 | 0.847 | baseline |
| write | per doc | haus::to_string_minimised | 954.3 | 1.56 | 1205.6 | 0.829 | 0.837 | 0.858 | ≈ equal |
| write | per doc | haus::to_string (compact) | 1057.7 | 1.47 | 1276.5 | 0.783 | 0.786 | 0.801 | ≈ equal |

### Go

AMD EPYC-Milan Processor (4 cores, 15 GB), linux 6.8.0-155-generic x64, go1.27.4, GC between tasks: yes. testing.Benchmark (b.Loop), 3000 ms per task after 1000 ms warm-up.
p75 and p99 are over the samples (each the mean of one testing.Benchmark run); allocations are testing's (-benchmem). encoding/json through `any` wrote 6 documents back as another document (numbers as float64; it also sorts members, which isn't counted).

| Task | Input | Implementation | MB/s | µs / doc | ops/s | mean ms | p75 ms | p99 ms | allocs / doc | KB allocated / doc | vs JSON |
|---|---|---|---:|---:|---:|---:|---:|---:|---:|---:|---|
| parse | corpus | encoding/json Unmarshal into any | 101.6 | 15.05 | 124.9 | 8.009 | 8.100 | 8.265 | 116 | 5.7 | baseline |
| parse | corpus | goccy/go-json Unmarshal into any | 335.3 | 4.56 | 412.0 | 2.427 | 2.448 | 2.513 | 95 | 4.4 | 3.3× faster |
| parse | corpus | haus.ParseAll | 270.0 | 5.52 | 340.6 | 2.936 | 2.986 | 3.033 | 50 | 5.3 | 2.7× faster |
| parse | per doc | encoding/json Unmarshal into any | 97.9 | 15.62 | 120.4 | 8.308 | 8.408 | 8.507 | 117 | 5.7 | baseline |
| parse | per doc | goccy/go-json Unmarshal into any | 323.4 | 4.73 | 397.7 | 2.514 | 2.540 | 2.629 | 96 | 4.4 | 3.3× faster |
| parse | per doc | haus.Parse | 249.6 | 5.96 | 315.3 | 3.171 | 3.223 | 3.299 | 52 | 5.4 | 2.6× faster |
| typed | corpus | haus.ParseAll + Type.Decode | 195.6 | 7.62 | 246.8 | 4.051 | 4.139 | 4.254 | 52 | 5.6 | 1.98× faster |
| typed | per doc | encoding/json Unmarshal into the Go types | 159.8 | 9.56 | 196.5 | 5.088 | 5.268 | 5.549 | 37 | 2.4 | 1.63× faster |
| typed | per doc | goccy/go-json Unmarshal into the Go types | 273.3 | 5.59 | 336.1 | 2.976 | 3.300 | 3.658 | 42 | 2.9 | 2.8× faster |
| typed | per doc | haus Type.Parse (haus.Parse + Type.Decode) | 180.7 | 8.24 | 228.2 | 4.382 | 4.460 | 4.543 | 53 | 5.7 | 1.90× faster |
| write | corpus | encoding/json Marshal of any | 239.7 | 6.38 | 294.4 | 3.396 | 3.550 | 3.805 | 1 | 1.7 | baseline |
| write | corpus | goccy/go-json Marshal of any | 404.0 | 3.79 | 496.2 | 2.015 | 2.109 | 2.193 | 0 | 1.5 | 1.69× faster |
| write | corpus | haus.FormatValues (minimised, a stream) | 790.3 | 1.89 | 997.1 | 1.003 | 1.021 | 1.059 | 0 | 1.5 | 3.4× faster |
| write | per doc | encoding/json Marshal of any | 149.8 | 10.21 | 184.2 | 5.430 | 5.518 | 5.697 | 21 | 4.3 | baseline |
| write | per doc | goccy/go-json Marshal of any | 378.3 | 4.04 | 465.0 | 2.151 | 2.209 | 2.391 | 1 | 1.6 | 2.5× faster |
| write | per doc | encoding/json Marshal of the Go types | 242.8 | 6.04 | 311.1 | 3.214 | 3.318 | 3.428 | 5 | 3.8 | 1.69× faster |
| write | per doc | goccy/go-json Marshal of the Go types | 575.3 | 2.55 | 737.1 | 1.357 | 1.377 | 1.504 | 1 | 1.5 | 4.0× faster |
| write | per doc | haus.FormatValue (minimised) | 728.6 | 2.04 | 919.8 | 1.087 | 1.095 | 1.131 | 1 | 1.5 | 5.0× faster |
| write | per doc | haus.FormatValue (compact) | 732.7 | 2.13 | 883.8 | 1.132 | 1.155 | 1.168 | 1 | 1.6 | 4.8× faster |
| write | per doc | haus Type.Format minimised (typed: Type.Encode + FormatValue in one pass) | 450.4 | 3.18 | 590.7 | 1.693 | 1.732 | 1.818 | 2 | 1.6 | 3.2× faster |

haus typed against JSON with the same schema (Go): the Go types (decoded and encoded by encoding/json and by goccy/go-json) are generated from the JSON Schema convert derives from the haus schema (`corpus/<source>.schema.json`). Before timing, every baseline accepted every document and rejected 0 of 5 mutated (enum), 5 of 5 mutated (format), 0 of 5 mutated (missing), 5 of 5 mutated (type); the typed haus write writes other text than the document (members in the schema's order, members it doesn't list dropped) for 35 documents, encoding/json's write of the Go types other text than the document for 244; the typed JSON round trip (decode into the Go types, encode) gives the members the schema lists with the same values, but encoding/json rounds numbers in 0, respells date-times in 4 and drops optional members that are null in 54 documents; goccy/go-json rounds numbers in 0, respells date-times in 4 and drops optional members that are null in 54 documents. encoding/json go1.27.4, goccy/go-json v0.12.0.

| Task | Input | haus | JSON | JSON MB/s | haus MB/s | haus vs JSON |
|---|---|---|---|---:|---:|---:|
| typed (parse + check) | corpus | haus.ParseAll + Type.Decode | encoding/json Unmarshal into any | 101.6 | 195.6 | 1.98× faster |
| typed (parse + check) | corpus | haus.ParseAll + Type.Decode | goccy/go-json Unmarshal into any | 335.3 | 195.6 | 1.67× slower |
| typed (parse + check) | per doc | haus Type.Parse (haus.Parse + Type.Decode) | encoding/json Unmarshal into any | 97.9 | 180.7 | 1.90× faster |
| typed (parse + check) | per doc | haus Type.Parse (haus.Parse + Type.Decode) | goccy/go-json Unmarshal into any | 323.4 | 180.7 | 1.74× slower |
| typed (parse + check) | per doc | haus Type.Parse (haus.Parse + Type.Decode) | encoding/json Unmarshal into the Go types | 159.8 | 180.7 | 1.16× faster |
| typed (parse + check) | per doc | haus Type.Parse (haus.Parse + Type.Decode) | goccy/go-json Unmarshal into the Go types | 273.3 | 180.7 | 1.47× slower |

### Python

AMD EPYC-Milan Processor (4 cores, 15 GB), linux 6.8.0-155-generic x64, CPython 3.14.10, GC between tasks: yes. time.perf_counter_ns (equal batches), 3000 ms per task after 500 ms warm-up.
p75 and p99 are over the samples (each the mean of a batch of calls). The Python binding has no compact or minimised writer yet: haus's write is `haus.canonical` (minimised, keys sorted). json.loads → json.dumps wrote 0 documents back as another document (numbers as float).

| Task | Input | Implementation | MB/s | µs / doc | ops/s | mean ms | p75 ms | p99 ms | vs JSON |
|---|---|---|---:|---:|---:|---:|---:|---:|---|
| parse | corpus | json.loads | 158.1 | 9.68 | 194.3 | 5.147 | 4.984 | 6.906 | baseline |
| parse | corpus | orjson.loads | 321.8 | 4.75 | 395.4 | 2.529 | 3.083 | 3.403 | 2.0× faster |
| parse | corpus | haus.parse_all | 84.0 | 17.74 | 106.0 | 9.438 | 9.784 | 9.917 | 1.83× slower |
| parse | per doc | json.loads | 170.4 | 8.97 | 209.5 | 4.773 | 4.601 | 6.730 | baseline |
| parse | per doc | orjson.loads | 323.1 | 4.73 | 397.2 | 2.518 | 2.279 | 3.619 | 1.90× faster |
| parse | per doc | haus.parse | 87.2 | 17.06 | 110.2 | 9.075 | 11.084 | 12.478 | 1.90× slower |
| typed | corpus | haus.parse_all + SchemaType.decode | 41.5 | 35.94 | 52.3 | 19.119 | 18.765 | 24.938 | 3.7× slower |
| typed | per doc | SchemaType.parse | 67.3 | 22.10 | 85.1 | 11.755 | 11.327 | 14.911 | 2.5× slower |
| typed | per doc | pydantic TypeAdapter.validate_json (strict) | 107.8 | 14.19 | 132.5 | 7.548 | 9.047 | 9.386 | 1.58× slower |
| typed | per doc | msgspec.json.Decoder(type).decode | 399.9 | 3.82 | 491.7 | 2.034 | 1.937 | 3.066 | 2.3× faster |
| write | corpus | json.dumps | 266.8 | 5.73 | 327.8 | 3.050 | 3.062 | 3.095 | baseline |
| write | corpus | orjson.dumps | 2362.5 | 0.65 | 2903.0 | 0.344 | 0.345 | 0.357 | 8.9× faster |
| write | corpus | haus.canonical (each, a stream) | 223.6 | 6.66 | 282.1 | 3.545 | 3.633 | 3.813 | 1.16× slower |
| write | per doc | json.dumps | 203.3 | 7.52 | 250.0 | 4.000 | 4.035 | 4.080 | baseline |
| write | per doc | orjson.dumps | 1963.7 | 0.78 | 2414.5 | 0.414 | 0.415 | 0.419 | 9.7× faster |
| write | per doc | haus.canonical | 285.8 | 5.21 | 361.0 | 2.770 | 2.817 | 2.896 | 1.44× faster |
| write | per doc | SchemaType.canonical (typed) | 31.5 | 45.45 | 41.4 | 24.179 | 24.064 | 26.490 | 6.0× slower |
| write | per doc | pydantic TypeAdapter.dump_json (typed) | 301.5 | 4.88 | 385.3 | 2.595 | 2.629 | 2.780 | 1.54× faster |
| write | per doc | msgspec.json.Encoder.encode (typed) | 1084.1 | 1.36 | 1385.5 | 0.722 | 0.723 | 0.734 | 5.5× faster |

haus typed against JSON with the same schema (Python): the validators and the writer are built from the JSON Schema convert derives from the haus schema (`corpus/<source>.schema.json`). Before timing, every validator accepted every document and rejected 5 mutated (type), 5 mutated (missing), 5 mutated (enum), 5 mutated (format); the typed haus write writes other text than the document (members in the schema's order, members it doesn't list dropped) for 35 documents, pydantic or msgspec writes other text than the document for 190. orjson 3.13.0, pydantic 2.14.3, msgspec 0.22.0.

| Task | Input | haus | JSON | JSON MB/s | haus MB/s | haus vs JSON |
|---|---|---|---|---:|---:|---:|
| typed (parse + check) | corpus | haus.parse_all + SchemaType.decode | json.loads | 158.1 | 41.5 | 3.7× slower |
| typed (parse + check) | corpus | haus.parse_all + SchemaType.decode | orjson.loads | 321.8 | 41.5 | 7.6× slower |
| typed (parse + check) | per doc | SchemaType.parse | json.loads | 170.4 | 67.3 | 2.5× slower |
| typed (parse + check) | per doc | SchemaType.parse | orjson.loads | 323.1 | 67.3 | 4.7× slower |
| typed (parse + check) | per doc | SchemaType.parse | pydantic TypeAdapter.validate_json (strict) | 107.8 | 67.3 | 1.56× slower |
| typed (parse + check) | per doc | SchemaType.parse | msgspec.json.Decoder(type).decode | 399.9 | 67.3 | 5.8× slower |
| typed write | per doc | SchemaType.canonical (typed) | json.dumps | 203.3 | 31.5 | 6.0× slower |
| typed write | per doc | SchemaType.canonical (typed) | orjson.dumps | 1963.7 | 31.5 | 58.4× slower |
| typed write | per doc | SchemaType.canonical (typed) | pydantic TypeAdapter.dump_json (typed) | 301.5 | 31.5 | 9.3× slower |
| typed write | per doc | SchemaType.canonical (typed) | msgspec.json.Encoder.encode (typed) | 1084.1 | 31.5 | 33.5× slower |

### JVM

AMD EPYC-Milan Processor (4 cores, 15 GB), linux 6.8.0-155-generic x64, java 25.0.5.1+2-LTS (OpenJDK 64-Bit Server VM, Eclipse Adoptium), GC between tasks: yes. JMH 1.37 (average time; 1 round, a fork per task and round), 3000 ms per task after 2000 ms warm-up.
p75 and p99 are over the samples (each the mean of one JMH iteration, of every round); bytes allocated are JMH's gc profiler's (gc.alloc.rate.norm), the number of allocations isn't counted. Jackson's `JsonNode` tree wrote 0 documents back as another document (floating-point numbers as double).

| Task | Input | Implementation | MB/s | µs / doc | ops/s | mean ms | p75 ms | p99 ms | KB allocated / doc | vs JSON |
|---|---|---|---:|---:|---:|---:|---:|---:|---:|---|
| parse | corpus | ObjectMapper.readTree (JsonNode) | 498.1 | 3.07 | 612.1 | 1.634 | 1.657 | 1.702 | 4.6 | baseline |
| parse | corpus | Haus.parseAll | 470.4 | 3.17 | 593.5 | 1.685 | 1.694 | 1.793 | 6.2 | ≈ equal |
| parse | per doc | ObjectMapper.readTree (JsonNode) | 478.7 | 3.19 | 588.6 | 1.699 | 1.719 | 1.801 | 5.4 | baseline |
| parse | per doc | Haus.parse | 446.8 | 3.33 | 564.5 | 1.772 | 1.782 | 1.843 | 6.9 | ≈ equal |
| typed | corpus | Haus.parseAll + SchemaType.decode | 258.0 | 5.77 | 325.5 | 3.072 | 3.103 | 3.122 | 7.2 | 1.88× slower |
| typed | per doc | Haus.parse + SchemaType.decode | 273.4 | 5.44 | 345.4 | 2.895 | 2.960 | 3.000 | 7.9 | 1.70× slower |
| write | corpus | ObjectMapper.writeValueAsString | 377.0 | 4.06 | 463.2 | 2.159 | 2.292 | 2.747 | 10.4 | baseline |
| write | corpus | Haus.writeAll (minimised, a stream) | 480.2 | 3.10 | 605.9 | 1.650 | 1.730 | 1.819 | 11.6 | 1.31× faster |
| write | per doc | ObjectMapper.writeValueAsString | 572.8 | 2.67 | 704.3 | 1.420 | 1.458 | 1.501 | 2.9 | baseline |
| write | per doc | Haus.write (minimised) | 563.3 | 2.64 | 711.2 | 1.406 | 1.435 | 1.496 | 5.9 | ≈ equal |
| write | per doc | Haus.write (compact) | 561.1 | 2.78 | 676.8 | 1.478 | 1.519 | 1.542 | 6.2 | ≈ equal |
| write | per doc | SchemaType.encode + Haus.write (minimised) (typed) | 266.1 | 5.39 | 349.0 | 2.865 | 2.749 | 3.640 | 6.5 | 2.0× slower |
| write | per doc | ObjectMapper.writeValueAsString (members sorted) | 316.7 | 4.83 | 389.4 | 2.568 | 2.618 | 2.767 | 4.5 | 1.81× slower |
| write | per doc | Haus.canonical | 390.1 | 3.81 | 492.8 | 2.029 | 2.043 | 2.215 | 6.3 | 1.43× slower |

### Zig

unknown (4 cores, 0 GB), linux 6.8.0-155-generic x64, zig 0.17.1 (fast). own timer (std.Io awake clock): warm-up, then equal batches, 3000 ms per task after 1000 ms warm-up.
p75 and p99 are over the samples (each the mean of a batch of calls). gh-archive is not measured (personal data). std.json's `Value` wrote 6 documents back as another document (numbers as i64 or f64).

| Task | Input | Implementation | MB/s | µs / doc | ops/s | mean ms | p75 ms | p99 ms | vs JSON |
|---|---|---|---:|---:|---:|---:|---:|---:|---|
| parse | corpus | std.json.parseFromSlice (Value) | 146.1 | 10.47 | 179.6 | 5.569 | 5.590 | 5.696 | baseline |
| parse | corpus | haus.parseAll | 249.9 | 5.96 | 315.2 | 3.172 | 3.189 | 3.211 | 1.76× faster |
| parse | per doc | std.json.parseFromSlice (Value) | 219.4 | 6.97 | 269.8 | 3.707 | 3.733 | 3.809 | baseline |
| parse | per doc | haus.parse | 351.0 | 4.24 | 443.4 | 2.255 | 2.267 | 2.292 | 1.64× faster |
| typed | corpus | haus.parseAll + decoding.decode | 125.3 | 11.89 | 158.0 | 6.328 | 6.381 | 6.417 | 1.14× slower |
| typed | per doc | decoding.decodeText (parse + decode) | 146.2 | 10.18 | 184.6 | 5.416 | 5.454 | 5.559 | 1.46× slower |
| write | corpus | std.json.Stringify.valueAlloc | 373.3 | 4.10 | 458.7 | 2.180 | 2.188 | 2.260 | baseline |
| write | corpus | haus.stringifyAll minimised (stream) | 275.6 | 5.41 | 347.8 | 2.875 | 2.934 | 3.054 | 1.32× slower |
| write | per doc | std.json.Stringify.valueAlloc | 422.4 | 3.62 | 519.3 | 1.926 | 1.953 | 1.985 | baseline |
| write | per doc | haus.stringify minimised | 338.7 | 4.39 | 427.9 | 2.337 | 2.389 | 2.474 | 1.21× slower |
| write | per doc | haus.stringify compact | 324.7 | 4.80 | 391.9 | 2.551 | 2.609 | 2.713 | 1.33× slower |
| write | per doc | decoding.encode + haus.stringify minimised (typed) | 120.5 | 11.89 | 158.1 | 6.324 | 6.359 | 6.458 | 3.3× slower |

# haus vs JSON: kubernetes

Source: https://github.com/kubernetes/examples @ `22934a040acb`, `./**/*{.yaml,.yml}` (Apache-2.0). Category: Config.
279 YAML documents; 240 documents (skipped: 4 a custom resource (CRD) without a schema, 12 an API version Kubernetes v1.37 doesn't serve (removed), 11 same JSON as another document, 5 a map key that isn't a scalar (a template), 5 YAML error (DUPLICATE_KEY), 2 not a Kubernetes object (no apiVersion and kind)).
Round trip: **239 documents measured**, 1 excluded (they don't match the source's own schema).

Most common reasons for exclusion:

| Reason | Documents |
|---|---:|
| expected a number | 1 |

Schema (`kubernetes.schema.haus`), types reachable from the documents:

| Type | Count |
|---|---:|
| string | 524 |
| record | 235 |
| array | 146 |
| int | 124 |
| bool | 78 |
| map | 28 |
| any | 3 |
| variant | 1 |
| Instant | 1 |

Unions reachable from the documents (oneOf/anyOf, each converted once): 0 closed variants (0 by an OpenAPI discriminator, 0 by a const property, 0 by required keys), 2 `Any` (2 of non-records, 0 mixing records and other types, 0 of records not told apart by keys, 0 of records whose tags collide). In the whole schema (every named type converted): 0 closed variants (0 by an OpenAPI discriminator, 0 by a const property, 0 by required keys), 2 `Any` (2 of non-records, 0 mixing records and other types, 0 of records not told apart by keys, 0 of records whose tags collide).

Converter decisions: Map: 27; Map Any (free-form object): 1; record: 255; Any: union of non-records (string | number, …): 2; variant (Kubernetes kind): 1. Members kept that the schema doesn't list: 5.

## Size (bytes, UTF-8)

| Comparison | haus | JSON | total | median | geomean | docs where haus is larger |
|---|---:|---:|---:|---:|---:|---:|
| haus minimised / JSON minified (idiomatic, enums as tags) | 82871 | 94007 | 0.882 (−11.8%) | 0.871 | 0.867 | 0% |
| haus compact / JSON minified | 94280 | 94007 | 1.003 (+0.3%) | 0.995 | 0.994 | 38% |
| haus pretty / JSON pretty (2 spaces) | 157846 | 166493 | 0.948 (−5.2%) | 0.933 | 0.930 | 1% |
| haus minimised, enums as strings / JSON minified | 82871 | 94007 | 0.882 (−11.8%) | 0.871 | 0.867 | 0% |
| haus pretty, enums as strings / JSON pretty | 157846 | 166493 | 0.948 (−5.2%) | 0.933 | 0.930 | 1% |
| plain haus minimised (no schema) / JSON minified | 84783 | 94007 | 0.902 (−9.8%) | 0.894 | 0.896 | 0% |
| plain haus pretty (no schema) / JSON pretty | 160475 | 166493 | 0.964 (−3.6%) | 0.955 | 0.955 | 1% |
| typed haus / plain haus, minimised (what the schema's types cost or save) | 82871 | 84783 | 0.977 (−2.3%) | 0.972 | 0.968 | 0% |

## The documents as one stream

All documents as one file: JSON Lines (minified JSON, one per line) against a haus stream (minimised, every item followed by `,` and a line feed; spec §6, §11).

| Measure | haus stream | plain haus stream | JSON Lines | haus / JSON | plain / JSON |
|---|---:|---:|---:|---:|---:|
| bytes | 83349 | 85261 | 94246 | 0.884 (−11.6%) | 0.905 (−9.5%) |

## Speed

Each language's own benchmark, on the same documents (the files convert exports to `corpus/`): parse (text → the binding's generic value), typed (parse and decode with the document's schema; in TypeScript also JSON.parse + a validator of the same schema, in Go also encoding/json and goccy/go-json into Go types generated from it, in Python pydantic and msgspec models of it), write (value → text; in TypeScript also typed: fast-json-stringify, h.stringify; in Go typed: the Go types, Type.Format; in Python typed: pydantic, msgspec, SchemaType.canonical; on the JVM typed: SchemaType.encode + Haus.write, and the canonical form beside Jackson writing members sorted; in Zig typed: decoding.encode + stringify). MB/s is against each format's own bytes; "vs JSON" says how much faster or slower haus is than the language's plain JSON task of the same input (its parse for parse and typed, its write for write: JSON.parse and JSON.stringify, serde_json, encoding/json into and from `any`, json.loads and json.dumps, Jackson, std.json into and from `std.json.Value`), "≈ equal" within 5%.

haus in each language (MB/s of haus text; faster or slower than the language's JSON task of the same input):

| Task | Input | TypeScript MB/s | TypeScript vs JSON | Rust MB/s | Rust vs JSON | Go MB/s | Go vs JSON | Python MB/s | Python vs JSON | JVM MB/s | JVM vs JSON | Zig MB/s | Zig vs JSON |
|---|---|---:|---:|---:|---:|---:|---:|---:|---:|---:|---|---:|---|
| parse | corpus | 78.0 | 2.4× slower | 101.0 | 1.08× slower | 160.8 | 3.8× faster | 46.5 | 1.64× slower | 311.1 | 1.13× faster | 142.1 | 1.91× faster |
| parse | per doc | 79.3 | 2.3× slower | 119.0 | 1.32× slower | 140.7 | 3.6× faster | 30.5 | 1.97× slower | 323.4 | 1.18× faster | 213.0 | 1.51× faster |
| typed | corpus | 35.6 | 5.3× slower | 46.9 | 2.3× slower | 109.5 | 2.6× faster | 23.0 | 3.3× slower | 190.0 | 1.45× slower | 32.1 | 2.3× slower |
| typed | per doc | 50.1 | 3.6× slower | 46.7 | 3.4× slower | 95.7 | 2.4× faster | 42.3 | 1.42× slower | 198.7 | 1.38× slower | 106.9 | 1.32× slower |
| write minimised | corpus | 112.7 | 5.6× slower | 635.8 | 1.26× slower | 643.9 | 4.2× faster |  |  | 460.7 | 1.17× faster | 308.4 | 1.07× faster |
| write minimised | per doc | 155.0 | 3.2× slower | 651.9 | 1.08× slower | 518.5 | 4.6× faster |  |  | 410.4 | ≈ equal | 438.7 | 1.09× faster |
| write compact | per doc | 173.3 | 3.2× slower | 749.9 | 1.07× slower | 538.1 | 4.2× faster |  |  | 457.4 | 1.05× slower | 479.8 | ≈ equal |
| write canonical | corpus |  |  |  |  |  |  | 184.5 | 1.35× faster |  |  |  |  |
| write canonical | per doc |  |  |  |  |  |  | 182.6 | 2.3× faster | 368.3 | 1.15× slower |  |  |

### TypeScript

AMD EPYC-Milan Processor (4 cores, 15 GB), linux 6.8.0-155-generic x64, node 26.13.1, GC between tasks: yes. tinybench 6.2.3, 2000 ms per task after 500 ms warm-up.
JSON.parse → JSON.stringify changed the text of 0 documents (numbers a JS number can't hold exactly).

| Task | Input | Implementation | MB/s | µs / doc | ops/s | mean ms | p75 ms | p99 ms | vs JSON |
|---|---|---|---:|---:|---:|---:|---:|---:|---|
| parse | corpus | JSON.parse | 213.2 | 1.85 | 2278.8 | 0.442 | 0.440 | 0.618 | baseline |
| parse | corpus | haus parseAll | 78.0 | 4.47 | 964.0 | 1.069 | 1.011 | 2.040 | 2.4× slower |
| parse | per doc | JSON.parse | 205.6 | 1.91 | 2194.8 | 0.457 | 0.460 | 0.518 | baseline |
| parse | per doc | haus parse | 79.3 | 4.37 | 972.3 | 1.045 | 1.016 | 1.491 | 2.3× slower |
| typed | corpus | JSON.parse + Zod | 34.6 | 11.40 | 370.9 | 2.725 | 2.779 | 3.670 | 6.2× slower |
| typed | corpus | JSON.parse + Ajv | 95.3 | 4.14 | 1018.6 | 0.989 | 0.981 | 1.692 | 2.2× slower |
| typed | corpus | JSON.parse + TypeBox | 79.2 | 4.98 | 844.1 | 1.190 | 1.186 | 1.644 | 2.7× slower |
| typed | corpus | haus parseAll + decode | 35.6 | 9.80 | 436.9 | 2.342 | 2.369 | 4.084 | 5.3× slower |
| typed | per doc | JSON.parse + Zod | 35.0 | 11.24 | 374.3 | 2.688 | 2.683 | 3.574 | 5.9× slower |
| typed | per doc | JSON.parse + Ajv | 87.0 | 4.52 | 929.2 | 1.081 | 1.073 | 1.518 | 2.4× slower |
| typed | per doc | JSON.parse + TypeBox | 74.7 | 5.27 | 800.4 | 1.259 | 1.234 | 2.166 | 2.8× slower |
| typed | per doc | haus parse + decode (h.parse) | 50.1 | 6.92 | 792.8 | 1.654 | 1.244 | 12.981 | 3.6× slower |
| write | corpus | JSON.stringify | 708.6 | 0.56 | 7576.2 | 0.133 | 0.134 | 0.153 | baseline |
| write | corpus | fast-json-stringify | 71.2 | 5.53 | 771.2 | 1.322 | 1.282 | 2.431 | 9.9× slower |
| write | corpus | haus format minimised | 112.7 | 3.09 | 1477.7 | 0.739 | 0.673 | 2.680 | 5.6× slower |
| write | corpus | haus h.stringify minimised (typed) | 152.6 | 2.28 | 1911.5 | 0.546 | 0.517 | 1.522 | 4.1× slower |
| write | per doc | JSON.stringify | 557.4 | 0.71 | 5965.5 | 0.169 | 0.170 | 0.194 | baseline |
| write | per doc | fast-json-stringify | 71.7 | 5.48 | 769.9 | 1.309 | 1.295 | 1.811 | 7.8× slower |
| write | per doc | haus stringify minimised | 155.0 | 2.24 | 1906.5 | 0.535 | 0.522 | 0.885 | 3.2× slower |
| write | per doc | haus h.stringify minimised (typed) | 150.5 | 2.30 | 1855.4 | 0.550 | 0.535 | 0.955 | 3.3× slower |
| write | per doc | haus stringify compact | 173.3 | 2.28 | 1872.5 | 0.544 | 0.534 | 0.899 | 3.2× slower |

haus typed against JSON with the same schema (TypeScript): the validators and the writer are built from the JSON Schema convert derives from the haus schema (`corpus/<source>.schema.json`). Before timing, every validator accepted every document and rejected 5 mutated (type), 5 mutated (missing), 0 mutated (enum), 0 mutated (format); the typed haus write writes other text than the document (members in the schema's order, members it doesn't list dropped) for 205 documents, fast-json-stringify writes other text than JSON.stringify for 229. zod 4.6.7, ajv 8.20.0, ajv-formats 3.0.1, typebox 1.4.4, fast-json-stringify 7.3.1.

| Task | Input | haus | JSON | JSON MB/s | haus MB/s | haus vs JSON |
|---|---|---|---|---:|---:|---:|
| typed (parse + check) | corpus | haus parseAll + decode | JSON.parse | 213.2 | 35.6 | 5.3× slower |
| typed (parse + check) | corpus | haus parseAll + decode | JSON.parse + Zod | 34.6 | 35.6 | 1.16× faster |
| typed (parse + check) | corpus | haus parseAll + decode | JSON.parse + Ajv | 95.3 | 35.6 | 2.4× slower |
| typed (parse + check) | corpus | haus parseAll + decode | JSON.parse + TypeBox | 79.2 | 35.6 | 1.97× slower |
| typed (parse + check) | per doc | haus parse + decode (h.parse) | JSON.parse | 205.6 | 50.1 | 3.6× slower |
| typed (parse + check) | per doc | haus parse + decode (h.parse) | JSON.parse + Zod | 35.0 | 50.1 | 1.62× faster |
| typed (parse + check) | per doc | haus parse + decode (h.parse) | JSON.parse + Ajv | 87.0 | 50.1 | 1.53× slower |
| typed (parse + check) | per doc | haus parse + decode (h.parse) | JSON.parse + TypeBox | 74.7 | 50.1 | 1.31× slower |
| typed write | corpus | haus h.stringify minimised (typed) | JSON.stringify | 708.6 | 152.6 | 4.1× slower |
| typed write | corpus | haus h.stringify minimised (typed) | fast-json-stringify | 71.2 | 152.6 | 2.4× faster |
| typed write | per doc | haus h.stringify minimised (typed) | JSON.stringify | 557.4 | 150.5 | 3.3× slower |
| typed write | per doc | haus h.stringify minimised (typed) | fast-json-stringify | 71.7 | 150.5 | 2.4× faster |

### Rust

AMD EPYC-Milan Processor (4 cores, 15 GB), linux 6.8.0-155-generic x64, rustc 1.99.0 (b940084d7 2026-09-28). criterion 0.8.2, 3000 ms per task after 1000 ms warm-up.
p75 and p99 are over criterion's samples (each the mean of a batch of calls). serde_json's `Value` wrote 0 documents back as another document (numbers in another spelling; it also sorts members, which isn't counted).

| Task | Input | Implementation | MB/s | µs / doc | ops/s | mean ms | p75 ms | p99 ms | vs JSON |
|---|---|---|---:|---:|---:|---:|---:|---:|---|
| parse | corpus | serde_json::from_str (Value) | 123.6 | 3.19 | 1311.0 | 0.763 | 0.766 | 0.781 | baseline |
| parse | corpus | haus::parse | 101.0 | 3.45 | 1211.7 | 0.825 | 0.829 | 0.840 | 1.08× slower |
| parse | per doc | serde_json::from_str (Value) | 178.4 | 2.21 | 1897.5 | 0.527 | 0.530 | 0.536 | baseline |
| parse | per doc | haus::parse | 119.0 | 2.91 | 1435.9 | 0.696 | 0.701 | 0.710 | 1.32× slower |
| typed | corpus | haus::parse + Schema::decode | 46.9 | 7.44 | 562.6 | 1.777 | 1.787 | 1.827 | 2.3× slower |
| typed | per doc | haus::parse + Schema::decode | 46.7 | 7.42 | 564.0 | 1.773 | 1.779 | 1.803 | 3.4× slower |
| write | corpus | serde_json::to_string | 908.6 | 0.43 | 9640.1 | 0.104 | 0.104 | 0.106 | baseline |
| write | corpus | haus::to_string_minimised (stream) | 635.8 | 0.55 | 7628.4 | 0.131 | 0.132 | 0.133 | 1.26× slower |
| write | per doc | serde_json::to_string | 802.1 | 0.49 | 8532.3 | 0.117 | 0.118 | 0.121 | baseline |
| write | per doc | haus::to_string_minimised | 651.9 | 0.53 | 7866.9 | 0.127 | 0.128 | 0.129 | 1.08× slower |
| write | per doc | haus::to_string (compact) | 749.9 | 0.53 | 7953.9 | 0.126 | 0.126 | 0.127 | 1.07× slower |

### Go

AMD EPYC-Milan Processor (4 cores, 15 GB), linux 6.8.0-155-generic x64, go1.27.4, GC between tasks: yes. testing.Benchmark (b.Loop), 3000 ms per task after 1000 ms warm-up.
p75 and p99 are over the samples (each the mean of one testing.Benchmark run); allocations are testing's (-benchmem). encoding/json through `any` wrote 0 documents back as another document (numbers as float64; it also sorts members, which isn't counted).

| Task | Input | Implementation | MB/s | µs / doc | ops/s | mean ms | p75 ms | p99 ms | allocs / doc | KB allocated / doc | vs JSON |
|---|---|---|---:|---:|---:|---:|---:|---:|---:|---:|---|
| parse | corpus | encoding/json Unmarshal into any | 47.3 | 8.34 | 501.6 | 1.993 | 2.023 | 2.047 | 86 | 4.0 | baseline |
| parse | corpus | goccy/go-json Unmarshal into any | 129.8 | 3.04 | 1377.4 | 0.726 | 0.735 | 0.761 | 65 | 3.6 | 2.7× faster |
| parse | corpus | haus.ParseAll | 160.8 | 2.17 | 1929.3 | 0.518 | 0.521 | 0.530 | 36 | 1.8 | 3.8× faster |
| parse | per doc | encoding/json Unmarshal into any | 44.7 | 8.80 | 475.4 | 2.104 | 2.115 | 2.178 | 87 | 4.0 | baseline |
| parse | per doc | goccy/go-json Unmarshal into any | 125.5 | 3.13 | 1335.3 | 0.749 | 0.755 | 0.784 | 66 | 3.5 | 2.8× faster |
| parse | per doc | haus.Parse | 140.7 | 2.47 | 1697.2 | 0.589 | 0.601 | 0.613 | 38 | 1.8 | 3.6× faster |
| typed | corpus | haus.ParseAll + Type.Decode | 109.5 | 3.19 | 1313.3 | 0.761 | 0.771 | 0.778 | 38 | 2.0 | 2.6× faster |
| typed | per doc | encoding/json Unmarshal into the Go types | 52.6 | 7.48 | 559.2 | 1.788 | 1.797 | 1.816 | 27 | 1.9 | 1.18× faster |
| typed | per doc | goccy/go-json Unmarshal into the Go types | 109.8 | 3.58 | 1168.2 | 0.856 | 0.870 | 0.896 | 32 | 3.3 | 2.5× faster |
| typed | per doc | haus Type.Parse (haus.Parse + Type.Decode) | 95.7 | 3.62 | 1154.9 | 0.866 | 0.872 | 0.893 | 40 | 1.9 | 2.4× faster |
| write | corpus | encoding/json Marshal of any | 174.7 | 2.26 | 1847.6 | 0.541 | 0.545 | 0.567 | 1 | 0.4 | baseline |
| write | corpus | goccy/go-json Marshal of any | 228.3 | 1.73 | 2414.5 | 0.414 | 0.420 | 0.424 | 0 | 0.4 | 1.31× faster |
| write | corpus | haus.FormatValues (minimised, a stream) | 643.9 | 0.54 | 7725.1 | 0.129 | 0.130 | 0.133 | 0 | 0.4 | 4.2× faster |
| write | per doc | encoding/json Marshal of any | 127.3 | 3.10 | 1349.6 | 0.741 | 0.745 | 0.761 | 12 | 0.6 | baseline |
| write | per doc | goccy/go-json Marshal of any | 212.6 | 1.86 | 2253.9 | 0.444 | 0.447 | 0.453 | 1 | 0.4 | 1.67× faster |
| write | per doc | encoding/json Marshal of the Go types | 109.0 | 3.61 | 1157.8 | 0.864 | 0.869 | 0.912 | 7 | 0.9 | 1.17× slower |
| write | per doc | goccy/go-json Marshal of the Go types | 138.5 | 2.85 | 1470.4 | 0.680 | 0.688 | 0.695 | 2 | 0.8 | 1.09× faster |
| write | per doc | haus.FormatValue (minimised) | 518.5 | 0.67 | 6238.1 | 0.160 | 0.164 | 0.170 | 1 | 0.4 | 4.6× faster |
| write | per doc | haus.FormatValue (compact) | 538.1 | 0.73 | 5693.0 | 0.176 | 0.178 | 0.180 | 1 | 0.4 | 4.2× faster |
| write | per doc | haus Type.Format minimised (typed: Type.Encode + FormatValue in one pass) | 218.0 | 1.59 | 2626.7 | 0.381 | 0.384 | 0.391 | 3 | 0.5 | 1.95× faster |

haus typed against JSON with the same schema (Go): the Go types (decoded and encoded by encoding/json and by goccy/go-json) are generated from the JSON Schema convert derives from the haus schema (`corpus/<source>.schema.json`). Before timing, every baseline accepted every document and rejected 0 of 0 mutated (enum), 0 of 0 mutated (format), 5 of 5 mutated (missing), 5 of 5 mutated (type); the typed haus write writes other text than the document (members in the schema's order, members it doesn't list dropped) for 4 documents, encoding/json's write of the Go types other text than the document for 230; the typed JSON round trip (decode into the Go types, encode) gives the members the schema lists with the same values, but encoding/json rounds numbers in 0, respells date-times in 0 and drops optional members that are null in 0 documents; goccy/go-json rounds numbers in 0, respells date-times in 0 and drops optional members that are null in 0 documents. encoding/json go1.27.4, goccy/go-json v0.12.0.

| Task | Input | haus | JSON | JSON MB/s | haus MB/s | haus vs JSON |
|---|---|---|---|---:|---:|---|
| typed (parse + check) | corpus | haus.ParseAll + Type.Decode | encoding/json Unmarshal into any | 47.3 | 109.5 | 2.6× faster |
| typed (parse + check) | corpus | haus.ParseAll + Type.Decode | goccy/go-json Unmarshal into any | 129.8 | 109.5 | ≈ equal |
| typed (parse + check) | per doc | haus Type.Parse (haus.Parse + Type.Decode) | encoding/json Unmarshal into any | 44.7 | 95.7 | 2.4× faster |
| typed (parse + check) | per doc | haus Type.Parse (haus.Parse + Type.Decode) | goccy/go-json Unmarshal into any | 125.5 | 95.7 | 1.16× slower |
| typed (parse + check) | per doc | haus Type.Parse (haus.Parse + Type.Decode) | encoding/json Unmarshal into the Go types | 52.6 | 95.7 | 2.1× faster |
| typed (parse + check) | per doc | haus Type.Parse (haus.Parse + Type.Decode) | goccy/go-json Unmarshal into the Go types | 109.8 | 95.7 | ≈ equal |

### Python

AMD EPYC-Milan Processor (4 cores, 15 GB), linux 6.8.0-155-generic x64, CPython 3.14.10, GC between tasks: yes. time.perf_counter_ns (equal batches), 3000 ms per task after 500 ms warm-up.
p75 and p99 are over the samples (each the mean of a batch of calls). The Python binding has no compact or minimised writer yet: haus's write is `haus.canonical` (minimised, keys sorted). json.loads → json.dumps wrote 0 documents back as another document (numbers as float).

| Task | Input | Implementation | MB/s | µs / doc | ops/s | mean ms | p75 ms | p99 ms | vs JSON |
|---|---|---|---:|---:|---:|---:|---:|---:|---|
| parse | corpus | json.loads | 86.1 | 4.58 | 913.5 | 1.095 | 1.138 | 1.143 | baseline |
| parse | corpus | orjson.loads | 123.5 | 3.19 | 1310.2 | 0.763 | 0.766 | 0.770 | 1.43× faster |
| parse | corpus | haus.parse_all | 46.5 | 7.51 | 557.4 | 1.794 | 1.657 | 2.551 | 1.64× slower |
| parse | per doc | json.loads | 68.1 | 5.78 | 724.0 | 1.381 | 1.681 | 1.818 | baseline |
| parse | per doc | orjson.loads | 129.3 | 3.04 | 1375.4 | 0.727 | 0.802 | 0.809 | 1.90× faster |
| parse | per doc | haus.parse | 30.5 | 11.39 | 367.5 | 2.721 | 2.729 | 2.853 | 1.97× slower |
| typed | corpus | haus.parse_all + SchemaType.decode | 23.0 | 15.18 | 275.7 | 3.627 | 4.486 | 4.565 | 3.3× slower |
| typed | per doc | SchemaType.parse | 42.3 | 8.19 | 510.9 | 1.957 | 2.424 | 2.458 | 1.42× slower |
| typed | per doc | pydantic TypeAdapter.validate_json (strict) | 24.1 | 16.33 | 256.2 | 3.904 | 3.921 | 5.144 | 2.8× slower |
| typed | per doc | msgspec.json.Decoder(type).decode | 123.2 | 3.19 | 1310.4 | 0.763 | 0.926 | 0.940 | 1.81× faster |
| write | corpus | json.dumps | 154.6 | 2.55 | 1640.8 | 0.609 | 0.611 | 0.617 | baseline |
| write | corpus | orjson.dumps | 1111.0 | 0.35 | 11788.3 | 0.085 | 0.085 | 0.088 | 7.2× faster |
| write | corpus | haus.canonical (each, a stream) | 184.5 | 1.89 | 2213.2 | 0.452 | 0.453 | 0.456 | 1.35× faster |
| write | per doc | json.dumps | 90.2 | 4.36 | 959.0 | 1.043 | 1.049 | 1.051 | baseline |
| write | per doc | orjson.dumps | 870.1 | 0.45 | 9255.5 | 0.108 | 0.110 | 0.110 | 9.7× faster |
| write | per doc | haus.canonical | 182.6 | 1.90 | 2203.6 | 0.454 | 0.457 | 0.460 | 2.3× faster |
| write | per doc | SchemaType.canonical (typed) | 10.6 | 32.60 | 128.3 | 7.792 | 7.816 | 7.858 | 7.5× slower |
| write | per doc | pydantic TypeAdapter.dump_json (typed) | 50.0 | 7.85 | 533.1 | 1.876 | 1.894 | 1.909 | 1.80× slower |
| write | per doc | msgspec.json.Encoder.encode (typed) | 689.7 | 0.57 | 7345.6 | 0.136 | 0.137 | 0.138 | 7.7× faster |

haus typed against JSON with the same schema (Python): the validators and the writer are built from the JSON Schema convert derives from the haus schema (`corpus/<source>.schema.json`). Before timing, every validator accepted every document and rejected 5 mutated (type), 5 mutated (missing); the typed haus write writes other text than the document (members in the schema's order, members it doesn't list dropped) for 4 documents, pydantic or msgspec writes other text than the document for 230. orjson 3.13.0, pydantic 2.14.3, msgspec 0.22.0.

| Task | Input | haus | JSON | JSON MB/s | haus MB/s | haus vs JSON |
|---|---|---|---|---:|---:|---:|
| typed (parse + check) | corpus | haus.parse_all + SchemaType.decode | json.loads | 86.1 | 23.0 | 3.3× slower |
| typed (parse + check) | corpus | haus.parse_all + SchemaType.decode | orjson.loads | 123.5 | 23.0 | 4.8× slower |
| typed (parse + check) | per doc | SchemaType.parse | json.loads | 68.1 | 42.3 | 1.42× slower |
| typed (parse + check) | per doc | SchemaType.parse | orjson.loads | 129.3 | 42.3 | 2.7× slower |
| typed (parse + check) | per doc | SchemaType.parse | pydantic TypeAdapter.validate_json (strict) | 24.1 | 42.3 | 1.99× faster |
| typed (parse + check) | per doc | SchemaType.parse | msgspec.json.Decoder(type).decode | 123.2 | 42.3 | 2.6× slower |
| typed write | per doc | SchemaType.canonical (typed) | json.dumps | 90.2 | 10.6 | 7.5× slower |
| typed write | per doc | SchemaType.canonical (typed) | orjson.dumps | 870.1 | 10.6 | 72.1× slower |
| typed write | per doc | SchemaType.canonical (typed) | pydantic TypeAdapter.dump_json (typed) | 50.0 | 10.6 | 4.2× slower |
| typed write | per doc | SchemaType.canonical (typed) | msgspec.json.Encoder.encode (typed) | 689.7 | 10.6 | 57.2× slower |

### JVM

AMD EPYC-Milan Processor (4 cores, 15 GB), linux 6.8.0-155-generic x64, java 25.0.5.1+2-LTS (OpenJDK 64-Bit Server VM, Eclipse Adoptium), GC between tasks: yes. JMH 1.37 (average time; 1 round, a fork per task and round), 3000 ms per task after 2000 ms warm-up.
p75 and p99 are over the samples (each the mean of one JMH iteration, of every round); bytes allocated are JMH's gc profiler's (gc.alloc.rate.norm), the number of allocations isn't counted. Jackson's `JsonNode` tree wrote 0 documents back as another document (floating-point numbers as double).

| Task | Input | Implementation | MB/s | µs / doc | ops/s | mean ms | p75 ms | p99 ms | KB allocated / doc | vs JSON |
|---|---|---|---:|---:|---:|---:|---:|---:|---:|---|
| parse | corpus | ObjectMapper.readTree (JsonNode) | 311.8 | 1.26 | 3308.7 | 0.302 | 0.316 | 0.344 | 3.3 | baseline |
| parse | corpus | Haus.parseAll | 311.1 | 1.12 | 3732.3 | 0.268 | 0.279 | 0.304 | 2.9 | 1.13× faster |
| parse | per doc | ObjectMapper.readTree (JsonNode) | 311.4 | 1.26 | 3312.9 | 0.302 | 0.299 | 0.327 | 4.3 | baseline |
| parse | per doc | Haus.parse | 323.4 | 1.07 | 3902.8 | 0.256 | 0.251 | 0.298 | 3.3 | 1.18× faster |
| typed | corpus | Haus.parseAll + SchemaType.decode | 190.0 | 1.84 | 2279.7 | 0.439 | 0.443 | 0.473 | 3.2 | 1.45× slower |
| typed | per doc | Haus.parse + SchemaType.decode | 198.7 | 1.74 | 2397.9 | 0.417 | 0.426 | 0.461 | 3.7 | 1.38× slower |
| write | corpus | ObjectMapper.writeValueAsString | 445.3 | 0.89 | 4724.8 | 0.212 | 0.212 | 0.221 | 1.3 | baseline |
| write | corpus | Haus.writeAll (minimised, a stream) | 460.7 | 0.76 | 5526.9 | 0.181 | 0.185 | 0.190 | 1.5 | 1.17× faster |
| write | per doc | ObjectMapper.writeValueAsString | 479.2 | 0.82 | 5097.2 | 0.196 | 0.198 | 0.205 | 1.1 | baseline |
| write | per doc | Haus.write (minimised) | 410.4 | 0.85 | 4938.0 | 0.203 | 0.206 | 0.219 | 1.7 | ≈ equal |
| write | per doc | Haus.write (compact) | 457.4 | 0.86 | 4839.1 | 0.207 | 0.211 | 0.225 | 1.9 | 1.05× slower |
| write | per doc | SchemaType.encode + Haus.write (minimised) (typed) | 238.7 | 1.45 | 2876.2 | 0.348 | 0.352 | 0.365 | 2.1 | 1.77× slower |
| write | per doc | ObjectMapper.writeValueAsString (members sorted) | 335.6 | 1.17 | 3570.0 | 0.280 | 0.290 | 0.321 | 2.7 | 1.43× slower |
| write | per doc | Haus.canonical | 368.3 | 0.94 | 4444.1 | 0.225 | 0.230 | 0.245 | 2.2 | 1.15× slower |

### Zig

unknown (4 cores, 0 GB), linux 6.8.0-155-generic x64, zig 0.17.1 (fast). own timer (std.Io awake clock): warm-up, then equal batches, 3000 ms per task after 1000 ms warm-up.
p75 and p99 are over the samples (each the mean of a batch of calls). gh-archive is not measured (personal data). std.json's `Value` wrote 0 documents back as another document (numbers as i64 or f64).

| Task | Input | Implementation | MB/s | µs / doc | ops/s | mean ms | p75 ms | p99 ms | vs JSON |
|---|---|---|---:|---:|---:|---:|---:|---:|---|
| parse | corpus | std.json.parseFromSlice (Value) | 84.0 | 4.69 | 891.5 | 1.122 | 1.128 | 1.146 | baseline |
| parse | corpus | haus.parseAll | 142.1 | 2.45 | 1704.6 | 0.587 | 0.589 | 0.596 | 1.91× faster |
| parse | per doc | std.json.parseFromSlice (Value) | 160.2 | 2.45 | 1704.6 | 0.587 | 0.590 | 0.597 | baseline |
| parse | per doc | haus.parse | 213.0 | 1.63 | 2570.1 | 0.389 | 0.390 | 0.396 | 1.51× faster |
| typed | corpus | haus.parseAll + decoding.decode | 32.1 | 10.88 | 384.7 | 2.599 | 2.613 | 2.646 | 2.3× slower |
| typed | per doc | decoding.decodeText (parse + decode) | 106.9 | 3.24 | 1289.8 | 0.775 | 0.779 | 0.787 | 1.32× slower |
| write | corpus | std.json.Stringify.valueAlloc | 327.0 | 1.21 | 3469.8 | 0.288 | 0.290 | 0.294 | baseline |
| write | corpus | haus.stringifyAll minimised (stream) | 308.4 | 1.13 | 3700.6 | 0.270 | 0.272 | 0.275 | 1.07× faster |
| write | per doc | std.json.Stringify.valueAlloc | 456.7 | 0.86 | 4857.8 | 0.206 | 0.207 | 0.210 | baseline |
| write | per doc | haus.stringify minimised | 438.7 | 0.79 | 5294.1 | 0.189 | 0.190 | 0.191 | 1.09× faster |
| write | per doc | haus.stringify compact | 479.8 | 0.82 | 5089.0 | 0.197 | 0.197 | 0.199 | ≈ equal |
| write | per doc | decoding.encode + haus.stringify minimised (typed) | 101.4 | 3.42 | 1224.8 | 0.816 | 0.821 | 0.830 | 4.0× slower |

# haus vs JSON: geojson

Source: https://github.com/nvkelso/natural-earth-vector @ `ca96624a56bd`, `geojson/ne_110m_admin_0_countries.geojson` (Public domain (Natural Earth); schema MIT). Category: Geo.
177 features; 177 documents (skipped: none).
Round trip: **177 documents measured**, 0 excluded (they don't match the source's own schema).

Schema (`geojson.schema.haus`), types reachable from the documents:

| Type | Count |
|---|---:|
| array | 45 |
| float | 26 |
| maybe | 2 |
| variant | 2 |
| any | 2 |
| record | 1 |
| map | 1 |
| enum | 1 |

Unions reachable from the documents (oneOf/anyOf, each converted once): 2 closed variants (0 by an OpenAPI discriminator, 2 by a const property, 0 by required keys), 1 `Any` (1 of non-records, 0 mixing records and other types, 0 of records not told apart by keys, 0 of records whose tags collide). In the whole schema (every named type converted): 0 closed variants (0 by an OpenAPI discriminator, 0 by a const property, 0 by required keys), 0 `Any` (no discriminator: 0 oneOf, 0 anyOf).

Converter decisions: enum: 14; Any: union of non-records (string | number, …): 1; Map Any (free-form object): 1; Maybe: 2; record: 14; variant (const discriminator): 2. Members kept that the schema doesn't list: 0.

## Size (bytes, UTF-8)

| Comparison | haus | JSON | total | median | geomean | docs where haus is larger |
|---|---:|---:|---:|---:|---:|---:|
| haus minimised / JSON minified (idiomatic, enums as tags) | 835533 | 838365 | 0.997 (−0.3%) | 0.996 | 0.996 | 0% |
| haus compact / JSON minified | 919322 | 838365 | 1.097 (+9.7%) | 1.098 | 1.097 | 100% |
| haus pretty / JSON pretty (2 spaces) | 1595761 | 1497730 | 1.065 (+6.5%) | 1.051 | 1.052 | 100% |
| haus minimised, enums as strings / JSON minified | 835887 | 838365 | 0.997 (−0.3%) | 0.997 | 0.997 | 0% |
| haus pretty, enums as strings / JSON pretty | 1596115 | 1497730 | 1.066 (+6.6%) | 1.051 | 1.052 | 100% |
| plain haus minimised (no schema) / JSON minified | 835533 | 838365 | 0.997 (−0.3%) | 0.996 | 0.996 | 0% |
| plain haus pretty (no schema) / JSON pretty | 1506866 | 1497730 | 1.006 (+0.6%) | 1.004 | 1.004 | 93% |
| typed haus / plain haus, minimised (what the schema's types cost or save) | 835533 | 835533 | 1.000 (+0.0%) | 1.000 | 1.000 | 0% |

## The documents as one stream

All documents as one file: JSON Lines (minified JSON, one per line) against a haus stream (minimised, every item followed by `,` and a line feed; spec §6, §11).

| Measure | haus stream | plain haus stream | JSON Lines | haus / JSON | plain / JSON |
|---|---:|---:|---:|---:|---:|
| bytes | 835887 | 835887 | 838542 | 0.997 (−0.3%) | 0.997 (−0.3%) |

## Speed

Each language's own benchmark, on the same documents (the files convert exports to `corpus/`): parse (text → the binding's generic value), typed (parse and decode with the document's schema; in TypeScript also JSON.parse + a validator of the same schema, in Go also encoding/json and goccy/go-json into Go types generated from it, in Python pydantic and msgspec models of it), write (value → text; in TypeScript also typed: fast-json-stringify, h.stringify; in Go typed: the Go types, Type.Format; in Python typed: pydantic, msgspec, SchemaType.canonical; on the JVM typed: SchemaType.encode + Haus.write, and the canonical form beside Jackson writing members sorted; in Zig typed: decoding.encode + stringify). MB/s is against each format's own bytes; "vs JSON" says how much faster or slower haus is than the language's plain JSON task of the same input (its parse for parse and typed, its write for write: JSON.parse and JSON.stringify, serde_json, encoding/json into and from `any`, json.loads and json.dumps, Jackson, std.json into and from `std.json.Value`), "≈ equal" within 5%.

haus in each language (MB/s of haus text; faster or slower than the language's JSON task of the same input):

| Task | Input | TypeScript MB/s | TypeScript vs JSON | Rust MB/s | Rust vs JSON | Go MB/s | Go vs JSON | Python MB/s | Python vs JSON | JVM MB/s | JVM vs JSON | Zig MB/s | Zig vs JSON |
|---|---|---:|---:|---:|---|---:|---:|---:|---:|---:|---|---:|---:|
| parse | corpus | 60.9 | 3.0× slower | 103.7 | ≈ equal | 133.2 | 2.5× faster | 41.2 | 2.4× slower | 239.8 | 1.12× faster | 121.3 | 2.0× faster |
| parse | per doc | 66.0 | 2.7× slower | 111.5 | 1.26× slower | 126.2 | 2.3× faster | 39.9 | 1.79× slower | 233.2 | 1.09× faster | 161.1 | 2.8× faster |
| typed | corpus | 42.1 | 4.3× slower | 51.1 | 2.1× slower | 97.2 | 1.80× faster | 26.6 | 3.7× slower | 140.9 | 1.52× slower | 71.0 | 1.17× faster |
| typed | per doc | 70.8 | 2.5× slower | 53.8 | 2.6× slower | 104.8 | 1.93× faster | 47.6 | 1.50× slower | 157.4 | 1.36× slower | 46.1 | 1.23× slower |
| write minimised | corpus | 72.7 | 3.4× slower | 732.5 | 1.49× faster | 697.3 | 6.4× faster |  |  | 440.3 | 1.80× faster | 144.1 | 1.49× slower |
| write minimised | per doc | 105.5 | 2.2× slower | 826.2 | 1.67× faster | 644.4 | 6.0× faster |  |  | 359.3 | 1.22× faster | 166.9 | 1.70× slower |
| write compact | per doc | 134.4 | 1.92× slower | 940.6 | 1.73× faster | 722.7 | 6.2× faster |  |  | 323.9 | ≈ equal | 182.1 | 1.72× slower |
| write canonical | corpus |  |  |  |  |  |  | 127.7 | 1.37× faster |  |  |  |  |
| write canonical | per doc |  |  |  |  |  |  | 154.0 | 1.75× faster | 144.7 | 2.0× slower |  |  |

### TypeScript

AMD EPYC-Milan Processor (4 cores, 15 GB), linux 6.8.0-155-generic x64, node 26.13.1, GC between tasks: yes. tinybench 6.2.3, 2000 ms per task after 500 ms warm-up.
JSON.parse → JSON.stringify changed the text of 0 documents (numbers a JS number can't hold exactly).

| Task | Input | Implementation | MB/s | µs / doc | ops/s | mean ms | p75 ms | p99 ms | vs JSON |
|---|---|---|---:|---:|---:|---:|---:|---:|---|
| parse | corpus | JSON.parse | 180.3 | 26.28 | 216.0 | 4.651 | 4.595 | 5.862 | baseline |
| parse | corpus | haus parseAll | 60.9 | 77.56 | 81.2 | 13.729 | 16.332 | 37.329 | 3.0× slower |
| parse | per doc | JSON.parse | 175.7 | 26.96 | 209.9 | 4.773 | 4.774 | 5.387 | baseline |
| parse | per doc | haus parse | 66.0 | 71.50 | 86.6 | 12.655 | 14.444 | 34.405 | 2.7× slower |
| typed | corpus | JSON.parse + Zod | 70.4 | 67.32 | 84.6 | 11.915 | 12.484 | 16.003 | 2.6× slower |
| typed | corpus | JSON.parse + Ajv | 156.1 | 30.35 | 187.1 | 5.372 | 5.362 | 6.708 | 1.15× slower |
| typed | corpus | JSON.parse + TypeBox | 163.0 | 29.06 | 195.6 | 5.143 | 5.069 | 6.509 | 1.11× slower |
| typed | corpus | haus parseAll + decode | 42.1 | 112.05 | 51.6 | 19.834 | 19.681 | 43.286 | 4.3× slower |
| typed | per doc | JSON.parse + Zod | 76.9 | 61.61 | 91.9 | 10.904 | 11.006 | 13.652 | 2.3× slower |
| typed | per doc | JSON.parse + Ajv | 151.0 | 31.37 | 180.3 | 5.553 | 5.556 | 6.163 | 1.16× slower |
| typed | per doc | JSON.parse + TypeBox | 160.1 | 29.58 | 192.0 | 5.235 | 5.181 | 7.344 | 1.10× slower |
| typed | per doc | haus parse + decode (h.parse) | 70.8 | 66.64 | 100.2 | 11.795 | 15.131 | 31.603 | 2.5× slower |
| write | corpus | JSON.stringify | 248.4 | 19.07 | 297.7 | 3.376 | 3.389 | 4.513 | baseline |
| write | corpus | fast-json-stringify | 89.7 | 52.81 | 128.1 | 9.347 | 14.466 | 18.927 | 2.8× slower |
| write | corpus | haus format minimised | 72.7 | 64.94 | 96.9 | 11.495 | 10.622 | 27.159 | 3.4× slower |
| write | corpus | haus h.stringify minimised (typed) | 40.6 | 116.37 | 49.9 | 20.598 | 20.301 | 41.651 | 6.1× slower |
| write | per doc | JSON.stringify | 235.7 | 20.09 | 281.8 | 3.557 | 3.559 | 4.209 | baseline |
| write | per doc | fast-json-stringify | 143.0 | 33.12 | 173.8 | 5.863 | 6.018 | 8.860 | 1.65× slower |
| write | per doc | haus stringify minimised | 105.5 | 44.73 | 128.9 | 7.917 | 8.398 | 9.096 | 2.2× slower |
| write | per doc | haus h.stringify minimised (typed) | 96.5 | 48.94 | 119.3 | 8.662 | 8.358 | 25.270 | 2.4× slower |
| write | per doc | haus stringify compact | 134.4 | 38.63 | 150.4 | 6.838 | 7.735 | 8.587 | 1.92× slower |

haus typed against JSON with the same schema (TypeScript): the validators and the writer are built from the JSON Schema convert derives from the haus schema (`corpus/<source>.schema.json`). Before timing, every validator accepted every document and rejected 5 mutated (type), 5 mutated (missing), 5 mutated (enum), 0 mutated (format); the typed haus write writes other text than the document (members in the schema's order, members it doesn't list dropped) for 177 documents, fast-json-stringify writes other text than JSON.stringify for 177. zod 4.6.7, ajv 8.20.0, ajv-formats 3.0.1, typebox 1.4.4, fast-json-stringify 7.3.1.

| Task | Input | haus | JSON | JSON MB/s | haus MB/s | haus vs JSON |
|---|---|---|---|---:|---:|---:|
| typed (parse + check) | corpus | haus parseAll + decode | JSON.parse | 180.3 | 42.1 | 4.3× slower |
| typed (parse + check) | corpus | haus parseAll + decode | JSON.parse + Zod | 70.4 | 42.1 | 1.66× slower |
| typed (parse + check) | corpus | haus parseAll + decode | JSON.parse + Ajv | 156.1 | 42.1 | 3.7× slower |
| typed (parse + check) | corpus | haus parseAll + decode | JSON.parse + TypeBox | 163.0 | 42.1 | 3.9× slower |
| typed (parse + check) | per doc | haus parse + decode (h.parse) | JSON.parse | 175.7 | 70.8 | 2.5× slower |
| typed (parse + check) | per doc | haus parse + decode (h.parse) | JSON.parse + Zod | 76.9 | 70.8 | 1.08× slower |
| typed (parse + check) | per doc | haus parse + decode (h.parse) | JSON.parse + Ajv | 151.0 | 70.8 | 2.1× slower |
| typed (parse + check) | per doc | haus parse + decode (h.parse) | JSON.parse + TypeBox | 160.1 | 70.8 | 2.3× slower |
| typed write | corpus | haus h.stringify minimised (typed) | JSON.stringify | 248.4 | 40.6 | 6.1× slower |
| typed write | corpus | haus h.stringify minimised (typed) | fast-json-stringify | 89.7 | 40.6 | 2.2× slower |
| typed write | per doc | haus h.stringify minimised (typed) | JSON.stringify | 235.7 | 96.5 | 2.4× slower |
| typed write | per doc | haus h.stringify minimised (typed) | fast-json-stringify | 143.0 | 96.5 | 1.48× slower |

### Rust

AMD EPYC-Milan Processor (4 cores, 15 GB), linux 6.8.0-155-generic x64, rustc 1.99.0 (b940084d7 2026-09-28). criterion 0.8.2, 3000 ms per task after 1000 ms warm-up.
p75 and p99 are over criterion's samples (each the mean of a batch of calls). serde_json's `Value` wrote 0 documents back as another document (numbers in another spelling; it also sorts members, which isn't counted).

| Task | Input | Implementation | MB/s | µs / doc | ops/s | mean ms | p75 ms | p99 ms | vs JSON |
|---|---|---|---:|---:|---:|---:|---:|---:|---|
| parse | corpus | serde_json::from_str (Value) | 105.3 | 45.01 | 125.5 | 7.966 | 8.021 | 8.290 | baseline |
| parse | corpus | haus::parse | 103.7 | 45.52 | 124.1 | 8.058 | 8.138 | 8.253 | ≈ equal |
| parse | per doc | serde_json::from_str (Value) | 141.1 | 33.57 | 168.3 | 5.942 | 6.000 | 6.072 | baseline |
| parse | per doc | haus::parse | 111.5 | 42.34 | 133.4 | 7.494 | 7.525 | 7.585 | 1.26× slower |
| typed | corpus | haus::parse + Schema::decode | 51.1 | 92.50 | 61.1 | 16.372 | 16.424 | 16.697 | 2.1× slower |
| typed | per doc | haus::parse + Schema::decode | 53.8 | 87.77 | 64.4 | 15.536 | 15.626 | 15.822 | 2.6× slower |
| write | corpus | serde_json::to_string | 493.1 | 9.61 | 588.1 | 1.701 | 1.947 | 2.255 | baseline |
| write | corpus | haus::to_string_minimised (stream) | 732.5 | 6.45 | 876.3 | 1.141 | 1.164 | 1.220 | 1.49× faster |
| write | per doc | serde_json::to_string | 497.2 | 9.53 | 593.1 | 1.686 | 1.733 | 2.525 | baseline |
| write | per doc | haus::to_string_minimised | 826.2 | 5.71 | 988.8 | 1.011 | 1.019 | 1.080 | 1.67× faster |
| write | per doc | haus::to_string (compact) | 940.6 | 5.52 | 1023.2 | 0.977 | 0.983 | 1.018 | 1.73× faster |

### Go

AMD EPYC-Milan Processor (4 cores, 15 GB), linux 6.8.0-155-generic x64, go1.27.4, GC between tasks: yes. testing.Benchmark (b.Loop), 3000 ms per task after 1000 ms warm-up.
p75 and p99 are over the samples (each the mean of one testing.Benchmark run); allocations are testing's (-benchmem). encoding/json through `any` wrote 0 documents back as another document (numbers as float64; it also sorts members, which isn't counted).

| Task | Input | Implementation | MB/s | µs / doc | ops/s | mean ms | p75 ms | p99 ms | allocs / doc | KB allocated / doc | vs JSON |
|---|---|---|---:|---:|---:|---:|---:|---:|---:|---:|---|
| parse | corpus | encoding/json Unmarshal into any | 54.2 | 87.48 | 64.6 | 15.485 | 15.693 | 16.661 | 964 | 35.5 | baseline |
| parse | corpus | goccy/go-json Unmarshal into any | 212.3 | 22.31 | 253.2 | 3.949 | 4.007 | 4.262 | 664 | 20.3 | 3.9× faster |
| parse | corpus | haus.ParseAll | 133.2 | 35.45 | 159.4 | 6.274 | 6.315 | 6.478 | 443 | 33.6 | 2.5× faster |
| parse | per doc | encoding/json Unmarshal into any | 54.4 | 87.01 | 64.9 | 15.401 | 15.356 | 16.485 | 965 | 35.4 | baseline |
| parse | per doc | goccy/go-json Unmarshal into any | 214.4 | 22.09 | 255.7 | 3.911 | 3.970 | 4.024 | 665 | 20.2 | 3.9× faster |
| parse | per doc | haus.Parse | 126.2 | 37.42 | 151.0 | 6.622 | 6.675 | 6.896 | 445 | 33.9 | 2.3× faster |
| typed | corpus | haus.ParseAll + Type.Decode | 97.2 | 48.61 | 116.2 | 8.604 | 8.683 | 8.930 | 445 | 33.7 | 1.80× faster |
| typed | per doc | encoding/json Unmarshal into the Go types | 57.4 | 82.45 | 68.5 | 14.593 | 14.731 | 15.511 | 574 | 29.7 | 1.06× faster |
| typed | per doc | goccy/go-json Unmarshal into the Go types | 188.4 | 25.14 | 224.8 | 4.449 | 4.469 | 4.709 | 474 | 21.4 | 3.5× faster |
| typed | per doc | haus Type.Parse (haus.Parse + Type.Decode) | 104.8 | 45.04 | 125.5 | 7.971 | 8.195 | 8.473 | 447 | 34.0 | 1.93× faster |
| write | corpus | encoding/json Marshal of any | 109.8 | 43.17 | 130.9 | 7.642 | 7.737 | 7.875 | 1 | 5.4 | baseline |
| write | corpus | goccy/go-json Marshal of any | 165.3 | 28.69 | 196.9 | 5.078 | 5.254 | 5.393 | 0 | 4.9 | 1.50× faster |
| write | corpus | haus.FormatValues (minimised, a stream) | 697.3 | 6.77 | 834.3 | 1.199 | 1.226 | 1.277 | 0 | 4.8 | 6.4× faster |
| write | per doc | encoding/json Marshal of any | 107.1 | 44.25 | 127.7 | 7.831 | 7.941 | 8.024 | 12 | 6.0 | baseline |
| write | per doc | goccy/go-json Marshal of any | 168.9 | 28.06 | 201.4 | 4.966 | 5.239 | 5.536 | 1 | 5.0 | 1.58× faster |
| write | per doc | encoding/json Marshal of the Go types | 81.0 | 58.52 | 96.5 | 10.358 | 10.392 | 10.499 | 303 | 13.2 | 1.32× slower |
| write | per doc | goccy/go-json Marshal of the Go types | 181.8 | 26.07 | 216.7 | 4.614 | 4.659 | 4.721 | 2 | 6.4 | 1.70× faster |
| write | per doc | haus.FormatValue (minimised) | 644.4 | 7.33 | 771.1 | 1.297 | 1.321 | 1.353 | 1 | 5.0 | 6.0× faster |
| write | per doc | haus.FormatValue (compact) | 722.7 | 7.19 | 786.0 | 1.272 | 1.283 | 1.332 | 1 | 5.4 | 6.2× faster |
| write | per doc | haus Type.Format minimised (typed: Type.Encode + FormatValue in one pass) | 224.2 | 21.06 | 268.3 | 3.727 | 3.814 | 3.916 | 3 | 5.1 | 2.1× faster |

haus typed against JSON with the same schema (Go): the Go types (decoded and encoded by encoding/json and by goccy/go-json) are generated from the JSON Schema convert derives from the haus schema (`corpus/<source>.schema.json`). Before timing, every baseline accepted every document and rejected 0 of 5 mutated (enum), 0 of 0 mutated (format), 0 of 5 mutated (missing), 5 of 5 mutated (type); the typed haus write writes other text than the document (members in the schema's order, members it doesn't list dropped) for 0 documents, encoding/json's write of the Go types other text than the document for 177; the typed JSON round trip (decode into the Go types, encode) gives the members the schema lists with the same values, but encoding/json rounds numbers in 0, respells date-times in 0 and drops optional members that are null in 0 documents; goccy/go-json rounds numbers in 0, respells date-times in 0 and drops optional members that are null in 0 documents. encoding/json go1.27.4, goccy/go-json v0.12.0.

| Task | Input | haus | JSON | JSON MB/s | haus MB/s | haus vs JSON |
|---|---|---|---|---:|---:|---:|
| typed (parse + check) | corpus | haus.ParseAll + Type.Decode | encoding/json Unmarshal into any | 54.2 | 97.2 | 1.80× faster |
| typed (parse + check) | corpus | haus.ParseAll + Type.Decode | goccy/go-json Unmarshal into any | 212.3 | 97.2 | 2.2× slower |
| typed (parse + check) | per doc | haus Type.Parse (haus.Parse + Type.Decode) | encoding/json Unmarshal into any | 54.4 | 104.8 | 1.93× faster |
| typed (parse + check) | per doc | haus Type.Parse (haus.Parse + Type.Decode) | goccy/go-json Unmarshal into any | 214.4 | 104.8 | 2.0× slower |
| typed (parse + check) | per doc | haus Type.Parse (haus.Parse + Type.Decode) | encoding/json Unmarshal into the Go types | 57.4 | 104.8 | 1.83× faster |
| typed (parse + check) | per doc | haus Type.Parse (haus.Parse + Type.Decode) | goccy/go-json Unmarshal into the Go types | 188.4 | 104.8 | 1.79× slower |

### Python

AMD EPYC-Milan Processor (4 cores, 15 GB), linux 6.8.0-155-generic x64, CPython 3.14.10, GC between tasks: yes. time.perf_counter_ns (equal batches), 3000 ms per task after 500 ms warm-up.
p75 and p99 are over the samples (each the mean of a batch of calls). The Python binding has no compact or minimised writer yet: haus's write is `haus.canonical` (minimised, keys sorted). json.loads → json.dumps wrote 0 documents back as another document (numbers as float).

| Task | Input | Implementation | MB/s | µs / doc | ops/s | mean ms | p75 ms | p99 ms | vs JSON |
|---|---|---|---:|---:|---:|---:|---:|---:|---|
| parse | corpus | json.loads | 98.9 | 47.90 | 117.9 | 8.479 | 7.981 | 10.828 | baseline |
| parse | corpus | orjson.loads | 213.0 | 22.24 | 254.1 | 3.936 | 4.797 | 5.373 | 2.2× faster |
| parse | corpus | haus.parse_all | 41.2 | 114.51 | 49.3 | 20.269 | 20.872 | 21.312 | 2.4× slower |
| parse | per doc | json.loads | 71.5 | 66.20 | 85.3 | 11.718 | 11.433 | 14.289 | baseline |
| parse | per doc | orjson.loads | 129.5 | 36.58 | 154.5 | 6.474 | 6.384 | 7.752 | 1.81× faster |
| parse | per doc | haus.parse | 39.9 | 118.20 | 47.8 | 20.922 | 20.782 | 25.056 | 1.79× slower |
| typed | corpus | haus.parse_all + SchemaType.decode | 26.6 | 177.70 | 31.8 | 31.454 | 31.223 | 37.610 | 3.7× slower |
| typed | per doc | SchemaType.parse | 47.6 | 99.19 | 57.0 | 17.556 | 19.701 | 21.516 | 1.50× slower |
| typed | per doc | pydantic TypeAdapter.validate_json (strict) | 88.5 | 53.49 | 105.6 | 9.468 | 10.579 | 11.356 | 1.24× faster |
| typed | per doc | msgspec.json.Decoder(type).decode | 126.9 | 37.32 | 151.4 | 6.605 | 6.823 | 6.846 | 1.77× faster |
| write | corpus | json.dumps | 93.3 | 50.79 | 111.2 | 8.989 | 9.062 | 9.088 | baseline |
| write | corpus | orjson.dumps | 863.5 | 5.49 | 1029.8 | 0.971 | 0.979 | 0.983 | 9.3× faster |
| write | corpus | haus.canonical (each, a stream) | 127.7 | 36.98 | 152.8 | 6.545 | 7.899 | 8.760 | 1.37× faster |
| write | per doc | json.dumps | 88.3 | 53.65 | 105.3 | 9.495 | 9.606 | 9.718 | baseline |
| write | per doc | orjson.dumps | 826.8 | 5.73 | 986.2 | 1.014 | 1.021 | 1.030 | 9.4× faster |
| write | per doc | haus.canonical | 154.0 | 30.65 | 184.3 | 5.425 | 5.892 | 6.043 | 1.75× faster |
| write | per doc | SchemaType.canonical (typed) | 11.5 | 410.88 | 13.8 | 72.726 | 72.934 | 73.389 | 7.7× slower |
| write | per doc | pydantic TypeAdapter.dump_json (typed) | 227.0 | 20.87 | 270.7 | 3.694 | 3.728 | 3.735 | 2.6× faster |
| write | per doc | msgspec.json.Encoder.encode (typed) | 517.2 | 9.16 | 616.8 | 1.621 | 1.630 | 1.633 | 5.9× faster |

haus typed against JSON with the same schema (Python): the validators and the writer are built from the JSON Schema convert derives from the haus schema (`corpus/<source>.schema.json`). Before timing, every validator accepted every document and rejected 5 mutated (type), 5 mutated (missing), 5 mutated (enum); the typed haus write writes other text than the document (members in the schema's order, members it doesn't list dropped) for 0 documents, pydantic or msgspec writes other text than the document for 177. orjson 3.13.0, pydantic 2.14.3, msgspec 0.22.0.

| Task | Input | haus | JSON | JSON MB/s | haus MB/s | haus vs JSON |
|---|---|---|---|---:|---:|---:|
| typed (parse + check) | corpus | haus.parse_all + SchemaType.decode | json.loads | 98.9 | 26.6 | 3.7× slower |
| typed (parse + check) | corpus | haus.parse_all + SchemaType.decode | orjson.loads | 213.0 | 26.6 | 8.0× slower |
| typed (parse + check) | per doc | SchemaType.parse | json.loads | 71.5 | 47.6 | 1.50× slower |
| typed (parse + check) | per doc | SchemaType.parse | orjson.loads | 129.5 | 47.6 | 2.7× slower |
| typed (parse + check) | per doc | SchemaType.parse | pydantic TypeAdapter.validate_json (strict) | 88.5 | 47.6 | 1.85× slower |
| typed (parse + check) | per doc | SchemaType.parse | msgspec.json.Decoder(type).decode | 126.9 | 47.6 | 2.7× slower |
| typed write | per doc | SchemaType.canonical (typed) | json.dumps | 88.3 | 11.5 | 7.7× slower |
| typed write | per doc | SchemaType.canonical (typed) | orjson.dumps | 826.8 | 11.5 | 71.7× slower |
| typed write | per doc | SchemaType.canonical (typed) | pydantic TypeAdapter.dump_json (typed) | 227.0 | 11.5 | 19.7× slower |
| typed write | per doc | SchemaType.canonical (typed) | msgspec.json.Encoder.encode (typed) | 517.2 | 11.5 | 44.9× slower |

### JVM

AMD EPYC-Milan Processor (4 cores, 15 GB), linux 6.8.0-155-generic x64, java 25.0.5.1+2-LTS (OpenJDK 64-Bit Server VM, Eclipse Adoptium), GC between tasks: yes. JMH 1.37 (average time; 1 round, a fork per task and round), 3000 ms per task after 2000 ms warm-up.
p75 and p99 are over the samples (each the mean of one JMH iteration, of every round); bytes allocated are JMH's gc profiler's (gc.alloc.rate.norm), the number of allocations isn't counted. Jackson's `JsonNode` tree wrote 1 documents back as another document (floating-point numbers as double).

| Task | Input | Implementation | MB/s | µs / doc | ops/s | mean ms | p75 ms | p99 ms | KB allocated / doc | vs JSON |
|---|---|---|---:|---:|---:|---:|---:|---:|---:|---|
| parse | corpus | ObjectMapper.readTree (JsonNode) | 215.1 | 22.02 | 256.6 | 3.898 | 3.927 | 4.094 | 40.5 | baseline |
| parse | corpus | Haus.parseAll | 239.8 | 19.70 | 286.9 | 3.486 | 3.569 | 3.813 | 45.9 | 1.12× faster |
| parse | per doc | ObjectMapper.readTree (JsonNode) | 214.4 | 22.10 | 255.7 | 3.911 | 3.931 | 4.164 | 41.4 | baseline |
| parse | per doc | Haus.parse | 233.2 | 20.25 | 279.0 | 3.584 | 3.733 | 4.028 | 50.6 | 1.09× faster |
| typed | corpus | Haus.parseAll + SchemaType.decode | 140.9 | 33.52 | 168.5 | 5.934 | 6.063 | 6.639 | 83.0 | 1.52× slower |
| typed | per doc | Haus.parse + SchemaType.decode | 157.4 | 29.99 | 188.4 | 5.309 | 5.211 | 5.923 | 87.7 | 1.36× slower |
| write | corpus | ObjectMapper.writeValueAsString | 245.6 | 19.29 | 292.9 | 3.414 | 3.428 | 3.779 | 42.8 | baseline |
| write | corpus | Haus.writeAll (minimised, a stream) | 440.3 | 10.73 | 526.8 | 1.898 | 1.935 | 2.014 | 35.0 | 1.80× faster |
| write | per doc | ObjectMapper.writeValueAsString | 296.5 | 15.98 | 353.6 | 2.828 | 2.962 | 3.222 | 25.8 | baseline |
| write | per doc | Haus.write (minimised) | 359.3 | 13.14 | 430.0 | 2.326 | 2.605 | 2.679 | 33.5 | 1.22× faster |
| write | per doc | Haus.write (compact) | 323.9 | 16.04 | 352.3 | 2.839 | 2.916 | 3.167 | 38.8 | ≈ equal |
| write | per doc | SchemaType.encode + Haus.write (minimised) (typed) | 172.3 | 27.40 | 206.2 | 4.849 | 5.013 | 5.374 | 70.6 | 1.71× slower |
| write | per doc | ObjectMapper.writeValueAsString (members sorted) | 208.7 | 22.69 | 249.0 | 4.017 | 4.171 | 4.268 | 32.8 | 1.42× slower |
| write | per doc | Haus.canonical | 144.7 | 32.63 | 173.1 | 5.776 | 5.833 | 6.163 | 38.1 | 2.0× slower |

### Zig

unknown (4 cores, 0 GB), linux 6.8.0-155-generic x64, zig 0.17.1 (fast). own timer (std.Io awake clock): warm-up, then equal batches, 3000 ms per task after 1000 ms warm-up.
p75 and p99 are over the samples (each the mean of a batch of calls). gh-archive is not measured (personal data). std.json's `Value` wrote 0 documents back as another document (numbers as i64 or f64).

| Task | Input | Implementation | MB/s | µs / doc | ops/s | mean ms | p75 ms | p99 ms | vs JSON |
|---|---|---|---:|---:|---:|---:|---:|---:|---|
| parse | corpus | std.json.parseFromSlice (Value) | 60.8 | 77.94 | 72.5 | 13.795 | 13.828 | 14.000 | baseline |
| parse | corpus | haus.parseAll | 121.3 | 38.94 | 145.1 | 6.892 | 6.928 | 7.059 | 2.0× faster |
| parse | per doc | std.json.parseFromSlice (Value) | 56.8 | 83.38 | 67.8 | 14.759 | 14.856 | 15.028 | baseline |
| parse | per doc | haus.parse | 161.1 | 29.30 | 192.8 | 5.186 | 5.216 | 5.274 | 2.8× faster |
| typed | corpus | haus.parseAll + decoding.decode | 71.0 | 66.54 | 84.9 | 11.778 | 11.863 | 12.011 | 1.17× faster |
| typed | per doc | decoding.decodeText (parse + decode) | 46.1 | 102.40 | 55.2 | 18.125 | 18.206 | 18.335 | 1.23× slower |
| write | corpus | std.json.Stringify.valueAlloc | 215.0 | 22.03 | 256.4 | 3.900 | 3.925 | 3.966 | baseline |
| write | corpus | haus.stringifyAll minimised (stream) | 144.1 | 32.77 | 172.4 | 5.800 | 5.841 | 5.896 | 1.49× slower |
| write | per doc | std.json.Stringify.valueAlloc | 285.1 | 16.61 | 340.0 | 2.941 | 3.050 | 3.138 | baseline |
| write | per doc | haus.stringify minimised | 166.9 | 28.29 | 199.7 | 5.007 | 5.030 | 5.076 | 1.70× slower |
| write | per doc | haus.stringify compact | 182.1 | 28.52 | 198.1 | 5.048 | 5.065 | 5.120 | 1.72× slower |
| write | per doc | decoding.encode + haus.stringify minimised (typed) | 44.6 | 105.79 | 53.4 | 18.725 | 18.863 | 19.057 | 6.4× slower |

