"""The standard modules (spec §13.2), built in: `haus/_std/<name>.schema.haus`, byte for byte the files
`spec/std/<name>.schema.haus` of the specification this library implements.

Their rules are written in the rule language, and the rule engine checks them (rules.md §9.6), as it checks
every other rule. std/time's types are built in (spec §15): they decode to their checked strings, and a
string their rule rejects is `invalid-time`. std/uuid is a schema file like a package's: its type `Uuid` is a
variant with a rule, `std/uuid#Uuid`.
"""

from __future__ import annotations

from collections.abc import Mapping
from functools import cache
from importlib.resources import files
from typing import Final

STD_TIME: Final = "std/time"
STD_TIME_TYPES: Final[tuple[str, ...]] = (
    "Date",
    "Time",
    "DateTime",
    "Instant",
    "ZonedDateTime",
    "Duration",
    "YearMonth",
    "TimeZone",
)
STD_MODULES: Final[Mapping[str, tuple[str, ...]]] = {STD_TIME: STD_TIME_TYPES, "std/uuid": ("Uuid",)}
"""The standard modules and their types (spec §13.2)."""


@cache
def std_schema(module: str) -> str:
    """The schema text of a standard module, `std/time` or `std/uuid`, from the library's own files."""
    return (files("haus") / "_std" / f"{module.removeprefix('std/')}.schema.haus").read_text("utf-8")
