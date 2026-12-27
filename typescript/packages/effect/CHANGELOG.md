# @haus-fmt/effect

## 0.2.0

### Minor Changes

- d5bf93a: `maxTextLength` (16 Mi characters, `text-too-long`) replaces the limits `maxStringLength`, `maxNodes` and `maxSteps`, for encoded values too: an object shared so often that its value would be longer fails with it, at the value given, before Effect's encoder starts.
  
  Schemas with chains of tens of thousands of types compile, and a type that spreads bring to many places is built once. Errors around a `Secret` show nothing of the value.
- cc027a3: `Haus.decode` and `Haus.fromJson` give the errors of a value (`HausSchemaError`, `HausRuleRejected`, `HausCodecRejected`) the `line` and `column` where it stands in the text, also in the JSON form. The elements of a stream have none.
  
  Encoding a `closed` record of a schema file with a field its type doesn't list is an error, `unknown-field` at the field, also for what a codec's `encode` gives; it was dropped silently. A property that is `undefined` counts as missing, and open records still leave such fields out.
- 16a7ff9: The official package `@haus-fmt/net` is built in, like `@haus-fmt/money` and `@haus-fmt/geo`: `import @haus-fmt/net (Url, Email, Ipv4, Ipv6, Ip)` needs nothing given. `Url` is an absolute URI of RFC 3986 (a fragment allowed, ASCII only), `Email` WHATWG HTML's valid email address with a dot-atom local part and RFC 5321's lengths, `Ipv4` dotted-decimal without leading zeros, `Ipv6` RFC 4291's text forms without a zone id, `Ip` either; their rules are in the package's schema and always checked. `@haus-fmt/haus/net` exports the package value `net`, the handles and their ids (`URL_ID`, …); `@haus-fmt/effect/net` exports `netAsStrings`, a codec giving each of them as its text.
- b265fdc: The packages state the oldest Node they are tested on: 24.
- c746e03: `@haus-fmt/effect` is the recommended, full-featured way to use haus in TypeScript, on the packages round of `@haus-fmt/haus` (breaking, 0.x minor):
  
  - **Schemas from files, read apart from compiling.** `Haus.readSources(path, { packages, folders, root })`, `Haus.readPackage` and `Haus.readPackages` are Effects that need Effect's own `FileSystem` (provide `NodeFileSystem.layer` from `@effect/platform-node`, or Bun's): the core's read with the file rules of spec §13.3, answered by `FileSystem` with the checks of a real file system (no link followed, regular files only, the file opened the one `lstat` saw). `Haus.compile(sources)` reads nothing and needs no service: the core compiles (packages, rules, `missing-rule`), and its types become Effect schemas. `Haus.Sources.make` and `Haus.Package.make` make sources and packages from plain data; `Haus.fromSchema` takes a schema `@haus-fmt/haus` compiled.
  - **Rules on by default.** A package's rules are checks of their types, before any codec and whatever the codecs (`Money(1, Eur)` is `rule-rejected`, a `HausRuleRejected` with the type's id and the rule's name); a reached rule without an implementation is `missing-rule` at compile. `Haus.Package.withRule(pkg, type, rule)` supplies one (a filter, as `Schema.makeFilter` takes), `Haus.Package.shapeOnly(pkg)` opts out.
  - **Errors.** Reading and compiling fail with `HausCompileError` (a code; a line and column for a schema file's error) or `HausConfigError`.
  - **Secrets.** Encoding refuses a `Redacted` (`cannot-encode` at the secret's place) unless `revealSecrets: true` (`Haus.encode`, `encodeStream`, `encodeValue`, `toJson`, `toJsonValue`, `encodeJsonLines`).
  - **Values checked when built.** Encoding checks every limit of the call (string, key, tag, number and byte lengths, depth, nodes) as the core's encoder does; `Haus.toHausJson(value)` is total and takes no limits.
  - **The official packages** move from `@haus-fmt/money/effect`, `@haus-fmt/geo/effect` and `@haus-fmt/uuid/effect` to `@haus-fmt/effect/money`, `/geo` and `/uuid`: the package values (for `Package.shapeOnly`) and codecs for host types (`currencyAsString`, `geoTypes`, formerly `wgs84Types`, and `uuidAsString`); their rules need no codec.
  - `Haus.compileSchemaFile` and `Haus.fromSchemaFile` are no longer exported (they skipped packages' rules): compile `Sources`.
  - **Typed rejections.** A package's rule's rejection is a `HausRuleRejected` (`rule-rejected`, with `type`, `rule`, `path`, `place`), a codec's a `HausCodecRejected<E>` (`codec-rejected`, with `type` and your error as `cause`), so `Effect.catchTags` tells them apart. `Haus.codec(type, { decode, encode })` takes a typed pair with Effect's `Result`, and `Haus.decode` collects the codecs' error types into its error channel; a codec built from the base schema keeps an untyped cause. `HausError` includes `HausRuleRejected`.
  
  `@haus-fmt/haus`: the compact and minimised writers (the compiled closures and the generated code) check a map key's length, and every encoder a byte string's, as the generic path and the constructors do (`key-too-long`, `string-too-long`).
- 4db97d1: Reading a schema and compiling it take at most 16 MiB of texts together (schema files, manifests and `package.json` files, read or given as values), and reading lists at most 1,048,576 entries of directories: more is `too-many-files`, and the read stops there. The `list` method of a `Files` gets the most names the read takes, as `read` does for bytes.
- 1034c68: Every type of the prelude takes a codec, by its id (`Haus.prelude("Int")` for `prelude#Int`), not only `Decimal`: it applies to every value of the type, in packages' types too, and the declarations type each through `Haus.Lookup`.

### Patch Changes

- b322e0d: Encoding errors point into the host object. A `HausSchemaError` from `Haus.encode`, `encodeValue`, `encodeStream`, `toJson` and the other encoders has its `path` in the value you gave it, wherever the error is found (by Effect's encoder, by the conversion to haus after it, or by a type's rule on the value written), and its message ends with that place: `Expected number\n  at $.order.items[3].price`, `1e+39 is too large for Float32\n  at $.order.note.value.f` (an Option's content is `value`, a payload's arguments `values[i]`, a positional argument its field, a stream item's place starts with `$[i]`). The conversion used to name an Option's content `0` and a positional argument by its index, and plain data below `Schema.Unknown` had no place below the field. `place`, and the JSON form's `path`, is the place in the haus value written (spec §17), as `@haus-fmt/haus` and every binding report it: `$.order.note[0].f`, also for the errors Effect's encoder finds (it was the host object's place there).
- Updated dependencies [d5bf93a]
- Updated dependencies [cc027a3]
- Updated dependencies [816f39f]
- Updated dependencies [16a7ff9]
- Updated dependencies [b265fdc]
- Updated dependencies [c746e03]
- Updated dependencies [c746e03]
- Updated dependencies [4db97d1]
- Updated dependencies [1034c68]
  - @haus-fmt/haus@0.2.0
