"""The rule runners.

`rule_runner.py DIR N`: the batch format of the rule language (test-suite/rules/formats.md, Appendix A), for the
rules conformance suite (`node test-suite/rules/check.ts -- python3 python/fuzz/rule_runner.py`)
and the differential fuzzer. For each `k` below `N`, `DIR/k.rules` is read as a schema file with
rules, and each line of `DIR/k.cases` (`TYPE HEX`, `@TYPE HEX`, `=TYPE HEX`) checked with it.

`rule_runner.py FILE` (fuzz/README.md, "Rules"): reads lines `TYPE HEX` (a value's haus text as
hex-encoded UTF-8), decodes the value with its type, built into `haus` with its rule in the rule
language (Money and Currency of @haus-fmt/money, LatLng and BBox of @haus-fmt/geo, Url, Email, Ipv4, Ipv6
and Ip of @haus-fmt/net, Uuid of std/uuid), encodes the result, and prints one line each:
`ok <canonical form>` or `err <place> <code> <reason>` (`-` for an input that isn't one value). Encoding what
was decoded must work, so an encode error is printed as `crash …`.
"""

from __future__ import annotations

import sys
from pathlib import Path
from typing import TextIO

# The binding beside this file, so that plain `python3 python/fuzz/rule_runner.py` runs it.
sys.path.insert(0, str(Path(__file__).resolve().parents[1] / "src"))

import haus
from haus._rule_batch import section
from haus.schema import HausDecodeError, HausEncodeError, SchemaType, format_path

# ── the batch format (test-suite/rules/formats.md, Appendix A) ──────────────


def run_batch(directory: Path, count: int, out: TextIO) -> None:
    for k in range(count):
        key = f"{k:05d}"
        cases = directory / f"{key}.cases"
        lines = section(
            key, (directory / f"{key}.rules").read_bytes(), cases.read_text("utf-8") if cases.exists() else ""
        )
        out.write("".join(line + "\n" for line in lines))
        out.flush()


# ── the official packages' and std/uuid's rules (fuzz/README.md, "Rules") ────


def schemas() -> dict[str, SchemaType]:
    """Each type with a rule, from the official packages and std/uuid, built in, with their rules."""
    s = haus.compile(
        "import @haus-fmt/money (Money, Currency)\nimport @haus-fmt/geo (LatLng, BBox)\n"
        "import @haus-fmt/net (Url, HttpUrl, Email, Ipv4, Ipv6, Ip)\nimport std/uuid (Uuid)"
    )
    names = ("Money", "Currency", "LatLng", "BBox", "Url", "HttpUrl", "Email", "Ipv4", "Ipv6", "Ip", "Uuid")
    return {name: s[name] for name in names}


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
    out = sys.stdout
    out.reconfigure(encoding="utf-8", newline="\n")  # type: ignore[union-attr]
    match sys.argv[1:]:
        case [directory, count] if count.isdigit():
            run_batch(Path(directory), int(count), out)
        case [file]:
            types = schemas()
            for line in Path(file).read_text("utf-8").splitlines():
                if line:
                    out.write(outcome(types, line).replace("\n", " ").replace("\r", " ") + "\n")
        case _:
            sys.exit("usage: rule_runner.py DIR N | rule_runner.py FILE")


if __name__ == "__main__":
    main()
