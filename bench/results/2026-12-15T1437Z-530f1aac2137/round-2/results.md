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
|---|---|---:|---:|---:|---|---:|---:|---:|---|---:|---|---:|---|
| parse | corpus | 132.7 | 3.1× slower | 238.9 | 1.14× slower | 281.1 | 2.5× faster | 125.7 | 1.32× slower | 474.7 | 1.07× slower | 252.1 | 1.75× faster |
| parse | per doc | 136.4 | 3.5× slower | 234.1 | 1.23× slower | 264.6 | 2.5× faster | 99.5 | 1.86× slower | 455.6 | ≈ equal | 351.7 | 1.62× faster |
| typed | corpus | 73.8 | 5.6× slower | 109.0 | 2.5× slower | 217.1 | 1.96× faster | 42.7 | 3.9× slower | 291.5 | 1.73× slower | 140.6 | ≈ equal |
| typed | per doc | 114.0 | 4.2× slower | 103.4 | 2.8× slower | 204.7 | 1.92× faster | 40.3 | 4.6× slower | 290.2 | 1.60× slower | 163.5 | 1.32× slower |
| write minimised | corpus | 175.3 | 2.5× slower | 1012.6 | 1.23× slower | 835.4 | 3.2× faster |  |  | 554.1 | 1.08× faster | 305.4 | 1.23× slower |
| write minimised | per doc | 237.3 | 4.0× slower | 1052.9 | ≈ equal | 757.6 | 3.9× faster |  |  | 574.1 | ≈ equal | 358.7 | 1.24× slower |
| write compact | per doc | 257.2 | 3.8× slower | 1091.0 | ≈ equal | 772.5 | 3.8× faster |  |  | 577.1 | ≈ equal | 367.6 | 1.27× slower |
| write canonical | corpus |  |  |  |  |  |  | 269.5 | ≈ equal |  |  |  |  |
| write canonical | per doc |  |  |  |  |  |  | 295.2 | 1.49× faster | 409.1 | 1.38× slower |  |  |

### TypeScript

AMD EPYC-Milan Processor (4 cores, 15 GB), linux 6.8.0-155-generic x64, node 26.13.1, GC between tasks: yes. tinybench 6.2.3, 2000 ms per task after 500 ms warm-up.
JSON.parse → JSON.stringify changed the text of 6 documents (numbers a JS number can't hold exactly).

| Task | Input | Implementation | MB/s | µs / doc | ops/s | mean ms | p75 ms | p99 ms | vs JSON |
|---|---|---|---:|---:|---:|---:|---:|---:|---|
| parse | corpus | JSON.parse | 424.8 | 3.60 | 524.2 | 1.916 | 1.900 | 2.492 | baseline |
| parse | corpus | haus parseAll | 132.7 | 11.22 | 178.2 | 5.971 | 5.451 | 14.659 | 3.1× slower |
| parse | per doc | JSON.parse | 495.8 | 3.08 | 612.4 | 1.640 | 1.625 | 2.196 | baseline |
| parse | per doc | haus parse | 136.4 | 10.91 | 183.7 | 5.803 | 5.351 | 11.716 | 3.5× slower |
| typed | corpus | JSON.parse + Zod | 113.9 | 13.43 | 144.4 | 7.143 | 7.825 | 11.964 | 3.7× slower |
| typed | corpus | JSON.parse + Ajv | 222.2 | 6.89 | 285.6 | 3.663 | 4.094 | 6.025 | 1.91× slower |
| typed | corpus | JSON.parse + TypeBox | 208.7 | 7.33 | 262.7 | 3.900 | 4.085 | 7.087 | 2.0× slower |
| typed | corpus | haus parseAll + decode | 73.8 | 20.20 | 97.6 | 10.747 | 11.114 | 22.301 | 5.6× slower |
| typed | per doc | JSON.parse + Zod | 136.5 | 11.20 | 173.0 | 5.960 | 6.362 | 12.434 | 3.6× slower |
| typed | per doc | JSON.parse + Ajv | 297.4 | 5.14 | 367.8 | 2.735 | 2.709 | 3.825 | 1.67× slower |
| typed | per doc | JSON.parse + TypeBox | 245.3 | 6.23 | 303.0 | 3.316 | 3.308 | 4.086 | 2.0× slower |
| typed | per doc | haus parse + decode (h.parse) | 114.0 | 13.05 | 158.4 | 6.941 | 6.790 | 14.589 | 4.2× slower |
| write | corpus | JSON.stringify | 455.8 | 3.36 | 565.4 | 1.786 | 1.752 | 2.739 | baseline |
| write | corpus | fast-json-stringify | 173.6 | 8.48 | 233.1 | 4.509 | 4.849 | 9.008 | 2.5× slower |
| write | corpus | haus format minimised | 175.3 | 8.50 | 236.1 | 4.521 | 4.222 | 13.337 | 2.5× slower |
| write | corpus | haus h.stringify minimised (typed) | 196.3 | 7.31 | 269.3 | 3.887 | 3.644 | 7.597 | 2.2× slower |
| write | per doc | JSON.stringify | 963.6 | 1.59 | 1196.0 | 0.844 | 0.831 | 1.382 | baseline |
| write | per doc | fast-json-stringify | 303.4 | 4.85 | 391.5 | 2.579 | 2.559 | 3.792 | 3.1× slower |
| write | per doc | haus stringify minimised | 237.3 | 6.27 | 304.3 | 3.336 | 3.348 | 4.537 | 4.0× slower |
| write | per doc | haus h.stringify minimised (typed) | 210.7 | 6.80 | 281.6 | 3.617 | 3.580 | 6.593 | 4.3× slower |
| write | per doc | haus stringify compact | 257.2 | 6.06 | 314.3 | 3.221 | 3.180 | 3.979 | 3.8× slower |

haus typed against JSON with the same schema (TypeScript): the validators and the writer are built from the JSON Schema convert derives from the haus schema (`corpus/<source>.schema.json`). Before timing, every validator accepted every document and rejected 5 mutated (type), 5 mutated (missing), 5 mutated (enum), 5 mutated (format); the typed haus write writes other text than the document (members in the schema's order, members it doesn't list dropped) for 176 documents, fast-json-stringify writes other text than JSON.stringify for 246. zod 4.6.7, ajv 8.20.0, ajv-formats 3.0.1, typebox 1.4.4, fast-json-stringify 7.3.1.

| Task | Input | haus | JSON | JSON MB/s | haus MB/s | haus vs JSON |
|---|---|---|---|---:|---:|---:|
| typed (parse + check) | corpus | haus parseAll + decode | JSON.parse | 424.8 | 73.8 | 5.6× slower |
| typed (parse + check) | corpus | haus parseAll + decode | JSON.parse + Zod | 113.9 | 73.8 | 1.50× slower |
| typed (parse + check) | corpus | haus parseAll + decode | JSON.parse + Ajv | 222.2 | 73.8 | 2.9× slower |
| typed (parse + check) | corpus | haus parseAll + decode | JSON.parse + TypeBox | 208.7 | 73.8 | 2.8× slower |
| typed (parse + check) | per doc | haus parse + decode (h.parse) | JSON.parse | 495.8 | 114.0 | 4.2× slower |
| typed (parse + check) | per doc | haus parse + decode (h.parse) | JSON.parse + Zod | 136.5 | 114.0 | 1.16× slower |
| typed (parse + check) | per doc | haus parse + decode (h.parse) | JSON.parse + Ajv | 297.4 | 114.0 | 2.5× slower |
| typed (parse + check) | per doc | haus parse + decode (h.parse) | JSON.parse + TypeBox | 245.3 | 114.0 | 2.1× slower |
| typed write | corpus | haus h.stringify minimised (typed) | JSON.stringify | 455.8 | 196.3 | 2.2× slower |
| typed write | corpus | haus h.stringify minimised (typed) | fast-json-stringify | 173.6 | 196.3 | 1.16× faster |
| typed write | per doc | haus h.stringify minimised (typed) | JSON.stringify | 963.6 | 210.7 | 4.3× slower |
| typed write | per doc | haus h.stringify minimised (typed) | fast-json-stringify | 303.4 | 210.7 | 1.40× slower |

### Rust

AMD EPYC-Milan Processor (4 cores, 15 GB), linux 6.8.0-155-generic x64, rustc 1.99.0 (b940084d7 2026-09-28). criterion 0.8.2, 3000 ms per task after 1000 ms warm-up.
p75 and p99 are over criterion's samples (each the mean of a batch of calls). serde_json's `Value` wrote 0 documents back as another document (numbers in another spelling; it also sorts members, which isn't counted).

| Task | Input | Implementation | MB/s | µs / doc | ops/s | mean ms | p75 ms | p99 ms | vs JSON |
|---|---|---|---:|---:|---:|---:|---:|---:|---|
| parse | corpus | serde_json::from_str (Value) | 279.7 | 5.47 | 343.6 | 2.910 | 2.919 | 2.939 | baseline |
| parse | corpus | haus::parse | 238.9 | 6.24 | 301.5 | 3.317 | 3.329 | 3.355 | 1.14× slower |
| parse | per doc | serde_json::from_str (Value) | 295.7 | 5.17 | 363.5 | 2.751 | 2.772 | 2.803 | baseline |
| parse | per doc | haus::parse | 234.1 | 6.36 | 295.7 | 3.382 | 3.397 | 3.450 | 1.23× slower |
| typed | corpus | haus::parse + Schema::decode | 109.0 | 13.67 | 137.5 | 7.274 | 7.292 | 7.393 | 2.5× slower |
| typed | per doc | haus::parse + Schema::decode | 103.4 | 14.39 | 130.6 | 7.656 | 7.694 | 7.783 | 2.8× slower |
| write | corpus | serde_json::to_string | 1279.5 | 1.20 | 1572.2 | 0.636 | 0.645 | 0.662 | baseline |
| write | corpus | haus::to_string_minimised (stream) | 1012.6 | 1.47 | 1277.6 | 0.783 | 0.787 | 0.813 | 1.23× slower |
| write | per doc | serde_json::to_string | 1071.4 | 1.43 | 1317.4 | 0.759 | 0.762 | 0.775 | baseline |
| write | per doc | haus::to_string_minimised | 1052.9 | 1.41 | 1330.2 | 0.752 | 0.755 | 0.760 | ≈ equal |
| write | per doc | haus::to_string (compact) | 1091.0 | 1.43 | 1316.7 | 0.759 | 0.767 | 0.789 | ≈ equal |

### Go

AMD EPYC-Milan Processor (4 cores, 15 GB), linux 6.8.0-155-generic x64, go1.27.4, GC between tasks: yes. testing.Benchmark (b.Loop), 3000 ms per task after 1000 ms warm-up.
p75 and p99 are over the samples (each the mean of one testing.Benchmark run); allocations are testing's (-benchmem). encoding/json through `any` wrote 6 documents back as another document (numbers as float64; it also sorts members, which isn't counted).

| Task | Input | Implementation | MB/s | µs / doc | ops/s | mean ms | p75 ms | p99 ms | allocs / doc | KB allocated / doc | vs JSON |
|---|---|---|---:|---:|---:|---:|---:|---:|---:|---:|---|
| parse | corpus | encoding/json Unmarshal into any | 113.7 | 13.45 | 139.7 | 7.156 | 7.261 | 7.308 | 116 | 5.7 | baseline |
| parse | corpus | goccy/go-json Unmarshal into any | 368.8 | 4.15 | 453.2 | 2.207 | 2.240 | 2.257 | 95 | 4.4 | 3.2× faster |
| parse | corpus | haus.ParseAll | 281.1 | 5.30 | 354.7 | 2.820 | 2.837 | 2.863 | 50 | 5.3 | 2.5× faster |
| parse | per doc | encoding/json Unmarshal into any | 109.6 | 13.95 | 134.7 | 7.424 | 7.503 | 7.643 | 117 | 5.7 | baseline |
| parse | per doc | goccy/go-json Unmarshal into any | 361.4 | 4.23 | 444.3 | 2.251 | 2.288 | 2.336 | 96 | 4.4 | 3.3× faster |
| parse | per doc | haus.Parse | 264.6 | 5.62 | 334.3 | 2.992 | 3.031 | 3.074 | 52 | 5.4 | 2.5× faster |
| typed | corpus | haus.ParseAll + Type.Decode | 217.1 | 6.86 | 273.9 | 3.650 | 3.694 | 3.738 | 52 | 5.6 | 1.96× faster |
| typed | per doc | encoding/json Unmarshal into the Go types | 186.8 | 8.19 | 229.6 | 4.355 | 4.486 | 4.705 | 37 | 2.4 | 1.70× faster |
| typed | per doc | goccy/go-json Unmarshal into the Go types | 427.0 | 3.58 | 525.1 | 1.905 | 1.936 | 1.987 | 42 | 2.9 | 3.9× faster |
| typed | per doc | haus Type.Parse (haus.Parse + Type.Decode) | 204.7 | 7.27 | 258.6 | 3.868 | 3.916 | 3.963 | 53 | 5.7 | 1.92× faster |
| write | corpus | encoding/json Marshal of any | 271.6 | 5.64 | 333.6 | 2.998 | 3.038 | 3.180 | 1 | 1.7 | baseline |
| write | corpus | goccy/go-json Marshal of any | 464.4 | 3.30 | 570.3 | 1.753 | 1.776 | 1.795 | 0 | 1.6 | 1.71× faster |
| write | corpus | haus.FormatValues (minimised, a stream) | 835.4 | 1.78 | 1054.0 | 0.949 | 0.977 | 1.017 | 0 | 1.5 | 3.2× faster |
| write | per doc | encoding/json Marshal of any | 197.9 | 7.73 | 243.2 | 4.111 | 4.184 | 4.248 | 21 | 4.3 | baseline |
| write | per doc | goccy/go-json Marshal of any | 441.1 | 3.47 | 542.1 | 1.845 | 1.858 | 1.893 | 1 | 1.6 | 2.2× faster |
| write | per doc | encoding/json Marshal of the Go types | 303.1 | 4.84 | 388.3 | 2.576 | 2.606 | 2.682 | 5 | 3.8 | 1.60× faster |
| write | per doc | goccy/go-json Marshal of the Go types | 704.0 | 2.08 | 902.0 | 1.109 | 1.117 | 1.154 | 1 | 1.5 | 3.7× faster |
| write | per doc | haus.FormatValue (minimised) | 757.6 | 1.97 | 956.5 | 1.045 | 1.062 | 1.097 | 1 | 1.5 | 3.9× faster |
| write | per doc | haus.FormatValue (compact) | 772.5 | 2.02 | 931.7 | 1.073 | 1.085 | 1.112 | 1 | 1.6 | 3.8× faster |
| write | per doc | haus Type.Format minimised (typed: Type.Encode + FormatValue in one pass) | 497.1 | 2.88 | 652.0 | 1.534 | 1.549 | 1.589 | 2 | 1.6 | 2.7× faster |

haus typed against JSON with the same schema (Go): the Go types (decoded and encoded by encoding/json and by goccy/go-json) are generated from the JSON Schema convert derives from the haus schema (`corpus/<source>.schema.json`). Before timing, every baseline accepted every document and rejected 0 of 5 mutated (enum), 5 of 5 mutated (format), 0 of 5 mutated (missing), 5 of 5 mutated (type); the typed haus write writes other text than the document (members in the schema's order, members it doesn't list dropped) for 35 documents, encoding/json's write of the Go types other text than the document for 244; the typed JSON round trip (decode into the Go types, encode) gives the members the schema lists with the same values, but encoding/json rounds numbers in 0, respells date-times in 4 and drops optional members that are null in 54 documents; goccy/go-json rounds numbers in 0, respells date-times in 4 and drops optional members that are null in 54 documents. encoding/json go1.27.4, goccy/go-json v0.12.0.

| Task | Input | haus | JSON | JSON MB/s | haus MB/s | haus vs JSON |
|---|---|---|---|---:|---:|---:|
| typed (parse + check) | corpus | haus.ParseAll + Type.Decode | encoding/json Unmarshal into any | 113.7 | 217.1 | 1.96× faster |
| typed (parse + check) | corpus | haus.ParseAll + Type.Decode | goccy/go-json Unmarshal into any | 368.8 | 217.1 | 1.65× slower |
| typed (parse + check) | per doc | haus Type.Parse (haus.Parse + Type.Decode) | encoding/json Unmarshal into any | 109.6 | 204.7 | 1.92× faster |
| typed (parse + check) | per doc | haus Type.Parse (haus.Parse + Type.Decode) | goccy/go-json Unmarshal into any | 361.4 | 204.7 | 1.72× slower |
| typed (parse + check) | per doc | haus Type.Parse (haus.Parse + Type.Decode) | encoding/json Unmarshal into the Go types | 186.8 | 204.7 | 1.13× faster |
| typed (parse + check) | per doc | haus Type.Parse (haus.Parse + Type.Decode) | goccy/go-json Unmarshal into the Go types | 427.0 | 204.7 | 2.0× slower |

### Python

AMD EPYC-Milan Processor (4 cores, 15 GB), linux 6.8.0-155-generic x64, CPython 3.14.10, GC between tasks: yes. time.perf_counter_ns (equal batches), 3000 ms per task after 500 ms warm-up.
p75 and p99 are over the samples (each the mean of a batch of calls). The Python binding has no compact or minimised writer yet: haus's write is `haus.canonical` (minimised, keys sorted). json.loads → json.dumps wrote 0 documents back as another document (numbers as float).

| Task | Input | Implementation | MB/s | µs / doc | ops/s | mean ms | p75 ms | p99 ms | vs JSON |
|---|---|---|---:|---:|---:|---:|---:|---:|---|
| parse | corpus | json.loads | 170.8 | 8.95 | 209.9 | 4.764 | 4.662 | 5.974 | baseline |
| parse | corpus | orjson.loads | 347.8 | 4.40 | 427.4 | 2.340 | 2.650 | 3.010 | 2.0× faster |
| parse | corpus | haus.parse_all | 125.7 | 11.86 | 158.5 | 6.307 | 6.334 | 6.394 | 1.32× slower |
| parse | per doc | json.loads | 189.8 | 8.05 | 233.4 | 4.285 | 4.116 | 5.772 | baseline |
| parse | per doc | orjson.loads | 337.9 | 4.52 | 415.5 | 2.407 | 2.236 | 3.188 | 1.78× faster |
| parse | per doc | haus.parse | 99.5 | 14.95 | 125.7 | 7.955 | 9.445 | 9.630 | 1.86× slower |
| typed | corpus | haus.parse_all + SchemaType.decode | 42.7 | 34.91 | 53.8 | 18.574 | 18.123 | 23.133 | 3.9× slower |
| typed | per doc | SchemaType.parse | 40.3 | 36.95 | 50.9 | 19.658 | 19.387 | 25.443 | 4.6× slower |
| typed | per doc | pydantic TypeAdapter.validate_json (strict) | 145.5 | 10.51 | 178.9 | 5.590 | 6.688 | 7.269 | 1.30× slower |
| typed | per doc | msgspec.json.Decoder(type).decode | 430.0 | 3.56 | 528.7 | 1.892 | 1.818 | 2.539 | 2.3× faster |
| write | corpus | json.dumps | 265.9 | 5.75 | 326.7 | 3.061 | 3.043 | 3.418 | baseline |
| write | corpus | orjson.dumps | 2302.9 | 0.66 | 2829.7 | 0.353 | 0.355 | 0.359 | 8.7× faster |
| write | corpus | haus.canonical (each, a stream) | 269.5 | 5.53 | 340.0 | 2.941 | 2.964 | 2.989 | ≈ equal |
| write | per doc | json.dumps | 203.4 | 7.52 | 250.1 | 3.998 | 4.015 | 4.038 | baseline |
| write | per doc | orjson.dumps | 1942.1 | 0.79 | 2387.9 | 0.419 | 0.421 | 0.424 | 9.5× faster |
| write | per doc | haus.canonical | 295.2 | 5.04 | 372.9 | 2.681 | 2.687 | 2.703 | 1.49× faster |
| write | per doc | SchemaType.canonical (typed) | 35.9 | 39.92 | 47.1 | 21.236 | 21.467 | 21.726 | 5.3× slower |
| write | per doc | pydantic TypeAdapter.dump_json (typed) | 324.3 | 4.54 | 414.4 | 2.413 | 2.419 | 2.426 | 1.66× faster |
| write | per doc | msgspec.json.Encoder.encode (typed) | 1076.1 | 1.37 | 1375.2 | 0.727 | 0.729 | 0.732 | 5.5× faster |

haus typed against JSON with the same schema (Python): the validators and the writer are built from the JSON Schema convert derives from the haus schema (`corpus/<source>.schema.json`). Before timing, every validator accepted every document and rejected 5 mutated (type), 5 mutated (missing), 5 mutated (enum), 5 mutated (format); the typed haus write writes other text than the document (members in the schema's order, members it doesn't list dropped) for 35 documents, pydantic or msgspec writes other text than the document for 190. orjson 3.13.0, pydantic 2.14.3, msgspec 0.22.0.

| Task | Input | haus | JSON | JSON MB/s | haus MB/s | haus vs JSON |
|---|---|---|---|---:|---:|---:|
| typed (parse + check) | corpus | haus.parse_all + SchemaType.decode | json.loads | 170.8 | 42.7 | 3.9× slower |
| typed (parse + check) | corpus | haus.parse_all + SchemaType.decode | orjson.loads | 347.8 | 42.7 | 7.9× slower |
| typed (parse + check) | per doc | SchemaType.parse | json.loads | 189.8 | 40.3 | 4.6× slower |
| typed (parse + check) | per doc | SchemaType.parse | orjson.loads | 337.9 | 40.3 | 8.2× slower |
| typed (parse + check) | per doc | SchemaType.parse | pydantic TypeAdapter.validate_json (strict) | 145.5 | 40.3 | 3.5× slower |
| typed (parse + check) | per doc | SchemaType.parse | msgspec.json.Decoder(type).decode | 430.0 | 40.3 | 10.4× slower |
| typed write | per doc | SchemaType.canonical (typed) | json.dumps | 203.4 | 35.9 | 5.3× slower |
| typed write | per doc | SchemaType.canonical (typed) | orjson.dumps | 1942.1 | 35.9 | 50.7× slower |
| typed write | per doc | SchemaType.canonical (typed) | pydantic TypeAdapter.dump_json (typed) | 324.3 | 35.9 | 8.8× slower |
| typed write | per doc | SchemaType.canonical (typed) | msgspec.json.Encoder.encode (typed) | 1076.1 | 35.9 | 29.2× slower |

### JVM

AMD EPYC-Milan Processor (4 cores, 15 GB), linux 6.8.0-155-generic x64, java 25.0.5.1+2-LTS (OpenJDK 64-Bit Server VM, Eclipse Adoptium), GC between tasks: yes. JMH 1.37 (average time; 1 round, a fork per task and round), 3000 ms per task after 2000 ms warm-up.
p75 and p99 are over the samples (each the mean of one JMH iteration, of every round); bytes allocated are JMH's gc profiler's (gc.alloc.rate.norm), the number of allocations isn't counted. Jackson's `JsonNode` tree wrote 0 documents back as another document (floating-point numbers as double).

| Task | Input | Implementation | MB/s | µs / doc | ops/s | mean ms | p75 ms | p99 ms | KB allocated / doc | vs JSON |
|---|---|---|---:|---:|---:|---:|---:|---:|---:|---|
| parse | corpus | ObjectMapper.readTree (JsonNode) | 519.2 | 2.95 | 638.0 | 1.567 | 1.576 | 1.629 | 4.6 | baseline |
| parse | corpus | Haus.parseAll | 474.7 | 3.14 | 598.9 | 1.670 | 1.694 | 1.782 | 6.2 | 1.07× slower |
| parse | per doc | ObjectMapper.readTree (JsonNode) | 477.7 | 3.20 | 587.4 | 1.703 | 1.719 | 1.770 | 5.4 | baseline |
| parse | per doc | Haus.parse | 455.6 | 3.27 | 575.6 | 1.737 | 1.764 | 1.872 | 6.9 | ≈ equal |
| typed | corpus | Haus.parseAll + SchemaType.decode | 291.5 | 5.11 | 367.8 | 2.719 | 2.732 | 2.803 | 7.2 | 1.73× slower |
| typed | per doc | Haus.parse + SchemaType.decode | 290.2 | 5.13 | 366.6 | 2.728 | 2.762 | 2.825 | 7.9 | 1.60× slower |
| write | corpus | ObjectMapper.writeValueAsString | 526.0 | 2.91 | 646.3 | 1.547 | 1.557 | 1.560 | 10.4 | baseline |
| write | corpus | Haus.writeAll (minimised, a stream) | 554.1 | 2.69 | 699.1 | 1.430 | 1.437 | 1.442 | 11.6 | 1.08× faster |
| write | per doc | ObjectMapper.writeValueAsString | 578.1 | 2.64 | 710.8 | 1.407 | 1.420 | 1.423 | 2.9 | baseline |
| write | per doc | Haus.write (minimised) | 574.1 | 2.59 | 724.8 | 1.380 | 1.397 | 1.450 | 5.9 | ≈ equal |
| write | per doc | Haus.write (compact) | 577.1 | 2.70 | 696.1 | 1.437 | 1.451 | 1.499 | 6.2 | ≈ equal |
| write | per doc | SchemaType.encode + Haus.write (minimised) (typed) | 309.5 | 4.63 | 405.8 | 2.464 | 2.476 | 2.529 | 6.5 | 1.75× slower |
| write | per doc | ObjectMapper.writeValueAsString (members sorted) | 379.6 | 4.03 | 466.8 | 2.142 | 2.149 | 2.154 | 4.5 | 1.52× slower |
| write | per doc | Haus.canonical | 409.1 | 3.64 | 516.9 | 1.935 | 1.948 | 2.011 | 6.3 | 1.38× slower |

### Zig

unknown (4 cores, 0 GB), linux 6.8.0-155-generic x64, zig 0.17.1 (fast). own timer (std.Io awake clock): warm-up, then equal batches, 3000 ms per task after 1000 ms warm-up.
p75 and p99 are over the samples (each the mean of a batch of calls). gh-archive is not measured (personal data). std.json's `Value` wrote 6 documents back as another document (numbers as i64 or f64).

| Task | Input | Implementation | MB/s | µs / doc | ops/s | mean ms | p75 ms | p99 ms | vs JSON |
|---|---|---|---:|---:|---:|---:|---:|---:|---|
| parse | corpus | std.json.parseFromSlice (Value) | 147.5 | 10.37 | 181.2 | 5.517 | 5.538 | 5.586 | baseline |
| parse | corpus | haus.parseAll | 252.1 | 5.91 | 318.0 | 3.144 | 3.153 | 3.186 | 1.75× faster |
| parse | per doc | std.json.parseFromSlice (Value) | 222.4 | 6.87 | 273.5 | 3.657 | 3.674 | 3.807 | baseline |
| parse | per doc | haus.parse | 351.7 | 4.23 | 444.3 | 2.251 | 2.261 | 2.279 | 1.62× faster |
| typed | corpus | haus.parseAll + decoding.decode | 140.6 | 10.60 | 177.3 | 5.639 | 5.735 | 5.832 | ≈ equal |
| typed | per doc | decoding.decodeText (parse + decode) | 163.5 | 9.10 | 206.5 | 4.842 | 4.865 | 4.974 | 1.32× slower |
| write | corpus | std.json.Stringify.valueAlloc | 385.5 | 3.97 | 473.6 | 2.111 | 2.119 | 2.191 | baseline |
| write | corpus | haus.stringifyAll minimised (stream) | 305.4 | 4.88 | 385.3 | 2.596 | 2.607 | 2.646 | 1.23× slower |
| write | per doc | std.json.Stringify.valueAlloc | 458.7 | 3.33 | 564.0 | 1.773 | 1.780 | 1.820 | baseline |
| write | per doc | haus.stringify minimised | 358.7 | 4.15 | 453.2 | 2.207 | 2.211 | 2.243 | 1.24× slower |
| write | per doc | haus.stringify compact | 367.6 | 4.24 | 443.7 | 2.254 | 2.260 | 2.273 | 1.27× slower |
| write | per doc | decoding.encode + haus.stringify minimised (typed) | 151.0 | 9.48 | 198.2 | 5.045 | 5.075 | 5.258 | 2.8× slower |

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
|---|---|---:|---:|---:|---|---:|---:|---:|---:|---:|---|---:|---|
| parse | corpus | 78.4 | 2.4× slower | 101.2 | 1.11× slower | 172.8 | 3.8× faster | 48.0 | 1.80× slower | 307.8 | 1.15× faster | 144.4 | 1.93× faster |
| parse | per doc | 76.5 | 2.4× slower | 124.1 | 1.28× slower | 146.1 | 3.5× faster | 36.9 | 1.81× slower | 323.5 | 1.16× faster | 214.4 | 1.48× faster |
| typed | corpus | 41.1 | 4.6× slower | 48.1 | 2.3× slower | 118.1 | 2.6× faster | 14.3 | 6.1× slower | 190.4 | 1.41× slower | 33.1 | 2.3× slower |
| typed | per doc | 51.2 | 3.6× slower | 47.2 | 3.4× slower | 100.9 | 2.4× faster | 14.5 | 4.6× slower | 201.3 | 1.38× slower | 107.5 | 1.35× slower |
| write minimised | corpus | 96.0 | 6.4× slower | 613.2 | 1.28× slower | 664.9 | 4.2× faster |  |  | 466.4 | 1.16× faster | 321.4 | 1.07× faster |
| write minimised | per doc | 112.7 | 4.3× slower | 668.5 | ≈ equal | 533.9 | 4.6× faster |  |  | 437.1 | ≈ equal | 442.9 | 1.08× faster |
| write compact | per doc | 126.7 | 4.4× slower | 745.1 | ≈ equal | 566.4 | 4.3× faster |  |  | 448.1 | 1.09× slower | 476.8 | ≈ equal |
| write canonical | corpus |  |  |  |  |  |  | 182.5 | 1.34× faster |  |  |  |  |
| write canonical | per doc |  |  |  |  |  |  | 182.7 | 2.3× faster | 360.8 | 1.19× slower |  |  |

### TypeScript

AMD EPYC-Milan Processor (4 cores, 15 GB), linux 6.8.0-155-generic x64, node 26.13.1, GC between tasks: yes. tinybench 6.2.3, 2000 ms per task after 500 ms warm-up.
JSON.parse → JSON.stringify changed the text of 0 documents (numbers a JS number can't hold exactly).

| Task | Input | Implementation | MB/s | µs / doc | ops/s | mean ms | p75 ms | p99 ms | vs JSON |
|---|---|---|---:|---:|---:|---:|---:|---:|---|
| parse | corpus | JSON.parse | 215.1 | 1.83 | 2292.2 | 0.438 | 0.438 | 0.517 | baseline |
| parse | corpus | haus parseAll | 78.4 | 4.45 | 960.6 | 1.063 | 1.019 | 1.825 | 2.4× slower |
| parse | per doc | JSON.parse | 207.7 | 1.89 | 2215.7 | 0.453 | 0.455 | 0.504 | baseline |
| parse | per doc | haus parse | 76.5 | 4.53 | 934.7 | 1.083 | 1.057 | 1.382 | 2.4× slower |
| typed | corpus | JSON.parse + Zod | 39.2 | 10.07 | 418.2 | 2.406 | 2.393 | 3.246 | 5.5× slower |
| typed | corpus | JSON.parse + Ajv | 96.1 | 4.10 | 1025.5 | 0.980 | 0.976 | 1.494 | 2.2× slower |
| typed | corpus | JSON.parse + TypeBox | 79.9 | 4.93 | 852.4 | 1.179 | 1.168 | 1.668 | 2.7× slower |
| typed | corpus | haus parseAll + decode | 41.1 | 8.48 | 503.1 | 2.027 | 1.953 | 3.559 | 4.6× slower |
| typed | per doc | JSON.parse + Zod | 38.8 | 10.14 | 414.1 | 2.424 | 2.398 | 2.994 | 5.4× slower |
| typed | per doc | JSON.parse + Ajv | 88.7 | 4.43 | 946.6 | 1.059 | 1.054 | 1.392 | 2.3× slower |
| typed | per doc | JSON.parse + TypeBox | 74.2 | 5.30 | 794.3 | 1.267 | 1.248 | 1.748 | 2.8× slower |
| typed | per doc | haus parse + decode (h.parse) | 51.2 | 6.78 | 775.7 | 1.620 | 1.248 | 11.007 | 3.6× slower |
| write | corpus | JSON.stringify | 696.7 | 0.57 | 7455.3 | 0.135 | 0.136 | 0.178 | baseline |
| write | corpus | fast-json-stringify | 72.1 | 5.46 | 777.7 | 1.305 | 1.266 | 2.265 | 9.6× slower |
| write | corpus | haus format minimised | 96.0 | 3.63 | 1173.5 | 0.869 | 0.839 | 1.717 | 6.4× slower |
| write | corpus | haus h.stringify minimised (typed) | 116.1 | 3.00 | 1429.1 | 0.717 | 0.687 | 1.700 | 5.3× slower |
| write | per doc | JSON.stringify | 550.2 | 0.71 | 5880.9 | 0.171 | 0.172 | 0.190 | baseline |
| write | per doc | fast-json-stringify | 73.0 | 5.38 | 784.1 | 1.287 | 1.260 | 2.169 | 7.5× slower |
| write | per doc | haus stringify minimised | 112.7 | 3.08 | 1376.0 | 0.735 | 0.720 | 0.989 | 4.3× slower |
| write | per doc | haus h.stringify minimised (typed) | 119.8 | 2.89 | 1463.3 | 0.691 | 0.678 | 0.982 | 4.0× slower |
| write | per doc | haus stringify compact | 126.7 | 3.11 | 1355.9 | 0.744 | 0.731 | 0.988 | 4.4× slower |

haus typed against JSON with the same schema (TypeScript): the validators and the writer are built from the JSON Schema convert derives from the haus schema (`corpus/<source>.schema.json`). Before timing, every validator accepted every document and rejected 5 mutated (type), 5 mutated (missing), 0 mutated (enum), 0 mutated (format); the typed haus write writes other text than the document (members in the schema's order, members it doesn't list dropped) for 205 documents, fast-json-stringify writes other text than JSON.stringify for 229. zod 4.6.7, ajv 8.20.0, ajv-formats 3.0.1, typebox 1.4.4, fast-json-stringify 7.3.1.

| Task | Input | haus | JSON | JSON MB/s | haus MB/s | haus vs JSON |
|---|---|---|---|---:|---:|---:|
| typed (parse + check) | corpus | haus parseAll + decode | JSON.parse | 215.1 | 41.1 | 4.6× slower |
| typed (parse + check) | corpus | haus parseAll + decode | JSON.parse + Zod | 39.2 | 41.1 | 1.19× faster |
| typed (parse + check) | corpus | haus parseAll + decode | JSON.parse + Ajv | 96.1 | 41.1 | 2.1× slower |
| typed (parse + check) | corpus | haus parseAll + decode | JSON.parse + TypeBox | 79.9 | 41.1 | 1.72× slower |
| typed (parse + check) | per doc | haus parse + decode (h.parse) | JSON.parse | 207.7 | 51.2 | 3.6× slower |
| typed (parse + check) | per doc | haus parse + decode (h.parse) | JSON.parse + Zod | 38.8 | 51.2 | 1.50× faster |
| typed (parse + check) | per doc | haus parse + decode (h.parse) | JSON.parse + Ajv | 88.7 | 51.2 | 1.53× slower |
| typed (parse + check) | per doc | haus parse + decode (h.parse) | JSON.parse + TypeBox | 74.2 | 51.2 | 1.28× slower |
| typed write | corpus | haus h.stringify minimised (typed) | JSON.stringify | 696.7 | 116.1 | 5.3× slower |
| typed write | corpus | haus h.stringify minimised (typed) | fast-json-stringify | 72.1 | 116.1 | 1.82× faster |
| typed write | per doc | haus h.stringify minimised (typed) | JSON.stringify | 550.2 | 119.8 | 4.0× slower |
| typed write | per doc | haus h.stringify minimised (typed) | fast-json-stringify | 73.0 | 119.8 | 1.86× faster |

### Rust

AMD EPYC-Milan Processor (4 cores, 15 GB), linux 6.8.0-155-generic x64, rustc 1.99.0 (b940084d7 2026-09-28). criterion 0.8.2, 3000 ms per task after 1000 ms warm-up.
p75 and p99 are over criterion's samples (each the mean of a batch of calls). serde_json's `Value` wrote 0 documents back as another document (numbers in another spelling; it also sorts members, which isn't counted).

| Task | Input | Implementation | MB/s | µs / doc | ops/s | mean ms | p75 ms | p99 ms | vs JSON |
|---|---|---|---:|---:|---:|---:|---:|---:|---|
| parse | corpus | serde_json::from_str (Value) | 126.9 | 3.11 | 1347.0 | 0.742 | 0.744 | 0.753 | baseline |
| parse | corpus | haus::parse | 101.2 | 3.45 | 1214.1 | 0.824 | 0.825 | 0.845 | 1.11× slower |
| parse | per doc | serde_json::from_str (Value) | 180.2 | 2.18 | 1917.3 | 0.522 | 0.526 | 0.535 | baseline |
| parse | per doc | haus::parse | 124.1 | 2.79 | 1497.3 | 0.668 | 0.671 | 0.680 | 1.28× slower |
| typed | corpus | haus::parse + Schema::decode | 48.1 | 7.25 | 576.8 | 1.734 | 1.747 | 1.765 | 2.3× slower |
| typed | per doc | haus::parse + Schema::decode | 47.2 | 7.35 | 569.4 | 1.756 | 1.759 | 1.768 | 3.4× slower |
| write | corpus | serde_json::to_string | 889.0 | 0.44 | 9432.7 | 0.106 | 0.107 | 0.109 | baseline |
| write | corpus | haus::to_string_minimised (stream) | 613.2 | 0.57 | 7357.1 | 0.136 | 0.136 | 0.140 | 1.28× slower |
| write | per doc | serde_json::to_string | 762.4 | 0.52 | 8109.9 | 0.123 | 0.124 | 0.128 | baseline |
| write | per doc | haus::to_string_minimised | 668.5 | 0.52 | 8067.1 | 0.124 | 0.124 | 0.126 | ≈ equal |
| write | per doc | haus::to_string (compact) | 745.1 | 0.53 | 7903.0 | 0.127 | 0.127 | 0.128 | ≈ equal |

### Go

AMD EPYC-Milan Processor (4 cores, 15 GB), linux 6.8.0-155-generic x64, go1.27.4, GC between tasks: yes. testing.Benchmark (b.Loop), 3000 ms per task after 1000 ms warm-up.
p75 and p99 are over the samples (each the mean of one testing.Benchmark run); allocations are testing's (-benchmem). encoding/json through `any` wrote 0 documents back as another document (numbers as float64; it also sorts members, which isn't counted).

| Task | Input | Implementation | MB/s | µs / doc | ops/s | mean ms | p75 ms | p99 ms | allocs / doc | KB allocated / doc | vs JSON |
|---|---|---|---:|---:|---:|---:|---:|---:|---:|---:|---|
| parse | corpus | encoding/json Unmarshal into any | 51.3 | 7.68 | 544.8 | 1.836 | 1.847 | 1.881 | 86 | 4.0 | baseline |
| parse | corpus | goccy/go-json Unmarshal into any | 139.9 | 2.82 | 1484.5 | 0.674 | 0.680 | 0.694 | 65 | 3.6 | 2.7× faster |
| parse | corpus | haus.ParseAll | 172.8 | 2.02 | 2073.1 | 0.482 | 0.485 | 0.490 | 36 | 1.8 | 3.8× faster |
| parse | per doc | encoding/json Unmarshal into any | 47.8 | 8.22 | 508.9 | 1.965 | 1.990 | 2.019 | 87 | 4.0 | baseline |
| parse | per doc | goccy/go-json Unmarshal into any | 134.9 | 2.92 | 1435.2 | 0.697 | 0.712 | 0.729 | 66 | 3.5 | 2.8× faster |
| parse | per doc | haus.Parse | 146.1 | 2.37 | 1762.6 | 0.567 | 0.571 | 0.574 | 38 | 1.8 | 3.5× faster |
| typed | corpus | haus.ParseAll + Type.Decode | 118.1 | 2.95 | 1417.4 | 0.706 | 0.712 | 0.724 | 38 | 2.0 | 2.6× faster |
| typed | per doc | encoding/json Unmarshal into the Go types | 55.2 | 7.13 | 587.2 | 1.703 | 1.709 | 1.720 | 27 | 1.9 | 1.15× faster |
| typed | per doc | goccy/go-json Unmarshal into the Go types | 115.5 | 3.41 | 1228.5 | 0.814 | 0.820 | 0.843 | 32 | 3.3 | 2.4× faster |
| typed | per doc | haus Type.Parse (haus.Parse + Type.Decode) | 100.9 | 3.44 | 1217.6 | 0.821 | 0.832 | 0.835 | 40 | 1.9 | 2.4× faster |
| write | corpus | encoding/json Marshal of any | 181.0 | 2.19 | 1914.6 | 0.522 | 0.524 | 0.538 | 1 | 0.4 | baseline |
| write | corpus | goccy/go-json Marshal of any | 236.0 | 1.68 | 2496.3 | 0.401 | 0.403 | 0.428 | 0 | 0.4 | 1.30× faster |
| write | corpus | haus.FormatValues (minimised, a stream) | 664.9 | 0.52 | 7977.1 | 0.125 | 0.126 | 0.129 | 0 | 0.4 | 4.2× faster |
| write | per doc | encoding/json Marshal of any | 130.3 | 3.03 | 1381.6 | 0.724 | 0.727 | 0.745 | 12 | 0.6 | baseline |
| write | per doc | goccy/go-json Marshal of any | 219.5 | 1.80 | 2327.4 | 0.430 | 0.433 | 0.437 | 1 | 0.4 | 1.68× faster |
| write | per doc | encoding/json Marshal of the Go types | 110.8 | 3.56 | 1176.0 | 0.850 | 0.852 | 0.884 | 7 | 0.9 | 1.17× slower |
| write | per doc | goccy/go-json Marshal of the Go types | 145.4 | 2.71 | 1544.0 | 0.648 | 0.651 | 0.661 | 2 | 0.8 | 1.12× faster |
| write | per doc | haus.FormatValue (minimised) | 533.9 | 0.65 | 6423.8 | 0.156 | 0.157 | 0.161 | 1 | 0.4 | 4.6× faster |
| write | per doc | haus.FormatValue (compact) | 566.4 | 0.70 | 5992.1 | 0.167 | 0.168 | 0.170 | 1 | 0.4 | 4.3× faster |
| write | per doc | haus Type.Format minimised (typed: Type.Encode + FormatValue in one pass) | 224.0 | 1.55 | 2699.0 | 0.371 | 0.372 | 0.378 | 3 | 0.5 | 1.95× faster |

haus typed against JSON with the same schema (Go): the Go types (decoded and encoded by encoding/json and by goccy/go-json) are generated from the JSON Schema convert derives from the haus schema (`corpus/<source>.schema.json`). Before timing, every baseline accepted every document and rejected 0 of 0 mutated (enum), 0 of 0 mutated (format), 5 of 5 mutated (missing), 5 of 5 mutated (type); the typed haus write writes other text than the document (members in the schema's order, members it doesn't list dropped) for 4 documents, encoding/json's write of the Go types other text than the document for 230; the typed JSON round trip (decode into the Go types, encode) gives the members the schema lists with the same values, but encoding/json rounds numbers in 0, respells date-times in 0 and drops optional members that are null in 0 documents; goccy/go-json rounds numbers in 0, respells date-times in 0 and drops optional members that are null in 0 documents. encoding/json go1.27.4, goccy/go-json v0.12.0.

| Task | Input | haus | JSON | JSON MB/s | haus MB/s | haus vs JSON |
|---|---|---|---|---:|---:|---|
| typed (parse + check) | corpus | haus.ParseAll + Type.Decode | encoding/json Unmarshal into any | 51.3 | 118.1 | 2.6× faster |
| typed (parse + check) | corpus | haus.ParseAll + Type.Decode | goccy/go-json Unmarshal into any | 139.9 | 118.1 | ≈ equal |
| typed (parse + check) | per doc | haus Type.Parse (haus.Parse + Type.Decode) | encoding/json Unmarshal into any | 47.8 | 100.9 | 2.4× faster |
| typed (parse + check) | per doc | haus Type.Parse (haus.Parse + Type.Decode) | goccy/go-json Unmarshal into any | 134.9 | 100.9 | 1.18× slower |
| typed (parse + check) | per doc | haus Type.Parse (haus.Parse + Type.Decode) | encoding/json Unmarshal into the Go types | 55.2 | 100.9 | 2.1× faster |
| typed (parse + check) | per doc | haus Type.Parse (haus.Parse + Type.Decode) | goccy/go-json Unmarshal into the Go types | 115.5 | 100.9 | ≈ equal |

### Python

AMD EPYC-Milan Processor (4 cores, 15 GB), linux 6.8.0-155-generic x64, CPython 3.14.10, GC between tasks: yes. time.perf_counter_ns (equal batches), 3000 ms per task after 500 ms warm-up.
p75 and p99 are over the samples (each the mean of a batch of calls). The Python binding has no compact or minimised writer yet: haus's write is `haus.canonical` (minimised, keys sorted). json.loads → json.dumps wrote 0 documents back as another document (numbers as float).

| Task | Input | Implementation | MB/s | µs / doc | ops/s | mean ms | p75 ms | p99 ms | vs JSON |
|---|---|---|---:|---:|---:|---:|---:|---:|---|
| parse | corpus | json.loads | 97.9 | 4.03 | 1038.8 | 0.963 | 0.972 | 0.998 | baseline |
| parse | corpus | orjson.loads | 142.1 | 2.78 | 1507.5 | 0.663 | 0.738 | 0.800 | 1.45× faster |
| parse | corpus | haus.parse_all | 48.0 | 7.27 | 575.8 | 1.737 | 1.938 | 2.088 | 1.80× slower |
| parse | per doc | json.loads | 75.6 | 5.20 | 803.9 | 1.244 | 1.361 | 1.390 | baseline |
| parse | per doc | orjson.loads | 155.0 | 2.54 | 1649.2 | 0.606 | 0.623 | 0.629 | 2.1× faster |
| parse | per doc | haus.parse | 36.9 | 9.41 | 444.8 | 2.248 | 2.218 | 2.744 | 1.81× slower |
| typed | corpus | haus.parse_all + SchemaType.decode | 14.3 | 24.42 | 171.4 | 5.836 | 6.504 | 6.571 | 6.1× slower |
| typed | per doc | SchemaType.parse | 14.5 | 23.84 | 175.5 | 5.697 | 5.504 | 6.593 | 4.6× slower |
| typed | per doc | pydantic TypeAdapter.validate_json (strict) | 29.9 | 13.15 | 318.1 | 3.144 | 3.437 | 3.560 | 2.5× slower |
| typed | per doc | msgspec.json.Decoder(type).decode | 142.6 | 2.76 | 1516.7 | 0.659 | 0.699 | 0.717 | 1.89× faster |
| write | corpus | json.dumps | 154.5 | 2.55 | 1639.3 | 0.610 | 0.614 | 0.630 | baseline |
| write | corpus | orjson.dumps | 1114.4 | 0.35 | 11824.6 | 0.085 | 0.085 | 0.086 | 7.2× faster |
| write | corpus | haus.canonical (each, a stream) | 182.5 | 1.91 | 2189.0 | 0.457 | 0.458 | 0.469 | 1.34× faster |
| write | per doc | json.dumps | 88.8 | 4.43 | 944.5 | 1.059 | 1.065 | 1.072 | baseline |
| write | per doc | orjson.dumps | 868.9 | 0.45 | 9243.3 | 0.108 | 0.109 | 0.109 | 9.8× faster |
| write | per doc | haus.canonical | 182.7 | 1.90 | 2204.5 | 0.454 | 0.454 | 0.457 | 2.3× faster |
| write | per doc | SchemaType.canonical (typed) | 11.1 | 31.31 | 133.6 | 7.483 | 7.497 | 7.646 | 7.1× slower |
| write | per doc | pydantic TypeAdapter.dump_json (typed) | 50.5 | 7.77 | 538.4 | 1.857 | 1.867 | 1.876 | 1.75× slower |
| write | per doc | msgspec.json.Encoder.encode (typed) | 684.6 | 0.57 | 7291.6 | 0.137 | 0.137 | 0.138 | 7.7× faster |

haus typed against JSON with the same schema (Python): the validators and the writer are built from the JSON Schema convert derives from the haus schema (`corpus/<source>.schema.json`). Before timing, every validator accepted every document and rejected 5 mutated (type), 5 mutated (missing); the typed haus write writes other text than the document (members in the schema's order, members it doesn't list dropped) for 4 documents, pydantic or msgspec writes other text than the document for 230. orjson 3.13.0, pydantic 2.14.3, msgspec 0.22.0.

| Task | Input | haus | JSON | JSON MB/s | haus MB/s | haus vs JSON |
|---|---|---|---|---:|---:|---:|
| typed (parse + check) | corpus | haus.parse_all + SchemaType.decode | json.loads | 97.9 | 14.3 | 6.1× slower |
| typed (parse + check) | corpus | haus.parse_all + SchemaType.decode | orjson.loads | 142.1 | 14.3 | 8.8× slower |
| typed (parse + check) | per doc | SchemaType.parse | json.loads | 75.6 | 14.5 | 4.6× slower |
| typed (parse + check) | per doc | SchemaType.parse | orjson.loads | 155.0 | 14.5 | 9.4× slower |
| typed (parse + check) | per doc | SchemaType.parse | pydantic TypeAdapter.validate_json (strict) | 29.9 | 14.5 | 1.81× slower |
| typed (parse + check) | per doc | SchemaType.parse | msgspec.json.Decoder(type).decode | 142.6 | 14.5 | 8.6× slower |
| typed write | per doc | SchemaType.canonical (typed) | json.dumps | 88.8 | 11.1 | 7.1× slower |
| typed write | per doc | SchemaType.canonical (typed) | orjson.dumps | 868.9 | 11.1 | 69.2× slower |
| typed write | per doc | SchemaType.canonical (typed) | pydantic TypeAdapter.dump_json (typed) | 50.5 | 11.1 | 4.0× slower |
| typed write | per doc | SchemaType.canonical (typed) | msgspec.json.Encoder.encode (typed) | 684.6 | 11.1 | 54.6× slower |

### JVM

AMD EPYC-Milan Processor (4 cores, 15 GB), linux 6.8.0-155-generic x64, java 25.0.5.1+2-LTS (OpenJDK 64-Bit Server VM, Eclipse Adoptium), GC between tasks: yes. JMH 1.37 (average time; 1 round, a fork per task and round), 3000 ms per task after 2000 ms warm-up.
p75 and p99 are over the samples (each the mean of one JMH iteration, of every round); bytes allocated are JMH's gc profiler's (gc.alloc.rate.norm), the number of allocations isn't counted. Jackson's `JsonNode` tree wrote 0 documents back as another document (floating-point numbers as double).

| Task | Input | Implementation | MB/s | µs / doc | ops/s | mean ms | p75 ms | p99 ms | KB allocated / doc | vs JSON |
|---|---|---|---:|---:|---:|---:|---:|---:|---:|---|
| parse | corpus | ObjectMapper.readTree (JsonNode) | 302.9 | 1.30 | 3213.4 | 0.311 | 0.324 | 0.350 | 3.3 | baseline |
| parse | corpus | Haus.parseAll | 307.8 | 1.13 | 3693.1 | 0.271 | 0.282 | 0.306 | 2.9 | 1.15× faster |
| parse | per doc | ObjectMapper.readTree (JsonNode) | 316.0 | 1.24 | 3361.1 | 0.298 | 0.295 | 0.321 | 4.3 | baseline |
| parse | per doc | Haus.parse | 323.5 | 1.07 | 3903.3 | 0.256 | 0.250 | 0.296 | 3.3 | 1.16× faster |
| typed | corpus | Haus.parseAll + SchemaType.decode | 190.4 | 1.83 | 2284.6 | 0.438 | 0.443 | 0.465 | 3.2 | 1.41× slower |
| typed | per doc | Haus.parse + SchemaType.decode | 201.3 | 1.72 | 2429.1 | 0.412 | 0.421 | 0.449 | 3.7 | 1.38× slower |
| write | corpus | ObjectMapper.writeValueAsString | 455.0 | 0.87 | 4827.9 | 0.207 | 0.209 | 0.215 | 1.3 | baseline |
| write | corpus | Haus.writeAll (minimised, a stream) | 466.4 | 0.75 | 5596.3 | 0.179 | 0.181 | 0.190 | 1.5 | 1.16× faster |
| write | per doc | ObjectMapper.writeValueAsString | 486.4 | 0.81 | 5174.6 | 0.193 | 0.195 | 0.200 | 1.1 | baseline |
| write | per doc | Haus.write (minimised) | 437.1 | 0.80 | 5259.5 | 0.190 | 0.195 | 0.207 | 1.7 | ≈ equal |
| write | per doc | Haus.write (compact) | 448.1 | 0.88 | 4740.6 | 0.211 | 0.215 | 0.231 | 1.9 | 1.09× slower |
| write | per doc | SchemaType.encode + Haus.write (minimised) (typed) | 251.8 | 1.38 | 3033.2 | 0.330 | 0.332 | 0.344 | 2.1 | 1.71× slower |
| write | per doc | ObjectMapper.writeValueAsString (members sorted) | 345.6 | 1.14 | 3676.6 | 0.272 | 0.279 | 0.303 | 2.7 | 1.41× slower |
| write | per doc | Haus.canonical | 360.8 | 0.96 | 4353.4 | 0.230 | 0.234 | 0.250 | 2.2 | 1.19× slower |

### Zig

unknown (4 cores, 0 GB), linux 6.8.0-155-generic x64, zig 0.17.1 (fast). own timer (std.Io awake clock): warm-up, then equal batches, 3000 ms per task after 1000 ms warm-up.
p75 and p99 are over the samples (each the mean of a batch of calls). gh-archive is not measured (personal data). std.json's `Value` wrote 0 documents back as another document (numbers as i64 or f64).

| Task | Input | Implementation | MB/s | µs / doc | ops/s | mean ms | p75 ms | p99 ms | vs JSON |
|---|---|---|---:|---:|---:|---:|---:|---:|---|
| parse | corpus | std.json.parseFromSlice (Value) | 84.7 | 4.66 | 898.2 | 1.113 | 1.119 | 1.126 | baseline |
| parse | corpus | haus.parseAll | 144.4 | 2.41 | 1732.7 | 0.577 | 0.580 | 0.582 | 1.93× faster |
| parse | per doc | std.json.parseFromSlice (Value) | 164.4 | 2.39 | 1749.0 | 0.572 | 0.573 | 0.577 | baseline |
| parse | per doc | haus.parse | 214.4 | 1.62 | 2586.8 | 0.387 | 0.387 | 0.389 | 1.48× faster |
| typed | corpus | haus.parseAll + decoding.decode | 33.1 | 10.53 | 397.4 | 2.516 | 2.525 | 2.536 | 2.3× slower |
| typed | per doc | decoding.decodeText (parse + decode) | 107.5 | 3.22 | 1297.8 | 0.771 | 0.773 | 0.777 | 1.35× slower |
| write | corpus | std.json.Stringify.valueAlloc | 341.0 | 1.16 | 3618.2 | 0.276 | 0.278 | 0.283 | baseline |
| write | corpus | haus.stringifyAll minimised (stream) | 321.4 | 1.09 | 3855.5 | 0.259 | 0.260 | 0.262 | 1.07× faster |
| write | per doc | std.json.Stringify.valueAlloc | 465.4 | 0.85 | 4951.2 | 0.202 | 0.204 | 0.206 | baseline |
| write | per doc | haus.stringify minimised | 442.9 | 0.78 | 5345.0 | 0.187 | 0.188 | 0.190 | 1.08× faster |
| write | per doc | haus.stringify compact | 476.8 | 0.83 | 5057.7 | 0.198 | 0.199 | 0.200 | ≈ equal |
| write | per doc | decoding.encode + haus.stringify minimised (typed) | 102.6 | 3.37 | 1240.3 | 0.806 | 0.808 | 0.839 | 4.0× slower |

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
|---|---|---:|---:|---:|---:|---:|---:|---:|---:|---:|---:|---:|---:|
| parse | corpus | 69.8 | 2.6× slower | 118.4 | 1.10× slower | 142.2 | 2.7× faster | 67.2 | 1.56× slower | 243.2 | 1.12× faster | 123.6 | 1.96× faster |
| parse | per doc | 70.0 | 2.5× slower | 112.3 | 1.35× slower | 139.3 | 2.7× faster | 59.1 | 1.46× slower | 237.8 | 1.07× faster | 165.6 | 2.8× faster |
| typed | corpus | 52.2 | 3.5× slower | 56.4 | 2.3× slower | 81.5 | 1.57× faster | 21.6 | 4.9× slower | 152.9 | 1.43× slower | 75.8 | 1.21× faster |
| typed | per doc | 72.4 | 2.4× slower | 54.9 | 2.8× slower | 93.5 | 1.79× faster | 21.2 | 4.1× slower | 160.2 | 1.38× slower | 47.5 | 1.23× slower |
| write minimised | corpus | 80.5 | 3.3× slower | 889.8 | 1.21× faster | 755.9 | 5.8× faster |  |  | 496.1 | 1.68× faster | 157.3 | 1.73× slower |
| write minimised | per doc | 135.4 | 1.79× slower | 903.6 | 1.37× faster | 713.3 | 5.6× faster |  |  | 409.8 | 1.26× faster | 183.6 | 1.83× slower |
| write compact | per doc | 160.2 | 1.66× slower | 1003.4 | 1.38× faster | 723.1 | 5.1× faster |  |  | 444.3 | 1.24× faster | 198.8 | 1.86× slower |
| write canonical | corpus |  |  |  |  |  |  | 217.8 | 2.2× faster |  |  |  |  |
| write canonical | per doc |  |  |  |  |  |  | 236.5 | 2.5× faster | 216.4 | 1.50× slower |  |  |

### TypeScript

AMD EPYC-Milan Processor (4 cores, 15 GB), linux 6.8.0-155-generic x64, node 26.13.1, GC between tasks: yes. tinybench 6.2.3, 2000 ms per task after 500 ms warm-up.
JSON.parse → JSON.stringify changed the text of 0 documents (numbers a JS number can't hold exactly).

| Task | Input | Implementation | MB/s | µs / doc | ops/s | mean ms | p75 ms | p99 ms | vs JSON |
|---|---|---|---:|---:|---:|---:|---:|---:|---|
| parse | corpus | JSON.parse | 184.8 | 25.64 | 221.1 | 4.538 | 4.488 | 5.597 | baseline |
| parse | corpus | haus parseAll | 69.8 | 67.67 | 90.1 | 11.978 | 13.997 | 31.980 | 2.6× slower |
| parse | per doc | JSON.parse | 177.0 | 26.76 | 212.7 | 4.736 | 4.662 | 8.533 | baseline |
| parse | per doc | haus parse | 70.0 | 67.44 | 90.3 | 11.936 | 14.131 | 29.063 | 2.5× slower |
| typed | corpus | JSON.parse + Zod | 76.1 | 62.24 | 91.0 | 11.016 | 11.414 | 12.105 | 2.4× slower |
| typed | corpus | JSON.parse + Ajv | 162.1 | 29.22 | 193.8 | 5.172 | 5.118 | 5.976 | 1.14× slower |
| typed | corpus | JSON.parse + TypeBox | 171.7 | 27.59 | 205.5 | 4.884 | 4.808 | 5.862 | 1.08× slower |
| typed | corpus | haus parseAll + decode | 52.2 | 90.54 | 64.2 | 16.026 | 15.612 | 39.362 | 3.5× slower |
| typed | per doc | JSON.parse + Zod | 80.1 | 59.15 | 95.7 | 10.469 | 10.526 | 12.249 | 2.2× slower |
| typed | per doc | JSON.parse + Ajv | 158.9 | 29.82 | 189.6 | 5.277 | 5.268 | 5.626 | 1.11× slower |
| typed | per doc | JSON.parse + TypeBox | 169.4 | 27.96 | 202.3 | 4.948 | 4.938 | 5.276 | ≈ equal |
| typed | per doc | haus parse + decode (h.parse) | 72.4 | 65.16 | 96.9 | 11.533 | 13.510 | 30.074 | 2.4× slower |
| write | corpus | JSON.stringify | 264.4 | 17.92 | 316.4 | 3.172 | 3.146 | 4.072 | baseline |
| write | corpus | fast-json-stringify | 123.1 | 38.48 | 163.9 | 6.811 | 8.894 | 12.538 | 2.1× slower |
| write | corpus | haus format minimised | 80.5 | 58.63 | 102.0 | 10.378 | 11.826 | 17.433 | 3.3× slower |
| write | corpus | haus h.stringify minimised (typed) | 40.2 | 117.36 | 50.3 | 20.774 | 22.958 | 36.080 | 6.5× slower |
| write | per doc | JSON.stringify | 242.9 | 19.50 | 290.0 | 3.452 | 3.455 | 3.743 | baseline |
| write | per doc | fast-json-stringify | 164.6 | 28.78 | 198.4 | 5.094 | 5.110 | 8.326 | 1.48× slower |
| write | per doc | haus stringify minimised | 135.4 | 34.86 | 166.2 | 6.170 | 5.957 | 9.728 | 1.79× slower |
| write | per doc | haus h.stringify minimised (typed) | 87.0 | 54.28 | 106.6 | 9.607 | 9.388 | 21.882 | 2.8× slower |
| write | per doc | haus stringify compact | 160.2 | 32.43 | 175.7 | 5.740 | 5.757 | 7.841 | 1.66× slower |

haus typed against JSON with the same schema (TypeScript): the validators and the writer are built from the JSON Schema convert derives from the haus schema (`corpus/<source>.schema.json`). Before timing, every validator accepted every document and rejected 5 mutated (type), 5 mutated (missing), 5 mutated (enum), 0 mutated (format); the typed haus write writes other text than the document (members in the schema's order, members it doesn't list dropped) for 177 documents, fast-json-stringify writes other text than JSON.stringify for 177. zod 4.6.7, ajv 8.20.0, ajv-formats 3.0.1, typebox 1.4.4, fast-json-stringify 7.3.1.

| Task | Input | haus | JSON | JSON MB/s | haus MB/s | haus vs JSON |
|---|---|---|---|---:|---:|---:|
| typed (parse + check) | corpus | haus parseAll + decode | JSON.parse | 184.8 | 52.2 | 3.5× slower |
| typed (parse + check) | corpus | haus parseAll + decode | JSON.parse + Zod | 76.1 | 52.2 | 1.45× slower |
| typed (parse + check) | corpus | haus parseAll + decode | JSON.parse + Ajv | 162.1 | 52.2 | 3.1× slower |
| typed (parse + check) | corpus | haus parseAll + decode | JSON.parse + TypeBox | 171.7 | 52.2 | 3.3× slower |
| typed (parse + check) | per doc | haus parse + decode (h.parse) | JSON.parse | 177.0 | 72.4 | 2.4× slower |
| typed (parse + check) | per doc | haus parse + decode (h.parse) | JSON.parse + Zod | 80.1 | 72.4 | 1.10× slower |
| typed (parse + check) | per doc | haus parse + decode (h.parse) | JSON.parse + Ajv | 158.9 | 72.4 | 2.2× slower |
| typed (parse + check) | per doc | haus parse + decode (h.parse) | JSON.parse + TypeBox | 169.4 | 72.4 | 2.3× slower |
| typed write | corpus | haus h.stringify minimised (typed) | JSON.stringify | 264.4 | 40.2 | 6.5× slower |
| typed write | corpus | haus h.stringify minimised (typed) | fast-json-stringify | 123.1 | 40.2 | 3.1× slower |
| typed write | per doc | haus h.stringify minimised (typed) | JSON.stringify | 242.9 | 87.0 | 2.8× slower |
| typed write | per doc | haus h.stringify minimised (typed) | fast-json-stringify | 164.6 | 87.0 | 1.89× slower |

### Rust

AMD EPYC-Milan Processor (4 cores, 15 GB), linux 6.8.0-155-generic x64, rustc 1.99.0 (b940084d7 2026-09-28). criterion 0.8.2, 3000 ms per task after 1000 ms warm-up.
p75 and p99 are over criterion's samples (each the mean of a batch of calls). serde_json's `Value` wrote 0 documents back as another document (numbers in another spelling; it also sorts members, which isn't counted).

| Task | Input | Implementation | MB/s | µs / doc | ops/s | mean ms | p75 ms | p99 ms | vs JSON |
|---|---|---|---:|---:|---:|---:|---:|---:|---|
| parse | corpus | serde_json::from_str (Value) | 130.4 | 36.34 | 155.5 | 6.432 | 6.449 | 6.494 | baseline |
| parse | corpus | haus::parse | 118.4 | 39.88 | 141.7 | 7.058 | 7.071 | 7.491 | 1.10× slower |
| parse | per doc | serde_json::from_str (Value) | 152.0 | 31.17 | 181.3 | 5.517 | 5.503 | 6.662 | baseline |
| parse | per doc | haus::parse | 112.3 | 42.05 | 134.3 | 7.443 | 7.463 | 7.532 | 1.35× slower |
| typed | corpus | haus::parse + Schema::decode | 56.4 | 83.75 | 67.5 | 14.823 | 14.857 | 14.944 | 2.3× slower |
| typed | per doc | haus::parse + Schema::decode | 54.9 | 86.06 | 65.6 | 15.233 | 15.371 | 15.445 | 2.8× slower |
| write | corpus | serde_json::to_string | 737.0 | 6.43 | 878.9 | 1.138 | 1.145 | 1.157 | baseline |
| write | corpus | haus::to_string_minimised (stream) | 889.8 | 5.31 | 1064.5 | 0.939 | 0.947 | 0.961 | 1.21× faster |
| write | per doc | serde_json::to_string | 661.5 | 7.16 | 789.1 | 1.267 | 1.271 | 1.291 | baseline |
| write | per doc | haus::to_string_minimised | 903.6 | 5.22 | 1081.5 | 0.925 | 0.927 | 0.937 | 1.37× faster |
| write | per doc | haus::to_string (compact) | 1003.4 | 5.18 | 1091.5 | 0.916 | 0.921 | 0.931 | 1.38× faster |

### Go

AMD EPYC-Milan Processor (4 cores, 15 GB), linux 6.8.0-155-generic x64, go1.27.4, GC between tasks: yes. testing.Benchmark (b.Loop), 3000 ms per task after 1000 ms warm-up.
p75 and p99 are over the samples (each the mean of one testing.Benchmark run); allocations are testing's (-benchmem). encoding/json through `any` wrote 0 documents back as another document (numbers as float64; it also sorts members, which isn't counted).

| Task | Input | Implementation | MB/s | µs / doc | ops/s | mean ms | p75 ms | p99 ms | allocs / doc | KB allocated / doc | vs JSON |
|---|---|---|---:|---:|---:|---:|---:|---:|---:|---:|---|
| parse | corpus | encoding/json Unmarshal into any | 52.1 | 90.89 | 62.2 | 16.087 | 16.485 | 16.857 | 964 | 35.5 | baseline |
| parse | corpus | goccy/go-json Unmarshal into any | 233.7 | 20.27 | 278.7 | 3.587 | 3.662 | 3.738 | 664 | 20.2 | 4.5× faster |
| parse | corpus | haus.ParseAll | 142.2 | 33.21 | 170.1 | 5.879 | 5.949 | 6.045 | 443 | 33.6 | 2.7× faster |
| parse | per doc | encoding/json Unmarshal into any | 52.4 | 90.43 | 62.5 | 16.007 | 16.297 | 16.559 | 965 | 35.4 | baseline |
| parse | per doc | goccy/go-json Unmarshal into any | 233.5 | 20.28 | 278.6 | 3.590 | 3.622 | 3.724 | 665 | 20.2 | 4.5× faster |
| parse | per doc | haus.Parse | 139.3 | 33.88 | 166.7 | 5.997 | 6.047 | 6.164 | 445 | 33.9 | 2.7× faster |
| typed | corpus | haus.ParseAll + Type.Decode | 81.5 | 57.97 | 97.5 | 10.261 | 10.409 | 10.748 | 445 | 33.7 | 1.57× faster |
| typed | per doc | encoding/json Unmarshal into the Go types | 61.1 | 77.51 | 72.9 | 13.720 | 13.693 | 14.980 | 574 | 29.7 | 1.17× faster |
| typed | per doc | goccy/go-json Unmarshal into the Go types | 201.0 | 23.56 | 239.8 | 4.170 | 4.220 | 4.344 | 474 | 21.4 | 3.8× faster |
| typed | per doc | haus Type.Parse (haus.Parse + Type.Decode) | 93.5 | 50.50 | 111.9 | 8.938 | 9.042 | 9.411 | 447 | 34.0 | 1.79× faster |
| write | corpus | encoding/json Marshal of any | 132.0 | 35.93 | 157.3 | 6.359 | 6.395 | 6.514 | 1 | 5.3 | baseline |
| write | corpus | goccy/go-json Marshal of any | 199.2 | 23.80 | 237.4 | 4.212 | 4.223 | 4.241 | 0 | 4.8 | 1.51× faster |
| write | corpus | haus.FormatValues (minimised, a stream) | 755.9 | 6.25 | 904.3 | 1.106 | 1.120 | 1.157 | 0 | 4.8 | 5.8× faster |
| write | per doc | encoding/json Marshal of any | 128.4 | 36.91 | 153.0 | 6.534 | 6.564 | 6.636 | 12 | 6.0 | baseline |
| write | per doc | goccy/go-json Marshal of any | 195.5 | 24.25 | 233.0 | 4.292 | 4.304 | 4.354 | 1 | 5.0 | 1.52× faster |
| write | per doc | encoding/json Marshal of the Go types | 86.8 | 54.62 | 103.4 | 9.668 | 9.716 | 9.930 | 303 | 13.2 | 1.48× slower |
| write | per doc | goccy/go-json Marshal of the Go types | 195.8 | 24.21 | 233.4 | 4.285 | 4.291 | 4.389 | 2 | 6.4 | 1.52× faster |
| write | per doc | haus.FormatValue (minimised) | 713.3 | 6.62 | 853.6 | 1.172 | 1.179 | 1.246 | 1 | 5.0 | 5.6× faster |
| write | per doc | haus.FormatValue (compact) | 723.1 | 7.18 | 786.4 | 1.272 | 1.289 | 1.316 | 1 | 5.4 | 5.1× faster |
| write | per doc | haus Type.Format minimised (typed: Type.Encode + FormatValue in one pass) | 157.6 | 29.96 | 188.6 | 5.303 | 5.325 | 5.369 | 3 | 5.1 | 1.23× faster |

haus typed against JSON with the same schema (Go): the Go types (decoded and encoded by encoding/json and by goccy/go-json) are generated from the JSON Schema convert derives from the haus schema (`corpus/<source>.schema.json`). Before timing, every baseline accepted every document and rejected 0 of 5 mutated (enum), 0 of 0 mutated (format), 0 of 5 mutated (missing), 5 of 5 mutated (type); the typed haus write writes other text than the document (members in the schema's order, members it doesn't list dropped) for 0 documents, encoding/json's write of the Go types other text than the document for 177; the typed JSON round trip (decode into the Go types, encode) gives the members the schema lists with the same values, but encoding/json rounds numbers in 0, respells date-times in 0 and drops optional members that are null in 0 documents; goccy/go-json rounds numbers in 0, respells date-times in 0 and drops optional members that are null in 0 documents. encoding/json go1.27.4, goccy/go-json v0.12.0.

| Task | Input | haus | JSON | JSON MB/s | haus MB/s | haus vs JSON |
|---|---|---|---|---:|---:|---:|
| typed (parse + check) | corpus | haus.ParseAll + Type.Decode | encoding/json Unmarshal into any | 52.1 | 81.5 | 1.57× faster |
| typed (parse + check) | corpus | haus.ParseAll + Type.Decode | goccy/go-json Unmarshal into any | 233.7 | 81.5 | 2.9× slower |
| typed (parse + check) | per doc | haus Type.Parse (haus.Parse + Type.Decode) | encoding/json Unmarshal into any | 52.4 | 93.5 | 1.79× faster |
| typed (parse + check) | per doc | haus Type.Parse (haus.Parse + Type.Decode) | goccy/go-json Unmarshal into any | 233.5 | 93.5 | 2.5× slower |
| typed (parse + check) | per doc | haus Type.Parse (haus.Parse + Type.Decode) | encoding/json Unmarshal into the Go types | 61.1 | 93.5 | 1.54× faster |
| typed (parse + check) | per doc | haus Type.Parse (haus.Parse + Type.Decode) | goccy/go-json Unmarshal into the Go types | 201.0 | 93.5 | 2.1× slower |

### Python

AMD EPYC-Milan Processor (4 cores, 15 GB), linux 6.8.0-155-generic x64, CPython 3.14.10, GC between tasks: yes. time.perf_counter_ns (equal batches), 3000 ms per task after 500 ms warm-up.
p75 and p99 are over the samples (each the mean of a batch of calls). The Python binding has no compact or minimised writer yet: haus's write is `haus.canonical` (minimised, keys sorted). json.loads → json.dumps wrote 0 documents back as another document (numbers as float).

| Task | Input | Implementation | MB/s | µs / doc | ops/s | mean ms | p75 ms | p99 ms | vs JSON |
|---|---|---|---:|---:|---:|---:|---:|---:|---|
| parse | corpus | json.loads | 105.3 | 45.01 | 125.5 | 7.966 | 8.847 | 9.338 | baseline |
| parse | corpus | orjson.loads | 231.1 | 20.50 | 275.6 | 3.629 | 4.060 | 4.521 | 2.2× faster |
| parse | corpus | haus.parse_all | 67.2 | 70.23 | 80.4 | 12.430 | 12.460 | 12.534 | 1.56× slower |
| parse | per doc | json.loads | 86.3 | 54.87 | 103.0 | 9.711 | 9.738 | 9.867 | baseline |
| parse | per doc | orjson.loads | 151.9 | 31.18 | 181.2 | 5.519 | 5.843 | 6.447 | 1.76× faster |
| parse | per doc | haus.parse | 59.1 | 79.92 | 70.7 | 14.147 | 13.929 | 17.206 | 1.46× slower |
| typed | corpus | haus.parse_all + SchemaType.decode | 21.6 | 218.54 | 25.9 | 38.682 | 38.366 | 46.823 | 4.9× slower |
| typed | per doc | SchemaType.parse | 21.2 | 222.82 | 25.4 | 39.439 | 38.817 | 47.443 | 4.1× slower |
| typed | per doc | pydantic TypeAdapter.validate_json (strict) | 104.7 | 45.24 | 124.9 | 8.007 | 7.959 | 9.688 | 1.21× faster |
| typed | per doc | msgspec.json.Decoder(type).decode | 142.3 | 33.30 | 169.7 | 5.893 | 5.838 | 6.836 | 1.65× faster |
| write | corpus | json.dumps | 100.0 | 47.39 | 119.2 | 8.388 | 8.408 | 8.419 | baseline |
| write | corpus | orjson.dumps | 871.3 | 5.44 | 1039.1 | 0.962 | 0.964 | 0.967 | 8.7× faster |
| write | corpus | haus.canonical (each, a stream) | 217.8 | 21.68 | 260.6 | 3.837 | 3.876 | 3.975 | 2.2× faster |
| write | per doc | json.dumps | 95.2 | 49.73 | 113.6 | 8.803 | 8.816 | 8.937 | baseline |
| write | per doc | orjson.dumps | 842.1 | 5.62 | 1004.5 | 0.996 | 0.996 | 0.999 | 8.8× faster |
| write | per doc | haus.canonical | 236.5 | 19.96 | 283.1 | 3.533 | 3.567 | 3.579 | 2.5× faster |
| write | per doc | SchemaType.canonical (typed) | 11.5 | 409.39 | 13.8 | 72.462 | 73.171 | 73.573 | 8.2× slower |
| write | per doc | pydantic TypeAdapter.dump_json (typed) | 222.0 | 21.34 | 264.8 | 3.777 | 3.782 | 3.799 | 2.3× faster |
| write | per doc | msgspec.json.Encoder.encode (typed) | 522.5 | 9.07 | 623.2 | 1.605 | 1.607 | 1.613 | 5.5× faster |

haus typed against JSON with the same schema (Python): the validators and the writer are built from the JSON Schema convert derives from the haus schema (`corpus/<source>.schema.json`). Before timing, every validator accepted every document and rejected 5 mutated (type), 5 mutated (missing), 5 mutated (enum); the typed haus write writes other text than the document (members in the schema's order, members it doesn't list dropped) for 0 documents, pydantic or msgspec writes other text than the document for 177. orjson 3.13.0, pydantic 2.14.3, msgspec 0.22.0.

| Task | Input | haus | JSON | JSON MB/s | haus MB/s | haus vs JSON |
|---|---|---|---|---:|---:|---:|
| typed (parse + check) | corpus | haus.parse_all + SchemaType.decode | json.loads | 105.3 | 21.6 | 4.9× slower |
| typed (parse + check) | corpus | haus.parse_all + SchemaType.decode | orjson.loads | 231.1 | 21.6 | 10.7× slower |
| typed (parse + check) | per doc | SchemaType.parse | json.loads | 86.3 | 21.2 | 4.1× slower |
| typed (parse + check) | per doc | SchemaType.parse | orjson.loads | 151.9 | 21.2 | 7.1× slower |
| typed (parse + check) | per doc | SchemaType.parse | pydantic TypeAdapter.validate_json (strict) | 104.7 | 21.2 | 4.9× slower |
| typed (parse + check) | per doc | SchemaType.parse | msgspec.json.Decoder(type).decode | 142.3 | 21.2 | 6.7× slower |
| typed write | per doc | SchemaType.canonical (typed) | json.dumps | 95.2 | 11.5 | 8.2× slower |
| typed write | per doc | SchemaType.canonical (typed) | orjson.dumps | 842.1 | 11.5 | 72.8× slower |
| typed write | per doc | SchemaType.canonical (typed) | pydantic TypeAdapter.dump_json (typed) | 222.0 | 11.5 | 19.2× slower |
| typed write | per doc | SchemaType.canonical (typed) | msgspec.json.Encoder.encode (typed) | 522.5 | 11.5 | 45.2× slower |

### JVM

AMD EPYC-Milan Processor (4 cores, 15 GB), linux 6.8.0-155-generic x64, java 25.0.5.1+2-LTS (OpenJDK 64-Bit Server VM, Eclipse Adoptium), GC between tasks: yes. JMH 1.37 (average time; 1 round, a fork per task and round), 3000 ms per task after 2000 ms warm-up.
p75 and p99 are over the samples (each the mean of one JMH iteration, of every round); bytes allocated are JMH's gc profiler's (gc.alloc.rate.norm), the number of allocations isn't counted. Jackson's `JsonNode` tree wrote 1 documents back as another document (floating-point numbers as double).

| Task | Input | Implementation | MB/s | µs / doc | ops/s | mean ms | p75 ms | p99 ms | KB allocated / doc | vs JSON |
|---|---|---|---:|---:|---:|---:|---:|---:|---:|---|
| parse | corpus | ObjectMapper.readTree (JsonNode) | 218.6 | 21.67 | 260.7 | 3.836 | 3.881 | 4.021 | 40.5 | baseline |
| parse | corpus | Haus.parseAll | 243.2 | 19.42 | 290.9 | 3.437 | 3.512 | 3.740 | 45.9 | 1.12× faster |
| parse | per doc | ObjectMapper.readTree (JsonNode) | 222.6 | 21.28 | 265.5 | 3.766 | 3.796 | 3.963 | 41.4 | baseline |
| parse | per doc | Haus.parse | 237.8 | 19.85 | 284.6 | 3.514 | 3.691 | 3.886 | 50.6 | 1.07× faster |
| typed | corpus | Haus.parseAll + SchemaType.decode | 152.9 | 30.89 | 182.9 | 5.467 | 5.529 | 6.158 | 83.0 | 1.43× slower |
| typed | per doc | Haus.parse + SchemaType.decode | 160.2 | 29.46 | 191.8 | 5.214 | 5.118 | 5.813 | 87.7 | 1.38× slower |
| write | corpus | ObjectMapper.writeValueAsString | 296.7 | 15.97 | 353.8 | 2.827 | 2.888 | 3.123 | 42.8 | baseline |
| write | corpus | Haus.writeAll (minimised, a stream) | 496.1 | 9.52 | 593.4 | 1.685 | 1.690 | 1.694 | 35.0 | 1.68× faster |
| write | per doc | ObjectMapper.writeValueAsString | 326.7 | 14.50 | 389.7 | 2.566 | 2.589 | 2.682 | 25.8 | baseline |
| write | per doc | Haus.write (minimised) | 409.8 | 11.52 | 490.3 | 2.039 | 2.003 | 2.239 | 33.6 | 1.26× faster |
| write | per doc | Haus.write (compact) | 444.3 | 11.69 | 483.2 | 2.070 | 2.068 | 2.139 | 38.8 | 1.24× faster |
| write | per doc | SchemaType.encode + Haus.write (minimised) (typed) | 220.7 | 21.40 | 264.1 | 3.787 | 3.784 | 3.976 | 70.6 | 1.48× slower |
| write | per doc | ObjectMapper.writeValueAsString (members sorted) | 231.0 | 20.50 | 275.6 | 3.629 | 3.682 | 3.774 | 32.8 | 1.41× slower |
| write | per doc | Haus.canonical | 216.4 | 21.81 | 259.0 | 3.861 | 3.919 | 4.140 | 38.1 | 1.50× slower |

### Zig

unknown (4 cores, 0 GB), linux 6.8.0-155-generic x64, zig 0.17.1 (fast). own timer (std.Io awake clock): warm-up, then equal batches, 3000 ms per task after 1000 ms warm-up.
p75 and p99 are over the samples (each the mean of a batch of calls). gh-archive is not measured (personal data). std.json's `Value` wrote 0 documents back as another document (numbers as i64 or f64).

| Task | Input | Implementation | MB/s | µs / doc | ops/s | mean ms | p75 ms | p99 ms | vs JSON |
|---|---|---|---:|---:|---:|---:|---:|---:|---|
| parse | corpus | std.json.parseFromSlice (Value) | 63.1 | 75.05 | 75.3 | 13.284 | 13.318 | 13.474 | baseline |
| parse | corpus | haus.parseAll | 123.6 | 38.22 | 147.8 | 6.764 | 6.825 | 6.861 | 1.96× faster |
| parse | per doc | std.json.parseFromSlice (Value) | 58.4 | 81.17 | 69.6 | 14.368 | 14.421 | 14.607 | baseline |
| parse | per doc | haus.parse | 165.6 | 28.50 | 198.2 | 5.045 | 5.068 | 5.132 | 2.8× faster |
| typed | corpus | haus.parseAll + decoding.decode | 75.8 | 62.28 | 90.7 | 11.024 | 11.098 | 11.232 | 1.21× faster |
| typed | per doc | decoding.decodeText (parse + decode) | 47.5 | 99.45 | 56.8 | 17.603 | 17.724 | 17.941 | 1.23× slower |
| write | corpus | std.json.Stringify.valueAlloc | 273.0 | 17.35 | 325.5 | 3.072 | 3.090 | 3.126 | baseline |
| write | corpus | haus.stringifyAll minimised (stream) | 157.3 | 30.03 | 188.2 | 5.315 | 5.345 | 5.439 | 1.73× slower |
| write | per doc | std.json.Stringify.valueAlloc | 337.9 | 14.02 | 403.1 | 2.481 | 2.496 | 2.525 | baseline |
| write | per doc | haus.stringify minimised | 183.6 | 25.71 | 219.7 | 4.551 | 4.564 | 4.600 | 1.83× slower |
| write | per doc | haus.stringify compact | 198.8 | 26.12 | 216.3 | 4.624 | 4.642 | 4.721 | 1.86× slower |
| write | per doc | decoding.encode + haus.stringify minimised (typed) | 46.1 | 102.30 | 55.2 | 18.107 | 18.201 | 18.278 | 7.3× slower |

