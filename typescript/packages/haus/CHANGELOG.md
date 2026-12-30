# @haus-fmt/haus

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
- f59bcdc: `inferSchema` knows the official packages: where every value is a `Money`, a `LatLng`, a `Url` and so on, its rule included, the schema imports that type (`import @haus-fmt/money (Money)`) instead of describing its shape. Data with an empty array, or a `Maybe` only seen as `None`, gets a schema too, with `Any` and a comment at the place to fill in: only a real conflict (several kinds at one place, a tag in several forms) is a `HausInferenceError`. `inferenceProblems` still lists those places.
- f48e1de: The depth limit counts `Some { … }`, a tag with one record, as one level in `h.decode`, `h.encode` and `h.fromJson` too, and a `Date("…")` as a level when it is encoded. An error writing schema-based JSON is at its place in the haus value (`$[0]`), not in the JSON (`$.value`).
- 0df3138: Reading a schema package reads only its `package.haus` and `schema.haus`. The version of a `package.json` beside them is no longer compared (`haus package check` does that before a package is published), and the seven error codes about publishing are gone from the catalogue: `package-version`, `package-name`, `package-files`, `package-wrapper`, `package-install-script`, `package-crate` and `undeclared-package`. `node_modules` is an ordinary word in a package's name.

### Patch Changes

- bd0de3a: `...` before any lowercase word is `row-parameter`. A `root` option that names a file is `import-outside-root`. A package in a folder whose `schema.haus` is a link or a directory is `package-path` where an import reaches it, and no longer an unknown package. `@haus-fmt/effect`: `undefined` for a field of type `Any` can't be encoded.
- 477aa55: Errors in JSON text are at the same line and column as in every other language: a bad `\u` escape at its backslash, a number that breaks off (`1.`, `1e`) at its first character, a second byte order mark in JSON Lines after the first.
- 3e9f571: A definition of a schema file (`schema.file.definition("Url")`) has its rule's `ok` examples, `examples`, each as the schema writes it.

## 0.2.0

### Minor Changes

- d5bf93a: Loading a schema and decoding with it take time linear in the schema and in the data, whatever the schema looks like. A schema has one limit, on what it costs to load (`schema-too-large`), the same in every binding; the limits on the number of types, instances and patterns are gone. A hostile schema of 637 KB that took 14 s and 1.8 GB to load is refused in 0.4 s.
  
  One limit for length, `maxTextLength` (16 Mi characters, `text-too-long`), replaces `maxStringLength`, `maxNodes` and `maxSteps`: it counts a whole text, each value of a stream, and a value built in code or encoded, as it is written out. `stringify`, `format` and `formatText` give a `Result`, since a pretty text can be too long.
  
  Errors around a `Secret` show nothing of the value, which may be the secret without its wrapper. `schema.file.files` has the warnings of every file of a schema, and `compileReport(schema.file)` what the schema costs.
- cc027a3: An error of a value read from text with a schema has the `line` and `column` where the value stands (`Schema.decode`, `Schema.decodeStream`, `Schema.fromJson`), also in its JSON form. They are looked for only after a failure, and the message stays without them.
  
  `Schema.declarations(schema)` gives a TypeScript module with the types of a schema and their typed handles, for a script that writes `order.types.ts`.
  
  Writing a `closed` record with a field its type doesn't list is an error, `unknown-field` at the field, as decoding one is; it was dropped silently. A property that is `undefined` counts as missing, and open records still leave such fields out.
  
  A schema given as text has the limit of a schema file: more than 1 MiB is `file-too-large`.
- 816f39f: The stream option (spec §11): `format(values, { stream: true })` and `h.formatAll(schema, values, { stream: true })` write a comma after every top-level value, a single one too, in every layout, so that a log holding one value so far can be appended to. Without it nothing changes; `stringify` writes one value and ignores it.
  Comments are read left to right: a control or bidi character or a lone carriage return in a block comment that is never closed is reported at its place, before the missing `*/` (it was `unterminated-comment`), in data and schema files.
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
- 4db97d1: Reading a schema and compiling it take at most 16 MiB of texts together (schema files, manifests and `package.json` files, read or given as values), and reading lists at most 1,048,576 entries of directories: more is `too-many-files`, and the read stops there. The `list` method of a `Files` gets the most names the read takes, as `read` does for bytes.
- 1034c68: Checking data with a schema: `checkText` checks a data file's text and gives each issue a `code` and a `path`. A `Stream` is checked item by item, so a syntax error comes after the errors of the items before it; each missing field is an error of its own; the check stops after 200 errors (hints don't count) and says so (`stopped`).
  A tag that breaks the tag rule is `invalid-tag`, also when it holds a lone surrogate (it was `cannot-encode`).
  Codecs apply to every named type: the prelude's and std/time's too (`prelude#Decimal`, `std/time#Instant`), wherever the type occurs, in packages' types too. A codec whose id no type has never runs: `compiled.warnings` lists `unused-codec` for it.
