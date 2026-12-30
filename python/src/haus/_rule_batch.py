"""The batch format of the rule language (test-suite/rules/formats.md, Appendix A): a testing interface, not a feature.

`section` gives the output lines for one rules file and its cases; the runner
(`python/fuzz/rule_runner.py DIR N`) reads the files and prints them.
"""

from __future__ import annotations

import re
from collections.abc import Callable
from functools import cache, partial

from ._error_codes import ERROR_CODES, ErrorCode
from ._errors import HausDecodeError, HausSyntaxError, format_path
from ._host import Tagged
from ._schema_file import HausSchemaFileError, SchemaFile, read_rules_file
from .schema import Schema, from_schema_file

_HEX_DIGITS = re.compile(r"[0-9a-f]*")
NOT_A_TYPE = "not a type of these rules"


def _hex(text: str) -> str:
    return text.encode("utf-8").hex()


def load_code(e: HausSchemaFileError) -> str:
    """The code a runner prints for a rules file that doesn't load (Appendix A): the errors of comments, whitespace
    and strings, and an example beyond the depth or the exponent limit, are `schema-syntax`."""
    if e.code in ("nesting-too-deep", "exponent-too-large") or (
        e.code != "invalid-utf8" and ERROR_CODES[e.code].category == "syntax"
    ):
        return "schema-syntax"
    return e.code


def section(key: str, rules: bytes, cases: str) -> list[str]:
    """The output for `k.rules` and `k.cases`, `key` being `k` in five digits."""
    try:
        text = rules.decode("utf-8")
    except UnicodeDecodeError:
        return [f"{key} load err invalid-utf8"]
    try:
        file, core_error = read_rules_file(text)
    except HausSchemaFileError as e:
        return [f"{key} load err {load_code(e)}"]
    lines = (line.removesuffix("\r") for line in cases.split("\n"))
    counted = [line for line in lines if line.strip()]
    decoders: Callable[[], Schema] = cache(lambda: from_schema_file(file))
    if core_error is not None:  # the file's types don't compile: every `=` line gives the code (Appendix A)
        decoders = partial(_not_compiled, core_error)
    return [f"{key} load ok", *(f"{key} {i} {case(file, line, decoders)}" for i, line in enumerate(counted))]


def _not_compiled(code: ErrorCode) -> Schema:
    raise HausSchemaFileError("the file's types don't compile", 0, 0, 0, code)


def case(file: SchemaFile, line: str, decoders: Callable[[], Schema]) -> str:
    """The outcome of one case line: `ok`, `no HEX`, `at PATH HEX` or `err CODE`."""
    fields = line.split(" ")
    first, hex_text = fields[0], fields[1] if len(fields) > 1 else ""
    if len(hex_text) % 2 or not _HEX_DIGITS.fullmatch(hex_text):
        return "err bad-hex"
    try:
        text = bytes.fromhex(hex_text).decode("utf-8")
    except UnicodeDecodeError:
        return "err invalid-utf8"
    prefix = first[:1] if first[:1] in ("@", "=") else ""
    name = first[len(prefix) :]
    if name not in {d.name for d in file.definitions}:
        return f"no {_hex(NOT_A_TYPE)}"
    if prefix == "=":
        return whole_value(decoders, name, text)
    rule = file.rules.get(name)
    if rule is None:
        return "ok"
    try:
        message = rule.check_tag(text) if prefix == "@" else rule.check(Tagged(name, (text,)))
    except (IndexError, TypeError, AssertionError):
        # Outside Appendix A's scope: a case whose clause binds more than one String (`T String Int8`).
        return "err out-of-scope"
    return "ok" if message is None else f"no {_hex(message)}"


def whole_value(decoders: Callable[[], Schema], name: str, text: str) -> str:
    """An `=TYPE` line: the value's haus text decoded with the type as a schema binding does, every rule included,
    stopping at the first error: `no` for the type's own rule (at `$`), `at PATH` for a part's, `err CODE` else."""
    try:
        schema = decoders()
    except HausSchemaFileError as e:
        return f"err {e.code}"
    if name not in schema:
        return "err unknown-type"  # a generic type has no decoder of its own
    t = schema[name]
    try:
        t.parse(text)
    except HausSyntaxError as e:
        return f"err {e.code}"
    except HausDecodeError as e:
        if e.code != "rule-rejected":
            return f"err {e.code}"
        if e.type == t.id and not e.path:
            return f"no {_hex(e.reason)}"
        return f"at {format_path(e.path)} {_hex(e.reason)}"
    return "ok"
