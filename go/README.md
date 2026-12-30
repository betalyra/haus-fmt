# haus for Go

**A data format for humans: friendly to write, pleasant to read, and at home in your code.**

> **Highly experimental.** This module has the parser, the formatter, the stream reader, the canonical form and hashing, the three JSON mappings, schemas, packages, rules and checks (package `schema`, with the standard modules and the official packages built in), and codecs onto Go types for the official packages (`ext/money`, `ext/geo`).

```sh
go get github.com/betalyra/haus-fmt/go
```

It follows the [specification](https://github.com/betalyra/haus-fmt/tree/main/spec): exact numbers, limits enforced while parsing, error positions in code points, and an error code from the catalogue on every error. It needs Go 1.26 or later and uses only the standard library.

```go
import haus "github.com/betalyra/haus-fmt/go"

v, err := haus.Parse([]byte(`{ id: 7, total: Money(44.40, EUR), status: Shipped { tracking: "DE-4711" } }`))
if err != nil {
	log.Fatal(err)
}
order := v.(haus.Record)
if s, ok := order.Get("status"); ok {
	if st, ok := s.(haus.Variant); ok && st.Tag().String() == "Shipped" {
		payload, _ := st.Payload() // the record of Shipped { … }
		tracking, _ := payload.Get("tracking")
		fmt.Println("shipped:", tracking) // DE-4711
	}
}

n, _ := haus.Parse([]byte("19.90"))
fmt.Println(n.(haus.Number)) // 19.90: exact, never a float

values, err := haus.ParseAll([]byte("Log { a: 1 },\nHeartbeat,\n")) // a stream: every top-level value
```

Values are `haus.Number`, `haus.String`, `haus.Bytes`, `haus.Array`, `haus.Record` and `haus.Variant`, the six kinds of spec §1, behind the sealed interface `haus.Value`; use a type switch to tell them apart. A `Number` keeps its normalized literal (`0xFF` is `255`, `1E+05` is `1e5`, `19.90` stays `19.90`); `BigInt` gives an integer as a `*big.Int`, and converting to a float is up to you. A `Record` keeps its fields in source order, with `Get`, `Len`, `All` and `Fields`. `haus.Equals` is equality as in spec §2: field order doesn't matter, `1.0` and `1` differ, and `Tag { … }` equals `Tag({ … })`.

A `Value` is always a valid haus value within the limits of spec §7: building one is the only step that can fail. The readers build valid values as they read; the constructors (`haus.NewString`, `haus.NewBytes`, `haus.ParseNumber`, `haus.NewTag`, `haus.NewArray`, `haus.NewRecord`, `haus.NewVariant`) check what they are given against every limit and fail with the code of the mistake: `invalid-number` for text that isn't a number literal, `duplicate-key` for a key twice, `invalid-tag` unless a tag matches `[A-Z][A-Za-z0-9_]*`, `nesting-too-deep` and `text-too-long`, and so on. They use the default limits; the same constructors of a `haus.Builder` (`haus.NewBuilder(limits)`) use its own. `haus.MustTag("Some")` and `haus.Must` are for values known when the program is written:

```go
some := haus.Must(haus.NewVariant(haus.MustTag("Some"), haus.NumberFromInt(1)))
if some.Tag() == haus.MustTag("Some") { /* tags compare by name; some.Tag().String() is "Some" */ }
```

Values don't change: their fields are unexported, constructors copy what they are given and accessors give copies or iterators, so a value can't be changed after it is built or contain itself; a changed value is a new one built from the parts. So writing a value (`FormatValue`, `ToHausJSON`), its canonical form, hash, equality and order (`Canonical`, `Hash`, `Equals`, `Compare`) never fail, but for the length of the pretty layout ([Formatting](#formatting)). The zero values are values (`0`, `""`, `x""`, `[]`, `{}`) but for the zero `Variant`, which has no tag: like a nil `Value`, it is no haus value, constructors reject it inside the values they build (`cannot-encode`), and the functions of the package panic when given one.

## Errors

Every error is a `*haus.Error` with a `Code` (spec §17), a `Message`, and for an error in text a 1-based `Line` and `Column`, counted in code points:

```go
_, err := haus.Parse([]byte("{ ok: true }"))
var e *haus.Error
if errors.As(err, &e) {
	fmt.Println(e.Code, e.Line, e.Column) // boolean-literal 1 7
}
```

`haus.CodeBooleanLiteral` and the other `Code…` constants are generated from the catalogue, [`spec/errors.haus`](../spec/errors.haus); `e.Code.Hint()` is the usual fix and `e.Code.Docs()` its documentation. `json.Marshal(e)` writes the JSON form of spec §17:

```json
{"code":"payload-newline","message":"the payload of Heartbeat must start on its line: expected ',', found '{'",
 "line":2,"column":1,"expected":"','","found":"'{'",
 "hint":"Put the payload on the tag's line, or add a comma if they are two values.",
 "docs":"https://haus-fmt.org/docs/errors#payload-newline"}
```

A rule's rejection (`rule-rejected`) has the member `type` too, and so has an application's codec's (`codec-rejected`), whose `Cause`, the codec's own error, is no member.

## Limits

`haus.ParseAllWith(src, haus.Limits{MaxDepth: 64})` sets limits (spec §7); fields left at zero keep their defaults (`haus.DefaultLimits()`): depth 256, 1000 characters per number literal (and so 829 hex digits), exponents up to ±6144, and the text limit, `MaxTextLength`: 16 Mi characters. Reading and writing with a schema takes them as `schema.WithLimits(limits)`. It is the one limit of length (`text-too-long`), and counts

- a text given whole, before it is parsed (`Parse`, `ParseAll`, `Format`, a JSON text);
- each value of a stream, and each line of JSON Lines: it bounds what a reader holds, so a stream can be of any length;
- a value built in code, as it is written out (its canonical form, and two characters for a comma and a line break). A value whose arrays share one another is small in memory and can be exponentially longer written out: the constructor that would go over the limit fails;
- formatted text (below).

`MaxDepth` can be at most `haus.MaxSupportedDepth`, 10000: the parser and the formatter recurse once per level, and a larger or a negative limit is rejected with the code `unsupported-depth`. `haus.CheckValue(v, limits)` tells whether a reader with other limits reads a value back.

## Streams

`haus.NewStreamReader(r, haus.StreamOptions{})` reads the values of an `io.Reader` one at a time (spec §6), holding at most one value in memory:

```go
reader := haus.NewStreamReader(conn, haus.StreamOptions{Strict: true})
for v, err := range reader.All() {
	if err != nil {
		return err // stream-truncated if the last value has no comma after it
	}
	handle(v)
}
```

A value is returned as soon as the comma after it is read, and an error in a value no later than that. Errors have the same codes and positions as when the whole input is parsed at once, but come in the order of the stream: the values before a byte that isn't UTF-8 come first. `Strict` requires a comma after the last value, so that a stream cut off after a complete-looking value is an error.

## Formatting

`haus.Format(src, haus.DefaultFormatOptions())` rewrites text in one of the three layouts of spec §11: `Pretty` keeps comments and blank lines, `Compact` writes one item per line, and `Minimised` drops the whitespace between tokens. Numbers, byte strings and `"…"` strings keep their spelling. `haus.NewFormatOptions(haus.Pretty, indent, width)` gives the pretty layout's options, taken literally: indent 0 indents nothing, and with width 0 nothing fits, so every non-empty array and positional payload is written one entry per line. `DefaultFormatOptions()` is indent 2, width 80; the zero `FormatOptions{}` is not. A negative indent or width, or an indent above 16 (`haus.MaxIndent`), fails with `haus.ErrInvalidOptions`, a plain error without a code. Compact and minimised ignore both: `haus.Compact.Options()`. `WithStream(true)` says the file is a stream, in every layout: a comma after every top-level value, a single one too, so that a log holding one value so far can be appended to (spec §11); without it, a single value has none. `haus.HasComments` tells a tool that rewrites files in place in the compact or minimised layout whether it would drop comments.

`haus.FormatValue(v, opts)` and `haus.FormatValues(vs, opts)` write values built in code: numbers normalized, byte strings in lowercase hex, strings with the fewest escapes, and several values with a comma after each (a single one too with `WithStream(true)`).

Pretty indents each line by its depth, so its text can be many times longer than the value. Formatted text has the text limit of the options (`WithLimits`): `Format`, in every layout, and the pretty layout of `FormatValue` fail with `text-too-long` rather than write what no reader with that limit reads back. In the compact and minimised layouts `FormatValue` can't fail.

Every writer has a form that writes to an `io.Writer` in pieces and never holds the text whole: `FormatTo`, `FormatValueTo`, `FormatValuesTo`, `CanonicalTo`, `WriteHausJSON`, `WriteHausJSONLines`, and in package `schema` `Type.FormatTo`, `Type.JSONTo` and `Type.JSONLinesTo`.

## Canonical form and hashing

```go
v, _ := haus.Parse([]byte(`Order { total: 19.90, id: 0xFF, "x-y": 1e+5 }`))
s := haus.Canonical(v) // Order{id:255,total:19.90,"x-y":1e5}
h := haus.Hash(v)      // SHA-256 of the canonical form, 64 hex digits
```

`haus.HashAll(values)` hashes a whole file; the items of a stream are hashed one by one with `haus.Hash`. `haus.Compare` orders values by their canonical forms. None of them can fail, and none uses the call stack for nesting. The hash is unkeyed: don't publish the hash of a document with private content (spec §9).

## Goroutines

Parsing, writing, formatting, `Canonical`, `Hash` and `Equals` keep their state in the call (pooled parsers and buffers are taken for one call), and values, `Sources`, `Package`s, a compiled `*schema.Schema`, its `Type`s and codecs don't change once built, so goroutines can share them; the tests check this under `-race`. A `StreamReader` belongs to one stream.

## Schemas

Package `schema` reads schema files (`.schema.haus`, spec §14) with their imports, and decodes values with their types (spec §15):

```go
import "github.com/betalyra/haus-fmt/go/schema"

sources, err := schema.ReadSources("order.schema.haus") // the file and the files it imports
acme, err := schema.ReadPackage("schemas/acme")           // a package's directory
s, err := schema.Compile(sources, schema.WithPackage(acme)) // reads no file
if err != nil {
	log.Fatal(err) // order.schema.haus:3:12: unknown type Strin [unknown-type]
}
order, err := s.Type("Order")
v, _ := haus.Parse([]byte(`{ id: 0x10, total: 19.90, note: "ignored" }`))
decoded, err := order.Decode(v) // {id:16,total:19.90}: the value a writer writes back
var e *haus.Error
if errors.As(err, &e) {
	fmt.Println(e.Code, e.Path) // type-mismatch $.items[2].price
}
```

`Decode` gives the value an encoder writes back: integers in decimal (`-0` as `0`), floats in their one spelling (`0.10` as a `Float64` is `0.1`), the fields an open record doesn't list left out, and everything else as it was (sharing memory with the input). Errors have the code and the path of the failing value; an error inside a `Secret` is `invalid-secret`, at the secret, with nothing of its value, and where a type has a `Secret` below it (`Maybe (Secret String)`), an error about a value of another kind says only its kind. The error's `Path` has every key whole; its text shows long ones cut. Decoding takes time linear in the input, whatever the schema: its steps are counted, and one that takes more than spec §15 allows stops with `step-budget`. A secret is not a value: decoding gives a `schema.Decoded`, which prints, formats, logs and marshals with `encoding/json` each secret in it as `<redacted>`; `Value()` gives the `haus.Value` when it holds no secret, `Secrets()` their places, and `Reveal()` the value with its secrets. Encoding (`Encode`, `Type.Format`, `Type.ToJSON`) refuses a value of a `Secret` type with `cannot-encode`, at the secret, unless it is given `schema.RevealSecrets()`: a program that saves a document with a secret in it again sets it. `DecodeAll` and `DecodeStream` decode a file or a stream with a `Stream` definition; paths then start with the value's index, `$[3].total`.

`Type.Parse` reads text and decodes it, as `haus.Parse` and `Decode` do, without checking again what the parser checked; `Type.Format` encodes a value and writes it, the text and errors of `Encode` and `haus.FormatValue`, in one pass in the compact and minimised layouts (it writes the value as it checks it, without building the encoded value):

```go
decoded, err := order.Parse([]byte(`{ id: 0x10, total: 19.90 }`))
v, _ := decoded.Value() // ok: an order holds no secret
text, err := order.Format(v, haus.Minimised.Options()) // {id:16,total:19.90}
```

Loading a schema takes time linear in its files and its load cost, which is counted before the work it stands for: a schema over the budget is `schema-too-large` (spec §14, "The compiled schema and its cost"). `Schema.Warnings` is what to point out in the schema file, and `Schema.Files` gives the same for each file it loaded, imported ones included; all files together give at most `MaxWarnings` (200), and `WarningsLeftOut` counts the others. `Schema.CompileReport` is the report of test-suite/rules/formats.md, Appendix B.

Every rule of spec §14 and §13.3 is checked when a schema is compiled: names, arities, spreads, guarded and non-growing recursion, attributes, imports. The standard modules `std/time` and `std/uuid` are built in (`schema.CheckTime(typeName, text)` checks a std/time string by its type's rule), and so are the official packages `@haus-fmt/money`, `@haus-fmt/geo` and `@haus-fmt/net` (`schema.Official(name)`), which can't be replaced: a package given with one of their names must be the built-in one (`duplicate-package`). Reading is apart from compiling (spec/packages.md §2): `schema.ReadSources(file, opts…)` reads a schema file and the files its relative imports reach, `schema.ReadPackage(dir)` and `schema.ReadPackages(folder)` read packages (`ReadPackageFS` and `ReadPackagesFS` the same in an `fs.FS`, such as the schema package a Go module embeds with `//go:embed`), and `schema.NewSources(entry, files)` and `schema.NewPackage(manifest, schema)` make the same from plain data. `schema.Compile(sources, opts…)` reads no file, and nothing is ever looked for: every package that isn't official is given with `schema.WithPackage`. A package given by its directory or as a value wins over one of the same name found in a folder. `schema.Load(file, opts…)` is reading and compiling in one call. Relative imports stay inside the build's root (`schema.Root(dir)`, by default the real directory of the file `ReadSources` starts from, a relative one relative to that directory; `..` names above it are `import-outside-root`, before anything is looked at), and messages show paths relative to it. The entry file and the root are resolved to real paths once; a relative import follows no symbolic link: each name of its path must be listed by its directory with that spelling and must not be a link (`import-not-found`, without saying where it points), and a file in a package's directory, looked for up to the root, is `package-path` (a directory there that can't be listed is `import-not-found`). Every file is a regular file, opened without following a link at its last name and without blocking (`O_NOFOLLOW | O_NONBLOCK` on Unix, `FILE_FLAG_OPEN_REPARSE_POINT` on Windows) and checked on the opened file; names are spelled as their directories list them; each file is read once, within the limits of spec §13.3 (64 KiB manifests, 1 MiB schema files, 256 files and 16 MiB of them together, 4096 entries in a folder of packages, 1,048,576 in the other directories it lists together), and reading stops at the limit. A file tree follows no links. `schema.Parse` compiles a schema from text; it imports the standard modules and packages, but no files. An import of the former package `@haus-fmt/uuid` that no package given has is `import-not-found` with a hint to import `std/uuid`.

**Rules.** A type's rule is written in the rule language beside the type, in any schema file: the application's, a package's `schema.haus`, a standard module's (spec/rules.md). A compile loads the rules of every file it reaches and fails with `rule-invalid` or `rule-too-large` for one that doesn't load (spec/rules.md §8); it checks a rule's examples against the type's shape and doesn't run them. Every rule is checked by one rule engine, std/time's and std/uuid's included, with no code for particular types (spec/rules.md §9.6): always, with no way to turn it off, on the value the schema decoded, normalised and without codecs (an inner type's codec never changes what an outer type's rule sees), the same value in a check as when decoding, and before the type's codec. A rejection is `rule-rejected` at the type's place, whose `haus.Error` has the type's id in `Type` (a check's `Issue` too) and the rule's message as its `Message`; when encoding it is `cannot-encode`, without `Type` and with the type's id and the rule's message in its `Message`, and inside a `Secret` `invalid-secret`, with neither. A std/time string its type's rule rejects is `invalid-time` at the string instead (spec §15). A manifest with the `rules` field of packages.md 0.2 is `package-manifest` when a compile reaches the package. The engine matches a pattern in one pass: a DFA of its position automaton is made when the schema is loaded, within what the load cost of the pattern pays for (else the automaton is simulated). The operations of a clause are done at most once for a value, on the stack for most rules. `internal/cmd/haus-rule-runner` is the batch runner of test-suite/rules/formats.md, Appendix A, which the rules suite runs: `go build -o $TMPDIR/go-rule-runner ./internal/cmd/haus-rule-runner && node ../test-suite/rules/check.ts -- $TMPDIR/go-rule-runner`.

**Codecs** (`schema.Codec`, spec §13.4) choose host types for named types by their id, given to the compile with `schema.WithCodec`. They run after the type's schema, its rule included, carry no rules, and may reject more values, never fewer: a codec's own error is `codec-rejected`, with the codec's type id in `Type` and the codec's error as `Cause`, which `Unwrap` gives (`errors.As`, `errors.Is`), its message the error's. `schema.Decode[T](t, text)` and `schema.DecodeAs[T](t, v)` give the host value of the type's codec, `schema.EncodeFrom(t, x)` encodes one. A codec can be for any named type without arguments: of your files, of a package, of a standard module (`std/time#Instant`, `std/uuid#Uuid`) or of the prelude (`prelude#Decimal`, which then applies to every `Decimal`, in packages' types too), also the type a value is decoded as. Two codecs for one id, or one for a type that can't have one (a generic type, a `Stream` definition), are a mistake of the configuration, which `Compile` returns as an error without a code; a codec whose id no type has is the warning `unused-codec` of `Schema.Warnings`. A codec's error when encoding (`schema.EncodeFrom`) is `cannot-encode`, at `$`. `schema.InstantTime` is an opt-in codec from `Instant` to `time.Time`, which keeps the instant and its offset but not the spelling. `schema.Secret[T]` holds a value that prints, formats, logs and marshals as `<redacted>`, until `Reveal`.

## JSON

Three forms connect haus and JSON (spec §16). The caller says which form it reads; the data never decides.

```go
v, _ := haus.ImportJSON([]byte(`{"price": 19.90, "tags": ["a"], "note": null}`)) // any JSON: { price: 19.90, tags: ["a"], note: None }
out := haus.ToHausJSON(v)         // self-describing: {"_haus":1,"_value":{"_rec":{"price":{"_num":"19.90"},…}}}
back, _ := haus.FromHausJSON(out) // equal to v (spec §2), and every accepted text is the form of exactly one value
```

Numbers keep their exact text (never a float), readers accept only I-JSON (no duplicate member names, no unpaired surrogates), and the text limit is that of the JSON text, as it is written. JSON Lines: `haus.ToHausJSONLines`, `haus.FromHausJSONLines`, `haus.ImportJSONLines`, and `haus.ReadHausJSONLines(r, opts)` and `haus.ReadImportJSONLines(r, opts)`, which hold one line at a time.

Schema-based JSON (§16.3) is the JSON a JSON consumer expects, written and read with a type:

```go
order, _ := s.Type("Order")
j, err := order.ToJSON(v)     // {"id":"7",…,"total":{"_tag":"Money","values":["44.40",{"_tag":"EUR"}]},"status":{"_tag":"Shipped","tracking":"DE-4711"}}
d, err := order.FromJSON(j)   // the decoded value, as order.Decode gives it
```

`Int`, `Int64`, `UInt64` and `Decimal` are strings, bytes base64, the prelude's `Maybe` is `null` or the value where that is unambiguous (tagged otherwise), a closed enum is its tag as a string, and other variants are objects with `"_tag"`. Reading applies the rules of decoding (open records ignore members, unknown tags of open variants are unknown values) and the rules and codecs of the schema. `Type.ToJSONLines`, `FromJSONLines` and `ReadJSONLines` do the same for JSON Lines. A record case with a field named `_tag` or `_args` has no JSON form: converters fail on its values (`no-json-form`), and `Schema.Warnings` points at it when the schema loads.

## Checking data

`Schema.CheckText(typeName, text)` reports every problem of a data file, not only the first, with positions: errors, and hints for fields and tags an open type doesn't list (`unlisted-field`, `unlisted-tag`, with a "did you mean") and for deprecated fields and tags the data uses. A problem inside a `Secret` is one error at the secret, and nothing inside a secret is shown.

```go
for _, issue := range s.CheckText("Root", text) {
	fmt.Println(issue) // 4:17: $.lines[1].qyt: qyt is not a field of this closed record. Did you mean qty? [unknown-field]
}
```

`Schema.Check` does the same for values without text; `Issue` has `Severity`, `Code`, `Message`, `Path` (long keys cut), `Line`, `Column`, byte `Offset` and `End`, `Type` for `rule-rejected`, `Private` where its place in the text may be or hold a secret, which a tool then doesn't show, and marshals to the JSON form of spec §17.

The errors are those of spec §14, "Every error": each error once (a record missing two fields has two `missing-field`), nothing below a value that failed at its own level, an error inside a `Secret` once at the secret, and after a syntax or limit error of a document that one error. A `Stream` type is checked item by item, as `DecodeStream` reads it, so a syntax error comes after the errors of the items before it (an issue with a line and column, and no path). The issues are a multiset, their order is not part of the result. A check reports at most `MaxIssues` (200) errors for the whole file, and `MaxHints` (200) hints, counted apart. `Schema.CheckTextResult(typeName, text, schema.CheckOptions{First: true})` (and `CheckValues` for values) stops at the first error, with the hints found before it; its `CheckResult` has the `Issues` and `Stopped`, set when the check stopped at the cap with more to report.

## The official extensions

The official packages are built into `schema`, with their rules in their schemas, which are checked whatever codecs are set: `Money(44.40, Eur)` is `rule-rejected` with or without one. `github.com/betalyra/haus-fmt/go/ext/money` and `…/ext/geo` hold codecs onto Go types, which only choose the host type: `money.MoneyCodec` and `money.CurrencyCodec` (`money.Money`, `money.Currency`), `geo.LatLngCodec` and `geo.BBoxCodec` (`geo.LatLng`, `geo.BBox`). A host value the rules reject is `cannot-encode` from `schema.EncodeFrom`, which checks the value the codec gives. `Uuid` is in the standard module `std/uuid`, a tag around its text.

```go
s, err := schema.Compile(sources, schema.WithCodec(money.MoneyCodec, geo.LatLngCodec))
root, _ := s.Type("Root")
_, err = root.Parse(text) // $.total[1]: type @haus-fmt/money@1#Currency: a currency is three capital letters A-Z, without payload [rule-rejected], with or without the codecs
```

`examples/order` writes codecs of its own onto these (cents, GeoJSON order) and one for the whole `Root`, decoded with `schema.Decode[Order]`.

## Examples

`examples/quickstart` and `examples/order` do the steps of the Rust and TypeScript examples on the shared files in `../examples`: `go run ./examples/quickstart`.

## Development

```sh
go test ./...                 # the conformance suites in ../test-suite, and unit tests
go test -race ./...
go test -run '^$' -fuzz FuzzParse -fuzztime 1m .
go test -run '^$' -fuzz FuzzSchemaParse -fuzztime 1m ./schema
go test -run '^$' -fuzz FuzzJSON -fuzztime 1m .
go test -run '^$' -fuzz FuzzSchemaJSON -fuzztime 1m ./schema
go test -run '^$' -bench JSON -benchmem . ./schema
golangci-lint run ./...
go generate                   # after editing spec/errors.haus: rewrites error_codes.go
```

## More details

- **Checking.** `CheckTextResult` reports at most `schema.MaxIssues` (200) errors and, counted apart, `schema.MaxHints` (200) hints: `Stopped` says it stopped at the errors' cap, `HintsLeftOut` counts the hints past theirs, which don't stop the check.
- **Files.** On Unix a relative import is walked on handles (`os.Root`): each directory is opened in the one before it and must be the directory checked, and the file is opened in the last one without following a link, so a directory swapped for a link while the schema loads is never followed. On Windows the walk is by path, each name checked for a reparse point. A file tree (`fs.FS`) follows the same rules, and each directory is listed once. A build has at most `schema.MaxFiles` schema files (256), `schema.MaxTexts` bytes of all its files together (16 MiB), `schema.MaxFolderEntries` entries in a folder of packages (4096) and `schema.MaxEntries` in all other directories it lists (1,048,576); reading stops at the limit, [`too-many-files`](https://haus-fmt.org/docs/errors#too-many-files).
- **Type ids.** The types of your own schema files have ids that start with `./`, then the file's path from the build's root (by default the entry file's directory) without `.schema.haus`, the same in every language: `./order#Order`, `./billing/common#Iban` (`s.Definition("Iban")`, `Type.ID()`). A codec for one takes the type's name, `schema.NewCodecFor("Iban", …)`, so no path is written in code. A file's id is never a package's or a standard module's: a file of yours called `std/uuid.schema.haus` defines `./std/uuid#Uuid`, and a codec for the standard `std/uuid#Uuid` never runs on it. A schema from text (`schema.Parse`) has the ids `./schema#Order`. The entry file's name and the directories from the root to it must be names an import could spell (letters, digits, `_`, `-`, `.`, not `.` first): `My Schema.schema.haus` is [`import-not-found`](https://haus-fmt.org/docs/errors#import-not-found). A package's `schema.haus` read as the entry file is that package: its types have the package's ids, and a package given with its name and other files is [`duplicate-package`](https://haus-fmt.org/docs/errors#duplicate-package).
- **Official packages.** A package whose name is in the scope `@haus-fmt/` and isn't an official one built in (`@haus-fmt/money`, `@haus-fmt/geo`, `@haus-fmt/net`) is [`package-manifest`](https://haus-fmt.org/docs/errors#package-manifest); in a folder it is skipped.
