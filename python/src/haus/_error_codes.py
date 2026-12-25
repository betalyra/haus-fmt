# Generated from spec/errors.haus by python/tests/test_error_codes.py. Don't edit:
# edit spec/errors.haus and run `uv run python tests/test_error_codes.py` in python/.
# The fixes are the catalogue's text, kept on one line each.
# ruff: noqa: E501
"""Every error code of spec §17, with its category and the fix reported as the hint."""

from __future__ import annotations

from collections.abc import Mapping
from types import MappingProxyType
from typing import Final, Literal, NamedTuple, TypeAlias

ErrorCategory: TypeAlias = Literal[
    "syntax", "limits", "streams", "schema-files", "imports", "decoding", "json", "hints"
]
"""The category of an error code."""

ErrorCode: TypeAlias = Literal[
    "invalid-utf8",
    "version-directive",
    "expected-value",
    "missing-comma",
    "payload-newline",
    "unexpected-closer",
    "unclosed-bracket",
    "null-literal",
    "boolean-literal",
    "bare-identifier",
    "expected-key",
    "uppercase-key",
    "block-string-key",
    "missing-colon",
    "duplicate-key",
    "empty-payload",
    "invalid-number",
    "unterminated-string",
    "string-line-break",
    "control-character",
    "bidi-control",
    "invalid-escape",
    "invalid-unicode-escape",
    "block-string-opening",
    "block-string-closing",
    "block-string-indent",
    "unterminated-block-string",
    "unterminated-bytes",
    "bytes-not-hex",
    "bytes-odd-digits",
    "lone-carriage-return",
    "unterminated-comment",
    "stray-slash",
    "nesting-too-deep",
    "number-too-long",
    "exponent-too-large",
    "text-too-long",
    "unsupported-depth",
    "not-one-value",
    "stream-truncated",
    "schema-syntax",
    "unknown-type",
    "wrong-arity",
    "duplicate-type",
    "redefine-prelude",
    "unknown-parameter",
    "invalid-parameter",
    "underscore-type",
    "duplicate-field",
    "duplicate-tag",
    "closed-empty-variant",
    "invalid-spread",
    "spread-cycle",
    "row-parameter",
    "misplaced-stream",
    "unguarded-recursion",
    "growing-recursion",
    "type-too-deep",
    "schema-too-large",
    "attribute-arguments",
    "attribute-twice",
    "attribute-space",
    "attribute-on-spread",
    "rule-invalid",
    "rule-too-large",
    "rule-example",
    "unknown-module",
    "unknown-import",
    "duplicate-import",
    "import-unavailable",
    "import-not-found",
    "import-outside-root",
    "import-version",
    "import-cycle",
    "duplicate-package",
    "undeclared-package",
    "package-manifest",
    "package-version",
    "package-path",
    "package-name",
    "package-crate",
    "package-install-script",
    "package-files",
    "package-wrapper",
    "codec-unreachable",
    "file-too-large",
    "too-many-files",
    "type-mismatch",
    "not-an-integer",
    "out-of-range",
    "missing-field",
    "unknown-field",
    "unknown-tag",
    "wrong-payload",
    "invalid-time",
    "invalid-secret",
    "rule-rejected",
    "codec-rejected",
    "cannot-encode",
    "cyclic-value",
    "value-changed",
    "step-budget",
    "json-syntax",
    "unpaired-surrogate",
    "haus-json-form",
    "haus-json-version",
    "haus-json-number",
    "haus-json-bytes",
    "invalid-tag",
    "invalid-base64",
    "missing-member",
    "unexpected-member",
    "no-json-form",
    "unknown-attribute",
    "deprecated",
    "spread-drops-rule",
    "uninhabited-type",
    "unlisted-field",
    "unlisted-tag",
    "unused-codec",
]
"""An error code (spec §17): stable, the same in every binding."""


class ErrorInfo(NamedTuple):
    """What the catalogue says about a code."""

    category: ErrorCategory
    hint: str
    """The usual fix, reported as the hint of an error that knows no better one."""


ERROR_CODES: Final[Mapping[ErrorCode, ErrorInfo]] = MappingProxyType(
    {
        "invalid-utf8": ErrorInfo("syntax", "Save the file as UTF-8."),
        "version-directive": ErrorInfo("syntax", "Read the file with a version of haus that supports it."),
        "expected-value": ErrorInfo("syntax", "Write a value here, or remove the extra comma or bracket."),
        "missing-comma": ErrorInfo("syntax", "Add a comma between the two values."),
        "payload-newline": ErrorInfo(
            "syntax", "Put the payload on the tag's line, or add a comma if they are two values."
        ),
        "unexpected-closer": ErrorInfo(
            "syntax",
            "Close each bracket with its own kind (`{` `}`, `[` `]`, `(` `)`) and remove extra closing brackets.",
        ),
        "unclosed-bracket": ErrorInfo("syntax", "Add the closing bracket."),
        "null-literal": ErrorInfo("syntax", "Write `None` (with a `Maybe` type), or leave the field out."),
        "boolean-literal": ErrorInfo("syntax", "Write `True` or `False`."),
        "bare-identifier": ErrorInfo(
            "syntax", "Quote it as a string, or start it with a capital letter to make it a tag."
        ),
        "expected-key": ErrorInfo("syntax", "Write a key: a lowercase identifier or a string."),
        "uppercase-key": ErrorInfo("syntax", "Quote the key, or start it with a lowercase letter."),
        "block-string-key": ErrorInfo("syntax", 'Write the key as a basic string, `"…"`.'),
        "missing-colon": ErrorInfo("syntax", "Add `:` between the key and its value."),
        "duplicate-key": ErrorInfo("syntax", "Remove or rename one of the two."),
        "empty-payload": ErrorInfo("syntax", "Remove the empty parentheses after the tag."),
        "invalid-number": ErrorInfo(
            "syntax",
            "Write a decimal number (optional `-`, fraction and exponent) or a hex or binary integer, with `_` only between digits.",
        ),
        "unterminated-string": ErrorInfo(
            "syntax", 'Add the closing quote. A quote inside the string is written `\\"`.'
        ),
        "string-line-break": ErrorInfo("syntax", 'Write the line break as `\\n`, or use a `"""` block string.'),
        "control-character": ErrorInfo("syntax", "Write the character as an escape, `\\u{…}`."),
        "bidi-control": ErrorInfo("syntax", "Write it as an escape (`\\u{…}`) inside a string, or remove it."),
        "invalid-escape": ErrorInfo("syntax", "Use one of the escapes of §4, or write `\\\\` for a backslash."),
        "invalid-unicode-escape": ErrorInfo(
            "syntax",
            "Write the escape with braces, `\\u{…}`, for a character from U+0000 to U+10FFFF other than a surrogate.",
        ),
        "block-string-opening": ErrorInfo("syntax", 'Start the content on the line after `"""`.'),
        "block-string-closing": ErrorInfo(
            "syntax", 'Put the closing `"""` on its own line; its indentation is removed from every line.'
        ),
        "block-string-indent": ErrorInfo("syntax", 'Indent every line at least as far as the closing `"""`.'),
        "unterminated-block-string": ErrorInfo("syntax", 'Add the closing `"""` on its own line.'),
        "unterminated-bytes": ErrorInfo("syntax", "Add the closing quote."),
        "bytes-not-hex": ErrorInfo("syntax", "Write two hex digits per byte, on one line."),
        "bytes-odd-digits": ErrorInfo("syntax", "Write each byte as two hex digits."),
        "lone-carriage-return": ErrorInfo("syntax", "Save the file with LF or CRLF line endings."),
        "unterminated-comment": ErrorInfo("syntax", "Add `*/`, one for each `/*`."),
        "stray-slash": ErrorInfo("syntax", "Write `//` or `/*` for a comment, or remove the `/`."),
        "nesting-too-deep": ErrorInfo("limits", "Flatten the data, or raise the depth limit if you trust the input."),
        "number-too-long": ErrorInfo(
            "limits",
            "Write a shorter number (a `String` or `Bytes` for very long data), or raise the number length limit.",
        ),
        "exponent-too-large": ErrorInfo(
            "limits", "Write a number with a smaller exponent, or raise the exponent limit."
        ),
        "text-too-long": ErrorInfo(
            "limits",
            "Read a long file of many values with a stream reader, send smaller values, or raise the text limit where the reader accepts it. For formatted text, use a smaller indent, or the compact or minimised layout.",
        ),
        "unsupported-depth": ErrorInfo("limits", "Configure a depth limit within the binding's documented maximum."),
        "not-one-value": ErrorInfo("streams", "Give exactly one value, or read the input as a stream."),
        "stream-truncated": ErrorInfo(
            "streams", "End every value with a comma, or check that the stream wasn't cut off."
        ),
        "schema-syntax": ErrorInfo(
            "schema-files", "Write it as the grammar says (grammar.ebnf); the message names what was expected."
        ),
        "unknown-type": ErrorInfo(
            "schema-files", "Define the type, fix its spelling, or import it from the module that defines it."
        ),
        "wrong-arity": ErrorInfo("schema-files", "Give the type exactly as many arguments as it has parameters."),
        "duplicate-type": ErrorInfo("schema-files", "Rename one of them."),
        "redefine-prelude": ErrorInfo("schema-files", "Give your type another name."),
        "unknown-parameter": ErrorInfo(
            "schema-files", "Declare the parameter after the type's name, or use a type name."
        ),
        "invalid-parameter": ErrorInfo("schema-files", "Give each parameter its own lowercase name."),
        "underscore-type": ErrorInfo(
            "schema-files", "Write `< >` for a variant with any tags, `Any` for any value, or use a type parameter."
        ),
        "duplicate-field": ErrorInfo("schema-files", "Remove or rename one of them."),
        "duplicate-tag": ErrorInfo("schema-files", "Remove or rename one of them."),
        "closed-empty-variant": ErrorInfo("schema-files", "List its tags, or write `< >` for a variant with any tags."),
        "invalid-spread": ErrorInfo(
            "schema-files",
            "Spread a named variant into a variant, or a named record into a record, without parameters.",
        ),
        "spread-cycle": ErrorInfo(
            "schema-files", "Break the cycle: let one of the types list its tags or fields itself."
        ),
        "row-parameter": ErrorInfo(
            "schema-files", "Spread a named type instead, or nest the open part as a field with a type parameter."
        ),
        "misplaced-stream": ErrorInfo(
            "schema-files", "Use `Array` inside types, and `Stream` only as the whole of a definition."
        ),
        "unguarded-recursion": ErrorInfo(
            "schema-files", "Put the recursion inside a record field, array element or variant payload."
        ),
        "growing-recursion": ErrorInfo(
            "schema-files", "Refer to the type inside itself with exactly its own parameters."
        ),
        "type-too-deep": ErrorInfo("schema-files", "Name the inner types with definitions of their own."),
        "schema-too-large": ErrorInfo(
            "schema-files",
            "Copy fewer fields by spreads (put the shared record in a field instead), use fewer instances of big generic types, or shorten the patterns.",
        ),
        "attribute-arguments": ErrorInfo(
            "schema-files",
            "Give the attribute only the arguments it takes: `@deprecated` takes none, or one short string.",
        ),
        "attribute-twice": ErrorInfo("schema-files", "Keep one of them."),
        "attribute-space": ErrorInfo(
            "schema-files", "Write the parenthesis right after the attribute's name, without a space."
        ),
        "attribute-on-spread": ErrorInfo("schema-files", "Put the attribute on the fields or tags in the spread type."),
        "rule-invalid": ErrorInfo(
            "schema-files",
            "Change the rule as the message says; for an ambiguous pattern, restructure it so that the text the message gives has one reading.",
        ),
        "rule-too-large": ErrorInfo(
            "schema-files",
            "Write the pattern so that fewer alternatives stay open at once (put what they share first, count from the start), or use fewer conditions; the message names the limit.",
        ),
        "rule-example": ErrorInfo(
            "schema-files", "Fix the rule, or the example: an `ok` value the rule accepts, a `bad` value it rejects."
        ),
        "unknown-module": ErrorInfo(
            "imports", "Fix the module's name; a former standard module is now a package, which the message names."
        ),
        "unknown-import": ErrorInfo("imports", "Import a type the module defines; the message lists them."),
        "duplicate-import": ErrorInfo("imports", "Import each name once."),
        "import-unavailable": ErrorInfo(
            "imports",
            "Compile the schema from its file, or with a resolver that loads its relative imports, or inline the types.",
        ),
        "import-not-found": ErrorInfo(
            "imports",
            "Give the package to the build (packages.md), or fix the path. For the former package `@haus-fmt/uuid`, import `std/uuid` instead (§13.2).",
        ),
        "import-outside-root": ErrorInfo(
            "imports",
            "Give the build a `root` option that contains both files (such as the repository's schema directory), or move the shared file inside the root; publish types used across projects as a schema package.",
        ),
        "import-version": ErrorInfo(
            "imports",
            "Give the build the major version the schema asks for, or update the import. An import names only the major version (`@1`); the minimum minor goes in your package manager's dependency range.",
        ),
        "import-cycle": ErrorInfo("imports", "Move the shared types to a file both import."),
        "duplicate-package": ErrorInfo(
            "imports",
            "Give one copy of the package: align the versions of the libraries that carry it. Don't give copies of the official packages: they are built in. On npm, a library declares the libraries of the schema packages its schema imports as `peerDependencies`.",
        ),
        "undeclared-package": ErrorInfo("imports", "Declare the package as a dependency in the wrapper."),
        "package-manifest": ErrorInfo(
            "imports", 'Write `{ name: "@org/name", version: "1.2.0" }`, in lowercase, with a full version.'
        ),
        "package-version": ErrorInfo("imports", "Release both with the same version: change them together."),
        "package-path": ErrorInfo(
            "imports",
            "A package is its `package.haus` and one `schema.haus`, and imports other packages by name (`import @org/name`); import a package by name from your own files too.",
        ),
        "package-name": ErrorInfo(
            "imports", "Publish the package under its manifest's name: make the `name` of `package.json` the same."
        ),
        "package-crate": ErrorInfo(
            "imports",
            "Set `links` to the library's name in `[package]`, and depend on schema package crates under their own names.",
        ),
        "package-install-script": ErrorInfo(
            "imports",
            "Remove the script: a schema package is its manifest and its schema (its rules are in the schema), and needs nothing run.",
        ),
        "package-files": ErrorInfo(
            "imports", "List `package.haus` and `schema.haus` in what the package manager ships."
        ),
        "package-wrapper": ErrorInfo("imports", "Fix the file so that its package manager can read it."),
        "codec-unreachable": ErrorInfo(
            "imports",
            "Give the codec's type a place of its own (a field), or decode the outer type yourself; the message names where the type occurs.",
        ),
        "file-too-large": ErrorInfo(
            "imports", "Split the schema into several files, or raise the limit if you trust the file."
        ),
        "too-many-files": ErrorInfo("imports", "Import fewer or smaller files, or raise the limit if you trust them."),
        "type-mismatch": ErrorInfo("decoding", "Write a value of the expected type; the message says which."),
        "not-an-integer": ErrorInfo("decoding", "Write the integer without a fraction or exponent."),
        "out-of-range": ErrorInfo(
            "decoding", "Write a value within the range, or use a larger type (`Int`, `Float64`, `Decimal`)."
        ),
        "missing-field": ErrorInfo(
            "decoding", "Add the field, or mark it optional in the schema with `?` after its name."
        ),
        "unknown-field": ErrorInfo("decoding", "Remove the field, fix its spelling, or add it to the schema."),
        "unknown-tag": ErrorInfo(
            "decoding", "Use one of the variant's tags, fix the spelling, or add the tag to the schema."
        ),
        "wrong-payload": ErrorInfo(
            "decoding",
            "Write the payload the schema gives the tag: none, one record, or its positional arguments; the message says which.",
        ),
        "invalid-time": ErrorInfo(
            "decoding",
            "Write the date or time as its type's rule says (spec/std/time.schema.haus); the message names the type.",
        ),
        "invalid-secret": ErrorInfo(
            "decoding", "Write a value of the secret's type; the value isn't shown, so check it where it comes from."
        ),
        "rule-rejected": ErrorInfo(
            "decoding",
            "Write a value the rule accepts: the rule, in the schema that defines the type, says which (its `by`, conditions and examples). To accept other values, use another type.",
        ),
        "codec-rejected": ErrorInfo(
            "decoding", "Write a value the application's codec accepts; the codec (its cause, in the error) says which."
        ),
        "cannot-encode": ErrorInfo(
            "decoding",
            "Pass a value of the host type the binding documents for the type. For a secret, encode with `revealSecrets` if the program means to write it.",
        ),
        "cyclic-value": ErrorInfo("decoding", "Break the cycle before encoding."),
        "value-changed": ErrorInfo(
            "decoding", "Don't change a value after it is built: build a new one from its parts."
        ),
        "step-budget": ErrorInfo(
            "decoding",
            "Change the composed decoder so that it decodes each value once; if there is none, report the bug to the binding.",
        ),
        "json-syntax": ErrorInfo("json", "Write valid JSON; the message says what was expected."),
        "unpaired-surrogate": ErrorInfo("json", "Write both halves of the surrogate pair, or the character itself."),
        "haus-json-form": ErrorInfo(
            "json",
            "Write the envelope with one of the forms of §16.2 in `_value`: a string, an array, or an object with `_num`, `_bytes`, `_rec`, or `_tag` (and `_args`). For ordinary JSON, read it with a schema or import it instead.",
        ),
        "haus-json-version": ErrorInfo("json", 'Read it with a newer version of haus, or write `"_haus": 1`.'),
        "haus-json-number": ErrorInfo("json", "Write the number's normalized literal (§2) as a string."),
        "haus-json-bytes": ErrorInfo("json", "Write the bytes as lowercase hex, two digits per byte."),
        "invalid-tag": ErrorInfo("json", "Start the tag with a capital letter and use only letters, digits and `_`."),
        "invalid-base64": ErrorInfo("json", "Write standard base64, with padding."),
        "missing-member": ErrorInfo("json", "Add the member the message names."),
        "unexpected-member": ErrorInfo("json", "Remove the member."),
        "no-json-form": ErrorInfo("json", "Rename the field, or use self-describing JSON."),
        "unknown-attribute": ErrorInfo("hints", "Check the spelling; attributes of a later version are fine."),
        "deprecated": ErrorInfo("hints", "Use what the deprecation note says instead."),
        "spread-drops-rule": ErrorInfo(
            "hints",
            "Use the type in a payload (`closed < Tcp Port | Socket String >`), or write a rule for the new type.",
        ),
        "uninhabited-type": ErrorInfo(
            "hints", "Make the field or payload that leads back to the type optional (`next?: Node`), or a `Maybe`."
        ),
        "unlisted-field": ErrorInfo(
            "hints", "Fix the spelling, add the field to the schema, or leave it if it is meant for newer readers."
        ),
        "unlisted-tag": ErrorInfo(
            "hints", "Fix the spelling, add the tag to the schema, or leave it if it is meant for newer readers."
        ),
        "unused-codec": ErrorInfo(
            "hints",
            "Fix the codec's id: the package's name and major version, and the type's name, as the schema imports them.",
        ),
    }
)
"""Every error code (spec §17), in the order of the catalogue."""
