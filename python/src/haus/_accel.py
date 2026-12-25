"""The switch between the native core and the pure Python code.

The native wheels of haus-fmt hold `haus._native`, compiled from python/native/ (Rust, with the Rust
crate's parser and formatter): it parses, formats, writes values and gives their canonical form, and
decodes with a schema (`SchemaType.parse` and `decode`, _decode.py) into the same host values. The
pure wheel, and the sources, don't: there `native` is None, and everything runs as pure Python.
Setting the environment variable `HAUS_PURE=1` before haus is imported does the same with a native
wheel installed (the tests run both ways).

The native core never decides an error. Each of its functions returns the result the pure code
would, or None: for text that isn't valid haus (or that it leaves to the pure code, such as nesting
deeper than the Rust parser's 256 levels), and for anything but values as the constructors build
them. The caller then runs the pure code, which raises its error with its code, message and position.
"""

from __future__ import annotations

import importlib
import os
from typing import Protocol, cast

from ._host import Nothing, Secret, Some, Tagged, Unknown
from ._value import Array, Bytes, Number, Record, String, Value, Variant


class NativeCore(Protocol):
    """What `haus._native` offers (python/native/src/lib.rs). The limits are those of a `Limits`, as
    `native_limits` in _parser.py passes them."""

    def setup(
        self,
        number: type[Number],
        string: type[String],
        bytes: type[Bytes],
        array: type[Array],
        record: type[Record],
        variant: type[Variant],
        /,
    ) -> None: ...

    def parse(
        self, text: str, max_depth: int, max_number_length: int, max_exponent: int, max_text_length: int, /
    ) -> list[Value] | None: ...

    def format(
        self,
        text: str | bytes,
        style: str,
        indent: int,
        width: int,
        stream: bool,
        max_depth: int,
        max_number_length: int,
        max_exponent: int,
        max_text_length: int,
        /,
    ) -> str | None: ...

    def has_comments(
        self,
        text: str | bytes,
        max_depth: int,
        max_number_length: int,
        max_exponent: int,
        max_text_length: int,
        /,
    ) -> bool | None: ...

    def canonical(self, value: Value, /) -> str | None: ...

    def setup_schema(
        self,
        some: type[Some[object]],
        nothing: type[Nothing],
        tagged: type[Tagged],
        unknown: type[Unknown],
        secret: type[Secret[object]],
        /,
    ) -> None: ...

    def schema_plan(self, nodes: list[tuple[object, ...]], /) -> object | None:
        """The native plan of a type (`_plan_nodes` in _decode.py), or None if the native core doesn't decode it."""
        ...

    def schema_parse(
        self,
        plan: object,
        text: str,
        max_depth: int,
        max_number_length: int,
        max_exponent: int,
        max_text_length: int,
        /,
    ) -> object | None: ...

    def schema_decode(self, plan: object, value: Value, max_depth: int, /) -> object | None: ...

    def stringify(
        self,
        values: tuple[Value, ...],
        style: str,
        indent: int,
        width: int,
        stream: bool,
        max_text_length: int,
        file: bool,
        /,
    ) -> str | None:
        """`stringify_all`, or with `file` false one value without the line break after it."""
        ...


def _load() -> NativeCore | None:
    if os.environ.get("HAUS_PURE", "") not in ("", "0"):
        return None
    try:
        module = importlib.import_module(f"{__package__}._native")
    except ImportError:
        return None
    core = cast(NativeCore, module)
    core.setup(Number, String, Bytes, Array, Record, Variant)
    core.setup_schema(Some, Nothing, Tagged, Unknown, Secret)
    return core


native = _load()
"""`haus._native` if it is installed and not switched off (`HAUS_PURE=1`), else None."""
