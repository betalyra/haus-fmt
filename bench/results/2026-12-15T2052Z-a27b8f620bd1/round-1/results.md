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
|---|---|---:|---:|---:|---:|
| parse | corpus | 136.7 | 3.3× slower | 130.8 | 1.35× slower |
| parse | per doc | 139.9 | 3.6× slower | 110.9 | 1.82× slower |
| typed | corpus | 72.6 | 6.2× slower | 72.5 | 2.4× slower |
| typed | per doc | 109.9 | 4.6× slower | 97.0 | 2.1× slower |
| write minimised | corpus | 184.6 | 2.6× slower |  |  |
| write minimised | per doc | 328.2 | 3.1× slower |  |  |
| write compact | per doc | 347.5 | 3.1× slower |  |  |
| write canonical | corpus |  |  | 319.4 | 1.11× faster |
| write canonical | per doc |  |  | 332.0 | 1.55× faster |

### TypeScript

AMD EPYC-Milan Processor (4 cores, 15 GB), linux 6.8.0-155-generic x64, node 26.13.1, GC between tasks: yes. tinybench 6.2.3, 2000 ms per task after 500 ms warm-up.
JSON.parse → JSON.stringify changed the text of 6 documents (numbers a JS number can't hold exactly).

| Task | Input | Implementation | MB/s | µs / doc | ops/s | mean ms | p75 ms | p99 ms | vs JSON |
|---|---|---|---:|---:|---:|---:|---:|---:|---|
| parse | corpus | JSON.parse | 459.4 | 3.33 | 567.2 | 1.772 | 1.765 | 2.354 | baseline |
| parse | corpus | haus parseAll | 136.7 | 10.90 | 183.4 | 5.799 | 5.379 | 13.650 | 3.3× slower |
| parse | per doc | JSON.parse | 521.5 | 2.93 | 645.4 | 1.560 | 1.578 | 2.208 | baseline |
| parse | per doc | haus parse | 139.9 | 10.64 | 187.1 | 5.659 | 5.228 | 11.234 | 3.6× slower |
| typed | corpus | JSON.parse + Zod | 97.8 | 15.65 | 122.6 | 8.324 | 8.658 | 14.091 | 4.7× slower |
| typed | corpus | JSON.parse + Ajv | 214.3 | 7.14 | 276.4 | 3.798 | 4.148 | 6.727 | 2.1× slower |
| typed | corpus | JSON.parse + TypeBox | 205.6 | 7.44 | 260.0 | 3.958 | 4.189 | 7.248 | 2.2× slower |
| typed | corpus | haus parseAll + decode | 72.6 | 20.51 | 95.6 | 10.913 | 11.777 | 22.792 | 6.2× slower |
| typed | per doc | JSON.parse + Zod | 111.5 | 13.71 | 139.5 | 7.295 | 7.465 | 13.166 | 4.7× slower |
| typed | per doc | JSON.parse + Ajv | 298.8 | 5.12 | 369.9 | 2.722 | 2.815 | 3.524 | 1.75× slower |
| typed | per doc | JSON.parse + TypeBox | 249.9 | 6.12 | 309.3 | 3.254 | 3.263 | 4.474 | 2.1× slower |
| typed | per doc | haus parse + decode (h.parse) | 109.9 | 13.53 | 151.5 | 7.200 | 6.992 | 15.083 | 4.6× slower |
| write | corpus | JSON.stringify | 488.8 | 3.13 | 607.3 | 1.665 | 1.648 | 2.649 | baseline |
| write | corpus | fast-json-stringify | 143.1 | 10.28 | 190.7 | 5.470 | 5.775 | 9.622 | 3.3× slower |
| write | corpus | haus format minimised | 184.6 | 8.07 | 262.3 | 4.294 | 3.777 | 17.733 | 2.6× slower |
| write | corpus | haus h.stringify minimised (typed) | 175.1 | 8.19 | 248.4 | 4.358 | 4.397 | 8.335 | 2.6× slower |
| write | per doc | JSON.stringify | 1047.1 | 1.46 | 1300.2 | 0.777 | 0.765 | 1.300 | baseline |
| write | per doc | fast-json-stringify | 278.6 | 5.28 | 359.2 | 2.809 | 2.845 | 3.852 | 3.6× slower |
| write | per doc | haus stringify minimised | 328.2 | 4.53 | 420.7 | 2.412 | 2.355 | 2.956 | 3.1× slower |
| write | per doc | haus h.stringify minimised (typed) | 242.9 | 5.90 | 323.1 | 3.137 | 3.068 | 4.584 | 4.0× slower |
| write | per doc | haus stringify compact | 347.5 | 4.48 | 423.5 | 2.385 | 2.370 | 2.890 | 3.1× slower |

haus typed against JSON with the same schema (TypeScript): the validators and the writer are built from the JSON Schema convert derives from the haus schema (`corpus/<source>.schema.json`). Before timing, every validator accepted every document and rejected 5 mutated (type), 5 mutated (missing), 5 mutated (enum), 5 mutated (format); the typed haus write writes other text than the document (members in the schema's order, members it doesn't list dropped) for 176 documents, fast-json-stringify writes other text than JSON.stringify for 246. zod 4.6.7, ajv 8.20.0, ajv-formats 3.0.1, typebox 1.4.4, fast-json-stringify 7.3.1.

| Task | Input | haus | JSON | JSON MB/s | haus MB/s | haus vs JSON |
|---|---|---|---|---:|---:|---|
| typed (parse + check) | corpus | haus parseAll + decode | JSON.parse | 459.4 | 72.6 | 6.2× slower |
| typed (parse + check) | corpus | haus parseAll + decode | JSON.parse + Zod | 97.8 | 72.6 | 1.31× slower |
| typed (parse + check) | corpus | haus parseAll + decode | JSON.parse + Ajv | 214.3 | 72.6 | 2.9× slower |
| typed (parse + check) | corpus | haus parseAll + decode | JSON.parse + TypeBox | 205.6 | 72.6 | 2.8× slower |
| typed (parse + check) | per doc | haus parse + decode (h.parse) | JSON.parse | 521.5 | 109.9 | 4.6× slower |
| typed (parse + check) | per doc | haus parse + decode (h.parse) | JSON.parse + Zod | 111.5 | 109.9 | ≈ equal |
| typed (parse + check) | per doc | haus parse + decode (h.parse) | JSON.parse + Ajv | 298.8 | 109.9 | 2.6× slower |
| typed (parse + check) | per doc | haus parse + decode (h.parse) | JSON.parse + TypeBox | 249.9 | 109.9 | 2.2× slower |
| typed write | corpus | haus h.stringify minimised (typed) | JSON.stringify | 488.8 | 175.1 | 2.6× slower |
| typed write | corpus | haus h.stringify minimised (typed) | fast-json-stringify | 143.1 | 175.1 | 1.26× faster |
| typed write | per doc | haus h.stringify minimised (typed) | JSON.stringify | 1047.1 | 242.9 | 4.0× slower |
| typed write | per doc | haus h.stringify minimised (typed) | fast-json-stringify | 278.6 | 242.9 | 1.12× slower |

### Python

AMD EPYC-Milan Processor (4 cores, 15 GB), linux 6.8.0-155-generic x64, CPython 3.14.10, GC between tasks: yes. time.perf_counter_ns (equal batches), 3000 ms per task after 500 ms warm-up.
p75 and p99 are over the samples (each the mean of a batch of calls). The Python binding has no compact or minimised writer yet: haus's write is `haus.canonical` (minimised, keys sorted). json.loads → json.dumps wrote 0 documents back as another document (numbers as float).

| Task | Input | Implementation | MB/s | µs / doc | ops/s | mean ms | p75 ms | p99 ms | vs JSON |
|---|---|---|---:|---:|---:|---:|---:|---:|---|
| parse | corpus | json.loads | 181.7 | 8.42 | 223.2 | 4.480 | 4.239 | 5.515 | baseline |
| parse | corpus | orjson.loads | 383.0 | 3.99 | 470.6 | 2.125 | 2.475 | 2.668 | 2.1× faster |
| parse | corpus | haus.parse_all | 130.8 | 11.39 | 165.1 | 6.058 | 6.085 | 7.793 | 1.35× slower |
| parse | per doc | json.loads | 207.9 | 7.35 | 255.6 | 3.912 | 3.776 | 5.074 | baseline |
| parse | per doc | orjson.loads | 365.3 | 4.19 | 449.1 | 2.227 | 2.585 | 2.819 | 1.76× faster |
| parse | per doc | haus.parse | 110.9 | 13.41 | 140.2 | 7.135 | 8.338 | 8.614 | 1.82× slower |
| typed | corpus | haus.parse_all + SchemaType.decode | 72.5 | 20.56 | 91.4 | 10.938 | 10.809 | 14.250 | 2.4× slower |
| typed | per doc | SchemaType.parse | 97.0 | 15.34 | 122.6 | 8.158 | 7.865 | 10.121 | 2.1× slower |
| typed | per doc | pydantic TypeAdapter.validate_json (strict) | 155.3 | 9.84 | 191.0 | 5.236 | 5.931 | 6.042 | 1.34× slower |
| typed | per doc | msgspec.json.Decoder(type).decode | 452.6 | 3.38 | 556.5 | 1.797 | 1.653 | 2.430 | 2.2× faster |
| write | corpus | json.dumps | 294.8 | 5.19 | 362.3 | 2.760 | 2.768 | 2.775 | baseline |
| write | corpus | orjson.dumps | 2464.6 | 0.62 | 3028.4 | 0.330 | 0.335 | 0.337 | 8.4× faster |
| write | corpus | haus.canonical (each, a stream) | 319.4 | 4.66 | 402.9 | 2.482 | 2.478 | 2.567 | 1.11× faster |
| write | per doc | json.dumps | 220.0 | 6.95 | 270.6 | 3.696 | 3.701 | 3.720 | baseline |
| write | per doc | orjson.dumps | 2086.3 | 0.73 | 2565.3 | 0.390 | 0.393 | 0.395 | 9.5× faster |
| write | per doc | haus.canonical | 332.0 | 4.48 | 419.4 | 2.384 | 2.388 | 2.397 | 1.55× faster |
| write | per doc | SchemaType.canonical (typed) | 38.9 | 36.83 | 51.0 | 19.592 | 19.710 | 19.764 | 5.3× slower |
| write | per doc | pydantic TypeAdapter.dump_json (typed) | 353.8 | 4.16 | 452.1 | 2.212 | 2.217 | 2.226 | 1.67× faster |
| write | per doc | msgspec.json.Encoder.encode (typed) | 1149.4 | 1.28 | 1469.0 | 0.681 | 0.678 | 0.726 | 5.4× faster |

haus typed against JSON with the same schema (Python): the validators and the writer are built from the JSON Schema convert derives from the haus schema (`corpus/<source>.schema.json`). Before timing, every validator accepted every document and rejected 5 mutated (type), 5 mutated (missing), 5 mutated (enum), 5 mutated (format); the typed haus write writes other text than the document (members in the schema's order, members it doesn't list dropped) for 35 documents, pydantic or msgspec writes other text than the document for 190. orjson 3.13.0, pydantic 2.14.3, msgspec 0.22.0.

| Task | Input | haus | JSON | JSON MB/s | haus MB/s | haus vs JSON |
|---|---|---|---|---:|---:|---:|
| typed (parse + check) | corpus | haus.parse_all + SchemaType.decode | json.loads | 181.7 | 72.5 | 2.4× slower |
| typed (parse + check) | corpus | haus.parse_all + SchemaType.decode | orjson.loads | 383.0 | 72.5 | 5.1× slower |
| typed (parse + check) | per doc | SchemaType.parse | json.loads | 207.9 | 97.0 | 2.1× slower |
| typed (parse + check) | per doc | SchemaType.parse | orjson.loads | 365.3 | 97.0 | 3.7× slower |
| typed (parse + check) | per doc | SchemaType.parse | pydantic TypeAdapter.validate_json (strict) | 155.3 | 97.0 | 1.56× slower |
| typed (parse + check) | per doc | SchemaType.parse | msgspec.json.Decoder(type).decode | 452.6 | 97.0 | 4.5× slower |
| typed write | per doc | SchemaType.canonical (typed) | json.dumps | 220.0 | 38.9 | 5.3× slower |
| typed write | per doc | SchemaType.canonical (typed) | orjson.dumps | 2086.3 | 38.9 | 50.3× slower |
| typed write | per doc | SchemaType.canonical (typed) | pydantic TypeAdapter.dump_json (typed) | 353.8 | 38.9 | 8.9× slower |
| typed write | per doc | SchemaType.canonical (typed) | msgspec.json.Encoder.encode (typed) | 1149.4 | 38.9 | 28.8× slower |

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
| parse | corpus | 83.3 | 2.5× slower | 50.2 | 1.95× slower |
| parse | per doc | 85.3 | 2.4× slower | 38.8 | 1.81× slower |
| typed | corpus | 43.7 | 4.8× slower | 26.9 | 3.6× slower |
| typed | per doc | 56.2 | 3.6× slower | 48.5 | 1.45× slower |
| write minimised | corpus | 132.2 | 5.1× slower |  |  |
| write minimised | per doc | 171.0 | 3.2× slower |  |  |
| write compact | per doc | 194.7 | 3.2× slower |  |  |
| write canonical | corpus |  |  | 205.9 | 1.36× faster |
| write canonical | per doc |  |  | 207.5 | 2.4× faster |

### TypeScript

AMD EPYC-Milan Processor (4 cores, 15 GB), linux 6.8.0-155-generic x64, node 26.13.1, GC between tasks: yes. tinybench 6.2.3, 2000 ms per task after 500 ms warm-up.
JSON.parse → JSON.stringify changed the text of 0 documents (numbers a JS number can't hold exactly).

| Task | Input | Implementation | MB/s | µs / doc | ops/s | mean ms | p75 ms | p99 ms | vs JSON |
|---|---|---|---:|---:|---:|---:|---:|---:|---|
| parse | corpus | JSON.parse | 236.4 | 1.67 | 2525.1 | 0.399 | 0.397 | 0.731 | baseline |
| parse | corpus | haus parseAll | 83.3 | 4.19 | 1014.2 | 1.001 | 0.973 | 1.546 | 2.5× slower |
| parse | per doc | JSON.parse | 231.1 | 1.70 | 2463.8 | 0.407 | 0.407 | 0.442 | baseline |
| parse | per doc | haus parse | 85.3 | 4.07 | 1041.7 | 0.972 | 0.951 | 1.531 | 2.4× slower |
| typed | corpus | JSON.parse + Zod | 43.5 | 9.07 | 464.0 | 2.167 | 2.170 | 2.908 | 5.4× slower |
| typed | corpus | JSON.parse + Ajv | 105.3 | 3.75 | 1123.1 | 0.895 | 0.891 | 1.378 | 2.2× slower |
| typed | corpus | JSON.parse + TypeBox | 88.1 | 4.47 | 940.2 | 1.070 | 1.061 | 1.560 | 2.7× slower |
| typed | corpus | haus parseAll + decode | 43.7 | 7.98 | 534.9 | 1.908 | 1.846 | 3.075 | 4.8× slower |
| typed | per doc | JSON.parse + Zod | 43.3 | 9.09 | 461.7 | 2.172 | 2.171 | 2.505 | 5.3× slower |
| typed | per doc | JSON.parse + Ajv | 97.3 | 4.04 | 1038.5 | 0.966 | 0.961 | 1.260 | 2.4× slower |
| typed | per doc | JSON.parse + TypeBox | 83.6 | 4.71 | 892.2 | 1.125 | 1.115 | 1.352 | 2.8× slower |
| typed | per doc | haus parse + decode (h.parse) | 56.2 | 6.17 | 857.4 | 1.474 | 1.129 | 10.021 | 3.6× slower |
| write | corpus | JSON.stringify | 764.5 | 0.52 | 8156.5 | 0.123 | 0.124 | 0.183 | baseline |
| write | corpus | fast-json-stringify | 80.8 | 4.87 | 865.9 | 1.165 | 1.154 | 1.895 | 9.4× slower |
| write | corpus | haus format minimised | 132.2 | 2.64 | 1642.0 | 0.630 | 0.599 | 1.403 | 5.1× slower |
| write | corpus | haus h.stringify minimised (typed) | 169.4 | 2.06 | 2087.7 | 0.491 | 0.472 | 1.086 | 4.0× slower |
| write | per doc | JSON.stringify | 615.1 | 0.64 | 6563.3 | 0.153 | 0.155 | 0.183 | baseline |
| write | per doc | fast-json-stringify | 82.1 | 4.79 | 878.2 | 1.144 | 1.139 | 1.428 | 7.5× slower |
| write | per doc | haus stringify minimised | 171.0 | 2.03 | 2081.1 | 0.485 | 0.481 | 0.626 | 3.2× slower |
| write | per doc | haus h.stringify minimised (typed) | 171.5 | 2.02 | 2094.8 | 0.483 | 0.476 | 0.753 | 3.2× slower |
| write | per doc | haus stringify compact | 194.7 | 2.03 | 2077.6 | 0.484 | 0.482 | 0.629 | 3.2× slower |

haus typed against JSON with the same schema (TypeScript): the validators and the writer are built from the JSON Schema convert derives from the haus schema (`corpus/<source>.schema.json`). Before timing, every validator accepted every document and rejected 5 mutated (type), 5 mutated (missing), 0 mutated (enum), 0 mutated (format); the typed haus write writes other text than the document (members in the schema's order, members it doesn't list dropped) for 205 documents, fast-json-stringify writes other text than JSON.stringify for 229. zod 4.6.7, ajv 8.20.0, ajv-formats 3.0.1, typebox 1.4.4, fast-json-stringify 7.3.1.

| Task | Input | haus | JSON | JSON MB/s | haus MB/s | haus vs JSON |
|---|---|---|---|---:|---:|---:|
| typed (parse + check) | corpus | haus parseAll + decode | JSON.parse | 236.4 | 43.7 | 4.8× slower |
| typed (parse + check) | corpus | haus parseAll + decode | JSON.parse + Zod | 43.5 | 43.7 | 1.14× faster |
| typed (parse + check) | corpus | haus parseAll + decode | JSON.parse + Ajv | 105.3 | 43.7 | 2.1× slower |
| typed (parse + check) | corpus | haus parseAll + decode | JSON.parse + TypeBox | 88.1 | 43.7 | 1.78× slower |
| typed (parse + check) | per doc | haus parse + decode (h.parse) | JSON.parse | 231.1 | 56.2 | 3.6× slower |
| typed (parse + check) | per doc | haus parse + decode (h.parse) | JSON.parse + Zod | 43.3 | 56.2 | 1.47× faster |
| typed (parse + check) | per doc | haus parse + decode (h.parse) | JSON.parse + Ajv | 97.3 | 56.2 | 1.53× slower |
| typed (parse + check) | per doc | haus parse + decode (h.parse) | JSON.parse + TypeBox | 83.6 | 56.2 | 1.31× slower |
| typed write | corpus | haus h.stringify minimised (typed) | JSON.stringify | 764.5 | 169.4 | 4.0× slower |
| typed write | corpus | haus h.stringify minimised (typed) | fast-json-stringify | 80.8 | 169.4 | 2.4× faster |
| typed write | per doc | haus h.stringify minimised (typed) | JSON.stringify | 615.1 | 171.5 | 3.2× slower |
| typed write | per doc | haus h.stringify minimised (typed) | fast-json-stringify | 82.1 | 171.5 | 2.4× faster |

### Python

AMD EPYC-Milan Processor (4 cores, 15 GB), linux 6.8.0-155-generic x64, CPython 3.14.10, GC between tasks: yes. time.perf_counter_ns (equal batches), 3000 ms per task after 500 ms warm-up.
p75 and p99 are over the samples (each the mean of a batch of calls). The Python binding has no compact or minimised writer yet: haus's write is `haus.canonical` (minimised, keys sorted). json.loads → json.dumps wrote 0 documents back as another document (numbers as float).

| Task | Input | Implementation | MB/s | µs / doc | ops/s | mean ms | p75 ms | p99 ms | vs JSON |
|---|---|---|---:|---:|---:|---:|---:|---:|---|
| parse | corpus | json.loads | 110.6 | 3.57 | 1173.6 | 0.852 | 0.849 | 0.989 | baseline |
| parse | corpus | orjson.loads | 169.0 | 2.33 | 1792.6 | 0.558 | 0.622 | 0.699 | 1.53× faster |
| parse | corpus | haus.parse_all | 50.2 | 6.94 | 602.8 | 1.659 | 1.938 | 2.032 | 1.95× slower |
| parse | per doc | json.loads | 79.6 | 4.94 | 846.6 | 1.181 | 1.314 | 1.434 | baseline |
| parse | per doc | orjson.loads | 181.2 | 2.17 | 1927.3 | 0.519 | 0.527 | 0.553 | 2.3× faster |
| parse | per doc | haus.parse | 38.8 | 8.93 | 468.6 | 2.134 | 2.382 | 2.449 | 1.81× slower |
| typed | corpus | haus.parse_all + SchemaType.decode | 26.9 | 12.99 | 322.2 | 3.104 | 3.278 | 3.355 | 3.6× slower |
| typed | per doc | SchemaType.parse | 48.5 | 7.15 | 585.1 | 1.709 | 1.905 | 1.973 | 1.45× slower |
| typed | per doc | pydantic TypeAdapter.validate_json (strict) | 30.2 | 13.01 | 321.6 | 3.110 | 3.499 | 3.583 | 2.6× slower |
| typed | per doc | msgspec.json.Decoder(type).decode | 155.8 | 2.52 | 1657.8 | 0.603 | 0.641 | 0.660 | 1.96× faster |
| write | corpus | json.dumps | 171.3 | 2.30 | 1817.4 | 0.550 | 0.552 | 0.553 | baseline |
| write | corpus | orjson.dumps | 1301.4 | 0.30 | 13808.6 | 0.072 | 0.072 | 0.076 | 7.6× faster |
| write | corpus | haus.canonical (each, a stream) | 205.9 | 1.69 | 2470.6 | 0.405 | 0.405 | 0.409 | 1.36× faster |
| write | per doc | json.dumps | 98.9 | 3.98 | 1052.5 | 0.950 | 0.956 | 0.962 | baseline |
| write | per doc | orjson.dumps | 1005.8 | 0.39 | 10699.0 | 0.093 | 0.093 | 0.096 | 10.2× faster |
| write | per doc | haus.canonical | 207.5 | 1.67 | 2503.7 | 0.399 | 0.401 | 0.422 | 2.4× faster |
| write | per doc | SchemaType.canonical (typed) | 12.4 | 27.87 | 150.1 | 6.661 | 6.679 | 6.771 | 7.0× slower |
| write | per doc | pydantic TypeAdapter.dump_json (typed) | 56.0 | 7.01 | 596.9 | 1.675 | 1.682 | 1.687 | 1.76× slower |
| write | per doc | msgspec.json.Encoder.encode (typed) | 730.6 | 0.54 | 7781.5 | 0.129 | 0.129 | 0.130 | 7.4× faster |

haus typed against JSON with the same schema (Python): the validators and the writer are built from the JSON Schema convert derives from the haus schema (`corpus/<source>.schema.json`). Before timing, every validator accepted every document and rejected 5 mutated (type), 5 mutated (missing); the typed haus write writes other text than the document (members in the schema's order, members it doesn't list dropped) for 4 documents, pydantic or msgspec writes other text than the document for 230. orjson 3.13.0, pydantic 2.14.3, msgspec 0.22.0.

| Task | Input | haus | JSON | JSON MB/s | haus MB/s | haus vs JSON |
|---|---|---|---|---:|---:|---:|
| typed (parse + check) | corpus | haus.parse_all + SchemaType.decode | json.loads | 110.6 | 26.9 | 3.6× slower |
| typed (parse + check) | corpus | haus.parse_all + SchemaType.decode | orjson.loads | 169.0 | 26.9 | 5.6× slower |
| typed (parse + check) | per doc | SchemaType.parse | json.loads | 79.6 | 48.5 | 1.45× slower |
| typed (parse + check) | per doc | SchemaType.parse | orjson.loads | 181.2 | 48.5 | 3.3× slower |
| typed (parse + check) | per doc | SchemaType.parse | pydantic TypeAdapter.validate_json (strict) | 30.2 | 48.5 | 1.82× faster |
| typed (parse + check) | per doc | SchemaType.parse | msgspec.json.Decoder(type).decode | 155.8 | 48.5 | 2.8× slower |
| typed write | per doc | SchemaType.canonical (typed) | json.dumps | 98.9 | 12.4 | 7.0× slower |
| typed write | per doc | SchemaType.canonical (typed) | orjson.dumps | 1005.8 | 12.4 | 71.3× slower |
| typed write | per doc | SchemaType.canonical (typed) | pydantic TypeAdapter.dump_json (typed) | 56.0 | 12.4 | 4.0× slower |
| typed write | per doc | SchemaType.canonical (typed) | msgspec.json.Encoder.encode (typed) | 730.6 | 12.4 | 51.8× slower |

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
| parse | corpus | 74.8 | 2.7× slower | 68.0 | 1.69× slower |
| parse | per doc | 78.7 | 2.5× slower | 64.4 | 1.39× slower |
| typed | corpus | 56.6 | 3.5× slower | 47.4 | 2.4× slower |
| typed | per doc | 84.0 | 2.3× slower | 61.1 | 1.47× slower |
| write minimised | corpus | 107.4 | 2.7× slower |  |  |
| write minimised | per doc | 210.2 | 1.26× slower |  |  |
| write compact | per doc | 231.6 | 1.26× slower |  |  |
| write canonical | corpus |  |  | 249.3 | 2.3× faster |
| write canonical | per doc |  |  | 259.7 | 2.5× faster |

### TypeScript

AMD EPYC-Milan Processor (4 cores, 15 GB), linux 6.8.0-155-generic x64, node 26.13.1, GC between tasks: yes. tinybench 6.2.3, 2000 ms per task after 500 ms warm-up.
JSON.parse → JSON.stringify changed the text of 0 documents (numbers a JS number can't hold exactly).

| Task | Input | Implementation | MB/s | µs / doc | ops/s | mean ms | p75 ms | p99 ms | vs JSON |
|---|---|---|---:|---:|---:|---:|---:|---:|---|
| parse | corpus | JSON.parse | 200.8 | 23.59 | 240.1 | 4.176 | 4.140 | 4.942 | baseline |
| parse | corpus | haus parseAll | 74.8 | 63.16 | 95.8 | 11.179 | 12.962 | 27.682 | 2.7× slower |
| parse | per doc | JSON.parse | 196.9 | 24.05 | 235.1 | 4.258 | 4.256 | 4.551 | baseline |
| parse | per doc | haus parse | 78.7 | 59.95 | 101.0 | 10.611 | 11.570 | 29.353 | 2.5× slower |
| typed | corpus | JSON.parse + Zod | 84.1 | 56.32 | 100.5 | 9.968 | 10.281 | 10.900 | 2.4× slower |
| typed | corpus | JSON.parse + Ajv | 176.2 | 26.89 | 210.7 | 4.759 | 4.722 | 5.475 | 1.14× slower |
| typed | corpus | JSON.parse + TypeBox | 188.8 | 25.09 | 225.9 | 4.441 | 4.379 | 5.224 | 1.06× slower |
| typed | corpus | haus parseAll + decode | 56.6 | 83.44 | 69.9 | 14.768 | 14.272 | 41.140 | 3.5× slower |
| typed | per doc | JSON.parse + Zod | 88.6 | 53.49 | 105.7 | 9.467 | 9.517 | 10.102 | 2.2× slower |
| typed | per doc | JSON.parse + Ajv | 171.5 | 27.61 | 205.4 | 4.887 | 4.834 | 6.416 | 1.15× slower |
| typed | per doc | JSON.parse + TypeBox | 184.1 | 25.73 | 219.8 | 4.554 | 4.545 | 4.747 | 1.07× slower |
| typed | per doc | haus parse + decode (h.parse) | 84.0 | 56.18 | 113.3 | 9.944 | 11.900 | 25.053 | 2.3× slower |
| write | corpus | JSON.stringify | 288.2 | 16.44 | 345.0 | 2.909 | 2.880 | 3.742 | baseline |
| write | corpus | fast-json-stringify | 134.8 | 35.15 | 181.0 | 6.222 | 8.667 | 12.497 | 2.1× slower |
| write | corpus | haus format minimised | 107.4 | 43.99 | 140.2 | 7.786 | 7.478 | 17.682 | 2.7× slower |
| write | corpus | haus h.stringify minimised (typed) | 49.7 | 95.11 | 61.0 | 16.835 | 16.965 | 38.448 | 5.8× slower |
| write | per doc | JSON.stringify | 266.4 | 17.78 | 318.1 | 3.147 | 3.142 | 3.368 | baseline |
| write | per doc | fast-json-stringify | 175.6 | 26.97 | 211.7 | 4.773 | 4.835 | 6.675 | 1.52× slower |
| write | per doc | haus stringify minimised | 210.2 | 22.45 | 252.9 | 3.974 | 4.011 | 4.552 | 1.26× slower |
| write | per doc | haus h.stringify minimised (typed) | 114.7 | 41.14 | 140.7 | 7.282 | 7.074 | 14.037 | 2.3× slower |
| write | per doc | haus stringify compact | 231.6 | 22.43 | 253.5 | 3.969 | 4.002 | 5.303 | 1.26× slower |

haus typed against JSON with the same schema (TypeScript): the validators and the writer are built from the JSON Schema convert derives from the haus schema (`corpus/<source>.schema.json`). Before timing, every validator accepted every document and rejected 5 mutated (type), 5 mutated (missing), 5 mutated (enum), 0 mutated (format); the typed haus write writes other text than the document (members in the schema's order, members it doesn't list dropped) for 177 documents, fast-json-stringify writes other text than JSON.stringify for 177. zod 4.6.7, ajv 8.20.0, ajv-formats 3.0.1, typebox 1.4.4, fast-json-stringify 7.3.1.

| Task | Input | haus | JSON | JSON MB/s | haus MB/s | haus vs JSON |
|---|---|---|---|---:|---:|---:|
| typed (parse + check) | corpus | haus parseAll + decode | JSON.parse | 200.8 | 56.6 | 3.5× slower |
| typed (parse + check) | corpus | haus parseAll + decode | JSON.parse + Zod | 84.1 | 56.6 | 1.48× slower |
| typed (parse + check) | corpus | haus parseAll + decode | JSON.parse + Ajv | 176.2 | 56.6 | 3.1× slower |
| typed (parse + check) | corpus | haus parseAll + decode | JSON.parse + TypeBox | 188.8 | 56.6 | 3.3× slower |
| typed (parse + check) | per doc | haus parse + decode (h.parse) | JSON.parse | 196.9 | 84.0 | 2.3× slower |
| typed (parse + check) | per doc | haus parse + decode (h.parse) | JSON.parse + Zod | 88.6 | 84.0 | 1.05× slower |
| typed (parse + check) | per doc | haus parse + decode (h.parse) | JSON.parse + Ajv | 171.5 | 84.0 | 2.0× slower |
| typed (parse + check) | per doc | haus parse + decode (h.parse) | JSON.parse + TypeBox | 184.1 | 84.0 | 2.2× slower |
| typed write | corpus | haus h.stringify minimised (typed) | JSON.stringify | 288.2 | 49.7 | 5.8× slower |
| typed write | corpus | haus h.stringify minimised (typed) | fast-json-stringify | 134.8 | 49.7 | 2.7× slower |
| typed write | per doc | haus h.stringify minimised (typed) | JSON.stringify | 266.4 | 114.7 | 2.3× slower |
| typed write | per doc | haus h.stringify minimised (typed) | fast-json-stringify | 175.6 | 114.7 | 1.53× slower |

### Python

AMD EPYC-Milan Processor (4 cores, 15 GB), linux 6.8.0-155-generic x64, CPython 3.14.10, GC between tasks: yes. time.perf_counter_ns (equal batches), 3000 ms per task after 500 ms warm-up.
p75 and p99 are over the samples (each the mean of a batch of calls). The Python binding has no compact or minimised writer yet: haus's write is `haus.canonical` (minimised, keys sorted). json.loads → json.dumps wrote 0 documents back as another document (numbers as float).

| Task | Input | Implementation | MB/s | µs / doc | ops/s | mean ms | p75 ms | p99 ms | vs JSON |
|---|---|---|---:|---:|---:|---:|---:|---:|---|
| parse | corpus | json.loads | 115.1 | 41.15 | 137.3 | 7.283 | 6.917 | 9.169 | baseline |
| parse | corpus | orjson.loads | 248.1 | 19.10 | 295.9 | 3.380 | 3.983 | 4.388 | 2.2× faster |
| parse | corpus | haus.parse_all | 68.0 | 69.44 | 81.4 | 12.292 | 12.806 | 14.107 | 1.69× slower |
| parse | per doc | json.loads | 90.1 | 52.57 | 107.5 | 9.304 | 9.227 | 11.041 | baseline |
| parse | per doc | orjson.loads | 172.4 | 27.47 | 205.7 | 4.863 | 5.152 | 5.321 | 1.91× faster |
| parse | per doc | haus.parse | 64.4 | 73.27 | 77.1 | 12.969 | 12.678 | 15.299 | 1.39× slower |
| typed | corpus | haus.parse_all + SchemaType.decode | 47.4 | 99.65 | 56.7 | 17.639 | 17.437 | 21.485 | 2.4× slower |
| typed | per doc | SchemaType.parse | 61.1 | 77.26 | 73.1 | 13.675 | 15.324 | 15.475 | 1.47× slower |
| typed | per doc | pydantic TypeAdapter.validate_json (strict) | 113.7 | 41.67 | 135.6 | 7.376 | 7.908 | 8.030 | 1.26× faster |
| typed | per doc | msgspec.json.Decoder(type).decode | 167.5 | 28.28 | 199.8 | 5.005 | 5.331 | 5.488 | 1.86× faster |
| write | corpus | json.dumps | 110.3 | 42.94 | 131.6 | 7.601 | 7.614 | 7.628 | baseline |
| write | corpus | orjson.dumps | 933.0 | 5.08 | 1112.7 | 0.899 | 0.899 | 0.913 | 8.5× faster |
| write | corpus | haus.canonical (each, a stream) | 249.3 | 18.94 | 298.2 | 3.353 | 3.361 | 3.470 | 2.3× faster |
| write | per doc | json.dumps | 103.0 | 45.98 | 122.9 | 8.139 | 8.148 | 8.166 | baseline |
| write | per doc | orjson.dumps | 909.6 | 5.21 | 1085.0 | 0.922 | 0.923 | 0.925 | 8.8× faster |
| write | per doc | haus.canonical | 259.7 | 18.18 | 310.8 | 3.217 | 3.233 | 3.249 | 2.5× faster |
| write | per doc | SchemaType.canonical (typed) | 13.2 | 357.44 | 15.8 | 63.266 | 63.566 | 64.322 | 7.8× slower |
| write | per doc | pydantic TypeAdapter.dump_json (typed) | 258.7 | 18.31 | 308.5 | 3.241 | 3.246 | 3.247 | 2.5× faster |
| write | per doc | msgspec.json.Encoder.encode (typed) | 570.1 | 8.31 | 679.9 | 1.471 | 1.473 | 1.475 | 5.5× faster |

haus typed against JSON with the same schema (Python): the validators and the writer are built from the JSON Schema convert derives from the haus schema (`corpus/<source>.schema.json`). Before timing, every validator accepted every document and rejected 5 mutated (type), 5 mutated (missing), 5 mutated (enum); the typed haus write writes other text than the document (members in the schema's order, members it doesn't list dropped) for 0 documents, pydantic or msgspec writes other text than the document for 177. orjson 3.13.0, pydantic 2.14.3, msgspec 0.22.0.

| Task | Input | haus | JSON | JSON MB/s | haus MB/s | haus vs JSON |
|---|---|---|---|---:|---:|---:|
| typed (parse + check) | corpus | haus.parse_all + SchemaType.decode | json.loads | 115.1 | 47.4 | 2.4× slower |
| typed (parse + check) | corpus | haus.parse_all + SchemaType.decode | orjson.loads | 248.1 | 47.4 | 5.2× slower |
| typed (parse + check) | per doc | SchemaType.parse | json.loads | 90.1 | 61.1 | 1.47× slower |
| typed (parse + check) | per doc | SchemaType.parse | orjson.loads | 172.4 | 61.1 | 2.8× slower |
| typed (parse + check) | per doc | SchemaType.parse | pydantic TypeAdapter.validate_json (strict) | 113.7 | 61.1 | 1.85× slower |
| typed (parse + check) | per doc | SchemaType.parse | msgspec.json.Decoder(type).decode | 167.5 | 61.1 | 2.7× slower |
| typed write | per doc | SchemaType.canonical (typed) | json.dumps | 103.0 | 13.2 | 7.8× slower |
| typed write | per doc | SchemaType.canonical (typed) | orjson.dumps | 909.6 | 13.2 | 68.6× slower |
| typed write | per doc | SchemaType.canonical (typed) | pydantic TypeAdapter.dump_json (typed) | 258.7 | 13.2 | 19.5× slower |
| typed write | per doc | SchemaType.canonical (typed) | msgspec.json.Encoder.encode (typed) | 570.1 | 13.2 | 43.0× slower |

