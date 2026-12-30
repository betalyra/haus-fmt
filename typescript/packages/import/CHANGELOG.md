# @haus-fmt/import

## 0.3.0

### Patch Changes

- Updated dependencies [23282e2]
- Updated dependencies [fa7e010]
- Updated dependencies [f48e1de]
- Updated dependencies [bd0de3a]
- Updated dependencies [f48e1de]
- Updated dependencies [bd0de3a]
- Updated dependencies [f59bcdc]
- Updated dependencies [f48e1de]
- Updated dependencies [477aa55]
- Updated dependencies [0df3138]
- Updated dependencies [3e9f571]
- Updated dependencies [bd0de3a]
  - @haus-fmt/haus@0.3.0
  - @haus-fmt/effect@0.3.0

## 0.2.0

### Minor Changes

- cc027a3: Generated code (`optimize`) refuses to write a `closed` record with a field its type doesn't list (`unknown-field`), as `@haus-fmt/haus` does.
- b265fdc: The packages state the oldest Node they are tested on: 24.
- c746e03: The packages round (packages 0.2) and values checked when built: a new API, breaking (0.x minor).
  
  - **Results, no exceptions.** Every fallible function gives a `Result` (`Result.succeed`, `fail`, `map`, `flatMap`, `match`, `isSuccess`, `isFailure`, the shape of Effect 4's) and `pipe`; `parse`, `parseAll`, `formatText`, `importJson`, `fromHausJson`, `parsePlain`, `parseWith` and every schema call included. The throwing functions live on in `@haus-fmt/haus/internal`, for first-party tools only.
  - **Values checked when built.** `Value.number`, `string`, `bytes`, `array`, `record`, `variant` give Results and apply the default limits of spec §7 (string, key, tag and number lengths, 256 levels, 64 Mi values written out); each container records its `size` and `depth`. The writers, `canonical`, `equals`, `compare` and `toHausJson` are total and take no limits; `hash` and `hashAll` give a Promise that never rejects. A value changed after it was built throws `value-changed` from them. Writer options are checked when made (`WriteOptions.make`).
  - **Schemas from files, read apart from compiling.** `Sources.read(path, files, { packages, folders, root })` through file access given as an argument (`nodeFiles` from `@haus-fmt/haus/node` for Node and Bun, `Files.fromMap` for memory, or a `Files` of your own over `fetch`; `Sources.readSync` for file access that answers at once), or `Sources.make(entry, files)` from data, then `Schema.compile`. The main entry imports nothing of Node: it runs on the web, Bun and Node. Types are decoded and encoded with typed handles: `Schema.decode(schema, Order)(text)`, `Schema.encode`, `Schema.stringify`, `Schema.toJson`, `Schema.fromJson`, `Schema.decodeStream`, `Schema.standard` (a Standard Schema).
  - **Packages as values, nothing looked for.** No `node_modules` search anywhere (`nodeResolver`, `schemaOptions`, `readSchemaFile` and the `npm` option are gone). The official packages are built in (`@haus-fmt/haus/money`, `/geo`, `/uuid`, with their handles and rules) and can't be replaced; other packages are given as values (`Sources.withPackage`, `Package.make`) or directories (`readPackage(dir, files)`, `readPackages(folder, files)`).
  - **Rules on by default.** A package's rules (its manifest's `rules` field) are checked on every value of their type, before any codec: `Money(1, Eur)` is `rule-rejected`, a `HausRuleRejectedError` with the type's id and the rule's name. A reached rule without an implementation is `missing-rule` at compile; `Package.withRule` supplies one, `Package.shapeOnly` opts out.
  - **Codecs as typed pairs.** `Codec.make(type, { decode, encode })` and `Schema.withCodec`; what `decode` fails with is the typed `cause` of a `HausCodecRejectedError<E>` (`codec-rejected`, with the type id; `Schema.decode` fails with `HausError<E>`); checking only (`checkText(schema, …)`, `checkData`) checks the packages' rules by default (`rule-rejected`, with `type` and `rule`); the declarations `@haus-fmt/import` generates take the codecs' host types (`Order<H>`). Two codecs for one id, or one for a generic or Stream type, are a `HausConfigError`.
  - **Secrets.** Encoding refuses a `Secret` (`cannot-encode` at the secret) unless `revealSecrets: true`.
  - **`h.*` is gone** as a way to write schemas in code (`@haus-fmt/haus/schema` and `@haus-fmt/haus/plain` are no longer exported): schemas come from `.schema.haus` files, typed by `@haus-fmt/import`; for schemas in code, use `@haus-fmt/effect`.
  - **`@haus-fmt/import`**: the plain target exports a schema file's compiled `schema` and a handle per type; the `npm` option is gone, `bundles` imports a library's package value; packages are never looked for.

### Patch Changes

- Updated dependencies [d5bf93a]
- Updated dependencies [d5bf93a]
- Updated dependencies [cc027a3]
- Updated dependencies [cc027a3]
- Updated dependencies [b322e0d]
- Updated dependencies [816f39f]
- Updated dependencies [16a7ff9]
- Updated dependencies [b265fdc]
- Updated dependencies [c746e03]
- Updated dependencies [c746e03]
- Updated dependencies [4db97d1]
- Updated dependencies [1034c68]
- Updated dependencies [1034c68]
  - @haus-fmt/effect@0.2.0
  - @haus-fmt/haus@0.2.0
