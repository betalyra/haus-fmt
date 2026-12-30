# haus specification — draft of 1.0

The syntax is defined in [`grammar.ebnf`](grammar.ebnf). This document defines
what the syntax means and the rules every implementation must follow. The
standard types are in [`prelude.schema.haus`](prelude.schema.haus) and [`std/`](std) (§13), and
[`../test-suite`](../test-suite) holds the conformance tests. The package layer (how a
build is given the packages a schema imports, a manifest's fields, how codecs are wired) is
the companion document [`packages.md`](packages.md), with its own version (§10). The rule
language, in which schema files write rules about values (§13.1, §14), is
the chapter [`rules.md`](rules.md). This document and that chapter are drafts until 1.0,
and freeze together (§10).

"MUST", "SHOULD" and "MAY" are used as in RFC 2119.

### What haus specifies

| Layer | What it defines | Where | Freezes at 1.0 |
|---|---|---|---|
| **Data model & syntax** | Values, equality, exact numbers, UTF-8/Unicode strings, variants, streams, limits, error positions, security | §1–§9, [`grammar.ebnf`](grammar.ebnf) | Yes |
| **Standard format** | Pretty, compact and minimised layouts; stream option; comment preservation | §11 | Yes (pretty may evolve in a minor version) |
| **Canonical form & hash** | One byte sequence per value, total order, SHA-256 `hash` / `hashAll` | §12 | Yes |
| **Standard types & schemas** | Prelude, `std/time`, `std/uuid`, schema files, relative imports, decoding & encoding, `Secret` | §13–§15, [`std/`](std) | Yes |
| **Value rules** | Total, linear-time rule language for types (`where`, `pattern`, `chars`, `fn`, `ok`/`bad`) | [`rules.md`](rules.md) | Yes |
| **JSON mappings** | JSON import, self-describing JSON, schema-based JSON | §16 | Yes |
| **Package layer** | Manifest fields beyond `name`/`version`, bundle wiring, tool discovery, codec plumbing | [`packages.md`](packages.md) | Separate 0.x version (§10) |

## 1. Data model

<!-- rule: data.value.kinds -->
<!-- rule: data.bytes.syntax -->
<!-- rule: data.record.no-duplicate-keys -->
A **value** is one of:

| Kind | Example | Notes |
|---|---|---|
| number | `19.90`, `-1e10`, `0xFF` | exact decimal, see §3 |
| string | `"text"`, `"""…"""` | a sequence of Unicode code points, see §4 |
| bytes | `x"0b34ff"`, `x"9f86d081 884c7d65"` | a sequence of bytes: two hex digits per byte, spaces and tabs between bytes, on one line |
| array | `[1, 2]` | ordered |
| record | `{ id: 1, "x-y": 2 }` | string keys, no duplicates |
| variant | `None`, `Some(1)`, `Circle { r: 1 }` | a tag plus zero or more argument values |

<!-- rule: data.syntax.no-null-no-booleans -->
There is no `null` and there are no booleans in the syntax. `True`, `False` and
`None` are ordinary tags whose meaning is fixed by the prelude.

<!-- rule: data.file.sequence -->
A **file** is a sequence of zero or more values separated by commas (§6). A
single document is a sequence of one.

<!-- rule: data.absence.not-a-value -->
**Absence is not a value.** A record either contains a field or it doesn't.
`{ }` and `{ x: None }` are different values, and nothing converts one into
the other. Two separate things exist, each with exactly one spelling:

<!-- rule: data.absence.required-field -->
<!-- rule: data.absence.optional-field -->
<!-- rule: data.absence.maybe-required -->
| Schema | Field present | Field missing |
|---|---|---|
| `x: T` | `x: <T value>` | error |
| `x?: T` (optional field) | `x: <T value>` | allowed: "not given" |
| `x: Maybe T` | `x: None` or `x: Some(<T value>)`, always written | error |
| `x?: Maybe T` | `x: None` or `x: Some(…)` | allowed: "not given" |

<!-- rule: data.optional.missing-not-none -->
- An **optional field** (`?`) is a property of the record: the key may be missing. It is never `None`, and decoders MUST keep "missing" and `None` apart (a missing key, not a `None` value, in the decoded result).
  <!-- rule: data.maybe.always-written -->
- **`Maybe a`** is an ordinary variant, `< None | Some a >`. Its values are always written; a bare `32` is not `Some(32)`.
  <!-- rule: data.optional-maybe.three-states -->
- `x?: Maybe T` has three states: not given, `None`, `Some(…)`. That is how a partial update says "leave it", "clear it" and "set it" (§1.1).
  <!-- rule: data.absence.no-defaults -->
- The parser never invents values for missing fields, and neither does any decoder: what "not given" means (a default, "unchanged", "unknown") is up to the application.

<!-- rule: data.optional.host-distinct -->
Bindings MUST represent a missing optional field and `None` differently in their language (such as, in TypeScript, a missing key and `{ _tag: "None" }`), so the two can't be confused when encoding.

### 1.1 Partial updates

A large document is updated by sending only what changes: a record of the same shape whose fields are optional.

```haus
// type UserUpdate = { name?: String, nickname?: Maybe String, address?: AddressUpdate }
{ nickname: None, address: { city: "Paris" } }
```

`nickname` is cleared, `address.city` is set, everything else is not given and stays as it is. Updates that a sparse record can't express (adding one element to an array, renaming) are written as a list of change variants, e.g. `changes: [AddRole(Admin), Rename { from: "a", to: "b" }]`.

## 2. Equality

Two values (whose records have unique keys, §1) are equal when they have the same kind and:

<!-- rule: equality.numbers.normalize -->
<!-- rule: equality.numbers.scale-kept -->
<!-- rule: equality.numbers.hex-sign -->
- **numbers:** the normalized literals are equal. Normalizing removes digit separators, writes the exponent as `e` followed by its value (no `+`, no leading zeros, no `-` on zero), and converts hex and binary literals to decimal integers, keeping the sign (`-0x0` is `-0`, as `-0` is). So `1_000` = `1000`, `0xFF` = `255` and `1E+05` = `1e5`, but `1.0` ≠ `1` and `1e2` ≠ `100`: scale and notation are part of the value. Numeric equality ("is 1.0 the same amount as 1?") belongs to the schema or the application.
  <!-- rule: equality.strings.code-points -->
- **strings:** the code point sequences are identical. There is no Unicode normalization (§4).
  <!-- rule: equality.bytes.case-spacing -->
- **bytes:** the byte sequences are identical. Case and spacing in the literal don't matter (`x"0B 34"` = `x"0b34"`).
  <!-- rule: equality.bytes.other-kinds -->
- **bytes vs. other kinds:** a byte string is never equal to a string or an array of numbers.
  <!-- rule: equality.arrays.pairwise -->
- **arrays:** the same length, and the elements are pairwise equal.
  <!-- rule: equality.records.unordered -->
- **records:** the same set of keys, and the values for each key are equal. Field order doesn't matter.
  <!-- rule: equality.variants.payload-forms -->
- **variants:** the same tag, and the arguments are pairwise equal. `Tag { … }` and `Tag({ … })` are the same value.

## 3. Numbers

<!-- rule: numbers.precision.exact -->
- **Precision:** a number literal denotes an exact decimal. Parsers MUST keep it without loss, e.g. as the normalized literal text. Converting it to a binary float is a decoding decision made by the schema (`Float64`), never by the parser.
  <!-- rule: numbers.scale.kept -->
- **Scale:** encoders MUST keep the scale of a decimal: a `Decimal` decoded from `19.90` is written back as `19.90`. Library formatters often drop trailing zeros (Effect's `BigDecimal.format` writes `19.9`), so implementations write the literal themselves.
  <!-- rule: numbers.equality.native -->
- **Native equality:** a language's decimal type may ignore scale when comparing (for example, Java's `BigDecimal.compareTo` and Python's `Decimal` treat `19.90` and `19.9` as equal), while haus doesn't (§2). Use haus equality, not the native one, for hashing and deduplication.
  <!-- rule: numbers.schemaless.no-precision-loss -->
  <!-- rule: numbers.schemaless.no-size-rejection -->
  <!-- rule: numbers.schemaless.type-from-type -->
- **Without a schema:** a decoder that turns values into native types without a schema MUST NOT lose precision, and MUST NOT reject a number for its size within the limits (§7). Every integer becomes an arbitrary-size integer type (such as `bigint` in JavaScript), and every other number an exact decimal or its literal text, never a rounded binary float. A decoder MUST NOT choose the type by looking at the data, such as a JavaScript `number` for a field whose integers all fit one: types must not depend on the document, and a stream reader can't look ahead at later values.
  <!-- rule: numbers.schemaless.negative-zero-int -->
  `-0` converted to an integer type that has no negative zero (such as a JavaScript `bigint`) is 0, as an `Int` decodes it (§15). The haus value keeps `-0`: parsing, writing, the canonical form and the hash don't change.
  <!-- rule: numbers.int.arbitrary -->
- **`Int`:** decodes to an arbitrary-size integer in every binding. For a native fixed-size integer, the schema says `Int32`, `Int64` and so on, and a value out of range is an error.
  <!-- rule: numbers.float.special-tags -->
  <!-- rule: numbers.float.too-large -->
- **NaN and infinities:** there are no `NaN` or infinity literals. The prelude tags `NaN`, `Infinity` and `NegInfinity` are accepted where the schema says `Float32` or `Float64`. A finite literal too large for the float type is an error, not an infinity (§15).
  <!-- rule: numbers.limits.literal -->
- **Limits:** a number literal is at most 1000 characters, a hex literal at most 829 hex digits, and an exponent at most ±6144 (§7). So every integer has a decimal form of at most 1000 characters.

## 4. Strings and Unicode

<!-- rule: strings.utf8.reject-invalid -->
<!-- rule: strings.utf8.bom-ignored -->
- **Encoding:** input is UTF-8. Invalid UTF-8 MUST be rejected. A leading byte order mark is ignored.
  <!-- rule: strings.utf8.checked-first -->
  A text given whole is checked for valid UTF-8 before it is parsed, so invalid UTF-8 is reported before any syntax error in the text (`1 2` followed by an invalid byte is `invalid-utf8`).
  <!-- rule: strings.utf8.stream-items -->
  A stream reader reads item by item (§6), and an invalid byte is an error of the item it stands in: it is reported after the values and the errors of the items before it, and before a syntax error in its own item. So `[1 2], ` followed by the byte FF is `missing-comma` in a stream reader, and `invalid-utf8` when the text is given whole; `[1 2 ` followed by FF is `invalid-utf8` in both.
  <!-- rule: strings.utf8.after-limit -->
  In both, more characters than the text limit allows before the invalid byte are `text-too-long` instead (§7.2).
  <!-- rule: strings.utf8.host-strings -->
- **Host strings:** a parser that takes the language's string type instead of bytes (such as the UTF-16 of JavaScript and Java, or Python's `str`) MUST reject an unpaired surrogate in it as `invalid-utf8` (at the surrogate, one column, where it gives a place: §8), as it rejects invalid UTF-8: the string has no UTF-8 form, so no other reader could read it. This holds for data and schema files alike. It holds for JSON text too: only one written as an escape in a JSON string (`"\ud800"`), which is a valid text, is `unpaired-surrogate` (§16).
  <!-- rule: strings.escapes.set -->
  <!-- rule: strings.escapes.scalar-value -->
- **Escapes:** `\"`, `\\`, `\n`, `\r`, `\t` and `\u{1–6 hex digits}`. A `\u{…}` escape MUST denote a Unicode scalar value, so surrogates are rejected.
  <!-- rule: strings.block.opening-line -->
  <!-- rule: strings.block.closing-line -->
- **Block strings** hold text over several lines. The opening `"""` ends its line (only spaces and tabs may follow it), and the closing `"""` stands on a line of its own, after only spaces and tabs: they are the *indent*. Every line in between is a content line:
  <!-- rule: strings.block.indent-removed -->
  - a line that starts with the indent loses it, and keeps everything after it, spaces and tabs included;
    <!-- rule: strings.block.short-blank-line -->
  - a line of only spaces and tabs that doesn't start with the indent (it is shorter, or uses other blanks) is an empty line;
    <!-- rule: strings.block.under-indented -->
  - any other line is an error.

  <!-- rule: strings.block.join-lf -->
  <!-- rule: strings.block.final-break-excluded -->
  <!-- rule: strings.block.escapes-after-indent -->
  <!-- rule: strings.block.triple-quote-escaped -->
  <!-- rule: strings.block.trailing-blanks-kept -->
  The content lines are joined with line feeds (a CR LF ends a line like a LF); the line break before the closing `"""` is not part of the value. Escapes are processed after the indent is removed, so `\n` in a block string is a line feed, and a quote followed by two more quotes must be escaped (`\"""`). Spaces and tabs at the end of a content line are part of the value; editors that trim them change it, which is why the formatter never ends a line with one (§11).

  ```haus
  note: """
    Dear Ada,
      thank you.
    """,
  ```
  is the string `"Dear Ada,\n  thank you."`.
  <!-- rule: strings.control.reject-raw -->
  <!-- rule: strings.control.line-separators -->
  <!-- rule: strings.control.tab-and-line-breaks -->
  <!-- rule: strings.cr.only-before-lf -->
- **Raw control characters:** the raw control characters U+0000–U+001F, U+007F (DEL) and U+0080–U+009F (C1) MUST NOT appear anywhere in the input, except tab and line breaks (LF, CR LF) where whitespace, block strings and comments allow them, and tab in byte strings and between a tag and its payload. A carriage return is only allowed directly before a line feed. Control characters can rewrite what a terminal displays (ESC and CSI sequences) or truncate text (NUL), so a file could show different content from what it contains. The line separator U+2028 and the paragraph separator U+2029 MUST NOT appear raw either: some editors and review tools start a new line at them, so the end of a comment could look like data. Inside strings, write them as escapes, e.g. `\u{1B}` or `\u{2028}`.
  <!-- rule: strings.error.control-character -->
  <!-- rule: strings.error.string-line-break -->
  <!-- rule: strings.error.lone-carriage-return -->
  <!-- rule: strings.error.outside-value -->
  <!-- rule: strings.error.outside-key -->
  <!-- rule: strings.error.outside-after-value -->
  <!-- rule: strings.error.outside-after-key -->
  <!-- rule: strings.error.outside-after-tag -->
- **Which error.** A raw control character, U+2028 or U+2029 in a string, block string or comment is `control-character`, and so is a carriage return in a `"…"` string, also one directly before a line feed, and one in a block string that no line feed follows; a raw line feed in a `"…"` string is `string-line-break`. A carriage return not followed by a line feed in whitespace or a comment is `lone-carriage-return`. Outside strings and comments a control or bidi character, U+2028 or U+2029 is not a token, so the error is the one for that place, at the character: `expected-value` where a value is expected, `expected-key` where a key is, `missing-colon` after a key, and `missing-comma` after a value and after a tag (where a payload or a comma may follow): `[A\u{1}]` and `[1\u{1}]` are `missing-comma`, `{ a\u{1}: 1 }` is `missing-colon`.
  <!-- rule: strings.error.comment-order -->
  A comment is read left to right: a control or bidi character or a lone carriage return in it is reported at its place, also in a block comment that is never closed, and such a comment is `unterminated-comment` only when its text has no other error. So `/* a⏎b *` with a lone carriage return for `⏎` is `lone-carriage-return` at the carriage return, not `unterminated-comment`. (A block string is checked the other way round, its closing quotes first: below.)
  <!-- rule: strings.error.block-opening -->
  <!-- rule: strings.error.bytes-not-hex -->
  The opening line of a block string is empty: anything but spaces and tabs after the opening `"""` on its line, a control character or a lone carriage return included, is `block-string-opening`, and so is the end of the input right after it. Inside a byte string, a byte's first hex digit followed by anything but a second one (a space, the closing quote or a line break included) is `bytes-odd-digits`, at that lone digit, except the end of the input: a byte string that ends there is never closed, `unterminated-bytes` at its `x` (`x"a`, `x"0`); anywhere else, any character other than hex digits, spaces and tabs, a line break or a control or bidi character included, is `bytes-not-hex`.
  <!-- rule: strings.error.escape-at-end -->
  A backslash at the end of the input, in a `"…"` string, is `invalid-escape` at the backslash, not `unterminated-string` (in a block string, the missing closing quotes come first: below).
  <!-- rule: strings.error.block-order -->
  A block string is checked in two steps, and an error of the first is reported before any error of the second:
  1. The closing quotes are found first: the first `"""` after the opening line that isn't escaped. A backslash takes the character after it, from left to right, so `\"""` doesn't close the string and `\\"""` does. Text before them on their line is `block-string-closing`, at their first quote; no closing quotes is `unterminated-block-string`, at the opening `"""`.
  2. Then the content lines, in order. For each line, its indent comes first (`block-string-indent`, at column 1 of the line), then its characters and escapes, each at its own place (§8).

  So a block string whose closing `"""` is indented two spaces, with a line indented one space followed by a line with a raw control character, is `block-string-indent` at the first of the two lines; and a block string that is never closed is `unterminated-block-string` whatever its lines hold.
  <!-- rule: strings.bidi.reject -->
  <!-- rule: strings.bidi.escapes-allowed -->
- **Bidirectional controls:** the raw characters U+202A–U+202E and U+2066–U+2069 MUST NOT appear anywhere in the input, including strings, block strings and comments. They can make source text display differently from what is parsed ("Trojan Source"). Inside strings, write them as escapes, e.g. `\u{202E}`.
  <!-- rule: strings.keys.no-normalization -->
  <!-- rule: strings.keys.producers-normalize -->
- **Key comparison:** keys are compared by code point, with **no normalization**. `"café"` (NFC) and `"café"` (NFD) are different keys. Producers that need normalized keys must normalize before writing.
  <!-- rule: strings.nul.allowed -->
  <!-- rule: strings.nul.c-apis -->
- **NUL characters:** `\u{0}` is allowed. Consumers that pass strings to C APIs must handle embedded NUL characters.
  <!-- rule: strings.identifiers.ascii -->
- **Identifiers:** bare keys and tags are ASCII (`[a-z_][A-Za-z0-9_]*` for keys, `[A-Z][A-Za-z0-9_]*` for tags). Any other key must be quoted.

## 5. Variants

<!-- rule: variants.payload.same-line -->
- **Payload placement:** a variant's payload MUST start on the same line as its tag; only spaces and tabs may come between them. `Circle { r: 1 }` and `Point (1, 2)` are valid. A line break or comment between the tag and its payload is an error, because a forgotten comma could otherwise silently change the meaning.
  <!-- rule: variants.positional.declared-only -->
- **Positional arguments:** `Point(1, 2)` has two positional arguments. A decoder that maps them to named fields MUST do so only where the schema declares the payload positional (for example `< Point Float64 Float64 >`, `h.Tuple`, or `Haus.Positional` in the Effect adapter). Otherwise reordering schema fields would silently swap values.

## 6. Streams

<!-- rule: streams.separators.trailing-comma -->
<!-- rule: streams.writers.comma-after-every -->
- **Separators:** top-level values are separated by commas, and a trailing comma is allowed. Writers of streams SHOULD put a comma after every value, including the last. Then appending to a file, `tail -f` and concatenating files all produce valid streams, and a reader knows a value is complete when it sees the comma.
  <!-- rule: streams.truncation.strict-mode -->
- **Truncation:** a cut-off last value can look valid, e.g. `100` instead of `1000`. Stream readers MUST offer a strict mode that requires the comma after the last value and reports a stream that ends without it as truncated (`stream-truncated`). Readers of network streams SHOULD use it. A single document can't show that it was cut off: a transport that may cut data sends its length, or the value as a stream with its comma.
  <!-- rule: streams.truncation.strict-order -->
  In strict mode the text after the last comma is still parsed, so a syntax, UTF-8 or limit error in it keeps its own code. When it holds a value and no error, the reader reports `stream-truncated` and doesn't return the value. Only whitespace and comments after the last comma are no truncation.
  <!-- rule: streams.reader.prompt -->
- **At once:** a stream reader MUST return a value as soon as it has read the comma after it, and report an error in a value no later than that, without waiting for another byte: the other end of a connection may be waiting for the answer.
  <!-- rule: streams.reader.items -->
  <!-- rule: streams.reader.item-ends-early -->
  <!-- rule: streams.reader.version-directive -->
- **Items:** a stream reader finds the items of a stream by scanning its text, past strings, block strings, byte strings, comments and brackets. An item is the text after the previous top-level comma up to and including the next one, or up to the end of the stream. The scan takes these tokens as the parser does: a backslash in a string or block string takes the next character with it, a line comment runs up to the next line feed (a lone carriage return in it is an error of the item, and doesn't end the comment for the scan), an `x` before a quote starts a byte string unless it ends a longer word (`Tax"…"` is a tag and a string, and `x"""` an empty byte string followed by a quote), a block string ends at its first closing quotes, comments nest, and a `/` that starts no comment is passed over. The scan can't go on in four places, and there the item ends early:
  - at the `s` of a `#haus` with which the stream starts (after an optional byte order mark): the rest is written for a later version (§10), which may have no commas. The item is `version-directive` at its `#`;
  - at a line break inside a `"…"` string (after a backslash too) or a byte string. The place is the line feed: a carriage return before it still belongs to the item;
  - at the first character other than a space or tab after an opening `"""` on its line, where that line hasn't ended (a carriage return is part of the line break only directly before a line feed);
  - at a closing bracket that doesn't match the open one, or has none.

  An invalid byte is no character and never ends an item: `"""` followed by the byte FF is `invalid-utf8`.

  Nothing else ends one early: a wrong escape, a control character or two values without a comma are errors of the item, found when it is parsed, and the scan goes past them. An item that ends early always has an error, the one at its end or one before it, a limit passed included (`nesting-too-deep`, `number-too-long`), and the reader MUST report one of them, without reading on for a comma. So `"""a", 2,` is `block-string-opening` at the `a`, `[1}, 2,` is `unexpected-closer` at the `}`, and `[1 2}, 3,` is an error of its first item.
  <!-- rule: streams.reader.item-order -->
  <!-- rule: streams.reader.any-pieces -->
- **In order:** a stream reader gives the values and the first error in the order of the stream, item by item. For one item it reports, in this order: `text-too-long`, when more characters than the limit stand before the place where the item ends, and before any invalid byte in it (§7.2); `invalid-utf8`, when an invalid byte stands before that place; and then the errors of parsing it. What a reader gives, which error it picks included, MUST NOT depend on how its input is cut into pieces, nor on what a piece holds after the item: a reader that is pushed a piece with a bad byte in it first gives the values and the error, if any, of the items that end before that byte.
  <!-- rule: streams.reader.source-error -->
- **When the source fails** (a read error, a connection reset) after it has delivered data, the values that were complete in that data, and an error in one of them, come first, and then the source's own error. An item that was still open is not a value, and is not `stream-truncated` either: the source's error says what happened.
  <!-- rule: streams.document.one-value -->
  <!-- rule: streams.document.no-value -->
  <!-- rule: streams.document.trailing-comma -->
- **One value too many:** a reader expecting a single document MUST reject a sequence of two or more values, and also an input with no value at all (empty, or only whitespace and comments); both are `not-one-value`. A comma after the one value is allowed, as in a stream: `1,` is a single document.

## 7. Limits

<!-- rule: limits.enforce.while-parsing -->
<!-- rule: limits.enforce.configurable -->
<!-- rule: limits.enforce.accept-within -->
Implementations MUST enforce limits while parsing, and when a value is built in code (below), and MUST let users configure them for parsing, for encoding and for building values. With the default limits, they MUST accept every input that stays within them:

<!-- rule: limits.depth.default -->
<!-- rule: limits.number.default -->
<!-- rule: limits.hex.default -->
<!-- rule: limits.exponent.default -->
<!-- rule: limits.value.default -->
| Limit | Default |
|---|---|
| nesting depth (records, arrays, payloads) | 256 |
| characters in one number literal | 1000 |
| hex digits in one hex literal (`_` not counted) | 829: derived from the number limit *n* as the largest *h* with 16<sup>*h*</sup> ≤ 10<sup>*n*−1</sup>, and 0 when *n* is 0, so that every integer's decimal form, sign included, fits in *n* characters |
| absolute exponent | 6144 |
| the **text limit**: characters of a text given whole, of one value of a stream, and of a value built in code as it is written out (all in §7.2) | 16 Mi (16,777,216) |

<!-- rule: limits.value.one-limit -->
There is one limit for length. Strings, keys, tags and byte strings have none of their own: each is part of a text, and the text limit bounds it.

<!-- rule: limits.characters.code-points -->
<!-- rule: limits.number.whole-literal -->
<!-- rule: limits.hex.both-limits -->
**Characters** are Unicode code points throughout this specification, whatever a language uses for its strings: an emoji is one character, also where the language stores it as two UTF-16 units. A number literal's characters are all of it as written: its sign, `0x` or `0b` prefix, digit separators `_` and exponent count. A hex literal stays within both of its limits: at most 829 hex digits (its `_` not counted) and at most 1000 characters as a whole (its `_` counted).
<!-- rule: limits.number.decoder-as-read -->
A parser or decoder applies its number limits to the literal as it reads it, and an encoder or constructor to the number as it is written, in its normalized form (§2). So with a number limit of 8, a decoder refuses `1_000_000`, which has 9 characters, while an encoder writes that number, as `1000000`.
<!-- rule: limits.hex.derived -->
The hex digit limit is not a setting of its own: it follows the number limit, and changes with it.

### 7.1 Work and memory

<!-- rule: limits.work.proportional -->
<!-- rule: limits.work.checked-first -->
**Work.** The limits bound sizes; the work they allow is bounded too. Every operation on data (parsing, decoding and checking with a schema, encoding, writing, formatting, the canonical form, the hash, equality and order) MUST take **linear time**: at most a constant times the length of its input, which is the text read, or the value as it is written out. The constant is the binding's, never the schema's (§15, "The cost of decoding"). Finding a duplicate key, sorting the keys of a record, and looking a key, a tag or a character up in a set may each take a logarithm more; "linear" allows for that throughout this specification. A limit is checked before the work it guards: a number literal is counted before it is converted, and refused by the number of its digits where that is enough (§11), and a text is counted before it is parsed. No input within the limits may make an implementation do much more work than its length: many keys that collide in a hash table, a long hex literal converted to decimal digit by digit, or a value with a long path or line repeated in every message about it.

<!-- rule: limits.memory.parse -->
<!-- rule: limits.memory.stream-reader -->
<!-- rule: limits.memory.bytes -->
**Memory of readers.** Parsing MUST use memory O(*n*) in the length *n* of the text, the values it builds included. A reader that takes its input in pieces (a stream reader, §6, a JSON Lines reader, §16, a tool reading a file or its standard input) MUST bound the **bytes** it holds, whatever the input holds and however long it is: at most 4 bytes for each character of the text limit (a character takes at most 4, so 64 MiB by default), the piece it was last given, and the state of the brackets open in the current value. Parsing that one value takes O(*m*) more for a text limit of *m* characters. It doesn't keep the values it has returned: what to keep is the caller's choice, so a stream of any length is read in bounded memory.
<!-- rule: limits.memory.utf8-each-piece -->
It checks each piece for valid UTF-8 when the piece arrives, before it counts its characters, and carries over at most the 3 bytes of a character whose end hasn't arrived. It holds nothing from the first invalid byte on. So bytes that are no characters are never held uncounted.

<!-- rule: limits.memory.worklist -->
`canonical`, `hash`, `hashAll`, `equals` and `compare` (§12) keep their pending work on a worklist, not the call stack (§7.3), and MUST use memory linear in the length of their values, their result included.

<!-- rule: limits.memory.writers -->
<!-- rule: limits.memory.whole-result -->
<!-- rule: limits.memory.formatter-structure -->
**Memory of writers.** Every writer and formatter MUST be offered in a form that writes to a sink in pieces (a file, a stream, a callback). It then holds, besides the value or text it writes, memory for the open brackets and for one line of the line width; the canonical form also the order of the keys of the open records. The text that a formatter holds includes what it knows about it: the places of its tokens and its decoded strings, in memory O(*n*) in the text's length *n*. A form that gives the whole result as one string can meet the largest string its host allows: it reports that as `text-too-long`, never as the host's own error. Formatted text has a limit of its own, in every form (§11, "Sizes").

<!-- rule: limits.time.linear -->
<!-- rule: limits.duplicate-keys.unpredictable -->
**Crafted input.** Parsing time MUST be linear for any input within the limits, also for input crafted against the implementation. Duplicate keys (§1) are found with a sorted structure, or with a method that is linear in the worst case, whatever the keys, such as a trie over the keys' code points (the Lean reference parser uses one), or with a hash table whose hash an attacker can't predict (seeded at random per process, as SipHash in Rust, Python and JavaScript engines are); never with a list scan or a hash with a fixed seed, which crafted keys turn quadratic.

### 7.2 The text limit

<!-- rule: limits.value.whole-text -->
**A text given whole.** A parser given a whole text (a document, or a file of many values read at once) counts every character of it: values, whitespace, comments and commas, but not a byte order mark at the start. A text of exactly the limit is accepted. A longer one is `text-too-long`, at its first character (line 1, column 1, or column 2 after a byte order mark). A long file of many values is read with a stream reader, or with a larger limit.
<!-- rule: limits.value.stream-type -->
A text that is decoded or checked with a `Stream` type (§15) is read item by item also when it is given whole, so there the limit applies to each item, as below, and not to the text.

<!-- rule: limits.value.counting -->
**A value of a stream.** A stream reader counts a value's characters from the previous top-level comma (or the start of the stream, after a byte order mark) up to the next one: everything between the two commas counts, whitespace and comments before and after the value included, and the commas don't. A value of exactly the limit is accepted.
<!-- rule: limits.value.error-place -->
`text-too-long` is then at the first character counted: the character after the previous top-level comma, whatever it is (in `1,⏎ 1234567` with a limit of 5, line 1, column 3: the line break), or the first character of the stream, after a byte order mark (column 2).
<!-- rule: limits.value.after-last-comma -->
After the last comma, the text up to the end of the stream counts too, also when it holds no value (only whitespace or comments): a stream reader can't know that no value follows, and must bound what it holds while it waits. So a stream of any length can be read whose values each stay within the limit, while the same text given whole is `text-too-long` when all of it is over the limit.

<!-- rule: limits.value.before-syntax -->
<!-- rule: limits.value.before-invalid-byte -->
**Before parsing.** Characters are counted before the text or the item is parsed, so one that is over the limit and also has a syntax error is `text-too-long`: `[1,,2,3,4]` with a limit of 5. In a stream that holds as far as the item goes, and an item can end early (§6): with a limit of 5, `[1}xxxx` is `unexpected-closer`, since only two characters stand before the place where its item ends.
An invalid byte is `invalid-utf8`, unless more characters than the limit allows stand before it: with a limit of 5, `12345` followed by the byte FF is `invalid-utf8`, and `123456` followed by it is `text-too-long`. This holds for a text given whole and for an item of a stream alike.

<!-- rule: limits.enforce.when-built -->
**Values built in code** meet the limits when they are built, as parsed values meet them when they are read: the constructors (§11) check each number on its normalized literal (`number-too-long`, `exponent-too-large`), the depth, which each container records (one more than its deepest part, counted as §7.3 counts it), and the length (below). Encoders with a schema check the same, with their own limits (§9.8, §15). A part keeps the limits it was built with: a container built from a part made with larger limits counts the part's depth and length, and checks nothing else about it again.

<!-- rule: limits.built.counting -->
**Length.** A value built in code can hold the same part in several places (a value whose arrays share an element, a DAG): it is small in memory, and written out it can be exponentially larger, since each place writes the part again. So a value is measured as it is written out. Its *length* is the number of characters of its canonical form (§12), plus 2, for the comma and the line break that may follow it in a file. So `[1,2]` has length 7, and `None` has length 6.
<!-- rule: limits.built.when-built -->
The length is checked when a value is built, never when it is used. Building any value whose length is over the text limit, a string, a number and a tag without a payload included, fails with `text-too-long`, at the constructor that builds it (§11): with *x*<sub>0</sub> = [] and *x*<sub>*n*+1</sub> = [*x*<sub>*n*</sub>, *x*<sub>*n*</sub>], whose length more than doubles at each step, the first array over the limit is refused where it is built. The canonical form of a container is that of its parts and of its own keys, brackets and commas, so the check costs one addition per part. A binding records the length of a container when it is built, or works it out once when it is first needed (for a parsed value put into a container); it MAY stop counting above the limit. Every binding applies this limit, also one whose values can't share parts, so that a program builds the same values in every language. The limit applies to each top-level value on its own.
<!-- rule: limits.built.other-limits -->
A binding MUST let a program build values with other limits than the default ones (an argument of the constructors, a builder made with limits), so that a program can build a document larger than the default when its readers accept one.
<!-- rule: limits.built.parsed -->
Parsing measures the text it reads, not the length of the values. A parsed value put into a container built in code counts with its length like any other part.
<!-- rule: limits.built.schema-place -->
Encoding with a schema (§15) builds a value from the program's objects, which can share parts, and measures it the same way: `text-too-long` raised there is at `$`, the value given (`$[i]` for the i-th item of a stream encoded). Decoding takes a value that exists, and never raises it. Encoders take the limit as an option, like the other limits.

<!-- rule: limits.built.read-back -->
**Reading back.** A value that exists is never refused by a writer (§11), except in the pretty layout, for the length of the text (below). The canonical form and the minimised layout of a value built in code, written as a document or in a stream, are read back by every reader with the limits that it and all its parts were built with: by a reader with the default limits, for a value built with the defaults from parts built with them. (A part built or parsed with larger limits may hold a longer number, or nest deeper, than the reader takes.) The compact and pretty layouts add whitespace, which counts: a long value written in compact may need a reader with a larger text limit, and in pretty it is refused when its text is over the writer's own limit (§11, "Sizes"). A parsed value may be written longer than the text it was read from, at most 2 times (in a block string, a raw tab, quote or line feed is written `\t`, `\"` or `\n`), and may then need one too.

### 7.3 Nesting

<!-- rule: limits.depth.counting -->
<!-- rule: limits.depth.values-in-code -->
Nesting depth is counted on the text as written, since it is checked while parsing: each record, array and parenthesized payload `Tag( … )` is one level, and so is a record payload written without parentheses, `Tag { … }`. A value outside any of them, like `1`, is at depth 0. So `Some(1)`, `[1]` and `Some { a: 1 }` need depth 1, while `Some({ a: 1 })`, `Some([])` and `A(B(1))` need 2, although `Some({ a: 1 })` and `Some { a: 1 }` are the same value. Where the depth of a value built in code is checked (its constructors, §11; encoding and checking with a schema, §9.8, §15; the JSON readers, §16), a record payload counts as one level, the shorter spelling, which is also the one the canonical form uses (§12), and an empty record, array or payload counts as a level as in parsing, so a value built in code and the same value parsed have the same depth.

<!-- rule: limits.depth.binding-maximum -->
<!-- rule: limits.depth.reject-unsupported -->
A binding whose parser, decoder or encoder uses the call stack MAY support only a bounded nesting depth, of at least the default (256). It MUST document that maximum, and MUST reject a larger configured depth when the limits are set, with an error (`unsupported-depth`) that names the maximum, rather than overflow its stack on deep input.
<!-- rule: limits.depth.canonical-any-depth -->
`canonical`, `hash`, `hashAll`, `equals` and `compare` (§12) have no depth limit and no maximum: they MUST work for a value of any depth, bounded only by memory, without overflowing the stack or giving a wrong answer, so they don't use the call stack for nesting. Nor do block comments, which nest too (`grammar.ebnf`, `block_comment`), have a limit of their own: a reader counts their levels, and never uses the call stack for them.
<!-- rule: limits.depth.stack-documented -->
It SHOULD also document the stack it needs at that maximum, so that an application that runs it on a thread with a smaller stack than the main one can give that thread enough.
<!-- rule: limits.depth.small-stack-tested -->
A binding SHOULD test every path that recurses per level (parsing, the writers, decoding and encoding with a schema, the JSON readers, whose self-describing form nests up to 4·*d*+2 levels for depth *d*, §16.2) at its maximum supported depth on a thread with a small stack, 512 KiB, where its platform has threads (a secondary thread's default on macOS), and lower its maximum to what fits if that fails. A binding on a platform whose stacks grow (such as Go's goroutines) needs no such test. This holds for optimised (release) builds, the ones applications run: a debug build uses several times the stack per level, and need not reach the maximum on a small stack. Where a library can't set the size of the stack it runs on (such as one for JavaScript engines), the small stack this asks for is the runtime's default one.
<!-- rule: limits.depth.host-hooks -->
The host language's own hooks on a value, at the deepest depth the binding supports, SHOULD NOT overflow the stack either: freeing it (a destructor, reference counting), printing it for debugging (`Debug`, `toString`, `description`, `repr`) and the language's hash and equality hooks. A binding whose language does these recursively by default tests them at that depth, as the paths above, or gives its value types non-recursive ones, or bounds them: debug output MAY be cut off at some depth, and a hash hook MAY look only at the first levels, as long as equal values hash alike. A value is no deeper than the depth limit it was built or parsed with, which is at most the binding's supported depth.

### 7.4 Portability

<!-- rule: limits.portability.defaults -->
A document within the default limits is read the same by every conforming implementation, and a schema that one loads, all load (§14): what is valid never depends on a bound that a binding chooses. A document that needs higher limits is portable only to readers that are configured, and able, to accept it: a reader may be set to lower limits, and a binding's supported depth (§7.3) may be lower than the depth a document needs.

## 8. Error positions

<!-- rule: positions.text.line-column -->
<!-- rule: positions.text.code-points -->
<!-- rule: positions.text.bom-column -->
<!-- rule: positions.text.line-breaks -->
<!-- rule: positions.error.code -->
Errors report a 1-based line and column. Columns count **Unicode code points**, so a character outside the Basic Multilingual Plane, such as an emoji, is one column. A byte order mark at the start is a character too: the first character after it is in column 2. A line ends at a line feed; a carriage return before it belongs to that line break, and no other character (not U+2028 or U+2029) starts a new line. Every error also has a code that names the mistake, the same in every implementation (§17).

<!-- rule: positions.error.in-strings -->
An error inside a string is at the character that is wrong, in a block string too: a control or bidi character, or a bad escape, at that character; a content line indented less than the closing `"""` at the start of that line; text before the closing `"""` on its line at the closing `"""`. Only an error about the string as a whole is at its opening quotes: one that isn't closed. A byte string's opening is its `x`: `unterminated-bytes` is there.

<!-- rule: positions.error.normative -->
<!-- rule: positions.error.catalogue -->
**Where each error is.** The place of an error is part of the specification, as its code is: for the same input, every implementation reports the same line and column. The catalogue ([`errors.md`](errors.md), §17) gives the place of each code in its column "Reported at". In short:

- An error about a character or token is at its first character: a control or bidi character, a lone carriage return, a stray `/`, a character that can't be in a byte string, a word such as `null`, a key or tag, an empty payload's `(`, a closing bracket that doesn't fit, a payload on a later line at its `(` or `{`. An escape is at its backslash. Every number error (`invalid-number`, `number-too-long`, `exponent-too-large`) is at the literal's first character, a sign or a leading `.` included. A literal that breaks more than one of these rules (a thousand digits followed by a letter; in JSON, a thousand digits and a `.` that breaks off) may be reported with any of their codes; the conformance suite has no such input.
- An error about something that isn't closed is at its opening: `unclosed-bracket` at the bracket, `unterminated-string` and `unterminated-block-string` at the opening quote, `unterminated-bytes` at the `x`, `unterminated-comment` at the outermost `/*`.
- An error about something missing is at what stands in its place: `missing-comma`, `missing-colon`, `expected-value` and `expected-key` at the next token, or at the end of the input. (At the end of the input the bracket that is still open is reported instead, `unclosed-bracket`, except right after a key's colon.) `bytes-odd-digits` is at the lone hex digit.
- `nesting-too-deep` is at the opening bracket of the first level too deep: the `(` of `Tag(`, the `{` of `Tag {`.
- `duplicate-key` is at the second key, as soon as the key is read, before its colon and its value: `{ a: 1, a: "\q" }` is `duplicate-key`, not `invalid-escape`. JSON is read the same way (§16).
- `not-one-value` is at the end of the input.
- `text-too-long` is at the first character counted: the start of a text given whole, or of a value's text in a stream reader (the character after the previous top-level comma, or the start of the stream), §7.2. `stream-truncated` is at the end of the stream.
- An error in JSON text (§16) is at `$`, with the line and column of its place in the text, found as in haus text: a duplicate member name at the second name, a number at its first character, an unterminated string at its opening quote, an escape at its backslash, a syntax error at the token found or at the end of the text. A number ends where JSON's grammar ends it, so the token found in `[01]` is the `1`. One that breaks off, with no digit where the grammar needs one (`-`, `1.`, `1e+`), is an error of the number, at its first character. A bad `\u` escape is at its own backslash, also when it follows a high surrogate (`"\ud83d\u12"`: column 8).
- A schema file's errors (§14, §13.3) and rule-file errors ([`rules.md`](rules.md) §8) SHOULD point at what they are about: a name, parameter, field, tag, rule clause or attribute (a second one at the second), a definition as a whole at its `type`, a module at its `import`. Their error codes are normative; their line and column places are permanently informative (and so is the catalogue's column for them), so checker improvements need not break conformance. Warnings about schema files (§14) are not affected: the conformance suite pins their places.
- The errors of the package layer ([`packages.md`](packages.md): the packages given to a build, a manifest's fields beyond `name` and `version`, a package's version, and codecs) have informative places too, as long as that document is a draft (§10).

<!-- rule: positions.error.invalid-utf8 -->
**Invalid UTF-8** has an informative place: bytes that aren't UTF-8 are no character to point at. An implementation SHOULD give the line and column of the first byte of the maximal ill-formed subsequence (Unicode §3.9), counting the characters before it as for any other place, and of an unpaired surrogate in a host string, the surrogate (§4); it MAY give none. The conformance suites and the fuzzer compare its code only.

<!-- rule: positions.error.one-of-several -->
When an input has several mistakes, which is reported is not fixed (§17), except where this specification says which comes first: invalid UTF-8 (§4), the text limit (§7.2), the items of a stream (§6), a block string's (§4), a comment's (§4) and a duplicate key (above).

## 9. Security considerations

<!-- rule: security.tags.data-only -->
1. **Tags are data.** Implementations MUST NOT map tag names to classes, constructors or functions dynamically. Decode only into the types a schema lists explicitly. That kind of dynamic mapping is the root of the "gadget" attacks against deserializers, such as those of Java and .NET.
   <!-- rule: security.parsing.no-io -->
   <!-- rule: security.packages.own-files-only -->
   <!-- rule: security.errors.refused-content-hidden -->
   <!-- rule: security.errors.quoted-text-escaped -->
   <!-- rule: security.errors.escape-not-cut -->
   <!-- rule: security.packages.declared-places -->
2. **No references, includes or remote schemas.** The format has no anchors, references, includes or imports, and parsing never touches the network or the file system. Schemas belong to the reader. Schema imports (§13.3) are resolved when a schema is built, from the packages the application gives the build, never while parsing. A package is data: implementations read only its `package.haus` and `schema.haus`, which are never symbolic links, and its schema imports packages, never files (§13.3). So a package can't make a build read other files, and errors never show the content of a file they refused to read. Text that an error message quotes from its input (a token, a key, a tag, a name, a version) is escaped (control and bidirectional characters, and U+2028 and U+2029) and at most 40 characters long as shown, after escaping, a cut marked with `…` within those 40; an escape that would cross the cut is left out whole, never split; bytes that aren't UTF-8 (a tag built in code, in a binding whose strings are bytes, §11) are shown as U+FFFD, never raw. A path at the end of a message is cut key by key: each key at 40 characters (§15). Two kinds of text have limits of their own. The texts that a schema's author wrote to be shown (a rule's `by` and `otherwise`, the advice of `@deprecated`) have at most 512 characters and none that needs escaping, which is checked when the schema is loaded ([`rules.md`](rules.md) §4.1, §14), so a message shows them whole. The module of an import and the path of a file are shown at up to 256 characters, escaped, and cut in the same way beyond that. This holds for every message: of the data parser, the schema reader and checker, the decoders, the JSON readers and package resolution alike, whatever the input (data, a schema file, a manifest). A build is never searched for packages: it uses only those given to it (the official packages built into a binding, packages given as values in code, and directories given explicitly), never ones found in a project, in global locations or over the network, so a package planted in a shared folder is never used ([`packages.md`](packages.md)). Relative imports stay inside the build's root directory and follow no symbolic links (§13.3), every file read is a regular file checked on its open handle, and messages about files SHOULD show paths relative to the root, never absolute ones.
   <!-- rule: security.errors.bounded-size -->
   <!-- rule: security.errors.bounded-number -->
   **Every diagnostic has a bounded size,** whatever the input: an error, a hint and a warning alike, in every form a binding gives them. No part that is shown grows with the input: a text quoted from it is cut as above, also a key in a path (§15) and the name or the arguments of a type; a source line is shown through a window (§14); and a path has one step per level of nesting. The one part that isn't cut is the `path` of the one error that ends a decode or an encode (§17), which has its keys whole, so that a program finds the place; the issues of a check, of which there can be many, have it cut (§14). Work on a quoted text is bounded too: it is escaped only as far as it is shown.
   <!-- rule: security.errors.suggestions -->
   A suggestion ("did you mean `price`?") compares the name found with the names the type lists. Only names of at most 64 characters are compared, and at most 100 of them: for a longer name found, and for a type that lists more than 100 names, none is made.
   Their number is bounded: 200 errors and 200 hints of a check, and 200 warnings about a schema (§14).
   <!-- rule: security.errors.no-work-past-cap -->
   Past a cap nothing is computed for one but that it is there: no suggestion, no quoted text and no path. A list in a message (the types a module has, the packages skipped, the imports of a chain) has a cap too, and says that there are more.
   <!-- rule: security.limits.while-parsing -->
3. **Enforce limits while parsing** (§7), not afterwards.
   <!-- rule: security.keys.data-only -->
4. **Record keys are data.** A key such as `__proto__`, `constructor` or `$type` MUST NOT reach an object's prototype or any internal field. A binding whose objects have inherited or built-in fields keeps the data's keys apart from them (for example, in JavaScript, in a `Map` or an object without a prototype).
   <!-- rule: security.unknown.untrusted -->
5. **Unknown variants carry raw data.** The raw value kept for an unknown tag in an open variant is untrusted and subject to the same limits when stored or forwarded.
   <!-- rule: security.errors.fail-first -->
6. **Fail on the first error.** Parsers MUST NOT guess or repair invalid input. Two parsers that "repair" differently disagree about what a document says.
   <!-- rule: security.signatures.bytes-or-canonical -->
7. **Signatures.** Either sign the exact bytes and transport them unchanged, as JWS and COSE do, or sign the canonical form (§12), so that equal values verify whatever their layout.
8. **Decoding with a schema is linear in the input** (§7.1), with a constant that this specification fixes and no schema can raise (§15). Implementations MUST:
   <!-- rule: security.decode.tag-lookup -->
   - choose a variant's case by looking up its tag, never by trying cases in turn and backtracking. A union of members that the value's tag or kind can't tell apart MUST NOT be allowed in a recursive schema;
     <!-- rule: security.decode.depth-limit -->
   - limit the nesting depth while decoding and encoding (default 256, as in §7), including for values built in code rather than parsed;
     <!-- rule: security.decode.work-budget -->
   - meter the work of each decode: count the steps of §15 ("The cost of decoding") as they are taken, and stop with `step-budget` when they pass 101 for each value and 65 for each character of the input. No schema that loads needs more (§14), so this error means a mistake in the binding, or in a decoder the application composed (one that decodes a value twice), caught before it grows with the input.
     <!-- rule: security.decode.work-step -->
     A decoder MAY add steps in blocks (all operations of a rule at once), and MAY allow a decode a fixed number of steps more, at most 1024. It MAY count the values and characters of the input before it decodes, or as it first meets them, and MAY count the bytes of their UTF-8 in place of characters, if it does so both in the steps and in what it allows. A value decoded twice counts its steps twice, and itself once;
     <!-- rule: security.encode.cycles-and-work -->
   - when encoding, detect values that contain themselves, and limit the total work, since objects shared many times (a DAG) expand when written out (the length of §7.2);
     <!-- rule: security.encode.unknown-limits -->
   - check a raw value kept for an unknown variant (item 5) with the same limits before writing it again;
     <!-- rule: security.errors.constant-time -->
   - build error messages in constant time: no printing of whole schemas, types or values (item 2).
   <!-- rule: security.recursion.explicit -->
   <!-- rule: security.recursion.guarded -->
   <!-- rule: security.recursion.depth-only -->
   <!-- rule: security.recursion.smaller-limit -->
9. **Recursive types** (a type that contains itself, like a tree) are allowed but MUST be explicit (e.g. `h.Recursive`). Every cycle MUST pass through a record field, array element or variant payload, so that each level of recursion consumes a level of input. A schema that applies itself to the same value again MUST fail. By default, recursive values are limited only by the nesting depth of §7 (256), so every binding accepts the same values; bindings MAY let applications set a smaller limit for a recursive type.
   <!-- rule: security.schemas.expansive-cycle -->
10. **Schemas are declarative.** The schema language describes structure: records, arrays, variants, prelude types and recursion, and rules about values in a language without loops (below). Generic types MUST NOT grow without bound through their references (known as the *expansive-cycle* rule from languages with generics, such as those of .NET): draw a graph with one node per type parameter of every definition, and for each reference `B t₁ … tₙ` in the body of a definition `A`, an edge from each parameter `a` of `A` that occurs in `tᵢ` to the i-th parameter of `B`, marked *expanding* when `tᵢ` isn't `a` itself (`a` sits inside `Pair a a`, `Array a`, `{ x: a }`, …). A schema in which an expanding edge lies on a cycle of this graph is invalid (`growing-recursion`), and every other schema has finitely many instances. (Finitely many can still be a great many; the load cost of §14 bounds the number.) So `type List a = < Nil | Cons a (List a) >`, `Tree a` with `type Forest a = Array (Tree a)`, `type Swap a b = < S (Swap b a) | E >` and `type Node a = { value: a, meta: Meta }` with `type Meta = { history: Node String }` are fine, while `type T a = < X (T (Pair a a)) >` and `type A a = < X (B (P a a)) >` with `type B a = < Y (A (P a a)) >` are not: their instances double in size at every step. There are no type-level functions, references between values, or user code in schemas. Rules about values are those of built-in types and those that schema files write in the rule language (§13.1, [`rules.md`](rules.md)), which has no loops or recursion, and whose cost is computed when the schema is loaded and kept under fixed limits: they run in linear time. Loading a schema takes work in proportion to its text and its load cost, which is bounded too (§14). So checking a value against a schema always terminates in linear time, and a schema is data, safe to load from anyone; anything more belongs in application code, where the meter (item 8) still applies.
    <!-- rule: security.hash.hides-nothing -->
11. **A hash hides nothing.** `hash` and `hashAll` (§12) are unkeyed: anyone who can guess a document's content can compute its hash and confirm the guess. A value with little entropy (a short password, a PIN, an email address, an amount) inside an otherwise predictable document is exposed by publishing the document's hash, whether or not a schema marks it `Secret` (§15), since the hash doesn't depend on a schema. Don't publish hashes or signatures of documents with private content on their own; use a keyed hash (HMAC) or keep the hash as private as the data.
    <!-- rule: security.calls.independent -->
12. **Calls are independent.** Parsing, writing, formatting, the canonical form, hashing and equality are functions of their inputs: what a call gives depends on nothing another call did or is doing, so no call's data reaches another's result. A built schema, and the types and codecs made from it, doesn't change after it is built and may be used from several threads at once. Implementations document anything that isn't so (a stream reader, say, belongs to one stream).

## 10. Evolution and versions

This specification is versioned. Versions 0.x are drafts, in which anything may still change. From 1.0 on, haus only grows:

<!-- rule: versions.minor.additions -->
- A **minor version** (1.1, 1.2, …) may add: syntax, schema-language constructs (never prelude types, see below), standard modules and types in them, attributes (§14), and new canonical forms or hashes under new names (§12).
  <!-- rule: versions.patch.wording -->
- A **patch version** (1.0.1, …) only clarifies wording. Nothing it changes changes behaviour, except under the two narrow exceptions below; an implementation that follows such a patch says so in the version it states ("haus 1.0.1").
  <!-- rule: versions.growth.no-breaking -->
- There is **no breaking version**. A later version may make invalid text valid, through new syntax or new schema constructs. It never makes valid text invalid, never changes what valid text means, never changes what an existing schema accepts or what it decodes to, and never changes the canonical form or the hash of a value. The names of attributes this version doesn't define are reserved (§14): a later version that defines one may restrict its arguments, its places and its repetition, so a schema that made up an attribute can become invalid. Default limits (§7) and the fixed limits of schemas (§14, [`rules.md`](rules.md) §7) may only grow. What something counts against a limit (an entry, a node, an operation, a step) may only fall, so a schema that loads goes on loading. The rules of built-in types (§13.1) never change once published. The compact and minimised layouts (§11) never change; the pretty layout may change in a minor version, as only people read it.
  <!-- rule: versions.growth.new-syntax-error -->
- **New syntax MUST be a syntax error in every earlier version,** so an old parser fails loudly instead of misreading newer data.
  <!-- rule: versions.growth.prelude-fixed -->
- **The prelude is fixed at 1.0.** A schema may not redefine a prelude type (§14), so adding one would break schemas that define a type of that name. Built-in types added later go into standard modules, which a schema imports (§13.2).

<!-- rule: versions.growth.security-carveout -->
- **Security and specification bugs.** Two narrow exceptions apply to the growth promise above: if a security vulnerability (such as super-linear time, unbounded memory on crafted input, path traversal or secret leakage) cannot be fixed without rejecting previously accepted pathological inputs or tightening a limit, or if two rules of this specification contradict each other, a minor or patch release MAY change behaviour on those inputs. Such changes MUST be as narrow as possible, MUST be listed prominently in the release notes, and may only reject inputs (data or schemas), tighten a limit, or restrict what is read or shown: they MUST NOT alter the meaning, canonical form or hash of any input that stays valid.

<!-- rule: versions.directive.reserved -->
<!-- rule: versions.directive.report -->
<!-- rule: versions.directive.only-at-start -->
**No version header.** A 1.x file doesn't say which version it is written in: every minor version reads every earlier 1.x text the same way. Files whose first character (after an optional byte order mark) is `#` are reserved for a version directive, such as `#haus 2`:
- In **schema files** (`.schema.haus`, §14), `#haus <N>` is reserved for per-file **schema and rule editions**, so a future release can evolve schema or rule-language syntax and semantics without breaking Edition 1 schemas, cross-edition package imports, or haus 1.x data on the wire.
- In **data files**, `#haus <N>` is reserved strictly as a last-resort emergency brake should a breaking data version ever become unavoidable (such a version would require the directive in every file, and a file without one would always be read by the rules of 1.x; append-only streams remain 1.x by design).

Parsers and schema-file loaders MUST report a file starting with `#haus` (after an optional byte order mark, whatever follows it: `#haus 2`, `#haus2`, `#hausfoo`) as needing a newer version of haus (`version-directive`), rather than as an ordinary syntax error; a file starting with any other `#` is an ordinary syntax error (`expected-value` in data, `schema-syntax` in schema files). `#haus` anywhere else is not a version directive.

<!-- rule: versions.scope.core -->
**What 1.0 freezes.** The rules above apply to this document from 1.0 on: the data syntax, the layouts, the canonical form and the hash, the error codes, the prelude, `std/time` and `std/uuid`, the schema language with relative imports and the rule language ([`rules.md`](rules.md)), the import syntax and type ids. The package layer (how a build is given packages; a manifest's fields beyond `name` and `version`; how codecs are wired to types and what is reported without one) is the companion document [`packages.md`](packages.md). It has its own version, 0.x while it is a draft, and may still change after this document's 1.0.

<!-- rule: versions.conformance.statement -->
**Conformance.** An implementation states the version it implements ("haus 1.1"), and, if it supports packages, the version of the package layer too: "haus 1.0, packages 0.4". The conformance suite (`../test-suite`) is tagged for each version; its package cases are kept apart (test-suite/README.md, "Package suite"). Media types MAY carry the version as a parameter: `application/vnd.haus; version=1.1`.

Schema packages are versioned separately, with the rules of §13.3.

### Changes from draft 0.1

*(Informative; this section goes when 1.0 is released.)* The limits of §7, §13.3, §14 and [`rules.md`](rules.md) §7 are new, or replace others. What was valid under draft 0.1 and no longer is, with the default limits:

- **Data:** a text given whole of more than 16 Mi characters, also one that a formatter or the pretty layout would write; a value of a stream, or one built in code, between 16 Mi and 64 Mi; a JSON text or a line of JSON Lines of more than 16 Mi. (A larger limit can be set for each.) An `indent` above 16.
- **Schemas:** a schema text of more than 1 MiB given in code, as a schema file; `Secret`s directly around each other more than 4 deep, through names too; a load cost over the budget, such as a chain of more than about 1,000 records that each spread the one before; more than 16 MiB of schema text in one build, or imports beside more than 1,048,576 directory entries; a `@deprecated` text of more than 512 characters, or with a control or bidirectional character.
- **Rules:** more than 32 operations of a tag clause or 96 of a case clause for one value, where a set counts the logarithm of its elements; more than 64 steps for one character, such as more than 32 `is` on one string, or a pattern that keeps more than 32 positions live (`c* "a" c*31`).
- **Behaviour:** writing a field that a closed record doesn't list is `unknown-field` (§15); a stream reader reports errors item by item (§6); long keys are cut in the path that a message shows (§15); checks stop at 200 errors, and report at most 200 hints and 200 warnings.
- **Codes:** `text-too-long` replaces `value-too-long`, `string-too-long`, `key-too-long`, `tag-too-long` and `too-many-nodes`; `schema-too-large` is new and replaces `rule-too-large` for the load budget, and `growing-recursion` and `type-too-deep` for schemas that are only too big.

Gone are the limits on strings, keys and tags, on the number of instances, on expanded types, and on the positions, counts, captures, condition nodes, functions' parameters, character-set runs and examples of rules: what they were for is now counted as cost.

## 11. Standard format

<!-- rule: format.layouts.exact -->
<!-- rule: format.options.defaults -->
<!-- rule: format.options.width-positional-only -->
There are three official layouts, and like `gofmt` they have no style options
beyond two numbers for pretty: the indent, in spaces per level (default 2), and
the line width (default 80), which only decides whether a positional payload or
a scalar array fits on one line. Formatters MUST produce them exactly.

<!-- rule: format.options.zero-literal -->
<!-- rule: format.options.reject-negative -->
<!-- rule: format.options.zero-not-default -->
<!-- rule: format.options.unset-separate -->
<!-- rule: format.options.compact-minimised-none -->
Both numbers are whole numbers of zero or more, and mean what they say: indent 0
writes every line without indentation, and width 0 is a width nothing fits in,
so every positional payload and non-empty array gets one entry per line. A formatter MUST reject
a negative indent or width rather than clamp it, as a misuse of its API (no code
of §17 applies), and MUST NOT read 0
as "use the default": an API that needs a way to leave an option unset uses a
separate value for it (an absent option, not 0). Compact and minimised don't use
them; an API may accept them there and ignore them.
<!-- rule: format.options.indent-max -->
The indent is at most 16: a formatter MUST reject a larger one in the same way.
The width has no maximum.
<!-- rule: format.options.checked-when-made -->
A writer of values (below, "Values built in code") checks its options when they
are made, not when it writes: whatever makes the options rejects a negative
indent or width and an indent above 16, so that writing a value can't fail on
them.

<!-- rule: format.pretty.keeps-comments -->
<!-- rule: format.compact.drops-comments -->
<!-- rule: format.layouts.order-and-spelling-kept -->
| | Comments | Key order, number spellings | Whitespace | For |
|---|---|---|---|---|
| **Pretty** | kept | as written | one entry per line | people who edit |
| **Compact** | dropped | as written | spaces, one item per line | logs and streams people look at |
| **Minimised** | dropped | as written | none between tokens, one item per line | the wire and storage |

<!-- rule: format.layouts.same-values -->
The canonical form (§12) is the fourth way to write values; it sorts keys and normalizes spellings, for hashing. All four forms of the same values have the same hash (§12), as they parse to the same values.

<!-- rule: format.layouts.sizes -->
**Sizes.** Written from a value built in code, the minimised layout is as long as the canonical form, and compact is less than twice as long, plus the line breaks and commas between items. Pretty indents each line by *indent* × its depth, so a value nested *d* deep can take about *indent* × *d* / 2 times the characters of the minimised layout: 256 times at the default indent and depth limit.
<!-- rule: format.layouts.output-limit -->
So formatted text has a limit. A formatter, in every layout, and a writer of values in the pretty layout fail with `text-too-long` when their result would be longer than the text limit (§7.2), as no reader with that limit could read it back. A result of exactly the limit is written. The limit is counted as in reading: every character of the whole result, or, when the file is formatted as a stream (below), those of each item, from the previous top-level comma to the next. The caller sets it, as for reading.
<!-- rule: format.layouts.output-limit-sink -->
A form that writes to a sink (§7.1) stops there: it has then written the items before, and at most as many characters of this item, or of the whole result, as the limit allows. The error is at `$`, or at `$[i]` for the i-th item of a stream.

<!-- rule: format.empty.file -->
**Empty files.** A file with no values and no comments (empty, or only whitespace) is written as empty text in every layout, without a line break. So is a file with only comments in compact and minimised, which drop them.

<!-- rule: format.stream.option -->
<!-- rule: format.stream.single-item -->
**Streams.** Without being told, a formatter writes a file with one top-level item as a single document, without a comma after it, and a file with more than one as a stream, with a comma after every item (below). Counting items can't tell a stream from a document: a log that grows by appending starts with one item, and the comma after it is what lets the next one be appended (§6). So formatters MUST take an option that says the file is a stream (`haus fmt --stream`, say), off by default. With it, every top-level item is followed by a comma, a single item too, in pretty, compact and minimised; nothing else changes, and a file with no items, one of only comments too, is written as without it (above). A tool that formats a file with a schema (§14, "Which schema describes a file") whose type for the file is a `Stream` sets the option.
<!-- rule: format.stream.writers -->
The writers of values that write a list of values as a file or stream (`stringifyAll`, `writeAll`) take the same option, off by default, and write as a formatter does: with it, a comma after every value, a single one too. Without it, nothing changes. A writer of one value (`stringify`) doesn't take the option: one value is never a file.

<!-- rule: format.strings.escaped-alike -->
Strings are escaped alike in every layout: `\"`, `\\`, line feed, carriage return and tab as `\n`, `\r` and `\t` (in `"…"` strings; pretty's block strings below), and `\u{…}` for the other raw control characters, bidi controls and the line and paragraph separators U+2028 and U+2029 (which some software splits lines at); a string is never written with any of them raw. A string written from its value spells `\u{…}` as the canonical form does (§12): uppercase hex digits, no leading zeros (`\u{1B}`).

### Pretty (default)

For people.

<!-- rule: format.pretty.one-entry-per-line -->
- **One entry per line in every non-empty record, and in every array that doesn't stay inline,** each followed by a comma, indented one level, with the closing bracket on its own line:
  ```haus
  Person {
    name: "John Doe",
    tags: ["a", "b"],
    price: Money(7.90, EUR),
  }
  ```
  <!-- rule: format.pretty.scalar-arrays-inline -->
- **Short scalar arrays stay inline when they fit** the line width (`["a", "b"]`, `[1, 2, 3]`, `[Money(7.90, EUR), Money(12.50, EUR)]`, `[Date("2026-01-01"), Date("2026-01-02")]`), with no trailing comma. A **scalar** is a number, a single-line string (no line feed), a byte string, a bare variant (`True`, `EUR`), or a positional variant whose arguments are all scalars (`Money(7.90, EUR)`). An array holding any non-scalar (a record, another array, `Tag { … }`, or a multi-line string), or holding any comment, or exceeding the width gets one entry per line instead — so `[[1, 2], [3, 4]]` breaks the outer array while keeping each inner row inline.
  <!-- rule: format.pretty.positional-inline -->
  <!-- rule: format.pretty.width.code-points -->
  <!-- rule: format.pretty.width.whole-line -->
  <!-- rule: format.pretty.container-payload-never-fits -->
- **Positional payloads stay inline when they fit** the line width (`Money(7.90, EUR)`, `Point(1, 2)`, `Some([1, 2])`). Otherwise they get one argument per line. The width is counted in code points, as columns are (§8), over the whole line including the comma after the entry (a single top-level item has none, so nothing is added for it, unless the file is formatted as a stream, above), so a pretty line is never wider than the width when it can fit. A payload holding a non-empty record (including a variant with a non-empty record payload, such as `Some(Circle { r: 1 })`, while `Some(Circle {})` fits) or a non-scalar array never fits, as those are always one entry per line: `Some([[1]])` and `WithRecordArg(1, { a: 1 })` are written over multiple lines.
  <!-- rule: format.pretty.spacing -->
- **Spacing:** one space after `:` and `,`; one space between a tag and its `{`; none between a tag and its `(`. Empty containers are written `{}` and `[]`.
  <!-- rule: format.keys.minimal -->
- **Keys** are bare when they can be, otherwise quoted, written from the key itself with the minimal escapes below, in every layout: a key never keeps its spelling (`"caf\u{E9}"` is written `"café"`, `"a"` is written `a`).
  <!-- rule: format.bytes.source-spelling -->
  <!-- rule: format.bytes.serialized -->
- **Byte strings** keep their source spelling when a document is reformatted. When serializing values, they are written as lowercase hex without spaces, `x"0b34ff"`.
  <!-- rule: format.pretty.block-strings -->
  <!-- rule: format.strings.minimal-escapes -->
  <!-- rule: format.pretty.block-escapes -->
  <!-- rule: format.pretty.block-trailing-blank -->
- **Strings** containing a line feed are written as `"""` block strings (§4), the indent one level deeper than the entry. All other strings use `"…"` with the minimal escapes: `\"`, `\\`, `\n`, `\r`, `\t`, and `\u{…}` for control and bidi characters and U+2028, U+2029. In a block string, every quote directly followed by two more is escaped (four quotes are `\"\"""`), a tab stays a tab, a carriage return is `\r`, and **no line ends in a space or tab**: the last space or tab of a content line that ends in one is written as an escape (`\u{20}`, `\t`), so an editor that trims trailing whitespace can't change the value. An empty content line is written empty, without the indent, and the closing `"""` stands at the indent of the content:
  ```haus
  note: """
    Delivery to the back door \u{20}
    Ring twice
    """,
  ```
  <!-- rule: format.numbers.source-spelling -->
  <!-- rule: format.strings.source-spelling -->
  <!-- rule: format.strings.form-change -->
  <!-- rule: format.numbers.serialized -->
  <!-- rule: format.numbers.limits-when-built -->
- **Numbers keep their source spelling** when a document is reformatted (`0xFF` stays `0xFF`). **Strings** keep theirs only where a `"…"` string stays one (`"\u{41}"` stays `"\u{41}"`). A block string is always written from its value, and so is a `"…"` string that pretty turns into a block string because it holds a line feed: in pretty, a `"…"` string with a line feed becomes a block string and a block string without one becomes `"…"`; compact and minimised write every block string as `"…"`. When serializing values with no source text, numbers are written in normalized form, always in decimal, as in the canonical form (§12). A number built in code is within the number limits on that form, checked when it is built: an integer of 1001 digits, `1.000…` with 1000 zeros or `1e9999` can't be built (`number-too-long`, `exponent-too-large`), so a reader with the default limits reads every number written back; see "Values built in code" below.
  <!-- rule: format.pretty.stream.commas -->
  <!-- rule: format.pretty.stream.blank-after-multiline -->
  <!-- rule: format.pretty.stream.trailing-comments -->
  <!-- rule: format.pretty.stream.multiline-by-value -->
- **Streams:** a file with more than one top-level item puts a comma after every item, with a blank line after each multi-line item that another item follows (an item is multi-line when its value is written over more than one line; comments after it don't make it so). A single item is written without a comma, unless the file is formatted as a stream (above). Comments after the last item follow it directly, unless the source has a blank line there.
  <!-- rule: format.pretty.stream.blank-placement -->
  The blank line after a multi-line item comes after the comments that stay on the item's line and before the comments above the next item; one the source has there is not doubled. Only comments after the last item, or nothing, following a multi-line item get no blank line from this rule.
- **Comments** are kept (they are part of the layout, not of the data model):
  <!-- rule: format.comments.own-line -->
  - A comment on its own line stays above the entry that follows it. Each comment above an entry is written on its own line, also where the source has several on one line (`/* a */ /* b */⏎1` is written `/* a */⏎/* b */⏎1`).
    <!-- rule: format.comments.after-entry -->
  - A comment after an entry on the same line stays after that entry's comma. Of the comments between an entry and the next one (or the closing bracket), those before the first line break stay there, wherever the comma is (`1 /* a */, // b` keeps both); the others go on their own lines, above the next entry or at the end of the container.
    <!-- rule: format.comments.after-multiline-comment -->
  - Once such a comment spans lines (a block comment with a line break), the comments that follow it lead the next entry instead: a comment with a line break in it counts as one comment before the first line break.
    <!-- rule: format.comments.before-closer -->
  - Comments before a closing bracket stay at the end of the container.
    <!-- rule: format.comments.after-opener -->
  - A comment after an opening bracket, on the same line, moves above the container's first entry.
    <!-- rule: format.comments.key-colon -->
  - A comment between a key and its colon, or between the colon and the value, moves above the entry, after the entry's own comments above it.
    <!-- rule: format.comments.moved-blank-line -->
  - When comments move above an entry (from between its key and value, or out of `Tag( … )`, below), a blank line the entry had above it goes before the moved comments.
    <!-- rule: format.comments.paren-record -->
  - `Tag({ … })` is written `Tag { … }`: comments inside its parentheses but outside the braces move inside the braces, as the record's own (between `(` and `{` as after the opening bracket, between `}` and `)` as before the closing one). A comment after the closing `}`, before the `)`, on the `}`'s line stays after the last entry when the `}` was on that entry's line, and otherwise goes at the end of the container. A comment after the `)` belongs to the entry that holds `Tag( … )`, as after any other value.
    <!-- rule: format.comments.width-excluded -->
  - A comment after an entry's comma doesn't count toward the line width (above).
    <!-- rule: format.comments.payload-never-fits -->
  - A positional payload or array that holds a comment or a multi-line string never fits on one line. Blank lines inside it don't count: `N(7,⏎⏎1)` is written `N(7, 1)` and `[1,⏎⏎2]` is written `[1, 2]` when they fit.
    <!-- rule: format.comments.verbatim -->
  - A comment's text is written as in the source, apart from CR LF (below). The lines of a block comment that spans lines are not indented again when the comment moves to another level.
  <!-- rule: format.pretty.blank-lines -->
- **Blank lines** between entries (and between comments and entries) are kept, at most one. Blank lines right after an opening bracket or right before a closing one are dropped.
  <!-- rule: format.pretty.blank-line-definition -->
  - A blank line is two line breaks with only spaces and tabs between them. Between two entries it counts wherever it is, before or after the comma (`[1⏎⏎,2]` keeps one); a comma on a line of its own between two line breaks makes none (`[1⏎,⏎2]` keeps none).
    <!-- rule: format.pretty.blank-lines-follow-source -->
  - A comment on its own line, and an entry, follow a blank line exactly when the source has one right before them (since the previous comment or entry), never as the first line of a container or of the file. Comments that move to the end of a container keep a blank line the source has before them: `S({ a: 1⏎⏎} /* c */)` is written with a blank line between `a: 1,` and `/* c */`.
    <!-- rule: format.pretty.blank-lines-moved -->
  - An entry with comments moved above it has no blank line of its own: one it had above it, or one between its key and the first moved comment, goes before the moved comments (not as the first line of a container).
    <!-- rule: format.pretty.blank-lines-inside-entry -->
  - Other blank lines inside an entry, between its key, its colon and its value, are dropped.
    <!-- rule: format.pretty.blank-lines-file-ends -->
  - Blank lines at the start and the end of the file are dropped, as at the start and end of a container.
  <!-- rule: format.pretty.line-endings -->
- **Line endings:** LF everywhere, inside comments too (a CR LF in a comment is written as LF; block strings already join their lines with LF), and a file with anything in it ends with a line break (empty files above).

### Compact

One item per line, still readable:

```haus
Person { name: "John Doe", age: 30, type: Engineer },
Person { name: "Jane Smith", age: 28, type: Designer },
```

<!-- rule: format.compact.single-line -->
- **Each top-level item is written on a single line,** with the same spacing as pretty (`{ a: 1 }`, `[1, 2]`, `Tag(a, b)`).
  <!-- rule: format.compact.no-multiline-strings -->
- **Strings never span lines:** multi-line text uses `\n` escapes, and U+2028 and U+2029 are escaped too, so a compact stream can be split by lines (like NDJSON) and is still valid haus.
  <!-- rule: format.compact.stream-commas -->
- **Streams:** a file with more than one item puts `,` after every item; a single item is written without one, as in pretty, unless the file is formatted as a stream (above). Every item's line ends with a line feed, the last one's too (empty files above).
  <!-- rule: format.compact.comments-dropped -->
- **Comments are dropped,** also those between top-level items.
  <!-- rule: format.compact.spellings-kept -->
- Byte strings, numbers and strings keep their spelling, as in pretty.
  <!-- rule: format.compact.encoder-default -->
- Encoders that write a stream item by item use compact by default.

### Minimised

The compact layout without the whitespace between tokens, and nothing else different:

```haus
Person{name:"John Doe",age:30,type:Engineer},
Person{name:"Jane Smith",age:28,type:Designer},
```

<!-- rule: format.minimised.no-whitespace -->
- **Each top-level item on a single line,** with no space or tab anywhere outside strings and byte strings. Streams as in compact: `,` after every item when there is more than one, or when the file is formatted as a stream.
  <!-- rule: format.minimised.literals-as-written -->
- **Literals stay as written:** digit separators (`1_000`), the case of hex digits, and the blanks inside a byte string (`x"9f86 d081"`) are spelling, not whitespace between tokens. When serializing values with no source text, they are written as in pretty.
  <!-- rule: format.minimised.comments-dropped -->
  <!-- rule: format.minimised.pretty-round-trip -->
- **Comments are dropped,** as in compact. Key order and number spellings are kept, so formatting a minimised file as pretty gives what formatting its source as pretty with the comments dropped gives, apart from blank lines. (Dropping the comments from the pretty file isn't the same: a comment can make a payload break over lines, or keep an empty container open.)
  <!-- rule: format.minimised.encoder-may -->
- Encoders MAY offer minimised for the wire and storage; compact stays their default.

<!-- rule: format.values.built-in-code -->
**Values built in code.** A binding's value type holds haus values (§1) and nothing else. Building a value is the one step that can fail: parsing, reading JSON (§16), encoding with a schema (§15), and the constructors a binding offers for values built in code. Once a value exists, writing it in any layout or as self-describing JSON (§16.2), its canonical form, hash, equality and order (§12) are total: they give a result for every value, and have no errors but the safety net below, the errors of the sink they write to, a result too long for one string of the host (§7.1), and, in the pretty layout, a text over the limit ("Sizes" above).
<!-- rule: format.values.check-when-built -->
<!-- rule: format.values.place-informative -->
Constructors check what they are given, when the value is built, so that a mistake is reported where it is made, with the code of the mistake, and apply the default limits of §7 or those the program gives them (§7.2). Where a constructor reports it, and the place it names, is informative:

- a tag that doesn't match `[A-Z][A-Za-z0-9_]*` (§4): `invalid-tag`. The tag rule is checked first, so a tag that also has no UTF-8 form is one of them: a tag with an unpaired surrogate (such as `\uD800` in a JavaScript string), or, in a binding whose strings are bytes, one that isn't valid UTF-8, is `invalid-tag`, not `cannot-encode`;
- a number whose text isn't a number literal (`01`, `NaN`, empty): `invalid-number`. A literal in another spelling (`1E+05`, `0xFF`) is a number: the constructor normalizes it as the parser does (`1e5`, `255`). A number beyond the number limits is a number too, and is refused for its length (below);
- a record with a key twice: `duplicate-key`;
  <!-- rule: format.values.bytes-strings-utf8 -->
- a string or key with an unpaired surrogate, which has no UTF-8 form (§4), or, in a binding whose strings are bytes, one that isn't valid UTF-8; or something that is no haus value at all (an object of another type where a value or a number is expected): `cannot-encode`;
  <!-- rule: format.values.limits-when-built -->
- anything beyond the limits of §7, with the limit's code: a number beyond the number limits, `number-too-long` or `exponent-too-large`; a container nested deeper than the depth limit, counted as §7.3 counts values built in code, `nesting-too-deep`;
  <!-- rule: format.values.length-limit -->
- any value whose length, counted as §7.2 counts it, is over the text limit, a number and a tag without a payload included: `text-too-long`.

<!-- rule: format.values.number-limits-written -->
The number limits are measured on the literal as it is written, the normalized form (§2), not on the text the number was built from (parsers and decoders measure the literal as they read it, §7): 600 digits written with a `_` between each two are more than 1000 characters and a number within the limit, while `0x` followed by 840 `f`s is `number-too-long`, its decimal form having more than 1000 digits.
<!-- rule: format.values.hex-refused-early -->
A hex or binary literal whose decimal form is certain to be over the limit is refused by its number of digits, before it is converted (§7.1). *h* hex digits after leading zeros stand for at least 16<sup>*h*−1</sup>, *b* binary digits for at least 2<sup>*b*−1</sup>. With the default limits that is certain from 832 hex digits, or 3,323 binary ones, on; a shorter one is converted, and then measured. A number that breaks both limits, and any value with several mistakes, may fail with any of their codes (§17).

Parsing and the JSON readers build values that are valid and within their limits as they read them, and need not check them again; encoding with a schema (§15) checks the value it builds as the constructors do, with the encoder's limits.

<!-- rule: format.values.writers-total -->
**Writers apply no limits** to the values they are given. A value that exists is within the limits it was built with (§7), so a writer of values writes it whole and can't fail, except that pretty limits the text it writes ("Sizes" above); which readers read the text back is §7.2, "Reading back". A value parsed with larger limits is written as it is, and only readers with such limits read it (§7.4). Writers work within the binding's supported depth, as its parser does (§7): no value that exists is deeper.
<!-- rule: format.values.stream-place -->
An error writing the i-th value of a stream (a writer of several values, such as a file or JSON Lines, §16) is at `$[i]`, counted from 0, also when the stream has one value (`$[0]`); an error writing one value is at `$`. The safety net below and the text limit of pretty are the only such errors.

<!-- rule: format.values.immutable -->
**Values don't change.** A value is never changed after it is built. A binding makes its value type immutable where its language can enforce that, and otherwise documents its values as read-only: changing a value after it is built, or making one without the constructors (a cast, a reflective write), is a programming error.
<!-- rule: format.values.changed-after-built -->
Where the language can't keep code from changing a value (an array or list inside it changed in place), a changed value MUST NOT make a writer, the canonical form, hashing, equality or order hang, overflow the stack or break memory safety. What they give for it is otherwise undefined. They SHOULD stop with `value-changed` when they notice the change, such as a container that contains itself; the message says that the value was changed after it was built. A value used as it was built never gives this error.

**Plain-data values.** A binding whose value type is plain data, which any code can build without the constructors (such as a Zig tagged union), has no recorded length to compare: a value made without the constructors looks like a changed one. Its constructors check and record as above, and its writers, canonical form, hash, equality and order check every value they are given again, as the safety net, with the constructors' codes (`invalid-number`, `invalid-tag`, `duplicate-key`, `cannot-encode`) and limits: the writers every limit of §7 that a value built in code meets, the canonical form, hash, equality and order the length only, and no depth limit (§12). The length they allow is 8 times the text limit they are given, since a parsed value can be written that much longer than its text (§7.2). So a value that contains itself is `text-too-long`, and such a binding never reports `value-changed`. On a value built with its constructors, or read by its parser, these checks never fail, so for such values its writers can't fail either, as above. It documents that its values are plain data and that these functions check them.

<!-- rule: format.comments.refuse-pretty -->
<!-- rule: format.comments.refuse-in-place -->
**Comments and layouts.** Tools that cannot keep comments MUST refuse to format in the pretty layout rather than drop them. A tool that rewrites a file in place in the compact or minimised layout MUST refuse when the file has comments, unless the user asked to drop them; writing to standard output or another file needs no such check.

## 12. Canonical form, equality and hashing

<!-- rule: canonical.form.equal-iff-identical -->
The canonical form writes a value as one exact sequence of bytes, so that
two values are equal (§2) exactly when their canonical forms are identical.
It is for hashing, signing, deduplication, content addressing and comparing
values in tests; for people there are the layouts of §11.

<!-- rule: canonical.api.provided -->
<!-- rule: canonical.api.exact -->
Bindings SHOULD provide `canonical(value)`, `equals(a, b)`,
`hash(value)` and `hashAll(values)`, and MAY provide `compare(a, b)`. A binding that provides any of them MUST follow this section
exactly, so that every binding gives the same bytes and the same hash.

<!-- rule: canonical.api.values-only -->
They take values of the binding's value type, which holds haus values only (§11, "Values built in code"). What isn't one (a number whose text isn't a literal, such as `Number("01")`; a tag such as `lower`; a record with a key twice; a string with an unpaired surrogate, or that isn't UTF-8) is rejected when it is built, with the constructor's code (`invalid-number`, `invalid-tag`, `duplicate-key`, `cannot-encode`), and never reaches them. A number built from another spelling (`Number("1E+05")`) is the normalized number.
<!-- rule: canonical.api.total -->
They are total: they give a result for every value, and have no errors but the safety net of §11 (`value-changed`, for a value changed after it was built; in a binding whose values are plain data, the constructors' codes and `text-too-long`). Where the platform computes SHA-256 only asynchronously (such as Web Crypto in JavaScript), `hash` and `hashAll` give their result asynchronously, and it never fails. A language that reports running out of memory as an error of the call (such as Zig) reports it from them as from any other function.
<!-- rule: canonical.api.any-depth -->
They apply no limit. They work at any depth (§7): no depth limit or maximum applies to them, and a value longer than a reader's limits, or deeper than its depth limit, still has a canonical form. The length of a value is checked when it is built (§7.2), so they don't measure it either, except in a binding whose values are plain data, which does as its safety net (§11).
<!-- rule: canonical.api.error-place -->
`value-changed` is at `$`, the value given; for `equals` and `compare` at `$` too, and the message (informative) says which operand; for the i-th value given to `hashAll` at `$[i]`, also when there is one value (`$[0]`).

<!-- rule: canonical.form.text -->
The canonical form of a value is UTF-8 without a byte order mark, with no
comments, no whitespace outside strings, and no trailing comma or line break:

<!-- rule: canonical.form.number -->
<!-- rule: canonical.form.string -->
<!-- rule: canonical.form.bytes -->
<!-- rule: canonical.form.array -->
<!-- rule: canonical.record.sorted -->
<!-- rule: canonical.record.bare-keys -->
<!-- rule: canonical.form.variant -->
| Value | Canonical form |
|---|---|
| number | its normalized literal (§2), always in decimal: `255`, `19.90`, `-0`, `1e5`. Every value has a canonical form: an integer of any size is written with all its digits. |
| string | `"…"`, never a block string. These are escaped: `\"`, `\\`, line feed as `\n`, carriage return as `\r`, tab as `\t`, and every other raw control character (U+0000–U+001F, U+007F–U+009F) bidi control (U+202A–U+202E, U+2066–U+2069) and line or paragraph separator (U+2028, U+2029) as `\u{…}` with uppercase hex digits and no leading zeros (`\u{1B}`, `\u{0}`). Every other character is written as itself, in UTF-8. |
| bytes | `x"…"`: two lowercase hex digits per byte, nothing between them. |
| array | `[` the elements, separated by `,` `]`. |
| record | `{` the fields, separated by `,` `}`. Each field is `key:value`. Fields are sorted by their keys' code points, which is the order of their UTF-8 bytes (not of UTF-16 units, the default in languages such as JavaScript). A key is bare if it is an identifier (`[a-z_][A-Za-z0-9_]*`), and otherwise written as a string. |
| variant | the tag alone without arguments (`None`); `Tag{…}` when the only argument is a record; otherwise `Tag(` the arguments, separated by `,` `)`. |

```haus
Order { total: 19.90, id: 0xFF, "x-y": 1e+5, p: Point(1, 2) }
```

is, in canonical form:

```
Order{id:255,p:Point(1,2),total:19.90,"x-y":1e5}
```

<!-- rule: canonical.form.parses-back -->
The canonical form parses back to the same value.

<!-- rule: canonical.api.equals -->
- **Equality:** `equals(a, b)` is equality as in §2, defined by the canonical form: `a` and `b` are equal exactly when their canonical forms are identical.
  <!-- rule: canonical.api.compare -->
- **Order:** `compare(a, b)` orders values by the bytes of their canonical forms (UTF-8), shorter first when one is a prefix of the other. It is a total order consistent with equality, for sorting and for values as keys of ordered maps; it is not numeric order (`10` sorts before `9`).
  <!-- rule: canonical.api.trees-agree -->
- **Computing them.** Comparing canonical forms is one correct way to compute `equals` and `compare`. A binding MAY compute them on the two values instead (walking both, skipping pairs of parts it has already found equal, descending into the first pair that differs), and MUST then give the same answer as the canonical forms; the conformance suite (`equality/`) and the fuzzer compare the two.
  <!-- rule: canonical.hash.sha256 -->
- **Hashing:** `hash(value)` is the SHA-256 digest of the canonical form, written as 64 lowercase hex digits.
  <!-- rule: canonical.hash-all.joined -->
- **Files:** `hashAll(values)` hashes a list of values, such as a whole file (§1): the SHA-256 digest of their canonical forms joined by `,`, with nothing else between them and no trailing comma, as 64 lowercase hex digits. `1, "a", Order { id: 0xFF },` is hashed as `1,"a",Order{id:255}`.
  <!-- rule: canonical.hash-all.single -->
  - A file with one value hashes like the value: `hashAll([v])` is `hash(v)`. `v` and `v,` are the same file, so they have the same hash.
    <!-- rule: canonical.hash-all.empty -->
  - The empty file hashes to the digest of the empty text.
    <!-- rule: canonical.hash-all.order -->
  - The joined text is a valid file and parses back to the same list, so two lists have the same text exactly when they have the same length and equal values in the same order. Order matters.

  <!-- rule: canonical.hash-all.provided -->
  Bindings that provide `hash` SHOULD provide `hashAll`. The items of a stream (§6) are hashed one by one with `hash`; the format defines no hash of a whole stream as it is read.
  <!-- rule: canonical.hash.values-not-text -->
- **What is hashed:** values, not their text. Layout, comments, key order and the different spellings of the same value (`0xFF` and `255`, `"\u{41}"` and `"A"`, `Tag({ … })` and `Tag { … }`) don't change the hash. What §2 tells apart does: `1.0` and `1`, a missing field and `None`, NFC and NFD strings. Hash the values a parser or encoder gives, not native values after decoding, which may have lost such differences (for example, a JavaScript `number` can't tell `1.0` from `1`).
  <!-- rule: canonical.hash.stable -->
- **Stability:** this is version 1 of the canonical form and of `hash`. It will not change: a change would change every stored hash. Another hash algorithm or form, if one is ever added, gets its own name.

## 13. Prelude, standard modules and schema packages

Types come from three tiers:

<!-- rule: prelude.prelude.supported -->
<!-- rule: prelude.std.supported -->
<!-- rule: prelude.packages.codecs-optional -->
| Tier | Contents | Rules about values | Bindings |
|---|---|---|---|
| **Prelude** ([`prelude.schema.haus`](prelude.schema.haus)) | the data model: `Bool`, `Maybe`, `Result`, `String`, `Bytes`, `Array a`, `Map v`, records, `Stream a` (only as the whole type of a definition, §14), `Int`, `Int8`…`UInt64`, `Float32`, `Float64`, `Decimal`, `Any`, `Secret a` | built in (ranges of `Int8`…) | MUST support |
| **Standard modules** ([`std/`](std)) | [`std/time`](std/time.schema.haus) and [`std/uuid`](std/uuid.schema.haus) | rules in the rule language, in the modules' schemas ([`rules.md`](rules.md)) | MUST support |
| **Schema packages** (§13.3) | the official extensions ([`../extensions`](../extensions)): `@haus-fmt/money`, `@haus-fmt/geo`, `@haus-fmt/net`; packages of any other organisation | rules in the rule language, in the package's schema ([`rules.md`](rules.md)), which every schema binding checks | MAY offer codecs |

The official extensions are schema packages like any other, under the scope `@haus-fmt/`, which is reserved for them (§13.3).

<!-- rule: prelude.scope.import -->
The prelude is always in scope. Everything else is imported:

```
import std/time (Date, Instant)     // a standard module
import @haus-fmt/money (Money)      // a schema package
import @haus-fmt/money@1 (Money)    // the same, asserting major version 1
import ./common (Address)           // a schema file next to this one (./common.schema.haus)
```

A domain goes in a module even when it is built in: the prelude reserves its names (§14), and `Time` or `Duration` are names schemas want for their own types.

### 13.1 Rules about values

<!-- rule: prelude.rules.language -->
**Rules about values are written in the rule language.** The rules of built-in types (the range of `UInt8`, the digits of a `Decimal`) are fixed by this specification. Every other rule about values is written in the rule language ([`rules.md`](rules.md)), beside its type's definition, in any schema file: a standard module, a package's `schema.haus`, or an application's own files. Every rule runs in linear time (§7.1) and means the same in every implementation. Where a rule stands decides who it speaks for: a rule in a standard module or a package defines a type for everyone who imports it and meets the four requirements below; a rule in an application's own schema is that application's decision and may state a preference ([`rules.md`](rules.md) §2.1). A package's rules are part of its schema, and every schema binding checks them, always, with no codec needed ([`packages.md`](packages.md) §6).

<!-- rule: prelude.rules.line -->
**The line.** A rule about values in the prelude, a standard module or a package decides what a value is, never whether an application accepts it: haus decides what a value is; the application decides whether it accepts it. The test: if two services disagreed about a check, would they disagree about what the data is (a rule for haus, which meets the four requirements below), or only about whether it is acceptable (the application's)? Bounds and relations that are a choice (at most 9 passengers, a booking's end after its start), patterns, lists of allowed values, and checks against the clock, a database or a locale are the application's, which checks them after decoding, in a codec (§13.4), or, where the rule language can say it, in a rule of its own schema ([`rules.md`](rules.md) §2.1), never with attributes (§14).

<!-- rule: prelude.rules.admission -->
**What a rule about values is.** Every rule about values of the prelude, a standard module or a package meets four requirements:

1. **It defines the type.** Without it, the text is no value of the type: no such date (`2026-02-30`), no such `Int8` (`300`), no such point on earth (a latitude of 91). It rests on the published definition of the thing, not on a host type (those differ between languages), and not on a subset someone prefers (UUIDs of version 7 only).
2. **It needs only the one value.** No other field, clock, database, locale or registry lookup. Relations inside the one value count: a `BBox`'s south edge is not north of its north edge.
3. **It is specified exactly.** This specification defines the rules of built-in types; any other rule is its text in the rule language ([`rules.md`](rules.md)), with examples that test it. It runs in linear time and gives the same result in every binding.
4. **One spelling per value where possible.** A rule never changes equality, the canonical form or the hash (below), so two spellings of one value that it accepts stay two haus values. Its grammar leaves one spelling per value, with the exceptions it lists, as std/time's rules do.

A check that has several legitimate definitions (which codes are currencies: ISO 4217, a shop's own list, crypto currencies) is a type per definition, each with its own rule (in a package of its own, or beside the others in one package under a name of its own), and the application picks one by the type it imports. A check that is a preference (at most 9 passengers, UUIDs of version 7 only, email addresses of one domain) is the application's. Which tier a type's rule belongs to is §13.2's question.

There are two conformance classes:

<!-- rule: prelude.parser.no-value-rules -->
- A **parser** reads the syntax (§1–§8). It knows no types: `Date("2026-02-30")` and `Int8`-sized numbers are just a tag with a string and a number. A parser MUST NOT apply rules about values.
  <!-- rule: prelude.binding.checks-rules -->
  <!-- rule: prelude.binding.host-types -->
- A **schema binding** decodes values with a schema. It MUST support the prelude and every standard module completely, and MUST check their rules and the rules of every schema it loads, a package's included: `Int8(300)` and `Date("2026-02-30")` are errors. Applications MAY choose other host types for standard types (§13.4), but never change what is valid.

<!-- rule: prelude.rules.equality-unchanged -->
Rules about values never change haus equality (§2), the canonical form or the hash (§12): those compare values as written. Two strings a standard type considers the same time (`.250` and `.25`, or the offsets `Z` and `+00:00`) are different haus values, as `19.90` and `19.9` are different numbers that a `Float64` decodes alike.

### 13.2 Standard modules

<!-- rule: prelude.std.versioned-with-spec -->
<!-- rule: prelude.std.import-no-version -->
Standard modules ship with this specification and are versioned with it. A module only gains types; its rules never change (§10), so imports of standard modules carry no version.

<!-- rule: prelude.std.time-rule -->
- [`std/time`](std/time.schema.haus): `Date`, `Time`, `DateTime`, `Instant`, `ZonedDateTime`, `Duration`, `YearMonth`, `TimeZone`, the model of date libraries such as JavaScript's Temporal and java.time. Values are a tag around a string; the strings a schema binding accepts are defined by each type's rule, written in the rule language in the module's schema, a strict subset of RFC 3339, RFC 9557 and ISO 8601 ([`std/time.md`](std/time.md) gives the reasons). Nothing in it depends on a registry: zone names are checked for their syntax, never looked up.

<!-- rule: prelude.std.uuid -->
- [`std/uuid`](std/uuid.schema.haus): `Uuid`, a tag around a string. Its rule, in the rule language: RFC 9562's text form in lowercase only, 8-4-4-4-12 hex digits (one spelling per value; RFC 9562 asks for lowercase output); the version and variant are not checked, so new UUID versions never change it; the nil and max UUIDs are valid.

<!-- rule: prelude.std.admission -->
**When a type goes into a standard module.** The type's rule meets the four requirements of §13.1 with one definition that everyone shares, needs no lookup, and the type is universal; and the definition is stable enough to be **versioned with this specification**: an unversioned standard module (`std/time`, `std/uuid`) only gains types, and its existing types' rules never change. If an external standard ever changes incompatibly, a future minor version MAY introduce a versioned standard module (such as `std/time@2`, with distinct type ids like `std/time@2#Instant`) rather than requiring a breaking major version of haus. A package is versioned on its own and can change a rule with a major version. Both are checked by every schema binding, and both can have codecs (§13.4); host types are not a criterion. Time and UUIDs pass. Which codes are currencies has several legitimate definitions, so money is the package `@haus-fmt/money`, and `Decimal` already keeps amounts exact. Coordinates have one definition but are not universal: `@haus-fmt/geo`.

When in doubt, a type is a package. Data never names where a type comes from, so data stays valid when a package's type later moves into a standard module, and a schema changes an import line. Code is not as free: a type's id names its package or module (`@haus-fmt/money@1#Money`, `std/time#Instant`, §13.3), and bindings select codecs and generate code by id (§13.4), so moving a type breaks the codec registrations and generated code of applications that use it. Nothing can leave a standard module after 1.0.

### 13.3 Schema packages

A **schema package** is a directory with two files: a manifest, `package.haus`, and the package's one schema file, `schema.haus`, next to it:

```
{ name: "@haus-fmt/money", version: "1.2.0" }
```

<!-- rule: packages.name.rules -->
<!-- rule: packages.name.max-length -->
<!-- rule: packages.name.reserved-scope -->
- `name` is `@organisation/name`, in lowercase: each part starts with a letter or digit, has only `a`–`z`, `0`–`9`, `-`, `.` and `_`, and doesn't end in `.` (Windows drops it), and the whole name has at most 214 characters. `@haus-fmt/` is reserved for the official extensions maintained with haus: a name that starts with `@haus-fmt/` and is not the name of an official package built into the binding ([`packages.md`](packages.md) §3) breaks this rule, as an uppercase name does.
  <!-- rule: packages.version.semver -->
- `version` is a version of Semantic Versioning 2.0.0, a text `MAJOR.MINOR.PATCH`, then optionally `-` and a pre-release, then optionally `+` and a build. `MAJOR`, `MINOR` and `PATCH` are `0` or a digit 1–9 followed by digits. A pre-release and a build are one or more identifiers separated by `.`, each of one or more of `0`–`9`, `A`–`Z`, `a`–`z` and `-`; an identifier of a pre-release that has only digits has no leading zero. All characters are ASCII, and nothing stands before or after. So `1.0.0`, `0.3.0-rc.1+build.7` and `1.0.0+007` are versions, and `1.0`, `v1.0.0`, `01.0.0`, `1.0.0-01` and `1.0.0+` are not. The major version that an import names (`@org/name@N`) is the text before the first `.`. What each part promises is under "Versions" below.
- A manifest is at most 64 KiB ("Files and limits" below). Its other fields belong to the package layer ([`packages.md`](packages.md) §4).
  <!-- rule: packages.schema.imports-packages-only -->
- `schema.haus` is an ordinary schema file, which may also give its types rules in the rule language (§14, [`rules.md`](rules.md)). It imports standard modules and other packages, never files. Packages change no syntax: `Money(19.99, EUR)` is valid haus with or without `@haus-fmt/money`.
  <!-- rule: packages.layout.other-files-unread -->
- The directory may hold other files, such as documentation and the files of a package manager. No build reads them.

Which package an import reaches, and from where (the official packages built in, packages given as values or read from directories given explicitly, never searched for, never global locations or the network), is the package layer: [`packages.md`](packages.md) §2–§4. This section says what holds for every package, however it was found.

<!-- rule: packages.relative.extension-added -->
<!-- rule: packages.relative.leading-dotdot -->
<!-- rule: packages.relative.exact-spelling -->
<!-- rule: packages.relative.no-links -->
<!-- rule: packages.resolution.at-build -->
**Resolution.** Relative imports read a file of the importing file's directory, of a directory below it, or of one above it inside the root (below): `import ./common` is `common.schema.haus` (the extension is always added). A path goes up first, then down: `..` names appear only at its start (`../../shared/money`), and every other name starts with a letter, digit, `_` or `-` and doesn't end in `.` (grammar.ebnf, `path`), so a path has no `.` name, no `..` after a name, no empty name (`a//b`), no name that ends in a dot (`./a.`) and no `/` at its end, and `./` or `../` alone is no path; any of them is `schema-syntax`. The `..` names go up from the importing file's real directory (the directory of its real path, which has no links), and the other names go down from there, one at a time: each name of the path, every directory name and the file name, MUST be an entry its directory lists with that exact spelling, also on file systems that ignore case or Unicode normalization, and MUST NOT be a symbolic link, which is checked without following it (as `lstat` does). A link anywhere in the path is `import-not-found`: the message says that the name is a link, not where it points, and nothing behind the link is ever looked at. So a relative import reaches its file only by the names it spells: the file's path is the importer's real directory with those names, the same on the text as on the file system, and its last name ends in `.schema.haus`. Packages are found when a schema is built, never while data is parsed. A schema pins no exact version or content hash: the build uses the package it is given ([`packages.md`](packages.md) §2).

<!-- rule: packages.relative.check-order -->
The checks of a relative import are made in one order, and the first that fails gives the error: its syntax (grammar `path`, `schema-syntax`); `..` names that go above the root (`import-outside-root`, "The root" below); the walk down its names (each listed with that spelling, none a link: `import-not-found`); a target in a package's directory (`package-path`, "Imports" below); for a file the build hasn't read yet, the number of schema files (`too-many-files`, "Files and limits" below), before the file is opened; then opening the file ("Files read" below: a regular file, else `import-not-found`; within its own limit, else `file-too-large`; within that of all the build's files together, else `too-many-files`).

<!-- rule: packages.root.default -->
<!-- rule: packages.root.option -->
<!-- rule: packages.root.inside -->
<!-- rule: packages.root.checked-first -->
**The root.** A build has a root directory: by default, the directory of the real path of the schema file it starts from (the entry file). A build MAY take a `root` option naming a directory that contains the entry file, to widen it, such as a repository whose schemas share files across folders; one that doesn't contain the entry file is `import-outside-root`, at no place. A relative `root` option is resolved against the entry file's real directory (`root: ".."` is the directory above it), whatever the working directory. The entry file and the `root` option are resolved to real paths once, when the build starts, and may be reached through links; nothing a relative import names is. A relative import MUST NOT reach a file outside the root. As its path has no links, this is checked on its text: an import whose `..` names go above the root is `import-outside-root`, at the import, rejected before anything is looked at, so its message says nothing about what is there. Packages are not bound by the root: they are found where the package layer says ([`packages.md`](packages.md) §2).
<!-- rule: packages.root.relative-messages -->
Messages about files SHOULD show their paths relative to the root (`../vendor/x` for a package outside it), not absolute paths, which name users and directories that build logs shouldn't show. Before a build has a root (the packages given explicitly, by their directory or in a folder, are read first), messages SHOULD show paths relative to the parent of the directory given (`schemas/broken` in the folder `schemas`), never absolute ones.
<!-- rule: packages.root.import-in-messages -->
A message about a relative import itself (its file not found, outside the root, in a package's directory or too large) shows the import as written, followed by the path it resolves to from the root (`./billing/order` and `billing/order.schema.haus`), both escaped and at up to 256 characters each (§9, item 2); for an import above the root, that path is computed on the text and starts with `..` (`../elsewhere/s.schema.haus`), and nothing is looked at. A relative import in a package's schema (`package-path`) has no path from the root: its message shows the package's name and the import as written. A binding whose messages have a fixed size (a C ABI's message buffer) MAY end a message that doesn't fit with `…` at that size, and documents the size.

<!-- rule: packages.files.exact-names -->
<!-- rule: packages.files.unlistable -->
**Spelling.** The names a build looks up itself are spelled exactly too: `package.haus` and `schema.haus` match only an entry their directory lists with that spelling, so that a directory given to the build is a package, or isn't, on every file system alike (`Package.haus` makes no package). A package whose directory lists no `schema.haus` so spelled (only `Schema.haus`, say) has no schema: an import of it is `import-not-found`. One that is listed but is a symbolic link or not a regular file is `package-path` ("Files read" below). A directory that can't be listed can't show how a name is spelled: the name is not found there (an error, never a pass).

<!-- rule: packages.files.regular-only -->
<!-- rule: packages.files.open-checked -->
**Files read.** Every file a build reads (the entry file, the files of relative imports, and the `package.haus` and `schema.haus` of a package read from a directory) MUST be a regular file. A build opens each by its real path or in a real directory, without following a link at its last name and without blocking (a FIFO or a device must not hang the build), checks on the opened file that it is a regular file, and reads from that file, so that the file checked is the file read. A file of a relative import or the entry file that isn't a regular file is `import-not-found`; one of a package's files is `package-path` (below).
<!-- rule: packages.files.walk-by-handle -->
The walk down a relative import's names is made on handles too: a binding SHOULD open each directory of the path in the one before it (the first in the importing file's real directory), without following a link, and open the file in the last one, so that a directory swapped for a link after it was checked is never followed. A binding whose platform can't open in a directory SHOULD instead verify, after it opens the file, that the file opened is the one whose path it checked: its real path, asked of the open handle, is that path, inside the root. A binding that can do neither documents the race that is left.

How to do this with the system calls of each platform is in [`implementing.md`](implementing.md), which requires nothing.

<!-- rule: packages.files.regular-not-links -->
<!-- rule: packages.files.no-follow -->
<!-- rule: packages.files.read-once -->
**Files and limits.** A package's `package.haus` and `schema.haus` MUST be regular files, not symbolic links (the package's directory may be one). Implementations open them without following links, check the type and the size on the opened file, and read from it, so that the file checked is the file read ("Files read", above). Each file is read at most once for a schema, by its real path: every use sees the same bytes. That holds for a package's files too, when its directory is given to the build twice, or under two names: it is one package, read once.
<!-- rule: packages.files.resolved-once -->
A build resolves each name in a directory once, and lists each directory once, however many imports name them: the work of its imports is in proportion to the text of the files it reads and the entries of the directories it lists.

These limits MUST be enforced by default and MAY be raised by the user. They are checked before the work they guard: a build stops at the file, the entry or the byte over the limit, and doesn't first read the rest:

<!-- rule: packages.limits.manifest -->
<!-- rule: packages.limits.file-size -->
<!-- rule: packages.limits.schema-files -->
<!-- rule: packages.limits.total-bytes -->
<!-- rule: packages.limits.directory-entries -->
| Limit | Default | Error |
|---|---|---|
| manifest | 64 KiB | `package-manifest` |
| schema file | 1 MiB | `file-too-large` |
| schema files in one schema, the root included (manifests don't count) | 256 | `too-many-files` |
| all the texts of one build together: schema files and manifests, read from files or given as values (not those built into the binding) | 16 MiB | `too-many-files` |
| entries of all directories that a build lists to check how names are spelled, together (a folder of packages has a limit of its own, [`packages.md`](packages.md) §2) | 1,048,576 | `too-many-files` |

<!-- rule: packages.limits.text-in-code -->
Schema text given in code has the limit of a schema file: every function that takes one refuses more than 1 MiB of UTF-8 with `file-too-large`, before it is parsed, and no option raises it.

What the schema in these files may cost to load is a limit of its own (`schema-too-large`, §14), and so is the number of warnings about it (§14). Every other loop of a build over something a file holds (its imports, its definitions) is bounded by the length of the file.

How packages are published and distributed (there is no haus registry) is [`packages.md`](packages.md) §5.

<!-- rule: packages.identity.ids -->
<!-- rule: packages.identity.real-path -->
<!-- rule: packages.identity.major-as-text -->
**Identity.** Every named type has an id: `@haus-fmt/money@1#Money` is the type `Money` of the package `@haus-fmt/money`, major version 1. Types of the prelude and the standard modules have the ids `prelude#Decimal` and `std/time#Instant`. Files outside a package (the entry file and the files of relative imports) have an id made from their path (below); two imports reach the same such file when its real path is the same.
<!-- rule: packages.identity.file-prefix -->
The id of a type in a file outside a package is `./`, the file's path from the root without `.schema.haus` at its end (its names separated by `/`, spelled as its directories list them), then `#` and the type's name, in every binding: `./order#Order` for `order.schema.haus` at the root, `./billing/order#Order` for `billing/order.schema.haus`, `./std/uuid#Uuid` for `std/uuid.schema.haus`. An entry file whose name doesn't end in `.schema.haus` (`app.haus`, or a `schema.haus` with no `package.haus` beside it) keeps its whole name: `./app.haus#Root`, `./x/schema.haus#Root`. So an entry file `order` and a file `order.schema.haus` beside it would have the same id. An import that reaches a file with the entry file's id is an import of the entry file itself, whatever the files' names: `import-cycle` ("Imports" below).
<!-- rule: packages.identity.entry-names -->
The names on the entry file's path from the root (its directories and its own name) are path names as an import spells them (grammar.ebnf, `path_name`: `[A-Za-z0-9_-]`, then `[A-Za-z0-9_.-]`, the last one no `.`), so every id has this one form: a name with a space, `#`, a character outside ASCII or bytes that aren't UTF-8 (`My Schema.schema.haus`) is `import-not-found`, the message naming it (escaped, §9 item 2), before the file is read; it is checked after the root option (a root that doesn't contain the entry is `import-outside-root` first) and for every entry file, a package's `schema.haus` too. A type's name follows the id's only `#`.
<!-- rule: packages.identity.text-schema -->
A schema compiled from text that has no file name (a string given in code) has the id `./schema`, as a file `schema.schema.haus` at the root would: its types are `./schema#Root`, `./schema#Order`.
<!-- rule: packages.identity.entry-package -->
A package's `schema.haus` given as the entry file (a file so named whose directory lists `package.haus`, "Spelling" above) is that package's schema, as when it is imported: its manifest is read and checked, its types have the package's ids (`@acme/orders@1#Order`), it imports no files (a relative import in it is `package-path`, "Imports" below), and the package is one of the schema's packages, so a package given to the build with its name is the same package or a second one (`duplicate-package`). How it stands beside the other packages given to the build is the package layer ([`packages.md`](packages.md) §2). Messages name it by its directory's path from the root's parent (`orders` with the default root, `proj/vendor/orders` with the root option `proj`).
<!-- rule: packages.identity.files-not-packages -->
So a file's id never has the form of a package's id, `@org/name@N` (§13.3, grammar `package_module`), nor that of a standard module's or the prelude's, whatever the file and its project are called, and a codec selected for their types never applies to a file's: a file `std/uuid.schema.haus` imported as `./std/uuid` defines `./std/uuid#Uuid`, never `std/uuid#Uuid`, and a codec for the standard `Uuid` doesn't run on it. Major versions are compared as text (`@18446744073709551616` is a valid major that no package has). Codecs (§13.4) and tools refer to types by their id. Every id is the same in every binding: a package's, the prelude's, a standard module's and a file's.

<!-- rule: packages.imports.no-reexport -->
**Imports.** `import M (A, B)` makes the types `A` and `B` defined in `M` available under their names; a file can't re-export types it imports. Implementations MUST reject:

<!-- rule: packages.imports.reject-not-found -->
- a module that can't be found, or a type it doesn't define;
  <!-- rule: packages.imports.reject-duplicate-name -->
- a name imported twice, or imported and also defined;
  <!-- rule: packages.imports.reject-two-packages -->
- two different packages with the same name in one schema, such as `@acme/ids` 3.1.0 and 3.2.0 found in different places, two major versions of it (`@acme/ids@2` and `@acme/ids@3`), or two packages that both call themselves `@acme/ids`. Copies whose `package.haus` and `schema.haus` are byte for byte the same, and whose imports reach the same packages, are one package. The package layer checks this on every package given to a compile, imported or not ([`packages.md`](packages.md) §3);
  <!-- rule: packages.imports.reject-wrong-major -->
- `@org/name@N` when the package found has another major version, and a version that isn't a major version: `@1.1`, `@01`;
  <!-- rule: packages.imports.reject-bad-manifest -->
- a manifest that breaks the rules above (its `name`, its `version`, its size);
  <!-- rule: packages.imports.reject-relative-in-package -->
- a relative import in a package's `schema.haus` (a package imports other packages by name);
  <!-- rule: packages.imports.reject-relative-into-package -->
  <!-- rule: packages.imports.into-package-checked -->
- a relative import from a file outside a package to a file in a package's directory (import the package by name). The directories looked at are those from the imported file's directory up to the root, the root included, each a package's when it lists `package.haus` ("Spelling" above). A directory among them that can't be listed can't show whether it is a package's: the import is `import-not-found` (it can't be checked), and never passes as one outside a package;
  <!-- rule: packages.imports.reject-links -->
- a package's `package.haus` or `schema.haus` that is a symbolic link or not a regular file. Such a file is not read;
  <!-- rule: packages.imports.reject-non-schema-file -->
- a relative import with a symbolic link on its path, one that spells a name differently from its directory, or whose file isn't a regular file ("Resolution" and "Files read" above). Such a file is not read. The checks come in the order "Resolution" gives: `..` names above the root first (`import-outside-root`), then the walk down the names, then a target in a package's directory (the error above), then the file;
  <!-- rule: packages.imports.reject-cycles -->
- import cycles: a file that imports itself, directly or not, or a file with the entry file's id ("Identity" above).

<!-- rule: packages.imports.errors-at-import -->
Errors inside an imported file are reported at the import, with their place in that file. Such an error has two places, and an error has one line and column (§17), so they are carried this way: its line and column are those of the import in the file the build started from (for a file imported through others, the first import of the chain), and its message starts with each import of the chain, outermost first, as the module is written, with the place in the file it names: `./common (3:7): …` for an error at line 3, column 7 of `common.schema.haus`; `./a (5:9): ./b (3:7): …` for an error at 3:7 of `b.schema.haus`, which `a.schema.haus` imports at 5:9. The rest of the message, and the code, are the inner error's.

**Versions.** A package's version says what a change does to data:

<!-- rule: packages.versions.policy -->
| Version | Allowed changes | Guarantee |
|---|---|---|
| major | everything not listed below, for example: removing or renaming types, fields or tags; changing a field's type or a tag's payload; adding a required field (a `Maybe` field is required); making an optional field required or a required one optional; adding a field or tag to a closed type; making a type `closed` or open | none |
| minor | new types; new optional fields (`x?: T`) in open records; new tags in open variants; a rewrite of a rule that keeps its set of values and costs more ([`rules.md`](rules.md) §11) | see below |
| patch | comments, documentation and attributes (§14); a rule's messages, `by` and examples, and rewrites of a rule that keep its set of values and don't raise what it costs ([`rules.md`](rules.md) §11) | nothing changes |

A field or tag added to an open type is also added to every type that spreads it (§14). For a closed one, such as `type AppEvent = closed < ...UserEvent | Heartbeat >`, that is a major change.

A minor version guarantees, between any two versions of the same major:

<!-- rule: packages.versions.older-data-newer-reader -->
- **Older data, newer reader.** Data valid under the older version that uses only the fields and tags it lists stays valid under the newer one and decodes to the same value.
  <!-- rule: packages.versions.newer-data-older-reader -->
- **Newer data, older reader.** Data valid under the newer version stays valid under the older one, which ignores the new fields and decodes the new tags to unknown values (§15).

A minor version can raise what a schema that imports the package costs to load (§14). That can stop only a schema already close to the budget, and a package keeps far below it.

<!-- rule: packages.versions.unlisted-reserved -->
A field or tag that an open type doesn't list is reserved for later versions of its schema: writers SHOULD NOT use one, as a later minor version may give it a meaning or a type the data doesn't match. `{ id: 1, note: 5 }` is valid under an open `{ id: Int }`, and invalid once 1.1 adds `note?: String`.

<!-- rule: packages.imports.major-only -->
An import names at most a major version, `@N` without leading zeros. A minimum minor version (a package relying on a type, field or tag added in 1.2) goes in the package manager's dependency range on the library that carries the package ([`packages.md`](packages.md) §5), such as `^1.2` in npm or `>=1.2,<2` in Python.

A package's **rules**, definitions of its types, are written in its `schema.haus` in the rule language ([`rules.md`](rules.md)), and every schema binding checks them, always ([`packages.md`](packages.md) §6); a change to the set of values a rule accepts is a major version ([`rules.md`](rules.md) §11).

### 13.4 Codecs

<!-- rule: codecs.api.optional -->
A schema binding MAY let applications choose the host type of a named type without arguments: a **codec**, selected by the type's id.
<!-- rule: codecs.api.any-named-type -->
Every such type can have one: a type of the prelude (`prelude#Decimal`), of a standard module (`std/time#Instant`), of a package, or of the application's own files. A codec for `prelude#Decimal` applies to every `Decimal`, in the types of every package too. How codecs are set (one per id), and what a binding reports about a codec that matches no type (`unused-codec`), is the package layer: [`packages.md`](packages.md) §7.

A codec:

<!-- rule: codecs.rules.after-schema -->
<!-- rule: codecs.rules.rejected-code -->
<!-- rule: codecs.rules.inside-secret -->
- runs after the type's schema is checked, the type's rule included ([`rules.md`](rules.md) §9.1): it can reject more values, never fewer. A value the schema accepts and the codec rejects is the error `codec-rejected`, at the place of the codec's type (§15), with the type's id (`type`, §17), by which the codec was selected. A value the type's rule rejects is `rule-rejected` instead, never `codec-rejected`, and doesn't reach the codec. Inside a `Secret` either is `invalid-secret` at the secret, with nothing of the value and no type, as every error inside one (§15);
  <!-- rule: codecs.rules.cause -->
- rejects with a value of the application's own (an exception, an error value: what the language fails with), which the binding keeps and hands back with the `codec-rejected` error, as its `cause`; the error's message is derived from it. How the cause is typed and retrieved is each binding's idiom. It is a host value, so an error's JSON form (§17) has its message only;
  <!-- rule: codecs.rules.encode-rejected -->
- rejects, when encoding, a host value it can't write or doesn't accept, with `cannot-encode` at the place of the codec's type;
  <!-- rule: codecs.rules.round-trip -->
- encodes back to the type's values, so that decoding what it encoded gives the same result: decode, encode, decode is the same as decode;
  <!-- rule: codecs.rules.meaning-kept -->
- never changes what a value means: the same text means the same thing with and without it, the same instant or the same amount.

<!-- rule: codecs.host.default-keeps-value -->
<!-- rule: codecs.host.lossy-explicit -->
Host types differ in what they can hold, as `Decimal` does: for example, Python's `datetime` and .NET's `DateTime` can't hold the year `0000` of std/time, while JavaScript's Temporal, Go's `time.Time` and `java.time` can. A binding whose language lacks a type for the whole range keeps the value another way (the checked text, or a type of its own) by default, and offers the native type as a codec that rejects what it can't hold. A host type may keep less than the haus value: for example, a JavaScript `Date` keeps the instant but not the offset it was written with, and a decimal type may forget `-0` or exponent notation. Encoding through it then writes a value that means the same but is not equal (§2), with another canonical form and hash. A binding's default host types MUST keep the value, so that encoding what the defaults decoded always gives back an equal value, with the exceptions of §15 only. Constructors of those host types (for example `Decimal.make`, `Instant.make`, `Uuid.make`) accept exact haus spellings only and do not normalize (`"1E+05"` and `"0xFF"` are rejected as `Decimal` host values, whereas the AST value constructor of §11 normalizes number literals). A host type that keeps less is offered only as a choice the application makes explicitly (a codec, or a schema variant such as `InstantAsDate`), and its documentation MUST say what it drops. Hash and sign parsed values, not re-encoded ones (§12).

<!-- rule: codecs.apply.everywhere -->
<!-- rule: codecs.apply.unreachable -->
A codec applies wherever its type occurs: inside the types of imported packages too, and as the type a value is decoded with (decoding `CHF` as a `Currency` runs the codec for `Currency`). A spread (§14) copies fields or tags, not its type: with `type Person = closed { ...Base, name: String }`, a `Person` holds no `Base`, so the codec for `Base` doesn't run on it, while the codecs of the copied fields' types (`Instant` for `createdAt`) and of the copied cases' payloads do. Where a package's types are generated once, in its own library, the application's generated code generates again those of the package's types that contain the codec's type, directly or not, and uses the package's own types for the rest; a type contains the types of the fields and payloads it copies by a spread, not the type it spreads; it needs the schema files of the packages its packages import, transitively. A binding that can't apply a codec somewhere, such as a host value that has no place of its own for a record case's payload, MUST report an error (`codec-unreachable`) instead of decoding there with the default host type.

<!-- rule: codecs.apply.inside-out -->
When codecs apply at several places in one value (a codec for `Currency` inside one for `Money`), decoding runs them from the inside out: a part's codec runs before the codec of the value that holds it, and the first that rejects gives the error, at its own place (`$[1]` for the currency).
<!-- rule: codecs.apply.outer-input -->
What an outer codec receives for a part that has a codec of its own (the part's host value, or the value the schema decoded) is the binding's choice, which it documents.
<!-- rule: codecs.apply.rules-on-schema-values -->
A rule is checked on the values the shape decoded, whatever the inner codecs made of them ([`rules.md`](rules.md) §2.3), so no codec can make a value pass a rule, nor fail one: a `BBox` of `@haus-fmt/geo` whose corners the rule accepts is accepted also when the application's codec for `LatLng` makes its host value `{ lat, lng }`.

Codecs are part of the application, not of the schema. Two applications reading the same file with different codecs agree on what the file says, and may disagree only on what they accept. Codecs carry no rules: a type's rule is in its schema, and every schema binding checks it without a codec. A codec for a standard type changes the host type only (§13.1).

## 14. Schema files

<!-- rule: schema.lexical.as-data -->
<!-- rule: schema.keys.escapes -->
A schema file (`.schema.haus`, grammar in [`grammar.ebnf`](grammar.ebnf)) is a list of imports (§13), followed by type definitions and the definitions of the rule language ("Rules" below). The imports come first: an import after a definition is `schema-syntax`, at its `import`, so that people and tools see at the top of a file what it needs. It has the same comments, whitespace and quoted strings as data files (§4 and the grammar), with the same rules and error codes: a lone carriage return, a raw control or bidi character in a comment, invalid UTF-8, an unterminated string or comment, and a bad escape in a quoted field key are reported as in data (`lone-carriage-return`, `control-character`, `bidi-control`, `invalid-utf8`, `unterminated-string`, `unterminated-comment`, `invalid-escape`), and a quoted field key takes every escape a data string does.
<!-- rule: schema.lexical.version-directive -->
The version directive of §10 applies to schema files too (per-file schema and rule editions): a schema file starting with `#haus` (after an optional byte order mark) MUST report `version-directive`; a schema file starting with any other `#` is `schema-syntax`.

<!-- rule: schema.types.max-nesting -->
Type expressions nest at most 128 levels deep, a fixed limit: each parenthesized type, record `{ … }` and variant `< … >` is one level, and deeper nesting is `type-too-deep`.
<!-- rule: schema.types.secret-nesting -->
A `Secret` directly around another, written so or through names and instances (`type A = Secret B`, `type B = Secret String`), nests at most 4 levels (four `Secret`s around a type load, a fifth doesn't), else `type-too-deep`. Such a level takes no character of the data (§9.9), so it is work and memory that the sender doesn't pay for, and combining generic types needs only 2 (`type Credential a = { value: Secret a }` with `type ApiKey = Secret String`). A field, an element or a payload between two `Secret`s starts the count again. This is checked in the definitions without parameters and in the instances of the schema ("The compiled schema" below), not in a generic definition by itself.

<!-- rule: schema.open.default -->
<!-- rule: schema.open.closed -->
<!-- rule: schema.open.any-tags -->
**Open by default.** Records and variants are open: a reader ignores fields the schema doesn't list (they are not part of the decoded value) and decodes tags it doesn't list as an *unknown* value that keeps the raw data. Writers can add fields and tags without breaking older readers. `closed { … }` and `closed < … >` forbid anything not listed. `< >` is a variant with any tags.

<!-- rule: schema.check.closed-errors -->
<!-- rule: schema.check.open-hints -->
Tools that check a file against its schema (editors, `haus check`) MUST report what a closed type forbids as an error, and SHOULD mark fields and tags an open type doesn't list as a hint ("not in the schema"), without failing the check.
<!-- rule: schema.check.no-hints-in-secret -->
Inside a `Secret` (§15) they report no hints: no `unlisted-field`, `unlisted-tag` or `deprecated` at a place inside the secret, as an error inside one is reported at the secret itself. A path into a secret could reveal it.

<!-- rule: schema.check.all-errors -->
**Every error.** Tools that check data against a schema (`haus check`, editors) SHOULD report every error of the data, not only the first, and MAY offer to stop at the first (`haus check --first`). A decoder (§15) MAY offer the same mode, beside its first error; one that does reports the same errors. Which errors are reported is fixed, so that every tool reports the same ones:

<!-- rule: schema.check.all-errors-parse-first -->
- Only after a successful parse: a document (a type that isn't a `Stream`) with a syntax or limit error has that one error, as when stopping at the first.
  <!-- rule: schema.check.all-errors-stream-items -->
  A `Stream` type (§15, "Streams") is checked item by item, as a stream decoder reads it: each item is parsed, then checked, before the next is read. A syntax or limit error ends the check, after the errors of the items before it. With `type Root = Stream String`, the text `1,⏎"ok",⏎"ok" "oops"` has two errors in this mode, `type-mismatch` at `$[0]` and `missing-comma` at line 3, column 6, and only the first when stopping at the first.
  <!-- rule: schema.check.all-errors-stream-utf8 -->
  Invalid UTF-8 is an error of the text after the last item before it, as a syntax error is (also between items, in whitespace or a comment): it is reported after the errors of the items before it, and ends the check. With `type Root = Stream String`, `1,⏎"ok",⏎"` followed by the byte FF and `"` has two errors, `type-mismatch` at `$[0]` and `invalid-utf8`. A document's invalid UTF-8 is its one error (§4).
  <!-- rule: schema.check.all-errors-once -->
- Each error once, at its place of §15 (`$.items[2].price`). Several errors can share a place: a record missing two fields has two `missing-field` errors, both at the record.
  <!-- rule: schema.check.all-errors-nothing-below -->
- Nothing below a value that failed at its own level: a value of another kind (an array where a record is expected), an unknown tag of a closed variant, a tag with another payload than its case takes, or a value its type rejects (a number out of range, a `Date` that doesn't exist) is one error, and what it holds is not looked at. A record checks every field: each missing one is `missing-field` at the record, each one a closed record doesn't list `unknown-field` at the field, and the others are checked. An array, a map and a stream check every element, and a positional payload every argument (`P("1", 2)` for `P Int String` has two errors, at `$[0]` and `$[1]`). A type with a rule (§15, "Rules") checks its shape and every part first; if any part fails, its rule does not run. When every part succeeds and the rule rejects the value, it reports at most one `rule-rejected` error at the value's place (of the first condition that fails, in the order of [`rules.md`](rules.md) §9.1), never one error per condition. A `Secret` with any error inside — whether a shape error, missing or unknown field, or a rule rejection — is a single `invalid-secret` error at the secret (§15), with no hints inside.
  <!-- rule: schema.check.all-errors-no-order -->
- No order: which errors are reported is specified, their order is not, and a tool may sort them by place for display. The error of a check that stops at the first is one of them.
  <!-- rule: schema.check.all-errors-cap -->
- A check stops after 200 errors, so that hostile input costs bounded work and output (§9), and SHOULD then say that it stopped; how it says so (an issue of its own, a count, a line of output) is the binding's, informative. Which 200 of more errors it reports isn't fixed. The cap is one for the whole check, a stream's every item together, and counts errors only, not hints. A library MAY take another cap as an option the application sets.

<!-- rule: schema.check.hints-both-modes -->
Hints (`unlisted-field`, `unlisted-tag`, `deprecated`) are never reported inside a `Secret`. Each mode reports the hints of the data it looked at: all of them when it reports every error, and those found before the error when it stops at the first.
<!-- rule: schema.check.hints-cap -->
Hints are capped as errors are, on their own: a check reports at most 200 hints, one cap for the whole check, goes on looking for errors, and SHOULD then say how many hints it left out (`4900 more hints not shown`). For those it only counts: it computes nothing else, no path and no suggestion (§9, item 2). The two caps are counted apart: hints never use up the cap of errors, nor errors that of hints.

<!-- rule: schema.check.shown-paths -->
<!-- rule: schema.check.shown-excerpt -->
**Showing issues.** A path in a message, in an issue of a check, or in a tool's text or JSON output has the form of §15 in which a long key is cut: a check reports up to 200 issues, and a long key around them all would be written out for each. Only the `path` of the one error that ends a decode or an encode has its keys whole (§17). A checker MAY also give its caller the place as a list of steps, whose keys are then the value's own, shared with it rather than copied. A tool that shows the source line of an issue shows a window of at most 80 characters of it around the issue's column, escaped the same way and marked with `…` where it is cut, never the whole line: one line can hold a whole file.

<!-- rule: schema.spread.copies -->
**Spreads.** `...Name` copies the tags of the named variant into a variant, or the fields of the named record into a record, at the place where it is written. Whether the result is open or closed is decided by its own `closed` alone, never by the type it copies from:

```
type UserEvent = < UserCreated { id: Int } | UserRenamed { id: Int, to: String } >
type AppEvent = closed < ...UserEvent | Heartbeat >   // exactly these three tags
type ServerEvent = < ...UserEvent >                   // the user events; other tags become Unknown

type Base = { id: Int, createdAt: Instant }
type Person = closed { ...Base, name: String }
```

<!-- rule: schema.spread.one-token -->
`...Name` is written as one token: no whitespace, line break or comment may come between `...` and the name. `... Name` and `.../*c*/Name` are `schema-syntax`, at the character after `...`.

<!-- rule: schema.spread.named-only -->
<!-- rule: schema.spread.row-parameter -->
Only a named type without parameters can be spread; to reuse a structure with a part left open, use a type parameter (`type Envelope e = { id: String, event: e }`). There are no row parameters: `...` and a lowercase word, whichever it is (`...r`, `...in`), is reserved and MUST be rejected (`row-parameter`).
<!-- rule: schema.spread.through-names -->
The name may stand for its record or variant through other names: an alias (`type C = B`) or an instance of a generic type (`type C = Page Int`, with `type Page a = { items: Array a }`) is spread as what it stands for, and the copied fields are read with the instance's arguments (`items: Array Int`). The prelude's types can't be spread, not even `Bool`, although the prelude writes it as a variant: `< ...Bool >` is `invalid-spread`. Nor can the types of the standard modules (§13.2): `< ...Date >` with `import std/time (Date)` is `invalid-spread` too. A spread copies fields or tags, not its type: a value of the type that spreads is no value of the type it copies from, so that type's rule ([`rules.md`](rules.md) §2.2) and codec (§13.4) don't apply to it, while the copied fields and payloads keep their types, with their rules and codecs.
<!-- rule: schema.spread.rule-dropped-warn -->
Losing a rule this way is easily overlooked: with `type Port = closed < Port Int >` and a rule that keeps it in 1..65535, `type Endpoint = closed < ...Port | Socket String >` accepts `Port(0)`. So an implementation that loads a schema MUST warn about a spread of a type that has a rule (`spread-drops-rule`), also through an alias of it. To keep the rule, use the type in a payload instead (`closed < Tcp Port | Socket String >`).

<!-- rule: schema.attributes.syntax -->
**Attributes.** An attribute gives tools information about a type, field or tag. It is written before it:

```
@deprecated("use Customer")
type Client = { id: Int, @deprecated("use email") mail?: String, email?: String }
type Shape = < Circle { r: Float64 } | @deprecated Square { side: Float64 } >
```

<!-- rule: schema.attributes.no-effect -->
Attributes are metadata: they never change which data a type accepts or what it decodes to (§15). There is one:

<!-- rule: schema.deprecated.form -->
<!-- rule: schema.deprecated.hint-data -->
<!-- rule: schema.deprecated.hint-schema -->
<!-- rule: schema.deprecated.codegen -->
<!-- rule: schema.deprecated.spread-keeps -->
- `@deprecated` or `@deprecated("why, and what to use instead")`: the type, field or tag will be removed in a later major version of its package (§13.3). Tools that check data against a schema SHOULD mark a deprecated field or tag the data uses with a hint (not an error), at the field's value or the tagged value (`$.lines[0].count`), as `unlisted-field` is; tools SHOULD mark a schema's use of a deprecated type, a spread of it (`...OldEvent`) included, once where it is written; code generators SHOULD emit the language's own marker, such as `#[deprecated]` in Rust or `@deprecated` in JSDoc. A field or tag copied by a spread keeps its attributes.
  <!-- rule: schema.deprecated.text -->
  The advice is a text as a rule's `by` and `otherwise` are ([`rules.md`](rules.md) §4.1), and messages show it whole: after its escapes it has at most 512 characters, and no control character, no bidirectional control, and neither U+2028 nor U+2029, and it holds at least one character other than a space (`@deprecated` alone gives no advice); else `attribute-arguments`.

<!-- rule: schema.attributes.admission -->
An attribute is added to this list only if it passes three tests: it doesn't change which data is valid or what it decodes to; tools act on it the same way in every language (text for people belongs in comments); and most target languages have a counterpart for it. Rules about values (`@min`, `@pattern`, `@default`) never pass the first test (§9.10): they belong to a type's definition or to the application (§13.1).

<!-- rule: schema.attributes.unknown-accepted -->
<!-- rule: schema.attributes.unknown-warn -->
<!-- rule: schema.attributes.none-of-own -->
Tools MUST accept an attribute this version doesn't define, MUST NOT give it a meaning, and SHOULD warn about it, so that a schema using an attribute of a later version still works with older tools. Implementations MUST NOT define attributes of their own, and authors of schemas MUST NOT make any up: every name not listed here is reserved for later versions, which may reject arguments, places or repetitions they accept today (§10). An attribute's arguments are haus values, each parsed as a value of its own with the default limits of §7: its nesting is counted from the value, and the attribute's parentheses are no level.

<!-- rule: schema.rules.where -->
<!-- rule: schema.rules.definitions -->
**Rules.** In any schema file, a type definition may end with a **rule** ([`rules.md`](rules.md)): `by` and the published definition it rests on, `where` clauses with the conditions on the type's values, and `ok` and `bad` examples. A rule stands only on a variant written directly as the type, without parameters, and changes nothing about the type's shape or its data:

```
type LatLng = closed < LatLng Float64 Float64 >
  by "WGS 84, degrees, latitude first"
  where LatLng(lat, lng):
    lat in -90..90    otherwise "the latitude is out of range",
    lng in -180..180  otherwise "the longitude is out of range"
  ok  LatLng(38.7223, -9.1393)
  bad LatLng(91, 0)
```

Such a file may also define, at its top level and before their use, character sets (`chars hex = digit | "a".."f"`), named patterns (`pattern date = …`, with conditions of their own) and functions (`fn leap(y) = …`) for its rules; they are local to the file and can't be imported. The rule language's words (`by`, `where`, `in`, …, [`rules.md`](rules.md) §3.1) and built-in character set names (`digit`, `upper`, `lower`, `alpha`, `alnum`) can't be type parameters. When a schema is loaded, its rules are checked as [`rules.md`](rules.md) §8 says (`rule-invalid`, `rule-too-large`).

<!-- rule: schema.recursion.no-value-warn -->
**Types without a value.** Recursion that passes the check of §9.9 can still leave a type that no finite value has: every value of `type A = { a: A }` would hold another one, without end. Decoding such a type is harmless (each level consumes a level of input, so it ends with a `missing-field` or at the depth limit) and always fails. An implementation that loads a schema SHOULD warn about it (`uninhabited-type`): a type gets the warning when it has no value and leads back to itself (looked at in the definitions without parameters and the instances of the schema, and reported once, at the definition). It leads back to itself when following references from its definition reaches it again: any reference counts, in an optional field or an array as in a required field. So with `type E = closed < ...N >`, `type N = < >` and `type A = { e: E, next?: A }`, `A` gets the warning, although it has no value because of `e`. `a?: A` or `a: Maybe A` is what was meant. An open variant always has values, those with other tags. A type that is empty without recursion (`closed < ...E >` with `type E = < >`, below) gets no warning: it may be empty on purpose. Only the shapes of the types are looked at, never their rules.

<!-- rule: schema.warnings.places -->
<!-- rule: schema.warnings.cap -->
A warning about a schema file is at what it is about (§8): a spread that drops a rule at the name after `...`, a type without a value at its definition, an unknown attribute at its `@`, a use of a deprecated type at the type's name (after `...` for a spread), a case without a schema-based JSON form (`no-json-form`, §16.3) at its tag. A case copied by a spread is warned about once, where it is defined. At most 200 warnings are reported for one schema, all its files together, and how many more there are SHOULD be said.
<!-- rule: schema.warnings.first-kept -->
The first 200 are kept: file by file, in the order in which the binding goes through the files, which is its own, and within a file in source order. So for a schema of one file every binding keeps the same ones. The rest are only counted: nothing else is computed for them (§9, item 2).

Implementations MUST reject:

<!-- rule: schema.reject.unknown-type -->
<!-- rule: schema.reject.wrong-arity -->
<!-- rule: schema.reject.duplicate-type -->
<!-- rule: schema.reject.redefine-prelude -->
- unknown types, types used with the wrong number of arguments, types defined twice, and redefinitions of prelude types;
  <!-- rule: schema.reject.parameters -->
- a type parameter declared twice in one definition or starting with `_` (`type P a a = …`, `invalid-parameter`), and a lowercase name in a definition that isn't one of its parameters (`type Box = { item: a }`, `unknown-parameter`);
  <!-- rule: schema.reject.duplicate-field -->
  <!-- rule: schema.reject.duplicate-tag -->
  <!-- rule: schema.reject.duplicate-via-spread -->
- duplicate fields in a record and duplicate tags in a variant, also those copied in by a spread;
  <!-- rule: schema.reject.closed-empty-variant -->
- `closed < >`, as written: a closed variant that holds only spreads is accepted even when they copy no tag (`closed < ...E >` with `type E = < >`), and accepts no tag;
  <!-- rule: schema.reject.invalid-spread -->
- a spread of something other than a named variant (in a variant) or a named record (in a record), of a type with parameters, of a `Stream`, or of a type of the prelude or a standard module;
  <!-- rule: schema.reject.spread-cycle -->
- a type that spreads itself, directly or through other types, however deep the spreads are written (`type A = < ...B >`, `type B = < ...A >`; `type P = { x: { ...R } }`, `type R = { y: { ...P } }`). The names a spread goes through count too: with `type S = Q`, `type Q = { x: < Y { ...S } > }` spreads itself. Naming a type without a spread doesn't count: `type A = { next?: B }` with `type B = { ...A, extra: Int }` is fine;
- `...r`: row parameters are not part of the language (`row-parameter`), nor is `_` as a type (`underscore-type`);
  <!-- rule: schema.reject.attribute-arguments -->
  <!-- rule: schema.reject.attribute-twice -->
- an attribute this version defines with arguments it doesn't take (`@deprecated(1)`, a `@deprecated` text of 513 characters), or twice on one type, field or tag (attributes it doesn't define are accepted as they are when they follow the grammar, §14 above, also twice, each with its own warning: `@since @since x: Int` loads; `@foo()`, with no value in the parentheses, is `attribute-arguments`);
- a space between an attribute's name and its `(` (`attribute-space`), and an attribute on a spread (`attribute-on-spread`);
  <!-- rule: schema.reject.unguarded-recursion -->
- recursion that doesn't pass through a record field, array element or variant payload (`type A = B`, `type B = A`), §9.9, in every type defined, used or not (`type Q a = Q a`). A value of a `Map` is a record's field: `type Tree = Map Tree` is guarded. `Secret a` is not a step of its own: `type A = Secret A` is unguarded. A type applied to arguments stands for its definition with the arguments in place of the parameters: with `type Box a = { v: a }`, `type A = Box A` is guarded, and with `type Id a = a`, `type A = Id A` is not;
  <!-- rule: schema.reject.growing-recursion -->
- generic types whose instances could grow without bound: an expanding edge on a cycle of the parameter graph, §9.10 (`growing-recursion`);
  <!-- rule: schema.reject.misplaced-stream -->
  <!-- rule: schema.reject.stream-arity-first -->
- `Stream a` anywhere but as the whole type of a definition, and references to such a definition. Its number of arguments is checked first: `type Q = Stream` and `{ e: Stream }` are the wrong number of arguments (`wrong-arity`), not a misplaced stream;
- a schema over the load budget (`schema-too-large`, "The load cost" below);
- the import errors of §13.3;
- the errors of rules ([`rules.md`](rules.md) §8.3).

### The compiled schema and its cost

A few lines of a schema can stand for a great deal: a spread copies fields, a generic type is made anew for each of its arguments, a function's body is written once and used in many rules. This section says what a schema stands for, so that what it costs to load is a number that every implementation computes alike, and one limit on that number bounds the work.

<!-- rule: schema.compiled.type-nodes -->
<!-- rule: schema.compiled.members-shared -->
<!-- rule: schema.compiled.instances -->
<!-- rule: schema.compiled.names-kept -->
**The compiled schema** is a graph:

- **Type nodes.** Each type expression, as it is written, is one node: a name, a parameter, an application (`Array Int` is two nodes, `Array …` and `Int`), a record, a variant. Parentheses are none.
- **Members.** A record node holds its fields and a variant node its cases, after its spreads. A spread copies the members of the type it names, one level deep: each copy refers to the type nodes of the field or the payload, which are never copied themselves.
- **Instances.** A generic definition applied to arguments is an *instance*. It has the type nodes and members of the definition again, with the arguments in place of the parameters. Two applications of one definition are the same instance when their arguments are the same: the same named type or prelude type, or the same definition or prelude type applied to the same arguments. A record or variant written as an argument is the same as another when it is the same place in the text, and the parameters that occur in it stand for the same arguments; it is never the same as one written alike elsewhere. So `type L a = < C a (L { y: Int }) | N >` has two instances for `L Int`: that one, and `L` of the record, which leads back to itself.
  <!-- rule: schema.compiled.instances-reached -->
  The instances of a schema are those reached from its definitions without parameters: the applications written in them, and those in the bodies of the instances reached. An application inside a generic definition counts only through the instances of that definition.
- **Names.** A definition keeps its identity also where its whole type is another name (`type UserId = String`), since a codec can be set for it (§13.4).
- **Rules.** The programs, patterns and character sets of [`rules.md`](rules.md) §7.

<!-- rule: schema.cost.entries -->
<!-- rule: schema.cost.files -->
**The load cost.** The compiled schema is counted in *entries*:

| Part | Entries |
|---|---|
| a type node of a definition | 1 |
| a member of a record or variant node, after its spreads | 1 |
| an instance | the type nodes and members of its definition, again |
| conditions, capture ranges, character sets and the nodes of patterns in rules | [`rules.md`](rules.md) §7.2, §7.3 |

A generic definition counts once by itself, used or not, and once more for each of its instances. So `type P = { x: Int, y: Int }` is 5 entries (the record, two members, two names), and `type Q = { ...P }` is 3 (the record and two members). The entries of every file of the schema count, each file once: the entry file, the files it imports, and the packages it reaches. The prelude and the standard modules don't count: every binding has them compiled, and a type that a later version adds to one must not make a schema cost more (§10). An application of one of their types is its own type nodes and no instance.

<!-- rule: schema.cost.limit -->
The **load cost** of a schema is 32 for each entry, plus `P × (P + R)` for each use of a pattern that counts `P` positions and `R` runs ([`rules.md`](rules.md) §7.3). It is at most 2²⁴ (16,777,216), a fixed limit, else the schema is `schema-too-large`. So a schema without patterns has room for 524,288 entries. With `type R0 = { f0: Int }` and `type R_i = { ...R_(i−1), f_i: Int }`, a chain up to `R1020` loads (523,773 entries, from 35 KB of text), and one up to `R1021` doesn't. A chain of records that each copy the one before into two fields (`type R_i = { a: { ...R_(i−1) }, b: { ...R_(i−1) } }`) has 9 entries at each step, however long it is. The largest schemas we know, of public APIs, use about 5% of the budget.
<!-- rule: schema.cost.before-work -->
<!-- rule: schema.cost.no-order -->
The cost is checked before the work it stands for, with saturating arithmetic. The entries of a definition follow from its text and the number of members of the types it spreads, so they are known before anything is copied; instances, and the calls of rules, are found while the compiled schema is built, and each is counted before it is made. Whether a schema is over the budget doesn't depend on the order in which an implementation goes through it. Which definition the error is reported at may.

<!-- rule: schema.load.proportional -->
<!-- rule: schema.load.no-stack -->
**The work of loading.** Loading a schema MUST take time and memory at most a constant times the length of its files and its load cost together. So nothing else may add a factor of its own: a chain of aliases is followed once, not for each use of a name; a name is read, compared and hashed once, where it is written, and the members that spreads and instances copy refer to it, so that a field with a long name costs its length once; the place of a warning is found without reading the file again from its start; a rule's text, its `by` or an `otherwise`, is kept once, and every use refers to it, also a named pattern's that many clauses use; a limit is checked before the work, not after it. A schema that loads, whatever its shape, MUST NOT overflow the stack, neither when it is loaded, nor when it is used, nor when it is freed: references between definitions (a chain of 40,000 records, each in a field of the one before; of aliases; of instances, functions or named patterns) are not followed on the call stack.

<!-- rule: schema.load.meter -->
**A meter for loading.** An implementation MUST meter this work, as it meters decoding (§9 item 8): it counts a step for each turn of the loops that copy, expand, build or check what is loaded, and stops with `step-budget` as soon as the steps pass a constant times the characters of the schema's files and the load cost counted so far, together. The constant is the implementation's own, at most 64, and it MAY allow a fixed number of steps more, at most 65,536. Steps MAY be added in blocks, before the work they stand for. An operation on a row of bits is one step, as in [`rules.md`](rules.md) §9.6. Work that is linear in the text by itself, such as reading a file into its syntax, needn't be counted. No schema needs more, so this error means a mistake in the implementation, or work that no cost counts, caught before it takes all the time or memory there is.

<!-- rule: schema.instances.generic-only -->
There is no other limit on the number of definitions, instances or members, and no binding may add one: a schema of 20,000 types loads.

<!-- rule: schema.codegen.shared-texts -->
<!-- rule: schema.codegen.too-large -->
**Generated code.** A program that a code generator writes for a schema shares the texts of rules as a loaded schema does: each is in it once. The load cost doesn't bound the size of generated code, since a host language may need a type or a function written out for each member, copied ones and those of instances included. So a generator MAY refuse a schema that loads when its code would be too large, and then says that this is why. That is a limit of the generator, not an error of the schema: it has no code of §17.

<!-- rule: schema.cost.report -->
**The compile report.** For tests, implementations can print the load cost of a schema and the numbers it is made of; two that agree on it agree on which schemas load. Its format belongs to the conformance suite ([`formats.md`](../test-suite/rules/formats.md)).

<!-- rule: schema.which-schema.tools-may -->
**Which schema describes a file.** The reader decides (§9.2): an application passes its schema to the decoder, and tools take one when given (`--schema`). Without one, tools MAY use the type `Root` of the schema file `x.schema.haus` next to a data file `x.haus`. A data file never names its schema.

## 15. Decoding with a schema

A schema binding (§13.1) decodes a value with a type. The result is a value of the binding's language, or an error. This section says which values each type accepts, what of them a binding must keep, and what an encoder writes. What a decoded value looks like in a language (an object, a struct, a `bigint`) is up to the binding, as long as these rules hold.

**General rules.**

<!-- rule: decode.general.value-only -->
- Decoding depends only on the type and the value: never on other values in the file, on layout or comments, or on spellings that §2 treats as the same value. `0xFF` and `255` decode alike, and so do `Tag({ … })` and `Tag { … }`.
  <!-- rule: decode.general.no-kind-conversion -->
- A value the type doesn't accept is an error. Decoders MUST NOT convert between kinds of values: the string `"42"` is not an `Int`, a bare `32` is not `Some(32)`, and a missing field is not `None` (§1).
  <!-- rule: decode.path.steps -->
- An error names the place of the failing value, for example `$.items[2].price`. Reporting the first error is enough (§9.6). The place is a path from `$`, the decoded value, with one step per level:
  <!-- rule: decode.path.field -->
  - a field of a record, or an entry of a `Map`: `.key` when the key is an identifier (`ident` in the grammar: `[a-z_][A-Za-z0-9_]*`), otherwise `[` the key as a string in canonical form (§12) `]`: `$.m["pt-BR"]`, `$.m["A"]`, `$.m[""]`;
    <!-- rule: decode.path.index -->
  - an item of an array: `[i]`, counted from 0;
    <!-- rule: decode.path.variant-argument -->
  - an argument of a variant case: `[i]`, counted from 0, also for `Some(x)` and the tags of `std/time` (`$[0]` for `Date("2026-02-30")`). The fields of a record case are steps from the case itself, without a step for the payload: `$.shape.r` for `{ shape: Circle { r: "x" } }`, however the record case is written (§15 "Variants").

  <!-- rule: decode.path.keys-cut -->
  In the path that a message shows, at its end or elsewhere, a key that is longer than 40 characters as shown is cut, as all quoted text is (§9, item 2), with the `…` in the place of its end: `$.m["pneumonoultramicroscopicsilicovolcanoco…"].x`. The `path` of the error itself (§17) has every key whole, so that a program can find the value; that of an issue of a check is cut (§14).

  <!-- rule: decode.path.whole-value -->
  <!-- rule: decode.path.secret -->
  <!-- rule: decode.path.stream-index -->
  An error about a value as a whole is at that value: a wrong kind of value, a missing field (at the record), a wrong payload or an unknown tag (at the variant). An unknown field of a closed record is at the field. An error inside a `Secret` is at the secret, with no step into it (`Secret` below). In a stream (§6), the path of an error in an item starts with the item's index, `$[3].price`.
  <!-- rule: decode.path.text-too-long -->
  `text-too-long` (§7.2), raised while encoding objects of the program that would be written out over the limit, is at `$`, the value given (`$[i]` for the i-th item of a stream). Decoding a value never raises it.
  <!-- rule: decode.general.linear -->
- Decoding is linear in the input whatever the schema (below).

<!-- rule: decode.cost.steps -->
<!-- rule: decode.cost.nothing-else -->
**The cost of decoding.** Decoding or checking a value, and encoding one, is counted in *steps*:

| What | Steps |
|---|---|
| a value, at any depth | 1, and 1 for each `Secret` directly around it (at most 4, §14) |
| a character of a string, a number, a tag or a key, and a hex digit of bytes | 1 |
| the rule of a value's type | one for each operation of the clause that checks it: at most 96 for each value, 32 for one checked by a tag clause ([`rules.md`](rules.md) §7.4) |
| matching, comparing and measuring a string, a tag or a number in rules | at most 64 for each of its characters, all the rules that read it together ([`rules.md`](rules.md) §7.5) |

Looking up a field or a tag is part of reading its name. Nothing else may take work that grows: not the number of names a type goes through before it says what it is, not the number of fields or cases it lists. A record with 60,000 optional fields costs no more to decode from `{}` than one with a single field: an implementation goes through the fields that are there, finds that a required one is missing by counting those present, and works out which only for the error.
<!-- rule: decode.cost.bound -->
So for every schema that loads, decoding a value takes at most 101 · *v* + 65 · *c* steps (1 for the value, 4 for `Secret`s and 96 for the rule; 1 for reading a character and 64 for rules). *v* is the number of values it is made of: itself and every element, field value and argument in it, at any depth, a record payload counted as a value (`T(1, 2)` and `T { a: 1 }` are 3 values each). *c* is the number of characters of the second row of the table, in all of them. The numbers are this specification's, not the schema's. The meter of §9 item 8 enforces them.

> **Note.** A value with a rule has a tag, and something separates it from the next, so within the default text limit that is at most about 1.4 × 10⁹ steps for one text. Most data takes a few steps for each character; only a schema written to be as expensive as the limits allow comes near the bound.

<!-- rule: decode.cost.own-codecs -->
What a codec of the application does (§13.4) isn't counted, and is the application's own. One that calls itself for a nested value without end is a mistake in the application: a binding needn't find it, and the call MAY end in the host's own error (a stack overflow, or an error for one, such as JavaScript's `RangeError`), which some hosts can't tell from nesting that is too deep.

**Numbers.** Decoding works on the exact decimal a literal denotes (§3).

<!-- rule: decode.int.whole-by-spelling -->
<!-- rule: decode.int.ranges -->
<!-- rule: decode.float.nearest -->
<!-- rule: decode.float.too-large -->
<!-- rule: decode.float.underflow-signed -->
<!-- rule: decode.float.special-tags -->
<!-- rule: decode.decimal.exact -->
| Type | Accepts |
|---|---|
| `Int` | a number whose normalized literal (§2) is a whole number: digits with an optional `-`, no fraction and no exponent. `0xFF`, `1_000` and `-0` are whole numbers (`-0` is 0). `1.0` and `1e3` are not, as `1.0` is not the same value as `1` (§2). Any size (§3). |
| `Int8`, `Int16`, `Int32`, `Int64` | as `Int`, from −2<sup>n−1</sup> to 2<sup>n−1</sup>−1 |
| `UInt8`, `UInt16`, `UInt32`, `UInt64` | as `Int`, from 0 to 2<sup>n</sup>−1 |
| `Float64`, `Float32` | any number, rounded to the nearest IEEE 754 binary64 or binary32 value (ties to even), directly from its exact decimal value: rounding to binary64 first and then to binary32 can be off by one unit. A number too large for the type (one that would round to an infinity) is an error. A number too small rounds to zero, keeping its sign; `-0` is negative zero. Also the tags `NaN`, `Infinity` and `NegInfinity` without a payload. |
| `Decimal` | any number, kept exactly as its normalized literal, scale and exponent included: `19.90` stays `19.90`, `1.5e3` stays `1.5e3`. |

A value outside an integer type's range is an error, never wrapped or clamped. For values a `Float32` can't hold exactly, use `Float64`, or `Decimal` for exact values.

**Other built-in types.**

<!-- rule: decode.builtin.string -->
<!-- rule: decode.builtin.bytes -->
<!-- rule: decode.builtin.bool -->
<!-- rule: decode.builtin.maybe -->
<!-- rule: decode.builtin.result -->
<!-- rule: decode.builtin.array -->
<!-- rule: decode.builtin.map -->
<!-- rule: decode.builtin.any -->
<!-- rule: decode.builtin.secret -->
<!-- rule: decode.builtin.std-time -->
<!-- rule: decode.builtin.std-uuid -->
| Type | Accepts |
|---|---|
| `String` | a string, kept exactly (§4: no normalization) |
| `Bytes` | a byte string |
| `Bool` | `True` or `False` |
| `Maybe a` | `None`, or `Some(x)` with exactly one argument `x` that `a` accepts |
| `Result e a` | `Err(x)` with `x` an `e`, or `Ok(x)` with `x` an `a` |
| `Array a` | an array whose elements `a` all accept |
| `Map v` | a record with any keys, whose values `v` all accept. As for records (§2), the order of its entries carries no meaning. |
| `Any` | any value, kept exactly as parsed: the binding's value tree (§9.5 applies, as for unknown values). Encoding writes it back unchanged, after checking it is a value within the limits (§9.8). |
| `Secret a` | exactly what `a` accepts, decoded as `a` decodes it, in a host type that hides it (below) |
| `Date`, `Time`, … (std/time) | the type's own tag with exactly one string argument that the type's rule ([`std/time.schema.haus`](std/time.schema.haus)) accepts: `Date("2026-11-13")`. `Instant("2026-11-13T10:00:00Z")` is not a `Date`. These types are built in: any other value is `type-mismatch` at the value (`Date(1)` and `Instant("…")` for a `Date` at `$`, not `unknown-tag` or `wrong-payload` as the module's schema text would say), and a string the type's rule rejects is `invalid-time` at the string (`$[0]`), not `rule-rejected`. |
| `Uuid` (std/uuid) | `Uuid("…")` with one string argument that the type's rule ([`std/uuid.schema.haus`](std/uuid.schema.haus)) accepts (RFC 9562 lowercase 8-4-4-4-12 hex): `Uuid("0190c7a8-5b6e-7d3f-9a41-6c2e8f1b0d57")`. Unlike `std/time`, `std/uuid` is a schema module (`type Uuid = closed < Uuid String >` with its rule): another tag is `unknown-tag` at `$`, another arity is `wrong-payload` at `$`, a non-string argument is `type-mismatch` at `$[0]`, and a string the rule rejects is `rule-rejected` at `$` with `type: "std/uuid#Uuid"` (inside `Secret`, `invalid-secret`). |

**Records.** `{ … }` accepts a record in which:

<!-- rule: decode.record.required -->
- every field without `?` is present, and each field the type lists that is present is accepted by its type;
  <!-- rule: decode.record.optional-missing -->
- a field with `?` may be missing. It then stays missing in the result: never `None`, never a default (§1);
  <!-- rule: decode.record.unlisted -->
- a field the type doesn't list is ignored by an open record (it is not part of the result) and an error in a closed one.

<!-- rule: decode.variant.lookup -->
**Variants.** `< … >` accepts a variant. Its tag selects the case, by lookup (§9.8), and the case says what payload the tag takes:

<!-- rule: decode.variant.no-payload -->
<!-- rule: decode.variant.record-case -->
<!-- rule: decode.variant.positional -->
| Case in the schema | Payload in the data |
|---|---|
| `Tag` | none |
| `Tag { … }` | one argument, a record, which the record type `{ … }` accepts (open or closed by its own `closed`). `Tag { … }` and `Tag({ … })` are the same value (§2). |
| `Tag T1 … Tn` | exactly n arguments, the i-th accepted by `Ti`. With `type Order = { … }`, the case `Ok Order` accepts `Ok { … }`. |

<!-- rule: decode.variant.record-case-identity -->
A case with one argument whose type is a record is a **record case**, however the record is written: `Circle { r: Float64 }`, `Circle ({ r: Float64 })`, and `Circle Disc` with `type Disc = { r: Float64 }` (or a name applied to arguments that gives a record, `Found (Page Int)`) are the same case, so naming a record type changes nothing. Names are followed through aliases and instances to what they stand for: with `type Id a = a`, `Circle (Id Disc)` is a record case too, as `Id Disc` stands for `Disc`. A type parameter is not a record, even where the argument given for it is one: in `type Result e a = < Err e | Ok a >`, `Ok a` is never a record case, and in `type Wrap a = < C (Id a) >` neither is `C (Id a)`, as `Id a` stands for the parameter `a` (the definition's own parameters never count, whatever the instance). Nor is `Secret R`, `Maybe R`, `Map v` (which accepts a record) or any other type around a record: `Box S` with `type S = Secret { … }` and `Box (Map Int)` have one positional argument, so `Box { a: "x" }` fails at `$[0].a` for the second. A case copied by a spread stays what it is where it is defined: with `type Wrap a = < C a >` and `type W = Wrap Disc`, `C` is positional in `type V = < ...W >` too.

<!-- rule: decode.variant.wrong-payload -->
<!-- rule: decode.variant.unlisted-tag -->
A listed tag with any other payload is an error (`wrong-payload`, at the variant: `Circle(1.5)` for the case `Circle { r: Float64 }`), in open variants too: an unknown value is for tags the reader doesn't know, and changing a tag's payload is a major change (§13.3). A tag that isn't listed is an error in a closed variant and decodes to an *unknown value* in an open one. `< >` lists no tags, so it decodes every variant to an unknown value.

**Unknown values.** An unknown value keeps the tag and its arguments as parsed values. Bindings MUST:

<!-- rule: decode.unknown.kept -->
- keep both unchanged, so that encoding an unknown value writes a value equal (§2) to the one decoded;
  <!-- rule: decode.unknown.distinct -->
- represent it so that it can't be confused with a listed case;
  <!-- rule: decode.unknown.untrusted -->
- treat its content as untrusted data, subject to the limits (§9.5, §9.8).

<!-- rule: decode.unknown.representation-may -->
How it is represented is up to the binding. For example, a binding MAY represent an unknown value without a payload by its tag name, so that `< >` decodes `EUR` to the string `"EUR"`.

**Secrets.** `Secret a` marks a value that must not end up in logs, such as an API key or a password. The data is the same as for `a`: a document holds it in full, as the receiver needs it, and decoding reads it as `a` reads it. What changes is the host side. Bindings MUST:

<!-- rule: decode.secret.hidden -->
- decode it to a type that hides the value when printed, logged, inspected or converted to JSON (showing something like `<redacted>`), and gives it out only through an explicit call;
  <!-- rule: decode.secret.generic-decoders -->
- do so in every decoder that applies a schema, the generic ones too: a decoder that gives an untyped result, without a host type of the application's, gives it as a decoded tree of its own that holds the secret in such a type, never the plain value;
  <!-- rule: decode.secret.not-a-value -->
- keep secrets out of the binding's value type (§11): a secret is not a haus value of the program, the value type can't hold one, and such a decoded tree is not a value;
  <!-- rule: decode.secret.no-value-in-errors -->
- leave the value out of error messages, when decoding and when encoding: an error inside a `Secret` is reported at the secret itself (`$.apiKey`), as `invalid-secret`, never with the value found or any part of it, which part of its type failed, or the line of the source it stands in. The message may name the secret's own type, and the error has no `type` (§17). This holds for `nesting-too-deep` when reading JSON and for `cyclic-value` when encoding, too. A path into the secret could itself reveal it, through the keys of a `Map` or an `Any`.
  <!-- rule: decode.secret.around -->
  The same care holds just outside a secret, since a forgotten wrapper puts it there: `{ key: "sk-123" }` where `key` is a `Maybe (Secret String)`. Where a type *holds a secret*, a value it doesn't accept may be that secret. A type holds one when a `Secret` stands in it, at any depth and through names and instances: in a `Maybe`, a `Result`, an `Array` or a `Map`, in a field of a record, or in the payload of a variant's case. When a value of the wrong kind, a tag that isn't listed or a wrong payload is found where such a type is expected, the error names only the kind of the value (`a string`, `a variant`): it shows no part of it and not its tag, suggests nothing, has no `found` that holds more (§17), and a tool that shows the line of the source MUST leave it out. The same holds for hints there, such as `unlisted-tag`.

<!-- rule: decode.secret.hiding -->
**Hiding** means that the value never shows outside that explicit call. Printing, logging, inspecting it and converting it to JSON with the language's own tools (`JSON.stringify`, Foundation's `JSONEncoder`, serde) always show a marker such as `<redacted>`, or fail. Since the binding's value type can't hold a secret, the writers of values, the canonical form, the hash, equality and order (§11, §12) never meet one. A binding whose decoded results have no printing hooks, such as a C ABI's tree of handles, gives a secret as a node of its own kind in its decoded tree: its accessors see nothing in it, and an explicit call gives the value.

<!-- rule: decode.secret.encode-refused -->
**Encoding a secret.** An encoder with a schema, to haus values or text or to schema-based JSON (§16.3), refuses a secret by default: `cannot-encode`, at the secret, in an error that doesn't show it. It never writes the value, nor a marker that a reader would take for data. So a secret leaves the program only by the program's choice.
<!-- rule: decode.secret.reveal -->
An encoder takes an option, `revealSecrets` (spelled as the language spells its options), off by default, with which it writes every secret in full, as `a` writes it. The value it builds is then ordinary data, and its canonical form and hash include the secret, by the program's choice. A value that a type with a secret accepts is written back as it was decoded only with this option, so a program that saves a document with a secret in it again (a configuration file) sets it. Encoding with the option, a secret whose content `a` can't write is `invalid-secret`, at the secret.

<!-- rule: decode.secret.tools-mask -->
Tools that show data, such as editors and `haus check`, SHOULD mask values of a `Secret` type.

`Secret` protects against accidental exposure in a program, not against anyone who sees the data: it is not encryption, the text holds the value in full, and a hash of the document can confirm a guess of it (§9.11).

<!-- rule: decode.rules.checked -->
<!-- rule: decode.rules.order -->
<!-- rule: decode.rules.rejected -->
**Rules.** A type with a rule ([`rules.md`](rules.md)) accepts the values its shape accepts and its rule accepts. A schema binding checks the rule on every value of the type it decodes or encodes, on the value the shape decoded: after the value's parts are decoded and checked (their own rules and codecs, inside out, §13.4), and before the type's codec. A value the rule rejects is `rule-rejected`, at the place of the type, with the type's id (`type`) and the rule's message ([`rules.md`](rules.md) §9); inside a `Secret` it is `invalid-secret` at the secret, and when encoding `cannot-encode` at the place of the type. A value whose shape or parts fail is not checked by its type's rule. A rule is checked wherever a binding decodes or encodes haus: text, a parsed value, and schema-based JSON (§16.3), where its error is at the value's place in the JSON (`$.at`); self-describing JSON (§16.2) is read without a schema, so no rule is checked there. A check-only mode checks rules too, and a binding's host types describe the shape only.

<!-- rule: decode.general.attributes-ignored -->
**Attributes don't matter.** Decoding and encoding are the same with and without the attributes of a schema (§14).

<!-- rule: decode.types.named-generic-recursive -->
**Named, generic and recursive types.** A named type decodes as its definition. A generic type decodes as its definition with the parameters replaced by the arguments: `Maybe Int`, `Envelope Event`. A recursive type decodes one level of the input at a time (§9.9).

<!-- rule: decode.types.stream -->
**Streams.** `Stream a` describes a file: each top-level value decodes as an `a`, on its own, as it is read, also from a text given whole (§7.2). An error names the value's index in the stream. An item's error comes before a syntax error in a later item: `1,⏎"ok",⏎"ok" "oops"` decoded as `Stream String` fails with `type-mismatch` at `$[0]`.
<!-- rule: decode.types.single-document -->
Any other type describes a single document (§6): a text with no value, or with two or more, is `not-one-value`, at `$`.

<!-- rule: decode.encode.fits-decoding -->
**Encoding.** A binding that encodes writes values that the type accepts, and encoding fits decoding: for every value `v` that a type accepts, decoding `encode(decode(v))` gives the same result as decoding `v` (encoding with `revealSecrets` where `v` holds a secret, "Encoding a secret" above). `encode(decode(v))` is equal to `v` (§2), except where decoding drops information by design:

<!-- rule: decode.encode.open-fields-dropped -->
- fields an open record ignores;
  <!-- rule: decode.encode.float-spelling -->
- the spelling of a float: `0.10` decodes as `Float64` to the float 0.1, which is written `0.1`;
  <!-- rule: decode.encode.negative-zero-int -->
- `-0` decoded as an integer, which is written `0`.

<!-- rule: decode.encode.proxy -->
So a service that decodes with a schema and encodes again drops the fields its schema doesn't list, also those a newer minor version of the schema added (§13.3). A proxy that passes data on forwards the original bytes, or keeps the parts it doesn't own as `Any`.

<!-- rule: decode.encode.closed-unlisted-field -->
A field that a `closed` record doesn't list is an error when it is written, as when it is read: `unknown-field` at the field (`$.extra`), also in the record of a case, in schema-based JSON (§16.3), and wherever else a value of the host language can hold such a field. Inside a `Secret` it is `invalid-secret` at the secret, as every error there, and doesn't name the field.

<!-- rule: decode.encode.integers-decimals -->
Integers are written as decimal integers, and decimals as their literal, scale included (§3).

**Floats** are written as `NaN`, `Infinity` and `NegInfinity`, and otherwise in one exact spelling, so that every binding writes the same float as the same text and gives it the same canonical form and hash (§12):

<!-- rule: decode.float.shortest-digits -->
- The digits are the fewest decimal digits that decode back to the same float of the type (binary64 for `Float64`, binary32 for `Float32`). If several digit strings of that length do, the one closest to the float is written, and of two equally close ones, the one whose last digit is even: the Float32 value 2097152.25 is written `2097152.2`, not `2097152.3`.
  <!-- rule: decode.float.layout -->
- With digits d₁…d<sub>k</sub> and the value 0.d₁…d<sub>k</sub> × 10<sup>n</sup>, the layout is that of the first row that applies (as in JavaScript's `Number.prototype.toString`, but without a `+` in the exponent):

  | When | Written as | Examples |
  |---|---|---|
  | k ≤ n ≤ 21 | the digits, then n − k zeros | `1`, `100`, `123000` |
  | 0 < n ≤ 21 | the digits, with a `.` after the first n | `1.5`, `12.25` |
  | −6 < n ≤ 0 | `0.`, then −n zeros, then the digits | `0.1`, `0.000001` |
  | otherwise | d₁, then `.` and d₂…d<sub>k</sub> if k > 1, then `e` and n − 1 | `1e21`, `1.5e-7` |

  <!-- rule: decode.float.negative -->
- A negative float starts with `-`. Zero is `0`, and negative zero is `-0`.

## 16. JSON

Three forms connect haus and JSON:

- **Schema-based JSON** (16.3) writes the values of a schema type as the JSON a JSON consumer expects, for APIs and export. The schema carries what JSON can't say (that a string is a date or a decimal), so reading it needs the schema.
- **Self-describing JSON** (16.2) writes every haus value exactly, without a schema, for carrying haus through systems that only store JSON.
- **JSON import** (16.1) reads any JSON as a haus value, without a schema. It only reads.

<!-- rule: json.forms.stable -->
All three are version 1 and never change; a different mapping would get a new name (§10). In self-describing JSON every object is exactly one of its forms (16.2: the envelope, `_num`, `_bytes`, `_rec`, `_tag` with or without `_args`), so its member names are haus's, and the keys of a record live inside `_rec`, where any key, `_tag` too, is data. In schema-based JSON only `_tag` and `_args` in a variant's object are haus's (16.3); every other key is data, also one that starts with `_` (MongoDB's `_id`, HAL's `_links`). No other names are reserved.

**Which form.** The party that knows least decides. When every reader has the schema, use schema-based JSON. When a reader lacks the schema but uses haus and needs the exact values, use self-describing JSON. When a reader lacks the schema and wants ordinary JSON, use schema-based JSON, which any JSON library reads.

Schema-based JSON is not a pass-through format. Read without its schema (by the import, or as an unknown value, 16.3), `Int`, `Int64` and `UInt64` values, decimals, std/time values and bytes are strings, a `Maybe` that uses `null` is the bare value or `None`, positional arguments are fields named `value` and `values`, and a variant is a record with a key `_tag`. Written back, that is not the writer's value. To pass data through a party that lacks the schema, use self-describing JSON or haus text.

<!-- rule: json.reader.caller-chooses -->
<!-- rule: json.tool.may-detect -->
**A reader checks the form; it never chooses it.** The caller says which form it reads: the data never decides how it is read. The self-describing reader requires the envelope (16.2); the schema-based reader and the import don't look for one, so to them an envelope is an object like any other. A tool MAY detect the form as a convenience, with an option that overrides it; the command line does.

<!-- rule: json.read.i-json -->
<!-- rule: json.read.bom-ignored -->
<!-- rule: json.read.numbers-exact -->
<!-- rule: json.read.self-describing-controls -->
<!-- rule: json.read.raw-controls-accepted -->
**JSON that is read.** Readers read JSON (RFC 8259) with three restrictions, and no others: the text is UTF-8 (RFC 8259 §8.1 requires it only for JSON exchanged outside a closed ecosystem); member names are unique in each object (`duplicate-key`; RFC 8259 §4 says only that they SHOULD be); and a `\u` escape is never an unpaired surrogate (`unpaired-surrogate`; RFC 8259 §8.2 allows one). These are three of the restrictions of I-JSON (RFC 7493), but a reader doesn't apply the others: a noncharacter such as U+FDD0 is read like any other character, as haus strings hold it (§4), and numbers are read exactly, whatever their size or precision, within the limits of §7 (Limits, below). A leading byte order mark is ignored, as in haus. Numbers keep their exact text: a reader MUST NOT round them through a binary float, except where schema-based JSON says a float. JSON is compared as data: member order and whitespace don't matter. The self-describing reader also rejects raw DEL, C1 and bidi controls (§4) in strings and member names (`control-character`, `bidi-control`), as only haus tools write that form and they escape them. The schema-based reader and the import accept them raw, as other software writes them so (`JSON.stringify` does).
<!-- rule: json.read.text-errors -->
<!-- rule: json.read.duplicate-at-name -->
Errors in the JSON text itself have the codes of haus text where the mistake is the same: a string that isn't closed is `unterminated-string`, and a backslash before the end of the text or before a character that starts no escape is `invalid-escape`. A duplicate member name is reported as soon as the name is read, before its value (`{"a": "", "a": 1e99999}` is `duplicate-key`, not `exponent-too-large`), as a duplicate key is in haus text (§8). These errors are at `$`, with the line and column of their place in the text (§8).

<!-- rule: json.write.escapes -->
<!-- rule: json.read.raw-separators -->
**JSON that is written.** Writers escape, in strings and member names, every character below U+0020, DEL, U+0080–U+009F, the bidi controls U+202A–U+202E and U+2066–U+2069, and U+2028 and U+2029, so that written JSON can't display differently from what it holds, as haus text can't (§4), and JSON Lines can be split at any line break software knows. Readers accept U+2028 and U+2029 raw. Which escape (`\n` or `\u000A`) is up to the writer.

<!-- rule: json.limits.text -->
<!-- rule: json.limits.result-value -->
<!-- rule: json.limits.number-tokens -->
<!-- rule: json.limits.ignored-members -->
<!-- rule: json.limits.nesting -->
**Limits.** The text limit of §7.2 applies to JSON text as to haus text: a JSON text given whole, and each line of JSON Lines (below), has at most that many characters, counted as it is written, else `text-too-long` at its first character. Characters are counted before the text is parsed. What the text holds has no other limit of length, strings, member names and base64 included. The number limits (characters in a number literal, and the absolute exponent) apply to JSON number tokens as written, as to haus number literals: `1e-7000` is `exponent-too-large` whatever the type, as it is in haus text. They apply too to a number in a string that a `Decimal` reads (`"1e-7000"` is `exponent-too-large`), and the limit on characters to a whole number in a string that an `Int` reads (`number-too-long`). An `Int64` or `UInt64` has a range instead: a whole number outside it is `out-of-range`, however long. For all three, a string with a fraction or an exponent is `not-an-integer`, `"1e-7000"` too (16.3). A member that an open record ignores meets all these limits like any other: its characters are part of the text, its numbers are number tokens, and its nesting counts. A form can need several JSON levels for one haus level (`Tag { … }` is `{"_tag": …, "_args": [{"_rec": {…}}]}`), so the JSON nesting is limited to 4·d + 1, where d is the depth limit of §7, plus 1 for the envelope of self-describing JSON, and the depth of the resulting haus value (with a type: the value the decoded result encodes to) is then checked against d, counted as §7.3 counts values built in code (`Tag { … }` is one level). The import's JSON nesting is limited to d.
<!-- rule: json.limits.written-longer -->
JSON can be much longer than the haus text of the same value: self-describing JSON writes `1` as `{"_num": "1"}`. A writer applies no limit to its JSON, so a value of a length close to the text limit can have a JSON text that only a reader with a larger limit reads.

<!-- rule: json.lines.format -->
<!-- rule: json.lines.reader-tolerance -->
**Streams.** A stream maps to JSON Lines: one JSON text per value, each followed by a line feed. In self-describing JSON each line is an envelope of its own, so lines stay independent for appending and tailing (§6). Readers accept a missing line feed after the last value and CR LF line ends; an empty line is an error (`json-syntax`: it is no JSON text). A byte order mark is ignored only at the start of the stream, as in haus (§4), not at the start of each line, where it is `json-syntax` too. These errors, and every error in a line's text, are at `$`, with the line and column in the stream (§8); an error in what a line's JSON says has a path that starts with the line's index (`$[3]`, §16.3).
<!-- rule: json.lines.length-limit -->
<!-- rule: json.lines.order -->
A reader of JSON Lines MUST apply the text limit to each line, its line end not counted, and hold no more than a stream reader may (§7.1): a line over the limit is `text-too-long` at its first character, also when it is only whitespace. A carriage return directly before the line feed is part of the line end, and one at the end of the last line, with no line feed after it, isn't counted either. It reads as a stream reader does (§6): it returns a value as soon as it has read the line's end, gives values and the first error in the order of the lines however its input is cut into pieces, reports invalid UTF-8 as an error of the line it stands in, and gives the values of complete lines before the error of a source that fails.

### 16.1 JSON import

<!-- rule: json.import.mapping -->
<!-- rule: json.import.nothing-special -->
Any JSON text reads as a haus value: an object as a record, an array as an array, a string as a string, a number as a number with its literal normalized (§2), `true` and `false` as `True` and `False`, and `null` as `None`. Nothing in the data is special: `{"_tag": "Circle"}` and `{"_haus": 1, "_value": 2}` are records.

### 16.2 Self-describing JSON

<!-- rule: json.self-describing.envelope -->
A JSON text in this form is an envelope, an object with exactly two members: `{"_haus": 1, "_value": <value>}`. `_haus` is the version of the form, `_value` the haus value as:

<!-- rule: json.self-describing.mapping -->
| haus | JSON |
|---|---|
| string | a string |
| array | an array |
| number | `{"_num": "<normalized literal>"}`: `{"_num": "19.90"}` |
| bytes | `{"_bytes": "<two lowercase hex digits per byte>"}` |
| record | `{"_rec": {<key>: <value>, …}}` |
| variant | `{"_tag": "<Tag>"}` without arguments, `{"_tag": "<Tag>", "_args": [<value>, …]}` with them; `Tag { … }` is `Tag({ … })` (§2) |

`"Shipped"` is the string `"Shipped"` here, and the tag `Shipped` in schema-based JSON with a closed enum: the envelope says which form a text is in.

<!-- rule: json.self-describing.strict-forms -->
<!-- rule: json.self-describing.version -->
<!-- rule: json.self-describing.number -->
<!-- rule: json.self-describing.bytes -->
<!-- rule: json.self-describing.no-envelope-inside -->
Reading accepts exactly these forms and rejects every other JSON (`haus-json-form`): a text without the envelope, an envelope with other members or a `_haus` other than the JSON number `1` written so (`1.0`, `1e0` and `"1"` are rejected, `haus-json-version`), a bare number, `true`, `false`, `null`, an object with other members, a `_num` that isn't a normalized literal (`"1E5"` and `"01"` are rejected, `haus-json-number`) or is outside the number limits (§7: `number-too-long`, and `exponent-too-large` for a large exponent), uppercase hex in `_bytes` (`haus-json-bytes`), a `_tag` that isn't a string or isn't a tag (`invalid-tag`), an empty `_args`. So every haus value has one self-describing form, reading it gives an equal value (§2), and each accepted JSON text is the form of exactly one value. Inside schema-based JSON (`Any`, unknown values, 16.3) the value appears without an envelope. The conformance suite's `.jsonl` files use this form, one envelope per value of the file.

### 16.3 Schema-based JSON

With a schema type, the decoded value (§15) is written as:

<!-- rule: json.schema.string -->
<!-- rule: json.schema.bytes -->
<!-- rule: json.schema.bool -->
<!-- rule: json.schema.small-ints -->
<!-- rule: json.schema.big-ints -->
<!-- rule: json.schema.floats -->
<!-- rule: json.schema.decimal -->
<!-- rule: json.schema.any -->
<!-- rule: json.schema.secret -->
<!-- rule: json.schema.containers -->
<!-- rule: json.schema.maybe -->
<!-- rule: json.schema.closed-enum -->
<!-- rule: json.schema.variants -->
<!-- rule: json.schema.unknown -->
| Type | JSON |
|---|---|
| `String`, `std/time` types, `std/uuid`'s `Uuid` | a string; `std/time` and `std/uuid` values as written (`"0190c7a8-5b6e-7d3f-9a41-6c2e8f1b0d57"` for `Uuid`; a schema's own `closed < Uuid String >` is a variant like any other). For `std/uuid`'s `Uuid`, a string the rule rejects is `rule-rejected` at the string (`type: "std/uuid#Uuid"`, or `invalid-secret` inside `Secret`), and any non-string (including `{"_tag": "Uuid", …}`) is `type-mismatch`. For a `std/time` type, a string it doesn't accept is `invalid-time` at the string, not at `$[0]` as in haus (`invalid-secret` inside `Secret`), and any non-string is `type-mismatch`. |
| `Bytes` | a string, base64 with padding (RFC 4648 §4); readers accept only this canonical form: no whitespace, no URL alphabet, zero pad bits; anything else is `invalid-base64` |
| `Bool` | `true` or `false` (the prelude's `Bool` only; a schema's own `closed < False \| True >` is a closed enum like any other) |
| `Int8`, `Int16`, `Int32`, `UInt8`, `UInt16`, `UInt32` | a number: the decimal integer |
| `Int`, `Int64`, `UInt64` | a string: the decimal integer (`"-12"`), since many JSON parsers round integers beyond 2⁵³. Readers accept `-?(0|[1-9][0-9]*)` (`"-0"` is 0): a string that isn't a JSON number (`"007"`, `"+1"`, `"0x1"`) is `invalid-number`, a JSON number that isn't whole (`"1.5"`, `"1e3"`) is `not-an-integer`. For `Int64` and `UInt64` a value outside the range is `out-of-range` whatever its length; for `Int`, which has no range, the number limit of §7 applies (`number-too-long`). |
| `Float32`, `Float64` | a number in the spelling of §15; `NaN`, `Infinity` and `NegInfinity` as the strings `"NaN"`, `"Infinity"` and `"-Infinity"` |
| `Decimal` | a string: the normalized literal (`"19.90"`), so that float parsers can't round it. Readers accept a JSON number literal in the string (`"1E+05"` is `1e5`), not hex or digit separators. |
| `Any` | its self-describing value (16.2), without the envelope |
| `Secret a` | as `a`, written only with `revealSecrets` (§15, "Encoding a secret"); without it writing refuses the secret |
| `Array a` | an array |
| `Map v`, records | an object; a missing optional field is a missing member |
| `Maybe a` (the prelude's; a schema's own `closed < None \| Some a >` is a variant like any other) | `null` for `None` and the value for `Some(x)`, when `a`'s JSON can't be `null`; otherwise `{"_tag": "None"}` and `{"_tag": "Some", "value": x}` |
| a closed variant whose tags have no payload (other than `Bool`), also one that lists no tags | a string: the tag (`"Debug"`) |
| other variants (`Result` too) | an object with the tag as `"_tag"`: `{"_tag": "Empty"}`; for a record case (§15: one argument whose type is a record, written inline or by name), the record's fields beside it (`{"_tag": "Circle", "r": 1.5}`, also for `Circle Disc` with `type Disc = { r: Float64 }`); one other argument as `"value"`, also where a type parameter stands for a record (`Ok a` of `Result`); several as `"values"`, an array. The schema's case decides, not the value. |
| an unknown value (§15) | `{"_tag": "<Tag>"}`, with `"_args"`, the arguments' self-describing values (16.2), if it has any |

<!-- rule: json.schema.maybe-null-rule -->
<!-- rule: json.schema.no-form -->
<!-- rule: json.schema.no-form-warn -->
A type's JSON can be `null` only if it is a `Maybe` that uses `null`, directly or through a named type or `Secret`. A `Maybe` that reaches itself only through `Maybe`, `Secret` and names (`type T = Maybe T`) always uses the tagged form, so the answer never depends on where one starts. A `Maybe` is identified by where it is written, not by its shape: with `type D = Maybe T`, `D` doesn't reach itself, `T`'s JSON can't be `null`, so `D` uses `null`.
<!-- rule: json.schema.maybe-per-instance -->
A `Maybe` written in a generic definition is decided for each instance, with its arguments: with `type Opt a = Maybe a`, `Opt Int32` uses `null`, and `Opt (Maybe Int32)` uses the tagged form, since its argument's JSON can be `null`. So `Maybe (Maybe Int32)` writes `None`, `Some(None)` and `Some(Some(5))` as `{"_tag": "None"}`, `{"_tag": "Some", "value": null}` and `{"_tag": "Some", "value": 5}`. The type decides the form, never the value. A record payload with a field named `_tag` or `_args` has no schema-based form. The schema is still valid, and so are its other cases: converters report the error only when writing or reading a value of that case. Tools that check schema files SHOULD warn about such a case already (`no-json-form`), without failing the check, so that it is found while the schema is written.

<!-- rule: json.schema.read-rules -->
<!-- rule: json.schema.read-unknown-tag -->
<!-- rule: json.schema.read-invalid-tag -->
<!-- rule: json.schema.read-values -->
**Reading** with a type accepts the forms above and the rules of §15 apply: an open record or record payload ignores members it doesn't list, a closed one rejects them, and every other object (a tagged `Maybe`, a case without payload or with positional arguments) rejects members besides its own (`unexpected-member`); an object without a member its form needs is `missing-member`; an integer type accepts only a whole number by spelling (`1.0` is not one); a float type rounds as in §15, and a number too large for it is an error; a `"_tag"` an open variant doesn't list reads as an unknown value, and MUST be a tag (§4): with no other member, the bare tag; with `"_args"` and no other member, its arguments read as self-describing values, and an `"_args"` that isn't a non-empty array is an error (`haus-json-form`); otherwise all its other members read as a record payload by the import (16.1): `{"_tag": "Hexagon", "sides": 6}` reads as `Hexagon { sides: 6 }`. Anything else is an error. A `"_tag"` that isn't a string, or isn't a tag (§4), is `invalid-tag`. The string of a closed variant whose tags have no payload reads as a `"_tag"` does: one that isn't a tag (`"debug"`, `""`, `"1A"`) is `invalid-tag`, a tag the variant doesn't list (`"Warn"`) is `unknown-tag`. A positional case whose `"values"` isn't an array, or has the wrong number of elements, is `wrong-payload`, as in haus text (§15). The rules and codecs of the type's parts and of the type are applied as in decoding (§13.4, §15 "Rules"): a value a rule rejects is `rule-rejected`, at its place in the JSON (below).

<!-- rule: json.schema.one-form -->
**One form per value.** A reader accepts the one JSON form of each value (above), not the other forms common JSON producers write for it, so no data is read in two ways. The one exception is a tag an open variant doesn't list, whose type the reader doesn't know: `{"_tag": "Hexagon", "sides": 6}` and `{"_tag": "Hexagon", "_args": [{"_rec": {"sides": {"_num": "6"}}}]}` are the same value, and beside other members `"_args"` is a field like them. For the types a schema knows:

- `1e-7000`, valid RFC 8259 JSON, is `exponent-too-large` in every form (Limits, above), as in haus text.
- `1.0` for an integer type is `not-an-integer`, as in haus text (§15), although some producers write whole numbers so.
- `null` for an optional field (`x?: T`) is `type-mismatch`, unless `T` is a `Maybe` that uses `null`, where it is `None`: a field without a value is a missing member.
- A JSON number for `Int`, `Int64` or `UInt64` is `type-mismatch`, however small: these are strings (above).

JSON in such forms is converted before a haus reader reads it.

<!-- rule: json.places.json-root -->
<!-- rule: json.places.lines-index -->
**Places.** An error reading JSON names its place in the JSON: member names and array indexes from the JSON text's root (`$.shape.values[1]`, `$.maybe.value`), so it can be found in the document read. As in §15, an error about an object as a whole is at the object: a missing member (an envelope without `_haus`, `haus-json-form`, is at `$`), a `"_tag"` that isn't a tag or isn't listed. These are at the member: a `_haus` other than 1 (`$._haus`), a `_rec` that isn't an object (`$._value._rec`), an `"_args"` that isn't a non-empty array (`$.shape._args`, `$._value._args`), a `_num` or `_bytes` that isn't one. The place of a `nesting-too-deep` is informative: it SHOULD be the JSON value that opens the first level too deep, but an implementation that counts the levels of the value it has read MAY give `$`. The string of a closed variant whose tags have no payload is the variant's value, so an error about it is at the string (`$.level`). In JSON Lines the place starts with the line's index, `$[3].price`.

<!-- rule: json.schema.newer-minor -->
So a reader accepts the schema-based JSON of a newer minor version of its schema (§13.3): it ignores the new fields and reads the new tags as unknown values. Such an unknown value is the import's reading of the newer case, not that case ("Which form", above).

<!-- rule: json.schema.round-trip -->
**Round trip.** For every value `v` that a type accepts, where the value has a schema-based JSON form (a record payload with a field named `_tag` or `_args` has none, above), reading the schema-based JSON of `decode(v)` (written with `revealSecrets` where it holds a secret, §15) gives `decode(v)` back, and two different decoded values never have the same schema-based JSON.

## 17. Error codes

Every error an implementation reports has a **code**: a short lowercase name such as `payload-newline`, `null-literal` or `missing-field` that says which mistake was made. Messages are for people and differ between implementations; codes are for programs, tools and agents, and are the same everywhere.

The catalogue is [`errors.md`](errors.md), generated from its machine-readable source [`errors.haus`](errors.haus). It lists each code with what it means, an example and the usual fix, in eight categories: syntax (§1–§5), limits (§7), streams (§6), schema files (§14, [`rules.md`](rules.md)), imports (§13.3), decoding and encoding (§15), JSON (§16), and hints and warnings, which checkers and editors report without failing (§14).

**Rules.**

<!-- rule: errors.code.syntax -->
- A code is lowercase kebab-case: `[a-z][a-z0-9]*(-[a-z0-9]+)*`.
  <!-- rule: errors.code.stable -->
- Codes are stable. From version 1.0 on, a code is never renamed, removed or reused for another mistake; new codes may be added, in a new version of the catalogue.
  <!-- rule: errors.code.catalogue-only -->
- An implementation MUST report, with every error it reports, the catalogue's code for that mistake, and MUST NOT report a code that isn't in the catalogue. It MAY add detail of its own (a message, a hint, the values involved), but no codes of its own.
  <!-- rule: errors.code.one-mistake -->
- A code names one mistake that its user can fix, not one message: a missing comma between two values is `missing-comma`, and a payload on the line after its tag is `payload-newline`, although both are found as "no comma where one is needed".
  <!-- rule: errors.code.same-everywhere -->
- Which error is reported when an input has several is not fixed, except where this specification fixes it: invalid UTF-8 is reported before anything in the text, or the item of a stream, it is found in (§4); a block string's errors come in a fixed order (§4), and a comment's are read left to right (§4); a text over the text limit is `text-too-long` whatever else is wrong in it, unless an invalid byte stands within the limit (§7.2); a stream's errors come item by item (§6); a duplicate key is reported at its name, before its value, in haus text and in JSON (§8, §16); and the errors of a schema file's rules come in the order of [`rules.md`](rules.md) §8.1 (syntax errors first, then the definitions in source order, the steps of each, and within a step the definition's parts in source order, then functions that no definition calls). For an input with one mistake, every implementation reports the same code, at the same place (§8); the conformance suite checks this (test-suite/README.md).

<!-- rule: errors.json.object -->
**JSON form.** An implementation that reports errors to programs, as a library or a command-line tool, SHOULD offer each error as a JSON object:

```json
{
  "code": "payload-newline",
  "message": "expected ',' between top-level values, found '{'",
  "line": 2,
  "column": 1,
  "expected": "','",
  "found": "'{'",
  "hint": "Put the payload on the tag's line, or add a comma if they are two values.",
  "docs": "https://haus-fmt.org/docs/errors#payload-newline"
}
```

| Member | |
|---|---|
| `code` | the code, always |
| `message` | what went wrong, for people, without the position, always |
| `line`, `column` | the position (§8), for an error in text: haus, a schema file, JSON text |
| `path` | the place in the value (§15), for an error in a value: `$.items[2].price`, with its keys whole (§15), except in an issue of a check (§14) |
| `expected`, `found` | what should be there and what is, where that is natural |
| `hint` | a concrete fix: the catalogue's fix for the code, or a better one for the case at hand |
| `type` | the id of the type whose codec or rule rejected the value (§13.3, §13.4, §15), in `codec-rejected` and `rule-rejected`, always: `@haus-fmt/money@1#Currency` |
| `docs` | the documentation of the code: `https://haus-fmt.org/docs/errors#<code>` |

A codec's rejection keeps the application's own value it failed with (`cause`, §13.4). It is a host value and is no member: the JSON form has the message derived from it.

<!-- rule: errors.json.secret -->
Members that don't apply are left out. An error of a decoder that has no place in text has `path` and no `line` or `column`; invalid UTF-8 has neither when the decoder doesn't say where it is. An error inside a `Secret` (§15) gives the code `invalid-secret` and nothing of the value, in any member.

<!-- rule: errors.docs.every-code -->
**Documentation.** `https://haus-fmt.org/docs/errors#<code>` documents every code, with an example and the fix.
