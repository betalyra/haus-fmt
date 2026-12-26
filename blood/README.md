# haus for Blood

A [haus](https://haus-fmt.org) 1.0 core parser, canonicalizer, SHA-256 hasher, comparator, and self-describing JSON encoder written in [Blood](https://github.com/anomalyco/blood) (`v0.0.23`).

## Modules

- `limits.blood` — Default and configurable spec §7 limits (`Limits`, `hex_digits`).
- `error.blood` — Structured `Error` with `Place` (`At { line, column }`, `Path`, `Nowhere`) and spec §9 error text quoting.
- `utf8.blood` — Strict UTF-8 validation, decoding, BOM detection, and 1-based code-point line/column tracking.
- `escape.blood` — Canonical string, key, and hex byte escaping and canonical length calculation.
- `number.blood` — Decimal, hex (`0x`), and binary (`0b`) scanning, 32-bit chunked big-integer radix-to-decimal conversion, and normalization.
- `value.blood` — `Value` data model (`Number`, `String`, `Bytes`, `Array`, `Record`, `Variant`) and validated constructors.
- `parser.blood` — `parse`, `parse_all`, `parse_bytes`, `parse_all_bytes` (plus `*_with` limit variants).
- `canonical.blood` — `canonical`, `write_canonical`, `hash`, `hash_all` (SHA-256), `equals`, and `compare`.
- `json.blood` — Self-describing JSON encoding (`to_self_describing_json`, `to_envelope_json`).
- `conformance_tests.blood` — Shared `../test-suite/` conformance runner (`valid/`, `invalid/`, `positions/`, `equality/`).
- `haus_tests.blood` — Unit tests for parsing, constructors, normalization, and hashing.

## Running

```sh
cd blood
blood check
blood lint
blood test
```
