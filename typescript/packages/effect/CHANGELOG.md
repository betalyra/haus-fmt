# @haus-fmt/effect

## 0.2.0

### Minor Changes

- c746e03: `@haus-fmt/effect` is the recommended, full-featured way to use haus in TypeScript, on the packages round of `@haus-fmt/haus` (breaking, 0.x minor):
  
  - **Schemas from files, read apart from compiling.** `Haus.readSources(path, { packages, folders, root })`, `Haus.readPackage` and `Haus.readPackages` are Effects that need Effect's own `FileSystem` (provide `NodeFileSystem.layer` from `@effect/platform-node`, or Bun's): the core's read with the file rules of spec §13.3, answered by `FileSystem` with the checks of a real file system (no link followed, regular files only, the file opened the one `lstat` saw). `Haus.compile(sources)` reads nothing and needs no service: the core compiles (packages, rules, `missing-rule`), and its types become Effect schemas. `Haus.Sources.make` and `Haus.Package.make` make sources and packages from plain data; `Haus.fromSchema` takes a schema `@haus-fmt/haus` compiled.
  - **Rules on by default.** A package's rules are checks of their types, before any codec and whatever the codecs (`Money(1, Eur)` is `rule-rejected`, a `HausRuleRejected` with the type's id and the rule's name); a reached rule without an implementation is `missing-rule` at compile. `Haus.Package.withRule(pkg, type, rule)` supplies one (a filter, as `Schema.makeFilter` takes), `Haus.Package.shapeOnly(pkg)` opts out.
  - **Errors.** Reading and compiling fail with `HausCompileError` (a code; a line and column for a schema file's error) or `HausConfigError`.
  - **Secrets.** Encoding refuses a `Redacted` (`cannot-encode` at the secret's place) unless `revealSecrets: true` (`Haus.encode`, `encodeStream`, `encodeValue`, `toJson`, `toJsonValue`, `encodeJsonLines`).
  - **Values checked when built.** Encoding checks every limit of the call (string, key, tag, number and byte lengths, depth, nodes) as the core's encoder does; `Haus.toHausJson(value)` is total and takes no limits.
  - **The official packages** move from `@haus-fmt/money/effect`, `@haus-fmt/geo/effect` and `@haus-fmt/uuid/effect` to `@haus-fmt/effect/money`, `/geo` and `/uuid`: the package values (for `Package.shapeOnly`) and codecs for host types (`currencyAsString`, `wgs84Types`, `uuidAsString`); their rules need no codec.
  - `Haus.compileSchemaFile` and `Haus.fromSchemaFile` are no longer exported (they skipped packages' rules): compile `Sources`.
  - **Typed rejections.** A package's rule's rejection is a `HausRuleRejected` (`rule-rejected`, with `type`, `rule`, `path`, `place`), a codec's a `HausCodecRejected<E>` (`codec-rejected`, with `type` and your error as `cause`), so `Effect.catchTags` tells them apart. `Haus.codec(type, { decode, encode })` takes a typed pair with Effect's `Result`, and `Haus.decode` collects the codecs' error types into its error channel; a codec built from the base schema keeps an untyped cause. `HausError` includes `HausRuleRejected`.
  
  `@haus-fmt/haus`: the compact and minimised writers (the compiled closures and the generated code) check a map key's length, and every encoder a byte string's, as the generic path and the constructors do (`key-too-long`, `string-too-long`).
- 1034c68: Every type of the prelude takes a codec, by its id (`Haus.prelude("Int")` for `prelude#Int`), not only `Decimal`: it applies to every value of the type, in packages' types too, and the declarations type each through `Haus.Lookup`.

### Patch Changes

- Updated dependencies [816f39f]
- Updated dependencies [c746e03]
- Updated dependencies [c746e03]
- Updated dependencies [1034c68]
  - @haus-fmt/haus@0.2.0
