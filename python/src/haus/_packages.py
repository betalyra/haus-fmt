"""Packages as values, the sources of a build, and what a compile takes from them (packages.md §2 to §7).

Reading is the only step that touches files (`read_sources`, `read_package`); a compile takes a `Sources`
value and reads nothing. Nothing is searched for: a build has the official packages, built in, and the
packages it is given, as values or as directories.
"""

from __future__ import annotations

import posixpath
import re
from collections.abc import Callable, Iterable, Mapping
from dataclasses import dataclass, field, replace
from functools import cache
from importlib.resources import files as _resources
from types import MappingProxyType
from typing import Final, Literal

from ._decode import Rule, Rules
from ._errors import HausError, MissingRule
from ._parser import Parser
from ._resolve import (
    EXTENSION,
    MANIFEST,
    MAX_MANIFEST_SIZE,
    MAX_SCHEMA_SIZE,
    PACKAGE_SCHEMA,
    FileResolver,
    Packages,
    PackageSource,
    ReadPackage,
    StrPath,
    decode_text,
    has_rule_document,
    parse_manifest,
)
from ._rules import OFFICIAL_DIRECTORIES, OFFICIAL_RULES
from ._schema_file import (
    ArrayType,
    HausSchemaFileError,
    MapType,
    MaybeType,
    ModuleError,
    NoPayload,
    PositionalPayload,
    RecordPayload,
    RecordType,
    RefType,
    ResolvedModule,
    SchemaFile,
    SecretType,
    Type,
    VariantType,
    declarations,
    escape,
    quote,
)
from ._value import Record, String

Origin = Literal["value", "directory", "folder", "official"]
"""Where a package value came from: plain data, a directory or file tree given, a folder, or built in."""

_RULE_NAME: Final = re.compile(r"[a-z][a-z0-9-]*")
_PACKAGE_KEY: Final = "\0package:"
"""The key of a package's schema for the checker: never a file's."""
_EMPTY: Final[Mapping[str, Rule]] = MappingProxyType({})


def _error(code: str, message: str) -> HausSchemaFileError:
    """An error of a build's configuration or packages, at no place in a file (packages.md §1)."""
    return HausSchemaFileError(message, 0, 1, 1, code)  # type: ignore[arg-type]


@dataclass(frozen=True, slots=True)
class Package:
    """A schema package as a value (packages.md §3): its manifest's and schema's text, and how the program takes
    it. Made from plain data with `Package.make`, read from a directory with `haus.read_package`; the official
    packages are built in. Immutable: `with_rule` and `shape_only` return new values.

        acme = haus.read_package("vendor/acme-ids").with_rule("Id", ulid_rule)
        sources = haus.read_sources("order.schema.haus").with_package(acme)
    """

    name: str
    version: str
    manifest: str = field(repr=False)
    schema: str = field(repr=False)
    origin: Origin = "value"
    where: str = field(default="", repr=False)
    """Where it is, for messages: the directory as messages show it, or the package's name for a value."""
    documents: frozenset[str] | None = field(default=None, repr=False)
    """The rule documents a package read from files has (`rules/<name>.md`, packages.md §4); None for one made
    from plain data, which has no files."""
    rules: Mapping[str, Rule] = field(default=_EMPTY, repr=False)
    """The implementations of its rules the program supplied (`with_rule`), by type name."""
    is_shape_only: bool = False
    """Taken shape-only (`shape_only`): its rules are not checked (packages.md §7)."""

    @staticmethod
    def make(*, manifest: str, schema: str) -> Package:
        """A package from plain data from anywhere (packages.md §3): checked as one read from files, but for what
        concerns files. Raises `HausSchemaFileError` (`package-manifest`, `file-too-large`)."""
        if len(manifest.encode("utf-8", "surrogatepass")) > MAX_MANIFEST_SIZE:
            raise _error("package-manifest", f"the manifest is larger than {MAX_MANIFEST_SIZE // 1024} KiB")
        if len(schema.encode("utf-8", "surrogatepass")) > MAX_SCHEMA_SIZE:
            raise _error("file-too-large", f"the schema is larger than {MAX_SCHEMA_SIZE // 1024} KiB")
        try:
            m = parse_manifest(manifest.encode("utf-8", "surrogatepass"), "the manifest given")
        except ModuleError as e:
            raise _error(e.code, str(e)) from None
        return Package(m.name, m.version, manifest, schema, "value", f"the package value {quote(m.name)}")

    @property
    def major(self) -> str:
        return self.version.split(".")[0]

    def with_rule(self, type_name: str, rule: Rule) -> Package:
        """This package with the program's implementation of the rule its manifest gives `type_name`
        (packages.md §7): a function of the value the schema decoded, without codecs, to the reason it is
        rejected or None. A type the manifest gives no rule is a mistake of the configuration (`ValueError`)."""
        if type_name not in _lenient_rules(self.manifest):
            raise ValueError(f"{self.name}: its manifest gives {type_name} no rule, so there is no rule to supply")
        return replace(self, rules=MappingProxyType({**self.rules, type_name: rule}))

    def shape_only(self) -> Package:
        """This package taken shape-only (packages.md §7): the rules of its types are not checked, their values
        are checked for their shape only, and no `missing-rule` is reported for them."""
        return replace(self, is_shape_only=True)

    def same_files(self, other: Package) -> bool:
        """Whether the two have byte for byte the same manifest and schema: one package."""
        return self.manifest == other.manifest and self.schema == other.schema


@cache
def official_packages() -> Mapping[str, Package]:
    """The official packages, built in (packages.md §3), by name."""
    out: dict[str, Package] = {}
    for name, directory in OFFICIAL_DIRECTORIES.items():
        files = _resources("haus") / "_official" / directory
        manifest, schema = (files / MANIFEST).read_text("utf-8"), (files / PACKAGE_SCHEMA).read_text("utf-8")
        version = parse_manifest(manifest.encode(), name).version
        out[name] = Package(name, version, manifest, schema, "official", f"the built-in package {quote(name)}")
    return MappingProxyType(out)


def _lenient_rules(manifest: str) -> dict[str, str]:
    """The `rules` field of a manifest, its string entries only, for looking up (`_rules_field` checks it)."""
    try:
        match Parser(manifest).parse_sequence():
            case [Record(fields)]:
                match fields.get("rules"):
                    case Record(rules):
                        return {k: v.value for k, v in rules.items() if isinstance(v, String)}
                    case _:
                        return {}
            case _:
                return {}
    except HausError:
        return {}


def _from_read(read: ReadPackage, origin: Origin) -> Package:
    name = quote(read.manifest.name)
    manifest = decode_text(read.manifest_bytes, f"the {MANIFEST} of {name}")
    schema = decode_text(read.schema_bytes, f"the {PACKAGE_SCHEMA} of {name}")
    documents = frozenset(r for r in _lenient_rules(manifest).values() if has_rule_document(read.source, r))
    return Package(read.manifest.name, read.manifest.version, manifest, schema, origin, read.shown, documents)


def read_package(source: PackageSource) -> Package:
    """Read a package's directory, or a read-only file tree (an `importlib.resources` `Traversable`), as a
    package value (packages.md §2): its `package.haus` and `schema.haus`, checked as spec §13.3 says, the
    version of a `package.json` beside them (`package-version`), and which rule documents it has.

    Raises `HausSchemaFileError` for a package that can't be used, `OSError` for files that can't be read."""
    try:
        direct, _, _ = FileResolver(None, [source]).read_given()
        return _from_read(direct[0], "directory")
    except ModuleError as e:
        raise _error(e.code, str(e)) from None


# ── sources ──────────────────────────────────────────────────


def _file_key(from_key: str | None, module: str) -> str:
    return f"{from_key or ''}\n{module}"


@dataclass(frozen=True, slots=True)
class Sources:
    """What a build compiles (packages.md §2): the entry schema file's text, the files it imports relatively
    (read), and the packages it is given. Read with `haus.read_sources`, or made from texts with
    `Sources.make`; `with_package` gives a package value. Immutable."""

    entry: ResolvedModule
    files: Mapping[str, ResolvedModule | Exception] = field(default=MappingProxyType({}), repr=False)
    """Each relative import read, by the importing file's key and the module, or the error reading it, raised
    when the schema is compiled, at the import."""
    packages: tuple[Package, ...] = ()
    """The packages given: as values, and by their directories."""
    found: Mapping[str, tuple[Package | Exception, ...]] = field(default=MappingProxyType({}), repr=False)
    """The packages found in folders given, by name, or the error reading one."""
    skipped: tuple[str, ...] = ()
    """The subdirectories of folders skipped (no valid manifest, or another version in a `package.json`)."""

    @staticmethod
    def make(schema: str, files: Mapping[str, str] | None = None, *, id: str | None = None) -> Sources:
        """Sources from texts you already have: the entry schema, and the files it imports relatively, by path
        (`"common.schema.haus"`, `"lib/address.schema.haus"`), from the entry file's directory, which is the
        build's root: an import above it is `import-outside-root`. Without `files`, the schema imports no files:
        a relative import is `import-unavailable`."""
        texts = dict(files or {})

        def read(module: str, from_key: str | None) -> ResolvedModule:
            if files is None:
                raise ModuleError(
                    "import-unavailable", "a schema read from text imports no files (load it from its file)"
                )
            base = posixpath.dirname(from_key) if from_key else ""
            path = posixpath.normpath(posixpath.join(base, module + EXTENSION))
            if path.startswith("../") or path == "..":
                raise ModuleError(
                    "import-outside-root", f"{module} goes above the build's root: it reaches only the files given"
                )
            if (text := texts.get(path)) is None:
                raise FileNotFoundError(f"file not found: {escape(path)} (not among the files given)")
            return ResolvedModule(path, path.removesuffix(EXTENSION), text, None, path)

        entry = ResolvedModule("", id or "", schema)
        return Sources(entry, _walk(entry, read))

    def with_package(self, *packages: Package) -> Sources:
        """These sources with more packages given (packages.md §3): a library's bundle, or a package value made
        or read."""
        return replace(self, packages=(*self.packages, *packages))


def read_sources(
    path: StrPath,
    *,
    packages: Packages = (),
    folders: Iterable[PackageSource] = (),
    root: StrPath | None = None,
) -> Sources:
    """Read a schema file, the files it imports relatively, and the packages given by their directories and
    in folders (packages.md §2): the reading step, which a compile never does.

    `packages` are package directories or file trees, each named by its manifest, or a mapping from each name
    to its directory; each of `folders` is a directory whose direct subdirectories with a `package.haus` are
    packages. `root` is the build's root directory (spec §13.3): relative imports reach only files inside it
    and follow no link; by default the schema file's real directory. Relative paths are relative to the schema
    file's real directory. An import that can't be read is reported when the sources are compiled, at the
    import. Raises `HausSchemaFileError` for a package or configuration that can't be used, `OSError` for a
    schema file that can't be read.

        sources = haus.read_sources("order.schema.haus", packages=["vendor/acme-ids"])
    """
    try:
        entry, resolver = FileResolver.for_root(path, packages, folders=folders, root=root)
        direct, found, skipped = resolver.read_given()
        given = tuple(_from_read(r, "directory") for r in direct)
    except ModuleError as e:
        raise _error(e.code, str(e)) from None
    in_folders = {name: tuple(_read_or_error(r) for r in reads) for name, reads in found.items()}
    return Sources(entry, _walk(entry, resolver.read_file), given, MappingProxyType(in_folders), tuple(skipped))


def _read_or_error(read: ReadPackage | Exception) -> Package | Exception:
    if isinstance(read, Exception):
        return read
    try:
        return _from_read(read, "folder")
    except ModuleError as e:
        return e


def _walk(
    entry: ResolvedModule, read: Callable[[str, str | None], ResolvedModule]
) -> Mapping[str, ResolvedModule | Exception]:
    """Every file the entry imports relatively, directly or through other files, read: by importing key and
    module, the file or the error reading it."""
    out: dict[str, ResolvedModule | Exception] = {}
    todo: list[ResolvedModule] = [entry]
    seen: set[str] = {entry.key}
    while todo and len(out) < 4096:
        module = todo.pop()
        found = declarations(module.text)
        for imported in found.imports if found is not None else ():
            if not imported.startswith(("./", "../")):
                continue
            key = _file_key(module.key or None, imported)
            if key in out:
                continue
            try:
                r = read(imported, module.key or None)
            except Exception as e:  # raised again at the import, when compiling
                out[key] = e
                continue
            out[key] = r
            if r.key not in seen:
                seen.add(r.key)
                todo.append(r)
    return MappingProxyType(out)


# ── what a compile takes ─────────────────────────────────────


class Resolver:
    """The imports of one compile, from its sources: files read, the packages given and the official ones
    (packages.md §2, §3). Reads nothing. Notes each package the schema reaches."""

    def __init__(self, sources: Sources) -> None:
        self.sources = sources
        self.table = _table(sources)
        self.used: dict[str, Package] = {}
        """The packages the schema imports, by name, as taken (shape-only, with rules supplied)."""

    def resolve(self, module: str, from_key: str | None) -> ResolvedModule:
        if module.startswith(("./", "../")):
            if from_key is not None and from_key.startswith(_PACKAGE_KEY):
                name = quote(from_key.removeprefix(_PACKAGE_KEY))
                raise ModuleError("package-path", f"the schema of {name} can't import files, only packages by name")
            r = self.sources.files.get(_file_key(from_key, module))
            if isinstance(r, Exception):
                raise r
            if r is None:
                raise FileNotFoundError(f"{escape(module)} was not read with the sources")
            return r
        p = self.package(module)
        return ResolvedModule(f"{_PACKAGE_KEY}{p.name}", f"{p.name}@{p.major}", p.schema, p.version, p.where)

    def package(self, name: str) -> Package:
        if (known := self.used.get(name)) is not None:
            return known
        candidates = self.table.get(name)
        if not candidates:
            raise self.not_found(name)
        first = candidates[0]
        if isinstance(first, Exception):
            raise first
        taken = first
        for other in candidates[1:]:
            if isinstance(other, Exception):
                raise other
            if not other.same_files(first):
                raise ModuleError(
                    "duplicate-package",
                    f"two packages are called {quote(name)}: {quote(first.version)} in {escape(first.where)}"
                    f" and {quote(other.version)} in {escape(other.where)}; give one of them",
                )
            taken = replace(
                taken,
                is_shape_only=taken.is_shape_only or other.is_shape_only,
                rules=MappingProxyType({**taken.rules, **other.rules}),
            )
        self.used[name] = taken
        return taken

    def not_found(self, name: str) -> LookupError:
        given = sorted(self.table)
        listed = ", ".join(quote(n) for n in given[:10]) + (f" and {len(given) - 10} more" if len(given) > 10 else "")
        message = (
            f"package {quote(name)} is not among the packages given to the build ({listed}): give it as a value"
            " (Sources.with_package) or by its directory (read_sources(..., packages=[...]))"
        )
        if skipped := self.sources.skipped:
            more = f" and {len(skipped) - 10} more" if len(skipped) > 10 else ""
            message += (
                f"; these package directories were skipped (no valid {MANIFEST},"
                f" or another version in their package.json): {', '.join(skipped[:10])}{more}"
            )
        return LookupError(message)


def _table(sources: Sources) -> dict[str, list[Package | Exception]]:
    """The packages of a compile by name, each name's copies (which must be one package): the official ones,
    then those given. A package given by its directory is used instead of those found in folders; one given as
    a value is not (packages.md §2). A copy of an official package must be byte for byte the built-in one,
    whether the schema imports it or not (`duplicate-package`)."""
    given: dict[str, list[Package]] = {}
    for p in sources.packages:
        given.setdefault(p.name, []).append(p)
    table: dict[str, list[Package | Exception]] = {}
    for name in sources.found.keys() | given.keys():
        mine = given.get(name, [])
        by_directory = any(p.origin == "directory" for p in mine)
        table[name] = [*mine, *(() if by_directory else sources.found.get(name, ()))]
    for name, official in official_packages().items():
        copies = [c for c in [*table.get(name, ()), *sources.found.get(name, ())] if isinstance(c, Package)]
        for copy in copies:
            if not copy.same_files(official):
                raise _error(
                    "duplicate-package",
                    f"{quote(name)} is an official package, built in, and can't be replaced: the copy in"
                    f" {escape(copy.where)} differs from it",
                )
        table[name] = [official, *copies]
    return table


def _rules_field(p: Package) -> dict[str, str]:
    """A package's `rules` field, checked (packages.md §4): a record from a type its schema defines, without
    parameters and not a `Stream`, to a rule's name; for a package read from files, with its rule document."""
    where = escape(p.where)

    def broken(why: str) -> HausSchemaFileError:
        return _error("package-manifest", f"{quote(p.name)} ({where}): its rules field {why}")

    match Parser(p.manifest).parse_sequence():
        case [Record(fields)]:
            raw = fields.get("rules")
        case _:
            raw = None
    if raw is None:
        return {}
    if not isinstance(raw, Record):
        raise broken("is not a record from type names to rule names")
    found = declarations(p.schema)
    types: Mapping[str, tuple[int, bool]] = found.types if found is not None else {}
    out: dict[str, str] = {}
    for type_name, rule in raw.fields.items():
        if not isinstance(rule, String):
            raise broken(f"gives {escape(type_name)} no rule name of the form [a-z][a-z0-9-]*")
        if _RULE_NAME.fullmatch(rule.value) is None:
            raise broken(
                f"gives {escape(type_name)} {quote(rule.value)}, which is no rule name of the form [a-z][a-z0-9-]*"
            )
        match types.get(type_name):
            case None:
                raise broken(f"names {escape(type_name)}, which its schema doesn't define")
            case (params, stream) if params or stream:
                raise broken(f"names {escape(type_name)}, which has parameters or is a Stream: a rule is of one value")
            case _:
                pass
        if p.documents is not None and rule.value not in p.documents:
            raise broken(f"names the rule {rule.value}, but there is no rules/{rule.value}.md")
        out[type_name] = rule.value
    return out


def reached(file: SchemaFile) -> set[str]:
    """The ids of the named types without parameters the schema's definitions reach, directly or through other
    types, in any package (packages.md §7)."""
    ids: set[str] = set()
    seen: set[int] = set()
    stack: list[Type] = [RefType(inst) for inst in file.instances.values()]
    while stack:  # an explicit stack: types nest deep, and instances form cycles
        t = stack.pop()
        if id(t) in seen:
            continue
        seen.add(id(t))
        match t:
            case RefType(inst):
                if id(inst) in seen:
                    continue
                seen.add(id(inst))
                if not inst.args:
                    ids.add(inst.definition.id)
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
    return ids


def rules_of(file: SchemaFile, resolver: Resolver) -> Rules:
    """The rules a compiled schema checks, by type id (packages.md §6, §7): the `rules` field of every package
    the schema reaches is checked first; then each reached type with a rule needs an implementation, built in
    for the official packages, supplied with `with_rule`, unless its package is taken shape-only. Raises
    `HausSchemaFileError` (`package-manifest`, `missing-rule`), and `ValueError` for a rule supplied for a type
    its manifest gives none."""
    fields = {name: _rules_field(p) for name, p in sorted(resolver.used.items())}
    for name, p in resolver.used.items():
        if unknown := sorted(set(p.rules) - set(fields[name])):
            raise ValueError(f"{name}: its manifest gives {', '.join(unknown)} no rule, so there is no rule to supply")
    out: dict[str, tuple[str, Rule]] = {}
    missing: list[MissingRule] = []
    for type_id in sorted(reached(file)):
        name, _, type_name = type_id.partition("#")
        package = name.rpartition("@")[0]
        if (taken := resolver.used.get(package)) is None or (rule := fields[package].get(type_name)) is None:
            continue
        if taken.is_shape_only:
            continue
        impl = taken.rules.get(type_name) or OFFICIAL_RULES.get(package, {}).get(type_name)
        if impl is None:
            missing.append(MissingRule(type_id, rule))
            continue
        out[type_id] = (rule, impl)
    if missing:
        # At no place (line 0): the schema is fine, the program lacks the rules.
        e = HausSchemaFileError(
            "; ".join(
                f"{m.type} has the rule {m.rule}, and this program has no implementation of it: add the package's"
                " rule (with_rule), or take the package shape-only (shape_only)"
                for m in missing
            ),
            0,
            0,
            0,
            "missing-rule",
        )
        e.missing = tuple(missing)
        raise e
    return MappingProxyType(out)
