"""The std/time fuzzing runner (fuzz/README.md): `time_runner.py FILE` reads
lines `TYPE HEX` (the text as hex-encoded UTF-8) and prints one line each:
`ok` if the text is a valid value of the std/time type, `no` if not. The rules
are std/time's own (spec/std/time.schema.haus), checked by the rule engine."""

from __future__ import annotations

import sys
from functools import cache
from pathlib import Path

from haus import String, Variant
from haus._std import STD_TIME_TYPES
from haus.schema import HausDecodeError, Schema, compile_schema


@cache
def schema() -> Schema:
    """A type `A<T>` for each std/time type `T`."""
    names = ", ".join(STD_TIME_TYPES)
    return compile_schema(f"import std/time ({names})\n" + "".join(f"type A{t} = {t}\n" for t in STD_TIME_TYPES))


def check(type_name: str, text: str) -> str | None:
    """Why `text` is no value of the std/time type `type_name`, or None."""
    try:
        schema().decode(f"A{type_name}", Variant(type_name, (String(text),)))
    except HausDecodeError as e:
        return e.reason
    except KeyError:
        return f"{type_name} is not a std/time type"
    return None


def result(line: str) -> str:
    type_name, _, hex_text = line.partition(" ")
    try:
        text = bytes.fromhex(hex_text).decode("utf-8")
    except (ValueError, UnicodeDecodeError):
        return "err invalid UTF-8"
    return "ok" if check(type_name, text) is None else "no"


def main() -> None:
    match sys.argv[1:]:
        case [file]:
            pass
        case _:
            sys.exit("usage: time_runner.py FILE")
    out = sys.stdout
    out.reconfigure(encoding="utf-8", newline="\n")  # type: ignore[union-attr]
    lines = Path(file).read_text("utf-8").splitlines()
    out.write("".join(result(line) + "\n" for line in lines if line))


if __name__ == "__main__":
    main()
