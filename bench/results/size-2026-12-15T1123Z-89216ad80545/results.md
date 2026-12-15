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

## Tokens

Tokenizers (tokenizers.js, no special tokens added):

| Name | Stands for | Hub repository @ revision | Vocabulary |
|---|---|---|---:|
| o200k | OpenAI GPT-4o, GPT-5.x (o200k_base) | Xenova/gpt-4o @ `7956d98f2a83` | 200000 |
| gemma4 | Google Gemma 4 (closest public proxy for Gemini) | google/gemma-4-31B-it @ `842da3794eaa` | 262144 |
| qwen3.8 | Alibaba Qwen 3.8 | Qwen/Qwen3.8-27B @ `37561816e66b` | 248077 |
| deepseek-v4 | DeepSeek V4 | deepseek-ai/DeepSeek-V4-Pro-0813 @ `72e1d3230f6c` | 129280 |

**haus minimised / JSON minified (idiomatic, enums as tags)**

| Tokenizer | haus tokens | JSON tokens | total | median | geomean | docs where haus is larger |
|---|---:|---:|---:|---:|---:|---:|
| o200k | 234682 | 234178 | 1.002 (+0.2%) | 1.000 | 1.008 | 43% |
| gemma4 | 300867 | 299216 | 1.006 (+0.6%) | 1.004 | 1.012 | 54% |
| qwen3.8 | 252229 | 251533 | 1.003 (+0.3%) | 1.000 | 1.009 | 46% |
| deepseek-v4 | 259615 | 258640 | 1.004 (+0.4%) | 1.000 | 1.009 | 44% |
| **average** |  |  | **1.004 (+0.4%)** | **1.001** | **1.010** | 47% |

**haus compact / JSON minified**

| Tokenizer | haus tokens | JSON tokens | total | median | geomean | docs where haus is larger |
|---|---:|---:|---:|---:|---:|---:|
| o200k | 248339 | 234178 | 1.060 (+6.0%) | 1.085 | 1.095 | 96% |
| gemma4 | 314158 | 299216 | 1.050 (+5.0%) | 1.066 | 1.078 | 97% |
| qwen3.8 | 266173 | 251533 | 1.058 (+5.8%) | 1.079 | 1.089 | 96% |
| deepseek-v4 | 270578 | 258640 | 1.046 (+4.6%) | 1.064 | 1.074 | 93% |
| **average** |  |  | **1.054 (+5.4%)** | **1.073** | **1.084** | 96% |

**haus pretty / JSON pretty (2 spaces)**

| Tokenizer | haus tokens | JSON tokens | total | median | geomean | docs where haus is larger |
|---|---:|---:|---:|---:|---:|---:|
| o200k | 270789 | 287330 | 0.942 (−5.8%) | 0.936 | 0.932 | 3% |
| gemma4 | 358171 | 372061 | 0.963 (−3.7%) | 0.957 | 0.954 | 4% |
| qwen3.8 | 309269 | 324968 | 0.952 (−4.8%) | 0.947 | 0.948 | 4% |
| deepseek-v4 | 294259 | 312410 | 0.942 (−5.8%) | 0.935 | 0.929 | 3% |
| **average** |  |  | **0.950 (−5.0%)** | **0.944** | **0.941** | 4% |

**haus minimised, enums as strings / JSON minified**

| Tokenizer | haus tokens | JSON tokens | total | median | geomean | docs where haus is larger |
|---|---:|---:|---:|---:|---:|---:|
| o200k | 234889 | 234178 | 1.003 (+0.3%) | 1.000 | 1.011 | 44% |
| gemma4 | 301050 | 299216 | 1.006 (+0.6%) | 1.005 | 1.015 | 56% |
| qwen3.8 | 252449 | 251533 | 1.004 (+0.4%) | 1.000 | 1.012 | 48% |
| deepseek-v4 | 259869 | 258640 | 1.005 (+0.5%) | 1.000 | 1.013 | 46% |
| **average** |  |  | **1.004 (+0.4%)** | **1.001** | **1.013** | 48% |

**haus pretty, enums as strings / JSON pretty**

| Tokenizer | haus tokens | JSON tokens | total | median | geomean | docs where haus is larger |
|---|---:|---:|---:|---:|---:|---:|
| o200k | 271425 | 287330 | 0.945 (−5.5%) | 0.939 | 0.939 | 3% |
| gemma4 | 358876 | 372061 | 0.965 (−3.5%) | 0.960 | 0.961 | 4% |
| qwen3.8 | 309901 | 324968 | 0.954 (−4.6%) | 0.950 | 0.954 | 5% |
| deepseek-v4 | 294948 | 312410 | 0.944 (−5.6%) | 0.938 | 0.936 | 3% |
| **average** |  |  | **0.952 (−4.8%)** | **0.947** | **0.947** | 4% |

**plain haus minimised (no schema) / JSON minified**

| Tokenizer | haus tokens | JSON tokens | total | median | geomean | docs where haus is larger |
|---|---:|---:|---:|---:|---:|---:|
| o200k | 230703 | 234178 | 0.985 (−1.5%) | 0.985 | 0.985 | 4% |
| gemma4 | 296667 | 299216 | 0.991 (−0.9%) | 0.996 | 0.995 | 13% |
| qwen3.8 | 248311 | 251533 | 0.987 (−1.3%) | 0.991 | 0.989 | 11% |
| deepseek-v4 | 255462 | 258640 | 0.988 (−1.2%) | 0.988 | 0.987 | 1% |
| **average** |  |  | **0.988 (−1.2%)** | **0.990** | **0.989** | 7% |

**plain haus pretty (no schema) / JSON pretty**

| Tokenizer | haus tokens | JSON tokens | total | median | geomean | docs where haus is larger |
|---|---:|---:|---:|---:|---:|---:|
| o200k | 268509 | 287330 | 0.934 (−6.6%) | 0.927 | 0.926 | 0% |
| gemma4 | 355682 | 372061 | 0.956 (−4.4%) | 0.950 | 0.950 | 1% |
| qwen3.8 | 306956 | 324968 | 0.945 (−5.5%) | 0.940 | 0.943 | 2% |
| deepseek-v4 | 291841 | 312410 | 0.934 (−6.6%) | 0.926 | 0.923 | 0% |
| **average** |  |  | **0.942 (−5.8%)** | **0.936** | **0.935** | 1% |

**typed haus / plain haus, minimised (what the schema's types cost or save)**

| Tokenizer | haus tokens | JSON tokens | total | median | geomean | docs where haus is larger |
|---|---:|---:|---:|---:|---:|---:|
| o200k | 234682 | 230703 | 1.017 (+1.7%) | 1.014 | 1.024 | 61% |
| gemma4 | 300867 | 296667 | 1.014 (+1.4%) | 1.012 | 1.017 | 61% |
| qwen3.8 | 252229 | 248311 | 1.016 (+1.6%) | 1.012 | 1.020 | 62% |
| deepseek-v4 | 259615 | 255462 | 1.016 (+1.6%) | 1.013 | 1.022 | 61% |
| **average** |  |  | **1.016 (+1.6%)** | **1.013** | **1.021** | 61% |

## The documents as one stream

All documents as one file: JSON Lines (minified JSON, one per line) against a haus stream (minimised, every item followed by `,` and a line feed; spec §6, §11).

| Measure | haus stream | plain haus stream | JSON Lines | haus / JSON | plain / JSON |
|---|---:|---:|---:|---:|---:|
| bytes | 792609 | 780156 | 813822 | 0.974 (−2.6%) | 0.959 (−4.1%) |
| tokens, o200k | 234664 | 230674 | 234189 | 1.002 (+0.2%) | 0.985 (−1.5%) |
| tokens, gemma4 | 301479 | 297238 | 299748 | 1.006 (+0.6%) | 0.992 (−0.8%) |
| tokens, qwen3.8 | 252855 | 248889 | 252065 | 1.003 (+0.3%) | 0.987 (−1.3%) |
| tokens, deepseek-v4 | 259723 | 255528 | 258692 | 1.004 (+0.4%) | 0.988 (−1.2%) |

## Compressed

Bytes after compression (node:zlib of Node.js/26; other runtimes' builds give slightly other sizes): each document alone (the sum over documents; small documents compress badly), and all documents as one stream (JSON Lines and a haus stream; for pretty, the texts one after the other). Ratios are haus / JSON; plain is plain haus (no schema).

| Codec | JSON min, per doc | haus min, per doc | haus / JSON | plain / JSON | JSON Lines | haus stream | haus / JSON | plain / JSON | pretty, per doc: haus / JSON | pretty, stream: haus / JSON |
|---|---:|---:|---:|---:|---:|---:|---:|---:|---:|---:|
| none | 813290 | 791545 | 0.973 (−2.7%) | 0.958 (−4.2%) | 813822 | 792609 | 0.974 (−2.6%) | 0.959 (−4.1%) | 0.983 (−1.7%) | 0.984 (−1.6%) |
| gzip 6 | 220564 | 221538 | 1.004 (+0.4%) | 0.978 (−2.2%) | 93514 | 94917 | 1.015 (+1.5%) | 0.988 (−1.2%) | 1.018 (+1.8%) | 1.013 (+1.3%) |
| gzip 9 | 219773 | 220748 | 1.004 (+0.4%) | 0.978 (−2.2%) | 92746 | 94164 | 1.015 (+1.5%) | 0.988 (−1.2%) | 1.019 (+1.9%) | 1.018 (+1.8%) |
| brotli 4 | 211914 | 212513 | 1.003 (+0.3%) | 0.976 (−2.4%) | 74355 | 75175 | 1.011 (+1.1%) | 0.989 (−1.1%) | 1.012 (+1.2%) | 1.021 (+2.1%) |
| brotli 11 | 184753 | 186239 | 1.008 (+0.8%) | 0.981 (−1.9%) | 60333 | 61635 | 1.022 (+2.2%) | 0.996 (−0.4%) | 1.022 (+2.2%) | 1.018 (+1.8%) |
| zstd 3 | 225192 | 224838 | 0.998 (−0.2%) | 0.972 (−2.8%) | 80466 | 81209 | 1.009 (+0.9%) | 0.983 (−1.7%) | 1.011 (+1.1%) | 1.013 (+1.3%) |

# haus vs JSON: vega-lite

Source: https://github.com/vega/vega-lite @ `e415f441845e`, `examples/specs/*.vl.json` (BSD-3-Clause). Category: Config.
633 specifications; 628 documents (skipped: 5 same JSON as another file).
Round trip: **625 documents measured**, 3 excluded (they don't match the source's own schema).

Most common reasons for exclusion:

| Reason | Documents |
|---|---:|
| no case of the union has these keys | 3 |

Schema (`vega-lite.schema.haus`), types reachable from the documents:

| Type | Count |
|---|---:|
| any | 1145 |
| maybe | 190 |
| float | 132 |
| record | 122 |
| bool | 82 |
| string | 80 |
| array | 74 |
| enum | 35 |
| variant | 8 |
| map | 2 |

Unions reachable from the documents (oneOf/anyOf, each converted once): 8 closed variants (0 by an OpenAPI discriminator, 0 by a const property, 8 by required keys), 1122 `Any` (51 of non-records, 1041 mixing records and other types, 30 of records not told apart by keys, 0 of records whose tags collide). In the whole schema (every named type converted): 42 closed variants (0 by an OpenAPI discriminator, 3 by a const property, 39 by required keys), 1497 `Any` (82 of non-records, 1375 mixing records and other types, 40 of records not told apart by keys, 0 of records whose tags collide).

Converter decisions: Any: union mixing records and other types (string | ExprRef, …): 1041; enum: 35; Maybe: 190; record: 122; Any: several types: 5; Any: union of non-records (string | number, …): 51; Any: only null: 14; Any: union of records not told apart by required keys: 30; Map: 1; Any: no type: 3; variant (records told apart by required keys): 8; Map Any (free-form object): 1. Members kept that the schema doesn't list: 5.

## Size (bytes, UTF-8)

| Comparison | haus | JSON | total | median | geomean | docs where haus is larger |
|---|---:|---:|---:|---:|---:|---:|
| haus minimised / JSON minified (idiomatic, enums as tags) | 374408 | 396128 | 0.945 (−5.5%) | 0.934 | 0.939 | 14% |
| haus compact / JSON minified | 435171 | 396128 | 1.099 (+9.9%) | 1.076 | 1.093 | 100% |
| haus pretty / JSON pretty (2 spaces) | 701914 | 709670 | 0.989 (−1.1%) | 0.977 | 0.985 | 23% |
| haus minimised, enums as strings / JSON minified | 374625 | 396128 | 0.946 (−5.4%) | 0.935 | 0.939 | 14% |
| haus pretty, enums as strings / JSON pretty | 702131 | 709670 | 0.989 (−1.1%) | 0.977 | 0.985 | 23% |
| plain haus minimised (no schema) / JSON minified | 352726 | 396128 | 0.890 (−11.0%) | 0.893 | 0.889 | 0% |
| plain haus pretty (no schema) / JSON pretty | 677297 | 709670 | 0.954 (−4.6%) | 0.951 | 0.952 | 0% |
| typed haus / plain haus, minimised (what the schema's types cost or save) | 374408 | 352726 | 1.061 (+6.1%) | 1.034 | 1.056 | 100% |

## Tokens

Tokenizers (tokenizers.js, no special tokens added):

| Name | Stands for | Hub repository @ revision | Vocabulary |
|---|---|---|---:|
| o200k | OpenAI GPT-4o, GPT-5.x (o200k_base) | Xenova/gpt-4o @ `7956d98f2a83` | 200000 |
| gemma4 | Google Gemma 4 (closest public proxy for Gemini) | google/gemma-4-31B-it @ `842da3794eaa` | 262144 |
| qwen3.8 | Alibaba Qwen 3.8 | Qwen/Qwen3.8-27B @ `37561816e66b` | 248077 |
| deepseek-v4 | DeepSeek V4 | deepseek-ai/DeepSeek-V4-Pro-0813 @ `72e1d3230f6c` | 129280 |

**haus minimised / JSON minified (idiomatic, enums as tags)**

| Tokenizer | haus tokens | JSON tokens | total | median | geomean | docs where haus is larger |
|---|---:|---:|---:|---:|---:|---:|
| o200k | 121788 | 119823 | 1.016 (+1.6%) | 1.007 | 1.015 | 54% |
| gemma4 | 134995 | 131142 | 1.029 (+2.9%) | 1.014 | 1.025 | 65% |
| qwen3.8 | 131862 | 126855 | 1.039 (+3.9%) | 1.038 | 1.045 | 90% |
| deepseek-v4 | 127173 | 125628 | 1.012 (+1.2%) | 1.000 | 1.011 | 45% |
| **average** |  |  | **1.024 (+2.4%)** | **1.015** | **1.024** | 63% |

**haus compact / JSON minified**

| Tokenizer | haus tokens | JSON tokens | total | median | geomean | docs where haus is larger |
|---|---:|---:|---:|---:|---:|---:|
| o200k | 151714 | 119823 | 1.266 (+26.6%) | 1.259 | 1.266 | 100% |
| gemma4 | 163750 | 131142 | 1.249 (+24.9%) | 1.247 | 1.258 | 100% |
| qwen3.8 | 161903 | 126855 | 1.276 (+27.6%) | 1.288 | 1.296 | 100% |
| deepseek-v4 | 155500 | 125628 | 1.238 (+23.8%) | 1.228 | 1.237 | 100% |
| **average** |  |  | **1.257 (+25.7%)** | **1.255** | **1.264** | 100% |

**haus pretty / JSON pretty (2 spaces)**

| Tokenizer | haus tokens | JSON tokens | total | median | geomean | docs where haus is larger |
|---|---:|---:|---:|---:|---:|---:|
| o200k | 193588 | 210782 | 0.918 (−8.2%) | 0.912 | 0.915 | 0% |
| gemma4 | 243582 | 258051 | 0.944 (−5.6%) | 0.935 | 0.938 | 0% |
| qwen3.8 | 242114 | 256775 | 0.943 (−5.7%) | 0.933 | 0.937 | 0% |
| deepseek-v4 | 196279 | 214009 | 0.917 (−8.3%) | 0.910 | 0.913 | 0% |
| **average** |  |  | **0.931 (−6.9%)** | **0.922** | **0.926** | 0% |

**haus minimised, enums as strings / JSON minified**

| Tokenizer | haus tokens | JSON tokens | total | median | geomean | docs where haus is larger |
|---|---:|---:|---:|---:|---:|---:|
| o200k | 121848 | 119823 | 1.017 (+1.7%) | 1.007 | 1.016 | 54% |
| gemma4 | 135026 | 131142 | 1.030 (+3.0%) | 1.014 | 1.025 | 65% |
| qwen3.8 | 131931 | 126855 | 1.040 (+4.0%) | 1.038 | 1.045 | 90% |
| deepseek-v4 | 127208 | 125628 | 1.013 (+1.3%) | 1.000 | 1.011 | 45% |
| **average** |  |  | **1.025 (+2.5%)** | **1.015** | **1.024** | 64% |

**haus pretty, enums as strings / JSON pretty**

| Tokenizer | haus tokens | JSON tokens | total | median | geomean | docs where haus is larger |
|---|---:|---:|---:|---:|---:|---:|
| o200k | 193685 | 210782 | 0.919 (−8.1%) | 0.912 | 0.915 | 0% |
| gemma4 | 243654 | 258051 | 0.944 (−5.6%) | 0.935 | 0.939 | 0% |
| qwen3.8 | 242206 | 256775 | 0.943 (−5.7%) | 0.933 | 0.937 | 0% |
| deepseek-v4 | 196347 | 214009 | 0.917 (−8.3%) | 0.910 | 0.913 | 0% |
| **average** |  |  | **0.931 (−6.9%)** | **0.923** | **0.926** | 0% |

**plain haus minimised (no schema) / JSON minified**

| Tokenizer | haus tokens | JSON tokens | total | median | geomean | docs where haus is larger |
|---|---:|---:|---:|---:|---:|---:|
| o200k | 116003 | 119823 | 0.968 (−3.2%) | 0.968 | 0.966 | 0% |
| gemma4 | 129298 | 131142 | 0.986 (−1.4%) | 0.979 | 0.979 | 6% |
| qwen3.8 | 126081 | 126855 | 0.994 (−0.6%) | 1.000 | 0.996 | 33% |
| deepseek-v4 | 121197 | 125628 | 0.965 (−3.5%) | 0.965 | 0.963 | 0% |
| **average** |  |  | **0.978 (−2.2%)** | **0.978** | **0.976** | 10% |

**plain haus pretty (no schema) / JSON pretty**

| Tokenizer | haus tokens | JSON tokens | total | median | geomean | docs where haus is larger |
|---|---:|---:|---:|---:|---:|---:|
| o200k | 188980 | 210782 | 0.897 (−10.3%) | 0.891 | 0.893 | 0% |
| gemma4 | 238894 | 258051 | 0.926 (−7.4%) | 0.918 | 0.920 | 0% |
| qwen3.8 | 237471 | 256775 | 0.925 (−7.5%) | 0.916 | 0.919 | 0% |
| deepseek-v4 | 191491 | 214009 | 0.895 (−10.5%) | 0.889 | 0.891 | 0% |
| **average** |  |  | **0.910 (−9.0%)** | **0.904** | **0.906** | 0% |

**typed haus / plain haus, minimised (what the schema's types cost or save)**

| Tokenizer | haus tokens | JSON tokens | total | median | geomean | docs where haus is larger |
|---|---:|---:|---:|---:|---:|---:|
| o200k | 121788 | 116003 | 1.050 (+5.0%) | 1.038 | 1.051 | 100% |
| gemma4 | 134995 | 129298 | 1.044 (+4.4%) | 1.035 | 1.047 | 100% |
| qwen3.8 | 131862 | 126081 | 1.046 (+4.6%) | 1.038 | 1.049 | 100% |
| deepseek-v4 | 127173 | 121197 | 1.049 (+4.9%) | 1.037 | 1.049 | 100% |
| **average** |  |  | **1.047 (+4.7%)** | **1.037** | **1.049** | 100% |

## The documents as one stream

All documents as one file: JSON Lines (minified JSON, one per line) against a haus stream (minimised, every item followed by `,` and a line feed; spec §6, §11).

| Measure | haus stream | plain haus stream | JSON Lines | haus / JSON | plain / JSON |
|---|---:|---:|---:|---:|---:|
| bytes | 375658 | 353976 | 396753 | 0.947 (−5.3%) | 0.892 (−10.8%) |
| tokens, o200k | 121694 | 115934 | 119829 | 1.016 (+1.6%) | 0.967 (−3.3%) |
| tokens, gemma4 | 135655 | 129957 | 131767 | 1.030 (+3.0%) | 0.986 (−1.4%) |
| tokens, qwen3.8 | 132619 | 126815 | 127480 | 1.040 (+4.0%) | 0.995 (−0.5%) |
| tokens, deepseek-v4 | 127645 | 121669 | 126084 | 1.012 (+1.2%) | 0.965 (−3.5%) |

## Compressed

Bytes after compression (node:zlib of Node.js/26; other runtimes' builds give slightly other sizes): each document alone (the sum over documents; small documents compress badly), and all documents as one stream (JSON Lines and a haus stream; for pretty, the texts one after the other). Ratios are haus / JSON; plain is plain haus (no schema).

| Codec | JSON min, per doc | haus min, per doc | haus / JSON | plain / JSON | JSON Lines | haus stream | haus / JSON | plain / JSON | pretty, per doc: haus / JSON | pretty, stream: haus / JSON |
|---|---:|---:|---:|---:|---:|---:|---:|---:|---:|---:|
| none | 396128 | 374408 | 0.945 (−5.5%) | 0.890 (−11.0%) | 396753 | 375658 | 0.947 (−5.3%) | 0.892 (−10.8%) | 0.989 (−1.1%) | 0.991 (−0.9%) |
| gzip 6 | 192692 | 195629 | 1.015 (+1.5%) | 0.965 (−3.5%) | 54949 | 55268 | 1.006 (+0.6%) | 0.975 (−2.5%) | 1.022 (+2.2%) | 1.000 (+0.0%) |
| gzip 9 | 192565 | 195517 | 1.015 (+1.5%) | 0.965 (−3.5%) | 54409 | 54831 | 1.008 (+0.8%) | 0.977 (−2.3%) | 1.022 (+2.2%) | 1.011 (+1.1%) |
| brotli 4 | 185266 | 186648 | 1.007 (+0.7%) | 0.956 (−4.4%) | 51643 | 51611 | 0.999 (−0.1%) | 0.974 (−2.6%) | 1.013 (+1.3%) | 0.978 (−2.2%) |
| brotli 11 | 157539 | 163331 | 1.037 (+3.7%) | 0.976 (−2.4%) | 38905 | 39530 | 1.016 (+1.6%) | 0.991 (−0.9%) | 1.038 (+3.8%) | 1.009 (+0.9%) |
| zstd 3 | 195535 | 195561 | 1.000 (+0.0%) | 0.951 (−4.9%) | 57092 | 56422 | 0.988 (−1.2%) | 0.962 (−3.8%) | 1.004 (+0.4%) | 0.965 (−3.5%) |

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

## Tokens

Tokenizers (tokenizers.js, no special tokens added):

| Name | Stands for | Hub repository @ revision | Vocabulary |
|---|---|---|---:|
| o200k | OpenAI GPT-4o, GPT-5.x (o200k_base) | Xenova/gpt-4o @ `7956d98f2a83` | 200000 |
| gemma4 | Google Gemma 4 (closest public proxy for Gemini) | google/gemma-4-31B-it @ `842da3794eaa` | 262144 |
| qwen3.8 | Alibaba Qwen 3.8 | Qwen/Qwen3.8-27B @ `37561816e66b` | 248077 |
| deepseek-v4 | DeepSeek V4 | deepseek-ai/DeepSeek-V4-Pro-0813 @ `72e1d3230f6c` | 129280 |

**haus minimised / JSON minified (idiomatic, enums as tags)**

| Tokenizer | haus tokens | JSON tokens | total | median | geomean | docs where haus is larger |
|---|---:|---:|---:|---:|---:|---:|
| o200k | 25580 | 26712 | 0.958 (−4.2%) | 0.949 | 0.941 | 0% |
| gemma4 | 27401 | 28078 | 0.976 (−2.4%) | 0.962 | 0.959 | 7% |
| qwen3.8 | 26414 | 26625 | 0.992 (−0.8%) | 0.977 | 0.976 | 32% |
| deepseek-v4 | 27284 | 28604 | 0.954 (−4.6%) | 0.944 | 0.940 | 0% |
| **average** |  |  | **0.970 (−3.0%)** | **0.958** | **0.954** | 10% |

**haus compact / JSON minified**

| Tokenizer | haus tokens | JSON tokens | total | median | geomean | docs where haus is larger |
|---|---:|---:|---:|---:|---:|---:|
| o200k | 30600 | 26712 | 1.146 (+14.6%) | 1.155 | 1.147 | 100% |
| gemma4 | 32591 | 28078 | 1.161 (+16.1%) | 1.175 | 1.168 | 100% |
| qwen3.8 | 31460 | 26625 | 1.182 (+18.2%) | 1.200 | 1.185 | 100% |
| deepseek-v4 | 32035 | 28604 | 1.120 (+12.0%) | 1.130 | 1.123 | 99% |
| **average** |  |  | **1.152 (+15.2%)** | **1.165** | **1.156** | 100% |

**haus pretty / JSON pretty (2 spaces)**

| Tokenizer | haus tokens | JSON tokens | total | median | geomean | docs where haus is larger |
|---|---:|---:|---:|---:|---:|---:|
| o200k | 39300 | 45320 | 0.867 (−13.3%) | 0.855 | 0.853 | 0% |
| gemma4 | 49228 | 55104 | 0.893 (−10.7%) | 0.881 | 0.878 | 0% |
| qwen3.8 | 48071 | 54101 | 0.889 (−11.1%) | 0.876 | 0.874 | 0% |
| deepseek-v4 | 40477 | 46694 | 0.867 (−13.3%) | 0.853 | 0.853 | 0% |
| **average** |  |  | **0.879 (−12.1%)** | **0.866** | **0.865** | 0% |

**haus minimised, enums as strings / JSON minified**

| Tokenizer | haus tokens | JSON tokens | total | median | geomean | docs where haus is larger |
|---|---:|---:|---:|---:|---:|---:|
| o200k | 25580 | 26712 | 0.958 (−4.2%) | 0.949 | 0.941 | 0% |
| gemma4 | 27401 | 28078 | 0.976 (−2.4%) | 0.962 | 0.959 | 7% |
| qwen3.8 | 26414 | 26625 | 0.992 (−0.8%) | 0.977 | 0.976 | 32% |
| deepseek-v4 | 27284 | 28604 | 0.954 (−4.6%) | 0.944 | 0.940 | 0% |
| **average** |  |  | **0.970 (−3.0%)** | **0.958** | **0.954** | 10% |

**haus pretty, enums as strings / JSON pretty**

| Tokenizer | haus tokens | JSON tokens | total | median | geomean | docs where haus is larger |
|---|---:|---:|---:|---:|---:|---:|
| o200k | 39300 | 45320 | 0.867 (−13.3%) | 0.855 | 0.853 | 0% |
| gemma4 | 49228 | 55104 | 0.893 (−10.7%) | 0.881 | 0.878 | 0% |
| qwen3.8 | 48071 | 54101 | 0.889 (−11.1%) | 0.876 | 0.874 | 0% |
| deepseek-v4 | 40477 | 46694 | 0.867 (−13.3%) | 0.853 | 0.853 | 0% |
| **average** |  |  | **0.879 (−12.1%)** | **0.866** | **0.865** | 0% |

**plain haus minimised (no schema) / JSON minified**

| Tokenizer | haus tokens | JSON tokens | total | median | geomean | docs where haus is larger |
|---|---:|---:|---:|---:|---:|---:|
| o200k | 26297 | 26712 | 0.984 (−1.6%) | 0.984 | 0.979 | 6% |
| gemma4 | 28118 | 28078 | 1.001 (+0.1%) | 1.000 | 0.997 | 35% |
| qwen3.8 | 27131 | 26625 | 1.019 (+1.9%) | 1.013 | 1.015 | 60% |
| deepseek-v4 | 28001 | 28604 | 0.979 (−2.1%) | 0.980 | 0.977 | 0% |
| **average** |  |  | **0.996 (−0.4%)** | **0.994** | **0.992** | 25% |

**plain haus pretty (no schema) / JSON pretty**

| Tokenizer | haus tokens | JSON tokens | total | median | geomean | docs where haus is larger |
|---|---:|---:|---:|---:|---:|---:|
| o200k | 40495 | 45320 | 0.894 (−10.6%) | 0.887 | 0.890 | 0% |
| gemma4 | 50662 | 55104 | 0.919 (−8.1%) | 0.914 | 0.915 | 0% |
| qwen3.8 | 49505 | 54101 | 0.915 (−8.5%) | 0.909 | 0.912 | 0% |
| deepseek-v4 | 41672 | 46694 | 0.892 (−10.8%) | 0.886 | 0.889 | 0% |
| **average** |  |  | **0.905 (−9.5%)** | **0.899** | **0.901** | 0% |

**typed haus / plain haus, minimised (what the schema's types cost or save)**

| Tokenizer | haus tokens | JSON tokens | total | median | geomean | docs where haus is larger |
|---|---:|---:|---:|---:|---:|---:|
| o200k | 25580 | 26297 | 0.973 (−2.7%) | 0.965 | 0.961 | 0% |
| gemma4 | 27401 | 28118 | 0.975 (−2.5%) | 0.967 | 0.962 | 0% |
| qwen3.8 | 26414 | 27131 | 0.974 (−2.6%) | 0.966 | 0.962 | 0% |
| deepseek-v4 | 27284 | 28001 | 0.974 (−2.6%) | 0.967 | 0.963 | 0% |
| **average** |  |  | **0.974 (−2.6%)** | **0.966** | **0.962** | 0% |

## The documents as one stream

All documents as one file: JSON Lines (minified JSON, one per line) against a haus stream (minimised, every item followed by `,` and a line feed; spec §6, §11).

| Measure | haus stream | plain haus stream | JSON Lines | haus / JSON | plain / JSON |
|---|---:|---:|---:|---:|---:|
| bytes | 83349 | 85261 | 94246 | 0.884 (−11.6%) | 0.905 (−9.5%) |
| tokens, o200k | 25591 | 26308 | 26759 | 0.956 (−4.4%) | 0.983 (−1.7%) |
| tokens, gemma4 | 27737 | 28454 | 28317 | 0.980 (−2.0%) | 1.005 (+0.5%) |
| tokens, qwen3.8 | 26721 | 27438 | 26864 | 0.995 (−0.5%) | 1.021 (+2.1%) |
| tokens, deepseek-v4 | 27397 | 28114 | 28717 | 0.954 (−4.6%) | 0.979 (−2.1%) |

## Compressed

Bytes after compression (node:zlib of Node.js/26; other runtimes' builds give slightly other sizes): each document alone (the sum over documents; small documents compress badly), and all documents as one stream (JSON Lines and a haus stream; for pretty, the texts one after the other). Ratios are haus / JSON; plain is plain haus (no schema).

| Codec | JSON min, per doc | haus min, per doc | haus / JSON | plain / JSON | JSON Lines | haus stream | haus / JSON | plain / JSON | pretty, per doc: haus / JSON | pretty, stream: haus / JSON |
|---|---:|---:|---:|---:|---:|---:|---:|---:|---:|---:|
| none | 94007 | 82871 | 0.882 (−11.8%) | 0.902 (−9.8%) | 94246 | 83349 | 0.884 (−11.6%) | 0.905 (−9.5%) | 0.948 (−5.2%) | 0.951 (−4.9%) |
| gzip 6 | 56022 | 52733 | 0.941 (−5.9%) | 0.962 (−3.8%) | 14678 | 14378 | 0.980 (−2.0%) | 0.986 (−1.4%) | 0.946 (−5.4%) | 0.970 (−3.0%) |
| gzip 9 | 56021 | 52731 | 0.941 (−5.9%) | 0.962 (−3.8%) | 14607 | 14338 | 0.982 (−1.8%) | 0.986 (−1.4%) | 0.946 (−5.4%) | 0.979 (−2.1%) |
| brotli 4 | 53346 | 49777 | 0.933 (−6.7%) | 0.957 (−4.3%) | 15127 | 14700 | 0.972 (−2.8%) | 0.982 (−1.8%) | 0.935 (−6.5%) | 0.960 (−4.0%) |
| brotli 11 | 46817 | 44556 | 0.952 (−4.8%) | 0.974 (−2.6%) | 12502 | 12346 | 0.988 (−1.2%) | 0.990 (−1.0%) | 0.960 (−4.0%) | 0.981 (−1.9%) |
| zstd 3 | 55461 | 51430 | 0.927 (−7.3%) | 0.950 (−5.0%) | 16404 | 15578 | 0.950 (−5.0%) | 0.970 (−3.0%) | 0.935 (−6.5%) | 0.958 (−4.2%) |

# haus vs JSON: stripe

Source: https://github.com/stripe/openapi @ `af2d19d63ea4`, `openapi/fixtures3.json` (MIT). Category: ApiResponses.
181 fixtures; 173 documents (skipped: 2 same JSON as another fixture, 6 no component schema of the fixture's name).
Round trip: **173 documents measured**, 0 excluded (they don't match the source's own schema).

Schema (`stripe.schema.haus`), types reachable from the documents:

| Type | Count |
|---|---:|
| maybe | 2703 |
| string | 2391 |
| record | 1448 |
| enum | 1057 |
| int | 727 |
| bool | 410 |
| any | 399 |
| array | 319 |
| map | 106 |
| float | 24 |
| variant | 5 |

Unions reachable from the documents (oneOf/anyOf, each converted once): 5 closed variants (0 by an OpenAPI discriminator, 5 by a const property, 0 by required keys), 395 `Any` (0 of non-records, 321 mixing records and other types, 74 of records not told apart by keys, 0 of records whose tags collide). In the whole schema (every named type converted): 7 closed variants (0 by an OpenAPI discriminator, 7 by a const property, 0 by required keys), 396 `Any` (0 of non-records, 322 mixing records and other types, 74 of records not told apart by keys, 0 of records whose tags collide).

Converter decisions: Maybe: 2703; record: 1448; enum: 1057; Any: union mixing records and other types (string | ExprRef, …): 321; Map: 102; variant (const discriminator): 5; Map Any (free-form object): 4; Any: union of records not told apart by required keys: 74. Members kept that the schema doesn't list: 20.

## Size (bytes, UTF-8)

| Comparison | haus | JSON | total | median | geomean | docs where haus is larger |
|---|---:|---:|---:|---:|---:|---:|
| haus minimised / JSON minified (idiomatic, enums as tags) | 111111 | 118571 | 0.937 (−6.3%) | 0.921 | 0.917 | 4% |
| haus compact / JSON minified | 123083 | 118571 | 1.038 (+3.8%) | 1.016 | 1.016 | 61% |
| haus pretty / JSON pretty (2 spaces) | 151760 | 157277 | 0.965 (−3.5%) | 0.945 | 0.944 | 7% |
| haus minimised, enums as strings / JSON minified | 112848 | 118571 | 0.952 (−4.8%) | 0.940 | 0.939 | 5% |
| haus pretty, enums as strings / JSON pretty | 153497 | 157277 | 0.976 (−2.4%) | 0.958 | 0.962 | 9% |
| plain haus minimised (no schema) / JSON minified | 108245 | 118571 | 0.913 (−8.7%) | 0.914 | 0.913 | 0% |
| plain haus pretty (no schema) / JSON pretty | 148047 | 157277 | 0.941 (−5.9%) | 0.938 | 0.939 | 0% |
| typed haus / plain haus, minimised (what the schema's types cost or save) | 111111 | 108245 | 1.026 (+2.6%) | 1.004 | 1.005 | 53% |

## Tokens

Tokenizers (tokenizers.js, no special tokens added):

| Name | Stands for | Hub repository @ revision | Vocabulary |
|---|---|---|---:|
| o200k | OpenAI GPT-4o, GPT-5.x (o200k_base) | Xenova/gpt-4o @ `7956d98f2a83` | 200000 |
| gemma4 | Google Gemma 4 (closest public proxy for Gemini) | google/gemma-4-31B-it @ `842da3794eaa` | 262144 |
| qwen3.8 | Alibaba Qwen 3.8 | Qwen/Qwen3.8-27B @ `37561816e66b` | 248077 |
| deepseek-v4 | DeepSeek V4 | deepseek-ai/DeepSeek-V4-Pro-0813 @ `72e1d3230f6c` | 129280 |

**haus minimised / JSON minified (idiomatic, enums as tags)**

| Tokenizer | haus tokens | JSON tokens | total | median | geomean | docs where haus is larger |
|---|---:|---:|---:|---:|---:|---:|
| o200k | 34584 | 34009 | 1.017 (+1.7%) | 1.000 | 0.997 | 45% |
| gemma4 | 40651 | 39818 | 1.021 (+2.1%) | 1.000 | 1.001 | 48% |
| qwen3.8 | 37846 | 36945 | 1.024 (+2.4%) | 1.000 | 1.005 | 49% |
| deepseek-v4 | 37402 | 36997 | 1.011 (+1.1%) | 1.000 | 1.000 | 42% |
| **average** |  |  | **1.018 (+1.8%)** | **1.000** | **1.001** | 46% |

**haus compact / JSON minified**

| Tokenizer | haus tokens | JSON tokens | total | median | geomean | docs where haus is larger |
|---|---:|---:|---:|---:|---:|---:|
| o200k | 36975 | 34009 | 1.087 (+8.7%) | 1.069 | 1.076 | 97% |
| gemma4 | 42626 | 39818 | 1.071 (+7.1%) | 1.052 | 1.054 | 90% |
| qwen3.8 | 40298 | 36945 | 1.091 (+9.1%) | 1.074 | 1.079 | 98% |
| deepseek-v4 | 38711 | 36997 | 1.046 (+4.6%) | 1.039 | 1.038 | 77% |
| **average** |  |  | **1.074 (+7.4%)** | **1.058** | **1.062** | 90% |

**haus pretty / JSON pretty (2 spaces)**

| Tokenizer | haus tokens | JSON tokens | total | median | geomean | docs where haus is larger |
|---|---:|---:|---:|---:|---:|---:|
| o200k | 44187 | 49413 | 0.894 (−10.6%) | 0.891 | 0.887 | 0% |
| gemma4 | 56704 | 61403 | 0.923 (−7.7%) | 0.913 | 0.908 | 0% |
| qwen3.8 | 54134 | 58836 | 0.920 (−8.0%) | 0.914 | 0.912 | 0% |
| deepseek-v4 | 45909 | 51848 | 0.885 (−11.5%) | 0.878 | 0.875 | 0% |
| **average** |  |  | **0.906 (−9.4%)** | **0.899** | **0.896** | 0% |

**haus minimised, enums as strings / JSON minified**

| Tokenizer | haus tokens | JSON tokens | total | median | geomean | docs where haus is larger |
|---|---:|---:|---:|---:|---:|---:|
| o200k | 34919 | 34009 | 1.027 (+2.7%) | 1.000 | 1.008 | 49% |
| gemma4 | 41132 | 39818 | 1.033 (+3.3%) | 1.013 | 1.020 | 57% |
| qwen3.8 | 38114 | 36945 | 1.032 (+3.2%) | 1.008 | 1.013 | 52% |
| deepseek-v4 | 37731 | 36997 | 1.020 (+2.0%) | 1.000 | 1.012 | 47% |
| **average** |  |  | **1.028 (+2.8%)** | **1.005** | **1.013** | 51% |

**haus pretty, enums as strings / JSON pretty**

| Tokenizer | haus tokens | JSON tokens | total | median | geomean | docs where haus is larger |
|---|---:|---:|---:|---:|---:|---:|
| o200k | 44951 | 49413 | 0.910 (−9.0%) | 0.911 | 0.908 | 0% |
| gemma4 | 57771 | 61403 | 0.941 (−5.9%) | 0.936 | 0.935 | 0% |
| qwen3.8 | 54838 | 58836 | 0.932 (−6.8%) | 0.930 | 0.928 | 0% |
| deepseek-v4 | 46819 | 51848 | 0.903 (−9.7%) | 0.903 | 0.901 | 0% |
| **average** |  |  | **0.921 (−7.9%)** | **0.920** | **0.918** | 0% |

**plain haus minimised (no schema) / JSON minified**

| Tokenizer | haus tokens | JSON tokens | total | median | geomean | docs where haus is larger |
|---|---:|---:|---:|---:|---:|---:|
| o200k | 33127 | 34009 | 0.974 (−2.6%) | 0.972 | 0.972 | 1% |
| gemma4 | 39345 | 39818 | 0.988 (−1.2%) | 0.991 | 0.991 | 2% |
| qwen3.8 | 36319 | 36945 | 0.983 (−1.7%) | 0.983 | 0.981 | 2% |
| deepseek-v4 | 35947 | 36997 | 0.972 (−2.8%) | 0.982 | 0.979 | 0% |
| **average** |  |  | **0.979 (−2.1%)** | **0.982** | **0.981** | 1% |

**plain haus pretty (no schema) / JSON pretty**

| Tokenizer | haus tokens | JSON tokens | total | median | geomean | docs where haus is larger |
|---|---:|---:|---:|---:|---:|---:|
| o200k | 43869 | 49413 | 0.888 (−11.2%) | 0.891 | 0.894 | 0% |
| gemma4 | 56627 | 61403 | 0.922 (−7.8%) | 0.922 | 0.923 | 0% |
| qwen3.8 | 53702 | 58836 | 0.913 (−8.7%) | 0.914 | 0.916 | 0% |
| deepseek-v4 | 45724 | 51848 | 0.882 (−11.8%) | 0.887 | 0.887 | 0% |
| **average** |  |  | **0.901 (−9.9%)** | **0.904** | **0.905** | 0% |

**typed haus / plain haus, minimised (what the schema's types cost or save)**

| Tokenizer | haus tokens | JSON tokens | total | median | geomean | docs where haus is larger |
|---|---:|---:|---:|---:|---:|---:|
| o200k | 34584 | 33127 | 1.044 (+4.4%) | 1.017 | 1.025 | 58% |
| gemma4 | 40651 | 39345 | 1.033 (+3.3%) | 1.010 | 1.011 | 53% |
| qwen3.8 | 37846 | 36319 | 1.042 (+4.2%) | 1.019 | 1.025 | 60% |
| deepseek-v4 | 37402 | 35947 | 1.040 (+4.0%) | 1.017 | 1.022 | 56% |
| **average** |  |  | **1.040 (+4.0%)** | **1.015** | **1.021** | 57% |

## The documents as one stream

All documents as one file: JSON Lines (minified JSON, one per line) against a haus stream (minimised, every item followed by `,` and a line feed; spec §6, §11).

| Measure | haus stream | plain haus stream | JSON Lines | haus / JSON | plain / JSON |
|---|---:|---:|---:|---:|---:|
| bytes | 111457 | 108591 | 118744 | 0.939 (−6.1%) | 0.914 (−8.6%) |
| tokens, o200k | 34580 | 33124 | 34016 | 1.017 (+1.7%) | 0.974 (−2.6%) |
| tokens, gemma4 | 40840 | 39530 | 39991 | 1.021 (+2.1%) | 0.988 (−1.2%) |
| tokens, qwen3.8 | 38040 | 36510 | 37118 | 1.025 (+2.5%) | 0.984 (−1.6%) |
| tokens, deepseek-v4 | 37417 | 35956 | 37005 | 1.011 (+1.1%) | 0.972 (−2.8%) |

## Compressed

Bytes after compression (node:zlib of Node.js/26; other runtimes' builds give slightly other sizes): each document alone (the sum over documents; small documents compress badly), and all documents as one stream (JSON Lines and a haus stream; for pretty, the texts one after the other). Ratios are haus / JSON; plain is plain haus (no schema).

| Codec | JSON min, per doc | haus min, per doc | haus / JSON | plain / JSON | JSON Lines | haus stream | haus / JSON | plain / JSON | pretty, per doc: haus / JSON | pretty, stream: haus / JSON |
|---|---:|---:|---:|---:|---:|---:|---:|---:|---:|---:|
| none | 118571 | 111111 | 0.937 (−6.3%) | 0.913 (−8.7%) | 118744 | 111457 | 0.939 (−6.1%) | 0.914 (−8.6%) | 0.965 (−3.5%) | 0.967 (−3.3%) |
| gzip 6 | 58910 | 58898 | 1.000 (−0.0%) | 0.973 (−2.7%) | 24698 | 25587 | 1.036 (+3.6%) | 0.984 (−1.6%) | 1.019 (+1.9%) | 1.030 (+3.0%) |
| gzip 9 | 58904 | 58892 | 1.000 (−0.0%) | 0.973 (−2.7%) | 24634 | 25475 | 1.034 (+3.4%) | 0.984 (−1.6%) | 1.019 (+1.9%) | 1.034 (+3.4%) |
| brotli 4 | 55959 | 55933 | 1.000 (−0.0%) | 0.966 (−3.4%) | 23803 | 24713 | 1.038 (+3.8%) | 0.982 (−1.8%) | 1.016 (+1.6%) | 1.030 (+3.0%) |
| brotli 11 | 47542 | 48243 | 1.015 (+1.5%) | 0.981 (−1.9%) | 19438 | 20450 | 1.052 (+5.2%) | 0.995 (−0.5%) | 1.029 (+2.9%) | 1.042 (+4.2%) |
| zstd 3 | 59898 | 59518 | 0.994 (−0.6%) | 0.964 (−3.6%) | 25165 | 25806 | 1.025 (+2.5%) | 0.975 (−2.5%) | 1.003 (+0.3%) | 1.008 (+0.8%) |

# haus vs JSON: bfcl

Source: https://github.com/ShishirPatil/gorilla @ `6ea57973c7a6`, `berkeley-function-call-leaderboard/bfcl_eval/data/*.json` (Apache-2.0). Category: ToolCalls.
4697 entries; 2501 documents (skipped: 1 category format_sensitivity, 240 category irrelevance, 884 category live_irrelevance, 16 category live_relevance, 155 category memory, 200 category multi_turn_base, 200 category multi_turn_long_context, 200 category multi_turn_miss_func, 200 category multi_turn_miss_param, 100 category web_search).
Round trip: **2501 documents measured**, 0 excluded (they don't match the source's own schema).

Schema (`bfcl.schema.haus`), types reachable from the documents:

| Type | Count |
|---|---:|
| string | 8 |
| array | 7 |
| record | 5 |
| any | 5 |
| map | 4 |
| enum | 1 |

Unions reachable from the documents (oneOf/anyOf, each converted once): 0 closed variants (0 by an OpenAPI discriminator, 0 by a const property, 0 by required keys), 0 `Any` (no discriminator: 0 oneOf, 0 anyOf). In the whole schema (every named type converted): 0 closed variants (0 by an OpenAPI discriminator, 0 by a const property, 0 by required keys), 0 `Any` (no discriminator: 0 oneOf, 0 anyOf).

Converter decisions: none (a hand-written schema). Members kept that the schema doesn't list: 52. Documents with a number haus spells its own way (`1e-09` → `1e-9`, the same number): 5.

## Size (bytes, UTF-8)

| Comparison | haus | JSON | total | median | geomean | docs where haus is larger |
|---|---:|---:|---:|---:|---:|---:|
| haus minimised / JSON minified (idiomatic, enums as tags) | 5363661 | 5660059 | 0.948 (−5.2%) | 0.946 | 0.944 | 0% |
| haus compact / JSON minified | 5749083 | 5660059 | 1.016 (+1.6%) | 1.015 | 1.016 | 100% |
| haus pretty / JSON pretty (2 spaces) | 8565430 | 8774119 | 0.976 (−2.4%) | 0.976 | 0.976 | 1% |
| haus minimised, enums as strings / JSON minified | 5368761 | 5660059 | 0.949 (−5.1%) | 0.947 | 0.945 | 0% |
| haus pretty, enums as strings / JSON pretty | 8570530 | 8774119 | 0.977 (−2.3%) | 0.976 | 0.977 | 1% |
| plain haus minimised (no schema) / JSON minified | 5368761 | 5660059 | 0.949 (−5.1%) | 0.947 | 0.945 | 0% |
| plain haus pretty (no schema) / JSON pretty | 8570530 | 8774119 | 0.977 (−2.3%) | 0.976 | 0.977 | 1% |
| typed haus / plain haus, minimised (what the schema's types cost or save) | 5363661 | 5368761 | 0.999 (−0.1%) | 0.999 | 0.998 | 0% |

## Tokens

Tokenizers (tokenizers.js, no special tokens added):

| Name | Stands for | Hub repository @ revision | Vocabulary |
|---|---|---|---:|
| o200k | OpenAI GPT-4o, GPT-5.x (o200k_base) | Xenova/gpt-4o @ `7956d98f2a83` | 200000 |
| gemma4 | Google Gemma 4 (closest public proxy for Gemini) | google/gemma-4-31B-it @ `842da3794eaa` | 262144 |
| qwen3.8 | Alibaba Qwen 3.8 | Qwen/Qwen3.8-27B @ `37561816e66b` | 248077 |
| deepseek-v4 | DeepSeek V4 | deepseek-ai/DeepSeek-V4-Pro-0813 @ `72e1d3230f6c` | 129280 |

**haus minimised / JSON minified (idiomatic, enums as tags)**

| Tokenizer | haus tokens | JSON tokens | total | median | geomean | docs where haus is larger |
|---|---:|---:|---:|---:|---:|---:|
| o200k | 1262756 | 1285155 | 0.983 (−1.7%) | 0.981 | 0.980 | 0% |
| gemma4 | 1323176 | 1346702 | 0.983 (−1.7%) | 0.984 | 0.985 | 3% |
| qwen3.8 | 1287970 | 1292971 | 0.996 (−0.4%) | 0.995 | 0.994 | 2% |
| deepseek-v4 | 1330814 | 1373136 | 0.969 (−3.1%) | 0.971 | 0.972 | 1% |
| **average** |  |  | **0.983 (−1.7%)** | **0.983** | **0.983** | 1% |

**haus compact / JSON minified**

| Tokenizer | haus tokens | JSON tokens | total | median | geomean | docs where haus is larger |
|---|---:|---:|---:|---:|---:|---:|
| o200k | 1452094 | 1285155 | 1.130 (+13.0%) | 1.129 | 1.129 | 100% |
| gemma4 | 1516197 | 1346702 | 1.126 (+12.6%) | 1.129 | 1.129 | 100% |
| qwen3.8 | 1482529 | 1292971 | 1.147 (+14.7%) | 1.147 | 1.147 | 100% |
| deepseek-v4 | 1496829 | 1373136 | 1.090 (+9.0%) | 1.092 | 1.094 | 100% |
| **average** |  |  | **1.123 (+12.3%)** | **1.124** | **1.125** | 100% |

**haus pretty / JSON pretty (2 spaces)**

| Tokenizer | haus tokens | JSON tokens | total | median | geomean | docs where haus is larger |
|---|---:|---:|---:|---:|---:|---:|
| o200k | 1805373 | 1955687 | 0.923 (−7.7%) | 0.921 | 0.920 | 0% |
| gemma4 | 2170808 | 2307210 | 0.941 (−5.9%) | 0.939 | 0.939 | 0% |
| qwen3.8 | 2136315 | 2277584 | 0.938 (−6.2%) | 0.936 | 0.936 | 0% |
| deepseek-v4 | 1843082 | 1995129 | 0.924 (−7.6%) | 0.923 | 0.922 | 0% |
| **average** |  |  | **0.931 (−6.9%)** | **0.930** | **0.929** | 0% |

**haus minimised, enums as strings / JSON minified**

| Tokenizer | haus tokens | JSON tokens | total | median | geomean | docs where haus is larger |
|---|---:|---:|---:|---:|---:|---:|
| o200k | 1262805 | 1285155 | 0.983 (−1.7%) | 0.981 | 0.980 | 0% |
| gemma4 | 1323184 | 1346702 | 0.983 (−1.7%) | 0.984 | 0.985 | 3% |
| qwen3.8 | 1290561 | 1292971 | 0.998 (−0.2%) | 0.998 | 0.997 | 5% |
| deepseek-v4 | 1330871 | 1373136 | 0.969 (−3.1%) | 0.971 | 0.973 | 1% |
| **average** |  |  | **0.983 (−1.7%)** | **0.984** | **0.983** | 2% |

**haus pretty, enums as strings / JSON pretty**

| Tokenizer | haus tokens | JSON tokens | total | median | geomean | docs where haus is larger |
|---|---:|---:|---:|---:|---:|---:|
| o200k | 1807923 | 1955687 | 0.924 (−7.6%) | 0.924 | 0.922 | 0% |
| gemma4 | 2173358 | 2307210 | 0.942 (−5.8%) | 0.940 | 0.940 | 0% |
| qwen3.8 | 2138865 | 2277584 | 0.939 (−6.1%) | 0.938 | 0.938 | 0% |
| deepseek-v4 | 1845632 | 1995129 | 0.925 (−7.5%) | 0.925 | 0.923 | 0% |
| **average** |  |  | **0.933 (−6.7%)** | **0.932** | **0.931** | 0% |

**plain haus minimised (no schema) / JSON minified**

| Tokenizer | haus tokens | JSON tokens | total | median | geomean | docs where haus is larger |
|---|---:|---:|---:|---:|---:|---:|
| o200k | 1262805 | 1285155 | 0.983 (−1.7%) | 0.981 | 0.980 | 0% |
| gemma4 | 1323184 | 1346702 | 0.983 (−1.7%) | 0.984 | 0.985 | 3% |
| qwen3.8 | 1290561 | 1292971 | 0.998 (−0.2%) | 0.998 | 0.997 | 5% |
| deepseek-v4 | 1330871 | 1373136 | 0.969 (−3.1%) | 0.971 | 0.973 | 1% |
| **average** |  |  | **0.983 (−1.7%)** | **0.984** | **0.983** | 2% |

**plain haus pretty (no schema) / JSON pretty**

| Tokenizer | haus tokens | JSON tokens | total | median | geomean | docs where haus is larger |
|---|---:|---:|---:|---:|---:|---:|
| o200k | 1807923 | 1955687 | 0.924 (−7.6%) | 0.924 | 0.922 | 0% |
| gemma4 | 2173358 | 2307210 | 0.942 (−5.8%) | 0.940 | 0.940 | 0% |
| qwen3.8 | 2138865 | 2277584 | 0.939 (−6.1%) | 0.938 | 0.938 | 0% |
| deepseek-v4 | 1845632 | 1995129 | 0.925 (−7.5%) | 0.925 | 0.923 | 0% |
| **average** |  |  | **0.933 (−6.7%)** | **0.932** | **0.931** | 0% |

**typed haus / plain haus, minimised (what the schema's types cost or save)**

| Tokenizer | haus tokens | JSON tokens | total | median | geomean | docs where haus is larger |
|---|---:|---:|---:|---:|---:|---:|
| o200k | 1262756 | 1262805 | 1.000 (−0.0%) | 1.000 | 1.000 | 0% |
| gemma4 | 1323176 | 1323184 | 1.000 (−0.0%) | 1.000 | 1.000 | 0% |
| qwen3.8 | 1287970 | 1290561 | 0.998 (−0.2%) | 0.997 | 0.997 | 0% |
| deepseek-v4 | 1330814 | 1330871 | 1.000 (−0.0%) | 1.000 | 1.000 | 0% |
| **average** |  |  | **0.999 (−0.1%)** | **0.999** | **0.999** | 0% |

## The documents as one stream

All documents as one file: JSON Lines (minified JSON, one per line) against a haus stream (minimised, every item followed by `,` and a line feed; spec §6, §11).

| Measure | haus stream | plain haus stream | JSON Lines | haus / JSON | plain / JSON |
|---|---:|---:|---:|---:|---:|
| bytes | 5368663 | 5373763 | 5662560 | 0.948 (−5.2%) | 0.949 (−5.1%) |
| tokens, o200k | 1262756 | 1262805 | 1285155 | 0.983 (−1.7%) | 0.983 (−1.7%) |
| tokens, gemma4 | 1325677 | 1325685 | 1349203 | 0.983 (−1.7%) | 0.983 (−1.7%) |
| tokens, qwen3.8 | 1290471 | 1293062 | 1295472 | 0.996 (−0.4%) | 0.998 (−0.2%) |
| tokens, deepseek-v4 | 1333315 | 1333372 | 1373136 | 0.971 (−2.9%) | 0.971 (−2.9%) |

## Compressed

Bytes after compression (node:zlib of Node.js/26; other runtimes' builds give slightly other sizes): each document alone (the sum over documents; small documents compress badly), and all documents as one stream (JSON Lines and a haus stream; for pretty, the texts one after the other). Ratios are haus / JSON; plain is plain haus (no schema).

| Codec | JSON min, per doc | haus min, per doc | haus / JSON | plain / JSON | JSON Lines | haus stream | haus / JSON | plain / JSON | pretty, per doc: haus / JSON | pretty, stream: haus / JSON |
|---|---:|---:|---:|---:|---:|---:|---:|---:|---:|---:|
| none | 5660059 | 5363661 | 0.948 (−5.2%) | 0.949 (−5.1%) | 5662560 | 5368663 | 0.948 (−5.2%) | 0.949 (−5.1%) | 0.976 (−2.4%) | 0.977 (−2.3%) |
| gzip 6 | 2024944 | 1996879 | 0.986 (−1.4%) | 0.987 (−1.3%) | 595456 | 590753 | 0.992 (−0.8%) | 0.992 (−0.8%) | 0.989 (−1.1%) | 0.998 (−0.2%) |
| gzip 9 | 2024041 | 1996009 | 0.986 (−1.4%) | 0.987 (−1.3%) | 591182 | 586666 | 0.992 (−0.8%) | 0.992 (−0.8%) | 0.989 (−1.1%) | 0.998 (−0.2%) |
| brotli 4 | 1957585 | 1928520 | 0.985 (−1.5%) | 0.986 (−1.4%) | 441661 | 438545 | 0.993 (−0.7%) | 0.993 (−0.7%) | 0.984 (−1.6%) | 0.994 (−0.6%) |
| brotli 11 | 1582376 | 1567915 | 0.991 (−0.9%) | 0.989 (−1.1%) | 339855 | 338668 | 0.997 (−0.3%) | 0.996 (−0.4%) | 0.991 (−0.9%) | 0.995 (−0.5%) |
| zstd 3 | 2109536 | 2071499 | 0.982 (−1.8%) | 0.983 (−1.7%) | 511352 | 503489 | 0.985 (−1.5%) | 0.985 (−1.5%) | 0.983 (−1.7%) | 0.989 (−1.1%) |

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

## Tokens

Tokenizers (tokenizers.js, no special tokens added):

| Name | Stands for | Hub repository @ revision | Vocabulary |
|---|---|---|---:|
| o200k | OpenAI GPT-4o, GPT-5.x (o200k_base) | Xenova/gpt-4o @ `7956d98f2a83` | 200000 |
| gemma4 | Google Gemma 4 (closest public proxy for Gemini) | google/gemma-4-31B-it @ `842da3794eaa` | 262144 |
| qwen3.8 | Alibaba Qwen 3.8 | Qwen/Qwen3.8-27B @ `37561816e66b` | 248077 |
| deepseek-v4 | DeepSeek V4 | deepseek-ai/DeepSeek-V4-Pro-0813 @ `72e1d3230f6c` | 129280 |

**haus minimised / JSON minified (idiomatic, enums as tags)**

| Tokenizer | haus tokens | JSON tokens | total | median | geomean | docs where haus is larger |
|---|---:|---:|---:|---:|---:|---:|
| o200k | 340329 | 339844 | 1.001 (+0.1%) | 1.002 | 1.002 | 100% |
| gemma4 | 470601 | 470342 | 1.001 (+0.1%) | 1.001 | 1.001 | 98% |
| qwen3.8 | 445619 | 445076 | 1.001 (+0.1%) | 1.001 | 1.001 | 100% |
| deepseek-v4 | 361890 | 361536 | 1.001 (+0.1%) | 1.001 | 1.001 | 100% |
| **average** |  |  | **1.001 (+0.1%)** | **1.001** | **1.001** | 100% |

**haus compact / JSON minified**

| Tokenizer | haus tokens | JSON tokens | total | median | geomean | docs where haus is larger |
|---|---:|---:|---:|---:|---:|---:|
| o200k | 409743 | 339844 | 1.206 (+20.6%) | 1.221 | 1.213 | 100% |
| gemma4 | 540160 | 470342 | 1.148 (+14.8%) | 1.166 | 1.161 | 100% |
| qwen3.8 | 519641 | 445076 | 1.168 (+16.8%) | 1.179 | 1.179 | 100% |
| deepseek-v4 | 431685 | 361536 | 1.194 (+19.4%) | 1.206 | 1.199 | 100% |
| **average** |  |  | **1.179 (+17.9%)** | **1.193** | **1.188** | 100% |

**haus pretty / JSON pretty (2 spaces)**

| Tokenizer | haus tokens | JSON tokens | total | median | geomean | docs where haus is larger |
|---|---:|---:|---:|---:|---:|---:|
| o200k | 508569 | 510162 | 0.997 (−0.3%) | 0.996 | 0.996 | 0% |
| gemma4 | 699946 | 690180 | 1.014 (+1.4%) | 1.010 | 1.011 | 100% |
| qwen3.8 | 694361 | 684772 | 1.014 (+1.4%) | 1.010 | 1.010 | 100% |
| deepseek-v4 | 514933 | 516143 | 0.998 (−0.2%) | 0.997 | 0.997 | 0% |
| **average** |  |  | **1.006 (+0.6%)** | **1.003** | **1.004** | 50% |

**haus minimised, enums as strings / JSON minified**

| Tokenizer | haus tokens | JSON tokens | total | median | geomean | docs where haus is larger |
|---|---:|---:|---:|---:|---:|---:|
| o200k | 340329 | 339844 | 1.001 (+0.1%) | 1.002 | 1.002 | 100% |
| gemma4 | 470601 | 470342 | 1.001 (+0.1%) | 1.001 | 1.001 | 98% |
| qwen3.8 | 445619 | 445076 | 1.001 (+0.1%) | 1.001 | 1.001 | 100% |
| deepseek-v4 | 361890 | 361536 | 1.001 (+0.1%) | 1.001 | 1.001 | 100% |
| **average** |  |  | **1.001 (+0.1%)** | **1.001** | **1.001** | 100% |

**haus pretty, enums as strings / JSON pretty**

| Tokenizer | haus tokens | JSON tokens | total | median | geomean | docs where haus is larger |
|---|---:|---:|---:|---:|---:|---:|
| o200k | 508746 | 510162 | 0.997 (−0.3%) | 0.997 | 0.997 | 0% |
| gemma4 | 700123 | 690180 | 1.014 (+1.4%) | 1.011 | 1.011 | 100% |
| qwen3.8 | 694538 | 684772 | 1.014 (+1.4%) | 1.010 | 1.011 | 100% |
| deepseek-v4 | 515110 | 516143 | 0.998 (−0.2%) | 0.998 | 0.998 | 0% |
| **average** |  |  | **1.006 (+0.6%)** | **1.004** | **1.004** | 50% |

**plain haus minimised (no schema) / JSON minified**

| Tokenizer | haus tokens | JSON tokens | total | median | geomean | docs where haus is larger |
|---|---:|---:|---:|---:|---:|---:|
| o200k | 339798 | 339844 | 1.000 (−0.0%) | 1.000 | 1.000 | 0% |
| gemma4 | 470247 | 470342 | 1.000 (−0.0%) | 1.000 | 1.000 | 12% |
| qwen3.8 | 445088 | 445076 | 1.000 (+0.0%) | 1.000 | 1.000 | 7% |
| deepseek-v4 | 361359 | 361536 | 1.000 (−0.0%) | 0.999 | 0.999 | 0% |
| **average** |  |  | **1.000 (−0.0%)** | **1.000** | **1.000** | 5% |

**plain haus pretty (no schema) / JSON pretty**

| Tokenizer | haus tokens | JSON tokens | total | median | geomean | docs where haus is larger |
|---|---:|---:|---:|---:|---:|---:|
| o200k | 508569 | 510162 | 0.997 (−0.3%) | 0.996 | 0.996 | 0% |
| gemma4 | 699769 | 690180 | 1.014 (+1.4%) | 1.010 | 1.010 | 100% |
| qwen3.8 | 694184 | 684772 | 1.014 (+1.4%) | 1.010 | 1.010 | 99% |
| deepseek-v4 | 515081 | 516143 | 0.998 (−0.2%) | 0.998 | 0.998 | 0% |
| **average** |  |  | **1.006 (+0.6%)** | **1.003** | **1.004** | 50% |

**typed haus / plain haus, minimised (what the schema's types cost or save)**

| Tokenizer | haus tokens | JSON tokens | total | median | geomean | docs where haus is larger |
|---|---:|---:|---:|---:|---:|---:|
| o200k | 340329 | 339798 | 1.002 (+0.2%) | 1.002 | 1.002 | 100% |
| gemma4 | 470601 | 470247 | 1.001 (+0.1%) | 1.001 | 1.001 | 100% |
| qwen3.8 | 445619 | 445088 | 1.001 (+0.1%) | 1.001 | 1.001 | 100% |
| deepseek-v4 | 361890 | 361359 | 1.001 (+0.1%) | 1.002 | 1.002 | 100% |
| **average** |  |  | **1.001 (+0.1%)** | **1.001** | **1.001** | 100% |

## The documents as one stream

All documents as one file: JSON Lines (minified JSON, one per line) against a haus stream (minimised, every item followed by `,` and a line feed; spec §6, §11).

| Measure | haus stream | plain haus stream | JSON Lines | haus / JSON | plain / JSON |
|---|---:|---:|---:|---:|---:|
| bytes | 835887 | 835887 | 838542 | 0.997 (−0.3%) | 0.997 (−0.3%) |
| tokens, o200k | 340329 | 339946 | 339844 | 1.001 (+0.1%) | 1.000 (+0.0%) |
| tokens, gemma4 | 470955 | 470424 | 470519 | 1.001 (+0.1%) | 1.000 (−0.0%) |
| tokens, qwen3.8 | 445796 | 445265 | 445253 | 1.001 (+0.1%) | 1.000 (+0.0%) |
| tokens, deepseek-v4 | 361890 | 361359 | 361536 | 1.001 (+0.1%) | 1.000 (−0.0%) |

## Compressed

Bytes after compression (node:zlib of Node.js/26; other runtimes' builds give slightly other sizes): each document alone (the sum over documents; small documents compress badly), and all documents as one stream (JSON Lines and a haus stream; for pretty, the texts one after the other). Ratios are haus / JSON; plain is plain haus (no schema).

| Codec | JSON min, per doc | haus min, per doc | haus / JSON | plain / JSON | JSON Lines | haus stream | haus / JSON | plain / JSON | pretty, per doc: haus / JSON | pretty, stream: haus / JSON |
|---|---:|---:|---:|---:|---:|---:|---:|---:|---:|---:|
| none | 838365 | 835533 | 0.997 (−0.3%) | 0.997 (−0.3%) | 838542 | 835887 | 0.997 (−0.3%) | 0.997 (−0.3%) | 1.065 (+6.5%) | 1.066 (+6.6%) |
| gzip 6 | 355153 | 354755 | 0.999 (−0.1%) | 0.997 (−0.3%) | 208491 | 208454 | 1.000 (−0.0%) | 1.000 (−0.0%) | 1.016 (+1.6%) | 1.017 (+1.7%) |
| gzip 9 | 355106 | 354715 | 0.999 (−0.1%) | 0.997 (−0.3%) | 208200 | 208165 | 1.000 (−0.0%) | 1.000 (−0.0%) | 1.009 (+0.9%) | 1.008 (+0.8%) |
| brotli 4 | 339895 | 339527 | 0.999 (−0.1%) | 0.996 (−0.4%) | 193759 | 193405 | 0.998 (−0.2%) | 0.998 (−0.2%) | 1.011 (+1.1%) | 1.013 (+1.3%) |
| brotli 11 | 279506 | 279915 | 1.001 (+0.1%) | 0.998 (−0.2%) | 127536 | 127625 | 1.001 (+0.1%) | 1.001 (+0.1%) | 1.003 (+0.3%) | 1.003 (+0.3%) |
| zstd 3 | 365541 | 365186 | 0.999 (−0.1%) | 0.997 (−0.3%) | 184930 | 184928 | 1.000 (−0.0%) | 1.000 (+0.0%) | 1.022 (+2.2%) | 1.015 (+1.5%) |

