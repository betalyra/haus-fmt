# haus for Blood

A complete [haus](https://haus-fmt.org) 1.0 implementation written in [Blood](https://github.com/anomalyco/blood) (`v0.0.23`), with zero ambient capabilities (`caps: []`), `requires`/`ensures` contracts checked at run time, and built-in property fuzzing.

## Modules

- **Core:** `limits.blood`, `error.blood`, `utf8.blood`, `escape.blood`, `number.blood`, `value.blood`, `parser.blood`, `canonical.blood`, `json.blood`, `load_cost.blood`.
- **Streaming & Formatter:** `stream.blood` (`StreamReader`), `cst.blood`, `format.blood` (`Pretty`, `Compact`, `Minimised`, `stringify`, `stringify_all`).
- **Schemas & Rule Engine:** `rule_ast.blood`, `schema_ast.blood`, `rule_parser.blood`, `schema_parser.blood`, `schema_types.blood`, `schema_check.blood`, `rule_auto.blood`, `rule_eval.blood`, `rule_program.blood`, `rule_builder.blood`, `rule_load.blood`, `rule_batch.blood`.
- **Decoding, JSON & Packages:** `decoded.blood`, `decode.blood`, `official.blood` (`std/time`, `std/uuid`, `@haus-fmt/money`, `@haus-fmt/geo`, `@haus-fmt/net`), `json_map.blood`, `packages.blood`.
- **Tests & Verification:** `conformance_tests.blood`, `haus_tests.blood`, `stream_tests.blood`, `format_tests.blood`, `schema_invalid_tests.blood`, `schema_decode_tests.blood`, `json_map_tests.blood`, `packages_tests.blood`, `depth_tests.blood`, `memory_tests.blood`, `verify_tests.blood`.
- **Fuzz & Rule Batch Runner (`blood/fuzz/`):** `fuzz/main.blood` (supports parser, `--canonical`, `--stream`, and `--rules`).

## Running

```sh
cd blood
blood check
blood lint
blood test
blood test -k 'property:' --fuzz 500
```

Run the 853-section rules conformance suite from the repository root:

```sh
blood build blood/fuzz -o fuzz/.build/blood-runner
node test-suite/rules/check.ts -- fuzz/.build/blood-runner --rules
```
