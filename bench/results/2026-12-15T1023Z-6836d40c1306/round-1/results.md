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
| parse | corpus | 125.2 | 3.1× slower | 261.2 | ≈ equal | 250.9 | 2.6× faster | 20.2 | 7.8× slower |
| parse | per doc | 132.1 | 3.4× slower | 247.0 | 1.20× slower | 234.8 | 2.4× faster | 21.6 | 8.1× slower |
| typed | corpus | 71.6 | 5.5× slower | 113.9 | 2.4× slower | 192.6 | 1.98× faster | 15.2 | 10.3× slower |
| typed | per doc | 105.1 | 4.3× slower | 107.6 | 2.8× slower | 183.3 | 1.86× faster | 18.5 | 9.5× slower |
| write minimised | corpus | 185.6 | 2.3× slower | 903.5 | 1.35× slower | 729.0 | 2.9× faster |  |  |
| write minimised | per doc | 252.6 | 3.5× slower | 947.3 | 1.09× slower | 659.8 | 3.9× faster |  |  |
| write compact | per doc | 262.8 | 3.5× slower | 1003.5 | 1.08× slower | 674.1 | 3.8× faster |  |  |
| write canonical | corpus |  |  |  |  |  |  | 63.0 | 3.8× slower |
| write canonical | per doc |  |  |  |  |  |  | 66.1 | 2.7× slower |

### TypeScript

AMD EPYC-Milan Processor (4 cores, 15 GB), linux 6.8.0-155-generic x64, node 26.13.1, GC between tasks: yes. tinybench 6.2.3, 2000 ms per task after 500 ms warm-up.
JSON.parse → JSON.stringify changed the text of 6 documents (numbers a JS number can't hold exactly).

| Task | Input | Implementation | MB/s | µs / doc | ops/s | mean ms | p75 ms | p99 ms | vs JSON |
|---|---|---|---:|---:|---:|---:|---:|---:|---|
| parse | corpus | JSON.parse | 404.0 | 3.79 | 498.5 | 2.014 | 2.008 | 2.678 | baseline |
| parse | corpus | haus parseAll | 125.2 | 11.90 | 171.0 | 6.329 | 5.681 | 24.062 | 3.1× slower |
| parse | per doc | JSON.parse | 459.2 | 3.33 | 567.4 | 1.771 | 1.756 | 2.394 | baseline |
| parse | per doc | haus parse | 132.1 | 11.26 | 179.1 | 5.991 | 5.394 | 12.486 | 3.4× slower |
| typed | corpus | JSON.parse + Zod | 111.6 | 13.71 | 143.3 | 7.292 | 7.570 | 13.789 | 3.6× slower |
| typed | corpus | JSON.parse + Ajv | 245.3 | 6.24 | 310.9 | 3.318 | 3.456 | 6.794 | 1.65× slower |
| typed | corpus | JSON.parse + TypeBox | 219.9 | 6.96 | 275.0 | 3.702 | 3.821 | 6.980 | 1.84× slower |
| typed | corpus | haus parseAll + decode | 71.6 | 20.80 | 96.8 | 11.065 | 11.796 | 25.553 | 5.5× slower |
| typed | per doc | JSON.parse + Zod | 153.6 | 9.95 | 192.6 | 5.295 | 5.556 | 8.207 | 3.0× slower |
| typed | per doc | JSON.parse + Ajv | 292.3 | 5.23 | 360.9 | 2.782 | 2.770 | 3.557 | 1.57× slower |
| typed | per doc | JSON.parse + TypeBox | 248.3 | 6.16 | 306.6 | 3.276 | 3.284 | 4.188 | 1.85× slower |
| typed | per doc | haus parse + decode (h.parse) | 105.1 | 14.15 | 145.8 | 7.528 | 7.281 | 18.561 | 4.3× slower |
| write | corpus | JSON.stringify | 430.4 | 3.55 | 533.1 | 1.891 | 1.865 | 2.719 | baseline |
| write | corpus | fast-json-stringify | 214.0 | 6.88 | 307.0 | 3.659 | 4.538 | 7.710 | 1.94× slower |
| write | corpus | haus format minimised | 185.6 | 8.03 | 246.8 | 4.271 | 3.995 | 7.715 | 2.3× slower |
| write | corpus | haus h.stringify minimised (typed) | 195.1 | 7.35 | 265.1 | 3.912 | 3.889 | 6.855 | 2.1× slower |
| write | per doc | JSON.stringify | 901.0 | 1.70 | 1118.6 | 0.903 | 0.894 | 1.482 | baseline |
| write | per doc | fast-json-stringify | 343.6 | 4.28 | 446.9 | 2.277 | 2.241 | 4.570 | 2.5× slower |
| write | per doc | haus stringify minimised | 252.6 | 5.89 | 323.4 | 3.133 | 3.080 | 3.698 | 3.5× slower |
| write | per doc | haus h.stringify minimised (typed) | 217.5 | 6.59 | 290.6 | 3.504 | 3.448 | 6.191 | 3.9× slower |
| write | per doc | haus stringify compact | 262.8 | 5.93 | 320.6 | 3.153 | 3.128 | 3.750 | 3.5× slower |

haus typed against JSON with the same schema (TypeScript): the validators and the writer are built from the JSON Schema convert derives from the haus schema (`corpus/<source>.schema.json`). Before timing, every validator accepted every document and rejected 5 mutated (type), 5 mutated (missing), 5 mutated (enum), 5 mutated (format); the typed haus write writes other text than the document (members in the schema's order, members it doesn't list dropped) for 176 documents, fast-json-stringify writes other text than JSON.stringify for 246. zod 4.6.7, ajv 8.20.0, ajv-formats 3.0.1, typebox 1.4.4, fast-json-stringify 7.3.1.

| Task | Input | haus | JSON | JSON MB/s | haus MB/s | haus vs JSON |
|---|---|---|---|---:|---:|---:|
| typed (parse + check) | corpus | haus parseAll + decode | JSON.parse | 404.0 | 71.6 | 5.5× slower |
| typed (parse + check) | corpus | haus parseAll + decode | JSON.parse + Zod | 111.6 | 71.6 | 1.52× slower |
| typed (parse + check) | corpus | haus parseAll + decode | JSON.parse + Ajv | 245.3 | 71.6 | 3.3× slower |
| typed (parse + check) | corpus | haus parseAll + decode | JSON.parse + TypeBox | 219.9 | 71.6 | 3.0× slower |
| typed (parse + check) | per doc | haus parse + decode (h.parse) | JSON.parse | 459.2 | 105.1 | 4.3× slower |
| typed (parse + check) | per doc | haus parse + decode (h.parse) | JSON.parse + Zod | 153.6 | 105.1 | 1.42× slower |
| typed (parse + check) | per doc | haus parse + decode (h.parse) | JSON.parse + Ajv | 292.3 | 105.1 | 2.7× slower |
| typed (parse + check) | per doc | haus parse + decode (h.parse) | JSON.parse + TypeBox | 248.3 | 105.1 | 2.3× slower |
| typed write | corpus | haus h.stringify minimised (typed) | JSON.stringify | 430.4 | 195.1 | 2.1× slower |
| typed write | corpus | haus h.stringify minimised (typed) | fast-json-stringify | 214.0 | 195.1 | 1.07× slower |
| typed write | per doc | haus h.stringify minimised (typed) | JSON.stringify | 901.0 | 217.5 | 3.9× slower |
| typed write | per doc | haus h.stringify minimised (typed) | fast-json-stringify | 343.6 | 217.5 | 1.54× slower |

### Rust

AMD EPYC-Milan Processor (4 cores, 15 GB), linux 6.8.0-155-generic x64, rustc 1.99.0 (b940084d7 2026-09-28). criterion 0.8.2, 3000 ms per task after 1000 ms warm-up.
p75 and p99 are over criterion's samples (each the mean of a batch of calls). serde_json's `Value` wrote 0 documents back as another document (numbers in another spelling; it also sorts members, which isn't counted).

| Task | Input | Implementation | MB/s | µs / doc | ops/s | mean ms | p75 ms | p99 ms | vs JSON |
|---|---|---|---:|---:|---:|---:|---:|---:|---|
| parse | corpus | serde_json::from_str (Value) | 276.7 | 5.53 | 340.0 | 2.941 | 2.950 | 2.981 | baseline |
| parse | corpus | haus::parse | 261.2 | 5.70 | 329.5 | 3.035 | 3.041 | 3.058 | ≈ equal |
| parse | per doc | serde_json::from_str (Value) | 305.3 | 5.01 | 375.4 | 2.664 | 2.670 | 2.680 | baseline |
| parse | per doc | haus::parse | 247.0 | 6.02 | 312.1 | 3.205 | 3.211 | 3.218 | 1.20× slower |
| typed | corpus | haus::parse + Schema::decode | 113.9 | 13.08 | 143.8 | 6.956 | 6.998 | 7.140 | 2.4× slower |
| typed | per doc | haus::parse + Schema::decode | 107.6 | 13.83 | 135.9 | 7.358 | 7.373 | 7.457 | 2.8× slower |
| write | corpus | serde_json::to_string | 1249.4 | 1.22 | 1535.2 | 0.651 | 0.653 | 0.668 | baseline |
| write | corpus | haus::to_string_minimised (stream) | 903.5 | 1.65 | 1139.9 | 0.877 | 0.881 | 0.894 | 1.35× slower |
| write | per doc | serde_json::to_string | 1062.3 | 1.44 | 1306.2 | 0.766 | 0.772 | 0.788 | baseline |
| write | per doc | haus::to_string_minimised | 947.3 | 1.57 | 1196.8 | 0.836 | 0.837 | 0.844 | 1.09× slower |
| write | per doc | haus::to_string (compact) | 1003.5 | 1.55 | 1211.2 | 0.826 | 0.830 | 0.839 | 1.08× slower |

### Go

AMD EPYC-Milan Processor (4 cores, 15 GB), linux 6.8.0-155-generic x64, go1.27.4, GC between tasks: yes. testing.Benchmark (b.Loop), 3000 ms per task after 1000 ms warm-up.
p75 and p99 are over the samples (each the mean of one testing.Benchmark run); allocations are testing's (-benchmem). encoding/json through `any` wrote 6 documents back as another document (numbers as float64; it also sorts members, which isn't counted).

| Task | Input | Implementation | MB/s | µs / doc | ops/s | mean ms | p75 ms | p99 ms | allocs / doc | KB allocated / doc | vs JSON |
|---|---|---|---:|---:|---:|---:|---:|---:|---:|---:|---|
| parse | corpus | encoding/json Unmarshal into any | 100.0 | 15.30 | 122.9 | 8.140 | 8.729 | 9.249 | 116 | 5.7 | baseline |
| parse | corpus | goccy/go-json Unmarshal into any | 337.4 | 4.53 | 414.6 | 2.412 | 2.494 | 2.764 | 95 | 4.4 | 3.4× faster |
| parse | corpus | haus.ParseAll | 250.9 | 5.94 | 316.5 | 3.159 | 3.251 | 3.484 | 50 | 5.3 | 2.6× faster |
| parse | per doc | encoding/json Unmarshal into any | 101.3 | 15.09 | 124.6 | 8.027 | 8.216 | 9.526 | 117 | 5.7 | baseline |
| parse | per doc | goccy/go-json Unmarshal into any | 322.5 | 4.74 | 396.6 | 2.522 | 2.619 | 2.890 | 96 | 4.4 | 3.2× faster |
| parse | per doc | haus.Parse | 234.8 | 6.34 | 296.6 | 3.372 | 3.444 | 3.703 | 52 | 5.4 | 2.4× faster |
| typed | corpus | haus.ParseAll + Type.Decode | 192.6 | 7.73 | 243.0 | 4.115 | 4.208 | 5.114 | 52 | 5.6 | 1.98× faster |
| typed | per doc | encoding/json Unmarshal into the Go types | 170.8 | 8.95 | 210.0 | 4.761 | 4.966 | 5.361 | 37 | 2.4 | 1.69× faster |
| typed | per doc | goccy/go-json Unmarshal into the Go types | 359.7 | 4.25 | 442.2 | 2.261 | 2.369 | 2.559 | 42 | 2.9 | 3.5× faster |
| typed | per doc | haus Type.Parse (haus.Parse + Type.Decode) | 183.3 | 8.12 | 231.5 | 4.319 | 4.537 | 4.848 | 53 | 5.7 | 1.86× faster |
| write | corpus | encoding/json Marshal of any | 255.0 | 6.00 | 313.2 | 3.192 | 3.307 | 3.537 | 1 | 1.7 | baseline |
| write | corpus | goccy/go-json Marshal of any | 431.6 | 3.55 | 530.1 | 1.887 | 1.983 | 2.205 | 0 | 1.6 | 1.69× faster |
| write | corpus | haus.FormatValues (minimised, a stream) | 729.0 | 2.04 | 919.8 | 1.087 | 1.144 | 1.235 | 0 | 1.5 | 2.9× faster |
| write | per doc | encoding/json Marshal of any | 174.5 | 8.77 | 214.4 | 4.664 | 4.927 | 5.102 | 21 | 4.3 | baseline |
| write | per doc | goccy/go-json Marshal of any | 418.9 | 3.65 | 514.9 | 1.942 | 1.972 | 2.248 | 1 | 1.6 | 2.4× faster |
| write | per doc | encoding/json Marshal of the Go types | 256.2 | 5.73 | 328.3 | 3.046 | 3.120 | 3.345 | 5 | 3.8 | 1.53× faster |
| write | per doc | goccy/go-json Marshal of the Go types | 618.4 | 2.37 | 792.3 | 1.262 | 1.321 | 1.409 | 1 | 1.5 | 3.7× faster |
| write | per doc | haus.FormatValue (minimised) | 659.8 | 2.26 | 833.0 | 1.200 | 1.253 | 1.358 | 1 | 1.5 | 3.9× faster |
| write | per doc | haus.FormatValue (compact) | 674.1 | 2.31 | 813.0 | 1.230 | 1.255 | 1.456 | 1 | 1.6 | 3.8× faster |
| write | per doc | haus Type.Format minimised (typed: Type.Encode + FormatValue in one pass) | 424.3 | 3.38 | 556.5 | 1.797 | 1.890 | 1.996 | 2 | 1.6 | 2.6× faster |

haus typed against JSON with the same schema (Go): the Go types (decoded and encoded by encoding/json and by goccy/go-json) are generated from the JSON Schema convert derives from the haus schema (`corpus/<source>.schema.json`). Before timing, every baseline accepted every document and rejected 0 of 5 mutated (enum), 5 of 5 mutated (format), 0 of 5 mutated (missing), 5 of 5 mutated (type); the typed haus write writes other text than the document (members in the schema's order, members it doesn't list dropped) for 35 documents, encoding/json's write of the Go types other text than the document for 244; the typed JSON round trip (decode into the Go types, encode) gives the members the schema lists with the same values, but encoding/json rounds numbers in 0, respells date-times in 4 and drops optional members that are null in 54 documents; goccy/go-json rounds numbers in 0, respells date-times in 4 and drops optional members that are null in 54 documents. encoding/json go1.27.4, goccy/go-json v0.12.0.

| Task | Input | haus | JSON | JSON MB/s | haus MB/s | haus vs JSON |
|---|---|---|---|---:|---:|---:|
| typed (parse + check) | corpus | haus.ParseAll + Type.Decode | encoding/json Unmarshal into any | 100.0 | 192.6 | 1.98× faster |
| typed (parse + check) | corpus | haus.ParseAll + Type.Decode | goccy/go-json Unmarshal into any | 337.4 | 192.6 | 1.71× slower |
| typed (parse + check) | per doc | haus Type.Parse (haus.Parse + Type.Decode) | encoding/json Unmarshal into any | 101.3 | 183.3 | 1.86× faster |
| typed (parse + check) | per doc | haus Type.Parse (haus.Parse + Type.Decode) | goccy/go-json Unmarshal into any | 322.5 | 183.3 | 1.71× slower |
| typed (parse + check) | per doc | haus Type.Parse (haus.Parse + Type.Decode) | encoding/json Unmarshal into the Go types | 170.8 | 183.3 | 1.10× faster |
| typed (parse + check) | per doc | haus Type.Parse (haus.Parse + Type.Decode) | goccy/go-json Unmarshal into the Go types | 359.7 | 183.3 | 1.91× slower |

### Python

AMD EPYC-Milan Processor (4 cores, 15 GB), linux 6.8.0-155-generic x64, CPython 3.14.10, GC between tasks: yes. time.perf_counter_ns (equal batches), 3000 ms per task after 500 ms warm-up.
p75 and p99 are over the samples (each the mean of a batch of calls). The Python binding has no compact or minimised writer yet: haus's write is `haus.canonical` (minimised, keys sorted). json.loads → json.dumps wrote 0 documents back as another document (numbers as float).

| Task | Input | Implementation | MB/s | µs / doc | ops/s | mean ms | p75 ms | p99 ms | vs JSON |
|---|---|---|---:|---:|---:|---:|---:|---:|---|
| parse | corpus | json.loads | 161.3 | 9.48 | 198.2 | 5.045 | 4.962 | 6.307 | baseline |
| parse | corpus | orjson.loads | 354.9 | 4.31 | 436.1 | 2.293 | 2.662 | 2.989 | 2.2× faster |
| parse | corpus | haus.parse_all | 20.2 | 73.90 | 25.4 | 39.315 | 41.863 | 43.451 | 7.8× slower |
| parse | per doc | json.loads | 180.7 | 8.46 | 222.2 | 4.501 | 4.356 | 5.942 | baseline |
| parse | per doc | orjson.loads | 346.8 | 4.41 | 426.4 | 2.345 | 2.177 | 3.128 | 1.92× faster |
| parse | per doc | haus.parse | 21.6 | 68.90 | 27.3 | 36.656 | 38.530 | 38.859 | 8.1× slower |
| typed | corpus | haus.parse_all + SchemaType.decode | 15.2 | 98.12 | 19.2 | 52.199 | 56.923 | 60.186 | 10.3× slower |
| typed | per doc | SchemaType.parse | 18.5 | 80.43 | 23.4 | 42.790 | 41.995 | 50.848 | 9.5× slower |
| typed | per doc | pydantic TypeAdapter.validate_json (strict) | 140.7 | 10.87 | 173.0 | 5.782 | 6.662 | 6.929 | 1.28× slower |
| typed | per doc | msgspec.json.Decoder(type).decode | 427.0 | 3.58 | 525.1 | 1.905 | 1.838 | 2.477 | 2.4× faster |
| write | corpus | json.dumps | 246.0 | 6.22 | 302.3 | 3.308 | 3.350 | 3.364 | baseline |
| write | corpus | orjson.dumps | 2112.3 | 0.72 | 2595.6 | 0.385 | 0.386 | 0.389 | 8.6× faster |
| write | corpus | haus.canonical (each, a stream) | 63.0 | 23.65 | 79.5 | 12.580 | 12.767 | 13.372 | 3.8× slower |
| write | per doc | json.dumps | 186.3 | 8.21 | 229.1 | 4.365 | 4.390 | 4.413 | baseline |
| write | per doc | orjson.dumps | 1710.9 | 0.89 | 2103.7 | 0.475 | 0.477 | 0.477 | 9.2× faster |
| write | per doc | haus.canonical | 66.1 | 22.50 | 83.6 | 11.968 | 12.103 | 12.776 | 2.7× slower |
| write | per doc | SchemaType.canonical (typed) | 23.9 | 60.01 | 31.3 | 31.923 | 32.158 | 32.312 | 7.3× slower |
| write | per doc | pydantic TypeAdapter.dump_json (typed) | 289.0 | 5.09 | 369.4 | 2.707 | 2.718 | 2.748 | 1.61× faster |
| write | per doc | msgspec.json.Encoder.encode (typed) | 1029.7 | 1.43 | 1315.9 | 0.760 | 0.762 | 0.764 | 5.7× faster |

haus typed against JSON with the same schema (Python): the validators and the writer are built from the JSON Schema convert derives from the haus schema (`corpus/<source>.schema.json`). Before timing, every validator accepted every document and rejected 5 mutated (type), 5 mutated (missing), 5 mutated (enum), 5 mutated (format); the typed haus write writes other text than the document (members in the schema's order, members it doesn't list dropped) for 35 documents, pydantic or msgspec writes other text than the document for 190. orjson 3.13.0, pydantic 2.14.3, msgspec 0.22.0.

| Task | Input | haus | JSON | JSON MB/s | haus MB/s | haus vs JSON |
|---|---|---|---|---:|---:|---:|
| typed (parse + check) | corpus | haus.parse_all + SchemaType.decode | json.loads | 161.3 | 15.2 | 10.3× slower |
| typed (parse + check) | corpus | haus.parse_all + SchemaType.decode | orjson.loads | 354.9 | 15.2 | 22.8× slower |
| typed (parse + check) | per doc | SchemaType.parse | json.loads | 180.7 | 18.5 | 9.5× slower |
| typed (parse + check) | per doc | SchemaType.parse | orjson.loads | 346.8 | 18.5 | 18.2× slower |
| typed (parse + check) | per doc | SchemaType.parse | pydantic TypeAdapter.validate_json (strict) | 140.7 | 18.5 | 7.4× slower |
| typed (parse + check) | per doc | SchemaType.parse | msgspec.json.Decoder(type).decode | 427.0 | 18.5 | 22.5× slower |
| typed write | per doc | SchemaType.canonical (typed) | json.dumps | 186.3 | 23.9 | 7.3× slower |
| typed write | per doc | SchemaType.canonical (typed) | orjson.dumps | 1710.9 | 23.9 | 67.2× slower |
| typed write | per doc | SchemaType.canonical (typed) | pydantic TypeAdapter.dump_json (typed) | 289.0 | 23.9 | 11.8× slower |
| typed write | per doc | SchemaType.canonical (typed) | msgspec.json.Encoder.encode (typed) | 1029.7 | 23.9 | 42.0× slower |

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
| parse | corpus | 68.9 | 2.6× slower | 107.5 | 1.09× slower | 147.2 | 3.5× faster | 8.1 | 10.1× slower |
| parse | per doc | 76.1 | 2.2× slower | 125.9 | 1.28× slower | 127.8 | 3.2× faster | 7.7 | 8.5× slower |
| typed | corpus | 36.0 | 4.9× slower | 49.5 | 2.4× slower | 97.8 | 2.3× faster | 5.5 | 14.9× slower |
| typed | per doc | 46.3 | 3.6× slower | 48.0 | 3.4× slower | 89.2 | 2.3× faster | 6.5 | 10.1× slower |
| write minimised | corpus | 87.4 | 6.8× slower | 547.4 | 1.41× slower | 557.9 | 3.8× faster |  |  |
| write minimised | per doc | 101.8 | 4.8× slower | 570.3 | 1.18× slower | 473.3 | 4.5× faster |  |  |
| write compact | per doc | 115.5 | 4.8× slower | 645.5 | 1.19× slower | 497.0 | 4.1× faster |  |  |
| write canonical | corpus |  |  |  |  |  |  | 21.9 | 5.7× slower |
| write canonical | per doc |  |  |  |  |  |  | 21.5 | 3.4× slower |

### TypeScript

AMD EPYC-Milan Processor (4 cores, 15 GB), linux 6.8.0-155-generic x64, node 26.13.1, GC between tasks: yes. tinybench 6.2.3, 2000 ms per task after 500 ms warm-up.
JSON.parse → JSON.stringify changed the text of 0 documents (numbers a JS number can't hold exactly).

| Task | Input | Implementation | MB/s | µs / doc | ops/s | mean ms | p75 ms | p99 ms | vs JSON |
|---|---|---|---:|---:|---:|---:|---:|---:|---|
| parse | corpus | JSON.parse | 200.6 | 1.97 | 2144.6 | 0.470 | 0.475 | 0.616 | baseline |
| parse | corpus | haus parseAll | 68.9 | 5.06 | 894.8 | 1.210 | 1.056 | 2.760 | 2.6× slower |
| parse | per doc | JSON.parse | 187.4 | 2.10 | 2003.7 | 0.502 | 0.506 | 0.619 | baseline |
| parse | per doc | haus parse | 76.1 | 4.55 | 938.1 | 1.088 | 1.052 | 1.958 | 2.2× slower |
| typed | corpus | JSON.parse + Zod | 35.5 | 11.10 | 380.2 | 2.653 | 2.621 | 3.778 | 5.6× slower |
| typed | corpus | JSON.parse + Ajv | 85.3 | 4.62 | 910.5 | 1.104 | 1.098 | 1.782 | 2.3× slower |
| typed | corpus | JSON.parse + TypeBox | 71.2 | 5.54 | 758.3 | 1.325 | 1.319 | 1.872 | 2.8× slower |
| typed | corpus | haus parseAll + decode | 36.0 | 9.68 | 446.0 | 2.313 | 2.185 | 5.251 | 4.9× slower |
| typed | per doc | JSON.parse + Zod | 35.2 | 11.17 | 376.6 | 2.671 | 2.636 | 3.649 | 5.3× slower |
| typed | per doc | JSON.parse + Ajv | 80.1 | 4.91 | 855.6 | 1.174 | 1.168 | 1.673 | 2.3× slower |
| typed | per doc | JSON.parse + TypeBox | 66.3 | 5.93 | 717.0 | 1.417 | 1.384 | 2.699 | 2.8× slower |
| typed | per doc | haus parse + decode (h.parse) | 46.3 | 7.49 | 718.1 | 1.789 | 1.349 | 13.151 | 3.6× slower |
| write | corpus | JSON.stringify | 669.7 | 0.59 | 7175.7 | 0.141 | 0.143 | 0.197 | baseline |
| write | corpus | fast-json-stringify | 62.5 | 6.30 | 671.1 | 1.507 | 1.474 | 2.471 | 10.7× slower |
| write | corpus | haus format minimised | 87.4 | 3.99 | 1074.2 | 0.954 | 0.918 | 2.048 | 6.8× slower |
| write | corpus | haus h.stringify minimised (typed) | 106.2 | 3.28 | 1315.8 | 0.784 | 0.750 | 1.602 | 5.6× slower |
| write | per doc | JSON.stringify | 549.2 | 0.72 | 5886.8 | 0.171 | 0.172 | 0.215 | baseline |
| write | per doc | fast-json-stringify | 62.1 | 6.32 | 672.5 | 1.511 | 1.473 | 3.017 | 8.8× slower |
| write | per doc | haus stringify minimised | 101.8 | 3.41 | 1247.1 | 0.814 | 0.796 | 1.174 | 4.8× slower |
| write | per doc | haus h.stringify minimised (typed) | 108.1 | 3.20 | 1326.3 | 0.766 | 0.752 | 1.307 | 4.5× slower |
| write | per doc | haus stringify compact | 115.5 | 3.42 | 1242.6 | 0.816 | 0.798 | 1.153 | 4.8× slower |

haus typed against JSON with the same schema (TypeScript): the validators and the writer are built from the JSON Schema convert derives from the haus schema (`corpus/<source>.schema.json`). Before timing, every validator accepted every document and rejected 5 mutated (type), 5 mutated (missing), 0 mutated (enum), 0 mutated (format); the typed haus write writes other text than the document (members in the schema's order, members it doesn't list dropped) for 205 documents, fast-json-stringify writes other text than JSON.stringify for 229. zod 4.6.7, ajv 8.20.0, ajv-formats 3.0.1, typebox 1.4.4, fast-json-stringify 7.3.1.

| Task | Input | haus | JSON | JSON MB/s | haus MB/s | haus vs JSON |
|---|---|---|---|---:|---:|---:|
| typed (parse + check) | corpus | haus parseAll + decode | JSON.parse | 200.6 | 36.0 | 4.9× slower |
| typed (parse + check) | corpus | haus parseAll + decode | JSON.parse + Zod | 35.5 | 36.0 | 1.15× faster |
| typed (parse + check) | corpus | haus parseAll + decode | JSON.parse + Ajv | 85.3 | 36.0 | 2.1× slower |
| typed (parse + check) | corpus | haus parseAll + decode | JSON.parse + TypeBox | 71.2 | 36.0 | 1.75× slower |
| typed (parse + check) | per doc | haus parse + decode (h.parse) | JSON.parse | 187.4 | 46.3 | 3.6× slower |
| typed (parse + check) | per doc | haus parse + decode (h.parse) | JSON.parse + Zod | 35.2 | 46.3 | 1.49× faster |
| typed (parse + check) | per doc | haus parse + decode (h.parse) | JSON.parse + Ajv | 80.1 | 46.3 | 1.52× slower |
| typed (parse + check) | per doc | haus parse + decode (h.parse) | JSON.parse + TypeBox | 66.3 | 46.3 | 1.26× slower |
| typed write | corpus | haus h.stringify minimised (typed) | JSON.stringify | 669.7 | 106.2 | 5.6× slower |
| typed write | corpus | haus h.stringify minimised (typed) | fast-json-stringify | 62.5 | 106.2 | 1.92× faster |
| typed write | per doc | haus h.stringify minimised (typed) | JSON.stringify | 549.2 | 108.1 | 4.5× slower |
| typed write | per doc | haus h.stringify minimised (typed) | fast-json-stringify | 62.1 | 108.1 | 1.97× faster |

### Rust

AMD EPYC-Milan Processor (4 cores, 15 GB), linux 6.8.0-155-generic x64, rustc 1.99.0 (b940084d7 2026-09-28). criterion 0.8.2, 3000 ms per task after 1000 ms warm-up.
p75 and p99 are over criterion's samples (each the mean of a batch of calls). serde_json's `Value` wrote 0 documents back as another document (numbers in another spelling; it also sorts members, which isn't counted).

| Task | Input | Implementation | MB/s | µs / doc | ops/s | mean ms | p75 ms | p99 ms | vs JSON |
|---|---|---|---:|---:|---:|---:|---:|---:|---|
| parse | corpus | serde_json::from_str (Value) | 132.9 | 2.97 | 1410.2 | 0.709 | 0.711 | 0.719 | baseline |
| parse | corpus | haus::parse | 107.5 | 3.24 | 1289.7 | 0.775 | 0.777 | 0.786 | 1.09× slower |
| parse | per doc | serde_json::from_str (Value) | 182.4 | 2.16 | 1940.6 | 0.515 | 0.516 | 0.522 | baseline |
| parse | per doc | haus::parse | 125.9 | 2.75 | 1519.6 | 0.658 | 0.656 | 0.808 | 1.28× slower |
| typed | corpus | haus::parse + Schema::decode | 49.5 | 7.04 | 594.2 | 1.683 | 1.686 | 1.696 | 2.4× slower |
| typed | per doc | haus::parse + Schema::decode | 48.0 | 7.23 | 579.1 | 1.727 | 1.729 | 1.743 | 3.4× slower |
| write | corpus | serde_json::to_string | 874.1 | 0.45 | 9274.2 | 0.108 | 0.108 | 0.110 | baseline |
| write | corpus | haus::to_string_minimised (stream) | 547.4 | 0.64 | 6568.0 | 0.152 | 0.153 | 0.155 | 1.41× slower |
| write | per doc | serde_json::to_string | 762.8 | 0.52 | 8114.6 | 0.123 | 0.124 | 0.127 | baseline |
| write | per doc | haus::to_string_minimised | 570.3 | 0.61 | 6882.2 | 0.145 | 0.146 | 0.148 | 1.18× slower |
| write | per doc | haus::to_string (compact) | 645.5 | 0.61 | 6846.5 | 0.146 | 0.146 | 0.155 | 1.19× slower |

### Go

AMD EPYC-Milan Processor (4 cores, 15 GB), linux 6.8.0-155-generic x64, go1.27.4, GC between tasks: yes. testing.Benchmark (b.Loop), 3000 ms per task after 1000 ms warm-up.
p75 and p99 are over the samples (each the mean of one testing.Benchmark run); allocations are testing's (-benchmem). encoding/json through `any` wrote 0 documents back as another document (numbers as float64; it also sorts members, which isn't counted).

| Task | Input | Implementation | MB/s | µs / doc | ops/s | mean ms | p75 ms | p99 ms | allocs / doc | KB allocated / doc | vs JSON |
|---|---|---|---:|---:|---:|---:|---:|---:|---:|---:|---|
| parse | corpus | encoding/json Unmarshal into any | 47.9 | 8.23 | 508.2 | 1.968 | 2.042 | 2.156 | 86 | 4.0 | baseline |
| parse | corpus | goccy/go-json Unmarshal into any | 132.0 | 2.99 | 1400.3 | 0.714 | 0.715 | 0.796 | 65 | 3.6 | 2.8× faster |
| parse | corpus | haus.ParseAll | 147.2 | 2.37 | 1765.7 | 0.566 | 0.583 | 0.610 | 36 | 1.8 | 3.5× faster |
| parse | per doc | encoding/json Unmarshal into any | 44.8 | 8.77 | 476.9 | 2.097 | 2.128 | 2.411 | 87 | 4.0 | baseline |
| parse | per doc | goccy/go-json Unmarshal into any | 127.0 | 3.10 | 1350.8 | 0.740 | 0.774 | 0.819 | 66 | 3.5 | 2.8× faster |
| parse | per doc | haus.Parse | 127.8 | 2.71 | 1541.8 | 0.649 | 0.666 | 0.699 | 38 | 1.8 | 3.2× faster |
| typed | corpus | haus.ParseAll + Type.Decode | 97.8 | 3.57 | 1172.9 | 0.853 | 0.865 | 0.919 | 38 | 2.0 | 2.3× faster |
| typed | per doc | encoding/json Unmarshal into the Go types | 51.6 | 7.62 | 549.1 | 1.821 | 1.834 | 2.048 | 27 | 1.9 | 1.15× faster |
| typed | per doc | goccy/go-json Unmarshal into the Go types | 103.5 | 3.80 | 1100.6 | 0.909 | 0.950 | 0.991 | 32 | 3.3 | 2.3× faster |
| typed | per doc | haus Type.Parse (haus.Parse + Type.Decode) | 89.2 | 3.89 | 1076.2 | 0.929 | 0.966 | 1.066 | 40 | 1.9 | 2.3× faster |
| write | corpus | encoding/json Marshal of any | 167.4 | 2.36 | 1770.3 | 0.565 | 0.593 | 0.632 | 1 | 0.4 | baseline |
| write | corpus | goccy/go-json Marshal of any | 202.9 | 1.95 | 2146.2 | 0.466 | 0.500 | 0.511 | 0 | 0.4 | 1.21× faster |
| write | corpus | haus.FormatValues (minimised, a stream) | 557.9 | 0.63 | 6693.9 | 0.149 | 0.153 | 0.172 | 0 | 0.4 | 3.8× faster |
| write | per doc | encoding/json Marshal of any | 119.8 | 3.29 | 1270.6 | 0.787 | 0.823 | 0.911 | 12 | 0.6 | baseline |
| write | per doc | goccy/go-json Marshal of any | 188.6 | 2.09 | 2000.1 | 0.500 | 0.534 | 0.544 | 1 | 0.4 | 1.57× faster |
| write | per doc | encoding/json Marshal of the Go types | 98.3 | 4.01 | 1043.2 | 0.959 | 0.988 | 1.072 | 7 | 0.9 | 1.22× slower |
| write | per doc | goccy/go-json Marshal of the Go types | 136.5 | 2.89 | 1449.7 | 0.690 | 0.704 | 0.745 | 2 | 0.8 | 1.14× faster |
| write | per doc | haus.FormatValue (minimised) | 473.3 | 0.73 | 5694.5 | 0.176 | 0.180 | 0.203 | 1 | 0.4 | 4.5× faster |
| write | per doc | haus.FormatValue (compact) | 497.0 | 0.80 | 5258.1 | 0.190 | 0.197 | 0.220 | 1 | 0.4 | 4.1× faster |
| write | per doc | haus Type.Format minimised (typed: Type.Encode + FormatValue in one pass) | 214.5 | 1.62 | 2584.3 | 0.387 | 0.399 | 0.426 | 3 | 0.5 | 2.0× faster |

haus typed against JSON with the same schema (Go): the Go types (decoded and encoded by encoding/json and by goccy/go-json) are generated from the JSON Schema convert derives from the haus schema (`corpus/<source>.schema.json`). Before timing, every baseline accepted every document and rejected 0 of 0 mutated (enum), 0 of 0 mutated (format), 5 of 5 mutated (missing), 5 of 5 mutated (type); the typed haus write writes other text than the document (members in the schema's order, members it doesn't list dropped) for 4 documents, encoding/json's write of the Go types other text than the document for 230; the typed JSON round trip (decode into the Go types, encode) gives the members the schema lists with the same values, but encoding/json rounds numbers in 0, respells date-times in 0 and drops optional members that are null in 0 documents; goccy/go-json rounds numbers in 0, respells date-times in 0 and drops optional members that are null in 0 documents. encoding/json go1.27.4, goccy/go-json v0.12.0.

| Task | Input | haus | JSON | JSON MB/s | haus MB/s | haus vs JSON |
|---|---|---|---|---:|---:|---|
| typed (parse + check) | corpus | haus.ParseAll + Type.Decode | encoding/json Unmarshal into any | 47.9 | 97.8 | 2.3× faster |
| typed (parse + check) | corpus | haus.ParseAll + Type.Decode | goccy/go-json Unmarshal into any | 132.0 | 97.8 | 1.19× slower |
| typed (parse + check) | per doc | haus Type.Parse (haus.Parse + Type.Decode) | encoding/json Unmarshal into any | 44.8 | 89.2 | 2.3× faster |
| typed (parse + check) | per doc | haus Type.Parse (haus.Parse + Type.Decode) | goccy/go-json Unmarshal into any | 127.0 | 89.2 | 1.26× slower |
| typed (parse + check) | per doc | haus Type.Parse (haus.Parse + Type.Decode) | encoding/json Unmarshal into the Go types | 51.6 | 89.2 | 1.96× faster |
| typed (parse + check) | per doc | haus Type.Parse (haus.Parse + Type.Decode) | goccy/go-json Unmarshal into the Go types | 103.5 | 89.2 | ≈ equal |

### Python

AMD EPYC-Milan Processor (4 cores, 15 GB), linux 6.8.0-155-generic x64, CPython 3.14.10, GC between tasks: yes. time.perf_counter_ns (equal batches), 3000 ms per task after 500 ms warm-up.
p75 and p99 are over the samples (each the mean of a batch of calls). The Python binding has no compact or minimised writer yet: haus's write is `haus.canonical` (minimised, keys sorted). json.loads → json.dumps wrote 0 documents back as another document (numbers as float).

| Task | Input | Implementation | MB/s | µs / doc | ops/s | mean ms | p75 ms | p99 ms | vs JSON |
|---|---|---|---:|---:|---:|---:|---:|---:|---|
| parse | corpus | json.loads | 93.0 | 4.24 | 986.9 | 1.013 | 1.016 | 1.050 | baseline |
| parse | corpus | orjson.loads | 134.4 | 2.93 | 1426.3 | 0.701 | 0.773 | 0.806 | 1.45× faster |
| parse | corpus | haus.parse_all | 8.1 | 42.99 | 97.3 | 10.275 | 10.548 | 10.672 | 10.1× slower |
| parse | per doc | json.loads | 73.9 | 5.32 | 786.3 | 1.272 | 1.424 | 1.545 | baseline |
| parse | per doc | orjson.loads | 135.0 | 2.91 | 1435.6 | 0.697 | 0.701 | 0.714 | 1.83× faster |
| parse | per doc | haus.parse | 7.7 | 45.22 | 92.5 | 10.809 | 11.175 | 11.353 | 8.5× slower |
| typed | corpus | haus.parse_all + SchemaType.decode | 5.5 | 63.26 | 66.1 | 15.119 | 16.067 | 16.532 | 14.9× slower |
| typed | per doc | SchemaType.parse | 6.5 | 53.74 | 77.9 | 12.843 | 12.788 | 14.759 | 10.1× slower |
| typed | per doc | pydantic TypeAdapter.validate_json (strict) | 25.9 | 15.18 | 275.6 | 3.628 | 4.112 | 4.275 | 2.9× slower |
| typed | per doc | msgspec.json.Decoder(type).decode | 121.4 | 3.24 | 1291.8 | 0.774 | 0.872 | 0.900 | 1.64× faster |
| write | corpus | json.dumps | 141.1 | 2.80 | 1496.9 | 0.668 | 0.674 | 0.675 | baseline |
| write | corpus | orjson.dumps | 985.0 | 0.40 | 10451.5 | 0.096 | 0.096 | 0.096 | 7.0× faster |
| write | corpus | haus.canonical (each, a stream) | 21.9 | 15.91 | 263.1 | 3.801 | 3.807 | 3.809 | 5.7× slower |
| write | per doc | json.dumps | 83.8 | 4.69 | 891.7 | 1.121 | 1.129 | 1.131 | baseline |
| write | per doc | orjson.dumps | 712.0 | 0.55 | 7573.9 | 0.132 | 0.132 | 0.133 | 8.5× faster |
| write | per doc | haus.canonical | 21.5 | 16.09 | 260.0 | 3.846 | 3.850 | 3.861 | 3.4× slower |
| write | per doc | SchemaType.canonical (typed) | 7.3 | 47.64 | 87.8 | 11.385 | 11.422 | 11.565 | 10.2× slower |
| write | per doc | pydantic TypeAdapter.dump_json (typed) | 42.7 | 9.20 | 454.7 | 2.199 | 2.202 | 2.208 | 1.96× slower |
| write | per doc | msgspec.json.Encoder.encode (typed) | 543.9 | 0.72 | 5793.1 | 0.173 | 0.174 | 0.174 | 6.5× faster |

haus typed against JSON with the same schema (Python): the validators and the writer are built from the JSON Schema convert derives from the haus schema (`corpus/<source>.schema.json`). Before timing, every validator accepted every document and rejected 5 mutated (type), 5 mutated (missing); the typed haus write writes other text than the document (members in the schema's order, members it doesn't list dropped) for 4 documents, pydantic or msgspec writes other text than the document for 230. orjson 3.13.0, pydantic 2.14.3, msgspec 0.22.0.

| Task | Input | haus | JSON | JSON MB/s | haus MB/s | haus vs JSON |
|---|---|---|---|---:|---:|---:|
| typed (parse + check) | corpus | haus.parse_all + SchemaType.decode | json.loads | 93.0 | 5.5 | 14.9× slower |
| typed (parse + check) | corpus | haus.parse_all + SchemaType.decode | orjson.loads | 134.4 | 5.5 | 21.6× slower |
| typed (parse + check) | per doc | SchemaType.parse | json.loads | 73.9 | 6.5 | 10.1× slower |
| typed (parse + check) | per doc | SchemaType.parse | orjson.loads | 135.0 | 6.5 | 18.4× slower |
| typed (parse + check) | per doc | SchemaType.parse | pydantic TypeAdapter.validate_json (strict) | 25.9 | 6.5 | 3.5× slower |
| typed (parse + check) | per doc | SchemaType.parse | msgspec.json.Decoder(type).decode | 121.4 | 6.5 | 16.6× slower |
| typed write | per doc | SchemaType.canonical (typed) | json.dumps | 83.8 | 7.3 | 10.2× slower |
| typed write | per doc | SchemaType.canonical (typed) | orjson.dumps | 712.0 | 7.3 | 86.2× slower |
| typed write | per doc | SchemaType.canonical (typed) | pydantic TypeAdapter.dump_json (typed) | 42.7 | 7.3 | 5.2× slower |
| typed write | per doc | SchemaType.canonical (typed) | msgspec.json.Encoder.encode (typed) | 543.9 | 7.3 | 66.0× slower |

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
| parse | corpus | 59.6 | 2.9× slower | 129.5 | ≈ equal | 120.3 | 2.4× faster | 9.4 | 10.4× slower |
| parse | per doc | 63.2 | 2.7× slower | 119.2 | 1.22× slower | 119.0 | 2.4× faster | 9.3 | 7.6× slower |
| typed | corpus | 42.8 | 4.0× slower | 60.4 | 2.2× slower | 69.1 | 1.36× faster | 6.9 | 14.1× slower |
| typed | per doc | 64.6 | 2.6× slower | 56.8 | 2.6× slower | 72.1 | 1.43× faster | 8.5 | 8.4× slower |
| write minimised | corpus | 68.1 | 3.6× slower | 708.3 | 1.08× faster | 588.8 | 4.5× faster |  |  |
| write minimised | per doc | 99.1 | 2.2× slower | 733.3 | 1.19× faster | 551.1 | 4.5× faster |  |  |
| write compact | per doc | 106.5 | 2.3× slower | 821.0 | 1.21× faster | 608.5 | 4.5× faster |  |  |
| write canonical | corpus |  |  |  |  |  |  | 45.2 | 2.1× slower |
| write canonical | per doc |  |  |  |  |  |  | 45.5 | 1.93× slower |

### TypeScript

AMD EPYC-Milan Processor (4 cores, 15 GB), linux 6.8.0-155-generic x64, node 26.13.1, GC between tasks: yes. tinybench 6.2.3, 2000 ms per task after 500 ms warm-up.
JSON.parse → JSON.stringify changed the text of 0 documents (numbers a JS number can't hold exactly).

| Task | Input | Implementation | MB/s | µs / doc | ops/s | mean ms | p75 ms | p99 ms | vs JSON |
|---|---|---|---:|---:|---:|---:|---:|---:|---|
| parse | corpus | JSON.parse | 172.9 | 27.40 | 207.4 | 4.850 | 4.751 | 6.377 | baseline |
| parse | corpus | haus parseAll | 59.6 | 79.22 | 80.0 | 14.022 | 16.631 | 34.225 | 2.9× slower |
| parse | per doc | JSON.parse | 171.1 | 27.67 | 204.3 | 4.898 | 4.879 | 5.364 | baseline |
| parse | per doc | haus parse | 63.2 | 74.75 | 83.5 | 13.230 | 14.570 | 31.471 | 2.7× slower |
| typed | corpus | JSON.parse + Zod | 68.9 | 68.73 | 84.3 | 12.166 | 12.218 | 26.750 | 2.5× slower |
| typed | corpus | JSON.parse + Ajv | 150.8 | 31.42 | 180.6 | 5.562 | 5.458 | 6.883 | 1.15× slower |
| typed | corpus | JSON.parse + TypeBox | 159.4 | 29.72 | 192.2 | 5.260 | 5.098 | 6.942 | 1.08× slower |
| typed | corpus | haus parseAll + decode | 42.8 | 110.24 | 54.1 | 19.513 | 18.014 | 45.725 | 4.0× slower |
| typed | per doc | JSON.parse + Zod | 75.2 | 63.01 | 89.7 | 11.153 | 11.274 | 11.655 | 2.3× slower |
| typed | per doc | JSON.parse + Ajv | 148.1 | 31.98 | 176.9 | 5.660 | 5.639 | 6.006 | 1.16× slower |
| typed | per doc | JSON.parse + TypeBox | 158.9 | 29.80 | 189.8 | 5.274 | 5.251 | 5.664 | 1.08× slower |
| typed | per doc | haus parse + decode (h.parse) | 64.6 | 73.13 | 88.5 | 12.944 | 15.698 | 29.038 | 2.6× slower |
| write | corpus | JSON.stringify | 243.4 | 19.47 | 291.0 | 3.446 | 3.421 | 4.227 | baseline |
| write | corpus | fast-json-stringify | 74.5 | 63.59 | 109.1 | 11.255 | 13.425 | 23.549 | 3.3× slower |
| write | corpus | haus format minimised | 68.1 | 69.37 | 85.3 | 12.278 | 14.125 | 20.007 | 3.6× slower |
| write | corpus | haus h.stringify minimised (typed) | 39.1 | 120.82 | 49.5 | 21.385 | 23.123 | 46.670 | 6.2× slower |
| write | per doc | JSON.stringify | 222.8 | 21.26 | 266.1 | 3.763 | 3.750 | 4.166 | baseline |
| write | per doc | fast-json-stringify | 152.0 | 31.16 | 183.9 | 5.516 | 5.575 | 9.970 | 1.47× slower |
| write | per doc | haus stringify minimised | 99.1 | 47.65 | 119.5 | 8.433 | 8.550 | 9.759 | 2.2× slower |
| write | per doc | haus h.stringify minimised (typed) | 75.6 | 62.46 | 93.4 | 11.056 | 10.701 | 21.985 | 2.9× slower |
| write | per doc | haus stringify compact | 106.5 | 48.79 | 116.8 | 8.635 | 8.854 | 9.844 | 2.3× slower |

haus typed against JSON with the same schema (TypeScript): the validators and the writer are built from the JSON Schema convert derives from the haus schema (`corpus/<source>.schema.json`). Before timing, every validator accepted every document and rejected 5 mutated (type), 5 mutated (missing), 5 mutated (enum), 0 mutated (format); the typed haus write writes other text than the document (members in the schema's order, members it doesn't list dropped) for 177 documents, fast-json-stringify writes other text than JSON.stringify for 177. zod 4.6.7, ajv 8.20.0, ajv-formats 3.0.1, typebox 1.4.4, fast-json-stringify 7.3.1.

| Task | Input | haus | JSON | JSON MB/s | haus MB/s | haus vs JSON |
|---|---|---|---|---:|---:|---:|
| typed (parse + check) | corpus | haus parseAll + decode | JSON.parse | 172.9 | 42.8 | 4.0× slower |
| typed (parse + check) | corpus | haus parseAll + decode | JSON.parse + Zod | 68.9 | 42.8 | 1.60× slower |
| typed (parse + check) | corpus | haus parseAll + decode | JSON.parse + Ajv | 150.8 | 42.8 | 3.5× slower |
| typed (parse + check) | corpus | haus parseAll + decode | JSON.parse + TypeBox | 159.4 | 42.8 | 3.7× slower |
| typed (parse + check) | per doc | haus parse + decode (h.parse) | JSON.parse | 171.1 | 64.6 | 2.6× slower |
| typed (parse + check) | per doc | haus parse + decode (h.parse) | JSON.parse + Zod | 75.2 | 64.6 | 1.16× slower |
| typed (parse + check) | per doc | haus parse + decode (h.parse) | JSON.parse + Ajv | 148.1 | 64.6 | 2.3× slower |
| typed (parse + check) | per doc | haus parse + decode (h.parse) | JSON.parse + TypeBox | 158.9 | 64.6 | 2.5× slower |
| typed write | corpus | haus h.stringify minimised (typed) | JSON.stringify | 243.4 | 39.1 | 6.2× slower |
| typed write | corpus | haus h.stringify minimised (typed) | fast-json-stringify | 74.5 | 39.1 | 1.90× slower |
| typed write | per doc | haus h.stringify minimised (typed) | JSON.stringify | 222.8 | 75.6 | 2.9× slower |
| typed write | per doc | haus h.stringify minimised (typed) | fast-json-stringify | 152.0 | 75.6 | 2.0× slower |

### Rust

AMD EPYC-Milan Processor (4 cores, 15 GB), linux 6.8.0-155-generic x64, rustc 1.99.0 (b940084d7 2026-09-28). criterion 0.8.2, 3000 ms per task after 1000 ms warm-up.
p75 and p99 are over criterion's samples (each the mean of a batch of calls). serde_json's `Value` wrote 0 documents back as another document (numbers in another spelling; it also sorts members, which isn't counted).

| Task | Input | Implementation | MB/s | µs / doc | ops/s | mean ms | p75 ms | p99 ms | vs JSON |
|---|---|---|---:|---:|---:|---:|---:|---:|---|
| parse | corpus | serde_json::from_str (Value) | 135.2 | 35.05 | 161.2 | 6.203 | 6.231 | 6.301 | baseline |
| parse | corpus | haus::parse | 129.5 | 36.46 | 155.0 | 6.453 | 6.468 | 6.730 | ≈ equal |
| parse | per doc | serde_json::from_str (Value) | 145.8 | 32.48 | 173.9 | 5.749 | 5.786 | 5.852 | baseline |
| parse | per doc | haus::parse | 119.2 | 39.61 | 142.6 | 7.010 | 7.022 | 7.075 | 1.22× slower |
| typed | corpus | haus::parse + Schema::decode | 60.4 | 78.25 | 72.2 | 13.850 | 13.868 | 14.056 | 2.2× slower |
| typed | per doc | haus::parse + Schema::decode | 56.8 | 83.15 | 67.9 | 14.718 | 14.778 | 14.841 | 2.6× slower |
| write | corpus | serde_json::to_string | 656.5 | 7.22 | 782.9 | 1.277 | 1.281 | 1.307 | baseline |
| write | corpus | haus::to_string_minimised (stream) | 708.3 | 6.67 | 847.3 | 1.180 | 1.185 | 1.200 | 1.08× faster |
| write | per doc | serde_json::to_string | 616.6 | 7.68 | 735.4 | 1.360 | 1.364 | 1.392 | baseline |
| write | per doc | haus::to_string_minimised | 733.3 | 6.44 | 877.7 | 1.139 | 1.142 | 1.193 | 1.19× faster |
| write | per doc | haus::to_string (compact) | 821.0 | 6.33 | 893.1 | 1.120 | 1.128 | 1.141 | 1.21× faster |

### Go

AMD EPYC-Milan Processor (4 cores, 15 GB), linux 6.8.0-155-generic x64, go1.27.4, GC between tasks: yes. testing.Benchmark (b.Loop), 3000 ms per task after 1000 ms warm-up.
p75 and p99 are over the samples (each the mean of one testing.Benchmark run); allocations are testing's (-benchmem). encoding/json through `any` wrote 0 documents back as another document (numbers as float64; it also sorts members, which isn't counted).

| Task | Input | Implementation | MB/s | µs / doc | ops/s | mean ms | p75 ms | p99 ms | allocs / doc | KB allocated / doc | vs JSON |
|---|---|---|---:|---:|---:|---:|---:|---:|---:|---:|---|
| parse | corpus | encoding/json Unmarshal into any | 51.0 | 92.89 | 60.8 | 16.442 | 17.607 | 19.044 | 964 | 35.5 | baseline |
| parse | corpus | goccy/go-json Unmarshal into any | 193.9 | 24.43 | 231.2 | 4.325 | 4.448 | 4.853 | 664 | 20.3 | 3.8× faster |
| parse | corpus | haus.ParseAll | 120.3 | 39.27 | 143.9 | 6.951 | 7.222 | 8.042 | 443 | 33.6 | 2.4× faster |
| parse | per doc | encoding/json Unmarshal into any | 50.5 | 93.75 | 60.3 | 16.593 | 17.561 | 19.472 | 965 | 35.4 | baseline |
| parse | per doc | goccy/go-json Unmarshal into any | 190.7 | 24.84 | 227.5 | 4.396 | 4.564 | 5.065 | 665 | 20.2 | 3.8× faster |
| parse | per doc | haus.Parse | 119.0 | 39.66 | 142.4 | 7.020 | 7.377 | 8.255 | 445 | 33.9 | 2.4× faster |
| typed | corpus | haus.ParseAll + Type.Decode | 69.1 | 68.33 | 82.7 | 12.095 | 12.308 | 14.252 | 445 | 33.7 | 1.36× faster |
| typed | per doc | encoding/json Unmarshal into the Go types | 53.5 | 88.46 | 63.9 | 15.658 | 16.336 | 16.915 | 574 | 29.7 | 1.06× faster |
| typed | per doc | goccy/go-json Unmarshal into the Go types | 169.5 | 27.95 | 202.1 | 4.948 | 5.233 | 5.549 | 474 | 21.4 | 3.4× faster |
| typed | per doc | haus Type.Parse (haus.Parse + Type.Decode) | 72.1 | 65.46 | 86.3 | 11.586 | 12.065 | 13.390 | 447 | 34.0 | 1.43× faster |
| write | corpus | encoding/json Marshal of any | 130.2 | 36.40 | 155.2 | 6.444 | 6.905 | 7.183 | 1 | 5.2 | baseline |
| write | corpus | goccy/go-json Marshal of any | 192.7 | 24.60 | 229.6 | 4.355 | 4.505 | 4.871 | 0 | 4.9 | 1.48× faster |
| write | corpus | haus.FormatValues (minimised, a stream) | 588.8 | 8.02 | 704.4 | 1.420 | 1.527 | 1.600 | 0 | 4.8 | 4.5× faster |
| write | per doc | encoding/json Marshal of any | 124.0 | 38.23 | 147.8 | 6.766 | 7.166 | 7.583 | 12 | 6.0 | baseline |
| write | per doc | goccy/go-json Marshal of any | 189.2 | 25.06 | 225.5 | 4.435 | 4.551 | 5.030 | 1 | 5.0 | 1.53× faster |
| write | per doc | encoding/json Marshal of the Go types | 82.5 | 57.43 | 98.4 | 10.166 | 10.710 | 11.258 | 303 | 13.2 | 1.50× slower |
| write | per doc | goccy/go-json Marshal of the Go types | 192.5 | 24.63 | 229.4 | 4.359 | 4.427 | 4.913 | 2 | 6.4 | 1.55× faster |
| write | per doc | haus.FormatValue (minimised) | 551.1 | 8.57 | 659.4 | 1.516 | 1.599 | 1.680 | 1 | 5.0 | 4.5× faster |
| write | per doc | haus.FormatValue (compact) | 608.5 | 8.54 | 661.8 | 1.511 | 1.552 | 1.717 | 1 | 5.4 | 4.5× faster |
| write | per doc | haus Type.Format minimised (typed: Type.Encode + FormatValue in one pass) | 136.5 | 34.59 | 163.3 | 6.122 | 6.610 | 6.763 | 3 | 5.1 | 1.11× faster |

haus typed against JSON with the same schema (Go): the Go types (decoded and encoded by encoding/json and by goccy/go-json) are generated from the JSON Schema convert derives from the haus schema (`corpus/<source>.schema.json`). Before timing, every baseline accepted every document and rejected 0 of 5 mutated (enum), 0 of 0 mutated (format), 0 of 5 mutated (missing), 5 of 5 mutated (type); the typed haus write writes other text than the document (members in the schema's order, members it doesn't list dropped) for 0 documents, encoding/json's write of the Go types other text than the document for 177; the typed JSON round trip (decode into the Go types, encode) gives the members the schema lists with the same values, but encoding/json rounds numbers in 0, respells date-times in 0 and drops optional members that are null in 0 documents; goccy/go-json rounds numbers in 0, respells date-times in 0 and drops optional members that are null in 0 documents. encoding/json go1.27.4, goccy/go-json v0.12.0.

| Task | Input | haus | JSON | JSON MB/s | haus MB/s | haus vs JSON |
|---|---|---|---|---:|---:|---:|
| typed (parse + check) | corpus | haus.ParseAll + Type.Decode | encoding/json Unmarshal into any | 51.0 | 69.1 | 1.36× faster |
| typed (parse + check) | corpus | haus.ParseAll + Type.Decode | goccy/go-json Unmarshal into any | 193.9 | 69.1 | 2.8× slower |
| typed (parse + check) | per doc | haus Type.Parse (haus.Parse + Type.Decode) | encoding/json Unmarshal into any | 50.5 | 72.1 | 1.43× faster |
| typed (parse + check) | per doc | haus Type.Parse (haus.Parse + Type.Decode) | goccy/go-json Unmarshal into any | 190.7 | 72.1 | 2.6× slower |
| typed (parse + check) | per doc | haus Type.Parse (haus.Parse + Type.Decode) | encoding/json Unmarshal into the Go types | 53.5 | 72.1 | 1.35× faster |
| typed (parse + check) | per doc | haus Type.Parse (haus.Parse + Type.Decode) | goccy/go-json Unmarshal into the Go types | 169.5 | 72.1 | 2.3× slower |

### Python

AMD EPYC-Milan Processor (4 cores, 15 GB), linux 6.8.0-155-generic x64, CPython 3.14.10, GC between tasks: yes. time.perf_counter_ns (equal batches), 3000 ms per task after 500 ms warm-up.
p75 and p99 are over the samples (each the mean of a batch of calls). The Python binding has no compact or minimised writer yet: haus's write is `haus.canonical` (minimised, keys sorted). json.loads → json.dumps wrote 0 documents back as another document (numbers as float).

| Task | Input | Implementation | MB/s | µs / doc | ops/s | mean ms | p75 ms | p99 ms | vs JSON |
|---|---|---|---:|---:|---:|---:|---:|---:|---|
| parse | corpus | json.loads | 97.9 | 48.37 | 116.8 | 8.562 | 8.125 | 10.440 | baseline |
| parse | corpus | orjson.loads | 217.9 | 21.74 | 259.8 | 3.849 | 4.492 | 4.992 | 2.2× faster |
| parse | corpus | haus.parse_all | 9.4 | 501.63 | 11.3 | 88.788 | 89.084 | 106.458 | 10.4× slower |
| parse | per doc | json.loads | 71.1 | 66.60 | 84.8 | 11.788 | 11.899 | 12.107 | baseline |
| parse | per doc | orjson.loads | 140.6 | 33.68 | 167.7 | 5.961 | 6.082 | 6.253 | 1.98× faster |
| parse | per doc | haus.parse | 9.3 | 506.90 | 11.1 | 89.721 | 88.254 | 109.603 | 7.6× slower |
| typed | corpus | haus.parse_all + SchemaType.decode | 6.9 | 682.96 | 8.3 | 120.883 | 123.403 | 128.705 | 14.1× slower |
| typed | per doc | SchemaType.parse | 8.5 | 558.49 | 10.1 | 98.853 | 111.909 | 114.904 | 8.4× slower |
| typed | per doc | pydantic TypeAdapter.validate_json (strict) | 92.6 | 51.15 | 110.5 | 9.054 | 8.758 | 10.994 | 1.30× faster |
| typed | per doc | msgspec.json.Decoder(type).decode | 133.6 | 35.46 | 159.3 | 6.276 | 6.437 | 6.551 | 1.88× faster |
| write | corpus | json.dumps | 95.4 | 49.67 | 113.8 | 8.791 | 8.820 | 8.890 | baseline |
| write | corpus | orjson.dumps | 755.1 | 6.27 | 900.5 | 1.111 | 1.112 | 1.117 | 7.9× faster |
| write | corpus | haus.canonical (each, a stream) | 45.2 | 104.38 | 54.1 | 18.476 | 19.246 | 20.020 | 2.1× slower |
| write | per doc | json.dumps | 88.0 | 53.84 | 104.9 | 9.530 | 9.572 | 9.756 | baseline |
| write | per doc | orjson.dumps | 727.3 | 6.51 | 867.5 | 1.153 | 1.155 | 1.156 | 8.3× faster |
| write | per doc | haus.canonical | 45.5 | 103.78 | 54.4 | 18.370 | 18.934 | 19.479 | 1.93× slower |
| write | per doc | SchemaType.canonical (typed) | 9.3 | 507.64 | 11.1 | 89.853 | 89.970 | 90.123 | 9.4× slower |
| write | per doc | pydantic TypeAdapter.dump_json (typed) | 197.0 | 24.04 | 235.0 | 4.256 | 4.264 | 4.288 | 2.2× faster |
| write | per doc | msgspec.json.Encoder.encode (typed) | 492.8 | 9.61 | 587.7 | 1.702 | 1.703 | 1.708 | 5.6× faster |

haus typed against JSON with the same schema (Python): the validators and the writer are built from the JSON Schema convert derives from the haus schema (`corpus/<source>.schema.json`). Before timing, every validator accepted every document and rejected 5 mutated (type), 5 mutated (missing), 5 mutated (enum); the typed haus write writes other text than the document (members in the schema's order, members it doesn't list dropped) for 0 documents, pydantic or msgspec writes other text than the document for 177. orjson 3.13.0, pydantic 2.14.3, msgspec 0.22.0.

| Task | Input | haus | JSON | JSON MB/s | haus MB/s | haus vs JSON |
|---|---|---|---|---:|---:|---:|
| typed (parse + check) | corpus | haus.parse_all + SchemaType.decode | json.loads | 97.9 | 6.9 | 14.1× slower |
| typed (parse + check) | corpus | haus.parse_all + SchemaType.decode | orjson.loads | 217.9 | 6.9 | 31.4× slower |
| typed (parse + check) | per doc | SchemaType.parse | json.loads | 71.1 | 8.5 | 8.4× slower |
| typed (parse + check) | per doc | SchemaType.parse | orjson.loads | 140.6 | 8.5 | 16.6× slower |
| typed (parse + check) | per doc | SchemaType.parse | pydantic TypeAdapter.validate_json (strict) | 92.6 | 8.5 | 10.9× slower |
| typed (parse + check) | per doc | SchemaType.parse | msgspec.json.Decoder(type).decode | 133.6 | 8.5 | 15.8× slower |
| typed write | per doc | SchemaType.canonical (typed) | json.dumps | 88.0 | 9.3 | 9.4× slower |
| typed write | per doc | SchemaType.canonical (typed) | orjson.dumps | 727.3 | 9.3 | 77.9× slower |
| typed write | per doc | SchemaType.canonical (typed) | pydantic TypeAdapter.dump_json (typed) | 197.0 | 9.3 | 21.1× slower |
| typed write | per doc | SchemaType.canonical (typed) | msgspec.json.Encoder.encode (typed) | 492.8 | 9.3 | 52.8× slower |

