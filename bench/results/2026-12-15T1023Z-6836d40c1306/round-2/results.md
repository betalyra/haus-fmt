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

| Task | Input | TypeScript MB/s | TypeScript vs JSON | Rust MB/s | Rust vs JSON | Go MB/s | Go vs JSON | Python MB/s | Python vs JSON |
|---|---|---:|---:|---:|---|---:|---:|---:|---:|
| parse | corpus | 102.6 | 3.8× slower | 261.0 | ≈ equal | 257.1 | 2.5× faster | 20.7 | 7.8× slower |
| parse | per doc | 107.5 | 4.3× slower | 248.0 | 1.20× slower | 237.5 | 2.4× faster | 21.7 | 8.2× slower |
| typed | corpus | 67.5 | 5.8× slower | 114.0 | 2.4× slower | 190.9 | 1.87× faster | 15.0 | 10.7× slower |
| typed | per doc | 102.5 | 4.5× slower | 107.0 | 2.8× slower | 182.0 | 1.85× faster | 18.6 | 9.6× slower |
| write minimised | corpus | 176.6 | 2.4× slower | 908.4 | 1.36× slower | 725.3 | 2.9× faster |  |  |
| write minimised | per doc | 247.9 | 3.6× slower | 944.6 | 1.07× slower | 639.6 | 3.6× faster |  |  |
| write compact | per doc | 263.5 | 3.5× slower | 993.0 | 1.07× slower | 677.2 | 3.7× faster |  |  |
| write canonical | corpus |  |  |  |  |  |  | 65.1 | 3.9× slower |
| write canonical | per doc |  |  |  |  |  |  | 68.1 | 2.8× slower |

### TypeScript

AMD EPYC-Milan Processor (4 cores, 15 GB), linux 6.8.0-155-generic x64, node 26.13.1, GC between tasks: yes. tinybench 6.2.3, 2000 ms per task after 500 ms warm-up.
JSON.parse → JSON.stringify changed the text of 6 documents (numbers a JS number can't hold exactly).

| Task | Input | Implementation | MB/s | µs / doc | ops/s | mean ms | p75 ms | p99 ms | vs JSON |
|---|---|---|---:|---:|---:|---:|---:|---:|---|
| parse | corpus | JSON.parse | 403.5 | 3.79 | 497.7 | 2.017 | 2.006 | 2.629 | baseline |
| parse | corpus | haus parseAll | 102.6 | 14.53 | 153.1 | 7.728 | 9.661 | 21.483 | 3.8× slower |
| parse | per doc | JSON.parse | 471.6 | 3.24 | 583.2 | 1.724 | 1.706 | 2.331 | baseline |
| parse | per doc | haus parse | 107.5 | 13.84 | 159.8 | 7.363 | 9.177 | 16.360 | 4.3× slower |
| typed | corpus | JSON.parse + Zod | 123.9 | 12.34 | 156.8 | 6.568 | 6.820 | 11.916 | 3.3× slower |
| typed | corpus | JSON.parse + Ajv | 253.3 | 6.04 | 320.2 | 3.213 | 3.325 | 6.965 | 1.59× slower |
| typed | corpus | JSON.parse + TypeBox | 222.6 | 6.87 | 281.0 | 3.655 | 3.704 | 6.925 | 1.81× slower |
| typed | corpus | haus parseAll + decode | 67.5 | 22.07 | 92.4 | 11.742 | 14.094 | 25.717 | 5.8× slower |
| typed | per doc | JSON.parse + Zod | 140.1 | 10.92 | 174.6 | 5.807 | 6.129 | 8.399 | 3.4× slower |
| typed | per doc | JSON.parse + Ajv | 302.1 | 5.06 | 372.7 | 2.692 | 2.677 | 3.305 | 1.56× slower |
| typed | per doc | JSON.parse + TypeBox | 253.0 | 6.04 | 312.7 | 3.214 | 3.233 | 4.241 | 1.86× slower |
| typed | per doc | haus parse + decode (h.parse) | 102.5 | 14.52 | 141.8 | 7.722 | 7.528 | 21.435 | 4.5× slower |
| write | corpus | JSON.stringify | 430.7 | 3.55 | 532.9 | 1.890 | 1.872 | 2.559 | baseline |
| write | corpus | fast-json-stringify | 230.5 | 6.39 | 329.5 | 3.397 | 4.211 | 7.187 | 1.80× slower |
| write | corpus | haus format minimised | 176.6 | 8.44 | 240.2 | 4.488 | 4.251 | 9.625 | 2.4× slower |
| write | corpus | haus h.stringify minimised (typed) | 197.1 | 7.28 | 269.0 | 3.872 | 3.837 | 7.321 | 2.0× slower |
| write | per doc | JSON.stringify | 913.2 | 1.67 | 1132.2 | 0.891 | 0.888 | 1.482 | baseline |
| write | per doc | fast-json-stringify | 359.3 | 4.09 | 463.5 | 2.178 | 2.150 | 3.216 | 2.4× slower |
| write | per doc | haus stringify minimised | 247.9 | 6.00 | 317.4 | 3.194 | 3.196 | 3.765 | 3.6× slower |
| write | per doc | haus h.stringify minimised (typed) | 212.3 | 6.75 | 283.1 | 3.588 | 3.583 | 5.966 | 4.0× slower |
| write | per doc | haus stringify compact | 263.5 | 5.91 | 321.8 | 3.144 | 3.128 | 3.997 | 3.5× slower |

haus typed against JSON with the same schema (TypeScript): the validators and the writer are built from the JSON Schema convert derives from the haus schema (`corpus/<source>.schema.json`). Before timing, every validator accepted every document and rejected 5 mutated (type), 5 mutated (missing), 5 mutated (enum), 5 mutated (format); the typed haus write writes other text than the document (members in the schema's order, members it doesn't list dropped) for 176 documents, fast-json-stringify writes other text than JSON.stringify for 246. zod 4.6.7, ajv 8.20.0, ajv-formats 3.0.1, typebox 1.4.4, fast-json-stringify 7.3.1.

| Task | Input | haus | JSON | JSON MB/s | haus MB/s | haus vs JSON |
|---|---|---|---|---:|---:|---:|
| typed (parse + check) | corpus | haus parseAll + decode | JSON.parse | 403.5 | 67.5 | 5.8× slower |
| typed (parse + check) | corpus | haus parseAll + decode | JSON.parse + Zod | 123.9 | 67.5 | 1.79× slower |
| typed (parse + check) | corpus | haus parseAll + decode | JSON.parse + Ajv | 253.3 | 67.5 | 3.7× slower |
| typed (parse + check) | corpus | haus parseAll + decode | JSON.parse + TypeBox | 222.6 | 67.5 | 3.2× slower |
| typed (parse + check) | per doc | haus parse + decode (h.parse) | JSON.parse | 471.6 | 102.5 | 4.5× slower |
| typed (parse + check) | per doc | haus parse + decode (h.parse) | JSON.parse + Zod | 140.1 | 102.5 | 1.33× slower |
| typed (parse + check) | per doc | haus parse + decode (h.parse) | JSON.parse + Ajv | 302.1 | 102.5 | 2.9× slower |
| typed (parse + check) | per doc | haus parse + decode (h.parse) | JSON.parse + TypeBox | 253.0 | 102.5 | 2.4× slower |
| typed write | corpus | haus h.stringify minimised (typed) | JSON.stringify | 430.7 | 197.1 | 2.0× slower |
| typed write | corpus | haus h.stringify minimised (typed) | fast-json-stringify | 230.5 | 197.1 | 1.14× slower |
| typed write | per doc | haus h.stringify minimised (typed) | JSON.stringify | 913.2 | 212.3 | 4.0× slower |
| typed write | per doc | haus h.stringify minimised (typed) | fast-json-stringify | 359.3 | 212.3 | 1.65× slower |

### Rust

AMD EPYC-Milan Processor (4 cores, 15 GB), linux 6.8.0-155-generic x64, rustc 1.99.0 (b940084d7 2026-09-28). criterion 0.8.2, 3000 ms per task after 1000 ms warm-up.
p75 and p99 are over criterion's samples (each the mean of a batch of calls). serde_json's `Value` wrote 0 documents back as another document (numbers in another spelling; it also sorts members, which isn't counted).

| Task | Input | Implementation | MB/s | µs / doc | ops/s | mean ms | p75 ms | p99 ms | vs JSON |
|---|---|---|---:|---:|---:|---:|---:|---:|---|
| parse | corpus | serde_json::from_str (Value) | 277.2 | 5.52 | 340.7 | 2.936 | 2.947 | 3.015 | baseline |
| parse | corpus | haus::parse | 261.0 | 5.71 | 329.3 | 3.036 | 3.043 | 3.080 | ≈ equal |
| parse | per doc | serde_json::from_str (Value) | 305.4 | 5.01 | 375.5 | 2.663 | 2.667 | 2.693 | baseline |
| parse | per doc | haus::parse | 248.0 | 6.00 | 313.4 | 3.191 | 3.193 | 3.221 | 1.20× slower |
| typed | corpus | haus::parse + Schema::decode | 114.0 | 13.07 | 143.9 | 6.951 | 6.980 | 7.163 | 2.4× slower |
| typed | per doc | haus::parse + Schema::decode | 107.0 | 13.90 | 135.2 | 7.396 | 7.403 | 7.651 | 2.8× slower |
| write | corpus | serde_json::to_string | 1269.5 | 1.21 | 1559.9 | 0.641 | 0.643 | 0.649 | baseline |
| write | corpus | haus::to_string_minimised (stream) | 908.4 | 1.64 | 1146.0 | 0.873 | 0.876 | 0.880 | 1.36× slower |
| write | per doc | serde_json::to_string | 1041.9 | 1.47 | 1281.1 | 0.781 | 0.785 | 0.793 | baseline |
| write | per doc | haus::to_string_minimised | 944.6 | 1.58 | 1193.3 | 0.838 | 0.841 | 0.846 | 1.07× slower |
| write | per doc | haus::to_string (compact) | 993.0 | 1.57 | 1198.4 | 0.834 | 0.838 | 0.848 | 1.07× slower |

### Go

AMD EPYC-Milan Processor (4 cores, 15 GB), linux 6.8.0-155-generic x64, go1.27.4, GC between tasks: yes. testing.Benchmark (b.Loop), 3000 ms per task after 1000 ms warm-up.
p75 and p99 are over the samples (each the mean of one testing.Benchmark run); allocations are testing's (-benchmem). encoding/json through `any` wrote 6 documents back as another document (numbers as float64; it also sorts members, which isn't counted).

| Task | Input | Implementation | MB/s | µs / doc | ops/s | mean ms | p75 ms | p99 ms | allocs / doc | KB allocated / doc | vs JSON |
|---|---|---|---:|---:|---:|---:|---:|---:|---:|---:|---|
| parse | corpus | encoding/json Unmarshal into any | 104.9 | 14.58 | 128.9 | 7.756 | 8.418 | 8.637 | 116 | 5.7 | baseline |
| parse | corpus | goccy/go-json Unmarshal into any | 341.9 | 4.47 | 420.1 | 2.380 | 2.458 | 2.631 | 95 | 4.4 | 3.3× faster |
| parse | corpus | haus.ParseAll | 257.1 | 5.79 | 324.4 | 3.082 | 3.164 | 3.508 | 50 | 5.3 | 2.5× faster |
| parse | per doc | encoding/json Unmarshal into any | 100.9 | 15.16 | 124.0 | 8.062 | 8.287 | 9.952 | 117 | 5.7 | baseline |
| parse | per doc | goccy/go-json Unmarshal into any | 334.7 | 4.57 | 411.5 | 2.430 | 2.493 | 2.645 | 96 | 4.4 | 3.3× faster |
| parse | per doc | haus.Parse | 237.5 | 6.27 | 300.0 | 3.333 | 3.475 | 3.752 | 52 | 5.4 | 2.4× faster |
| typed | corpus | haus.ParseAll + Type.Decode | 190.9 | 7.81 | 240.8 | 4.152 | 4.280 | 4.541 | 52 | 5.6 | 1.87× faster |
| typed | per doc | encoding/json Unmarshal into the Go types | 175.5 | 8.71 | 215.8 | 4.635 | 4.859 | 5.090 | 37 | 2.4 | 1.74× faster |
| typed | per doc | goccy/go-json Unmarshal into the Go types | 342.7 | 4.46 | 421.4 | 2.373 | 2.497 | 2.706 | 42 | 2.9 | 3.4× faster |
| typed | per doc | haus Type.Parse (haus.Parse + Type.Decode) | 182.0 | 8.18 | 229.9 | 4.350 | 4.484 | 4.939 | 53 | 5.7 | 1.85× faster |
| write | corpus | encoding/json Marshal of any | 259.4 | 5.90 | 318.6 | 3.139 | 3.352 | 3.478 | 1 | 1.7 | baseline |
| write | corpus | goccy/go-json Marshal of any | 426.7 | 3.59 | 524.0 | 1.908 | 2.003 | 2.273 | 0 | 1.6 | 1.65× faster |
| write | corpus | haus.FormatValues (minimised, a stream) | 725.3 | 2.05 | 915.1 | 1.093 | 1.162 | 1.176 | 0 | 1.5 | 2.9× faster |
| write | per doc | encoding/json Marshal of any | 181.4 | 8.43 | 222.9 | 4.486 | 4.680 | 5.408 | 21 | 4.3 | baseline |
| write | per doc | goccy/go-json Marshal of any | 407.9 | 3.75 | 501.3 | 1.995 | 2.100 | 2.192 | 1 | 1.6 | 2.2× faster |
| write | per doc | encoding/json Marshal of the Go types | 262.1 | 5.60 | 335.8 | 2.978 | 3.025 | 3.507 | 5 | 3.8 | 1.51× faster |
| write | per doc | goccy/go-json Marshal of the Go types | 609.5 | 2.41 | 780.9 | 1.281 | 1.365 | 1.449 | 1 | 1.5 | 3.5× faster |
| write | per doc | haus.FormatValue (minimised) | 639.6 | 2.33 | 807.4 | 1.238 | 1.290 | 1.443 | 1 | 1.5 | 3.6× faster |
| write | per doc | haus.FormatValue (compact) | 677.2 | 2.30 | 816.8 | 1.224 | 1.283 | 1.332 | 1 | 1.6 | 3.7× faster |
| write | per doc | haus Type.Format minimised (typed: Type.Encode + FormatValue in one pass) | 427.3 | 3.35 | 560.4 | 1.784 | 1.901 | 2.024 | 2 | 1.6 | 2.5× faster |

haus typed against JSON with the same schema (Go): the Go types (decoded and encoded by encoding/json and by goccy/go-json) are generated from the JSON Schema convert derives from the haus schema (`corpus/<source>.schema.json`). Before timing, every baseline accepted every document and rejected 0 of 5 mutated (enum), 5 of 5 mutated (format), 0 of 5 mutated (missing), 5 of 5 mutated (type); the typed haus write writes other text than the document (members in the schema's order, members it doesn't list dropped) for 35 documents, encoding/json's write of the Go types other text than the document for 244; the typed JSON round trip (decode into the Go types, encode) gives the members the schema lists with the same values, but encoding/json rounds numbers in 0, respells date-times in 4 and drops optional members that are null in 54 documents; goccy/go-json rounds numbers in 0, respells date-times in 4 and drops optional members that are null in 54 documents. encoding/json go1.27.4, goccy/go-json v0.12.0.

| Task | Input | haus | JSON | JSON MB/s | haus MB/s | haus vs JSON |
|---|---|---|---|---:|---:|---:|
| typed (parse + check) | corpus | haus.ParseAll + Type.Decode | encoding/json Unmarshal into any | 104.9 | 190.9 | 1.87× faster |
| typed (parse + check) | corpus | haus.ParseAll + Type.Decode | goccy/go-json Unmarshal into any | 341.9 | 190.9 | 1.74× slower |
| typed (parse + check) | per doc | haus Type.Parse (haus.Parse + Type.Decode) | encoding/json Unmarshal into any | 100.9 | 182.0 | 1.85× faster |
| typed (parse + check) | per doc | haus Type.Parse (haus.Parse + Type.Decode) | goccy/go-json Unmarshal into any | 334.7 | 182.0 | 1.79× slower |
| typed (parse + check) | per doc | haus Type.Parse (haus.Parse + Type.Decode) | encoding/json Unmarshal into the Go types | 175.5 | 182.0 | 1.07× faster |
| typed (parse + check) | per doc | haus Type.Parse (haus.Parse + Type.Decode) | goccy/go-json Unmarshal into the Go types | 342.7 | 182.0 | 1.83× slower |

### Python

AMD EPYC-Milan Processor (4 cores, 15 GB), linux 6.8.0-155-generic x64, CPython 3.14.10, GC between tasks: yes. time.perf_counter_ns (equal batches), 3000 ms per task after 500 ms warm-up.
p75 and p99 are over the samples (each the mean of a batch of calls). The Python binding has no compact or minimised writer yet: haus's write is `haus.canonical` (minimised, keys sorted). json.loads → json.dumps wrote 0 documents back as another document (numbers as float).

| Task | Input | Implementation | MB/s | µs / doc | ops/s | mean ms | p75 ms | p99 ms | vs JSON |
|---|---|---|---:|---:|---:|---:|---:|---:|---|
| parse | corpus | json.loads | 164.8 | 9.28 | 202.5 | 4.939 | 4.810 | 6.177 | baseline |
| parse | corpus | orjson.loads | 356.1 | 4.30 | 437.6 | 2.285 | 2.688 | 2.954 | 2.2× faster |
| parse | corpus | haus.parse_all | 20.7 | 72.06 | 26.1 | 38.334 | 40.083 | 41.468 | 7.8× slower |
| parse | per doc | json.loads | 183.9 | 8.31 | 226.1 | 4.423 | 4.314 | 5.659 | baseline |
| parse | per doc | orjson.loads | 357.4 | 4.28 | 439.4 | 2.276 | 2.112 | 2.961 | 1.94× faster |
| parse | per doc | haus.parse | 21.7 | 68.58 | 27.4 | 36.485 | 38.144 | 39.895 | 8.2× slower |
| typed | corpus | haus.parse_all + SchemaType.decode | 15.0 | 99.38 | 18.9 | 52.868 | 57.957 | 59.979 | 10.7× slower |
| typed | per doc | SchemaType.parse | 18.6 | 79.97 | 23.5 | 42.542 | 42.091 | 50.089 | 9.6× slower |
| typed | per doc | pydantic TypeAdapter.validate_json (strict) | 141.5 | 10.80 | 174.0 | 5.748 | 6.622 | 6.791 | 1.30× slower |
| typed | per doc | msgspec.json.Decoder(type).decode | 433.5 | 3.53 | 533.0 | 1.876 | 1.812 | 2.428 | 2.4× faster |
| write | corpus | json.dumps | 258.0 | 5.93 | 317.0 | 3.154 | 3.175 | 3.181 | baseline |
| write | corpus | orjson.dumps | 2220.6 | 0.69 | 2728.6 | 0.366 | 0.368 | 0.372 | 8.6× faster |
| write | corpus | haus.canonical (each, a stream) | 65.1 | 22.89 | 82.1 | 12.176 | 12.271 | 12.455 | 3.9× slower |
| write | per doc | json.dumps | 195.0 | 7.84 | 239.8 | 4.171 | 4.198 | 4.216 | baseline |
| write | per doc | orjson.dumps | 1823.3 | 0.84 | 2241.9 | 0.446 | 0.449 | 0.452 | 9.4× faster |
| write | per doc | haus.canonical | 68.1 | 21.85 | 86.0 | 11.626 | 11.713 | 11.864 | 2.8× slower |
| write | per doc | SchemaType.canonical (typed) | 23.9 | 59.90 | 31.4 | 31.868 | 31.922 | 32.046 | 7.6× slower |
| write | per doc | pydantic TypeAdapter.dump_json (typed) | 289.8 | 5.08 | 370.3 | 2.700 | 2.704 | 2.723 | 1.54× faster |
| write | per doc | msgspec.json.Encoder.encode (typed) | 1030.7 | 1.43 | 1317.3 | 0.759 | 0.761 | 0.763 | 5.5× faster |

haus typed against JSON with the same schema (Python): the validators and the writer are built from the JSON Schema convert derives from the haus schema (`corpus/<source>.schema.json`). Before timing, every validator accepted every document and rejected 5 mutated (type), 5 mutated (missing), 5 mutated (enum), 5 mutated (format); the typed haus write writes other text than the document (members in the schema's order, members it doesn't list dropped) for 35 documents, pydantic or msgspec writes other text than the document for 190. orjson 3.13.0, pydantic 2.14.3, msgspec 0.22.0.

| Task | Input | haus | JSON | JSON MB/s | haus MB/s | haus vs JSON |
|---|---|---|---|---:|---:|---:|
| typed (parse + check) | corpus | haus.parse_all + SchemaType.decode | json.loads | 164.8 | 15.0 | 10.7× slower |
| typed (parse + check) | corpus | haus.parse_all + SchemaType.decode | orjson.loads | 356.1 | 15.0 | 23.1× slower |
| typed (parse + check) | per doc | SchemaType.parse | json.loads | 183.9 | 18.6 | 9.6× slower |
| typed (parse + check) | per doc | SchemaType.parse | orjson.loads | 357.4 | 18.6 | 18.7× slower |
| typed (parse + check) | per doc | SchemaType.parse | pydantic TypeAdapter.validate_json (strict) | 141.5 | 18.6 | 7.4× slower |
| typed (parse + check) | per doc | SchemaType.parse | msgspec.json.Decoder(type).decode | 433.5 | 18.6 | 22.7× slower |
| typed write | per doc | SchemaType.canonical (typed) | json.dumps | 195.0 | 23.9 | 7.6× slower |
| typed write | per doc | SchemaType.canonical (typed) | orjson.dumps | 1823.3 | 23.9 | 71.4× slower |
| typed write | per doc | SchemaType.canonical (typed) | pydantic TypeAdapter.dump_json (typed) | 289.8 | 23.9 | 11.8× slower |
| typed write | per doc | SchemaType.canonical (typed) | msgspec.json.Encoder.encode (typed) | 1030.7 | 23.9 | 42.0× slower |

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

| Task | Input | TypeScript MB/s | TypeScript vs JSON | Rust MB/s | Rust vs JSON | Go MB/s | Go vs JSON | Python MB/s | Python vs JSON |
|---|---|---:|---:|---:|---:|---:|---:|---:|---:|
| parse | corpus | 53.4 | 3.4× slower | 107.7 | 1.10× slower | 144.1 | 3.5× faster | 7.8 | 10.8× slower |
| parse | per doc | 54.8 | 3.1× slower | 126.2 | 1.27× slower | 126.4 | 3.2× faster | 7.9 | 7.9× slower |
| typed | corpus | 29.6 | 6.1× slower | 49.1 | 2.4× slower | 95.3 | 2.3× faster | 5.7 | 14.9× slower |
| typed | per doc | 46.4 | 3.7× slower | 47.6 | 3.4× slower | 87.8 | 2.3× faster | 6.5 | 9.7× slower |
| write minimised | corpus | 85.9 | 7.0× slower | 548.8 | 1.40× slower | 563.7 | 3.9× faster |  |  |
| write minimised | per doc | 101.2 | 4.6× slower | 567.4 | 1.20× slower | 477.6 | 4.4× faster |  |  |
| write compact | per doc | 115.3 | 4.6× slower | 648.8 | 1.19× slower | 503.2 | 4.1× faster |  |  |
| write canonical | corpus |  |  |  |  |  |  | 22.0 | 5.7× slower |
| write canonical | per doc |  |  |  |  |  |  | 22.0 | 3.3× slower |

### TypeScript

AMD EPYC-Milan Processor (4 cores, 15 GB), linux 6.8.0-155-generic x64, node 26.13.1, GC between tasks: yes. tinybench 6.2.3, 2000 ms per task after 500 ms warm-up.
JSON.parse → JSON.stringify changed the text of 0 documents (numbers a JS number can't hold exactly).

| Task | Input | Implementation | MB/s | µs / doc | ops/s | mean ms | p75 ms | p99 ms | vs JSON |
|---|---|---|---:|---:|---:|---:|---:|---:|---|
| parse | corpus | JSON.parse | 205.7 | 1.92 | 2199.6 | 0.458 | 0.466 | 0.608 | baseline |
| parse | corpus | haus parseAll | 53.4 | 6.53 | 868.2 | 1.560 | 1.091 | 9.341 | 3.4× slower |
| parse | per doc | JSON.parse | 195.4 | 2.01 | 2090.8 | 0.481 | 0.487 | 0.617 | baseline |
| parse | per doc | haus parse | 54.8 | 6.33 | 851.3 | 1.512 | 1.096 | 6.748 | 3.1× slower |
| typed | corpus | JSON.parse + Zod | 35.8 | 11.02 | 383.9 | 2.634 | 2.613 | 3.760 | 5.7× slower |
| typed | corpus | JSON.parse + Ajv | 86.5 | 4.56 | 922.3 | 1.089 | 1.086 | 1.578 | 2.4× slower |
| typed | corpus | JSON.parse + TypeBox | 71.7 | 5.50 | 763.9 | 1.315 | 1.311 | 1.800 | 2.9× slower |
| typed | corpus | haus parseAll + decode | 29.6 | 11.77 | 415.6 | 2.814 | 2.268 | 8.280 | 6.1× slower |
| typed | per doc | JSON.parse + Zod | 36.1 | 10.89 | 386.2 | 2.602 | 2.585 | 3.276 | 5.4× slower |
| typed | per doc | JSON.parse + Ajv | 80.8 | 4.87 | 863.5 | 1.163 | 1.156 | 1.609 | 2.4× slower |
| typed | per doc | JSON.parse + TypeBox | 68.9 | 5.71 | 735.8 | 1.365 | 1.364 | 1.762 | 2.8× slower |
| typed | per doc | haus parse + decode (h.parse) | 46.4 | 7.47 | 725.9 | 1.786 | 1.328 | 13.213 | 3.7× slower |
| write | corpus | JSON.stringify | 677.2 | 0.58 | 7249.4 | 0.139 | 0.137 | 0.186 | baseline |
| write | corpus | fast-json-stringify | 60.5 | 6.51 | 658.1 | 1.556 | 1.493 | 2.855 | 11.2× slower |
| write | corpus | haus format minimised | 85.9 | 4.06 | 1052.3 | 0.971 | 0.939 | 1.992 | 7.0× slower |
| write | corpus | haus h.stringify minimised (typed) | 106.8 | 3.26 | 1316.7 | 0.780 | 0.755 | 1.767 | 5.6× slower |
| write | per doc | JSON.stringify | 532.5 | 0.74 | 5704.9 | 0.177 | 0.178 | 0.221 | baseline |
| write | per doc | fast-json-stringify | 62.3 | 6.30 | 669.5 | 1.507 | 1.486 | 2.504 | 8.5× slower |
| write | per doc | haus stringify minimised | 101.2 | 3.43 | 1235.1 | 0.819 | 0.809 | 1.127 | 4.6× slower |
| write | per doc | haus h.stringify minimised (typed) | 108.8 | 3.18 | 1335.3 | 0.761 | 0.748 | 1.317 | 4.3× slower |
| write | per doc | haus stringify compact | 115.3 | 3.42 | 1237.9 | 0.818 | 0.803 | 1.143 | 4.6× slower |

haus typed against JSON with the same schema (TypeScript): the validators and the writer are built from the JSON Schema convert derives from the haus schema (`corpus/<source>.schema.json`). Before timing, every validator accepted every document and rejected 5 mutated (type), 5 mutated (missing), 0 mutated (enum), 0 mutated (format); the typed haus write writes other text than the document (members in the schema's order, members it doesn't list dropped) for 205 documents, fast-json-stringify writes other text than JSON.stringify for 229. zod 4.6.7, ajv 8.20.0, ajv-formats 3.0.1, typebox 1.4.4, fast-json-stringify 7.3.1.

| Task | Input | haus | JSON | JSON MB/s | haus MB/s | haus vs JSON |
|---|---|---|---|---:|---:|---:|
| typed (parse + check) | corpus | haus parseAll + decode | JSON.parse | 205.7 | 29.6 | 6.1× slower |
| typed (parse + check) | corpus | haus parseAll + decode | JSON.parse + Zod | 35.8 | 29.6 | 1.07× slower |
| typed (parse + check) | corpus | haus parseAll + decode | JSON.parse + Ajv | 86.5 | 29.6 | 2.6× slower |
| typed (parse + check) | corpus | haus parseAll + decode | JSON.parse + TypeBox | 71.7 | 29.6 | 2.1× slower |
| typed (parse + check) | per doc | haus parse + decode (h.parse) | JSON.parse | 195.4 | 46.4 | 3.7× slower |
| typed (parse + check) | per doc | haus parse + decode (h.parse) | JSON.parse + Zod | 36.1 | 46.4 | 1.46× faster |
| typed (parse + check) | per doc | haus parse + decode (h.parse) | JSON.parse + Ajv | 80.8 | 46.4 | 1.54× slower |
| typed (parse + check) | per doc | haus parse + decode (h.parse) | JSON.parse + TypeBox | 68.9 | 46.4 | 1.31× slower |
| typed write | corpus | haus h.stringify minimised (typed) | JSON.stringify | 677.2 | 106.8 | 5.6× slower |
| typed write | corpus | haus h.stringify minimised (typed) | fast-json-stringify | 60.5 | 106.8 | 2.00× faster |
| typed write | per doc | haus h.stringify minimised (typed) | JSON.stringify | 532.5 | 108.8 | 4.3× slower |
| typed write | per doc | haus h.stringify minimised (typed) | fast-json-stringify | 62.3 | 108.8 | 1.98× faster |

### Rust

AMD EPYC-Milan Processor (4 cores, 15 GB), linux 6.8.0-155-generic x64, rustc 1.99.0 (b940084d7 2026-09-28). criterion 0.8.2, 3000 ms per task after 1000 ms warm-up.
p75 and p99 are over criterion's samples (each the mean of a batch of calls). serde_json's `Value` wrote 0 documents back as another document (numbers in another spelling; it also sorts members, which isn't counted).

| Task | Input | Implementation | MB/s | µs / doc | ops/s | mean ms | p75 ms | p99 ms | vs JSON |
|---|---|---|---:|---:|---:|---:|---:|---:|---|
| parse | corpus | serde_json::from_str (Value) | 134.1 | 2.94 | 1423.2 | 0.703 | 0.703 | 0.712 | baseline |
| parse | corpus | haus::parse | 107.7 | 3.24 | 1291.9 | 0.774 | 0.775 | 0.783 | 1.10× slower |
| parse | per doc | serde_json::from_str (Value) | 181.6 | 2.17 | 1931.3 | 0.518 | 0.519 | 0.525 | baseline |
| parse | per doc | haus::parse | 126.2 | 2.75 | 1522.5 | 0.657 | 0.659 | 0.678 | 1.27× slower |
| typed | corpus | haus::parse + Schema::decode | 49.1 | 7.10 | 589.4 | 1.697 | 1.700 | 1.712 | 2.4× slower |
| typed | per doc | haus::parse + Schema::decode | 47.6 | 7.28 | 574.8 | 1.740 | 1.743 | 1.747 | 3.4× slower |
| write | corpus | serde_json::to_string | 868.4 | 0.45 | 9214.4 | 0.109 | 0.108 | 0.115 | baseline |
| write | corpus | haus::to_string_minimised (stream) | 548.8 | 0.64 | 6584.8 | 0.152 | 0.152 | 0.153 | 1.40× slower |
| write | per doc | serde_json::to_string | 769.5 | 0.51 | 8185.6 | 0.122 | 0.123 | 0.123 | baseline |
| write | per doc | haus::to_string_minimised | 567.4 | 0.61 | 6846.6 | 0.146 | 0.146 | 0.147 | 1.20× slower |
| write | per doc | haus::to_string (compact) | 648.8 | 0.61 | 6881.9 | 0.145 | 0.146 | 0.151 | 1.19× slower |

### Go

AMD EPYC-Milan Processor (4 cores, 15 GB), linux 6.8.0-155-generic x64, go1.27.4, GC between tasks: yes. testing.Benchmark (b.Loop), 3000 ms per task after 1000 ms warm-up.
p75 and p99 are over the samples (each the mean of one testing.Benchmark run); allocations are testing's (-benchmem). encoding/json through `any` wrote 0 documents back as another document (numbers as float64; it also sorts members, which isn't counted).

| Task | Input | Implementation | MB/s | µs / doc | ops/s | mean ms | p75 ms | p99 ms | allocs / doc | KB allocated / doc | vs JSON |
|---|---|---|---:|---:|---:|---:|---:|---:|---:|---:|---|
| parse | corpus | encoding/json Unmarshal into any | 45.9 | 8.59 | 486.9 | 2.054 | 2.123 | 2.264 | 86 | 4.0 | baseline |
| parse | corpus | goccy/go-json Unmarshal into any | 132.6 | 2.97 | 1406.6 | 0.711 | 0.724 | 0.761 | 65 | 3.6 | 2.9× faster |
| parse | corpus | haus.ParseAll | 144.1 | 2.42 | 1728.3 | 0.579 | 0.593 | 0.637 | 36 | 1.8 | 3.5× faster |
| parse | per doc | encoding/json Unmarshal into any | 44.1 | 8.91 | 469.5 | 2.130 | 2.199 | 2.736 | 87 | 4.0 | baseline |
| parse | per doc | goccy/go-json Unmarshal into any | 128.2 | 3.07 | 1364.0 | 0.733 | 0.749 | 0.831 | 66 | 3.5 | 2.9× faster |
| parse | per doc | haus.Parse | 126.4 | 2.74 | 1525.6 | 0.655 | 0.672 | 0.725 | 38 | 1.8 | 3.2× faster |
| typed | corpus | haus.ParseAll + Type.Decode | 95.3 | 3.66 | 1143.9 | 0.874 | 0.901 | 0.948 | 38 | 2.0 | 2.3× faster |
| typed | per doc | encoding/json Unmarshal into the Go types | 50.4 | 7.80 | 536.3 | 1.865 | 1.905 | 2.221 | 27 | 1.9 | 1.14× faster |
| typed | per doc | goccy/go-json Unmarshal into the Go types | 101.3 | 3.88 | 1077.9 | 0.928 | 0.977 | 1.026 | 32 | 3.3 | 2.3× faster |
| typed | per doc | haus Type.Parse (haus.Parse + Type.Decode) | 87.8 | 3.95 | 1059.6 | 0.944 | 0.971 | 1.012 | 40 | 1.9 | 2.3× faster |
| write | corpus | encoding/json Marshal of any | 163.3 | 2.42 | 1726.9 | 0.579 | 0.621 | 0.627 | 1 | 0.4 | baseline |
| write | corpus | goccy/go-json Marshal of any | 189.2 | 2.09 | 2001.7 | 0.500 | 0.534 | 0.599 | 0 | 0.4 | 1.16× faster |
| write | corpus | haus.FormatValues (minimised, a stream) | 563.7 | 0.62 | 6762.6 | 0.148 | 0.153 | 0.161 | 0 | 0.4 | 3.9× faster |
| write | per doc | encoding/json Marshal of any | 122.2 | 3.23 | 1296.3 | 0.771 | 0.767 | 0.880 | 12 | 0.6 | baseline |
| write | per doc | goccy/go-json Marshal of any | 182.0 | 2.17 | 1930.3 | 0.518 | 0.536 | 0.578 | 1 | 0.4 | 1.49× faster |
| write | per doc | encoding/json Marshal of the Go types | 99.4 | 3.97 | 1055.0 | 0.948 | 0.978 | 1.071 | 7 | 0.9 | 1.23× slower |
| write | per doc | goccy/go-json Marshal of the Go types | 137.8 | 2.86 | 1462.7 | 0.684 | 0.688 | 0.737 | 2 | 0.8 | 1.13× faster |
| write | per doc | haus.FormatValue (minimised) | 477.6 | 0.73 | 5746.2 | 0.174 | 0.178 | 0.186 | 1 | 0.4 | 4.4× faster |
| write | per doc | haus.FormatValue (compact) | 503.2 | 0.79 | 5323.3 | 0.188 | 0.194 | 0.215 | 1 | 0.4 | 4.1× faster |
| write | per doc | haus Type.Format minimised (typed: Type.Encode + FormatValue in one pass) | 211.9 | 1.64 | 2553.2 | 0.392 | 0.406 | 0.418 | 3 | 0.5 | 1.97× faster |

haus typed against JSON with the same schema (Go): the Go types (decoded and encoded by encoding/json and by goccy/go-json) are generated from the JSON Schema convert derives from the haus schema (`corpus/<source>.schema.json`). Before timing, every baseline accepted every document and rejected 0 of 0 mutated (enum), 0 of 0 mutated (format), 5 of 5 mutated (missing), 5 of 5 mutated (type); the typed haus write writes other text than the document (members in the schema's order, members it doesn't list dropped) for 4 documents, encoding/json's write of the Go types other text than the document for 230; the typed JSON round trip (decode into the Go types, encode) gives the members the schema lists with the same values, but encoding/json rounds numbers in 0, respells date-times in 0 and drops optional members that are null in 0 documents; goccy/go-json rounds numbers in 0, respells date-times in 0 and drops optional members that are null in 0 documents. encoding/json go1.27.4, goccy/go-json v0.12.0.

| Task | Input | haus | JSON | JSON MB/s | haus MB/s | haus vs JSON |
|---|---|---|---|---:|---:|---|
| typed (parse + check) | corpus | haus.ParseAll + Type.Decode | encoding/json Unmarshal into any | 45.9 | 95.3 | 2.3× faster |
| typed (parse + check) | corpus | haus.ParseAll + Type.Decode | goccy/go-json Unmarshal into any | 132.6 | 95.3 | 1.23× slower |
| typed (parse + check) | per doc | haus Type.Parse (haus.Parse + Type.Decode) | encoding/json Unmarshal into any | 44.1 | 87.8 | 2.3× faster |
| typed (parse + check) | per doc | haus Type.Parse (haus.Parse + Type.Decode) | goccy/go-json Unmarshal into any | 128.2 | 87.8 | 1.29× slower |
| typed (parse + check) | per doc | haus Type.Parse (haus.Parse + Type.Decode) | encoding/json Unmarshal into the Go types | 50.4 | 87.8 | 1.98× faster |
| typed (parse + check) | per doc | haus Type.Parse (haus.Parse + Type.Decode) | goccy/go-json Unmarshal into the Go types | 101.3 | 87.8 | ≈ equal |

### Python

AMD EPYC-Milan Processor (4 cores, 15 GB), linux 6.8.0-155-generic x64, CPython 3.14.10, GC between tasks: yes. time.perf_counter_ns (equal batches), 3000 ms per task after 500 ms warm-up.
p75 and p99 are over the samples (each the mean of a batch of calls). The Python binding has no compact or minimised writer yet: haus's write is `haus.canonical` (minimised, keys sorted). json.loads → json.dumps wrote 0 documents back as another document (numbers as float).

| Task | Input | Implementation | MB/s | µs / doc | ops/s | mean ms | p75 ms | p99 ms | vs JSON |
|---|---|---|---:|---:|---:|---:|---:|---:|---|
| parse | corpus | json.loads | 95.2 | 4.14 | 1010.2 | 0.990 | 0.998 | 1.002 | baseline |
| parse | corpus | orjson.loads | 128.3 | 3.07 | 1360.8 | 0.735 | 0.817 | 0.878 | 1.35× faster |
| parse | corpus | haus.parse_all | 7.8 | 44.87 | 93.2 | 10.725 | 10.867 | 11.116 | 10.8× slower |
| parse | per doc | json.loads | 71.1 | 5.53 | 756.4 | 1.322 | 1.479 | 1.517 | baseline |
| parse | per doc | orjson.loads | 130.7 | 3.01 | 1390.7 | 0.719 | 0.725 | 0.740 | 1.84× faster |
| parse | per doc | haus.parse | 7.9 | 43.71 | 95.7 | 10.447 | 10.685 | 10.778 | 7.9× slower |
| typed | corpus | haus.parse_all + SchemaType.decode | 5.7 | 61.55 | 68.0 | 14.711 | 15.634 | 16.359 | 14.9× slower |
| typed | per doc | SchemaType.parse | 6.5 | 53.67 | 78.0 | 12.826 | 12.598 | 14.798 | 9.7× slower |
| typed | per doc | pydantic TypeAdapter.validate_json (strict) | 27.0 | 14.58 | 286.9 | 3.485 | 3.974 | 4.469 | 2.6× slower |
| typed | per doc | msgspec.json.Decoder(type).decode | 122.2 | 3.22 | 1299.9 | 0.769 | 0.836 | 0.881 | 1.72× faster |
| write | corpus | json.dumps | 141.6 | 2.78 | 1502.8 | 0.665 | 0.667 | 0.669 | baseline |
| write | corpus | orjson.dumps | 966.0 | 0.41 | 10249.3 | 0.098 | 0.098 | 0.099 | 6.8× faster |
| write | corpus | haus.canonical (each, a stream) | 22.0 | 15.82 | 264.5 | 3.780 | 3.791 | 3.794 | 5.7× slower |
| write | per doc | json.dumps | 82.9 | 4.75 | 881.3 | 1.135 | 1.147 | 1.151 | baseline |
| write | per doc | orjson.dumps | 809.7 | 0.49 | 8613.6 | 0.116 | 0.116 | 0.117 | 9.8× faster |
| write | per doc | haus.canonical | 22.0 | 15.74 | 265.9 | 3.761 | 3.770 | 3.774 | 3.3× slower |
| write | per doc | SchemaType.canonical (typed) | 7.4 | 46.64 | 89.7 | 11.147 | 11.197 | 11.313 | 9.8× slower |
| write | per doc | pydantic TypeAdapter.dump_json (typed) | 44.0 | 8.93 | 468.3 | 2.135 | 2.138 | 2.147 | 1.88× slower |
| write | per doc | msgspec.json.Encoder.encode (typed) | 569.3 | 0.69 | 6063.7 | 0.165 | 0.165 | 0.166 | 6.9× faster |

haus typed against JSON with the same schema (Python): the validators and the writer are built from the JSON Schema convert derives from the haus schema (`corpus/<source>.schema.json`). Before timing, every validator accepted every document and rejected 5 mutated (type), 5 mutated (missing); the typed haus write writes other text than the document (members in the schema's order, members it doesn't list dropped) for 4 documents, pydantic or msgspec writes other text than the document for 230. orjson 3.13.0, pydantic 2.14.3, msgspec 0.22.0.

| Task | Input | haus | JSON | JSON MB/s | haus MB/s | haus vs JSON |
|---|---|---|---|---:|---:|---:|
| typed (parse + check) | corpus | haus.parse_all + SchemaType.decode | json.loads | 95.2 | 5.7 | 14.9× slower |
| typed (parse + check) | corpus | haus.parse_all + SchemaType.decode | orjson.loads | 128.3 | 5.7 | 20.0× slower |
| typed (parse + check) | per doc | SchemaType.parse | json.loads | 71.1 | 6.5 | 9.7× slower |
| typed (parse + check) | per doc | SchemaType.parse | orjson.loads | 130.7 | 6.5 | 17.8× slower |
| typed (parse + check) | per doc | SchemaType.parse | pydantic TypeAdapter.validate_json (strict) | 27.0 | 6.5 | 3.7× slower |
| typed (parse + check) | per doc | SchemaType.parse | msgspec.json.Decoder(type).decode | 122.2 | 6.5 | 16.7× slower |
| typed write | per doc | SchemaType.canonical (typed) | json.dumps | 82.9 | 7.4 | 9.8× slower |
| typed write | per doc | SchemaType.canonical (typed) | orjson.dumps | 809.7 | 7.4 | 96.0× slower |
| typed write | per doc | SchemaType.canonical (typed) | pydantic TypeAdapter.dump_json (typed) | 44.0 | 7.4 | 5.2× slower |
| typed write | per doc | SchemaType.canonical (typed) | msgspec.json.Encoder.encode (typed) | 569.3 | 7.4 | 67.6× slower |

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

| Task | Input | TypeScript MB/s | TypeScript vs JSON | Rust MB/s | Rust vs JSON | Go MB/s | Go vs JSON | Python MB/s | Python vs JSON |
|---|---|---:|---:|---:|---|---:|---:|---:|---:|
| parse | corpus | 59.5 | 2.8× slower | 130.0 | ≈ equal | 122.4 | 2.4× faster | 9.6 | 10.4× slower |
| parse | per doc | 63.2 | 2.7× slower | 117.7 | 1.27× slower | 119.1 | 2.4× faster | 9.5 | 8.2× slower |
| typed | corpus | 42.7 | 3.9× slower | 59.6 | 2.3× slower | 67.3 | 1.32× faster | 6.9 | 14.5× slower |
| typed | per doc | 66.8 | 2.6× slower | 56.1 | 2.7× slower | 73.7 | 1.49× faster | 8.5 | 9.1× slower |
| write minimised | corpus | 70.5 | 3.4× slower | 709.5 | 1.08× faster | 612.3 | 4.7× faster |  |  |
| write minimised | per doc | 115.5 | 1.91× slower | 735.7 | 1.18× faster | 552.0 | 4.4× faster |  |  |
| write compact | per doc | 122.8 | 1.97× slower | 828.8 | 1.21× faster | 595.2 | 4.3× faster |  |  |
| write canonical | corpus |  |  |  |  |  |  | 44.7 | 2.1× slower |
| write canonical | per doc |  |  |  |  |  |  | 46.1 | 1.82× slower |

### TypeScript

AMD EPYC-Milan Processor (4 cores, 15 GB), linux 6.8.0-155-generic x64, node 26.13.1, GC between tasks: yes. tinybench 6.2.3, 2000 ms per task after 500 ms warm-up.
JSON.parse → JSON.stringify changed the text of 0 documents (numbers a JS number can't hold exactly).

| Task | Input | Implementation | MB/s | µs / doc | ops/s | mean ms | p75 ms | p99 ms | vs JSON |
|---|---|---|---:|---:|---:|---:|---:|---:|---|
| parse | corpus | JSON.parse | 168.6 | 28.10 | 204.4 | 4.974 | 4.762 | 8.997 | baseline |
| parse | corpus | haus parseAll | 59.5 | 79.37 | 79.6 | 14.048 | 17.020 | 31.287 | 2.8× slower |
| parse | per doc | JSON.parse | 172.0 | 27.54 | 205.4 | 4.875 | 4.859 | 5.255 | baseline |
| parse | per doc | haus parse | 63.2 | 74.64 | 83.3 | 13.212 | 14.831 | 36.188 | 2.7× slower |
| typed | corpus | JSON.parse + Zod | 69.6 | 68.10 | 84.4 | 12.054 | 12.338 | 24.520 | 2.4× slower |
| typed | corpus | JSON.parse + Ajv | 150.3 | 31.52 | 180.2 | 5.579 | 5.459 | 6.943 | 1.12× slower |
| typed | corpus | JSON.parse + TypeBox | 156.6 | 30.25 | 189.8 | 5.355 | 5.126 | 9.306 | 1.08× slower |
| typed | corpus | haus parseAll + decode | 42.7 | 110.56 | 53.6 | 19.570 | 19.366 | 50.737 | 3.9× slower |
| typed | per doc | JSON.parse + Zod | 75.4 | 62.82 | 90.0 | 11.119 | 11.218 | 12.137 | 2.3× slower |
| typed | per doc | JSON.parse + Ajv | 149.4 | 31.71 | 178.4 | 5.613 | 5.594 | 6.034 | 1.15× slower |
| typed | per doc | JSON.parse + TypeBox | 160.6 | 29.50 | 191.8 | 5.221 | 5.202 | 5.600 | 1.07× slower |
| typed | per doc | haus parse + decode (h.parse) | 66.8 | 70.70 | 91.2 | 12.513 | 15.630 | 29.341 | 2.6× slower |
| write | corpus | JSON.stringify | 241.7 | 19.60 | 289.4 | 3.469 | 3.427 | 4.399 | baseline |
| write | corpus | fast-json-stringify | 64.4 | 73.53 | 92.3 | 13.014 | 14.982 | 24.350 | 3.8× slower |
| write | corpus | haus format minimised | 70.5 | 67.00 | 89.3 | 11.860 | 13.745 | 17.998 | 3.4× slower |
| write | corpus | haus h.stringify minimised (typed) | 33.4 | 141.54 | 42.2 | 25.053 | 28.133 | 45.271 | 7.2× slower |
| write | per doc | JSON.stringify | 221.0 | 21.43 | 264.0 | 3.793 | 3.783 | 4.233 | baseline |
| write | per doc | fast-json-stringify | 151.2 | 31.32 | 182.9 | 5.545 | 5.618 | 9.107 | 1.46× slower |
| write | per doc | haus stringify minimised | 115.5 | 40.88 | 139.3 | 7.235 | 7.347 | 8.690 | 1.91× slower |
| write | per doc | haus h.stringify minimised (typed) | 68.9 | 68.52 | 85.2 | 12.127 | 11.890 | 25.746 | 3.2× slower |
| write | per doc | haus stringify compact | 122.8 | 42.29 | 134.6 | 7.485 | 7.657 | 8.423 | 1.97× slower |

haus typed against JSON with the same schema (TypeScript): the validators and the writer are built from the JSON Schema convert derives from the haus schema (`corpus/<source>.schema.json`). Before timing, every validator accepted every document and rejected 5 mutated (type), 5 mutated (missing), 5 mutated (enum), 0 mutated (format); the typed haus write writes other text than the document (members in the schema's order, members it doesn't list dropped) for 177 documents, fast-json-stringify writes other text than JSON.stringify for 177. zod 4.6.7, ajv 8.20.0, ajv-formats 3.0.1, typebox 1.4.4, fast-json-stringify 7.3.1.

| Task | Input | haus | JSON | JSON MB/s | haus MB/s | haus vs JSON |
|---|---|---|---|---:|---:|---:|
| typed (parse + check) | corpus | haus parseAll + decode | JSON.parse | 168.6 | 42.7 | 3.9× slower |
| typed (parse + check) | corpus | haus parseAll + decode | JSON.parse + Zod | 69.6 | 42.7 | 1.62× slower |
| typed (parse + check) | corpus | haus parseAll + decode | JSON.parse + Ajv | 150.3 | 42.7 | 3.5× slower |
| typed (parse + check) | corpus | haus parseAll + decode | JSON.parse + TypeBox | 156.6 | 42.7 | 3.7× slower |
| typed (parse + check) | per doc | haus parse + decode (h.parse) | JSON.parse | 172.0 | 66.8 | 2.6× slower |
| typed (parse + check) | per doc | haus parse + decode (h.parse) | JSON.parse + Zod | 75.4 | 66.8 | 1.13× slower |
| typed (parse + check) | per doc | haus parse + decode (h.parse) | JSON.parse + Ajv | 149.4 | 66.8 | 2.2× slower |
| typed (parse + check) | per doc | haus parse + decode (h.parse) | JSON.parse + TypeBox | 160.6 | 66.8 | 2.4× slower |
| typed write | corpus | haus h.stringify minimised (typed) | JSON.stringify | 241.7 | 33.4 | 7.2× slower |
| typed write | corpus | haus h.stringify minimised (typed) | fast-json-stringify | 64.4 | 33.4 | 1.92× slower |
| typed write | per doc | haus h.stringify minimised (typed) | JSON.stringify | 221.0 | 68.9 | 3.2× slower |
| typed write | per doc | haus h.stringify minimised (typed) | fast-json-stringify | 151.2 | 68.9 | 2.2× slower |

### Rust

AMD EPYC-Milan Processor (4 cores, 15 GB), linux 6.8.0-155-generic x64, rustc 1.99.0 (b940084d7 2026-09-28). criterion 0.8.2, 3000 ms per task after 1000 ms warm-up.
p75 and p99 are over criterion's samples (each the mean of a batch of calls). serde_json's `Value` wrote 0 documents back as another document (numbers in another spelling; it also sorts members, which isn't counted).

| Task | Input | Implementation | MB/s | µs / doc | ops/s | mean ms | p75 ms | p99 ms | vs JSON |
|---|---|---|---:|---:|---:|---:|---:|---:|---|
| parse | corpus | serde_json::from_str (Value) | 135.5 | 34.96 | 161.6 | 6.188 | 6.203 | 6.526 | baseline |
| parse | corpus | haus::parse | 130.0 | 36.34 | 155.5 | 6.432 | 6.466 | 6.540 | ≈ equal |
| parse | per doc | serde_json::from_str (Value) | 149.9 | 31.59 | 178.9 | 5.591 | 5.623 | 5.810 | baseline |
| parse | per doc | haus::parse | 117.7 | 40.11 | 140.9 | 7.099 | 7.121 | 7.174 | 1.27× slower |
| typed | corpus | haus::parse + Schema::decode | 59.6 | 79.22 | 71.3 | 14.021 | 14.059 | 14.535 | 2.3× slower |
| typed | per doc | haus::parse + Schema::decode | 56.1 | 84.22 | 67.1 | 14.907 | 14.945 | 15.074 | 2.7× slower |
| write | corpus | serde_json::to_string | 658.0 | 7.20 | 784.7 | 1.274 | 1.281 | 1.312 | baseline |
| write | corpus | haus::to_string_minimised (stream) | 709.5 | 6.66 | 848.8 | 1.178 | 1.182 | 1.205 | 1.08× faster |
| write | per doc | serde_json::to_string | 626.8 | 7.56 | 747.6 | 1.338 | 1.343 | 1.351 | baseline |
| write | per doc | haus::to_string_minimised | 735.7 | 6.42 | 880.6 | 1.136 | 1.143 | 1.155 | 1.18× faster |
| write | per doc | haus::to_string (compact) | 828.8 | 6.27 | 901.6 | 1.109 | 1.113 | 1.126 | 1.21× faster |

### Go

AMD EPYC-Milan Processor (4 cores, 15 GB), linux 6.8.0-155-generic x64, go1.27.4, GC between tasks: yes. testing.Benchmark (b.Loop), 3000 ms per task after 1000 ms warm-up.
p75 and p99 are over the samples (each the mean of one testing.Benchmark run); allocations are testing's (-benchmem). encoding/json through `any` wrote 0 documents back as another document (numbers as float64; it also sorts members, which isn't counted).

| Task | Input | Implementation | MB/s | µs / doc | ops/s | mean ms | p75 ms | p99 ms | allocs / doc | KB allocated / doc | vs JSON |
|---|---|---|---:|---:|---:|---:|---:|---:|---:|---:|---|
| parse | corpus | encoding/json Unmarshal into any | 51.2 | 92.49 | 61.1 | 16.371 | 17.286 | 17.713 | 964 | 35.5 | baseline |
| parse | corpus | goccy/go-json Unmarshal into any | 194.1 | 24.41 | 231.4 | 4.321 | 4.563 | 4.857 | 664 | 20.3 | 3.8× faster |
| parse | corpus | haus.ParseAll | 122.4 | 38.57 | 146.5 | 6.827 | 6.967 | 7.570 | 443 | 33.6 | 2.4× faster |
| parse | per doc | encoding/json Unmarshal into any | 49.7 | 95.25 | 59.3 | 16.860 | 17.831 | 18.339 | 965 | 35.4 | baseline |
| parse | per doc | goccy/go-json Unmarshal into any | 192.4 | 24.61 | 229.5 | 4.357 | 4.538 | 5.035 | 665 | 20.2 | 3.9× faster |
| parse | per doc | haus.Parse | 119.1 | 39.64 | 142.5 | 7.016 | 7.416 | 8.385 | 445 | 33.9 | 2.4× faster |
| typed | corpus | haus.ParseAll + Type.Decode | 67.3 | 70.17 | 80.5 | 12.420 | 13.425 | 13.914 | 445 | 33.7 | 1.32× faster |
| typed | per doc | encoding/json Unmarshal into the Go types | 54.4 | 87.06 | 64.9 | 15.410 | 16.308 | 18.599 | 574 | 29.7 | 1.09× faster |
| typed | per doc | goccy/go-json Unmarshal into the Go types | 164.3 | 28.83 | 195.9 | 5.104 | 5.330 | 7.344 | 474 | 21.4 | 3.3× faster |
| typed | per doc | haus Type.Parse (haus.Parse + Type.Decode) | 73.7 | 64.07 | 88.2 | 11.340 | 12.196 | 12.583 | 447 | 34.0 | 1.49× faster |
| write | corpus | encoding/json Marshal of any | 131.2 | 36.15 | 156.3 | 6.398 | 6.501 | 7.043 | 1 | 5.2 | baseline |
| write | corpus | goccy/go-json Marshal of any | 192.8 | 24.59 | 229.8 | 4.352 | 4.624 | 4.900 | 0 | 4.9 | 1.47× faster |
| write | corpus | haus.FormatValues (minimised, a stream) | 612.3 | 7.71 | 732.5 | 1.365 | 1.381 | 1.702 | 0 | 4.8 | 4.7× faster |
| write | per doc | encoding/json Marshal of any | 127.0 | 37.33 | 151.4 | 6.607 | 6.838 | 7.377 | 12 | 6.0 | baseline |
| write | per doc | goccy/go-json Marshal of any | 187.6 | 25.26 | 223.6 | 4.472 | 4.643 | 5.043 | 1 | 5.0 | 1.48× faster |
| write | per doc | encoding/json Marshal of the Go types | 83.0 | 57.08 | 99.0 | 10.103 | 10.470 | 11.173 | 303 | 13.2 | 1.53× slower |
| write | per doc | goccy/go-json Marshal of the Go types | 187.7 | 25.25 | 223.7 | 4.470 | 4.840 | 4.927 | 2 | 6.4 | 1.48× faster |
| write | per doc | haus.FormatValue (minimised) | 552.0 | 8.55 | 660.6 | 1.514 | 1.613 | 1.706 | 1 | 5.0 | 4.4× faster |
| write | per doc | haus.FormatValue (compact) | 595.2 | 8.73 | 647.3 | 1.545 | 1.629 | 1.744 | 1 | 5.4 | 4.3× faster |
| write | per doc | haus Type.Format minimised (typed: Type.Encode + FormatValue in one pass) | 135.8 | 34.78 | 162.5 | 6.156 | 6.544 | 6.873 | 3 | 5.1 | 1.07× faster |

haus typed against JSON with the same schema (Go): the Go types (decoded and encoded by encoding/json and by goccy/go-json) are generated from the JSON Schema convert derives from the haus schema (`corpus/<source>.schema.json`). Before timing, every baseline accepted every document and rejected 0 of 5 mutated (enum), 0 of 0 mutated (format), 0 of 5 mutated (missing), 5 of 5 mutated (type); the typed haus write writes other text than the document (members in the schema's order, members it doesn't list dropped) for 0 documents, encoding/json's write of the Go types other text than the document for 177; the typed JSON round trip (decode into the Go types, encode) gives the members the schema lists with the same values, but encoding/json rounds numbers in 0, respells date-times in 0 and drops optional members that are null in 0 documents; goccy/go-json rounds numbers in 0, respells date-times in 0 and drops optional members that are null in 0 documents. encoding/json go1.27.4, goccy/go-json v0.12.0.

| Task | Input | haus | JSON | JSON MB/s | haus MB/s | haus vs JSON |
|---|---|---|---|---:|---:|---:|
| typed (parse + check) | corpus | haus.ParseAll + Type.Decode | encoding/json Unmarshal into any | 51.2 | 67.3 | 1.32× faster |
| typed (parse + check) | corpus | haus.ParseAll + Type.Decode | goccy/go-json Unmarshal into any | 194.1 | 67.3 | 2.9× slower |
| typed (parse + check) | per doc | haus Type.Parse (haus.Parse + Type.Decode) | encoding/json Unmarshal into any | 49.7 | 73.7 | 1.49× faster |
| typed (parse + check) | per doc | haus Type.Parse (haus.Parse + Type.Decode) | goccy/go-json Unmarshal into any | 192.4 | 73.7 | 2.6× slower |
| typed (parse + check) | per doc | haus Type.Parse (haus.Parse + Type.Decode) | encoding/json Unmarshal into the Go types | 54.4 | 73.7 | 1.36× faster |
| typed (parse + check) | per doc | haus Type.Parse (haus.Parse + Type.Decode) | goccy/go-json Unmarshal into the Go types | 164.3 | 73.7 | 2.2× slower |

### Python

AMD EPYC-Milan Processor (4 cores, 15 GB), linux 6.8.0-155-generic x64, CPython 3.14.10, GC between tasks: yes. time.perf_counter_ns (equal batches), 3000 ms per task after 500 ms warm-up.
p75 and p99 are over the samples (each the mean of a batch of calls). The Python binding has no compact or minimised writer yet: haus's write is `haus.canonical` (minimised, keys sorted). json.loads → json.dumps wrote 0 documents back as another document (numbers as float).

| Task | Input | Implementation | MB/s | µs / doc | ops/s | mean ms | p75 ms | p99 ms | vs JSON |
|---|---|---|---:|---:|---:|---:|---:|---:|---|
| parse | corpus | json.loads | 100.3 | 47.25 | 119.6 | 8.363 | 9.173 | 10.050 | baseline |
| parse | corpus | orjson.loads | 218.2 | 21.71 | 260.3 | 3.842 | 4.584 | 4.667 | 2.2× faster |
| parse | corpus | haus.parse_all | 9.6 | 489.95 | 11.5 | 86.721 | 86.945 | 104.624 | 10.4× slower |
| parse | per doc | json.loads | 77.7 | 60.98 | 92.6 | 10.794 | 10.582 | 12.832 | baseline |
| parse | per doc | orjson.loads | 140.1 | 33.80 | 167.1 | 5.983 | 6.503 | 6.823 | 1.80× faster |
| parse | per doc | haus.parse | 9.5 | 499.45 | 11.3 | 88.403 | 87.553 | 105.180 | 8.2× slower |
| typed | corpus | haus.parse_all + SchemaType.decode | 6.9 | 685.08 | 8.2 | 121.259 | 124.467 | 127.745 | 14.5× slower |
| typed | per doc | SchemaType.parse | 8.5 | 554.58 | 10.2 | 98.161 | 111.767 | 113.248 | 9.1× slower |
| typed | per doc | pydantic TypeAdapter.validate_json (strict) | 92.7 | 51.11 | 110.6 | 9.046 | 10.165 | 11.084 | 1.19× faster |
| typed | per doc | msgspec.json.Decoder(type).decode | 134.7 | 35.17 | 160.7 | 6.224 | 6.320 | 6.364 | 1.73× faster |
| write | corpus | json.dumps | 93.9 | 50.46 | 112.0 | 8.931 | 8.973 | 9.242 | baseline |
| write | corpus | orjson.dumps | 771.8 | 6.14 | 920.4 | 1.087 | 1.087 | 1.092 | 8.2× faster |
| write | corpus | haus.canonical (each, a stream) | 44.7 | 105.63 | 53.5 | 18.697 | 18.977 | 19.435 | 2.1× slower |
| write | per doc | json.dumps | 84.0 | 56.39 | 100.2 | 9.981 | 10.092 | 10.499 | baseline |
| write | per doc | orjson.dumps | 741.5 | 6.39 | 884.4 | 1.131 | 1.133 | 1.141 | 8.8× faster |
| write | per doc | haus.canonical | 46.1 | 102.44 | 55.2 | 18.131 | 18.581 | 18.718 | 1.82× slower |
| write | per doc | SchemaType.canonical (typed) | 9.5 | 497.09 | 11.4 | 87.985 | 88.280 | 88.836 | 8.8× slower |
| write | per doc | pydantic TypeAdapter.dump_json (typed) | 200.2 | 23.66 | 238.8 | 4.188 | 4.207 | 4.226 | 2.4× faster |
| write | per doc | msgspec.json.Encoder.encode (typed) | 491.3 | 9.64 | 585.9 | 1.707 | 1.710 | 1.715 | 5.8× faster |

haus typed against JSON with the same schema (Python): the validators and the writer are built from the JSON Schema convert derives from the haus schema (`corpus/<source>.schema.json`). Before timing, every validator accepted every document and rejected 5 mutated (type), 5 mutated (missing), 5 mutated (enum); the typed haus write writes other text than the document (members in the schema's order, members it doesn't list dropped) for 0 documents, pydantic or msgspec writes other text than the document for 177. orjson 3.13.0, pydantic 2.14.3, msgspec 0.22.0.

| Task | Input | haus | JSON | JSON MB/s | haus MB/s | haus vs JSON |
|---|---|---|---|---:|---:|---:|
| typed (parse + check) | corpus | haus.parse_all + SchemaType.decode | json.loads | 100.3 | 6.9 | 14.5× slower |
| typed (parse + check) | corpus | haus.parse_all + SchemaType.decode | orjson.loads | 218.2 | 6.9 | 31.6× slower |
| typed (parse + check) | per doc | SchemaType.parse | json.loads | 77.7 | 8.5 | 9.1× slower |
| typed (parse + check) | per doc | SchemaType.parse | orjson.loads | 140.1 | 8.5 | 16.4× slower |
| typed (parse + check) | per doc | SchemaType.parse | pydantic TypeAdapter.validate_json (strict) | 92.7 | 8.5 | 10.9× slower |
| typed (parse + check) | per doc | SchemaType.parse | msgspec.json.Decoder(type).decode | 134.7 | 8.5 | 15.8× slower |
| typed write | per doc | SchemaType.canonical (typed) | json.dumps | 84.0 | 9.5 | 8.8× slower |
| typed write | per doc | SchemaType.canonical (typed) | orjson.dumps | 741.5 | 9.5 | 77.8× slower |
| typed write | per doc | SchemaType.canonical (typed) | pydantic TypeAdapter.dump_json (typed) | 200.2 | 9.5 | 21.0× slower |
| typed write | per doc | SchemaType.canonical (typed) | msgspec.json.Encoder.encode (typed) | 491.3 | 9.5 | 51.6× slower |

