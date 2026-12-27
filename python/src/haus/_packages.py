"""Packages as values, the sources of a build, and what a compile takes from them (packages.md §2 to §7).

Reading is the only step that touches files (`read_sources`, `read_package`); a compile takes a `Sources`
value and reads nothing. Nothing is searched for: a build has the official packages, built in, and the
packages it is given, as values or as directories.
"""

from __future__ import annotations

import posixpath
from collections.abc import Callable, Iterable, Iterator, Mapping
from dataclasses import dataclass, field, replace
from functools import cache
from importlib.resources import files as _resources
from types import MappingProxyType
from typing import Any, Final, Literal

from ._resolve import (
    EXTENSION,
    MANIFEST,
    MAX_MANIFEST_SIZE,
    MAX_TOTAL_SIZE,
    PACKAGE_SCHEMA,
    FileResolver,
    Packages,
    PackageSource,
    ReadPackage,
    StrPath,
    check_no_rules_field,
    decode_text,
    parse_manifest,
    too_many_files,
    total_too_large,
)
from ._schema_file import (
    MAX_FILES,
    HausSchemaFileError,
    ModuleError,
    ResolvedModule,
    check_size,
    declarations,
    escape,
    quote,
)

Origin = Literal["value", "directory", "folder", "official"]
"""Where a package value came from: plain data, a directory or file tree given, a folder, or built in."""

_PACKAGE_KEY: Final = "\0package:"
"""The key of a package's schema for the checker: never a file's."""
TEXT_SCHEMA_ID: Final = "./schema"
"""The id of a schema compiled from text with no file name (spec §13.3, packages.identity.text-schema): its types
are `./schema#Root`, `./schema#Order`."""

OFFICIAL_DIRECTORIES: Final[Mapping[str, str]] = {
    "@haus-fmt/money": "money",
    "@haus-fmt/geo": "geo",
    "@haus-fmt/net": "net",
}
"""The official packages (packages.md §3) and where each one's `package.haus` and `schema.haus` are in
`haus/_official/`: byte for byte the files of `extensions/<name>/` at the version this library ships. Their
rules are in their schemas (packages.md §6)."""


def _error(code: str, message: str) -> HausSchemaFileError:
    """An error of a build's configuration or packages, at no place in a file (packages.md §1)."""
    return HausSchemaFileError(message, 0, 1, 1, code)  # type: ignore[arg-type]


@dataclass(frozen=True, slots=True)
class Package:
    """A schema package as a value (packages.md §3): its manifest's and schema's text, its rules included
    (packages.md §6). Made from plain data with `Package.make`, read from a directory with `haus.read_package`;
    the official packages are built in. Immutable.

        acme = haus.read_package("vendor/acme-ids")
        sources = haus.read_sources("order.schema.haus").with_package(acme)
    """

    name: str
    version: str
    manifest: str = field(repr=False)
    schema: str = field(repr=False)
    origin: Origin = "value"
    where: str = field(default="", repr=False)
    """Where it is, for messages: the directory as messages show it, or the package's name for a value."""

    @staticmethod
    def make(*, manifest: str, schema: str) -> Package:
        """A package from plain data from anywhere (packages.md §3): checked as one read from files, but for what
        concerns files. Raises `HausSchemaFileError` (`package-manifest`, `file-too-large`): also for a manifest
        with the field `rules` of packages.md 0.2 (§4)."""
        if len(manifest.encode("utf-8", "surrogatepass")) > MAX_MANIFEST_SIZE:
            raise _error("package-manifest", f"the manifest is larger than {MAX_MANIFEST_SIZE // 1024} KiB")
        check_size(schema)
        try:
            m = parse_manifest(manifest.encode("utf-8", "surrogatepass"), "the manifest given")
            where = f"the package value {quote(m.name)}"
            check_no_rules_field(manifest.encode("utf-8", "surrogatepass"), m.name, where)
        except ModuleError as e:
            raise _error(e.code, str(e)) from None
        return Package(m.name, m.version, manifest, schema, "value", where)

    @property
    def major(self) -> str:
        return self.version.split(".")[0]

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


def _from_read(read: ReadPackage, origin: Origin) -> Package:
    name = quote(read.manifest.name)
    manifest = decode_text(read.manifest_bytes, f"the {MANIFEST} of {name}")
    schema = decode_text(read.schema_bytes, f"the {PACKAGE_SCHEMA} of {name}")
    return Package(read.manifest.name, read.manifest.version, manifest, schema, origin, read.shown)


def read_package(source: PackageSource) -> Package:
    """Read a package's directory, or a read-only file tree (an `importlib.resources` `Traversable`), as a
    package value (packages.md §2): its `package.haus` and `schema.haus`, checked as spec §13.3 says (and
    without the field `rules` of packages.md 0.2, §4), and the version of a `package.json` beside them
    (`package-version`).

    Raises `HausSchemaFileError` for a package that can't be used, `OSError` for files that can't be read."""
    try:
        resolver = FileResolver(None, [source])
        (name,) = resolver.given_names()
        (read,), _ = resolver.read_given(name)
        return _from_read(read, "directory")
    except ModuleError as e:
        raise _error(e.code, str(e)) from None


# ── sources ──────────────────────────────────────────────────


def _file_key(from_key: str | None, module: str) -> str:
    return f"{from_key or ''}\n{module}"


_EMPTY: Mapping[str, Any] = MappingProxyType({})


def _empty_mapping() -> Mapping[str, Any]:
    """The default of Sources' mappings: one shared empty read-only mapping. A factory, as Python 3.11 refuses
    an unhashable default such as a MappingProxyType."""
    return _EMPTY


@dataclass(frozen=True, slots=True)
class Sources:
    """What a build compiles (packages.md §2): the entry schema file's text, the files it imports relatively
    (read), and the packages it is given. Read with `haus.read_sources`, or made from texts with
    `Sources.make`; `with_package` gives a package value. Immutable."""

    entry: ResolvedModule
    files: Mapping[str, ResolvedModule | Exception] = field(default_factory=_empty_mapping, repr=False)
    """Each relative import read, by the importing file's key and the module, or the error reading it, raised
    when the schema is compiled, at the import. Reading stops at the first error, as the compile does."""
    packages: tuple[Package, ...] = ()
    """The packages given: as values, and by their directories."""
    found: Mapping[str, tuple[Package | Exception, ...]] = field(default_factory=_empty_mapping, repr=False)
    """The packages found in folders given, by name, or the error reading one."""
    skipped: tuple[str, ...] = ()
    """The subdirectories of folders skipped (no valid manifest, or another version in a `package.json`)."""
    unread: tuple[str, ...] = ()
    """The names of the packages given that no import reaches, whose schemas weren't read (`haus.load_schema`)."""

    @staticmethod
    def make(schema: str, files: Mapping[str, str] | None = None) -> Sources:
        """Sources from texts you already have: the entry schema, and the files it imports relatively, by path
        (`"common.schema.haus"`, `"lib/address.schema.haus"`), from the entry file's directory, which is the
        build's root: an import above it is `import-outside-root`. Without `files`, the schema imports no files:
        a relative import is `import-unavailable`. The entry's id is `./schema` (its types are `./schema#Order`,
        spec §13.3); a file's is `./` and its path without `.schema.haus` (`./lib/address`). Each text is at most
        1 MiB (`file-too-large`)."""
        texts = dict(files or {})
        check_size(schema)
        for name, text in texts.items():
            check_size(text, escape(name))
        read_already: dict[str, ResolvedModule] = {}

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
            if (known := read_already.get(path)) is not None:
                return known
            if len(read_already) + 1 >= MAX_FILES:  # the entry is one of them
                raise too_many_files()
            # A file's id starts with `./` (spec §13.3, "Identity"): never a package's or a standard module's.
            read_already[path] = r = ResolvedModule(path, f"./{path.removesuffix(EXTENSION)}", text, None, path)
            return r

        # A schema from text has the id of a file schema.schema.haus at the root (packages.identity.text-schema).
        entry = ResolvedModule("", TEXT_SCHEMA_ID, schema)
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
    return _read(path, packages, folders, root, lazy=False)


def read_reached(
    path: StrPath,
    *,
    packages: Packages = (),
    folders: Iterable[PackageSource] = (),
    root: StrPath | None = None,
) -> Sources:
    """`read_sources` for a compile that follows at once (packages.md §2, packages.read.lazy): of the packages given,
    it reads the manifests, and the schemas of those only that an import reaches or that are compared with another
    of their name. So a broken schema nothing needs fails no compile."""
    return _read(path, packages, folders, root, lazy=True)


def _read(
    path: StrPath, packages: Packages, folders: Iterable[PackageSource], root: StrPath | None, *, lazy: bool
) -> Sources:
    direct: list[Package] = []
    found: dict[str, tuple[Package | Exception, ...]] = {}

    def read(name: str) -> list[Package]:
        """Reads the packages given with a name, and gives them."""
        given, in_folders = resolver.read_given(name)
        mine = [_from_read(r, "directory") for r in given]
        direct.extend(mine)
        if in_folders:
            found[name] = others = tuple(map(_read_or_error, in_folders))
            mine += [p for p in others if isinstance(p, Package)]
        return mine

    try:
        entry, resolver = FileResolver.for_root(path, packages, folders=folders, root=root)
        names = resolver.given_names()
        if not lazy:
            for name in names:
                read(name)
        files: Mapping[str, ResolvedModule | Exception] = MappingProxyType({})
        if (own := resolver.entry_package) is not None:
            # A package's schema.haus as the entry file is that package (spec §13.3, packages.identity.entry-package):
            # its directory is among the packages given, and the entry is its schema, which imports no files.
            entry = replace(entry, key=f"{_PACKAGE_KEY}{own}")
        else:
            files = _walk(entry, resolver.read_file)
        unread: set[str] = set()
        if lazy:
            unread = set(names)
            texts = [entry.text, *(f.text for f in files.values() if isinstance(f, ResolvedModule))]
            compared = [name for name, copies in names.items() if copies or name in official_packages()]
            reached = [*compared, *(() if own is None else (own,)), *(n for t in texts for n in _imported(t))]
            while reached:
                if (name := reached.pop()) in unread:
                    unread.remove(name)
                    reached.extend(n for p in read(name) for n in _imported(p.schema))
    except ModuleError as e:
        raise _error(e.code, str(e)) from None
    return Sources(entry, files, tuple(direct), MappingProxyType(found), resolver.skipped, tuple(sorted(unread)))


def _imported(text: str) -> list[str]:
    """The names of the packages that a schema's text imports: none if it doesn't parse, which its compile reports."""
    found = declarations(text)
    return [] if found is None else ["@" + i[1:].partition("@")[0] for i in found.imports if i.startswith("@")]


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
    """The files the entry imports relatively, directly or through other files, read: by importing key and
    module, the file or the error reading it.

    Read in the order a compile loads them, up to the first error, where the compile stops: nothing after it is
    read. `read` refuses the file that would be one too many before it opens it (`too_many_files`)."""
    out: dict[str, ResolvedModule | Exception] = {}
    seen: set[str] = {entry.key}
    open_: list[tuple[ResolvedModule, Iterator[str]]] = []
    file: ResolvedModule | None = entry
    while True:
        if file is not None:
            if (found := declarations(file.text)) is None:
                break  # it doesn't parse
            open_.append((file, (i for i in found.imports if i.startswith(("./", "../")))))
            file = None
        if not open_:
            break
        importer, imports = open_[-1]
        if (imported := next(imports, None)) is None:
            open_.pop()
            continue
        key = _file_key(importer.key or None, imported)
        if key in out:
            continue
        try:
            r = read(imported, importer.key or None)
        except Exception as e:  # raised again at the import, when compiling
            out[key] = e
            break
        out[key] = r
        if r.key not in seen:
            seen.add(r.key)
            file = r
    return MappingProxyType(out)


# ── what a compile takes ─────────────────────────────────────


class Resolver:
    """The imports of one compile, from its sources: files read, the packages given and the official ones
    (packages.md §2, §3). Reads nothing. Notes each package the schema reaches."""

    def __init__(self, sources: Sources) -> None:
        self.sources = sources
        self.table = _table(sources)
        self.used: dict[str, Package] = {}
        """The packages the schema imports, by name, and the one whose schema is the entry."""
        if sources.entry.key.startswith(_PACKAGE_KEY):
            self.package(sources.entry.key.removeprefix(_PACKAGE_KEY))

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
        for other in candidates[1:]:
            if isinstance(other, Exception):
                raise other
            if not other.same_files(first):
                raise ModuleError(
                    "duplicate-package",
                    f"two packages are called {quote(name)}: {quote(first.version)} in {escape(first.where)}"
                    f" and {quote(other.version)} in {escape(other.where)}; give one of them",
                )
        self.used[name] = first
        return first

    def not_found(self, name: str) -> LookupError:
        given = sorted({*self.table, *self.sources.unread})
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


def _size(sources: Sources) -> int:
    """The bytes of all the texts of a build together (spec §13.3), those built into the library left out."""
    files = {f.key: f.text for f in sources.files.values() if isinstance(f, ResolvedModule)}
    packages = [*sources.packages, *(p for found in sources.found.values() for p in found if isinstance(p, Package))]
    texts = [sources.entry.text, *files.values(), *(t for p in packages for t in (p.manifest, p.schema))]
    return sum(len(t) if t.isascii() else len(t.encode("utf-8", "surrogatepass")) for t in texts)


def _read_ones(copies: Iterable[Package | Exception]) -> list[Package]:
    return [c for c in copies if isinstance(c, Package)]


def _table(sources: Sources) -> dict[str, list[Package | Exception]]:
    """The packages of a compile by name, each name's copies (which must be one package): the official ones,
    then those given. A package given by its directory is used instead of those found in folders; one given as
    a value is not (packages.md §2). A copy of an official package must be byte for byte the built-in one, and
    the copies of any other name the same, whether the schema imports it or not (`duplicate-package`)."""
    if _size(sources) > MAX_TOTAL_SIZE:
        raise _error("too-many-files", str(total_too_large()))
    given: dict[str, list[Package]] = {}
    for p in sources.packages:
        given.setdefault(p.name, []).append(p)
    table: dict[str, list[Package | Exception]] = {}
    for name in sorted(sources.found.keys() | given.keys()):
        mine = given.get(name, [])
        by_directory = any(p.origin == "directory" for p in mine)
        table[name] = entries = [*mine, *(() if by_directory else sources.found.get(name, ()))]
        # Two different packages with one name: when the compile starts, whether a schema imports the name or not
        # (packages.md §3, packages.duplicates.eager). A copy that couldn't be read fails where it is imported.
        # So are the copies in folders that the entry file's package replaces.
        replaced = sources.found.get(name, ()) if by_directory else ()
        pairs = [(copies[0], c) for copies in (_read_ones(entries), _read_ones(replaced)) for c in copies[1:]]
        for first, other in pairs:
            if not other.same_files(first) and name not in official_packages():
                raise _error(
                    "duplicate-package",
                    f"two packages are called {quote(name)}: {quote(first.version)} in {escape(first.where)}"
                    f" and {quote(other.version)} in {escape(other.where)}; give one of them",
                )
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
