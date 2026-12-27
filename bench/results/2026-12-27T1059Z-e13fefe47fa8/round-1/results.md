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

Each language's own benchmark, on the same documents (the files convert exports to `corpus/`): parse (text → the binding's generic value), typed (parse and decode with the document's schema; in TypeScript also JSON.parse + a validator of the same schema, in Go also encoding/json and goccy/go-json into Go types generated from it, in Python pydantic and msgspec models of it), write (value → text; in TypeScript also typed: fast-json-stringify, h.stringify; in Go typed: the Go types, Type.Format; in Python typed: pydantic, msgspec, SchemaType.canonical; on the JVM typed: SchemaType.encode + Haus.write, and the canonical form beside Jackson writing members sorted; in Zig, Swift, OCaml and Roc typed: the decoded value encoded and written). MB/s is against each format's own bytes; "vs JSON" says how much faster or slower haus is than the language's plain JSON task of the same input (its parse for parse and typed, its write for write: JSON.parse and JSON.stringify, serde_json, encoding/json into and from `any`, json.loads and json.dumps, Jackson, std.json into and from `std.json.Value`, JSONSerialization, Yojson.Safe; Roc has none), "≈ equal" within 5%.

haus in each language (MB/s of haus text; faster or slower than the language's JSON task of the same input):

| Task | Input | TypeScript MB/s | TypeScript vs JSON | Rust MB/s | Rust vs JSON | Go MB/s | Go vs JSON | Python MB/s | Python vs JSON | JVM MB/s | JVM vs JSON | Zig MB/s | Zig vs JSON | Swift MB/s | Swift vs JSON | OCaml MB/s | OCaml vs JSON | Roc MB/s | Roc vs JSON | Blood MB/s | Blood vs JSON |
|---|---|---:|---:|---:|---|---:|---:|---:|---|---:|---:|---:|---:|---:|---|---:|---:|---:|---:|---:|---:|
| parse | corpus | 128.8 | 3.5× slower | 282.2 | ≈ equal | 366.4 | 3.1× faster | 128.8 | 1.38× slower | 489.8 | 1.10× slower | 376.0 | 2.4× faster | 158.0 | 1.73× faster | 176.9 | 1.34× faster | 93.6 |  | 373.2 | 1.51× slower |
| parse | per doc | 140.7 | 3.6× slower | 273.3 | 1.12× slower | 325.6 | 2.9× faster | 97.2 | 2.00× slower | 449.4 | 1.15× slower | 586.2 | 2.5× faster | 166.2 | 3.9× faster | 290.0 | 1.74× faster | 95.3 |  | 507.7 | 2.2× slower |
| typed | corpus | 70.7 | 6.4× slower | 184.9 | 1.57× slower | 248.3 | 2.1× faster | 57.3 | 3.1× slower | 310.7 | 1.74× slower | 208.7 | 1.33× faster | 95.3 | ≈ equal | 126.0 | 1.05× slower |  |  | 191.2 | 2.9× slower |
| typed | per doc | 121.3 | 4.2× slower | 174.3 | 1.75× slower | 228.3 | 2.0× faster | 80.7 | 2.4× slower | 304.3 | 1.70× slower | 343.7 | 1.45× faster | 95.7 | 2.3× faster | 193.3 | 1.16× faster |  |  | 224.7 | 5.0× slower |
| write minimised | corpus | 252.5 | 1.87× slower | 1088.5 | 1.28× slower | 1039.5 | 3.7× faster |  |  | 793.8 | 1.45× faster | 631.2 | 1.45× faster | 374.9 | 32.6× faster | 449.1 | 1.44× faster | 69.2 |  | 1337.6 | 1.66× slower |
| write minimised | per doc | 352.2 | 2.8× slower | 1157.2 | ≈ equal | 898.5 | 4.4× faster |  |  | 922.0 | 1.49× faster | 836.1 | 1.67× faster | 398.4 | 36.1× faster | 576.5 | 1.95× faster | 68.1 |  | 1149.7 | 1.75× slower |
| write compact | per doc | 364.0 | 2.9× slower | 1164.5 | ≈ equal | 915.3 | 4.3× faster |  |  | 878.9 | 1.35× faster | 857.8 | 1.63× faster | 370.0 | 32.0× faster | 447.9 | 1.44× faster | 70.4 |  | 1179.7 | 1.79× slower |
| write canonical | corpus |  |  |  |  |  |  | 302.1 | ≈ equal |  |  |  |  |  |  |  |  |  |  |  |  |
| write canonical | per doc |  |  |  |  |  |  | 344.3 | 1.63× faster | 568.0 | 1.09× slower |  |  |  |  |  |  |  |  |  |  |

### TypeScript

AMD EPYC-Milan Processor (4 cores, 15 GB), linux 6.8.0-155-generic x64, node 26.13.1, GC between tasks: yes. tinybench 6.2.3, 2000 ms per task after 500 ms warm-up.
JSON.parse → JSON.stringify changed the text of 6 documents (numbers a JS number can't hold exactly).

| Task | Input | Implementation | MB/s | µs / doc | ops/s | mean ms | p75 ms | p99 ms | vs JSON |
|---|---|---|---:|---:|---:|---:|---:|---:|---|
| parse | corpus | JSON.parse | 461.6 | 3.31 | 571.2 | 1.763 | 1.739 | 2.377 | baseline |
| parse | corpus | haus parseAll | 128.8 | 11.57 | 189.7 | 6.155 | 5.148 | 13.771 | 3.5× slower |
| parse | per doc | JSON.parse | 525.4 | 2.91 | 651.9 | 1.548 | 1.524 | 2.187 | baseline |
| parse | per doc | haus parse | 140.7 | 10.58 | 202.6 | 5.626 | 5.023 | 12.025 | 3.6× slower |
| typed | corpus | JSON.parse + Zod | 113.7 | 13.45 | 145.4 | 7.156 | 7.581 | 13.317 | 4.1× slower |
| typed | corpus | JSON.parse + Ajv | 237.0 | 6.45 | 303.8 | 3.434 | 3.859 | 5.671 | 1.95× slower |
| typed | corpus | JSON.parse + TypeBox | 224.9 | 6.80 | 285.3 | 3.619 | 3.864 | 7.198 | 2.1× slower |
| typed | corpus | haus parseAll + decode | 70.7 | 21.07 | 98.2 | 11.212 | 14.117 | 26.170 | 6.4× slower |
| typed | per doc | JSON.parse + Zod | 138.6 | 11.03 | 176.3 | 5.866 | 6.203 | 11.723 | 3.8× slower |
| typed | per doc | JSON.parse + Ajv | 317.2 | 4.82 | 393.6 | 2.564 | 2.516 | 3.763 | 1.66× slower |
| typed | per doc | JSON.parse + TypeBox | 254.2 | 6.01 | 315.2 | 3.199 | 3.202 | 4.428 | 2.1× slower |
| typed | per doc | haus parse + decode (h.parse) | 121.3 | 12.27 | 169.2 | 6.526 | 6.370 | 13.642 | 4.2× slower |
| write | corpus | JSON.stringify | 484.8 | 3.16 | 601.5 | 1.679 | 1.641 | 2.530 | baseline |
| write | corpus | fast-json-stringify | 165.2 | 8.91 | 227.5 | 4.740 | 5.458 | 8.542 | 2.8× slower |
| write | corpus | haus format minimised | 252.5 | 5.90 | 323.8 | 3.139 | 3.094 | 4.572 | 1.87× slower |
| write | corpus | haus h.stringify minimised (typed) | 195.5 | 7.34 | 276.2 | 3.902 | 3.753 | 7.513 | 2.3× slower |
| write | per doc | JSON.stringify | 1024.8 | 1.49 | 1277.6 | 0.794 | 0.776 | 1.375 | baseline |
| write | per doc | fast-json-stringify | 307.2 | 4.79 | 398.9 | 2.547 | 2.563 | 3.891 | 3.2× slower |
| write | per doc | haus stringify minimised | 352.2 | 4.22 | 453.3 | 2.248 | 2.157 | 3.335 | 2.8× slower |
| write | per doc | haus h.stringify minimised (typed) | 229.0 | 6.26 | 309.1 | 3.328 | 3.430 | 6.092 | 4.2× slower |
| write | per doc | haus stringify compact | 364.0 | 4.28 | 448.0 | 2.276 | 2.220 | 3.110 | 2.9× slower |

haus typed against JSON with the same schema (TypeScript): the validators and the writer are built from the JSON Schema convert derives from the haus schema (`corpus/<source>.schema.json`). Before timing, every validator accepted every document and rejected 5 mutated (type), 5 mutated (missing), 5 mutated (enum), 5 mutated (format); the typed haus write writes other text than the document (members in the schema's order, members it doesn't list dropped) for 176 documents, fast-json-stringify writes other text than JSON.stringify for 246. zod 4.6.7, ajv 8.20.0, ajv-formats 3.0.1, typebox 1.4.4, fast-json-stringify 7.3.1.

| Task | Input | haus | JSON | JSON MB/s | haus MB/s | haus vs JSON |
|---|---|---|---|---:|---:|---:|
| typed (parse + check) | corpus | haus parseAll + decode | JSON.parse | 461.6 | 70.7 | 6.4× slower |
| typed (parse + check) | corpus | haus parseAll + decode | JSON.parse + Zod | 113.7 | 70.7 | 1.57× slower |
| typed (parse + check) | corpus | haus parseAll + decode | JSON.parse + Ajv | 237.0 | 70.7 | 3.3× slower |
| typed (parse + check) | corpus | haus parseAll + decode | JSON.parse + TypeBox | 224.9 | 70.7 | 3.1× slower |
| typed (parse + check) | per doc | haus parse + decode (h.parse) | JSON.parse | 525.4 | 121.3 | 4.2× slower |
| typed (parse + check) | per doc | haus parse + decode (h.parse) | JSON.parse + Zod | 138.6 | 121.3 | 1.11× slower |
| typed (parse + check) | per doc | haus parse + decode (h.parse) | JSON.parse + Ajv | 317.2 | 121.3 | 2.5× slower |
| typed (parse + check) | per doc | haus parse + decode (h.parse) | JSON.parse + TypeBox | 254.2 | 121.3 | 2.0× slower |
| typed write | corpus | haus h.stringify minimised (typed) | JSON.stringify | 484.8 | 195.5 | 2.3× slower |
| typed write | corpus | haus h.stringify minimised (typed) | fast-json-stringify | 165.2 | 195.5 | 1.21× faster |
| typed write | per doc | haus h.stringify minimised (typed) | JSON.stringify | 1024.8 | 229.0 | 4.2× slower |
| typed write | per doc | haus h.stringify minimised (typed) | fast-json-stringify | 307.2 | 229.0 | 1.31× slower |

### Rust

AMD EPYC-Milan Processor (4 cores, 15 GB), linux 6.8.0-155-generic x64, rustc 1.99.0 (b940084d7 2026-09-28). criterion 0.8.2, 3000 ms per task after 1000 ms warm-up.
p75 and p99 are over criterion's samples (each the mean of a batch of calls). serde_json's `Value` wrote 0 documents back as another document (numbers in another spelling; it also sorts members, which isn't counted).

| Task | Input | Implementation | MB/s | µs / doc | ops/s | mean ms | p75 ms | p99 ms | vs JSON |
|---|---|---|---:|---:|---:|---:|---:|---:|---|
| parse | corpus | serde_json::from_str (Value) | 299.0 | 5.12 | 367.4 | 2.722 | 2.728 | 2.771 | baseline |
| parse | corpus | haus::parse | 282.2 | 5.28 | 356.0 | 2.809 | 2.808 | 3.024 | ≈ equal |
| parse | per doc | serde_json::from_str (Value) | 313.9 | 4.87 | 385.9 | 2.591 | 2.586 | 2.850 | baseline |
| parse | per doc | haus::parse | 273.3 | 5.44 | 345.3 | 2.896 | 2.898 | 3.126 | 1.12× slower |
| typed | corpus | haus::parse + Schema::decode | 184.9 | 8.06 | 233.3 | 4.286 | 4.282 | 4.643 | 1.57× slower |
| typed | per doc | haus::parse + Schema::decode | 174.3 | 8.53 | 220.3 | 4.540 | 4.552 | 4.571 | 1.75× slower |
| write | corpus | serde_json::to_string | 1425.7 | 1.07 | 1751.8 | 0.571 | 0.574 | 0.622 | baseline |
| write | corpus | haus::to_string_minimised (stream) | 1088.5 | 1.37 | 1373.3 | 0.728 | 0.742 | 0.808 | 1.28× slower |
| write | per doc | serde_json::to_string | 1154.2 | 1.32 | 1419.2 | 0.705 | 0.701 | 0.866 | baseline |
| write | per doc | haus::to_string_minimised | 1157.2 | 1.29 | 1461.9 | 0.684 | 0.689 | 0.715 | ≈ equal |
| write | per doc | haus::to_string (compact) | 1164.5 | 1.34 | 1405.5 | 0.711 | 0.721 | 0.768 | ≈ equal |

### Go

AMD EPYC-Milan Processor (4 cores, 15 GB), linux 6.8.0-155-generic x64, go1.27.4, GC between tasks: yes. testing.Benchmark (b.Loop), 3000 ms per task after 1000 ms warm-up.
p75 and p99 are over the samples (each the mean of one testing.Benchmark run); allocations are testing's (-benchmem). encoding/json through `any` wrote 6 documents back as another document (numbers as float64; it also sorts members, which isn't counted).

| Task | Input | Implementation | MB/s | µs / doc | ops/s | mean ms | p75 ms | p99 ms | allocs / doc | KB allocated / doc | vs JSON |
|---|---|---|---:|---:|---:|---:|---:|---:|---:|---:|---|
| parse | corpus | encoding/json Unmarshal into any | 123.0 | 12.44 | 151.1 | 6.619 | 6.642 | 6.908 | 116 | 5.7 | baseline |
| parse | corpus | goccy/go-json Unmarshal into any | 390.5 | 3.92 | 479.8 | 2.084 | 2.112 | 2.188 | 95 | 4.4 | 3.2× faster |
| parse | corpus | haus.ParseAll | 366.4 | 4.07 | 462.3 | 2.163 | 2.187 | 2.242 | 44 | 3.9 | 3.1× faster |
| parse | per doc | encoding/json Unmarshal into any | 116.7 | 13.10 | 143.4 | 6.971 | 7.051 | 7.137 | 117 | 5.7 | baseline |
| parse | per doc | goccy/go-json Unmarshal into any | 388.2 | 3.94 | 477.3 | 2.095 | 2.122 | 2.197 | 96 | 4.4 | 3.3× faster |
| parse | per doc | haus.Parse | 325.6 | 4.57 | 411.3 | 2.431 | 2.456 | 2.526 | 47 | 4.0 | 2.9× faster |
| typed | corpus | haus.ParseAll + Type.Decode | 248.3 | 6.00 | 313.2 | 3.192 | 3.238 | 3.309 | 47 | 4.1 | 2.1× faster |
| typed | per doc | encoding/json Unmarshal into the Go types | 191.5 | 7.98 | 235.5 | 4.247 | 4.388 | 4.639 | 37 | 2.4 | 1.64× faster |
| typed | per doc | goccy/go-json Unmarshal into the Go types | 437.0 | 3.50 | 537.3 | 1.861 | 1.895 | 1.986 | 42 | 2.9 | 3.7× faster |
| typed | per doc | haus Type.Parse (haus.Parse + Type.Decode) | 228.3 | 6.52 | 288.4 | 3.467 | 3.506 | 3.691 | 50 | 4.2 | 2.0× faster |
| write | corpus | encoding/json Marshal of any | 290.7 | 5.26 | 357.1 | 2.801 | 2.796 | 3.049 | 1 | 1.7 | baseline |
| write | corpus | goccy/go-json Marshal of any | 505.2 | 3.03 | 620.4 | 1.612 | 1.617 | 1.794 | 0 | 1.6 | 1.74× faster |
| write | corpus | haus.FormatValues (minimised, a stream) | 1039.5 | 1.43 | 1311.5 | 0.763 | 0.770 | 0.835 | 0 | 1.5 | 3.7× faster |
| write | per doc | encoding/json Marshal of any | 209.7 | 7.30 | 257.7 | 3.881 | 3.946 | 4.019 | 21 | 4.3 | baseline |
| write | per doc | goccy/go-json Marshal of any | 464.8 | 3.29 | 571.2 | 1.751 | 1.768 | 1.835 | 1 | 1.6 | 2.2× faster |
| write | per doc | encoding/json Marshal of the Go types | 311.6 | 4.71 | 399.2 | 2.505 | 2.538 | 2.638 | 5 | 3.8 | 1.55× faster |
| write | per doc | goccy/go-json Marshal of the Go types | 710.8 | 2.06 | 910.7 | 1.098 | 1.115 | 1.199 | 1 | 1.5 | 3.5× faster |
| write | per doc | haus.FormatValue (minimised) | 898.5 | 1.66 | 1134.3 | 0.882 | 0.889 | 0.932 | 1 | 1.5 | 4.4× faster |
| write | per doc | haus.FormatValue (compact) | 915.3 | 1.70 | 1104.0 | 0.906 | 0.910 | 0.954 | 1 | 1.6 | 4.3× faster |
| write | per doc | haus Type.Format minimised (typed: Type.Encode + FormatValue in one pass) | 535.9 | 2.67 | 702.7 | 1.423 | 1.429 | 1.498 | 2 | 1.5 | 2.7× faster |

haus typed against JSON with the same schema (Go): the Go types (decoded and encoded by encoding/json and by goccy/go-json) are generated from the JSON Schema convert derives from the haus schema (`corpus/<source>.schema.json`). Before timing, every baseline accepted every document and rejected 0 of 5 mutated (enum), 5 of 5 mutated (format), 0 of 5 mutated (missing), 5 of 5 mutated (type); the typed haus write writes other text than the document (members in the schema's order, members it doesn't list dropped) for 35 documents, encoding/json's write of the Go types other text than the document for 244; the typed JSON round trip (decode into the Go types, encode) gives the members the schema lists with the same values, but encoding/json rounds numbers in 0, respells date-times in 4 and drops optional members that are null in 54 documents; goccy/go-json rounds numbers in 0, respells date-times in 4 and drops optional members that are null in 54 documents. encoding/json go1.27.4, goccy/go-json v0.12.0.

| Task | Input | haus | JSON | JSON MB/s | haus MB/s | haus vs JSON |
|---|---|---|---|---:|---:|---:|
| typed (parse + check) | corpus | haus.ParseAll + Type.Decode | encoding/json Unmarshal into any | 123.0 | 248.3 | 2.1× faster |
| typed (parse + check) | corpus | haus.ParseAll + Type.Decode | goccy/go-json Unmarshal into any | 390.5 | 248.3 | 1.53× slower |
| typed (parse + check) | per doc | haus Type.Parse (haus.Parse + Type.Decode) | encoding/json Unmarshal into any | 116.7 | 228.3 | 2.0× faster |
| typed (parse + check) | per doc | haus Type.Parse (haus.Parse + Type.Decode) | goccy/go-json Unmarshal into any | 388.2 | 228.3 | 1.65× slower |
| typed (parse + check) | per doc | haus Type.Parse (haus.Parse + Type.Decode) | encoding/json Unmarshal into the Go types | 191.5 | 228.3 | 1.22× faster |
| typed (parse + check) | per doc | haus Type.Parse (haus.Parse + Type.Decode) | goccy/go-json Unmarshal into the Go types | 437.0 | 228.3 | 1.86× slower |

### Python

AMD EPYC-Milan Processor (4 cores, 15 GB), linux 6.8.0-155-generic x64, CPython 3.14.10, GC between tasks: yes. time.perf_counter_ns (equal batches), 3000 ms per task after 500 ms warm-up.
p75 and p99 are over the samples (each the mean of a batch of calls). The Python binding has no compact or minimised writer yet: haus's write is `haus.canonical` (minimised, keys sorted). json.loads → json.dumps wrote 0 documents back as another document (numbers as float).

| Task | Input | Implementation | MB/s | µs / doc | ops/s | mean ms | p75 ms | p99 ms | vs JSON |
|---|---|---|---:|---:|---:|---:|---:|---:|---|
| parse | corpus | json.loads | 182.3 | 8.39 | 224.0 | 4.465 | 4.240 | 5.600 | baseline |
| parse | corpus | orjson.loads | 375.1 | 4.08 | 460.9 | 2.170 | 2.587 | 2.820 | 2.1× faster |
| parse | corpus | haus.parse_all | 128.8 | 11.57 | 162.5 | 6.154 | 6.150 | 7.839 | 1.38× slower |
| parse | per doc | json.loads | 199.8 | 7.65 | 245.6 | 4.071 | 3.779 | 5.435 | baseline |
| parse | per doc | orjson.loads | 348.1 | 4.39 | 428.0 | 2.337 | 2.848 | 3.184 | 1.74× faster |
| parse | per doc | haus.parse | 97.2 | 15.30 | 122.8 | 8.142 | 9.768 | 10.200 | 2.00× slower |
| typed | corpus | haus.parse_all + SchemaType.decode | 57.3 | 26.01 | 72.3 | 13.838 | 14.589 | 18.472 | 3.1× slower |
| typed | per doc | SchemaType.parse | 80.7 | 18.43 | 102.0 | 9.803 | 9.663 | 12.904 | 2.4× slower |
| typed | per doc | pydantic TypeAdapter.validate_json (strict) | 131.5 | 11.62 | 161.7 | 6.182 | 7.055 | 7.778 | 1.52× slower |
| typed | per doc | msgspec.json.Decoder(type).decode | 433.2 | 3.53 | 532.7 | 1.877 | 1.756 | 2.731 | 2.2× faster |
| write | corpus | json.dumps | 298.1 | 5.13 | 366.3 | 2.730 | 2.733 | 2.820 | baseline |
| write | corpus | orjson.dumps | 2523.2 | 0.61 | 3100.4 | 0.323 | 0.324 | 0.335 | 8.5× faster |
| write | corpus | haus.canonical (each, a stream) | 302.1 | 4.93 | 381.1 | 2.624 | 2.668 | 2.749 | ≈ equal |
| write | per doc | json.dumps | 216.8 | 7.05 | 266.5 | 3.752 | 3.789 | 3.839 | baseline |
| write | per doc | orjson.dumps | 2154.1 | 0.71 | 2648.6 | 0.378 | 0.380 | 0.382 | 9.9× faster |
| write | per doc | haus.canonical | 344.3 | 4.32 | 435.0 | 2.299 | 2.307 | 2.432 | 1.63× faster |
| write | per doc | SchemaType.canonical (typed) | 29.4 | 48.71 | 38.6 | 25.915 | 26.047 | 26.565 | 6.9× slower |
| write | per doc | pydantic TypeAdapter.dump_json (typed) | 342.2 | 4.30 | 437.4 | 2.286 | 2.299 | 2.325 | 1.64× faster |
| write | per doc | msgspec.json.Encoder.encode (typed) | 1180.8 | 1.25 | 1509.1 | 0.663 | 0.663 | 0.670 | 5.7× faster |

haus typed against JSON with the same schema (Python): the validators and the writer are built from the JSON Schema convert derives from the haus schema (`corpus/<source>.schema.json`). Before timing, every validator accepted every document and rejected 5 mutated (type), 5 mutated (missing), 5 mutated (enum), 5 mutated (format); the typed haus write writes other text than the document (members in the schema's order, members it doesn't list dropped) for 35 documents, pydantic or msgspec writes other text than the document for 190. orjson 3.13.0, pydantic 2.14.3, msgspec 0.22.0.

| Task | Input | haus | JSON | JSON MB/s | haus MB/s | haus vs JSON |
|---|---|---|---|---:|---:|---:|
| typed (parse + check) | corpus | haus.parse_all + SchemaType.decode | json.loads | 182.3 | 57.3 | 3.1× slower |
| typed (parse + check) | corpus | haus.parse_all + SchemaType.decode | orjson.loads | 375.1 | 57.3 | 6.4× slower |
| typed (parse + check) | per doc | SchemaType.parse | json.loads | 199.8 | 80.7 | 2.4× slower |
| typed (parse + check) | per doc | SchemaType.parse | orjson.loads | 348.1 | 80.7 | 4.2× slower |
| typed (parse + check) | per doc | SchemaType.parse | pydantic TypeAdapter.validate_json (strict) | 131.5 | 80.7 | 1.59× slower |
| typed (parse + check) | per doc | SchemaType.parse | msgspec.json.Decoder(type).decode | 433.2 | 80.7 | 5.2× slower |
| typed write | per doc | SchemaType.canonical (typed) | json.dumps | 216.8 | 29.4 | 6.9× slower |
| typed write | per doc | SchemaType.canonical (typed) | orjson.dumps | 2154.1 | 29.4 | 68.6× slower |
| typed write | per doc | SchemaType.canonical (typed) | pydantic TypeAdapter.dump_json (typed) | 342.2 | 29.4 | 11.3× slower |
| typed write | per doc | SchemaType.canonical (typed) | msgspec.json.Encoder.encode (typed) | 1180.8 | 29.4 | 39.1× slower |

### JVM

AMD EPYC-Milan Processor (4 cores, 15 GB), linux 6.8.0-155-generic x64, java 25.0.5.1+2-LTS (OpenJDK 64-Bit Server VM, Eclipse Adoptium), GC between tasks: yes. JMH 1.37 (average time; 1 round, a fork per task and round), 3000 ms per task after 2000 ms warm-up.
p75 and p99 are over the samples (each the mean of one JMH iteration, of every round); bytes allocated are JMH's gc profiler's (gc.alloc.rate.norm), the number of allocations isn't counted. Jackson's `JsonNode` tree wrote 0 documents back as another document (floating-point numbers as double).

| Task | Input | Implementation | MB/s | µs / doc | ops/s | mean ms | p75 ms | p99 ms | KB allocated / doc | vs JSON |
|---|---|---|---:|---:|---:|---:|---:|---:|---:|---|
| parse | corpus | ObjectMapper.readTree (JsonNode) | 554.2 | 2.76 | 681.0 | 1.469 | 1.478 | 1.522 | 4.6 | baseline |
| parse | corpus | Haus.parseAll | 489.8 | 3.04 | 617.9 | 1.618 | 1.635 | 1.665 | 4.6 | 1.10× slower |
| parse | per doc | ObjectMapper.readTree (JsonNode) | 533.0 | 2.87 | 655.4 | 1.526 | 1.541 | 1.606 | 5.4 | baseline |
| parse | per doc | Haus.parse | 449.4 | 3.31 | 567.7 | 1.761 | 1.780 | 1.878 | 6.7 | 1.15× slower |
| typed | corpus | Haus.parseAll + SchemaType.decode | 310.7 | 4.79 | 392.0 | 2.551 | 2.559 | 2.615 | 6.2 | 1.74× slower |
| typed | per doc | Haus.parse + SchemaType.decode | 304.3 | 4.89 | 384.5 | 2.601 | 2.614 | 2.715 | 8.3 | 1.70× slower |
| write | corpus | ObjectMapper.writeValueAsString | 561.8 | 2.72 | 690.3 | 1.449 | 1.445 | 1.497 | 10.4 | baseline |
| write | corpus | Haus.writeAll (minimised, a stream) | 793.8 | 1.88 | 1001.5 | 0.998 | 1.004 | 1.022 | 10.9 | 1.45× faster |
| write | per doc | ObjectMapper.writeValueAsString | 637.0 | 2.40 | 783.2 | 1.277 | 1.281 | 1.341 | 2.9 | baseline |
| write | per doc | Haus.write (minimised) | 922.0 | 1.61 | 1164.1 | 0.859 | 0.862 | 0.874 | 6.1 | 1.49× faster |
| write | per doc | Haus.write (compact) | 878.9 | 1.77 | 1060.1 | 0.943 | 0.957 | 0.968 | 6.3 | 1.35× faster |
| write | per doc | SchemaType.encode + Haus.write (minimised) (typed) | 496.1 | 2.89 | 650.6 | 1.537 | 1.549 | 1.581 | 4.4 | 1.20× slower |
| write | per doc | ObjectMapper.writeValueAsString (members sorted) | 402.9 | 3.79 | 495.4 | 2.018 | 2.040 | 2.082 | 4.5 | 1.58× slower |
| write | per doc | Haus.canonical | 568.0 | 2.62 | 717.6 | 1.394 | 1.441 | 1.517 | 6.7 | 1.09× slower |

### Zig

unknown (4 cores, 0 GB), linux 6.8.0-155-generic x64, zig 0.17.1 (fast). own timer (std.Io awake clock): warm-up, then equal batches, 3000 ms per task after 1000 ms warm-up.
p75 and p99 are over the samples (each the mean of a batch of calls). gh-archive is not measured (personal data). std.json's `Value` wrote 6 documents back as another document (numbers as i64 or f64).

| Task | Input | Implementation | MB/s | µs / doc | ops/s | mean ms | p75 ms | p99 ms | vs JSON |
|---|---|---|---:|---:|---:|---:|---:|---:|---|
| parse | corpus | std.json.parseFromSlice (Value) | 161.7 | 9.46 | 198.6 | 5.034 | 5.060 | 5.251 | baseline |
| parse | corpus | haus.parseAll | 376.0 | 3.96 | 474.4 | 2.108 | 2.115 | 2.241 | 2.4× faster |
| parse | per doc | std.json.parseFromSlice (Value) | 244.1 | 6.26 | 300.1 | 3.332 | 3.326 | 3.523 | baseline |
| parse | per doc | haus.parse | 586.2 | 2.54 | 740.6 | 1.350 | 1.349 | 1.433 | 2.5× faster |
| typed | corpus | haus.parseAll + decoding.decode | 208.7 | 7.14 | 263.3 | 3.798 | 3.810 | 4.113 | 1.33× faster |
| typed | per doc | decoding.decodeText (parse + decode) | 343.7 | 4.33 | 434.2 | 2.303 | 2.303 | 2.504 | 1.45× faster |
| write | corpus | std.json.Stringify.valueAlloc | 448.2 | 3.41 | 550.8 | 1.816 | 1.850 | 1.956 | baseline |
| write | corpus | haus.stringifyAll minimised (stream) | 631.2 | 2.36 | 796.3 | 1.256 | 1.256 | 1.393 | 1.45× faster |
| write | per doc | std.json.Stringify.valueAlloc | 515.1 | 2.97 | 633.4 | 1.579 | 1.618 | 1.657 | baseline |
| write | per doc | haus.stringify minimised | 836.1 | 1.78 | 1056.3 | 0.947 | 0.951 | 0.956 | 1.67× faster |
| write | per doc | haus.stringify compact | 857.8 | 1.82 | 1035.3 | 0.966 | 0.964 | 1.046 | 1.63× faster |
| write | per doc | decoding.encode + haus.stringify minimised (typed) | 289.4 | 4.95 | 379.8 | 2.633 | 2.634 | 2.930 | 1.67× slower |

### Swift

AMD EPYC-Milan Processor (4 cores, 15 GB), linux 6.8.0-155-generic x64, swift 6.4.2 (release), swift-foundation. own timer (ContinuousClock): warm-up, then equal batches, 3000 ms per task after 1000 ms warm-up.
p75 and p99 are over the samples (each the mean of a batch of calls). gh-archive is not measured (personal data). The rows with the Swift types (haus's Codable support, JSONDecoder, JSONEncoder) are to be compared with each other: "vs JSON" is against JSONSerialization. JSONSerialization wrote 6 documents back as another document (floating-point numbers as Double).

| Task | Input | Implementation | MB/s | µs / doc | ops/s | mean ms | p75 ms | p99 ms | vs JSON |
|---|---|---|---:|---:|---:|---:|---:|---:|---|
| parse | corpus | JSONSerialization.jsonObject | 94.0 | 16.27 | 115.5 | 8.656 | 8.902 | 9.254 | baseline |
| parse | corpus | parseAll | 158.0 | 9.43 | 199.4 | 5.016 | 5.038 | 5.544 | 1.73× faster |
| parse | per doc | JSONSerialization.jsonObject | 43.6 | 35.08 | 53.6 | 18.663 | 18.846 | 19.929 | baseline |
| parse | per doc | parse | 166.2 | 8.95 | 210.0 | 4.762 | 4.762 | 5.084 | 3.9× faster |
| typed | corpus | parseAll + SchemaType.decode | 95.3 | 15.63 | 120.3 | 8.315 | 8.346 | 9.044 | ≈ equal |
| typed | per doc | parse + SchemaType.decode | 95.7 | 15.55 | 120.9 | 8.272 | 8.291 | 8.783 | 2.3× faster |
| typed | per doc | JSONDecoder into the Swift types | 56.0 | 27.28 | 68.9 | 14.513 | 14.647 | 15.831 | 1.29× faster |
| typed | per doc | parse + SchemaType.decode into the Swift types | 49.3 | 30.19 | 62.3 | 16.063 | 16.210 | 17.205 | 1.16× faster |
| write | corpus | JSONSerialization.data | 11.8 | 129.54 | 14.5 | 68.918 | 70.269 | 79.188 | baseline |
| write | corpus | stringifyAll minimised (stream) | 374.9 | 3.97 | 473.0 | 2.114 | 2.123 | 2.240 | 32.6× faster |
| write | per doc | JSONSerialization.data | 11.3 | 134.75 | 13.9 | 71.685 | 71.620 | 81.230 | baseline |
| write | per doc | stringify minimised | 398.4 | 3.73 | 503.3 | 1.987 | 1.986 | 2.101 | 36.1× faster |
| write | per doc | stringify compact | 370.0 | 4.21 | 446.3 | 2.241 | 2.252 | 2.504 | 32.0× faster |
| write | per doc | SchemaType.encode + stringify minimised (typed) | 153.2 | 9.36 | 200.9 | 4.977 | 4.959 | 5.699 | 14.4× faster |
| write | per doc | JSONEncoder of the Swift types (typed) | 59.0 | 24.79 | 75.8 | 13.187 | 13.350 | 13.934 | 5.4× faster |
| write | per doc | SchemaType.encode of the Swift types + stringify minimised (typed) | 57.0 | 25.10 | 74.9 | 13.351 | 13.644 | 13.967 | 5.4× faster |

### OCaml

AMD EPYC-Milan Processor (4 cores, 15 GB), linux 6.8.0-155-generic x64, ocaml 5.4.0 (ocamlopt), GC between tasks: yes. own timer (Unix.gettimeofday): warm-up, then equal batches, 3000 ms per task after 1000 ms warm-up.
p75 and p99 are over the samples (each the mean of a batch of calls). gh-archive is not measured (personal data). Yojson wrote 2 documents back as another document (floating-point numbers as float).

| Task | Input | Implementation | MB/s | µs / doc | ops/s | mean ms | p75 ms | p99 ms | vs JSON |
|---|---|---|---:|---:|---:|---:|---:|---:|---|
| parse | corpus | Yojson.Safe.from_string | 136.0 | 11.25 | 167.1 | 5.986 | 6.053 | 6.506 | baseline |
| parse | corpus | Parser.parse_all | 176.9 | 8.42 | 223.2 | 4.481 | 4.502 | 4.734 | 1.34× faster |
| parse | per doc | Yojson.Safe.from_string | 170.8 | 8.95 | 210.1 | 4.761 | 4.790 | 5.007 | baseline |
| parse | per doc | Parser.parse | 290.0 | 5.13 | 366.4 | 2.729 | 2.746 | 2.910 | 1.74× faster |
| typed | corpus | Parser.parse_all + Decode.decode_value | 126.0 | 11.82 | 159.0 | 6.289 | 6.376 | 6.632 | 1.05× slower |
| typed | per doc | Parser.parse + Decode.decode_value | 193.3 | 7.70 | 244.2 | 4.095 | 4.119 | 4.271 | 1.16× faster |
| write | corpus | Yojson.Safe.to_string | 319.4 | 4.79 | 392.5 | 2.548 | 2.563 | 2.821 | baseline |
| write | corpus | Layout.write_all minimised (stream) | 449.1 | 3.32 | 566.6 | 1.765 | 1.780 | 1.892 | 1.44× faster |
| write | per doc | Yojson.Safe.to_string | 304.5 | 5.02 | 374.4 | 2.671 | 2.695 | 2.932 | baseline |
| write | per doc | Layout.write minimised | 576.5 | 2.58 | 728.4 | 1.373 | 1.384 | 1.491 | 1.95× faster |
| write | per doc | Layout.write compact | 447.9 | 3.48 | 540.6 | 1.850 | 1.874 | 1.939 | 1.44× faster |
| write | per doc | Decode.encode + Layout.write minimised (typed) | 213.1 | 6.72 | 279.7 | 3.575 | 3.587 | 3.681 | 1.34× slower |

### Roc

AMD EPYC-Milan Processor (4 cores, 15 GB), linux 6.8.0-155-generic x64, roc 0.1.0 (speed). own timer (basic-cli's Monotonic): warm-up, then equal batches, 3000 ms per task after 1000 ms warm-up.
p75 and p99 are over the samples (each the mean of a batch of calls). gh-archive is not measured (personal data); a source whose schema `haus-gen roc` refuses has no typed tasks. No JSON to compare with: Roc's `Json` only reads JSON into a program's own types.

| Task | Input | Implementation | MB/s | µs / doc | ops/s | mean ms | p75 ms | p99 ms | vs JSON |
|---|---|---|---:|---:|---:|---:|---:|---:|---:|
| parse | corpus | Value.parse_all | 93.6 | 15.92 | 118.0 | 8.472 | 8.465 | 9.065 |  |
| parse | per doc | Value.parse | 95.3 | 15.61 | 120.4 | 8.303 | 8.342 | 8.836 |  |
| write | corpus | Encode.stream_minimised | 69.2 | 21.53 | 87.3 | 11.456 | 11.591 | 12.126 |  |
| write | per doc | Encode.minimised | 68.1 | 21.85 | 86.0 | 11.622 | 11.659 | 12.479 |  |
| write | per doc | Encode.to_str (compact) | 70.4 | 22.13 | 85.0 | 11.771 | 11.801 | 13.153 |  |

### Blood

AMD EPYC-Milan Processor (4 cores, 15 GB), linux 6.8.0-155-generic x64, blood 0.0.23 (release). own timer (std.sys.Clock.now): warm-up, then equal batches, 1500 ms per task after 500 ms warm-up.
p75 and p99 are over the samples (each the mean of a batch of calls). gh-archive is not measured (personal data). std.json's `Value` wrote 0 documents back as another text (it keeps numbers as they are written).

| Task | Input | Implementation | MB/s | µs / doc | ops/s | mean ms | p75 ms | p99 ms | vs JSON |
|---|---|---|---:|---:|---:|---:|---:|---:|---|
| parse | corpus | std.json.decode (Value) | 577.9 | 2.65 | 710.1 | 1.408 | 1.411 | 1.422 | baseline |
| parse | corpus | haus.parse_all | 373.2 | 3.99 | 470.9 | 2.124 | 2.130 | 2.137 | 1.51× slower |
| parse | per doc | std.json.decode (Value) | 1156.4 | 1.32 | 1421.9 | 0.703 | 0.708 | 0.722 | baseline |
| parse | per doc | haus.parse | 507.7 | 2.93 | 641.5 | 1.559 | 1.562 | 1.570 | 2.2× slower |
| typed | corpus | haus.parse_all + decode_value_with | 191.2 | 7.79 | 241.3 | 4.145 | 4.138 | 4.944 | 2.9× slower |
| typed | per doc | haus.parse + decode_value_with | 224.7 | 6.62 | 283.9 | 3.523 | 3.526 | 3.579 | 5.0× slower |
| write | corpus | std.json.encode | 2285.1 | 0.67 | 2807.8 | 0.356 | 0.356 | 0.421 | baseline |
| write | corpus | haus.stringify_all minimised (stream) | 1337.6 | 1.11 | 1687.7 | 0.593 | 0.595 | 0.602 | 1.66× slower |
| write | per doc | std.json.encode | 2068.0 | 0.74 | 2542.8 | 0.393 | 0.394 | 0.446 | baseline |
| write | per doc | haus.stringify minimised | 1149.7 | 1.29 | 1452.4 | 0.689 | 0.701 | 0.723 | 1.75× slower |
| write | per doc | haus.stringify compact | 1179.7 | 1.32 | 1423.8 | 0.702 | 0.698 | 0.808 | 1.79× slower |
| write | per doc | haus.encode_decoded + stringify minimised (typed) | 413.8 | 3.46 | 543.1 | 1.841 | 1.847 | 1.863 | 4.7× slower |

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

Each language's own benchmark, on the same documents (the files convert exports to `corpus/`): parse (text → the binding's generic value), typed (parse and decode with the document's schema; in TypeScript also JSON.parse + a validator of the same schema, in Go also encoding/json and goccy/go-json into Go types generated from it, in Python pydantic and msgspec models of it), write (value → text; in TypeScript also typed: fast-json-stringify, h.stringify; in Go typed: the Go types, Type.Format; in Python typed: pydantic, msgspec, SchemaType.canonical; on the JVM typed: SchemaType.encode + Haus.write, and the canonical form beside Jackson writing members sorted; in Zig, Swift, OCaml and Roc typed: the decoded value encoded and written). MB/s is against each format's own bytes; "vs JSON" says how much faster or slower haus is than the language's plain JSON task of the same input (its parse for parse and typed, its write for write: JSON.parse and JSON.stringify, serde_json, encoding/json into and from `any`, json.loads and json.dumps, Jackson, std.json into and from `std.json.Value`, JSONSerialization, Yojson.Safe; Roc has none), "≈ equal" within 5%.

haus in each language (MB/s of haus text; faster or slower than the language's JSON task of the same input):

| Task | Input | TypeScript MB/s | TypeScript vs JSON | Rust MB/s | Rust vs JSON | Go MB/s | Go vs JSON | Python MB/s | Python vs JSON | JVM MB/s | JVM vs JSON | Zig MB/s | Zig vs JSON | Swift MB/s | Swift vs JSON | OCaml MB/s | OCaml vs JSON | Roc MB/s | Roc vs JSON | Blood MB/s | Blood vs JSON |
|---|---|---:|---:|---:|---|---:|---:|---:|---:|---:|---:|---:|---:|---:|---|---:|---:|---:|---:|---:|---:|
| parse | corpus | 69.7 | 3.0× slower | 118.1 | ≈ equal | 187.7 | 3.9× faster | 52.2 | 1.63× slower | 379.7 | 1.40× faster | 202.2 | 2.5× faster | 75.1 | 2.1× faster | 156.4 | 2.1× faster | 44.7 |  | 181.6 | 1.36× slower |
| parse | per doc | 70.4 | 2.8× slower | 142.5 | 1.18× slower | 167.7 | 3.7× faster | 33.0 | 2.0× slower | 394.3 | 1.31× faster | 411.8 | 2.7× faster | 88.1 | 6.1× faster | 214.3 | 2.6× faster | 44.9 |  | 268.1 | 2.1× slower |
| typed | corpus | 43.0 | 4.8× slower | 74.6 | 1.63× slower | 123.7 | 2.6× faster | 26.9 | 3.2× slower | 222.1 | 1.23× slower | 98.5 | 1.21× faster | 35.9 | ≈ equal | 86.4 | 1.16× faster | 18.7 |  | 100.9 | 2.5× slower |
| typed | per doc | 65.9 | 3.0× slower | 81.7 | 2.1× slower | 106.2 | 2.4× faster | 50.6 | 1.33× slower | 224.1 | 1.34× slower | 220.1 | 1.43× faster | 36.9 | 2.5× faster | 126.4 | 1.54× faster | 18.6 |  | 121.8 | 4.6× slower |
| write minimised | corpus | 141.3 | 4.8× slower | 713.6 | 1.17× slower | 737.0 | 4.3× faster |  |  | 613.0 | 1.40× faster | 405.6 | 1.23× faster | 177.1 | 32.0× faster | 344.8 | 1.40× faster | 43.6 |  | 651.4 | 1.53× slower |
| write minimised | per doc | 191.7 | 2.8× slower | 789.7 | 1.05× faster | 546.8 | 4.5× faster |  |  | 573.7 | 1.22× faster | 618.5 | 1.37× faster | 165.8 | 36.5× faster | 417.0 | 1.31× faster | 43.3 |  | 636.1 | 1.56× slower |
| write compact | per doc | 212.2 | 2.9× slower | 886.0 | ≈ equal | 609.1 | 4.4× faster |  |  | 587.6 | 1.09× faster | 647.5 | 1.26× faster | 171.2 | 33.1× faster | 397.4 | 1.10× faster | 47.4 |  | 693.6 | 1.63× slower |
| write canonical | corpus |  |  |  |  |  |  | 180.7 | 1.24× faster |  |  |  |  |  |  |  |  |  |  |  |  |
| write canonical | per doc |  |  |  |  |  |  | 180.5 | 2.2× faster | 584.5 | 1.24× faster |  |  |  |  |  |  |  |  |  |  |

### TypeScript

AMD EPYC-Milan Processor (4 cores, 15 GB), linux 6.8.0-155-generic x64, node 26.13.1, GC between tasks: yes. tinybench 6.2.3, 2000 ms per task after 500 ms warm-up.
JSON.parse → JSON.stringify changed the text of 0 documents (numbers a JS number can't hold exactly).

| Task | Input | Implementation | MB/s | µs / doc | ops/s | mean ms | p75 ms | p99 ms | vs JSON |
|---|---|---|---:|---:|---:|---:|---:|---:|---|
| parse | corpus | JSON.parse | 234.4 | 1.68 | 2511.2 | 0.402 | 0.401 | 0.511 | baseline |
| parse | corpus | haus parseAll | 69.7 | 5.00 | 1162.4 | 1.195 | 0.820 | 8.688 | 3.0× slower |
| parse | per doc | JSON.parse | 226.7 | 1.74 | 2424.2 | 0.415 | 0.416 | 0.571 | baseline |
| parse | per doc | haus parse | 70.4 | 4.92 | 1120.9 | 1.177 | 0.845 | 6.361 | 2.8× slower |
| typed | corpus | JSON.parse + Zod | 42.6 | 9.25 | 456.4 | 2.210 | 2.189 | 3.194 | 5.5× slower |
| typed | corpus | JSON.parse + Ajv | 106.3 | 3.71 | 1134.8 | 0.886 | 0.881 | 1.274 | 2.2× slower |
| typed | corpus | JSON.parse + TypeBox | 87.9 | 4.49 | 938.9 | 1.073 | 1.057 | 1.595 | 2.7× slower |
| typed | corpus | haus parseAll + decode | 43.0 | 8.10 | 637.3 | 1.936 | 1.516 | 6.958 | 4.8× slower |
| typed | per doc | JSON.parse + Zod | 43.1 | 9.13 | 460.8 | 2.182 | 2.159 | 2.949 | 5.3× slower |
| typed | per doc | JSON.parse + Ajv | 98.4 | 4.00 | 1052.1 | 0.955 | 0.945 | 1.312 | 2.3× slower |
| typed | per doc | JSON.parse + TypeBox | 82.7 | 4.76 | 885.1 | 1.137 | 1.118 | 1.611 | 2.7× slower |
| typed | per doc | haus parse + decode (h.parse) | 65.9 | 5.26 | 1012.1 | 1.257 | 0.947 | 6.430 | 3.0× slower |
| write | corpus | JSON.stringify | 762.1 | 0.52 | 8173.1 | 0.124 | 0.124 | 0.161 | baseline |
| write | corpus | fast-json-stringify | 80.4 | 4.90 | 869.5 | 1.170 | 1.132 | 2.107 | 9.5× slower |
| write | corpus | haus format minimised | 141.3 | 2.47 | 1790.2 | 0.590 | 0.549 | 1.493 | 4.8× slower |
| write | corpus | haus h.stringify minimised (typed) | 171.5 | 2.03 | 2099.5 | 0.485 | 0.472 | 0.847 | 3.9× slower |
| write | per doc | JSON.stringify | 611.4 | 0.64 | 6565.5 | 0.154 | 0.155 | 0.182 | baseline |
| write | per doc | fast-json-stringify | 81.6 | 4.81 | 876.3 | 1.151 | 1.131 | 1.890 | 7.5× slower |
| write | per doc | haus stringify minimised | 191.7 | 1.81 | 2357.5 | 0.432 | 0.422 | 0.718 | 2.8× slower |
| write | per doc | haus h.stringify minimised (typed) | 170.2 | 2.03 | 2083.7 | 0.486 | 0.478 | 0.747 | 3.2× slower |
| write | per doc | haus stringify compact | 212.2 | 1.86 | 2288.9 | 0.444 | 0.437 | 0.716 | 2.9× slower |

haus typed against JSON with the same schema (TypeScript): the validators and the writer are built from the JSON Schema convert derives from the haus schema (`corpus/<source>.schema.json`). Before timing, every validator accepted every document and rejected 5 mutated (type), 5 mutated (missing), 0 mutated (enum), 0 mutated (format); the typed haus write writes other text than the document (members in the schema's order, members it doesn't list dropped) for 205 documents, fast-json-stringify writes other text than JSON.stringify for 229. zod 4.6.7, ajv 8.20.0, ajv-formats 3.0.1, typebox 1.4.4, fast-json-stringify 7.3.1.

| Task | Input | haus | JSON | JSON MB/s | haus MB/s | haus vs JSON |
|---|---|---|---|---:|---:|---:|
| typed (parse + check) | corpus | haus parseAll + decode | JSON.parse | 234.4 | 43.0 | 4.8× slower |
| typed (parse + check) | corpus | haus parseAll + decode | JSON.parse + Zod | 42.6 | 43.0 | 1.14× faster |
| typed (parse + check) | corpus | haus parseAll + decode | JSON.parse + Ajv | 106.3 | 43.0 | 2.2× slower |
| typed (parse + check) | corpus | haus parseAll + decode | JSON.parse + TypeBox | 87.9 | 43.0 | 1.81× slower |
| typed (parse + check) | per doc | haus parse + decode (h.parse) | JSON.parse | 226.7 | 65.9 | 3.0× slower |
| typed (parse + check) | per doc | haus parse + decode (h.parse) | JSON.parse + Zod | 43.1 | 65.9 | 1.74× faster |
| typed (parse + check) | per doc | haus parse + decode (h.parse) | JSON.parse + Ajv | 98.4 | 65.9 | 1.32× slower |
| typed (parse + check) | per doc | haus parse + decode (h.parse) | JSON.parse + TypeBox | 82.7 | 65.9 | 1.11× slower |
| typed write | corpus | haus h.stringify minimised (typed) | JSON.stringify | 762.1 | 171.5 | 3.9× slower |
| typed write | corpus | haus h.stringify minimised (typed) | fast-json-stringify | 80.4 | 171.5 | 2.4× faster |
| typed write | per doc | haus h.stringify minimised (typed) | JSON.stringify | 611.4 | 170.2 | 3.2× slower |
| typed write | per doc | haus h.stringify minimised (typed) | fast-json-stringify | 81.6 | 170.2 | 2.4× faster |

### Rust

AMD EPYC-Milan Processor (4 cores, 15 GB), linux 6.8.0-155-generic x64, rustc 1.99.0 (b940084d7 2026-09-28). criterion 0.8.2, 3000 ms per task after 1000 ms warm-up.
p75 and p99 are over criterion's samples (each the mean of a batch of calls). serde_json's `Value` wrote 0 documents back as another document (numbers in another spelling; it also sorts members, which isn't counted).

| Task | Input | Implementation | MB/s | µs / doc | ops/s | mean ms | p75 ms | p99 ms | vs JSON |
|---|---|---|---:|---:|---:|---:|---:|---:|---|
| parse | corpus | serde_json::from_str (Value) | 137.5 | 2.87 | 1458.4 | 0.686 | 0.686 | 0.761 | baseline |
| parse | corpus | haus::parse | 118.1 | 2.95 | 1417.1 | 0.706 | 0.705 | 0.745 | ≈ equal |
| parse | per doc | serde_json::from_str (Value) | 191.6 | 2.05 | 2038.2 | 0.491 | 0.494 | 0.533 | baseline |
| parse | per doc | haus::parse | 142.5 | 2.43 | 1720.1 | 0.581 | 0.583 | 0.620 | 1.18× slower |
| typed | corpus | haus::parse + Schema::decode | 74.6 | 4.68 | 894.5 | 1.118 | 1.117 | 1.159 | 1.63× slower |
| typed | per doc | haus::parse + Schema::decode | 81.7 | 4.24 | 985.7 | 1.015 | 1.013 | 1.110 | 2.1× slower |
| write | corpus | serde_json::to_string | 941.5 | 0.42 | 9989.5 | 0.100 | 0.101 | 0.111 | baseline |
| write | corpus | haus::to_string_minimised (stream) | 713.6 | 0.49 | 8562.2 | 0.117 | 0.118 | 0.129 | 1.17× slower |
| write | per doc | serde_json::to_string | 850.2 | 0.46 | 9043.5 | 0.111 | 0.112 | 0.119 | baseline |
| write | per doc | haus::to_string_minimised | 789.7 | 0.44 | 9529.3 | 0.105 | 0.106 | 0.117 | 1.05× faster |
| write | per doc | haus::to_string (compact) | 886.0 | 0.45 | 9397.4 | 0.106 | 0.106 | 0.121 | ≈ equal |

### Go

AMD EPYC-Milan Processor (4 cores, 15 GB), linux 6.8.0-155-generic x64, go1.27.4, GC between tasks: yes. testing.Benchmark (b.Loop), 3000 ms per task after 1000 ms warm-up.
p75 and p99 are over the samples (each the mean of one testing.Benchmark run); allocations are testing's (-benchmem). encoding/json through `any` wrote 0 documents back as another document (numbers as float64; it also sorts members, which isn't counted).

| Task | Input | Implementation | MB/s | µs / doc | ops/s | mean ms | p75 ms | p99 ms | allocs / doc | KB allocated / doc | vs JSON |
|---|---|---|---:|---:|---:|---:|---:|---:|---:|---:|---|
| parse | corpus | encoding/json Unmarshal into any | 53.9 | 7.32 | 571.6 | 1.749 | 1.783 | 1.819 | 86 | 4.0 | baseline |
| parse | corpus | goccy/go-json Unmarshal into any | 147.8 | 2.67 | 1568.1 | 0.638 | 0.640 | 0.676 | 65 | 3.6 | 2.7× faster |
| parse | corpus | haus.ParseAll | 187.7 | 1.86 | 2252.3 | 0.444 | 0.452 | 0.467 | 36 | 1.8 | 3.9× faster |
| parse | per doc | encoding/json Unmarshal into any | 51.1 | 7.70 | 543.2 | 1.841 | 1.850 | 1.950 | 87 | 4.0 | baseline |
| parse | per doc | goccy/go-json Unmarshal into any | 143.5 | 2.74 | 1526.8 | 0.655 | 0.660 | 0.674 | 66 | 3.5 | 2.8× faster |
| parse | per doc | haus.Parse | 167.7 | 2.07 | 2023.2 | 0.494 | 0.496 | 0.511 | 38 | 1.8 | 3.7× faster |
| typed | corpus | haus.ParseAll + Type.Decode | 123.7 | 2.82 | 1483.6 | 0.674 | 0.681 | 0.740 | 39 | 2.0 | 2.6× faster |
| typed | per doc | encoding/json Unmarshal into the Go types | 56.9 | 6.91 | 605.8 | 1.651 | 1.678 | 1.718 | 27 | 1.9 | 1.12× faster |
| typed | per doc | goccy/go-json Unmarshal into the Go types | 121.6 | 3.23 | 1293.6 | 0.773 | 0.779 | 0.788 | 32 | 3.3 | 2.4× faster |
| typed | per doc | haus Type.Parse (haus.Parse + Type.Decode) | 106.2 | 3.26 | 1281.7 | 0.780 | 0.793 | 0.799 | 41 | 1.9 | 2.4× faster |
| write | corpus | encoding/json Marshal of any | 193.6 | 2.04 | 2047.5 | 0.488 | 0.488 | 0.537 | 1 | 0.4 | baseline |
| write | corpus | goccy/go-json Marshal of any | 260.0 | 1.52 | 2750.3 | 0.364 | 0.364 | 0.388 | 0 | 0.4 | 1.34× faster |
| write | corpus | haus.FormatValues (minimised, a stream) | 737.0 | 0.47 | 8841.9 | 0.113 | 0.116 | 0.119 | 0 | 0.4 | 4.3× faster |
| write | per doc | encoding/json Marshal of any | 139.4 | 2.83 | 1477.9 | 0.677 | 0.678 | 0.727 | 12 | 0.6 | baseline |
| write | per doc | goccy/go-json Marshal of any | 241.9 | 1.63 | 2565.4 | 0.390 | 0.390 | 0.410 | 1 | 0.4 | 1.74× faster |
| write | per doc | encoding/json Marshal of the Go types | 120.3 | 3.27 | 1277.6 | 0.783 | 0.787 | 0.807 | 7 | 0.9 | 1.16× slower |
| write | per doc | goccy/go-json Marshal of the Go types | 155.5 | 2.53 | 1651.2 | 0.606 | 0.607 | 0.648 | 2 | 0.8 | 1.12× faster |
| write | per doc | haus.FormatValue (minimised) | 546.8 | 0.64 | 6579.1 | 0.152 | 0.154 | 0.158 | 1 | 0.4 | 4.5× faster |
| write | per doc | haus.FormatValue (compact) | 609.1 | 0.65 | 6444.3 | 0.155 | 0.156 | 0.162 | 1 | 0.4 | 4.4× faster |
| write | per doc | haus Type.Format minimised (typed: Type.Encode + FormatValue in one pass) | 230.0 | 1.51 | 2771.1 | 0.361 | 0.364 | 0.372 | 3 | 0.5 | 1.88× faster |

haus typed against JSON with the same schema (Go): the Go types (decoded and encoded by encoding/json and by goccy/go-json) are generated from the JSON Schema convert derives from the haus schema (`corpus/<source>.schema.json`). Before timing, every baseline accepted every document and rejected 0 of 0 mutated (enum), 0 of 0 mutated (format), 5 of 5 mutated (missing), 5 of 5 mutated (type); the typed haus write writes other text than the document (members in the schema's order, members it doesn't list dropped) for 4 documents, encoding/json's write of the Go types other text than the document for 230; the typed JSON round trip (decode into the Go types, encode) gives the members the schema lists with the same values, but encoding/json rounds numbers in 0, respells date-times in 0 and drops optional members that are null in 0 documents; goccy/go-json rounds numbers in 0, respells date-times in 0 and drops optional members that are null in 0 documents. encoding/json go1.27.4, goccy/go-json v0.12.0.

| Task | Input | haus | JSON | JSON MB/s | haus MB/s | haus vs JSON |
|---|---|---|---|---:|---:|---|
| typed (parse + check) | corpus | haus.ParseAll + Type.Decode | encoding/json Unmarshal into any | 53.9 | 123.7 | 2.6× faster |
| typed (parse + check) | corpus | haus.ParseAll + Type.Decode | goccy/go-json Unmarshal into any | 147.8 | 123.7 | 1.06× slower |
| typed (parse + check) | per doc | haus Type.Parse (haus.Parse + Type.Decode) | encoding/json Unmarshal into any | 51.1 | 106.2 | 2.4× faster |
| typed (parse + check) | per doc | haus Type.Parse (haus.Parse + Type.Decode) | goccy/go-json Unmarshal into any | 143.5 | 106.2 | 1.19× slower |
| typed (parse + check) | per doc | haus Type.Parse (haus.Parse + Type.Decode) | encoding/json Unmarshal into the Go types | 56.9 | 106.2 | 2.1× faster |
| typed (parse + check) | per doc | haus Type.Parse (haus.Parse + Type.Decode) | goccy/go-json Unmarshal into the Go types | 121.6 | 106.2 | ≈ equal |

### Python

AMD EPYC-Milan Processor (4 cores, 15 GB), linux 6.8.0-155-generic x64, CPython 3.14.10, GC between tasks: yes. time.perf_counter_ns (equal batches), 3000 ms per task after 500 ms warm-up.
p75 and p99 are over the samples (each the mean of a batch of calls). The Python binding has no compact or minimised writer yet: haus's write is `haus.canonical` (minimised, keys sorted). json.loads → json.dumps wrote 0 documents back as another document (numbers as float).

| Task | Input | Implementation | MB/s | µs / doc | ops/s | mean ms | p75 ms | p99 ms | vs JSON |
|---|---|---|---:|---:|---:|---:|---:|---:|---|
| parse | corpus | json.loads | 96.4 | 4.09 | 1023.1 | 0.977 | 0.967 | 1.209 | baseline |
| parse | corpus | orjson.loads | 133.4 | 2.95 | 1416.0 | 0.706 | 0.834 | 0.904 | 1.38× faster |
| parse | corpus | haus.parse_all | 52.2 | 6.68 | 626.4 | 1.596 | 1.884 | 2.074 | 1.63× slower |
| parse | per doc | json.loads | 76.1 | 5.17 | 809.1 | 1.236 | 1.430 | 1.481 | baseline |
| parse | per doc | orjson.loads | 143.4 | 2.74 | 1525.2 | 0.656 | 0.675 | 0.694 | 1.89× faster |
| parse | per doc | haus.parse | 33.0 | 10.50 | 398.4 | 2.510 | 2.375 | 3.175 | 2.0× slower |
| typed | corpus | haus.parse_all + SchemaType.decode | 26.9 | 12.99 | 322.2 | 3.104 | 3.327 | 3.426 | 3.2× slower |
| typed | per doc | SchemaType.parse | 50.6 | 6.86 | 610.0 | 1.639 | 1.906 | 1.963 | 1.33× slower |
| typed | per doc | pydantic TypeAdapter.validate_json (strict) | 26.1 | 15.05 | 277.9 | 3.598 | 4.250 | 4.289 | 2.9× slower |
| typed | per doc | msgspec.json.Decoder(type).decode | 139.4 | 2.82 | 1482.5 | 0.675 | 0.804 | 0.835 | 1.83× faster |
| write | corpus | json.dumps | 164.2 | 2.40 | 1742.7 | 0.574 | 0.576 | 0.577 | baseline |
| write | corpus | orjson.dumps | 1044.1 | 0.38 | 11078.0 | 0.090 | 0.091 | 0.091 | 6.4× faster |
| write | corpus | haus.canonical (each, a stream) | 180.7 | 1.93 | 2167.9 | 0.461 | 0.463 | 0.465 | 1.24× faster |
| write | per doc | json.dumps | 95.1 | 4.14 | 1011.1 | 0.989 | 0.990 | 1.031 | baseline |
| write | per doc | orjson.dumps | 889.0 | 0.44 | 9456.8 | 0.106 | 0.106 | 0.107 | 9.4× faster |
| write | per doc | haus.canonical | 180.5 | 1.92 | 2177.9 | 0.459 | 0.461 | 0.461 | 2.2× faster |
| write | per doc | SchemaType.canonical (typed) | 11.6 | 29.76 | 140.6 | 7.113 | 7.124 | 7.382 | 7.2× slower |
| write | per doc | pydantic TypeAdapter.dump_json (typed) | 54.9 | 7.16 | 584.3 | 1.711 | 1.691 | 1.901 | 1.73× slower |
| write | per doc | msgspec.json.Encoder.encode (typed) | 713.4 | 0.55 | 7598.6 | 0.132 | 0.133 | 0.134 | 7.5× faster |

haus typed against JSON with the same schema (Python): the validators and the writer are built from the JSON Schema convert derives from the haus schema (`corpus/<source>.schema.json`). Before timing, every validator accepted every document and rejected 5 mutated (type), 5 mutated (missing); the typed haus write writes other text than the document (members in the schema's order, members it doesn't list dropped) for 4 documents, pydantic or msgspec writes other text than the document for 230. orjson 3.13.0, pydantic 2.14.3, msgspec 0.22.0.

| Task | Input | haus | JSON | JSON MB/s | haus MB/s | haus vs JSON |
|---|---|---|---|---:|---:|---:|
| typed (parse + check) | corpus | haus.parse_all + SchemaType.decode | json.loads | 96.4 | 26.9 | 3.2× slower |
| typed (parse + check) | corpus | haus.parse_all + SchemaType.decode | orjson.loads | 133.4 | 26.9 | 4.4× slower |
| typed (parse + check) | per doc | SchemaType.parse | json.loads | 76.1 | 50.6 | 1.33× slower |
| typed (parse + check) | per doc | SchemaType.parse | orjson.loads | 143.4 | 50.6 | 2.5× slower |
| typed (parse + check) | per doc | SchemaType.parse | pydantic TypeAdapter.validate_json (strict) | 26.1 | 50.6 | 2.2× faster |
| typed (parse + check) | per doc | SchemaType.parse | msgspec.json.Decoder(type).decode | 139.4 | 50.6 | 2.4× slower |
| typed write | per doc | SchemaType.canonical (typed) | json.dumps | 95.1 | 11.6 | 7.2× slower |
| typed write | per doc | SchemaType.canonical (typed) | orjson.dumps | 889.0 | 11.6 | 67.3× slower |
| typed write | per doc | SchemaType.canonical (typed) | pydantic TypeAdapter.dump_json (typed) | 54.9 | 11.6 | 4.2× slower |
| typed write | per doc | SchemaType.canonical (typed) | msgspec.json.Encoder.encode (typed) | 713.4 | 11.6 | 54.0× slower |

### JVM

AMD EPYC-Milan Processor (4 cores, 15 GB), linux 6.8.0-155-generic x64, java 25.0.5.1+2-LTS (OpenJDK 64-Bit Server VM, Eclipse Adoptium), GC between tasks: yes. JMH 1.37 (average time; 1 round, a fork per task and round), 3000 ms per task after 2000 ms warm-up.
p75 and p99 are over the samples (each the mean of one JMH iteration, of every round); bytes allocated are JMH's gc profiler's (gc.alloc.rate.norm), the number of allocations isn't counted. Jackson's `JsonNode` tree wrote 0 documents back as another document (floating-point numbers as double).

| Task | Input | Implementation | MB/s | µs / doc | ops/s | mean ms | p75 ms | p99 ms | KB allocated / doc | vs JSON |
|---|---|---|---:|---:|---:|---:|---:|---:|---:|---|
| parse | corpus | ObjectMapper.readTree (JsonNode) | 307.7 | 1.28 | 3265.3 | 0.306 | 0.322 | 0.343 | 3.3 | baseline |
| parse | corpus | Haus.parseAll | 379.7 | 0.92 | 4556.1 | 0.219 | 0.224 | 0.239 | 2.0 | 1.40× faster |
| parse | per doc | ObjectMapper.readTree (JsonNode) | 341.8 | 1.15 | 3635.8 | 0.275 | 0.277 | 0.279 | 4.3 | baseline |
| parse | per doc | Haus.parse | 394.3 | 0.88 | 4758.1 | 0.210 | 0.212 | 0.215 | 3.3 | 1.31× faster |
| typed | corpus | Haus.parseAll + SchemaType.decode | 222.1 | 1.57 | 2664.5 | 0.375 | 0.380 | 0.391 | 2.4 | 1.23× slower |
| typed | per doc | Haus.parse + SchemaType.decode | 224.1 | 1.55 | 2703.6 | 0.370 | 0.378 | 0.407 | 3.6 | 1.34× slower |
| write | corpus | ObjectMapper.writeValueAsString | 493.6 | 0.80 | 5236.9 | 0.191 | 0.193 | 0.200 | 1.3 | baseline |
| write | corpus | Haus.writeAll (minimised, a stream) | 613.0 | 0.57 | 7354.9 | 0.136 | 0.138 | 0.147 | 1.4 | 1.40× faster |
| write | per doc | ObjectMapper.writeValueAsString | 533.9 | 0.74 | 5678.9 | 0.176 | 0.177 | 0.181 | 1.1 | baseline |
| write | per doc | Haus.write (minimised) | 573.7 | 0.61 | 6902.9 | 0.145 | 0.150 | 0.160 | 1.5 | 1.22× faster |
| write | per doc | Haus.write (compact) | 587.6 | 0.67 | 6216.3 | 0.161 | 0.164 | 0.175 | 1.7 | 1.09× faster |
| write | per doc | SchemaType.encode + Haus.write (minimised) (typed) | 315.7 | 1.10 | 3803.7 | 0.263 | 0.264 | 0.278 | 1.2 | 1.49× slower |
| write | per doc | ObjectMapper.writeValueAsString (members sorted) | 378.5 | 1.04 | 4026.1 | 0.248 | 0.258 | 0.277 | 2.7 | 1.41× slower |
| write | per doc | Haus.canonical | 584.5 | 0.59 | 7052.6 | 0.142 | 0.142 | 0.143 | 2.1 | 1.24× faster |

### Zig

unknown (4 cores, 0 GB), linux 6.8.0-155-generic x64, zig 0.17.1 (fast). own timer (std.Io awake clock): warm-up, then equal batches, 3000 ms per task after 1000 ms warm-up.
p75 and p99 are over the samples (each the mean of a batch of calls). gh-archive is not measured (personal data). std.json's `Value` wrote 0 documents back as another document (numbers as i64 or f64).

| Task | Input | Implementation | MB/s | µs / doc | ops/s | mean ms | p75 ms | p99 ms | vs JSON |
|---|---|---|---:|---:|---:|---:|---:|---:|---|
| parse | corpus | std.json.parseFromSlice (Value) | 92.0 | 4.29 | 975.8 | 1.025 | 1.027 | 1.092 | baseline |
| parse | corpus | haus.parseAll | 202.2 | 1.72 | 2426.0 | 0.412 | 0.414 | 0.431 | 2.5× faster |
| parse | per doc | std.json.parseFromSlice (Value) | 174.0 | 2.26 | 1850.7 | 0.540 | 0.542 | 0.582 | baseline |
| parse | per doc | haus.parse | 411.8 | 0.84 | 4969.5 | 0.201 | 0.201 | 0.216 | 2.7× faster |
| typed | corpus | haus.parseAll + decoding.decode | 98.5 | 3.54 | 1181.5 | 0.846 | 0.846 | 0.878 | 1.21× faster |
| typed | per doc | decoding.decodeText (parse + decode) | 220.1 | 1.58 | 2655.4 | 0.377 | 0.376 | 0.404 | 1.43× faster |
| write | corpus | std.json.Stringify.valueAlloc | 372.5 | 1.06 | 3952.6 | 0.253 | 0.254 | 0.263 | baseline |
| write | corpus | haus.stringifyAll minimised (stream) | 405.6 | 0.86 | 4866.1 | 0.206 | 0.206 | 0.209 | 1.23× faster |
| write | per doc | std.json.Stringify.valueAlloc | 513.8 | 0.77 | 5465.0 | 0.183 | 0.184 | 0.200 | baseline |
| write | per doc | haus.stringify minimised | 618.5 | 0.56 | 7463.8 | 0.134 | 0.134 | 0.145 | 1.37× faster |
| write | per doc | haus.stringify compact | 647.5 | 0.61 | 6868.0 | 0.146 | 0.145 | 0.157 | 1.26× faster |
| write | per doc | decoding.encode + haus.stringify minimised (typed) | 156.3 | 2.22 | 1888.6 | 0.529 | 0.531 | 0.566 | 2.9× slower |

### Swift

AMD EPYC-Milan Processor (4 cores, 15 GB), linux 6.8.0-155-generic x64, swift 6.4.2 (release), swift-foundation. own timer (ContinuousClock): warm-up, then equal batches, 3000 ms per task after 1000 ms warm-up.
p75 and p99 are over the samples (each the mean of a batch of calls). gh-archive is not measured (personal data). The rows with the Swift types (haus's Codable support, JSONDecoder, JSONEncoder) are to be compared with each other: "vs JSON" is against JSONSerialization. JSONSerialization wrote 0 documents back as another document (floating-point numbers as Double).

| Task | Input | Implementation | MB/s | µs / doc | ops/s | mean ms | p75 ms | p99 ms | vs JSON |
|---|---|---|---:|---:|---:|---:|---:|---:|---|
| parse | corpus | JSONSerialization.jsonObject | 40.2 | 9.80 | 426.9 | 2.342 | 2.366 | 2.481 | baseline |
| parse | corpus | parseAll | 75.1 | 4.64 | 901.6 | 1.109 | 1.150 | 1.191 | 2.1× faster |
| parse | per doc | JSONSerialization.jsonObject | 16.4 | 23.94 | 174.8 | 5.722 | 5.720 | 6.120 | baseline |
| parse | per doc | parse | 88.1 | 3.94 | 1062.6 | 0.941 | 0.941 | 0.992 | 6.1× faster |
| typed | corpus | parseAll + SchemaType.decode | 35.9 | 9.72 | 430.5 | 2.323 | 2.336 | 2.439 | ≈ equal |
| typed | per doc | parse + SchemaType.decode | 36.9 | 9.39 | 445.5 | 2.245 | 2.249 | 2.382 | 2.5× faster |
| typed | per doc | JSONDecoder into the Swift types | 14.6 | 26.95 | 155.2 | 6.441 | 6.547 | 7.178 | 1.13× slower |
| typed | per doc | parse + SchemaType.decode into the Swift types | 12.2 | 28.33 | 147.7 | 6.772 | 6.793 | 7.356 | 1.18× slower |
| write | corpus | JSONSerialization.data | 6.3 | 63.01 | 66.4 | 15.060 | 15.269 | 16.432 | baseline |
| write | corpus | stringifyAll minimised (stream) | 177.1 | 1.97 | 2125.3 | 0.471 | 0.473 | 0.477 | 32.0× faster |
| write | per doc | JSONSerialization.data | 5.1 | 76.40 | 54.8 | 18.259 | 18.481 | 18.773 | baseline |
| write | per doc | stringify minimised | 165.8 | 2.09 | 2000.6 | 0.500 | 0.502 | 0.531 | 36.5× faster |
| write | per doc | stringify compact | 171.2 | 2.31 | 1811.1 | 0.552 | 0.556 | 0.591 | 33.1× faster |
| write | per doc | SchemaType.encode + stringify minimised (typed) | 49.7 | 6.98 | 599.3 | 1.669 | 1.674 | 1.789 | 10.9× faster |
| write | per doc | JSONEncoder of the Swift types (typed) | 16.7 | 23.54 | 177.7 | 5.627 | 5.658 | 6.054 | 3.2× faster |
| write | per doc | SchemaType.encode of the Swift types + stringify minimised (typed) | 13.0 | 26.77 | 156.3 | 6.398 | 6.419 | 6.756 | 2.9× faster |

### OCaml

AMD EPYC-Milan Processor (4 cores, 15 GB), linux 6.8.0-155-generic x64, ocaml 5.4.0 (ocamlopt), GC between tasks: yes. own timer (Unix.gettimeofday): warm-up, then equal batches, 3000 ms per task after 1000 ms warm-up.
p75 and p99 are over the samples (each the mean of a batch of calls). gh-archive is not measured (personal data). Yojson wrote 0 documents back as another document (floating-point numbers as float).

| Task | Input | Implementation | MB/s | µs / doc | ops/s | mean ms | p75 ms | p99 ms | vs JSON |
|---|---|---|---:|---:|---:|---:|---:|---:|---|
| parse | corpus | Yojson.Safe.from_string | 84.4 | 4.67 | 895.1 | 1.117 | 1.130 | 1.159 | baseline |
| parse | corpus | Parser.parse_all | 156.4 | 2.23 | 1876.1 | 0.533 | 0.537 | 0.572 | 2.1× faster |
| parse | per doc | Yojson.Safe.from_string | 93.2 | 4.22 | 991.2 | 1.009 | 1.019 | 1.046 | baseline |
| parse | per doc | Parser.parse | 214.3 | 1.62 | 2585.4 | 0.387 | 0.388 | 0.418 | 2.6× faster |
| typed | corpus | Parser.parse_all + Decode.decode_value | 86.4 | 4.04 | 1036.8 | 0.965 | 0.968 | 1.047 | 1.16× faster |
| typed | per doc | Parser.parse + Decode.decode_value | 126.4 | 2.74 | 1525.2 | 0.656 | 0.657 | 0.697 | 1.54× faster |
| write | corpus | Yojson.Safe.to_string | 278.4 | 1.42 | 2953.6 | 0.339 | 0.342 | 0.368 | baseline |
| write | corpus | Layout.write_all minimised (stream) | 344.8 | 1.01 | 4137.1 | 0.242 | 0.243 | 0.262 | 1.40× faster |
| write | per doc | Yojson.Safe.to_string | 361.2 | 1.09 | 3842.4 | 0.260 | 0.260 | 0.284 | baseline |
| write | per doc | Layout.write minimised | 417.0 | 0.83 | 5032.3 | 0.199 | 0.200 | 0.204 | 1.31× faster |
| write | per doc | Layout.write compact | 397.4 | 0.99 | 4215.6 | 0.237 | 0.238 | 0.241 | 1.10× faster |
| write | per doc | Decode.encode + Layout.write minimised (typed) | 138.4 | 2.50 | 1672.8 | 0.598 | 0.602 | 0.637 | 2.3× slower |

### Roc

AMD EPYC-Milan Processor (4 cores, 15 GB), linux 6.8.0-155-generic x64, roc 0.1.0 (speed). own timer (basic-cli's Monotonic): warm-up, then equal batches, 3000 ms per task after 1000 ms warm-up.
p75 and p99 are over the samples (each the mean of a batch of calls). gh-archive is not measured (personal data); a source whose schema `haus-gen roc` refuses has no typed tasks. No JSON to compare with: Roc's `Json` only reads JSON into a program's own types.

| Task | Input | Implementation | MB/s | µs / doc | ops/s | mean ms | p75 ms | p99 ms | vs JSON |
|---|---|---|---:|---:|---:|---:|---:|---:|---:|
| parse | corpus | Value.parse_all | 44.7 | 7.79 | 536.8 | 1.863 | 1.861 | 1.967 |  |
| parse | per doc | Value.parse | 44.9 | 7.72 | 542.3 | 1.844 | 1.844 | 1.942 |  |
| typed | corpus | Value.parse_all + generated decoder | 18.7 | 18.63 | 224.6 | 4.452 | 4.484 | 4.535 |  |
| typed | per doc | Decode.one + generated decoder | 18.6 | 18.66 | 224.2 | 4.460 | 4.492 | 4.573 |  |
| write | corpus | Encode.stream_minimised | 43.6 | 7.99 | 523.5 | 1.910 | 1.911 | 2.017 |  |
| write | per doc | Encode.minimised | 43.3 | 8.01 | 522.3 | 1.915 | 1.916 | 2.007 |  |
| write | per doc | Encode.to_str (compact) | 47.4 | 8.33 | 502.6 | 1.990 | 1.992 | 2.109 |  |
| write | per doc | generated encoder + Encode.minimised (typed) | 10.7 | 32.37 | 129.3 | 7.735 | 7.806 | 8.449 |  |

### Blood

AMD EPYC-Milan Processor (4 cores, 15 GB), linux 6.8.0-155-generic x64, blood 0.0.23 (release). own timer (std.sys.Clock.now): warm-up, then equal batches, 1500 ms per task after 500 ms warm-up.
p75 and p99 are over the samples (each the mean of a batch of calls). gh-archive is not measured (personal data). std.json's `Value` wrote 0 documents back as another text (it keeps numbers as they are written).

| Task | Input | Implementation | MB/s | µs / doc | ops/s | mean ms | p75 ms | p99 ms | vs JSON |
|---|---|---|---:|---:|---:|---:|---:|---:|---|
| parse | corpus | std.json.decode (Value) | 279.7 | 1.41 | 2967.9 | 0.337 | 0.335 | 0.393 | baseline |
| parse | corpus | haus.parse_all | 181.6 | 1.92 | 2179.3 | 0.459 | 0.465 | 0.469 | 1.36× slower |
| parse | per doc | std.json.decode (Value) | 641.0 | 0.61 | 6819.0 | 0.147 | 0.147 | 0.147 | baseline |
| parse | per doc | haus.parse | 268.1 | 1.29 | 3235.2 | 0.309 | 0.312 | 0.352 | 2.1× slower |
| typed | corpus | haus.parse_all + decode_value_with | 100.9 | 3.46 | 1210.0 | 0.826 | 0.828 | 0.834 | 2.5× slower |
| typed | per doc | haus.parse + decode_value_with | 121.8 | 2.85 | 1470.1 | 0.680 | 0.688 | 0.769 | 4.6× slower |
| write | corpus | std.json.encode | 1129.4 | 0.35 | 11983.5 | 0.083 | 0.084 | 0.084 | baseline |
| write | corpus | haus.stringify_all minimised (stream) | 651.4 | 0.54 | 7815.9 | 0.128 | 0.127 | 0.144 | 1.53× slower |
| write | per doc | std.json.encode | 1126.3 | 0.35 | 11981.3 | 0.083 | 0.084 | 0.087 | baseline |
| write | per doc | haus.stringify minimised | 636.1 | 0.55 | 7676.3 | 0.130 | 0.130 | 0.148 | 1.56× slower |
| write | per doc | haus.stringify compact | 693.6 | 0.57 | 7356.7 | 0.136 | 0.138 | 0.147 | 1.63× slower |
| write | per doc | haus.encode_decoded + stringify minimised (typed) | 216.5 | 1.60 | 2615.6 | 0.382 | 0.381 | 0.438 | 4.6× slower |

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

Each language's own benchmark, on the same documents (the files convert exports to `corpus/`): parse (text → the binding's generic value), typed (parse and decode with the document's schema; in TypeScript also JSON.parse + a validator of the same schema, in Go also encoding/json and goccy/go-json into Go types generated from it, in Python pydantic and msgspec models of it), write (value → text; in TypeScript also typed: fast-json-stringify, h.stringify; in Go typed: the Go types, Type.Format; in Python typed: pydantic, msgspec, SchemaType.canonical; on the JVM typed: SchemaType.encode + Haus.write, and the canonical form beside Jackson writing members sorted; in Zig, Swift, OCaml and Roc typed: the decoded value encoded and written). MB/s is against each format's own bytes; "vs JSON" says how much faster or slower haus is than the language's plain JSON task of the same input (its parse for parse and typed, its write for write: JSON.parse and JSON.stringify, serde_json, encoding/json into and from `any`, json.loads and json.dumps, Jackson, std.json into and from `std.json.Value`, JSONSerialization, Yojson.Safe; Roc has none), "≈ equal" within 5%.

haus in each language (MB/s of haus text; faster or slower than the language's JSON task of the same input):

| Task | Input | TypeScript MB/s | TypeScript vs JSON | Rust MB/s | Rust vs JSON | Go MB/s | Go vs JSON | Python MB/s | Python vs JSON | JVM MB/s | JVM vs JSON | Zig MB/s | Zig vs JSON | Swift MB/s | Swift vs JSON | OCaml MB/s | OCaml vs JSON | Roc MB/s | Roc vs JSON | Blood MB/s | Blood vs JSON |
|---|---|---:|---:|---:|---|---:|---:|---:|---:|---:|---|---:|---:|---:|---:|---:|---|---:|---:|---:|---:|
| parse | corpus | 79.8 | 2.5× slower | 141.4 | ≈ equal | 169.2 | 3.1× faster | 54.6 | 2.1× slower | 282.3 | 1.25× faster | 197.3 | 2.9× faster | 95.3 | 2.6× faster | 76.3 | 1.20× faster | 32.5 |  | 252.1 | 1.92× slower |
| parse | per doc | 80.4 | 2.4× slower | 134.1 | 1.17× slower | 165.6 | 3.0× faster | 51.8 | 1.62× slower | 282.9 | 1.25× faster | 351.9 | 5.6× faster | 97.1 | 5.3× faster | 115.8 | 1.35× faster | 34.1 |  | 249.1 | 2.4× slower |
| typed | corpus | 55.4 | 3.6× slower | 98.4 | 1.39× slower | 140.4 | 2.6× faster | 38.1 | 3.0× slower | 220.0 | ≈ equal | 106.9 | 1.58× faster | 58.9 | 1.59× faster | 64.6 | ≈ equal | 21.8 |  | 142.6 | 3.4× slower |
| typed | per doc | 83.8 | 2.3× slower | 94.2 | 1.67× slower | 138.3 | 2.5× faster | 55.3 | 1.51× slower | 228.2 | ≈ equal | 109.2 | 1.73× faster | 59.8 | 3.3× faster | 96.2 | 1.12× faster | 23.1 |  | 142.3 | 4.1× slower |
| write minimised | corpus | 77.5 | 3.5× slower | 985.5 | 1.22× faster | 725.7 | 5.6× faster |  |  | 604.3 | 2.0× faster | 373.5 | 1.26× faster | 150.2 | 24.0× faster | 325.1 | 5.2× faster | 38.1 |  | 750.3 | 1.28× slower |
| write minimised | per doc | 178.3 | 1.44× slower | 1009.9 | 1.33× faster | 680.9 | 5.3× faster |  |  | 513.1 | 1.47× faster | 500.7 | 1.37× faster | 200.7 | 36.3× faster | 293.2 | 4.8× faster | 38.3 |  | 715.2 | 1.33× slower |
| write compact | per doc | 200.7 | 1.40× slower | 1124.7 | 1.35× faster | 736.1 | 5.2× faster |  |  | 505.3 | 1.32× faster | 550.0 | 1.37× faster | 213.7 | 35.2× faster | 308.0 | 4.6× faster | 41.0 |  | 756.8 | 1.38× slower |
| write canonical | corpus |  |  |  |  |  |  | 151.0 | 1.43× faster |  |  |  |  |  |  |  |  |  |  |  |  |
| write canonical | per doc |  |  |  |  |  |  | 181.0 | 1.87× faster | 226.4 | 1.54× slower |  |  |  |  |  |  |  |  |  |  |

### TypeScript

AMD EPYC-Milan Processor (4 cores, 15 GB), linux 6.8.0-155-generic x64, node 26.13.1, GC between tasks: yes. tinybench 6.2.3, 2000 ms per task after 500 ms warm-up.
JSON.parse → JSON.stringify changed the text of 0 documents (numbers a JS number can't hold exactly).

| Task | Input | Implementation | MB/s | µs / doc | ops/s | mean ms | p75 ms | p99 ms | vs JSON |
|---|---|---|---:|---:|---:|---:|---:|---:|---|
| parse | corpus | JSON.parse | 199.8 | 23.71 | 239.9 | 4.197 | 4.116 | 5.272 | baseline |
| parse | corpus | haus parseAll | 79.8 | 59.20 | 107.2 | 10.479 | 13.213 | 28.779 | 2.5× slower |
| parse | per doc | JSON.parse | 195.3 | 24.25 | 233.7 | 4.293 | 4.276 | 4.916 | baseline |
| parse | per doc | haus parse | 80.4 | 58.73 | 108.4 | 10.395 | 12.335 | 28.693 | 2.4× slower |
| typed | corpus | JSON.parse + Zod | 80.1 | 59.12 | 96.4 | 10.464 | 10.791 | 14.875 | 2.5× slower |
| typed | corpus | JSON.parse + Ajv | 172.7 | 27.43 | 207.3 | 4.855 | 4.799 | 5.844 | 1.16× slower |
| typed | corpus | JSON.parse + TypeBox | 186.2 | 25.45 | 223.0 | 4.505 | 4.432 | 5.494 | 1.07× slower |
| typed | corpus | haus parseAll + decode | 55.4 | 85.29 | 69.9 | 15.097 | 14.951 | 36.736 | 3.6× slower |
| typed | per doc | JSON.parse + Zod | 86.7 | 54.65 | 103.5 | 9.674 | 9.775 | 10.740 | 2.3× slower |
| typed | per doc | JSON.parse + Ajv | 172.2 | 27.51 | 206.4 | 4.869 | 4.813 | 5.990 | 1.13× slower |
| typed | per doc | JSON.parse + TypeBox | 183.8 | 25.77 | 219.5 | 4.561 | 4.547 | 4.921 | 1.06× slower |
| typed | per doc | haus parse + decode (h.parse) | 83.8 | 56.36 | 114.7 | 9.976 | 11.855 | 24.958 | 2.3× slower |
| write | corpus | JSON.stringify | 273.7 | 17.31 | 328.0 | 3.063 | 3.108 | 4.018 | baseline |
| write | corpus | fast-json-stringify | 109.0 | 43.47 | 151.7 | 7.694 | 11.274 | 15.003 | 2.5× slower |
| write | corpus | haus format minimised | 77.5 | 60.93 | 102.9 | 10.785 | 11.477 | 23.368 | 3.5× slower |
| write | corpus | haus h.stringify minimised (typed) | 61.6 | 76.64 | 85.6 | 13.565 | 17.759 | 30.018 | 4.4× slower |
| write | per doc | JSON.stringify | 257.1 | 18.42 | 308.9 | 3.261 | 3.237 | 4.290 | baseline |
| write | per doc | fast-json-stringify | 162.5 | 29.14 | 196.8 | 5.158 | 5.351 | 7.246 | 1.58× slower |
| write | per doc | haus stringify minimised | 178.3 | 26.47 | 222.4 | 4.686 | 5.161 | 8.139 | 1.44× slower |
| write | per doc | haus h.stringify minimised (typed) | 118.0 | 39.99 | 145.3 | 7.078 | 6.956 | 14.721 | 2.2× slower |
| write | per doc | haus stringify compact | 200.7 | 25.88 | 230.6 | 4.581 | 4.897 | 8.152 | 1.40× slower |

haus typed against JSON with the same schema (TypeScript): the validators and the writer are built from the JSON Schema convert derives from the haus schema (`corpus/<source>.schema.json`). Before timing, every validator accepted every document and rejected 5 mutated (type), 5 mutated (missing), 5 mutated (enum), 0 mutated (format); the typed haus write writes other text than the document (members in the schema's order, members it doesn't list dropped) for 177 documents, fast-json-stringify writes other text than JSON.stringify for 177. zod 4.6.7, ajv 8.20.0, ajv-formats 3.0.1, typebox 1.4.4, fast-json-stringify 7.3.1.

| Task | Input | haus | JSON | JSON MB/s | haus MB/s | haus vs JSON |
|---|---|---|---|---:|---:|---|
| typed (parse + check) | corpus | haus parseAll + decode | JSON.parse | 199.8 | 55.4 | 3.6× slower |
| typed (parse + check) | corpus | haus parseAll + decode | JSON.parse + Zod | 80.1 | 55.4 | 1.44× slower |
| typed (parse + check) | corpus | haus parseAll + decode | JSON.parse + Ajv | 172.7 | 55.4 | 3.1× slower |
| typed (parse + check) | corpus | haus parseAll + decode | JSON.parse + TypeBox | 186.2 | 55.4 | 3.4× slower |
| typed (parse + check) | per doc | haus parse + decode (h.parse) | JSON.parse | 195.3 | 83.8 | 2.3× slower |
| typed (parse + check) | per doc | haus parse + decode (h.parse) | JSON.parse + Zod | 86.7 | 83.8 | ≈ equal |
| typed (parse + check) | per doc | haus parse + decode (h.parse) | JSON.parse + Ajv | 172.2 | 83.8 | 2.0× slower |
| typed (parse + check) | per doc | haus parse + decode (h.parse) | JSON.parse + TypeBox | 183.8 | 83.8 | 2.2× slower |
| typed write | corpus | haus h.stringify minimised (typed) | JSON.stringify | 273.7 | 61.6 | 4.4× slower |
| typed write | corpus | haus h.stringify minimised (typed) | fast-json-stringify | 109.0 | 61.6 | 1.76× slower |
| typed write | per doc | haus h.stringify minimised (typed) | JSON.stringify | 257.1 | 118.0 | 2.2× slower |
| typed write | per doc | haus h.stringify minimised (typed) | fast-json-stringify | 162.5 | 118.0 | 1.37× slower |

### Rust

AMD EPYC-Milan Processor (4 cores, 15 GB), linux 6.8.0-155-generic x64, rustc 1.99.0 (b940084d7 2026-09-28). criterion 0.8.2, 3000 ms per task after 1000 ms warm-up.
p75 and p99 are over criterion's samples (each the mean of a batch of calls). serde_json's `Value` wrote 0 documents back as another document (numbers in another spelling; it also sorts members, which isn't counted).

| Task | Input | Implementation | MB/s | µs / doc | ops/s | mean ms | p75 ms | p99 ms | vs JSON |
|---|---|---|---:|---:|---:|---:|---:|---:|---|
| parse | corpus | serde_json::from_str (Value) | 137.5 | 34.47 | 163.9 | 6.100 | 6.154 | 6.653 | baseline |
| parse | corpus | haus::parse | 141.4 | 33.40 | 169.1 | 5.912 | 5.922 | 6.263 | ≈ equal |
| parse | per doc | serde_json::from_str (Value) | 157.9 | 30.00 | 188.3 | 5.310 | 5.319 | 5.777 | baseline |
| parse | per doc | haus::parse | 134.1 | 35.21 | 160.5 | 6.232 | 6.244 | 6.297 | 1.17× slower |
| typed | corpus | haus::parse + Schema::decode | 98.4 | 47.98 | 117.8 | 8.492 | 8.534 | 9.104 | 1.39× slower |
| typed | per doc | haus::parse + Schema::decode | 94.2 | 50.09 | 112.8 | 8.867 | 8.886 | 9.578 | 1.67× slower |
| write | corpus | serde_json::to_string | 810.3 | 5.85 | 966.3 | 1.035 | 1.032 | 1.230 | baseline |
| write | corpus | haus::to_string_minimised (stream) | 985.5 | 4.79 | 1179.0 | 0.848 | 0.846 | 0.956 | 1.22× faster |
| write | per doc | serde_json::to_string | 759.6 | 6.24 | 906.0 | 1.104 | 1.107 | 1.123 | baseline |
| write | per doc | haus::to_string_minimised | 1009.9 | 4.67 | 1208.7 | 0.827 | 0.827 | 0.904 | 1.33× faster |
| write | per doc | haus::to_string (compact) | 1124.7 | 4.62 | 1223.5 | 0.817 | 0.818 | 0.876 | 1.35× faster |

### Go

AMD EPYC-Milan Processor (4 cores, 15 GB), linux 6.8.0-155-generic x64, go1.27.4, GC between tasks: yes. testing.Benchmark (b.Loop), 3000 ms per task after 1000 ms warm-up.
p75 and p99 are over the samples (each the mean of one testing.Benchmark run); allocations are testing's (-benchmem). encoding/json through `any` wrote 0 documents back as another document (numbers as float64; it also sorts members, which isn't counted).

| Task | Input | Implementation | MB/s | µs / doc | ops/s | mean ms | p75 ms | p99 ms | allocs / doc | KB allocated / doc | vs JSON |
|---|---|---|---:|---:|---:|---:|---:|---:|---:|---:|---|
| parse | corpus | encoding/json Unmarshal into any | 55.0 | 86.21 | 65.5 | 15.259 | 15.364 | 16.167 | 964 | 35.5 | baseline |
| parse | corpus | goccy/go-json Unmarshal into any | 240.8 | 19.68 | 287.1 | 3.483 | 3.539 | 3.658 | 664 | 20.2 | 4.4× faster |
| parse | corpus | haus.ParseAll | 169.2 | 27.92 | 202.4 | 4.941 | 4.969 | 5.168 | 388 | 23.8 | 3.1× faster |
| parse | per doc | encoding/json Unmarshal into any | 54.8 | 86.43 | 65.4 | 15.299 | 15.401 | 15.972 | 965 | 35.4 | baseline |
| parse | per doc | goccy/go-json Unmarshal into any | 244.5 | 19.38 | 291.6 | 3.429 | 3.483 | 3.520 | 665 | 20.2 | 4.5× faster |
| parse | per doc | haus.Parse | 165.6 | 28.51 | 198.2 | 5.046 | 5.097 | 5.308 | 392 | 24.1 | 3.0× faster |
| typed | corpus | haus.ParseAll + Type.Decode | 140.4 | 33.64 | 167.9 | 5.955 | 6.031 | 6.480 | 391 | 23.9 | 2.6× faster |
| typed | per doc | encoding/json Unmarshal into the Go types | 59.3 | 79.90 | 70.7 | 14.142 | 14.188 | 14.808 | 574 | 29.7 | 1.08× faster |
| typed | per doc | goccy/go-json Unmarshal into the Go types | 217.3 | 21.79 | 259.2 | 3.857 | 3.907 | 4.145 | 474 | 21.4 | 4.0× faster |
| typed | per doc | haus Type.Parse (haus.Parse + Type.Decode) | 138.3 | 34.14 | 165.5 | 6.043 | 6.179 | 6.228 | 395 | 24.3 | 2.5× faster |
| write | corpus | encoding/json Marshal of any | 131.2 | 36.13 | 156.4 | 6.394 | 6.520 | 6.913 | 1 | 5.3 | baseline |
| write | corpus | goccy/go-json Marshal of any | 208.7 | 22.72 | 248.6 | 4.022 | 4.067 | 4.351 | 0 | 4.9 | 1.59× faster |
| write | corpus | haus.FormatValues (minimised, a stream) | 725.7 | 6.51 | 868.2 | 1.152 | 1.176 | 1.207 | 0 | 4.8 | 5.6× faster |
| write | per doc | encoding/json Marshal of any | 129.1 | 36.72 | 153.8 | 6.500 | 6.662 | 7.271 | 12 | 6.0 | baseline |
| write | per doc | goccy/go-json Marshal of any | 203.5 | 23.30 | 242.5 | 4.123 | 4.148 | 4.470 | 1 | 5.0 | 1.58× faster |
| write | per doc | encoding/json Marshal of the Go types | 90.6 | 52.31 | 108.0 | 9.259 | 9.471 | 9.902 | 303 | 13.2 | 1.42× slower |
| write | per doc | goccy/go-json Marshal of the Go types | 211.5 | 22.41 | 252.1 | 3.967 | 3.975 | 4.203 | 2 | 6.4 | 1.64× faster |
| write | per doc | haus.FormatValue (minimised) | 680.9 | 6.93 | 814.7 | 1.227 | 1.259 | 1.279 | 1 | 5.0 | 5.3× faster |
| write | per doc | haus.FormatValue (compact) | 736.1 | 7.06 | 800.6 | 1.249 | 1.264 | 1.295 | 1 | 5.4 | 5.2× faster |
| write | per doc | haus Type.Format minimised (typed: Type.Encode + FormatValue in one pass) | 373.1 | 12.66 | 446.4 | 2.240 | 2.265 | 2.437 | 3 | 5.1 | 2.9× faster |

haus typed against JSON with the same schema (Go): the Go types (decoded and encoded by encoding/json and by goccy/go-json) are generated from the JSON Schema convert derives from the haus schema (`corpus/<source>.schema.json`). Before timing, every baseline accepted every document and rejected 0 of 5 mutated (enum), 0 of 0 mutated (format), 0 of 5 mutated (missing), 5 of 5 mutated (type); the typed haus write writes other text than the document (members in the schema's order, members it doesn't list dropped) for 0 documents, encoding/json's write of the Go types other text than the document for 177; the typed JSON round trip (decode into the Go types, encode) gives the members the schema lists with the same values, but encoding/json rounds numbers in 0, respells date-times in 0 and drops optional members that are null in 0 documents; goccy/go-json rounds numbers in 0, respells date-times in 0 and drops optional members that are null in 0 documents. encoding/json go1.27.4, goccy/go-json v0.12.0.

| Task | Input | haus | JSON | JSON MB/s | haus MB/s | haus vs JSON |
|---|---|---|---|---:|---:|---:|
| typed (parse + check) | corpus | haus.ParseAll + Type.Decode | encoding/json Unmarshal into any | 55.0 | 140.4 | 2.6× faster |
| typed (parse + check) | corpus | haus.ParseAll + Type.Decode | goccy/go-json Unmarshal into any | 240.8 | 140.4 | 1.71× slower |
| typed (parse + check) | per doc | haus Type.Parse (haus.Parse + Type.Decode) | encoding/json Unmarshal into any | 54.8 | 138.3 | 2.5× faster |
| typed (parse + check) | per doc | haus Type.Parse (haus.Parse + Type.Decode) | goccy/go-json Unmarshal into any | 244.5 | 138.3 | 1.76× slower |
| typed (parse + check) | per doc | haus Type.Parse (haus.Parse + Type.Decode) | encoding/json Unmarshal into the Go types | 59.3 | 138.3 | 2.3× faster |
| typed (parse + check) | per doc | haus Type.Parse (haus.Parse + Type.Decode) | goccy/go-json Unmarshal into the Go types | 217.3 | 138.3 | 1.57× slower |

### Python

AMD EPYC-Milan Processor (4 cores, 15 GB), linux 6.8.0-155-generic x64, CPython 3.14.10, GC between tasks: yes. time.perf_counter_ns (equal batches), 3000 ms per task after 500 ms warm-up.
p75 and p99 are over the samples (each the mean of a batch of calls). The Python binding has no compact or minimised writer yet: haus's write is `haus.canonical` (minimised, keys sorted). json.loads → json.dumps wrote 0 documents back as another document (numbers as float).

| Task | Input | Implementation | MB/s | µs / doc | ops/s | mean ms | p75 ms | p99 ms | vs JSON |
|---|---|---|---:|---:|---:|---:|---:|---:|---|
| parse | corpus | json.loads | 114.0 | 41.54 | 136.0 | 7.353 | 8.320 | 8.879 | baseline |
| parse | corpus | orjson.loads | 238.9 | 19.83 | 284.9 | 3.510 | 4.316 | 4.397 | 2.1× faster |
| parse | corpus | haus.parse_all | 54.6 | 86.49 | 65.3 | 15.308 | 15.999 | 16.419 | 2.1× slower |
| parse | per doc | json.loads | 84.0 | 56.40 | 100.2 | 9.982 | 9.683 | 12.128 | baseline |
| parse | per doc | orjson.loads | 146.3 | 32.37 | 174.6 | 5.729 | 6.291 | 6.477 | 1.74× faster |
| parse | per doc | haus.parse | 51.8 | 91.18 | 62.0 | 16.139 | 16.904 | 20.126 | 1.62× slower |
| typed | corpus | haus.parse_all + SchemaType.decode | 38.1 | 124.05 | 45.5 | 21.957 | 24.147 | 27.984 | 3.0× slower |
| typed | per doc | SchemaType.parse | 55.3 | 85.41 | 66.2 | 15.117 | 17.748 | 18.462 | 1.51× slower |
| typed | per doc | pydantic TypeAdapter.validate_json (strict) | 99.8 | 47.46 | 119.1 | 8.400 | 9.379 | 9.685 | 1.19× faster |
| typed | per doc | msgspec.json.Decoder(type).decode | 138.3 | 34.25 | 165.0 | 6.062 | 5.848 | 7.243 | 1.65× faster |
| write | corpus | json.dumps | 105.6 | 44.85 | 126.0 | 7.939 | 7.996 | 8.025 | baseline |
| write | corpus | orjson.dumps | 941.6 | 5.03 | 1122.9 | 0.891 | 0.892 | 0.895 | 8.9× faster |
| write | corpus | haus.canonical (each, a stream) | 151.0 | 31.27 | 180.7 | 5.535 | 6.084 | 6.657 | 1.43× faster |
| write | per doc | json.dumps | 97.0 | 48.84 | 115.7 | 8.645 | 8.795 | 8.946 | baseline |
| write | per doc | orjson.dumps | 921.6 | 5.14 | 1099.3 | 0.910 | 0.909 | 0.930 | 9.5× faster |
| write | per doc | haus.canonical | 181.0 | 26.08 | 216.6 | 4.616 | 5.577 | 6.825 | 1.87× faster |
| write | per doc | SchemaType.canonical (typed) | 11.8 | 399.36 | 14.1 | 70.687 | 70.892 | 73.582 | 8.2× slower |
| write | per doc | pydantic TypeAdapter.dump_json (typed) | 256.4 | 18.48 | 305.8 | 3.270 | 3.265 | 3.353 | 2.6× faster |
| write | per doc | msgspec.json.Encoder.encode (typed) | 572.1 | 8.28 | 682.3 | 1.466 | 1.472 | 1.483 | 5.9× faster |

haus typed against JSON with the same schema (Python): the validators and the writer are built from the JSON Schema convert derives from the haus schema (`corpus/<source>.schema.json`). Before timing, every validator accepted every document and rejected 5 mutated (type), 5 mutated (missing), 5 mutated (enum); the typed haus write writes other text than the document (members in the schema's order, members it doesn't list dropped) for 0 documents, pydantic or msgspec writes other text than the document for 177. orjson 3.13.0, pydantic 2.14.3, msgspec 0.22.0.

| Task | Input | haus | JSON | JSON MB/s | haus MB/s | haus vs JSON |
|---|---|---|---|---:|---:|---:|
| typed (parse + check) | corpus | haus.parse_all + SchemaType.decode | json.loads | 114.0 | 38.1 | 3.0× slower |
| typed (parse + check) | corpus | haus.parse_all + SchemaType.decode | orjson.loads | 238.9 | 38.1 | 6.3× slower |
| typed (parse + check) | per doc | SchemaType.parse | json.loads | 84.0 | 55.3 | 1.51× slower |
| typed (parse + check) | per doc | SchemaType.parse | orjson.loads | 146.3 | 55.3 | 2.6× slower |
| typed (parse + check) | per doc | SchemaType.parse | pydantic TypeAdapter.validate_json (strict) | 99.8 | 55.3 | 1.80× slower |
| typed (parse + check) | per doc | SchemaType.parse | msgspec.json.Decoder(type).decode | 138.3 | 55.3 | 2.5× slower |
| typed write | per doc | SchemaType.canonical (typed) | json.dumps | 97.0 | 11.8 | 8.2× slower |
| typed write | per doc | SchemaType.canonical (typed) | orjson.dumps | 921.6 | 11.8 | 77.7× slower |
| typed write | per doc | SchemaType.canonical (typed) | pydantic TypeAdapter.dump_json (typed) | 256.4 | 11.8 | 21.6× slower |
| typed write | per doc | SchemaType.canonical (typed) | msgspec.json.Encoder.encode (typed) | 572.1 | 11.8 | 48.2× slower |

### JVM

AMD EPYC-Milan Processor (4 cores, 15 GB), linux 6.8.0-155-generic x64, java 25.0.5.1+2-LTS (OpenJDK 64-Bit Server VM, Eclipse Adoptium), GC between tasks: yes. JMH 1.37 (average time; 1 round, a fork per task and round), 3000 ms per task after 2000 ms warm-up.
p75 and p99 are over the samples (each the mean of one JMH iteration, of every round); bytes allocated are JMH's gc profiler's (gc.alloc.rate.norm), the number of allocations isn't counted. Jackson's `JsonNode` tree wrote 1 documents back as another document (floating-point numbers as double).

| Task | Input | Implementation | MB/s | µs / doc | ops/s | mean ms | p75 ms | p99 ms | KB allocated / doc | vs JSON |
|---|---|---|---:|---:|---:|---:|---:|---:|---:|---|
| parse | corpus | ObjectMapper.readTree (JsonNode) | 226.1 | 20.95 | 269.6 | 3.709 | 3.801 | 3.973 | 40.5 | baseline |
| parse | corpus | Haus.parseAll | 282.3 | 16.73 | 337.7 | 2.961 | 3.019 | 3.204 | 39.7 | 1.25× faster |
| parse | per doc | ObjectMapper.readTree (JsonNode) | 227.5 | 20.82 | 271.4 | 3.685 | 3.732 | 3.973 | 41.4 | baseline |
| parse | per doc | Haus.parse | 282.9 | 16.69 | 338.5 | 2.954 | 2.952 | 3.341 | 46.4 | 1.25× faster |
| typed | corpus | Haus.parseAll + SchemaType.decode | 220.0 | 21.47 | 263.2 | 3.800 | 3.842 | 4.046 | 40.1 | ≈ equal |
| typed | per doc | Haus.parse + SchemaType.decode | 228.2 | 20.69 | 273.1 | 3.662 | 3.713 | 3.944 | 46.7 | ≈ equal |
| write | corpus | ObjectMapper.writeValueAsString | 298.8 | 15.86 | 356.3 | 2.807 | 2.880 | 3.109 | 42.8 | baseline |
| write | corpus | Haus.writeAll (minimised, a stream) | 604.3 | 7.81 | 723.0 | 1.383 | 1.395 | 1.406 | 32.8 | 2.0× faster |
| write | per doc | ObjectMapper.writeValueAsString | 349.6 | 13.55 | 417.0 | 2.398 | 2.411 | 2.534 | 25.8 | baseline |
| write | per doc | Haus.write (minimised) | 513.1 | 9.20 | 614.0 | 1.629 | 1.642 | 1.653 | 34.5 | 1.47× faster |
| write | per doc | Haus.write (compact) | 505.3 | 10.28 | 549.6 | 1.820 | 1.835 | 1.894 | 39.9 | 1.32× faster |
| write | per doc | SchemaType.encode + Haus.write (minimised) (typed) | 378.3 | 12.48 | 452.7 | 2.209 | 2.225 | 2.303 | 22.9 | 1.09× faster |
| write | per doc | ObjectMapper.writeValueAsString (members sorted) | 251.1 | 18.86 | 299.5 | 3.339 | 3.373 | 3.498 | 32.8 | 1.39× slower |
| write | per doc | Haus.canonical | 226.4 | 20.85 | 270.9 | 3.691 | 3.735 | 3.964 | 38.0 | 1.54× slower |

### Zig

unknown (4 cores, 0 GB), linux 6.8.0-155-generic x64, zig 0.17.1 (fast). own timer (std.Io awake clock): warm-up, then equal batches, 3000 ms per task after 1000 ms warm-up.
p75 and p99 are over the samples (each the mean of a batch of calls). gh-archive is not measured (personal data). std.json's `Value` wrote 0 documents back as another document (numbers as i64 or f64).

| Task | Input | Implementation | MB/s | µs / doc | ops/s | mean ms | p75 ms | p99 ms | vs JSON |
|---|---|---|---:|---:|---:|---:|---:|---:|---|
| parse | corpus | std.json.parseFromSlice (Value) | 67.7 | 69.97 | 80.8 | 12.384 | 12.372 | 13.434 | baseline |
| parse | corpus | haus.parseAll | 197.3 | 23.94 | 236.0 | 4.237 | 4.245 | 4.511 | 2.9× faster |
| parse | per doc | std.json.parseFromSlice (Value) | 63.4 | 74.70 | 75.6 | 13.222 | 13.215 | 14.268 | baseline |
| parse | per doc | haus.parse | 351.9 | 13.42 | 421.1 | 2.375 | 2.375 | 2.522 | 5.6× faster |
| typed | corpus | haus.parseAll + decoding.decode | 106.9 | 44.19 | 127.8 | 7.822 | 7.844 | 7.915 | 1.58× faster |
| typed | per doc | decoding.decodeText (parse + decode) | 109.2 | 43.22 | 130.7 | 7.650 | 7.673 | 7.753 | 1.73× faster |
| write | corpus | std.json.Stringify.valueAlloc | 297.9 | 15.90 | 355.3 | 2.815 | 2.834 | 3.006 | baseline |
| write | corpus | haus.stringifyAll minimised (stream) | 373.5 | 12.64 | 446.8 | 2.238 | 2.237 | 2.443 | 1.26× faster |
| write | per doc | std.json.Stringify.valueAlloc | 366.5 | 12.92 | 437.2 | 2.287 | 2.288 | 2.446 | baseline |
| write | per doc | haus.stringify minimised | 500.7 | 9.43 | 599.3 | 1.669 | 1.661 | 1.866 | 1.37× faster |
| write | per doc | haus.stringify compact | 550.0 | 9.44 | 598.2 | 1.672 | 1.673 | 1.821 | 1.37× faster |
| write | per doc | decoding.encode + haus.stringify minimised (typed) | 127.1 | 37.14 | 152.1 | 6.574 | 6.577 | 7.291 | 2.9× slower |

### Swift

AMD EPYC-Milan Processor (4 cores, 15 GB), linux 6.8.0-155-generic x64, swift 6.4.2 (release), swift-foundation. own timer (ContinuousClock): warm-up, then equal batches, 3000 ms per task after 1000 ms warm-up.
p75 and p99 are over the samples (each the mean of a batch of calls). gh-archive is not measured (personal data). The rows with the Swift types (haus's Codable support, JSONDecoder, JSONEncoder) are to be compared with each other: "vs JSON" is against JSONSerialization. JSONSerialization wrote 0 documents back as another document (floating-point numbers as Double).

| Task | Input | Implementation | MB/s | µs / doc | ops/s | mean ms | p75 ms | p99 ms | vs JSON |
|---|---|---|---:|---:|---:|---:|---:|---:|---|
| parse | corpus | JSONSerialization.jsonObject | 37.1 | 127.73 | 44.2 | 22.609 | 22.905 | 23.609 | baseline |
| parse | corpus | parseAll | 95.3 | 49.55 | 114.0 | 8.771 | 8.835 | 8.966 | 2.6× faster |
| parse | per doc | JSONSerialization.jsonObject | 18.3 | 258.45 | 21.9 | 45.745 | 45.874 | 45.958 | baseline |
| parse | per doc | parse | 97.1 | 48.62 | 116.2 | 8.605 | 8.633 | 9.144 | 5.3× faster |
| typed | corpus | parseAll + SchemaType.decode | 58.9 | 80.14 | 70.5 | 14.185 | 14.204 | 15.517 | 1.59× faster |
| typed | per doc | parse + SchemaType.decode | 59.8 | 78.92 | 71.6 | 13.968 | 13.973 | 15.024 | 3.3× faster |
| typed | per doc | JSONDecoder into the Swift types | 21.8 | 217.50 | 26.0 | 38.497 | 38.596 | 40.145 | 1.19× faster |
| typed | per doc | parse + SchemaType.decode into the Swift types | 25.2 | 187.16 | 30.2 | 33.128 | 33.162 | 35.458 | 1.38× faster |
| write | corpus | JSONSerialization.data | 6.3 | 754.72 | 7.5 | 133.586 | 134.331 | 141.727 | baseline |
| write | corpus | stringifyAll minimised (stream) | 150.2 | 31.44 | 179.7 | 5.564 | 5.656 | 5.852 | 24.0× faster |
| write | per doc | JSONSerialization.data | 5.5 | 854.86 | 6.6 | 151.311 | 151.916 | 158.467 | baseline |
| write | per doc | stringify minimised | 200.7 | 23.52 | 240.2 | 4.164 | 4.147 | 4.641 | 36.3× faster |
| write | per doc | stringify compact | 213.7 | 24.30 | 232.5 | 4.302 | 4.292 | 4.734 | 35.2× faster |
| write | per doc | SchemaType.encode + stringify minimised (typed) | 87.6 | 53.87 | 104.9 | 9.536 | 9.546 | 10.377 | 15.9× faster |
| write | per doc | JSONEncoder of the Swift types (typed) | 26.9 | 175.99 | 32.1 | 31.150 | 31.250 | 31.397 | 4.9× faster |
| write | per doc | SchemaType.encode of the Swift types + stringify minimised (typed) | 25.4 | 185.85 | 30.4 | 32.895 | 32.955 | 33.289 | 4.6× faster |

### OCaml

AMD EPYC-Milan Processor (4 cores, 15 GB), linux 6.8.0-155-generic x64, ocaml 5.4.0 (ocamlopt), GC between tasks: yes. own timer (Unix.gettimeofday): warm-up, then equal batches, 3000 ms per task after 1000 ms warm-up.
p75 and p99 are over the samples (each the mean of a batch of calls). gh-archive is not measured (personal data). Yojson wrote 95 documents back as another document (floating-point numbers as float).

| Task | Input | Implementation | MB/s | µs / doc | ops/s | mean ms | p75 ms | p99 ms | vs JSON |
|---|---|---|---:|---:|---:|---:|---:|---:|---|
| parse | corpus | Yojson.Safe.from_string | 63.9 | 74.13 | 76.2 | 13.120 | 13.286 | 14.384 | baseline |
| parse | corpus | Parser.parse_all | 76.3 | 61.87 | 91.3 | 10.952 | 11.043 | 11.685 | 1.20× faster |
| parse | per doc | Yojson.Safe.from_string | 86.3 | 54.91 | 102.9 | 9.719 | 9.872 | 10.498 | baseline |
| parse | per doc | Parser.parse | 115.8 | 40.75 | 138.6 | 7.213 | 7.289 | 7.553 | 1.35× faster |
| typed | corpus | Parser.parse_all + Decode.decode_value | 64.6 | 73.16 | 77.2 | 12.949 | 13.116 | 14.189 | ≈ equal |
| typed | per doc | Parser.parse + Decode.decode_value | 96.2 | 49.08 | 115.1 | 8.688 | 8.794 | 9.532 | 1.12× faster |
| write | corpus | Yojson.Safe.to_string | 63.2 | 74.97 | 75.4 | 13.270 | 13.385 | 14.452 | baseline |
| write | corpus | Layout.write_all minimised (stream) | 325.1 | 14.53 | 389.0 | 2.571 | 2.614 | 2.847 | 5.2× faster |
| write | per doc | Yojson.Safe.to_string | 61.6 | 76.87 | 73.5 | 13.606 | 13.721 | 13.995 | baseline |
| write | per doc | Layout.write minimised | 293.2 | 16.10 | 350.9 | 2.850 | 2.880 | 3.157 | 4.8× faster |
| write | per doc | Layout.write compact | 308.0 | 16.86 | 335.1 | 2.984 | 3.084 | 3.136 | 4.6× faster |
| write | per doc | Decode.encode + Layout.write minimised (typed) | 81.0 | 58.28 | 96.9 | 10.315 | 10.419 | 10.750 | 1.32× faster |

### Roc

AMD EPYC-Milan Processor (4 cores, 15 GB), linux 6.8.0-155-generic x64, roc 0.1.0 (speed). own timer (basic-cli's Monotonic): warm-up, then equal batches, 3000 ms per task after 1000 ms warm-up.
p75 and p99 are over the samples (each the mean of a batch of calls). gh-archive is not measured (personal data); a source whose schema `haus-gen roc` refuses has no typed tasks. No JSON to compare with: Roc's `Json` only reads JSON into a program's own types.

| Task | Input | Implementation | MB/s | µs / doc | ops/s | mean ms | p75 ms | p99 ms | vs JSON |
|---|---|---|---:|---:|---:|---:|---:|---:|---:|
| parse | corpus | Value.parse_all | 32.5 | 145.15 | 38.9 | 25.692 | 25.762 | 27.212 |  |
| parse | per doc | Value.parse | 34.1 | 138.24 | 40.9 | 24.468 | 24.543 | 25.758 |  |
| typed | corpus | Value.parse_all + generated decoder | 21.8 | 216.95 | 26.0 | 38.400 | 38.527 | 40.894 |  |
| typed | per doc | Decode.one + generated decoder | 23.1 | 204.07 | 27.7 | 36.120 | 36.210 | 38.353 |  |
| write | corpus | Encode.stream_minimised | 38.1 | 123.90 | 45.6 | 21.931 | 21.993 | 23.096 |  |
| write | per doc | Encode.minimised | 38.3 | 123.33 | 45.8 | 21.830 | 21.921 | 22.607 |  |
| write | per doc | Encode.to_str (compact) | 41.0 | 126.70 | 44.6 | 22.425 | 22.463 | 23.800 |  |
| write | per doc | generated encoder + Encode.minimised (typed) | 12.4 | 381.75 | 14.8 | 67.570 | 67.503 | 72.007 |  |

### Blood

AMD EPYC-Milan Processor (4 cores, 15 GB), linux 6.8.0-155-generic x64, blood 0.0.23 (release). own timer (std.sys.Clock.now): warm-up, then equal batches, 1500 ms per task after 500 ms warm-up.
p75 and p99 are over the samples (each the mean of a batch of calls). gh-archive is not measured (personal data). std.json's `Value` wrote 0 documents back as another text (it keeps numbers as they are written).

| Task | Input | Implementation | MB/s | µs / doc | ops/s | mean ms | p75 ms | p99 ms | vs JSON |
|---|---|---|---:|---:|---:|---:|---:|---:|---|
| parse | corpus | std.json.decode (Value) | 485.6 | 9.76 | 579.1 | 1.727 | 1.738 | 1.772 | baseline |
| parse | corpus | haus.parse_all | 252.1 | 18.74 | 301.5 | 3.316 | 3.339 | 3.405 | 1.92× slower |
| parse | per doc | std.json.decode (Value) | 589.2 | 8.04 | 702.8 | 1.423 | 1.418 | 1.586 | baseline |
| parse | per doc | haus.parse | 249.1 | 18.95 | 298.2 | 3.354 | 3.358 | 3.370 | 2.4× slower |
| typed | corpus | haus.parse_all + decode_value_with | 142.6 | 33.12 | 170.6 | 5.863 | 5.924 | 6.614 | 3.4× slower |
| typed | per doc | haus.parse + decode_value_with | 142.3 | 33.18 | 170.3 | 5.873 | 5.882 | 5.949 | 4.1× slower |
| write | corpus | std.json.encode | 960.2 | 4.93 | 1145.1 | 0.873 | 0.867 | 1.029 | baseline |
| write | corpus | haus.stringify_all minimised (stream) | 750.3 | 6.29 | 897.6 | 1.114 | 1.128 | 1.159 | 1.28× slower |
| write | per doc | std.json.encode | 954.6 | 4.96 | 1138.6 | 0.878 | 0.876 | 1.024 | baseline |
| write | per doc | haus.stringify minimised | 715.2 | 6.60 | 856.0 | 1.168 | 1.173 | 1.183 | 1.33× slower |
| write | per doc | haus.stringify compact | 756.8 | 6.86 | 823.2 | 1.215 | 1.208 | 1.418 | 1.38× slower |
| write | per doc | haus.encode_decoded + stringify minimised (typed) | 205.9 | 22.93 | 246.4 | 4.058 | 4.101 | 4.181 | 4.6× slower |

