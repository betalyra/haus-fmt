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
| haus pretty / JSON pretty (2 spaces) | 925757 | 945288 | 0.979 (−2.1%) | 0.974 | 0.972 | 17% |
| haus minimised, enums as strings / JSON minified | 793031 | 813290 | 0.975 (−2.5%) | 0.971 | 0.970 | 16% |
| haus pretty, enums as strings / JSON pretty | 927243 | 945288 | 0.981 (−1.9%) | 0.976 | 0.977 | 19% |
| plain haus minimised (no schema) / JSON minified | 779092 | 813290 | 0.958 (−4.2%) | 0.948 | 0.942 | 0% |
| plain haus pretty (no schema) / JSON pretty | 911365 | 945288 | 0.964 (−3.6%) | 0.960 | 0.952 | 2% |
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
| parse | corpus | 122.9 | 3.7× slower | 276.7 | ≈ equal | 271.5 | 2.3× faster | 136.3 | 1.31× slower | 532.5 | ≈ equal | 280.3 | 1.73× faster |
| parse | per doc | 127.2 | 4.1× slower | 265.4 | 1.14× slower | 245.6 | 2.2× faster | 107.8 | 1.84× slower | 496.2 | ≈ equal | 388.3 | 1.59× faster |
| typed | corpus | 77.8 | 5.8× slower | 123.9 | 2.3× slower | 200.1 | 1.69× faster | 68.9 | 2.6× slower | 326.6 | 1.68× slower | 163.4 | ≈ equal |
| typed | per doc | 132.5 | 3.9× slower | 116.5 | 2.6× slower | 189.6 | 1.69× faster | 87.4 | 2.3× slower | 308.5 | 1.63× slower | 182.7 | 1.34× slower |
| write minimised | corpus | 242.7 | 1.98× slower | 1127.9 | 1.24× slower | 832.2 | 2.9× faster |  |  | 607.9 | 1.11× faster | 311.7 | 1.42× slower |
| write minimised | per doc | 334.4 | 2.8× slower | 1145.2 | ≈ equal | 738.4 | 3.5× faster |  |  | 622.2 | ≈ equal | 357.4 | 1.45× slower |
| write compact | per doc | 349.4 | 2.8× slower | 1164.1 | ≈ equal | 753.8 | 3.5× faster |  |  | 652.8 | ≈ equal | 370.6 | 1.46× slower |
| write canonical | corpus |  |  |  |  |  |  | 288.5 | ≈ equal |  |  |  |  |
| write canonical | per doc |  |  |  |  |  |  | 316.8 | 1.49× faster | 431.2 | 1.43× slower |  |  |

### TypeScript

AMD EPYC-Milan Processor (4 cores, 15 GB), linux 6.8.0-155-generic x64, node 26.13.1, GC between tasks: yes. tinybench 6.2.3, 2000 ms per task after 500 ms warm-up.
JSON.parse → JSON.stringify changed the text of 6 documents (numbers a JS number can't hold exactly).

| Task | Input | Implementation | MB/s | µs / doc | ops/s | mean ms | p75 ms | p99 ms | vs JSON |
|---|---|---|---:|---:|---:|---:|---:|---:|---|
| parse | corpus | JSON.parse | 463.5 | 3.30 | 571.5 | 1.756 | 1.744 | 2.204 | baseline |
| parse | corpus | haus parseAll | 122.9 | 12.12 | 163.1 | 6.448 | 5.899 | 15.101 | 3.7× slower |
| parse | per doc | JSON.parse | 532.9 | 2.87 | 657.7 | 1.526 | 1.515 | 1.939 | baseline |
| parse | per doc | haus parse | 127.2 | 11.70 | 168.0 | 6.225 | 6.034 | 13.271 | 4.1× slower |
| typed | corpus | JSON.parse + Zod | 149.9 | 10.21 | 189.9 | 5.431 | 5.504 | 10.221 | 3.1× slower |
| typed | corpus | JSON.parse + Ajv | 259.5 | 5.89 | 330.6 | 3.136 | 3.417 | 6.321 | 1.79× slower |
| typed | corpus | JSON.parse + TypeBox | 242.3 | 6.31 | 302.6 | 3.359 | 3.607 | 4.795 | 1.91× slower |
| typed | corpus | haus parseAll + decode | 77.8 | 19.15 | 106.1 | 10.186 | 10.075 | 26.049 | 5.8× slower |
| typed | per doc | JSON.parse + Zod | 191.8 | 7.97 | 237.9 | 4.240 | 4.224 | 6.337 | 2.8× slower |
| typed | per doc | JSON.parse + Ajv | 321.3 | 4.76 | 396.8 | 2.531 | 2.508 | 3.289 | 1.66× slower |
| typed | per doc | JSON.parse + TypeBox | 271.0 | 5.64 | 334.5 | 3.001 | 2.982 | 3.626 | 1.97× slower |
| typed | per doc | haus parse + decode (h.parse) | 132.5 | 11.23 | 182.1 | 5.975 | 5.371 | 12.130 | 3.9× slower |
| write | corpus | JSON.stringify | 492.9 | 3.10 | 609.4 | 1.651 | 1.631 | 2.421 | baseline |
| write | corpus | fast-json-stringify | 228.4 | 6.44 | 320.2 | 3.428 | 4.112 | 7.280 | 2.1× slower |
| write | corpus | haus format minimised | 242.7 | 6.14 | 313.6 | 3.266 | 3.087 | 4.490 | 1.98× slower |
| write | corpus | haus h.stringify minimised (typed) | 226.6 | 6.33 | 312.9 | 3.368 | 3.014 | 5.819 | 2.0× slower |
| write | per doc | JSON.stringify | 974.3 | 1.57 | 1217.0 | 0.835 | 0.864 | 1.632 | baseline |
| write | per doc | fast-json-stringify | 343.6 | 4.28 | 441.6 | 2.277 | 2.248 | 3.209 | 2.7× slower |
| write | per doc | haus stringify minimised | 334.4 | 4.45 | 426.3 | 2.367 | 2.340 | 2.779 | 2.8× slower |
| write | per doc | haus h.stringify minimised (typed) | 242.5 | 5.91 | 322.2 | 3.142 | 3.192 | 4.689 | 3.8× slower |
| write | per doc | haus stringify compact | 349.4 | 4.46 | 425.1 | 2.372 | 2.359 | 2.674 | 2.8× slower |

haus typed against JSON with the same schema (TypeScript): the validators and the writer are built from the JSON Schema convert derives from the haus schema (`corpus/<source>.schema.json`). Before timing, every validator accepted every document and rejected 5 mutated (type), 5 mutated (missing), 5 mutated (enum), 5 mutated (format); the typed haus write writes other text than the document (members in the schema's order, members it doesn't list dropped) for 176 documents, fast-json-stringify writes other text than JSON.stringify for 246. zod 4.6.7, ajv 8.20.0, ajv-formats 3.0.1, typebox 1.4.4, fast-json-stringify 7.3.1.

| Task | Input | haus | JSON | JSON MB/s | haus MB/s | haus vs JSON |
|---|---|---|---|---:|---:|---|
| typed (parse + check) | corpus | haus parseAll + decode | JSON.parse | 463.5 | 77.8 | 5.8× slower |
| typed (parse + check) | corpus | haus parseAll + decode | JSON.parse + Zod | 149.9 | 77.8 | 1.88× slower |
| typed (parse + check) | corpus | haus parseAll + decode | JSON.parse + Ajv | 259.5 | 77.8 | 3.2× slower |
| typed (parse + check) | corpus | haus parseAll + decode | JSON.parse + TypeBox | 242.3 | 77.8 | 3.0× slower |
| typed (parse + check) | per doc | haus parse + decode (h.parse) | JSON.parse | 532.9 | 132.5 | 3.9× slower |
| typed (parse + check) | per doc | haus parse + decode (h.parse) | JSON.parse + Zod | 191.8 | 132.5 | 1.41× slower |
| typed (parse + check) | per doc | haus parse + decode (h.parse) | JSON.parse + Ajv | 321.3 | 132.5 | 2.4× slower |
| typed (parse + check) | per doc | haus parse + decode (h.parse) | JSON.parse + TypeBox | 271.0 | 132.5 | 1.99× slower |
| typed write | corpus | haus h.stringify minimised (typed) | JSON.stringify | 492.9 | 226.6 | 2.0× slower |
| typed write | corpus | haus h.stringify minimised (typed) | fast-json-stringify | 228.4 | 226.6 | ≈ equal |
| typed write | per doc | haus h.stringify minimised (typed) | JSON.stringify | 974.3 | 242.5 | 3.8× slower |
| typed write | per doc | haus h.stringify minimised (typed) | fast-json-stringify | 343.6 | 242.5 | 1.38× slower |

### Rust

AMD EPYC-Milan Processor (4 cores, 15 GB), linux 6.8.0-155-generic x64, rustc 1.99.0 (b940084d7 2026-09-28). criterion 0.8.2, 3000 ms per task after 1000 ms warm-up.
p75 and p99 are over criterion's samples (each the mean of a batch of calls). serde_json's `Value` wrote 0 documents back as another document (numbers in another spelling; it also sorts members, which isn't counted).

| Task | Input | Implementation | MB/s | µs / doc | ops/s | mean ms | p75 ms | p99 ms | vs JSON |
|---|---|---|---:|---:|---:|---:|---:|---:|---|
| parse | corpus | serde_json::from_str (Value) | 291.4 | 5.25 | 358.1 | 2.793 | 2.796 | 2.825 | baseline |
| parse | corpus | haus::parse | 276.7 | 5.38 | 349.1 | 2.864 | 2.868 | 2.898 | ≈ equal |
| parse | per doc | serde_json::from_str (Value) | 311.8 | 4.90 | 383.4 | 2.608 | 2.611 | 2.682 | baseline |
| parse | per doc | haus::parse | 265.4 | 5.61 | 335.3 | 2.982 | 2.992 | 3.034 | 1.14× slower |
| typed | corpus | haus::parse + Schema::decode | 123.9 | 12.02 | 156.4 | 6.395 | 6.422 | 6.514 | 2.3× slower |
| typed | per doc | haus::parse + Schema::decode | 116.5 | 12.77 | 147.2 | 6.796 | 6.802 | 6.891 | 2.6× slower |
| write | corpus | serde_json::to_string | 1437.1 | 1.06 | 1765.8 | 0.566 | 0.569 | 0.580 | baseline |
| write | corpus | haus::to_string_minimised (stream) | 1127.9 | 1.32 | 1423.0 | 0.703 | 0.700 | 0.812 | 1.24× slower |
| write | per doc | serde_json::to_string | 1162.9 | 1.31 | 1429.9 | 0.699 | 0.702 | 0.721 | baseline |
| write | per doc | haus::to_string_minimised | 1145.2 | 1.30 | 1446.8 | 0.691 | 0.693 | 0.707 | ≈ equal |
| write | per doc | haus::to_string (compact) | 1164.1 | 1.34 | 1405.0 | 0.712 | 0.714 | 0.729 | ≈ equal |

### Go

AMD EPYC-Milan Processor (4 cores, 15 GB), linux 6.8.0-155-generic x64, go1.27.4, GC between tasks: yes. testing.Benchmark (b.Loop), 3000 ms per task after 1000 ms warm-up.
p75 and p99 are over the samples (each the mean of one testing.Benchmark run); allocations are testing's (-benchmem). encoding/json through `any` wrote 6 documents back as another document (numbers as float64; it also sorts members, which isn't counted).

| Task | Input | Implementation | MB/s | µs / doc | ops/s | mean ms | p75 ms | p99 ms | allocs / doc | KB allocated / doc | vs JSON |
|---|---|---|---:|---:|---:|---:|---:|---:|---:|---:|---|
| parse | corpus | encoding/json Unmarshal into any | 121.5 | 12.59 | 149.3 | 6.699 | 6.782 | 6.870 | 116 | 5.7 | baseline |
| parse | corpus | goccy/go-json Unmarshal into any | 396.5 | 3.86 | 487.2 | 2.052 | 2.071 | 2.116 | 95 | 4.4 | 3.3× faster |
| parse | corpus | haus.ParseAll | 271.5 | 5.49 | 342.6 | 2.919 | 2.934 | 2.960 | 50 | 5.3 | 2.3× faster |
| parse | per doc | encoding/json Unmarshal into any | 115.3 | 13.26 | 141.8 | 7.052 | 7.098 | 7.191 | 117 | 5.7 | baseline |
| parse | per doc | goccy/go-json Unmarshal into any | 387.9 | 3.94 | 476.9 | 2.097 | 2.120 | 2.217 | 96 | 4.4 | 3.4× faster |
| parse | per doc | haus.Parse | 245.6 | 6.06 | 310.2 | 3.223 | 3.278 | 3.561 | 52 | 5.4 | 2.2× faster |
| typed | corpus | haus.ParseAll + Type.Decode | 200.1 | 7.45 | 252.5 | 3.961 | 4.002 | 4.059 | 53 | 5.7 | 1.69× faster |
| typed | per doc | encoding/json Unmarshal into the Go types | 189.7 | 8.06 | 233.2 | 4.287 | 4.386 | 4.681 | 37 | 2.4 | 1.64× faster |
| typed | per doc | goccy/go-json Unmarshal into the Go types | 454.5 | 3.36 | 558.8 | 1.789 | 1.821 | 1.866 | 42 | 2.9 | 3.9× faster |
| typed | per doc | haus Type.Parse (haus.Parse + Type.Decode) | 189.6 | 7.85 | 239.6 | 4.174 | 4.210 | 4.303 | 54 | 5.7 | 1.69× faster |
| write | corpus | encoding/json Marshal of any | 291.1 | 5.26 | 357.5 | 2.797 | 2.799 | 2.997 | 1 | 1.7 | baseline |
| write | corpus | goccy/go-json Marshal of any | 501.1 | 3.05 | 615.5 | 1.625 | 1.635 | 1.667 | 0 | 1.6 | 1.72× faster |
| write | corpus | haus.FormatValues (minimised, a stream) | 832.2 | 1.79 | 1050.0 | 0.952 | 0.968 | 0.986 | 0 | 1.5 | 2.9× faster |
| write | per doc | encoding/json Marshal of any | 213.7 | 7.16 | 262.7 | 3.807 | 3.903 | 3.970 | 21 | 4.3 | baseline |
| write | per doc | goccy/go-json Marshal of any | 466.8 | 3.28 | 573.7 | 1.743 | 1.764 | 1.785 | 1 | 1.6 | 2.2× faster |
| write | per doc | encoding/json Marshal of the Go types | 330.5 | 4.44 | 423.5 | 2.361 | 2.378 | 2.454 | 5 | 3.8 | 1.61× faster |
| write | per doc | goccy/go-json Marshal of the Go types | 755.7 | 1.94 | 968.2 | 1.033 | 1.048 | 1.062 | 1 | 1.5 | 3.7× faster |
| write | per doc | haus.FormatValue (minimised) | 738.4 | 2.02 | 932.3 | 1.073 | 1.079 | 1.096 | 1 | 1.5 | 3.5× faster |
| write | per doc | haus.FormatValue (compact) | 753.8 | 2.07 | 909.2 | 1.100 | 1.107 | 1.159 | 1 | 1.6 | 3.5× faster |
| write | per doc | haus Type.Format minimised (typed: Type.Encode + FormatValue in one pass) | 464.9 | 3.08 | 609.7 | 1.640 | 1.654 | 1.665 | 2 | 1.5 | 2.3× faster |

haus typed against JSON with the same schema (Go): the Go types (decoded and encoded by encoding/json and by goccy/go-json) are generated from the JSON Schema convert derives from the haus schema (`corpus/<source>.schema.json`). Before timing, every baseline accepted every document and rejected 0 of 5 mutated (enum), 5 of 5 mutated (format), 0 of 5 mutated (missing), 5 of 5 mutated (type); the typed haus write writes other text than the document (members in the schema's order, members it doesn't list dropped) for 35 documents, encoding/json's write of the Go types other text than the document for 244; the typed JSON round trip (decode into the Go types, encode) gives the members the schema lists with the same values, but encoding/json rounds numbers in 0, respells date-times in 4 and drops optional members that are null in 54 documents; goccy/go-json rounds numbers in 0, respells date-times in 4 and drops optional members that are null in 54 documents. encoding/json go1.27.4, goccy/go-json v0.12.0.

| Task | Input | haus | JSON | JSON MB/s | haus MB/s | haus vs JSON |
|---|---|---|---|---:|---:|---|
| typed (parse + check) | corpus | haus.ParseAll + Type.Decode | encoding/json Unmarshal into any | 121.5 | 200.1 | 1.69× faster |
| typed (parse + check) | corpus | haus.ParseAll + Type.Decode | goccy/go-json Unmarshal into any | 396.5 | 200.1 | 1.93× slower |
| typed (parse + check) | per doc | haus Type.Parse (haus.Parse + Type.Decode) | encoding/json Unmarshal into any | 115.3 | 189.6 | 1.69× faster |
| typed (parse + check) | per doc | haus Type.Parse (haus.Parse + Type.Decode) | goccy/go-json Unmarshal into any | 387.9 | 189.6 | 1.99× slower |
| typed (parse + check) | per doc | haus Type.Parse (haus.Parse + Type.Decode) | encoding/json Unmarshal into the Go types | 189.7 | 189.6 | ≈ equal |
| typed (parse + check) | per doc | haus Type.Parse (haus.Parse + Type.Decode) | goccy/go-json Unmarshal into the Go types | 454.5 | 189.6 | 2.3× slower |

### Python

AMD EPYC-Milan Processor (4 cores, 15 GB), linux 6.8.0-155-generic x64, CPython 3.14.10, GC between tasks: yes. time.perf_counter_ns (equal batches), 3000 ms per task after 500 ms warm-up.
p75 and p99 are over the samples (each the mean of a batch of calls). The Python binding has no compact or minimised writer yet: haus's write is `haus.canonical` (minimised, keys sorted). json.loads → json.dumps wrote 0 documents back as another document (numbers as float).

| Task | Input | Implementation | MB/s | µs / doc | ops/s | mean ms | p75 ms | p99 ms | vs JSON |
|---|---|---|---:|---:|---:|---:|---:|---:|---|
| parse | corpus | json.loads | 183.3 | 8.35 | 225.2 | 4.441 | 4.266 | 5.255 | baseline |
| parse | corpus | orjson.loads | 381.7 | 4.01 | 469.0 | 2.132 | 2.410 | 2.601 | 2.1× faster |
| parse | corpus | haus.parse_all | 136.3 | 10.93 | 172.0 | 5.814 | 5.636 | 7.352 | 1.31× slower |
| parse | per doc | json.loads | 203.4 | 7.52 | 250.1 | 3.998 | 3.783 | 4.903 | baseline |
| parse | per doc | orjson.loads | 361.3 | 4.23 | 444.2 | 2.251 | 2.553 | 2.804 | 1.78× faster |
| parse | per doc | haus.parse | 107.8 | 13.81 | 136.1 | 7.345 | 8.037 | 8.097 | 1.84× slower |
| typed | corpus | haus.parse_all + SchemaType.decode | 68.9 | 21.63 | 86.9 | 11.508 | 11.187 | 14.623 | 2.6× slower |
| typed | per doc | SchemaType.parse | 87.4 | 17.03 | 110.4 | 9.058 | 10.077 | 10.928 | 2.3× slower |
| typed | per doc | pydantic TypeAdapter.validate_json (strict) | 157.3 | 9.72 | 193.4 | 5.171 | 5.790 | 5.877 | 1.29× slower |
| typed | per doc | msgspec.json.Decoder(type).decode | 458.3 | 3.34 | 563.6 | 1.774 | 1.670 | 2.227 | 2.3× faster |
| write | corpus | json.dumps | 304.0 | 5.03 | 373.5 | 2.677 | 2.681 | 2.689 | baseline |
| write | corpus | orjson.dumps | 2525.6 | 0.61 | 3103.3 | 0.322 | 0.324 | 0.328 | 8.3× faster |
| write | corpus | haus.canonical (each, a stream) | 288.5 | 5.16 | 364.0 | 2.747 | 2.752 | 2.762 | ≈ equal |
| write | per doc | json.dumps | 219.1 | 6.98 | 269.5 | 3.711 | 3.723 | 3.773 | baseline |
| write | per doc | orjson.dumps | 2122.4 | 0.72 | 2609.7 | 0.383 | 0.384 | 0.386 | 9.7× faster |
| write | per doc | haus.canonical | 316.8 | 4.70 | 400.2 | 2.499 | 2.499 | 2.541 | 1.49× faster |
| write | per doc | SchemaType.canonical (typed) | 27.5 | 52.15 | 36.0 | 27.743 | 27.909 | 28.147 | 7.5× slower |
| write | per doc | pydantic TypeAdapter.dump_json (typed) | 346.2 | 4.25 | 442.4 | 2.260 | 2.261 | 2.269 | 1.64× faster |
| write | per doc | msgspec.json.Encoder.encode (typed) | 1169.2 | 1.26 | 1494.2 | 0.669 | 0.670 | 0.684 | 5.5× faster |

haus typed against JSON with the same schema (Python): the validators and the writer are built from the JSON Schema convert derives from the haus schema (`corpus/<source>.schema.json`). Before timing, every validator accepted every document and rejected 5 mutated (type), 5 mutated (missing), 5 mutated (enum), 5 mutated (format); the typed haus write writes other text than the document (members in the schema's order, members it doesn't list dropped) for 35 documents, pydantic or msgspec writes other text than the document for 190. orjson 3.13.0, pydantic 2.14.3, msgspec 0.22.0.

| Task | Input | haus | JSON | JSON MB/s | haus MB/s | haus vs JSON |
|---|---|---|---|---:|---:|---:|
| typed (parse + check) | corpus | haus.parse_all + SchemaType.decode | json.loads | 183.3 | 68.9 | 2.6× slower |
| typed (parse + check) | corpus | haus.parse_all + SchemaType.decode | orjson.loads | 381.7 | 68.9 | 5.4× slower |
| typed (parse + check) | per doc | SchemaType.parse | json.loads | 203.4 | 87.4 | 2.3× slower |
| typed (parse + check) | per doc | SchemaType.parse | orjson.loads | 361.3 | 87.4 | 4.0× slower |
| typed (parse + check) | per doc | SchemaType.parse | pydantic TypeAdapter.validate_json (strict) | 157.3 | 87.4 | 1.75× slower |
| typed (parse + check) | per doc | SchemaType.parse | msgspec.json.Decoder(type).decode | 458.3 | 87.4 | 5.1× slower |
| typed write | per doc | SchemaType.canonical (typed) | json.dumps | 219.1 | 27.5 | 7.5× slower |
| typed write | per doc | SchemaType.canonical (typed) | orjson.dumps | 2122.4 | 27.5 | 72.4× slower |
| typed write | per doc | SchemaType.canonical (typed) | pydantic TypeAdapter.dump_json (typed) | 346.2 | 27.5 | 12.3× slower |
| typed write | per doc | SchemaType.canonical (typed) | msgspec.json.Encoder.encode (typed) | 1169.2 | 27.5 | 41.5× slower |

### JVM

AMD EPYC-Milan Processor (4 cores, 15 GB), linux 6.8.0-155-generic x64, java 25.0.5.1+2-LTS (OpenJDK 64-Bit Server VM, Eclipse Adoptium), GC between tasks: yes. JMH 1.37 (average time; 1 round, a fork per task and round), 3000 ms per task after 2000 ms warm-up.
p75 and p99 are over the samples (each the mean of one JMH iteration, of every round); bytes allocated are JMH's gc profiler's (gc.alloc.rate.norm), the number of allocations isn't counted. Jackson's `JsonNode` tree wrote 0 documents back as another document (floating-point numbers as double).

| Task | Input | Implementation | MB/s | µs / doc | ops/s | mean ms | p75 ms | p99 ms | KB allocated / doc | vs JSON |
|---|---|---|---:|---:|---:|---:|---:|---:|---:|---|
| parse | corpus | ObjectMapper.readTree (JsonNode) | 564.5 | 2.71 | 693.6 | 1.442 | 1.454 | 1.493 | 4.6 | baseline |
| parse | corpus | Haus.parseAll | 532.5 | 2.80 | 671.9 | 1.488 | 1.512 | 1.598 | 6.3 | ≈ equal |
| parse | per doc | ObjectMapper.readTree (JsonNode) | 515.5 | 2.97 | 633.8 | 1.578 | 1.588 | 1.639 | 5.4 | baseline |
| parse | per doc | Haus.parse | 496.2 | 3.00 | 626.9 | 1.595 | 1.624 | 1.727 | 6.9 | ≈ equal |
| typed | corpus | Haus.parseAll + SchemaType.decode | 326.6 | 4.56 | 412.1 | 2.427 | 2.445 | 2.545 | 7.9 | 1.68× slower |
| typed | per doc | Haus.parse + SchemaType.decode | 308.5 | 4.82 | 389.7 | 2.566 | 2.596 | 2.692 | 8.5 | 1.63× slower |
| write | corpus | ObjectMapper.writeValueAsString | 564.1 | 2.71 | 693.1 | 1.443 | 1.452 | 1.467 | 10.4 | baseline |
| write | corpus | Haus.writeAll (minimised, a stream) | 607.9 | 2.45 | 767.0 | 1.304 | 1.309 | 1.311 | 11.6 | 1.11× faster |
| write | per doc | ObjectMapper.writeValueAsString | 634.6 | 2.41 | 780.3 | 1.282 | 1.305 | 1.349 | 2.9 | baseline |
| write | per doc | Haus.write (minimised) | 622.2 | 2.39 | 785.5 | 1.273 | 1.295 | 1.366 | 5.7 | ≈ equal |
| write | per doc | Haus.write (compact) | 652.8 | 2.39 | 787.3 | 1.270 | 1.285 | 1.388 | 6.1 | ≈ equal |
| write | per doc | SchemaType.encode + Haus.write (minimised) (typed) | 315.1 | 4.55 | 413.2 | 2.420 | 2.435 | 2.481 | 7.0 | 1.89× slower |
| write | per doc | ObjectMapper.writeValueAsString (members sorted) | 405.7 | 3.77 | 498.9 | 2.004 | 2.034 | 2.044 | 4.5 | 1.56× slower |
| write | per doc | Haus.canonical | 431.2 | 3.45 | 544.7 | 1.836 | 1.850 | 1.924 | 6.3 | 1.43× slower |

### Zig

unknown (4 cores, 0 GB), linux 6.8.0-155-generic x64, zig 0.17.1 (fast). own timer (std.Io awake clock): warm-up, then equal batches, 3000 ms per task after 1000 ms warm-up.
p75 and p99 are over the samples (each the mean of a batch of calls). gh-archive is not measured (personal data). std.json's `Value` wrote 6 documents back as another document (numbers as i64 or f64).

| Task | Input | Implementation | MB/s | µs / doc | ops/s | mean ms | p75 ms | p99 ms | vs JSON |
|---|---|---|---:|---:|---:|---:|---:|---:|---|
| parse | corpus | std.json.parseFromSlice (Value) | 166.1 | 9.21 | 204.1 | 4.901 | 4.905 | 4.950 | baseline |
| parse | corpus | haus.parseAll | 280.3 | 5.31 | 353.7 | 2.827 | 2.832 | 2.857 | 1.73× faster |
| parse | per doc | std.json.parseFromSlice (Value) | 251.4 | 6.08 | 309.2 | 3.234 | 3.254 | 3.277 | baseline |
| parse | per doc | haus.parse | 388.3 | 3.83 | 490.6 | 2.038 | 2.048 | 2.060 | 1.59× faster |
| typed | corpus | haus.parseAll + decoding.decode | 163.4 | 9.12 | 206.2 | 4.851 | 4.867 | 4.891 | ≈ equal |
| typed | per doc | decoding.decodeText (parse + decode) | 182.7 | 8.15 | 230.8 | 4.333 | 4.347 | 4.458 | 1.34× slower |
| write | corpus | std.json.Stringify.valueAlloc | 454.0 | 3.37 | 557.9 | 1.793 | 1.804 | 1.821 | baseline |
| write | corpus | haus.stringifyAll minimised (stream) | 311.7 | 4.78 | 393.2 | 2.543 | 2.549 | 2.572 | 1.42× slower |
| write | per doc | std.json.Stringify.valueAlloc | 532.3 | 2.87 | 654.6 | 1.528 | 1.531 | 1.547 | baseline |
| write | per doc | haus.stringify minimised | 357.4 | 4.16 | 451.5 | 2.215 | 2.219 | 2.229 | 1.45× slower |
| write | per doc | haus.stringify compact | 370.6 | 4.20 | 447.3 | 2.236 | 2.243 | 2.295 | 1.46× slower |
| write | per doc | decoding.encode + haus.stringify minimised (typed) | 162.7 | 8.80 | 213.6 | 4.682 | 4.687 | 4.752 | 3.1× slower |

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
| haus pretty / JSON pretty (2 spaces) | 155791 | 166493 | 0.936 (−6.4%) | 0.924 | 0.918 | 1% |
| haus minimised, enums as strings / JSON minified | 82871 | 94007 | 0.882 (−11.8%) | 0.871 | 0.867 | 0% |
| haus pretty, enums as strings / JSON pretty | 155791 | 166493 | 0.936 (−6.4%) | 0.924 | 0.918 | 1% |
| plain haus minimised (no schema) / JSON minified | 84783 | 94007 | 0.902 (−9.8%) | 0.894 | 0.896 | 0% |
| plain haus pretty (no schema) / JSON pretty | 158420 | 166493 | 0.952 (−4.8%) | 0.948 | 0.944 | 1% |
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
|---|---|---:|---:|---:|---:|---:|---:|---:|---:|---:|---|---:|---:|
| parse | corpus | 72.7 | 2.9× slower | 114.7 | 1.05× slower | 157.5 | 3.1× faster | 51.6 | 1.79× slower | 361.2 | 1.18× faster | 155.6 | 1.91× faster |
| parse | per doc | 70.3 | 2.9× slower | 139.7 | 1.21× slower | 142.0 | 3.0× faster | 37.9 | 1.85× slower | 366.3 | 1.24× faster | 230.3 | 1.46× faster |
| typed | corpus | 38.5 | 5.4× slower | 54.1 | 2.2× slower | 105.5 | 2.1× faster | 28.4 | 3.3× slower | 211.1 | 1.45× slower | 70.4 | 1.16× slower |
| typed | per doc | 55.8 | 3.6× slower | 53.0 | 3.2× slower | 97.8 | 2.1× faster | 50.5 | 1.39× slower | 211.5 | 1.40× slower | 140.3 | 1.12× slower |
| write minimised | corpus | 127.4 | 5.4× slower | 772.5 | 1.10× slower | 595.0 | 3.5× faster |  |  | 491.0 | 1.11× faster | 299.0 | 1.12× slower |
| write minimised | per doc | 158.2 | 3.5× slower | 832.1 | 1.11× faster | 490.1 | 4.0× faster |  |  | 478.6 | ≈ equal | 396.7 | 1.14× slower |
| write compact | per doc | 181.5 | 3.4× slower | 908.2 | 1.06× faster | 536.6 | 3.8× faster |  |  | 475.3 | 1.13× slower | 436.1 | 1.18× slower |
| write canonical | corpus |  |  |  |  |  |  | 194.3 | 1.33× faster |  |  |  |  |
| write canonical | per doc |  |  |  |  |  |  | 199.1 | 2.3× faster | 370.1 | 1.27× slower |  |  |

### TypeScript

AMD EPYC-Milan Processor (4 cores, 15 GB), linux 6.8.0-155-generic x64, node 26.13.1, GC between tasks: yes. tinybench 6.2.3, 2000 ms per task after 500 ms warm-up.
JSON.parse → JSON.stringify changed the text of 0 documents (numbers a JS number can't hold exactly).

| Task | Input | Implementation | MB/s | µs / doc | ops/s | mean ms | p75 ms | p99 ms | vs JSON |
|---|---|---|---:|---:|---:|---:|---:|---:|---|
| parse | corpus | JSON.parse | 235.1 | 1.68 | 2504.5 | 0.401 | 0.405 | 0.460 | baseline |
| parse | corpus | haus parseAll | 72.7 | 4.80 | 883.2 | 1.146 | 1.122 | 1.967 | 2.9× slower |
| parse | per doc | JSON.parse | 228.1 | 1.72 | 2431.3 | 0.412 | 0.416 | 0.463 | baseline |
| parse | per doc | haus parse | 70.3 | 4.93 | 857.8 | 1.179 | 1.156 | 1.947 | 2.9× slower |
| typed | corpus | JSON.parse + Zod | 43.2 | 9.13 | 460.4 | 2.183 | 2.201 | 2.689 | 5.4× slower |
| typed | corpus | JSON.parse + Ajv | 105.7 | 3.73 | 1126.3 | 0.892 | 0.890 | 1.318 | 2.2× slower |
| typed | corpus | JSON.parse + TypeBox | 88.6 | 4.45 | 944.2 | 1.064 | 1.056 | 1.478 | 2.7× slower |
| typed | corpus | haus parseAll + decode | 38.5 | 9.07 | 482.3 | 2.167 | 2.014 | 6.482 | 5.4× slower |
| typed | per doc | JSON.parse + Zod | 43.0 | 9.15 | 459.6 | 2.186 | 2.174 | 2.946 | 5.3× slower |
| typed | per doc | JSON.parse + Ajv | 98.5 | 3.99 | 1051.3 | 0.954 | 0.949 | 1.164 | 2.3× slower |
| typed | per doc | JSON.parse + TypeBox | 83.5 | 4.71 | 892.3 | 1.126 | 1.114 | 1.388 | 2.7× slower |
| typed | per doc | haus parse + decode (h.parse) | 55.8 | 6.21 | 842.3 | 1.484 | 1.140 | 10.247 | 3.6× slower |
| write | corpus | JSON.stringify | 774.5 | 0.51 | 8248.2 | 0.122 | 0.120 | 0.145 | baseline |
| write | corpus | fast-json-stringify | 80.7 | 4.88 | 867.0 | 1.166 | 1.142 | 1.995 | 9.6× slower |
| write | corpus | haus format minimised | 127.4 | 2.74 | 1580.1 | 0.654 | 0.626 | 1.440 | 5.4× slower |
| write | corpus | haus h.stringify minimised (typed) | 171.1 | 2.04 | 2100.4 | 0.487 | 0.473 | 1.032 | 4.0× slower |
| write | per doc | JSON.stringify | 619.9 | 0.63 | 6615.2 | 0.152 | 0.151 | 0.179 | baseline |
| write | per doc | fast-json-stringify | 82.1 | 4.78 | 878.5 | 1.143 | 1.139 | 1.444 | 7.5× slower |
| write | per doc | haus stringify minimised | 158.2 | 2.19 | 1918.6 | 0.524 | 0.523 | 0.658 | 3.5× slower |
| write | per doc | haus h.stringify minimised (typed) | 172.7 | 2.01 | 2106.4 | 0.479 | 0.476 | 0.651 | 3.2× slower |
| write | per doc | haus stringify compact | 181.5 | 2.17 | 1941.0 | 0.519 | 0.516 | 0.653 | 3.4× slower |

haus typed against JSON with the same schema (TypeScript): the validators and the writer are built from the JSON Schema convert derives from the haus schema (`corpus/<source>.schema.json`). Before timing, every validator accepted every document and rejected 5 mutated (type), 5 mutated (missing), 0 mutated (enum), 0 mutated (format); the typed haus write writes other text than the document (members in the schema's order, members it doesn't list dropped) for 205 documents, fast-json-stringify writes other text than JSON.stringify for 229. zod 4.6.7, ajv 8.20.0, ajv-formats 3.0.1, typebox 1.4.4, fast-json-stringify 7.3.1.

| Task | Input | haus | JSON | JSON MB/s | haus MB/s | haus vs JSON |
|---|---|---|---|---:|---:|---|
| typed (parse + check) | corpus | haus parseAll + decode | JSON.parse | 235.1 | 38.5 | 5.4× slower |
| typed (parse + check) | corpus | haus parseAll + decode | JSON.parse + Zod | 43.2 | 38.5 | ≈ equal |
| typed (parse + check) | corpus | haus parseAll + decode | JSON.parse + Ajv | 105.7 | 38.5 | 2.4× slower |
| typed (parse + check) | corpus | haus parseAll + decode | JSON.parse + TypeBox | 88.6 | 38.5 | 2.0× slower |
| typed (parse + check) | per doc | haus parse + decode (h.parse) | JSON.parse | 228.1 | 55.8 | 3.6× slower |
| typed (parse + check) | per doc | haus parse + decode (h.parse) | JSON.parse + Zod | 43.0 | 55.8 | 1.47× faster |
| typed (parse + check) | per doc | haus parse + decode (h.parse) | JSON.parse + Ajv | 98.5 | 55.8 | 1.56× slower |
| typed (parse + check) | per doc | haus parse + decode (h.parse) | JSON.parse + TypeBox | 83.5 | 55.8 | 1.32× slower |
| typed write | corpus | haus h.stringify minimised (typed) | JSON.stringify | 774.5 | 171.1 | 4.0× slower |
| typed write | corpus | haus h.stringify minimised (typed) | fast-json-stringify | 80.7 | 171.1 | 2.4× faster |
| typed write | per doc | haus h.stringify minimised (typed) | JSON.stringify | 619.9 | 172.7 | 3.2× slower |
| typed write | per doc | haus h.stringify minimised (typed) | fast-json-stringify | 82.1 | 172.7 | 2.4× faster |

### Rust

AMD EPYC-Milan Processor (4 cores, 15 GB), linux 6.8.0-155-generic x64, rustc 1.99.0 (b940084d7 2026-09-28). criterion 0.8.2, 3000 ms per task after 1000 ms warm-up.
p75 and p99 are over criterion's samples (each the mean of a batch of calls). serde_json's `Value` wrote 0 documents back as another document (numbers in another spelling; it also sorts members, which isn't counted).

| Task | Input | Implementation | MB/s | µs / doc | ops/s | mean ms | p75 ms | p99 ms | vs JSON |
|---|---|---|---:|---:|---:|---:|---:|---:|---|
| parse | corpus | serde_json::from_str (Value) | 136.4 | 2.89 | 1447.4 | 0.691 | 0.692 | 0.695 | baseline |
| parse | corpus | haus::parse | 114.7 | 3.04 | 1376.6 | 0.726 | 0.728 | 0.733 | 1.05× slower |
| parse | per doc | serde_json::from_str (Value) | 191.2 | 2.06 | 2033.9 | 0.492 | 0.493 | 0.499 | baseline |
| parse | per doc | haus::parse | 139.7 | 2.48 | 1685.2 | 0.593 | 0.595 | 0.627 | 1.21× slower |
| typed | corpus | haus::parse + Schema::decode | 54.1 | 6.45 | 648.9 | 1.541 | 1.547 | 1.578 | 2.2× slower |
| typed | per doc | haus::parse + Schema::decode | 53.0 | 6.54 | 639.6 | 1.563 | 1.568 | 1.577 | 3.2× slower |
| write | corpus | serde_json::to_string | 965.0 | 0.41 | 10239.3 | 0.098 | 0.098 | 0.102 | baseline |
| write | corpus | haus::to_string_minimised (stream) | 772.5 | 0.45 | 9268.7 | 0.108 | 0.108 | 0.113 | 1.10× slower |
| write | per doc | serde_json::to_string | 852.5 | 0.46 | 9068.7 | 0.110 | 0.111 | 0.112 | baseline |
| write | per doc | haus::to_string_minimised | 832.1 | 0.42 | 10041.4 | 0.100 | 0.100 | 0.102 | 1.11× faster |
| write | per doc | haus::to_string (compact) | 908.2 | 0.43 | 9633.3 | 0.104 | 0.104 | 0.112 | 1.06× faster |

### Go

AMD EPYC-Milan Processor (4 cores, 15 GB), linux 6.8.0-155-generic x64, go1.27.4, GC between tasks: yes. testing.Benchmark (b.Loop), 3000 ms per task after 1000 ms warm-up.
p75 and p99 are over the samples (each the mean of one testing.Benchmark run); allocations are testing's (-benchmem). encoding/json through `any` wrote 0 documents back as another document (numbers as float64; it also sorts members, which isn't counted).

| Task | Input | Implementation | MB/s | µs / doc | ops/s | mean ms | p75 ms | p99 ms | allocs / doc | KB allocated / doc | vs JSON |
|---|---|---|---:|---:|---:|---:|---:|---:|---:|---:|---|
| parse | corpus | encoding/json Unmarshal into any | 57.1 | 6.91 | 605.7 | 1.651 | 1.658 | 1.700 | 86 | 4.0 | baseline |
| parse | corpus | goccy/go-json Unmarshal into any | 154.0 | 2.56 | 1634.2 | 0.612 | 0.618 | 0.624 | 65 | 3.6 | 2.7× faster |
| parse | corpus | haus.ParseAll | 157.5 | 2.21 | 1889.3 | 0.529 | 0.531 | 0.542 | 36 | 1.8 | 3.1× faster |
| parse | per doc | encoding/json Unmarshal into any | 53.9 | 7.29 | 573.6 | 1.743 | 1.760 | 1.789 | 87 | 4.0 | baseline |
| parse | per doc | goccy/go-json Unmarshal into any | 148.8 | 2.64 | 1583.2 | 0.632 | 0.638 | 0.653 | 66 | 3.5 | 2.8× faster |
| parse | per doc | haus.Parse | 142.0 | 2.44 | 1713.2 | 0.584 | 0.589 | 0.598 | 38 | 1.8 | 3.0× faster |
| typed | corpus | haus.ParseAll + Type.Decode | 105.5 | 3.31 | 1265.4 | 0.790 | 0.795 | 0.805 | 39 | 2.0 | 2.1× faster |
| typed | per doc | encoding/json Unmarshal into the Go types | 59.0 | 6.67 | 627.5 | 1.594 | 1.619 | 1.679 | 27 | 1.9 | 1.09× faster |
| typed | per doc | goccy/go-json Unmarshal into the Go types | 125.9 | 3.12 | 1338.9 | 0.747 | 0.756 | 0.782 | 32 | 3.3 | 2.3× faster |
| typed | per doc | haus Type.Parse (haus.Parse + Type.Decode) | 97.8 | 3.55 | 1179.9 | 0.848 | 0.857 | 0.889 | 41 | 1.9 | 2.1× faster |
| write | corpus | encoding/json Marshal of any | 192.2 | 2.06 | 2032.6 | 0.492 | 0.492 | 0.513 | 1 | 0.4 | baseline |
| write | corpus | goccy/go-json Marshal of any | 254.5 | 1.55 | 2691.7 | 0.372 | 0.373 | 0.389 | 0 | 0.4 | 1.32× faster |
| write | corpus | haus.FormatValues (minimised, a stream) | 595.0 | 0.59 | 7138.9 | 0.140 | 0.142 | 0.145 | 0 | 0.4 | 3.5× faster |
| write | per doc | encoding/json Marshal of any | 139.1 | 2.84 | 1475.4 | 0.678 | 0.680 | 0.697 | 12 | 0.6 | baseline |
| write | per doc | goccy/go-json Marshal of any | 235.7 | 1.67 | 2499.1 | 0.400 | 0.401 | 0.416 | 1 | 0.4 | 1.69× faster |
| write | per doc | encoding/json Marshal of the Go types | 120.3 | 3.28 | 1277.1 | 0.783 | 0.786 | 0.792 | 7 | 0.9 | 1.16× slower |
| write | per doc | goccy/go-json Marshal of the Go types | 153.1 | 2.57 | 1625.2 | 0.615 | 0.621 | 0.650 | 2 | 0.8 | 1.10× faster |
| write | per doc | haus.FormatValue (minimised) | 490.1 | 0.71 | 5896.5 | 0.170 | 0.171 | 0.177 | 1 | 0.4 | 4.0× faster |
| write | per doc | haus.FormatValue (compact) | 536.6 | 0.74 | 5677.1 | 0.176 | 0.178 | 0.180 | 1 | 0.4 | 3.8× faster |
| write | per doc | haus Type.Format minimised (typed: Type.Encode + FormatValue in one pass) | 230.0 | 1.51 | 2771.7 | 0.361 | 0.362 | 0.374 | 3 | 0.5 | 1.88× faster |

haus typed against JSON with the same schema (Go): the Go types (decoded and encoded by encoding/json and by goccy/go-json) are generated from the JSON Schema convert derives from the haus schema (`corpus/<source>.schema.json`). Before timing, every baseline accepted every document and rejected 0 of 0 mutated (enum), 0 of 0 mutated (format), 5 of 5 mutated (missing), 5 of 5 mutated (type); the typed haus write writes other text than the document (members in the schema's order, members it doesn't list dropped) for 4 documents, encoding/json's write of the Go types other text than the document for 230; the typed JSON round trip (decode into the Go types, encode) gives the members the schema lists with the same values, but encoding/json rounds numbers in 0, respells date-times in 0 and drops optional members that are null in 0 documents; goccy/go-json rounds numbers in 0, respells date-times in 0 and drops optional members that are null in 0 documents. encoding/json go1.27.4, goccy/go-json v0.12.0.

| Task | Input | haus | JSON | JSON MB/s | haus MB/s | haus vs JSON |
|---|---|---|---|---:|---:|---:|
| typed (parse + check) | corpus | haus.ParseAll + Type.Decode | encoding/json Unmarshal into any | 57.1 | 105.5 | 2.1× faster |
| typed (parse + check) | corpus | haus.ParseAll + Type.Decode | goccy/go-json Unmarshal into any | 154.0 | 105.5 | 1.29× slower |
| typed (parse + check) | per doc | haus Type.Parse (haus.Parse + Type.Decode) | encoding/json Unmarshal into any | 53.9 | 97.8 | 2.1× faster |
| typed (parse + check) | per doc | haus Type.Parse (haus.Parse + Type.Decode) | goccy/go-json Unmarshal into any | 148.8 | 97.8 | 1.34× slower |
| typed (parse + check) | per doc | haus Type.Parse (haus.Parse + Type.Decode) | encoding/json Unmarshal into the Go types | 59.0 | 97.8 | 1.88× faster |
| typed (parse + check) | per doc | haus Type.Parse (haus.Parse + Type.Decode) | goccy/go-json Unmarshal into the Go types | 125.9 | 97.8 | 1.13× slower |

### Python

AMD EPYC-Milan Processor (4 cores, 15 GB), linux 6.8.0-155-generic x64, CPython 3.14.10, GC between tasks: yes. time.perf_counter_ns (equal batches), 3000 ms per task after 500 ms warm-up.
p75 and p99 are over the samples (each the mean of a batch of calls). The Python binding has no compact or minimised writer yet: haus's write is `haus.canonical` (minimised, keys sorted). json.loads → json.dumps wrote 0 documents back as another document (numbers as float).

| Task | Input | Implementation | MB/s | µs / doc | ops/s | mean ms | p75 ms | p99 ms | vs JSON |
|---|---|---|---:|---:|---:|---:|---:|---:|---|
| parse | corpus | json.loads | 104.3 | 3.78 | 1106.5 | 0.904 | 0.973 | 1.058 | baseline |
| parse | corpus | orjson.loads | 155.7 | 2.53 | 1651.7 | 0.605 | 0.647 | 0.714 | 1.49× faster |
| parse | corpus | haus.parse_all | 51.6 | 6.76 | 619.2 | 1.615 | 1.860 | 1.888 | 1.79× slower |
| parse | per doc | json.loads | 79.6 | 4.94 | 847.2 | 1.180 | 1.299 | 1.317 | baseline |
| parse | per doc | orjson.loads | 159.7 | 2.46 | 1699.2 | 0.589 | 0.602 | 0.614 | 2.0× faster |
| parse | per doc | haus.parse | 37.9 | 9.16 | 456.7 | 2.189 | 2.409 | 2.437 | 1.85× slower |
| typed | corpus | haus.parse_all + SchemaType.decode | 28.4 | 12.29 | 340.4 | 2.938 | 3.085 | 3.150 | 3.3× slower |
| typed | per doc | SchemaType.parse | 50.5 | 6.86 | 609.9 | 1.640 | 1.820 | 1.873 | 1.39× slower |
| typed | per doc | pydantic TypeAdapter.validate_json (strict) | 30.7 | 12.80 | 326.9 | 3.059 | 3.280 | 3.328 | 2.6× slower |
| typed | per doc | msgspec.json.Decoder(type).decode | 145.4 | 2.71 | 1546.2 | 0.647 | 0.683 | 0.690 | 1.83× faster |
| write | corpus | json.dumps | 164.6 | 2.40 | 1746.9 | 0.572 | 0.574 | 0.580 | baseline |
| write | corpus | orjson.dumps | 1172.0 | 0.34 | 12435.1 | 0.080 | 0.081 | 0.082 | 7.1× faster |
| write | corpus | haus.canonical (each, a stream) | 194.3 | 1.80 | 2330.8 | 0.429 | 0.430 | 0.430 | 1.33× faster |
| write | per doc | json.dumps | 98.2 | 4.00 | 1045.0 | 0.957 | 0.958 | 0.961 | baseline |
| write | per doc | orjson.dumps | 893.9 | 0.44 | 9509.1 | 0.105 | 0.106 | 0.106 | 9.1× faster |
| write | per doc | haus.canonical | 199.1 | 1.74 | 2402.6 | 0.416 | 0.415 | 0.442 | 2.3× faster |
| write | per doc | SchemaType.canonical (typed) | 11.3 | 30.72 | 136.2 | 7.341 | 7.354 | 7.368 | 7.7× slower |
| write | per doc | pydantic TypeAdapter.dump_json (typed) | 55.2 | 7.11 | 588.2 | 1.700 | 1.705 | 1.713 | 1.78× slower |
| write | per doc | msgspec.json.Encoder.encode (typed) | 723.7 | 0.54 | 7708.1 | 0.130 | 0.130 | 0.131 | 7.4× faster |

haus typed against JSON with the same schema (Python): the validators and the writer are built from the JSON Schema convert derives from the haus schema (`corpus/<source>.schema.json`). Before timing, every validator accepted every document and rejected 5 mutated (type), 5 mutated (missing); the typed haus write writes other text than the document (members in the schema's order, members it doesn't list dropped) for 4 documents, pydantic or msgspec writes other text than the document for 230. orjson 3.13.0, pydantic 2.14.3, msgspec 0.22.0.

| Task | Input | haus | JSON | JSON MB/s | haus MB/s | haus vs JSON |
|---|---|---|---|---:|---:|---:|
| typed (parse + check) | corpus | haus.parse_all + SchemaType.decode | json.loads | 104.3 | 28.4 | 3.3× slower |
| typed (parse + check) | corpus | haus.parse_all + SchemaType.decode | orjson.loads | 155.7 | 28.4 | 4.9× slower |
| typed (parse + check) | per doc | SchemaType.parse | json.loads | 79.6 | 50.5 | 1.39× slower |
| typed (parse + check) | per doc | SchemaType.parse | orjson.loads | 159.7 | 50.5 | 2.8× slower |
| typed (parse + check) | per doc | SchemaType.parse | pydantic TypeAdapter.validate_json (strict) | 30.7 | 50.5 | 1.87× faster |
| typed (parse + check) | per doc | SchemaType.parse | msgspec.json.Decoder(type).decode | 145.4 | 50.5 | 2.5× slower |
| typed write | per doc | SchemaType.canonical (typed) | json.dumps | 98.2 | 11.3 | 7.7× slower |
| typed write | per doc | SchemaType.canonical (typed) | orjson.dumps | 893.9 | 11.3 | 69.8× slower |
| typed write | per doc | SchemaType.canonical (typed) | pydantic TypeAdapter.dump_json (typed) | 55.2 | 11.3 | 4.3× slower |
| typed write | per doc | SchemaType.canonical (typed) | msgspec.json.Encoder.encode (typed) | 723.7 | 11.3 | 56.6× slower |

### JVM

AMD EPYC-Milan Processor (4 cores, 15 GB), linux 6.8.0-155-generic x64, java 25.0.5.1+2-LTS (OpenJDK 64-Bit Server VM, Eclipse Adoptium), GC between tasks: yes. JMH 1.37 (average time; 1 round, a fork per task and round), 3000 ms per task after 2000 ms warm-up.
p75 and p99 are over the samples (each the mean of one JMH iteration, of every round); bytes allocated are JMH's gc profiler's (gc.alloc.rate.norm), the number of allocations isn't counted. Jackson's `JsonNode` tree wrote 0 documents back as another document (floating-point numbers as double).

| Task | Input | Implementation | MB/s | µs / doc | ops/s | mean ms | p75 ms | p99 ms | KB allocated / doc | vs JSON |
|---|---|---|---:|---:|---:|---:|---:|---:|---:|---|
| parse | corpus | ObjectMapper.readTree (JsonNode) | 345.5 | 1.14 | 3666.0 | 0.273 | 0.278 | 0.327 | 3.3 | baseline |
| parse | corpus | Haus.parseAll | 361.2 | 0.97 | 4333.7 | 0.231 | 0.223 | 0.271 | 2.9 | 1.18× faster |
| parse | per doc | ObjectMapper.readTree (JsonNode) | 335.8 | 1.17 | 3572.0 | 0.280 | 0.281 | 0.283 | 4.3 | baseline |
| parse | per doc | Haus.parse | 366.3 | 0.95 | 4419.6 | 0.226 | 0.231 | 0.235 | 3.2 | 1.24× faster |
| typed | corpus | Haus.parseAll + SchemaType.decode | 211.1 | 1.65 | 2533.1 | 0.395 | 0.399 | 0.424 | 3.3 | 1.45× slower |
| typed | per doc | Haus.parse + SchemaType.decode | 211.5 | 1.64 | 2552.2 | 0.392 | 0.401 | 0.429 | 3.7 | 1.40× slower |
| write | corpus | ObjectMapper.writeValueAsString | 501.8 | 0.79 | 5324.6 | 0.188 | 0.188 | 0.194 | 1.3 | baseline |
| write | corpus | Haus.writeAll (minimised, a stream) | 491.0 | 0.71 | 5891.3 | 0.170 | 0.172 | 0.181 | 1.5 | 1.11× faster |
| write | per doc | ObjectMapper.writeValueAsString | 533.1 | 0.74 | 5671.3 | 0.176 | 0.177 | 0.181 | 1.1 | baseline |
| write | per doc | Haus.write (minimised) | 478.6 | 0.73 | 5758.0 | 0.174 | 0.177 | 0.189 | 1.6 | ≈ equal |
| write | per doc | Haus.write (compact) | 475.3 | 0.83 | 5028.3 | 0.199 | 0.202 | 0.215 | 1.8 | 1.13× slower |
| write | per doc | SchemaType.encode + Haus.write (minimised) (typed) | 241.1 | 1.44 | 2904.6 | 0.344 | 0.353 | 0.361 | 1.9 | 1.95× slower |
| write | per doc | ObjectMapper.writeValueAsString (members sorted) | 386.9 | 1.02 | 4115.6 | 0.243 | 0.251 | 0.274 | 2.7 | 1.38× slower |
| write | per doc | Haus.canonical | 370.1 | 0.94 | 4466.4 | 0.224 | 0.229 | 0.246 | 2.2 | 1.27× slower |

### Zig

unknown (4 cores, 0 GB), linux 6.8.0-155-generic x64, zig 0.17.1 (fast). own timer (std.Io awake clock): warm-up, then equal batches, 3000 ms per task after 1000 ms warm-up.
p75 and p99 are over the samples (each the mean of a batch of calls). gh-archive is not measured (personal data). std.json's `Value` wrote 0 documents back as another document (numbers as i64 or f64).

| Task | Input | Implementation | MB/s | µs / doc | ops/s | mean ms | p75 ms | p99 ms | vs JSON |
|---|---|---|---:|---:|---:|---:|---:|---:|---|
| parse | corpus | std.json.parseFromSlice (Value) | 91.9 | 4.29 | 975.6 | 1.025 | 1.026 | 1.035 | baseline |
| parse | corpus | haus.parseAll | 155.6 | 2.24 | 1867.2 | 0.536 | 0.536 | 0.546 | 1.91× faster |
| parse | per doc | std.json.parseFromSlice (Value) | 178.7 | 2.20 | 1901.4 | 0.526 | 0.527 | 0.544 | baseline |
| parse | per doc | haus.parse | 230.3 | 1.51 | 2779.6 | 0.360 | 0.360 | 0.361 | 1.46× faster |
| typed | corpus | haus.parseAll + decoding.decode | 70.4 | 4.96 | 844.1 | 1.185 | 1.186 | 1.214 | 1.16× slower |
| typed | per doc | decoding.decodeText (parse + decode) | 140.3 | 2.47 | 1693.0 | 0.591 | 0.591 | 0.594 | 1.12× slower |
| write | corpus | std.json.Stringify.valueAlloc | 377.4 | 1.04 | 4004.6 | 0.250 | 0.251 | 0.256 | baseline |
| write | corpus | haus.stringifyAll minimised (stream) | 299.0 | 1.17 | 3587.6 | 0.279 | 0.279 | 0.283 | 1.12× slower |
| write | per doc | std.json.Stringify.valueAlloc | 513.3 | 0.77 | 5460.7 | 0.183 | 0.183 | 0.236 | baseline |
| write | per doc | haus.stringify minimised | 396.7 | 0.87 | 4786.5 | 0.209 | 0.209 | 0.212 | 1.14× slower |
| write | per doc | haus.stringify compact | 436.1 | 0.90 | 4625.4 | 0.216 | 0.217 | 0.220 | 1.18× slower |
| write | per doc | decoding.encode + haus.stringify minimised (typed) | 108.0 | 3.21 | 1304.9 | 0.766 | 0.768 | 0.775 | 4.2× slower |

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
| haus pretty / JSON pretty (2 spaces) | 1170042 | 1497730 | 0.781 (−21.9%) | 0.841 | 0.827 | 0% |
| haus minimised, enums as strings / JSON minified | 835887 | 838365 | 0.997 (−0.3%) | 0.997 | 0.997 | 0% |
| haus pretty, enums as strings / JSON pretty | 1170396 | 1497730 | 0.781 (−21.9%) | 0.842 | 0.828 | 0% |
| plain haus minimised (no schema) / JSON minified | 835533 | 838365 | 0.997 (−0.3%) | 0.996 | 0.996 | 0% |
| plain haus pretty (no schema) / JSON pretty | 1145071 | 1497730 | 0.765 (−23.5%) | 0.828 | 0.813 | 0% |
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
|---|---|---:|---:|---:|---|---:|---:|---:|---:|---:|---:|---:|---:|
| parse | corpus | 63.5 | 3.1× slower | 137.7 | ≈ equal | 137.8 | 2.5× faster | 75.0 | 1.54× slower | 278.4 | 1.20× faster | 139.0 | 2.1× faster |
| parse | per doc | 66.2 | 3.0× slower | 129.5 | 1.17× slower | 135.4 | 2.4× faster | 65.3 | 1.43× slower | 275.4 | 1.16× faster | 189.3 | 3.0× faster |
| typed | corpus | 45.7 | 4.4× slower | 61.1 | 2.2× slower | 104.2 | 1.90× faster | 50.0 | 2.3× slower | 192.6 | 1.21× slower | 86.2 | 1.27× faster |
| typed | per doc | 80.2 | 2.5× slower | 58.5 | 2.6× slower | 110.9 | 2.0× faster | 60.3 | 1.55× slower | 195.4 | 1.21× slower | 52.9 | 1.20× slower |
| write minimised | corpus | 108.4 | 2.6× slower | 1036.2 | 1.31× faster | 677.2 | 4.8× faster |  |  | 580.2 | 1.84× faster | 165.5 | 1.79× slower |
| write minimised | per doc | 211.9 | 1.22× slower | 1091.8 | 1.49× faster | 664.1 | 4.9× faster |  |  | 475.9 | 1.35× faster | 186.7 | 1.92× slower |
| write compact | per doc | 214.1 | 1.33× slower | 1164.9 | 1.44× faster | 719.9 | 4.8× faster |  |  | 508.1 | 1.31× faster | 205.1 | 1.93× slower |
| write canonical | corpus |  |  |  |  |  |  | 231.7 | 2.1× faster |  |  |  |  |
| write canonical | per doc |  |  |  |  |  |  | 238.4 | 2.3× faster | 220.4 | 1.60× slower |  |  |

### TypeScript

AMD EPYC-Milan Processor (4 cores, 15 GB), linux 6.8.0-155-generic x64, node 26.13.1, GC between tasks: yes. tinybench 6.2.3, 2000 ms per task after 500 ms warm-up.
JSON.parse → JSON.stringify changed the text of 0 documents (numbers a JS number can't hold exactly).

| Task | Input | Implementation | MB/s | µs / doc | ops/s | mean ms | p75 ms | p99 ms | vs JSON |
|---|---|---|---:|---:|---:|---:|---:|---:|---|
| parse | corpus | JSON.parse | 200.1 | 23.67 | 239.6 | 4.190 | 4.153 | 5.100 | baseline |
| parse | corpus | haus parseAll | 63.5 | 74.41 | 80.3 | 13.171 | 15.127 | 30.265 | 3.1× slower |
| parse | per doc | JSON.parse | 197.7 | 23.96 | 235.9 | 4.241 | 4.244 | 4.446 | baseline |
| parse | per doc | haus parse | 66.2 | 71.29 | 82.7 | 12.618 | 13.705 | 27.060 | 3.0× slower |
| typed | corpus | JSON.parse + Zod | 84.3 | 56.19 | 100.8 | 9.945 | 10.249 | 10.884 | 2.4× slower |
| typed | corpus | JSON.parse + Ajv | 177.0 | 26.77 | 211.5 | 4.738 | 4.693 | 5.395 | 1.13× slower |
| typed | corpus | JSON.parse + TypeBox | 188.6 | 25.11 | 225.8 | 4.445 | 4.378 | 5.346 | 1.06× slower |
| typed | corpus | haus parseAll + decode | 45.7 | 103.39 | 56.4 | 18.299 | 17.431 | 40.201 | 4.4× slower |
| typed | per doc | JSON.parse + Zod | 88.4 | 53.56 | 105.5 | 9.480 | 9.531 | 9.978 | 2.2× slower |
| typed | per doc | JSON.parse + Ajv | 174.3 | 27.18 | 208.0 | 4.811 | 4.812 | 5.009 | 1.13× slower |
| typed | per doc | JSON.parse + TypeBox | 186.1 | 25.46 | 222.1 | 4.506 | 4.508 | 4.742 | 1.06× slower |
| typed | per doc | haus parse + decode (h.parse) | 80.2 | 58.83 | 104.7 | 10.413 | 12.702 | 25.533 | 2.5× slower |
| write | corpus | JSON.stringify | 283.3 | 16.72 | 339.2 | 2.960 | 2.925 | 3.857 | baseline |
| write | corpus | fast-json-stringify | 122.6 | 38.64 | 162.8 | 6.838 | 9.329 | 13.669 | 2.3× slower |
| write | corpus | haus format minimised | 108.4 | 43.58 | 139.6 | 7.714 | 7.497 | 16.320 | 2.6× slower |
| write | corpus | haus h.stringify minimised (typed) | 58.7 | 80.50 | 76.6 | 14.249 | 16.646 | 22.803 | 4.8× slower |
| write | per doc | JSON.stringify | 260.2 | 18.20 | 311.4 | 3.221 | 3.195 | 3.865 | baseline |
| write | per doc | fast-json-stringify | 163.5 | 28.97 | 196.8 | 5.127 | 5.121 | 7.713 | 1.59× slower |
| write | per doc | haus stringify minimised | 211.9 | 22.27 | 254.8 | 3.943 | 3.995 | 4.545 | 1.22× slower |
| write | per doc | haus h.stringify minimised (typed) | 119.3 | 39.57 | 146.6 | 7.003 | 6.803 | 15.491 | 2.2× slower |
| write | per doc | haus stringify compact | 214.1 | 24.25 | 235.1 | 4.293 | 4.363 | 5.596 | 1.33× slower |

haus typed against JSON with the same schema (TypeScript): the validators and the writer are built from the JSON Schema convert derives from the haus schema (`corpus/<source>.schema.json`). Before timing, every validator accepted every document and rejected 5 mutated (type), 5 mutated (missing), 5 mutated (enum), 0 mutated (format); the typed haus write writes other text than the document (members in the schema's order, members it doesn't list dropped) for 177 documents, fast-json-stringify writes other text than JSON.stringify for 177. zod 4.6.7, ajv 8.20.0, ajv-formats 3.0.1, typebox 1.4.4, fast-json-stringify 7.3.1.

| Task | Input | haus | JSON | JSON MB/s | haus MB/s | haus vs JSON |
|---|---|---|---|---:|---:|---:|
| typed (parse + check) | corpus | haus parseAll + decode | JSON.parse | 200.1 | 45.7 | 4.4× slower |
| typed (parse + check) | corpus | haus parseAll + decode | JSON.parse + Zod | 84.3 | 45.7 | 1.84× slower |
| typed (parse + check) | corpus | haus parseAll + decode | JSON.parse + Ajv | 177.0 | 45.7 | 3.9× slower |
| typed (parse + check) | corpus | haus parseAll + decode | JSON.parse + TypeBox | 188.6 | 45.7 | 4.1× slower |
| typed (parse + check) | per doc | haus parse + decode (h.parse) | JSON.parse | 197.7 | 80.2 | 2.5× slower |
| typed (parse + check) | per doc | haus parse + decode (h.parse) | JSON.parse + Zod | 88.4 | 80.2 | 1.10× slower |
| typed (parse + check) | per doc | haus parse + decode (h.parse) | JSON.parse + Ajv | 174.3 | 80.2 | 2.2× slower |
| typed (parse + check) | per doc | haus parse + decode (h.parse) | JSON.parse + TypeBox | 186.1 | 80.2 | 2.3× slower |
| typed write | corpus | haus h.stringify minimised (typed) | JSON.stringify | 283.3 | 58.7 | 4.8× slower |
| typed write | corpus | haus h.stringify minimised (typed) | fast-json-stringify | 122.6 | 58.7 | 2.1× slower |
| typed write | per doc | haus h.stringify minimised (typed) | JSON.stringify | 260.2 | 119.3 | 2.2× slower |
| typed write | per doc | haus h.stringify minimised (typed) | fast-json-stringify | 163.5 | 119.3 | 1.37× slower |

### Rust

AMD EPYC-Milan Processor (4 cores, 15 GB), linux 6.8.0-155-generic x64, rustc 1.99.0 (b940084d7 2026-09-28). criterion 0.8.2, 3000 ms per task after 1000 ms warm-up.
p75 and p99 are over criterion's samples (each the mean of a batch of calls). serde_json's `Value` wrote 0 documents back as another document (numbers in another spelling; it also sorts members, which isn't counted).

| Task | Input | Implementation | MB/s | µs / doc | ops/s | mean ms | p75 ms | p99 ms | vs JSON |
|---|---|---|---:|---:|---:|---:|---:|---:|---|
| parse | corpus | serde_json::from_str (Value) | 137.6 | 34.43 | 164.1 | 6.094 | 6.112 | 6.374 | baseline |
| parse | corpus | haus::parse | 137.7 | 34.29 | 164.8 | 6.069 | 6.080 | 6.095 | ≈ equal |
| parse | per doc | serde_json::from_str (Value) | 152.7 | 31.03 | 182.1 | 5.492 | 5.530 | 5.607 | baseline |
| parse | per doc | haus::parse | 129.5 | 36.45 | 155.0 | 6.452 | 6.468 | 6.550 | 1.17× slower |
| typed | corpus | haus::parse + Schema::decode | 61.1 | 77.31 | 73.1 | 13.684 | 13.790 | 13.944 | 2.2× slower |
| typed | per doc | haus::parse + Schema::decode | 58.5 | 80.72 | 70.0 | 14.287 | 14.339 | 14.960 | 2.6× slower |
| write | corpus | serde_json::to_string | 791.1 | 5.99 | 943.4 | 1.060 | 1.064 | 1.078 | baseline |
| write | corpus | haus::to_string_minimised (stream) | 1036.2 | 4.56 | 1239.7 | 0.807 | 0.809 | 0.817 | 1.31× faster |
| write | per doc | serde_json::to_string | 736.7 | 6.43 | 878.7 | 1.138 | 1.142 | 1.166 | baseline |
| write | per doc | haus::to_string_minimised | 1091.8 | 4.32 | 1306.7 | 0.765 | 0.768 | 0.786 | 1.49× faster |
| write | per doc | haus::to_string (compact) | 1164.9 | 4.46 | 1267.2 | 0.789 | 0.792 | 0.826 | 1.44× faster |

### Go

AMD EPYC-Milan Processor (4 cores, 15 GB), linux 6.8.0-155-generic x64, go1.27.4, GC between tasks: yes. testing.Benchmark (b.Loop), 3000 ms per task after 1000 ms warm-up.
p75 and p99 are over the samples (each the mean of one testing.Benchmark run); allocations are testing's (-benchmem). encoding/json through `any` wrote 0 documents back as another document (numbers as float64; it also sorts members, which isn't counted).

| Task | Input | Implementation | MB/s | µs / doc | ops/s | mean ms | p75 ms | p99 ms | allocs / doc | KB allocated / doc | vs JSON |
|---|---|---|---:|---:|---:|---:|---:|---:|---:|---:|---|
| parse | corpus | encoding/json Unmarshal into any | 55.1 | 85.99 | 65.7 | 15.220 | 15.535 | 16.042 | 964 | 35.5 | baseline |
| parse | corpus | goccy/go-json Unmarshal into any | 249.6 | 18.98 | 297.7 | 3.360 | 3.389 | 3.435 | 664 | 20.3 | 4.5× faster |
| parse | corpus | haus.ParseAll | 137.8 | 34.27 | 164.9 | 6.066 | 6.156 | 6.341 | 443 | 33.6 | 2.5× faster |
| parse | per doc | encoding/json Unmarshal into any | 55.5 | 85.32 | 66.2 | 15.102 | 15.209 | 15.324 | 965 | 35.4 | baseline |
| parse | per doc | goccy/go-json Unmarshal into any | 250.2 | 18.93 | 298.4 | 3.351 | 3.380 | 3.430 | 665 | 20.2 | 4.5× faster |
| parse | per doc | haus.Parse | 135.4 | 34.85 | 162.1 | 6.169 | 6.273 | 6.376 | 445 | 33.9 | 2.4× faster |
| typed | corpus | haus.ParseAll + Type.Decode | 104.2 | 45.33 | 124.6 | 8.024 | 8.168 | 8.555 | 446 | 33.8 | 1.90× faster |
| typed | per doc | encoding/json Unmarshal into the Go types | 60.5 | 78.32 | 72.1 | 13.863 | 14.087 | 14.168 | 574 | 29.7 | 1.09× faster |
| typed | per doc | goccy/go-json Unmarshal into the Go types | 220.3 | 21.50 | 262.8 | 3.806 | 3.853 | 3.889 | 474 | 21.4 | 4.0× faster |
| typed | per doc | haus Type.Parse (haus.Parse + Type.Decode) | 110.9 | 42.58 | 132.7 | 7.537 | 7.588 | 7.792 | 448 | 34.0 | 2.0× faster |
| write | corpus | encoding/json Marshal of any | 141.2 | 33.58 | 168.2 | 5.944 | 5.978 | 6.092 | 1 | 5.3 | baseline |
| write | corpus | goccy/go-json Marshal of any | 211.4 | 22.43 | 251.9 | 3.970 | 3.988 | 4.028 | 0 | 4.8 | 1.50× faster |
| write | corpus | haus.FormatValues (minimised, a stream) | 677.2 | 6.97 | 810.1 | 1.234 | 1.263 | 1.286 | 0 | 4.8 | 4.8× faster |
| write | per doc | encoding/json Marshal of any | 137.2 | 34.56 | 163.5 | 6.117 | 6.145 | 6.217 | 12 | 6.0 | baseline |
| write | per doc | goccy/go-json Marshal of any | 211.3 | 22.43 | 251.8 | 3.971 | 3.986 | 4.086 | 1 | 5.0 | 1.54× faster |
| write | per doc | encoding/json Marshal of the Go types | 93.6 | 50.63 | 111.6 | 8.961 | 8.997 | 9.311 | 303 | 13.2 | 1.46× slower |
| write | per doc | goccy/go-json Marshal of the Go types | 213.1 | 22.24 | 254.0 | 3.936 | 3.949 | 3.974 | 2 | 6.4 | 1.55× faster |
| write | per doc | haus.FormatValue (minimised) | 664.1 | 7.11 | 794.7 | 1.258 | 1.267 | 1.338 | 1 | 5.0 | 4.9× faster |
| write | per doc | haus.FormatValue (compact) | 719.9 | 7.22 | 782.9 | 1.277 | 1.282 | 1.338 | 1 | 5.4 | 4.8× faster |
| write | per doc | haus Type.Format minimised (typed: Type.Encode + FormatValue in one pass) | 234.8 | 20.11 | 281.0 | 3.559 | 3.603 | 3.638 | 3 | 5.1 | 1.72× faster |

haus typed against JSON with the same schema (Go): the Go types (decoded and encoded by encoding/json and by goccy/go-json) are generated from the JSON Schema convert derives from the haus schema (`corpus/<source>.schema.json`). Before timing, every baseline accepted every document and rejected 0 of 5 mutated (enum), 0 of 0 mutated (format), 0 of 5 mutated (missing), 5 of 5 mutated (type); the typed haus write writes other text than the document (members in the schema's order, members it doesn't list dropped) for 0 documents, encoding/json's write of the Go types other text than the document for 177; the typed JSON round trip (decode into the Go types, encode) gives the members the schema lists with the same values, but encoding/json rounds numbers in 0, respells date-times in 0 and drops optional members that are null in 0 documents; goccy/go-json rounds numbers in 0, respells date-times in 0 and drops optional members that are null in 0 documents. encoding/json go1.27.4, goccy/go-json v0.12.0.

| Task | Input | haus | JSON | JSON MB/s | haus MB/s | haus vs JSON |
|---|---|---|---|---:|---:|---:|
| typed (parse + check) | corpus | haus.ParseAll + Type.Decode | encoding/json Unmarshal into any | 55.1 | 104.2 | 1.90× faster |
| typed (parse + check) | corpus | haus.ParseAll + Type.Decode | goccy/go-json Unmarshal into any | 249.6 | 104.2 | 2.4× slower |
| typed (parse + check) | per doc | haus Type.Parse (haus.Parse + Type.Decode) | encoding/json Unmarshal into any | 55.5 | 110.9 | 2.0× faster |
| typed (parse + check) | per doc | haus Type.Parse (haus.Parse + Type.Decode) | goccy/go-json Unmarshal into any | 250.2 | 110.9 | 2.2× slower |
| typed (parse + check) | per doc | haus Type.Parse (haus.Parse + Type.Decode) | encoding/json Unmarshal into the Go types | 60.5 | 110.9 | 1.84× faster |
| typed (parse + check) | per doc | haus Type.Parse (haus.Parse + Type.Decode) | goccy/go-json Unmarshal into the Go types | 220.3 | 110.9 | 1.98× slower |

### Python

AMD EPYC-Milan Processor (4 cores, 15 GB), linux 6.8.0-155-generic x64, CPython 3.14.10, GC between tasks: yes. time.perf_counter_ns (equal batches), 3000 ms per task after 500 ms warm-up.
p75 and p99 are over the samples (each the mean of a batch of calls). The Python binding has no compact or minimised writer yet: haus's write is `haus.canonical` (minimised, keys sorted). json.loads → json.dumps wrote 0 documents back as another document (numbers as float).

| Task | Input | Implementation | MB/s | µs / doc | ops/s | mean ms | p75 ms | p99 ms | vs JSON |
|---|---|---|---:|---:|---:|---:|---:|---:|---|
| parse | corpus | json.loads | 115.9 | 40.89 | 138.2 | 7.238 | 7.928 | 8.367 | baseline |
| parse | corpus | orjson.loads | 243.8 | 19.43 | 290.8 | 3.439 | 4.055 | 4.183 | 2.1× faster |
| parse | corpus | haus.parse_all | 75.0 | 63.01 | 89.7 | 11.152 | 11.288 | 11.614 | 1.54× slower |
| parse | per doc | json.loads | 93.9 | 50.47 | 111.9 | 8.933 | 8.749 | 10.324 | baseline |
| parse | per doc | orjson.loads | 170.2 | 27.83 | 203.0 | 4.926 | 5.209 | 5.390 | 1.81× faster |
| parse | per doc | haus.parse | 65.3 | 72.27 | 78.2 | 12.791 | 12.330 | 15.458 | 1.43× slower |
| typed | corpus | haus.parse_all + SchemaType.decode | 50.0 | 94.39 | 59.9 | 16.707 | 16.037 | 21.276 | 2.3× slower |
| typed | per doc | SchemaType.parse | 60.3 | 78.28 | 72.2 | 13.856 | 15.651 | 15.939 | 1.55× slower |
| typed | per doc | pydantic TypeAdapter.validate_json (strict) | 111.6 | 42.44 | 133.1 | 7.511 | 8.039 | 8.307 | 1.19× faster |
| typed | per doc | msgspec.json.Decoder(type).decode | 160.0 | 29.60 | 190.9 | 5.239 | 5.521 | 5.835 | 1.71× faster |
| write | corpus | json.dumps | 108.9 | 43.51 | 129.8 | 7.702 | 7.711 | 7.733 | baseline |
| write | corpus | orjson.dumps | 940.7 | 5.04 | 1121.8 | 0.891 | 0.892 | 0.896 | 8.6× faster |
| write | corpus | haus.canonical (each, a stream) | 231.7 | 20.38 | 277.2 | 3.608 | 3.616 | 3.661 | 2.1× faster |
| write | per doc | json.dumps | 102.7 | 46.14 | 122.4 | 8.167 | 8.177 | 8.197 | baseline |
| write | per doc | orjson.dumps | 910.7 | 5.20 | 1086.3 | 0.921 | 0.922 | 0.924 | 8.9× faster |
| write | per doc | haus.canonical | 238.4 | 19.80 | 285.4 | 3.504 | 3.510 | 3.518 | 2.3× faster |
| write | per doc | SchemaType.canonical (typed) | 10.8 | 435.15 | 13.0 | 77.021 | 77.396 | 78.076 | 9.4× slower |
| write | per doc | pydantic TypeAdapter.dump_json (typed) | 255.1 | 18.57 | 304.3 | 3.287 | 3.288 | 3.304 | 2.5× faster |
| write | per doc | msgspec.json.Encoder.encode (typed) | 571.6 | 8.29 | 681.7 | 1.467 | 1.469 | 1.473 | 5.6× faster |

haus typed against JSON with the same schema (Python): the validators and the writer are built from the JSON Schema convert derives from the haus schema (`corpus/<source>.schema.json`). Before timing, every validator accepted every document and rejected 5 mutated (type), 5 mutated (missing), 5 mutated (enum); the typed haus write writes other text than the document (members in the schema's order, members it doesn't list dropped) for 0 documents, pydantic or msgspec writes other text than the document for 177. orjson 3.13.0, pydantic 2.14.3, msgspec 0.22.0.

| Task | Input | haus | JSON | JSON MB/s | haus MB/s | haus vs JSON |
|---|---|---|---|---:|---:|---:|
| typed (parse + check) | corpus | haus.parse_all + SchemaType.decode | json.loads | 115.9 | 50.0 | 2.3× slower |
| typed (parse + check) | corpus | haus.parse_all + SchemaType.decode | orjson.loads | 243.8 | 50.0 | 4.9× slower |
| typed (parse + check) | per doc | SchemaType.parse | json.loads | 93.9 | 60.3 | 1.55× slower |
| typed (parse + check) | per doc | SchemaType.parse | orjson.loads | 170.2 | 60.3 | 2.8× slower |
| typed (parse + check) | per doc | SchemaType.parse | pydantic TypeAdapter.validate_json (strict) | 111.6 | 60.3 | 1.84× slower |
| typed (parse + check) | per doc | SchemaType.parse | msgspec.json.Decoder(type).decode | 160.0 | 60.3 | 2.6× slower |
| typed write | per doc | SchemaType.canonical (typed) | json.dumps | 102.7 | 10.8 | 9.4× slower |
| typed write | per doc | SchemaType.canonical (typed) | orjson.dumps | 910.7 | 10.8 | 83.7× slower |
| typed write | per doc | SchemaType.canonical (typed) | pydantic TypeAdapter.dump_json (typed) | 255.1 | 10.8 | 23.4× slower |
| typed write | per doc | SchemaType.canonical (typed) | msgspec.json.Encoder.encode (typed) | 571.6 | 10.8 | 52.5× slower |

### JVM

AMD EPYC-Milan Processor (4 cores, 15 GB), linux 6.8.0-155-generic x64, java 25.0.5.1+2-LTS (OpenJDK 64-Bit Server VM, Eclipse Adoptium), GC between tasks: yes. JMH 1.37 (average time; 1 round, a fork per task and round), 3000 ms per task after 2000 ms warm-up.
p75 and p99 are over the samples (each the mean of one JMH iteration, of every round); bytes allocated are JMH's gc profiler's (gc.alloc.rate.norm), the number of allocations isn't counted. Jackson's `JsonNode` tree wrote 1 documents back as another document (floating-point numbers as double).

| Task | Input | Implementation | MB/s | µs / doc | ops/s | mean ms | p75 ms | p99 ms | KB allocated / doc | vs JSON |
|---|---|---|---:|---:|---:|---:|---:|---:|---:|---|
| parse | corpus | ObjectMapper.readTree (JsonNode) | 233.0 | 20.33 | 277.9 | 3.598 | 3.653 | 3.790 | 40.5 | baseline |
| parse | corpus | Haus.parseAll | 278.4 | 16.96 | 333.1 | 3.002 | 2.997 | 3.353 | 46.3 | 1.20× faster |
| parse | per doc | ObjectMapper.readTree (JsonNode) | 237.6 | 19.93 | 283.5 | 3.528 | 3.575 | 3.711 | 41.4 | baseline |
| parse | per doc | Haus.parse | 275.4 | 17.14 | 329.6 | 3.034 | 2.993 | 3.303 | 51.0 | 1.16× faster |
| typed | corpus | Haus.parseAll + SchemaType.decode | 192.6 | 24.52 | 230.4 | 4.340 | 4.389 | 4.633 | 46.7 | 1.21× slower |
| typed | per doc | Haus.parse + SchemaType.decode | 195.4 | 24.16 | 233.8 | 4.277 | 4.322 | 4.601 | 51.4 | 1.21× slower |
| write | corpus | ObjectMapper.writeValueAsString | 316.5 | 14.97 | 377.4 | 2.649 | 2.780 | 3.097 | 42.8 | baseline |
| write | corpus | Haus.writeAll (minimised, a stream) | 580.2 | 8.14 | 694.1 | 1.441 | 1.440 | 1.491 | 35.0 | 1.84× faster |
| write | per doc | ObjectMapper.writeValueAsString | 353.2 | 13.41 | 421.3 | 2.373 | 2.393 | 2.485 | 25.8 | baseline |
| write | per doc | Haus.write (minimised) | 475.9 | 9.92 | 569.4 | 1.756 | 1.758 | 1.768 | 33.4 | 1.35× faster |
| write | per doc | Haus.write (compact) | 508.1 | 10.22 | 552.6 | 1.810 | 1.813 | 1.818 | 38.6 | 1.31× faster |
| write | per doc | SchemaType.encode + Haus.write (minimised) (typed) | 266.8 | 17.69 | 319.3 | 3.132 | 3.166 | 3.300 | 33.8 | 1.32× slower |
| write | per doc | ObjectMapper.writeValueAsString (members sorted) | 256.0 | 18.50 | 305.3 | 3.275 | 3.300 | 3.399 | 32.8 | 1.38× slower |
| write | per doc | Haus.canonical | 220.4 | 21.42 | 263.8 | 3.791 | 3.832 | 4.072 | 38.1 | 1.60× slower |

### Zig

unknown (4 cores, 0 GB), linux 6.8.0-155-generic x64, zig 0.17.1 (fast). own timer (std.Io awake clock): warm-up, then equal batches, 3000 ms per task after 1000 ms warm-up.
p75 and p99 are over the samples (each the mean of a batch of calls). gh-archive is not measured (personal data). std.json's `Value` wrote 0 documents back as another document (numbers as i64 or f64).

| Task | Input | Implementation | MB/s | µs / doc | ops/s | mean ms | p75 ms | p99 ms | vs JSON |
|---|---|---|---:|---:|---:|---:|---:|---:|---|
| parse | corpus | std.json.parseFromSlice (Value) | 68.0 | 69.69 | 81.1 | 12.335 | 12.371 | 12.474 | baseline |
| parse | corpus | haus.parseAll | 139.0 | 33.98 | 166.3 | 6.015 | 6.025 | 6.090 | 2.1× faster |
| parse | per doc | std.json.parseFromSlice (Value) | 63.8 | 74.25 | 76.1 | 13.143 | 13.178 | 13.251 | baseline |
| parse | per doc | haus.parse | 189.3 | 24.94 | 226.5 | 4.414 | 4.459 | 4.651 | 3.0× faster |
| typed | corpus | haus.parseAll + decoding.decode | 86.2 | 54.79 | 103.1 | 9.697 | 9.711 | 9.814 | 1.27× faster |
| typed | per doc | decoding.decodeText (parse + decode) | 52.9 | 89.24 | 63.3 | 15.795 | 15.851 | 15.995 | 1.20× slower |
| write | corpus | std.json.Stringify.valueAlloc | 296.8 | 15.96 | 353.9 | 2.825 | 2.829 | 2.866 | baseline |
| write | corpus | haus.stringifyAll minimised (stream) | 165.5 | 28.54 | 197.9 | 5.052 | 5.058 | 5.101 | 1.79× slower |
| write | per doc | std.json.Stringify.valueAlloc | 360.1 | 13.16 | 429.5 | 2.328 | 2.347 | 2.417 | baseline |
| write | per doc | haus.stringify minimised | 186.7 | 25.29 | 223.4 | 4.475 | 4.492 | 4.523 | 1.92× slower |
| write | per doc | haus.stringify compact | 205.1 | 25.33 | 223.1 | 4.483 | 4.479 | 4.767 | 1.93× slower |
| write | per doc | decoding.encode + haus.stringify minimised (typed) | 49.8 | 94.83 | 59.6 | 16.785 | 16.825 | 17.019 | 7.2× slower |

