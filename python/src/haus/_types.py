"""The resolved types of a schema (spec §14, "The compiled schema"): what `_compiled` builds from the definitions of
its files, and `haus.schema` turns into decoders.

A graph that shares what the schema shares: a record or variant holds its members after its spreads, and a member
copied by a spread is the same `Field` or `Case` object; a named type is one `Instance` for its arguments, and every
use of it is a `RefType` to it.
"""

from __future__ import annotations

from collections.abc import Mapping, Sequence
from dataclasses import dataclass, field
from typing import Literal, TypeAlias

from ._error_codes import ERROR_CODES
from ._errors import error_docs
from ._rulelang import CompiledRule, LoadCost
from ._scan import quote_for_message as quote
from ._value import String, Value

BUILTINS: tuple[str, ...] = (
    "String", "Bytes", "Bool", "Decimal", "Int",
    "Int8", "Int16", "Int32", "Int64", "UInt8", "UInt16", "UInt32", "UInt64",
    "Float32", "Float64", "Any",
)  # fmt: skip
"""The prelude's types without parameters."""

MAX_WARNINGS = 200
"""The warnings kept for one schema (spec §14)."""

ATTRIBUTES: tuple[str, ...] = ("deprecated",)
"""The attributes this version defines (spec §14). Others are accepted, without meaning, with a warning."""


@dataclass(frozen=True, slots=True)
class Attribute:
    """`@deprecated("use email")` before a type, field or tag: metadata for tools, never for decoding."""

    name: str
    args: tuple[Value, ...] = ()


@dataclass(frozen=True, slots=True)
class BuiltinType:
    """A prelude type without parameters: `String`, `Int8`, `Any`, …"""

    name: str


@dataclass(frozen=True, slots=True)
class StdType:
    """A type of a standard module: `Date`, `Instant`, …"""

    name: str


@dataclass(frozen=True, slots=True)
class ArrayType:
    item: Type


@dataclass(frozen=True, slots=True)
class MapType:
    value: Type


@dataclass(frozen=True, slots=True)
class MaybeType:
    item: Type


@dataclass(frozen=True, slots=True)
class SecretType:
    """`Secret a`: the same data as `a`, hidden on the host side (spec §15)."""

    item: Type


@dataclass(frozen=True, slots=True)
class Field:
    key: str
    optional: bool
    type: Type
    attributes: tuple[Attribute, ...] = ()
    """Its attributes (a spread copies them with the field). Never read when decoding."""


@dataclass(frozen=True, slots=True)
class RecordType:
    fields: tuple[Field, ...]
    closed: bool
    """`closed { … }`: other fields are an error. Otherwise they are ignored."""


@dataclass(frozen=True, slots=True)
class NoPayload:
    """A case without payload: `Empty`."""


@dataclass(frozen=True, slots=True)
class RecordPayload:
    """`Circle { r: Float64 }`."""

    record: RecordType


@dataclass(frozen=True, slots=True)
class PositionalPayload:
    """`Point Float64 Float64`; also `Circle Disc`, a record case by name (see `record`)."""

    items: tuple[Type, ...]
    parameter: bool = False
    """Its one argument is written as a type parameter (`Ok a` of `Result e a`): never a record case."""

    @property
    def record(self) -> RecordType | None:
        """The record of a record case written by name (spec §15), else None.

        A case with one argument whose type is a record is a record case, however the record is
        written: `Circle Disc` with `type Disc = { r: Float64 }`, through aliases, or a name applied
        to arguments that gives a record (`Found (Page Int)`). Its data is that of `Circle { … }`.
        A type parameter is not a record, even where the argument given for it is one.
        """
        if len(self.items) != 1 or self.parameter:
            return None
        return record_of(self.items[0])


Payload: TypeAlias = NoPayload | RecordPayload | PositionalPayload


@dataclass(frozen=True, slots=True)
class Case:
    tag: str
    payload: Payload
    attributes: tuple[Attribute, ...] = ()
    """Its attributes (a spread copies them with the case). Never read when decoding."""


@dataclass(frozen=True, slots=True)
class VariantType:
    cases: tuple[Case, ...]
    open: bool
    """Not `closed`: other tags decode to unknown values."""


@dataclass(frozen=True, slots=True, eq=False)
class RefType:
    """A named type: how recursion is represented. Equal only to itself."""

    instance: Instance


Type: TypeAlias = (
    BuiltinType | StdType | ArrayType | MapType | MaybeType | SecretType | RecordType | VariantType | RefType
)


def record_of(t: Type) -> RecordType | None:
    """The record a type is through names (`type Disc = { … }`, aliases, applied names), else None.

    Not through `Secret`, `Maybe` or a type parameter.
    """
    if isinstance(t, RefType):
        t = t.instance.resolved
    return t if isinstance(t, RecordType) else None


@dataclass(frozen=True, slots=True)
class Definition:
    """A type definition of a schema file."""

    name: str
    id: str
    """The type's identity, the same in every language: `@haus-fmt/money@1#Money`, `<file id>#Name`, or the name."""
    module: str | None
    """The identity of the file that defines it; None for the root file when it has no id."""
    params: tuple[str, ...]
    doc: str
    """The `//` comment lines just above the definition."""
    source: str
    """The definition's source text, with its comment and attributes."""
    attributes: tuple[Attribute, ...]
    offset: int


class Instance:
    """A named type applied to its arguments: `Comment`, `List Int`. References point here."""

    __slots__ = ("args", "body", "definition", "ref", "resolved", "stream")

    def __init__(self, definition: Definition, args: tuple[Type, ...]) -> None:
        self.definition = definition
        self.args = args
        self.body: Type = _UNSET
        """What the definition stands for: another name's `RefType` where it only gives a name to it."""
        self.resolved: Type = _UNSET
        """`body` with the names it goes through followed: never a `RefType`."""
        self.stream = False
        """`type Events = Stream Event`: a file of `body` values."""
        self.ref = RefType(self)
        """Every use of the type."""

    @property
    def name(self) -> str:
        return self.definition.name

    def __repr__(self) -> str:
        return f"Instance({self.definition.id}{' …' if self.args else ''})"


_UNSET = BuiltinType("Any")


WarningKind: TypeAlias = Literal[
    "unknown-attribute", "deprecated", "spread-drops-rule", "uninhabited-type", "no-json-form", "unused-codec"
]


@dataclass(frozen=True, slots=True)
class SchemaWarning:
    """Something a tool should point out without failing (spec §14)."""

    kind: WarningKind
    """`unknown-attribute`: `@since(…)` and the like; `deprecated`: a use of a `@deprecated` type;
    `spread-drops-rule`: a spread of a type with a rule, which its copy doesn't have; `uninhabited-type`: a recursive
    type that no finite value has;
    `no-json-form`: a record case with a field `_tag` or `_args`, which has no schema-based JSON form (spec §16);
    `unused-codec`: a codec set for an id no type of the schema has (packages.md §7)."""
    message: str
    offset: int
    """Code point offsets into the schema file, `end` exclusive."""
    end: int
    line: int
    """1-based; 0 for a warning about no place in the file (`unused-codec`: about the codecs)."""
    column: int

    @property
    def code(self) -> WarningKind:
        """Its code (spec §17): the same as `kind`."""
        return self.kind

    @property
    def hint(self) -> str:
        """The catalogue's fix for the code."""
        return ERROR_CODES[self.kind].hint

    @property
    def docs(self) -> str:
        """`https://haus-fmt.org/docs/errors#<code>`"""
        return error_docs(self.kind)

    def to_json(self) -> dict[str, object]:
        """The JSON form of spec §17: `{ code, message, line, column, hint, docs }`, without `line` and
        `column` for a warning about no place."""
        place: dict[str, object] = {"line": self.line, "column": self.column} if self.line else {}
        return {"code": self.kind, "message": self.message, **place, "hint": self.hint, "docs": self.docs}


@dataclass(frozen=True, slots=True)
class SchemaFile:
    """A checked schema file."""

    definitions: tuple[Definition, ...]
    """The file's own definitions, in source order."""
    imports: Mapping[str, str]
    """Types imported from standard modules, by name."""
    imported: Mapping[str, Definition]
    """Types imported from other files and packages, by the name they have here."""
    id: str | None
    warnings: tuple[SchemaWarning, ...]
    """What a tool should point out in this file (spec §14), in source order. At most `MAX_WARNINGS` for this file and
    those it imports together, this one's first."""
    instances: Mapping[str, Instance]
    """Each type without parameters, own and imported, by name here."""
    rules: Mapping[str, CompiledRule] = field(default_factory=dict[str, CompiledRule])
    """The rule of each type that has one (rules.md), in this file and the files it imports, by type id."""
    imported_warnings: Mapping[str, tuple[SchemaWarning, ...]] = field(
        default_factory=dict[str, "tuple[SchemaWarning, ...]"]
    )
    """The warnings about each imported file that has some, by the file's id: `./common`, `@acme/ids@1`."""
    warnings_left_out: int = 0
    """How many more warnings there are, in all files, than `warnings` and `imported_warnings` hold."""
    cost: LoadCost | None = field(default=None, repr=False, compare=False)
    """What it cost to load; None for a file that wasn't loaded from its text."""
    type_ids: frozenset[str] = frozenset()
    """The ids of the types of this file and of every file and package it imports (spec §13.3), for codecs."""

    def definition(self, name: str) -> Definition | None:
        """The definition named `name` here, own or imported."""
        return next((d for d in self.definitions if d.name == name), None) or self.imported.get(name)

    def instance(self, name: str) -> Instance | None:
        """The type of a definition without parameters, to decode with."""
        return self.instances.get(name)


def deprecation(attributes: Sequence[Attribute]) -> str | None:
    """The message of `@deprecated` among `attributes` ("" without one), or None when it isn't there."""
    for a in attributes:
        if a.name == "deprecated":
            match a.args:
                case (String(why),):
                    return why
                case _:
                    return ""
    return None


def deprecation_note(name: str, attributes: Sequence[Attribute]) -> str | None:
    """`"Client" is deprecated: use Customer`, the advice whole: its characters were checked (spec §14)."""
    why = deprecation(attributes)
    return None if why is None else f"{quote(name)} is deprecated" + (f": {why}" if why else "")
