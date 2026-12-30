"""The Python runner of the build, import and string-API fuzzers (fuzz/README.md).

`api_runner.py --build FILE`: each line builds a value with the constructors
(spec §11, "Values built in code"; fuzz/README.md, "Values built in code" has the instructions) and
writes it: `err CODE` if a constructor rejects it, else `ok C H W`, the
canonical form (hex of UTF-8), the hash and the compact writer's text (hex),
each `!CODE` if it fails. Text is hex of generalized UTF-8: a lone surrogate's
three bytes are that surrogate in a `str`.

`api_runner.py --imports FILE`: each line is `ENTRY ROOT` (hex of UTF-8; ROOT
`-` for none), loaded with `haus.schema.load_schema` and no packages: `ok OWN
IMPORTED` (type names, sorted, joined by `,`; `-` for none) or `err CODE`.

`api_runner.py --strings FILE`: each line is `KIND HEX`, a `str` as hex of its
UTF-16 code units, through the APIs that take a `str` (fuzz/README.md, "String APIs"
has the kinds and outcomes).
"""

from __future__ import annotations

import sys
from collections.abc import Callable
from functools import partial
from pathlib import Path

import haus
from haus.schema import HausSchemaFileError, compile_schema, load_schema


def text(h: str) -> str:
    return bytes.fromhex(h).decode("utf-8", "surrogatepass")


def code(e: BaseException) -> str:
    c = getattr(e, "code", None)
    if isinstance(c, str):
        return c
    raise e


# ── --build ──────────────────────────────────────────────────


def build(tokens: list[str]) -> haus.Value:
    """The value the tokens describe, parts first; without recursion, as a tree may be deep."""
    # The containers not yet full: how many parts each takes, its parts, and what makes it of them.
    open_: list[tuple[int, list[haus.Value], Callable[[list[haus.Value]], haus.Value]]] = []
    keys: list[str] = []
    for token in tokens:
        kind, *rest = token.split(":")
        value: haus.Value | None = None
        match kind:
            case "k":
                keys.append(text(rest[0]))
                continue
            case "n":
                value = haus.Number(text(rest[0]))
            case "s":
                value = haus.String(text(rest[0]))
            case "b":
                value = haus.Bytes(bytes.fromhex(rest[0]))
            case "a":
                open_.append((int(rest[0]), [], haus.Array))
            case "r":
                open_.append((int(rest[0]), [], lambda fields: record(keys, fields)))
            case "v":
                open_.append((int(rest[1]), [], partial(haus.Variant, text(rest[0]))))
            case _:
                raise ValueError(f"bad token {token}")
        if value is not None:
            if not open_:
                return value
            open_[-1][1].append(value)
        while len(open_[-1][1]) == open_[-1][0]:
            _, parts, make = open_.pop()
            value = make(parts)
            if not open_:
                return value
            open_[-1][1].append(value)
    raise ValueError("the tokens end inside a value")


def record(keys: list[str], fields: list[haus.Value]) -> haus.Value:
    """The record of the last `len(fields)` keys, which it takes from `keys`."""
    at = len(keys) - len(fields)
    mine = keys[at:]
    del keys[at:]
    return haus.Record(list(zip(mine, fields, strict=True)))


def attempt(f: Callable[[], str]) -> str:
    try:
        return f()
    except haus.HausError as e:
        return "!" + code(e)


def build_line(line: str) -> str:
    try:
        v = build(line.split())
    except haus.HausError as e:
        return "err " + code(e)
    canon = attempt(lambda: haus.canonical(v).encode("utf-8").hex())
    digest = attempt(lambda: haus.hash(v))
    written = attempt(lambda: haus.stringify(v, style="compact").encode("utf-8").hex())
    return f"ok {canon} {digest} {written}"


# ── --imports ────────────────────────────────────────────────


def import_line(line: str) -> str:
    entry, root = line.split(" ")
    try:
        schema = load_schema(text(entry), root=None if root == "-" else text(root))
    except HausSchemaFileError as e:
        return "err " + code(e)
    own = sorted(d.name for d in schema.file.definitions)
    imported = sorted(schema.file.imported)
    return f"ok {','.join(own) or '-'} {','.join(imported) or '-'}"


# ── --strings ────────────────────────────────────────────────


def utf16(h: str) -> str:
    return bytes.fromhex(h).decode("utf-16-be", "surrogatepass")


def placed(e: BaseException) -> str:
    return f"err {getattr(e, 'line', 0)} {getattr(e, 'column', 0)} {code(e)}"


def write(make: Callable[[], haus.Value]) -> str:
    try:
        v = make()
    except haus.HausError as e:
        return "!" + code(e)

    def one(f: Callable[[], object]) -> str:
        try:
            f()
        except haus.HausError as e:
            return code(e)
        return "ok"

    ops = [lambda: haus.canonical(v), lambda: haus.hash(v), lambda: haus.stringify(v, style="compact")]
    return "/".join(one(f) for f in ops)


def strings_line(line: str) -> str:
    kind, _, h = line.partition(" ")
    s = utf16(h)
    try:
        if kind == "P":
            return "ok " + (",".join(haus.canonical(v).encode("utf-8").hex() for v in haus.parse_all(s)) or "-")
        if kind == "F":
            return "ok " + haus.format(s, style="pretty").encode("utf-8").hex()
        if kind == "S":
            compile_schema(s)
            return "ok"
        if kind == "J":
            try:
                return "ok " + haus.canonical(haus.import_json(s)).encode("utf-8").hex()
            except haus.HausError as e:
                return "err " + code(e)
        if kind == "W":
            parts = [
                write(lambda: haus.String(s)),
                write(lambda: haus.Record([(s, haus.Number("1"))])),
                write(lambda: haus.Variant(s)),
            ]
            return "ok " + " ".join(parts)
    except haus.HausError as e:
        return placed(e)
    raise ValueError(f"bad kind {kind}")


def main() -> None:
    modes = {"--build": build_line, "--imports": import_line, "--strings": strings_line}
    match sys.argv[1:]:
        case [mode, file] if mode in modes:
            one = modes[mode]
        case _:
            sys.exit("usage: api_runner.py --build|--imports|--strings FILE")
    out = sys.stdout
    out.reconfigure(encoding="utf-8", newline="\n", errors="backslashreplace")  # type: ignore[union-attr]
    for line in Path(file).read_text("utf-8").splitlines():
        if line:
            try:
                result = one(line)
            except Exception as e:  # any other exception is a finding, reported on its line
                result = f"crash {type(e).__name__}: {e}"
            out.write(result.replace("\n", " ").replace("\r", " ") + "\n")


if __name__ == "__main__":
    main()
