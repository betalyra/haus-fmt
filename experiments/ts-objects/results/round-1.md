# Round 1 (v26.13.1, 1500 ms per task, 500 ms warm-up)

## github-rest, generic (532 documents)

| Variant | µs/doc | vs JSON.parse | gain vs baseline |
|---|---:|---:|---:|
| package parse | 7.83 | 2.70× | 1.02× |
| base | 7.97 | 2.74× | 1.00× |
| T1 scan | 9.03 | 3.12× | 0.88× |
| T2 key cache | 9.36 | 3.21× | 0.85× |
| T6 key reuse | 9.61 | 3.31× | 0.83× |
| T4 lazy numbers | 7.98 | 2.73× | 1.01× |
| T4 eager numbers | 7.95 | 2.76× | 0.99× |
| T3 light, {} | 7.12 | 2.42× | 1.13× |
| T3 light, null-proto | 7.90 | 2.72× | 1.01× |
| T3 light, pairs | 7.31 | 2.50× | 1.10× |
| T7 factory (on T3 {}) | 9.51 | 3.30× | 0.83× |
| API-compatible: T1+T2+T6+T4 lazy | 10.95 | 3.75× | 0.73× |
| all but T7: T1+T2+T3{}+T4 lazy+T6 | 10.75 | 3.66× | 0.75× |
| all: T1+T2+T3{}+T4 lazy+T6+T7 | 11.40 | 3.88× | 0.71× |

## github-rest, typed (532 documents)

| Variant | µs/doc | vs JSON.parse | gain vs baseline |
|---|---:|---:|---:|
| JSON.parse + Ajv | 5.50 | 1.81× | 1.58× |
| JSON.parse + Zod | 8.14 | 2.77× | 1.03× |
| package generic path (two passes) | 12.74 | 4.34× | 0.66× |
| package h.parse (closures) | 8.48 | 2.86× | 1.00× |
| package generated (h.optimize) | 11.66 | 3.96× | 0.72× |
| T5 one pass, leaves in place | 16.61 | 5.68× | 0.50× |
| T5 + T1 scan | 18.24 | 6.27× | 0.46× |
| T5 + T2 key cache | 18.24 | 6.18× | 0.46× |
| T5 + T4/T8 numbers from digits | 16.87 | 5.72× | 0.50× |
| T5 + T1 + T2 + T4/T8 | 18.66 | 6.30× | 0.45× |

## kubernetes, generic (239 documents)

| Variant | µs/doc | vs JSON.parse | gain vs baseline |
|---|---:|---:|---:|
| package parse | 3.63 | 1.87× | 1.04× |
| base | 3.77 | 1.95× | 1.00× |
| T1 scan | 3.76 | 1.95× | 1.00× |
| T2 key cache | 3.70 | 1.90× | 1.03× |
| T6 key reuse | 4.26 | 2.18× | 0.89× |
| T4 lazy numbers | 4.03 | 2.04× | 0.96× |
| T4 eager numbers | 3.91 | 2.01× | 0.97× |
| T3 light, {} | 2.99 | 1.52× | 1.29× |
| T3 light, null-proto | 3.47 | 1.76× | 1.11× |
| T3 light, pairs | 2.63 | 1.31× | 1.49× |
| T7 factory (on T3 {}) | 4.19 | 2.10× | 0.93× |
| API-compatible: T1+T2+T6+T4 lazy | 4.12 | 2.05× | 0.95× |
| all but T7: T1+T2+T3{}+T4 lazy+T6 | 3.24 | 1.64× | 1.19× |
| all: T1+T2+T3{}+T4 lazy+T6+T7 | 4.53 | 2.28× | 0.86× |

## kubernetes, typed (239 documents)

| Variant | µs/doc | vs JSON.parse | gain vs baseline |
|---|---:|---:|---:|
| JSON.parse + Ajv | 4.03 | 2.01× | 0.95× |
| JSON.parse + Zod | 8.58 | 4.45× | 0.43× |
| package generic path (two passes) | 7.82 | 3.95× | 0.49× |
| package h.parse (closures) | 3.81 | 1.92× | 1.00× |
| package generated (h.optimize) | 3.53 | 1.84× | 1.04× |
| T5 one pass, leaves in place | 3.91 | 2.05× | 0.93× |
| T5 + T1 scan | 3.72 | 1.95× | 0.99× |
| T5 + T2 key cache | 3.92 | 2.05× | 0.94× |
| T5 + T4/T8 numbers from digits | 3.65 | 1.84× | 1.04× |
| T5 + T1 + T2 + T4/T8 | 3.47 | 1.81× | 1.06× |

## geojson, generic (177 documents)

| Variant | µs/doc | vs JSON.parse | gain vs baseline |
|---|---:|---:|---:|
| package parse | 50.08 | 1.93× | 0.98× |
| base | 49.24 | 1.89× | 1.00× |
| T1 scan | 47.98 | 1.83× | 1.04× |
| T2 key cache | 45.77 | 1.75× | 1.08× |
| T6 key reuse | 38.53 | 1.48× | 1.28× |
| T4 lazy numbers | 49.51 | 1.88× | 1.01× |
| T4 eager numbers | 54.11 | 2.09× | 0.91× |
| T3 light, {} | 40.73 | 1.58× | 1.20× |
| T3 light, null-proto | 45.37 | 1.74× | 1.09× |
| T3 light, pairs | 45.66 | 1.76× | 1.07× |
| T7 factory (on T3 {}) | 54.05 | 2.06× | 0.92× |
| API-compatible: T1+T2+T6+T4 lazy | 36.33 | 1.39× | 1.36× |
| all but T7: T1+T2+T3{}+T4 lazy+T6 | 28.45 | 1.08× | 1.75× |
| all: T1+T2+T3{}+T4 lazy+T6+T7 | 29.35 | 1.12× | 1.70× |

## geojson, typed (177 documents)

| Variant | µs/doc | vs JSON.parse | gain vs baseline |
|---|---:|---:|---:|
| JSON.parse + Ajv | 26.36 | 1.01× | 1.66× |
| JSON.parse + Zod | 51.32 | 1.98× | 0.85× |
| package generic path (two passes) | 66.46 | 2.55× | 0.66× |
| package h.parse (closures) | 43.45 | 1.68× | 1.00× |
| package generated (h.optimize) | 44.75 | 1.73× | 0.97× |
| T5 one pass, leaves in place | 43.66 | 1.65× | 1.02× |
| T5 + T1 scan | 42.14 | 1.58× | 1.06× |
| T5 + T2 key cache | 39.79 | 1.48× | 1.13× |
| T5 + T4/T8 numbers from digits | 39.34 | 1.48× | 1.13× |
| T5 + T1 + T2 + T4/T8 | 33.07 | 1.24× | 1.35× |
