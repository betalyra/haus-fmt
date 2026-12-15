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
| parse | corpus | 116.0 | 3.5× slower | 242.7 | 1.13× slower | 273.1 | 2.8× faster | 77.6 | 2.0× slower | 494.6 | 1.05× slower | 246.6 | 1.71× faster |
| parse | per doc | 127.7 | 3.7× slower | 234.7 | 1.25× slower | 252.7 | 2.7× faster | 85.2 | 2.2× slower | 461.9 | ≈ equal | 334.2 | 1.64× faster |
| typed | corpus | 64.1 | 6.4× slower | 101.2 | 2.7× slower | 201.3 | 2.1× faster | 43.7 | 3.6× slower | 289.8 | 1.80× slower | 119.2 | 1.21× slower |
| typed | per doc | 89.5 | 5.3× slower | 96.6 | 3.0× slower | 190.3 | 2.0× faster | 69.9 | 2.6× slower | 299.6 | 1.57× slower | 138.5 | 1.47× slower |
| write minimised | corpus | 174.0 | 2.4× slower | 974.5 | 1.30× slower | 809.7 | 3.2× faster |  |  | 587.8 | 1.11× faster | 254.7 | 1.25× slower |
| write minimised | per doc | 274.9 | 3.0× slower | 1033.0 | ≈ equal | 723.9 | 4.7× faster |  |  | 608.5 | ≈ equal | 303.4 | 1.16× slower |
| write compact | per doc | 299.1 | 2.9× slower | 1020.6 | 1.08× slower | 731.5 | 4.6× faster |  |  | 595.6 | ≈ equal | 330.3 | 1.11× slower |
| write canonical | corpus |  |  |  |  |  |  | 201.4 | 1.31× slower |  |  |  |  |
| write canonical | per doc |  |  |  |  |  |  | 295.9 | 1.56× faster | 421.7 | 1.39× slower |  |  |

### TypeScript

AMD EPYC-Milan Processor (4 cores, 15 GB), linux 6.8.0-155-generic x64, node 26.13.1, GC between tasks: yes. tinybench 6.2.3, 2000 ms per task after 500 ms warm-up.
JSON.parse → JSON.stringify changed the text of 6 documents (numbers a JS number can't hold exactly).

| Task | Input | Implementation | MB/s | µs / doc | ops/s | mean ms | p75 ms | p99 ms | vs JSON |
|---|---|---|---:|---:|---:|---:|---:|---:|---|
| parse | corpus | JSON.parse | 419.2 | 3.65 | 517.5 | 1.941 | 1.930 | 2.623 | baseline |
| parse | corpus | haus parseAll | 116.0 | 12.84 | 157.7 | 6.833 | 6.094 | 18.023 | 3.5× slower |
| parse | per doc | JSON.parse | 491.4 | 3.11 | 607.5 | 1.655 | 1.644 | 2.316 | baseline |
| parse | per doc | haus parse | 127.7 | 11.66 | 173.9 | 6.201 | 5.547 | 24.972 | 3.7× slower |
| typed | corpus | JSON.parse + Zod | 82.3 | 18.59 | 103.3 | 9.888 | 10.188 | 15.994 | 5.1× slower |
| typed | corpus | JSON.parse + Ajv | 193.6 | 7.90 | 253.2 | 4.205 | 5.018 | 6.898 | 2.2× slower |
| typed | corpus | JSON.parse + TypeBox | 170.7 | 8.96 | 214.4 | 4.768 | 5.011 | 8.046 | 2.5× slower |
| typed | corpus | haus parseAll + decode | 64.1 | 23.25 | 85.5 | 12.371 | 13.582 | 29.578 | 6.4× slower |
| typed | per doc | JSON.parse + Zod | 90.2 | 16.95 | 112.0 | 9.020 | 9.186 | 14.417 | 5.4× slower |
| typed | per doc | JSON.parse + Ajv | 266.7 | 5.73 | 331.6 | 3.049 | 3.137 | 4.712 | 1.84× slower |
| typed | per doc | JSON.parse + TypeBox | 185.8 | 8.23 | 230.0 | 4.378 | 4.567 | 5.494 | 2.6× slower |
| typed | per doc | haus parse + decode (h.parse) | 89.5 | 16.63 | 121.1 | 8.848 | 8.217 | 19.652 | 5.3× slower |
| write | corpus | JSON.stringify | 427.7 | 3.58 | 533.2 | 1.903 | 1.859 | 3.051 | baseline |
| write | corpus | fast-json-stringify | 111.5 | 13.20 | 144.9 | 7.023 | 7.317 | 9.955 | 3.7× slower |
| write | corpus | haus format minimised | 174.0 | 8.56 | 225.5 | 4.556 | 4.387 | 6.838 | 2.4× slower |
| write | corpus | haus h.stringify minimised (typed) | 120.1 | 11.94 | 164.5 | 6.353 | 6.138 | 10.924 | 3.3× slower |
| write | per doc | JSON.stringify | 860.0 | 1.78 | 1093.0 | 0.946 | 0.956 | 2.131 | baseline |
| write | per doc | fast-json-stringify | 171.4 | 8.58 | 232.7 | 4.564 | 5.447 | 8.003 | 4.8× slower |
| write | per doc | haus stringify minimised | 274.9 | 5.41 | 354.1 | 2.879 | 2.958 | 4.277 | 3.0× slower |
| write | per doc | haus h.stringify minimised (typed) | 132.8 | 10.78 | 177.1 | 5.737 | 5.926 | 8.181 | 6.1× slower |
| write | per doc | haus stringify compact | 299.1 | 5.21 | 367.1 | 2.771 | 2.767 | 3.871 | 2.9× slower |

haus typed against JSON with the same schema (TypeScript): the validators and the writer are built from the JSON Schema convert derives from the haus schema (`corpus/<source>.schema.json`). Before timing, every validator accepted every document and rejected 5 mutated (type), 5 mutated (missing), 5 mutated (enum), 5 mutated (format); the typed haus write writes other text than the document (members in the schema's order, members it doesn't list dropped) for 176 documents, fast-json-stringify writes other text than JSON.stringify for 246. zod 4.6.7, ajv 8.20.0, ajv-formats 3.0.1, typebox 1.4.4, fast-json-stringify 7.3.1.

| Task | Input | haus | JSON | JSON MB/s | haus MB/s | haus vs JSON |
|---|---|---|---|---:|---:|---|
| typed (parse + check) | corpus | haus parseAll + decode | JSON.parse | 419.2 | 64.1 | 6.4× slower |
| typed (parse + check) | corpus | haus parseAll + decode | JSON.parse + Zod | 82.3 | 64.1 | 1.25× slower |
| typed (parse + check) | corpus | haus parseAll + decode | JSON.parse + Ajv | 193.6 | 64.1 | 2.9× slower |
| typed (parse + check) | corpus | haus parseAll + decode | JSON.parse + TypeBox | 170.7 | 64.1 | 2.6× slower |
| typed (parse + check) | per doc | haus parse + decode (h.parse) | JSON.parse | 491.4 | 89.5 | 5.3× slower |
| typed (parse + check) | per doc | haus parse + decode (h.parse) | JSON.parse + Zod | 90.2 | 89.5 | ≈ equal |
| typed (parse + check) | per doc | haus parse + decode (h.parse) | JSON.parse + Ajv | 266.7 | 89.5 | 2.9× slower |
| typed (parse + check) | per doc | haus parse + decode (h.parse) | JSON.parse + TypeBox | 185.8 | 89.5 | 2.0× slower |
| typed write | corpus | haus h.stringify minimised (typed) | JSON.stringify | 427.7 | 120.1 | 3.3× slower |
| typed write | corpus | haus h.stringify minimised (typed) | fast-json-stringify | 111.5 | 120.1 | 1.11× faster |
| typed write | per doc | haus h.stringify minimised (typed) | JSON.stringify | 860.0 | 132.8 | 6.1× slower |
| typed write | per doc | haus h.stringify minimised (typed) | fast-json-stringify | 171.4 | 132.8 | 1.26× slower |

### Rust

AMD EPYC-Milan Processor (4 cores, 15 GB), linux 6.8.0-155-generic x64, rustc 1.99.0 (b940084d7 2026-09-28). criterion 0.8.2, 3000 ms per task after 1000 ms warm-up.
p75 and p99 are over criterion's samples (each the mean of a batch of calls). serde_json's `Value` wrote 0 documents back as another document (numbers in another spelling; it also sorts members, which isn't counted).

| Task | Input | Implementation | MB/s | µs / doc | ops/s | mean ms | p75 ms | p99 ms | vs JSON |
|---|---|---|---:|---:|---:|---:|---:|---:|---|
| parse | corpus | serde_json::from_str (Value) | 282.2 | 5.42 | 346.7 | 2.884 | 2.906 | 3.183 | baseline |
| parse | corpus | haus::parse | 242.7 | 6.14 | 306.2 | 3.266 | 3.327 | 3.422 | 1.13× slower |
| parse | per doc | serde_json::from_str (Value) | 302.0 | 5.06 | 371.4 | 2.693 | 2.753 | 2.798 | baseline |
| parse | per doc | haus::parse | 234.7 | 6.34 | 296.5 | 3.373 | 3.414 | 3.505 | 1.25× slower |
| typed | corpus | haus::parse + Schema::decode | 101.2 | 14.72 | 127.7 | 7.833 | 8.043 | 8.385 | 2.7× slower |
| typed | per doc | haus::parse + Schema::decode | 96.6 | 15.40 | 122.0 | 8.194 | 8.324 | 8.583 | 3.0× slower |
| write | corpus | serde_json::to_string | 1303.7 | 1.17 | 1602.0 | 0.624 | 0.634 | 0.643 | baseline |
| write | corpus | haus::to_string_minimised (stream) | 974.5 | 1.53 | 1229.4 | 0.813 | 0.837 | 0.844 | 1.30× slower |
| write | per doc | serde_json::to_string | 1080.2 | 1.42 | 1328.2 | 0.753 | 0.767 | 0.783 | baseline |
| write | per doc | haus::to_string_minimised | 1033.0 | 1.44 | 1305.1 | 0.766 | 0.782 | 0.791 | ≈ equal |
| write | per doc | haus::to_string (compact) | 1020.6 | 1.53 | 1231.8 | 0.812 | 0.819 | 0.829 | 1.08× slower |

### Go

AMD EPYC-Milan Processor (4 cores, 15 GB), linux 6.8.0-155-generic x64, go1.27.4, GC between tasks: yes. testing.Benchmark (b.Loop), 3000 ms per task after 1000 ms warm-up.
p75 and p99 are over the samples (each the mean of one testing.Benchmark run); allocations are testing's (-benchmem). encoding/json through `any` wrote 6 documents back as another document (numbers as float64; it also sorts members, which isn't counted).

| Task | Input | Implementation | MB/s | µs / doc | ops/s | mean ms | p75 ms | p99 ms | allocs / doc | KB allocated / doc | vs JSON |
|---|---|---|---:|---:|---:|---:|---:|---:|---:|---:|---|
| parse | corpus | encoding/json Unmarshal into any | 100.6 | 15.21 | 123.6 | 8.089 | 8.175 | 8.337 | 116 | 5.7 | baseline |
| parse | corpus | goccy/go-json Unmarshal into any | 334.4 | 4.57 | 410.9 | 2.434 | 2.452 | 2.553 | 95 | 4.4 | 3.3× faster |
| parse | corpus | haus.ParseAll | 273.1 | 5.46 | 344.5 | 2.902 | 2.935 | 3.013 | 50 | 5.3 | 2.8× faster |
| parse | per doc | encoding/json Unmarshal into any | 96.1 | 15.90 | 118.2 | 8.459 | 8.565 | 8.699 | 117 | 5.7 | baseline |
| parse | per doc | goccy/go-json Unmarshal into any | 328.0 | 4.66 | 403.3 | 2.480 | 2.511 | 2.566 | 96 | 4.4 | 3.4× faster |
| parse | per doc | haus.Parse | 252.7 | 5.89 | 319.2 | 3.132 | 3.166 | 3.199 | 52 | 5.4 | 2.7× faster |
| typed | corpus | haus.ParseAll + Type.Decode | 201.3 | 7.40 | 254.0 | 3.937 | 4.042 | 4.194 | 52 | 5.6 | 2.1× faster |
| typed | per doc | encoding/json Unmarshal into the Go types | 163.9 | 9.33 | 201.5 | 4.963 | 5.091 | 5.318 | 37 | 2.4 | 1.70× faster |
| typed | per doc | goccy/go-json Unmarshal into the Go types | 345.9 | 4.42 | 425.3 | 2.352 | 2.453 | 2.625 | 42 | 2.9 | 3.6× faster |
| typed | per doc | haus Type.Parse (haus.Parse + Type.Decode) | 190.3 | 7.82 | 240.4 | 4.159 | 4.207 | 4.293 | 53 | 5.7 | 2.0× faster |
| write | corpus | encoding/json Marshal of any | 258.9 | 5.91 | 318.0 | 3.145 | 3.214 | 3.421 | 1 | 1.7 | baseline |
| write | corpus | goccy/go-json Marshal of any | 426.4 | 3.59 | 523.7 | 1.909 | 1.933 | 2.158 | 0 | 1.6 | 1.65× faster |
| write | corpus | haus.FormatValues (minimised, a stream) | 809.7 | 1.84 | 1021.5 | 0.979 | 1.010 | 1.060 | 0 | 1.5 | 3.2× faster |
| write | per doc | encoding/json Marshal of any | 157.5 | 9.71 | 193.6 | 5.165 | 5.312 | 5.382 | 21 | 4.3 | baseline |
| write | per doc | goccy/go-json Marshal of any | 401.3 | 3.81 | 493.2 | 2.027 | 2.068 | 2.120 | 1 | 1.6 | 2.5× faster |
| write | per doc | encoding/json Marshal of the Go types | 260.1 | 5.64 | 333.3 | 3.000 | 3.085 | 3.231 | 5 | 3.8 | 1.72× faster |
| write | per doc | goccy/go-json Marshal of the Go types | 590.1 | 2.49 | 756.1 | 1.323 | 1.338 | 1.415 | 1 | 1.5 | 3.9× faster |
| write | per doc | haus.FormatValue (minimised) | 723.9 | 2.06 | 914.0 | 1.094 | 1.115 | 1.162 | 1 | 1.5 | 4.7× faster |
| write | per doc | haus.FormatValue (compact) | 731.5 | 2.13 | 882.3 | 1.133 | 1.142 | 1.188 | 1 | 1.6 | 4.6× faster |
| write | per doc | haus Type.Format minimised (typed: Type.Encode + FormatValue in one pass) | 445.5 | 3.22 | 584.3 | 1.711 | 1.768 | 1.817 | 2 | 1.6 | 3.0× faster |

haus typed against JSON with the same schema (Go): the Go types (decoded and encoded by encoding/json and by goccy/go-json) are generated from the JSON Schema convert derives from the haus schema (`corpus/<source>.schema.json`). Before timing, every baseline accepted every document and rejected 0 of 5 mutated (enum), 5 of 5 mutated (format), 0 of 5 mutated (missing), 5 of 5 mutated (type); the typed haus write writes other text than the document (members in the schema's order, members it doesn't list dropped) for 35 documents, encoding/json's write of the Go types other text than the document for 244; the typed JSON round trip (decode into the Go types, encode) gives the members the schema lists with the same values, but encoding/json rounds numbers in 0, respells date-times in 4 and drops optional members that are null in 54 documents; goccy/go-json rounds numbers in 0, respells date-times in 4 and drops optional members that are null in 54 documents. encoding/json go1.27.4, goccy/go-json v0.12.0.

| Task | Input | haus | JSON | JSON MB/s | haus MB/s | haus vs JSON |
|---|---|---|---|---:|---:|---:|
| typed (parse + check) | corpus | haus.ParseAll + Type.Decode | encoding/json Unmarshal into any | 100.6 | 201.3 | 2.1× faster |
| typed (parse + check) | corpus | haus.ParseAll + Type.Decode | goccy/go-json Unmarshal into any | 334.4 | 201.3 | 1.62× slower |
| typed (parse + check) | per doc | haus Type.Parse (haus.Parse + Type.Decode) | encoding/json Unmarshal into any | 96.1 | 190.3 | 2.0× faster |
| typed (parse + check) | per doc | haus Type.Parse (haus.Parse + Type.Decode) | goccy/go-json Unmarshal into any | 328.0 | 190.3 | 1.68× slower |
| typed (parse + check) | per doc | haus Type.Parse (haus.Parse + Type.Decode) | encoding/json Unmarshal into the Go types | 163.9 | 190.3 | 1.19× faster |
| typed (parse + check) | per doc | haus Type.Parse (haus.Parse + Type.Decode) | goccy/go-json Unmarshal into the Go types | 345.9 | 190.3 | 1.77× slower |

### Python

AMD EPYC-Milan Processor (4 cores, 15 GB), linux 6.8.0-155-generic x64, CPython 3.14.10, GC between tasks: yes. time.perf_counter_ns (equal batches), 3000 ms per task after 500 ms warm-up.
p75 and p99 are over the samples (each the mean of a batch of calls). The Python binding has no compact or minimised writer yet: haus's write is `haus.canonical` (minimised, keys sorted). json.loads → json.dumps wrote 0 documents back as another document (numbers as float).

| Task | Input | Implementation | MB/s | µs / doc | ops/s | mean ms | p75 ms | p99 ms | vs JSON |
|---|---|---|---:|---:|---:|---:|---:|---:|---|
| parse | corpus | json.loads | 160.3 | 9.54 | 196.9 | 5.078 | 5.017 | 6.917 | baseline |
| parse | corpus | orjson.loads | 327.9 | 4.66 | 403.0 | 2.482 | 3.014 | 3.416 | 2.0× faster |
| parse | corpus | haus.parse_all | 77.6 | 19.19 | 98.0 | 10.208 | 10.614 | 11.099 | 2.0× slower |
| parse | per doc | json.loads | 189.0 | 8.09 | 232.4 | 4.303 | 4.311 | 5.789 | baseline |
| parse | per doc | orjson.loads | 335.3 | 4.56 | 412.2 | 2.426 | 2.258 | 3.401 | 1.77× faster |
| parse | per doc | haus.parse | 85.2 | 17.46 | 107.7 | 9.288 | 11.073 | 12.209 | 2.2× slower |
| typed | corpus | haus.parse_all + SchemaType.decode | 43.7 | 34.06 | 55.2 | 18.118 | 18.522 | 23.451 | 3.6× slower |
| typed | per doc | SchemaType.parse | 69.9 | 21.29 | 88.3 | 11.325 | 11.132 | 14.872 | 2.6× slower |
| typed | per doc | pydantic TypeAdapter.validate_json (strict) | 112.7 | 13.56 | 138.6 | 7.216 | 7.649 | 10.110 | 1.68× slower |
| typed | per doc | msgspec.json.Decoder(type).decode | 410.7 | 3.72 | 505.0 | 1.980 | 1.859 | 3.076 | 2.2× faster |
| write | corpus | json.dumps | 271.0 | 5.65 | 333.0 | 3.003 | 3.009 | 3.084 | baseline |
| write | corpus | orjson.dumps | 2339.1 | 0.65 | 2874.3 | 0.348 | 0.348 | 0.359 | 8.6× faster |
| write | corpus | haus.canonical (each, a stream) | 201.4 | 7.40 | 254.1 | 3.935 | 4.068 | 4.172 | 1.31× slower |
| write | per doc | json.dumps | 194.5 | 7.86 | 239.2 | 4.181 | 4.272 | 4.335 | baseline |
| write | per doc | orjson.dumps | 1909.7 | 0.80 | 2348.1 | 0.426 | 0.430 | 0.433 | 9.8× faster |
| write | per doc | haus.canonical | 295.9 | 5.03 | 373.8 | 2.675 | 2.707 | 2.713 | 1.56× faster |
| write | per doc | SchemaType.canonical (typed) | 32.0 | 44.77 | 42.0 | 23.820 | 23.973 | 24.400 | 5.7× slower |
| write | per doc | pydantic TypeAdapter.dump_json (typed) | 294.3 | 5.00 | 376.1 | 2.659 | 2.711 | 2.871 | 1.57× faster |
| write | per doc | msgspec.json.Encoder.encode (typed) | 1069.7 | 1.37 | 1367.1 | 0.731 | 0.732 | 0.751 | 5.7× faster |

haus typed against JSON with the same schema (Python): the validators and the writer are built from the JSON Schema convert derives from the haus schema (`corpus/<source>.schema.json`). Before timing, every validator accepted every document and rejected 5 mutated (type), 5 mutated (missing), 5 mutated (enum), 5 mutated (format); the typed haus write writes other text than the document (members in the schema's order, members it doesn't list dropped) for 35 documents, pydantic or msgspec writes other text than the document for 190. orjson 3.13.0, pydantic 2.14.3, msgspec 0.22.0.

| Task | Input | haus | JSON | JSON MB/s | haus MB/s | haus vs JSON |
|---|---|---|---|---:|---:|---:|
| typed (parse + check) | corpus | haus.parse_all + SchemaType.decode | json.loads | 160.3 | 43.7 | 3.6× slower |
| typed (parse + check) | corpus | haus.parse_all + SchemaType.decode | orjson.loads | 327.9 | 43.7 | 7.3× slower |
| typed (parse + check) | per doc | SchemaType.parse | json.loads | 189.0 | 69.9 | 2.6× slower |
| typed (parse + check) | per doc | SchemaType.parse | orjson.loads | 335.3 | 69.9 | 4.7× slower |
| typed (parse + check) | per doc | SchemaType.parse | pydantic TypeAdapter.validate_json (strict) | 112.7 | 69.9 | 1.57× slower |
| typed (parse + check) | per doc | SchemaType.parse | msgspec.json.Decoder(type).decode | 410.7 | 69.9 | 5.7× slower |
| typed write | per doc | SchemaType.canonical (typed) | json.dumps | 194.5 | 32.0 | 5.7× slower |
| typed write | per doc | SchemaType.canonical (typed) | orjson.dumps | 1909.7 | 32.0 | 55.9× slower |
| typed write | per doc | SchemaType.canonical (typed) | pydantic TypeAdapter.dump_json (typed) | 294.3 | 32.0 | 9.0× slower |
| typed write | per doc | SchemaType.canonical (typed) | msgspec.json.Encoder.encode (typed) | 1069.7 | 32.0 | 32.6× slower |

### JVM

AMD EPYC-Milan Processor (4 cores, 15 GB), linux 6.8.0-155-generic x64, java 25.0.5.1+2-LTS (OpenJDK 64-Bit Server VM, Eclipse Adoptium), GC between tasks: yes. JMH 1.37 (average time; 1 round, a fork per task and round), 3000 ms per task after 2000 ms warm-up.
p75 and p99 are over the samples (each the mean of one JMH iteration, of every round); bytes allocated are JMH's gc profiler's (gc.alloc.rate.norm), the number of allocations isn't counted. Jackson's `JsonNode` tree wrote 0 documents back as another document (floating-point numbers as double).

| Task | Input | Implementation | MB/s | µs / doc | ops/s | mean ms | p75 ms | p99 ms | KB allocated / doc | vs JSON |
|---|---|---|---:|---:|---:|---:|---:|---:|---:|---|
| parse | corpus | ObjectMapper.readTree (JsonNode) | 534.9 | 2.86 | 657.3 | 1.521 | 1.542 | 1.570 | 4.6 | baseline |
| parse | corpus | Haus.parseAll | 494.6 | 3.01 | 624.0 | 1.603 | 1.625 | 1.646 | 6.2 | 1.05× slower |
| parse | per doc | ObjectMapper.readTree (JsonNode) | 483.0 | 3.16 | 593.9 | 1.684 | 1.704 | 1.772 | 5.4 | baseline |
| parse | per doc | Haus.parse | 461.9 | 3.22 | 583.5 | 1.714 | 1.730 | 1.795 | 6.9 | ≈ equal |
| typed | corpus | Haus.parseAll + SchemaType.decode | 289.8 | 5.14 | 365.6 | 2.735 | 2.769 | 2.861 | 7.2 | 1.80× slower |
| typed | per doc | Haus.parse + SchemaType.decode | 299.6 | 4.97 | 378.5 | 2.642 | 2.689 | 2.757 | 7.9 | 1.57× slower |
| write | corpus | ObjectMapper.writeValueAsString | 544.2 | 2.81 | 668.7 | 1.496 | 1.499 | 1.533 | 10.4 | baseline |
| write | corpus | Haus.writeAll (minimised, a stream) | 587.8 | 2.53 | 741.6 | 1.348 | 1.353 | 1.413 | 11.6 | 1.11× faster |
| write | per doc | ObjectMapper.writeValueAsString | 602.7 | 2.54 | 741.1 | 1.349 | 1.355 | 1.380 | 2.9 | baseline |
| write | per doc | Haus.write (minimised) | 608.5 | 2.45 | 768.2 | 1.302 | 1.329 | 1.369 | 5.9 | ≈ equal |
| write | per doc | Haus.write (compact) | 595.6 | 2.62 | 718.3 | 1.392 | 1.397 | 1.445 | 6.2 | ≈ equal |
| write | per doc | SchemaType.encode + Haus.write (minimised) (typed) | 311.8 | 4.60 | 409.0 | 2.445 | 2.495 | 2.583 | 6.5 | 1.81× slower |
| write | per doc | ObjectMapper.writeValueAsString (members sorted) | 388.4 | 3.94 | 477.6 | 2.094 | 2.132 | 2.197 | 4.5 | 1.55× slower |
| write | per doc | Haus.canonical | 421.7 | 3.53 | 532.8 | 1.877 | 1.900 | 1.989 | 6.3 | 1.39× slower |

### Zig

unknown (4 cores, 0 GB), linux 6.8.0-155-generic x64, zig 0.17.1 (fast). own timer (std.Io awake clock): warm-up, then equal batches, 3000 ms per task after 1000 ms warm-up.
p75 and p99 are over the samples (each the mean of a batch of calls). gh-archive is not measured (personal data). std.json's `Value` wrote 6 documents back as another document (numbers as i64 or f64).

| Task | Input | Implementation | MB/s | µs / doc | ops/s | mean ms | p75 ms | p99 ms | vs JSON |
|---|---|---|---:|---:|---:|---:|---:|---:|---|
| parse | corpus | std.json.parseFromSlice (Value) | 148.4 | 10.31 | 182.4 | 5.484 | 5.494 | 5.613 | baseline |
| parse | corpus | haus.parseAll | 246.6 | 6.04 | 311.1 | 3.214 | 3.244 | 3.305 | 1.71× faster |
| parse | per doc | std.json.parseFromSlice (Value) | 209.8 | 7.28 | 258.0 | 3.876 | 3.914 | 4.027 | baseline |
| parse | per doc | haus.parse | 334.2 | 4.45 | 422.2 | 2.368 | 2.372 | 2.424 | 1.64× faster |
| typed | corpus | haus.parseAll + decoding.decode | 119.2 | 12.50 | 150.4 | 6.649 | 6.691 | 6.844 | 1.21× slower |
| typed | per doc | decoding.decodeText (parse + decode) | 138.5 | 10.74 | 174.9 | 5.716 | 5.743 | 5.890 | 1.47× slower |
| write | corpus | std.json.Stringify.valueAlloc | 327.0 | 4.68 | 401.8 | 2.489 | 2.539 | 2.603 | baseline |
| write | corpus | haus.stringifyAll minimised (stream) | 254.7 | 5.85 | 321.3 | 3.112 | 3.149 | 3.206 | 1.25× slower |
| write | per doc | std.json.Stringify.valueAlloc | 361.3 | 4.23 | 444.3 | 2.251 | 2.327 | 2.414 | baseline |
| write | per doc | haus.stringify minimised | 303.4 | 4.90 | 383.3 | 2.609 | 2.665 | 2.739 | 1.16× slower |
| write | per doc | haus.stringify compact | 330.3 | 4.72 | 398.6 | 2.509 | 2.637 | 2.703 | 1.11× slower |
| write | per doc | decoding.encode + haus.stringify minimised (typed) | 119.1 | 12.02 | 156.4 | 6.396 | 6.415 | 6.508 | 2.8× slower |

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
|---|---|---:|---:|---:|---:|---:|---:|---:|---:|---:|---|---:|---:|
| parse | corpus | 74.7 | 2.6× slower | 100.8 | 1.11× slower | 165.1 | 4.1× faster | 44.9 | 1.80× slower | 324.9 | 1.16× faster | 142.7 | 1.91× faster |
| parse | per doc | 78.5 | 2.4× slower | 123.7 | 1.29× slower | 140.7 | 3.7× faster | 31.7 | 1.96× slower | 359.5 | 1.23× faster | 214.0 | 1.49× faster |
| typed | corpus | 38.0 | 5.0× slower | 48.0 | 2.3× slower | 110.6 | 2.8× faster | 23.3 | 3.5× slower | 199.3 | 1.40× slower | 31.5 | 2.4× slower |
| typed | per doc | 49.0 | 3.8× slower | 47.8 | 3.3× slower | 97.0 | 2.5× faster | 43.7 | 1.43× slower | 198.2 | 1.47× slower | 107.8 | 1.33× slower |
| write minimised | corpus | 111.7 | 5.4× slower | 614.8 | 1.33× slower | 636.4 | 4.0× faster |  |  | 512.5 | 1.22× faster | 315.1 | 1.06× faster |
| write minimised | per doc | 154.7 | 3.1× slower | 655.5 | 1.08× slower | 524.8 | 4.7× faster |  |  | 459.6 | ≈ equal | 443.9 | 1.11× faster |
| write compact | per doc | 175.7 | 3.1× slower | 748.1 | 1.07× slower | 551.9 | 4.3× faster |  |  | 465.6 | 1.13× slower | 480.1 | 1.06× faster |
| write canonical | corpus |  |  |  |  |  |  | 180.7 | 1.32× faster |  |  |  |  |
| write canonical | per doc |  |  |  |  |  |  | 187.2 | 2.4× faster | 387.5 | 1.19× slower |  |  |

### TypeScript

AMD EPYC-Milan Processor (4 cores, 15 GB), linux 6.8.0-155-generic x64, node 26.13.1, GC between tasks: yes. tinybench 6.2.3, 2000 ms per task after 500 ms warm-up.
JSON.parse → JSON.stringify changed the text of 0 documents (numbers a JS number can't hold exactly).

| Task | Input | Implementation | MB/s | µs / doc | ops/s | mean ms | p75 ms | p99 ms | vs JSON |
|---|---|---|---:|---:|---:|---:|---:|---:|---|
| parse | corpus | JSON.parse | 216.6 | 1.82 | 2312.4 | 0.435 | 0.435 | 0.575 | baseline |
| parse | corpus | haus parseAll | 74.7 | 4.67 | 919.1 | 1.116 | 1.070 | 1.997 | 2.6× slower |
| parse | per doc | JSON.parse | 209.8 | 1.88 | 2241.3 | 0.448 | 0.447 | 0.581 | baseline |
| parse | per doc | haus parse | 78.5 | 4.42 | 963.2 | 1.056 | 1.024 | 1.564 | 2.4× slower |
| typed | corpus | JSON.parse + Zod | 37.4 | 10.54 | 401.0 | 2.519 | 2.499 | 3.424 | 5.8× slower |
| typed | corpus | JSON.parse + Ajv | 95.5 | 4.13 | 1022.5 | 0.987 | 0.974 | 1.711 | 2.3× slower |
| typed | corpus | JSON.parse + TypeBox | 79.8 | 4.94 | 850.6 | 1.182 | 1.177 | 1.740 | 2.7× slower |
| typed | corpus | haus parseAll + decode | 38.0 | 9.19 | 464.8 | 2.196 | 2.156 | 3.599 | 5.0× slower |
| typed | per doc | JSON.parse + Zod | 37.9 | 10.37 | 406.8 | 2.478 | 2.448 | 3.714 | 5.5× slower |
| typed | per doc | JSON.parse + Ajv | 88.8 | 4.43 | 951.1 | 1.058 | 1.050 | 1.681 | 2.4× slower |
| typed | per doc | JSON.parse + TypeBox | 76.0 | 5.17 | 812.9 | 1.236 | 1.229 | 1.691 | 2.8× slower |
| typed | per doc | haus parse + decode (h.parse) | 49.0 | 7.08 | 776.1 | 1.692 | 1.271 | 13.062 | 3.8× slower |
| write | corpus | JSON.stringify | 686.1 | 0.57 | 7339.5 | 0.137 | 0.138 | 0.167 | baseline |
| write | corpus | fast-json-stringify | 71.4 | 5.51 | 772.3 | 1.318 | 1.278 | 2.375 | 9.6× slower |
| write | corpus | haus format minimised | 111.7 | 3.12 | 1465.7 | 0.746 | 0.669 | 2.694 | 5.4× slower |
| write | corpus | haus h.stringify minimised (typed) | 150.0 | 2.32 | 1900.1 | 0.555 | 0.515 | 1.817 | 4.0× slower |
| write | per doc | JSON.stringify | 550.4 | 0.71 | 5892.4 | 0.171 | 0.172 | 0.208 | baseline |
| write | per doc | fast-json-stringify | 73.4 | 5.35 | 788.3 | 1.280 | 1.263 | 2.161 | 7.5× slower |
| write | per doc | haus stringify minimised | 154.7 | 2.24 | 1893.3 | 0.536 | 0.525 | 0.870 | 3.1× slower |
| write | per doc | haus h.stringify minimised (typed) | 158.3 | 2.19 | 1947.7 | 0.523 | 0.508 | 0.877 | 3.1× slower |
| write | per doc | haus stringify compact | 175.7 | 2.25 | 1891.7 | 0.537 | 0.525 | 0.874 | 3.1× slower |

haus typed against JSON with the same schema (TypeScript): the validators and the writer are built from the JSON Schema convert derives from the haus schema (`corpus/<source>.schema.json`). Before timing, every validator accepted every document and rejected 5 mutated (type), 5 mutated (missing), 0 mutated (enum), 0 mutated (format); the typed haus write writes other text than the document (members in the schema's order, members it doesn't list dropped) for 205 documents, fast-json-stringify writes other text than JSON.stringify for 229. zod 4.6.7, ajv 8.20.0, ajv-formats 3.0.1, typebox 1.4.4, fast-json-stringify 7.3.1.

| Task | Input | haus | JSON | JSON MB/s | haus MB/s | haus vs JSON |
|---|---|---|---|---:|---:|---:|
| typed (parse + check) | corpus | haus parseAll + decode | JSON.parse | 216.6 | 38.0 | 5.0× slower |
| typed (parse + check) | corpus | haus parseAll + decode | JSON.parse + Zod | 37.4 | 38.0 | 1.15× faster |
| typed (parse + check) | corpus | haus parseAll + decode | JSON.parse + Ajv | 95.5 | 38.0 | 2.2× slower |
| typed (parse + check) | corpus | haus parseAll + decode | JSON.parse + TypeBox | 79.8 | 38.0 | 1.86× slower |
| typed (parse + check) | per doc | haus parse + decode (h.parse) | JSON.parse | 209.8 | 49.0 | 3.8× slower |
| typed (parse + check) | per doc | haus parse + decode (h.parse) | JSON.parse + Zod | 37.9 | 49.0 | 1.46× faster |
| typed (parse + check) | per doc | haus parse + decode (h.parse) | JSON.parse + Ajv | 88.8 | 49.0 | 1.60× slower |
| typed (parse + check) | per doc | haus parse + decode (h.parse) | JSON.parse + TypeBox | 76.0 | 49.0 | 1.37× slower |
| typed write | corpus | haus h.stringify minimised (typed) | JSON.stringify | 686.1 | 150.0 | 4.0× slower |
| typed write | corpus | haus h.stringify minimised (typed) | fast-json-stringify | 71.4 | 150.0 | 2.4× faster |
| typed write | per doc | haus h.stringify minimised (typed) | JSON.stringify | 550.4 | 158.3 | 3.1× slower |
| typed write | per doc | haus h.stringify minimised (typed) | fast-json-stringify | 73.4 | 158.3 | 2.4× faster |

### Rust

AMD EPYC-Milan Processor (4 cores, 15 GB), linux 6.8.0-155-generic x64, rustc 1.99.0 (b940084d7 2026-09-28). criterion 0.8.2, 3000 ms per task after 1000 ms warm-up.
p75 and p99 are over criterion's samples (each the mean of a batch of calls). serde_json's `Value` wrote 0 documents back as another document (numbers in another spelling; it also sorts members, which isn't counted).

| Task | Input | Implementation | MB/s | µs / doc | ops/s | mean ms | p75 ms | p99 ms | vs JSON |
|---|---|---|---:|---:|---:|---:|---:|---:|---|
| parse | corpus | serde_json::from_str (Value) | 126.8 | 3.11 | 1345.7 | 0.743 | 0.746 | 0.753 | baseline |
| parse | corpus | haus::parse | 100.8 | 3.46 | 1209.0 | 0.827 | 0.833 | 0.845 | 1.11× slower |
| parse | per doc | serde_json::from_str (Value) | 180.8 | 2.18 | 1922.8 | 0.520 | 0.522 | 0.530 | baseline |
| parse | per doc | haus::parse | 123.7 | 2.80 | 1493.2 | 0.670 | 0.672 | 0.690 | 1.29× slower |
| typed | corpus | haus::parse + Schema::decode | 48.0 | 7.27 | 575.6 | 1.737 | 1.746 | 1.767 | 2.3× slower |
| typed | per doc | haus::parse + Schema::decode | 47.8 | 7.25 | 577.3 | 1.732 | 1.745 | 1.759 | 3.3× slower |
| write | corpus | serde_json::to_string | 923.7 | 0.43 | 9800.4 | 0.102 | 0.103 | 0.105 | baseline |
| write | corpus | haus::to_string_minimised (stream) | 614.8 | 0.57 | 7375.7 | 0.136 | 0.136 | 0.138 | 1.33× slower |
| write | per doc | serde_json::to_string | 801.1 | 0.49 | 8522.0 | 0.117 | 0.118 | 0.120 | baseline |
| write | per doc | haus::to_string_minimised | 655.5 | 0.53 | 7909.7 | 0.126 | 0.127 | 0.130 | 1.08× slower |
| write | per doc | haus::to_string (compact) | 748.1 | 0.53 | 7935.4 | 0.126 | 0.127 | 0.130 | 1.07× slower |

### Go

AMD EPYC-Milan Processor (4 cores, 15 GB), linux 6.8.0-155-generic x64, go1.27.4, GC between tasks: yes. testing.Benchmark (b.Loop), 3000 ms per task after 1000 ms warm-up.
p75 and p99 are over the samples (each the mean of one testing.Benchmark run); allocations are testing's (-benchmem). encoding/json through `any` wrote 0 documents back as another document (numbers as float64; it also sorts members, which isn't counted).

| Task | Input | Implementation | MB/s | µs / doc | ops/s | mean ms | p75 ms | p99 ms | allocs / doc | KB allocated / doc | vs JSON |
|---|---|---|---:|---:|---:|---:|---:|---:|---:|---:|---|
| parse | corpus | encoding/json Unmarshal into any | 45.4 | 8.68 | 481.9 | 2.075 | 2.094 | 2.205 | 86 | 4.0 | baseline |
| parse | corpus | goccy/go-json Unmarshal into any | 130.2 | 3.03 | 1381.3 | 0.724 | 0.735 | 0.775 | 65 | 3.6 | 2.9× faster |
| parse | corpus | haus.ParseAll | 165.1 | 2.11 | 1980.4 | 0.505 | 0.514 | 0.521 | 36 | 1.8 | 4.1× faster |
| parse | per doc | encoding/json Unmarshal into any | 43.4 | 9.06 | 461.7 | 2.166 | 2.199 | 2.271 | 87 | 4.0 | baseline |
| parse | per doc | goccy/go-json Unmarshal into any | 125.5 | 3.13 | 1335.2 | 0.749 | 0.754 | 0.783 | 66 | 3.5 | 2.9× faster |
| parse | per doc | haus.Parse | 140.7 | 2.46 | 1697.9 | 0.589 | 0.597 | 0.612 | 38 | 1.8 | 3.7× faster |
| typed | corpus | haus.ParseAll + Type.Decode | 110.6 | 3.15 | 1326.6 | 0.754 | 0.764 | 0.789 | 38 | 2.0 | 2.8× faster |
| typed | per doc | encoding/json Unmarshal into the Go types | 52.7 | 7.46 | 561.1 | 1.782 | 1.797 | 1.813 | 27 | 1.9 | 1.22× faster |
| typed | per doc | goccy/go-json Unmarshal into the Go types | 108.5 | 3.63 | 1154.1 | 0.866 | 0.873 | 0.906 | 32 | 3.3 | 2.5× faster |
| typed | per doc | haus Type.Parse (haus.Parse + Type.Decode) | 97.0 | 3.57 | 1170.7 | 0.854 | 0.868 | 0.872 | 40 | 1.9 | 2.5× faster |
| write | corpus | encoding/json Marshal of any | 178.4 | 2.22 | 1886.9 | 0.530 | 0.533 | 0.556 | 1 | 0.4 | baseline |
| write | corpus | goccy/go-json Marshal of any | 236.5 | 1.67 | 2501.8 | 0.400 | 0.405 | 0.415 | 0 | 0.4 | 1.33× faster |
| write | corpus | haus.FormatValues (minimised, a stream) | 636.4 | 0.55 | 7635.3 | 0.131 | 0.133 | 0.136 | 0 | 0.4 | 4.0× faster |
| write | per doc | encoding/json Marshal of any | 127.3 | 3.10 | 1350.0 | 0.741 | 0.741 | 0.870 | 12 | 0.6 | baseline |
| write | per doc | goccy/go-json Marshal of any | 220.3 | 1.79 | 2336.1 | 0.428 | 0.437 | 0.459 | 1 | 0.4 | 1.73× faster |
| write | per doc | encoding/json Marshal of the Go types | 109.9 | 3.59 | 1166.5 | 0.857 | 0.868 | 0.885 | 7 | 0.9 | 1.16× slower |
| write | per doc | goccy/go-json Marshal of the Go types | 142.1 | 2.77 | 1508.9 | 0.663 | 0.668 | 0.677 | 2 | 0.8 | 1.12× faster |
| write | per doc | haus.FormatValue (minimised) | 524.8 | 0.66 | 6314.9 | 0.158 | 0.161 | 0.165 | 1 | 0.4 | 4.7× faster |
| write | per doc | haus.FormatValue (compact) | 551.9 | 0.72 | 5838.8 | 0.171 | 0.176 | 0.178 | 1 | 0.4 | 4.3× faster |
| write | per doc | haus Type.Format minimised (typed: Type.Encode + FormatValue in one pass) | 227.5 | 1.53 | 2741.3 | 0.365 | 0.373 | 0.383 | 3 | 0.5 | 2.0× faster |

haus typed against JSON with the same schema (Go): the Go types (decoded and encoded by encoding/json and by goccy/go-json) are generated from the JSON Schema convert derives from the haus schema (`corpus/<source>.schema.json`). Before timing, every baseline accepted every document and rejected 0 of 0 mutated (enum), 0 of 0 mutated (format), 5 of 5 mutated (missing), 5 of 5 mutated (type); the typed haus write writes other text than the document (members in the schema's order, members it doesn't list dropped) for 4 documents, encoding/json's write of the Go types other text than the document for 230; the typed JSON round trip (decode into the Go types, encode) gives the members the schema lists with the same values, but encoding/json rounds numbers in 0, respells date-times in 0 and drops optional members that are null in 0 documents; goccy/go-json rounds numbers in 0, respells date-times in 0 and drops optional members that are null in 0 documents. encoding/json go1.27.4, goccy/go-json v0.12.0.

| Task | Input | haus | JSON | JSON MB/s | haus MB/s | haus vs JSON |
|---|---|---|---|---:|---:|---|
| typed (parse + check) | corpus | haus.ParseAll + Type.Decode | encoding/json Unmarshal into any | 45.4 | 110.6 | 2.8× faster |
| typed (parse + check) | corpus | haus.ParseAll + Type.Decode | goccy/go-json Unmarshal into any | 130.2 | 110.6 | ≈ equal |
| typed (parse + check) | per doc | haus Type.Parse (haus.Parse + Type.Decode) | encoding/json Unmarshal into any | 43.4 | 97.0 | 2.5× faster |
| typed (parse + check) | per doc | haus Type.Parse (haus.Parse + Type.Decode) | goccy/go-json Unmarshal into any | 125.5 | 97.0 | 1.14× slower |
| typed (parse + check) | per doc | haus Type.Parse (haus.Parse + Type.Decode) | encoding/json Unmarshal into the Go types | 52.7 | 97.0 | 2.1× faster |
| typed (parse + check) | per doc | haus Type.Parse (haus.Parse + Type.Decode) | goccy/go-json Unmarshal into the Go types | 108.5 | 97.0 | ≈ equal |

### Python

AMD EPYC-Milan Processor (4 cores, 15 GB), linux 6.8.0-155-generic x64, CPython 3.14.10, GC between tasks: yes. time.perf_counter_ns (equal batches), 3000 ms per task after 500 ms warm-up.
p75 and p99 are over the samples (each the mean of a batch of calls). The Python binding has no compact or minimised writer yet: haus's write is `haus.canonical` (minimised, keys sorted). json.loads → json.dumps wrote 0 documents back as another document (numbers as float).

| Task | Input | Implementation | MB/s | µs / doc | ops/s | mean ms | p75 ms | p99 ms | vs JSON |
|---|---|---|---:|---:|---:|---:|---:|---:|---|
| parse | corpus | json.loads | 91.2 | 4.32 | 967.9 | 1.033 | 1.081 | 1.087 | baseline |
| parse | corpus | orjson.loads | 126.9 | 3.11 | 1346.8 | 0.743 | 0.726 | 0.988 | 1.39× faster |
| parse | corpus | haus.parse_all | 44.9 | 7.77 | 538.7 | 1.856 | 2.258 | 2.535 | 1.80× slower |
| parse | per doc | json.loads | 70.6 | 5.57 | 750.9 | 1.332 | 1.632 | 1.650 | baseline |
| parse | per doc | orjson.loads | 130.5 | 3.01 | 1388.7 | 0.720 | 0.760 | 0.764 | 1.85× faster |
| parse | per doc | haus.parse | 31.7 | 10.92 | 383.0 | 2.611 | 2.624 | 2.666 | 1.96× slower |
| typed | corpus | haus.parse_all + SchemaType.decode | 23.3 | 14.96 | 279.7 | 3.575 | 4.150 | 4.244 | 3.5× slower |
| typed | per doc | SchemaType.parse | 43.7 | 7.94 | 527.0 | 1.898 | 2.335 | 2.349 | 1.43× slower |
| typed | per doc | pydantic TypeAdapter.validate_json (strict) | 24.7 | 15.93 | 262.6 | 3.807 | 3.747 | 4.955 | 2.9× slower |
| typed | per doc | msgspec.json.Decoder(type).decode | 131.7 | 2.99 | 1401.4 | 0.714 | 0.854 | 0.874 | 1.87× faster |
| write | corpus | json.dumps | 154.8 | 2.55 | 1642.8 | 0.609 | 0.611 | 0.614 | baseline |
| write | corpus | orjson.dumps | 1154.8 | 0.34 | 12253.4 | 0.082 | 0.082 | 0.082 | 7.5× faster |
| write | corpus | haus.canonical (each, a stream) | 180.7 | 1.93 | 2168.3 | 0.461 | 0.466 | 0.467 | 1.32× faster |
| write | per doc | json.dumps | 89.5 | 4.39 | 952.2 | 1.050 | 1.057 | 1.061 | baseline |
| write | per doc | orjson.dumps | 886.9 | 0.44 | 9434.1 | 0.106 | 0.108 | 0.108 | 9.9× faster |
| write | per doc | haus.canonical | 187.2 | 1.85 | 2259.4 | 0.443 | 0.444 | 0.451 | 2.4× faster |
| write | per doc | SchemaType.canonical (typed) | 11.2 | 30.90 | 135.4 | 7.386 | 7.442 | 7.536 | 7.0× slower |
| write | per doc | pydantic TypeAdapter.dump_json (typed) | 51.4 | 7.65 | 547.1 | 1.828 | 1.836 | 1.849 | 1.74× slower |
| write | per doc | msgspec.json.Encoder.encode (typed) | 667.6 | 0.59 | 7110.6 | 0.141 | 0.142 | 0.143 | 7.5× faster |

haus typed against JSON with the same schema (Python): the validators and the writer are built from the JSON Schema convert derives from the haus schema (`corpus/<source>.schema.json`). Before timing, every validator accepted every document and rejected 5 mutated (type), 5 mutated (missing); the typed haus write writes other text than the document (members in the schema's order, members it doesn't list dropped) for 4 documents, pydantic or msgspec writes other text than the document for 230. orjson 3.13.0, pydantic 2.14.3, msgspec 0.22.0.

| Task | Input | haus | JSON | JSON MB/s | haus MB/s | haus vs JSON |
|---|---|---|---|---:|---:|---:|
| typed (parse + check) | corpus | haus.parse_all + SchemaType.decode | json.loads | 91.2 | 23.3 | 3.5× slower |
| typed (parse + check) | corpus | haus.parse_all + SchemaType.decode | orjson.loads | 126.9 | 23.3 | 4.8× slower |
| typed (parse + check) | per doc | SchemaType.parse | json.loads | 70.6 | 43.7 | 1.43× slower |
| typed (parse + check) | per doc | SchemaType.parse | orjson.loads | 130.5 | 43.7 | 2.6× slower |
| typed (parse + check) | per doc | SchemaType.parse | pydantic TypeAdapter.validate_json (strict) | 24.7 | 43.7 | 2.0× faster |
| typed (parse + check) | per doc | SchemaType.parse | msgspec.json.Decoder(type).decode | 131.7 | 43.7 | 2.7× slower |
| typed write | per doc | SchemaType.canonical (typed) | json.dumps | 89.5 | 11.2 | 7.0× slower |
| typed write | per doc | SchemaType.canonical (typed) | orjson.dumps | 886.9 | 11.2 | 69.7× slower |
| typed write | per doc | SchemaType.canonical (typed) | pydantic TypeAdapter.dump_json (typed) | 51.4 | 11.2 | 4.0× slower |
| typed write | per doc | SchemaType.canonical (typed) | msgspec.json.Encoder.encode (typed) | 667.6 | 11.2 | 52.5× slower |

### JVM

AMD EPYC-Milan Processor (4 cores, 15 GB), linux 6.8.0-155-generic x64, java 25.0.5.1+2-LTS (OpenJDK 64-Bit Server VM, Eclipse Adoptium), GC between tasks: yes. JMH 1.37 (average time; 1 round, a fork per task and round), 3000 ms per task after 2000 ms warm-up.
p75 and p99 are over the samples (each the mean of one JMH iteration, of every round); bytes allocated are JMH's gc profiler's (gc.alloc.rate.norm), the number of allocations isn't counted. Jackson's `JsonNode` tree wrote 0 documents back as another document (floating-point numbers as double).

| Task | Input | Implementation | MB/s | µs / doc | ops/s | mean ms | p75 ms | p99 ms | KB allocated / doc | vs JSON |
|---|---|---|---:|---:|---:|---:|---:|---:|---:|---|
| parse | corpus | ObjectMapper.readTree (JsonNode) | 315.4 | 1.25 | 3346.2 | 0.299 | 0.310 | 0.343 | 3.3 | baseline |
| parse | corpus | Haus.parseAll | 324.9 | 1.07 | 3898.1 | 0.257 | 0.271 | 0.293 | 2.9 | 1.16× faster |
| parse | per doc | ObjectMapper.readTree (JsonNode) | 330.9 | 1.19 | 3519.6 | 0.284 | 0.288 | 0.299 | 4.3 | baseline |
| parse | per doc | Haus.parse | 359.5 | 0.96 | 4337.7 | 0.231 | 0.235 | 0.242 | 3.3 | 1.23× faster |
| typed | corpus | Haus.parseAll + SchemaType.decode | 199.3 | 1.75 | 2391.0 | 0.418 | 0.423 | 0.434 | 3.2 | 1.40× slower |
| typed | per doc | Haus.parse + SchemaType.decode | 198.2 | 1.75 | 2391.8 | 0.418 | 0.421 | 0.456 | 3.7 | 1.47× slower |
| write | corpus | ObjectMapper.writeValueAsString | 475.1 | 0.83 | 5041.4 | 0.198 | 0.200 | 0.209 | 1.3 | baseline |
| write | corpus | Haus.writeAll (minimised, a stream) | 512.5 | 0.68 | 6148.5 | 0.163 | 0.166 | 0.171 | 1.5 | 1.22× faster |
| write | per doc | ObjectMapper.writeValueAsString | 522.4 | 0.75 | 5556.5 | 0.180 | 0.185 | 0.188 | 1.1 | baseline |
| write | per doc | Haus.write (minimised) | 459.6 | 0.76 | 5529.5 | 0.181 | 0.182 | 0.197 | 1.7 | ≈ equal |
| write | per doc | Haus.write (compact) | 465.6 | 0.85 | 4926.0 | 0.203 | 0.208 | 0.225 | 1.9 | 1.13× slower |
| write | per doc | SchemaType.encode + Haus.write (minimised) (typed) | 258.0 | 1.35 | 3108.0 | 0.322 | 0.329 | 0.330 | 2.1 | 1.79× slower |
| write | per doc | ObjectMapper.writeValueAsString (members sorted) | 376.1 | 1.05 | 4001.1 | 0.250 | 0.256 | 0.264 | 2.7 | 1.39× slower |
| write | per doc | Haus.canonical | 387.5 | 0.89 | 4676.3 | 0.214 | 0.216 | 0.227 | 2.2 | 1.19× slower |

### Zig

unknown (4 cores, 0 GB), linux 6.8.0-155-generic x64, zig 0.17.1 (fast). own timer (std.Io awake clock): warm-up, then equal batches, 3000 ms per task after 1000 ms warm-up.
p75 and p99 are over the samples (each the mean of a batch of calls). gh-archive is not measured (personal data). std.json's `Value` wrote 0 documents back as another document (numbers as i64 or f64).

| Task | Input | Implementation | MB/s | µs / doc | ops/s | mean ms | p75 ms | p99 ms | vs JSON |
|---|---|---|---:|---:|---:|---:|---:|---:|---|
| parse | corpus | std.json.parseFromSlice (Value) | 84.4 | 4.67 | 895.6 | 1.117 | 1.120 | 1.140 | baseline |
| parse | corpus | haus.parseAll | 142.7 | 2.44 | 1712.3 | 0.584 | 0.587 | 0.594 | 1.91× faster |
| parse | per doc | std.json.parseFromSlice (Value) | 162.6 | 2.42 | 1730.1 | 0.578 | 0.579 | 0.582 | baseline |
| parse | per doc | haus.parse | 214.0 | 1.62 | 2582.1 | 0.387 | 0.387 | 0.397 | 1.49× faster |
| typed | corpus | haus.parseAll + decoding.decode | 31.5 | 11.06 | 378.2 | 2.644 | 2.658 | 2.709 | 2.4× slower |
| typed | per doc | decoding.decodeText (parse + decode) | 107.8 | 3.22 | 1300.6 | 0.769 | 0.772 | 0.782 | 1.33× slower |
| write | corpus | std.json.Stringify.valueAlloc | 336.8 | 1.17 | 3573.3 | 0.280 | 0.282 | 0.288 | baseline |
| write | corpus | haus.stringifyAll minimised (stream) | 315.1 | 1.11 | 3780.1 | 0.265 | 0.265 | 0.273 | 1.06× faster |
| write | per doc | std.json.Stringify.valueAlloc | 453.8 | 0.87 | 4827.1 | 0.207 | 0.208 | 0.215 | baseline |
| write | per doc | haus.stringify minimised | 443.9 | 0.78 | 5357.0 | 0.187 | 0.188 | 0.193 | 1.11× faster |
| write | per doc | haus.stringify compact | 480.1 | 0.82 | 5092.8 | 0.196 | 0.197 | 0.200 | 1.06× faster |
| write | per doc | decoding.encode + haus.stringify minimised (typed) | 101.2 | 3.42 | 1223.0 | 0.818 | 0.822 | 0.832 | 3.9× slower |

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
|---|---|---:|---:|---:|---:|---:|---:|---:|---|---:|---:|---:|---:|
| parse | corpus | 64.3 | 2.8× slower | 113.2 | 1.08× slower | 139.5 | 2.6× faster | 42.2 | 2.5× slower | 265.3 | 1.20× faster | 120.9 | 1.98× faster |
| parse | per doc | 66.1 | 2.7× slower | 111.9 | 1.32× slower | 138.7 | 2.6× faster | 38.8 | 1.93× slower | 258.7 | 1.10× faster | 163.7 | 2.9× faster |
| typed | corpus | 44.2 | 4.1× slower | 52.8 | 2.3× slower | 101.2 | 1.91× faster | 25.9 | 4.1× slower | 160.1 | 1.39× slower | 72.0 | 1.18× faster |
| typed | per doc | 76.7 | 2.4× slower | 53.0 | 2.8× slower | 106.2 | 2.0× faster | 45.3 | 1.65× slower | 177.3 | 1.33× slower | 47.5 | 1.21× slower |
| write minimised | corpus | 64.2 | 3.7× slower | 845.2 | 1.28× faster | 741.3 | 6.5× faster |  |  | 451.4 | 1.72× faster | 154.6 | 1.72× slower |
| write minimised | per doc | 99.7 | 2.4× slower | 911.8 | 1.39× faster | 689.9 | 6.2× faster |  |  | 360.8 | 1.19× faster | 183.2 | 1.84× slower |
| write compact | per doc | 105.1 | 2.5× slower | 1018.3 | 1.41× faster | 728.6 | 6.0× faster |  |  | 379.2 | 1.14× faster | 197.1 | 1.88× slower |
| write canonical | corpus |  |  |  |  |  |  | 93.5 | ≈ equal |  |  |  |  |
| write canonical | per doc |  |  |  |  |  |  | 136.5 | 1.56× faster | 184.3 | 1.64× slower |  |  |

### TypeScript

AMD EPYC-Milan Processor (4 cores, 15 GB), linux 6.8.0-155-generic x64, node 26.13.1, GC between tasks: yes. tinybench 6.2.3, 2000 ms per task after 500 ms warm-up.
JSON.parse → JSON.stringify changed the text of 0 documents (numbers a JS number can't hold exactly).

| Task | Input | Implementation | MB/s | µs / doc | ops/s | mean ms | p75 ms | p99 ms | vs JSON |
|---|---|---|---:|---:|---:|---:|---:|---:|---|
| parse | corpus | JSON.parse | 182.6 | 25.95 | 218.9 | 4.593 | 4.533 | 5.854 | baseline |
| parse | corpus | haus parseAll | 64.3 | 73.43 | 85.8 | 12.997 | 15.441 | 36.054 | 2.8× slower |
| parse | per doc | JSON.parse | 181.2 | 26.15 | 216.4 | 4.628 | 4.617 | 5.484 | baseline |
| parse | per doc | haus parse | 66.1 | 71.40 | 85.8 | 12.638 | 14.318 | 32.310 | 2.7× slower |
| typed | corpus | JSON.parse + Zod | 73.6 | 64.35 | 88.2 | 11.391 | 11.996 | 12.986 | 2.5× slower |
| typed | corpus | JSON.parse + Ajv | 159.3 | 29.74 | 191.1 | 5.264 | 5.162 | 6.585 | 1.15× slower |
| typed | corpus | JSON.parse + TypeBox | 171.3 | 27.65 | 205.7 | 4.894 | 4.813 | 6.323 | 1.07× slower |
| typed | corpus | haus parseAll + decode | 44.2 | 106.96 | 54.8 | 18.932 | 18.426 | 43.839 | 4.1× slower |
| typed | per doc | JSON.parse + Zod | 79.3 | 59.76 | 94.7 | 10.578 | 10.712 | 11.714 | 2.3× slower |
| typed | per doc | JSON.parse + Ajv | 158.4 | 29.91 | 189.1 | 5.294 | 5.310 | 5.679 | 1.14× slower |
| typed | per doc | JSON.parse + TypeBox | 168.2 | 28.16 | 200.9 | 4.985 | 5.022 | 5.372 | 1.08× slower |
| typed | per doc | haus parse + decode (h.parse) | 76.7 | 61.51 | 109.0 | 10.886 | 14.219 | 32.538 | 2.4× slower |
| write | corpus | JSON.stringify | 241.5 | 19.61 | 290.4 | 3.472 | 3.524 | 5.019 | baseline |
| write | corpus | fast-json-stringify | 96.4 | 49.16 | 135.3 | 8.701 | 13.228 | 15.949 | 2.5× slower |
| write | corpus | haus format minimised | 64.2 | 73.54 | 83.9 | 13.016 | 12.125 | 28.613 | 3.7× slower |
| write | corpus | haus h.stringify minimised (typed) | 41.1 | 114.90 | 50.6 | 20.337 | 20.471 | 39.672 | 5.9× slower |
| write | per doc | JSON.stringify | 235.6 | 20.10 | 281.7 | 3.558 | 3.584 | 4.104 | baseline |
| write | per doc | fast-json-stringify | 135.6 | 34.94 | 167.1 | 6.184 | 6.208 | 17.369 | 1.74× slower |
| write | per doc | haus stringify minimised | 99.7 | 47.36 | 119.8 | 8.382 | 8.621 | 9.620 | 2.4× slower |
| write | per doc | haus h.stringify minimised (typed) | 93.2 | 50.64 | 115.2 | 8.963 | 8.705 | 24.012 | 2.5× slower |
| write | per doc | haus stringify compact | 105.1 | 49.40 | 114.6 | 8.744 | 8.897 | 9.632 | 2.5× slower |

haus typed against JSON with the same schema (TypeScript): the validators and the writer are built from the JSON Schema convert derives from the haus schema (`corpus/<source>.schema.json`). Before timing, every validator accepted every document and rejected 5 mutated (type), 5 mutated (missing), 5 mutated (enum), 0 mutated (format); the typed haus write writes other text than the document (members in the schema's order, members it doesn't list dropped) for 177 documents, fast-json-stringify writes other text than JSON.stringify for 177. zod 4.6.7, ajv 8.20.0, ajv-formats 3.0.1, typebox 1.4.4, fast-json-stringify 7.3.1.

| Task | Input | haus | JSON | JSON MB/s | haus MB/s | haus vs JSON |
|---|---|---|---|---:|---:|---|
| typed (parse + check) | corpus | haus parseAll + decode | JSON.parse | 182.6 | 44.2 | 4.1× slower |
| typed (parse + check) | corpus | haus parseAll + decode | JSON.parse + Zod | 73.6 | 44.2 | 1.66× slower |
| typed (parse + check) | corpus | haus parseAll + decode | JSON.parse + Ajv | 159.3 | 44.2 | 3.6× slower |
| typed (parse + check) | corpus | haus parseAll + decode | JSON.parse + TypeBox | 171.3 | 44.2 | 3.9× slower |
| typed (parse + check) | per doc | haus parse + decode (h.parse) | JSON.parse | 181.2 | 76.7 | 2.4× slower |
| typed (parse + check) | per doc | haus parse + decode (h.parse) | JSON.parse + Zod | 79.3 | 76.7 | ≈ equal |
| typed (parse + check) | per doc | haus parse + decode (h.parse) | JSON.parse + Ajv | 158.4 | 76.7 | 2.1× slower |
| typed (parse + check) | per doc | haus parse + decode (h.parse) | JSON.parse + TypeBox | 168.2 | 76.7 | 2.2× slower |
| typed write | corpus | haus h.stringify minimised (typed) | JSON.stringify | 241.5 | 41.1 | 5.9× slower |
| typed write | corpus | haus h.stringify minimised (typed) | fast-json-stringify | 96.4 | 41.1 | 2.3× slower |
| typed write | per doc | haus h.stringify minimised (typed) | JSON.stringify | 235.6 | 93.2 | 2.5× slower |
| typed write | per doc | haus h.stringify minimised (typed) | fast-json-stringify | 135.6 | 93.2 | 1.45× slower |

### Rust

AMD EPYC-Milan Processor (4 cores, 15 GB), linux 6.8.0-155-generic x64, rustc 1.99.0 (b940084d7 2026-09-28). criterion 0.8.2, 3000 ms per task after 1000 ms warm-up.
p75 and p99 are over criterion's samples (each the mean of a batch of calls). serde_json's `Value` wrote 0 documents back as another document (numbers in another spelling; it also sorts members, which isn't counted).

| Task | Input | Implementation | MB/s | µs / doc | ops/s | mean ms | p75 ms | p99 ms | vs JSON |
|---|---|---|---:|---:|---:|---:|---:|---:|---|
| parse | corpus | serde_json::from_str (Value) | 122.6 | 38.63 | 146.2 | 6.838 | 7.020 | 7.426 | baseline |
| parse | corpus | haus::parse | 113.2 | 41.72 | 135.4 | 7.384 | 7.495 | 7.622 | 1.08× slower |
| parse | per doc | serde_json::from_str (Value) | 148.6 | 31.88 | 177.2 | 5.643 | 5.693 | 5.926 | baseline |
| parse | per doc | haus::parse | 111.9 | 42.17 | 134.0 | 7.465 | 7.497 | 7.629 | 1.32× slower |
| typed | corpus | haus::parse + Schema::decode | 52.8 | 89.52 | 63.1 | 15.844 | 16.042 | 16.216 | 2.3× slower |
| typed | per doc | haus::parse + Schema::decode | 53.0 | 89.13 | 63.4 | 15.775 | 16.509 | 18.138 | 2.8× slower |
| write | corpus | serde_json::to_string | 662.1 | 7.16 | 789.5 | 1.267 | 1.309 | 1.449 | baseline |
| write | corpus | haus::to_string_minimised (stream) | 845.2 | 5.59 | 1011.1 | 0.989 | 1.002 | 1.029 | 1.28× faster |
| write | per doc | serde_json::to_string | 656.5 | 7.21 | 783.1 | 1.277 | 1.288 | 1.316 | baseline |
| write | per doc | haus::to_string_minimised | 911.8 | 5.18 | 1091.3 | 0.916 | 0.922 | 0.940 | 1.39× faster |
| write | per doc | haus::to_string (compact) | 1018.3 | 5.10 | 1107.7 | 0.903 | 0.909 | 0.952 | 1.41× faster |

### Go

AMD EPYC-Milan Processor (4 cores, 15 GB), linux 6.8.0-155-generic x64, go1.27.4, GC between tasks: yes. testing.Benchmark (b.Loop), 3000 ms per task after 1000 ms warm-up.
p75 and p99 are over the samples (each the mean of one testing.Benchmark run); allocations are testing's (-benchmem). encoding/json through `any` wrote 0 documents back as another document (numbers as float64; it also sorts members, which isn't counted).

| Task | Input | Implementation | MB/s | µs / doc | ops/s | mean ms | p75 ms | p99 ms | allocs / doc | KB allocated / doc | vs JSON |
|---|---|---|---:|---:|---:|---:|---:|---:|---:|---:|---|
| parse | corpus | encoding/json Unmarshal into any | 53.2 | 89.05 | 63.4 | 15.762 | 16.175 | 16.653 | 964 | 35.5 | baseline |
| parse | corpus | goccy/go-json Unmarshal into any | 224.3 | 21.12 | 267.5 | 3.738 | 3.857 | 3.915 | 664 | 20.3 | 4.2× faster |
| parse | corpus | haus.ParseAll | 139.5 | 33.85 | 166.9 | 5.991 | 6.120 | 6.444 | 443 | 33.6 | 2.6× faster |
| parse | per doc | encoding/json Unmarshal into any | 52.8 | 89.71 | 63.0 | 15.878 | 16.181 | 17.502 | 965 | 35.4 | baseline |
| parse | per doc | goccy/go-json Unmarshal into any | 222.6 | 21.27 | 265.6 | 3.765 | 3.865 | 3.990 | 665 | 20.2 | 4.2× faster |
| parse | per doc | haus.Parse | 138.7 | 34.04 | 166.0 | 6.024 | 6.193 | 6.359 | 445 | 33.9 | 2.6× faster |
| typed | corpus | haus.ParseAll + Type.Decode | 101.2 | 46.67 | 121.1 | 8.261 | 8.352 | 9.114 | 445 | 33.7 | 1.91× faster |
| typed | per doc | encoding/json Unmarshal into the Go types | 59.2 | 80.02 | 70.6 | 14.164 | 14.244 | 14.986 | 574 | 29.7 | 1.12× faster |
| typed | per doc | goccy/go-json Unmarshal into the Go types | 198.2 | 23.90 | 236.4 | 4.231 | 4.332 | 4.521 | 474 | 21.4 | 3.8× faster |
| typed | per doc | haus Type.Parse (haus.Parse + Type.Decode) | 106.2 | 44.46 | 127.1 | 7.869 | 8.125 | 8.289 | 447 | 34.0 | 2.0× faster |
| write | corpus | encoding/json Marshal of any | 113.8 | 41.66 | 135.6 | 7.374 | 7.514 | 7.692 | 1 | 5.5 | baseline |
| write | corpus | goccy/go-json Marshal of any | 180.4 | 26.27 | 215.0 | 4.650 | 4.904 | 5.144 | 0 | 5.0 | 1.59× faster |
| write | corpus | haus.FormatValues (minimised, a stream) | 741.3 | 6.37 | 886.9 | 1.128 | 1.155 | 1.195 | 0 | 4.8 | 6.5× faster |
| write | per doc | encoding/json Marshal of any | 111.1 | 42.65 | 132.5 | 7.550 | 7.665 | 7.842 | 12 | 6.0 | baseline |
| write | per doc | goccy/go-json Marshal of any | 170.4 | 27.81 | 203.2 | 4.922 | 5.033 | 5.309 | 1 | 5.0 | 1.53× faster |
| write | per doc | encoding/json Marshal of the Go types | 84.5 | 56.10 | 100.7 | 9.930 | 10.246 | 10.486 | 303 | 13.2 | 1.32× slower |
| write | per doc | goccy/go-json Marshal of the Go types | 193.0 | 24.56 | 230.0 | 4.347 | 4.441 | 4.526 | 2 | 6.4 | 1.74× faster |
| write | per doc | haus.FormatValue (minimised) | 689.9 | 6.84 | 825.5 | 1.211 | 1.237 | 1.293 | 1 | 5.0 | 6.2× faster |
| write | per doc | haus.FormatValue (compact) | 728.6 | 7.13 | 792.4 | 1.262 | 1.295 | 1.346 | 1 | 5.4 | 6.0× faster |
| write | per doc | haus Type.Format minimised (typed: Type.Encode + FormatValue in one pass) | 239.8 | 19.69 | 286.9 | 3.486 | 3.584 | 3.643 | 3 | 5.1 | 2.2× faster |

haus typed against JSON with the same schema (Go): the Go types (decoded and encoded by encoding/json and by goccy/go-json) are generated from the JSON Schema convert derives from the haus schema (`corpus/<source>.schema.json`). Before timing, every baseline accepted every document and rejected 0 of 5 mutated (enum), 0 of 0 mutated (format), 0 of 5 mutated (missing), 5 of 5 mutated (type); the typed haus write writes other text than the document (members in the schema's order, members it doesn't list dropped) for 0 documents, encoding/json's write of the Go types other text than the document for 177; the typed JSON round trip (decode into the Go types, encode) gives the members the schema lists with the same values, but encoding/json rounds numbers in 0, respells date-times in 0 and drops optional members that are null in 0 documents; goccy/go-json rounds numbers in 0, respells date-times in 0 and drops optional members that are null in 0 documents. encoding/json go1.27.4, goccy/go-json v0.12.0.

| Task | Input | haus | JSON | JSON MB/s | haus MB/s | haus vs JSON |
|---|---|---|---|---:|---:|---:|
| typed (parse + check) | corpus | haus.ParseAll + Type.Decode | encoding/json Unmarshal into any | 53.2 | 101.2 | 1.91× faster |
| typed (parse + check) | corpus | haus.ParseAll + Type.Decode | goccy/go-json Unmarshal into any | 224.3 | 101.2 | 2.2× slower |
| typed (parse + check) | per doc | haus Type.Parse (haus.Parse + Type.Decode) | encoding/json Unmarshal into any | 52.8 | 106.2 | 2.0× faster |
| typed (parse + check) | per doc | haus Type.Parse (haus.Parse + Type.Decode) | goccy/go-json Unmarshal into any | 222.6 | 106.2 | 2.1× slower |
| typed (parse + check) | per doc | haus Type.Parse (haus.Parse + Type.Decode) | encoding/json Unmarshal into the Go types | 59.2 | 106.2 | 1.80× faster |
| typed (parse + check) | per doc | haus Type.Parse (haus.Parse + Type.Decode) | goccy/go-json Unmarshal into the Go types | 198.2 | 106.2 | 1.86× slower |

### Python

AMD EPYC-Milan Processor (4 cores, 15 GB), linux 6.8.0-155-generic x64, CPython 3.14.10, GC between tasks: yes. time.perf_counter_ns (equal batches), 3000 ms per task after 500 ms warm-up.
p75 and p99 are over the samples (each the mean of a batch of calls). The Python binding has no compact or minimised writer yet: haus's write is `haus.canonical` (minimised, keys sorted). json.loads → json.dumps wrote 0 documents back as another document (numbers as float).

| Task | Input | Implementation | MB/s | µs / doc | ops/s | mean ms | p75 ms | p99 ms | vs JSON |
|---|---|---|---:|---:|---:|---:|---:|---:|---|
| parse | corpus | json.loads | 106.6 | 44.44 | 127.1 | 7.866 | 7.641 | 10.346 | baseline |
| parse | corpus | orjson.loads | 220.9 | 21.45 | 263.4 | 3.796 | 4.456 | 5.236 | 2.1× faster |
| parse | corpus | haus.parse_all | 42.2 | 111.78 | 50.5 | 19.785 | 20.177 | 21.518 | 2.5× slower |
| parse | per doc | json.loads | 75.0 | 63.13 | 89.5 | 11.174 | 11.378 | 11.669 | baseline |
| parse | per doc | orjson.loads | 133.6 | 35.47 | 159.3 | 6.277 | 6.105 | 7.455 | 1.78× faster |
| parse | per doc | haus.parse | 38.8 | 121.58 | 46.5 | 21.520 | 21.493 | 25.636 | 1.93× slower |
| typed | corpus | haus.parse_all + SchemaType.decode | 25.9 | 182.04 | 31.0 | 32.221 | 31.650 | 39.287 | 4.1× slower |
| typed | per doc | SchemaType.parse | 45.3 | 104.13 | 54.3 | 18.431 | 21.368 | 22.353 | 1.65× slower |
| typed | per doc | pydantic TypeAdapter.validate_json (strict) | 85.5 | 55.41 | 102.0 | 9.808 | 11.335 | 11.436 | 1.14× faster |
| typed | per doc | msgspec.json.Decoder(type).decode | 124.0 | 38.19 | 147.9 | 6.760 | 6.826 | 6.984 | 1.65× faster |
| write | corpus | json.dumps | 93.9 | 50.48 | 111.9 | 8.934 | 9.078 | 9.219 | baseline |
| write | corpus | orjson.dumps | 877.4 | 5.40 | 1046.3 | 0.956 | 0.996 | 1.000 | 9.3× faster |
| write | corpus | haus.canonical (each, a stream) | 93.5 | 50.52 | 111.8 | 8.942 | 9.321 | 9.627 | ≈ equal |
| write | per doc | json.dumps | 88.0 | 53.80 | 105.0 | 9.523 | 9.650 | 9.759 | baseline |
| write | per doc | orjson.dumps | 835.5 | 5.67 | 996.6 | 1.003 | 1.016 | 1.034 | 9.5× faster |
| write | per doc | haus.canonical | 136.5 | 34.58 | 163.4 | 6.121 | 6.660 | 7.174 | 1.56× faster |
| write | per doc | SchemaType.canonical (typed) | 11.7 | 403.35 | 14.0 | 71.393 | 72.245 | 72.840 | 7.5× slower |
| write | per doc | pydantic TypeAdapter.dump_json (typed) | 235.8 | 20.09 | 281.2 | 3.557 | 3.636 | 3.698 | 2.7× faster |
| write | per doc | msgspec.json.Encoder.encode (typed) | 534.6 | 8.86 | 637.5 | 1.569 | 1.601 | 1.609 | 6.1× faster |

haus typed against JSON with the same schema (Python): the validators and the writer are built from the JSON Schema convert derives from the haus schema (`corpus/<source>.schema.json`). Before timing, every validator accepted every document and rejected 5 mutated (type), 5 mutated (missing), 5 mutated (enum); the typed haus write writes other text than the document (members in the schema's order, members it doesn't list dropped) for 0 documents, pydantic or msgspec writes other text than the document for 177. orjson 3.13.0, pydantic 2.14.3, msgspec 0.22.0.

| Task | Input | haus | JSON | JSON MB/s | haus MB/s | haus vs JSON |
|---|---|---|---|---:|---:|---:|
| typed (parse + check) | corpus | haus.parse_all + SchemaType.decode | json.loads | 106.6 | 25.9 | 4.1× slower |
| typed (parse + check) | corpus | haus.parse_all + SchemaType.decode | orjson.loads | 220.9 | 25.9 | 8.5× slower |
| typed (parse + check) | per doc | SchemaType.parse | json.loads | 75.0 | 45.3 | 1.65× slower |
| typed (parse + check) | per doc | SchemaType.parse | orjson.loads | 133.6 | 45.3 | 2.9× slower |
| typed (parse + check) | per doc | SchemaType.parse | pydantic TypeAdapter.validate_json (strict) | 85.5 | 45.3 | 1.88× slower |
| typed (parse + check) | per doc | SchemaType.parse | msgspec.json.Decoder(type).decode | 124.0 | 45.3 | 2.7× slower |
| typed write | per doc | SchemaType.canonical (typed) | json.dumps | 88.0 | 11.7 | 7.5× slower |
| typed write | per doc | SchemaType.canonical (typed) | orjson.dumps | 835.5 | 11.7 | 71.1× slower |
| typed write | per doc | SchemaType.canonical (typed) | pydantic TypeAdapter.dump_json (typed) | 235.8 | 11.7 | 20.1× slower |
| typed write | per doc | SchemaType.canonical (typed) | msgspec.json.Encoder.encode (typed) | 534.6 | 11.7 | 45.5× slower |

### JVM

AMD EPYC-Milan Processor (4 cores, 15 GB), linux 6.8.0-155-generic x64, java 25.0.5.1+2-LTS (OpenJDK 64-Bit Server VM, Eclipse Adoptium), GC between tasks: yes. JMH 1.37 (average time; 1 round, a fork per task and round), 3000 ms per task after 2000 ms warm-up.
p75 and p99 are over the samples (each the mean of one JMH iteration, of every round); bytes allocated are JMH's gc profiler's (gc.alloc.rate.norm), the number of allocations isn't counted. Jackson's `JsonNode` tree wrote 1 documents back as another document (floating-point numbers as double).

| Task | Input | Implementation | MB/s | µs / doc | ops/s | mean ms | p75 ms | p99 ms | KB allocated / doc | vs JSON |
|---|---|---|---:|---:|---:|---:|---:|---:|---:|---|
| parse | corpus | ObjectMapper.readTree (JsonNode) | 222.7 | 21.27 | 265.6 | 3.765 | 3.814 | 3.959 | 40.5 | baseline |
| parse | corpus | Haus.parseAll | 265.3 | 17.80 | 317.4 | 3.151 | 3.239 | 3.515 | 45.9 | 1.20× faster |
| parse | per doc | ObjectMapper.readTree (JsonNode) | 235.9 | 20.08 | 281.4 | 3.554 | 3.578 | 3.700 | 41.4 | baseline |
| parse | per doc | Haus.parse | 258.7 | 18.24 | 309.7 | 3.229 | 3.202 | 3.683 | 50.6 | 1.10× faster |
| typed | corpus | Haus.parseAll + SchemaType.decode | 160.1 | 29.51 | 191.5 | 5.223 | 5.206 | 5.861 | 83.0 | 1.39× slower |
| typed | per doc | Haus.parse + SchemaType.decode | 177.3 | 26.63 | 212.1 | 4.714 | 4.725 | 4.727 | 87.7 | 1.33× slower |
| write | corpus | ObjectMapper.writeValueAsString | 263.0 | 18.01 | 313.7 | 3.188 | 3.313 | 3.579 | 42.8 | baseline |
| write | corpus | Haus.writeAll (minimised, a stream) | 451.4 | 10.46 | 540.0 | 1.852 | 1.998 | 2.064 | 35.0 | 1.72× faster |
| write | per doc | ObjectMapper.writeValueAsString | 303.3 | 15.61 | 361.8 | 2.764 | 2.819 | 2.893 | 25.8 | baseline |
| write | per doc | Haus.write (minimised) | 360.8 | 13.09 | 431.7 | 2.316 | 2.510 | 2.659 | 33.5 | 1.19× faster |
| write | per doc | Haus.write (compact) | 379.2 | 13.70 | 412.4 | 2.425 | 2.599 | 2.906 | 38.8 | 1.14× faster |
| write | per doc | SchemaType.encode + Haus.write (minimised) (typed) | 197.4 | 23.92 | 236.2 | 4.234 | 4.309 | 4.397 | 70.6 | 1.53× slower |
| write | per doc | ObjectMapper.writeValueAsString (members sorted) | 221.7 | 21.37 | 264.4 | 3.782 | 3.940 | 4.120 | 32.8 | 1.37× slower |
| write | per doc | Haus.canonical | 184.3 | 25.61 | 220.6 | 4.533 | 4.681 | 5.088 | 38.1 | 1.64× slower |

### Zig

unknown (4 cores, 0 GB), linux 6.8.0-155-generic x64, zig 0.17.1 (fast). own timer (std.Io awake clock): warm-up, then equal batches, 3000 ms per task after 1000 ms warm-up.
p75 and p99 are over the samples (each the mean of a batch of calls). gh-archive is not measured (personal data). std.json's `Value` wrote 0 documents back as another document (numbers as i64 or f64).

| Task | Input | Implementation | MB/s | µs / doc | ops/s | mean ms | p75 ms | p99 ms | vs JSON |
|---|---|---|---:|---:|---:|---:|---:|---:|---|
| parse | corpus | std.json.parseFromSlice (Value) | 61.1 | 77.49 | 72.9 | 13.716 | 13.742 | 13.939 | baseline |
| parse | corpus | haus.parseAll | 120.9 | 39.07 | 144.6 | 6.915 | 6.943 | 7.244 | 1.98× faster |
| parse | per doc | std.json.parseFromSlice (Value) | 57.5 | 82.34 | 68.6 | 14.574 | 14.606 | 14.725 | baseline |
| parse | per doc | haus.parse | 163.7 | 28.84 | 195.9 | 5.105 | 5.139 | 5.194 | 2.9× faster |
| typed | corpus | haus.parseAll + decoding.decode | 72.0 | 65.63 | 86.1 | 11.616 | 11.635 | 11.963 | 1.18× faster |
| typed | per doc | decoding.decodeText (parse + decode) | 47.5 | 99.40 | 56.8 | 17.594 | 17.708 | 17.899 | 1.21× slower |
| write | corpus | std.json.Stringify.valueAlloc | 266.4 | 17.79 | 317.7 | 3.148 | 3.188 | 3.371 | baseline |
| write | corpus | haus.stringifyAll minimised (stream) | 154.6 | 30.54 | 185.0 | 5.406 | 5.443 | 5.567 | 1.72× slower |
| write | per doc | std.json.Stringify.valueAlloc | 338.1 | 14.01 | 403.2 | 2.480 | 2.492 | 2.538 | baseline |
| write | per doc | haus.stringify minimised | 183.2 | 25.77 | 219.2 | 4.561 | 4.573 | 4.679 | 1.84× slower |
| write | per doc | haus.stringify compact | 197.1 | 26.35 | 214.4 | 4.664 | 4.684 | 4.845 | 1.88× slower |
| write | per doc | decoding.encode + haus.stringify minimised (typed) | 46.4 | 101.74 | 55.5 | 18.007 | 18.032 | 18.199 | 7.3× slower |

