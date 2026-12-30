"""The fuzzing runner (fuzz/README.md): `runner.py [--stream | --canonical] DIR N`
parses DIR/00000.haus … DIR/{N-1}.haus and prints one line each: `ok <values>`
in the test-suite JSON encoding, or `err <line> <column> <code> <reason>` (the
error code of spec §17).
With `--stream`, each file goes through the stream reader in chunks (see
`chunks`); with `--canonical`, `ok` is followed by the canonical form of each
value (spec §12) as a JSON array of strings.

The formatter fuzzer's modes (`main.ts --format`):

- `--format STYLE --indent N --width N`: `ok` and `haus.format`'s output as a JSON string;
- `--write STYLE --indent N --width N`: `ok {"values": [...], "file": ...}`, each value written
  alone by `haus.stringify` and all of them by `haus.stringify_all`, as JSON strings; a value
  that can't be written is `err 0 0 <code> <reason>`.

Either takes `--stream` after the width: the file is a stream (spec §11), so `haus.format` and
`haus.stringify_all` put a comma after a single item too.

`--stream-stdin` reads one stream from standard input through `haus.parse_stream`, drops each
value, and prints `ok COUNT` (the timing suite's flat-memory check).

`--limits FILE` is the limits fuzzer's mode (fuzz/README.md, "Limits"), a case a line with limits of its
own: see `limited`."""

from __future__ import annotations

import json
import sys
from collections.abc import Callable, Iterator
from pathlib import Path
from typing import Any, cast

import haus
from haus import Array, Bytes, Number, Record, String, Value, Variant
from haus.schema import HausDecodeError, HausEncodeError, HausJsonError, Schema, compile_schema, format_path


def suite_json(v: Value) -> object:
    match v:
        case String(s):
            return s
        case Number(text):
            return {"num": text}
        case Bytes(data):
            return {"bytes": data.hex()}
        case Array(items):
            return [suite_json(x) for x in items]
        case Record(fields):
            return {"rec": {k: suite_json(x) for k, x in fields.items()}}
        case Variant(tag, ()):
            return {"tag": tag}
        case Variant(tag, args):
            return {"tag": tag, "args": [suite_json(x) for x in args]}


def chunks(data: bytes, i: int) -> Iterator[bytes]:
    """The chunks of case `i`, the same in every runner: chunk k has size
    SIZES[(i + k) % 7], so cuts fall inside escapes, comments and UTF-8 sequences."""
    sizes = [1, 2, 3, 5, 8, 13, 64]
    at = k = 0
    while at < len(data):
        end = at + sizes[(i + k) % 7]
        yield data[at:end]
        at, k = end, k + 1


def syntax_error(e: haus.HausSyntaxError) -> str:
    return f"err {e.line} {e.column} {e.code} {e.reason.replace(chr(10), ' ')}"


def encode_error(e: HausEncodeError) -> str:
    return f"err 0 0 {e.code} {e.reason.replace(chr(10), ' ')}"


def line(read: Callable[[], list[Value]], encode: Callable[[Value], object] = suite_json) -> str:
    try:
        values = read()
    except haus.HausSyntaxError as e:
        return syntax_error(e)
    return "ok " + json.dumps([encode(v) for v in values], separators=(",", ":"))


def formatted(data: bytes, options: dict[str, Any], stream: bool) -> str:
    try:
        return "ok " + json.dumps(haus.format(data, stream=stream, **options))
    except haus.HausSyntaxError as e:
        return syntax_error(e)
    except HausEncodeError as e:  # the formatted text is over the text limit
        return encode_error(e)


def written(data: bytes, options: dict[str, Any], stream: bool) -> str:
    try:
        values = haus.parse_bytes(data)
    except haus.HausSyntaxError as e:
        return syntax_error(e)
    try:
        each = [haus.stringify(v, **options) for v in values]
        file = haus.stringify_all(values, stream=stream, **options)
    except HausEncodeError as e:
        return encode_error(e)
    return "ok " + json.dumps({"values": each, "file": file})


def run(mode: str, data: bytes, i: int, options: dict[str, Any], stream: bool) -> str:
    match mode:
        case "--stream":
            return line(lambda: list(haus.parse_stream(chunks(data, i))))
        case "--canonical":
            return line(lambda: haus.parse_bytes(data), haus.canonical)
        case "--format":
            return formatted(data, options, stream)
        case "--write":
            return written(data, options, stream)
        case _:
            return line(lambda: haus.parse_bytes(data))


USAGE = (
    "usage: runner.py [--stream | --canonical | --format STYLE --indent N --width N [--stream]"
    " | --write STYLE --indent N --width N [--stream]] DIR N | --stream-stdin | --limits FILE"
)


def stream_stdin() -> str:
    count = 0
    try:
        for _ in haus.parse_stream(sys.stdin.buffer):
            count += 1
    except haus.HausSyntaxError as e:
        return syntax_error(e)
    return f"ok {count}"


def pieces(data: bytes, i: int) -> Iterator[bytes]:
    """The chunks of case `i`, or pieces of 64 KiB of a long text."""
    if len(data) <= 1 << 20:
        return chunks(data, i)
    return (data[at : at + (1 << 16)] for at in range(0, len(data), 1 << 16))


def limited(schema: Schema, line: str, i: int) -> str:
    """Case `i` of `--limits`, `DEPTH NUMBERLENGTH EXPONENT TEXTLENGTH KIND HEX`, with these limits.
    KIND says what is done with the bytes: `parse` (one value), `stream` (in pieces), `json-read` and
    `json-lines` (self-describing JSON), `json-import`, or `write`: parsed with the default limits, then
    encoded as an `Any` with the case's. `ok` and the canonical forms, a comma between two; or `err PLACE
    CODE REASON`, PLACE being LINE:COLUMN for haus text, else the path, and after it `:LINE:COLUMN` where
    the error has one."""
    depth, number, exponent, length, kind, hex_text = line.split(" ")
    data = bytes.fromhex(hex_text)
    try:
        limits = haus.Limits(
            max_depth=int(depth),
            max_number_length=int(number),
            max_exponent=int(exponent),
            max_text_length=int(length),
        )
        match kind:
            case "parse":
                try:
                    values = [haus.parse(data.decode(), limits=limits)]
                except UnicodeDecodeError:  # only the function that takes bytes can say which error comes first
                    values = haus.parse_bytes(data, limits=limits)
            case "stream":
                values = list(haus.parse_stream(pieces(data, i), limits=limits))
            case "json-read":
                values = [haus.from_haus_json(data, limits=limits)]
            case "json-import":
                values = [haus.import_json(data, limits=limits)]
            case "json-lines":
                values = list(haus.from_haus_json_lines(pieces(data, i), limits=limits))
            case "write":
                values = [schema["A"].encode(v, limits=limits) for v in haus.parse_bytes(data)]
            case _:
                return f"crash unknown kind {kind}"
    except haus.HausSyntaxError as e:
        return f"err {'' if kind in ('parse', 'stream') else '$:'}{e.line}:{e.column} {e.code} {e.reason}"
    except (HausDecodeError, HausEncodeError, HausJsonError) as e:
        at = f":{e.line}:{e.column}" if isinstance(e, HausJsonError) and e.line is not None else ""
        return f"err {format_path(e.path)}{at} {e.code} {e.reason}"
    except haus.HausLimitsError as e:
        return f"err $ {e.code} {e.reason}"
    return "ok " + ",".join(haus.canonical(v) for v in values)


def limits_file(file: str) -> None:
    schema = compile_schema("type A = Any")
    out = sys.stdout
    out.reconfigure(encoding="utf-8", newline="\n")  # type: ignore[union-attr]
    for i, line in enumerate(Path(file).read_text("utf-8").splitlines()):
        out.write(limited(schema, line, i).replace("\n", " ").replace("\r", " ") + "\n")


def main() -> None:
    options: dict[str, Any] = {}
    stream = False
    match sys.argv[1:]:
        case ["--stream-stdin"]:
            print(stream_stdin())
            return
        case ["--limits", file]:
            limits_file(file)
            return
        case [("--stream" | "--canonical") as mode, directory, count]:
            pass
        case [
            ("--format" | "--write") as mode,
            style,
            "--indent",
            indent,
            "--width",
            width,
            *flag,
            directory,
            count,
        ] if flag in ([], ["--stream"]):
            options = {"style": cast(haus.Style, style), "indent": int(indent), "width": int(width)}
            stream = bool(flag)
        case [directory, count]:
            mode = ""
        case _:
            sys.exit(USAGE)
    out = sys.stdout
    out.reconfigure(encoding="utf-8", newline="\n")  # type: ignore[union-attr]
    for i in range(int(count)):
        out.write(run(mode, (Path(directory) / f"{i:05}.haus").read_bytes(), i, options, stream) + "\n")


if __name__ == "__main__":
    main()
