"""Python's part of the cases that the binding's own runner (python/fuzz/api_runner.py) doesn't know.

`host.py --build FILE`: values built with limits, equal parts one object, and what only a program can do to a value
(host-cases.ts has the lines and what each must give). `host.py --imports FILE`: `packages ENTRY ROOT PACKAGES FOLDERS`,
paths in hex, a comma between two, `-` for none: `ok OWN IMPORTED PACKAGES` or `err $ CODE`.

An exception that isn't haus's ends the program, so it is never an answer.
"""

from __future__ import annotations

import json
import sys
from collections.abc import Callable
from pathlib import Path
from types import MappingProxyType
from typing import Any

import haus
from haus import Array, Bytes, Limits, Number, Record, String, Value, Variant
from haus._packages import Resolver
from haus.schema import Codec, compile_schema, load_schema, parse_schema_file, read_sources


def text(h: str) -> str:
    return bytes.fromhex(h).decode("utf-8", "surrogatepass")


def place(path: tuple[str | int, ...]) -> str:
    def step(key: str | int) -> str:
        if isinstance(key, int):
            return f"[{key}]"
        return f".{key}" if key.isidentifier() else f"[{json.dumps(key)}]"

    return "$" + "".join(step(key) for key in path)


def code(e: BaseException) -> str:
    c = getattr(e, "code", None)
    if isinstance(c, str):
        return c
    raise e


def attempt(f: Callable[[], str]) -> str:
    try:
        return f()
    except haus.HausError as e:
        return "!" + code(e)


# ── values with limits ───────────────────────────────────────


def limits_of(numbers: str) -> Limits:
    depth, number, exponent, length = (int(n) for n in numbers.split(","))
    return Limits(max_depth=depth, max_number_length=number, max_exponent=exponent, max_text_length=length)


def limited(parts: Limits, outer: Limits, tokens: list[str]) -> Value:
    known: dict[tuple[str, ...], Value] = {}

    def make(at: int, limits: Limits) -> tuple[Value, int]:
        kind, *rest = tokens[at].split(":")
        if kind == "n":
            return Number(text(rest[0]), limits=limits), at + 1
        if kind == "s":
            return String(text(rest[0]), limits=limits), at + 1
        if kind == "b":
            return Bytes(bytes.fromhex(rest[0]), limits=limits), at + 1
        at += 1
        items: list[Value] = []
        keys: list[str] = []
        for _ in range(int(rest[-1])):
            if kind == "r":
                keys.append(text(tokens[at].removeprefix("k:")))
                at += 1
            value, end = make(at, parts)
            items.append(known.setdefault(tuple(tokens[at:end]), value))
            at = end
        if kind == "a":
            return Array(items, limits=limits), at
        if kind == "r":
            return Record(list(zip(keys, items, strict=True)), limits=limits), at
        return Variant(text(rest[0]), items, limits=limits), at

    return make(0, outer)[0]


ANY = compile_schema("type A = Any")["A"]


def limited_line(parts: str, outer: str, *tokens: str) -> str:
    v = limited(limits_of(parts), limits_of(outer), list(tokens))
    canonical = attempt(lambda: haus.canonical(v).encode("utf-8").hex())
    digest = attempt(lambda: haus.hash(v))
    compact = attempt(lambda: haus.stringify(v, style="compact").encode("utf-8").hex())

    def encode() -> str:
        ANY.encode(v)
        return "ok"

    encoded = attempt(encode).removeprefix("!")
    return f"ok {canonical} {digest} {compact} {encoded}"


# ── values changed after they were built ─────────────────────


def changed_parts(change: str, whole: Value) -> dict[str, Value]:
    a, b = Number("1"), String("x")
    return {
        "add": {"a": a, "b": b, "c": Number("3")},
        "remove": {"b": b},
        "longer": {"a": Number("22222"), "b": b},
        "shorter": {"a": a, "b": String("")},
        "deeper": {"a": Array((Array((a,)),)), "b": b},
        "self": {"a": whole, "b": b},
    }[change]


def changed_line(shape: str, change: str, where: str, writer: str) -> str:
    before: dict[str, Value] = {"a": Number("1"), "b": String("x")}
    record = Record(before)
    part: Value = {
        "array": lambda: Array(tuple(before.values())),
        "record": lambda: record,
        "tag": lambda: Variant("T", tuple(before.values())),
        "tag-record": lambda: Variant("T", (record,)),
    }[shape]()
    whole = Array((part,)) if where == "inside" else part
    after = changed_parts(change, whole)
    if shape == "array":
        object.__setattr__(part, "items", tuple(after.values()))
    elif shape == "tag":
        object.__setattr__(part, "args", tuple(after.values()))
    else:
        object.__setattr__(record, "fields", MappingProxyType(after))
    one = Number("1")
    writers: dict[str, Callable[[], object]] = {
        "canonical": lambda: haus.canonical(whole),
        "hash": lambda: haus.hash(whole),
        "pretty": lambda: haus.stringify(whole, style="pretty"),
        "compact": lambda: haus.stringify(whole, style="compact"),
        "minimised": lambda: haus.stringify(whole, style="minimised"),
        "json": lambda: haus.to_haus_json(whole),
        "equals": lambda: haus.equals(whole, whole),
        "compare": lambda: haus.compare(one, whole),
        "file": lambda: haus.stringify_all([one, whole]),
        "hash-all": lambda: haus.hash_all([one, whole]),
    }
    writers[writer]()
    return "ok done"


def doubled_line(shape: str, steps: str) -> str:
    v: Value = Array(())
    for _ in range(int(steps)):
        if shape == "array":
            v = Array((v, v))
        elif shape == "tag":
            v = Variant("T", (v, v))
        else:
            both = Record({"a": v, "b": v})
            v = both if shape == "record" else Variant("T", (both,))
    return f"ok {len(haus.canonical(v))}"


# ── no values, and values that contain themselves ────────────


class Opaque:
    pass


FOREIGN: dict[str, Any] = {
    "nothing": None,
    "object": Opaque(),
    "function": lambda: 1,
    "list": [Opaque()],
    "text": "x",
    "half-character": "\ud800",
}


def construct_line(constructor: str, what: str) -> str:
    x = FOREIGN[what]
    constructors: dict[str, Callable[[], Value]] = {
        "number": lambda: Number(x),
        "string": lambda: String(x),
        "bytes": lambda: Bytes(x),
        "array": lambda: Array((x,)),
        "record": lambda: Record({"a": x}),
        "variant": lambda: Variant("A", (x,)),
    }
    constructors[constructor]()
    return "ok done"


def foreign_line(where: str, what: str, type_: str, value: str) -> str:
    x = FOREIGN[what]
    shapes = {
        "itself": (type_, value, lambda _: x),
        "field": (f"{{ f: {type_} }}", f"{{ f: {value} }}", lambda _: {"f": x}),
        "item": (f"Array ({type_})", f"[{value}]", lambda items: (*items, x)),
    }
    schema, right, wrong = shapes[where]
    root = compile_schema(f"type Root = {schema}")["Root"]
    host = root.parse(right)
    root.encode(host)  # the value of the type itself has to pass
    root.encode(wrong(host))
    return "ok done"


def tie(root: object, holder: object) -> object:
    """`holder` with `root` in the place of the record with `n` 9; what can't be changed is made again."""
    if isinstance(holder, dict):
        if holder.get("n") == 9:
            return root
        for key, value in holder.items():
            holder[key] = tie(root, value)
        return holder
    if isinstance(holder, tuple):
        return tuple(tie(root, item) for item in holder)
    for name in ("value", "payload"):
        if hasattr(holder, name):
            object.__setattr__(holder, name, tie(root, getattr(holder, name)))
    return holder


def cyclic_line(type_: str, value: str) -> str:
    root = compile_schema(f"type T = {{ n: Int, next: {type_} }}\ntype Root = T")["Root"]
    host = root.parse(value)
    for key, inner in host.items():
        host[key] = tie(host, inner)
    root.encode(host)
    return "ok done"


# ── codecs ───────────────────────────────────────────────────


def codec_of(type_: str, reads: Callable[[object], bool], writes: Callable[[object], bool]) -> Codec[object]:
    def only(accepts: Callable[[object], bool]) -> Callable[[object], object]:
        def run(x: object) -> object:
            if not accepts(x):
                raise ValueError("not this one")
            return x

        return run

    return Codec(f"./schema#{type_}", only(reads), only(writes))


def codec_line(what: str, schema: str, value: str) -> str:
    def right(x: object) -> bool:
        return x != "no"

    def always(_: object) -> bool:
        return True

    def never(_: object) -> bool:
        return False

    plain = compile_schema(schema)
    codecs = {
        "reads": [codec_of("Code", right, always)],
        "writes": [codec_of("Code", always, right)],
        "both": [codec_of("Code", always, always)],
        "unused": [codec_of("Nope", never, never)],
        "inner": [codec_of("Code", never, always), codec_of("Outer", never, always)],
    }.get(what, [codec_of("Code", never, always)])
    s = plain.with_codec(*codecs)
    if s.warnings:
        return f"err $ {s.warnings[0].code}"
    host = s["Root"].parse(value)
    if what in ("writes", "both"):
        same = s["Root"].canonical(host) == plain["Root"].canonical(plain["Root"].parse(value))
        return "ok done" if same else "ok another-value"
    return "ok done"


# ── imports ──────────────────────────────────────────────────


def import_line(entry: str, root: str, packages: str, folders: str) -> str:
    def paths(of: str) -> list[str]:
        return [] if of == "-" else [text(p) for p in of.split(",")]

    given = {"packages": paths(packages), "root": None if root == "-" else text(root)}
    schema = load_schema(text(entry), package_folders=paths(folders), **given)
    # The compile again by hand, as the package suite does it (python/tests), to see which packages it took.
    sources = read_sources(text(entry), folders=paths(folders), **given)
    resolver = Resolver(sources)
    source = sources.entry
    parse_schema_file(source.text, resolver=resolver, key=source.key or None, id=source.id or None)

    def names(of: list[str]) -> str:
        return ",".join(sorted(of)) or "-"

    reached = [f"{p.name}@{p.version}" for p in resolver.used.values()]
    return f"ok {names([d.name for d in schema.file.definitions])} {names(list(schema.file.imported))} {names(reached)}"


# ── the program ──────────────────────────────────────────────

BUILD: dict[str, Callable[..., str]] = {
    "limited": limited_line,
    "changed": changed_line,
    "doubled": doubled_line,
    "construct": construct_line,
    "cyclic": lambda *hexes: cyclic_line(*map(text, hexes)),
    "foreign": lambda where, what, *hexes: foreign_line(where, what, *map(text, hexes)),
    "codec": lambda what, *hexes: codec_line(what, *map(text, hexes)),
}


def main() -> None:
    match sys.argv[1:]:
        case ["--build", file]:
            lines = BUILD
        case ["--imports", file]:
            lines = {"packages": import_line}
        case _:
            sys.exit("usage: host.py --build|--imports FILE")
    out = []
    for line in Path(file).read_text("utf-8").splitlines():
        what, *rest = line.split(" ")
        try:
            out.append(lines[what](*rest))
        except haus.HausError as e:
            out.append(f"err {code(e)}" if what == "limited" else f"err {place(getattr(e, 'path', ()))} {code(e)}")
    sys.stdout.write("".join(f"{line}\n" for line in out))


if __name__ == "__main__":
    main()
