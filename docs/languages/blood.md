---
title: Blood
description: "Full haus 1.0 in Blood: parser, streaming, formatter, schemas, rule engine, JSON mappings and packages, with caps: [] sandboxing, refinement contracts and built-in property fuzzing."
---

Full haus 1.0 support in Blood with zero ambient capabilities (`caps: []`), `requires`/`ensures` contracts checked at run time, canonical form and SHA-256 hashing, streaming, all three formatter layouts, `.schema.haus` checking and decoding, the rule language, `std/time`, `std/uuid`, JSON mappings, and schema packages (including `@haus-fmt/money`, `@haus-fmt/geo`, and `@haus-fmt/net`).

The binding is built against [Blood](https://github.com/anomalyco/blood) `v0.0.23` (pre-alpha).

## Install

There is no published release yet. Point your workspace at the `blood/` package in a checkout of the [repository](https://github.com/betalyra/haus-fmt/tree/main/blood):

```rust
Package {
    name: "app"
    deps: [
        Dep { name: "haus", source: .Path { path: "../haus-fmt/blood" } }
    ]
}
```

Put a `workspace.blood` in the folder above both:

```rust
Workspace { members: ["app", "haus-fmt/blood"] }
```

## Read, stream, format and hash

```rust
let point = haus.parse("Point(1E+05, 0xFF)")?
assert haus.canonical(point) == "Point(1e5,255)"

let digest = haus.hash(point) // 64-char lowercase SHA-256 hex
```

- **Core:** `haus.parse` / `haus.parse_all` (and `*_bytes`, `*_with` limit variants), `haus.canonical`, `haus.hash` / `haus.hash_all`, `haus.equals`, `haus.compare`.
- **Streaming:** `haus.StreamReader` parses arbitrary byte chunks incrementally (`push` / `finish`), and `haus.decode_stream_chunks` decodes typed `Stream a` items in bounded memory.
- **Formatting:** `haus.format` (`Pretty`, `Compact`, `Minimised`) preserves comments and source structure; `haus.stringify` / `haus.stringify_all` format values directly.

## Schemas, rules, JSON and packages

- **Schemas & rules:** `haus.check_schema_bytes` compiles `.schema.haus` files (including `std/time`, `std/uuid`, spec §14 `LoadCost` accounting, and the full rule language with ambiguity/degeneracy and per-character step proofs).
- **Decoding & checking:** `haus.decode_value_with` decodes into `Decoded` trees; `haus.encode_decoded(schema, type, decoded, reveal_secrets, limits)` encodes back with the type, and refuses what decoding would: a value or a rule that doesn't fit is `cannot-encode`, a field a closed record doesn't list `unknown-field`, and a `Secret` is written only with `reveal_secrets`; `haus.check_data_text` reports all errors and hints at once (or stops at the first with `CheckOptions { first: true, .. }`).
- **JSON (§16):** `haus.import_json_bytes` (§16.1), `haus.to_haus_json` / `haus.from_haus_json_bytes` / `haus.from_haus_json_lines` (§16.2 + JSON Lines), and `haus.to_schema_json` / `haus.from_schema_json_bytes` (§16.3).
- **Packages:** `haus.compile_from_mem` and `haus.compile_text_with_packages` resolve multi-file imports, explicit packages, folders, and the built-in official packages (`@haus-fmt/money`, `@haus-fmt/geo`, `@haus-fmt/net`).

## Verification and sandboxing

- **Zero capabilities (`caps: []`).** `blood/package.blood` declares `caps: []` on the library, so the compiler rejects any accidental filesystem, network, clock, env, or stdio access in the library. Only the conformance tests declare `test_caps: [.Fs]` to read `../test-suite/`.
- **Contracts.** UTF-8 bounds (`utf8_check`, `utf8_lead_len`, `utf8_count`, `utf8_position`) and spec §14 schema load-cost accounting (`LoadCost`, `sat_add`, `sat_mul`) carry `requires`/`ensures` contracts: a broken one stops the program, and the compiler uses them to leave out bounds checks it no longer needs.
- **Built-in fuzzing and allocation budgets.** `verify_tests.blood` includes `std.Tape` property tests (canonical round-trips, ordering laws, arbitrary-bytes parser totality, and `LoadCost` budget monotonicity) runnable with `blood test -k 'property:' --fuzz 500`, plus `@budget(max_heap_allocs: 0)` checks on hot-path scanners.
- **Differential fuzzing & rules suite.** `blood/fuzz/` builds `fuzz/.build/blood-runner` (`sh fuzz/build.sh blood`) tested via `node fuzz/src/main.ts parser --runners blood` (and the other modes) and `node test-suite/rules/check.ts -- fuzz/.build/blood-runner --rules` (all rule sections).

## More

- [README of the Blood package](https://github.com/betalyra/haus-fmt/tree/main/blood): modules and commands.
- [Conformance suite](https://github.com/betalyra/haus-fmt/tree/main/test-suite): all core, stream, format, schema, check, rules, JSON, and package suites pass.
- [A tour of haus](/docs/tour).
