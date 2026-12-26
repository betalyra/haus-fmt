"""Streams: values arrive in chunks split anywhere (the cases of the Rust and TypeScript readers)."""

from __future__ import annotations

import io
import os
import queue
import threading
import time
import tracemalloc
from collections.abc import Callable, Iterable, Iterator
from itertools import chain, repeat
from pathlib import Path
from typing import TypeVar

import pytest

import haus
from haus import Array, Limits, Number, String, Value, Variant

T = TypeVar("T")

SUITE = Path(__file__).resolve().parents[2] / "test-suite"


def chunked(data: bytes, size: int) -> list[Value]:
    """All values of `data`, read in chunks of `size` bytes."""
    return list(haus.parse_stream(data[at : at + size] for at in range(0, len(data), size)))


def read(text: str, reader: haus.StreamReader | None = None) -> list[Value]:
    """All values of `text`, pushed in one chunk."""
    reader = reader or haus.StreamReader()
    return reader.push(text) + reader.finish()


def suite(kind: str) -> list[Path]:
    return sorted((SUITE / kind).glob("*.haus"))


@pytest.mark.parametrize("path", suite("valid"), ids=lambda p: p.stem)
def test_any_chunking_gives_the_same_values(path: Path) -> None:
    data = path.read_bytes()
    whole = haus.parse_bytes(data)
    for size in [*range(1, 10), max(1, len(data))]:
        assert chunked(data, size) == whole, f"chunk size {size}"


@pytest.mark.parametrize("path", suite("invalid"), ids=lambda p: p.stem)
def test_invalid_input_is_rejected_in_any_chunking(path: Path) -> None:
    """With the error code of `NAME.error` (spec §17), as when the whole input is parsed."""
    data = path.read_bytes()
    code = path.with_suffix(".error").read_text("utf-8").strip()
    for size in [*range(1, 10), max(1, len(data))]:
        with pytest.raises(haus.HausSyntaxError) as e:
            chunked(data, size)
        assert e.value.code == code, f"chunk size {size}: {e.value.reason}"


def test_emits_each_value_as_soon_as_its_comma_arrives() -> None:
    r = haus.StreamReader()
    assert r.push(b"UserCreated { id: 1 ") == []
    assert r.push(b"}") == []  # a payload could still follow
    assert len(r.push(b",\nHeart")) == 1
    assert r.push(b"beat") == []
    assert r.finish() == [Variant("Heartbeat")]


def test_does_not_split_on_commas_inside_strings_comments_or_payloads() -> None:
    text = '"a,b", /* , */ Pair(1, 2), // ,\n"""\n  x,\n  """,'
    assert chunked(text.encode(), 1) == [
        String("a,b"),
        Variant("Pair", (Number("1"), Number("2"))),
        String("x,"),
    ]


def test_reads_comments_between_values_split_anywhere() -> None:
    text = (
        "// header, with a comma\nA { x: 1 }, // after A, [unbalanced\n"
        '/* block, with } and " and /* nested, */ */\nB(2),\n\n// before C\n'
        'C { s: "// not a comment" } /* before the comma */ ,\n// trailing comment, {'
    )
    whole = haus.parse_all(text)
    assert len(whole) == 3
    for k in range(len(text) + 1):
        r = haus.StreamReader()
        assert r.push(text[:k]) + r.push(text[k:]) + r.finish() == whole, f"split at {k}"


def test_errors_have_positions_in_the_whole_stream() -> None:
    r = haus.StreamReader()
    r.push(b"A,\nB,\n")
    with pytest.raises(haus.HausSyntaxError) as info:
        r.push(b"{ ok: true },")
    assert (info.value.line, info.value.column, info.value.offset) == (3, 7, 12)


def test_error_positions_match_parsing_the_whole_text() -> None:
    for text in ["1, 2, [3,, 4]", "A,\n  B { x: ] },", "1,\n2 3,", '"é", "😀" x', "1,\n\n,"]:
        with pytest.raises(haus.HausSyntaxError) as whole:
            haus.parse_all(text)
        with pytest.raises(haus.HausSyntaxError) as streamed:
            chunked(text.encode(), 1)
        assert (streamed.value.line, streamed.value.column) == (whole.value.line, whole.value.column), text


@pytest.mark.parametrize("text", ["1,,2", "1, ,2", "1,/*c*/,2", ",1", "1,\n// c\n,2", "\ufeff,1"])
def test_an_empty_item_is_reported_as_the_whole_text_parser_reports_it(text: str) -> None:
    """Code, message and place: `expected a value, found ','` at the second comma, in any chunking."""

    def report(e: haus.HausSyntaxError) -> tuple[object, ...]:
        return (e.code, e.reason, e.offset, e.line, e.column, e.expected, e.found)

    with pytest.raises(haus.HausSyntaxError) as whole:
        haus.parse_all(text)
    assert (whole.value.code, whole.value.found) == ("expected-value", "','")
    data = text.encode()
    for size in [1, 2, 3, len(data)]:
        with pytest.raises(haus.HausSyntaxError) as streamed:
            chunked(data, size)
        assert report(streamed.value) == report(whole.value), f"chunk size {size}"


def test_require_terminator_reports_a_cut_off_last_value() -> None:
    r = haus.StreamReader(require_terminator=True)
    assert len(r.push(b"1000,\n100")) == 1
    with pytest.raises(haus.HausSyntaxError, match="truncated") as info:
        r.finish()
    assert (info.value.line, info.value.column) == (2, 4)
    assert read("1, 2,\n// done\n", haus.StreamReader(require_terminator=True)) == [Number("1"), Number("2")]


def test_the_text_limit_bounds_memory_for_a_value_that_never_ends() -> None:
    hundred = Limits(max_text_length=100)
    r = haus.StreamReader(limits=hundred)
    with pytest.raises(haus.HausSyntaxError, match="value longer than 100"):
        r.push("[" + "1, " * 100)
    assert (
        len(read("[" + "1," * 48 + "11],", haus.StreamReader(limits=hundred))) == 1
    )  # 100 characters before the comma
    for start, more in (
        ("", "["),
        ("", "x"),
        ('"', "a"),
        ("//", "a"),
        ("/*", "/*"),
        ('"""\n', 'a"'),
        ('"', "\\"),
        ("", " "),
    ):
        with pytest.raises(haus.HausSyntaxError, match="value longer than 100"):
            next(haus.parse_stream(chain((start,), repeat(more)), limits=hundred))
    # Values that each are within the limit: a stream of any length.
    assert sum(1 for _ in haus.parse_stream(repeat('"a",', 1000), limits=hundred)) == 1000


def test_a_reader_holds_little_for_each_character() -> None:
    """Spec §7.1: at most 4 bytes for each character of the text limit, also when they arrive one by one."""
    n = 200_000
    r = haus.StreamReader(limits=Limits(max_text_length=n))
    tracemalloc.start()
    try:
        r.push('"')
        for _ in range(n - 2):
            r.push("\U0001f600".encode())
        held, _ = tracemalloc.get_traced_memory()
    finally:
        tracemalloc.stop()
    assert held < 4 * n * 1.3 + 100_000
    assert r.push('",') == [String("\U0001f600" * (n - 2))]


def test_an_error_ends_the_stream() -> None:
    r = haus.StreamReader()
    assert r.push("1, ?, 2,") == [Number("1")]
    for _ in range(2):
        with pytest.raises(haus.HausSyntaxError, match="found '\\?' at 1:4"):
            r.push("3,")
    with pytest.raises(haus.HausSyntaxError, match="found '\\?' at 1:4"):
        r.finish()


def test_values_before_a_source_that_fails_are_given() -> None:
    """Spec §6: then the source's own error, not `stream-truncated`."""

    def source() -> Iterator[bytes]:
        yield b"1, 2, 3"
        raise ConnectionResetError

    got: list[Value] = []
    with pytest.raises(ConnectionResetError):
        for v in haus.parse_stream(source(), require_terminator=True):
            got.append(v)
    assert got == [Number("1"), Number("2")]


@pytest.mark.parametrize("name", ["x", "Tax", "ax", "1x", "_x", "Xx", "/**/x", '"a"x', ")x"])
def test_a_quote_after_an_x_starts_a_byte_string_unless_the_x_ends_a_word(name: str) -> None:
    """Spec §6: in a byte string a backslash escapes nothing; `x\"\"\"` is an empty one and a quote."""
    bytes_ = name in ("x", "/**/x", '"a"x', ")x")
    text = name + '"\\", 2,'
    outcomes: set[tuple[object, ...]] = set()
    for chunks in ([text], list(text), *([text[:i], text[i:]] for i in range(1, len(text)))):
        r = haus.StreamReader()
        try:
            for c in chunks:
                r.push(c)
            outcomes.add(("open",))
        except haus.HausSyntaxError as e:
            outcomes.add((e.code, e.column))
    assert len(outcomes) == 1
    assert (("open",) in outcomes) == (not bytes_)


def test_limits_apply_to_each_value() -> None:
    r = haus.StreamReader(limits=Limits(max_number_length=5))
    assert r.push(b"12345,") == [Number("12345")]
    with pytest.raises(haus.HausSyntaxError, match="number literal longer than 5"):
        r.push(b" 123456,")


def test_utf8_split_across_chunks() -> None:
    assert chunked('"Olá 😀",'.encode(), 1) == [String("Olá 😀")]


def test_invalid_utf8_is_an_error_at_its_position() -> None:
    for data, position in [(b'1,\n"a\xff",', (2, 3)), (b'1, "\xc3', (1, 5)), (b"[\xe2\x82", (1, 2))]:
        with pytest.raises(haus.HausSyntaxError, match="invalid UTF-8") as info:
            chunked(data, 1)
        assert (info.value.line, info.value.column) == position


def test_bytes_and_text_chunks_mix() -> None:
    r = haus.StreamReader()
    assert r.push(b"1, ") + r.push("2, ") + r.push(b"3") + r.finish() == [Number("1"), Number("2"), Number("3")]
    r = haus.StreamReader()
    r.push(b'"\xc3')
    with pytest.raises(haus.HausSyntaxError, match="invalid UTF-8"):
        r.push('"')


def test_reads_from_files() -> None:
    assert list(haus.parse_stream(io.BytesIO(b"Some(1),\nNone,\nSome(3),\n"))) == [
        Variant("Some", (Number("1"),)),
        Variant("None"),
        Variant("Some", (Number("3"),)),
    ]
    assert list(haus.parse_stream(io.StringIO("[1], [2]"))) == [Array((Number("1"),)), Array((Number("2"),))]


def test_yields_the_values_before_an_error() -> None:
    values = haus.parse_stream([b"1, 2, ", b"]"])
    assert [next(values), next(values)] == [Number("1"), Number("2")]
    with pytest.raises(haus.HausSyntaxError, match="found ']'"):
        next(values)


def events(chunks: Iterable[bytes]) -> list[str]:
    """What a stream gives, in order: each value's canonical form, then the error's code and place."""
    out: list[str] = []
    try:
        for v in haus.parse_stream(chunks):
            out.append(haus.canonical(v))
    except haus.HausSyntaxError as e:
        out.append(f"{e.code} {e.line}:{e.column}")
    return out


@pytest.mark.parametrize(
    ("data", "want"),
    [
        (b"1, [2 3], \xff", ["1", "missing-comma 1:7"]),
        (b"1, 2, \xff 3 4,", ["1", "2", "invalid-utf8 1:7"]),
        (b"1, [2 3] \xff,", ["1", "invalid-utf8 1:10"]),
        (b"1, 2, ],", ["1", "2", "expected-value 1:7"]),
        (b'"a,b", ,1', ['"a,b"', "expected-value 1:8"]),
        (b"[1], T(2), #,", ["[1]", "T(2)", "expected-value 1:12"]),
        (b'1, "\xc3', ["1", "invalid-utf8 1:5"]),
    ],
)
def test_values_and_errors_come_in_order_however_the_input_is_cut(data: bytes, want: list[str]) -> None:
    """The values before an error first, and the first item's error, not that of an item after it."""
    assert events([data]) == want
    assert events(data[i : i + 1] for i in range(len(data))) == want
    for i in range(len(data)):
        assert events([data[:i], data[i:]]) == want, f"cut at {i}"


def test_push_returns_the_values_before_an_error_and_raises_it_next() -> None:
    r = haus.StreamReader()
    assert r.push(b"1, 2, [3 4], 5,") == [Number("1"), Number("2")]
    calls: tuple[Callable[[], object], ...] = (lambda: r.push(b"6,"), r.finish)
    for call in calls:
        with pytest.raises(haus.HausSyntaxError) as e:
            call()
        assert (e.value.code, e.value.column) == ("missing-comma", 10)


def test_values_before_a_failing_source() -> None:
    def source() -> Iterator[bytes]:
        yield b"1, 2,"
        raise OSError("connection lost")

    values = haus.parse_stream(source())
    assert [next(values), next(values)] == [Number("1"), Number("2")]
    with pytest.raises(OSError, match="connection lost"):
        next(values)


def within(seconds: float, f: Callable[[], T]) -> T:
    """`f()`, on a thread that is left behind if it blocks."""
    done: queue.Queue[T] = queue.Queue()
    threading.Thread(target=lambda: done.put(f()), daemon=True).start()
    return done.get(timeout=seconds)


@pytest.mark.parametrize(("text", "sent"), [(False, b"1,"), (False, b"1,\n"), (True, b"1,\n")])
def test_a_finished_value_does_not_wait_for_more(text: bool, sent: bytes) -> None:
    """From a pipe whose writer then waits for an answer: `read(n)` of a buffered file would wait for `n` bytes. In
    text mode, Python gives what has arrived by the line only."""
    receive, send = os.pipe()
    # The writer is closed first, so that a reader still waiting (the test fails) ends.
    with open(receive, "r" if text else "rb") as reader, open(send, "wb", buffering=0) as writer:
        values = haus.parse_stream(reader)
        writer.write(sent)
        assert within(10, lambda: next(values)) == Number("1")
        writer.write(b"[2],\n")
        assert within(10, lambda: next(values)) == Array((Number("2"),))
        writer.close()
        assert within(10, lambda: list(values)) == []


def test_a_pipe_that_says_it_is_seekable() -> None:
    """As on Windows, where `seekable()` is true for a pipe."""

    class Pipe(io.TextIOWrapper):
        def seekable(self) -> bool:
            return True

    receive, send = os.pipe()
    with Pipe(open(receive, "rb")) as reader, open(send, "wb", buffering=0) as writer:
        writer.write(b"1,\n")
        assert within(10, lambda: next(haus.parse_stream(reader))) == Number("1")
        writer.close()


def test_a_slash_at_the_end_is_an_error() -> None:
    for text in ["1 /", "/", "[1] /", "1, /"]:
        with pytest.raises(haus.HausSyntaxError):
            read(text)


def test_a_byte_order_mark_is_only_skipped_at_the_start() -> None:
    assert read("\ufeffA, B") == [Variant("A"), Variant("B")]
    assert chunked("\ufeffA, B".encode(), 1) == [Variant("A"), Variant("B")]
    for text in ["A,\ufeff", "A,\ufeff B, C", "\ufeff\ufeffA"]:
        with pytest.raises(haus.HausSyntaxError):
            read(text)


def test_push_after_finish_is_a_mistake() -> None:
    r = haus.StreamReader()
    r.finish()
    with pytest.raises(RuntimeError):
        r.push("1")


def test_many_values_in_one_chunk_take_linear_time() -> None:
    """Design review S17: dropping each value's text from the front of the buffer was quadratic."""
    text = "".join(f"{{ id: {i} }},\n" for i in range(200_000))
    started = time.perf_counter()
    values = haus.StreamReader().push(text.encode())
    assert len(values) == 200_000
    assert time.perf_counter() - started < 10


def test_a_large_value_in_small_chunks_takes_linear_time() -> None:
    text = "[" + "1, " * 300_000 + "]"
    started = time.perf_counter()
    r = haus.StreamReader()
    for at in range(0, len(text), 7):
        r.push(text[at : at + 7])
    [value] = r.finish()
    assert isinstance(value, Array)
    assert len(value.items) == 300_000
    assert time.perf_counter() - started < 10
