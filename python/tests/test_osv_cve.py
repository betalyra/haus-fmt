"""Regression tests for historical peer-parser CVE patterns from OSV:
- CVE-2026-33349 (fast-xml-parser): 0 limits must not be treated as falsy/unset
- CVE-2026-18401 / 68494 (jackson-core): 1-byte chunked streaming numbers respect limits
- CVE-2026-89425 / CVE-2025-49128 (jackson-core): huge invalid tokens stay bounded & redacted in Secret
- CVE-2026-111189 (orjson): released memoryview after parse_bytes causes no crash or corruption
"""

from __future__ import annotations

import time

import pytest

import haus
from haus import HausError, HausSyntaxError, Limits, StreamReader
from haus.schema import compile_schema


def _code(fn) -> str:
    with pytest.raises(HausError) as exc:
        fn()
    return exc.value.code


def test_zero_limits_are_enforced_literally() -> None:
    """CVE-2026-33349: 0 limits must never fall back to defaults."""
    assert haus.parse("1", limits=Limits(max_depth=0)).text == "1"
    assert _code(lambda: haus.parse("[]", limits=Limits(max_depth=0))) == "nesting-too-deep"
    assert _code(lambda: haus.parse("{}", limits=Limits(max_depth=0))) == "nesting-too-deep"
    assert _code(lambda: haus.import_json("[]", limits=Limits(max_depth=0))) == "nesting-too-deep"

    assert haus.parse('"ok"', limits=Limits(max_number_length=0)).value == "ok"
    assert _code(lambda: haus.parse("0", limits=Limits(max_number_length=0))) == "number-too-long"
    assert _code(lambda: haus.import_json("0", limits=Limits(max_number_length=0))) == "number-too-long"

    assert haus.parse("1e0", limits=Limits(max_exponent=0)).text == "1e0"
    assert _code(lambda: haus.parse("1e1", limits=Limits(max_exponent=0))) == "exponent-too-large"
    assert _code(lambda: haus.import_json("1e1", limits=Limits(max_exponent=0))) == "exponent-too-large"

    assert haus.parse_all("", limits=Limits(max_text_length=0)) == []
    assert _code(lambda: haus.parse("1", limits=Limits(max_text_length=0))) == "text-too-long"
    assert _code(lambda: haus.import_json("1", limits=Limits(max_text_length=0))) == "text-too-long"


def test_chunked_streaming_numbers_respect_limits() -> None:
    """CVE-2026-18401 / 68494: 1-byte chunked unterminated numbers fail promptly at limits."""
    reader = StreamReader(limits=Limits(max_text_length=32, max_number_length=10))
    fed = 0
    err_code = None
    for _ in range(500):
        fed += 1
        try:
            reader.push("9")
        except HausSyntaxError as exc:
            err_code = exc.code
            break
    assert err_code == "text-too-long"
    assert fed <= 34

    for text in ("9" * 11 + ",", "9" * 11, "0x" + "f" * 11 + ","):
        r = StreamReader(limits=Limits(max_text_length=1000, max_number_length=10))
        with pytest.raises(HausSyntaxError) as exc:
            for ch in text:
                r.push(ch)
            r.finish()
        assert exc.value.code == "number-too-long"


def test_huge_invalid_token_error_is_bounded_and_secret_redacted() -> None:
    """CVE-2026-89425 / CVE-2025-49128: huge invalid tokens stay bounded and leak nothing inside Secret."""
    huge = "a" * 1_000_000
    t0 = time.monotonic()
    with pytest.raises(HausSyntaxError) as exc:
        haus.parse(f"{{ {huge}: 1, {huge}: 2 }}")
    assert time.monotonic() - t0 < 1.0
    assert len(str(exc.value)) < 512

    root = compile_schema("type R = { s: Secret Int }")["R"]
    secret_tag = "SecretToken" + "x" * 100_000
    with pytest.raises(HausError) as dec:
        root.parse(f"{{ s: {secret_tag} }}")
    assert "SecretToken" not in str(dec.value)
    assert len(str(dec.value)) < 512


def test_mutating_bytearray_after_parse_bytes() -> None:
    """CVE-2026-111189: parsed values do not retain references to a caller's mutable buffer."""
    buf = bytearray(b'{ a: "hello", b: x"deadbeef", c: 12345 }')
    (val,) = haus.parse_bytes(buf)
    buf[:] = b"\x00" * len(buf)
    fields = dict(val.fields)
    assert fields["a"].value == "hello"
    assert fields["b"].data == bytes.fromhex("deadbeef")
    assert fields["c"].text == "12345"
