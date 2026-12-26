---
title: Blood
description: "Parse, canonicalize, hash and compare haus in Blood, with caps: [] sandboxing, refinement contracts and built-in property fuzzing."
---

Parse haus into Blood `Value`s with zero ambient capabilities (`caps: []`), compile-time `requires`/`ensures` refinement contracts, canonical form and SHA-256 hashing, and self-describing JSON encoding.

The binding is built against [Blood](https://github.com/anomalyco/blood) `v0.0.23` (pre-alpha).

> **Current scope:** The Blood binding implements the **haus 1.0 core**, **streaming** (`StreamReader`), and **all three formatter layouts** (`Pretty`, `Compact`, `Minimised`, plus `stringify` / `stringify_all`), along with spec §7 limits, exact error codes and positions, canonical form, SHA-256 hashing, equality and ordering, self-describing JSON, and spec §14 load-cost accounting. `.schema.haus` decoding and the rule language are not yet implemented.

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

## Read, canonicalize and hash

```rust
let point = haus.parse("Point(1E+05, 0xFF)")?
assert haus.canonical(point) == "Point(1e5,255)"

let digest = haus.hash(point) // 64-char lowercase SHA-256 hex
```

- `haus.parse(text)` reads a single document (`not-one-value` on empty or multiple values); `haus.parse_all(text)` reads every top-level value in a file.
- `haus.parse_bytes(data)` and `haus.parse_all_bytes(data)` operate directly on `[u8]` with strict UTF-8 validation (`invalid-utf8`).
- `*_with(..., lim)` variants accept custom `Limits` (`max_depth`, `max_number_length`, `max_exponent`, `max_text_length`).
- `haus.equals(a, b)` and `haus.compare(a, b)` implement canonical haus equality and bytewise ordering.
- `haus.to_self_describing_json(v)` and `haus.to_envelope_json(v)` encode self-describing JSON (§16.2).

## Building values in code

Validated constructors check the spec's limits and rules (`invalid-tag`, `invalid-number`, `number-too-long`, `exponent-too-large`, `duplicate-key`, `nesting-too-deep`, `text-too-long`) when a value is built:

```rust
let amount = haus.Value.number("19.90")?
let currency = haus.Value.variant("EUR", [])?
let money = haus.Value.variant("Money", [move amount, move currency])?
assert haus.canonical(money) == "Money(19.90,EUR)"
```

## Verification and sandboxing

- **Zero capabilities (`caps: []`).** `blood/package.blood` declares `caps: []` on the library, so the compiler rejects any accidental filesystem, network, clock, env, or stdio access in the parser. Only the conformance tests declare `test_caps: [.Fs]` to read `../test-suite/`.
- **Refinement contracts.** UTF-8 bounds (`utf8_check`, `utf8_lead_len`, `utf8_count`, `utf8_position`) and spec §14 schema load-cost accounting (`LoadCost`, `sat_add`, `sat_mul`) carry `requires`/`ensures` contracts checked at compile time.
- **Built-in fuzzing and allocation budgets.** `verify_tests.blood` includes `std.Tape` property tests (canonical round-trips, ordering laws, arbitrary-bytes parser totality, and `LoadCost` budget monotonicity) runnable with `blood test -k 'property:' --fuzz 500`, plus `@budget(max_heap_allocs: 0)` checks on hot-path scanners.
- **Differential fuzzing.** `blood/fuzz/` builds a runner (`sh fuzz/build.sh blood`) tested against the other bindings via `node fuzz/src/main.ts --runners blood,go,typescript`.

## More

- [README of the Blood package](https://github.com/betalyra/haus-fmt/tree/main/blood): modules and commands.
- [Conformance suite](https://github.com/betalyra/haus-fmt/tree/main/test-suite): all `valid/`, `invalid/`, `positions/`, and `equality/` cases pass via `blood test`.
- [A tour of haus](/docs/tour).
