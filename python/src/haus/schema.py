"""Schema files, decoding with a schema, and the schema-based JSON of a type (spec §14, §15, §16.3).

    >>> from haus import schema
    >>> s = schema.compile_schema('''
    ...     type User = { id: Int, name: String, nick?: String, note?: Maybe String }
    ... ''')
    >>> user = s.decode("User", '{ id: 1, name: "Ada", note: None }')
    >>> user
    {'id': 1, 'name': 'Ada', 'note': Nothing()}
    >>> s["User"].canonical(user)
    '{id:1,name:"Ada",note:None}'
    >>> s["User"].to_json(user)
    '{"id":"1","name":"Ada","note":null}'
    >>> s["User"].from_json('{"id": "1", "name": "Ada", "note": null}') == user
    True

A build reads, then compiles (packages.md §2): `haus.read_sources` reads a schema file, the files it
imports and the packages given by their directories; `haus.compile` takes the sources and reads nothing.
The official packages (`@haus-fmt/money`, `@haus-fmt/geo`, `@haus-fmt/uuid`) are built in, with their
rules on; every other package is given, as a value (`Sources.with_package`) or a directory.

    s = haus.compile(haus.read_sources("order.schema.haus").with_package(acme.shape_only()))
    s = s.with_codec(schema.instant_as_datetime)
    order = s.decode("Order", text)

Host types (the defaults keep the value, spec §13.4):

    String → str               Int, Int8 … UInt64 → int        Float32, Float64 → float
    Bytes → bytes              Bool → bool                     Decimal → str ("19.90", "1.5e3")
    std/time types → str       Array a → tuple                 Map v → dict[str, V]
    { a: T, b?: T } → dict     (a missing optional field is a missing key, never None)
    Maybe a → Some(x) | Nothing()
    variants → Tagged(tag), Tagged(tag, {fields}), Tagged(tag, (args, …)); open ones also Unknown(raw)
    Any → the parsed Value     Secret a → Secret (shows <redacted>; expose())

These are also what a package's rule is handed (packages.md §6): the value the type's schema decoded,
without codecs, the same for every Python library.
"""

from __future__ import annotations

from collections.abc import Iterable, Iterator, Mapping
from dataclasses import dataclass, field
from types import MappingProxyType
from typing import Any, cast

from . import _decode
from ._canonical import canonical as _canonical
from ._canonical import canonical_at
from ._codecs import date_as_date, decimal_as_decimal, instant_as_datetime
from ._decode import Codec, Rule, Rules
from ._errors import HausDecodeError, HausEncodeError, HausJsonError, MissingRule, format_path
from ._host import Maybe, Nothing, Secret, Some, Tagged, Unknown
from ._json import Json, read_json, read_lines, schema_json_depth, write_json
from ._packages import Package, Resolver, Sources, official_packages, read_package, read_sources, rules_of
from ._parser import DEFAULT_LIMITS, Limits, Parser
from ._resolve import (
    MANIFEST,
    MAX_FOLDER_ENTRIES,
    MAX_MANIFEST_SIZE,
    MAX_SCHEMA_SIZE,
    PACKAGE_SCHEMA,
    Manifest,
    Packages,
    PackageSource,
    StrPath,
    identify,
    read_manifest,
    schema_path,
)
from ._rules import bbox_rule, currency_rule, lat_lng_rule, uuid_rule
from ._schema_file import (
    ATTRIBUTES,
    BUILTINS,
    STD_MODULES,
    ArrayType,
    Attribute,
    BuiltinType,
    Case,
    Definition,
    Field,
    HausSchemaFileError,
    Instance,
    MapType,
    MaybeType,
    ModuleError,
    ModuleResolver,
    NoPayload,
    ParamType,
    Payload,
    PositionalPayload,
    RecordPayload,
    RecordType,
    RefType,
    ResolvedModule,
    SchemaFile,
    SchemaWarning,
    SecretType,
    StdType,
    Type,
    VariantType,
    deprecation,
    parse_schema_file,
    without_attributes,
)
from ._stream import DEFAULT_MAX_VALUE_LENGTH, Readable, parse_stream
from ._value import Value

__all__ = [
    "ATTRIBUTES",
    "BUILTINS",
    "MANIFEST",
    "MAX_FOLDER_ENTRIES",
    "MAX_MANIFEST_SIZE",
    "MAX_SCHEMA_SIZE",
    "PACKAGE_SCHEMA",
    "STD_MODULES",
    "ArrayType",
    "Attribute",
    "BuiltinType",
    "Case",
    "Codec",
    "Definition",
    "Field",
    "HausDecodeError",
    "HausEncodeError",
    "HausJsonError",
    "HausSchemaFileError",
    "Instance",
    "Manifest",
    "MapType",
    "Maybe",
    "MaybeType",
    "MissingRule",
    "ModuleError",
    "ModuleResolver",
    "NoPayload",
    "Nothing",
    "Package",
    "PackageSource",
    "Packages",
    "ParamType",
    "Payload",
    "PositionalPayload",
    "RecordPayload",
    "RecordType",
    "RefType",
    "ResolvedModule",
    "Rule",
    "Schema",
    "SchemaFile",
    "SchemaType",
    "SchemaWarning",
    "Secret",
    "SecretType",
    "Some",
    "Sources",
    "StdType",
    "StrPath",
    "Tagged",
    "Type",
    "Unknown",
    "VariantType",
    "bbox_rule",
    "compile",
    "compile_schema",
    "currency_rule",
    "date_as_date",
    "decimal_as_decimal",
    "deprecation",
    "format_path",
    "from_schema_file",
    "identify",
    "instant_as_datetime",
    "lat_lng_rule",
    "load_schema",
    "official_packages",
    "parse_schema_file",
    "read_manifest",
    "read_package",
    "read_sources",
    "schema_path",
    "uuid_rule",
    "without_attributes",
]


@dataclass(frozen=True, slots=True)
class SchemaType:
    """A named type of a schema, ready to decode and encode with (spec §15).

    Every call has the parser's limits (`limits`, also used for the nesting depth and
    for raw values written again) and a work budget: by default 16 steps per value of
    the input when decoding, 16 Mi steps when encoding (`max_steps`). Encoding refuses a
    `Secret` (`cannot-encode`, at the secret) unless `reveal_secrets=True` (spec §15).
    """

    name: str
    id: str
    """The type's identity (spec §13.3): `@haus-fmt/money@1#Money`, or its name in a file without an id."""
    stream: bool
    """`type Events = Stream Event`: the type describes a whole file; each value decodes as `Event`."""
    _node: _decode._Node = field(repr=False)  # pyright: ignore[reportPrivateUsage]

    def decode(self, value: Value, *, limits: Limits = DEFAULT_LIMITS, max_steps: int | None = None) -> Any:
        """A parsed value as its Python value. Raises `HausDecodeError` with the place of the failing value."""
        return _decode.decode(self._node, value, limits, max_steps)

    def parse(self, text: str, *, limits: Limits = DEFAULT_LIMITS, max_steps: int | None = None) -> Any:
        """Parse a text holding exactly one value and decode it.

        Raises `HausSyntaxError` for text that isn't haus, `HausDecodeError` for a value the type rejects.
        """
        values = Parser(text, limits).parse_sequence()
        if len(values) != 1:
            n = len(values)
            raise HausDecodeError(
                f"expected exactly one value, found {n}", (), "not-one-value", expected="one value", found=f"{n} values"
            )
        return self.decode(values[0], limits=limits, max_steps=max_steps)

    def encode(
        self,
        value: object,
        *,
        limits: Limits = DEFAULT_LIMITS,
        max_steps: int | None = None,
        reveal_secrets: bool = False,
    ) -> Value:
        """A Python value as a haus value of this type, checked as the constructors check one, with `limits`
        (spec §7, §15). Raises `HausEncodeError`."""
        return _decode.encode(self._node, value, limits, max_steps, reveal_secrets=reveal_secrets)

    def canonical(self, value: object, *, limits: Limits = DEFAULT_LIMITS, reveal_secrets: bool = False) -> str:
        """Encode, and write the result in canonical form (spec §12): valid haus text, on one line."""
        return _canonical(self.encode(value, limits=limits, reveal_secrets=reveal_secrets))

    def decode_all(self, values: Iterable[Value], *, limits: Limits = DEFAULT_LIMITS) -> Iterator[Any]:
        """Decode each value of a stream on its own; errors carry its index first in their path."""
        for i, v in enumerate(values):
            yield _decode.decode(self._node, v, limits, None, i)

    def parse_stream(
        self,
        source: Readable | Iterable[str | bytes],
        *,
        limits: Limits = DEFAULT_LIMITS,
        max_value_length: int = DEFAULT_MAX_VALUE_LENGTH,
        require_terminator: bool = False,
    ) -> Iterator[Any]:
        """Read a stream (spec §6) and decode each value as it arrives (spec §15, `Stream a`)."""
        values = parse_stream(
            source, limits=limits, max_value_length=max_value_length, require_terminator=require_terminator
        )
        return self.decode_all(values, limits=limits)

    def encode_all(
        self, values: Iterable[object], *, limits: Limits = DEFAULT_LIMITS, reveal_secrets: bool = False
    ) -> Iterator[str]:
        """Encode values as stream items, each in canonical form followed by `,\\n`."""
        for i, v in enumerate(values):
            encoded = _decode.encode(self._node, v, limits, None, i, reveal_secrets=reveal_secrets)
            yield canonical_at(encoded, (i,)) + ",\n"

    # ── JSON (spec §16.3) ──

    def to_json(
        self,
        value: object,
        *,
        limits: Limits = DEFAULT_LIMITS,
        max_steps: int | None = None,
        reveal_secrets: bool = False,
    ) -> str:
        """A Python value as its schema-based JSON (spec §16.3), on one line. Raises `HausEncodeError`.

        Integers beyond 32 bits, decimals and `NaN`/`Infinity` are strings, bytes are base64,
        `Maybe` is `null` or the value where that is unambiguous, variants carry `"_tag"`.
        """
        return write_json(_decode.to_schema_json(self._node, value, limits, max_steps, reveal_secrets=reveal_secrets))

    def from_json(self, text: str | bytes, *, limits: Limits = DEFAULT_LIMITS, max_steps: int | None = None) -> Any:
        """Read a JSON text of this type's schema-based JSON (spec §16.3) as its Python value.

        Raises `HausJsonError` for text that isn't I-JSON within the limits (duplicate names,
        lone surrogates, numbers too long), `HausDecodeError` for JSON the type rejects.
        Numbers are read from their text, never through a float unless the type is one.
        """
        j = read_json(text, limits, schema_json_depth(limits))
        return _decode.from_schema_json(self._node, j, limits, max_steps)

    def to_json_lines(
        self, values: Iterable[object], *, limits: Limits = DEFAULT_LIMITS, reveal_secrets: bool = False
    ) -> Iterator[str]:
        """Each value's schema-based JSON followed by a line feed: JSON Lines.

        Errors carry its index first in their path.
        """
        for i, v in enumerate(values):
            yield (
                write_json(_decode.to_schema_json(self._node, v, limits, None, i, reveal_secrets=reveal_secrets)) + "\n"
            )

    def from_json_lines(
        self,
        source: str | bytes | Readable | Iterable[str | bytes],
        *,
        limits: Limits = DEFAULT_LIMITS,
    ) -> Iterator[Any]:
        """Read JSON Lines (a text, a file, or chunks split anywhere) and decode each line as it arrives.

        Syntax errors give the line number; decoding errors carry the line's index first in their path.
        """

        def convert(j: Json, i: int) -> Any:
            return _decode.from_schema_json(self._node, j, limits, None, i)

        return read_lines(source, limits, schema_json_depth(limits), convert)


_NO_RULES: Rules = MappingProxyType({})


@dataclass(frozen=True, slots=True)
class Schema:
    """A compiled schema, with its types ready to decode with: `schema.decode("Order", text)`, or a type's
    handle, `schema["Order"]`. Immutable, so threads can share it; `with_codec` gives a new one."""

    file: SchemaFile
    types: Mapping[str, SchemaType]
    """The types without parameters, own and imported, by name."""
    rules: Rules = field(default=_NO_RULES, repr=False)
    """The packages' rules it checks, by type id (packages.md §6): their names and implementations."""
    codecs: tuple[Codec[Any], ...] = ()
    """The codecs set, in the order they were set."""
    codec_warnings: tuple[SchemaWarning, ...] = ()
    """`unused-codec` (packages.md §7): a codec for an id no type of the schema has, once per id, at no place
    (`line` 0)."""

    def __getitem__(self, name: str) -> SchemaType:
        try:
            return self.types[name]
        except KeyError:
            raise KeyError(f"no type {name} without parameters here (there is {', '.join(self.types)})") from None

    def __contains__(self, name: object) -> bool:
        return name in self.types

    @property
    def warnings(self) -> tuple[SchemaWarning, ...]:
        """The schema file's warnings (unknown attributes, uses of deprecated types, cases without a
        schema-based JSON form), then `unused-codec` for the codecs it was given."""
        return self.file.warnings + self.codec_warnings

    def with_codec(self, *codecs: Codec[Any]) -> Schema:
        """This schema with more codecs (spec §13.4), each for the type with its id. Two codecs for one id, or
        one for a type that can't have one (a generic type, a `Stream`), are a `ValueError`; one for an id no type
        has gives the warning `unused-codec`."""
        return from_schema_file(self.file, rules=self.rules, codecs=(*self.codecs, *codecs))

    def type(self, type: str | SchemaType) -> SchemaType:
        """The handle of a type, by name or by a handle of a schema compiled from the same sources."""
        return self[type if isinstance(type, str) else type.name]

    def decode(
        self,
        type: str | SchemaType,
        data: str | Value,
        *,
        limits: Limits = DEFAULT_LIMITS,
        max_steps: int | None = None,
    ) -> Any:
        """Decode haus text holding exactly one value, or a parsed `Value`, as `type` (spec §15). Raises
        `HausSyntaxError` for text that isn't haus, `HausDecodeError` for a value the type rejects."""
        t = self.type(type)
        if isinstance(data, str):
            return t.parse(data, limits=limits, max_steps=max_steps)
        return t.decode(data, limits=limits, max_steps=max_steps)

    def encode(
        self,
        type: str | SchemaType,
        value: object,
        *,
        limits: Limits = DEFAULT_LIMITS,
        max_steps: int | None = None,
        reveal_secrets: bool = False,
    ) -> Value:
        """A Python value as a haus value of `type`. Raises `HausEncodeError`."""
        return self.type(type).encode(value, limits=limits, max_steps=max_steps, reveal_secrets=reveal_secrets)


_PRELUDE_GENERIC = ("Array", "Map", "Maybe", "Result", "Secret", "Stream")


def _codec_table(file: SchemaFile, codecs: Iterable[Codec[Any]]) -> dict[str, Codec[Any]]:
    """The codecs by id: one per id, and none for a type that can't have one (packages.md §7)."""
    by_id: dict[str, Codec[Any]] = {}
    given = tuple(codecs)
    instances: dict[str, Instance] = {}
    for reached in _instances(file) if given else ():
        instances.setdefault(reached.definition.id, reached)
    for codec in given:
        if not isinstance(cast("object", codec), Codec):
            raise TypeError(f"a codec is a haus.Codec, not {type(codec).__name__}")
        if codec.type in by_id:
            raise ValueError(f"two codecs for {codec.type}: set one codec per type")
        if codec.type.removeprefix("prelude#") in _PRELUDE_GENERIC and codec.type.startswith("prelude#"):
            raise ValueError(f"{codec.type} is a generic type: a codec is for a named type without parameters")
        if (inst := instances.get(codec.type)) is not None:
            name = inst.definition.name
            if inst.stream:
                item = inst.body.instance.definition.name if isinstance(inst.body, RefType) else "its item type"
                raise ValueError(f"{name} is a Stream: set the codec for {item}")
            if inst.definition.params:
                raise ValueError(f"{name} is a generic type: a codec is for a named type without parameters")
        by_id[codec.type] = codec
    return by_id


def _instances(file: SchemaFile) -> Iterator[Instance]:
    """Every named type the schema's definitions reach, with or without arguments."""
    seen: set[int] = set()
    stack: list[Type] = [RefType(inst) for inst in file.instances.values()]
    while stack:  # each type object once: a type is shared along exponentially many paths (`P a a` in `P a a`)
        t = stack.pop()
        if id(t) in seen:
            continue
        seen.add(id(t))
        match t:
            case RefType(inst):
                if id(inst) in seen:
                    continue
                seen.add(id(inst))
                yield inst
                stack.append(inst.body)
            case ArrayType(item) | MaybeType(item) | SecretType(item):
                stack.append(item)
            case MapType(value):
                stack.append(value)
            case RecordType(fields):
                stack.extend(f.type for f in fields)
            case VariantType(cases):
                for c in cases:
                    match c.payload:
                        case RecordPayload(record):
                            stack.append(record)
                        case PositionalPayload(items):
                            stack.extend(items)
                        case NoPayload():
                            pass
            case _:
                pass


def from_schema_file(file: SchemaFile, *, rules: Rules | None = None, codecs: Iterable[Codec[Any]] = ()) -> Schema:
    """The decoders of a checked schema file, with the packages' `rules` to check (by type id) and `codecs`."""
    given = tuple(codecs)
    by_id = _codec_table(file, given)
    builder = _decode.Builder(by_id, rules or _NO_RULES, file.rules)
    types: dict[str, SchemaType] = {}
    for name in file.instances:
        if (inst := file.instance(name)) is not None:
            types[name] = SchemaType(name, inst.definition.id, inst.stream, builder.ref(inst))
    unused = sorted(set(by_id) - builder.used)
    warnings = tuple(
        SchemaWarning("unused-codec", f"no type of the schema has the id {i}: its codec never runs", 0, 0, 0, 0)
        for i in unused
    )
    return Schema(file, MappingProxyType(types), rules or _NO_RULES, given, warnings)


def compile(sources: Sources | str) -> Schema:
    """Check a schema and build its decoders (spec §14, packages.md §7): from `Sources` (`read_sources`,
    `Sources.make`), or the text of a schema that imports no files. Reads nothing.

    The official packages are built in, with their rules; every other package is one the sources are given. A
    type the schema reaches whose package gives it a rule needs an implementation (`Package.with_rule`), unless
    the package is taken shape-only (`Package.shape_only`): `missing-rule` otherwise. Raises
    `HausSchemaFileError`.

        s = haus.compile(haus.read_sources("order.schema.haus"))
    """
    if isinstance(sources, str):
        sources = Sources.make(sources)
    resolver = Resolver(sources)
    entry = sources.entry
    file = parse_schema_file(entry.text, resolver=resolver, key=entry.key or None, id=entry.id or None)
    return from_schema_file(file, rules=rules_of(file, resolver))


def compile_schema(text: str, *, id: str | None = None) -> Schema:
    """`compile` of a schema's text: it imports the standard modules and the official packages only."""
    return compile(Sources.make(text, id=id))


def load_schema(
    path: StrPath,
    *,
    packages: Packages = (),
    package_folders: Iterable[PackageSource] = (),
    root: StrPath | None = None,
) -> Schema:
    """`read_sources`, then `compile`: one call that reads and compiles (packages.md §2).

    schema = load_schema("order.schema.haus", packages=["vendor/acme-ids"], package_folders=["schemas"])
    """
    return compile(read_sources(path, packages=packages, folders=package_folders, root=root))
