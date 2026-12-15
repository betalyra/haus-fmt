# Round 2 (v26.13.1, 1500 ms per task, 500 ms warm-up)

## github-rest, generic (532 documents)

| Variant | µs/doc | vs JSON.parse | gain vs baseline |
|---|---:|---:|---:|
| package parse | 8.05 | 2.72× | 0.99× |
| base | 7.92 | 2.69× | 1.00× |
| T1 scan | 9.67 | 3.14× | 0.86× |
| T2 key cache | 9.40 | 3.13× | 0.86× |
| T6 key reuse | 9.37 | 3.08× | 0.87× |
| T4 lazy numbers | 7.81 | 2.68× | 1.00× |
| T4 eager numbers | 7.92 | 2.76× | 0.98× |
| T3 light, {} | 6.67 | 2.27× | 1.18× |
| T3 light, null-proto | 7.90 | 2.70× | 1.00× |
| T3 light, pairs | 7.50 | 2.58× | 1.04× |
| T7 factory (on T3 {}) | 9.94 | 3.21× | 0.84× |
| API-compatible: T1+T2+T6+T4 lazy | 11.03 | 3.73× | 0.72× |
| all but T7: T1+T2+T3{}+T4 lazy+T6 | 10.86 | 3.65× | 0.74× |
| all: T1+T2+T3{}+T4 lazy+T6+T7 | 11.51 | 3.79× | 0.71× |

## github-rest, typed (532 documents)

| Variant | µs/doc | vs JSON.parse | gain vs baseline |
|---|---:|---:|---:|
| JSON.parse + Ajv | 5.44 | 1.79× | 1.54× |
| JSON.parse + Zod | 8.29 | 2.84× | 0.97× |
| package generic path (two passes) | 12.88 | 4.29× | 0.64× |
| package h.parse (closures) | 8.15 | 2.76× | 1.00× |
| package generated (h.optimize) | 12.20 | 3.99× | 0.69× |
| T5 one pass, leaves in place | 17.35 | 5.70× | 0.48× |
| T5 + T1 scan | 18.57 | 6.15× | 0.45× |
| T5 + T2 key cache | 23.71 | 7.63× | 0.36× |
| T5 + T4/T8 numbers from digits | 17.87 | 5.76× | 0.48× |
| T5 + T1 + T2 + T4/T8 | 19.88 | 6.25× | 0.44× |

## kubernetes, generic (239 documents)

| Variant | µs/doc | vs JSON.parse | gain vs baseline |
|---|---:|---:|---:|
| package parse | 3.66 | 1.87× | 1.02× |
| base | 3.84 | 1.90× | 1.00× |
| T1 scan | 3.73 | 1.88× | 1.01× |
| T2 key cache | 3.73 | 1.88× | 1.01× |
| T6 key reuse | 4.42 | 2.23× | 0.85× |
| T4 lazy numbers | 3.87 | 1.99× | 0.95× |
| T4 eager numbers | 3.85 | 1.94× | 0.98× |
| T3 light, {} | 3.04 | 1.54× | 1.23× |
| T3 light, null-proto | 3.52 | 1.80× | 1.06× |
| T3 light, pairs | 2.58 | 1.33× | 1.42× |
| T7 factory (on T3 {}) | 4.21 | 2.10× | 0.90× |
| API-compatible: T1+T2+T6+T4 lazy | 4.12 | 2.07× | 0.92× |
| all but T7: T1+T2+T3{}+T4 lazy+T6 | 3.29 | 1.69× | 1.12× |
| all: T1+T2+T3{}+T4 lazy+T6+T7 | 4.52 | 2.28× | 0.83× |

## kubernetes, typed (239 documents)

| Variant | µs/doc | vs JSON.parse | gain vs baseline |
|---|---:|---:|---:|
| JSON.parse + Ajv | 4.02 | 2.02× | 0.94× |
| JSON.parse + Zod | 8.78 | 4.47× | 0.42× |
| package generic path (two passes) | 7.85 | 3.88× | 0.49× |
| package h.parse (closures) | 3.81 | 1.89× | 1.00× |
| package generated (h.optimize) | 3.66 | 1.88× | 1.00× |
| T5 one pass, leaves in place | 3.93 | 2.01× | 0.94× |
| T5 + T1 scan | 3.76 | 1.95× | 0.97× |
| T5 + T2 key cache | 3.82 | 1.88× | 1.00× |
| T5 + T4/T8 numbers from digits | 3.73 | 1.92× | 0.98× |
| T5 + T1 + T2 + T4/T8 | 3.52 | 1.79× | 1.06× |

## geojson, generic (177 documents)

| Variant | µs/doc | vs JSON.parse | gain vs baseline |
|---|---:|---:|---:|
| package parse | 50.19 | 1.96× | 0.96× |
| base | 50.98 | 1.88× | 1.00× |
| T1 scan | 49.07 | 1.89× | 1.00× |
| T2 key cache | 47.68 | 1.77× | 1.06× |
| T6 key reuse | 37.75 | 1.42× | 1.32× |
| T4 lazy numbers | 48.50 | 1.89× | 1.00× |
| T4 eager numbers | 55.59 | 2.14× | 0.88× |
| T3 light, {} | 41.84 | 1.57× | 1.20× |
| T3 light, null-proto | 45.56 | 1.72× | 1.09× |
| T3 light, pairs | 46.70 | 1.80× | 1.05× |
| T7 factory (on T3 {}) | 55.54 | 2.07× | 0.91× |
| API-compatible: T1+T2+T6+T4 lazy | 36.88 | 1.39× | 1.36× |
| all but T7: T1+T2+T3{}+T4 lazy+T6 | 29.15 | 1.11× | 1.70× |
| all: T1+T2+T3{}+T4 lazy+T6+T7 | 29.54 | 1.11× | 1.70× |

## geojson, typed (177 documents)

| Variant | µs/doc | vs JSON.parse | gain vs baseline |
|---|---:|---:|---:|
| JSON.parse + Ajv | 26.86 | 1.01× | 1.61× |
| JSON.parse + Zod | 54.01 | 1.99× | 0.82× |
| package generic path (two passes) | 67.67 | 2.58× | 0.63× |
| package h.parse (closures) | 43.42 | 1.63× | 1.00× |
| package generated (h.optimize) | 42.73 | 1.65× | 0.99× |
| T5 one pass, leaves in place | 43.70 | 1.63× | 1.00× |
| T5 + T1 scan | 40.84 | 1.55× | 1.05× |
| T5 + T2 key cache | 40.34 | 1.51× | 1.08× |
| T5 + T4/T8 numbers from digits | 38.31 | 1.47× | 1.11× |
| T5 + T1 + T2 + T4/T8 | 34.19 | 1.28× | 1.27× |
