---
title: Languages
description: The haus library for each language, how to install it, and what you get.
---

Every library reads the same files and gives the same values, errors and hashes. They differ in how close they bring the data to your own types.

| Language | Install | With a schema, you get |
|---|---|---|
| [TypeScript](/docs/languages/typescript) | `npm install @haus-fmt/haus` | typed values and imports |
| [Effect](/docs/languages/effect) | `npm install @haus-fmt/effect effect` | Effect schemas and `Stream`s |
| [Rust](/docs/languages/rust) | `cargo add haus-fmt` | generated structs and enums |
| [Python](/docs/languages/python) | `pip install haus-fmt` | `dict`s, `tuple`s and `Tagged` values |
| [Go](/docs/languages/go) | `go get github.com/betalyra/haus-fmt/go` | checked values, or your own types with codecs |
| [Swift](/docs/languages/swift) | SwiftPM, `github.com/betalyra/haus-fmt` | your `Codable` structs and enums |
| [Java and Kotlin](/docs/languages/jvm) | `org.haus-fmt:haus` on Maven Central | your records and data classes |
| [Zig and C](/docs/languages/zig) | `zig fetch` a release | a `Decoded` tree; `libhaus` for C |
| [Roc](/docs/languages/roc) | `roc/package` in the repository | generated records and tag unions |
| [Blood](/docs/languages/blood) | `blood/` in the repository | a `Decoded` tree |

What `Int`, `Decimal`, `Date` and the others become in each: [Host types](/docs/languages/host-types).

## What every library does

- Reads and writes haus, one value or a stream of them, within [limits](/docs/trust#limits) you can lower.
- Checks data against a schema, with the [rules](/docs/tours/rules) in it.
- Has `std/time`, `std/uuid`, `@haus-fmt/money`, `geo` and `net` ready (in Rust and Roc, the last three are packages you add).
- Reads and writes JSON, and gives you canonical forms and hashes.
- Reports errors with the same [codes](/docs/errors) and the place in your data.

## Where they differ

- **Every problem of a file at once:** TypeScript, Rust, Go, Zig, C and Blood. In the others, use [`haus check`](/docs/cli).
- **Ready-made types for the official packages,** such as a money type: Effect, Rust, Go, Java and Kotlin.
- **Generated code:** Rust and Roc turn your schema into types before you compile. The others read it when your program runs.
- **Pretty layout:** every language but Roc.
- **Hashes in Swift** need CryptoKit, so an Apple platform.

Each library comes with the same two [examples](https://github.com/betalyra/haus-fmt/tree/main/examples), `quickstart` and `order`. Blood has none yet, and C only `quickstart`.
