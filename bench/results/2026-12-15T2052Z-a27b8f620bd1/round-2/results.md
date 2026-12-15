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

| Task | Input | TypeScript MB/s | TypeScript vs JSON | Python MB/s | Python vs JSON |
|---|---|---:|---:|---:|---|
| parse | corpus | 140.2 | 3.1× slower | 132.2 | 1.32× slower |
| parse | per doc | 145.9 | 3.6× slower | 110.4 | 1.86× slower |
| typed | corpus | 93.7 | 4.7× slower | 72.8 | 2.4× slower |
| typed | per doc | 137.2 | 3.8× slower | 97.0 | 2.1× slower |
| write minimised | corpus | 241.2 | 1.98× slower |  |  |
| write minimised | per doc | 329.3 | 2.9× slower |  |  |
| write compact | per doc | 345.4 | 2.9× slower |  |  |
| write canonical | corpus |  |  | 292.2 | ≈ equal |
| write canonical | per doc |  |  | 326.7 | 1.54× faster |

### TypeScript

AMD EPYC-Milan Processor (4 cores, 15 GB), linux 6.8.0-155-generic x64, node 26.13.1, GC between tasks: yes. tinybench 6.2.3, 2000 ms per task after 500 ms warm-up.
JSON.parse → JSON.stringify changed the text of 6 documents (numbers a JS number can't hold exactly).

| Task | Input | Implementation | MB/s | µs / doc | ops/s | mean ms | p75 ms | p99 ms | vs JSON |
|---|---|---|---:|---:|---:|---:|---:|---:|---|
| parse | corpus | JSON.parse | 449.7 | 3.40 | 555.0 | 1.810 | 1.796 | 2.393 | baseline |
| parse | corpus | haus parseAll | 140.2 | 10.63 | 187.5 | 5.653 | 5.121 | 13.437 | 3.1× slower |
| parse | per doc | JSON.parse | 537.1 | 2.85 | 663.1 | 1.514 | 1.501 | 2.009 | baseline |
| parse | per doc | haus parse | 145.9 | 10.20 | 193.9 | 5.425 | 5.038 | 10.981 | 3.6× slower |
| typed | corpus | JSON.parse + Zod | 151.7 | 10.08 | 190.0 | 5.364 | 5.556 | 8.233 | 3.0× slower |
| typed | corpus | JSON.parse + Ajv | 262.2 | 5.83 | 332.7 | 3.104 | 3.429 | 4.816 | 1.72× slower |
| typed | corpus | JSON.parse + TypeBox | 243.6 | 6.28 | 307.0 | 3.341 | 3.562 | 6.053 | 1.85× slower |
| typed | corpus | haus parseAll + decode | 93.7 | 15.91 | 124.7 | 8.462 | 9.079 | 19.200 | 4.7× slower |
| typed | per doc | JSON.parse + Zod | 179.5 | 8.52 | 226.3 | 4.530 | 4.384 | 10.831 | 3.0× slower |
| typed | per doc | JSON.parse + Ajv | 321.6 | 4.75 | 397.1 | 2.529 | 2.507 | 3.252 | 1.67× slower |
| typed | per doc | JSON.parse + TypeBox | 273.6 | 5.59 | 337.8 | 2.972 | 2.945 | 3.678 | 1.96× slower |
| typed | per doc | haus parse + decode (h.parse) | 137.2 | 10.84 | 187.7 | 5.768 | 5.063 | 11.783 | 3.8× slower |
| write | corpus | JSON.stringify | 491.5 | 3.11 | 609.3 | 1.656 | 1.625 | 2.463 | baseline |
| write | corpus | fast-json-stringify | 234.9 | 6.27 | 322.7 | 3.333 | 3.743 | 6.736 | 2.0× slower |
| write | corpus | haus format minimised | 241.2 | 6.18 | 312.1 | 3.286 | 3.129 | 4.617 | 1.98× slower |
| write | corpus | haus h.stringify minimised (typed) | 223.2 | 6.43 | 309.4 | 3.419 | 3.052 | 6.182 | 2.1× slower |
| write | per doc | JSON.stringify | 996.6 | 1.53 | 1243.4 | 0.816 | 0.845 | 1.545 | baseline |
| write | per doc | fast-json-stringify | 345.9 | 4.25 | 445.5 | 2.262 | 2.232 | 3.338 | 2.8× slower |
| write | per doc | haus stringify minimised | 329.3 | 4.52 | 420.0 | 2.404 | 2.405 | 2.817 | 2.9× slower |
| write | per doc | haus h.stringify minimised (typed) | 243.2 | 5.89 | 323.6 | 3.133 | 3.076 | 4.671 | 3.8× slower |
| write | per doc | haus stringify compact | 345.4 | 4.51 | 422.1 | 2.399 | 2.346 | 2.915 | 2.9× slower |

haus typed against JSON with the same schema (TypeScript): the validators and the writer are built from the JSON Schema convert derives from the haus schema (`corpus/<source>.schema.json`). Before timing, every validator accepted every document and rejected 5 mutated (type), 5 mutated (missing), 5 mutated (enum), 5 mutated (format); the typed haus write writes other text than the document (members in the schema's order, members it doesn't list dropped) for 176 documents, fast-json-stringify writes other text than JSON.stringify for 246. zod 4.6.7, ajv 8.20.0, ajv-formats 3.0.1, typebox 1.4.4, fast-json-stringify 7.3.1.

| Task | Input | haus | JSON | JSON MB/s | haus MB/s | haus vs JSON |
|---|---|---|---|---:|---:|---|
| typed (parse + check) | corpus | haus parseAll + decode | JSON.parse | 449.7 | 93.7 | 4.7× slower |
| typed (parse + check) | corpus | haus parseAll + decode | JSON.parse + Zod | 151.7 | 93.7 | 1.58× slower |
| typed (parse + check) | corpus | haus parseAll + decode | JSON.parse + Ajv | 262.2 | 93.7 | 2.7× slower |
| typed (parse + check) | corpus | haus parseAll + decode | JSON.parse + TypeBox | 243.6 | 93.7 | 2.5× slower |
| typed (parse + check) | per doc | haus parse + decode (h.parse) | JSON.parse | 537.1 | 137.2 | 3.8× slower |
| typed (parse + check) | per doc | haus parse + decode (h.parse) | JSON.parse + Zod | 179.5 | 137.2 | 1.27× slower |
| typed (parse + check) | per doc | haus parse + decode (h.parse) | JSON.parse + Ajv | 321.6 | 137.2 | 2.3× slower |
| typed (parse + check) | per doc | haus parse + decode (h.parse) | JSON.parse + TypeBox | 273.6 | 137.2 | 1.94× slower |
| typed write | corpus | haus h.stringify minimised (typed) | JSON.stringify | 491.5 | 223.2 | 2.1× slower |
| typed write | corpus | haus h.stringify minimised (typed) | fast-json-stringify | 234.9 | 223.2 | ≈ equal |
| typed write | per doc | haus h.stringify minimised (typed) | JSON.stringify | 996.6 | 243.2 | 3.8× slower |
| typed write | per doc | haus h.stringify minimised (typed) | fast-json-stringify | 345.9 | 243.2 | 1.39× slower |

### Python

AMD EPYC-Milan Processor (4 cores, 15 GB), linux 6.8.0-155-generic x64, CPython 3.14.10, GC between tasks: yes. time.perf_counter_ns (equal batches), 3000 ms per task after 500 ms warm-up.
p75 and p99 are over the samples (each the mean of a batch of calls). The Python binding has no compact or minimised writer yet: haus's write is `haus.canonical` (minimised, keys sorted). json.loads → json.dumps wrote 0 documents back as another document (numbers as float).

| Task | Input | Implementation | MB/s | µs / doc | ops/s | mean ms | p75 ms | p99 ms | vs JSON |
|---|---|---|---:|---:|---:|---:|---:|---:|---|
| parse | corpus | json.loads | 179.3 | 8.53 | 220.3 | 4.539 | 4.462 | 5.610 | baseline |
| parse | corpus | orjson.loads | 377.5 | 4.05 | 463.9 | 2.156 | 2.491 | 2.686 | 2.1× faster |
| parse | corpus | haus.parse_all | 132.2 | 11.27 | 166.8 | 5.995 | 5.818 | 7.567 | 1.32× slower |
| parse | per doc | json.loads | 210.8 | 7.25 | 259.2 | 3.858 | 3.724 | 4.973 | baseline |
| parse | per doc | orjson.loads | 359.8 | 4.25 | 442.3 | 2.261 | 2.616 | 2.803 | 1.71× faster |
| parse | per doc | haus.parse | 110.4 | 13.48 | 139.4 | 7.172 | 8.305 | 8.734 | 1.86× slower |
| typed | corpus | haus.parse_all + SchemaType.decode | 72.8 | 20.46 | 91.9 | 10.885 | 10.513 | 14.314 | 2.4× slower |
| typed | per doc | SchemaType.parse | 97.0 | 15.34 | 122.5 | 8.163 | 7.818 | 10.235 | 2.1× slower |
| typed | per doc | pydantic TypeAdapter.validate_json (strict) | 155.0 | 9.87 | 190.5 | 5.249 | 6.202 | 6.424 | 1.36× slower |
| typed | per doc | msgspec.json.Decoder(type).decode | 446.7 | 3.42 | 549.3 | 1.821 | 1.680 | 2.461 | 2.1× faster |
| write | corpus | json.dumps | 293.5 | 5.21 | 360.7 | 2.773 | 2.786 | 2.791 | baseline |
| write | corpus | orjson.dumps | 2509.0 | 0.61 | 3083.0 | 0.324 | 0.325 | 0.343 | 8.5× faster |
| write | corpus | haus.canonical (each, a stream) | 292.2 | 5.10 | 368.7 | 2.712 | 2.717 | 2.913 | ≈ equal |
| write | per doc | json.dumps | 217.6 | 7.03 | 267.5 | 3.738 | 3.734 | 3.943 | baseline |
| write | per doc | orjson.dumps | 2120.1 | 0.72 | 2606.8 | 0.384 | 0.387 | 0.390 | 9.7× faster |
| write | per doc | haus.canonical | 326.7 | 4.55 | 412.7 | 2.423 | 2.425 | 2.452 | 1.54× faster |
| write | per doc | SchemaType.canonical (typed) | 39.5 | 36.30 | 51.8 | 19.312 | 19.389 | 19.830 | 5.2× slower |
| write | per doc | pydantic TypeAdapter.dump_json (typed) | 352.3 | 4.18 | 450.2 | 2.221 | 2.230 | 2.239 | 1.68× faster |
| write | per doc | msgspec.json.Encoder.encode (typed) | 1171.6 | 1.26 | 1497.3 | 0.668 | 0.668 | 0.672 | 5.6× faster |

haus typed against JSON with the same schema (Python): the validators and the writer are built from the JSON Schema convert derives from the haus schema (`corpus/<source>.schema.json`). Before timing, every validator accepted every document and rejected 5 mutated (type), 5 mutated (missing), 5 mutated (enum), 5 mutated (format); the typed haus write writes other text than the document (members in the schema's order, members it doesn't list dropped) for 35 documents, pydantic or msgspec writes other text than the document for 190. orjson 3.13.0, pydantic 2.14.3, msgspec 0.22.0.

| Task | Input | haus | JSON | JSON MB/s | haus MB/s | haus vs JSON |
|---|---|---|---|---:|---:|---:|
| typed (parse + check) | corpus | haus.parse_all + SchemaType.decode | json.loads | 179.3 | 72.8 | 2.4× slower |
| typed (parse + check) | corpus | haus.parse_all + SchemaType.decode | orjson.loads | 377.5 | 72.8 | 5.0× slower |
| typed (parse + check) | per doc | SchemaType.parse | json.loads | 210.8 | 97.0 | 2.1× slower |
| typed (parse + check) | per doc | SchemaType.parse | orjson.loads | 359.8 | 97.0 | 3.6× slower |
| typed (parse + check) | per doc | SchemaType.parse | pydantic TypeAdapter.validate_json (strict) | 155.0 | 97.0 | 1.56× slower |
| typed (parse + check) | per doc | SchemaType.parse | msgspec.json.Decoder(type).decode | 446.7 | 97.0 | 4.5× slower |
| typed write | per doc | SchemaType.canonical (typed) | json.dumps | 217.6 | 39.5 | 5.2× slower |
| typed write | per doc | SchemaType.canonical (typed) | orjson.dumps | 2120.1 | 39.5 | 50.3× slower |
| typed write | per doc | SchemaType.canonical (typed) | pydantic TypeAdapter.dump_json (typed) | 352.3 | 39.5 | 8.7× slower |
| typed write | per doc | SchemaType.canonical (typed) | msgspec.json.Encoder.encode (typed) | 1171.6 | 39.5 | 28.9× slower |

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

| Task | Input | TypeScript MB/s | TypeScript vs JSON | Python MB/s | Python vs JSON |
|---|---|---:|---:|---:|---:|
| parse | corpus | 84.9 | 2.5× slower | 50.9 | 1.93× slower |
| parse | per doc | 84.3 | 2.3× slower | 39.6 | 1.85× slower |
| typed | corpus | 44.0 | 4.8× slower | 28.1 | 3.5× slower |
| typed | per doc | 55.3 | 3.6× slower | 49.1 | 1.49× slower |
| write minimised | corpus | 131.2 | 5.2× slower |  |  |
| write minimised | per doc | 169.9 | 3.2× slower |  |  |
| write compact | per doc | 189.9 | 3.3× slower |  |  |
| write canonical | corpus |  |  | 203.1 | 1.37× faster |
| write canonical | per doc |  |  | 207.4 | 2.5× faster |

### TypeScript

AMD EPYC-Milan Processor (4 cores, 15 GB), linux 6.8.0-155-generic x64, node 26.13.1, GC between tasks: yes. tinybench 6.2.3, 2000 ms per task after 500 ms warm-up.
JSON.parse → JSON.stringify changed the text of 0 documents (numbers a JS number can't hold exactly).

| Task | Input | Implementation | MB/s | µs / doc | ops/s | mean ms | p75 ms | p99 ms | vs JSON |
|---|---|---|---:|---:|---:|---:|---:|---:|---|
| parse | corpus | JSON.parse | 236.6 | 1.67 | 2518.1 | 0.398 | 0.398 | 0.437 | baseline |
| parse | corpus | haus parseAll | 84.9 | 4.11 | 1035.4 | 0.982 | 0.952 | 1.663 | 2.5× slower |
| parse | per doc | JSON.parse | 223.2 | 1.76 | 2382.3 | 0.421 | 0.421 | 0.586 | baseline |
| parse | per doc | haus parse | 84.3 | 4.12 | 1027.3 | 0.984 | 0.965 | 1.290 | 2.3× slower |
| typed | corpus | JSON.parse + Zod | 43.0 | 9.17 | 458.2 | 2.192 | 2.213 | 2.679 | 5.5× slower |
| typed | corpus | JSON.parse + Ajv | 104.3 | 3.78 | 1109.5 | 0.904 | 0.903 | 1.200 | 2.3× slower |
| typed | corpus | JSON.parse + TypeBox | 87.3 | 4.52 | 930.9 | 1.080 | 1.072 | 1.504 | 2.7× slower |
| typed | corpus | haus parseAll + decode | 44.0 | 7.93 | 537.6 | 1.896 | 1.824 | 3.238 | 4.8× slower |
| typed | per doc | JSON.parse + Zod | 42.0 | 9.37 | 447.9 | 2.239 | 2.247 | 2.629 | 5.3× slower |
| typed | per doc | JSON.parse + Ajv | 95.5 | 4.12 | 1018.2 | 0.984 | 0.980 | 1.211 | 2.3× slower |
| typed | per doc | JSON.parse + TypeBox | 80.8 | 4.87 | 864.1 | 1.163 | 1.149 | 1.542 | 2.8× slower |
| typed | per doc | haus parse + decode (h.parse) | 55.3 | 6.27 | 836.0 | 1.498 | 1.155 | 10.184 | 3.6× slower |
| write | corpus | JSON.stringify | 767.5 | 0.51 | 8175.9 | 0.123 | 0.125 | 0.146 | baseline |
| write | corpus | fast-json-stringify | 79.8 | 4.93 | 857.0 | 1.179 | 1.162 | 2.015 | 9.6× slower |
| write | corpus | haus format minimised | 131.2 | 2.66 | 1633.7 | 0.635 | 0.600 | 1.399 | 5.2× slower |
| write | corpus | haus h.stringify minimised (typed) | 163.9 | 2.13 | 2019.1 | 0.508 | 0.487 | 1.116 | 4.1× slower |
| write | per doc | JSON.stringify | 618.9 | 0.64 | 6603.8 | 0.152 | 0.154 | 0.170 | baseline |
| write | per doc | fast-json-stringify | 80.9 | 4.85 | 867.0 | 1.160 | 1.151 | 1.748 | 7.6× slower |
| write | per doc | haus stringify minimised | 169.9 | 2.04 | 2071.1 | 0.488 | 0.481 | 0.667 | 3.2× slower |
| write | per doc | haus h.stringify minimised (typed) | 173.7 | 1.99 | 2118.7 | 0.477 | 0.469 | 0.664 | 3.1× slower |
| write | per doc | haus stringify compact | 189.9 | 2.08 | 2034.8 | 0.496 | 0.491 | 0.678 | 3.3× slower |

haus typed against JSON with the same schema (TypeScript): the validators and the writer are built from the JSON Schema convert derives from the haus schema (`corpus/<source>.schema.json`). Before timing, every validator accepted every document and rejected 5 mutated (type), 5 mutated (missing), 0 mutated (enum), 0 mutated (format); the typed haus write writes other text than the document (members in the schema's order, members it doesn't list dropped) for 205 documents, fast-json-stringify writes other text than JSON.stringify for 229. zod 4.6.7, ajv 8.20.0, ajv-formats 3.0.1, typebox 1.4.4, fast-json-stringify 7.3.1.

| Task | Input | haus | JSON | JSON MB/s | haus MB/s | haus vs JSON |
|---|---|---|---|---:|---:|---:|
| typed (parse + check) | corpus | haus parseAll + decode | JSON.parse | 236.6 | 44.0 | 4.8× slower |
| typed (parse + check) | corpus | haus parseAll + decode | JSON.parse + Zod | 43.0 | 44.0 | 1.16× faster |
| typed (parse + check) | corpus | haus parseAll + decode | JSON.parse + Ajv | 104.3 | 44.0 | 2.1× slower |
| typed (parse + check) | corpus | haus parseAll + decode | JSON.parse + TypeBox | 87.3 | 44.0 | 1.76× slower |
| typed (parse + check) | per doc | haus parse + decode (h.parse) | JSON.parse | 223.2 | 55.3 | 3.6× slower |
| typed (parse + check) | per doc | haus parse + decode (h.parse) | JSON.parse + Zod | 42.0 | 55.3 | 1.50× faster |
| typed (parse + check) | per doc | haus parse + decode (h.parse) | JSON.parse + Ajv | 95.5 | 55.3 | 1.52× slower |
| typed (parse + check) | per doc | haus parse + decode (h.parse) | JSON.parse + TypeBox | 80.8 | 55.3 | 1.29× slower |
| typed write | corpus | haus h.stringify minimised (typed) | JSON.stringify | 767.5 | 163.9 | 4.1× slower |
| typed write | corpus | haus h.stringify minimised (typed) | fast-json-stringify | 79.8 | 163.9 | 2.3× faster |
| typed write | per doc | haus h.stringify minimised (typed) | JSON.stringify | 618.9 | 173.7 | 3.1× slower |
| typed write | per doc | haus h.stringify minimised (typed) | fast-json-stringify | 80.9 | 173.7 | 2.4× faster |

### Python

AMD EPYC-Milan Processor (4 cores, 15 GB), linux 6.8.0-155-generic x64, CPython 3.14.10, GC between tasks: yes. time.perf_counter_ns (equal batches), 3000 ms per task after 500 ms warm-up.
p75 and p99 are over the samples (each the mean of a batch of calls). The Python binding has no compact or minimised writer yet: haus's write is `haus.canonical` (minimised, keys sorted). json.loads → json.dumps wrote 0 documents back as another document (numbers as float).

| Task | Input | Implementation | MB/s | µs / doc | ops/s | mean ms | p75 ms | p99 ms | vs JSON |
|---|---|---|---:|---:|---:|---:|---:|---:|---|
| parse | corpus | json.loads | 111.1 | 3.55 | 1178.9 | 0.848 | 0.832 | 0.998 | baseline |
| parse | corpus | orjson.loads | 170.8 | 2.31 | 1812.8 | 0.552 | 0.615 | 0.651 | 1.54× faster |
| parse | corpus | haus.parse_all | 50.9 | 6.85 | 611.1 | 1.636 | 1.878 | 1.946 | 1.93× slower |
| parse | per doc | json.loads | 83.1 | 4.73 | 884.0 | 1.131 | 1.243 | 1.283 | baseline |
| parse | per doc | orjson.loads | 175.8 | 2.24 | 1869.9 | 0.535 | 0.548 | 0.563 | 2.1× faster |
| parse | per doc | haus.parse | 39.6 | 8.76 | 477.8 | 2.093 | 2.222 | 2.404 | 1.85× slower |
| typed | corpus | haus.parse_all + SchemaType.decode | 28.1 | 12.42 | 336.9 | 2.968 | 3.219 | 3.294 | 3.5× slower |
| typed | per doc | SchemaType.parse | 49.1 | 7.06 | 592.4 | 1.688 | 1.881 | 1.902 | 1.49× slower |
| typed | per doc | pydantic TypeAdapter.validate_json (strict) | 30.6 | 12.85 | 325.5 | 3.072 | 3.353 | 3.655 | 2.7× slower |
| typed | per doc | msgspec.json.Decoder(type).decode | 156.2 | 2.52 | 1661.9 | 0.602 | 0.660 | 0.694 | 1.88× faster |
| write | corpus | json.dumps | 167.5 | 2.35 | 1777.6 | 0.563 | 0.564 | 0.567 | baseline |
| write | corpus | orjson.dumps | 1200.4 | 0.33 | 12736.5 | 0.079 | 0.079 | 0.079 | 7.2× faster |
| write | corpus | haus.canonical (each, a stream) | 203.1 | 1.72 | 2436.6 | 0.410 | 0.411 | 0.412 | 1.37× faster |
| write | per doc | json.dumps | 94.9 | 4.14 | 1009.4 | 0.991 | 0.999 | 1.054 | baseline |
| write | per doc | orjson.dumps | 949.9 | 0.41 | 10104.9 | 0.099 | 0.099 | 0.100 | 10.0× faster |
| write | per doc | haus.canonical | 207.4 | 1.67 | 2502.1 | 0.400 | 0.400 | 0.401 | 2.5× faster |
| write | per doc | SchemaType.canonical (typed) | 12.4 | 27.87 | 150.1 | 6.661 | 6.686 | 6.741 | 6.7× slower |
| write | per doc | pydantic TypeAdapter.dump_json (typed) | 55.3 | 7.10 | 589.5 | 1.696 | 1.703 | 1.711 | 1.71× slower |
| write | per doc | msgspec.json.Encoder.encode (typed) | 743.1 | 0.53 | 7914.6 | 0.126 | 0.126 | 0.129 | 7.8× faster |

haus typed against JSON with the same schema (Python): the validators and the writer are built from the JSON Schema convert derives from the haus schema (`corpus/<source>.schema.json`). Before timing, every validator accepted every document and rejected 5 mutated (type), 5 mutated (missing); the typed haus write writes other text than the document (members in the schema's order, members it doesn't list dropped) for 4 documents, pydantic or msgspec writes other text than the document for 230. orjson 3.13.0, pydantic 2.14.3, msgspec 0.22.0.

| Task | Input | haus | JSON | JSON MB/s | haus MB/s | haus vs JSON |
|---|---|---|---|---:|---:|---:|
| typed (parse + check) | corpus | haus.parse_all + SchemaType.decode | json.loads | 111.1 | 28.1 | 3.5× slower |
| typed (parse + check) | corpus | haus.parse_all + SchemaType.decode | orjson.loads | 170.8 | 28.1 | 5.4× slower |
| typed (parse + check) | per doc | SchemaType.parse | json.loads | 83.1 | 49.1 | 1.49× slower |
| typed (parse + check) | per doc | SchemaType.parse | orjson.loads | 175.8 | 49.1 | 3.2× slower |
| typed (parse + check) | per doc | SchemaType.parse | pydantic TypeAdapter.validate_json (strict) | 30.6 | 49.1 | 1.82× faster |
| typed (parse + check) | per doc | SchemaType.parse | msgspec.json.Decoder(type).decode | 156.2 | 49.1 | 2.8× slower |
| typed write | per doc | SchemaType.canonical (typed) | json.dumps | 94.9 | 12.4 | 6.7× slower |
| typed write | per doc | SchemaType.canonical (typed) | orjson.dumps | 949.9 | 12.4 | 67.3× slower |
| typed write | per doc | SchemaType.canonical (typed) | pydantic TypeAdapter.dump_json (typed) | 55.3 | 12.4 | 3.9× slower |
| typed write | per doc | SchemaType.canonical (typed) | msgspec.json.Encoder.encode (typed) | 743.1 | 12.4 | 52.7× slower |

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

| Task | Input | TypeScript MB/s | TypeScript vs JSON | Python MB/s | Python vs JSON |
|---|---|---:|---:|---:|---:|
| parse | corpus | 73.9 | 2.7× slower | 71.8 | 1.61× slower |
| parse | per doc | 79.9 | 2.5× slower | 63.9 | 1.42× slower |
| typed | corpus | 54.7 | 3.7× slower | 48.0 | 2.4× slower |
| typed | per doc | 87.9 | 2.2× slower | 60.5 | 1.50× slower |
| write minimised | corpus | 105.4 | 2.7× slower |  |  |
| write minimised | per doc | 208.4 | 1.27× slower |  |  |
| write compact | per doc | 232.4 | 1.25× slower |  |  |
| write canonical | corpus |  |  | 247.9 | 2.3× faster |
| write canonical | per doc |  |  | 257.1 | 2.5× faster |

### TypeScript

AMD EPYC-Milan Processor (4 cores, 15 GB), linux 6.8.0-155-generic x64, node 26.13.1, GC between tasks: yes. tinybench 6.2.3, 2000 ms per task after 500 ms warm-up.
JSON.parse → JSON.stringify changed the text of 0 documents (numbers a JS number can't hold exactly).

| Task | Input | Implementation | MB/s | µs / doc | ops/s | mean ms | p75 ms | p99 ms | vs JSON |
|---|---|---|---:|---:|---:|---:|---:|---:|---|
| parse | corpus | JSON.parse | 201.6 | 23.50 | 241.1 | 4.159 | 4.112 | 4.957 | baseline |
| parse | corpus | haus parseAll | 73.9 | 63.93 | 94.8 | 11.316 | 13.128 | 27.425 | 2.7× slower |
| parse | per doc | JSON.parse | 197.7 | 23.95 | 236.0 | 4.240 | 4.235 | 4.502 | baseline |
| parse | per doc | haus parse | 79.9 | 59.09 | 101.4 | 10.459 | 11.658 | 28.249 | 2.5× slower |
| typed | corpus | JSON.parse + Zod | 83.3 | 56.85 | 99.6 | 10.062 | 10.393 | 10.981 | 2.4× slower |
| typed | corpus | JSON.parse + Ajv | 176.1 | 26.90 | 210.8 | 4.762 | 4.819 | 5.701 | 1.14× slower |
| typed | corpus | JSON.parse + TypeBox | 190.2 | 24.91 | 227.5 | 4.410 | 4.351 | 5.182 | 1.06× slower |
| typed | corpus | haus parseAll + decode | 54.7 | 86.38 | 67.4 | 15.289 | 15.183 | 40.213 | 3.7× slower |
| typed | per doc | JSON.parse + Zod | 88.3 | 53.63 | 105.4 | 9.493 | 9.549 | 10.089 | 2.2× slower |
| typed | per doc | JSON.parse + Ajv | 171.8 | 27.56 | 205.7 | 4.879 | 4.822 | 6.496 | 1.15× slower |
| typed | per doc | JSON.parse + TypeBox | 185.1 | 25.59 | 221.3 | 4.529 | 4.490 | 5.707 | 1.07× slower |
| typed | per doc | haus parse + decode (h.parse) | 87.9 | 53.73 | 119.4 | 9.509 | 11.557 | 22.141 | 2.2× slower |
| write | corpus | JSON.stringify | 290.6 | 16.30 | 347.7 | 2.886 | 2.866 | 3.762 | baseline |
| write | corpus | fast-json-stringify | 133.0 | 35.62 | 179.2 | 6.306 | 8.789 | 11.362 | 2.2× slower |
| write | corpus | haus format minimised | 105.4 | 44.80 | 141.8 | 7.930 | 8.022 | 19.893 | 2.7× slower |
| write | corpus | haus h.stringify minimised (typed) | 51.9 | 90.92 | 63.4 | 16.093 | 16.826 | 31.961 | 5.6× slower |
| write | per doc | JSON.stringify | 265.4 | 17.85 | 317.5 | 3.159 | 3.138 | 3.892 | baseline |
| write | per doc | fast-json-stringify | 169.4 | 27.96 | 204.7 | 4.948 | 5.028 | 7.235 | 1.57× slower |
| write | per doc | haus stringify minimised | 208.4 | 22.65 | 251.0 | 4.009 | 4.029 | 5.277 | 1.27× slower |
| write | per doc | haus h.stringify minimised (typed) | 114.0 | 41.42 | 139.7 | 7.331 | 7.101 | 15.028 | 2.3× slower |
| write | per doc | haus stringify compact | 232.4 | 22.35 | 254.4 | 3.956 | 3.980 | 4.742 | 1.25× slower |

haus typed against JSON with the same schema (TypeScript): the validators and the writer are built from the JSON Schema convert derives from the haus schema (`corpus/<source>.schema.json`). Before timing, every validator accepted every document and rejected 5 mutated (type), 5 mutated (missing), 5 mutated (enum), 0 mutated (format); the typed haus write writes other text than the document (members in the schema's order, members it doesn't list dropped) for 177 documents, fast-json-stringify writes other text than JSON.stringify for 177. zod 4.6.7, ajv 8.20.0, ajv-formats 3.0.1, typebox 1.4.4, fast-json-stringify 7.3.1.

| Task | Input | haus | JSON | JSON MB/s | haus MB/s | haus vs JSON |
|---|---|---|---|---:|---:|---|
| typed (parse + check) | corpus | haus parseAll + decode | JSON.parse | 201.6 | 54.7 | 3.7× slower |
| typed (parse + check) | corpus | haus parseAll + decode | JSON.parse + Zod | 83.3 | 54.7 | 1.52× slower |
| typed (parse + check) | corpus | haus parseAll + decode | JSON.parse + Ajv | 176.1 | 54.7 | 3.2× slower |
| typed (parse + check) | corpus | haus parseAll + decode | JSON.parse + TypeBox | 190.2 | 54.7 | 3.5× slower |
| typed (parse + check) | per doc | haus parse + decode (h.parse) | JSON.parse | 197.7 | 87.9 | 2.2× slower |
| typed (parse + check) | per doc | haus parse + decode (h.parse) | JSON.parse + Zod | 88.3 | 87.9 | ≈ equal |
| typed (parse + check) | per doc | haus parse + decode (h.parse) | JSON.parse + Ajv | 171.8 | 87.9 | 1.95× slower |
| typed (parse + check) | per doc | haus parse + decode (h.parse) | JSON.parse + TypeBox | 185.1 | 87.9 | 2.1× slower |
| typed write | corpus | haus h.stringify minimised (typed) | JSON.stringify | 290.6 | 51.9 | 5.6× slower |
| typed write | corpus | haus h.stringify minimised (typed) | fast-json-stringify | 133.0 | 51.9 | 2.6× slower |
| typed write | per doc | haus h.stringify minimised (typed) | JSON.stringify | 265.4 | 114.0 | 2.3× slower |
| typed write | per doc | haus h.stringify minimised (typed) | fast-json-stringify | 169.4 | 114.0 | 1.48× slower |

### Python

AMD EPYC-Milan Processor (4 cores, 15 GB), linux 6.8.0-155-generic x64, CPython 3.14.10, GC between tasks: yes. time.perf_counter_ns (equal batches), 3000 ms per task after 500 ms warm-up.
p75 and p99 are over the samples (each the mean of a batch of calls). The Python binding has no compact or minimised writer yet: haus's write is `haus.canonical` (minimised, keys sorted). json.loads → json.dumps wrote 0 documents back as another document (numbers as float).

| Task | Input | Implementation | MB/s | µs / doc | ops/s | mean ms | p75 ms | p99 ms | vs JSON |
|---|---|---|---:|---:|---:|---:|---:|---:|---|
| parse | corpus | json.loads | 116.2 | 40.78 | 138.6 | 7.217 | 7.942 | 8.413 | baseline |
| parse | corpus | orjson.loads | 245.1 | 19.33 | 292.3 | 3.422 | 4.074 | 4.126 | 2.1× faster |
| parse | corpus | haus.parse_all | 71.8 | 65.74 | 85.9 | 11.635 | 11.699 | 12.505 | 1.61× slower |
| parse | per doc | json.loads | 91.1 | 51.98 | 108.7 | 9.201 | 8.975 | 10.851 | baseline |
| parse | per doc | orjson.loads | 180.2 | 26.29 | 214.9 | 4.653 | 5.044 | 5.408 | 1.98× faster |
| parse | per doc | haus.parse | 63.9 | 73.91 | 76.4 | 13.083 | 12.698 | 15.738 | 1.42× slower |
| typed | corpus | haus.parse_all + SchemaType.decode | 48.0 | 98.43 | 57.4 | 17.423 | 16.763 | 21.190 | 2.4× slower |
| typed | per doc | SchemaType.parse | 60.5 | 78.00 | 72.4 | 13.806 | 15.605 | 15.841 | 1.50× slower |
| typed | per doc | pydantic TypeAdapter.validate_json (strict) | 111.6 | 42.46 | 133.1 | 7.515 | 8.123 | 8.312 | 1.22× faster |
| typed | per doc | msgspec.json.Decoder(type).decode | 170.2 | 27.83 | 203.0 | 4.926 | 5.192 | 5.652 | 1.87× faster |
| write | corpus | json.dumps | 109.5 | 43.25 | 130.6 | 7.656 | 7.666 | 7.905 | baseline |
| write | corpus | orjson.dumps | 927.0 | 5.11 | 1105.5 | 0.905 | 0.902 | 0.929 | 8.5× faster |
| write | corpus | haus.canonical (each, a stream) | 247.9 | 19.05 | 296.6 | 3.372 | 3.381 | 3.392 | 2.3× faster |
| write | per doc | json.dumps | 104.3 | 45.40 | 124.5 | 8.035 | 8.041 | 8.164 | baseline |
| write | per doc | orjson.dumps | 915.0 | 5.18 | 1091.5 | 0.916 | 0.917 | 0.919 | 8.8× faster |
| write | per doc | haus.canonical | 257.1 | 18.36 | 307.7 | 3.250 | 3.265 | 3.293 | 2.5× faster |
| write | per doc | SchemaType.canonical (typed) | 13.3 | 354.22 | 15.9 | 62.697 | 62.603 | 64.085 | 7.8× slower |
| write | per doc | pydantic TypeAdapter.dump_json (typed) | 241.4 | 19.62 | 287.9 | 3.473 | 3.476 | 3.481 | 2.3× faster |
| write | per doc | msgspec.json.Encoder.encode (typed) | 568.9 | 8.33 | 678.5 | 1.474 | 1.470 | 1.541 | 5.5× faster |

haus typed against JSON with the same schema (Python): the validators and the writer are built from the JSON Schema convert derives from the haus schema (`corpus/<source>.schema.json`). Before timing, every validator accepted every document and rejected 5 mutated (type), 5 mutated (missing), 5 mutated (enum); the typed haus write writes other text than the document (members in the schema's order, members it doesn't list dropped) for 0 documents, pydantic or msgspec writes other text than the document for 177. orjson 3.13.0, pydantic 2.14.3, msgspec 0.22.0.

| Task | Input | haus | JSON | JSON MB/s | haus MB/s | haus vs JSON |
|---|---|---|---|---:|---:|---:|
| typed (parse + check) | corpus | haus.parse_all + SchemaType.decode | json.loads | 116.2 | 48.0 | 2.4× slower |
| typed (parse + check) | corpus | haus.parse_all + SchemaType.decode | orjson.loads | 245.1 | 48.0 | 5.1× slower |
| typed (parse + check) | per doc | SchemaType.parse | json.loads | 91.1 | 60.5 | 1.50× slower |
| typed (parse + check) | per doc | SchemaType.parse | orjson.loads | 180.2 | 60.5 | 3.0× slower |
| typed (parse + check) | per doc | SchemaType.parse | pydantic TypeAdapter.validate_json (strict) | 111.6 | 60.5 | 1.84× slower |
| typed (parse + check) | per doc | SchemaType.parse | msgspec.json.Decoder(type).decode | 170.2 | 60.5 | 2.8× slower |
| typed write | per doc | SchemaType.canonical (typed) | json.dumps | 104.3 | 13.3 | 7.8× slower |
| typed write | per doc | SchemaType.canonical (typed) | orjson.dumps | 915.0 | 13.3 | 68.4× slower |
| typed write | per doc | SchemaType.canonical (typed) | pydantic TypeAdapter.dump_json (typed) | 241.4 | 13.3 | 18.1× slower |
| typed write | per doc | SchemaType.canonical (typed) | msgspec.json.Encoder.encode (typed) | 568.9 | 13.3 | 42.5× slower |

