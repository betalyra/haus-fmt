"""Reading schema files and packages from the file system (spec §13.3, packages.md §2): the only part of
the package layer that touches files. `haus.read_sources` and `haus.read_package` use it; compiling reads
nothing.

    import ./common (Address)      → common.schema.haus, next to the importing file
    import @acme/ids (Id)          → the package given for "@acme/ids"

Packages are never searched for (no `node_modules`, no `site-packages`, no
global folders, packages.md §2): the application gives its schema packages
explicitly, as directories (`packages=`, named by their manifests), as a
mapping from names to directories, or as folders whose direct subdirectories
are packages (`folders=`). Given packages count as declared dependencies.
A package or a folder may also be a read-only file tree that code provides, an
`importlib.resources` `Traversable` (such as `importlib.resources.files("acme_ids") / "schema"`
inside a zip file), read by the same rules.
A package directory holds a manifest, `package.haus`, and one schema file,
`schema.haus`:

    { name: "@haus-fmt/money", version: "1.2.0" }

The manifest gives types their identity in every language (`@haus-fmt/money@1#Money`).
A package that is also an npm package has a `package.json` next to its manifest: its
`version`, when it is a string, must be the manifest's (`package-version`), so that a
package published with two versions is caught; nothing else in it is read.
A package's schema imports other packages by name, never files. Files outside
a schema package are identified by `./` and their path from the build's root
without `.schema.haus` (`./order#Order`, `./billing/order#Order`), the same in
every binding; an entry file whose name doesn't end in `.schema.haus` keeps its
whole name (`./app.haus#Root`). The names from the root to the entry file are
path names as an import spells them (else `import-not-found`, before it is
read). Their relative imports can't reach into a package directory. So a file's
id never has the form of a package's (`@org/name@N`), a standard module's
(`std/uuid`) or the prelude's (spec §13.3, "Identity"). A package's
`schema.haus` given as the entry file is that package.

A build has a root directory (spec §13.3, "The root"): the directory of the
real path of the schema file it starts from, or the `root` option, a directory
that contains it (a relative one is relative to the schema file's real
directory). Both are resolved to real paths once, at the start. A relative
import follows no link: from the importing file's real directory, its `..`
names go up, and those that go above the root are `import-outside-root`,
before anything is looked at; its other names go down one at a time, each
listed by its directory with that spelling and none a symbolic link (checked
without following it; a link is `import-not-found`, and nothing behind it is
looked at). So the file reached is inside the root. Then the directories from
the file's up to the root are looked at for a `package.haus` (`package-path`;
one that can't be listed is `import-not-found`), and the file is opened.
Messages show paths relative to the root (`../vendor/money` outside it), not
absolute ones.

Files are read as spec §13.3 says. The names looked up, `package.haus`,
`schema.haus`, `package.json` and each name of a relative import, must be
spelled as their directory lists them (a directory that can't be listed has
none of them). Every file read is a regular file: it is opened in its real
directory without following a link at its last name and without blocking,
checked on the opened file and read from it. A package's `package.haus`,
`schema.haus` and `package.json` are never links (its directory may be one). A schema file
and a `package.json` are at most 1 MiB (`file-too-large`), and each file is read
once, by its real path, also when it is needed in two roles: every use sees the
same bytes, and the checks of each role still apply to it. A build reads at most
256 schema files: the import of one more is `too-many-files`, before the file is
opened. So is a text that brings all of them above 16 MiB, and a directory whose
listing brings those of the build above 1,048,576 entries. Each directory is
listed once, and each import of a directory's files resolved once.
"""

from __future__ import annotations

import errno
import json
import os
import re
import stat
import threading
from collections.abc import Callable, Iterable, Iterator, Mapping
from dataclasses import dataclass
from functools import partial
from importlib.resources.abc import Traversable
from pathlib import Path
from typing import TypeAlias, TypeGuard, cast

from ._error_codes import ErrorCode
from ._errors import HausError
from ._parser import Parser
from ._schema_file import (
    FILE_PATH,
    MAX_FILES,
    MAX_SCHEMA_SIZE,
    PATH_NAME,
    ModuleError,
    ResolvedModule,
    escape,
    quote,
)
from ._value import Record, String

StrPath: TypeAlias = str | os.PathLike[str]
"""A file system path, as a string or a `Path`."""
PackageSource: TypeAlias = StrPath | Traversable
"""A package's directory, or a read-only file tree that code provides (an `importlib.resources` `Traversable`)."""
Packages: TypeAlias = Mapping[str, PackageSource] | Iterable[PackageSource]
"""Schema packages given explicitly: package directories or file trees (named by their manifests),
or a mapping from each package name to its directory or tree."""

MANIFEST = "package.haus"
"""The file name of a schema package's manifest."""
PACKAGE_SCHEMA = "schema.haus"
"""The file name of a schema package's one schema file, next to its manifest."""
PACKAGE_JSON = "package.json"
"""The file name of npm's package file, which may sit next to a manifest: its `version` is checked."""
MAX_MANIFEST_SIZE = 64 * 1024
"""A manifest is at most 64 KiB (spec §13.3, `package-manifest`)."""
MAX_PACKAGE_JSON_SIZE = 1024 * 1024
"""A `package.json` is at most 1 MiB (spec §13.3, `file-too-large`)."""
MAX_FOLDER_ENTRIES = 4096
"""A folder of packages has at most 4096 entries (spec §13.3, `too-many-files`)."""
MAX_TOTAL_SIZE = 16 * 1024 * 1024
"""All the texts of one build together: schema files, manifests and `package.json` files (spec §13.3)."""
MAX_LISTED_ENTRIES = 1024 * 1024
"""The entries of all the directories that a build lists to check how names are spelled (spec §13.3)."""
EXTENSION = ".schema.haus"
RESERVED_SCOPE = "@haus-fmt/"
"""The scope of the official packages (spec §13.3 `name`, packages.md §3): no other package may have a name in it."""
OFFICIAL_NAMES = frozenset(("@haus-fmt/money", "@haus-fmt/geo", "@haus-fmt/net"))
"""The official packages this library has built in (`_packages.OFFICIAL_DIRECTORIES`): the only names in the
reserved scope."""

_SEGMENT = r"(?!node_modules/|node_modules\Z)[a-z0-9][a-z0-9._-]*"
_NAME = re.compile(rf"@{_SEGMENT}/{_SEGMENT}")
"""A package name: npm's rules for scoped names, in lowercase; no part is `node_modules` (spec §13.3)."""
_MAX_NAME_LENGTH = 214
_NUMBER = r"(?:0|[1-9][0-9]*)"
_PRE = rf"(?:{_NUMBER}|[0-9]*[A-Za-z-][0-9A-Za-z-]*)"
_BUILD = r"[0-9A-Za-z-]+"
_SEMVER = re.compile(rf"{_NUMBER}\.{_NUMBER}\.{_NUMBER}(?:-{_PRE}(?:\.{_PRE})*)?(?:\+{_BUILD}(?:\.{_BUILD})*)?")
"""A semantic version (SemVer 2.0), with pre-release and build. ASCII digits only; always `fullmatch`."""

_NOFOLLOW: int = getattr(os, "O_NOFOLLOW", 0)
_OPEN_FLAGS = (
    os.O_RDONLY | _NOFOLLOW | getattr(os, "O_NONBLOCK", 0) | getattr(os, "O_NOCTTY", 0) | getattr(os, "O_BINARY", 0)
)
"""Never through a link; a FIFO or a device doesn't block the open (its type is checked right after), and a
terminal doesn't become the process's controlling terminal."""
_DIR_FLAGS = os.O_RDONLY | getattr(os, "O_DIRECTORY", 0) | _NOFOLLOW | getattr(os, "O_CLOEXEC", 0)
"""A directory of a relative import's walk, opened in the one before it, never through a link."""
_BY_HANDLE = (
    bool(_NOFOLLOW)
    and hasattr(os, "O_DIRECTORY")
    and os.open in os.supports_dir_fd
    and os.stat in os.supports_dir_fd
    and os.scandir in os.supports_fd
)
"""Whether relative imports are walked by handle (spec §13.3, packages.files.walk-by-handle): on Unix. On Windows
each name is checked with `lstat` and the file opened by its real path, where a directory swapped for a junction
between the check and the open could still be followed (the file opened is still checked to be a regular file)."""


def _is_tree(source: object) -> TypeGuard[Traversable]:
    """A file tree given in code: a `Traversable` that isn't a path (a `Path` is read as a directory on disk)."""
    return isinstance(source, Traversable) and not isinstance(source, (str, os.PathLike))


@dataclass(frozen=True, slots=True)
class Manifest:
    """A schema package's `package.haus`. Fields other than `name` and `version` are ignored."""

    name: str
    version: str
    dir: Path | Traversable
    """The package directory, with the manifest and `schema.haus`, or the file tree given in code."""

    @property
    def major(self) -> str:
        return self.version.split(".")[0]


def _is_link(st: os.stat_result) -> bool:
    """Whether `lstat` saw a symbolic link, or on Windows any reparse point (a junction too)."""
    return stat.S_ISLNK(st.st_mode) or bool(getattr(st, "st_file_attributes", 0) & stat.FILE_ATTRIBUTE_REPARSE_POINT)


class BuildTooLarge(ModuleError):
    """A build over a limit of all its files or directories together (spec §13.3): no package is skipped for it, as
    for an error of its own."""

    def __init__(self, reason: str) -> None:
        super().__init__("too-many-files", reason)


def total_too_large() -> BuildTooLarge:
    return BuildTooLarge(f"the build's texts are larger than {MAX_TOTAL_SIZE >> 20} MiB together")


class _Budget:
    """What a build may still read and list."""

    __slots__ = ("entries", "size")

    def __init__(self) -> None:
        self.size = MAX_TOTAL_SIZE
        self.entries = MAX_LISTED_ENTRIES

    def read(self, chunks: Callable[[int], bytes], limit: int, too_large: ModuleError) -> bytes:
        """The bytes that `chunks` gives, asked for at most so many at a time, until there are none: at most `limit`
        of them, and what is left of the build's."""
        most = min(limit, self.size)
        out: list[bytes] = []
        size = 0
        while size <= most and (chunk := chunks(most + 1 - size)):
            out.append(chunk)
            size += len(chunk)
        if size > most:
            raise too_large if most == limit else total_too_large()
        self.size -= size
        return b"".join(out)

    def names(self, directory: Path | int) -> frozenset[str]:
        """The names a directory lists, counted as they are read."""
        out: list[str] = []
        with os.scandir(directory) as entries:
            for entry in entries:
                self.entries -= 1
                if self.entries < 0:
                    raise BuildTooLarge(f"the directories of the build list more than {MAX_LISTED_ENTRIES} entries")
                out.append(entry.name)
        return frozenset(out)


def _read_file(
    path: Path,
    limit: int,
    what: str,
    budget: _Budget,
    *,
    irregular: ErrorCode,
    too_large: ErrorCode,
    dir_fd: int | None = None,
) -> bytes:
    """The bytes of the regular file `path`, which is not a link, at most `limit` of them (spec §13.3).

    Opened without following a link and without blocking (a FIFO), and checked
    on the opened file, so that the file checked is the file read. With `dir_fd`,
    the handle of `path`'s directory (`_walk`), its name is opened in that
    directory. Where there is no `O_NOFOLLOW` (Windows), `lstat` first and the
    opened file must be the same file. Raises `ModuleError` (`irregular`,
    `too_large`) without reading the file, and `OSError` (such as
    `FileNotFoundError`) for one that can't be opened.
    """
    refused = ModuleError(irregular, f"{what} is a symbolic link or not a regular file; it is not read")
    before = None
    if not _NOFOLLOW:
        before = os.lstat(path)
        if not stat.S_ISREG(before.st_mode):
            raise refused
    try:
        fd = os.open(path.name, _OPEN_FLAGS, dir_fd=dir_fd) if dir_fd is not None else os.open(path, _OPEN_FLAGS)
    except OSError as e:
        if e.errno in (errno.ELOOP, errno.EMLINK):  # a link (EMLINK on FreeBSD)
            raise refused from None
        raise
    try:
        st = os.fstat(fd)
        if not stat.S_ISREG(st.st_mode) or (
            before is not None and (st.st_ino, st.st_dev) != (before.st_ino, before.st_dev)
        ):
            raise refused
        larger = ModuleError(too_large, f"{what} is larger than {limit // 1024} KiB; it is not read")
        if st.st_size > limit:
            raise larger
        if st.st_size > budget.size:
            raise total_too_large()
        return budget.read(partial(os.read, fd), limit, larger)
    finally:
        os.close(fd)


class _Files:
    """Every file read for one schema, by real path (each is read once), the directories listed, and the root
    that messages show paths from (spec §13.3)."""

    __slots__ = ("_listings", "_read", "budget", "root")

    def __init__(self, root: Path | None = None) -> None:
        self.root = root
        """The build's root (a real path): messages show paths relative to it. None: as given."""
        self.budget = _Budget()
        self._read: dict[str, bytes] = {}
        self._listings: dict[Path, frozenset[str] | None] = {}

    def read(
        self,
        path: Path,
        limit: int,
        what: str,
        *,
        irregular: ErrorCode,
        too_large: ErrorCode,
        dir_fd: int | None = None,
    ) -> bytes:
        """`_read_file` on `path`'s name in its real directory, or the bytes already read from the same real path,
        checked for this use. With `dir_fd`, `path` is a real path that `_walk` reached and `dir_fd` the handle of
        its directory: the file is opened there, its path not resolved again."""
        real = str(path) if dir_fd is not None else os.path.realpath(path)
        if (data := self._read.get(real)) is None:
            opened = path if dir_fd is not None else Path(os.path.realpath(path.parent)) / path.name
            data = self._read[real] = _read_file(
                opened, limit, what, self.budget, irregular=irregular, too_large=too_large, dir_fd=dir_fd
            )
            return data
        # Read in another role: this use's checks, on the path it uses and the bytes read.
        st = os.lstat(path) if dir_fd is None else os.stat(path.name, dir_fd=dir_fd, follow_symlinks=False)
        if not stat.S_ISREG(st.st_mode):
            raise ModuleError(irregular, f"{what} is a symbolic link or not a regular file; it is not read")
        if len(data) > limit:
            raise ModuleError(too_large, f"{what} is larger than {limit // 1024} KiB; it is not read")
        return data

    def listing(self, directory: Path, fd: int | None = None) -> frozenset[str] | None:
        """The names `directory` lists, or None if it can't be listed (spec §13.3, "Spelling"): listed once for a
        build, through the handle `fd` if one is given. It decides only how a name is spelled; what a name is, is
        checked on every walk (`_walk`)."""
        if directory in self._listings:
            return self._listings[directory]
        try:
            names: frozenset[str] | None = self.budget.names(directory if fd is None else fd)
        except OSError:
            names = None
        self._listings[directory] = names
        return names

    def listed(self, directory: Path, name: str, fd: int | None = None) -> bool:
        """Whether `directory` lists `name`, spelled so, also where the file system ignores case. A directory that
        can't be listed lists nothing."""
        return name in (self.listing(directory, fd) or ())

    def shown(self, path: StrPath, given: StrPath | None = None) -> str:
        """`path` as a message shows it (`relative`), escaped."""
        return escape(self.relative(path, given))

    def relative(self, path: StrPath, given: StrPath | None = None) -> str:
        """`path` as messages show it, from its real directory, relative to the root (`../vendor/x` outside it)
        (spec §13.3, "The root"), with `/` between names on every system, like import paths. On another drive than
        the root (Windows), as the application gave it (`given`, else `path`): never made absolute."""
        if self.root is None:
            return str(path)
        absolute = os.path.abspath(path)
        real = os.path.join(os.path.realpath(os.path.dirname(absolute)), os.path.basename(absolute))
        try:
            return os.path.relpath(real, self.root).replace(os.sep, "/")
        except ValueError:  # another drive
            return str(given if given is not None else path)


def too_many_files() -> ModuleError:
    """The error of an import that would open one schema file more than a schema may have (spec §13.3)."""
    return ModuleError("too-many-files", f"more than {MAX_FILES} schema files are imported")


def _decode(data: bytes, what: str) -> str:
    try:
        return data.decode("utf-8")
    except UnicodeDecodeError:
        raise ModuleError("invalid-utf8", f"{what} is not UTF-8") from None


def _invalid(shown: str, why: str) -> ModuleError:
    return ModuleError("package-manifest", f"{shown} is not a valid manifest: {why}")


def read_manifest(path: StrPath) -> Manifest:
    """Read and check a schema package manifest (spec §13.3).

    Raises `OSError` for a file that can't be read, and `ModuleError` with the
    code `package-manifest` for one that isn't a manifest (more than 64 KiB, not
    one record, a `name` that isn't a lowercase `@org/name`, a `version` that
    isn't a semantic version), `package-path` for a link or a file that isn't
    regular (not read).
    """
    return _read_manifest(path, _Files())


def _read_manifest(path: StrPath, files: _Files) -> Manifest:
    path = Path(os.path.abspath(path))
    shown = files.shown(path)
    data = files.read(
        path, MAX_MANIFEST_SIZE, f"the manifest {shown}", irregular="package-path", too_large="package-manifest"
    )
    return _parse_manifest(data, shown, path.parent)


def decode_text(data: bytes, what: str) -> str:
    """UTF-8 `data` as text; `invalid-utf8` (a `ModuleError`) otherwise."""
    return _decode(data, what)


def parse_manifest(data: bytes, shown: str) -> Manifest:
    """A manifest's text (a package value's, packages.md §3), checked as one read from a file (spec §13.3)."""
    return _parse_manifest(data, shown, Path())


def _parse_manifest(data: bytes, shown: str, directory: Path | Traversable) -> Manifest:
    try:
        values = Parser(data.decode("utf-8")).parse_sequence()
    except UnicodeDecodeError:
        raise _invalid(shown, "it is not UTF-8") from None
    except HausError as e:  # its own message could quote the file
        raise _invalid(shown, f"it is not haus ({e.code})") from None
    match values:
        case [Record(fields)]:
            pass
        case _:
            raise _invalid(shown, "a manifest is one record, { name: …, version: … }")

    def text(key: str) -> str:
        match fields.get(key):
            case String(value):
                return value
            case _:
                raise _invalid(shown, f"it needs a string field {key}")

    manifest = Manifest(text("name"), text("version"), directory)
    if not _NAME.fullmatch(manifest.name) or len(manifest.name) > _MAX_NAME_LENGTH:
        raise _invalid(
            shown,
            f'the name "{quote(manifest.name)}" isn\'t @org/name in lowercase'
            " (a-z, 0-9, -, ., _, no part node_modules, at most 214 characters)",
        )
    if manifest.name.startswith(RESERVED_SCOPE) and manifest.name not in OFFICIAL_NAMES:
        raise _invalid(
            shown,
            f'the name "{quote(manifest.name)}" is in the scope {RESERVED_SCOPE}, reserved for the official packages'
            f" built in ({', '.join(sorted(OFFICIAL_NAMES))})",
        )
    if not _SEMVER.fullmatch(manifest.version):
        raise _invalid(shown, f'the version "{quote(manifest.version)}" isn\'t a semantic version, like 1.2.0')
    return manifest


def schema_path(manifest: Manifest) -> Path:
    """The package's schema file, `schema.haus` next to its manifest (spec §13.3), for a package on disk.

    Checked, not read: raises `FileNotFoundError` if its directory doesn't list it
    (spelled so), and `ModuleError` (`package-path`) for a symbolic link or a file
    that isn't regular.
    """
    if not isinstance(manifest.dir, Path):
        raise TypeError(f"{quote(manifest.name)} is a file tree, not a directory on disk")
    path = manifest.dir / PACKAGE_SCHEMA
    if not _Files().listed(manifest.dir, PACKAGE_SCHEMA):
        raise FileNotFoundError(
            f"{quote(manifest.name)} has no {PACKAGE_SCHEMA} next to its manifest ({escape(str(manifest.dir))})"
        )
    if not stat.S_ISREG(os.lstat(path).st_mode):
        raise ModuleError(
            "package-path",
            f"{quote(manifest.name)}: its {PACKAGE_SCHEMA} is a symbolic link or not a regular file; it is not read",
        )
    return path


def _ancestors(directory: Path) -> Iterator[Path]:
    yield directory
    yield from directory.parents


def _stem(path: Path) -> str:
    return path.as_posix().removesuffix(EXTENSION)


def _package_of(file: Path, files: _Files) -> Manifest | None:
    """The manifest of the package whose schema is `file`, if it is one (`schema.haus` next to a manifest)."""
    if file.name == PACKAGE_SCHEMA and files.listed(file.parent, MANIFEST):
        return _read_manifest(file.parent / MANIFEST, files)
    return None


def _relative(file: Path, root: Path) -> Path:
    """`file` relative to `root` (with `..` where it is outside), or absolute if it can't be (another drive)."""
    try:
        return Path(os.path.relpath(file, root))
    except ValueError:
        return file


def identify(path: StrPath, root: StrPath | None = None) -> str:
    """The identity of a schema file (spec §13.3).

    `@haus-fmt/money@1` for a package's `schema.haus`; for other files, `./` and
    their path from `root` without `.schema.haus` at its end, `root` being the
    build's root, by default the file's own directory (`./order`,
    `./billing/order`; `./app.haus` for `app.haus`). The same in every binding,
    and never the form of a package's, a standard module's or the prelude's id
    (spec §13.3, "Identity").
    """
    file, files = Path(os.path.abspath(path)), _Files()
    return _identify(file, _package_of(file, files), root, files)


def _identify(file: Path, package: Manifest | None, root: StrPath | None, files: _Files) -> str:
    if package is not None:
        return f"{package.name}@{package.major}"
    file = Path(os.path.realpath(file))
    return _file_id(_stem(_relative(file, Path(os.path.realpath(root)) if root is not None else file.parent)))


def _file_id(path: str) -> str:
    """A file's id (spec §13.3, "Identity", packages.identity.file-prefix): `./` and its path from the root without
    `.schema.haus`, so never a package's (`@org/name@N`), a standard module's (`std/uuid`) or the prelude's, whatever
    the file is called: `./std/uuid#Uuid` for `std/uuid.schema.haus`, and a codec for `std/uuid#Uuid` never runs on
    it."""
    return f"./{path}"


def _entry_names(entry: Path, root: Path) -> None:
    """The names from the root to the entry file (its directories and its own name), real paths both, are path
    names as an import spells them (spec §13.3, packages.identity.entry-names): else `import-not-found`, naming
    the name, before the file is read."""
    for name in entry.relative_to(root).parts:
        if not PATH_NAME.fullmatch(name):
            raise ModuleError(
                "import-not-found",
                f"{quote(name)} on the path of the schema file from the build's root is not a name an import can"
                " spell (letters, digits, '_', '-' and '.', not first): the file has no id, and it is not read",
            )


def read_module(path: StrPath, root: StrPath | None = None) -> ResolvedModule:
    """A schema file as a resolved module: its key (real path), identity (see `identify`), text and package version.

    The file is regular and at most 1 MiB (`file-too-large`); it is read from
    its real path, without following links.
    """
    return _read_module(path, root, _Files())


def _read_module(path: StrPath, root: StrPath | None, files: _Files, dir_fd: int | None = None) -> ResolvedModule:
    """`read_module`; with `dir_fd`, `path` is a real path `_walk` reached and `dir_fd` its directory's handle."""
    file = Path(os.path.abspath(path))
    package = _package_of(file, files)
    key = file if dir_fd is not None else Path(os.path.realpath(file))
    what = f"the schema file {files.shown(key)}"
    data = files.read(
        key, MAX_SCHEMA_SIZE, what, irregular="import-not-found", too_large="file-too-large", dir_fd=dir_fd
    )
    identity = _identify(file, package, root, files)
    shown = files.relative(key) if files.root is not None else None
    return ResolvedModule(str(key), identity, _decode(data, what), package.version if package else None, shown)


class _Directory:
    """A package directory on disk: its files are opened in its real directory, never through a link."""

    __slots__ = ("_files", "given", "path")

    def __init__(self, path: Path, files: _Files, given: StrPath) -> None:
        self.path = path
        self._files = files
        self.given = given
        """The directory as the application gave it, shown where it can't be shown relative to the root."""

    @property
    def dir(self) -> Path:
        return self.path

    @property
    def shown(self) -> str:
        return self._files.shown(self.path, self.given)

    def where(self, name: str) -> str:
        return self._files.shown(self.path / name, os.path.join(self.given, name))

    def has(self, name: str) -> bool:
        return self._files.listed(self.path, name)

    def read(self, name: str, limit: int, what: str, *, irregular: ErrorCode, too_large: ErrorCode) -> bytes:
        return self._files.read(self.path / name, limit, what, irregular=irregular, too_large=too_large)

    def key(self) -> str:
        return str(Path(os.path.realpath(self.path)) / PACKAGE_SCHEMA)

    def place(self) -> str:
        """Where its schema is, for messages: relative to the root, not escaped."""
        return self._files.relative(self.path / PACKAGE_SCHEMA, os.path.join(self.given, PACKAGE_SCHEMA))


class _Tree:
    """A package given in code as a read-only file tree (spec §13.3, `packages.explicit.file-tree`).

    The same rules as a directory: exact names (as `iterdir` lists them), regular files only (`is_file`; a tree
    that can hold links is expected to follow none), the limits, each file read once."""

    __slots__ = ("_budget", "_entries", "_read", "tree")

    def __init__(self, tree: Traversable, budget: _Budget) -> None:
        self.tree = tree
        self._budget = budget
        self._entries: dict[str, Traversable] | None = None
        self._read: dict[str, bytes] = {}

    @property
    def dir(self) -> Traversable:
        return self.tree

    @property
    def shown(self) -> str:
        return f"the file tree {escape(self.tree.name)}"

    def where(self, name: str) -> str:
        return f"{escape(self.tree.name)}/{escape(name)} (a file tree)"

    def entries(self) -> dict[str, Traversable]:
        """The tree's entries that a build looks up (`package.haus`, `schema.haus`, `package.json`), by name; none
        for one that can't be listed. The listing is read once, and only those names are kept."""
        if self._entries is None:
            try:
                self._entries = {e.name: e for e in self.tree.iterdir() if e.name in _LOOKED_UP}
            except (OSError, ValueError):
                self._entries = {}
        return self._entries

    def has(self, name: str) -> bool:
        return name in self.entries()

    def read(self, name: str, limit: int, what: str, *, irregular: ErrorCode, too_large: ErrorCode) -> bytes:
        if (data := self._read.get(name)) is None:
            entry = self.entries().get(name)
            if entry is None:
                raise FileNotFoundError(f"{what} is not there")
            if isinstance(entry, os.PathLike):
                # A file on disk (a namespace package's MultiplexedPath lists Paths): as a directory's file, opened
                # in its real directory without following a link (`is_file` would follow one).
                path = Path(os.fspath(entry))
                opened = Path(os.path.realpath(path.parent)) / path.name
                data = _read_file(opened, limit, what, self._budget, irregular=irregular, too_large=too_large)
                self._read[name] = data
                return data
            if not entry.is_file():
                raise ModuleError(irregular, f"{what} is not a regular file; it is not read")
            larger = ModuleError(too_large, f"{what} is larger than {limit // 1024} KiB; it is not read")
            with entry.open("rb") as stream:
                data = self._read[name] = self._budget.read(stream.read, limit, larger)
        if len(data) > limit:
            raise ModuleError(too_large, f"{what} is larger than {limit // 1024} KiB; it is not read")
        return data

    def key(self) -> str:
        return f"{str(self.tree).rstrip('/')}/{PACKAGE_SCHEMA}"

    def place(self) -> str:
        """Where its schema is, for messages, not escaped."""
        return f"{self.tree.name}/{PACKAGE_SCHEMA} (a file tree)"

    @property
    def name(self) -> str:
        return self.tree.name

    def subtrees(self) -> Iterator[Traversable]:
        yield from self.tree.iterdir()


_Source: TypeAlias = _Directory | _Tree

_LOOKED_UP = frozenset((MANIFEST, PACKAGE_SCHEMA, PACKAGE_JSON))
"""The names a build looks up in a package's directory or tree."""


def check_no_rules_field(manifest: bytes, name: str, where: str) -> None:
    """A manifest with the field `rules` of packages.md 0.2 is `package-manifest` (packages.md §4): a package's
    rules are written in its schema.haus now, and one that still lists them would otherwise load with its rules
    unchecked. The manifest's other checks are `_parse_manifest`'s."""
    try:
        values = Parser(manifest.decode("utf-8")).parse_sequence()
    except (UnicodeDecodeError, HausError):
        return
    match values:
        case [Record(fields)] if "rules" in fields:
            raise ModuleError(
                "package-manifest",
                f"{quote(name)} ({escape(where)}): its manifest has the field rules of packages.md 0.2, which is gone:"
                " a package's rules are written in its schema.haus, in the rule language (rules.md)",
            )
        case _:
            pass


@dataclass(frozen=True, slots=True)
class ReadPackage:
    """A package's files as read from a directory or a file tree: its manifest's and schema's bytes, where it is
    (for messages), and its source."""

    manifest: Manifest
    manifest_bytes: bytes
    schema_bytes: bytes
    shown: str
    source: _Source


def _manifest_of(source: _Source) -> Manifest:
    """The checked manifest of a package directory or tree."""
    where = source.where(MANIFEST)
    data = source.read(
        MANIFEST, MAX_MANIFEST_SIZE, f"the manifest {where}", irregular="package-path", too_large="package-manifest"
    )
    return _parse_manifest(data, where, source.dir)


@dataclass(frozen=True, slots=True)
class _Given:
    """A package given to a resolver: its manifest, where it is, and whether it was given by its directory (or as a
    tree), not found in a folder."""

    manifest: Manifest
    direct: bool
    source: _Source


class FileResolver:
    """Finds relative files next to the importing file, and the packages it is given (spec §13.3).

    `packages` are package directories, each named by its manifest, or a mapping
    from each package name to its directory (the name must be the manifest's);
    each of `folders` is a directory whose direct subdirectories with a
    `package.haus` are packages (at most 4096 entries). Each of them may also be
    a read-only file tree given in code, an `importlib.resources` `Traversable`
    that isn't a path (`importlib.resources.files("acme_ids") / "schema"` in a zip
    file, say), read by the same rules. Relative directories are relative to
    `base`. Nothing else is searched: given packages are the declared
    dependencies. A given directory without `package.haus`, or a folder that
    isn't a directory, raises `ModuleError` (`import-not-found`) here.

    `root` is the build's root directory (spec §13.3, "The root"), relative to
    `base`; by default `base`, resolved to a real path once. A relative import
    whose `..` names go above it fails with `import-outside-root`, one with a
    symbolic link on its path with `import-not-found` (no link is followed), and
    messages show paths relative to it.

    The given packages are read when the first package is imported. A manifest
    given by its directory is checked then; a subdirectory of a folder whose
    manifest is invalid is ignored, and named when an import isn't found. One
    name has one package: a package given by its directory is used instead of
    the ones in folders with its name, and two different packages with one
    name are an error (`duplicate-package`). Copies whose `package.haus` and
    `schema.haus` are byte for byte the same are one package; their imports
    reach the same packages, since packages are found by name only.

    Each file is read once by a resolver: make a new one to see changed files.
    A resolver may be shared by threads loading schemas at once: it resolves
    one import at a time.
    """

    __slots__ = (
        "_by_name",
        "_dirs",
        "_files",
        "_folders",
        "_invalid",
        "_lock",
        "_modules",
        "_named",
        "_opened",
        "_package_keys",
        "_real_base",
        "_resolved",
        "base",
        "entry_package",
        "root",
    )

    base: Path
    """Where relative imports of a root file without a key resolve from, and relative directories."""
    root: Path
    """The build's root directory, a real path: relative imports don't reach outside it."""

    def __init__(
        self,
        base: StrPath | None = None,
        packages: Packages = (),
        *,
        folders: Iterable[PackageSource] = (),
        root: StrPath | None = None,
    ) -> None:
        if isinstance(packages, (str, os.PathLike)) or _is_tree(packages):
            raise TypeError("packages is a list of package directories or a mapping from names, not one path")
        self.base = Path(base) if base is not None else Path.cwd()
        self._real_base = Path(os.path.realpath(self.base))
        self.root = Path(os.path.realpath(self._path(root))) if root is not None else self._real_base
        self._files = _Files(self.root)
        """Every file read, by real path: each is read once, whatever it is read as; and the directories listed."""
        self._named: tuple[tuple[str, _Source], ...] = ()
        self._dirs: tuple[_Source, ...] = ()
        if isinstance(packages, Mapping):
            named = cast(Mapping[str, PackageSource], packages)
            self._named = tuple((name, self._source(p)) for name, p in named.items())
        else:
            self._dirs = tuple(self._source(p) for p in packages)
        self._folders = tuple(self._source(f) for f in folders)
        # The configuration is checked here, not at some import.
        for source in (*(s for _, s in self._named), *self._dirs):
            if not source.has(MANIFEST):
                raise ModuleError("import-not-found", f"the package directory {source.shown} has no {MANIFEST}")
        for folder in self._folders:
            if not (folder.tree.is_dir() if isinstance(folder, _Tree) else folder.path.is_dir()):
                raise ModuleError("import-not-found", f"the package folder {folder.shown} is not a directory")
        self._by_name: dict[str, list[_Given]] | None = None
        self._invalid: list[str] = []
        """Subdirectories of folders whose manifests are invalid, as `folder/name`."""
        self._modules: dict[str, ResolvedModule] = {}
        """Every module resolved, by real path for files and by name for packages."""
        self._resolved: dict[tuple[Path, str], ResolvedModule] = {}
        """The files relative imports reached, by the importing file's directory and the import as written."""
        self._opened = 0
        """The schema files opened outside packages: at most `MAX_FILES`, the entry included."""
        self._package_keys: dict[str, str] = {}
        """The key of each package's schema, with the package's name as messages quote it."""
        self.entry_package: str | None = None
        """The name of the package whose `schema.haus` is the entry file (`for_root`), if it is one."""
        self._lock = threading.Lock()
        """Held by `resolve`: the caches above are read and filled by one import at a time."""

    def _path(self, path: StrPath) -> Path:
        return Path(os.path.abspath(self.base / path))

    def _source(self, source: PackageSource) -> _Source:
        if _is_tree(source):
            return _Tree(source, self._files.budget)
        if isinstance(source, (str, os.PathLike)):
            return _Directory(self._path(source), self._files, source)
        raise TypeError(f"a package is a directory or an importlib.resources Traversable, not {type(source).__name__}")

    def _scan(self, folder: _Source) -> list[tuple[str, _Source]]:
        """The direct subdirectories of `folder` (links to directories too) that list a `package.haus`, each with
        how a message names it: the folder's last name and its own (spec §13.3).

        The folder's last name is the last name of its real path, however the folder was given (`./schemas/` and a
        link to `schemas` are both `schemas`)."""
        found: list[tuple[str, _Source]] = []

        def too_many() -> ModuleError:
            return ModuleError(
                "too-many-files", f"the package folder {folder.shown} has more than {MAX_FOLDER_ENTRIES} entries"
            )

        if isinstance(folder, _Tree):
            for count, entry in enumerate(folder.subtrees(), 1):
                if count > MAX_FOLDER_ENTRIES:
                    raise too_many()
                try:
                    label = f"{escape(folder.name)}/{escape(entry.name)}"
                    if isinstance(entry, os.PathLike):
                        # A directory on disk (a namespace package's MultiplexedPath lists Paths): a tree follows no
                        # links, so a link is skipped; the others are read as directories are.
                        path = Path(os.fspath(entry))
                        if not _is_link(os.lstat(path)) and path.is_dir() and self._files.listed(path, MANIFEST):
                            found.append((label, _Directory(path, self._files, path)))
                    elif entry.is_dir() and (package := _Tree(entry, self._files.budget)).has(MANIFEST):
                        found.append((label, package))
                except OSError:  # an entry that can't be read is skipped
                    continue
            return sorted(found, key=lambda f: f[0])
        real = os.path.realpath(folder.path)
        with os.scandir(real) as entries:
            for count, dir_entry in enumerate(entries, 1):
                if count > MAX_FOLDER_ENTRIES:
                    raise too_many()
                try:
                    path = Path(dir_entry.path)
                    if dir_entry.is_dir() and self._files.listed(path, MANIFEST):
                        label = f"{escape(os.path.basename(real))}/{escape(dir_entry.name)}"
                        given = os.path.join(folder.given, dir_entry.name)
                        found.append((label, _Directory(path, self._files, given)))
                except OSError:  # an entry that can't be read is skipped
                    continue
        return sorted(found, key=lambda f: f[0])

    def _given(self) -> dict[str, list[_Given]]:
        """Every given package by name. Read once, at the first package import."""
        if self._by_name is not None:
            return self._by_name
        direct: dict[str, list[_Given]] = {}
        for name, source in self._named:
            direct.setdefault(name, []).append(_Given(_manifest_of(source), True, source))
        for source in self._dirs:
            manifest = _manifest_of(source)
            direct.setdefault(manifest.name, []).append(_Given(manifest, True, source))
        in_folders: dict[str, list[_Given]] = {}
        for folder in self._folders:
            for label, source in self._scan(folder):
                try:
                    manifest = _manifest_of(source)
                except BuildTooLarge:
                    raise
                except (OSError, ModuleError):
                    self._invalid.append(label)
                    continue
                # Another version in its package.json: skipped the same way (spec §13.3).
                if self._version_mismatch(source, manifest) is not None:
                    self._invalid.append(label)
                    continue
                in_folders.setdefault(manifest.name, []).append(_Given(manifest, False, source))
        # A package given by its directory is used instead of the ones in folders with its name. Those that only the
        # entry file's package replaces are kept, to be compared: they are given whatever is compiled.
        self._by_name = in_folders | direct
        if (own := self.entry_package) is not None and len(direct[own]) == 1:
            self._by_name[own] = direct[own] + in_folders.get(own, [])
        return self._by_name

    def _not_found(self, name: str) -> LookupError:
        given = sorted(self._given())
        listed = ", ".join(quote(n) for n in given[:10]) + (f" and {len(given) - 10} more" if len(given) > 10 else "")
        message = f"package {quote(name)} is not among the packages given to the resolver ({listed or 'none'})"
        if self._invalid:
            dirs = ", ".join(self._invalid[:10])
            more = f" and {len(self._invalid) - 10} more" if len(self._invalid) > 10 else ""
            message += (
                f"; these package directories were skipped (no valid {MANIFEST},"
                f" or another version in their {PACKAGE_JSON}): {dirs}{more}"
            )
        return LookupError(message)

    def _package(self, name: str) -> ResolvedModule:
        if (known := self._modules.get(name)) is not None:
            return known
        given = self._given().get(name)
        if not given:
            raise self._not_found(name)
        for g in given:
            if g.manifest.name != name:
                raise LookupError(
                    f"{g.source.where(MANIFEST)} names the package {quote(g.manifest.name)}, not {quote(name)}"
                )
        for g in given:
            if (mismatch := self._version_mismatch(g.source, g.manifest)) is not None:
                raise ModuleError("package-version", mismatch)
        # Each copy's files are read once; equal bytes are one package. One given by its directory is used instead of
        # those in folders, which `_given` keeps for the entry file's package.
        given = [g for g in given if g.direct] or given
        copies = [(g, self._package_files(g)) for g in given]
        (first, files), *others = copies
        for other, other_files in others:
            if other_files != files:
                raise ModuleError(
                    "duplicate-package",
                    f"two packages are called {quote(name)}: {quote(first.manifest.version)} in {first.source.shown}"
                    f" and {quote(other.manifest.version)} in {other.source.shown}; give one of them",
                )
        text = _decode(files[1], f"the {PACKAGE_SCHEMA} of {quote(name)}")
        module = ResolvedModule(
            first.source.key(), f"{name}@{first.manifest.major}", text, first.manifest.version, first.source.place()
        )
        self._modules[name] = module
        self._package_keys[module.key] = quote(name)
        return module

    def _version_mismatch(self, source: _Source, manifest: Manifest) -> str | None:
        """Why the `package.json` next to the manifest gives another version, or None if it doesn't (spec §13.3).

        A package given explicitly is checked too, as npm would install it: a different version is
        `package-version` for a package given by its directory, and skips a package of a folder.
        Python has no npm mode, so the `package.json` only gives a version, and one that can't be read is
        ignored (spec §13.3, "Package versions"): a link or not a regular file, larger than 1 MiB, not
        valid JSON, not an object, or a `version` that isn't a string gives no version. The message
        quotes the version only when it is a semantic version.
        """
        if not source.has(PACKAGE_JSON):
            return None
        try:
            data = source.read(
                PACKAGE_JSON,
                MAX_PACKAGE_JSON_SIZE,
                f"{quote(manifest.name)}: its {PACKAGE_JSON}",
                irregular="package-path",
                too_large="file-too-large",
            )
            package = json.loads(data.decode("utf-8"))
        except BuildTooLarge:
            raise
        except (OSError, ModuleError, ValueError, RecursionError):  # JSONDecodeError and UnicodeDecodeError too
            return None
        match package:
            case {"version": str(version)} if version != manifest.version:
                theirs = (
                    f"version {quote(version)}"
                    if _SEMVER.fullmatch(version)
                    else "a version that isn't a semantic version"
                )
                return (
                    f"{quote(manifest.name)}: its {MANIFEST} says version {quote(manifest.version)},"
                    f" its {PACKAGE_JSON} {theirs} ({source.shown})"
                )
            case _:
                return None

    def _package_files(self, given: _Given) -> tuple[bytes, bytes]:
        """The bytes of a package's `package.haus` and `schema.haus`, regular files that aren't links."""
        source, name = given.source, quote(given.manifest.name)
        if not source.has(PACKAGE_SCHEMA):
            raise FileNotFoundError(f"{name} has no {PACKAGE_SCHEMA} next to its manifest ({source.shown})")
        manifest = source.read(
            MANIFEST,
            MAX_MANIFEST_SIZE,
            f"{name}: its {MANIFEST}",
            irregular="package-path",
            too_large="package-manifest",
        )
        check_no_rules_field(manifest, given.manifest.name, source.shown)
        return (
            manifest,
            source.read(
                PACKAGE_SCHEMA,
                MAX_SCHEMA_SIZE,
                f"{name}: its {PACKAGE_SCHEMA}",
                irregular="package-path",
                too_large="file-too-large",
            ),
        )

    def _walk(self, directory: Path, names: list[str]) -> Path:
        """The file `names` name from the real directory `directory`, walked down one name at a time (spec §13.3,
        "Resolution"): each spelled as its directory lists it, also where the file system ignores case or Unicode
        normalization (`./Common` isn't `common.schema.haus`), and none a symbolic link, checked without following
        it, so nothing behind a link is looked at. Each name but the last is a directory. The path reached has no
        links: it is a real path. A directory that can't be listed lists nothing.
        """
        path = directory
        for i, part in enumerate(names):
            if not self._files.listed(path, part):
                wanted = self._files.shown(directory.joinpath(*names))
                raise FileNotFoundError(
                    f"file not found: {wanted} (no {escape(part)} in {self._files.shown(path)},"
                    " spelled as the directory lists it)"
                )
            path = path / part
            try:
                st = os.lstat(path)
            except OSError:
                raise FileNotFoundError(f"file not found: {self._files.shown(path)}") from None
            self._step(st, part, path, last=i == len(names) - 1)
        return path

    def _step(self, st: os.stat_result, part: str, path: Path, *, last: bool) -> None:
        """A name of a relative import's walk, as `lstat` saw it: no link, and a directory unless it is the last."""
        if _is_link(st):
            raise ModuleError(
                "import-not-found",
                f"{escape(part)} is a symbolic link; a relative import follows no link, and nothing behind it is read",
            )
        if not last and not stat.S_ISDIR(st.st_mode):
            raise FileNotFoundError(f"file not found: {self._files.shown(path)} is not a directory")

    def _walk_by_handle(self, directory: Path, names: list[str]) -> tuple[Path, int]:
        """`_walk` on handles (spec §13.3, packages.files.walk-by-handle): each directory of the path is opened in
        the one before it (the first is the importing file's real directory) without following a link, and listed
        through its handle for the spelling, so that a directory swapped for a link after it was looked at is never
        followed. Gives the real path reached and the handle of its directory, which the caller closes: the file is
        opened in it (`_read_file`)."""
        fd = os.open(directory, _DIR_FLAGS)
        try:
            path = directory
            for i, part in enumerate(names):
                if not self._files.listed(path, part, fd):
                    wanted = self._files.shown(directory.joinpath(*names))
                    raise FileNotFoundError(
                        f"file not found: {wanted} (no {escape(part)} in {self._files.shown(path)},"
                        " spelled as the directory lists it)"
                    )
                path = path / part
                try:
                    st = os.stat(part, dir_fd=fd, follow_symlinks=False)
                except OSError:
                    raise FileNotFoundError(f"file not found: {self._files.shown(path)}") from None
                last = i == len(names) - 1
                self._step(st, part, path, last=last)
                if last:
                    return path, fd
                try:  # no link, also one put there since the lstat: O_NOFOLLOW
                    inner = os.open(part, _DIR_FLAGS, dir_fd=fd)
                except OSError as e:
                    try:  # swapped since the lstat: said as the walk says it
                        now: os.stat_result | None = os.stat(part, dir_fd=fd, follow_symlinks=False)
                    except OSError:
                        now = None
                    if now is not None:
                        self._step(now, part, path, last=False)
                        if e.errno in (errno.EACCES, errno.EPERM):  # can't be listed: it lists nothing
                            raise FileNotFoundError(
                                f"file not found: {self._files.shown(directory.joinpath(*names))} (no"
                                f" {escape(names[i + 1])} in {self._files.shown(path)}, spelled as the directory"
                                " lists it)"
                            ) from None
                    raise FileNotFoundError(f"file not found: {self._files.shown(path)}") from None
                os.close(fd)
                fd = inner
            raise AssertionError("a relative import names a file")
        except BaseException:
            os.close(fd)
            raise

    def _in_package(self, path: Path) -> None:
        """Raises if the real path `path` is in a package's directory (spec §13.3, "Imports"): the directories from
        its own up to the root, the root included, each a package's when it lists `package.haus`. One that can't be
        listed can't show whether it is a package's: the import fails (`import-not-found`), never passes."""
        for directory in _ancestors(path.parent):
            if not directory.is_relative_to(self.root):
                return
            names = self._files.listing(directory)
            if names is None:
                raise ModuleError(
                    "import-not-found",
                    f"whether {self._files.shown(directory)} is a package's directory can't be checked"
                    " (it can't be listed); it is not read",
                )
            if MANIFEST in names:
                raise ModuleError(
                    "package-path",
                    f"the file is in the package directory {self._files.shown(directory)}:"
                    " import the package by its name",
                )

    def _file(self, module: str, from_key: str | None) -> ResolvedModule:
        # The checks in the order of spec §13.3 ("Resolution"): the path's syntax first.
        if not FILE_PATH.fullmatch(module):
            raise ModuleError("schema-syntax", f"{escape(module)} is not a file path")
        # A package is one file: its schema imports other packages by name (also one in a file tree). Whether the
        # importing file is a package's schema is how it was read (a package, or an entry file read as a package's
        # schema), not what is above it on the disk: an application's file may sit in a package's directory.
        if from_key is not None and (name := self._package_keys.get(from_key)) is not None:
            raise ModuleError("package-path", f"the schema of {name} can't import files, only packages by name")
        # `..` only at the start (grammar `path`): up from the importing file's real directory, then down.
        given = Path(from_key).parent if from_key is not None else self._real_base
        if (known := self._resolved.get((given, module))) is None:
            known = self._resolved[given, module] = self._reach(module, given)
        return known

    def _reach(self, module: str, importer: Path) -> ResolvedModule:
        """The file `module` names from the directory `importer`: the walk, and the file opened if it is new."""
        files = self._files
        directory = Path(os.path.realpath(importer))
        parts = module.split("/")
        ups = parts.count("..")
        names = parts[ups:] if ups else parts[1:]
        names[-1] += EXTENSION
        start = directory
        for _ in range(ups):
            start = start.parent
        # Above the root by its `..` alone, on the text: rejected before anything is looked at (spec §13.3,
        # "The root"). As the walk follows no link, the file reached is inside the root too.
        if not start.is_relative_to(self.root):
            raise ModuleError(
                "import-outside-root",
                f"{module} goes above the build's root directory: a relative import reaches only files inside it"
                " (give the build a root option that contains both files)",
            )
        if not _BY_HANDLE:  # Windows: names checked with lstat, the file opened by its path (see `_read_file`)
            path = self._walk(start, names)
            self._in_package(path)
            if (known := self._modules.get(str(path))) is not None:
                return known
            self._opening()
            module_ = _read_module(path, self.root, files)
            self._modules[module_.key] = module_
            return module_
        path, dir_fd = self._walk_by_handle(start, names)
        try:
            # An application's file doesn't reach into a package: it imports the package by name.
            self._in_package(path)
            if (known := self._modules.get(str(path))) is not None:
                return known
            self._opening()
            module_ = _read_module(path, self.root, files, dir_fd)
        finally:
            os.close(dir_fd)
        self._modules[module_.key] = module_
        return module_

    def _opening(self) -> None:
        """One more schema file is about to be opened: within the limit, or it is not."""
        if self._opened >= MAX_FILES:
            raise too_many_files()
        self._opened += 1

    @classmethod
    def for_root(
        cls,
        path: StrPath,
        packages: Packages = (),
        *,
        folders: Iterable[PackageSource] = (),
        root: StrPath | None = None,
    ) -> tuple[ResolvedModule, FileResolver]:
        """A root schema file (see `read_module`), and a resolver for its imports that has read it.

        Its relative imports and relative directories are relative to the file's real directory, and so is
        `root`, the build's root directory, which must contain the file (`import-outside-root` otherwise);
        by default the file's real directory. Imported (in a cycle), the root is not read again. The names from
        the root to the file must be path names (spec §13.3, packages.identity.entry-names: `import-not-found`
        before it is read). A package's `schema.haus` (next to a manifest) is that package (spec §13.3,
        packages.identity.entry-package): its directory is one of the packages given, `entry_package` names it.
        """
        entry = Path(os.path.realpath(path))
        base = entry.parent
        real_root = Path(os.path.realpath(base / root)) if root is not None else base
        if not entry.is_relative_to(real_root):
            raise ModuleError(
                "import-outside-root",
                f"the build's root directory doesn't contain the schema file it starts from ({escape(entry.name)})",
            )
        _entry_names(entry, real_root)
        resolver = cls(base, packages, folders=folders, root=real_root)
        module = _read_module(entry, real_root, resolver._files)
        resolver._modules[module.key] = module
        resolver._opened = 1
        # An entry file read as a package's schema (`schema.haus` next to a manifest) is that package: it imports
        # no files, and it is given to the build as the package's directory is (one package per name).
        if (package := _package_of(entry, resolver._files)) is not None:
            resolver._package_keys[module.key] = quote(package.name)
            resolver._dirs = (resolver._source(base), *resolver._dirs)
            resolver.entry_package = package.name
        return module, resolver

    def given_names(self) -> dict[str, bool]:
        """The names of the packages given, and whether the copies given of each are compared (two of them count: one
        given by its directory is used instead of those in folders). Reads manifests and the `package.json` beside
        them, and checks the packages given by their directories: the name in a mapping, and `package-version` for
        another version in a `package.json` (packages.md §2, packages.read.lazy)."""
        given = self._given()
        for name, source in self._named:
            manifest = _manifest_of(source)
            if manifest.name != name:
                raise ModuleError(
                    "import-not-found",
                    f"{source.where(MANIFEST)} names the package {quote(manifest.name)}, not {quote(name)}",
                )
        for g in (g for copies in given.values() for g in copies if g.direct):
            if (mismatch := self._version_mismatch(g.source, g.manifest)) is not None:
                raise ModuleError("package-version", mismatch)
        return {name: len(copies) > 1 for name, copies in given.items()}

    def read_given(self, name: str) -> tuple[list[ReadPackage], list[ReadPackage | Exception]]:
        """The packages given with this name, read (packages.md §2, "Reading is separate from compiling"), after
        `given_names`: those given by their directories, or else those found in folders, each read or the error
        reading it (raised if the package is imported)."""
        direct: list[ReadPackage] = []
        found: list[ReadPackage | Exception] = []
        for g in self._given()[name]:
            if g.direct:
                direct.append(self._read_package(g))
                continue
            try:
                found.append(self._read_package(g))
            except BuildTooLarge:
                raise
            except (OSError, ModuleError, LookupError) as e:
                found.append(e)
        return direct, found

    @property
    def skipped(self) -> tuple[str, ...]:
        """The subdirectories of folders that were skipped, as `folder/name`, after `given_names`."""
        return tuple(self._invalid)

    def _read_package(self, given: _Given) -> ReadPackage:
        if (mismatch := self._version_mismatch(given.source, given.manifest)) is not None:
            raise ModuleError("package-version", mismatch)
        try:
            manifest, schema = self._package_files(given)
        except FileNotFoundError as e:
            raise ModuleError("import-not-found", str(e)) from None
        return ReadPackage(given.manifest, manifest, schema, given.source.shown, given.source)

    def read_file(self, module: str, from_key: str | None) -> ResolvedModule:
        """A relative import's file, read (`_file`), as `resolve` reads it."""
        with self._lock:
            return self._file(module, from_key)

    def entry_is_package_schema(self, key: str) -> bool:
        """Whether the entry file was read as a package's schema (`schema.haus` next to a manifest)."""
        return key in self._package_keys

    def resolve(self, module: str, from_key: str | None) -> ResolvedModule:
        with self._lock:
            if module.startswith(("./", "../")):
                return self._file(module, from_key)
            # The package directory may be a symbolic link (pnpm, workspaces); its files may not be.
            return self._package(module)
