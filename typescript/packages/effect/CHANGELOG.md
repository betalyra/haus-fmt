# @haus-fmt/effect

## 0.3.0

### Minor Changes

- 23282e2: Stricter where 1.0 would otherwise fix it for good: a raw U+2028 or U+2029 is `control-character` in haus text and schema files (write `\u{2028}`; JSON may still have them), the imports of a schema file come before its definitions, `< | >` and an empty `by` are errors, and in the rule language a blank stands between the parts of a pattern and after a number that a word follows. A stream that starts with `#haus` is `version-directive` at once, and an import that reaches a file with the entry file's id is `import-cycle`.
- fa7e010: `parsePlain`, `parseWith`, `parseWithAsync` and `formatText` take the limits of spec §7 as their last argument.
  
  The steps before decoding (`Schema.compile`, `Schema.withCodec`, reading files) fail with `HausError<never>`, so a chain of steps keeps the type of a codec's own error.
  
  A rule on something other than a variant says what to write instead: a type of its own for the value.
  
  `@haus-fmt/effect`: `Haus.Positional` refuses more arguments than the struct has fields, and fewer than it needs (`wrong-payload`); an extra one was dropped. A codec for a schema of `Haus.compile` type-checks without a cast. Mistakes with codecs throw a `HausConfigError` instead of an `Error`.
- f48e1de: A web `ReadableStream` that isn't read to its end (an error, `break`) is cancelled, and `@haus-fmt/effect` closes every source with the stream, also when a client stalls and the reading is interrupted.
  
  `@haus-fmt/effect`, for data from strangers:
  
  - A recursive union of a record without a tag beside tagged records or an `Option` is refused when the decoder is built: Effect would try each member, in exponential time.
  - A union of many literals is looked up, not tried one by one.
  - An error never shows a value that `Schema.RedactedFromValue` makes secret, and a message shows keys of the data cut and escaped.
  - A record of the data is never taken for one of Effect's own values (`{ "~effect/BigDecimal": 1 }`), and a field named `constructor` or `toString` is there only if the data has it.
  - A web stream or async iterable that fails (a client gone) is a typed `HausSourceError` with the source's error as its `cause`, no longer a defect: `Haus.decodeStream` and `Haus.decodeJsonLines` of such a source have it in their error type.
  - `Haus.decodeStream` and `Haus.decodeJsonLines` take `requireTerminator`: a stream cut off in its last value fails with `stream-truncated`.
  - With a codec, an error of the type's own schema keeps its code (`out-of-range`, `missing-field`) instead of `codec-rejected`.
- f48e1de: `Value.withLimits(limits)` gives the constructors of values with other limits than the default ones (spec §7.2).
  
  Integers in rules are exact in three places where they were rounded: a default beyond 2^53 (`x ?? 9007199254740993`), a sum that leaves ±2^53 and comes back, and arithmetic on the length of a text longer than 16 Mi characters, read with a raised `maxTextLength`.
  
  `@haus-fmt/effect` does work for the fields a record has, not for each field of its schema, in its own steps of decoding and encoding.
  
  Invalid UTF-8 in a stream is `invalid-utf8` in browsers and Deno too, a `package.json` that isn't UTF-8 is ignored like one that isn't JSON, and a message shows at most 256 characters of a path.
  
  `x mod m` is exact for every modulus up to 2^53, and so are integers just below it. A hex number is read with any `maxNumberLength`: a very large one threw a RangeError.
- 0df3138: Reading a schema package reads only its `package.haus` and `schema.haus`. The version of a `package.json` beside them is no longer compared (`haus package check` does that before a package is published), and the seven error codes about publishing are gone from the catalogue: `package-version`, `package-name`, `package-files`, `package-wrapper`, `package-install-script`, `package-crate` and `undeclared-package`. `node_modules` is an ordinary word in a package's name.

### Patch Changes

- bd0de3a: Two types of schema files work as in every other language: a case with an empty record (`< A {} >`) takes `A {}` and not `A` alone, and a `Maybe` inside itself (`type T = Maybe T`) is tagged in schema-based JSON under its other names too (`type Used = T`).
- bd0de3a: `...` before any lowercase word is `row-parameter`. A `root` option that names a file is `import-outside-root`. A package in a folder whose `schema.haus` is a link or a directory is `package-path` where an import reaches it, and no longer an unknown package. `@haus-fmt/effect`: `undefined` for a field of type `Any` can't be encoded.
- bd0de3a: The place of an error in a payload that lists a field `_tag` is right when the data also has an unlisted field `value`: `$._tag`, not `$.value._tag`.
- Updated dependencies [23282e2]
- Updated dependencies [fa7e010]
- Updated dependencies [f48e1de]
- Updated dependencies [f48e1de]
- Updated dependencies [bd0de3a]
- Updated dependencies [f59bcdc]
- Updated dependencies [f48e1de]
- Updated dependencies [477aa55]
- Updated dependencies [0df3138]
- Updated dependencies [3e9f571]
  - @haus-fmt/haus@0.3.0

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
