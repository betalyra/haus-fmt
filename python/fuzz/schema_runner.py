"""The schema decoding fuzzing runner (fuzz/README.md, "Schema decoding"):
`schema_runner.py FILE` reads lines `SUITE TYPE HEX` (a value's haus text as
hex-encoded UTF-8), decodes the value with the named type of the suite's
schema file (test-suite/schema or fuzz/schema), encodes the result, and prints
one line each: `ok <canonical form>` or `err <place> <code> <reason>`, the
place of the error in the value (`$.items[2].price`) and its code (spec §17;
`-` for an input that isn't one value). Encoding what was decoded must work
(spec §15), so an encode error is printed as `crash …`.

`schema_runner.py --compare FILE` also decodes each line with the native core
switched off (README.md, "The native core"): from the text (`SchemaType.parse`)
and from the parsed value (`decode`), with the default limits, with small ones
and with a small step budget. The results (host values, their classes, a
secret's value, a float's bits) or errors (code, message, place) must be the
same both ways; a difference is printed as `crash native …`."""

from __future__ import annotations

import struct
import sys
from collections.abc import Callable
from pathlib import Path
from typing import cast

import haus
from haus import Limits, Value, _accel  # pyright: ignore[reportPrivateUsage]
from haus.schema import (
    HausDecodeError,
    HausEncodeError,
    Nothing,
    Schema,
    SchemaType,
    Secret,
    Some,
    Tagged,
    Unknown,
    compile_schema,
    format_path,
)

ROOT = Path(__file__).resolve().parents[2]
SCHEMA_DIRS = (ROOT / "test-suite" / "schema", ROOT / "fuzz" / "schema")
SMALL = Limits(max_depth=3, max_number_length=12, max_exponent=40, max_string_length=8, max_nodes=24)


def schemas() -> dict[str, Schema]:
    """Every schema file of the fuzzer, by suite name."""
    return {
        p.name.removesuffix(".schema.haus"): compile_schema(p.read_text("utf-8"))
        for d in SCHEMA_DIRS
        for p in sorted(d.glob("*.schema.haus"))
    }


def outcome(compiled: dict[str, Schema], line: str) -> str:
    suite, type_name, hex_text = line.split(" ")
    schema = compiled.get(suite)
    if schema is None or type_name not in schema:
        return f"crash no type {suite}.{type_name}"
    try:
        values = haus.parse_bytes(bytes.fromhex(hex_text))
    except haus.HausSyntaxError as e:
        return f"err $ - not a single value: {e}"
    if len(values) != 1:
        return "err $ - not a single value"
    t = schema[type_name]
    try:
        decoded = t.decode(values[0])
    except HausDecodeError as e:
        return f"err {format_path(e.path)} {e.code} {e.reason}"
    try:
        return "ok " + haus.canonical(t.encode(decoded, reveal_secrets=True))
    except HausEncodeError as e:
        return f"crash encoding failed: {e}"


def host(x: object) -> object:
    """Everything about a decoded value, a secret's value and a float's bits included."""
    t = type(x)
    if t is Secret:
        return ("Secret", host(cast("Secret[object]", x).expose()))
    if t is Some:
        return ("Some", host(cast("Some[object]", x).value))
    if t is Nothing:
        return ("Nothing",)
    if t is Tagged:
        return ("Tagged", cast("Tagged", x).tag, host(cast("Tagged", x).payload))
    if t is Unknown:
        return ("Unknown", haus.canonical(cast("Unknown", x).value))
    if t is dict:
        return ("dict", tuple((k, host(v)) for k, v in cast("dict[str, object]", x).items()))
    if t is tuple:
        return ("tuple", tuple(host(v) for v in cast("tuple[object, ...]", x)))
    if t is float:
        return ("float", struct.pack(">d", cast("float", x)))
    if isinstance(x, Value):
        return ("Value", type(x).__name__, haus.canonical(x))
    return (t.__name__, x)


def result(f: Callable[[], object]) -> object:
    try:
        return host(f())
    except haus.HausError as e:
        return ("error", type(e).__name__, str(e), e.to_json())


def differences(t: SchemaType, text: str, value: Value) -> str | None:
    """Where the native core and the pure code decode `text` and `value` differently, if anywhere."""
    steps = len(text) % 40
    runs: list[tuple[str, Callable[[], object]]] = [
        ("parse", lambda: t.parse(text)),
        ("decode", lambda: t.decode(value)),
        ("parse small", lambda: t.parse(text, limits=SMALL)),
        ("decode small", lambda: t.decode(value, limits=SMALL)),
        (f"parse {steps} steps", lambda: t.parse(text, max_steps=steps)),
    ]
    native = _accel.native
    for name, run in runs:
        fast = result(run)
        _accel.native = None
        try:
            slow = result(run)
        finally:
            _accel.native = native
        if fast != slow:
            return f"{name}: native {fast!r} pure {slow!r}"[:600]
    return None


def compared(compiled: dict[str, Schema], line: str) -> str:
    out = outcome(compiled, line)
    if out.startswith("crash"):
        return out
    suite, type_name, hex_text = line.split(" ")
    try:
        text = bytes.fromhex(hex_text).decode("utf-8")
        _accel.native, native = None, _accel.native
        try:
            values = haus.parse_all(text)
        finally:
            _accel.native = native
    except (UnicodeDecodeError, haus.HausSyntaxError):
        return out
    if len(values) == 1 and (diff := differences(compiled[suite][type_name], text, values[0])) is not None:
        return f"crash native {diff}"
    return out


def main() -> None:
    match sys.argv[1:]:
        case [file]:
            run = outcome
        case ["--compare", file]:
            if _accel.native is None:
                sys.exit("schema_runner.py --compare: the native core isn't loaded")
            run = compared
        case _:
            sys.exit("usage: schema_runner.py [--compare] FILE")
    compiled = schemas()
    out = sys.stdout
    out.reconfigure(encoding="utf-8", newline="\n")  # type: ignore[union-attr]
    for line in Path(file).read_text("utf-8").splitlines():
        if line:
            out.write(run(compiled, line).replace("\n", " ") + "\n")


if __name__ == "__main__":
    main()
