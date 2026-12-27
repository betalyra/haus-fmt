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
|---|---|---:|---:|---:|---|---:|---:|---:|---:|---:|---:|---:|---:|---:|---:|---:|---:|---:|---:|---:|---:|
| parse | corpus | 120.9 | 3.7× slower | 280.6 | ≈ equal | 365.6 | 3.0× faster | 133.2 | 1.33× slower | 482.0 | 1.12× slower | 379.4 | 2.4× faster | 160.3 | 1.89× faster | 175.6 | 1.35× faster | 94.1 |  | 366.8 | 1.52× slower |
| parse | per doc | 134.9 | 3.8× slower | 269.0 | 1.14× slower | 329.1 | 2.9× faster | 102.6 | 1.86× slower | 451.3 | 1.15× slower | 592.7 | 2.5× faster | 166.4 | 3.9× faster | 289.3 | 1.78× faster | 96.0 |  | 508.4 | 2.2× slower |
| typed | corpus | 67.5 | 6.6× slower | 184.2 | 1.56× slower | 248.8 | 2.0× faster | 57.5 | 3.1× slower | 306.6 | 1.76× slower | 210.8 | 1.33× faster | 95.9 | 1.13× faster | 123.6 | 1.06× slower |  |  | 186.7 | 3.0× slower |
| typed | per doc | 126.1 | 4.1× slower | 172.1 | 1.78× slower | 229.7 | 2.00× faster | 81.0 | 2.4× slower | 294.3 | 1.76× slower | 342.2 | 1.45× faster | 95.5 | 2.2× faster | 186.2 | 1.14× faster |  |  | 224.7 | 5.0× slower |
| write minimised | corpus | 246.5 | 1.90× slower | 1101.9 | 1.22× slower | 1038.6 | 3.7× faster |  |  | 751.7 | 1.40× faster | 630.4 | 1.48× faster | 374.1 | 31.1× faster | 456.9 | 1.48× faster | 69.7 |  | 1341.1 | 1.66× slower |
| write minimised | per doc | 346.9 | 2.9× slower | 1089.6 | ≈ equal | 894.8 | 4.3× faster |  |  | 911.0 | 1.47× faster | 823.8 | 1.67× faster | 396.7 | 35.1× faster | 581.8 | 1.87× faster | 69.4 |  | 1155.1 | 1.72× slower |
| write compact | per doc | 364.9 | 2.9× slower | 1149.7 | ≈ equal | 915.4 | 4.2× faster |  |  | 911.2 | 1.41× faster | 848.4 | 1.65× faster | 375.4 | 31.7× faster | 444.2 | 1.36× faster | 70.8 |  | 1182.3 | 1.76× slower |
| write canonical | corpus |  |  |  |  |  |  | 300.8 | 1.09× faster |  |  |  |  |  |  |  |  |  |  |  |  |
| write canonical | per doc |  |  |  |  |  |  | 343.8 | 1.60× faster | 579.1 | 1.07× slower |  |  |  |  |  |  |  |  |  |  |

### TypeScript

AMD EPYC-Milan Processor (4 cores, 15 GB), linux 6.8.0-155-generic x64, node 26.13.1, GC between tasks: yes. tinybench 6.2.3, 2000 ms per task after 500 ms warm-up.
JSON.parse → JSON.stringify changed the text of 6 documents (numbers a JS number can't hold exactly).

| Task | Input | Implementation | MB/s | µs / doc | ops/s | mean ms | p75 ms | p99 ms | vs JSON |
|---|---|---|---:|---:|---:|---:|---:|---:|---|
| parse | corpus | JSON.parse | 455.9 | 3.36 | 565.1 | 1.785 | 1.757 | 2.431 | baseline |
| parse | corpus | haus parseAll | 120.9 | 12.33 | 176.5 | 6.558 | 5.329 | 14.330 | 3.7× slower |
| parse | per doc | JSON.parse | 531.6 | 2.88 | 658.7 | 1.530 | 1.506 | 2.144 | baseline |
| parse | per doc | haus parse | 134.9 | 11.03 | 194.1 | 5.867 | 5.219 | 12.477 | 3.8× slower |
| typed | corpus | JSON.parse + Zod | 97.2 | 15.74 | 123.8 | 8.373 | 9.084 | 14.738 | 4.7× slower |
| typed | corpus | JSON.parse + Ajv | 228.0 | 6.71 | 294.3 | 3.569 | 3.818 | 6.777 | 2.00× slower |
| typed | corpus | JSON.parse + TypeBox | 228.6 | 6.69 | 288.2 | 3.560 | 3.791 | 6.636 | 1.99× slower |
| typed | corpus | haus parseAll + decode | 67.5 | 22.09 | 93.5 | 11.751 | 14.629 | 27.901 | 6.6× slower |
| typed | per doc | JSON.parse + Zod | 137.8 | 11.10 | 176.6 | 5.903 | 6.366 | 12.794 | 3.9× slower |
| typed | per doc | JSON.parse + Ajv | 322.0 | 4.75 | 399.4 | 2.526 | 2.484 | 3.541 | 1.65× slower |
| typed | per doc | JSON.parse + TypeBox | 267.7 | 5.71 | 331.3 | 3.038 | 3.021 | 4.027 | 1.99× slower |
| typed | per doc | haus parse + decode (h.parse) | 126.1 | 11.80 | 175.9 | 6.278 | 6.081 | 13.161 | 4.1× slower |
| write | corpus | JSON.stringify | 481.2 | 3.18 | 598.9 | 1.691 | 1.654 | 2.472 | baseline |
| write | corpus | fast-json-stringify | 169.9 | 8.66 | 229.2 | 4.609 | 5.117 | 8.698 | 2.7× slower |
| write | corpus | haus format minimised | 246.5 | 6.04 | 320.3 | 3.216 | 3.157 | 7.516 | 1.90× slower |
| write | corpus | haus h.stringify minimised (typed) | 202.5 | 7.08 | 286.3 | 3.768 | 3.645 | 7.471 | 2.2× slower |
| write | per doc | JSON.stringify | 1045.7 | 1.46 | 1301.2 | 0.778 | 0.764 | 1.344 | baseline |
| write | per doc | fast-json-stringify | 304.8 | 4.82 | 395.5 | 2.567 | 2.652 | 3.815 | 3.3× slower |
| write | per doc | haus stringify minimised | 346.9 | 4.29 | 445.6 | 2.282 | 2.224 | 3.362 | 2.9× slower |
| write | per doc | haus h.stringify minimised (typed) | 221.9 | 6.45 | 297.3 | 3.434 | 3.537 | 6.218 | 4.4× slower |
| write | per doc | haus stringify compact | 364.9 | 4.27 | 448.4 | 2.271 | 2.217 | 3.059 | 2.9× slower |

haus typed against JSON with the same schema (TypeScript): the validators and the writer are built from the JSON Schema convert derives from the haus schema (`corpus/<source>.schema.json`). Before timing, every validator accepted every document and rejected 5 mutated (type), 5 mutated (missing), 5 mutated (enum), 5 mutated (format); the typed haus write writes other text than the document (members in the schema's order, members it doesn't list dropped) for 176 documents, fast-json-stringify writes other text than JSON.stringify for 246. zod 4.6.7, ajv 8.20.0, ajv-formats 3.0.1, typebox 1.4.4, fast-json-stringify 7.3.1.

| Task | Input | haus | JSON | JSON MB/s | haus MB/s | haus vs JSON |
|---|---|---|---|---:|---:|---:|
| typed (parse + check) | corpus | haus parseAll + decode | JSON.parse | 455.9 | 67.5 | 6.6× slower |
| typed (parse + check) | corpus | haus parseAll + decode | JSON.parse + Zod | 97.2 | 67.5 | 1.40× slower |
| typed (parse + check) | corpus | haus parseAll + decode | JSON.parse + Ajv | 228.0 | 67.5 | 3.3× slower |
| typed (parse + check) | corpus | haus parseAll + decode | JSON.parse + TypeBox | 228.6 | 67.5 | 3.3× slower |
| typed (parse + check) | per doc | haus parse + decode (h.parse) | JSON.parse | 531.6 | 126.1 | 4.1× slower |
| typed (parse + check) | per doc | haus parse + decode (h.parse) | JSON.parse + Zod | 137.8 | 126.1 | 1.06× slower |
| typed (parse + check) | per doc | haus parse + decode (h.parse) | JSON.parse + Ajv | 322.0 | 126.1 | 2.5× slower |
| typed (parse + check) | per doc | haus parse + decode (h.parse) | JSON.parse + TypeBox | 267.7 | 126.1 | 2.1× slower |
| typed write | corpus | haus h.stringify minimised (typed) | JSON.stringify | 481.2 | 202.5 | 2.2× slower |
| typed write | corpus | haus h.stringify minimised (typed) | fast-json-stringify | 169.9 | 202.5 | 1.22× faster |
| typed write | per doc | haus h.stringify minimised (typed) | JSON.stringify | 1045.7 | 221.9 | 4.4× slower |
| typed write | per doc | haus h.stringify minimised (typed) | fast-json-stringify | 304.8 | 221.9 | 1.34× slower |

### Rust

AMD EPYC-Milan Processor (4 cores, 15 GB), linux 6.8.0-155-generic x64, rustc 1.99.0 (b940084d7 2026-09-28). criterion 0.8.2, 3000 ms per task after 1000 ms warm-up.
p75 and p99 are over criterion's samples (each the mean of a batch of calls). serde_json's `Value` wrote 0 documents back as another document (numbers in another spelling; it also sorts members, which isn't counted).

| Task | Input | Implementation | MB/s | µs / doc | ops/s | mean ms | p75 ms | p99 ms | vs JSON |
|---|---|---|---:|---:|---:|---:|---:|---:|---|
| parse | corpus | serde_json::from_str (Value) | 294.6 | 5.19 | 362.0 | 2.763 | 2.756 | 3.056 | baseline |
| parse | corpus | haus::parse | 280.6 | 5.31 | 354.0 | 2.825 | 2.820 | 2.991 | ≈ equal |
| parse | per doc | serde_json::from_str (Value) | 314.3 | 4.86 | 386.4 | 2.588 | 2.591 | 2.772 | baseline |
| parse | per doc | haus::parse | 269.0 | 5.53 | 339.9 | 2.942 | 2.958 | 3.079 | 1.14× slower |
| typed | corpus | haus::parse + Schema::decode | 184.2 | 8.09 | 232.4 | 4.302 | 4.308 | 4.687 | 1.56× slower |
| typed | per doc | haus::parse + Schema::decode | 172.1 | 8.64 | 217.4 | 4.599 | 4.594 | 5.069 | 1.78× slower |
| write | corpus | serde_json::to_string | 1385.3 | 1.10 | 1702.2 | 0.587 | 0.592 | 0.600 | baseline |
| write | corpus | haus::to_string_minimised (stream) | 1101.9 | 1.35 | 1390.2 | 0.719 | 0.728 | 0.789 | 1.22× slower |
| write | per doc | serde_json::to_string | 1160.9 | 1.32 | 1427.5 | 0.701 | 0.701 | 0.771 | baseline |
| write | per doc | haus::to_string_minimised | 1089.6 | 1.37 | 1376.6 | 0.726 | 0.731 | 0.797 | ≈ equal |
| write | per doc | haus::to_string (compact) | 1149.7 | 1.35 | 1387.5 | 0.721 | 0.723 | 0.733 | ≈ equal |

### Go

AMD EPYC-Milan Processor (4 cores, 15 GB), linux 6.8.0-155-generic x64, go1.27.4, GC between tasks: yes. testing.Benchmark (b.Loop), 3000 ms per task after 1000 ms warm-up.
p75 and p99 are over the samples (each the mean of one testing.Benchmark run); allocations are testing's (-benchmem). encoding/json through `any` wrote 6 documents back as another document (numbers as float64; it also sorts members, which isn't counted).

| Task | Input | Implementation | MB/s | µs / doc | ops/s | mean ms | p75 ms | p99 ms | allocs / doc | KB allocated / doc | vs JSON |
|---|---|---|---:|---:|---:|---:|---:|---:|---:|---:|---|
| parse | corpus | encoding/json Unmarshal into any | 125.3 | 12.21 | 154.0 | 6.494 | 6.572 | 6.801 | 116 | 5.7 | baseline |
| parse | corpus | goccy/go-json Unmarshal into any | 390.9 | 3.91 | 480.4 | 2.082 | 2.116 | 2.152 | 95 | 4.4 | 3.1× faster |
| parse | corpus | haus.ParseAll | 365.6 | 4.07 | 461.3 | 2.168 | 2.184 | 2.200 | 44 | 3.9 | 3.0× faster |
| parse | per doc | encoding/json Unmarshal into any | 118.3 | 12.92 | 145.5 | 6.874 | 6.902 | 7.134 | 117 | 5.7 | baseline |
| parse | per doc | goccy/go-json Unmarshal into any | 385.3 | 3.97 | 473.7 | 2.111 | 2.151 | 2.189 | 96 | 4.4 | 3.3× faster |
| parse | per doc | haus.Parse | 329.1 | 4.52 | 415.8 | 2.405 | 2.426 | 2.503 | 47 | 4.0 | 2.9× faster |
| typed | corpus | haus.ParseAll + Type.Decode | 248.8 | 5.99 | 313.9 | 3.185 | 3.190 | 3.379 | 47 | 4.1 | 2.0× faster |
| typed | per doc | encoding/json Unmarshal into the Go types | 190.8 | 8.01 | 234.5 | 4.264 | 4.303 | 4.515 | 37 | 2.4 | 1.61× faster |
| typed | per doc | goccy/go-json Unmarshal into the Go types | 431.2 | 3.55 | 530.2 | 1.886 | 1.912 | 1.986 | 42 | 2.9 | 3.6× faster |
| typed | per doc | haus Type.Parse (haus.Parse + Type.Decode) | 229.7 | 6.48 | 290.2 | 3.445 | 3.490 | 3.693 | 50 | 4.2 | 2.00× faster |
| write | corpus | encoding/json Marshal of any | 290.0 | 5.28 | 356.1 | 2.808 | 2.824 | 3.028 | 1 | 1.7 | baseline |
| write | corpus | goccy/go-json Marshal of any | 502.9 | 3.04 | 617.6 | 1.619 | 1.631 | 1.708 | 0 | 1.5 | 1.73× faster |
| write | corpus | haus.FormatValues (minimised, a stream) | 1038.6 | 1.43 | 1310.4 | 0.763 | 0.776 | 0.808 | 0 | 1.5 | 3.7× faster |
| write | per doc | encoding/json Marshal of any | 212.7 | 7.19 | 261.4 | 3.826 | 3.877 | 4.080 | 21 | 4.3 | baseline |
| write | per doc | goccy/go-json Marshal of any | 470.7 | 3.25 | 578.5 | 1.729 | 1.764 | 1.858 | 1 | 1.6 | 2.2× faster |
| write | per doc | encoding/json Marshal of the Go types | 313.3 | 4.68 | 401.5 | 2.491 | 2.528 | 2.674 | 5 | 3.8 | 1.54× faster |
| write | per doc | goccy/go-json Marshal of the Go types | 744.8 | 1.97 | 954.3 | 1.048 | 1.051 | 1.106 | 1 | 1.5 | 3.7× faster |
| write | per doc | haus.FormatValue (minimised) | 894.8 | 1.66 | 1129.7 | 0.885 | 0.892 | 0.923 | 1 | 1.5 | 4.3× faster |
| write | per doc | haus.FormatValue (compact) | 915.4 | 1.70 | 1104.1 | 0.906 | 0.917 | 0.935 | 1 | 1.6 | 4.2× faster |
| write | per doc | haus Type.Format minimised (typed: Type.Encode + FormatValue in one pass) | 527.0 | 2.72 | 691.2 | 1.447 | 1.469 | 1.572 | 2 | 1.5 | 2.6× faster |

haus typed against JSON with the same schema (Go): the Go types (decoded and encoded by encoding/json and by goccy/go-json) are generated from the JSON Schema convert derives from the haus schema (`corpus/<source>.schema.json`). Before timing, every baseline accepted every document and rejected 0 of 5 mutated (enum), 5 of 5 mutated (format), 0 of 5 mutated (missing), 5 of 5 mutated (type); the typed haus write writes other text than the document (members in the schema's order, members it doesn't list dropped) for 35 documents, encoding/json's write of the Go types other text than the document for 244; the typed JSON round trip (decode into the Go types, encode) gives the members the schema lists with the same values, but encoding/json rounds numbers in 0, respells date-times in 4 and drops optional members that are null in 54 documents; goccy/go-json rounds numbers in 0, respells date-times in 4 and drops optional members that are null in 54 documents. encoding/json go1.27.4, goccy/go-json v0.12.0.

| Task | Input | haus | JSON | JSON MB/s | haus MB/s | haus vs JSON |
|---|---|---|---|---:|---:|---:|
| typed (parse + check) | corpus | haus.ParseAll + Type.Decode | encoding/json Unmarshal into any | 125.3 | 248.8 | 2.0× faster |
| typed (parse + check) | corpus | haus.ParseAll + Type.Decode | goccy/go-json Unmarshal into any | 390.9 | 248.8 | 1.53× slower |
| typed (parse + check) | per doc | haus Type.Parse (haus.Parse + Type.Decode) | encoding/json Unmarshal into any | 118.3 | 229.7 | 2.00× faster |
| typed (parse + check) | per doc | haus Type.Parse (haus.Parse + Type.Decode) | goccy/go-json Unmarshal into any | 385.3 | 229.7 | 1.63× slower |
| typed (parse + check) | per doc | haus Type.Parse (haus.Parse + Type.Decode) | encoding/json Unmarshal into the Go types | 190.8 | 229.7 | 1.24× faster |
| typed (parse + check) | per doc | haus Type.Parse (haus.Parse + Type.Decode) | goccy/go-json Unmarshal into the Go types | 431.2 | 229.7 | 1.83× slower |

### Python

AMD EPYC-Milan Processor (4 cores, 15 GB), linux 6.8.0-155-generic x64, CPython 3.14.10, GC between tasks: yes. time.perf_counter_ns (equal batches), 3000 ms per task after 500 ms warm-up.
p75 and p99 are over the samples (each the mean of a batch of calls). The Python binding has no compact or minimised writer yet: haus's write is `haus.canonical` (minimised, keys sorted). json.loads → json.dumps wrote 0 documents back as another document (numbers as float).

| Task | Input | Implementation | MB/s | µs / doc | ops/s | mean ms | p75 ms | p99 ms | vs JSON |
|---|---|---|---:|---:|---:|---:|---:|---:|---|
| parse | corpus | json.loads | 182.3 | 8.39 | 224.1 | 4.463 | 4.318 | 5.488 | baseline |
| parse | corpus | orjson.loads | 364.0 | 4.20 | 447.3 | 2.236 | 2.666 | 3.038 | 2.00× faster |
| parse | corpus | haus.parse_all | 133.2 | 11.18 | 168.1 | 5.950 | 5.718 | 8.313 | 1.33× slower |
| parse | per doc | json.loads | 196.4 | 7.78 | 241.5 | 4.141 | 3.952 | 5.683 | baseline |
| parse | per doc | orjson.loads | 350.5 | 4.36 | 431.0 | 2.320 | 2.757 | 3.162 | 1.78× faster |
| parse | per doc | haus.parse | 102.6 | 14.51 | 129.6 | 7.717 | 9.148 | 9.400 | 1.86× slower |
| typed | corpus | haus.parse_all + SchemaType.decode | 57.5 | 25.89 | 72.6 | 13.775 | 16.383 | 17.938 | 3.1× slower |
| typed | per doc | SchemaType.parse | 81.0 | 18.37 | 102.3 | 9.772 | 11.159 | 11.977 | 2.4× slower |
| typed | per doc | pydantic TypeAdapter.validate_json (strict) | 126.4 | 12.10 | 155.4 | 6.435 | 7.288 | 7.831 | 1.55× slower |
| typed | per doc | msgspec.json.Decoder(type).decode | 413.2 | 3.70 | 508.1 | 1.968 | 1.795 | 2.778 | 2.1× faster |
| write | corpus | json.dumps | 282.2 | 5.42 | 346.8 | 2.884 | 2.943 | 2.956 | baseline |
| write | corpus | orjson.dumps | 2518.3 | 0.61 | 3094.4 | 0.323 | 0.321 | 0.352 | 8.9× faster |
| write | corpus | haus.canonical (each, a stream) | 300.8 | 4.95 | 379.5 | 2.635 | 2.662 | 2.802 | 1.09× faster |
| write | per doc | json.dumps | 220.1 | 6.95 | 270.6 | 3.695 | 3.737 | 3.812 | baseline |
| write | per doc | orjson.dumps | 2111.6 | 0.72 | 2596.4 | 0.385 | 0.386 | 0.403 | 9.6× faster |
| write | per doc | haus.canonical | 343.8 | 4.33 | 434.3 | 2.303 | 2.313 | 2.326 | 1.60× faster |
| write | per doc | SchemaType.canonical (typed) | 29.7 | 48.15 | 39.0 | 25.615 | 25.896 | 26.542 | 6.9× slower |
| write | per doc | pydantic TypeAdapter.dump_json (typed) | 332.3 | 4.43 | 424.6 | 2.355 | 2.299 | 2.822 | 1.57× faster |
| write | per doc | msgspec.json.Encoder.encode (typed) | 1127.1 | 1.30 | 1440.5 | 0.694 | 0.718 | 0.741 | 5.3× faster |

haus typed against JSON with the same schema (Python): the validators and the writer are built from the JSON Schema convert derives from the haus schema (`corpus/<source>.schema.json`). Before timing, every validator accepted every document and rejected 5 mutated (type), 5 mutated (missing), 5 mutated (enum), 5 mutated (format); the typed haus write writes other text than the document (members in the schema's order, members it doesn't list dropped) for 35 documents, pydantic or msgspec writes other text than the document for 190. orjson 3.13.0, pydantic 2.14.3, msgspec 0.22.0.

| Task | Input | haus | JSON | JSON MB/s | haus MB/s | haus vs JSON |
|---|---|---|---|---:|---:|---:|
| typed (parse + check) | corpus | haus.parse_all + SchemaType.decode | json.loads | 182.3 | 57.5 | 3.1× slower |
| typed (parse + check) | corpus | haus.parse_all + SchemaType.decode | orjson.loads | 364.0 | 57.5 | 6.2× slower |
| typed (parse + check) | per doc | SchemaType.parse | json.loads | 196.4 | 81.0 | 2.4× slower |
| typed (parse + check) | per doc | SchemaType.parse | orjson.loads | 350.5 | 81.0 | 4.2× slower |
| typed (parse + check) | per doc | SchemaType.parse | pydantic TypeAdapter.validate_json (strict) | 126.4 | 81.0 | 1.52× slower |
| typed (parse + check) | per doc | SchemaType.parse | msgspec.json.Decoder(type).decode | 413.2 | 81.0 | 5.0× slower |
| typed write | per doc | SchemaType.canonical (typed) | json.dumps | 220.1 | 29.7 | 6.9× slower |
| typed write | per doc | SchemaType.canonical (typed) | orjson.dumps | 2111.6 | 29.7 | 66.5× slower |
| typed write | per doc | SchemaType.canonical (typed) | pydantic TypeAdapter.dump_json (typed) | 332.3 | 29.7 | 10.9× slower |
| typed write | per doc | SchemaType.canonical (typed) | msgspec.json.Encoder.encode (typed) | 1127.1 | 29.7 | 36.9× slower |

### JVM

AMD EPYC-Milan Processor (4 cores, 15 GB), linux 6.8.0-155-generic x64, java 25.0.5.1+2-LTS (OpenJDK 64-Bit Server VM, Eclipse Adoptium), GC between tasks: yes. JMH 1.37 (average time; 1 round, a fork per task and round), 3000 ms per task after 2000 ms warm-up.
p75 and p99 are over the samples (each the mean of one JMH iteration, of every round); bytes allocated are JMH's gc profiler's (gc.alloc.rate.norm), the number of allocations isn't counted. Jackson's `JsonNode` tree wrote 0 documents back as another document (floating-point numbers as double).

| Task | Input | Implementation | MB/s | µs / doc | ops/s | mean ms | p75 ms | p99 ms | KB allocated / doc | vs JSON |
|---|---|---|---:|---:|---:|---:|---:|---:|---:|---|
| parse | corpus | ObjectMapper.readTree (JsonNode) | 553.7 | 2.76 | 680.4 | 1.470 | 1.483 | 1.527 | 4.6 | baseline |
| parse | corpus | Haus.parseAll | 482.0 | 3.09 | 608.1 | 1.644 | 1.657 | 1.688 | 4.6 | 1.12× slower |
| parse | per doc | ObjectMapper.readTree (JsonNode) | 532.1 | 2.87 | 654.3 | 1.528 | 1.541 | 1.592 | 5.4 | baseline |
| parse | per doc | Haus.parse | 451.3 | 3.30 | 570.1 | 1.754 | 1.764 | 1.838 | 6.7 | 1.15× slower |
| typed | corpus | Haus.parseAll + SchemaType.decode | 306.6 | 4.86 | 386.9 | 2.585 | 2.605 | 2.665 | 6.2 | 1.76× slower |
| typed | per doc | Haus.parse + SchemaType.decode | 294.3 | 5.05 | 371.9 | 2.689 | 2.770 | 2.849 | 8.3 | 1.76× slower |
| write | corpus | ObjectMapper.writeValueAsString | 549.9 | 2.78 | 675.6 | 1.480 | 1.493 | 1.496 | 10.4 | baseline |
| write | corpus | Haus.writeAll (minimised, a stream) | 751.7 | 1.98 | 948.4 | 1.054 | 1.062 | 1.116 | 10.9 | 1.40× faster |
| write | per doc | ObjectMapper.writeValueAsString | 634.8 | 2.41 | 780.5 | 1.281 | 1.303 | 1.311 | 2.9 | baseline |
| write | per doc | Haus.write (minimised) | 911.0 | 1.63 | 1150.1 | 0.869 | 0.873 | 0.877 | 6.1 | 1.47× faster |
| write | per doc | Haus.write (compact) | 911.2 | 1.71 | 1099.0 | 0.910 | 0.912 | 0.944 | 6.3 | 1.41× faster |
| write | per doc | SchemaType.encode + Haus.write (minimised) (typed) | 496.6 | 2.89 | 651.3 | 1.535 | 1.562 | 1.600 | 4.4 | 1.20× slower |
| write | per doc | ObjectMapper.writeValueAsString (members sorted) | 407.7 | 3.75 | 501.3 | 1.995 | 2.010 | 2.079 | 4.5 | 1.56× slower |
| write | per doc | Haus.canonical | 579.1 | 2.57 | 731.6 | 1.367 | 1.386 | 1.484 | 6.7 | 1.07× slower |

### Zig

unknown (4 cores, 0 GB), linux 6.8.0-155-generic x64, zig 0.17.1 (fast). own timer (std.Io awake clock): warm-up, then equal batches, 3000 ms per task after 1000 ms warm-up.
p75 and p99 are over the samples (each the mean of a batch of calls). gh-archive is not measured (personal data). std.json's `Value` wrote 6 documents back as another document (numbers as i64 or f64).

| Task | Input | Implementation | MB/s | µs / doc | ops/s | mean ms | p75 ms | p99 ms | vs JSON |
|---|---|---|---:|---:|---:|---:|---:|---:|---|
| parse | corpus | std.json.parseFromSlice (Value) | 163.1 | 9.38 | 200.5 | 4.988 | 5.012 | 5.238 | baseline |
| parse | corpus | haus.parseAll | 379.4 | 3.93 | 478.7 | 2.089 | 2.098 | 2.236 | 2.4× faster |
| parse | per doc | std.json.parseFromSlice (Value) | 242.9 | 6.29 | 298.7 | 3.348 | 3.354 | 3.606 | baseline |
| parse | per doc | haus.parse | 592.7 | 2.51 | 748.8 | 1.335 | 1.334 | 1.422 | 2.5× faster |
| typed | corpus | haus.parseAll + decoding.decode | 210.8 | 7.07 | 265.9 | 3.760 | 3.761 | 4.022 | 1.33× faster |
| typed | per doc | decoding.decodeText (parse + decode) | 342.2 | 4.35 | 432.4 | 2.313 | 2.323 | 2.455 | 1.45× faster |
| write | corpus | std.json.Stringify.valueAlloc | 438.2 | 3.49 | 538.5 | 1.857 | 1.887 | 1.925 | baseline |
| write | corpus | haus.stringifyAll minimised (stream) | 630.4 | 2.36 | 795.3 | 1.257 | 1.266 | 1.274 | 1.48× faster |
| write | per doc | std.json.Stringify.valueAlloc | 505.8 | 3.02 | 621.9 | 1.608 | 1.608 | 1.719 | baseline |
| write | per doc | haus.stringify minimised | 823.8 | 1.81 | 1040.7 | 0.961 | 0.963 | 1.026 | 1.67× faster |
| write | per doc | haus.stringify compact | 848.4 | 1.84 | 1023.9 | 0.977 | 0.981 | 1.031 | 1.65× faster |
| write | per doc | decoding.encode + haus.stringify minimised (typed) | 286.7 | 5.00 | 376.3 | 2.658 | 2.678 | 2.831 | 1.65× slower |

### Swift

AMD EPYC-Milan Processor (4 cores, 15 GB), linux 6.8.0-155-generic x64, swift 6.4.2 (release), swift-foundation. own timer (ContinuousClock): warm-up, then equal batches, 3000 ms per task after 1000 ms warm-up.
p75 and p99 are over the samples (each the mean of a batch of calls). gh-archive is not measured (personal data). The rows with the Swift types (haus's Codable support, JSONDecoder, JSONEncoder) are to be compared with each other: "vs JSON" is against JSONSerialization. JSONSerialization wrote 6 documents back as another document (floating-point numbers as Double).

| Task | Input | Implementation | MB/s | µs / doc | ops/s | mean ms | p75 ms | p99 ms | vs JSON |
|---|---|---|---:|---:|---:|---:|---:|---:|---|
| parse | corpus | JSONSerialization.jsonObject | 87.3 | 17.53 | 107.2 | 9.326 | 9.571 | 10.057 | baseline |
| parse | corpus | parseAll | 160.3 | 9.29 | 202.2 | 4.945 | 4.956 | 5.396 | 1.89× faster |
| parse | per doc | JSONSerialization.jsonObject | 44.0 | 34.74 | 54.1 | 18.483 | 18.532 | 19.889 | baseline |
| parse | per doc | parse | 166.4 | 8.94 | 210.2 | 4.758 | 4.744 | 5.425 | 3.9× faster |
| typed | corpus | parseAll + SchemaType.decode | 95.9 | 15.54 | 121.0 | 8.266 | 8.296 | 9.433 | 1.13× faster |
| typed | per doc | parse + SchemaType.decode | 95.5 | 15.58 | 120.6 | 8.290 | 8.341 | 8.857 | 2.2× faster |
| typed | per doc | JSONDecoder into the Swift types | 57.3 | 26.70 | 70.4 | 14.202 | 14.425 | 15.693 | 1.30× faster |
| typed | per doc | parse + SchemaType.decode into the Swift types | 48.7 | 30.54 | 61.5 | 16.248 | 16.439 | 16.743 | 1.14× faster |
| write | corpus | JSONSerialization.data | 12.4 | 123.79 | 15.2 | 65.856 | 66.731 | 68.399 | baseline |
| write | corpus | stringifyAll minimised (stream) | 374.1 | 3.98 | 472.0 | 2.119 | 2.117 | 2.281 | 31.1× faster |
| write | per doc | JSONSerialization.data | 11.6 | 131.51 | 14.3 | 69.965 | 70.125 | 70.453 | baseline |
| write | per doc | stringify minimised | 396.7 | 3.75 | 501.1 | 1.995 | 1.983 | 2.354 | 35.1× faster |
| write | per doc | stringify compact | 375.4 | 4.15 | 452.8 | 2.209 | 2.199 | 2.452 | 31.7× faster |
| write | per doc | SchemaType.encode + stringify minimised (typed) | 158.4 | 9.05 | 207.7 | 4.815 | 4.828 | 4.968 | 14.5× faster |
| write | per doc | JSONEncoder of the Swift types (typed) | 60.7 | 24.11 | 78.0 | 12.827 | 13.080 | 13.590 | 5.5× faster |
| write | per doc | SchemaType.encode of the Swift types + stringify minimised (typed) | 57.2 | 24.98 | 75.2 | 13.291 | 13.511 | 14.669 | 5.3× faster |

### OCaml

AMD EPYC-Milan Processor (4 cores, 15 GB), linux 6.8.0-155-generic x64, ocaml 5.4.0 (ocamlopt), GC between tasks: yes. own timer (Unix.gettimeofday): warm-up, then equal batches, 3000 ms per task after 1000 ms warm-up.
p75 and p99 are over the samples (each the mean of a batch of calls). gh-archive is not measured (personal data). Yojson wrote 2 documents back as another document (floating-point numbers as float).

| Task | Input | Implementation | MB/s | µs / doc | ops/s | mean ms | p75 ms | p99 ms | vs JSON |
|---|---|---|---:|---:|---:|---:|---:|---:|---|
| parse | corpus | Yojson.Safe.from_string | 134.0 | 11.42 | 164.6 | 6.074 | 6.162 | 6.386 | baseline |
| parse | corpus | Parser.parse_all | 175.6 | 8.49 | 221.5 | 4.515 | 4.541 | 4.872 | 1.35× faster |
| parse | per doc | Yojson.Safe.from_string | 167.4 | 9.13 | 205.8 | 4.859 | 4.903 | 5.062 | baseline |
| parse | per doc | Parser.parse | 289.3 | 5.14 | 365.5 | 2.736 | 2.750 | 2.953 | 1.78× faster |
| typed | corpus | Parser.parse_all + Decode.decode_value | 123.6 | 12.06 | 155.9 | 6.414 | 6.547 | 6.954 | 1.06× slower |
| typed | per doc | Parser.parse + Decode.decode_value | 186.2 | 7.99 | 235.2 | 4.252 | 4.349 | 4.608 | 1.14× faster |
| write | corpus | Yojson.Safe.to_string | 317.7 | 4.81 | 390.4 | 2.561 | 2.579 | 2.631 | baseline |
| write | corpus | Layout.write_all minimised (stream) | 456.9 | 3.26 | 576.4 | 1.735 | 1.751 | 1.849 | 1.48× faster |
| write | per doc | Yojson.Safe.to_string | 319.5 | 4.78 | 392.9 | 2.545 | 2.588 | 2.728 | baseline |
| write | per doc | Layout.write minimised | 581.8 | 2.56 | 735.0 | 1.361 | 1.369 | 1.455 | 1.87× faster |
| write | per doc | Layout.write compact | 444.2 | 3.51 | 536.2 | 1.865 | 1.876 | 2.136 | 1.36× faster |
| write | per doc | Decode.encode + Layout.write minimised (typed) | 210.3 | 6.81 | 275.9 | 3.624 | 3.621 | 4.249 | 1.42× slower |

### Roc

AMD EPYC-Milan Processor (4 cores, 15 GB), linux 6.8.0-155-generic x64, roc 0.1.0 (speed). own timer (basic-cli's Monotonic): warm-up, then equal batches, 3000 ms per task after 1000 ms warm-up.
p75 and p99 are over the samples (each the mean of a batch of calls). gh-archive is not measured (personal data); a source whose schema `haus-gen roc` refuses has no typed tasks. No JSON to compare with: Roc's `Json` only reads JSON into a program's own types.

| Task | Input | Implementation | MB/s | µs / doc | ops/s | mean ms | p75 ms | p99 ms | vs JSON |
|---|---|---|---:|---:|---:|---:|---:|---:|---:|
| parse | corpus | Value.parse_all | 94.1 | 15.83 | 118.7 | 8.423 | 8.453 | 8.951 |  |
| parse | per doc | Value.parse | 96.0 | 15.49 | 121.3 | 8.243 | 8.256 | 9.137 |  |
| write | corpus | Encode.stream_minimised | 69.7 | 21.39 | 87.9 | 11.379 | 11.435 | 12.174 |  |
| write | per doc | Encode.minimised | 69.4 | 21.44 | 87.7 | 11.406 | 11.580 | 12.289 |  |
| write | per doc | Encode.to_str (compact) | 70.8 | 22.00 | 85.4 | 11.706 | 11.869 | 12.135 |  |

### Blood

AMD EPYC-Milan Processor (4 cores, 15 GB), linux 6.8.0-155-generic x64, blood 0.0.23 (release). own timer (std.sys.Clock.now): warm-up, then equal batches, 1500 ms per task after 500 ms warm-up.
p75 and p99 are over the samples (each the mean of a batch of calls). gh-archive is not measured (personal data). std.json's `Value` wrote 0 documents back as another text (it keeps numbers as they are written).

| Task | Input | Implementation | MB/s | µs / doc | ops/s | mean ms | p75 ms | p99 ms | vs JSON |
|---|---|---|---:|---:|---:|---:|---:|---:|---|
| parse | corpus | std.json.decode (Value) | 573.9 | 2.67 | 705.2 | 1.418 | 1.421 | 1.439 | baseline |
| parse | corpus | haus.parse_all | 366.8 | 4.06 | 462.8 | 2.161 | 2.163 | 2.287 | 1.52× slower |
| parse | per doc | std.json.decode (Value) | 1148.0 | 1.33 | 1411.5 | 0.708 | 0.721 | 0.727 | baseline |
| parse | per doc | haus.parse | 508.4 | 2.93 | 642.2 | 1.557 | 1.559 | 1.562 | 2.2× slower |
| typed | corpus | haus.parse_all + decode_value_with | 186.7 | 7.98 | 235.6 | 4.245 | 4.280 | 5.567 | 3.0× slower |
| typed | per doc | haus.parse + decode_value_with | 224.7 | 6.62 | 283.8 | 3.523 | 3.519 | 3.736 | 5.0× slower |
| write | corpus | std.json.encode | 2288.3 | 0.67 | 2811.8 | 0.356 | 0.354 | 0.427 | baseline |
| write | corpus | haus.stringify_all minimised (stream) | 1341.1 | 1.11 | 1692.1 | 0.591 | 0.590 | 0.612 | 1.66× slower |
| write | per doc | std.json.encode | 2046.9 | 0.75 | 2516.8 | 0.397 | 0.396 | 0.456 | baseline |
| write | per doc | haus.stringify minimised | 1155.1 | 1.29 | 1459.3 | 0.685 | 0.686 | 0.711 | 1.72× slower |
| write | per doc | haus.stringify compact | 1182.3 | 1.32 | 1426.9 | 0.701 | 0.703 | 0.784 | 1.76× slower |
| write | per doc | haus.encode_decoded + stringify minimised (typed) | 414.4 | 3.46 | 543.8 | 1.839 | 1.862 | 1.891 | 4.6× slower |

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
| parse | corpus | 72.8 | 2.7× slower | 118.2 | ≈ equal | 187.2 | 3.8× faster | 52.3 | 1.63× slower | 369.8 | 1.22× faster | 199.8 | 2.5× faster | 78.1 | 2.2× faster | 157.3 | 2.1× faster | 44.2 |  | 184.7 | 1.21× slower |
| parse | per doc | 72.4 | 2.8× slower | 141.5 | 1.20× slower | 166.6 | 3.6× faster | 33.2 | 2.0× slower | 392.2 | 1.25× faster | 409.8 | 2.7× faster | 88.0 | 6.1× faster | 213.5 | 2.6× faster | 44.8 |  | 268.1 | 2.1× slower |
| typed | corpus | 42.2 | 4.7× slower | 75.5 | 1.63× slower | 125.6 | 2.5× faster | 26.4 | 3.2× slower | 225.5 | 1.34× slower | 99.0 | 1.22× faster | 36.6 | ≈ equal | 86.6 | 1.16× faster | 18.4 |  | 100.7 | 2.2× slower |
| typed | per doc | 66.1 | 3.0× slower | 82.3 | 2.1× slower | 107.0 | 2.3× faster | 49.4 | 1.34× slower | 218.8 | 1.43× slower | 220.5 | 1.43× faster | 37.8 | 2.6× faster | 127.9 | 1.53× faster | 18.7 |  | 121.8 | 4.6× slower |
| write minimised | corpus | 145.5 | 4.6× slower | 710.9 | 1.14× slower | 730.8 | 4.3× faster |  |  | 615.4 | 1.45× faster | 407.6 | 1.23× faster | 181.6 | 33.1× faster | 343.4 | 1.44× faster | 43.8 |  | 616.1 | 1.58× slower |
| write minimised | per doc | 182.3 | 3.0× slower | 776.3 | 1.07× faster | 556.5 | 4.5× faster |  |  | 578.1 | 1.24× faster | 615.0 | 1.36× faster | 168.8 | 37.2× faster | 416.5 | 1.30× faster | 43.3 |  | 594.3 | 1.60× slower |
| write compact | per doc | 215.6 | 2.9× slower | 875.4 | 1.06× faster | 624.8 | 4.5× faster |  |  | 586.0 | 1.10× faster | 639.9 | 1.25× faster | 174.9 | 33.8× faster | 393.8 | 1.08× faster | 47.3 |  | 666.4 | 1.62× slower |
| write canonical | corpus |  |  |  |  |  |  | 178.2 | 1.20× faster |  |  |  |  |  |  |  |  |  |  |  |  |
| write canonical | per doc |  |  |  |  |  |  | 181.0 | 2.1× faster | 528.9 | 1.14× faster |  |  |  |  |  |  |  |  |  |  |

### TypeScript

AMD EPYC-Milan Processor (4 cores, 15 GB), linux 6.8.0-155-generic x64, node 26.13.1, GC between tasks: yes. tinybench 6.2.3, 2000 ms per task after 500 ms warm-up.
JSON.parse → JSON.stringify changed the text of 0 documents (numbers a JS number can't hold exactly).

| Task | Input | Implementation | MB/s | µs / doc | ops/s | mean ms | p75 ms | p99 ms | vs JSON |
|---|---|---|---:|---:|---:|---:|---:|---:|---|
| parse | corpus | JSON.parse | 226.1 | 1.74 | 2427.9 | 0.417 | 0.424 | 0.796 | baseline |
| parse | corpus | haus parseAll | 72.8 | 4.79 | 1230.9 | 1.145 | 0.777 | 8.527 | 2.7× slower |
| parse | per doc | JSON.parse | 228.2 | 1.72 | 2442.8 | 0.412 | 0.410 | 0.620 | baseline |
| parse | per doc | haus parse | 72.4 | 4.79 | 1163.8 | 1.144 | 0.813 | 6.476 | 2.8× slower |
| typed | corpus | JSON.parse + Zod | 41.8 | 9.43 | 448.7 | 2.253 | 2.217 | 3.138 | 5.4× slower |
| typed | corpus | JSON.parse + Ajv | 103.1 | 3.82 | 1103.2 | 0.914 | 0.909 | 1.363 | 2.2× slower |
| typed | corpus | JSON.parse + TypeBox | 86.8 | 4.54 | 926.5 | 1.085 | 1.075 | 1.557 | 2.6× slower |
| typed | corpus | haus parseAll + decode | 42.2 | 8.26 | 621.5 | 1.973 | 1.536 | 7.545 | 4.7× slower |
| typed | per doc | JSON.parse + Zod | 42.0 | 9.36 | 449.4 | 2.237 | 2.224 | 2.868 | 5.4× slower |
| typed | per doc | JSON.parse + Ajv | 96.1 | 4.09 | 1028.6 | 0.978 | 0.968 | 1.329 | 2.4× slower |
| typed | per doc | JSON.parse + TypeBox | 82.3 | 4.78 | 880.6 | 1.142 | 1.125 | 1.570 | 2.8× slower |
| typed | per doc | haus parse + decode (h.parse) | 66.1 | 5.24 | 1014.3 | 1.253 | 0.947 | 6.387 | 3.0× slower |
| write | corpus | JSON.stringify | 759.8 | 0.52 | 8129.5 | 0.124 | 0.125 | 0.170 | baseline |
| write | corpus | fast-json-stringify | 78.3 | 5.03 | 845.7 | 1.202 | 1.167 | 2.123 | 9.7× slower |
| write | corpus | haus format minimised | 145.5 | 2.40 | 1844.2 | 0.573 | 0.532 | 1.486 | 4.6× slower |
| write | corpus | haus h.stringify minimised (typed) | 172.6 | 2.02 | 2115.0 | 0.482 | 0.468 | 0.841 | 3.9× slower |
| write | per doc | JSON.stringify | 614.8 | 0.64 | 6592.1 | 0.153 | 0.154 | 0.178 | baseline |
| write | per doc | fast-json-stringify | 80.2 | 4.90 | 859.9 | 1.170 | 1.158 | 1.598 | 7.7× slower |
| write | per doc | haus stringify minimised | 182.3 | 1.90 | 2231.7 | 0.455 | 0.446 | 0.717 | 3.0× slower |
| write | per doc | haus h.stringify minimised (typed) | 175.9 | 1.97 | 2163.9 | 0.470 | 0.460 | 0.772 | 3.1× slower |
| write | per doc | haus stringify compact | 215.6 | 1.83 | 2325.3 | 0.437 | 0.430 | 0.699 | 2.9× slower |

haus typed against JSON with the same schema (TypeScript): the validators and the writer are built from the JSON Schema convert derives from the haus schema (`corpus/<source>.schema.json`). Before timing, every validator accepted every document and rejected 5 mutated (type), 5 mutated (missing), 0 mutated (enum), 0 mutated (format); the typed haus write writes other text than the document (members in the schema's order, members it doesn't list dropped) for 205 documents, fast-json-stringify writes other text than JSON.stringify for 229. zod 4.6.7, ajv 8.20.0, ajv-formats 3.0.1, typebox 1.4.4, fast-json-stringify 7.3.1.

| Task | Input | haus | JSON | JSON MB/s | haus MB/s | haus vs JSON |
|---|---|---|---|---:|---:|---:|
| typed (parse + check) | corpus | haus parseAll + decode | JSON.parse | 226.1 | 42.2 | 4.7× slower |
| typed (parse + check) | corpus | haus parseAll + decode | JSON.parse + Zod | 41.8 | 42.2 | 1.14× faster |
| typed (parse + check) | corpus | haus parseAll + decode | JSON.parse + Ajv | 103.1 | 42.2 | 2.2× slower |
| typed (parse + check) | corpus | haus parseAll + decode | JSON.parse + TypeBox | 86.8 | 42.2 | 1.82× slower |
| typed (parse + check) | per doc | haus parse + decode (h.parse) | JSON.parse | 228.2 | 66.1 | 3.0× slower |
| typed (parse + check) | per doc | haus parse + decode (h.parse) | JSON.parse + Zod | 42.0 | 66.1 | 1.78× faster |
| typed (parse + check) | per doc | haus parse + decode (h.parse) | JSON.parse + Ajv | 96.1 | 66.1 | 1.28× slower |
| typed (parse + check) | per doc | haus parse + decode (h.parse) | JSON.parse + TypeBox | 82.3 | 66.1 | 1.10× slower |
| typed write | corpus | haus h.stringify minimised (typed) | JSON.stringify | 759.8 | 172.6 | 3.9× slower |
| typed write | corpus | haus h.stringify minimised (typed) | fast-json-stringify | 78.3 | 172.6 | 2.5× faster |
| typed write | per doc | haus h.stringify minimised (typed) | JSON.stringify | 614.8 | 175.9 | 3.1× slower |
| typed write | per doc | haus h.stringify minimised (typed) | fast-json-stringify | 80.2 | 175.9 | 2.5× faster |

### Rust

AMD EPYC-Milan Processor (4 cores, 15 GB), linux 6.8.0-155-generic x64, rustc 1.99.0 (b940084d7 2026-09-28). criterion 0.8.2, 3000 ms per task after 1000 ms warm-up.
p75 and p99 are over criterion's samples (each the mean of a batch of calls). serde_json's `Value` wrote 0 documents back as another document (numbers in another spelling; it also sorts members, which isn't counted).

| Task | Input | Implementation | MB/s | µs / doc | ops/s | mean ms | p75 ms | p99 ms | vs JSON |
|---|---|---|---:|---:|---:|---:|---:|---:|---|
| parse | corpus | serde_json::from_str (Value) | 138.9 | 2.84 | 1474.1 | 0.678 | 0.678 | 0.746 | baseline |
| parse | corpus | haus::parse | 118.2 | 2.95 | 1417.7 | 0.705 | 0.705 | 0.750 | ≈ equal |
| parse | per doc | serde_json::from_str (Value) | 192.5 | 2.04 | 2047.9 | 0.488 | 0.487 | 0.540 | baseline |
| parse | per doc | haus::parse | 141.5 | 2.45 | 1707.1 | 0.586 | 0.587 | 0.628 | 1.20× slower |
| typed | corpus | haus::parse + Schema::decode | 75.5 | 4.62 | 905.8 | 1.104 | 1.106 | 1.115 | 1.63× slower |
| typed | per doc | haus::parse + Schema::decode | 82.3 | 4.21 | 993.4 | 1.007 | 1.006 | 1.084 | 2.1× slower |
| write | corpus | serde_json::to_string | 914.3 | 0.43 | 9701.4 | 0.103 | 0.106 | 0.113 | baseline |
| write | corpus | haus::to_string_minimised (stream) | 710.9 | 0.49 | 8528.9 | 0.117 | 0.117 | 0.127 | 1.14× slower |
| write | per doc | serde_json::to_string | 824.9 | 0.48 | 8775.3 | 0.114 | 0.113 | 0.128 | baseline |
| write | per doc | haus::to_string_minimised | 776.3 | 0.45 | 9367.5 | 0.107 | 0.108 | 0.117 | 1.07× faster |
| write | per doc | haus::to_string (compact) | 875.4 | 0.45 | 9284.8 | 0.108 | 0.108 | 0.112 | 1.06× faster |

### Go

AMD EPYC-Milan Processor (4 cores, 15 GB), linux 6.8.0-155-generic x64, go1.27.4, GC between tasks: yes. testing.Benchmark (b.Loop), 3000 ms per task after 1000 ms warm-up.
p75 and p99 are over the samples (each the mean of one testing.Benchmark run); allocations are testing's (-benchmem). encoding/json through `any` wrote 0 documents back as another document (numbers as float64; it also sorts members, which isn't counted).

| Task | Input | Implementation | MB/s | µs / doc | ops/s | mean ms | p75 ms | p99 ms | allocs / doc | KB allocated / doc | vs JSON |
|---|---|---|---:|---:|---:|---:|---:|---:|---:|---:|---|
| parse | corpus | encoding/json Unmarshal into any | 56.2 | 7.02 | 596.4 | 1.677 | 1.689 | 1.731 | 86 | 4.0 | baseline |
| parse | corpus | goccy/go-json Unmarshal into any | 149.7 | 2.63 | 1588.2 | 0.630 | 0.632 | 0.666 | 65 | 3.6 | 2.7× faster |
| parse | corpus | haus.ParseAll | 187.2 | 1.86 | 2246.5 | 0.445 | 0.454 | 0.486 | 36 | 1.8 | 3.8× faster |
| parse | per doc | encoding/json Unmarshal into any | 53.0 | 7.42 | 563.6 | 1.774 | 1.798 | 1.835 | 87 | 4.0 | baseline |
| parse | per doc | goccy/go-json Unmarshal into any | 144.3 | 2.73 | 1535.2 | 0.651 | 0.658 | 0.667 | 66 | 3.5 | 2.7× faster |
| parse | per doc | haus.Parse | 166.6 | 2.08 | 2010.7 | 0.497 | 0.500 | 0.519 | 38 | 1.8 | 3.6× faster |
| typed | corpus | haus.ParseAll + Type.Decode | 125.6 | 2.78 | 1506.6 | 0.664 | 0.672 | 0.705 | 39 | 2.0 | 2.5× faster |
| typed | per doc | encoding/json Unmarshal into the Go types | 57.8 | 6.81 | 614.8 | 1.627 | 1.656 | 1.728 | 27 | 1.9 | 1.09× faster |
| typed | per doc | goccy/go-json Unmarshal into the Go types | 123.7 | 3.18 | 1315.9 | 0.760 | 0.764 | 0.779 | 32 | 3.3 | 2.3× faster |
| typed | per doc | haus Type.Parse (haus.Parse + Type.Decode) | 107.0 | 3.24 | 1291.5 | 0.774 | 0.782 | 0.806 | 41 | 1.9 | 2.3× faster |
| write | corpus | encoding/json Marshal of any | 193.1 | 2.05 | 2042.7 | 0.490 | 0.493 | 0.514 | 1 | 0.4 | baseline |
| write | corpus | goccy/go-json Marshal of any | 257.0 | 1.54 | 2718.6 | 0.368 | 0.369 | 0.388 | 0 | 0.4 | 1.33× faster |
| write | corpus | haus.FormatValues (minimised, a stream) | 730.8 | 0.48 | 8768.5 | 0.114 | 0.115 | 0.122 | 0 | 0.4 | 4.3× faster |
| write | per doc | encoding/json Marshal of any | 139.2 | 2.83 | 1476.4 | 0.677 | 0.681 | 0.701 | 12 | 0.6 | baseline |
| write | per doc | goccy/go-json Marshal of any | 239.3 | 1.65 | 2537.4 | 0.394 | 0.396 | 0.409 | 1 | 0.4 | 1.72× faster |
| write | per doc | encoding/json Marshal of the Go types | 119.1 | 3.31 | 1264.2 | 0.791 | 0.789 | 0.820 | 7 | 0.9 | 1.17× slower |
| write | per doc | goccy/go-json Marshal of the Go types | 156.2 | 2.52 | 1658.1 | 0.603 | 0.605 | 0.630 | 2 | 0.8 | 1.12× faster |
| write | per doc | haus.FormatValue (minimised) | 556.5 | 0.62 | 6695.6 | 0.149 | 0.150 | 0.156 | 1 | 0.4 | 4.5× faster |
| write | per doc | haus.FormatValue (compact) | 624.8 | 0.63 | 6610.5 | 0.151 | 0.152 | 0.157 | 1 | 0.4 | 4.5× faster |
| write | per doc | haus Type.Format minimised (typed: Type.Encode + FormatValue in one pass) | 232.9 | 1.49 | 2806.3 | 0.356 | 0.357 | 0.385 | 3 | 0.5 | 1.90× faster |

haus typed against JSON with the same schema (Go): the Go types (decoded and encoded by encoding/json and by goccy/go-json) are generated from the JSON Schema convert derives from the haus schema (`corpus/<source>.schema.json`). Before timing, every baseline accepted every document and rejected 0 of 0 mutated (enum), 0 of 0 mutated (format), 5 of 5 mutated (missing), 5 of 5 mutated (type); the typed haus write writes other text than the document (members in the schema's order, members it doesn't list dropped) for 4 documents, encoding/json's write of the Go types other text than the document for 230; the typed JSON round trip (decode into the Go types, encode) gives the members the schema lists with the same values, but encoding/json rounds numbers in 0, respells date-times in 0 and drops optional members that are null in 0 documents; goccy/go-json rounds numbers in 0, respells date-times in 0 and drops optional members that are null in 0 documents. encoding/json go1.27.4, goccy/go-json v0.12.0.

| Task | Input | haus | JSON | JSON MB/s | haus MB/s | haus vs JSON |
|---|---|---|---|---:|---:|---|
| typed (parse + check) | corpus | haus.ParseAll + Type.Decode | encoding/json Unmarshal into any | 56.2 | 125.6 | 2.5× faster |
| typed (parse + check) | corpus | haus.ParseAll + Type.Decode | goccy/go-json Unmarshal into any | 149.7 | 125.6 | 1.05× slower |
| typed (parse + check) | per doc | haus Type.Parse (haus.Parse + Type.Decode) | encoding/json Unmarshal into any | 53.0 | 107.0 | 2.3× faster |
| typed (parse + check) | per doc | haus Type.Parse (haus.Parse + Type.Decode) | goccy/go-json Unmarshal into any | 144.3 | 107.0 | 1.19× slower |
| typed (parse + check) | per doc | haus Type.Parse (haus.Parse + Type.Decode) | encoding/json Unmarshal into the Go types | 57.8 | 107.0 | 2.1× faster |
| typed (parse + check) | per doc | haus Type.Parse (haus.Parse + Type.Decode) | goccy/go-json Unmarshal into the Go types | 123.7 | 107.0 | ≈ equal |

### Python

AMD EPYC-Milan Processor (4 cores, 15 GB), linux 6.8.0-155-generic x64, CPython 3.14.10, GC between tasks: yes. time.perf_counter_ns (equal batches), 3000 ms per task after 500 ms warm-up.
p75 and p99 are over the samples (each the mean of a batch of calls). The Python binding has no compact or minimised writer yet: haus's write is `haus.canonical` (minimised, keys sorted). json.loads → json.dumps wrote 0 documents back as another document (numbers as float).

| Task | Input | Implementation | MB/s | µs / doc | ops/s | mean ms | p75 ms | p99 ms | vs JSON |
|---|---|---|---:|---:|---:|---:|---:|---:|---|
| parse | corpus | json.loads | 96.3 | 4.10 | 1021.7 | 0.979 | 1.064 | 1.183 | baseline |
| parse | corpus | orjson.loads | 136.0 | 2.90 | 1443.3 | 0.693 | 0.809 | 0.886 | 1.41× faster |
| parse | corpus | haus.parse_all | 52.3 | 6.67 | 627.1 | 1.595 | 1.884 | 2.105 | 1.63× slower |
| parse | per doc | json.loads | 75.4 | 5.21 | 802.4 | 1.246 | 1.439 | 1.491 | baseline |
| parse | per doc | orjson.loads | 141.7 | 2.77 | 1507.8 | 0.663 | 0.677 | 0.679 | 1.88× faster |
| parse | per doc | haus.parse | 33.2 | 10.45 | 400.2 | 2.499 | 2.396 | 3.148 | 2.0× slower |
| typed | corpus | haus.parse_all + SchemaType.decode | 26.4 | 13.19 | 317.2 | 3.153 | 3.408 | 3.510 | 3.2× slower |
| typed | per doc | SchemaType.parse | 49.4 | 7.01 | 596.6 | 1.676 | 1.932 | 2.015 | 1.34× slower |
| typed | per doc | pydantic TypeAdapter.validate_json (strict) | 27.0 | 14.57 | 287.2 | 3.482 | 4.126 | 4.196 | 2.8× slower |
| typed | per doc | msgspec.json.Decoder(type).decode | 146.9 | 2.68 | 1562.7 | 0.640 | 0.754 | 0.779 | 1.95× faster |
| write | corpus | json.dumps | 168.3 | 2.34 | 1786.2 | 0.560 | 0.561 | 0.596 | baseline |
| write | corpus | orjson.dumps | 1235.0 | 0.32 | 13103.9 | 0.076 | 0.076 | 0.077 | 7.3× faster |
| write | corpus | haus.canonical (each, a stream) | 178.2 | 1.96 | 2137.9 | 0.468 | 0.466 | 0.501 | 1.20× faster |
| write | per doc | json.dumps | 97.3 | 4.04 | 1035.0 | 0.966 | 0.964 | 1.025 | baseline |
| write | per doc | orjson.dumps | 957.2 | 0.41 | 10182.7 | 0.098 | 0.098 | 0.100 | 9.8× faster |
| write | per doc | haus.canonical | 181.0 | 1.92 | 2184.7 | 0.458 | 0.460 | 0.461 | 2.1× faster |
| write | per doc | SchemaType.canonical (typed) | 11.6 | 29.90 | 139.9 | 7.147 | 7.233 | 7.586 | 7.4× slower |
| write | per doc | pydantic TypeAdapter.dump_json (typed) | 54.7 | 7.18 | 582.7 | 1.716 | 1.720 | 1.724 | 1.78× slower |
| write | per doc | msgspec.json.Encoder.encode (typed) | 715.3 | 0.55 | 7618.7 | 0.131 | 0.132 | 0.132 | 7.4× faster |

haus typed against JSON with the same schema (Python): the validators and the writer are built from the JSON Schema convert derives from the haus schema (`corpus/<source>.schema.json`). Before timing, every validator accepted every document and rejected 5 mutated (type), 5 mutated (missing); the typed haus write writes other text than the document (members in the schema's order, members it doesn't list dropped) for 4 documents, pydantic or msgspec writes other text than the document for 230. orjson 3.13.0, pydantic 2.14.3, msgspec 0.22.0.

| Task | Input | haus | JSON | JSON MB/s | haus MB/s | haus vs JSON |
|---|---|---|---|---:|---:|---:|
| typed (parse + check) | corpus | haus.parse_all + SchemaType.decode | json.loads | 96.3 | 26.4 | 3.2× slower |
| typed (parse + check) | corpus | haus.parse_all + SchemaType.decode | orjson.loads | 136.0 | 26.4 | 4.6× slower |
| typed (parse + check) | per doc | SchemaType.parse | json.loads | 75.4 | 49.4 | 1.34× slower |
| typed (parse + check) | per doc | SchemaType.parse | orjson.loads | 141.7 | 49.4 | 2.5× slower |
| typed (parse + check) | per doc | SchemaType.parse | pydantic TypeAdapter.validate_json (strict) | 27.0 | 49.4 | 2.1× faster |
| typed (parse + check) | per doc | SchemaType.parse | msgspec.json.Decoder(type).decode | 146.9 | 49.4 | 2.6× slower |
| typed write | per doc | SchemaType.canonical (typed) | json.dumps | 97.3 | 11.6 | 7.4× slower |
| typed write | per doc | SchemaType.canonical (typed) | orjson.dumps | 957.2 | 11.6 | 72.8× slower |
| typed write | per doc | SchemaType.canonical (typed) | pydantic TypeAdapter.dump_json (typed) | 54.7 | 11.6 | 4.2× slower |
| typed write | per doc | SchemaType.canonical (typed) | msgspec.json.Encoder.encode (typed) | 715.3 | 11.6 | 54.4× slower |

### JVM

AMD EPYC-Milan Processor (4 cores, 15 GB), linux 6.8.0-155-generic x64, java 25.0.5.1+2-LTS (OpenJDK 64-Bit Server VM, Eclipse Adoptium), GC between tasks: yes. JMH 1.37 (average time; 1 round, a fork per task and round), 3000 ms per task after 2000 ms warm-up.
p75 and p99 are over the samples (each the mean of one JMH iteration, of every round); bytes allocated are JMH's gc profiler's (gc.alloc.rate.norm), the number of allocations isn't counted. Jackson's `JsonNode` tree wrote 0 documents back as another document (floating-point numbers as double).

| Task | Input | Implementation | MB/s | µs / doc | ops/s | mean ms | p75 ms | p99 ms | KB allocated / doc | vs JSON |
|---|---|---|---:|---:|---:|---:|---:|---:|---:|---|
| parse | corpus | ObjectMapper.readTree (JsonNode) | 342.6 | 1.15 | 3635.2 | 0.275 | 0.285 | 0.320 | 3.3 | baseline |
| parse | corpus | Haus.parseAll | 369.8 | 0.94 | 4436.2 | 0.225 | 0.231 | 0.249 | 2.0 | 1.22× faster |
| parse | per doc | ObjectMapper.readTree (JsonNode) | 355.1 | 1.11 | 3777.1 | 0.265 | 0.267 | 0.267 | 4.3 | baseline |
| parse | per doc | Haus.parse | 392.2 | 0.88 | 4732.6 | 0.211 | 0.208 | 0.236 | 3.3 | 1.25× faster |
| typed | corpus | Haus.parseAll + SchemaType.decode | 225.5 | 1.55 | 2705.5 | 0.370 | 0.376 | 0.381 | 2.4 | 1.34× slower |
| typed | per doc | Haus.parse + SchemaType.decode | 218.8 | 1.58 | 2640.2 | 0.379 | 0.387 | 0.419 | 3.6 | 1.43× slower |
| write | corpus | ObjectMapper.writeValueAsString | 478.4 | 0.82 | 5075.6 | 0.197 | 0.201 | 0.205 | 1.3 | baseline |
| write | corpus | Haus.writeAll (minimised, a stream) | 615.4 | 0.57 | 7383.9 | 0.135 | 0.139 | 0.148 | 1.4 | 1.45× faster |
| write | per doc | ObjectMapper.writeValueAsString | 527.8 | 0.75 | 5614.9 | 0.178 | 0.179 | 0.182 | 1.1 | baseline |
| write | per doc | Haus.write (minimised) | 578.1 | 0.60 | 6955.9 | 0.144 | 0.147 | 0.157 | 1.5 | 1.24× faster |
| write | per doc | Haus.write (compact) | 586.0 | 0.67 | 6199.9 | 0.161 | 0.166 | 0.179 | 1.7 | 1.10× faster |
| write | per doc | SchemaType.encode + Haus.write (minimised) (typed) | 340.8 | 1.02 | 4106.0 | 0.244 | 0.244 | 0.260 | 1.2 | 1.37× slower |
| write | per doc | ObjectMapper.writeValueAsString (members sorted) | 383.0 | 1.03 | 4074.0 | 0.245 | 0.256 | 0.278 | 2.7 | 1.38× slower |
| write | per doc | Haus.canonical | 528.9 | 0.66 | 6382.7 | 0.157 | 0.158 | 0.163 | 2.1 | 1.14× faster |

### Zig

unknown (4 cores, 0 GB), linux 6.8.0-155-generic x64, zig 0.17.1 (fast). own timer (std.Io awake clock): warm-up, then equal batches, 3000 ms per task after 1000 ms warm-up.
p75 and p99 are over the samples (each the mean of a batch of calls). gh-archive is not measured (personal data). std.json's `Value` wrote 0 documents back as another document (numbers as i64 or f64).

| Task | Input | Implementation | MB/s | µs / doc | ops/s | mean ms | p75 ms | p99 ms | vs JSON |
|---|---|---|---:|---:|---:|---:|---:|---:|---|
| parse | corpus | std.json.parseFromSlice (Value) | 92.1 | 4.28 | 976.9 | 1.024 | 1.023 | 1.068 | baseline |
| parse | corpus | haus.parseAll | 199.8 | 1.75 | 2397.5 | 0.417 | 0.418 | 0.453 | 2.5× faster |
| parse | per doc | std.json.parseFromSlice (Value) | 175.2 | 2.25 | 1863.3 | 0.537 | 0.539 | 0.567 | baseline |
| parse | per doc | haus.parse | 409.8 | 0.85 | 4945.2 | 0.202 | 0.202 | 0.234 | 2.7× faster |
| typed | corpus | haus.parseAll + decoding.decode | 99.0 | 3.52 | 1187.4 | 0.842 | 0.844 | 0.855 | 1.22× faster |
| typed | per doc | decoding.decodeText (parse + decode) | 220.5 | 1.57 | 2660.3 | 0.376 | 0.378 | 0.385 | 1.43× faster |
| write | corpus | std.json.Stringify.valueAlloc | 374.7 | 1.05 | 3975.7 | 0.252 | 0.253 | 0.266 | baseline |
| write | corpus | haus.stringifyAll minimised (stream) | 407.6 | 0.86 | 4890.6 | 0.204 | 0.205 | 0.217 | 1.23× faster |
| write | per doc | std.json.Stringify.valueAlloc | 511.8 | 0.77 | 5444.1 | 0.184 | 0.184 | 0.201 | baseline |
| write | per doc | haus.stringify minimised | 615.0 | 0.56 | 7421.3 | 0.135 | 0.135 | 0.145 | 1.36× faster |
| write | per doc | haus.stringify compact | 639.9 | 0.62 | 6787.5 | 0.147 | 0.147 | 0.158 | 1.25× faster |
| write | per doc | decoding.encode + haus.stringify minimised (typed) | 156.2 | 2.22 | 1887.6 | 0.530 | 0.534 | 0.562 | 2.9× slower |

### Swift

AMD EPYC-Milan Processor (4 cores, 15 GB), linux 6.8.0-155-generic x64, swift 6.4.2 (release), swift-foundation. own timer (ContinuousClock): warm-up, then equal batches, 3000 ms per task after 1000 ms warm-up.
p75 and p99 are over the samples (each the mean of a batch of calls). gh-archive is not measured (personal data). The rows with the Swift types (haus's Codable support, JSONDecoder, JSONEncoder) are to be compared with each other: "vs JSON" is against JSONSerialization. JSONSerialization wrote 0 documents back as another document (floating-point numbers as Double).

| Task | Input | Implementation | MB/s | µs / doc | ops/s | mean ms | p75 ms | p99 ms | vs JSON |
|---|---|---|---:|---:|---:|---:|---:|---:|---|
| parse | corpus | JSONSerialization.jsonObject | 39.5 | 9.98 | 419.3 | 2.385 | 2.419 | 2.531 | baseline |
| parse | corpus | parseAll | 78.1 | 4.47 | 936.8 | 1.067 | 1.071 | 1.138 | 2.2× faster |
| parse | per doc | JSONSerialization.jsonObject | 16.5 | 23.89 | 175.1 | 5.710 | 5.738 | 6.105 | baseline |
| parse | per doc | parse | 88.0 | 3.94 | 1061.6 | 0.942 | 0.950 | 0.993 | 6.1× faster |
| typed | corpus | parseAll + SchemaType.decode | 36.6 | 9.54 | 438.7 | 2.280 | 2.279 | 2.416 | ≈ equal |
| typed | per doc | parse + SchemaType.decode | 37.8 | 9.18 | 455.8 | 2.194 | 2.190 | 2.304 | 2.6× faster |
| typed | per doc | JSONDecoder into the Swift types | 14.8 | 26.52 | 157.8 | 6.339 | 6.337 | 6.675 | 1.11× slower |
| typed | per doc | parse + SchemaType.decode into the Swift types | 12.3 | 28.15 | 148.6 | 6.728 | 6.751 | 6.947 | 1.18× slower |
| write | corpus | JSONSerialization.data | 6.2 | 63.52 | 65.9 | 15.181 | 15.254 | 16.541 | baseline |
| write | corpus | stringifyAll minimised (stream) | 181.6 | 1.92 | 2179.3 | 0.459 | 0.459 | 0.495 | 33.1× faster |
| write | per doc | JSONSerialization.data | 5.1 | 76.49 | 54.7 | 18.280 | 18.297 | 19.310 | baseline |
| write | per doc | stringify minimised | 168.8 | 2.05 | 2036.4 | 0.491 | 0.492 | 0.529 | 37.2× faster |
| write | per doc | stringify compact | 174.9 | 2.26 | 1850.4 | 0.540 | 0.543 | 0.578 | 33.8× faster |
| write | per doc | SchemaType.encode + stringify minimised (typed) | 50.2 | 6.92 | 604.6 | 1.654 | 1.650 | 1.788 | 11.1× faster |
| write | per doc | JSONEncoder of the Swift types (typed) | 16.7 | 23.49 | 178.1 | 5.613 | 5.639 | 5.999 | 3.3× faster |
| write | per doc | SchemaType.encode of the Swift types + stringify minimised (typed) | 13.0 | 26.62 | 157.2 | 6.362 | 6.394 | 6.855 | 2.9× faster |

### OCaml

AMD EPYC-Milan Processor (4 cores, 15 GB), linux 6.8.0-155-generic x64, ocaml 5.4.0 (ocamlopt), GC between tasks: yes. own timer (Unix.gettimeofday): warm-up, then equal batches, 3000 ms per task after 1000 ms warm-up.
p75 and p99 are over the samples (each the mean of a batch of calls). gh-archive is not measured (personal data). Yojson wrote 0 documents back as another document (floating-point numbers as float).

| Task | Input | Implementation | MB/s | µs / doc | ops/s | mean ms | p75 ms | p99 ms | vs JSON |
|---|---|---|---:|---:|---:|---:|---:|---:|---|
| parse | corpus | Yojson.Safe.from_string | 84.4 | 4.67 | 895.4 | 1.117 | 1.115 | 1.214 | baseline |
| parse | corpus | Parser.parse_all | 157.3 | 2.22 | 1887.1 | 0.530 | 0.532 | 0.602 | 2.1× faster |
| parse | per doc | Yojson.Safe.from_string | 94.8 | 4.15 | 1008.9 | 0.991 | 0.986 | 1.054 | baseline |
| parse | per doc | Parser.parse | 213.5 | 1.62 | 2575.7 | 0.388 | 0.383 | 0.499 | 2.6× faster |
| typed | corpus | Parser.parse_all + Decode.decode_value | 86.6 | 4.03 | 1039.3 | 0.962 | 0.969 | 1.029 | 1.16× faster |
| typed | per doc | Parser.parse + Decode.decode_value | 127.9 | 2.71 | 1543.6 | 0.648 | 0.654 | 0.663 | 1.53× faster |
| write | corpus | Yojson.Safe.to_string | 270.4 | 1.46 | 2868.9 | 0.349 | 0.350 | 0.354 | baseline |
| write | corpus | Layout.write_all minimised (stream) | 343.4 | 1.02 | 4120.6 | 0.243 | 0.245 | 0.259 | 1.44× faster |
| write | per doc | Yojson.Safe.to_string | 362.4 | 1.09 | 3855.1 | 0.259 | 0.260 | 0.278 | baseline |
| write | per doc | Layout.write minimised | 416.5 | 0.83 | 5025.9 | 0.199 | 0.200 | 0.214 | 1.30× faster |
| write | per doc | Layout.write compact | 393.8 | 1.00 | 4176.9 | 0.239 | 0.237 | 0.323 | 1.08× faster |
| write | per doc | Decode.encode + Layout.write minimised (typed) | 139.3 | 2.49 | 1683.3 | 0.594 | 0.599 | 0.650 | 2.3× slower |

### Roc

AMD EPYC-Milan Processor (4 cores, 15 GB), linux 6.8.0-155-generic x64, roc 0.1.0 (speed). own timer (basic-cli's Monotonic): warm-up, then equal batches, 3000 ms per task after 1000 ms warm-up.
p75 and p99 are over the samples (each the mean of a batch of calls). gh-archive is not measured (personal data); a source whose schema `haus-gen roc` refuses has no typed tasks. No JSON to compare with: Roc's `Json` only reads JSON into a program's own types.

| Task | Input | Implementation | MB/s | µs / doc | ops/s | mean ms | p75 ms | p99 ms | vs JSON |
|---|---|---|---:|---:|---:|---:|---:|---:|---:|
| parse | corpus | Value.parse_all | 44.2 | 7.88 | 530.7 | 1.884 | 1.884 | 2.000 |  |
| parse | per doc | Value.parse | 44.8 | 7.74 | 540.9 | 1.849 | 1.853 | 1.911 |  |
| typed | corpus | Value.parse_all + generated decoder | 18.4 | 18.96 | 220.7 | 4.532 | 4.504 | 5.323 |  |
| typed | per doc | Decode.one + generated decoder | 18.7 | 18.57 | 225.3 | 4.438 | 4.446 | 4.628 |  |
| write | corpus | Encode.stream_minimised | 43.8 | 7.96 | 525.4 | 1.903 | 1.913 | 2.004 |  |
| write | per doc | Encode.minimised | 43.3 | 8.01 | 522.5 | 1.914 | 1.915 | 2.056 |  |
| write | per doc | Encode.to_str (compact) | 47.3 | 8.34 | 501.7 | 1.993 | 1.992 | 2.119 |  |
| write | per doc | generated encoder + Encode.minimised (typed) | 10.7 | 32.29 | 129.6 | 7.718 | 7.778 | 8.316 |  |

### Blood

AMD EPYC-Milan Processor (4 cores, 15 GB), linux 6.8.0-155-generic x64, blood 0.0.23 (release). own timer (std.sys.Clock.now): warm-up, then equal batches, 1500 ms per task after 500 ms warm-up.
p75 and p99 are over the samples (each the mean of a batch of calls). gh-archive is not measured (personal data). std.json's `Value` wrote 0 documents back as another text (it keeps numbers as they are written).

| Task | Input | Implementation | MB/s | µs / doc | ops/s | mean ms | p75 ms | p99 ms | vs JSON |
|---|---|---|---:|---:|---:|---:|---:|---:|---|
| parse | corpus | std.json.decode (Value) | 251.9 | 1.57 | 2672.8 | 0.374 | 0.373 | 0.426 | baseline |
| parse | corpus | haus.parse_all | 184.7 | 1.89 | 2215.5 | 0.451 | 0.456 | 0.460 | 1.21× slower |
| parse | per doc | std.json.decode (Value) | 628.4 | 0.63 | 6684.8 | 0.150 | 0.150 | 0.151 | baseline |
| parse | per doc | haus.parse | 268.1 | 1.29 | 3235.3 | 0.309 | 0.308 | 0.356 | 2.1× slower |
| typed | corpus | haus.parse_all + decode_value_with | 100.7 | 3.46 | 1208.3 | 0.828 | 0.831 | 0.840 | 2.2× slower |
| typed | per doc | haus.parse + decode_value_with | 121.8 | 2.85 | 1469.2 | 0.681 | 0.681 | 0.782 | 4.6× slower |
| write | corpus | std.json.encode | 1100.9 | 0.36 | 11680.8 | 0.086 | 0.086 | 0.087 | baseline |
| write | corpus | haus.stringify_all minimised (stream) | 616.1 | 0.57 | 7391.8 | 0.135 | 0.135 | 0.150 | 1.58× slower |
| write | per doc | std.json.encode | 1076.7 | 0.37 | 11453.2 | 0.087 | 0.088 | 0.090 | baseline |
| write | per doc | haus.stringify minimised | 594.3 | 0.58 | 7171.6 | 0.139 | 0.138 | 0.180 | 1.60× slower |
| write | per doc | haus.stringify compact | 666.4 | 0.59 | 7068.4 | 0.141 | 0.142 | 0.144 | 1.62× slower |
| write | per doc | haus.encode_decoded + stringify minimised (typed) | 217.0 | 1.60 | 2621.9 | 0.381 | 0.382 | 0.384 | 4.4× slower |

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
| parse | corpus | 79.9 | 2.5× slower | 141.0 | ≈ equal | 168.5 | 3.0× faster | 58.2 | 1.86× slower | 282.7 | 1.20× faster | 198.8 | 2.9× faster | 95.3 | 2.6× faster | 76.9 | 1.20× faster | 32.3 |  | 255.2 | 1.92× slower |
| parse | per doc | 80.1 | 2.4× slower | 133.0 | 1.20× slower | 165.5 | 3.0× faster | 53.0 | 1.56× slower | 284.0 | 1.22× faster | 350.5 | 5.5× faster | 98.4 | 5.5× faster | 116.9 | 1.35× faster | 34.6 |  | 248.4 | 2.4× slower |
| typed | corpus | 54.9 | 3.6× slower | 98.2 | 1.39× slower | 139.7 | 2.5× faster | 35.2 | 3.1× slower | 221.7 | 1.06× slower | 104.3 | 1.54× faster | 60.1 | 1.64× faster | 65.1 | ≈ equal | 21.5 |  | 142.1 | 3.5× slower |
| typed | per doc | 81.2 | 2.3× slower | 94.4 | 1.69× slower | 137.8 | 2.5× faster | 56.5 | 1.46× slower | 231.2 | ≈ equal | 110.6 | 1.74× faster | 61.2 | 3.4× faster | 98.1 | 1.13× faster | 22.9 |  | 141.6 | 4.1× slower |
| write minimised | corpus | 86.4 | 3.2× slower | 968.8 | 1.21× faster | 726.1 | 5.3× faster |  |  | 599.1 | 1.98× faster | 371.8 | 1.27× faster | 153.0 | 24.2× faster | 328.1 | 5.2× faster | 38.0 |  | 771.3 | 1.24× slower |
| write minimised | per doc | 173.2 | 1.46× slower | 1022.2 | 1.38× faster | 678.1 | 5.2× faster |  |  | 507.1 | 1.43× faster | 504.3 | 1.39× faster | 203.2 | 36.1× faster | 285.7 | 4.7× faster | 37.9 |  | 729.5 | 1.29× slower |
| write compact | per doc | 173.2 | 1.61× slower | 1114.6 | 1.37× faster | 726.5 | 5.0× faster |  |  | 542.0 | 1.39× faster | 552.7 | 1.39× faster | 217.1 | 35.0× faster | 308.7 | 4.6× faster | 40.6 |  | 764.7 | 1.36× slower |
| write canonical | corpus |  |  |  |  |  |  | 199.3 | 1.89× faster |  |  |  |  |  |  |  |  |  |  |  |  |
| write canonical | per doc |  |  |  |  |  |  | 228.3 | 2.3× faster | 260.8 | 1.36× slower |  |  |  |  |  |  |  |  |  |  |

### TypeScript

AMD EPYC-Milan Processor (4 cores, 15 GB), linux 6.8.0-155-generic x64, node 26.13.1, GC between tasks: yes. tinybench 6.2.3, 2000 ms per task after 500 ms warm-up.
JSON.parse → JSON.stringify changed the text of 0 documents (numbers a JS number can't hold exactly).

| Task | Input | Implementation | MB/s | µs / doc | ops/s | mean ms | p75 ms | p99 ms | vs JSON |
|---|---|---|---:|---:|---:|---:|---:|---:|---|
| parse | corpus | JSON.parse | 197.6 | 23.98 | 237.1 | 4.244 | 4.174 | 5.190 | baseline |
| parse | corpus | haus parseAll | 79.9 | 59.10 | 106.8 | 10.461 | 13.078 | 26.867 | 2.5× slower |
| parse | per doc | JSON.parse | 191.5 | 24.74 | 229.1 | 4.378 | 4.362 | 4.919 | baseline |
| parse | per doc | haus parse | 80.1 | 58.93 | 108.0 | 10.431 | 12.213 | 27.280 | 2.4× slower |
| typed | corpus | JSON.parse + Zod | 80.2 | 59.05 | 96.2 | 10.452 | 10.720 | 12.373 | 2.5× slower |
| typed | corpus | JSON.parse + Ajv | 173.0 | 27.39 | 207.2 | 4.847 | 4.768 | 6.304 | 1.14× slower |
| typed | corpus | JSON.parse + TypeBox | 184.6 | 25.67 | 221.5 | 4.543 | 4.456 | 5.527 | 1.07× slower |
| typed | corpus | haus parseAll + decode | 54.9 | 86.03 | 69.0 | 15.226 | 14.897 | 36.448 | 3.6× slower |
| typed | per doc | JSON.parse + Zod | 86.3 | 54.87 | 103.1 | 9.712 | 9.795 | 10.744 | 2.2× slower |
| typed | per doc | JSON.parse + Ajv | 169.0 | 28.02 | 203.0 | 4.959 | 4.883 | 7.418 | 1.13× slower |
| typed | per doc | JSON.parse + TypeBox | 180.7 | 26.22 | 215.9 | 4.640 | 4.613 | 5.490 | 1.06× slower |
| typed | per doc | haus parse + decode (h.parse) | 81.2 | 58.10 | 110.3 | 10.284 | 12.138 | 30.084 | 2.3× slower |
| write | corpus | JSON.stringify | 273.8 | 17.30 | 328.5 | 3.062 | 3.053 | 4.246 | baseline |
| write | corpus | fast-json-stringify | 108.1 | 43.82 | 151.7 | 7.756 | 11.697 | 15.213 | 2.5× slower |
| write | corpus | haus format minimised | 86.4 | 54.64 | 121.0 | 9.671 | 9.652 | 23.387 | 3.2× slower |
| write | corpus | haus h.stringify minimised (typed) | 59.2 | 79.82 | 81.7 | 14.128 | 17.855 | 31.773 | 4.6× slower |
| write | per doc | JSON.stringify | 254.5 | 18.61 | 305.6 | 3.295 | 3.257 | 4.563 | baseline |
| write | per doc | fast-json-stringify | 161.9 | 29.26 | 196.0 | 5.179 | 5.446 | 7.192 | 1.57× slower |
| write | per doc | haus stringify minimised | 173.2 | 27.26 | 216.9 | 4.825 | 5.549 | 7.814 | 1.46× slower |
| write | per doc | haus h.stringify minimised (typed) | 117.0 | 40.34 | 143.6 | 7.139 | 7.035 | 13.490 | 2.2× slower |
| write | per doc | haus stringify compact | 173.2 | 29.99 | 198.2 | 5.308 | 5.994 | 8.297 | 1.61× slower |

haus typed against JSON with the same schema (TypeScript): the validators and the writer are built from the JSON Schema convert derives from the haus schema (`corpus/<source>.schema.json`). Before timing, every validator accepted every document and rejected 5 mutated (type), 5 mutated (missing), 5 mutated (enum), 0 mutated (format); the typed haus write writes other text than the document (members in the schema's order, members it doesn't list dropped) for 177 documents, fast-json-stringify writes other text than JSON.stringify for 177. zod 4.6.7, ajv 8.20.0, ajv-formats 3.0.1, typebox 1.4.4, fast-json-stringify 7.3.1.

| Task | Input | haus | JSON | JSON MB/s | haus MB/s | haus vs JSON |
|---|---|---|---|---:|---:|---:|
| typed (parse + check) | corpus | haus parseAll + decode | JSON.parse | 197.6 | 54.9 | 3.6× slower |
| typed (parse + check) | corpus | haus parseAll + decode | JSON.parse + Zod | 80.2 | 54.9 | 1.46× slower |
| typed (parse + check) | corpus | haus parseAll + decode | JSON.parse + Ajv | 173.0 | 54.9 | 3.1× slower |
| typed (parse + check) | corpus | haus parseAll + decode | JSON.parse + TypeBox | 184.6 | 54.9 | 3.4× slower |
| typed (parse + check) | per doc | haus parse + decode (h.parse) | JSON.parse | 191.5 | 81.2 | 2.3× slower |
| typed (parse + check) | per doc | haus parse + decode (h.parse) | JSON.parse + Zod | 86.3 | 81.2 | 1.06× slower |
| typed (parse + check) | per doc | haus parse + decode (h.parse) | JSON.parse + Ajv | 169.0 | 81.2 | 2.1× slower |
| typed (parse + check) | per doc | haus parse + decode (h.parse) | JSON.parse + TypeBox | 180.7 | 81.2 | 2.2× slower |
| typed write | corpus | haus h.stringify minimised (typed) | JSON.stringify | 273.8 | 59.2 | 4.6× slower |
| typed write | corpus | haus h.stringify minimised (typed) | fast-json-stringify | 108.1 | 59.2 | 1.82× slower |
| typed write | per doc | haus h.stringify minimised (typed) | JSON.stringify | 254.5 | 117.0 | 2.2× slower |
| typed write | per doc | haus h.stringify minimised (typed) | fast-json-stringify | 161.9 | 117.0 | 1.38× slower |

### Rust

AMD EPYC-Milan Processor (4 cores, 15 GB), linux 6.8.0-155-generic x64, rustc 1.99.0 (b940084d7 2026-09-28). criterion 0.8.2, 3000 ms per task after 1000 ms warm-up.
p75 and p99 are over criterion's samples (each the mean of a batch of calls). serde_json's `Value` wrote 0 documents back as another document (numbers in another spelling; it also sorts members, which isn't counted).

| Task | Input | Implementation | MB/s | µs / doc | ops/s | mean ms | p75 ms | p99 ms | vs JSON |
|---|---|---|---:|---:|---:|---:|---:|---:|---|
| parse | corpus | serde_json::from_str (Value) | 136.8 | 34.62 | 163.2 | 6.128 | 6.169 | 6.862 | baseline |
| parse | corpus | haus::parse | 141.0 | 33.48 | 168.7 | 5.927 | 5.922 | 6.394 | ≈ equal |
| parse | per doc | serde_json::from_str (Value) | 160.1 | 29.59 | 190.9 | 5.237 | 5.241 | 5.569 | baseline |
| parse | per doc | haus::parse | 133.0 | 35.49 | 159.2 | 6.281 | 6.273 | 6.757 | 1.20× slower |
| typed | corpus | haus::parse + Schema::decode | 98.2 | 48.10 | 117.5 | 8.513 | 8.513 | 9.394 | 1.39× slower |
| typed | per doc | haus::parse + Schema::decode | 94.4 | 50.01 | 113.0 | 8.852 | 8.843 | 9.645 | 1.69× slower |
| write | corpus | serde_json::to_string | 802.1 | 5.91 | 956.6 | 1.045 | 1.043 | 1.218 | baseline |
| write | corpus | haus::to_string_minimised (stream) | 968.8 | 4.87 | 1159.0 | 0.863 | 0.863 | 0.949 | 1.21× faster |
| write | per doc | serde_json::to_string | 740.7 | 6.39 | 883.5 | 1.132 | 1.133 | 1.315 | baseline |
| write | per doc | haus::to_string_minimised | 1022.2 | 4.62 | 1223.4 | 0.817 | 0.823 | 0.926 | 1.38× faster |
| write | per doc | haus::to_string (compact) | 1114.6 | 4.66 | 1212.4 | 0.825 | 0.824 | 0.921 | 1.37× faster |

### Go

AMD EPYC-Milan Processor (4 cores, 15 GB), linux 6.8.0-155-generic x64, go1.27.4, GC between tasks: yes. testing.Benchmark (b.Loop), 3000 ms per task after 1000 ms warm-up.
p75 and p99 are over the samples (each the mean of one testing.Benchmark run); allocations are testing's (-benchmem). encoding/json through `any` wrote 0 documents back as another document (numbers as float64; it also sorts members, which isn't counted).

| Task | Input | Implementation | MB/s | µs / doc | ops/s | mean ms | p75 ms | p99 ms | allocs / doc | KB allocated / doc | vs JSON |
|---|---|---|---:|---:|---:|---:|---:|---:|---:|---:|---|
| parse | corpus | encoding/json Unmarshal into any | 55.5 | 85.29 | 66.2 | 15.097 | 15.179 | 16.475 | 964 | 35.5 | baseline |
| parse | corpus | goccy/go-json Unmarshal into any | 244.5 | 19.37 | 291.6 | 3.429 | 3.496 | 3.534 | 664 | 20.3 | 4.4× faster |
| parse | corpus | haus.ParseAll | 168.5 | 28.02 | 201.6 | 4.960 | 4.994 | 5.220 | 388 | 23.8 | 3.0× faster |
| parse | per doc | encoding/json Unmarshal into any | 54.6 | 86.81 | 65.1 | 15.365 | 15.460 | 15.858 | 965 | 35.4 | baseline |
| parse | per doc | goccy/go-json Unmarshal into any | 242.7 | 19.52 | 289.4 | 3.455 | 3.497 | 3.550 | 665 | 20.2 | 4.4× faster |
| parse | per doc | haus.Parse | 165.5 | 28.52 | 198.1 | 5.049 | 5.079 | 5.213 | 392 | 24.1 | 3.0× faster |
| typed | corpus | haus.ParseAll + Type.Decode | 139.7 | 33.81 | 167.1 | 5.983 | 6.132 | 6.415 | 391 | 23.9 | 2.5× faster |
| typed | per doc | encoding/json Unmarshal into the Go types | 58.9 | 80.47 | 70.2 | 14.244 | 14.343 | 14.810 | 574 | 29.7 | 1.08× faster |
| typed | per doc | goccy/go-json Unmarshal into the Go types | 216.8 | 21.85 | 258.6 | 3.867 | 3.922 | 4.156 | 474 | 21.4 | 4.0× faster |
| typed | per doc | haus Type.Parse (haus.Parse + Type.Decode) | 137.8 | 34.26 | 164.9 | 6.063 | 6.163 | 6.242 | 395 | 24.3 | 2.5× faster |
| write | corpus | encoding/json Marshal of any | 138.1 | 34.32 | 164.6 | 6.075 | 6.169 | 6.548 | 1 | 5.2 | baseline |
| write | corpus | goccy/go-json Marshal of any | 213.6 | 22.20 | 254.5 | 3.929 | 3.955 | 4.086 | 0 | 4.9 | 1.55× faster |
| write | corpus | haus.FormatValues (minimised, a stream) | 726.1 | 6.50 | 868.7 | 1.151 | 1.176 | 1.185 | 0 | 4.8 | 5.3× faster |
| write | per doc | encoding/json Marshal of any | 131.9 | 35.92 | 157.3 | 6.358 | 6.593 | 6.820 | 12 | 6.0 | baseline |
| write | per doc | goccy/go-json Marshal of any | 202.4 | 23.41 | 241.3 | 4.144 | 4.224 | 4.411 | 1 | 5.0 | 1.53× faster |
| write | per doc | encoding/json Marshal of the Go types | 91.7 | 51.70 | 109.3 | 9.150 | 9.407 | 9.803 | 303 | 13.2 | 1.44× slower |
| write | per doc | goccy/go-json Marshal of the Go types | 211.6 | 22.41 | 252.2 | 3.966 | 3.972 | 4.112 | 2 | 6.4 | 1.60× faster |
| write | per doc | haus.FormatValue (minimised) | 678.1 | 6.96 | 811.4 | 1.232 | 1.259 | 1.326 | 1 | 5.0 | 5.2× faster |
| write | per doc | haus.FormatValue (compact) | 726.5 | 7.15 | 790.1 | 1.266 | 1.277 | 1.346 | 1 | 5.4 | 5.0× faster |
| write | per doc | haus Type.Format minimised (typed: Type.Encode + FormatValue in one pass) | 375.6 | 12.57 | 449.5 | 2.225 | 2.292 | 2.318 | 3 | 5.1 | 2.9× faster |

haus typed against JSON with the same schema (Go): the Go types (decoded and encoded by encoding/json and by goccy/go-json) are generated from the JSON Schema convert derives from the haus schema (`corpus/<source>.schema.json`). Before timing, every baseline accepted every document and rejected 0 of 5 mutated (enum), 0 of 0 mutated (format), 0 of 5 mutated (missing), 5 of 5 mutated (type); the typed haus write writes other text than the document (members in the schema's order, members it doesn't list dropped) for 0 documents, encoding/json's write of the Go types other text than the document for 177; the typed JSON round trip (decode into the Go types, encode) gives the members the schema lists with the same values, but encoding/json rounds numbers in 0, respells date-times in 0 and drops optional members that are null in 0 documents; goccy/go-json rounds numbers in 0, respells date-times in 0 and drops optional members that are null in 0 documents. encoding/json go1.27.4, goccy/go-json v0.12.0.

| Task | Input | haus | JSON | JSON MB/s | haus MB/s | haus vs JSON |
|---|---|---|---|---:|---:|---:|
| typed (parse + check) | corpus | haus.ParseAll + Type.Decode | encoding/json Unmarshal into any | 55.5 | 139.7 | 2.5× faster |
| typed (parse + check) | corpus | haus.ParseAll + Type.Decode | goccy/go-json Unmarshal into any | 244.5 | 139.7 | 1.74× slower |
| typed (parse + check) | per doc | haus Type.Parse (haus.Parse + Type.Decode) | encoding/json Unmarshal into any | 54.6 | 137.8 | 2.5× faster |
| typed (parse + check) | per doc | haus Type.Parse (haus.Parse + Type.Decode) | goccy/go-json Unmarshal into any | 242.7 | 137.8 | 1.75× slower |
| typed (parse + check) | per doc | haus Type.Parse (haus.Parse + Type.Decode) | encoding/json Unmarshal into the Go types | 58.9 | 137.8 | 2.3× faster |
| typed (parse + check) | per doc | haus Type.Parse (haus.Parse + Type.Decode) | goccy/go-json Unmarshal into the Go types | 216.8 | 137.8 | 1.57× slower |

### Python

AMD EPYC-Milan Processor (4 cores, 15 GB), linux 6.8.0-155-generic x64, CPython 3.14.10, GC between tasks: yes. time.perf_counter_ns (equal batches), 3000 ms per task after 500 ms warm-up.
p75 and p99 are over the samples (each the mean of a batch of calls). The Python binding has no compact or minimised writer yet: haus's write is `haus.canonical` (minimised, keys sorted). json.loads → json.dumps wrote 0 documents back as another document (numbers as float).

| Task | Input | Implementation | MB/s | µs / doc | ops/s | mean ms | p75 ms | p99 ms | vs JSON |
|---|---|---|---:|---:|---:|---:|---:|---:|---|
| parse | corpus | json.loads | 108.9 | 43.50 | 129.9 | 7.700 | 8.510 | 9.664 | baseline |
| parse | corpus | orjson.loads | 233.8 | 20.26 | 278.8 | 3.586 | 4.350 | 4.426 | 2.1× faster |
| parse | corpus | haus.parse_all | 58.2 | 81.13 | 69.6 | 14.360 | 15.214 | 15.469 | 1.86× slower |
| parse | per doc | json.loads | 83.1 | 57.01 | 99.1 | 10.090 | 9.946 | 12.711 | baseline |
| parse | per doc | orjson.loads | 143.6 | 32.99 | 171.3 | 5.839 | 6.299 | 6.448 | 1.73× faster |
| parse | per doc | haus.parse | 53.0 | 89.08 | 63.4 | 15.767 | 16.620 | 19.102 | 1.56× slower |
| typed | corpus | haus.parse_all + SchemaType.decode | 35.2 | 134.15 | 42.1 | 23.745 | 25.117 | 30.053 | 3.1× slower |
| typed | per doc | SchemaType.parse | 56.5 | 83.51 | 67.7 | 14.782 | 17.098 | 17.861 | 1.46× slower |
| typed | per doc | pydantic TypeAdapter.validate_json (strict) | 100.3 | 47.22 | 119.6 | 8.358 | 9.415 | 9.643 | 1.21× faster |
| typed | per doc | msgspec.json.Decoder(type).decode | 139.4 | 33.99 | 166.2 | 6.016 | 6.545 | 7.139 | 1.68× faster |
| write | corpus | json.dumps | 105.8 | 44.78 | 126.2 | 7.927 | 7.958 | 8.312 | baseline |
| write | corpus | orjson.dumps | 949.7 | 4.99 | 1132.6 | 0.883 | 0.883 | 0.904 | 9.0× faster |
| write | corpus | haus.canonical (each, a stream) | 199.3 | 23.69 | 238.5 | 4.193 | 4.367 | 4.788 | 1.89× faster |
| write | per doc | json.dumps | 99.9 | 47.41 | 119.2 | 8.392 | 8.445 | 8.856 | baseline |
| write | per doc | orjson.dumps | 915.2 | 5.18 | 1091.6 | 0.916 | 0.925 | 0.929 | 9.2× faster |
| write | per doc | haus.canonical | 228.3 | 20.68 | 273.2 | 3.660 | 3.718 | 4.287 | 2.3× faster |
| write | per doc | SchemaType.canonical (typed) | 11.8 | 400.39 | 14.1 | 70.868 | 71.398 | 72.687 | 8.4× slower |
| write | per doc | pydantic TypeAdapter.dump_json (typed) | 250.2 | 18.93 | 298.4 | 3.351 | 3.375 | 3.471 | 2.5× faster |
| write | per doc | msgspec.json.Encoder.encode (typed) | 574.6 | 8.24 | 685.3 | 1.459 | 1.465 | 1.472 | 5.8× faster |

haus typed against JSON with the same schema (Python): the validators and the writer are built from the JSON Schema convert derives from the haus schema (`corpus/<source>.schema.json`). Before timing, every validator accepted every document and rejected 5 mutated (type), 5 mutated (missing), 5 mutated (enum); the typed haus write writes other text than the document (members in the schema's order, members it doesn't list dropped) for 0 documents, pydantic or msgspec writes other text than the document for 177. orjson 3.13.0, pydantic 2.14.3, msgspec 0.22.0.

| Task | Input | haus | JSON | JSON MB/s | haus MB/s | haus vs JSON |
|---|---|---|---|---:|---:|---:|
| typed (parse + check) | corpus | haus.parse_all + SchemaType.decode | json.loads | 108.9 | 35.2 | 3.1× slower |
| typed (parse + check) | corpus | haus.parse_all + SchemaType.decode | orjson.loads | 233.8 | 35.2 | 6.6× slower |
| typed (parse + check) | per doc | SchemaType.parse | json.loads | 83.1 | 56.5 | 1.46× slower |
| typed (parse + check) | per doc | SchemaType.parse | orjson.loads | 143.6 | 56.5 | 2.5× slower |
| typed (parse + check) | per doc | SchemaType.parse | pydantic TypeAdapter.validate_json (strict) | 100.3 | 56.5 | 1.77× slower |
| typed (parse + check) | per doc | SchemaType.parse | msgspec.json.Decoder(type).decode | 139.4 | 56.5 | 2.5× slower |
| typed write | per doc | SchemaType.canonical (typed) | json.dumps | 99.9 | 11.8 | 8.4× slower |
| typed write | per doc | SchemaType.canonical (typed) | orjson.dumps | 915.2 | 11.8 | 77.4× slower |
| typed write | per doc | SchemaType.canonical (typed) | pydantic TypeAdapter.dump_json (typed) | 250.2 | 11.8 | 21.1× slower |
| typed write | per doc | SchemaType.canonical (typed) | msgspec.json.Encoder.encode (typed) | 574.6 | 11.8 | 48.6× slower |

### JVM

AMD EPYC-Milan Processor (4 cores, 15 GB), linux 6.8.0-155-generic x64, java 25.0.5.1+2-LTS (OpenJDK 64-Bit Server VM, Eclipse Adoptium), GC between tasks: yes. JMH 1.37 (average time; 1 round, a fork per task and round), 3000 ms per task after 2000 ms warm-up.
p75 and p99 are over the samples (each the mean of one JMH iteration, of every round); bytes allocated are JMH's gc profiler's (gc.alloc.rate.norm), the number of allocations isn't counted. Jackson's `JsonNode` tree wrote 1 documents back as another document (floating-point numbers as double).

| Task | Input | Implementation | MB/s | µs / doc | ops/s | mean ms | p75 ms | p99 ms | KB allocated / doc | vs JSON |
|---|---|---|---:|---:|---:|---:|---:|---:|---:|---|
| parse | corpus | ObjectMapper.readTree (JsonNode) | 235.9 | 20.09 | 281.3 | 3.555 | 3.592 | 3.809 | 40.5 | baseline |
| parse | corpus | Haus.parseAll | 282.7 | 16.71 | 338.2 | 2.957 | 3.020 | 3.187 | 39.7 | 1.20× faster |
| parse | per doc | ObjectMapper.readTree (JsonNode) | 233.4 | 20.30 | 278.4 | 3.592 | 3.654 | 3.794 | 41.4 | baseline |
| parse | per doc | Haus.parse | 284.0 | 16.62 | 339.9 | 2.942 | 2.896 | 3.336 | 46.4 | 1.22× faster |
| typed | corpus | Haus.parseAll + SchemaType.decode | 221.7 | 21.30 | 265.2 | 3.771 | 3.796 | 3.960 | 40.1 | 1.06× slower |
| typed | per doc | Haus.parse + SchemaType.decode | 231.2 | 20.42 | 276.7 | 3.614 | 3.682 | 3.892 | 46.7 | ≈ equal |
| write | corpus | ObjectMapper.writeValueAsString | 303.0 | 15.64 | 361.3 | 2.768 | 2.828 | 3.008 | 42.8 | baseline |
| write | corpus | Haus.writeAll (minimised, a stream) | 599.1 | 7.88 | 716.7 | 1.395 | 1.402 | 1.405 | 32.8 | 1.98× faster |
| write | per doc | ObjectMapper.writeValueAsString | 356.0 | 13.31 | 424.6 | 2.355 | 2.382 | 2.473 | 25.8 | baseline |
| write | per doc | Haus.write (minimised) | 507.1 | 9.31 | 606.8 | 1.648 | 1.659 | 1.723 | 34.6 | 1.43× faster |
| write | per doc | Haus.write (compact) | 542.0 | 9.58 | 589.5 | 1.696 | 1.703 | 1.722 | 39.9 | 1.39× faster |
| write | per doc | SchemaType.encode + Haus.write (minimised) (typed) | 385.9 | 12.23 | 461.8 | 2.165 | 2.197 | 2.355 | 23.0 | 1.09× faster |
| write | per doc | ObjectMapper.writeValueAsString (members sorted) | 246.8 | 19.19 | 294.4 | 3.397 | 3.448 | 3.554 | 32.8 | 1.44× slower |
| write | per doc | Haus.canonical | 260.8 | 18.10 | 312.2 | 3.203 | 3.324 | 3.504 | 38.0 | 1.36× slower |

### Zig

unknown (4 cores, 0 GB), linux 6.8.0-155-generic x64, zig 0.17.1 (fast). own timer (std.Io awake clock): warm-up, then equal batches, 3000 ms per task after 1000 ms warm-up.
p75 and p99 are over the samples (each the mean of a batch of calls). gh-archive is not measured (personal data). std.json's `Value` wrote 0 documents back as another document (numbers as i64 or f64).

| Task | Input | Implementation | MB/s | µs / doc | ops/s | mean ms | p75 ms | p99 ms | vs JSON |
|---|---|---|---:|---:|---:|---:|---:|---:|---|
| parse | corpus | std.json.parseFromSlice (Value) | 67.8 | 69.91 | 80.8 | 12.375 | 12.367 | 12.972 | baseline |
| parse | corpus | haus.parseAll | 198.8 | 23.75 | 237.9 | 4.204 | 4.206 | 4.558 | 2.9× faster |
| parse | per doc | std.json.parseFromSlice (Value) | 63.7 | 74.37 | 76.0 | 13.164 | 13.218 | 13.283 | baseline |
| parse | per doc | haus.parse | 350.5 | 13.47 | 419.5 | 2.384 | 2.392 | 2.491 | 5.5× faster |
| typed | corpus | haus.parseAll + decoding.decode | 104.3 | 45.29 | 124.7 | 8.016 | 8.049 | 8.525 | 1.54× faster |
| typed | per doc | decoding.decodeText (parse + decode) | 110.6 | 42.70 | 132.3 | 7.557 | 7.573 | 8.012 | 1.74× faster |
| write | corpus | std.json.Stringify.valueAlloc | 294.3 | 16.10 | 351.0 | 2.849 | 2.867 | 3.148 | baseline |
| write | corpus | haus.stringifyAll minimised (stream) | 371.8 | 12.70 | 444.9 | 2.248 | 2.244 | 2.418 | 1.27× faster |
| write | per doc | std.json.Stringify.valueAlloc | 363.9 | 13.01 | 434.1 | 2.304 | 2.313 | 2.466 | baseline |
| write | per doc | haus.stringify minimised | 504.3 | 9.36 | 603.6 | 1.657 | 1.669 | 1.804 | 1.39× faster |
| write | per doc | haus.stringify compact | 552.7 | 9.40 | 601.2 | 1.663 | 1.666 | 1.788 | 1.39× faster |
| write | per doc | decoding.encode + haus.stringify minimised (typed) | 126.6 | 37.28 | 151.6 | 6.598 | 6.613 | 7.260 | 2.9× slower |

### Swift

AMD EPYC-Milan Processor (4 cores, 15 GB), linux 6.8.0-155-generic x64, swift 6.4.2 (release), swift-foundation. own timer (ContinuousClock): warm-up, then equal batches, 3000 ms per task after 1000 ms warm-up.
p75 and p99 are over the samples (each the mean of a batch of calls). gh-archive is not measured (personal data). The rows with the Swift types (haus's Codable support, JSONDecoder, JSONEncoder) are to be compared with each other: "vs JSON" is against JSONSerialization. JSONSerialization wrote 0 documents back as another document (floating-point numbers as Double).

| Task | Input | Implementation | MB/s | µs / doc | ops/s | mean ms | p75 ms | p99 ms | vs JSON |
|---|---|---|---:|---:|---:|---:|---:|---:|---|
| parse | corpus | JSONSerialization.jsonObject | 36.8 | 128.61 | 43.9 | 22.763 | 23.172 | 24.658 | baseline |
| parse | corpus | parseAll | 95.3 | 49.57 | 114.0 | 8.775 | 8.806 | 9.580 | 2.6× faster |
| parse | per doc | JSONSerialization.jsonObject | 17.8 | 265.63 | 21.3 | 47.016 | 47.140 | 54.416 | baseline |
| parse | per doc | parse | 98.4 | 47.97 | 117.8 | 8.490 | 8.493 | 8.971 | 5.5× faster |
| typed | corpus | parseAll + SchemaType.decode | 60.1 | 78.56 | 71.9 | 13.905 | 13.934 | 14.816 | 1.64× faster |
| typed | per doc | parse + SchemaType.decode | 61.2 | 77.09 | 73.3 | 13.645 | 13.642 | 14.282 | 3.4× faster |
| typed | per doc | JSONDecoder into the Swift types | 21.6 | 219.79 | 25.7 | 38.902 | 38.984 | 41.050 | 1.21× faster |
| typed | per doc | parse + SchemaType.decode into the Swift types | 25.4 | 185.85 | 30.4 | 32.895 | 32.920 | 33.471 | 1.43× faster |
| write | corpus | JSONSerialization.data | 6.4 | 746.04 | 7.6 | 132.050 | 132.940 | 139.379 | baseline |
| write | corpus | stringifyAll minimised (stream) | 153.0 | 30.87 | 183.0 | 5.464 | 5.502 | 5.837 | 24.2× faster |
| write | per doc | JSONSerialization.data | 5.6 | 838.33 | 6.7 | 148.385 | 148.550 | 160.112 | baseline |
| write | per doc | stringify minimised | 203.2 | 23.24 | 243.1 | 4.113 | 4.151 | 4.279 | 36.1× faster |
| write | per doc | stringify compact | 217.1 | 23.93 | 236.1 | 4.236 | 4.283 | 4.363 | 35.0× faster |
| write | per doc | SchemaType.encode + stringify minimised (typed) | 86.2 | 54.76 | 103.2 | 9.693 | 9.747 | 10.396 | 15.3× faster |
| write | per doc | JSONEncoder of the Swift types (typed) | 26.6 | 177.97 | 31.7 | 31.500 | 31.480 | 33.464 | 4.7× faster |
| write | per doc | SchemaType.encode of the Swift types + stringify minimised (typed) | 25.0 | 188.66 | 29.9 | 33.392 | 33.606 | 35.095 | 4.4× faster |

### OCaml

AMD EPYC-Milan Processor (4 cores, 15 GB), linux 6.8.0-155-generic x64, ocaml 5.4.0 (ocamlopt), GC between tasks: yes. own timer (Unix.gettimeofday): warm-up, then equal batches, 3000 ms per task after 1000 ms warm-up.
p75 and p99 are over the samples (each the mean of a batch of calls). gh-archive is not measured (personal data). Yojson wrote 95 documents back as another document (floating-point numbers as float).

| Task | Input | Implementation | MB/s | µs / doc | ops/s | mean ms | p75 ms | p99 ms | vs JSON |
|---|---|---|---:|---:|---:|---:|---:|---:|---|
| parse | corpus | Yojson.Safe.from_string | 64.4 | 73.58 | 76.8 | 13.023 | 13.144 | 14.324 | baseline |
| parse | corpus | Parser.parse_all | 76.9 | 61.44 | 92.0 | 10.874 | 10.896 | 11.757 | 1.20× faster |
| parse | per doc | Yojson.Safe.from_string | 86.9 | 54.52 | 103.6 | 9.651 | 9.800 | 10.118 | baseline |
| parse | per doc | Parser.parse | 116.9 | 40.38 | 139.9 | 7.147 | 7.227 | 7.782 | 1.35× faster |
| typed | corpus | Parser.parse_all + Decode.decode_value | 65.1 | 72.58 | 77.8 | 12.846 | 12.986 | 13.224 | ≈ equal |
| typed | per doc | Parser.parse + Decode.decode_value | 98.1 | 48.12 | 117.4 | 8.518 | 8.571 | 8.798 | 1.13× faster |
| write | corpus | Yojson.Safe.to_string | 63.8 | 74.27 | 76.1 | 13.146 | 13.298 | 13.494 | baseline |
| write | corpus | Layout.write_all minimised (stream) | 328.1 | 14.39 | 392.6 | 2.547 | 2.594 | 2.680 | 5.2× faster |
| write | per doc | Yojson.Safe.to_string | 61.1 | 77.52 | 72.9 | 13.721 | 13.855 | 14.116 | baseline |
| write | per doc | Layout.write minimised | 285.7 | 16.52 | 341.9 | 2.925 | 2.997 | 3.126 | 4.7× faster |
| write | per doc | Layout.write compact | 308.7 | 16.82 | 335.8 | 2.978 | 3.019 | 3.183 | 4.6× faster |
| write | per doc | Decode.encode + Layout.write minimised (typed) | 79.0 | 59.78 | 94.5 | 10.581 | 10.694 | 11.820 | 1.30× faster |

### Roc

AMD EPYC-Milan Processor (4 cores, 15 GB), linux 6.8.0-155-generic x64, roc 0.1.0 (speed). own timer (basic-cli's Monotonic): warm-up, then equal batches, 3000 ms per task after 1000 ms warm-up.
p75 and p99 are over the samples (each the mean of a batch of calls). gh-archive is not measured (personal data); a source whose schema `haus-gen roc` refuses has no typed tasks. No JSON to compare with: Roc's `Json` only reads JSON into a program's own types.

| Task | Input | Implementation | MB/s | µs / doc | ops/s | mean ms | p75 ms | p99 ms | vs JSON |
|---|---|---|---:|---:|---:|---:|---:|---:|---:|
| parse | corpus | Value.parse_all | 32.3 | 146.34 | 38.6 | 25.903 | 26.039 | 27.124 |  |
| parse | per doc | Value.parse | 34.6 | 136.26 | 41.5 | 24.117 | 24.107 | 25.334 |  |
| typed | corpus | Value.parse_all + generated decoder | 21.5 | 219.20 | 25.8 | 38.799 | 38.826 | 42.167 |  |
| typed | per doc | Decode.one + generated decoder | 22.9 | 206.18 | 27.4 | 36.494 | 36.510 | 38.154 |  |
| write | corpus | Encode.stream_minimised | 38.0 | 124.21 | 45.5 | 21.985 | 22.086 | 23.217 |  |
| write | per doc | Encode.minimised | 37.9 | 124.60 | 45.3 | 22.055 | 22.182 | 22.869 |  |
| write | per doc | Encode.to_str (compact) | 40.6 | 127.87 | 44.2 | 22.633 | 22.753 | 22.872 |  |
| write | per doc | generated encoder + Encode.minimised (typed) | 12.7 | 372.89 | 15.2 | 66.001 | 66.049 | 68.694 |  |

### Blood

AMD EPYC-Milan Processor (4 cores, 15 GB), linux 6.8.0-155-generic x64, blood 0.0.23 (release). own timer (std.sys.Clock.now): warm-up, then equal batches, 1500 ms per task after 500 ms warm-up.
p75 and p99 are over the samples (each the mean of a batch of calls). gh-archive is not measured (personal data). std.json's `Value` wrote 0 documents back as another text (it keeps numbers as they are written).

| Task | Input | Implementation | MB/s | µs / doc | ops/s | mean ms | p75 ms | p99 ms | vs JSON |
|---|---|---|---:|---:|---:|---:|---:|---:|---|
| parse | corpus | std.json.decode (Value) | 492.3 | 9.62 | 587.0 | 1.703 | 1.706 | 1.735 | baseline |
| parse | corpus | haus.parse_all | 255.2 | 18.51 | 305.3 | 3.276 | 3.293 | 3.309 | 1.92× slower |
| parse | per doc | std.json.decode (Value) | 589.0 | 8.04 | 702.6 | 1.423 | 1.421 | 1.598 | baseline |
| parse | per doc | haus.parse | 248.4 | 19.00 | 297.3 | 3.364 | 3.369 | 3.379 | 2.4× slower |
| typed | corpus | haus.parse_all + decode_value_with | 142.1 | 33.22 | 170.1 | 5.881 | 5.881 | 7.069 | 3.5× slower |
| typed | per doc | haus.parse + decode_value_with | 141.6 | 33.33 | 169.5 | 5.900 | 5.914 | 5.976 | 4.1× slower |
| write | corpus | std.json.encode | 956.6 | 4.95 | 1140.8 | 0.877 | 0.875 | 0.993 | baseline |
| write | corpus | haus.stringify_all minimised (stream) | 771.3 | 6.12 | 922.7 | 1.084 | 1.092 | 1.111 | 1.24× slower |
| write | per doc | std.json.encode | 947.3 | 5.00 | 1129.9 | 0.885 | 0.886 | 1.032 | baseline |
| write | per doc | haus.stringify minimised | 729.5 | 6.47 | 873.1 | 1.145 | 1.147 | 1.198 | 1.29× slower |
| write | per doc | haus.stringify compact | 764.7 | 6.79 | 831.8 | 1.202 | 1.198 | 1.399 | 1.36× slower |
| write | per doc | haus.encode_decoded + stringify minimised (typed) | 208.6 | 22.63 | 249.6 | 4.006 | 4.018 | 4.063 | 4.5× slower |

