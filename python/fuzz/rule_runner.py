"""The rule fuzzing runner (fuzz/README.md, "Rules"): `rule_runner.py FILE`
reads lines `TYPE HEX` (a value's haus text as hex-encoded UTF-8), decodes the
value with the type of its official package, built into `haus` with its rule
(iso for Money and Currency, wgs84 for LatLng and BBox, rfc9562 for Uuid),
encodes the result, and prints one line each: `ok <canonical form>` or
`err <place> <code> <reason>` (`-` for an input that isn't one value). Encoding
what was decoded must work, so an encode error is printed as `crash …`."""

from __future__ import annotations

import sys
from pathlib import Path

import haus
from haus.schema import HausDecodeError, HausEncodeError, SchemaType, format_path


def schemas() -> dict[str, SchemaType]:
    """Each type with a rule, from the official packages built in, with their rules."""
    s = haus.compile(
        "import @haus-fmt/money (Money, Currency)\nimport @haus-fmt/geo (LatLng, BBox)\nimport @haus-fmt/uuid (Uuid)"
    )
    return {name: s[name] for name in ("Money", "Currency", "LatLng", "BBox", "Uuid")}


def outcome(types: dict[str, SchemaType], line: str) -> str:
    type_name, _, hex_text = line.partition(" ")
    t = types.get(type_name)
    if t is None:
        return f"crash no type {type_name}"
    try:
        values = haus.parse_bytes(bytes.fromhex(hex_text))
    except haus.HausSyntaxError as e:
        return f"err $ - not a single value: {e}"
    if len(values) != 1:
        return "err $ - not a single value"
    try:
        decoded = t.decode(values[0])
    except HausDecodeError as e:
        return f"err {format_path(e.path)} {e.code} {e.reason}"
    try:
        return "ok " + haus.canonical(t.encode(decoded))
    except HausEncodeError as e:
        return f"crash encoding failed: {e}"


def main() -> None:
    match sys.argv[1:]:
        case [file]:
            pass
        case _:
            sys.exit("usage: rule_runner.py FILE")
    types = schemas()
    out = sys.stdout
    out.reconfigure(encoding="utf-8", newline="\n")  # type: ignore[union-attr]
    for line in Path(file).read_text("utf-8").splitlines():
        if line:
            out.write(outcome(types, line).replace("\n", " ").replace("\r", " ") + "\n")


if __name__ == "__main__":
    main()
