# haus for Python

**A data format for humans: friendly to write, pleasant to read, and at home in your code.**

> ⚠️ **Highly experimental.** This package has the parser, the stream reader, the formatter and value writers, the canonical form, decoding with schemas and the JSON mappings.

```sh
pip install haus-fmt
```

The parser follows the [specification](https://github.com/betalyra/haus-fmt/tree/main/spec): exact numbers, limits enforced while parsing, and error positions in code points. It needs Python 3.11 or later and has no dependencies. On the common platforms it parses, formats, writes and decodes with a schema with a [native core](#the-native-core) compiled from Rust; everywhere else the same package runs as pure Python.

```python
import haus
from haus import Number, Record, Variant

order = haus.parse('{ id: 7, total: Money(44.40, EUR), status: Shipped { tracking: "DE-4711" } }')

match order:
    case Record({"status": Variant("Shipped", (Record(fields),))}):
        print("shipped:", fields["tracking"])  # String(value='DE-4711')

haus.parse("19.90")  # Number(text='19.90'): exact, never a float
haus.parse("19.90").to_decimal()  # Decimal('19.90')
haus.parse_all("Log { a: 1 },\nHeartbeat,\n")  # a stream: every top-level value
haus.parse_bytes(open("data.haus", "rb").read())  # UTF-8 checked, BOM skipped
```

Values are `Number`, `String`, `Bytes`, `Array`, `Record` and `Variant`, frozen dataclasses you can `match` on. Equality follows the spec: record field order doesn't matter, `1.0 != 1`, and `Tag { … }` equals `Tag({ … })`.

Their constructors build only haus values (spec §11): a number from any literal, normalized as the parser normalizes it with no limit on its length (`Number("1E+05").text == "1e5"`, `Number("0xFF").text == "255"`), `Array` and `Variant` from any iterable of values, `Record` from a mapping or `(key, value)` pairs, and `Bytes` from `bytes` (a `bytearray` or `memoryview` is copied). Anything else raises `haus.HausEncodeError` (a `ValueError`) at the path `$`, with the code of the mistake:

```python
Number("01")  # invalid-number: not a number literal (also "NaN", "")
Variant("lower")  # invalid-tag: tags are [A-Z][A-Za-z0-9_]*
Record([("a", Number("1")), ("a", Number("2"))])  # duplicate-key
String("\ud800")  # cannot-encode: a lone surrogate has no UTF-8 form (in a key too; a tag with one is invalid-tag)
Array([5])  # cannot-encode: not a haus value (so is Number(5))
```

So writing a value, its canonical form, hash and equality never fail for what it holds, only for the limits (below). Values are immutable: a record's `fields` is a read-only view of its own copy, so no value can contain itself, and the classes can't be subclassed. A value made past the constructors (`object.__new__`, `object.__setattr__`) isn't a haus value, and what any function does with one is undefined.

Text given as a `str` is read as the UTF-8 it encodes to: a lone surrogate, which a `str` can hold and UTF-8 can't, is `invalid-utf8` at its line and column, as in bytes (also in `format`, the JSON readers and schema files).

Errors are `haus.HausSyntaxError`, a `ValueError` with a `code`, `reason`, `line` and `column` (see [Error codes](#error-codes)):

```python
haus.parse("{ ok: true }")
# HausSyntaxError: unexpected identifier 'true': lowercase identifiers can only be
# record keys (booleans are the variants True / False) at 1:7; its code is boolean-literal
```

Limits are configurable with `haus.Limits(max_depth=…, max_number_length=…, max_exponent=…, max_text_length=…)` (spec §7). `max_text_length`, 16 Mi characters by default, is the one limit of size, and more is `text-too-long`. It holds for a text given whole (haus or JSON), for each value of a stream (from comma to comma, with the comments and whitespace) and each line of JSON Lines, for a value built in code, measured as it is written, and for formatted text. Strings, keys, tags and the number of values have no limits of their own. A hex literal has at most as many hex digits as keep its decimal form within the number limit: 829 for 1000. `max_depth` is at most `haus.MAX_SUPPORTED_DEPTH`, 512: a larger one is a `haus.HausLimitsError` (a `ValueError`, code `unsupported-depth`) naming the maximum when the `Limits` are made. Nesting costs no Python stack: parsing, decoding, encoding, formatting, writing and the JSON mappings reach 512 levels from any caller that leaves 175 of Python's 1000 frames, and haus never changes the recursion limit, which belongs to the application. (Decoding and encoding with a schema take the most; the others need under 20. Measured on Python 3.11, 3.12 and 3.15.) A caller that leaves fewer gets a haus error (`nesting-too-deep`, its message naming the recursion limit); one that leaves fewer than eight, Python's `RecursionError`. These paths are tested at 512 levels on a thread with a 512 KiB stack. The canonical form, hashing, `equals` and `compare`, and `==`, `hash()` and `repr()` of values built in code don't recurse either, so a value built in code may be of any depth (freeing one doesn't recurse either). Compiling a schema needs 60 free frames, however long its chains of types, imports, functions and patterns are. Only Python's own `==` and `repr` of deeply nested decoded values (`Tagged`, `Some`, dicts and tuples) use the stack for each level.

## Streams

A stream is a file of values, each followed by a comma. `haus.parse_stream` yields each value as soon as its comma arrives, from a file or any iterable of `bytes` or `str` chunks, split anywhere:

```python
with open("events.haus", "rb") as f:
    for event in haus.parse_stream(f):
        print(event)
```

`haus.StreamReader` does no I/O, for sockets and event loops: `push(chunk)` returns the values the chunk completed, `finish()` the last one if it had no comma after it. An error comes after the values before it, however the stream is cut into chunks: `parse_stream` yields them first, and `push` returns them and leaves the error to the next call. `parse_stream` reads a binary file or pipe as its data arrives; a pipe in text mode a line at a time. Memory is bounded by the largest single value (`limits=haus.Limits(max_text_length=…)`, 16 Mi characters by default), errors have positions in the whole stream, and `require_terminator=True` reports a stream that ends without a comma after its last value as cut off.

```python
reader = haus.StreamReader(require_terminator=True)
reader.push(b"Heartbeat,\nUserCreated { id")  # [Variant(tag='Heartbeat', args=())]
reader.push(b": 1 },\n")  # [Variant(tag='UserCreated', args=(Record(...),))]
reader.finish()  # []
```

## Formatting

`haus.format` reformats haus text in one of the three standard layouts (spec §11), keeping comments, blank lines and the spelling of numbers, byte strings and `"…"` strings:

```python
text = '{ "name": "Ada", // who\n tags: [0xFF, 1_000], price: Money(7.90, EUR) }'
print(haus.format(text), end="")
# {
#   name: "Ada", // who
#   tags: [0xFF, 1_000],
#   price: Money(7.90, EUR),
# }
haus.format(text, style="compact")  # '{ name: "Ada", tags: [0xFF, 1_000], price: Money(7.90, EUR) }\n'
haus.format(text, style="minimised")  # '{name:"Ada",tags:[0xFF,1_000],price:Money(7.90,EUR)}\n'
haus.has_comments(text)  # True: compact and minimised drop them
```

**Pretty** (the default) is for people who edit: one entry per line in every non-empty record (and in arrays that don't stay inline), comments and blank lines kept (at most one in a row), strings with line feeds as `"""` block strings, and short scalar arrays (`[0xFF, 1_000]`) and positional payloads (`Money(7.90, EUR)`) on one line when they fit. **Compact** writes each top-level item on one line, for logs; **minimised** is compact without the spaces, for the wire and storage. Both drop comments, so a tool that rewrites a file in place in them must refuse when `has_comments` says it has some, unless asked to drop them (spec §11). The options are `indent` (spaces per level, 2 by default) and `width` (80 by default, in code points, counting the comma after the entry), both whole numbers taken as given: `indent=0` doesn't indent, and with `width=0` every payload and non-empty array is broken over lines. `stream=True` (off by default) says the file is a stream, in every layout: a single item gets a comma after it too, so a log with one entry so far keeps the comma the next one is appended after; a file of several items, or of none, is written the same either way. The text is a `str` or UTF-8 `bytes`; invalid text raises the parser's `HausSyntaxError`, with the same code and position, and formatting the output again changes nothing.

`haus.stringify(value)` writes one value built in code (without a line break after it) and `haus.stringify_all(values)` a whole file: one value alone, more as a stream with a comma after each. They take the same `style`, `indent`, `width` and `limits` (`stringify_all` takes `stream` too), and write numbers normalized, byte strings in lowercase hex and strings with the fewest escapes:

```python
haus.stringify(Record({"id": Number("7"), "at": Variant("Point", (Number("1E+05"), Number("0xFF")))}), style="compact")
# '{ id: 7, at: Point(1e5, 255) }'
haus.stringify_all([Variant("Ping"), Variant("Pong")], style="compact")  # 'Ping,\nPong,\n'
haus.stringify_all([Variant("Ping")], style="compact", stream=True)  # 'Ping,\n'
```

Compact and minimised always succeed: every value is a haus value within the limits that it was built with. Pretty text, which indentation can make much longer than the value, is `text-too-long` (`haus.HausEncodeError`) when it has more than `limits.max_text_length` characters; with `stream=True` the limit is for each value, and the error's `path` says which.

Each of these has a form that writes to a file (or anything with a `write` of text) in pieces, and never holds the whole text: `haus.write(value, f)`, `haus.write_all(values, f)`, `haus.write_formatted(text, f)`, and `haus.write_canonical` and `haus.write_haus_json` for the forms below. These always run as Python.

The formatter and the writers take time linear in the text (`tests/test_linear.py`). They run in the [differential fuzzer](../fuzz) against the TypeScript reference, the other bindings and Lean's layout writers.

## Canonical form and hashing

`haus.canonical` writes a value as one exact text, the same in every haus binding: layout, comments, key order and spelling don't change it. `haus.hash` is the SHA-256 of that text, for signing, deduplication and content addressing:

```python
order = haus.parse('Order { total: 19.90, id: 0xFF, "x-y": 1e+5 }')
haus.canonical(order)  # 'Order{id:255,total:19.90,"x-y":1e5}'
haus.hash(order)  # 64 lowercase hex digits
haus.equals(haus.parse("1.0"), haus.parse("1"))  # False: different numbers
sorted(values, key=functools.cmp_to_key(haus.compare))  # by canonical form, not numeric: 10 before 9
```

Every value has a canonical form: an integer is written in decimal with all its digits, however long (a parser with a larger number limit can make one longer than 1000 characters). Values are checked when they are built (spec §7, §11): the constructors (`Number`, `String`, `Bytes`, `Array`, `Record`, `Variant`) refuse what isn't a haus value and anything past the default limits, or those given as `limits=`, with the limit's code: `number-too-long`, `exponent-too-large`, `nesting-too-deep`, and `text-too-long` for a value whose canonical form, plus 2 for the comma and line break after it, has more characters than the text limit. A part that stands in several places counts in each, so a value whose parts share each other can't grow without bound when it is written. Each container records its depth and length when it is built, so this costs one step per part. Once a value exists, `canonical`, `hash`, `hash_all`, `equals` (a `bool`) and `compare` are total: they apply no limit and never raise. Values are frozen (tuples and a read-only mapping inside); one changed past the constructors anyway (`object.__setattr__`, a programming error) stops them with `value-changed` instead of hanging. A number built in code is normalized when it is built, so `Number("1E+05")` is written `1e5` and equals the parsed `1e5`.

A whole file has one hash too: `haus.hash_all(values)` hashes the canonical forms joined by `,` (a file of one value hashes like the value). The items of a stream are hashed one by one with `haus.hash`.

## JSON

Three forms connect haus and JSON (spec §16), and the caller always says which one it reads:

- **Schema-based JSON** is the JSON a JSON consumer expects, written and read with a schema type: `s["Order"].to_json(order)` and `from_json(text)` (below).
- **Self-describing JSON** carries every haus value exactly, without a schema, through systems that only store JSON: `haus.to_haus_json(value)` and `haus.from_haus_json(text)`.
- **JSON import** reads any JSON as a haus value, without a schema: `haus.import_json(text)`. It only reads.

```python
haus.import_json('{"price": 19.90, "ok": true, "note": null}')  # any JSON as a haus value (§16.1)
# Record(fields={'price': Number(text='19.90'), 'ok': Variant(tag='True', ...), 'note': Variant(tag='None', ...)})

haus.to_haus_json(haus.parse("Circle { r: 1.50 }"))  # every value, without a schema (§16.2)
# '{"_haus":1,"_value":{"_tag":"Circle","_args":[{"_rec":{"r":{"_num":"1.50"}}}]}}'
haus.from_haus_json('{"_haus": 1, "_value": {"_num": "19.90"}}')  # Number(text='19.90'); any other form is an error
```

Self-describing JSON is an envelope, `{"_haus": 1, "_value": …}`: every value has exactly one, and reading it gives an equal value. `from_haus_json` requires the envelope (`haus-json-form` without it, `haus-json-version` for a `_haus` other than 1); `import_json` and schema-based reading never look for one, so to them it is an ordinary object.

JSON is read strictly, as I-JSON within the limits: UTF-8 (a leading byte order mark is ignored; in JSON Lines only at the start of the stream), no duplicate member names, no unpaired surrogates, and numbers keep their exact text, never a float. Writers escape C0, DEL, C1 and bidi controls in strings and member names, so written JSON can't display differently from what it holds, and U+2028 and U+2029, at which some software splits lines (readers accept those raw); `from_haus_json` rejects them raw (only haus writes that form), the other readers accept them. Errors are `haus.HausJsonError`, a `ValueError` with `reason` and either `line` and `column` (text that isn't JSON) or `path` (JSON that isn't the expected form).

Streams are JSON Lines, one JSON text per line (in self-describing JSON, an envelope each): `haus.import_json_lines(source)`, `haus.to_haus_json_lines(values)` and `haus.from_haus_json_lines(source)` read a text, a file, or chunks split anywhere.

## Schemas

A build reads, then compiles (spec/packages.md §2): `haus.read_sources` reads a schema file (`.schema.haus`, spec §14), the files it imports and the packages given by their directories; `haus.compile` checks it and builds its decoders, and reads nothing. Then decode and encode values with its types (spec §15):

```python
import haus
from haus.schema import Nothing, Secret, Some, Tagged, Unknown

s = haus.compile(haus.read_sources("order.schema.haus"))  # imports ./files next to it; packages: see below
# or: haus.compile(text), haus.compile(haus.Sources.make(text, {"common.schema.haus": common}))

order = s.decode("Order", '{ id: 7, total: 44.40, status: Shipped { tracking: "DE-4711" } }')
# {'id': 7, 'total': '44.40', 'status': Tagged(tag='Shipped', payload={'tracking': 'DE-4711'})}
s.decode("Order", value)  # a parsed haus.Value
s.encode("Order", order)  # back to a haus.Value
s["Order"].canonical(order)  # a type's handle: … written in canonical form, valid haus text
s.warnings  # unknown attributes, uses of @deprecated types, cases without schema-based JSON, unused-codec
s.file.imported_warnings  # those of each file it imports, by its id: {'./common': (…)}; at most 200 for all files
```

`Sources`, `Package` and `Schema` are frozen values: `with_package` and `with_codec` return new ones, so threads share them freely. `schema.load_schema(path, packages=…, package_folders=…)` is the two steps in one call.

Errors are `HausSchemaFileError` (a `HausSyntaxError`, with line and column in the schema file), `HausDecodeError` and `HausEncodeError` (`ValueError`s with `reason` and `path`): `expected Decimal, found string "3" at $.items[2].price`.

### What values decode to

The defaults keep the value: encoding what they decoded gives back an equal haus value (spec §13.4), except where §15 drops something by design (fields an open record ignores, the spelling of a float, `-0` as an integer).

| Schema | Python | Notes |
|---|---|---|
| `String` | `str` | kept exactly, no normalization |
| `Bytes` | `bytes` | |
| `Bool` | `bool` | |
| `Int`, `Int8` … `UInt64` | `int` | any size for `Int`; out of range is an error, never clamped |
| `Float32`, `Float64` | `float` | the nearest value (binary32 rounded directly from the decimal), `nan`, `inf`; written in one spelling |
| `Decimal` | `Decimal` (`NewType` over `str`, `"19.90"`, `"1.5e3"`) | build with `make_decimal` (exact normalized spelling, no normalizing); `decimal.Decimal` is opt-in (`decimal_as_decimal`) |
| `Date`, `Time`, `DateTime`, `Instant`, `ZonedDateTime`, `Duration`, `YearMonth`, `TimeZone` (std/time) | distinct `NewType` over `str` (`"2026-11-13"`) | build with `make_date`, `make_time`, `make_date_time`, `make_instant`, `make_zoned_date_time`, `make_duration`, `make_year_month`, `make_time_zone` |
| `Uuid` (std/uuid) | `uuid.UUID` | lossless; always encoded as lowercase RFC 9562 text |
| `Array a` | `tuple` | encoding accepts a `list` too |
| `Map v` | `dict[str, V]` | |
| `{ a: T, b?: T }` | `dict` | a missing optional field is a missing key, never `None`; `None` is never a value |
| `Maybe a` | `Some(x)` or `Nothing()` | not Python's `None`: `Some(Nothing())` and `Nothing()` stay apart |
| `< Empty \| Circle { r: Float64 } \| Point Float64 Float64 >` | `Tagged("Empty")`, `Tagged("Circle", {"r": 1.0})`, `Tagged("Point", (1.0, 2.0))` | a record case by name (`Circle Disc` with `type Disc = { r: Float64 }`) is the same as inline: `Tagged("Circle", {"r": 1.0})`; `Result e a` is `Tagged("Ok", (x,))` / `Tagged("Err", (e,))`, even when `a` is a record |
| a tag an open variant doesn't list (and every tag of `< >`) | `Unknown(raw)` | the parsed `Variant`, untrusted; written back unchanged |
| `Any` | the parsed `haus.Value` | written back unchanged, after checking it is a value within the limits |
| `Secret a` | `Secret`, holding what `a` decodes to | `str`, `repr`, f-strings and logs show `<redacted>`; `expose()` gives the value. A copy is a secret too; pickling one is a `TypeError` |

All of them are frozen dataclasses (except `Secret`) and work with `match`:

```python
match s["Shape"].parse(text):
    case Tagged("Circle", {"r": r}):
        ...
    case Tagged("Point", (x, y)):
        ...
    case Unknown(raw):
        ...  # a newer sender's shape: forward or log raw
match user.get("note"):
    case None:
        ...  # the field was not given
    case Nothing():
        ...  # None: clear it
    case Some(text):
        ...  # Some(text): set it
```

A secret's errors give its place and type, never the value or a path into it (a map key could be the secret), when decoding and when encoding: `expected String (a Secret: the value is not shown) at $.apiKey`. Secrets are equal only to themselves. A secret is not a `haus.Value`: encoding refuses one (`cannot-encode`, at the secret) unless you pass `reveal_secrets=True` (`encode`, `canonical`, `encode_all`, `to_json`, `to_json_lines`), as a program that saves a configuration file with its secrets again does: `s["Config"].encode({"apiKey": Secret("sk-…")}, reveal_secrets=True)`.

### Limits

Decoding is linear in the input whatever the schema (spec §9.8, §15): a variant's case is one lookup on its tag, a record costs what is in it and not what its type lists, and the nesting depth is limited (`limits=haus.Limits(max_depth=…)`, 256 by default and at most 512, for recursive types too). Encoding counts the characters of the value as it writes it (`text-too-long`, at `$`), detects values that contain themselves, and checks raw values (`Any`, `Unknown`) against the number, depth and text limits.

What a schema costs to load is limited too, for all its files together (`schema-too-large`, spec §14), and ordinary schemas stay far below it. Rules are the expensive part, and they are compiled in Python with every wheel: a schema written to use the whole budget with one pattern takes about 7 seconds. So compile a schema once, and don't compile schemas from strangers where that time matters.

### Streams

`type Events = Stream Event` describes a file. `s["Events"].parse_stream(source)` reads it (a file or chunks, as `haus.parse_stream`) and decodes each value as it arrives; an error's path starts with the value's index. `encode_all(values)` writes stream items, each followed by `,\n`.

### Schema-based JSON

`to_json` and `from_json` map a type's values to the JSON a JSON consumer expects (spec §16.3). The schema carries what JSON can't say, so reading checks everything decoding does:

```python
s = schema.compile_schema("""
    type Order = { id: Int64, qty: UInt16, total: Decimal, note?: Maybe String, shape: Shape }
    type Shape = < Circle { r: Float64 } | Point Float64 Float64 | Empty >
""")
order = s["Order"].parse("{ id: 7, qty: 2, total: 44.40, note: None, shape: Point(1, 2) }")
s["Order"].to_json(order)
# '{"id":"7","qty":2,"total":"44.40","note":null,"shape":{"_tag":"Point","values":[1,2]}}'
s["Order"].from_json('{"id": "7", "qty": 2, "total": "44.40", "shape": {"_tag": "Empty"}}')
s["Order"].to_json_lines(orders)  # JSON Lines; from_json_lines(source) reads them
```

| Type | JSON |
|---|---|
| `String`, std/time types | a string |
| `Bytes` | a string, base64 with padding |
| `Bool` | `true` or `false` |
| `Int8` … `Int32`, `UInt8` … `UInt32` | a number |
| `Int`, `Int64`, `UInt64` | a string (`"-12"`): many JSON parsers round integers beyond 2⁵³ |
| `Float32`, `Float64` | a number in the spelling of §15; `"NaN"`, `"Infinity"`, `"-Infinity"` |
| `Decimal` | a string, the literal (`"19.90"`) |
| `Any` | its self-describing form, without the envelope |
| `Secret a` | as `a`; errors never show the value |
| `Array a`, `Map v`, records | an array, an object; a missing optional field is a missing member |
| `Maybe a` | `null` or the value when `a`'s JSON can't be `null`; otherwise `{"_tag": "None"}`, `{"_tag": "Some", "value": …}` |
| a closed variant without payloads | the tag as a string (`"Debug"`) |
| other variants | `{"_tag": "Circle", "r": 1.5}`, `{"_tag": "Wrap", "value": 3}`, `{"_tag": "Point", "values": [1, 2]}` |
| an unknown value | `{"_tag": "Hexagon"}`, or with arguments `{"_tag": "Hexagon", "_args": [<self-describing>, …]}` |

Reading follows §15: an open record or payload ignores members it doesn't list and a closed one rejects them, an integer type accepts only whole numbers by spelling (`1.0` is not one), and an open variant reads a `"_tag"` it doesn't list as an `Unknown`: alone, the bare tag; with only `"_args"`, its arguments as self-describing values; otherwise, from a newer writer's case, its other members as a record payload read by the import (`{"_tag": "Hexagon", "sides": 6}` is `Hexagon { sides: 6 }`, and `{"_tag": "Run", "args": [1]}` is `Run { args: [1] }`). A `Maybe` whose JSON would depend on itself (`type T = Maybe T`) is always tagged. A record payload with a field named `_tag` or `_args` has no schema-based form: writing or reading a value of that case is an error (`no-json-form`).

### Imports and packages

`import ./common (Address)` reads `common.schema.haus` next to the importing file. Schema packages are never searched for (spec/packages.md §2: no `site-packages`, no entry points, nothing above the schema): the standard modules (`std/time`, `std/uuid`) and the official packages (`@haus-fmt/money`, `@haus-fmt/geo`, `@haus-fmt/net`) are built into `haus`, with their rules, and every other package is given. A package is a manifest, `package.haus`, and a schema, `schema.haus`; its manifest names it. Give it as a value, made from any texts (`Package.make(manifest=…, schema=…)`) or read from a directory or an `importlib.resources` file tree (`haus.read_package(path)`), or by its directory when reading the sources: `packages` lists package directories (or maps each name to its directory), and each of `folders` is a directory whose subdirectories with a `package.haus` are packages. A package given by its directory wins over one with its name found in a folder; two different packages with one name are `duplicate-package`, and so is a copy of an official package that isn't byte for byte the built-in one:

```python
acme = haus.read_package("vendor/acme-ids")  # or a library's bundle: acme_ids.package
sources = haus.read_sources("order.schema.haus", folders=["../schemas"]).with_package(acme)
s = haus.compile(sources)
```

A package or a folder may also be a read-only file tree that code provides, an `importlib.resources` `Traversable` that isn't a path, such as `importlib.resources.files("acme_ids") / "schema"` for a package installed as a zip file: it is read by the same rules (its `package.haus` and `schema.haus` spelled exactly as it lists them, regular files by `is_file`, the version check, the limits), and a tree follows no links (spec §13.3, `packages.explicit.file-tree`).

Relative imports stay inside the build's root (spec §13.3, "The root"): by default the schema file's real directory; `load_schema(…, root="..")` widens it to a directory that contains the schema file, such as a repository's schema directory (`import-outside-root` for one that doesn't; a relative `root` is relative to the schema file's real directory). The schema file and the root are resolved to real paths once, at the start; a relative import follows no symbolic link. Its checks come in the order of spec §13.3: its syntax; `..` names that go above the root (`import-outside-root`, rejected on the text before anything is looked at); the walk down its names from the importing file's real directory, each listed by its directory with that spelling and none a symbolic link (`import-not-found`, whose message says the name is a link and not where it points; nothing behind it is looked at). On Unix the walk is made on handles (spec §13.3, packages.files.walk-by-handle): each directory is opened in the one before it with `O_DIRECTORY | O_NOFOLLOW` and listed through its handle, and the file is opened in the last one, so a directory swapped for a link after it was looked at is never followed; on Windows each name is checked with `lstat` and the file opened by its real path, where a directory swapped for a junction in between could still be followed (the file opened is still checked to be a regular file). Then the file in a package's directory, looked for from the file's directory up to the root, the root included (`package-path`; a directory there that can't be listed is `import-not-found`, never "not a package"); then opening the file. A path goes up first, then down: `..` only at its start, and names that start with a letter, a digit, `_` or `-` (`./a/../b`, `./a/`, `./a//b`, `./.env`, `./a@1` are `schema-syntax`). Messages show paths relative to the root (`../vendor/money` for a package outside it; on Windows, one on another drive as the application gave it), not absolute ones.

Relative directories are relative to the schema file's real directory. Given packages count as declared dependencies; nothing else is searched (no `node_modules`, no global folders). A package directory without `package.haus`, or a folder that doesn't exist, fails before any import (`import-not-found`). A folder's packages are its direct subdirectories (links to directories too), at most 4096 entries (`too-many-files`). A manifest given by its directory is checked when the first package is imported (`package-manifest`: one record, a lowercase `@org/name` without `~` or a part `node_modules`, a semantic version, at most 64 KiB); one in a folder that isn't valid is ignored, and named when an import isn't found. A mapping's name must be the manifest's (`import-not-found` otherwise), and `@haus-fmt/money@1` checks the major version. A package given by its directory is used instead of one in a folder with its name. One schema reaches one package per name: two different packages with one name, also two versions of it, are `duplicate-package`, while copies whose `package.haus` and `schema.haus` are byte for byte the same are one package.

A package that is also an npm package has a `package.json` next to its manifest: when its `version` is a string, it must be the manifest's (`package-version`, spec §13.3), also for a package given explicitly. A `package.json` that isn't valid JSON or isn't an object gives no version.

Files are read as spec §13.3 says. Every file read (the schema file, relative imports, a package's `package.haus`, `schema.haus` and `package.json`) is a regular file: it is opened in its real directory without following a link at its last name and without blocking (`O_NOFOLLOW | O_NONBLOCK | O_NOCTTY`; a FIFO or a device never hangs the build), checked on the opened file and read from it (a schema file that isn't regular is `import-not-found`). A package's `package.haus`, `schema.haus` and `package.json` are never symbolic links (`package-path`; the package's directory may be a link). The names looked up (`package.haus`, `schema.haus`, `package.json` and each name of a relative import) must be spelled as their directory lists them, also on file systems that ignore case (`Package.haus` makes no package), and a directory that can't be listed has none of them. A schema file and a `package.json` are at most 1 MiB (`file-too-large`), a schema reaches at most 256 schema files, the root included, all its files have at most 16 MiB together, and the directories it looks names up in at most 1,048,576 entries (`too-many-files`), and each file is read once, by its real path, also when it is needed in two roles (each role's checks still apply). Text that messages quote from files is escaped and at most 40 characters long. Types have the ids of spec §13.3, the same in every binding: `@haus-fmt/money@1#Money` in a package; for other files `./` and their path from the build's root without `.schema.haus` (`./order#Order`, `./billing/common#Address`), an entry file not named `*.schema.haus` keeping its whole name (`./app.haus#Root`); `./schema#Order` for a schema from text (`haus.compile(text)`, `Sources.make`). The names from the root to the entry file (its directories and its own name) must be names an import can spell (`[A-Za-z0-9_-][A-Za-z0-9_.-]*`): `My Schema.schema.haus` is `import-not-found`, naming it, before it is read. A package's `schema.haus` given as the entry file is that package: its manifest is checked, its types have the package's ids, it imports no files (`package-path`), it is among the packages the build has, and another copy of it given with other files is `duplicate-package`. Take a type's id from the schema, `s["Order"].id` (`SchemaType.id`), rather than writing it. So a file's id never has the form of a package's, a standard module's or the prelude's: `std/uuid.schema.haus` imported as `./std/uuid` defines `./std/uuid#Uuid`, and a codec for the standard `Uuid` never runs on it. Two imports reach the same file when its real path is the same. The checker's lower level, `schema.parse_schema_file(text, resolver=…)`, takes any `ModuleResolver` (an object with `resolve(module, from_key) -> ResolvedModule`).

### Rules

A type may have a rule, written beside it in the rule language ([spec/rules.md](https://github.com/betalyra/haus-fmt/tree/main/spec/rules.md)), in any schema file: a standard module, a package's `schema.haus`, or your own files. Every rule is checked by one rule engine (`haus._rulelang`), on every value of its type that is decoded or encoded, in haus text, parsed values and schema-based JSON, whatever codecs are set:

```haus
type OrderId = closed < OrderId String >
  by "ORD- and six digits"
  where OrderId(s): s is "ORD-" digit*6              otherwise "not an order id"
  ok  OrderId("ORD-000042")
  bad OrderId("42")
```

A rule checks the value its type's schema decoded, after the value's parts (their own rules, inside out) and before the type's codec: the plain Python value of the table above. So no codec can make a value pass a rule or fail one: a `BBox`'s rule sees its corners as decoded `LatLng`s, whatever your codec for `LatLng` makes of them. With a codec set, that value is decoded beside the codecs' (each value decoded for the rules once, however deeply ruled types nest, so decoding stays linear and within its step budget), and encoding decodes what it wrote back for the rules in the same way. A rejection is `HausDecodeError` `rule-rejected` at the type's place, with the type's id as `type` (also in `to_json()`) and the rule's message as its message; inside a `Secret` `invalid-secret`; when encoding `cannot-encode`. A rule that doesn't load is `rule-invalid` (or `rule-too-large`) when the schema is compiled; a rule's `ok` and `bad` examples are checked against the type's shape then, not run (tools run them).

The rules of the standard modules and the official packages are in their schemas too, built into `haus`: `Money(44.40, Eur)` is rejected by `Currency`'s rule (`@haus-fmt/money@1#Currency`), `LatLng(91, 0)` by `LatLng`'s, and `Uuid("0190C7A8-…")` by std/uuid's (`std/uuid#Uuid`, lowercase only). std/time's types are built in: their rules are std/time's own ([spec/std/time.schema.haus](https://github.com/betalyra/haus-fmt/tree/main/spec/std/time.schema.haus)), checked by the same engine, and a string a rule rejects is `invalid-time` at the string (`$.on[0]` for `Date("2026-02-30")`), with the type and the rule's message: `"2026-02-30" is not a valid Date: the month has no such day`.

A program can't turn a rule off, replace it or add one to a package's type: a package's rules are part of its schema, and an application that wants another definition writes a type of its own, with its own rule. A package's manifest has no `rules` field (spec/packages.md 0.3): one that still has the field of draft 0.2 is `package-manifest`. `import @haus-fmt/uuid` is `import-not-found`, with a hint to import `std/uuid`, where the type is now. `schema.official_packages()` gives the built-in packages as values.

### Codecs: other host types

A codec chooses the host type of a named type, by its id (spec §13.4): `haus.Codec(type_id, decode, encode)`, set on a compiled schema with `with_codec`. It runs after the type's schema is checked, its rule included, so it can reject more values but never fewer, and it carries no rules. The ones here keep less than the haus value, so they are opt-in:

```python
s = haus.compile(sources).with_codec(
    schema.decimal_as_decimal,  # prelude#Decimal as decimal.Decimal
    schema.date_as_date,  # std/time#Date as datetime.date
    schema.instant_as_datetime,  # std/time#Instant as an aware datetime.datetime
)
```

| Codec | Drops |
|---|---|
| `decimal_as_decimal` | the spelling of the exponent: `15e2` and `1.5e3` are both `Decimal('1.5E+3')`, written `1.5e3`. `Decimal`'s `==` also ignores scale (`19.90 == 19.9`), unlike haus |
| `date_as_date` | nothing; it rejects the year 0000, which `datetime.date` lacks |
| `instant_as_datetime` | fraction digits beyond microseconds, the fraction's spelling (`.25` → `.250000`), `Z` versus `+00:00` (written `Z`); rejects the year 0000 |

`decode` and `encode` work on the default host type; an exception `decode` raises (`ValueError`, `TypeError`) is `HausDecodeError` `codec-rejected`, with the codec's type id as `type` and your exception as `__cause__` (inside a `Secret`, `invalid-secret` at the secret); one `encode` raises is `cannot-encode` at the codec's type. Codecs for your own types use their ids, taken from the schema by name: `haus.Codec(schema["Root"].id, decode, encode)` (`./order#Root`); a codec for a prelude or std/time type applies wherever that type occurs, in packages' types too, and a value decoded *as* a type runs its codec. Codecs run from the inside out: a codec for `Money` gets the `Currency` as the codec for `Currency` made it. Two codecs for one id, or one for a type that can't have one (a generic type, a `Stream`: `Log is a Stream: set the codec for Entry`), are a `ValueError`; one for an id no type has gives the warning `unused-codec`. [`examples/order.py`](examples/order.py) decodes the same order with the schema's own types and with codecs onto the app's dataclasses.

### Schema files for tools

`schema.parse_schema_file(text, …)` gives the checked file without building decoders: its definitions (with `doc`, `source`, `attributes` and `id`), the resolved types, imports and warnings. `schema.without_attributes(text)` blanks every attribute out (positions stay), which never changes decoding (spec §15).

## The native core

`haus-fmt` is one package, built two ways, with the same API and the same results:

- **Native wheels**, one per platform: Linux x86_64 and aarch64 (manylinux), macOS arm64 and x86_64, Windows x64, each for CPython 3.11 and later (abi3). They hold the Python code and `haus._native`, compiled from [`native/`](native) with PyO3 and the Rust crate [`haus-fmt`](../rust/haus). pip picks the one for its platform.
- **The pure wheel** (`py3-none-any`) and the sdist: the Python code only, for every other platform and interpreter (PyPy, free-threaded CPython).

With the native core, parsing (`parse`, `parse_all`, `parse_bytes`, each value of a stream), `format`, `has_comments`, `stringify`, `stringify_all`, `canonical`, `hash`, `hash_all`, `equals` and `compare` run in Rust, and so does decoding with a schema: `SchemaType.parse` (text straight to the decoded value, without `Value` objects in between), `SchemaType.decode`, `decode_all`, `parse_stream` and `Schema.decode`. The native core builds the same `Value` objects (the same classes, numbers as the same normalized text, records in source order) and the same decoded values (the same classes, `Some`, `Tagged`, `Secret` and the others of `haus.schema`, dicts in the same key order, floats rounded the same), and it never decides an error: for text that isn't valid haus, or a value the schema rejects, it returns nothing, and the pure code reads or decodes again and raises its error, with its code, message and position. A depth limit above 256 (`Limits(max_depth=…)`, up to 512) is read and decoded by the pure code alone.

Decoding keeps every check of the pure code: the limits, the count of steps that stops a decoder which repeats its work (spec §9.8), and the rules, which the rule engine checks in Python on the same values (the native core calls it). A type that reaches a codec (`with_codec`) is decoded by the pure code, since a codec is the application's own Python code. Encoding (`encode`, `canonical` of a `SchemaType`), the schema-based JSON (`to_json`, `from_json`), compiling schemas, the rule engine, the stream reader's scanner and the JSON mappings stay Python.

`haus.NATIVE` is `True` when the native core is in use. `HAUS_PURE=1` in the environment, set before `haus` is imported, switches it off.

From the sources (Rust 1.99, [uv](https://docs.astral.sh/uv/)):

```sh
uv run --group native maturin develop --release --uv   # builds haus/_native, next to the sources
uv run pytest                                          # with it; HAUS_PURE=1 uv run pytest without
uv build                                               # the pure wheel and the sdist (uv_build)
uv run --group native maturin build --release          # the native wheel of this platform
```

`tests/test_native.py` reads, formats and writes every text of the conformance suites both ways and compares the values, errors and text written; it decodes every input of the schema suite with every type of its schema, and the examples' data, both ways, with several limits, and compares the decoded values (classes, key order, a secret's value, a float's bits) and errors. `fuzz/schema_runner.py --compare FILE` does the same for the schema fuzzer's cases (fuzz/README.md, "Schema decoding").

## Threads

Parsing, writing, formatting, the canonical form, hashing and the JSON functions keep their state in the call, and a built `Schema` and its types don't change, so threads can share them, also on free-threaded CPython (the test suite passes on 3.14t; the native wheels, abi3, don't install there, so it runs the pure code). The native core parses a long text without holding the GIL. `Sources`, `Package` and `Schema` are frozen values: threads compile and decode with them at once, and compiling reads no file. A `StreamReader` belongs to one stream.

## Error codes

Every error has a **code** from the spec's catalogue (§17, [`errors.md`](https://github.com/betalyra/haus-fmt/tree/main/spec/errors.md)): a short name such as `payload-newline`, `null-literal` or `missing-field` that says which mistake was made. Messages are for people and may change; codes are for programs, tools and agents, never change and are the same in every haus binding. Match on them:

```python
try:
    order = schema["Order"].parse(text)
except haus.HausError as e:
    if e.code == "missing-field":
        ...
    print(json.dumps(e.to_json()))
```

All errors derive from `haus.HausError` (a `ValueError`): `HausSyntaxError` (haus text, and `HausSchemaFileError` for schema files), `haus.HausJsonError` (JSON), `haus.schema.HausDecodeError` (values that don't fit a type), `haus.HausEncodeError` (also `haus.schema.HausEncodeError`: what isn't a haus value when it is built, a value outside a writer's limits, a Python value that doesn't fit a type), and `haus.HausLimitsError`. Each has

| Attribute | |
|---|---|
| `code` | the code, e.g. `payload-newline` |
| `reason` | what went wrong, without the position |
| `line`, `column` | the position, for errors in text (haus, a schema file, JSON text) |
| `path` | the place in the value, for decoding and encoding errors: `("items", 2, "price")`, written `$.items[2].price` |
| `expected`, `found` | what should be there and what is, where that is natural (else `None`) |
| `hint` | a concrete fix: the catalogue's fix for the code, or a better one for the case at hand |
| `docs` | `https://haus-fmt.org/docs/errors#<code>` |

and `to_json()`, the JSON form of §17, with the members that apply:

```python
try:
    haus.parse_all("Heartbeat\n{ at: 1 }")  # a forgotten comma: the payload must be on the tag's line
except haus.HausSyntaxError as e:
    e.to_json()
# {"code": "payload-newline", "message": "expected ',' between top-level values, found '{'",
#  "line": 2, "column": 1, "expected": "','", "found": "'{'",
#  "hint": "Put the payload on the same line as Heartbeat, or add a comma if they are two values.",
#  "docs": "https://haus-fmt.org/docs/errors#payload-newline"}
```

An error inside a `Secret` has the code `invalid-secret` and nothing of the value in any member. Schema warnings (`SchemaWarning`) have a `code` (`unknown-attribute`, `deprecated`, and `no-json-form` for a record case with a field `_tag` or `_args`, spec §16, which converters reject only for a value of that case), `hint`, `docs` and `to_json()` too. `haus.ERROR_CODES` maps every code to its category and fix (`haus.ErrorCode` is their `Literal` type, `haus.is_error_code(s)` checks a string). It is generated from the catalogue's source, [`spec/errors.haus`](../spec/errors.haus): after changing that, run `uv run python tests/test_error_codes.py`; the tests fail while the table and the catalogue differ.

## Development

```sh
uv sync
uv run pytest            # unit tests and the shared conformance suites in ../test-suite (parser, schema, JSON)
uv run ruff check . && uv run mypy && uv run pyright
```

With the native core built ([above](#the-native-core)), `uv run pytest` tests it and `HAUS_PURE=1 uv run pytest` the pure code; CI runs both.

The parser, the stream reader and `canonical` also run in the [differential fuzzer](../fuzz) against the Lean reference and the Rust, Roc and TypeScript bindings, error codes included, the formatter and the value writers against the other formatters and Lean's layout writers (`node fuzz/src/main.ts --format`), and so do the std/time check (`node fuzz/src/time.ts`, through [`fuzz/time_runner.py`](fuzz/time_runner.py)), the rule language (`node test-suite/rules/check.ts -- python3 python/fuzz/rule_runner.py` for the rules suite, and the rules fuzzer, through [`fuzz/rule_runner.py`](fuzz/rule_runner.py)) and schema decoding (`node fuzz/src/main.ts --schema`, through [`fuzz/schema_runner.py`](fuzz/schema_runner.py)). The rule engine (`haus._rulelang`: patterns loaded in row operations within their cost, `N + P × (P + R)` a use and 2^24 for all the files of a schema together, std/time's and the packages' included (rules.md §7.8, §9.6: follow rows top down, the masked pair search); a lazy DFA over classes of characters, the post-order checks of a reading kept by its texts' classes, conditions compiled to a list of operations that one loop runs) and float rounding and spelling (`haus._float`, spec §15) are the building blocks of schema decoding; floats are rounded to binary32 exactly, from the decimal, never through binary64.

Speed is measured in [`bench/speed/py`](../bench/speed/py) (see [`bench/README.md`](../bench/README.md)), against `json`, orjson, pydantic and msgspec. Without the native core, the parser reads valid text in one loop, the common forms (a plain string, a `key: value,` field, an array of numbers) in one regular-expression match each ([`_scan.py`](src/haus/_scan.py) has every pattern), and reads anything else again by recursive descent for the exact error; `tests/test_linear.py` checks that parsing, formatting, writing and decoding stay linear in the input.
