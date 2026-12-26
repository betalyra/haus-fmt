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
| parse | corpus | 142.7 | 3.1× slower | 259.2 | 1.12× slower | 317.7 | 2.8× faster | 129.1 | 1.35× slower | 515.0 | ≈ equal | 269.2 | 1.73× faster |
| parse | per doc | 148.1 | 3.5× slower | 254.7 | 1.23× slower | 295.4 | 2.7× faster | 109.9 | 1.83× slower | 500.3 | ≈ equal | 387.4 | 1.64× faster |
| typed | corpus | 90.6 | 4.9× slower | 117.7 | 2.5× slower | 241.2 | 2.1× faster | 72.3 | 2.4× slower | 323.0 | 1.66× slower | 155.6 | ≈ equal |
| typed | per doc | 137.2 | 3.8× slower | 112.0 | 2.8× slower | 226.0 | 2.1× faster | 97.5 | 2.1× slower | 322.5 | 1.57× slower | 180.7 | 1.30× slower |
| write minimised | corpus | 243.5 | 1.94× slower | 1037.9 | 1.32× slower | 908.9 | 3.3× faster |  |  | 594.0 | 1.07× faster | 337.3 | 1.21× slower |
| write minimised | per doc | 333.3 | 2.9× slower | 1078.4 | ≈ equal | 789.9 | 3.9× faster |  |  | 668.0 | 1.05× faster | 392.7 | 1.22× slower |
| write compact | per doc | 348.3 | 2.9× slower | 1198.9 | ≈ equal | 811.1 | 3.9× faster |  |  | 654.0 | ≈ equal | 406.7 | 1.23× slower |
| write canonical | corpus |  |  |  |  |  |  | 294.6 | ≈ equal |  |  |  |  |
| write canonical | per doc |  |  |  |  |  |  | 322.5 | 1.50× faster | 445.7 | 1.42× slower |  |  |

### TypeScript

AMD EPYC-Milan Processor (4 cores, 15 GB), linux 6.8.0-155-generic x64, node 26.13.1, GC between tasks: yes. tinybench 6.2.3, 2000 ms per task after 500 ms warm-up.
JSON.parse → JSON.stringify changed the text of 6 documents (numbers a JS number can't hold exactly).

| Task | Input | Implementation | MB/s | µs / doc | ops/s | mean ms | p75 ms | p99 ms | vs JSON |
|---|---|---|---:|---:|---:|---:|---:|---:|---|
| parse | corpus | JSON.parse | 458.8 | 3.33 | 566.2 | 1.774 | 1.759 | 2.378 | baseline |
| parse | corpus | haus parseAll | 142.7 | 10.44 | 190.4 | 5.556 | 5.034 | 12.831 | 3.1× slower |
| parse | per doc | JSON.parse | 535.0 | 2.86 | 659.8 | 1.520 | 1.508 | 1.846 | baseline |
| parse | per doc | haus parse | 148.1 | 10.04 | 196.9 | 5.343 | 4.916 | 10.951 | 3.5× slower |
| typed | corpus | JSON.parse + Zod | 147.3 | 10.39 | 187.2 | 5.525 | 5.679 | 10.504 | 3.1× slower |
| typed | corpus | JSON.parse + Ajv | 265.3 | 5.77 | 338.4 | 3.068 | 3.362 | 6.494 | 1.73× slower |
| typed | corpus | JSON.parse + TypeBox | 244.4 | 6.26 | 307.4 | 3.330 | 3.568 | 6.219 | 1.88× slower |
| typed | corpus | haus parseAll + decode | 90.6 | 16.45 | 120.4 | 8.751 | 9.336 | 19.977 | 4.9× slower |
| typed | per doc | JSON.parse + Zod | 191.6 | 7.98 | 238.1 | 4.244 | 4.240 | 6.553 | 2.8× slower |
| typed | per doc | JSON.parse + Ajv | 326.6 | 4.68 | 403.0 | 2.490 | 2.475 | 2.990 | 1.64× slower |
| typed | per doc | JSON.parse + TypeBox | 275.9 | 5.54 | 340.3 | 2.948 | 2.928 | 3.547 | 1.94× slower |
| typed | per doc | haus parse + decode (h.parse) | 137.2 | 10.85 | 187.7 | 5.770 | 5.198 | 11.946 | 3.8× slower |
| write | corpus | JSON.stringify | 485.8 | 3.15 | 601.4 | 1.675 | 1.640 | 2.473 | baseline |
| write | corpus | fast-json-stringify | 229.3 | 6.42 | 322.0 | 3.414 | 3.869 | 7.281 | 2.0× slower |
| write | corpus | haus format minimised | 243.5 | 6.12 | 314.8 | 3.255 | 3.112 | 4.629 | 1.94× slower |
| write | corpus | haus h.stringify minimised (typed) | 221.1 | 6.49 | 308.3 | 3.452 | 3.052 | 6.432 | 2.1× slower |
| write | per doc | JSON.stringify | 981.7 | 1.56 | 1224.9 | 0.828 | 0.861 | 1.547 | baseline |
| write | per doc | fast-json-stringify | 336.6 | 4.37 | 433.7 | 2.324 | 2.284 | 3.386 | 2.8× slower |
| write | per doc | haus stringify minimised | 333.3 | 4.46 | 424.9 | 2.375 | 2.348 | 2.826 | 2.9× slower |
| write | per doc | haus h.stringify minimised (typed) | 244.8 | 5.85 | 325.2 | 3.113 | 3.044 | 4.945 | 3.8× slower |
| write | per doc | haus stringify compact | 348.3 | 4.47 | 425.1 | 2.379 | 2.352 | 2.800 | 2.9× slower |

haus typed against JSON with the same schema (TypeScript): the validators and the writer are built from the JSON Schema convert derives from the haus schema (`corpus/<source>.schema.json`). Before timing, every validator accepted every document and rejected 5 mutated (type), 5 mutated (missing), 5 mutated (enum), 5 mutated (format); the typed haus write writes other text than the document (members in the schema's order, members it doesn't list dropped) for 176 documents, fast-json-stringify writes other text than JSON.stringify for 246. zod 4.6.7, ajv 8.20.0, ajv-formats 3.0.1, typebox 1.4.4, fast-json-stringify 7.3.1.

| Task | Input | haus | JSON | JSON MB/s | haus MB/s | haus vs JSON |
|---|---|---|---|---:|---:|---|
| typed (parse + check) | corpus | haus parseAll + decode | JSON.parse | 458.8 | 90.6 | 4.9× slower |
| typed (parse + check) | corpus | haus parseAll + decode | JSON.parse + Zod | 147.3 | 90.6 | 1.58× slower |
| typed (parse + check) | corpus | haus parseAll + decode | JSON.parse + Ajv | 265.3 | 90.6 | 2.9× slower |
| typed (parse + check) | corpus | haus parseAll + decode | JSON.parse + TypeBox | 244.4 | 90.6 | 2.6× slower |
| typed (parse + check) | per doc | haus parse + decode (h.parse) | JSON.parse | 535.0 | 137.2 | 3.8× slower |
| typed (parse + check) | per doc | haus parse + decode (h.parse) | JSON.parse + Zod | 191.6 | 137.2 | 1.36× slower |
| typed (parse + check) | per doc | haus parse + decode (h.parse) | JSON.parse + Ajv | 326.6 | 137.2 | 2.3× slower |
| typed (parse + check) | per doc | haus parse + decode (h.parse) | JSON.parse + TypeBox | 275.9 | 137.2 | 1.96× slower |
| typed write | corpus | haus h.stringify minimised (typed) | JSON.stringify | 485.8 | 221.1 | 2.1× slower |
| typed write | corpus | haus h.stringify minimised (typed) | fast-json-stringify | 229.3 | 221.1 | ≈ equal |
| typed write | per doc | haus h.stringify minimised (typed) | JSON.stringify | 981.7 | 244.8 | 3.8× slower |
| typed write | per doc | haus h.stringify minimised (typed) | fast-json-stringify | 336.6 | 244.8 | 1.34× slower |

### Rust

AMD EPYC-Milan Processor (4 cores, 15 GB), linux 6.8.0-155-generic x64, rustc 1.99.0 (b940084d7 2026-09-28). criterion 0.8.2, 3000 ms per task after 1000 ms warm-up.
p75 and p99 are over criterion's samples (each the mean of a batch of calls). serde_json's `Value` wrote 0 documents back as another document (numbers in another spelling; it also sorts members, which isn't counted).

| Task | Input | Implementation | MB/s | µs / doc | ops/s | mean ms | p75 ms | p99 ms | vs JSON |
|---|---|---|---:|---:|---:|---:|---:|---:|---|
| parse | corpus | serde_json::from_str (Value) | 298.5 | 5.12 | 366.8 | 2.726 | 2.738 | 2.846 | baseline |
| parse | corpus | haus::parse | 259.2 | 5.75 | 327.0 | 3.058 | 3.064 | 3.104 | 1.12× slower |
| parse | per doc | serde_json::from_str (Value) | 321.9 | 4.75 | 395.8 | 2.526 | 2.537 | 2.550 | baseline |
| parse | per doc | haus::parse | 254.7 | 5.84 | 321.8 | 3.107 | 3.113 | 3.243 | 1.23× slower |
| typed | corpus | haus::parse + Schema::decode | 117.7 | 12.66 | 148.5 | 6.735 | 6.746 | 6.836 | 2.5× slower |
| typed | per doc | haus::parse + Schema::decode | 112.0 | 13.29 | 141.5 | 7.068 | 7.077 | 7.242 | 2.8× slower |
| write | corpus | serde_json::to_string | 1406.7 | 1.09 | 1728.5 | 0.579 | 0.583 | 0.600 | baseline |
| write | corpus | haus::to_string_minimised (stream) | 1037.9 | 1.44 | 1309.5 | 0.764 | 0.773 | 0.944 | 1.32× slower |
| write | per doc | serde_json::to_string | 1126.5 | 1.36 | 1385.2 | 0.722 | 0.726 | 0.772 | baseline |
| write | per doc | haus::to_string_minimised | 1078.4 | 1.38 | 1362.4 | 0.734 | 0.735 | 0.745 | ≈ equal |
| write | per doc | haus::to_string (compact) | 1198.9 | 1.30 | 1446.9 | 0.691 | 0.693 | 0.701 | ≈ equal |

### Go

AMD EPYC-Milan Processor (4 cores, 15 GB), linux 6.8.0-155-generic x64, go1.27.4, GC between tasks: yes. testing.Benchmark (b.Loop), 3000 ms per task after 1000 ms warm-up.
p75 and p99 are over the samples (each the mean of one testing.Benchmark run); allocations are testing's (-benchmem). encoding/json through `any` wrote 6 documents back as another document (numbers as float64; it also sorts members, which isn't counted).

| Task | Input | Implementation | MB/s | µs / doc | ops/s | mean ms | p75 ms | p99 ms | allocs / doc | KB allocated / doc | vs JSON |
|---|---|---|---:|---:|---:|---:|---:|---:|---:|---:|---|
| parse | corpus | encoding/json Unmarshal into any | 118.5 | 12.91 | 145.6 | 6.870 | 6.963 | 7.001 | 116 | 5.7 | baseline |
| parse | corpus | goccy/go-json Unmarshal into any | 398.4 | 3.84 | 489.5 | 2.043 | 2.053 | 2.068 | 95 | 4.4 | 3.4× faster |
| parse | corpus | haus.ParseAll | 317.7 | 4.69 | 400.8 | 2.495 | 2.530 | 2.596 | 50 | 5.3 | 2.8× faster |
| parse | per doc | encoding/json Unmarshal into any | 112.4 | 13.60 | 138.2 | 7.236 | 7.326 | 7.393 | 117 | 5.7 | baseline |
| parse | per doc | goccy/go-json Unmarshal into any | 390.0 | 3.92 | 479.5 | 2.086 | 2.102 | 2.121 | 96 | 4.4 | 3.5× faster |
| parse | per doc | haus.Parse | 295.4 | 5.04 | 373.2 | 2.679 | 2.693 | 2.717 | 52 | 5.4 | 2.7× faster |
| typed | corpus | haus.ParseAll + Type.Decode | 241.2 | 6.18 | 304.3 | 3.286 | 3.313 | 3.358 | 52 | 5.6 | 2.1× faster |
| typed | per doc | encoding/json Unmarshal into the Go types | 194.1 | 7.87 | 238.7 | 4.189 | 4.331 | 4.424 | 37 | 2.4 | 1.73× faster |
| typed | per doc | goccy/go-json Unmarshal into the Go types | 461.9 | 3.31 | 567.9 | 1.761 | 1.784 | 1.812 | 42 | 2.9 | 4.1× faster |
| typed | per doc | haus Type.Parse (haus.Parse + Type.Decode) | 226.0 | 6.58 | 285.6 | 3.502 | 3.548 | 3.711 | 53 | 5.7 | 2.1× faster |
| write | corpus | encoding/json Marshal of any | 286.9 | 5.33 | 352.3 | 2.838 | 2.918 | 2.976 | 1 | 1.7 | baseline |
| write | corpus | goccy/go-json Marshal of any | 520.6 | 2.94 | 639.4 | 1.564 | 1.592 | 1.627 | 0 | 1.5 | 1.81× faster |
| write | corpus | haus.FormatValues (minimised, a stream) | 908.9 | 1.64 | 1146.7 | 0.872 | 0.890 | 0.950 | 0 | 1.5 | 3.3× faster |
| write | per doc | encoding/json Marshal of any | 205.8 | 7.43 | 253.0 | 3.953 | 3.972 | 4.069 | 21 | 4.3 | baseline |
| write | per doc | goccy/go-json Marshal of any | 485.4 | 3.15 | 596.6 | 1.676 | 1.712 | 1.777 | 1 | 1.6 | 2.4× faster |
| write | per doc | encoding/json Marshal of the Go types | 325.3 | 4.51 | 416.8 | 2.399 | 2.417 | 2.456 | 5 | 3.8 | 1.65× faster |
| write | per doc | goccy/go-json Marshal of the Go types | 740.6 | 1.98 | 948.8 | 1.054 | 1.073 | 1.106 | 1 | 1.5 | 3.8× faster |
| write | per doc | haus.FormatValue (minimised) | 789.9 | 1.88 | 997.3 | 1.003 | 1.016 | 1.061 | 1 | 1.5 | 3.9× faster |
| write | per doc | haus.FormatValue (compact) | 811.1 | 1.92 | 978.3 | 1.022 | 1.031 | 1.058 | 1 | 1.6 | 3.9× faster |
| write | per doc | haus Type.Format minimised (typed: Type.Encode + FormatValue in one pass) | 512.5 | 2.80 | 672.1 | 1.488 | 1.511 | 1.567 | 2 | 1.5 | 2.7× faster |

haus typed against JSON with the same schema (Go): the Go types (decoded and encoded by encoding/json and by goccy/go-json) are generated from the JSON Schema convert derives from the haus schema (`corpus/<source>.schema.json`). Before timing, every baseline accepted every document and rejected 0 of 5 mutated (enum), 5 of 5 mutated (format), 0 of 5 mutated (missing), 5 of 5 mutated (type); the typed haus write writes other text than the document (members in the schema's order, members it doesn't list dropped) for 35 documents, encoding/json's write of the Go types other text than the document for 244; the typed JSON round trip (decode into the Go types, encode) gives the members the schema lists with the same values, but encoding/json rounds numbers in 0, respells date-times in 4 and drops optional members that are null in 54 documents; goccy/go-json rounds numbers in 0, respells date-times in 4 and drops optional members that are null in 54 documents. encoding/json go1.27.4, goccy/go-json v0.12.0.

| Task | Input | haus | JSON | JSON MB/s | haus MB/s | haus vs JSON |
|---|---|---|---|---:|---:|---:|
| typed (parse + check) | corpus | haus.ParseAll + Type.Decode | encoding/json Unmarshal into any | 118.5 | 241.2 | 2.1× faster |
| typed (parse + check) | corpus | haus.ParseAll + Type.Decode | goccy/go-json Unmarshal into any | 398.4 | 241.2 | 1.61× slower |
| typed (parse + check) | per doc | haus Type.Parse (haus.Parse + Type.Decode) | encoding/json Unmarshal into any | 112.4 | 226.0 | 2.1× faster |
| typed (parse + check) | per doc | haus Type.Parse (haus.Parse + Type.Decode) | goccy/go-json Unmarshal into any | 390.0 | 226.0 | 1.68× slower |
| typed (parse + check) | per doc | haus Type.Parse (haus.Parse + Type.Decode) | encoding/json Unmarshal into the Go types | 194.1 | 226.0 | 1.20× faster |
| typed (parse + check) | per doc | haus Type.Parse (haus.Parse + Type.Decode) | goccy/go-json Unmarshal into the Go types | 461.9 | 226.0 | 1.99× slower |

### Python

AMD EPYC-Milan Processor (4 cores, 15 GB), linux 6.8.0-155-generic x64, CPython 3.14.10, GC between tasks: yes. time.perf_counter_ns (equal batches), 3000 ms per task after 500 ms warm-up.
p75 and p99 are over the samples (each the mean of a batch of calls). The Python binding has no compact or minimised writer yet: haus's write is `haus.canonical` (minimised, keys sorted). json.loads → json.dumps wrote 0 documents back as another document (numbers as float).

| Task | Input | Implementation | MB/s | µs / doc | ops/s | mean ms | p75 ms | p99 ms | vs JSON |
|---|---|---|---:|---:|---:|---:|---:|---:|---|
| parse | corpus | json.loads | 179.5 | 8.52 | 220.6 | 4.533 | 4.307 | 5.620 | baseline |
| parse | corpus | orjson.loads | 374.1 | 4.09 | 459.7 | 2.175 | 2.512 | 2.740 | 2.1× faster |
| parse | corpus | haus.parse_all | 129.1 | 11.54 | 162.9 | 6.139 | 5.924 | 8.031 | 1.35× slower |
| parse | per doc | json.loads | 207.2 | 7.38 | 254.7 | 3.926 | 3.802 | 5.007 | baseline |
| parse | per doc | orjson.loads | 357.3 | 4.28 | 439.3 | 2.276 | 2.609 | 2.810 | 1.72× faster |
| parse | per doc | haus.parse | 109.9 | 13.53 | 138.9 | 7.199 | 8.425 | 8.674 | 1.83× slower |
| typed | corpus | haus.parse_all + SchemaType.decode | 72.3 | 20.60 | 91.3 | 10.957 | 10.799 | 13.690 | 2.4× slower |
| typed | per doc | SchemaType.parse | 97.5 | 15.26 | 123.2 | 8.116 | 7.729 | 9.878 | 2.1× slower |
| typed | per doc | pydantic TypeAdapter.validate_json (strict) | 156.2 | 9.79 | 192.1 | 5.206 | 5.849 | 5.944 | 1.33× slower |
| typed | per doc | msgspec.json.Decoder(type).decode | 449.5 | 3.40 | 552.7 | 1.809 | 1.688 | 2.364 | 2.2× faster |
| write | corpus | json.dumps | 301.2 | 5.08 | 370.1 | 2.702 | 2.711 | 2.726 | baseline |
| write | corpus | orjson.dumps | 2550.2 | 0.60 | 3133.6 | 0.319 | 0.321 | 0.328 | 8.5× faster |
| write | corpus | haus.canonical (each, a stream) | 294.6 | 5.06 | 371.7 | 2.690 | 2.697 | 2.720 | ≈ equal |
| write | per doc | json.dumps | 220.7 | 6.93 | 271.3 | 3.686 | 3.695 | 3.732 | baseline |
| write | per doc | orjson.dumps | 2146.6 | 0.71 | 2639.4 | 0.379 | 0.380 | 0.381 | 9.7× faster |
| write | per doc | haus.canonical | 322.5 | 4.61 | 407.4 | 2.454 | 2.462 | 2.484 | 1.50× faster |
| write | per doc | SchemaType.canonical (typed) | 39.2 | 36.54 | 51.4 | 19.438 | 19.556 | 19.725 | 5.3× slower |
| write | per doc | pydantic TypeAdapter.dump_json (typed) | 349.5 | 4.21 | 446.6 | 2.239 | 2.246 | 2.264 | 1.65× faster |
| write | per doc | msgspec.json.Encoder.encode (typed) | 1156.6 | 1.27 | 1478.1 | 0.677 | 0.679 | 0.683 | 5.4× faster |

haus typed against JSON with the same schema (Python): the validators and the writer are built from the JSON Schema convert derives from the haus schema (`corpus/<source>.schema.json`). Before timing, every validator accepted every document and rejected 5 mutated (type), 5 mutated (missing), 5 mutated (enum), 5 mutated (format); the typed haus write writes other text than the document (members in the schema's order, members it doesn't list dropped) for 35 documents, pydantic or msgspec writes other text than the document for 190. orjson 3.13.0, pydantic 2.14.3, msgspec 0.22.0.

| Task | Input | haus | JSON | JSON MB/s | haus MB/s | haus vs JSON |
|---|---|---|---|---:|---:|---:|
| typed (parse + check) | corpus | haus.parse_all + SchemaType.decode | json.loads | 179.5 | 72.3 | 2.4× slower |
| typed (parse + check) | corpus | haus.parse_all + SchemaType.decode | orjson.loads | 374.1 | 72.3 | 5.0× slower |
| typed (parse + check) | per doc | SchemaType.parse | json.loads | 207.2 | 97.5 | 2.1× slower |
| typed (parse + check) | per doc | SchemaType.parse | orjson.loads | 357.3 | 97.5 | 3.6× slower |
| typed (parse + check) | per doc | SchemaType.parse | pydantic TypeAdapter.validate_json (strict) | 156.2 | 97.5 | 1.56× slower |
| typed (parse + check) | per doc | SchemaType.parse | msgspec.json.Decoder(type).decode | 449.5 | 97.5 | 4.5× slower |
| typed write | per doc | SchemaType.canonical (typed) | json.dumps | 220.7 | 39.2 | 5.3× slower |
| typed write | per doc | SchemaType.canonical (typed) | orjson.dumps | 2146.6 | 39.2 | 51.3× slower |
| typed write | per doc | SchemaType.canonical (typed) | pydantic TypeAdapter.dump_json (typed) | 349.5 | 39.2 | 8.7× slower |
| typed write | per doc | SchemaType.canonical (typed) | msgspec.json.Encoder.encode (typed) | 1156.6 | 39.2 | 28.7× slower |

### JVM

AMD EPYC-Milan Processor (4 cores, 15 GB), linux 6.8.0-155-generic x64, java 25.0.5.1+2-LTS (OpenJDK 64-Bit Server VM, Eclipse Adoptium), GC between tasks: yes. JMH 1.37 (average time; 1 round, a fork per task and round), 3000 ms per task after 2000 ms warm-up.
p75 and p99 are over the samples (each the mean of one JMH iteration, of every round); bytes allocated are JMH's gc profiler's (gc.alloc.rate.norm), the number of allocations isn't counted. Jackson's `JsonNode` tree wrote 0 documents back as another document (floating-point numbers as double).

| Task | Input | Implementation | MB/s | µs / doc | ops/s | mean ms | p75 ms | p99 ms | KB allocated / doc | vs JSON |
|---|---|---|---:|---:|---:|---:|---:|---:|---:|---|
| parse | corpus | ObjectMapper.readTree (JsonNode) | 550.7 | 2.78 | 676.7 | 1.478 | 1.501 | 1.534 | 4.6 | baseline |
| parse | corpus | Haus.parseAll | 515.0 | 2.89 | 649.8 | 1.539 | 1.544 | 1.596 | 6.2 | ≈ equal |
| parse | per doc | ObjectMapper.readTree (JsonNode) | 521.8 | 2.93 | 641.6 | 1.559 | 1.578 | 1.634 | 5.4 | baseline |
| parse | per doc | Haus.parse | 500.3 | 2.97 | 632.1 | 1.582 | 1.589 | 1.650 | 6.9 | ≈ equal |
| typed | corpus | Haus.parseAll + SchemaType.decode | 323.0 | 4.61 | 407.6 | 2.454 | 2.472 | 2.556 | 7.2 | 1.66× slower |
| typed | per doc | Haus.parse + SchemaType.decode | 322.5 | 4.61 | 407.5 | 2.454 | 2.475 | 2.554 | 7.9 | 1.57× slower |
| write | corpus | ObjectMapper.writeValueAsString | 569.4 | 2.69 | 699.7 | 1.429 | 1.425 | 1.471 | 10.4 | baseline |
| write | corpus | Haus.writeAll (minimised, a stream) | 594.0 | 2.51 | 749.5 | 1.334 | 1.337 | 1.353 | 11.6 | 1.07× faster |
| write | per doc | ObjectMapper.writeValueAsString | 651.4 | 2.35 | 800.9 | 1.249 | 1.252 | 1.279 | 2.9 | baseline |
| write | per doc | Haus.write (minimised) | 668.0 | 2.23 | 843.3 | 1.186 | 1.184 | 1.259 | 5.9 | 1.05× faster |
| write | per doc | Haus.write (compact) | 654.0 | 2.38 | 788.8 | 1.268 | 1.266 | 1.352 | 6.2 | ≈ equal |
| write | per doc | SchemaType.encode + Haus.write (minimised) (typed) | 315.7 | 4.54 | 414.0 | 2.416 | 2.420 | 2.462 | 6.5 | 1.93× slower |
| write | per doc | ObjectMapper.writeValueAsString (members sorted) | 406.9 | 3.76 | 500.3 | 1.999 | 2.006 | 2.037 | 4.5 | 1.60× slower |
| write | per doc | Haus.canonical | 445.7 | 3.34 | 563.1 | 1.776 | 1.786 | 1.868 | 6.3 | 1.42× slower |

### Zig

unknown (4 cores, 0 GB), linux 6.8.0-155-generic x64, zig 0.17.1 (fast). own timer (std.Io awake clock): warm-up, then equal batches, 3000 ms per task after 1000 ms warm-up.
p75 and p99 are over the samples (each the mean of a batch of calls). gh-archive is not measured (personal data). std.json's `Value` wrote 6 documents back as another document (numbers as i64 or f64).

| Task | Input | Implementation | MB/s | µs / doc | ops/s | mean ms | p75 ms | p99 ms | vs JSON |
|---|---|---|---:|---:|---:|---:|---:|---:|---|
| parse | corpus | std.json.parseFromSlice (Value) | 160.0 | 9.56 | 196.6 | 5.086 | 5.100 | 5.179 | baseline |
| parse | corpus | haus.parseAll | 269.2 | 5.53 | 339.7 | 2.944 | 3.028 | 3.120 | 1.73× faster |
| parse | per doc | std.json.parseFromSlice (Value) | 242.3 | 6.31 | 297.9 | 3.357 | 3.359 | 3.394 | baseline |
| parse | per doc | haus.parse | 387.4 | 3.84 | 489.4 | 2.043 | 2.051 | 2.067 | 1.64× faster |
| typed | corpus | haus.parseAll + decoding.decode | 155.6 | 9.57 | 196.3 | 5.093 | 5.107 | 5.191 | ≈ equal |
| typed | per doc | decoding.decodeText (parse + decode) | 180.7 | 8.23 | 228.3 | 4.380 | 4.393 | 4.440 | 1.30× slower |
| write | corpus | std.json.Stringify.valueAlloc | 419.1 | 3.65 | 515.0 | 1.942 | 1.951 | 1.970 | baseline |
| write | corpus | haus.stringifyAll minimised (stream) | 337.3 | 4.42 | 425.6 | 2.350 | 2.360 | 2.388 | 1.21× slower |
| write | per doc | std.json.Stringify.valueAlloc | 491.2 | 3.11 | 603.9 | 1.656 | 1.679 | 1.708 | baseline |
| write | per doc | haus.stringify minimised | 392.7 | 3.79 | 496.1 | 2.016 | 2.026 | 2.039 | 1.22× slower |
| write | per doc | haus.stringify compact | 406.7 | 3.83 | 490.9 | 2.037 | 2.041 | 2.046 | 1.23× slower |
| write | per doc | decoding.encode + haus.stringify minimised (typed) | 170.0 | 8.42 | 223.2 | 4.481 | 4.484 | 4.581 | 2.7× slower |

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
|---|---|---:|---:|---:|---|---:|---:|---:|---:|---:|---|---:|---:|
| parse | corpus | 80.6 | 2.6× slower | 109.0 | 1.12× slower | 184.3 | 3.8× faster | 51.7 | 1.84× slower | 345.1 | 1.11× faster | 156.1 | 1.91× faster |
| parse | per doc | 80.6 | 2.5× slower | 134.6 | 1.28× slower | 160.1 | 3.5× faster | 38.7 | 1.86× slower | 362.7 | 1.16× faster | 232.0 | 1.50× faster |
| typed | corpus | 43.4 | 4.8× slower | 51.6 | 2.4× slower | 125.1 | 2.6× faster | 27.9 | 3.4× slower | 209.7 | 1.49× slower | 35.3 | 2.3× slower |
| typed | per doc | 56.6 | 3.5× slower | 51.0 | 3.4× slower | 108.4 | 2.4× faster | 49.8 | 1.45× slower | 218.3 | 1.43× slower | 116.7 | 1.33× slower |
| write minimised | corpus | 127.3 | 5.3× slower | 642.3 | 1.29× slower | 741.6 | 4.3× faster |  |  | 499.3 | 1.17× faster | 344.1 | 1.07× faster |
| write minimised | per doc | 162.7 | 3.3× slower | 690.7 | ≈ equal | 554.4 | 4.5× faster |  |  | 485.8 | ≈ equal | 476.2 | 1.09× faster |
| write compact | per doc | 186.7 | 3.2× slower | 814.5 | ≈ equal | 609.2 | 4.3× faster |  |  | 474.3 | 1.13× slower | 524.1 | 1.06× faster |
| write canonical | corpus |  |  |  |  |  |  | 199.6 | 1.32× faster |  |  |  |  |
| write canonical | per doc |  |  |  |  |  |  | 201.1 | 2.3× faster | 397.7 | 1.19× slower |  |  |

### TypeScript

AMD EPYC-Milan Processor (4 cores, 15 GB), linux 6.8.0-155-generic x64, node 26.13.1, GC between tasks: yes. tinybench 6.2.3, 2000 ms per task after 500 ms warm-up.
JSON.parse → JSON.stringify changed the text of 0 documents (numbers a JS number can't hold exactly).

| Task | Input | Implementation | MB/s | µs / doc | ops/s | mean ms | p75 ms | p99 ms | vs JSON |
|---|---|---|---:|---:|---:|---:|---:|---:|---|
| parse | corpus | JSON.parse | 238.0 | 1.66 | 2532.6 | 0.396 | 0.397 | 0.445 | baseline |
| parse | corpus | haus parseAll | 80.6 | 4.33 | 982.5 | 1.034 | 0.999 | 1.747 | 2.6× slower |
| parse | per doc | JSON.parse | 227.6 | 1.73 | 2425.6 | 0.413 | 0.414 | 0.506 | baseline |
| parse | per doc | haus parse | 80.6 | 4.30 | 981.4 | 1.029 | 1.010 | 1.314 | 2.5× slower |
| typed | corpus | JSON.parse + Zod | 43.6 | 9.05 | 465.0 | 2.163 | 2.182 | 2.846 | 5.5× slower |
| typed | corpus | JSON.parse + Ajv | 104.6 | 3.77 | 1113.1 | 0.901 | 0.901 | 1.228 | 2.3× slower |
| typed | corpus | JSON.parse + TypeBox | 87.8 | 4.49 | 935.5 | 1.074 | 1.066 | 1.506 | 2.7× slower |
| typed | corpus | haus parseAll + decode | 43.4 | 8.04 | 530.0 | 1.921 | 1.850 | 3.269 | 4.8× slower |
| typed | per doc | JSON.parse + Zod | 43.0 | 9.15 | 458.8 | 2.188 | 2.178 | 2.726 | 5.3× slower |
| typed | per doc | JSON.parse + Ajv | 96.3 | 4.08 | 1028.2 | 0.976 | 0.969 | 1.250 | 2.4× slower |
| typed | per doc | JSON.parse + TypeBox | 81.3 | 4.84 | 868.0 | 1.157 | 1.149 | 1.422 | 2.8× slower |
| typed | per doc | haus parse + decode (h.parse) | 56.6 | 6.13 | 848.7 | 1.465 | 1.138 | 9.903 | 3.5× slower |
| write | corpus | JSON.stringify | 757.9 | 0.52 | 8075.1 | 0.124 | 0.126 | 0.158 | baseline |
| write | corpus | fast-json-stringify | 79.9 | 4.93 | 859.7 | 1.178 | 1.152 | 2.061 | 9.5× slower |
| write | corpus | haus format minimised | 127.3 | 2.74 | 1582.7 | 0.655 | 0.620 | 1.435 | 5.3× slower |
| write | corpus | haus h.stringify minimised (typed) | 168.3 | 2.07 | 2077.8 | 0.495 | 0.476 | 1.137 | 4.0× slower |
| write | per doc | JSON.stringify | 604.0 | 0.65 | 6444.9 | 0.156 | 0.158 | 0.179 | baseline |
| write | per doc | fast-json-stringify | 80.6 | 4.88 | 863.3 | 1.165 | 1.157 | 1.492 | 7.5× slower |
| write | per doc | haus stringify minimised | 162.7 | 2.13 | 1980.0 | 0.509 | 0.516 | 0.708 | 3.3× slower |
| write | per doc | haus h.stringify minimised (typed) | 171.7 | 2.02 | 2098.8 | 0.482 | 0.474 | 0.751 | 3.1× slower |
| write | per doc | haus stringify compact | 186.7 | 2.11 | 1998.0 | 0.505 | 0.501 | 0.655 | 3.2× slower |

haus typed against JSON with the same schema (TypeScript): the validators and the writer are built from the JSON Schema convert derives from the haus schema (`corpus/<source>.schema.json`). Before timing, every validator accepted every document and rejected 5 mutated (type), 5 mutated (missing), 0 mutated (enum), 0 mutated (format); the typed haus write writes other text than the document (members in the schema's order, members it doesn't list dropped) for 205 documents, fast-json-stringify writes other text than JSON.stringify for 229. zod 4.6.7, ajv 8.20.0, ajv-formats 3.0.1, typebox 1.4.4, fast-json-stringify 7.3.1.

| Task | Input | haus | JSON | JSON MB/s | haus MB/s | haus vs JSON |
|---|---|---|---|---:|---:|---:|
| typed (parse + check) | corpus | haus parseAll + decode | JSON.parse | 238.0 | 43.4 | 4.8× slower |
| typed (parse + check) | corpus | haus parseAll + decode | JSON.parse + Zod | 43.6 | 43.4 | 1.13× faster |
| typed (parse + check) | corpus | haus parseAll + decode | JSON.parse + Ajv | 104.6 | 43.4 | 2.1× slower |
| typed (parse + check) | corpus | haus parseAll + decode | JSON.parse + TypeBox | 87.8 | 43.4 | 1.79× slower |
| typed (parse + check) | per doc | haus parse + decode (h.parse) | JSON.parse | 227.6 | 56.6 | 3.5× slower |
| typed (parse + check) | per doc | haus parse + decode (h.parse) | JSON.parse + Zod | 43.0 | 56.6 | 1.49× faster |
| typed (parse + check) | per doc | haus parse + decode (h.parse) | JSON.parse + Ajv | 96.3 | 56.6 | 1.50× slower |
| typed (parse + check) | per doc | haus parse + decode (h.parse) | JSON.parse + TypeBox | 81.3 | 56.6 | 1.27× slower |
| typed write | corpus | haus h.stringify minimised (typed) | JSON.stringify | 757.9 | 168.3 | 4.0× slower |
| typed write | corpus | haus h.stringify minimised (typed) | fast-json-stringify | 79.9 | 168.3 | 2.4× faster |
| typed write | per doc | haus h.stringify minimised (typed) | JSON.stringify | 604.0 | 171.7 | 3.1× slower |
| typed write | per doc | haus h.stringify minimised (typed) | fast-json-stringify | 80.6 | 171.7 | 2.4× faster |

### Rust

AMD EPYC-Milan Processor (4 cores, 15 GB), linux 6.8.0-155-generic x64, rustc 1.99.0 (b940084d7 2026-09-28). criterion 0.8.2, 3000 ms per task after 1000 ms warm-up.
p75 and p99 are over criterion's samples (each the mean of a batch of calls). serde_json's `Value` wrote 0 documents back as another document (numbers in another spelling; it also sorts members, which isn't counted).

| Task | Input | Implementation | MB/s | µs / doc | ops/s | mean ms | p75 ms | p99 ms | vs JSON |
|---|---|---|---:|---:|---:|---:|---:|---:|---|
| parse | corpus | serde_json::from_str (Value) | 138.1 | 2.86 | 1465.1 | 0.683 | 0.684 | 0.696 | baseline |
| parse | corpus | haus::parse | 109.0 | 3.20 | 1307.7 | 0.765 | 0.764 | 0.814 | 1.12× slower |
| parse | per doc | serde_json::from_str (Value) | 195.6 | 2.01 | 2080.6 | 0.481 | 0.482 | 0.488 | baseline |
| parse | per doc | haus::parse | 134.6 | 2.58 | 1623.7 | 0.616 | 0.617 | 0.621 | 1.28× slower |
| typed | corpus | haus::parse + Schema::decode | 51.6 | 6.76 | 618.8 | 1.616 | 1.617 | 1.642 | 2.4× slower |
| typed | per doc | haus::parse + Schema::decode | 51.0 | 6.79 | 616.0 | 1.623 | 1.627 | 1.644 | 3.4× slower |
| write | corpus | serde_json::to_string | 935.0 | 0.42 | 9921.0 | 0.101 | 0.101 | 0.112 | baseline |
| write | corpus | haus::to_string_minimised (stream) | 642.3 | 0.54 | 7705.7 | 0.130 | 0.131 | 0.131 | 1.29× slower |
| write | per doc | serde_json::to_string | 815.9 | 0.48 | 8678.8 | 0.115 | 0.115 | 0.142 | baseline |
| write | per doc | haus::to_string_minimised | 690.7 | 0.50 | 8334.2 | 0.120 | 0.120 | 0.126 | ≈ equal |
| write | per doc | haus::to_string (compact) | 814.5 | 0.48 | 8639.1 | 0.116 | 0.116 | 0.119 | ≈ equal |

### Go

AMD EPYC-Milan Processor (4 cores, 15 GB), linux 6.8.0-155-generic x64, go1.27.4, GC between tasks: yes. testing.Benchmark (b.Loop), 3000 ms per task after 1000 ms warm-up.
p75 and p99 are over the samples (each the mean of one testing.Benchmark run); allocations are testing's (-benchmem). encoding/json through `any` wrote 0 documents back as another document (numbers as float64; it also sorts members, which isn't counted).

| Task | Input | Implementation | MB/s | µs / doc | ops/s | mean ms | p75 ms | p99 ms | allocs / doc | KB allocated / doc | vs JSON |
|---|---|---|---:|---:|---:|---:|---:|---:|---:|---:|---|
| parse | corpus | encoding/json Unmarshal into any | 54.3 | 7.26 | 576.5 | 1.735 | 1.745 | 1.787 | 86 | 4.0 | baseline |
| parse | corpus | goccy/go-json Unmarshal into any | 153.3 | 2.57 | 1626.6 | 0.615 | 0.622 | 0.637 | 65 | 3.6 | 2.8× faster |
| parse | corpus | haus.ParseAll | 184.3 | 1.89 | 2211.5 | 0.452 | 0.456 | 0.463 | 36 | 1.8 | 3.8× faster |
| parse | per doc | encoding/json Unmarshal into any | 51.2 | 7.69 | 544.2 | 1.837 | 1.854 | 1.880 | 87 | 4.0 | baseline |
| parse | per doc | goccy/go-json Unmarshal into any | 151.0 | 2.61 | 1606.0 | 0.623 | 0.627 | 0.636 | 66 | 3.5 | 3.0× faster |
| parse | per doc | haus.Parse | 160.1 | 2.17 | 1931.7 | 0.518 | 0.522 | 0.528 | 38 | 1.8 | 3.5× faster |
| typed | corpus | haus.ParseAll + Type.Decode | 125.1 | 2.79 | 1500.4 | 0.667 | 0.673 | 0.709 | 38 | 2.0 | 2.6× faster |
| typed | per doc | encoding/json Unmarshal into the Go types | 57.7 | 6.81 | 614.2 | 1.628 | 1.642 | 1.670 | 27 | 1.9 | 1.13× faster |
| typed | per doc | goccy/go-json Unmarshal into the Go types | 124.0 | 3.17 | 1318.6 | 0.758 | 0.768 | 0.785 | 32 | 3.3 | 2.4× faster |
| typed | per doc | haus Type.Parse (haus.Parse + Type.Decode) | 108.4 | 3.20 | 1308.7 | 0.764 | 0.778 | 0.796 | 40 | 1.9 | 2.4× faster |
| write | corpus | encoding/json Marshal of any | 196.8 | 2.01 | 2081.4 | 0.480 | 0.482 | 0.486 | 1 | 0.4 | baseline |
| write | corpus | goccy/go-json Marshal of any | 256.3 | 1.54 | 2710.5 | 0.369 | 0.369 | 0.393 | 0 | 0.4 | 1.30× faster |
| write | corpus | haus.FormatValues (minimised, a stream) | 741.6 | 0.47 | 8897.7 | 0.112 | 0.113 | 0.117 | 0 | 0.4 | 4.3× faster |
| write | per doc | encoding/json Marshal of any | 140.3 | 2.81 | 1488.1 | 0.672 | 0.673 | 0.707 | 12 | 0.6 | baseline |
| write | per doc | goccy/go-json Marshal of any | 236.3 | 1.67 | 2505.7 | 0.399 | 0.399 | 0.429 | 1 | 0.4 | 1.68× faster |
| write | per doc | encoding/json Marshal of the Go types | 120.4 | 3.27 | 1278.5 | 0.782 | 0.784 | 0.790 | 7 | 0.9 | 1.16× slower |
| write | per doc | goccy/go-json Marshal of the Go types | 158.7 | 2.48 | 1684.5 | 0.594 | 0.597 | 0.600 | 2 | 0.8 | 1.13× faster |
| write | per doc | haus.FormatValue (minimised) | 554.4 | 0.63 | 6670.1 | 0.150 | 0.151 | 0.154 | 1 | 0.4 | 4.5× faster |
| write | per doc | haus.FormatValue (compact) | 609.2 | 0.65 | 6444.9 | 0.155 | 0.157 | 0.161 | 1 | 0.4 | 4.3× faster |
| write | per doc | haus Type.Format minimised (typed: Type.Encode + FormatValue in one pass) | 247.1 | 1.41 | 2977.2 | 0.336 | 0.336 | 0.349 | 3 | 0.5 | 2.0× faster |

haus typed against JSON with the same schema (Go): the Go types (decoded and encoded by encoding/json and by goccy/go-json) are generated from the JSON Schema convert derives from the haus schema (`corpus/<source>.schema.json`). Before timing, every baseline accepted every document and rejected 0 of 0 mutated (enum), 0 of 0 mutated (format), 5 of 5 mutated (missing), 5 of 5 mutated (type); the typed haus write writes other text than the document (members in the schema's order, members it doesn't list dropped) for 4 documents, encoding/json's write of the Go types other text than the document for 230; the typed JSON round trip (decode into the Go types, encode) gives the members the schema lists with the same values, but encoding/json rounds numbers in 0, respells date-times in 0 and drops optional members that are null in 0 documents; goccy/go-json rounds numbers in 0, respells date-times in 0 and drops optional members that are null in 0 documents. encoding/json go1.27.4, goccy/go-json v0.12.0.

| Task | Input | haus | JSON | JSON MB/s | haus MB/s | haus vs JSON |
|---|---|---|---|---:|---:|---|
| typed (parse + check) | corpus | haus.ParseAll + Type.Decode | encoding/json Unmarshal into any | 54.3 | 125.1 | 2.6× faster |
| typed (parse + check) | corpus | haus.ParseAll + Type.Decode | goccy/go-json Unmarshal into any | 153.3 | 125.1 | 1.08× slower |
| typed (parse + check) | per doc | haus Type.Parse (haus.Parse + Type.Decode) | encoding/json Unmarshal into any | 51.2 | 108.4 | 2.4× faster |
| typed (parse + check) | per doc | haus Type.Parse (haus.Parse + Type.Decode) | goccy/go-json Unmarshal into any | 151.0 | 108.4 | 1.23× slower |
| typed (parse + check) | per doc | haus Type.Parse (haus.Parse + Type.Decode) | encoding/json Unmarshal into the Go types | 57.7 | 108.4 | 2.1× faster |
| typed (parse + check) | per doc | haus Type.Parse (haus.Parse + Type.Decode) | goccy/go-json Unmarshal into the Go types | 124.0 | 108.4 | ≈ equal |

### Python

AMD EPYC-Milan Processor (4 cores, 15 GB), linux 6.8.0-155-generic x64, CPython 3.14.10, GC between tasks: yes. time.perf_counter_ns (equal batches), 3000 ms per task after 500 ms warm-up.
p75 and p99 are over the samples (each the mean of a batch of calls). The Python binding has no compact or minimised writer yet: haus's write is `haus.canonical` (minimised, keys sorted). json.loads → json.dumps wrote 0 documents back as another document (numbers as float).

| Task | Input | Implementation | MB/s | µs / doc | ops/s | mean ms | p75 ms | p99 ms | vs JSON |
|---|---|---|---:|---:|---:|---:|---:|---:|---|
| parse | corpus | json.loads | 107.7 | 3.66 | 1142.7 | 0.875 | 0.874 | 1.052 | baseline |
| parse | corpus | orjson.loads | 166.9 | 2.36 | 1771.2 | 0.565 | 0.624 | 0.671 | 1.55× faster |
| parse | corpus | haus.parse_all | 51.7 | 6.75 | 620.0 | 1.613 | 1.824 | 1.961 | 1.84× slower |
| parse | per doc | json.loads | 81.8 | 4.81 | 870.1 | 1.149 | 1.268 | 1.279 | baseline |
| parse | per doc | orjson.loads | 173.9 | 2.26 | 1850.3 | 0.540 | 0.552 | 0.561 | 2.1× faster |
| parse | per doc | haus.parse | 38.7 | 8.96 | 467.2 | 2.140 | 2.266 | 2.542 | 1.86× slower |
| typed | corpus | haus.parse_all + SchemaType.decode | 27.9 | 12.51 | 334.4 | 2.990 | 3.138 | 3.179 | 3.4× slower |
| typed | per doc | SchemaType.parse | 49.8 | 6.97 | 600.5 | 1.665 | 1.841 | 1.853 | 1.45× slower |
| typed | per doc | pydantic TypeAdapter.validate_json (strict) | 31.2 | 12.61 | 331.9 | 3.013 | 3.274 | 3.389 | 2.6× slower |
| typed | per doc | msgspec.json.Decoder(type).decode | 157.8 | 2.49 | 1678.4 | 0.596 | 0.631 | 0.637 | 1.93× faster |
| write | corpus | json.dumps | 171.1 | 2.30 | 1815.6 | 0.551 | 0.552 | 0.554 | baseline |
| write | corpus | orjson.dumps | 1226.4 | 0.32 | 13012.6 | 0.077 | 0.077 | 0.077 | 7.2× faster |
| write | corpus | haus.canonical (each, a stream) | 199.6 | 1.75 | 2395.1 | 0.418 | 0.419 | 0.419 | 1.32× faster |
| write | per doc | json.dumps | 97.3 | 4.04 | 1034.8 | 0.966 | 0.968 | 0.970 | baseline |
| write | per doc | orjson.dumps | 961.3 | 0.41 | 10225.7 | 0.098 | 0.098 | 0.098 | 9.9× faster |
| write | per doc | haus.canonical | 201.1 | 1.72 | 2426.8 | 0.412 | 0.414 | 0.416 | 2.3× faster |
| write | per doc | SchemaType.canonical (typed) | 12.5 | 27.75 | 150.8 | 6.631 | 6.665 | 6.682 | 6.9× slower |
| write | per doc | pydantic TypeAdapter.dump_json (typed) | 55.7 | 7.05 | 593.1 | 1.686 | 1.689 | 1.700 | 1.74× slower |
| write | per doc | msgspec.json.Encoder.encode (typed) | 718.7 | 0.55 | 7654.8 | 0.131 | 0.130 | 0.135 | 7.4× faster |

haus typed against JSON with the same schema (Python): the validators and the writer are built from the JSON Schema convert derives from the haus schema (`corpus/<source>.schema.json`). Before timing, every validator accepted every document and rejected 5 mutated (type), 5 mutated (missing); the typed haus write writes other text than the document (members in the schema's order, members it doesn't list dropped) for 4 documents, pydantic or msgspec writes other text than the document for 230. orjson 3.13.0, pydantic 2.14.3, msgspec 0.22.0.

| Task | Input | haus | JSON | JSON MB/s | haus MB/s | haus vs JSON |
|---|---|---|---|---:|---:|---:|
| typed (parse + check) | corpus | haus.parse_all + SchemaType.decode | json.loads | 107.7 | 27.9 | 3.4× slower |
| typed (parse + check) | corpus | haus.parse_all + SchemaType.decode | orjson.loads | 166.9 | 27.9 | 5.3× slower |
| typed (parse + check) | per doc | SchemaType.parse | json.loads | 81.8 | 49.8 | 1.45× slower |
| typed (parse + check) | per doc | SchemaType.parse | orjson.loads | 173.9 | 49.8 | 3.1× slower |
| typed (parse + check) | per doc | SchemaType.parse | pydantic TypeAdapter.validate_json (strict) | 31.2 | 49.8 | 1.81× faster |
| typed (parse + check) | per doc | SchemaType.parse | msgspec.json.Decoder(type).decode | 157.8 | 49.8 | 2.8× slower |
| typed write | per doc | SchemaType.canonical (typed) | json.dumps | 97.3 | 12.5 | 6.9× slower |
| typed write | per doc | SchemaType.canonical (typed) | orjson.dumps | 961.3 | 12.5 | 67.8× slower |
| typed write | per doc | SchemaType.canonical (typed) | pydantic TypeAdapter.dump_json (typed) | 55.7 | 12.5 | 3.9× slower |
| typed write | per doc | SchemaType.canonical (typed) | msgspec.json.Encoder.encode (typed) | 718.7 | 12.5 | 50.8× slower |

### JVM

AMD EPYC-Milan Processor (4 cores, 15 GB), linux 6.8.0-155-generic x64, java 25.0.5.1+2-LTS (OpenJDK 64-Bit Server VM, Eclipse Adoptium), GC between tasks: yes. JMH 1.37 (average time; 1 round, a fork per task and round), 3000 ms per task after 2000 ms warm-up.
p75 and p99 are over the samples (each the mean of one JMH iteration, of every round); bytes allocated are JMH's gc profiler's (gc.alloc.rate.norm), the number of allocations isn't counted. Jackson's `JsonNode` tree wrote 0 documents back as another document (floating-point numbers as double).

| Task | Input | Implementation | MB/s | µs / doc | ops/s | mean ms | p75 ms | p99 ms | KB allocated / doc | vs JSON |
|---|---|---|---:|---:|---:|---:|---:|---:|---:|---|
| parse | corpus | ObjectMapper.readTree (JsonNode) | 352.1 | 1.12 | 3735.8 | 0.268 | 0.260 | 0.309 | 3.3 | baseline |
| parse | corpus | Haus.parseAll | 345.1 | 1.01 | 4140.3 | 0.242 | 0.239 | 0.278 | 2.9 | 1.11× faster |
| parse | per doc | ObjectMapper.readTree (JsonNode) | 354.9 | 1.11 | 3774.9 | 0.265 | 0.266 | 0.266 | 4.3 | baseline |
| parse | per doc | Haus.parse | 362.7 | 0.96 | 4376.7 | 0.228 | 0.229 | 0.231 | 3.3 | 1.16× faster |
| typed | corpus | Haus.parseAll + SchemaType.decode | 209.7 | 1.66 | 2515.7 | 0.398 | 0.404 | 0.424 | 3.2 | 1.49× slower |
| typed | per doc | Haus.parse + SchemaType.decode | 218.3 | 1.59 | 2634.1 | 0.380 | 0.388 | 0.418 | 3.7 | 1.43× slower |
| write | corpus | ObjectMapper.writeValueAsString | 484.1 | 0.81 | 5136.5 | 0.195 | 0.196 | 0.200 | 1.3 | baseline |
| write | corpus | Haus.writeAll (minimised, a stream) | 499.3 | 0.70 | 5990.1 | 0.167 | 0.170 | 0.178 | 1.5 | 1.17× faster |
| write | per doc | ObjectMapper.writeValueAsString | 535.0 | 0.74 | 5691.6 | 0.176 | 0.177 | 0.180 | 1.1 | baseline |
| write | per doc | Haus.write (minimised) | 485.8 | 0.72 | 5845.2 | 0.171 | 0.175 | 0.188 | 1.7 | ≈ equal |
| write | per doc | Haus.write (compact) | 474.3 | 0.83 | 5017.6 | 0.199 | 0.203 | 0.217 | 1.9 | 1.13× slower |
| write | per doc | SchemaType.encode + Haus.write (minimised) (typed) | 264.8 | 1.31 | 3190.1 | 0.313 | 0.315 | 0.328 | 2.1 | 1.78× slower |
| write | per doc | ObjectMapper.writeValueAsString (members sorted) | 386.0 | 1.02 | 4106.4 | 0.244 | 0.254 | 0.274 | 2.7 | 1.39× slower |
| write | per doc | Haus.canonical | 397.7 | 0.87 | 4799.1 | 0.208 | 0.214 | 0.229 | 2.2 | 1.19× slower |

### Zig

unknown (4 cores, 0 GB), linux 6.8.0-155-generic x64, zig 0.17.1 (fast). own timer (std.Io awake clock): warm-up, then equal batches, 3000 ms per task after 1000 ms warm-up.
p75 and p99 are over the samples (each the mean of a batch of calls). gh-archive is not measured (personal data). std.json's `Value` wrote 0 documents back as another document (numbers as i64 or f64).

| Task | Input | Implementation | MB/s | µs / doc | ops/s | mean ms | p75 ms | p99 ms | vs JSON |
|---|---|---|---:|---:|---:|---:|---:|---:|---|
| parse | corpus | std.json.parseFromSlice (Value) | 92.6 | 4.26 | 983.0 | 1.017 | 1.017 | 1.069 | baseline |
| parse | corpus | haus.parseAll | 156.1 | 2.23 | 1872.7 | 0.534 | 0.536 | 0.546 | 1.91× faster |
| parse | per doc | std.json.parseFromSlice (Value) | 175.6 | 2.24 | 1868.4 | 0.535 | 0.532 | 0.648 | baseline |
| parse | per doc | haus.parse | 232.0 | 1.49 | 2799.7 | 0.357 | 0.358 | 0.361 | 1.50× faster |
| typed | corpus | haus.parseAll + decoding.decode | 35.3 | 9.88 | 423.3 | 2.362 | 2.461 | 2.491 | 2.3× slower |
| typed | per doc | decoding.decodeText (parse + decode) | 116.7 | 2.97 | 1408.3 | 0.710 | 0.712 | 0.716 | 1.33× slower |
| write | corpus | std.json.Stringify.valueAlloc | 363.1 | 1.09 | 3853.2 | 0.260 | 0.262 | 0.264 | baseline |
| write | corpus | haus.stringifyAll minimised (stream) | 344.1 | 1.01 | 4127.9 | 0.242 | 0.243 | 0.245 | 1.07× faster |
| write | per doc | std.json.Stringify.valueAlloc | 495.2 | 0.79 | 5267.2 | 0.190 | 0.191 | 0.194 | baseline |
| write | per doc | haus.stringify minimised | 476.2 | 0.73 | 5745.9 | 0.174 | 0.175 | 0.178 | 1.09× faster |
| write | per doc | haus.stringify compact | 524.1 | 0.75 | 5559.1 | 0.180 | 0.180 | 0.183 | 1.06× faster |
| write | per doc | decoding.encode + haus.stringify minimised (typed) | 110.7 | 3.13 | 1337.6 | 0.748 | 0.750 | 0.760 | 3.9× slower |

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
| parse | corpus | 75.1 | 2.7× slower | 128.9 | 1.10× slower | 152.0 | 2.9× faster | 72.4 | 1.56× slower | 264.5 | 1.11× faster | 135.4 | 1.98× faster |
| parse | per doc | 78.9 | 2.5× slower | 122.9 | 1.30× slower | 150.0 | 2.8× faster | 63.8 | 1.47× slower | 262.9 | 1.12× faster | 183.4 | 2.9× faster |
| typed | corpus | 55.2 | 3.6× slower | 61.1 | 2.3× slower | 104.7 | 1.99× faster | 47.5 | 2.4× slower | 170.0 | 1.40× slower | 84.3 | 1.23× faster |
| typed | per doc | 87.3 | 2.2× slower | 59.1 | 2.7× slower | 118.1 | 2.2× faster | 60.7 | 1.54× slower | 179.0 | 1.31× slower | 51.7 | 1.23× slower |
| write minimised | corpus | 112.4 | 2.6× slower | 913.5 | 1.17× faster | 779.6 | 5.4× faster |  |  | 538.5 | 1.71× faster | 173.0 | 1.72× slower |
| write minimised | per doc | 212.1 | 1.23× slower | 944.4 | 1.33× faster | 732.2 | 5.3× faster |  |  | 469.3 | 1.34× faster | 201.0 | 1.83× slower |
| write compact | per doc | 226.1 | 1.27× slower | 1061.2 | 1.36× faster | 748.8 | 4.9× faster |  |  | 484.6 | 1.25× faster | 218.3 | 1.85× slower |
| write canonical | corpus |  |  |  |  |  |  | 247.5 | 2.3× faster |  |  |  |  |
| write canonical | per doc |  |  |  |  |  |  | 252.7 | 2.5× faster | 237.4 | 1.48× slower |  |  |

### TypeScript

AMD EPYC-Milan Processor (4 cores, 15 GB), linux 6.8.0-155-generic x64, node 26.13.1, GC between tasks: yes. tinybench 6.2.3, 2000 ms per task after 500 ms warm-up.
JSON.parse → JSON.stringify changed the text of 0 documents (numbers a JS number can't hold exactly).

| Task | Input | Implementation | MB/s | µs / doc | ops/s | mean ms | p75 ms | p99 ms | vs JSON |
|---|---|---|---:|---:|---:|---:|---:|---:|---|
| parse | corpus | JSON.parse | 199.7 | 23.73 | 238.7 | 4.200 | 4.157 | 4.965 | baseline |
| parse | corpus | haus parseAll | 75.1 | 62.90 | 96.6 | 11.133 | 12.909 | 29.334 | 2.7× slower |
| parse | per doc | JSON.parse | 194.1 | 24.41 | 231.8 | 4.320 | 4.336 | 4.710 | baseline |
| parse | per doc | haus parse | 78.9 | 59.84 | 100.5 | 10.592 | 11.695 | 29.754 | 2.5× slower |
| typed | corpus | JSON.parse + Zod | 82.4 | 57.48 | 98.5 | 10.174 | 10.472 | 12.021 | 2.4× slower |
| typed | corpus | JSON.parse + Ajv | 173.7 | 27.27 | 208.6 | 4.826 | 4.727 | 8.172 | 1.15× slower |
| typed | corpus | JSON.parse + TypeBox | 186.8 | 25.35 | 223.5 | 4.488 | 4.432 | 5.261 | 1.07× slower |
| typed | corpus | haus parseAll + decode | 55.2 | 85.63 | 68.0 | 15.157 | 14.863 | 39.513 | 3.6× slower |
| typed | per doc | JSON.parse + Zod | 86.9 | 54.48 | 103.8 | 9.643 | 9.679 | 10.382 | 2.2× slower |
| typed | per doc | JSON.parse + Ajv | 172.2 | 27.51 | 205.5 | 4.869 | 4.864 | 5.113 | 1.13× slower |
| typed | per doc | JSON.parse + TypeBox | 183.8 | 25.77 | 219.4 | 4.562 | 4.554 | 4.780 | 1.06× slower |
| typed | per doc | haus parse + decode (h.parse) | 87.3 | 54.07 | 118.5 | 9.570 | 11.528 | 22.707 | 2.2× slower |
| write | corpus | JSON.stringify | 288.5 | 16.42 | 345.1 | 2.907 | 2.881 | 3.727 | baseline |
| write | corpus | fast-json-stringify | 136.8 | 34.62 | 181.3 | 6.128 | 8.128 | 11.531 | 2.1× slower |
| write | corpus | haus format minimised | 112.4 | 42.02 | 150.2 | 7.437 | 6.838 | 18.254 | 2.6× slower |
| write | corpus | haus h.stringify minimised (typed) | 50.9 | 92.80 | 61.9 | 16.425 | 16.424 | 33.085 | 5.7× slower |
| write | per doc | JSON.stringify | 262.6 | 18.04 | 314.8 | 3.193 | 3.161 | 5.507 | baseline |
| write | per doc | fast-json-stringify | 171.1 | 27.68 | 206.4 | 4.900 | 4.950 | 6.863 | 1.53× slower |
| write | per doc | haus stringify minimised | 212.1 | 22.26 | 255.1 | 3.939 | 3.983 | 4.980 | 1.23× slower |
| write | per doc | haus h.stringify minimised (typed) | 112.8 | 41.84 | 138.5 | 7.406 | 7.203 | 15.102 | 2.3× slower |
| write | per doc | haus stringify compact | 226.1 | 22.97 | 247.9 | 4.065 | 4.092 | 5.218 | 1.27× slower |

haus typed against JSON with the same schema (TypeScript): the validators and the writer are built from the JSON Schema convert derives from the haus schema (`corpus/<source>.schema.json`). Before timing, every validator accepted every document and rejected 5 mutated (type), 5 mutated (missing), 5 mutated (enum), 0 mutated (format); the typed haus write writes other text than the document (members in the schema's order, members it doesn't list dropped) for 177 documents, fast-json-stringify writes other text than JSON.stringify for 177. zod 4.6.7, ajv 8.20.0, ajv-formats 3.0.1, typebox 1.4.4, fast-json-stringify 7.3.1.

| Task | Input | haus | JSON | JSON MB/s | haus MB/s | haus vs JSON |
|---|---|---|---|---:|---:|---|
| typed (parse + check) | corpus | haus parseAll + decode | JSON.parse | 199.7 | 55.2 | 3.6× slower |
| typed (parse + check) | corpus | haus parseAll + decode | JSON.parse + Zod | 82.4 | 55.2 | 1.49× slower |
| typed (parse + check) | corpus | haus parseAll + decode | JSON.parse + Ajv | 173.7 | 55.2 | 3.1× slower |
| typed (parse + check) | corpus | haus parseAll + decode | JSON.parse + TypeBox | 186.8 | 55.2 | 3.4× slower |
| typed (parse + check) | per doc | haus parse + decode (h.parse) | JSON.parse | 194.1 | 87.3 | 2.2× slower |
| typed (parse + check) | per doc | haus parse + decode (h.parse) | JSON.parse + Zod | 86.9 | 87.3 | ≈ equal |
| typed (parse + check) | per doc | haus parse + decode (h.parse) | JSON.parse + Ajv | 172.2 | 87.3 | 1.97× slower |
| typed (parse + check) | per doc | haus parse + decode (h.parse) | JSON.parse + TypeBox | 183.8 | 87.3 | 2.1× slower |
| typed write | corpus | haus h.stringify minimised (typed) | JSON.stringify | 288.5 | 50.9 | 5.7× slower |
| typed write | corpus | haus h.stringify minimised (typed) | fast-json-stringify | 136.8 | 50.9 | 2.7× slower |
| typed write | per doc | haus h.stringify minimised (typed) | JSON.stringify | 262.6 | 112.8 | 2.3× slower |
| typed write | per doc | haus h.stringify minimised (typed) | fast-json-stringify | 171.1 | 112.8 | 1.51× slower |

### Rust

AMD EPYC-Milan Processor (4 cores, 15 GB), linux 6.8.0-155-generic x64, rustc 1.99.0 (b940084d7 2026-09-28). criterion 0.8.2, 3000 ms per task after 1000 ms warm-up.
p75 and p99 are over criterion's samples (each the mean of a batch of calls). serde_json's `Value` wrote 0 documents back as another document (numbers in another spelling; it also sorts members, which isn't counted).

| Task | Input | Implementation | MB/s | µs / doc | ops/s | mean ms | p75 ms | p99 ms | vs JSON |
|---|---|---|---:|---:|---:|---:|---:|---:|---|
| parse | corpus | serde_json::from_str (Value) | 141.9 | 33.39 | 169.2 | 5.910 | 5.918 | 5.999 | baseline |
| parse | corpus | haus::parse | 128.9 | 36.65 | 154.2 | 6.487 | 6.510 | 6.616 | 1.10× slower |
| parse | per doc | serde_json::from_str (Value) | 159.8 | 29.63 | 190.7 | 5.245 | 5.275 | 5.348 | baseline |
| parse | per doc | haus::parse | 122.9 | 38.42 | 147.1 | 6.800 | 6.798 | 7.215 | 1.30× slower |
| typed | corpus | haus::parse + Schema::decode | 61.1 | 77.32 | 73.1 | 13.686 | 13.660 | 14.571 | 2.3× slower |
| typed | per doc | haus::parse + Schema::decode | 59.1 | 79.88 | 70.7 | 14.139 | 14.156 | 14.441 | 2.7× slower |
| write | corpus | serde_json::to_string | 780.7 | 6.07 | 931.0 | 1.074 | 1.079 | 1.118 | baseline |
| write | corpus | haus::to_string_minimised (stream) | 913.5 | 5.17 | 1092.8 | 0.915 | 0.919 | 0.966 | 1.17× faster |
| write | per doc | serde_json::to_string | 710.5 | 6.67 | 847.4 | 1.180 | 1.183 | 1.238 | baseline |
| write | per doc | haus::to_string_minimised | 944.4 | 5.00 | 1130.3 | 0.885 | 0.887 | 0.950 | 1.33× faster |
| write | per doc | haus::to_string (compact) | 1061.2 | 4.89 | 1154.3 | 0.866 | 0.868 | 0.880 | 1.36× faster |

### Go

AMD EPYC-Milan Processor (4 cores, 15 GB), linux 6.8.0-155-generic x64, go1.27.4, GC between tasks: yes. testing.Benchmark (b.Loop), 3000 ms per task after 1000 ms warm-up.
p75 and p99 are over the samples (each the mean of one testing.Benchmark run); allocations are testing's (-benchmem). encoding/json through `any` wrote 0 documents back as another document (numbers as float64; it also sorts members, which isn't counted).

| Task | Input | Implementation | MB/s | µs / doc | ops/s | mean ms | p75 ms | p99 ms | allocs / doc | KB allocated / doc | vs JSON |
|---|---|---|---:|---:|---:|---:|---:|---:|---:|---:|---|
| parse | corpus | encoding/json Unmarshal into any | 52.8 | 89.77 | 62.9 | 15.888 | 16.044 | 16.203 | 964 | 35.5 | baseline |
| parse | corpus | goccy/go-json Unmarshal into any | 245.2 | 19.32 | 292.4 | 3.420 | 3.450 | 3.536 | 664 | 20.3 | 4.6× faster |
| parse | corpus | haus.ParseAll | 152.0 | 31.08 | 181.8 | 5.500 | 5.557 | 5.621 | 443 | 33.6 | 2.9× faster |
| parse | per doc | encoding/json Unmarshal into any | 53.3 | 88.89 | 63.6 | 15.734 | 15.949 | 16.131 | 965 | 35.4 | baseline |
| parse | per doc | goccy/go-json Unmarshal into any | 247.3 | 19.15 | 295.0 | 3.390 | 3.428 | 3.471 | 665 | 20.2 | 4.6× faster |
| parse | per doc | haus.Parse | 150.0 | 31.48 | 179.5 | 5.572 | 5.613 | 5.721 | 445 | 33.9 | 2.8× faster |
| typed | corpus | haus.ParseAll + Type.Decode | 104.7 | 45.10 | 125.3 | 7.983 | 8.100 | 8.277 | 445 | 33.7 | 1.99× faster |
| typed | per doc | encoding/json Unmarshal into the Go types | 59.4 | 79.77 | 70.8 | 14.120 | 14.723 | 15.016 | 574 | 29.7 | 1.11× faster |
| typed | per doc | goccy/go-json Unmarshal into the Go types | 220.3 | 21.50 | 262.8 | 3.806 | 3.874 | 4.024 | 474 | 21.4 | 4.1× faster |
| typed | per doc | haus Type.Parse (haus.Parse + Type.Decode) | 118.1 | 39.97 | 141.4 | 7.074 | 7.120 | 7.410 | 447 | 34.0 | 2.2× faster |
| write | corpus | encoding/json Marshal of any | 143.7 | 32.98 | 171.3 | 5.838 | 5.869 | 5.970 | 1 | 5.3 | baseline |
| write | corpus | goccy/go-json Marshal of any | 214.9 | 22.06 | 256.1 | 3.905 | 3.904 | 4.066 | 0 | 4.9 | 1.49× faster |
| write | corpus | haus.FormatValues (minimised, a stream) | 779.6 | 6.06 | 932.6 | 1.072 | 1.096 | 1.117 | 0 | 4.8 | 5.4× faster |
| write | per doc | encoding/json Marshal of any | 140.0 | 33.86 | 166.8 | 5.994 | 6.032 | 6.101 | 12 | 6.0 | baseline |
| write | per doc | goccy/go-json Marshal of any | 211.1 | 22.46 | 251.6 | 3.975 | 3.988 | 3.999 | 1 | 5.0 | 1.51× faster |
| write | per doc | encoding/json Marshal of the Go types | 94.0 | 50.43 | 112.0 | 8.925 | 8.937 | 9.247 | 303 | 13.2 | 1.49× slower |
| write | per doc | goccy/go-json Marshal of the Go types | 212.3 | 22.33 | 253.0 | 3.952 | 3.962 | 4.011 | 2 | 6.4 | 1.52× faster |
| write | per doc | haus.FormatValue (minimised) | 732.2 | 6.45 | 876.2 | 1.141 | 1.151 | 1.182 | 1 | 5.0 | 5.3× faster |
| write | per doc | haus.FormatValue (compact) | 748.8 | 6.94 | 814.3 | 1.228 | 1.239 | 1.261 | 1 | 5.4 | 4.9× faster |
| write | per doc | haus Type.Format minimised (typed: Type.Encode + FormatValue in one pass) | 269.2 | 17.54 | 322.1 | 3.105 | 3.124 | 3.160 | 3 | 5.1 | 1.93× faster |

haus typed against JSON with the same schema (Go): the Go types (decoded and encoded by encoding/json and by goccy/go-json) are generated from the JSON Schema convert derives from the haus schema (`corpus/<source>.schema.json`). Before timing, every baseline accepted every document and rejected 0 of 5 mutated (enum), 0 of 0 mutated (format), 0 of 5 mutated (missing), 5 of 5 mutated (type); the typed haus write writes other text than the document (members in the schema's order, members it doesn't list dropped) for 0 documents, encoding/json's write of the Go types other text than the document for 177; the typed JSON round trip (decode into the Go types, encode) gives the members the schema lists with the same values, but encoding/json rounds numbers in 0, respells date-times in 0 and drops optional members that are null in 0 documents; goccy/go-json rounds numbers in 0, respells date-times in 0 and drops optional members that are null in 0 documents. encoding/json go1.27.4, goccy/go-json v0.12.0.

| Task | Input | haus | JSON | JSON MB/s | haus MB/s | haus vs JSON |
|---|---|---|---|---:|---:|---:|
| typed (parse + check) | corpus | haus.ParseAll + Type.Decode | encoding/json Unmarshal into any | 52.8 | 104.7 | 1.99× faster |
| typed (parse + check) | corpus | haus.ParseAll + Type.Decode | goccy/go-json Unmarshal into any | 245.2 | 104.7 | 2.3× slower |
| typed (parse + check) | per doc | haus Type.Parse (haus.Parse + Type.Decode) | encoding/json Unmarshal into any | 53.3 | 118.1 | 2.2× faster |
| typed (parse + check) | per doc | haus Type.Parse (haus.Parse + Type.Decode) | goccy/go-json Unmarshal into any | 247.3 | 118.1 | 2.1× slower |
| typed (parse + check) | per doc | haus Type.Parse (haus.Parse + Type.Decode) | encoding/json Unmarshal into the Go types | 59.4 | 118.1 | 2.00× faster |
| typed (parse + check) | per doc | haus Type.Parse (haus.Parse + Type.Decode) | goccy/go-json Unmarshal into the Go types | 220.3 | 118.1 | 1.86× slower |

### Python

AMD EPYC-Milan Processor (4 cores, 15 GB), linux 6.8.0-155-generic x64, CPython 3.14.10, GC between tasks: yes. time.perf_counter_ns (equal batches), 3000 ms per task after 500 ms warm-up.
p75 and p99 are over the samples (each the mean of a batch of calls). The Python binding has no compact or minimised writer yet: haus's write is `haus.canonical` (minimised, keys sorted). json.loads → json.dumps wrote 0 documents back as another document (numbers as float).

| Task | Input | Implementation | MB/s | µs / doc | ops/s | mean ms | p75 ms | p99 ms | vs JSON |
|---|---|---|---:|---:|---:|---:|---:|---:|---|
| parse | corpus | json.loads | 113.4 | 41.78 | 135.2 | 7.394 | 8.105 | 8.722 | baseline |
| parse | corpus | orjson.loads | 245.0 | 19.34 | 292.2 | 3.422 | 4.032 | 4.128 | 2.2× faster |
| parse | corpus | haus.parse_all | 72.4 | 65.21 | 86.6 | 11.541 | 11.578 | 11.837 | 1.56× slower |
| parse | per doc | json.loads | 93.8 | 50.48 | 111.9 | 8.934 | 8.720 | 10.364 | baseline |
| parse | per doc | orjson.loads | 176.9 | 26.78 | 211.0 | 4.740 | 4.943 | 5.064 | 1.89× faster |
| parse | per doc | haus.parse | 63.8 | 73.98 | 76.4 | 13.095 | 12.582 | 15.632 | 1.47× slower |
| typed | corpus | haus.parse_all + SchemaType.decode | 47.5 | 99.41 | 56.8 | 17.595 | 16.952 | 21.489 | 2.4× slower |
| typed | per doc | SchemaType.parse | 60.7 | 77.79 | 72.6 | 13.768 | 15.528 | 15.696 | 1.54× slower |
| typed | per doc | pydantic TypeAdapter.validate_json (strict) | 110.0 | 43.07 | 131.2 | 7.624 | 8.109 | 8.677 | 1.17× faster |
| typed | per doc | msgspec.json.Decoder(type).decode | 166.8 | 28.39 | 199.0 | 5.025 | 5.403 | 5.706 | 1.78× faster |
| write | corpus | json.dumps | 109.7 | 43.17 | 130.9 | 7.641 | 7.681 | 7.743 | baseline |
| write | corpus | orjson.dumps | 924.5 | 5.12 | 1102.5 | 0.907 | 0.910 | 0.913 | 8.4× faster |
| write | corpus | haus.canonical (each, a stream) | 247.5 | 19.08 | 296.0 | 3.378 | 3.379 | 3.399 | 2.3× faster |
| write | per doc | json.dumps | 102.2 | 46.35 | 121.9 | 8.204 | 8.208 | 8.292 | baseline |
| write | per doc | orjson.dumps | 893.5 | 5.30 | 1065.7 | 0.938 | 0.943 | 0.947 | 8.7× faster |
| write | per doc | haus.canonical | 252.7 | 18.68 | 302.4 | 3.306 | 3.313 | 3.315 | 2.5× faster |
| write | per doc | SchemaType.canonical (typed) | 13.0 | 361.88 | 15.6 | 64.053 | 64.784 | 64.952 | 7.8× slower |
| write | per doc | pydantic TypeAdapter.dump_json (typed) | 241.1 | 19.65 | 287.5 | 3.478 | 3.482 | 3.488 | 2.4× faster |
| write | per doc | msgspec.json.Encoder.encode (typed) | 566.9 | 8.36 | 676.0 | 1.479 | 1.483 | 1.500 | 5.5× faster |

haus typed against JSON with the same schema (Python): the validators and the writer are built from the JSON Schema convert derives from the haus schema (`corpus/<source>.schema.json`). Before timing, every validator accepted every document and rejected 5 mutated (type), 5 mutated (missing), 5 mutated (enum); the typed haus write writes other text than the document (members in the schema's order, members it doesn't list dropped) for 0 documents, pydantic or msgspec writes other text than the document for 177. orjson 3.13.0, pydantic 2.14.3, msgspec 0.22.0.

| Task | Input | haus | JSON | JSON MB/s | haus MB/s | haus vs JSON |
|---|---|---|---|---:|---:|---:|
| typed (parse + check) | corpus | haus.parse_all + SchemaType.decode | json.loads | 113.4 | 47.5 | 2.4× slower |
| typed (parse + check) | corpus | haus.parse_all + SchemaType.decode | orjson.loads | 245.0 | 47.5 | 5.1× slower |
| typed (parse + check) | per doc | SchemaType.parse | json.loads | 93.8 | 60.7 | 1.54× slower |
| typed (parse + check) | per doc | SchemaType.parse | orjson.loads | 176.9 | 60.7 | 2.9× slower |
| typed (parse + check) | per doc | SchemaType.parse | pydantic TypeAdapter.validate_json (strict) | 110.0 | 60.7 | 1.81× slower |
| typed (parse + check) | per doc | SchemaType.parse | msgspec.json.Decoder(type).decode | 166.8 | 60.7 | 2.7× slower |
| typed write | per doc | SchemaType.canonical (typed) | json.dumps | 102.2 | 13.0 | 7.8× slower |
| typed write | per doc | SchemaType.canonical (typed) | orjson.dumps | 893.5 | 13.0 | 68.3× slower |
| typed write | per doc | SchemaType.canonical (typed) | pydantic TypeAdapter.dump_json (typed) | 241.1 | 13.0 | 18.4× slower |
| typed write | per doc | SchemaType.canonical (typed) | msgspec.json.Encoder.encode (typed) | 566.9 | 13.0 | 43.3× slower |

### JVM

AMD EPYC-Milan Processor (4 cores, 15 GB), linux 6.8.0-155-generic x64, java 25.0.5.1+2-LTS (OpenJDK 64-Bit Server VM, Eclipse Adoptium), GC between tasks: yes. JMH 1.37 (average time; 1 round, a fork per task and round), 3000 ms per task after 2000 ms warm-up.
p75 and p99 are over the samples (each the mean of one JMH iteration, of every round); bytes allocated are JMH's gc profiler's (gc.alloc.rate.norm), the number of allocations isn't counted. Jackson's `JsonNode` tree wrote 1 documents back as another document (floating-point numbers as double).

| Task | Input | Implementation | MB/s | µs / doc | ops/s | mean ms | p75 ms | p99 ms | KB allocated / doc | vs JSON |
|---|---|---|---:|---:|---:|---:|---:|---:|---:|---|
| parse | corpus | ObjectMapper.readTree (JsonNode) | 239.6 | 19.77 | 285.7 | 3.500 | 3.534 | 3.687 | 40.5 | baseline |
| parse | corpus | Haus.parseAll | 264.5 | 17.86 | 316.4 | 3.160 | 3.244 | 3.493 | 45.9 | 1.11× faster |
| parse | per doc | ObjectMapper.readTree (JsonNode) | 235.6 | 20.11 | 281.0 | 3.559 | 3.592 | 3.713 | 41.4 | baseline |
| parse | per doc | Haus.parse | 262.9 | 17.96 | 314.6 | 3.179 | 3.102 | 3.593 | 50.6 | 1.12× faster |
| typed | corpus | Haus.parseAll + SchemaType.decode | 170.0 | 27.78 | 203.4 | 4.917 | 4.841 | 5.399 | 83.0 | 1.40× slower |
| typed | per doc | Haus.parse + SchemaType.decode | 179.0 | 26.38 | 214.2 | 4.669 | 4.684 | 4.719 | 87.7 | 1.31× slower |
| write | corpus | ObjectMapper.writeValueAsString | 315.4 | 15.02 | 376.1 | 2.659 | 2.785 | 3.110 | 42.8 | baseline |
| write | corpus | Haus.writeAll (minimised, a stream) | 538.5 | 8.77 | 644.3 | 1.552 | 1.555 | 1.556 | 35.0 | 1.71× faster |
| write | per doc | ObjectMapper.writeValueAsString | 352.6 | 13.43 | 420.6 | 2.378 | 2.400 | 2.470 | 25.8 | baseline |
| write | per doc | Haus.write (minimised) | 469.3 | 10.06 | 561.5 | 1.781 | 1.788 | 1.808 | 33.6 | 1.34× faster |
| write | per doc | Haus.write (compact) | 484.6 | 10.72 | 527.1 | 1.897 | 1.902 | 1.908 | 38.8 | 1.25× faster |
| write | per doc | SchemaType.encode + Haus.write (minimised) (typed) | 241.5 | 19.55 | 289.0 | 3.460 | 3.481 | 3.498 | 70.6 | 1.46× slower |
| write | per doc | ObjectMapper.writeValueAsString (members sorted) | 253.2 | 18.70 | 302.1 | 3.311 | 3.342 | 3.410 | 32.8 | 1.39× slower |
| write | per doc | Haus.canonical | 237.4 | 19.88 | 284.2 | 3.519 | 3.562 | 3.757 | 38.1 | 1.48× slower |

### Zig

unknown (4 cores, 0 GB), linux 6.8.0-155-generic x64, zig 0.17.1 (fast). own timer (std.Io awake clock): warm-up, then equal batches, 3000 ms per task after 1000 ms warm-up.
p75 and p99 are over the samples (each the mean of a batch of calls). gh-archive is not measured (personal data). std.json's `Value` wrote 0 documents back as another document (numbers as i64 or f64).

| Task | Input | Implementation | MB/s | µs / doc | ops/s | mean ms | p75 ms | p99 ms | vs JSON |
|---|---|---|---:|---:|---:|---:|---:|---:|---|
| parse | corpus | std.json.parseFromSlice (Value) | 68.7 | 69.00 | 81.9 | 12.213 | 12.234 | 12.321 | baseline |
| parse | corpus | haus.parseAll | 135.4 | 34.88 | 162.0 | 6.174 | 6.180 | 6.257 | 1.98× faster |
| parse | per doc | std.json.parseFromSlice (Value) | 63.7 | 74.35 | 76.0 | 13.160 | 13.171 | 13.281 | baseline |
| parse | per doc | haus.parse | 183.4 | 25.73 | 219.5 | 4.555 | 4.556 | 4.676 | 2.9× faster |
| typed | corpus | haus.parseAll + decoding.decode | 84.3 | 56.04 | 100.8 | 9.919 | 9.938 | 10.005 | 1.23× faster |
| typed | per doc | decoding.decodeText (parse + decode) | 51.7 | 91.34 | 61.9 | 16.166 | 16.217 | 16.251 | 1.23× slower |
| write | corpus | std.json.Stringify.valueAlloc | 298.2 | 15.89 | 355.7 | 2.812 | 2.815 | 2.836 | baseline |
| write | corpus | haus.stringifyAll minimised (stream) | 173.0 | 27.29 | 207.0 | 4.831 | 4.834 | 5.188 | 1.72× slower |
| write | per doc | std.json.Stringify.valueAlloc | 369.2 | 12.83 | 440.4 | 2.271 | 2.279 | 2.284 | baseline |
| write | per doc | haus.stringify minimised | 201.0 | 23.49 | 240.6 | 4.157 | 4.168 | 4.183 | 1.83× slower |
| write | per doc | haus.stringify compact | 218.3 | 23.79 | 237.5 | 4.211 | 4.202 | 4.455 | 1.85× slower |
| write | per doc | decoding.encode + haus.stringify minimised (typed) | 50.9 | 92.83 | 60.9 | 16.431 | 16.448 | 16.655 | 7.2× slower |

