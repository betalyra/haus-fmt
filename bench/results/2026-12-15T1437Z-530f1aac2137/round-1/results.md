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
| parse | corpus | 129.9 | 3.2× slower | 238.4 | 1.14× slower | 280.9 | 2.5× faster | 124.7 | 1.30× slower | 460.3 | 1.10× slower | 252.9 | 1.76× faster |
| parse | per doc | 140.3 | 3.5× slower | 234.0 | 1.22× slower | 257.6 | 2.4× faster | 100.6 | 1.85× slower | 454.3 | 1.06× slower | 355.6 | 1.67× faster |
| typed | corpus | 86.8 | 4.7× slower | 107.9 | 2.5× slower | 214.9 | 1.94× faster | 43.0 | 3.8× slower | 297.2 | 1.70× slower | 143.7 | ≈ equal |
| typed | per doc | 121.3 | 4.0× slower | 101.9 | 2.8× slower | 204.9 | 1.94× faster | 41.5 | 4.5× slower | 294.7 | 1.63× slower | 165.3 | 1.28× slower |
| write minimised | corpus | 191.0 | 2.3× slower | 965.8 | 1.31× slower | 842.4 | 3.2× faster |  |  | 555.5 | 1.08× faster | 309.6 | 1.22× slower |
| write minimised | per doc | 245.3 | 3.8× slower | 1024.6 | ≈ equal | 748.8 | 3.9× faster |  |  | 547.3 | ≈ equal | 358.1 | 1.24× slower |
| write compact | per doc | 258.7 | 3.8× slower | 1028.2 | ≈ equal | 756.6 | 3.8× faster |  |  | 557.2 | 1.07× slower | 370.7 | 1.25× slower |
| write canonical | corpus |  |  |  |  |  |  | 270.1 | ≈ equal |  |  |  |  |
| write canonical | per doc |  |  |  |  |  |  | 294.7 | 1.52× faster | 421.1 | 1.35× slower |  |  |

### TypeScript

AMD EPYC-Milan Processor (4 cores, 15 GB), linux 6.8.0-155-generic x64, node 26.13.1, GC between tasks: yes. tinybench 6.2.3, 2000 ms per task after 500 ms warm-up.
JSON.parse → JSON.stringify changed the text of 6 documents (numbers a JS number can't hold exactly).

| Task | Input | Implementation | MB/s | µs / doc | ops/s | mean ms | p75 ms | p99 ms | vs JSON |
|---|---|---|---:|---:|---:|---:|---:|---:|---|
| parse | corpus | JSON.parse | 422.5 | 3.62 | 520.8 | 1.926 | 1.912 | 2.384 | baseline |
| parse | corpus | haus parseAll | 129.9 | 11.47 | 173.5 | 6.101 | 5.566 | 14.890 | 3.2× slower |
| parse | per doc | JSON.parse | 497.5 | 3.07 | 613.8 | 1.635 | 1.624 | 2.094 | baseline |
| parse | per doc | haus parse | 140.3 | 10.61 | 187.1 | 5.644 | 5.133 | 11.989 | 3.5× slower |
| typed | corpus | JSON.parse + Zod | 138.5 | 11.04 | 175.5 | 5.875 | 6.007 | 11.295 | 3.0× slower |
| typed | corpus | JSON.parse + Ajv | 236.3 | 6.47 | 300.4 | 3.444 | 3.733 | 5.521 | 1.79× slower |
| typed | corpus | JSON.parse + TypeBox | 219.5 | 6.97 | 275.3 | 3.708 | 3.927 | 6.573 | 1.92× slower |
| typed | corpus | haus parseAll + decode | 86.8 | 17.17 | 115.5 | 9.134 | 9.729 | 21.447 | 4.7× slower |
| typed | per doc | JSON.parse + Zod | 169.2 | 9.04 | 213.0 | 4.807 | 4.828 | 10.230 | 2.9× slower |
| typed | per doc | JSON.parse + Ajv | 298.6 | 5.12 | 368.7 | 2.724 | 2.696 | 3.294 | 1.67× slower |
| typed | per doc | JSON.parse + TypeBox | 249.5 | 6.13 | 308.1 | 3.260 | 3.227 | 4.153 | 1.99× slower |
| typed | per doc | haus parse + decode (h.parse) | 121.3 | 12.27 | 166.8 | 6.527 | 5.888 | 13.721 | 4.0× slower |
| write | corpus | JSON.stringify | 452.7 | 3.38 | 560.1 | 1.798 | 1.768 | 2.686 | baseline |
| write | corpus | fast-json-stringify | 193.3 | 7.62 | 269.8 | 4.051 | 4.618 | 8.749 | 2.3× slower |
| write | corpus | haus format minimised | 191.0 | 7.80 | 246.9 | 4.151 | 3.966 | 6.083 | 2.3× slower |
| write | corpus | haus h.stringify minimised (typed) | 206.7 | 6.94 | 282.9 | 3.692 | 3.396 | 7.017 | 2.1× slower |
| write | per doc | JSON.stringify | 967.0 | 1.58 | 1195.5 | 0.841 | 0.832 | 1.169 | baseline |
| write | per doc | fast-json-stringify | 305.4 | 4.82 | 393.4 | 2.562 | 2.518 | 3.371 | 3.0× slower |
| write | per doc | haus stringify minimised | 245.3 | 6.07 | 312.8 | 3.227 | 3.268 | 4.139 | 3.8× slower |
| write | per doc | haus h.stringify minimised (typed) | 224.3 | 6.39 | 298.1 | 3.398 | 3.345 | 5.241 | 4.0× slower |
| write | per doc | haus stringify compact | 258.7 | 6.02 | 315.2 | 3.202 | 3.231 | 3.804 | 3.8× slower |

haus typed against JSON with the same schema (TypeScript): the validators and the writer are built from the JSON Schema convert derives from the haus schema (`corpus/<source>.schema.json`). Before timing, every validator accepted every document and rejected 5 mutated (type), 5 mutated (missing), 5 mutated (enum), 5 mutated (format); the typed haus write writes other text than the document (members in the schema's order, members it doesn't list dropped) for 176 documents, fast-json-stringify writes other text than JSON.stringify for 246. zod 4.6.7, ajv 8.20.0, ajv-formats 3.0.1, typebox 1.4.4, fast-json-stringify 7.3.1.

| Task | Input | haus | JSON | JSON MB/s | haus MB/s | haus vs JSON |
|---|---|---|---|---:|---:|---:|
| typed (parse + check) | corpus | haus parseAll + decode | JSON.parse | 422.5 | 86.8 | 4.7× slower |
| typed (parse + check) | corpus | haus parseAll + decode | JSON.parse + Zod | 138.5 | 86.8 | 1.55× slower |
| typed (parse + check) | corpus | haus parseAll + decode | JSON.parse + Ajv | 236.3 | 86.8 | 2.7× slower |
| typed (parse + check) | corpus | haus parseAll + decode | JSON.parse + TypeBox | 219.5 | 86.8 | 2.5× slower |
| typed (parse + check) | per doc | haus parse + decode (h.parse) | JSON.parse | 497.5 | 121.3 | 4.0× slower |
| typed (parse + check) | per doc | haus parse + decode (h.parse) | JSON.parse + Zod | 169.2 | 121.3 | 1.36× slower |
| typed (parse + check) | per doc | haus parse + decode (h.parse) | JSON.parse + Ajv | 298.6 | 121.3 | 2.4× slower |
| typed (parse + check) | per doc | haus parse + decode (h.parse) | JSON.parse + TypeBox | 249.5 | 121.3 | 2.0× slower |
| typed write | corpus | haus h.stringify minimised (typed) | JSON.stringify | 452.7 | 206.7 | 2.1× slower |
| typed write | corpus | haus h.stringify minimised (typed) | fast-json-stringify | 193.3 | 206.7 | 1.10× faster |
| typed write | per doc | haus h.stringify minimised (typed) | JSON.stringify | 967.0 | 224.3 | 4.0× slower |
| typed write | per doc | haus h.stringify minimised (typed) | fast-json-stringify | 305.4 | 224.3 | 1.33× slower |

### Rust

AMD EPYC-Milan Processor (4 cores, 15 GB), linux 6.8.0-155-generic x64, rustc 1.99.0 (b940084d7 2026-09-28). criterion 0.8.2, 3000 ms per task after 1000 ms warm-up.
p75 and p99 are over criterion's samples (each the mean of a batch of calls). serde_json's `Value` wrote 0 documents back as another document (numbers in another spelling; it also sorts members, which isn't counted).

| Task | Input | Implementation | MB/s | µs / doc | ops/s | mean ms | p75 ms | p99 ms | vs JSON |
|---|---|---|---:|---:|---:|---:|---:|---:|---|
| parse | corpus | serde_json::from_str (Value) | 278.2 | 5.50 | 341.8 | 2.926 | 2.932 | 2.970 | baseline |
| parse | corpus | haus::parse | 238.4 | 6.25 | 300.8 | 3.325 | 3.342 | 3.381 | 1.14× slower |
| parse | per doc | serde_json::from_str (Value) | 292.5 | 5.23 | 359.6 | 2.781 | 2.796 | 2.822 | baseline |
| parse | per doc | haus::parse | 234.0 | 6.36 | 295.7 | 3.382 | 3.393 | 3.422 | 1.22× slower |
| typed | corpus | haus::parse + Schema::decode | 107.9 | 13.81 | 136.1 | 7.345 | 7.365 | 7.479 | 2.5× slower |
| typed | per doc | haus::parse + Schema::decode | 101.9 | 14.60 | 128.7 | 7.769 | 7.822 | 7.900 | 2.8× slower |
| write | corpus | serde_json::to_string | 1296.7 | 1.18 | 1593.4 | 0.628 | 0.631 | 0.638 | baseline |
| write | corpus | haus::to_string_minimised (stream) | 965.8 | 1.54 | 1218.5 | 0.821 | 0.835 | 0.839 | 1.31× slower |
| write | per doc | serde_json::to_string | 1016.7 | 1.50 | 1250.1 | 0.800 | 0.803 | 0.822 | baseline |
| write | per doc | haus::to_string_minimised | 1024.6 | 1.45 | 1294.5 | 0.773 | 0.772 | 0.820 | ≈ equal |
| write | per doc | haus::to_string (compact) | 1028.2 | 1.51 | 1241.0 | 0.806 | 0.805 | 0.841 | ≈ equal |

### Go

AMD EPYC-Milan Processor (4 cores, 15 GB), linux 6.8.0-155-generic x64, go1.27.4, GC between tasks: yes. testing.Benchmark (b.Loop), 3000 ms per task after 1000 ms warm-up.
p75 and p99 are over the samples (each the mean of one testing.Benchmark run); allocations are testing's (-benchmem). encoding/json through `any` wrote 6 documents back as another document (numbers as float64; it also sorts members, which isn't counted).

| Task | Input | Implementation | MB/s | µs / doc | ops/s | mean ms | p75 ms | p99 ms | allocs / doc | KB allocated / doc | vs JSON |
|---|---|---|---:|---:|---:|---:|---:|---:|---:|---:|---|
| parse | corpus | encoding/json Unmarshal into any | 113.5 | 13.48 | 139.4 | 7.171 | 7.223 | 7.383 | 116 | 5.7 | baseline |
| parse | corpus | goccy/go-json Unmarshal into any | 364.5 | 4.20 | 447.9 | 2.233 | 2.255 | 2.305 | 95 | 4.4 | 3.2× faster |
| parse | corpus | haus.ParseAll | 280.9 | 5.30 | 354.5 | 2.821 | 2.831 | 2.901 | 50 | 5.3 | 2.5× faster |
| parse | per doc | encoding/json Unmarshal into any | 108.7 | 14.06 | 133.6 | 7.482 | 7.556 | 7.763 | 117 | 5.7 | baseline |
| parse | per doc | goccy/go-json Unmarshal into any | 359.0 | 4.26 | 441.5 | 2.265 | 2.303 | 2.339 | 96 | 4.4 | 3.3× faster |
| parse | per doc | haus.Parse | 257.6 | 5.78 | 325.4 | 3.073 | 3.090 | 3.539 | 52 | 5.4 | 2.4× faster |
| typed | corpus | haus.ParseAll + Type.Decode | 214.9 | 6.93 | 271.1 | 3.688 | 3.725 | 3.855 | 52 | 5.6 | 1.94× faster |
| typed | per doc | encoding/json Unmarshal into the Go types | 185.7 | 8.23 | 228.4 | 4.379 | 4.505 | 4.591 | 37 | 2.4 | 1.71× faster |
| typed | per doc | goccy/go-json Unmarshal into the Go types | 414.3 | 3.69 | 509.4 | 1.963 | 2.023 | 2.067 | 42 | 2.9 | 3.8× faster |
| typed | per doc | haus Type.Parse (haus.Parse + Type.Decode) | 204.9 | 7.26 | 258.9 | 3.863 | 3.928 | 4.012 | 53 | 5.7 | 1.94× faster |
| write | corpus | encoding/json Marshal of any | 271.0 | 5.65 | 332.9 | 3.004 | 3.004 | 3.275 | 1 | 1.7 | baseline |
| write | corpus | goccy/go-json Marshal of any | 460.3 | 3.33 | 565.3 | 1.769 | 1.783 | 1.824 | 0 | 1.6 | 1.70× faster |
| write | corpus | haus.FormatValues (minimised, a stream) | 842.4 | 1.77 | 1062.8 | 0.941 | 0.958 | 1.002 | 0 | 1.5 | 3.2× faster |
| write | per doc | encoding/json Marshal of any | 196.4 | 7.79 | 241.4 | 4.142 | 4.202 | 4.237 | 21 | 4.3 | baseline |
| write | per doc | goccy/go-json Marshal of any | 432.3 | 3.54 | 531.3 | 1.882 | 1.900 | 1.951 | 1 | 1.6 | 2.2× faster |
| write | per doc | encoding/json Marshal of the Go types | 290.8 | 5.05 | 372.6 | 2.684 | 2.724 | 2.746 | 5 | 3.8 | 1.54× faster |
| write | per doc | goccy/go-json Marshal of the Go types | 677.8 | 2.16 | 868.4 | 1.152 | 1.158 | 1.196 | 1 | 1.5 | 3.6× faster |
| write | per doc | haus.FormatValue (minimised) | 748.8 | 1.99 | 945.3 | 1.058 | 1.071 | 1.106 | 1 | 1.5 | 3.9× faster |
| write | per doc | haus.FormatValue (compact) | 756.6 | 2.06 | 912.6 | 1.096 | 1.111 | 1.147 | 1 | 1.6 | 3.8× faster |
| write | per doc | haus Type.Format minimised (typed: Type.Encode + FormatValue in one pass) | 492.5 | 2.91 | 645.9 | 1.548 | 1.556 | 1.593 | 2 | 1.6 | 2.7× faster |

haus typed against JSON with the same schema (Go): the Go types (decoded and encoded by encoding/json and by goccy/go-json) are generated from the JSON Schema convert derives from the haus schema (`corpus/<source>.schema.json`). Before timing, every baseline accepted every document and rejected 0 of 5 mutated (enum), 5 of 5 mutated (format), 0 of 5 mutated (missing), 5 of 5 mutated (type); the typed haus write writes other text than the document (members in the schema's order, members it doesn't list dropped) for 35 documents, encoding/json's write of the Go types other text than the document for 244; the typed JSON round trip (decode into the Go types, encode) gives the members the schema lists with the same values, but encoding/json rounds numbers in 0, respells date-times in 4 and drops optional members that are null in 54 documents; goccy/go-json rounds numbers in 0, respells date-times in 4 and drops optional members that are null in 54 documents. encoding/json go1.27.4, goccy/go-json v0.12.0.

| Task | Input | haus | JSON | JSON MB/s | haus MB/s | haus vs JSON |
|---|---|---|---|---:|---:|---:|
| typed (parse + check) | corpus | haus.ParseAll + Type.Decode | encoding/json Unmarshal into any | 113.5 | 214.9 | 1.94× faster |
| typed (parse + check) | corpus | haus.ParseAll + Type.Decode | goccy/go-json Unmarshal into any | 364.5 | 214.9 | 1.65× slower |
| typed (parse + check) | per doc | haus Type.Parse (haus.Parse + Type.Decode) | encoding/json Unmarshal into any | 108.7 | 204.9 | 1.94× faster |
| typed (parse + check) | per doc | haus Type.Parse (haus.Parse + Type.Decode) | goccy/go-json Unmarshal into any | 359.0 | 204.9 | 1.71× slower |
| typed (parse + check) | per doc | haus Type.Parse (haus.Parse + Type.Decode) | encoding/json Unmarshal into the Go types | 185.7 | 204.9 | 1.13× faster |
| typed (parse + check) | per doc | haus Type.Parse (haus.Parse + Type.Decode) | goccy/go-json Unmarshal into the Go types | 414.3 | 204.9 | 1.97× slower |

### Python

AMD EPYC-Milan Processor (4 cores, 15 GB), linux 6.8.0-155-generic x64, CPython 3.14.10, GC between tasks: yes. time.perf_counter_ns (equal batches), 3000 ms per task after 500 ms warm-up.
p75 and p99 are over the samples (each the mean of a batch of calls). The Python binding has no compact or minimised writer yet: haus's write is `haus.canonical` (minimised, keys sorted). json.loads → json.dumps wrote 0 documents back as another document (numbers as float).

| Task | Input | Implementation | MB/s | µs / doc | ops/s | mean ms | p75 ms | p99 ms | vs JSON |
|---|---|---|---:|---:|---:|---:|---:|---:|---|
| parse | corpus | json.loads | 166.2 | 9.20 | 204.3 | 4.895 | 4.761 | 6.095 | baseline |
| parse | corpus | orjson.loads | 342.6 | 4.47 | 421.0 | 2.376 | 2.698 | 3.013 | 2.1× faster |
| parse | corpus | haus.parse_all | 124.7 | 11.95 | 157.3 | 6.356 | 6.378 | 6.390 | 1.30× slower |
| parse | per doc | json.loads | 190.7 | 8.02 | 234.4 | 4.265 | 4.115 | 5.624 | baseline |
| parse | per doc | orjson.loads | 334.9 | 4.56 | 411.8 | 2.428 | 2.228 | 3.334 | 1.76× faster |
| parse | per doc | haus.parse | 100.6 | 14.80 | 127.0 | 7.872 | 9.275 | 9.613 | 1.85× slower |
| typed | corpus | haus.parse_all + SchemaType.decode | 43.0 | 34.65 | 54.3 | 18.433 | 18.176 | 22.428 | 3.8× slower |
| typed | per doc | SchemaType.parse | 41.5 | 35.82 | 52.5 | 19.058 | 18.593 | 23.645 | 4.5× slower |
| typed | per doc | pydantic TypeAdapter.validate_json (strict) | 140.4 | 10.89 | 172.6 | 5.795 | 6.906 | 7.001 | 1.36× slower |
| typed | per doc | msgspec.json.Decoder(type).decode | 421.8 | 3.62 | 518.6 | 1.928 | 1.858 | 2.631 | 2.2× faster |
| write | corpus | json.dumps | 267.9 | 5.71 | 329.2 | 3.037 | 3.053 | 3.086 | baseline |
| write | corpus | orjson.dumps | 2313.1 | 0.66 | 2842.2 | 0.352 | 0.353 | 0.359 | 8.6× faster |
| write | corpus | haus.canonical (each, a stream) | 270.1 | 5.52 | 340.8 | 2.935 | 2.950 | 2.976 | ≈ equal |
| write | per doc | json.dumps | 198.7 | 7.69 | 244.3 | 4.093 | 4.121 | 4.142 | baseline |
| write | per doc | orjson.dumps | 1896.4 | 0.81 | 2331.7 | 0.429 | 0.430 | 0.432 | 9.5× faster |
| write | per doc | haus.canonical | 294.7 | 5.05 | 372.4 | 2.686 | 2.694 | 2.708 | 1.52× faster |
| write | per doc | SchemaType.canonical (typed) | 35.4 | 40.41 | 46.5 | 21.496 | 21.679 | 21.719 | 5.3× slower |
| write | per doc | pydantic TypeAdapter.dump_json (typed) | 316.8 | 4.64 | 404.9 | 2.470 | 2.491 | 2.503 | 1.66× faster |
| write | per doc | msgspec.json.Encoder.encode (typed) | 1064.1 | 1.38 | 1360.0 | 0.735 | 0.737 | 0.740 | 5.6× faster |

haus typed against JSON with the same schema (Python): the validators and the writer are built from the JSON Schema convert derives from the haus schema (`corpus/<source>.schema.json`). Before timing, every validator accepted every document and rejected 5 mutated (type), 5 mutated (missing), 5 mutated (enum), 5 mutated (format); the typed haus write writes other text than the document (members in the schema's order, members it doesn't list dropped) for 35 documents, pydantic or msgspec writes other text than the document for 190. orjson 3.13.0, pydantic 2.14.3, msgspec 0.22.0.

| Task | Input | haus | JSON | JSON MB/s | haus MB/s | haus vs JSON |
|---|---|---|---|---:|---:|---:|
| typed (parse + check) | corpus | haus.parse_all + SchemaType.decode | json.loads | 166.2 | 43.0 | 3.8× slower |
| typed (parse + check) | corpus | haus.parse_all + SchemaType.decode | orjson.loads | 342.6 | 43.0 | 7.8× slower |
| typed (parse + check) | per doc | SchemaType.parse | json.loads | 190.7 | 41.5 | 4.5× slower |
| typed (parse + check) | per doc | SchemaType.parse | orjson.loads | 334.9 | 41.5 | 7.8× slower |
| typed (parse + check) | per doc | SchemaType.parse | pydantic TypeAdapter.validate_json (strict) | 140.4 | 41.5 | 3.3× slower |
| typed (parse + check) | per doc | SchemaType.parse | msgspec.json.Decoder(type).decode | 421.8 | 41.5 | 9.9× slower |
| typed write | per doc | SchemaType.canonical (typed) | json.dumps | 198.7 | 35.4 | 5.3× slower |
| typed write | per doc | SchemaType.canonical (typed) | orjson.dumps | 1896.4 | 35.4 | 50.1× slower |
| typed write | per doc | SchemaType.canonical (typed) | pydantic TypeAdapter.dump_json (typed) | 316.8 | 35.4 | 8.7× slower |
| typed write | per doc | SchemaType.canonical (typed) | msgspec.json.Encoder.encode (typed) | 1064.1 | 35.4 | 29.2× slower |

### JVM

AMD EPYC-Milan Processor (4 cores, 15 GB), linux 6.8.0-155-generic x64, java 25.0.5.1+2-LTS (OpenJDK 64-Bit Server VM, Eclipse Adoptium), GC between tasks: yes. JMH 1.37 (average time; 1 round, a fork per task and round), 3000 ms per task after 2000 ms warm-up.
p75 and p99 are over the samples (each the mean of one JMH iteration, of every round); bytes allocated are JMH's gc profiler's (gc.alloc.rate.norm), the number of allocations isn't counted. Jackson's `JsonNode` tree wrote 0 documents back as another document (floating-point numbers as double).

| Task | Input | Implementation | MB/s | µs / doc | ops/s | mean ms | p75 ms | p99 ms | KB allocated / doc | vs JSON |
|---|---|---|---:|---:|---:|---:|---:|---:|---:|---|
| parse | corpus | ObjectMapper.readTree (JsonNode) | 519.3 | 2.95 | 638.1 | 1.567 | 1.578 | 1.623 | 4.6 | baseline |
| parse | corpus | Haus.parseAll | 460.3 | 3.24 | 580.7 | 1.722 | 1.731 | 1.817 | 6.2 | 1.10× slower |
| parse | per doc | ObjectMapper.readTree (JsonNode) | 492.8 | 3.10 | 605.9 | 1.650 | 1.665 | 1.729 | 5.4 | baseline |
| parse | per doc | Haus.parse | 454.3 | 3.28 | 574.0 | 1.742 | 1.762 | 1.856 | 6.9 | 1.06× slower |
| typed | corpus | Haus.parseAll + SchemaType.decode | 297.2 | 5.01 | 374.9 | 2.667 | 2.693 | 2.736 | 7.2 | 1.70× slower |
| typed | per doc | Haus.parse + SchemaType.decode | 294.7 | 5.05 | 372.3 | 2.686 | 2.703 | 2.797 | 7.9 | 1.63× slower |
| write | corpus | ObjectMapper.writeValueAsString | 530.0 | 2.89 | 651.2 | 1.536 | 1.541 | 1.551 | 10.4 | baseline |
| write | corpus | Haus.writeAll (minimised, a stream) | 555.5 | 2.68 | 700.9 | 1.427 | 1.428 | 1.435 | 11.6 | 1.08× faster |
| write | per doc | ObjectMapper.writeValueAsString | 582.7 | 2.62 | 716.4 | 1.396 | 1.407 | 1.425 | 2.9 | baseline |
| write | per doc | Haus.write (minimised) | 547.3 | 2.72 | 690.9 | 1.447 | 1.468 | 1.523 | 5.9 | ≈ equal |
| write | per doc | Haus.write (compact) | 557.2 | 2.80 | 672.1 | 1.488 | 1.499 | 1.547 | 6.2 | 1.07× slower |
| write | per doc | SchemaType.encode + Haus.write (minimised) (typed) | 285.8 | 5.02 | 374.8 | 2.668 | 2.670 | 2.720 | 6.5 | 1.91× slower |
| write | per doc | ObjectMapper.writeValueAsString (members sorted) | 373.7 | 4.09 | 459.5 | 2.176 | 2.193 | 2.203 | 4.5 | 1.56× slower |
| write | per doc | Haus.canonical | 421.1 | 3.53 | 532.0 | 1.880 | 1.891 | 1.954 | 6.3 | 1.35× slower |

### Zig

unknown (4 cores, 0 GB), linux 6.8.0-155-generic x64, zig 0.17.1 (fast). own timer (std.Io awake clock): warm-up, then equal batches, 3000 ms per task after 1000 ms warm-up.
p75 and p99 are over the samples (each the mean of a batch of calls). gh-archive is not measured (personal data). std.json's `Value` wrote 6 documents back as another document (numbers as i64 or f64).

| Task | Input | Implementation | MB/s | µs / doc | ops/s | mean ms | p75 ms | p99 ms | vs JSON |
|---|---|---|---:|---:|---:|---:|---:|---:|---|
| parse | corpus | std.json.parseFromSlice (Value) | 147.2 | 10.39 | 180.9 | 5.529 | 5.552 | 5.610 | baseline |
| parse | corpus | haus.parseAll | 252.9 | 5.89 | 319.0 | 3.134 | 3.140 | 3.158 | 1.76× faster |
| parse | per doc | std.json.parseFromSlice (Value) | 218.2 | 7.01 | 268.2 | 3.728 | 3.777 | 3.841 | baseline |
| parse | per doc | haus.parse | 355.6 | 4.18 | 449.3 | 2.226 | 2.232 | 2.241 | 1.67× faster |
| typed | corpus | haus.parseAll + decoding.decode | 143.7 | 10.37 | 181.3 | 5.517 | 5.529 | 5.589 | ≈ equal |
| typed | per doc | decoding.decodeText (parse + decode) | 165.3 | 9.00 | 208.8 | 4.790 | 4.804 | 4.840 | 1.28× slower |
| write | corpus | std.json.Stringify.valueAlloc | 389.1 | 3.93 | 478.1 | 2.092 | 2.106 | 2.135 | baseline |
| write | corpus | haus.stringifyAll minimised (stream) | 309.6 | 4.81 | 390.6 | 2.560 | 2.565 | 2.575 | 1.22× slower |
| write | per doc | std.json.Stringify.valueAlloc | 454.8 | 3.36 | 559.2 | 1.788 | 1.800 | 1.817 | baseline |
| write | per doc | haus.stringify minimised | 358.1 | 4.15 | 452.4 | 2.210 | 2.223 | 2.241 | 1.24× slower |
| write | per doc | haus.stringify compact | 370.7 | 4.20 | 447.4 | 2.235 | 2.244 | 2.265 | 1.25× slower |
| write | per doc | decoding.encode + haus.stringify minimised (typed) | 154.7 | 9.26 | 203.0 | 4.926 | 4.945 | 5.030 | 2.8× slower |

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
| parse | corpus | 81.1 | 2.4× slower | 101.2 | 1.10× slower | 171.1 | 3.8× faster | 46.1 | 1.87× slower | 311.5 | 1.13× faster | 143.8 | 1.92× faster |
| parse | per doc | 79.4 | 2.3× slower | 125.1 | 1.26× slower | 145.3 | 3.5× faster | 35.0 | 1.85× slower | 328.3 | 1.22× faster | 214.8 | 1.50× faster |
| typed | corpus | 41.6 | 4.6× slower | 47.4 | 2.4× slower | 115.7 | 2.6× faster | 14.6 | 5.9× slower | 191.7 | 1.43× slower | 33.5 | 2.2× slower |
| typed | per doc | 51.2 | 3.6× slower | 47.0 | 3.4× slower | 100.0 | 2.4× faster | 14.6 | 4.4× slower | 198.5 | 1.36× slower | 108.8 | 1.32× slower |
| write minimised | corpus | 89.7 | 6.9× slower | 605.4 | 1.32× slower | 662.6 | 4.2× faster |  |  | 473.6 | 1.16× faster | 319.0 | 1.05× faster |
| write minimised | per doc | 107.1 | 4.6× slower | 651.2 | ≈ equal | 531.6 | 4.7× faster |  |  | 422.5 | ≈ equal | 449.8 | 1.09× faster |
| write compact | per doc | 123.3 | 4.5× slower | 719.7 | 1.07× slower | 576.9 | 4.4× faster |  |  | 447.8 | 1.11× slower | 479.7 | ≈ equal |
| write canonical | corpus |  |  |  |  |  |  | 185.3 | 1.36× faster |  |  |  |  |
| write canonical | per doc |  |  |  |  |  |  | 185.5 | 2.4× faster | 365.0 | 1.20× slower |  |  |

### TypeScript

AMD EPYC-Milan Processor (4 cores, 15 GB), linux 6.8.0-155-generic x64, node 26.13.1, GC between tasks: yes. tinybench 6.2.3, 2000 ms per task after 500 ms warm-up.
JSON.parse → JSON.stringify changed the text of 0 documents (numbers a JS number can't hold exactly).

| Task | Input | Implementation | MB/s | µs / doc | ops/s | mean ms | p75 ms | p99 ms | vs JSON |
|---|---|---|---:|---:|---:|---:|---:|---:|---|
| parse | corpus | JSON.parse | 217.0 | 1.82 | 2311.0 | 0.434 | 0.436 | 0.543 | baseline |
| parse | corpus | haus parseAll | 81.1 | 4.30 | 989.9 | 1.028 | 0.992 | 1.816 | 2.4× slower |
| parse | per doc | JSON.parse | 209.4 | 1.88 | 2236.6 | 0.449 | 0.450 | 0.645 | baseline |
| parse | per doc | haus parse | 79.4 | 4.36 | 970.8 | 1.043 | 1.017 | 1.649 | 2.3× slower |
| typed | corpus | JSON.parse + Zod | 38.6 | 10.20 | 412.8 | 2.439 | 2.420 | 3.312 | 5.6× slower |
| typed | corpus | JSON.parse + Ajv | 96.6 | 4.08 | 1030.5 | 0.975 | 0.969 | 1.462 | 2.2× slower |
| typed | corpus | JSON.parse + TypeBox | 80.3 | 4.91 | 858.1 | 1.174 | 1.157 | 1.736 | 2.7× slower |
| typed | corpus | haus parseAll + decode | 41.6 | 8.38 | 508.6 | 2.002 | 1.935 | 3.412 | 4.6× slower |
| typed | per doc | JSON.parse + Zod | 38.0 | 10.35 | 408.2 | 2.475 | 2.419 | 3.981 | 5.5× slower |
| typed | per doc | JSON.parse + Ajv | 89.1 | 4.42 | 952.0 | 1.056 | 1.045 | 1.664 | 2.4× slower |
| typed | per doc | JSON.parse + TypeBox | 75.6 | 5.20 | 807.9 | 1.244 | 1.228 | 1.563 | 2.8× slower |
| typed | per doc | haus parse + decode (h.parse) | 51.2 | 6.77 | 772.5 | 1.617 | 1.247 | 10.783 | 3.6× slower |
| write | corpus | JSON.stringify | 701.7 | 0.56 | 7495.6 | 0.134 | 0.134 | 0.169 | baseline |
| write | corpus | fast-json-stringify | 73.8 | 5.34 | 794.7 | 1.275 | 1.242 | 2.205 | 9.5× slower |
| write | corpus | haus format minimised | 89.7 | 3.89 | 1094.8 | 0.929 | 0.902 | 1.746 | 6.9× slower |
| write | corpus | haus h.stringify minimised (typed) | 116.8 | 2.98 | 1428.7 | 0.713 | 0.693 | 1.317 | 5.3× slower |
| write | per doc | JSON.stringify | 559.0 | 0.70 | 5968.0 | 0.168 | 0.169 | 0.202 | baseline |
| write | per doc | fast-json-stringify | 74.2 | 5.30 | 796.2 | 1.266 | 1.245 | 2.138 | 7.5× slower |
| write | per doc | haus stringify minimised | 107.1 | 3.24 | 1312.8 | 0.774 | 0.751 | 1.291 | 4.6× slower |
| write | per doc | haus h.stringify minimised (typed) | 119.7 | 2.89 | 1469.0 | 0.691 | 0.672 | 1.158 | 4.1× slower |
| write | per doc | haus stringify compact | 123.3 | 3.20 | 1320.0 | 0.764 | 0.753 | 1.129 | 4.5× slower |

haus typed against JSON with the same schema (TypeScript): the validators and the writer are built from the JSON Schema convert derives from the haus schema (`corpus/<source>.schema.json`). Before timing, every validator accepted every document and rejected 5 mutated (type), 5 mutated (missing), 0 mutated (enum), 0 mutated (format); the typed haus write writes other text than the document (members in the schema's order, members it doesn't list dropped) for 205 documents, fast-json-stringify writes other text than JSON.stringify for 229. zod 4.6.7, ajv 8.20.0, ajv-formats 3.0.1, typebox 1.4.4, fast-json-stringify 7.3.1.

| Task | Input | haus | JSON | JSON MB/s | haus MB/s | haus vs JSON |
|---|---|---|---|---:|---:|---:|
| typed (parse + check) | corpus | haus parseAll + decode | JSON.parse | 217.0 | 41.6 | 4.6× slower |
| typed (parse + check) | corpus | haus parseAll + decode | JSON.parse + Zod | 38.6 | 41.6 | 1.22× faster |
| typed (parse + check) | corpus | haus parseAll + decode | JSON.parse + Ajv | 96.6 | 41.6 | 2.1× slower |
| typed (parse + check) | corpus | haus parseAll + decode | JSON.parse + TypeBox | 80.3 | 41.6 | 1.71× slower |
| typed (parse + check) | per doc | haus parse + decode (h.parse) | JSON.parse | 209.4 | 51.2 | 3.6× slower |
| typed (parse + check) | per doc | haus parse + decode (h.parse) | JSON.parse + Zod | 38.0 | 51.2 | 1.53× faster |
| typed (parse + check) | per doc | haus parse + decode (h.parse) | JSON.parse + Ajv | 89.1 | 51.2 | 1.53× slower |
| typed (parse + check) | per doc | haus parse + decode (h.parse) | JSON.parse + TypeBox | 75.6 | 51.2 | 1.30× slower |
| typed write | corpus | haus h.stringify minimised (typed) | JSON.stringify | 701.7 | 116.8 | 5.3× slower |
| typed write | corpus | haus h.stringify minimised (typed) | fast-json-stringify | 73.8 | 116.8 | 1.79× faster |
| typed write | per doc | haus h.stringify minimised (typed) | JSON.stringify | 559.0 | 119.7 | 4.1× slower |
| typed write | per doc | haus h.stringify minimised (typed) | fast-json-stringify | 74.2 | 119.7 | 1.83× faster |

### Rust

AMD EPYC-Milan Processor (4 cores, 15 GB), linux 6.8.0-155-generic x64, rustc 1.99.0 (b940084d7 2026-09-28). criterion 0.8.2, 3000 ms per task after 1000 ms warm-up.
p75 and p99 are over criterion's samples (each the mean of a batch of calls). serde_json's `Value` wrote 0 documents back as another document (numbers in another spelling; it also sorts members, which isn't counted).

| Task | Input | Implementation | MB/s | µs / doc | ops/s | mean ms | p75 ms | p99 ms | vs JSON |
|---|---|---|---:|---:|---:|---:|---:|---:|---|
| parse | corpus | serde_json::from_str (Value) | 126.4 | 3.12 | 1341.3 | 0.746 | 0.751 | 0.761 | baseline |
| parse | corpus | haus::parse | 101.2 | 3.44 | 1214.7 | 0.823 | 0.825 | 0.839 | 1.10× slower |
| parse | per doc | serde_json::from_str (Value) | 178.7 | 2.20 | 1901.2 | 0.526 | 0.528 | 0.539 | baseline |
| parse | per doc | haus::parse | 125.1 | 2.77 | 1509.1 | 0.663 | 0.665 | 0.668 | 1.26× slower |
| typed | corpus | haus::parse + Schema::decode | 47.4 | 7.35 | 569.3 | 1.757 | 1.761 | 1.808 | 2.4× slower |
| typed | per doc | haus::parse + Schema::decode | 47.0 | 7.38 | 567.2 | 1.763 | 1.770 | 1.781 | 3.4× slower |
| write | corpus | serde_json::to_string | 901.2 | 0.44 | 9561.9 | 0.105 | 0.105 | 0.106 | baseline |
| write | corpus | haus::to_string_minimised (stream) | 605.4 | 0.58 | 7264.0 | 0.138 | 0.138 | 0.142 | 1.32× slower |
| write | per doc | serde_json::to_string | 770.4 | 0.51 | 8195.6 | 0.122 | 0.121 | 0.160 | baseline |
| write | per doc | haus::to_string_minimised | 651.2 | 0.53 | 7857.8 | 0.127 | 0.128 | 0.129 | ≈ equal |
| write | per doc | haus::to_string (compact) | 719.7 | 0.55 | 7633.6 | 0.131 | 0.132 | 0.134 | 1.07× slower |

### Go

AMD EPYC-Milan Processor (4 cores, 15 GB), linux 6.8.0-155-generic x64, go1.27.4, GC between tasks: yes. testing.Benchmark (b.Loop), 3000 ms per task after 1000 ms warm-up.
p75 and p99 are over the samples (each the mean of one testing.Benchmark run); allocations are testing's (-benchmem). encoding/json through `any` wrote 0 documents back as another document (numbers as float64; it also sorts members, which isn't counted).

| Task | Input | Implementation | MB/s | µs / doc | ops/s | mean ms | p75 ms | p99 ms | allocs / doc | KB allocated / doc | vs JSON |
|---|---|---|---:|---:|---:|---:|---:|---:|---:|---:|---|
| parse | corpus | encoding/json Unmarshal into any | 50.6 | 7.79 | 537.0 | 1.862 | 1.883 | 1.906 | 86 | 4.0 | baseline |
| parse | corpus | goccy/go-json Unmarshal into any | 135.1 | 2.92 | 1433.5 | 0.698 | 0.707 | 0.719 | 65 | 3.6 | 2.7× faster |
| parse | corpus | haus.ParseAll | 171.1 | 2.04 | 2052.9 | 0.487 | 0.491 | 0.497 | 36 | 1.8 | 3.8× faster |
| parse | per doc | encoding/json Unmarshal into any | 47.4 | 8.29 | 504.6 | 1.982 | 1.990 | 2.033 | 87 | 4.0 | baseline |
| parse | per doc | goccy/go-json Unmarshal into any | 134.5 | 2.92 | 1430.7 | 0.699 | 0.710 | 0.733 | 66 | 3.5 | 2.8× faster |
| parse | per doc | haus.Parse | 145.3 | 2.39 | 1752.8 | 0.571 | 0.574 | 0.585 | 38 | 1.8 | 3.5× faster |
| typed | corpus | haus.ParseAll + Type.Decode | 115.7 | 3.01 | 1388.0 | 0.720 | 0.730 | 0.733 | 38 | 2.0 | 2.6× faster |
| typed | per doc | encoding/json Unmarshal into the Go types | 54.8 | 7.18 | 583.0 | 1.715 | 1.720 | 1.756 | 27 | 1.9 | 1.16× faster |
| typed | per doc | goccy/go-json Unmarshal into the Go types | 115.0 | 3.42 | 1223.1 | 0.818 | 0.831 | 0.835 | 32 | 3.3 | 2.4× faster |
| typed | per doc | haus Type.Parse (haus.Parse + Type.Decode) | 100.0 | 3.47 | 1206.9 | 0.829 | 0.836 | 0.851 | 40 | 1.9 | 2.4× faster |
| write | corpus | encoding/json Marshal of any | 180.8 | 2.19 | 1912.5 | 0.523 | 0.527 | 0.545 | 1 | 0.4 | baseline |
| write | corpus | goccy/go-json Marshal of any | 234.8 | 1.68 | 2483.6 | 0.403 | 0.407 | 0.418 | 0 | 0.4 | 1.30× faster |
| write | corpus | haus.FormatValues (minimised, a stream) | 662.6 | 0.53 | 7950.3 | 0.126 | 0.127 | 0.129 | 0 | 0.4 | 4.2× faster |
| write | per doc | encoding/json Marshal of any | 129.4 | 3.05 | 1371.9 | 0.729 | 0.734 | 0.741 | 12 | 0.6 | baseline |
| write | per doc | goccy/go-json Marshal of any | 217.0 | 1.82 | 2301.6 | 0.434 | 0.436 | 0.448 | 1 | 0.4 | 1.68× faster |
| write | per doc | encoding/json Marshal of the Go types | 110.1 | 3.58 | 1169.0 | 0.855 | 0.856 | 0.891 | 7 | 0.9 | 1.17× slower |
| write | per doc | goccy/go-json Marshal of the Go types | 142.2 | 2.77 | 1509.8 | 0.662 | 0.669 | 0.689 | 2 | 0.8 | 1.10× faster |
| write | per doc | haus.FormatValue (minimised) | 531.6 | 0.65 | 6396.9 | 0.156 | 0.159 | 0.162 | 1 | 0.4 | 4.7× faster |
| write | per doc | haus.FormatValue (compact) | 576.9 | 0.69 | 6103.5 | 0.164 | 0.165 | 0.167 | 1 | 0.4 | 4.4× faster |
| write | per doc | haus Type.Format minimised (typed: Type.Encode + FormatValue in one pass) | 223.0 | 1.56 | 2686.4 | 0.372 | 0.374 | 0.377 | 3 | 0.5 | 1.96× faster |

haus typed against JSON with the same schema (Go): the Go types (decoded and encoded by encoding/json and by goccy/go-json) are generated from the JSON Schema convert derives from the haus schema (`corpus/<source>.schema.json`). Before timing, every baseline accepted every document and rejected 0 of 0 mutated (enum), 0 of 0 mutated (format), 5 of 5 mutated (missing), 5 of 5 mutated (type); the typed haus write writes other text than the document (members in the schema's order, members it doesn't list dropped) for 4 documents, encoding/json's write of the Go types other text than the document for 230; the typed JSON round trip (decode into the Go types, encode) gives the members the schema lists with the same values, but encoding/json rounds numbers in 0, respells date-times in 0 and drops optional members that are null in 0 documents; goccy/go-json rounds numbers in 0, respells date-times in 0 and drops optional members that are null in 0 documents. encoding/json go1.27.4, goccy/go-json v0.12.0.

| Task | Input | haus | JSON | JSON MB/s | haus MB/s | haus vs JSON |
|---|---|---|---|---:|---:|---|
| typed (parse + check) | corpus | haus.ParseAll + Type.Decode | encoding/json Unmarshal into any | 50.6 | 115.7 | 2.6× faster |
| typed (parse + check) | corpus | haus.ParseAll + Type.Decode | goccy/go-json Unmarshal into any | 135.1 | 115.7 | ≈ equal |
| typed (parse + check) | per doc | haus Type.Parse (haus.Parse + Type.Decode) | encoding/json Unmarshal into any | 47.4 | 100.0 | 2.4× faster |
| typed (parse + check) | per doc | haus Type.Parse (haus.Parse + Type.Decode) | goccy/go-json Unmarshal into any | 134.5 | 100.0 | 1.19× slower |
| typed (parse + check) | per doc | haus Type.Parse (haus.Parse + Type.Decode) | encoding/json Unmarshal into the Go types | 54.8 | 100.0 | 2.1× faster |
| typed (parse + check) | per doc | haus Type.Parse (haus.Parse + Type.Decode) | goccy/go-json Unmarshal into the Go types | 115.0 | 100.0 | ≈ equal |

### Python

AMD EPYC-Milan Processor (4 cores, 15 GB), linux 6.8.0-155-generic x64, CPython 3.14.10, GC between tasks: yes. time.perf_counter_ns (equal batches), 3000 ms per task after 500 ms warm-up.
p75 and p99 are over the samples (each the mean of a batch of calls). The Python binding has no compact or minimised writer yet: haus's write is `haus.canonical` (minimised, keys sorted). json.loads → json.dumps wrote 0 documents back as another document (numbers as float).

| Task | Input | Implementation | MB/s | µs / doc | ops/s | mean ms | p75 ms | p99 ms | vs JSON |
|---|---|---|---:|---:|---:|---:|---:|---:|---|
| parse | corpus | json.loads | 97.6 | 4.04 | 1035.5 | 0.966 | 1.000 | 1.018 | baseline |
| parse | corpus | orjson.loads | 138.1 | 2.86 | 1465.3 | 0.682 | 0.676 | 0.917 | 1.42× faster |
| parse | corpus | haus.parse_all | 46.1 | 7.57 | 553.1 | 1.808 | 2.085 | 2.256 | 1.87× slower |
| parse | per doc | json.loads | 73.5 | 5.35 | 781.4 | 1.280 | 1.459 | 1.585 | baseline |
| parse | per doc | orjson.loads | 147.5 | 2.67 | 1568.6 | 0.638 | 0.645 | 0.674 | 2.0× faster |
| parse | per doc | haus.parse | 35.0 | 9.90 | 422.7 | 2.365 | 2.345 | 3.010 | 1.85× slower |
| typed | corpus | haus.parse_all + SchemaType.decode | 14.6 | 23.96 | 174.6 | 5.728 | 6.295 | 6.736 | 5.9× slower |
| typed | per doc | SchemaType.parse | 14.6 | 23.79 | 175.9 | 5.686 | 5.468 | 6.870 | 4.4× slower |
| typed | per doc | pydantic TypeAdapter.validate_json (strict) | 27.3 | 14.39 | 290.8 | 3.439 | 3.711 | 4.160 | 2.7× slower |
| typed | per doc | msgspec.json.Decoder(type).decode | 143.7 | 2.74 | 1528.3 | 0.654 | 0.747 | 0.767 | 1.96× faster |
| write | corpus | json.dumps | 154.0 | 2.56 | 1633.7 | 0.612 | 0.614 | 0.614 | baseline |
| write | corpus | orjson.dumps | 1176.1 | 0.34 | 12479.0 | 0.080 | 0.080 | 0.081 | 7.6× faster |
| write | corpus | haus.canonical (each, a stream) | 185.3 | 1.88 | 2222.8 | 0.450 | 0.451 | 0.455 | 1.36× faster |
| write | per doc | json.dumps | 88.4 | 4.45 | 940.1 | 1.064 | 1.076 | 1.083 | baseline |
| write | per doc | orjson.dumps | 852.7 | 0.46 | 9070.3 | 0.110 | 0.112 | 0.112 | 9.6× faster |
| write | per doc | haus.canonical | 185.5 | 1.87 | 2238.9 | 0.447 | 0.448 | 0.449 | 2.4× faster |
| write | per doc | SchemaType.canonical (typed) | 11.2 | 30.94 | 135.2 | 7.395 | 7.450 | 7.478 | 7.0× slower |
| write | per doc | pydantic TypeAdapter.dump_json (typed) | 51.3 | 7.66 | 546.2 | 1.831 | 1.842 | 1.850 | 1.72× slower |
| write | per doc | msgspec.json.Encoder.encode (typed) | 660.7 | 0.59 | 7036.7 | 0.142 | 0.143 | 0.143 | 7.5× faster |

haus typed against JSON with the same schema (Python): the validators and the writer are built from the JSON Schema convert derives from the haus schema (`corpus/<source>.schema.json`). Before timing, every validator accepted every document and rejected 5 mutated (type), 5 mutated (missing); the typed haus write writes other text than the document (members in the schema's order, members it doesn't list dropped) for 4 documents, pydantic or msgspec writes other text than the document for 230. orjson 3.13.0, pydantic 2.14.3, msgspec 0.22.0.

| Task | Input | haus | JSON | JSON MB/s | haus MB/s | haus vs JSON |
|---|---|---|---|---:|---:|---:|
| typed (parse + check) | corpus | haus.parse_all + SchemaType.decode | json.loads | 97.6 | 14.6 | 5.9× slower |
| typed (parse + check) | corpus | haus.parse_all + SchemaType.decode | orjson.loads | 138.1 | 14.6 | 8.4× slower |
| typed (parse + check) | per doc | SchemaType.parse | json.loads | 73.5 | 14.6 | 4.4× slower |
| typed (parse + check) | per doc | SchemaType.parse | orjson.loads | 147.5 | 14.6 | 8.9× slower |
| typed (parse + check) | per doc | SchemaType.parse | pydantic TypeAdapter.validate_json (strict) | 27.3 | 14.6 | 1.65× slower |
| typed (parse + check) | per doc | SchemaType.parse | msgspec.json.Decoder(type).decode | 143.7 | 14.6 | 8.7× slower |
| typed write | per doc | SchemaType.canonical (typed) | json.dumps | 88.4 | 11.2 | 7.0× slower |
| typed write | per doc | SchemaType.canonical (typed) | orjson.dumps | 852.7 | 11.2 | 67.1× slower |
| typed write | per doc | SchemaType.canonical (typed) | pydantic TypeAdapter.dump_json (typed) | 51.3 | 11.2 | 4.0× slower |
| typed write | per doc | SchemaType.canonical (typed) | msgspec.json.Encoder.encode (typed) | 660.7 | 11.2 | 52.0× slower |

### JVM

AMD EPYC-Milan Processor (4 cores, 15 GB), linux 6.8.0-155-generic x64, java 25.0.5.1+2-LTS (OpenJDK 64-Bit Server VM, Eclipse Adoptium), GC between tasks: yes. JMH 1.37 (average time; 1 round, a fork per task and round), 3000 ms per task after 2000 ms warm-up.
p75 and p99 are over the samples (each the mean of one JMH iteration, of every round); bytes allocated are JMH's gc profiler's (gc.alloc.rate.norm), the number of allocations isn't counted. Jackson's `JsonNode` tree wrote 0 documents back as another document (floating-point numbers as double).

| Task | Input | Implementation | MB/s | µs / doc | ops/s | mean ms | p75 ms | p99 ms | KB allocated / doc | vs JSON |
|---|---|---|---:|---:|---:|---:|---:|---:|---:|---|
| parse | corpus | ObjectMapper.readTree (JsonNode) | 311.0 | 1.27 | 3299.5 | 0.303 | 0.315 | 0.345 | 3.3 | baseline |
| parse | corpus | Haus.parseAll | 311.5 | 1.12 | 3737.8 | 0.268 | 0.279 | 0.305 | 2.9 | 1.13× faster |
| parse | per doc | ObjectMapper.readTree (JsonNode) | 306.2 | 1.28 | 3257.6 | 0.307 | 0.301 | 0.344 | 4.3 | baseline |
| parse | per doc | Haus.parse | 328.3 | 1.06 | 3961.1 | 0.252 | 0.246 | 0.286 | 3.3 | 1.22× faster |
| typed | corpus | Haus.parseAll + SchemaType.decode | 191.7 | 1.82 | 2300.1 | 0.435 | 0.439 | 0.459 | 3.2 | 1.43× slower |
| typed | per doc | Haus.parse + SchemaType.decode | 198.5 | 1.75 | 2394.9 | 0.418 | 0.424 | 0.458 | 3.7 | 1.36× slower |
| write | corpus | ObjectMapper.writeValueAsString | 462.2 | 0.85 | 4904.5 | 0.204 | 0.206 | 0.212 | 1.3 | baseline |
| write | corpus | Haus.writeAll (minimised, a stream) | 473.6 | 0.74 | 5681.8 | 0.176 | 0.179 | 0.189 | 1.5 | 1.16× faster |
| write | per doc | ObjectMapper.writeValueAsString | 495.0 | 0.79 | 5265.3 | 0.190 | 0.191 | 0.196 | 1.1 | baseline |
| write | per doc | Haus.write (minimised) | 422.5 | 0.82 | 5084.1 | 0.197 | 0.200 | 0.213 | 1.7 | ≈ equal |
| write | per doc | Haus.write (compact) | 447.8 | 0.88 | 4737.8 | 0.211 | 0.217 | 0.235 | 1.9 | 1.11× slower |
| write | per doc | SchemaType.encode + Haus.write (minimised) (typed) | 249.3 | 1.39 | 3003.5 | 0.333 | 0.335 | 0.347 | 2.0 | 1.75× slower |
| write | per doc | ObjectMapper.writeValueAsString (members sorted) | 348.1 | 1.13 | 3702.7 | 0.270 | 0.278 | 0.301 | 2.7 | 1.42× slower |
| write | per doc | Haus.canonical | 365.0 | 0.95 | 4404.7 | 0.227 | 0.232 | 0.248 | 2.2 | 1.20× slower |

### Zig

unknown (4 cores, 0 GB), linux 6.8.0-155-generic x64, zig 0.17.1 (fast). own timer (std.Io awake clock): warm-up, then equal batches, 3000 ms per task after 1000 ms warm-up.
p75 and p99 are over the samples (each the mean of a batch of calls). gh-archive is not measured (personal data). std.json's `Value` wrote 0 documents back as another document (numbers as i64 or f64).

| Task | Input | Implementation | MB/s | µs / doc | ops/s | mean ms | p75 ms | p99 ms | vs JSON |
|---|---|---|---:|---:|---:|---:|---:|---:|---|
| parse | corpus | std.json.parseFromSlice (Value) | 84.5 | 4.66 | 896.9 | 1.115 | 1.121 | 1.126 | baseline |
| parse | corpus | haus.parseAll | 143.8 | 2.42 | 1725.7 | 0.579 | 0.581 | 0.587 | 1.92× faster |
| parse | per doc | std.json.parseFromSlice (Value) | 162.9 | 2.41 | 1733.3 | 0.577 | 0.579 | 0.585 | baseline |
| parse | per doc | haus.parse | 214.8 | 1.61 | 2591.7 | 0.386 | 0.387 | 0.388 | 1.50× faster |
| typed | corpus | haus.parseAll + decoding.decode | 33.5 | 10.39 | 402.5 | 2.484 | 2.491 | 2.515 | 2.2× slower |
| typed | per doc | decoding.decodeText (parse + decode) | 108.8 | 3.19 | 1313.4 | 0.761 | 0.763 | 0.766 | 1.32× slower |
| write | corpus | std.json.Stringify.valueAlloc | 343.2 | 1.15 | 3641.5 | 0.275 | 0.277 | 0.281 | baseline |
| write | corpus | haus.stringifyAll minimised (stream) | 319.0 | 1.09 | 3827.1 | 0.261 | 0.264 | 0.267 | 1.05× faster |
| write | per doc | std.json.Stringify.valueAlloc | 468.2 | 0.84 | 4981.0 | 0.201 | 0.202 | 0.203 | baseline |
| write | per doc | haus.stringify minimised | 449.8 | 0.77 | 5427.5 | 0.184 | 0.185 | 0.186 | 1.09× faster |
| write | per doc | haus.stringify compact | 479.7 | 0.82 | 5088.5 | 0.197 | 0.197 | 0.202 | ≈ equal |
| write | per doc | decoding.encode + haus.stringify minimised (typed) | 102.1 | 3.39 | 1233.8 | 0.810 | 0.813 | 0.825 | 4.0× slower |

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
| parse | corpus | 68.4 | 2.7× slower | 118.3 | 1.10× slower | 139.1 | 2.7× faster | 62.6 | 1.68× slower | 241.3 | 1.09× faster | 123.0 | 1.95× faster |
| parse | per doc | 67.1 | 2.7× slower | 112.4 | 1.29× slower | 139.8 | 2.7× faster | 59.5 | 1.44× slower | 240.7 | 1.14× faster | 166.5 | 2.9× faster |
| typed | corpus | 51.7 | 3.6× slower | 56.1 | 2.3× slower | 75.2 | 1.45× faster | 20.5 | 5.1× slower | 156.4 | 1.41× slower | 76.0 | 1.20× faster |
| typed | per doc | 72.0 | 2.5× slower | 54.1 | 2.7× slower | 92.7 | 1.76× faster | 21.4 | 4.0× slower | 160.5 | 1.31× slower | 47.3 | 1.23× slower |
| write minimised | corpus | 80.4 | 3.2× slower | 851.4 | 1.17× faster | 743.0 | 5.6× faster |  |  | 501.6 | 1.73× faster | 159.4 | 1.72× slower |
| write minimised | per doc | 146.9 | 1.65× slower | 886.4 | 1.34× faster | 703.4 | 5.5× faster |  |  | 429.1 | 1.31× faster | 182.7 | 1.84× slower |
| write compact | per doc | 162.6 | 1.64× slower | 985.0 | 1.35× faster | 722.7 | 5.2× faster |  |  | 455.6 | 1.27× faster | 197.2 | 1.88× slower |
| write canonical | corpus |  |  |  |  |  |  | 219.8 | 2.2× faster |  |  |  |  |
| write canonical | per doc |  |  |  |  |  |  | 232.4 | 2.4× faster | 204.6 | 1.60× slower |  |  |

### TypeScript

AMD EPYC-Milan Processor (4 cores, 15 GB), linux 6.8.0-155-generic x64, node 26.13.1, GC between tasks: yes. tinybench 6.2.3, 2000 ms per task after 500 ms warm-up.
JSON.parse → JSON.stringify changed the text of 0 documents (numbers a JS number can't hold exactly).

| Task | Input | Implementation | MB/s | µs / doc | ops/s | mean ms | p75 ms | p99 ms | vs JSON |
|---|---|---|---:|---:|---:|---:|---:|---:|---|
| parse | corpus | JSON.parse | 185.8 | 25.50 | 222.2 | 4.513 | 4.465 | 5.411 | baseline |
| parse | corpus | haus parseAll | 68.4 | 69.04 | 87.8 | 12.220 | 14.172 | 31.254 | 2.7× slower |
| parse | per doc | JSON.parse | 180.8 | 26.19 | 216.0 | 4.636 | 4.614 | 5.660 | baseline |
| parse | per doc | haus parse | 67.1 | 70.31 | 85.8 | 12.445 | 13.428 | 30.923 | 2.7× slower |
| typed | corpus | JSON.parse + Zod | 76.8 | 61.72 | 91.8 | 10.925 | 11.255 | 12.598 | 2.4× slower |
| typed | corpus | JSON.parse + Ajv | 161.3 | 29.37 | 192.8 | 5.199 | 5.138 | 6.029 | 1.15× slower |
| typed | corpus | JSON.parse + TypeBox | 173.1 | 27.37 | 207.1 | 4.844 | 4.777 | 5.713 | 1.07× slower |
| typed | corpus | haus parseAll + decode | 51.7 | 91.29 | 63.7 | 16.159 | 15.666 | 42.015 | 3.6× slower |
| typed | per doc | JSON.parse + Zod | 80.9 | 58.58 | 96.5 | 10.369 | 10.431 | 11.316 | 2.2× slower |
| typed | per doc | JSON.parse + Ajv | 159.0 | 29.79 | 190.2 | 5.273 | 5.235 | 6.554 | 1.14× slower |
| typed | per doc | JSON.parse + TypeBox | 169.9 | 27.88 | 202.8 | 4.934 | 4.932 | 5.179 | 1.06× slower |
| typed | per doc | haus parse + decode (h.parse) | 72.0 | 65.52 | 95.7 | 11.597 | 13.707 | 28.732 | 2.5× slower |
| write | corpus | JSON.stringify | 261.3 | 18.13 | 312.7 | 3.209 | 3.179 | 4.167 | baseline |
| write | corpus | fast-json-stringify | 123.6 | 38.32 | 165.1 | 6.783 | 8.795 | 13.683 | 2.1× slower |
| write | corpus | haus format minimised | 80.4 | 58.75 | 101.4 | 10.399 | 12.234 | 16.707 | 3.2× slower |
| write | corpus | haus h.stringify minimised (typed) | 40.5 | 116.63 | 51.6 | 20.644 | 22.801 | 42.902 | 6.4× slower |
| write | per doc | JSON.stringify | 243.8 | 19.43 | 291.1 | 3.439 | 3.441 | 3.666 | baseline |
| write | per doc | fast-json-stringify | 163.8 | 28.92 | 197.4 | 5.118 | 5.144 | 7.671 | 1.49× slower |
| write | per doc | haus stringify minimised | 146.9 | 32.12 | 176.9 | 5.686 | 5.714 | 7.474 | 1.65× slower |
| write | per doc | haus h.stringify minimised (typed) | 91.4 | 51.67 | 112.4 | 9.145 | 8.898 | 13.466 | 2.7× slower |
| write | per doc | haus stringify compact | 162.6 | 31.95 | 177.9 | 5.656 | 5.676 | 7.237 | 1.64× slower |

haus typed against JSON with the same schema (TypeScript): the validators and the writer are built from the JSON Schema convert derives from the haus schema (`corpus/<source>.schema.json`). Before timing, every validator accepted every document and rejected 5 mutated (type), 5 mutated (missing), 5 mutated (enum), 0 mutated (format); the typed haus write writes other text than the document (members in the schema's order, members it doesn't list dropped) for 177 documents, fast-json-stringify writes other text than JSON.stringify for 177. zod 4.6.7, ajv 8.20.0, ajv-formats 3.0.1, typebox 1.4.4, fast-json-stringify 7.3.1.

| Task | Input | haus | JSON | JSON MB/s | haus MB/s | haus vs JSON |
|---|---|---|---|---:|---:|---:|
| typed (parse + check) | corpus | haus parseAll + decode | JSON.parse | 185.8 | 51.7 | 3.6× slower |
| typed (parse + check) | corpus | haus parseAll + decode | JSON.parse + Zod | 76.8 | 51.7 | 1.48× slower |
| typed (parse + check) | corpus | haus parseAll + decode | JSON.parse + Ajv | 161.3 | 51.7 | 3.1× slower |
| typed (parse + check) | corpus | haus parseAll + decode | JSON.parse + TypeBox | 173.1 | 51.7 | 3.3× slower |
| typed (parse + check) | per doc | haus parse + decode (h.parse) | JSON.parse | 180.8 | 72.0 | 2.5× slower |
| typed (parse + check) | per doc | haus parse + decode (h.parse) | JSON.parse + Zod | 80.9 | 72.0 | 1.12× slower |
| typed (parse + check) | per doc | haus parse + decode (h.parse) | JSON.parse + Ajv | 159.0 | 72.0 | 2.2× slower |
| typed (parse + check) | per doc | haus parse + decode (h.parse) | JSON.parse + TypeBox | 169.9 | 72.0 | 2.4× slower |
| typed write | corpus | haus h.stringify minimised (typed) | JSON.stringify | 261.3 | 40.5 | 6.4× slower |
| typed write | corpus | haus h.stringify minimised (typed) | fast-json-stringify | 123.6 | 40.5 | 3.0× slower |
| typed write | per doc | haus h.stringify minimised (typed) | JSON.stringify | 243.8 | 91.4 | 2.7× slower |
| typed write | per doc | haus h.stringify minimised (typed) | fast-json-stringify | 163.8 | 91.4 | 1.79× slower |

### Rust

AMD EPYC-Milan Processor (4 cores, 15 GB), linux 6.8.0-155-generic x64, rustc 1.99.0 (b940084d7 2026-09-28). criterion 0.8.2, 3000 ms per task after 1000 ms warm-up.
p75 and p99 are over criterion's samples (each the mean of a batch of calls). serde_json's `Value` wrote 0 documents back as another document (numbers in another spelling; it also sorts members, which isn't counted).

| Task | Input | Implementation | MB/s | µs / doc | ops/s | mean ms | p75 ms | p99 ms | vs JSON |
|---|---|---|---:|---:|---:|---:|---:|---:|---|
| parse | corpus | serde_json::from_str (Value) | 130.3 | 36.37 | 155.3 | 6.438 | 6.464 | 6.504 | baseline |
| parse | corpus | haus::parse | 118.3 | 39.93 | 141.5 | 7.067 | 7.083 | 7.132 | 1.10× slower |
| parse | per doc | serde_json::from_str (Value) | 145.1 | 32.64 | 173.1 | 5.777 | 5.820 | 5.882 | baseline |
| parse | per doc | haus::parse | 112.4 | 42.01 | 134.5 | 7.436 | 7.454 | 7.486 | 1.29× slower |
| typed | corpus | haus::parse + Schema::decode | 56.1 | 84.16 | 67.1 | 14.896 | 14.938 | 14.976 | 2.3× slower |
| typed | per doc | haus::parse + Schema::decode | 54.1 | 87.23 | 64.8 | 15.440 | 15.475 | 15.661 | 2.7× slower |
| write | corpus | serde_json::to_string | 727.9 | 6.51 | 868.1 | 1.152 | 1.159 | 1.185 | baseline |
| write | corpus | haus::to_string_minimised (stream) | 851.4 | 5.55 | 1018.5 | 0.982 | 0.984 | 1.006 | 1.17× faster |
| write | per doc | serde_json::to_string | 666.1 | 7.11 | 794.5 | 1.259 | 1.264 | 1.271 | baseline |
| write | per doc | haus::to_string_minimised | 886.4 | 5.33 | 1060.9 | 0.943 | 0.948 | 0.962 | 1.34× faster |
| write | per doc | haus::to_string (compact) | 985.0 | 5.27 | 1071.4 | 0.933 | 0.940 | 0.966 | 1.35× faster |

### Go

AMD EPYC-Milan Processor (4 cores, 15 GB), linux 6.8.0-155-generic x64, go1.27.4, GC between tasks: yes. testing.Benchmark (b.Loop), 3000 ms per task after 1000 ms warm-up.
p75 and p99 are over the samples (each the mean of one testing.Benchmark run); allocations are testing's (-benchmem). encoding/json through `any` wrote 0 documents back as another document (numbers as float64; it also sorts members, which isn't counted).

| Task | Input | Implementation | MB/s | µs / doc | ops/s | mean ms | p75 ms | p99 ms | allocs / doc | KB allocated / doc | vs JSON |
|---|---|---|---:|---:|---:|---:|---:|---:|---:|---:|---|
| parse | corpus | encoding/json Unmarshal into any | 52.1 | 90.94 | 62.1 | 16.097 | 16.338 | 16.531 | 964 | 35.5 | baseline |
| parse | corpus | goccy/go-json Unmarshal into any | 231.0 | 20.51 | 275.5 | 3.630 | 3.681 | 3.802 | 664 | 20.3 | 4.4× faster |
| parse | corpus | haus.ParseAll | 139.1 | 33.96 | 166.4 | 6.011 | 6.067 | 6.200 | 443 | 33.6 | 2.7× faster |
| parse | per doc | encoding/json Unmarshal into any | 52.9 | 89.59 | 63.1 | 15.857 | 16.422 | 16.683 | 965 | 35.4 | baseline |
| parse | per doc | goccy/go-json Unmarshal into any | 231.8 | 20.44 | 276.4 | 3.617 | 3.667 | 3.700 | 665 | 20.2 | 4.4× faster |
| parse | per doc | haus.Parse | 139.8 | 33.78 | 167.3 | 5.978 | 6.057 | 6.238 | 445 | 33.9 | 2.7× faster |
| typed | corpus | haus.ParseAll + Type.Decode | 75.2 | 62.79 | 90.0 | 11.114 | 11.272 | 11.428 | 445 | 33.7 | 1.45× faster |
| typed | per doc | encoding/json Unmarshal into the Go types | 61.1 | 77.57 | 72.8 | 13.730 | 13.716 | 14.627 | 574 | 29.7 | 1.15× faster |
| typed | per doc | goccy/go-json Unmarshal into the Go types | 201.8 | 23.47 | 240.7 | 4.154 | 4.231 | 4.278 | 474 | 21.4 | 3.8× faster |
| typed | per doc | haus Type.Parse (haus.Parse + Type.Decode) | 92.7 | 50.95 | 110.9 | 9.018 | 9.114 | 9.328 | 447 | 34.0 | 1.76× faster |
| write | corpus | encoding/json Marshal of any | 132.3 | 35.83 | 157.7 | 6.342 | 6.352 | 6.535 | 1 | 5.4 | baseline |
| write | corpus | goccy/go-json Marshal of any | 196.6 | 24.11 | 234.3 | 4.268 | 4.275 | 4.356 | 0 | 4.9 | 1.49× faster |
| write | corpus | haus.FormatValues (minimised, a stream) | 743.0 | 6.36 | 888.9 | 1.125 | 1.135 | 1.194 | 0 | 4.8 | 5.6× faster |
| write | per doc | encoding/json Marshal of any | 127.6 | 37.15 | 152.1 | 6.576 | 6.614 | 6.711 | 12 | 6.0 | baseline |
| write | per doc | goccy/go-json Marshal of any | 194.4 | 24.38 | 231.7 | 4.316 | 4.322 | 4.347 | 1 | 5.0 | 1.52× faster |
| write | per doc | encoding/json Marshal of the Go types | 87.1 | 54.41 | 103.8 | 9.631 | 9.650 | 10.088 | 303 | 13.2 | 1.46× slower |
| write | per doc | goccy/go-json Marshal of the Go types | 194.7 | 24.35 | 232.0 | 4.310 | 4.324 | 4.380 | 2 | 6.4 | 1.53× faster |
| write | per doc | haus.FormatValue (minimised) | 703.4 | 6.71 | 841.7 | 1.188 | 1.200 | 1.257 | 1 | 5.0 | 5.5× faster |
| write | per doc | haus.FormatValue (compact) | 722.7 | 7.19 | 786.0 | 1.272 | 1.286 | 1.300 | 1 | 5.4 | 5.2× faster |
| write | per doc | haus Type.Format minimised (typed: Type.Encode + FormatValue in one pass) | 137.6 | 34.31 | 164.7 | 6.073 | 6.092 | 6.187 | 3 | 5.1 | 1.08× faster |

haus typed against JSON with the same schema (Go): the Go types (decoded and encoded by encoding/json and by goccy/go-json) are generated from the JSON Schema convert derives from the haus schema (`corpus/<source>.schema.json`). Before timing, every baseline accepted every document and rejected 0 of 5 mutated (enum), 0 of 0 mutated (format), 0 of 5 mutated (missing), 5 of 5 mutated (type); the typed haus write writes other text than the document (members in the schema's order, members it doesn't list dropped) for 0 documents, encoding/json's write of the Go types other text than the document for 177; the typed JSON round trip (decode into the Go types, encode) gives the members the schema lists with the same values, but encoding/json rounds numbers in 0, respells date-times in 0 and drops optional members that are null in 0 documents; goccy/go-json rounds numbers in 0, respells date-times in 0 and drops optional members that are null in 0 documents. encoding/json go1.27.4, goccy/go-json v0.12.0.

| Task | Input | haus | JSON | JSON MB/s | haus MB/s | haus vs JSON |
|---|---|---|---|---:|---:|---:|
| typed (parse + check) | corpus | haus.ParseAll + Type.Decode | encoding/json Unmarshal into any | 52.1 | 75.2 | 1.45× faster |
| typed (parse + check) | corpus | haus.ParseAll + Type.Decode | goccy/go-json Unmarshal into any | 231.0 | 75.2 | 3.1× slower |
| typed (parse + check) | per doc | haus Type.Parse (haus.Parse + Type.Decode) | encoding/json Unmarshal into any | 52.9 | 92.7 | 1.76× faster |
| typed (parse + check) | per doc | haus Type.Parse (haus.Parse + Type.Decode) | goccy/go-json Unmarshal into any | 231.8 | 92.7 | 2.5× slower |
| typed (parse + check) | per doc | haus Type.Parse (haus.Parse + Type.Decode) | encoding/json Unmarshal into the Go types | 61.1 | 92.7 | 1.52× faster |
| typed (parse + check) | per doc | haus Type.Parse (haus.Parse + Type.Decode) | goccy/go-json Unmarshal into the Go types | 201.8 | 92.7 | 2.2× slower |

### Python

AMD EPYC-Milan Processor (4 cores, 15 GB), linux 6.8.0-155-generic x64, CPython 3.14.10, GC between tasks: yes. time.perf_counter_ns (equal batches), 3000 ms per task after 500 ms warm-up.
p75 and p99 are over the samples (each the mean of a batch of calls). The Python binding has no compact or minimised writer yet: haus's write is `haus.canonical` (minimised, keys sorted). json.loads → json.dumps wrote 0 documents back as another document (numbers as float).

| Task | Input | Implementation | MB/s | µs / doc | ops/s | mean ms | p75 ms | p99 ms | vs JSON |
|---|---|---|---:|---:|---:|---:|---:|---:|---|
| parse | corpus | json.loads | 105.6 | 44.87 | 125.9 | 7.943 | 8.738 | 9.408 | baseline |
| parse | corpus | orjson.loads | 228.9 | 20.70 | 272.9 | 3.664 | 4.108 | 4.630 | 2.2× faster |
| parse | corpus | haus.parse_all | 62.6 | 75.45 | 74.9 | 13.354 | 13.605 | 13.886 | 1.68× slower |
| parse | per doc | json.loads | 86.3 | 54.91 | 102.9 | 9.719 | 9.788 | 9.864 | baseline |
| parse | per doc | orjson.loads | 152.3 | 31.10 | 181.6 | 5.505 | 5.909 | 6.274 | 1.77× faster |
| parse | per doc | haus.parse | 59.5 | 79.28 | 71.3 | 14.032 | 13.817 | 16.826 | 1.44× slower |
| typed | corpus | haus.parse_all + SchemaType.decode | 20.5 | 230.66 | 24.5 | 40.827 | 41.775 | 44.552 | 5.1× slower |
| typed | per doc | SchemaType.parse | 21.4 | 220.26 | 25.7 | 38.986 | 38.364 | 47.221 | 4.0× slower |
| typed | per doc | pydantic TypeAdapter.validate_json (strict) | 102.8 | 46.06 | 122.6 | 8.153 | 9.088 | 9.317 | 1.19× faster |
| typed | per doc | msgspec.json.Decoder(type).decode | 147.5 | 32.10 | 176.0 | 5.682 | 5.766 | 6.423 | 1.71× faster |
| write | corpus | json.dumps | 99.2 | 47.74 | 118.3 | 8.450 | 8.543 | 8.578 | baseline |
| write | corpus | orjson.dumps | 853.9 | 5.55 | 1018.3 | 0.982 | 0.991 | 0.995 | 8.6× faster |
| write | corpus | haus.canonical (each, a stream) | 219.8 | 21.49 | 262.9 | 3.804 | 3.898 | 3.942 | 2.2× faster |
| write | per doc | json.dumps | 95.2 | 49.75 | 113.6 | 8.806 | 8.832 | 8.961 | baseline |
| write | per doc | orjson.dumps | 832.8 | 5.69 | 993.4 | 1.007 | 1.016 | 1.019 | 8.7× faster |
| write | per doc | haus.canonical | 232.4 | 20.32 | 278.1 | 3.596 | 3.641 | 3.680 | 2.4× faster |
| write | per doc | SchemaType.canonical (typed) | 11.8 | 398.68 | 14.2 | 70.566 | 71.165 | 72.916 | 8.0× slower |
| write | per doc | pydantic TypeAdapter.dump_json (typed) | 220.4 | 21.49 | 262.9 | 3.804 | 3.807 | 3.835 | 2.3× faster |
| write | per doc | msgspec.json.Encoder.encode (typed) | 524.4 | 9.03 | 625.3 | 1.599 | 1.606 | 1.616 | 5.5× faster |

haus typed against JSON with the same schema (Python): the validators and the writer are built from the JSON Schema convert derives from the haus schema (`corpus/<source>.schema.json`). Before timing, every validator accepted every document and rejected 5 mutated (type), 5 mutated (missing), 5 mutated (enum); the typed haus write writes other text than the document (members in the schema's order, members it doesn't list dropped) for 0 documents, pydantic or msgspec writes other text than the document for 177. orjson 3.13.0, pydantic 2.14.3, msgspec 0.22.0.

| Task | Input | haus | JSON | JSON MB/s | haus MB/s | haus vs JSON |
|---|---|---|---|---:|---:|---:|
| typed (parse + check) | corpus | haus.parse_all + SchemaType.decode | json.loads | 105.6 | 20.5 | 5.1× slower |
| typed (parse + check) | corpus | haus.parse_all + SchemaType.decode | orjson.loads | 228.9 | 20.5 | 11.1× slower |
| typed (parse + check) | per doc | SchemaType.parse | json.loads | 86.3 | 21.4 | 4.0× slower |
| typed (parse + check) | per doc | SchemaType.parse | orjson.loads | 152.3 | 21.4 | 7.1× slower |
| typed (parse + check) | per doc | SchemaType.parse | pydantic TypeAdapter.validate_json (strict) | 102.8 | 21.4 | 4.8× slower |
| typed (parse + check) | per doc | SchemaType.parse | msgspec.json.Decoder(type).decode | 147.5 | 21.4 | 6.9× slower |
| typed write | per doc | SchemaType.canonical (typed) | json.dumps | 95.2 | 11.8 | 8.0× slower |
| typed write | per doc | SchemaType.canonical (typed) | orjson.dumps | 832.8 | 11.8 | 70.1× slower |
| typed write | per doc | SchemaType.canonical (typed) | pydantic TypeAdapter.dump_json (typed) | 220.4 | 11.8 | 18.6× slower |
| typed write | per doc | SchemaType.canonical (typed) | msgspec.json.Encoder.encode (typed) | 524.4 | 11.8 | 44.1× slower |

### JVM

AMD EPYC-Milan Processor (4 cores, 15 GB), linux 6.8.0-155-generic x64, java 25.0.5.1+2-LTS (OpenJDK 64-Bit Server VM, Eclipse Adoptium), GC between tasks: yes. JMH 1.37 (average time; 1 round, a fork per task and round), 3000 ms per task after 2000 ms warm-up.
p75 and p99 are over the samples (each the mean of one JMH iteration, of every round); bytes allocated are JMH's gc profiler's (gc.alloc.rate.norm), the number of allocations isn't counted. Jackson's `JsonNode` tree wrote 1 documents back as another document (floating-point numbers as double).

| Task | Input | Implementation | MB/s | µs / doc | ops/s | mean ms | p75 ms | p99 ms | KB allocated / doc | vs JSON |
|---|---|---|---:|---:|---:|---:|---:|---:|---:|---|
| parse | corpus | ObjectMapper.readTree (JsonNode) | 221.8 | 21.36 | 264.5 | 3.780 | 3.837 | 3.970 | 40.5 | baseline |
| parse | corpus | Haus.parseAll | 241.3 | 19.57 | 288.6 | 3.464 | 3.537 | 3.795 | 45.9 | 1.09× faster |
| parse | per doc | ObjectMapper.readTree (JsonNode) | 211.3 | 22.42 | 252.0 | 3.968 | 4.031 | 4.233 | 41.4 | baseline |
| parse | per doc | Haus.parse | 240.7 | 19.61 | 288.1 | 3.471 | 3.568 | 3.864 | 50.6 | 1.14× faster |
| typed | corpus | Haus.parseAll + SchemaType.decode | 156.4 | 30.19 | 187.1 | 5.344 | 5.296 | 6.015 | 83.0 | 1.41× slower |
| typed | per doc | Haus.parse + SchemaType.decode | 160.5 | 29.41 | 192.1 | 5.206 | 5.079 | 5.861 | 87.7 | 1.31× slower |
| write | corpus | ObjectMapper.writeValueAsString | 290.4 | 16.31 | 346.3 | 2.888 | 3.054 | 3.113 | 42.8 | baseline |
| write | corpus | Haus.writeAll (minimised, a stream) | 501.6 | 9.42 | 600.0 | 1.667 | 1.674 | 1.679 | 35.0 | 1.73× faster |
| write | per doc | ObjectMapper.writeValueAsString | 327.9 | 14.44 | 391.2 | 2.556 | 2.581 | 2.675 | 25.8 | baseline |
| write | per doc | Haus.write (minimised) | 429.1 | 11.00 | 513.5 | 1.947 | 1.922 | 2.094 | 33.5 | 1.31× faster |
| write | per doc | Haus.write (compact) | 455.6 | 11.40 | 495.5 | 2.018 | 2.016 | 2.048 | 38.8 | 1.27× faster |
| write | per doc | SchemaType.encode + Haus.write (minimised) (typed) | 212.8 | 22.18 | 254.7 | 3.926 | 3.751 | 4.823 | 70.6 | 1.54× slower |
| write | per doc | ObjectMapper.writeValueAsString (members sorted) | 231.6 | 20.45 | 276.2 | 3.620 | 3.627 | 3.783 | 32.8 | 1.42× slower |
| write | per doc | Haus.canonical | 204.6 | 23.07 | 244.9 | 4.084 | 4.156 | 4.528 | 38.1 | 1.60× slower |

### Zig

unknown (4 cores, 0 GB), linux 6.8.0-155-generic x64, zig 0.17.1 (fast). own timer (std.Io awake clock): warm-up, then equal batches, 3000 ms per task after 1000 ms warm-up.
p75 and p99 are over the samples (each the mean of a batch of calls). gh-archive is not measured (personal data). std.json's `Value` wrote 0 documents back as another document (numbers as i64 or f64).

| Task | Input | Implementation | MB/s | µs / doc | ops/s | mean ms | p75 ms | p99 ms | vs JSON |
|---|---|---|---:|---:|---:|---:|---:|---:|---|
| parse | corpus | std.json.parseFromSlice (Value) | 63.3 | 74.85 | 75.5 | 13.248 | 13.279 | 13.345 | baseline |
| parse | corpus | haus.parseAll | 123.0 | 38.41 | 147.1 | 6.799 | 6.862 | 6.934 | 1.95× faster |
| parse | per doc | std.json.parseFromSlice (Value) | 58.4 | 81.14 | 69.6 | 14.361 | 14.426 | 14.510 | baseline |
| parse | per doc | haus.parse | 166.5 | 28.34 | 199.3 | 5.017 | 5.031 | 5.045 | 2.9× faster |
| typed | corpus | haus.parseAll + decoding.decode | 76.0 | 62.12 | 91.0 | 10.995 | 11.048 | 11.162 | 1.20× faster |
| typed | per doc | decoding.decodeText (parse + decode) | 47.3 | 99.72 | 56.7 | 17.651 | 17.746 | 17.863 | 1.23× slower |
| write | corpus | std.json.Stringify.valueAlloc | 274.7 | 17.24 | 327.6 | 3.052 | 3.059 | 3.104 | baseline |
| write | corpus | haus.stringifyAll minimised (stream) | 159.4 | 29.63 | 190.7 | 5.245 | 5.256 | 5.295 | 1.72× slower |
| write | per doc | std.json.Stringify.valueAlloc | 337.4 | 14.04 | 402.5 | 2.485 | 2.494 | 2.515 | baseline |
| write | per doc | haus.stringify minimised | 182.7 | 25.84 | 218.7 | 4.573 | 4.613 | 4.645 | 1.84× slower |
| write | per doc | haus.stringify compact | 197.2 | 26.33 | 214.6 | 4.661 | 4.707 | 4.744 | 1.88× slower |
| write | per doc | decoding.encode + haus.stringify minimised (typed) | 46.7 | 101.18 | 55.8 | 17.910 | 17.973 | 18.077 | 7.2× slower |

