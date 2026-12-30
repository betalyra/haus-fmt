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
The standard modules (`std/time`, `std/uuid`) and the official packages (`@haus-fmt/money`,
`@haus-fmt/geo`, `@haus-fmt/net`) are built in; every other package is given, as a value (`Sources.with_package`) or a
directory. Every rule, theirs included, is written in the rule language and checked by the rule engine
(rules.md), on every value, whatever codecs are set.

    s = haus.compile(haus.read_sources("order.schema.haus").with_package(acme))
    s = s.with_codec(schema.instant_as_datetime)
    order = s.decode("Order", text)

Host types (the defaults keep the value, spec §13.4):

    String → str               Int, Int8 … UInt64 → int        Float32, Float64 → float
    Bytes → bytes              Bool → bool                     Decimal → Decimal (NewType over str; make_decimal)
    std/time types → Date, Time, DateTime, Instant, ZonedDateTime, Duration, YearMonth, TimeZone (NewTypes over str)
    std/uuid Uuid → uuid.UUID  Array a → tuple                 Map v → dict[str, V]
    { a: T, b?: T } → dict     (a missing optional field is a missing key, never None)
    Maybe a → Some(x) | Nothing()
    variants → Tagged(tag), Tagged(tag, {fields}), Tagged(tag, (args, …)); open ones also Unknown(raw)
    Any → the parsed Value     Secret a → Secret (shows <redacted>; expose())

A rule checks the value its type's schema decoded, before the type's codec (rules.md §9.1); a codec
chooses another host type and carries no rules.
"""

from __future__ import annotations

from collections.abc import Iterable, Iterator, Mapping
from dataclasses import dataclass, field
from types import MappingProxyType
from typing import Any, cast

from . import _decode
from ._canonical import Writable, canonical_at
from ._canonical import canonical as _canonical
from ._codecs import date_as_date, decimal_as_decimal, instant_as_datetime
from ._decode import Codec
from ._errors import (
    NO_ROOM_FOR_JSON,
    NO_ROOM_TO_DECODE,
    NO_ROOM_TO_WRITE,
    HausDecodeError,
    HausEncodeError,
    HausJsonError,
    format_path,
    needs_room,
)
from ._host import (
    Date,
    DateTime,
    Decimal,
    Duration,
    Instant,
    Maybe,
    Nothing,
    Secret,
    Some,
    Tagged,
    Time,
    TimeZone,
    Unknown,
    YearMonth,
    ZonedDateTime,
    make_date,
    make_date_time,
    make_decimal,
    make_duration,
    make_instant,
    make_time,
    make_time_zone,
    make_year_month,
    make_zoned_date_time,
)
from ._json import Json, read_json, read_lines, schema_json_depth, write_json, write_json_to
from ._limits import DEFAULT_LIMITS, Limits
from ._packages import Package, Resolver, Sources, official_packages, read_package, read_reached, read_sources
from ._parser import Parser
from ._resolve import (
    MANIFEST,
    MAX_FOLDER_ENTRIES,
    MAX_MANIFEST_SIZE,
    PACKAGE_SCHEMA,
    Manifest,
    Packages,
    PackageSource,
    StrPath,
    identify,
    read_manifest,
    schema_path,
)
from ._schema_file import (
    ATTRIBUTES,
    BUILTINS,
    MAX_SCHEMA_SIZE,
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
from ._std import STD_MODULES
from ._stream import Readable, parse_stream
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
    "Date",
    "DateTime",
    "Decimal",
    "Definition",
    "Duration",
    "Field",
    "HausDecodeError",
    "HausEncodeError",
    "HausJsonError",
    "HausSchemaFileError",
    "Instance",
    "Instant",
    "Manifest",
    "MapType",
    "Maybe",
    "MaybeType",
    "ModuleError",
    "ModuleResolver",
    "NoPayload",
    "Nothing",
    "Package",
    "PackageSource",
    "Packages",
    "Payload",
    "PositionalPayload",
    "RecordPayload",
    "RecordType",
    "RefType",
    "ResolvedModule",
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
    "Time",
    "TimeZone",
    "Type",
    "Unknown",
    "VariantType",
    "YearMonth",
    "ZonedDateTime",
    "compile",
    "compile_schema",
    "date_as_date",
    "decimal_as_decimal",
    "deprecation",
    "format_path",
    "from_schema_file",
    "identify",
    "instant_as_datetime",
    "load_schema",
    "make_date",
    "make_date_time",
    "make_decimal",
    "make_duration",
    "make_instant",
    "make_time",
    "make_time_zone",
    "make_year_month",
    "make_zoned_date_time",
    "official_packages",
    "parse_schema_file",
    "read_manifest",
    "read_package",
    "read_sources",
    "schema_path",
    "without_attributes",
]


@dataclass(frozen=True, slots=True)
class SchemaType:
    """A named type of a schema, ready to decode and encode with (spec §15).

    Every call has the parser's limits (`limits`): the text limit is that of a text, and, when
    encoding, of the value as it is written (`text-too-long` at `$`). Decoding takes a number of
    steps in proportion to its input, whatever the schema; one that took more would be a mistake
    in this package, and stop with `step-budget` (spec §9.8, §15). Encoding refuses a
    `Secret` (`cannot-encode`, at the secret) unless `reveal_secrets=True` (spec §15).
    """

    name: str
    id: str
    """The type's id (spec §13.3), the same in every binding: `@haus-fmt/money@1#Money` in a package,
    `./billing/order#Order` in a file (its path from the build's root), `./schema#Order` in a schema from text. What a
    codec for one of your own types takes: `haus.Codec(s["Order"].id, decode, encode)`."""
    stream: bool
    """`type Events = Stream Event`: the type describes a whole file; each value decodes as `Event`."""
    _node: _decode._Node = field(repr=False)  # pyright: ignore[reportPrivateUsage]

    def decode(self, value: Value, *, limits: Limits = DEFAULT_LIMITS) -> Any:
        """A parsed value as its Python value. Raises `HausDecodeError` with the place of the failing value."""
        return _decode.decode(self._node, value, limits)

    @needs_room(NO_ROOM_TO_DECODE)
    def parse(self, text: str, *, limits: Limits = DEFAULT_LIMITS) -> Any:
        """Parse a text holding exactly one value and decode it.

        Raises `HausSyntaxError` for text that isn't haus, `HausDecodeError` for a value the type rejects.
        """
        if (result := _decode.native_parse(self._node, text, limits)) is not _decode.MISS:
            return result
        values = Parser(text, limits).parse_sequence()
        if len(values) != 1:
            n = len(values)
            raise HausDecodeError(
                f"expected exactly one value, found {n}", (), "not-one-value", expected="one value", found=f"{n} values"
            )
        return self.decode(values[0], limits=limits)

    def encode(self, value: object, *, limits: Limits = DEFAULT_LIMITS, reveal_secrets: bool = False) -> Value:
        """A Python value as a haus value of this type, checked as the constructors check one, with `limits`
        (spec §7, §15). Raises `HausEncodeError`."""
        return _decode.encode(self._node, value, limits, reveal_secrets=reveal_secrets)

    def canonical(self, value: object, *, limits: Limits = DEFAULT_LIMITS, reveal_secrets: bool = False) -> str:
        """Encode, and write the result in canonical form (spec §12): valid haus text, on one line."""
        return _canonical(self.encode(value, limits=limits, reveal_secrets=reveal_secrets))

    def decode_all(self, values: Iterable[Value], *, limits: Limits = DEFAULT_LIMITS) -> Iterator[Any]:
        """Decode each value of a stream on its own; errors carry its index first in their path."""
        for i, v in enumerate(values):
            yield _decode.decode(self._node, v, limits, i)

    def parse_stream(
        self,
        source: Readable | Iterable[str | bytes],
        *,
        limits: Limits = DEFAULT_LIMITS,
        require_terminator: bool = False,
    ) -> Iterator[Any]:
        """Read a stream (spec §6) and decode each value as it arrives (spec §15, `Stream a`). The text limit is
        that of each value."""
        return self.decode_all(
            parse_stream(source, limits=limits, require_terminator=require_terminator), limits=limits
        )

    def encode_all(
        self, values: Iterable[object], *, limits: Limits = DEFAULT_LIMITS, reveal_secrets: bool = False
    ) -> Iterator[str]:
        """Encode values as stream items, each in canonical form followed by `,\\n`."""
        for i, v in enumerate(values):
            encoded = _decode.encode(self._node, v, limits, i, reveal_secrets=reveal_secrets)
            yield canonical_at(encoded, (i,)) + ",\n"

    # ── JSON (spec §16.3) ──

    @needs_room(NO_ROOM_TO_WRITE)
    def to_json(self, value: object, *, limits: Limits = DEFAULT_LIMITS, reveal_secrets: bool = False) -> str:
        """A Python value as its schema-based JSON (spec §16.3), on one line. Raises `HausEncodeError`.

        Integers beyond 32 bits, decimals and `NaN`/`Infinity` are strings, bytes are base64,
        `Maybe` is `null` or the value where that is unambiguous, variants carry `"_tag"`.
        The text limit is that of the haus value written, not of the JSON (spec §16).
        """
        return write_json(_decode.to_schema_json(self._node, value, limits, reveal_secrets=reveal_secrets))

    @needs_room(NO_ROOM_TO_WRITE)
    def write_json(
        self, value: object, file: Writable, *, limits: Limits = DEFAULT_LIMITS, reveal_secrets: bool = False
    ) -> None:
        """`to_json`, written to a file (or anything with a `write` of text) in pieces: the text is never held
        whole."""
        write_json_to(_decode.to_schema_json(self._node, value, limits, reveal_secrets=reveal_secrets), file.write)

    @needs_room(NO_ROOM_FOR_JSON)
    def from_json(self, text: str | bytes, *, limits: Limits = DEFAULT_LIMITS) -> Any:
        """Read a JSON text of this type's schema-based JSON (spec §16.3) as its Python value.

        Raises `HausJsonError` for text that isn't I-JSON within the limits (duplicate names,
        lone surrogates, numbers too long), `HausDecodeError` for JSON the type rejects.
        Numbers are read from their text, never through a float unless the type is one.
        """
        j = read_json(text, limits, schema_json_depth(limits))
        return _decode.from_schema_json(self._node, j, limits)

    def to_json_lines(
        self, values: Iterable[object], *, limits: Limits = DEFAULT_LIMITS, reveal_secrets: bool = False
    ) -> Iterator[str]:
        """Each value's schema-based JSON followed by a line feed: JSON Lines.

        Errors carry its index first in their path.
        """
        for i, v in enumerate(values):
            yield write_json(_decode.to_schema_json(self._node, v, limits, i, reveal_secrets=reveal_secrets)) + "\n"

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
            return _decode.from_schema_json(self._node, j, limits, i)

        return read_lines(source, limits, schema_json_depth(limits), convert)


@dataclass(frozen=True, slots=True)
class Schema:
    """A compiled schema, with its types ready to decode with: `schema.decode("Order", text)`, or a type's
    handle, `schema["Order"]`. Immutable, so threads can share it; `with_codec` gives a new one."""

    file: SchemaFile
    types: Mapping[str, SchemaType]
    """The types without parameters, own and imported, by name."""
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
        schema-based JSON form), then `unused-codec` for the codecs it was given. Those of the files it imports are in
        `file.imported_warnings`."""
        return self.file.warnings + self.codec_warnings

    def with_codec(self, *codecs: Codec[Any]) -> Schema:
        """This schema with more codecs (spec §13.4), each for the type with its id. Two codecs for one id, or
        one for a type that can't have one (a generic type, a `Stream`), are a `ValueError`; one for an id no type
        has gives the warning `unused-codec`."""
        return from_schema_file(self.file, codecs=(*self.codecs, *codecs))

    def type(self, type: str | SchemaType) -> SchemaType:
        """The handle of a type, by name or by a handle of a schema compiled from the same sources."""
        return self[type if isinstance(type, str) else type.name]

    def decode(self, type: str | SchemaType, data: str | Value, *, limits: Limits = DEFAULT_LIMITS) -> Any:
        """Decode haus text holding exactly one value, or a parsed `Value`, as `type` (spec §15). Raises
        `HausSyntaxError` for text that isn't haus, `HausDecodeError` for a value the type rejects."""
        t = self.type(type)
        if isinstance(data, str):
            return t.parse(data, limits=limits)
        return t.decode(data, limits=limits)

    def encode(
        self,
        type: str | SchemaType,
        value: object,
        *,
        limits: Limits = DEFAULT_LIMITS,
        reveal_secrets: bool = False,
    ) -> Value:
        """A Python value as a haus value of `type`. Raises `HausEncodeError`."""
        return self.type(type).encode(value, limits=limits, reveal_secrets=reveal_secrets)


_PRELUDE_GENERIC = ("Array", "Map", "Maybe", "Result", "Secret", "Stream")


def _is_standard(id: str) -> bool:
    """Whether `id` is a type of the prelude or of a standard module: every schema has them (packages.md §7)."""
    module, _, name = id.partition("#")
    return name in BUILTINS if module == "prelude" else name in STD_MODULES.get(module, ())


def _codec_table(file: SchemaFile, codecs: Iterable[Codec[Any]]) -> dict[str, Codec[Any]]:
    """The codecs by id: one per id, and none for a type that can't have one (packages.md §7)."""
    by_id: dict[str, Codec[Any]] = {}
    given = tuple(codecs)
    instances = {i.definition.id: i for i in _instances(file)} if given else {}
    definitions = {d.id: d for d in (*file.definitions, *file.imported.values())}
    definitions.update((id, i.definition) for id, i in instances.items())
    for codec in given:
        if not isinstance(cast("object", codec), Codec):
            raise TypeError(f"a codec is a haus.Codec, not {type(codec).__name__}")
        if codec.type in by_id:
            raise ValueError(f"two codecs for {codec.type}: set one codec per type")
        if codec.type.removeprefix("prelude#") in _PRELUDE_GENERIC and codec.type.startswith("prelude#"):
            raise ValueError(f"{codec.type} is a generic type: a codec is for a named type without parameters")
        if (inst := instances.get(codec.type)) is not None and inst.stream:
            item = inst.body.instance.definition.name if isinstance(inst.body, RefType) else "its item type"
            raise ValueError(f"{inst.definition.name} is a Stream: set the codec for {item}")
        if (d := definitions.get(codec.type)) is not None and d.params:
            raise ValueError(f"{d.name} is a generic type: a codec is for a named type without parameters")
        by_id[codec.type] = codec
    return by_id


def _instances(file: SchemaFile) -> Iterator[Instance]:
    """Every named type the schema's definitions reach, with or without arguments."""
    seen: set[int] = set()
    stack: list[Type] = [inst.ref for inst in file.instances.values()]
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


def from_schema_file(file: SchemaFile, *, codecs: Iterable[Codec[Any]] = ()) -> Schema:
    """The decoders of a checked schema file, with its rules (`file.rules`, by type id) and `codecs`."""
    given = tuple(codecs)
    by_id = _codec_table(file, given)
    builder = _decode.Builder(by_id, file.rules, (lambda _: None) if file.cost is None else file.cost.again().step)
    types: dict[str, SchemaType] = {}
    for name, inst in file.instances.items():
        types[name] = SchemaType(name, inst.definition.id, inst.stream, builder.build(inst))
    builder.finish()
    unused = sorted(id for id in by_id if id not in file.type_ids and not _is_standard(id))
    warnings = tuple(
        SchemaWarning("unused-codec", f"no type of the schema has the id {i}: its codec never runs", 0, 0, 0, 0)
        for i in unused
    )
    return Schema(file, MappingProxyType(types), given, warnings)


def compile(sources: Sources | str) -> Schema:
    """Check a schema and build its decoders (spec §14, packages.md §7): from `Sources` (`read_sources`,
    `Sources.make`), or the text of a schema that imports no files. Reads nothing.

    The standard modules and the official packages are built in; every other package is one the sources are
    given. Every type's rule is in its schema and is checked (rules.md). Raises `HausSchemaFileError`.

        s = haus.compile(haus.read_sources("order.schema.haus"))
    """
    if isinstance(sources, str):
        sources = Sources.make(sources)
    resolver = Resolver(sources)
    entry = sources.entry
    file = parse_schema_file(entry.text, resolver=resolver, key=entry.key or None, id=entry.id or None)
    return from_schema_file(file)


def compile_schema(text: str) -> Schema:
    """`compile` of a schema's text: it imports the standard modules and the official packages only. Its types'
    ids are `./schema#Name` (spec §13.3)."""
    return compile(Sources.make(text))


def load_schema(
    path: StrPath,
    *,
    packages: Packages = (),
    package_folders: Iterable[PackageSource] = (),
    root: StrPath | None = None,
) -> Schema:
    """`read_sources`, then `compile`: one call that reads and compiles (packages.md §2). Of the packages given, it
    reads the schemas only of those that an import reaches, or that are compared with another of their name.

    schema = load_schema("order.schema.haus", packages=["vendor/acme-ids"], package_folders=["schemas"])
    """
    return compile(read_reached(path, packages=packages, folders=package_folders, root=root))
