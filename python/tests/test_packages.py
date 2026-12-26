"""A schema package is a directory with `package.haus` and `schema.haus` (spec §13.3).

Both are regular files, never symbolic links (the directory may be one); its
schema imports other packages by name, never files; application files don't
import files inside a package directory. Errors have the code `package-path`
and never quote a file that wasn't read. And imports name only major versions.
"""

from __future__ import annotations

import os
import sys
import zipfile
from functools import partial
from pathlib import Path
from typing import Any

import pytest

import haus
from haus import Sources, _packages, _resolve, read_sources
from haus._resolve import FileResolver
from haus.schema import (
    MAX_FOLDER_ENTRIES,
    HausSchemaFileError,
    ModuleError,
    ModuleResolver,
    ResolvedModule,
    Schema,
    from_schema_file,
    identify,
    load_schema,
    parse_schema_file,
)


def compile_schema(
    text: str, *, resolver: ModuleResolver | None = None, key: str | None = None, id: str | None = None
) -> Schema:
    """A schema's text compiled with the file reader resolving its imports as they are met: the reading rules
    of spec §13.3 on their own (`read_sources` reads through the same reader, before compiling)."""
    return from_schema_file(parse_schema_file(text, resolver=resolver, key=key, id=id))


SECRET = "API_TOKEN=hunter2"
MONEY = "type Money = closed < Money Decimal Currency >\ntype Currency = < >\n"
MANIFEST = '{ name: "@acme/evil", version: "1.2.0" }'
symlinks = pytest.mark.skipif(os.name == "nt", reason="needs symbolic links")


def write(path: Path, text: str) -> None:
    path.parent.mkdir(parents=True, exist_ok=True)
    path.write_text(text, "utf-8")


class App:
    """An app, app/main.schema.haus with `main`, next to a directory `secret` that must never be read.

    It gets `@acme/evil` from app/vendor/evil, with `files`.
    """

    def __init__(self, root: Path, files: dict[str, str], main: str = "import @acme/evil (Money)\ntype Root = Money\n"):
        self.root = root
        write(root / "secret" / "creds.txt", SECRET)
        write(root / "secret" / "creds.schema.haus", SECRET)
        self.package.mkdir(parents=True)
        for path, text in files.items():
            write(self.package / path, text)
        write(self.main, main)

    @property
    def package(self) -> Path:
        return self.root / "app" / "vendor" / "evil"

    @property
    def main(self) -> Path:
        return self.root / "app" / "main.schema.haus"

    def load(self, root: Path | None = None) -> object:
        return load_schema(self.main, packages={"@acme/evil": self.package}, root=root)

    def rejected(self, code: str = "package-path", root: Path | None = None) -> str:
        with pytest.raises(HausSchemaFileError) as info:
            self.load(root)
        assert info.value.code == code, str(info.value)
        assert "API_TOKEN" not in str(info.value) and "hunter2" not in str(info.value)
        return str(info.value)


def test_a_package_is_its_manifest_and_schema_haus(tmp_path: Path) -> None:
    s = compile_schema(
        "import @acme/evil (Money)\ntype Root = Money",
        resolver=FileResolver(
            tmp_path, {"@acme/evil": App(tmp_path, {"package.haus": MANIFEST, "schema.haus": MONEY}).package}
        ),
    )
    assert s.file.imported["Money"].id == "@acme/evil@1#Money"


def test_other_manifest_fields_are_ignored(tmp_path: Path) -> None:
    manifest = '{ name: "@acme/evil", version: "1.2.0", schema: "../../../secret/creds.txt", x: 1 }'
    App(tmp_path, {"package.haus": manifest, "schema.haus": MONEY}).load()


def test_a_package_without_schema_haus(tmp_path: Path) -> None:
    assert "has no schema.haus" in App(tmp_path, {"package.haus": MANIFEST}).rejected("import-not-found")


@symlinks
def test_a_schema_or_manifest_that_is_a_link(tmp_path: Path) -> None:
    app = App(tmp_path / "a", {"package.haus": MANIFEST})
    (app.package / "schema.haus").symlink_to(app.root / "secret" / "creds.schema.haus")
    assert "schema.haus is a symbolic link or not a regular file" in app.rejected()
    manifest = App(tmp_path / "b", {"schema.haus": MONEY})
    (manifest.package / "package.haus").symlink_to(manifest.root / "secret" / "creds.txt")
    assert "is a symbolic link" in manifest.rejected()
    inside = App(tmp_path / "c", {"package.haus": MANIFEST, "real.haus": MONEY})
    (inside.package / "schema.haus").symlink_to("real.haus")  # inside the package: still a link
    assert "is a symbolic link" in inside.rejected()


@symlinks
def test_a_package_directory_may_be_a_link(tmp_path: Path) -> None:
    store = tmp_path / "store" / "evil"
    write(store / "package.haus", MANIFEST)
    write(store / "schema.haus", MONEY)
    (tmp_path / "link").symlink_to(store)
    resolver = FileResolver(tmp_path, {"@acme/evil": tmp_path / "link"})
    s = compile_schema("import @acme/evil (Money)\ntype Root = Money", resolver=resolver)
    assert s.file.imported["Money"].id == "@acme/evil@1#Money"


@pytest.mark.skipif(not hasattr(os, "mkfifo"), reason="needs FIFOs")
def test_package_files_are_regular_files(tmp_path: Path) -> None:
    fifo = App(tmp_path / "a", {"package.haus": MANIFEST})
    os.mkfifo(fifo.package / "schema.haus")  # opening it must not block
    assert "not a regular file" in fifo.rejected()
    directory = App(tmp_path / "b", {"schema.haus": MONEY})
    (directory.package / "package.haus").mkdir()
    assert "not a regular file" in directory.rejected()


@pytest.mark.parametrize("module", ["./money", "../../../secret/creds"])
def test_a_package_schema_imports_no_files(tmp_path: Path, module: str) -> None:
    files = {
        "package.haus": MANIFEST,
        "schema.haus": f"import {module} (Money)\ntype M = Money\n",
        "money.schema.haus": MONEY,
    }
    assert "the schema of @acme/evil can't import files, only packages by name" in App(tmp_path, files).rejected()


def test_app_files_import_no_files_inside_a_package(tmp_path: Path) -> None:
    files = {"package.haus": MANIFEST, "schema.haus": MONEY, "sub/extra.schema.haus": MONEY}
    direct = App(tmp_path / "a", files, "import ./vendor/evil/sub/extra (Money)\ntype Root = Money\n")
    message = direct.rejected()
    assert "is in the package directory" in message and "import the package by its name" in message


@symlinks
def test_app_files_import_no_files_inside_a_package_through_links(tmp_path: Path) -> None:
    files = {"package.haus": MANIFEST, "schema.haus": MONEY, "sub/extra.schema.haus": MONEY}
    linked = App(tmp_path, files, "import ./link/extra (Money)\ntype Root = Money\n")
    (linked.root / "app" / "link").symlink_to(linked.package / "sub")
    # No link is followed: the walk stops at it, before the package directory is looked for.
    message = linked.rejected("import-not-found")
    assert "link is a symbolic link" in message and "money" not in message


def test_app_files_import_schema_files_anywhere_in_the_root(tmp_path: Path) -> None:
    write(tmp_path / "shared" / "money.schema.haus", MONEY)
    write(tmp_path / "app" / "main.schema.haus", "import ../shared/money (Money)\ntype Root = { m: Money }\n")
    load_schema(tmp_path / "app" / "main.schema.haus", root="..")
    # The extension is always added: `./x.schema.haus` is x.schema.haus.schema.haus.
    write(tmp_path / "app" / "twice.schema.haus", "import ../shared/money.schema.haus (Money)\ntype R = Money\n")
    with pytest.raises(HausSchemaFileError, match=r"money\.schema\.haus\.schema\.haus") as info:
        load_schema(tmp_path / "app" / "twice.schema.haus", root=tmp_path)
    assert info.value.code == "import-not-found"


def test_an_entry_file_below_a_package_directory_imports_files(tmp_path: Path) -> None:
    """Only a file read as a package's schema imports no files; a target's package directory is looked for up to
    the root only (spec §13.3, `packages.imports.into-package-checked`), not above it."""
    write(tmp_path / "package.haus", MANIFEST)
    write(tmp_path / "schema.haus", MONEY)
    write(tmp_path / "app" / "main" / "common.schema.haus", MONEY)
    write(tmp_path / "app" / "main" / "main.schema.haus", "import ./common (Money)\ntype Root = Money\n")
    s = load_schema(tmp_path / "app" / "main" / "main.schema.haus", root="..")
    assert s.file.imported["Money"].id == "./main/common#Money"  # its path from the root
    # The package's own schema, read as the entry file, still imports no files.
    write(tmp_path / "schema.haus", "import ./app/main/common (Money)\ntype Root = Money\n")
    with pytest.raises(HausSchemaFileError) as info:
        load_schema(tmp_path / "schema.haus")
    assert info.value.code == "package-path" and "can't import files" in str(info.value)


# ── the root (spec §13.3, "The root") ──


def outside(path: Path, root: Path | str | None = None) -> str:
    with pytest.raises(HausSchemaFileError) as info:
        load_schema(path, root=root)
    assert info.value.code == "import-outside-root", str(info.value)
    return str(info.value)


def test_relative_imports_stay_in_the_root(tmp_path: Path) -> None:
    write(tmp_path / "shared" / "money.schema.haus", "type Money = { secret: String }")
    write(tmp_path / "app" / "main.schema.haus", "import ../shared/money (Money)\ntype Root = { m: Money }\n")
    # By default the root is the entry file's directory: nothing above it is looked at, existing or not.
    for module in ["../shared/money", "../nowhere/x", "../../../../../../../../x"]:
        write(tmp_path / "app" / "main.schema.haus", f"import {module} (Money)\ntype Root = {{ m: Money }}\n")
        message = outside(tmp_path / "app" / "main.schema.haus")
        assert "goes above the build's root" in message and "secret" not in message
        assert str(tmp_path) not in message
    # The root option widens it, relative to the entry's directory or absolute; it contains the entry file.
    write(tmp_path / "app" / "main.schema.haus", "import ../shared/money (Money)\ntype Root = { m: Money }\n")
    load_schema(tmp_path / "app" / "main.schema.haus", root="..")
    load_schema(tmp_path / "app" / "main.schema.haus", root=tmp_path)
    message = outside(tmp_path / "app" / "main.schema.haus", tmp_path / "shared")
    assert "doesn't contain the schema file" in message and str(tmp_path) not in message
    with pytest.raises(ModuleError) as info:
        FileResolver.for_root(tmp_path / "app" / "main.schema.haus", root="../shared")
    assert info.value.code == "import-outside-root"
    # A resolver made directly: its root is its base, or the root given.
    use = "import ../shared/money (Money)\ntype Root = Money"
    key = str(tmp_path / "app" / "main.schema.haus")
    assert failure("import-outside-root", use, FileResolver(tmp_path / "app"))
    compile_schema(use, resolver=FileResolver(tmp_path / "app", root=".."), key=key)


@symlinks
def test_a_link_out_of_the_root_is_not_followed(tmp_path: Path) -> None:
    write(tmp_path / "outside" / "x.schema.haus", "type X = { secret: String }")
    write(tmp_path / "app" / "main.schema.haus", "import ./lib/x (X)\ntype Root = X\n")
    (tmp_path / "app" / "lib").symlink_to(tmp_path / "outside")

    def not_followed(root: Path | None) -> None:
        with pytest.raises(HausSchemaFileError) as info:
            load_schema(tmp_path / "app" / "main.schema.haus", root=root)
        message = str(info.value)
        assert info.value.code == "import-not-found", message
        assert "lib is a symbolic link" in message
        assert "outside" not in message and "secret" not in message and str(tmp_path) not in message

    not_followed(None)
    not_followed(tmp_path)  # also where the link's target is inside a wider root
    # The entry file's real directory is the root, however the entry is reached.
    write(tmp_path / "app" / "up.schema.haus", "import ../outside/x (X)\ntype Root = X\n")
    (tmp_path / "entry.schema.haus").symlink_to(tmp_path / "app" / "up.schema.haus")
    outside(tmp_path / "entry.schema.haus")


def test_messages_show_paths_from_the_root(tmp_path: Path) -> None:
    write(tmp_path / "app" / "main.schema.haus", "import ./billing/common (Iban)\ntype Root = Iban")
    write(tmp_path / "app" / "billing" / "other.schema.haus", "type Iban = String")
    with pytest.raises(HausSchemaFileError) as info:
        load_schema(tmp_path / "app" / "main.schema.haus")
    assert "billing/common.schema.haus" in str(info.value) and str(tmp_path) not in str(info.value)
    # A package outside the root: `../vendor/…`.
    money = package(tmp_path / "vendor" / "money", "@acme/money", "1.0.0")
    newer = package(tmp_path / "vendor" / "newer", "@acme/money", "1.1.0")
    write(tmp_path / "app" / "main.schema.haus", USE)
    with pytest.raises(HausSchemaFileError) as info:
        load_schema(tmp_path / "app" / "main.schema.haus", packages=[money, newer])
    assert info.value.code == "duplicate-package"
    message = str(info.value).replace("\\", "/")
    assert "../vendor/money" in message and "../vendor/newer" in message and str(tmp_path) not in message


def test_file_ids_are_never_package_ids(tmp_path: Path) -> None:
    """Spec §13.3, "Identity": a file's id is `./` and its path from the root, never of the form `@org/name@N`; the
    names from the root to the entry file are path names (packages.identity.entry-names), so `@` is in none."""
    write(tmp_path / "@acme" / "money@1.schema.haus", "type Money = Int")
    assert identify(tmp_path / "@acme" / "money@1.schema.haus", tmp_path) == "./@acme/money@1"
    for root in (None, tmp_path):
        with pytest.raises(HausSchemaFileError) as info:
            load_schema(tmp_path / "@acme" / "money@1.schema.haus", root=root)
        assert info.value.code == "import-not-found", str(info.value)
        assert ("@acme" if root else "money@1") in str(info.value) and str(tmp_path) not in str(info.value)
    # A project file names nothing: the id is the path from the root, the same in every binding.
    write(tmp_path / "proj" / "pyproject.toml", '[project]\nname = "acme"\n')
    write(tmp_path / "proj" / "billing" / "order.schema.haus", "type Order = Int")
    write(tmp_path / "proj" / "app.haus", "import ./billing/order (Order)\ntype Root = Order")
    assert identify(tmp_path / "proj" / "billing" / "order.schema.haus", tmp_path / "proj") == "./billing/order"
    s = load_schema(tmp_path / "proj" / "app.haus")
    assert (s["Root"].id, s["Order"].id) == ("./app.haus#Root", "./billing/order#Order")
    assert load_schema(tmp_path / "proj" / "billing" / "order.schema.haus", root="..")["Order"].id == (
        "./billing/order#Order"
    )


@pytest.mark.skipif(os.name == "nt" or (hasattr(os, "geteuid") and os.geteuid() == 0), reason="needs permissions")
def test_a_directory_that_cant_be_listed_has_no_names(tmp_path: Path) -> None:
    """Spec §13.3, "Spelling": a name in a directory that can't be listed is not found, also when it is there."""
    write(tmp_path / "app" / "main.schema.haus", "import ./sub/x (X)\ntype Root = X")
    write(tmp_path / "app" / "sub" / "x.schema.haus", "type X = Int")
    os.chmod(tmp_path / "app" / "sub", 0o311)  # can be entered, not listed
    try:
        with pytest.raises(HausSchemaFileError, match="spelled as the directory lists it") as info:
            load_schema(tmp_path / "app" / "main.schema.haus")
        assert info.value.code == "import-not-found"
    finally:
        os.chmod(tmp_path / "app" / "sub", 0o755)
    load_schema(tmp_path / "app" / "main.schema.haus")


@symlinks
def test_a_directory_swapped_for_a_link_during_the_walk_is_not_followed(
    tmp_path: Path, monkeypatch: pytest.MonkeyPatch
) -> None:
    """Spec §13.3, packages.files.walk-by-handle: `sub` is looked at, then swapped for a link to a directory
    outside before it is opened: the walk opens it in its parent without following a link, so `outside/x` is
    never read."""
    write(tmp_path / "app" / "main.schema.haus", "import ./sub/x (X)\ntype Root = X")
    write(tmp_path / "app" / "sub" / "x.schema.haus", "type X = Int")
    write(tmp_path / "outside" / "x.schema.haus", "type X = String")
    real_stat = os.stat
    swapped: list[bool] = []

    def swapping_stat(path: str, *args: object, **kwargs: object) -> os.stat_result:
        st = real_stat(path, *args, **kwargs)  # type: ignore[arg-type]
        if path == "sub" and kwargs.get("dir_fd") is not None and not swapped:
            swapped.append(True)
            (tmp_path / "app" / "sub").rename(tmp_path / "app" / "old")
            (tmp_path / "app" / "sub").symlink_to(tmp_path / "outside")
        return st

    monkeypatch.setattr(os, "stat", swapping_stat)
    with pytest.raises(HausSchemaFileError, match="symbolic link") as info:
        load_schema(tmp_path / "app" / "main.schema.haus")
    assert info.value.code == "import-not-found" and swapped


@pytest.mark.parametrize("version", ["1.1", "1.1.0", "01", "x", ""])
def test_imports_name_only_major_versions(version: str) -> None:
    with pytest.raises(HausSchemaFileError) as info:
        compile_schema(f"import @haus-fmt/money@{version} (Money)\ntype A = Money")
    assert info.value.code == "import-version"
    if version == "1.1":
        assert "(@haus-fmt/money@1)" in str(info.value)
        assert "dependency range" in info.value.hint


# ── given packages, manifests, one package per name (spec §13.3) ──


def package(directory: Path, name: str, version: str = "1.0.0", schema: str = MONEY) -> Path:
    write(directory / "package.haus", f'{{ name: "{name}", version: "{version}" }}')
    write(directory / "schema.haus", schema)
    return directory


def failure(code: str, text: str, resolver: ModuleResolver) -> str:
    with pytest.raises(HausSchemaFileError) as info:
        compile_schema(text, resolver=resolver)
    assert info.value.code == code, str(info.value)
    return info.value.reason


USE = "import @acme/money@1 (Money)\ntype Root = Money"


def test_packages_are_directories_mappings_or_folders(tmp_path: Path) -> None:
    money = package(tmp_path / "vendor" / "money-v1", "@acme/money")
    other = package(tmp_path / "vendor" / "other", "@acme/other")
    for resolver in [
        FileResolver(tmp_path, [money]),
        FileResolver(tmp_path, ["vendor/money-v1"]),
        FileResolver(tmp_path, {"@acme/money": money}),
        FileResolver(tmp_path, folders=["vendor"]),
        FileResolver(tmp_path, [money], folders=[tmp_path / "vendor"]),  # the same directory twice
    ]:
        assert compile_schema(USE, resolver=resolver).file.imported["Money"].id == "@acme/money@1#Money"
    assert "names the package @acme/other, not @acme/money" in failure(
        "import-not-found", USE, FileResolver(tmp_path, {"@acme/money": other})
    )
    assert "(@acme/other)" in failure("import-not-found", USE, FileResolver(tmp_path, [other]))
    with pytest.raises(TypeError):
        FileResolver(tmp_path, "vendor/money-v1")


def test_the_configuration_is_checked_when_the_resolver_is_made(tmp_path: Path) -> None:
    """A package directory without a manifest, or a folder that isn't one, fails before any import."""
    for packages, folders, why in [([tmp_path], [], "has no package.haus"), ([], ["nowhere"], "is not a directory")]:
        with pytest.raises(ModuleError, match=why) as info:
            FileResolver(tmp_path, packages, folders=folders)
        assert info.value.code == "import-not-found"
    write(tmp_path / "app" / "main.schema.haus", "type Root = Int")  # no imports at all
    with pytest.raises(HausSchemaFileError, match="is not a directory") as error:
        load_schema(tmp_path / "app" / "main.schema.haus", package_folders=["nowhere"])
    assert error.value.code == "import-not-found"


def test_load_schema_takes_packages_and_folders(tmp_path: Path) -> None:
    package(tmp_path / "schemas" / "money", "@acme/money")
    write(tmp_path / "app" / "main.schema.haus", USE)
    for s in [
        load_schema(tmp_path / "app" / "main.schema.haus", packages=["../schemas/money"]),
        load_schema(tmp_path / "app" / "main.schema.haus", package_folders=[tmp_path / "schemas"]),
    ]:
        assert s.file.imported["Money"].id == "@acme/money@1#Money"


def test_one_package_per_name(tmp_path: Path) -> None:
    a = package(tmp_path / "a", "@acme/money", "1.0.0")
    copy = package(tmp_path / "copy", "@acme/money", "1.0.0")
    newer = package(tmp_path / "newer", "@acme/money", "1.1.0")
    changed = package(tmp_path / "changed", "@acme/money", "1.0.0", MONEY + "type Rate = Decimal\n")
    compile_schema(USE, resolver=FileResolver(tmp_path, [a, copy]))  # byte for byte the same: one package
    reason = failure("duplicate-package", USE, FileResolver(tmp_path, [a, newer]))
    # Directories from the resolver's root, here tmp_path.
    assert all(s in reason for s in ["1.0.0", "1.1.0", "in a ", "in newer;"]), reason
    assert str(tmp_path) not in reason
    failure("duplicate-package", USE, FileResolver(tmp_path, [a, changed]))


def test_a_path_on_another_drive_is_shown_as_given(tmp_path: Path, monkeypatch: pytest.MonkeyPatch) -> None:
    package(tmp_path / "a", "@acme/money", "1.0.0")
    package(tmp_path / "newer", "@acme/money", "1.1.0")

    def other_drive(path: str, start: str | None = None) -> str:
        raise ValueError("path is on mount 'D:', start on mount 'C:'")

    # On Windows, relpath raises for a path on another drive than the root: never shown absolute then.
    monkeypatch.setattr(os.path, "relpath", other_drive)
    reason = failure("duplicate-package", USE, FileResolver(tmp_path, ["a", "newer"]))
    assert "in a " in reason and "in newer;" in reason and str(tmp_path) not in reason


def test_two_major_versions_in_one_schema(tmp_path: Path) -> None:
    package(tmp_path / "v1", "@acme/money", "1.0.0")
    package(tmp_path / "v2", "@acme/money", "2.0.0")
    write(tmp_path / "app" / "one.schema.haus", "import @acme/money@1 (Money)\ntype One = Money")
    write(tmp_path / "app" / "two.schema.haus", "import @acme/money@2 (Money)\ntype Two = Money")
    write(tmp_path / "other" / "two.schema.haus", "import @acme/money@1 (Money)\ntype Two = Money")
    # Each file is given a resolver of its own here, so that each finds another version.

    class ByFile:
        def resolve(self, module: str, from_key: str | None) -> ResolvedModule:
            version = "v2" if from_key and from_key.endswith("two.schema.haus") else "v1"
            return FileResolver(tmp_path / "app", [tmp_path / version]).resolve(module, from_key)

    reason = failure(
        "duplicate-package", "import ./one (One)\nimport ./two (Two)\ntype Root = { a: One, b: Two }", ByFile()
    )
    assert "1.0.0" in reason and "2.0.0" in reason
    # Paths relative to the root (spec §13.3, packages.root.relative-messages), never the absolute keys.
    assert "../v1/schema.haus" in reason.replace("\\", "/") and str(tmp_path) not in reason


@pytest.mark.parametrize(
    ("manifest", "why"),
    [
        ('{ name: "@Acme/money", version: "1.0.0" }', "isn't @org/name in lowercase"),
        ('{ name: "@acme/..", version: "1.0.0" }', "isn't @org/name in lowercase"),
        ('{ name: "@acme/.money", version: "1.0.0" }', "isn't @org/name in lowercase"),
        ('{ name: "acme/money", version: "1.0.0" }', "isn't @org/name in lowercase"),
        ('{ name: "@acme/' + "m" * 209 + '", version: "1.0.0" }', "at most 214 characters"),
        ('{ name: "@acme/money", version: "1" }', "isn't a semantic version"),
        ('{ name: "@acme/money", version: "01.0.0" }', "isn't a semantic version"),
        ('{ name: "@acme/money", version: "1.0.0-01" }', "isn't a semantic version"),
        ('{ name: "@acme/money", version: "v1.0.0" }', "isn't a semantic version"),
        ('{ name: "@acme/money" }', "needs a string field version"),
        ('{ name: "@acme/money", version: 1 }', "needs a string field version"),
        ('"@acme/money"', "is one record"),
        ('{ name: "@acme/money", version: "1.0.0" },\n{ }', "is one record"),
        ("{ name: ", "is not haus"),
        ('{ name: "@acme/money", version: "1.0.0", pad: "' + "x" * 65536 + '" }', "larger than 64 KiB"),
    ],
)
def test_manifests_are_checked(tmp_path: Path, manifest: str, why: str) -> None:
    write(tmp_path / "money" / "package.haus", manifest)
    write(tmp_path / "money" / "schema.haus", MONEY)
    assert why in failure("package-manifest", USE, FileResolver(tmp_path, [tmp_path / "money"]))


@pytest.mark.parametrize(
    "version", ["1.0.0", "0.0.0", "1.2.3-alpha.1", "1.2.3-0.x-y.7", "1.2.3+build.5", "1.2.3-rc.1+sha.abc", "10.20.30"]
)
def test_semantic_versions(tmp_path: Path, version: str) -> None:
    resolver = FileResolver(tmp_path, [package(tmp_path / "money", "@acme/money", version)])
    compile_schema("import @acme/money (Money)\ntype Root = Money", resolver=resolver)


def test_a_broken_manifest_among_the_given_packages(tmp_path: Path) -> None:
    package(tmp_path / "vendor" / "money", "@acme/money")
    write(tmp_path / "vendor" / "broken" / "package.haus", '{ name: "@acme/broken", version: "1.0" }')
    # Given by its directory, it is checked; in a folder, it is ignored unless an import isn't found.
    reason = failure("package-manifest", USE, FileResolver(tmp_path, [tmp_path / "vendor" / "broken"]))
    assert "broken" in reason
    compile_schema(USE, resolver=FileResolver(tmp_path, folders=["vendor"]))
    reason = failure(
        "import-not-found", "import @acme/broken (X)\ntype Root = X", FileResolver(tmp_path, folders=["vendor"])
    )
    # Named by the folder's last name and its own (spec §13.3).
    assert "vendor/broken" in reason and "no valid package.haus" in reason and str(tmp_path) not in reason


def test_folders_are_scanned_one_level_deep_and_bounded(tmp_path: Path) -> None:
    package(tmp_path / "deep" / "acme" / "money", "@acme/money")
    failure("import-not-found", USE, FileResolver(tmp_path, folders=["deep"]))
    package(tmp_path / "wide" / "money", "@acme/money")
    for i in range(MAX_FOLDER_ENTRIES - 1):
        (tmp_path / "wide" / f"f{i}").touch()
    compile_schema(USE, resolver=FileResolver(tmp_path, folders=["wide"]))  # 4096 entries
    (tmp_path / "wide" / "one-more").touch()
    assert "more than 4096 entries" in failure("too-many-files", USE, FileResolver(tmp_path, folders=["wide"]))


def test_a_package_directory_wins_over_a_folder(tmp_path: Path) -> None:
    package(tmp_path / "shared" / "money", "@acme/money", "1.0.0")
    local = package(tmp_path / "local" / "money", "@acme/money", "1.1.0")
    resolver = FileResolver(tmp_path, [local], folders=["shared"])
    assert resolver.resolve("@acme/money", None).version == "1.1.0"
    package(tmp_path / "shared" / "money-2", "@acme/money", "1.2.0")  # two in folders: two packages
    failure("duplicate-package", USE, FileResolver(tmp_path, folders=["shared"]))


@pytest.mark.parametrize("module", ["@Acme/money", "@acme/Money", "@acme/.money", "@-acme/money", "@acme/m$"])
def test_package_imports_are_lowercase(module: str) -> None:
    with pytest.raises(HausSchemaFileError) as info:
        compile_schema(f"import {module} (Money)\ntype Root = Money", resolver=FileResolver())
    assert info.value.code in ("unknown-module", "schema-syntax"), str(info.value)
    if module != "@acme/m$":
        assert info.value.code == "unknown-module"


def test_names_follow_npm_rules_for_new_names(tmp_path: Path) -> None:
    resolver = FileResolver(tmp_path, [package(tmp_path / "m", "@acme/m1._-x")])
    compile_schema("import @acme/m1._-x@1 (Money)\ntype Root = Money", resolver=resolver)
    # `~` isn't allowed in new npm names, and `node_modules` is no name.
    for name in ["@acme/m~1", "@node_modules/money", "@acme/node_modules"]:
        resolver = FileResolver(tmp_path, [package(tmp_path / name[1:], name)])
        assert "isn't @org/name" in failure("package-manifest", USE, resolver)
        assert compile_error(f"import {name} (Money)\ntype Root = Money").code == "unknown-module"
    compile_error("import @acme/node_modules.x (Money)\ntype Root = Money", "import-not-found")


def compile_error(text: str, code: str | None = None) -> HausSchemaFileError:
    with pytest.raises(HausSchemaFileError) as info:
        compile_schema(text, resolver=FileResolver())
    assert code is None or info.value.code == code, str(info.value)
    return info.value


def test_app_files_with_one_name_in_two_folders(tmp_path: Path) -> None:
    write(tmp_path / "app" / "billing" / "common.schema.haus", "type Iban = { iban: String }")
    write(tmp_path / "app" / "shipping" / "common.schema.haus", "type Address = { street: String }")
    write(tmp_path / "shared" / "common.schema.haus", "type Rate = Decimal")
    write(
        tmp_path / "app" / "main.schema.haus",
        "import ./billing/common (Iban)\nimport ./shipping/common (Address)\nimport ../shared/common (Rate)\n"
        "type Root = { bill: Iban, ship: Address, rate: Rate }",
    )
    s = load_schema(tmp_path / "app" / "main.schema.haus", root="..")
    # Paths from the root (spec §13.3, packages.identity.file-prefix).
    assert s["Root"].id == "./app/main#Root"
    ids = {name: s.file.imported[name].id for name in ["Iban", "Address", "Rate"]}
    assert ids == {
        "Iban": "./app/billing/common#Iban",
        "Address": "./app/shipping/common#Address",
        "Rate": "./shared/common#Rate",
    }
    # A project file changes nothing.
    write(tmp_path / "app" / "pyproject.toml", '[project]\nname = "shop"\n')
    s = load_schema(tmp_path / "app" / "main.schema.haus", root="..")
    assert s.file.imported["Iban"].id == "./app/billing/common#Iban"


# ── files: spelling, real names, sizes, counts, reading once (spec §13.3) ──


def test_relative_imports_spell_names_as_the_directory_lists_them(tmp_path: Path) -> None:
    write(tmp_path / "app" / "billing" / "common.schema.haus", "type Iban = String")
    for module in ["./Billing/common", "./billing/Common", "./BILLING/common"]:
        write(tmp_path / "app" / "main.schema.haus", f"import {module} (Iban)\ntype Root = Iban")
        with pytest.raises(HausSchemaFileError, match="spelled as the directory lists it") as info:
            load_schema(tmp_path / "app" / "main.schema.haus")
        assert info.value.code == "import-not-found"
    # `..` only at the start, and no `.` name (grammar `path`).
    write(tmp_path / "app" / "main.schema.haus", "import ./billing/../billing/./common (Iban)\ntype Root = Iban")
    with pytest.raises(HausSchemaFileError, match="is not a file path") as info:
        load_schema(tmp_path / "app" / "main.schema.haus")
    assert info.value.code == "schema-syntax"
    write(tmp_path / "app" / "main.schema.haus", "import ./billing/common (Iban)\ntype Root = Iban")
    load_schema(tmp_path / "app" / "main.schema.haus")


@symlinks
def test_a_relative_import_reads_only_schema_files(tmp_path: Path) -> None:
    app = App(tmp_path, {"package.haus": MANIFEST, "schema.haus": MONEY}, "import ./pins (Pin)\ntype Root = Pin\n")
    (app.root / "app" / "pins.schema.haus").symlink_to(app.root / "secret" / "creds.txt")
    # A link as the last name is not followed, whatever the root: nothing behind it is looked at.
    for root in (None, app.root):
        message = app.rejected("import-not-found", root=root)
        assert "pins.schema.haus is a symbolic link" in message and "creds" not in message
    # Nor a link to another schema file in the root.
    (app.root / "app" / "pins.schema.haus").unlink()
    write(app.root / "shared" / "pins.schema.haus", "type Pin = String")
    (app.root / "app" / "pins.schema.haus").symlink_to(app.root / "shared" / "pins.schema.haus")
    assert "is a symbolic link" in app.rejected("import-not-found", root=app.root)


def test_schema_files_are_at_most_1_mib(tmp_path: Path) -> None:
    big = "type T = Int\n" + "// " + "x" * (1024 * 1024) + "\n"
    write(tmp_path / "app" / "big.schema.haus", big)
    write(tmp_path / "app" / "main.schema.haus", "import ./big (T)\ntype Root = T")
    for root in ["big", "main"]:
        with pytest.raises(HausSchemaFileError, match="larger than 1024 KiB") as info:
            load_schema(tmp_path / "app" / f"{root}.schema.haus")
        assert info.value.code == "file-too-large"
    money = package(tmp_path / "vendor" / "money", "@acme/money", schema=MONEY + "// " + "x" * (1024 * 1024))
    assert "larger than 1024 KiB" in failure("file-too-large", USE, FileResolver(tmp_path, [money]))


def count_opens(monkeypatch: pytest.MonkeyPatch) -> list[str]:
    """The names of the files opened from now on (not a link refused by `O_NOFOLLOW`, nor the directories a
    relative import's walk opens), through a test hook on `os.open`."""
    opened: list[str] = []
    real_open = os.open

    def counting_open(path: str, flags: int, *args: int, dir_fd: int | None = None) -> int:
        fd = real_open(path, flags, *args, dir_fd=dir_fd)
        if not flags & getattr(os, "O_DIRECTORY", 0):
            opened.append(os.path.basename(path))
        return fd

    monkeypatch.setattr(os, "open", counting_open)
    return opened


def many_files(directory: Path, n: int) -> Path:
    """An entry file that imports `n - 1` others."""
    for i in range(1, n):
        write(directory / f"f{i}.schema.haus", f"type T{i} = Int")
    imports = "".join(f"import ./f{i} (T{i})\n" for i in range(1, n))
    write(directory / "main.schema.haus", f"{imports}type Root = Int")
    return directory / "main.schema.haus"


def test_a_schema_reaches_at_most_256_files(tmp_path: Path) -> None:
    load_schema(many_files(tmp_path / "most", 256))  # the root included
    with pytest.raises(HausSchemaFileError, match="more than 256") as info:
        load_schema(many_files(tmp_path / "more", 257))
    assert (info.value.code, info.value.line, info.value.column) == ("too-many-files", 256, 1)


def test_one_file_too_many_is_not_opened(tmp_path: Path, monkeypatch: pytest.MonkeyPatch) -> None:
    """Spec §13.3, packages.relative.check-order: the limit of files comes after the checks of the path, before the
    file is opened. A file read already is still found, and std/uuid, built in, is none of the files."""
    full = many_files(tmp_path, 256).read_text("utf-8").removesuffix("type Root = Int")
    write(tmp_path / "f1.schema.haus", "type T1 = Int\ntype U1 = Int")
    write(tmp_path / "late.schema.haus", "type L = Int")
    write(tmp_path / "large.schema.haus", " " * (1024 * 1024 + 1))
    (tmp_path / "dir.schema.haus").mkdir()
    write(tmp_path / "p" / "package.haus", '{ name: "@acme/p", version: "1.0.0" }')
    write(tmp_path / "p" / "x.schema.haus", "type X = Int")
    opened = count_opens(monkeypatch)
    for last, want in (
        ("import ./f1 (U1)", None),
        ("import ./late (L)", "too-many-files"),
        ("import ./large (L)", "too-many-files"),
        ("import ./dir (L)", "too-many-files"),
        ("import ../late (L)", "import-outside-root"),
        ("import ./missing (L)", "import-not-found"),
        ("import ./p/x (X)", "package-path"),
    ):
        entry = tmp_path / "entry.schema.haus"
        write(entry, f"import std/uuid (Uuid)\n{full}{last}\ntype Root = Uuid")
        opened.clear()
        if want is None:
            load_schema(entry)
        else:
            with pytest.raises(HausSchemaFileError) as info:
                load_schema(entry)
            assert info.value.code == want, last
        assert len(opened) == 256, last
    write(tmp_path / "entry.schema.haus", f"{full}import std/uuid (Uuid)\ntype Root = Uuid")
    load_schema(tmp_path / "entry.schema.haus")


def test_a_chain_of_256_files(tmp_path: Path) -> None:
    """Reading follows imports without recursion. The compile's own loader recurses along them, a few Python frames
    per file, so it still needs a recursion limit above the default, which haus leaves to the application."""

    def chain(n: int) -> Path:
        for i in range(n):
            imports = f"import ./f{i + 1} (T{i + 1})\n" if i + 1 < n else ""
            write(tmp_path / f"chain{n}" / f"f{i}.schema.haus", f"{imports}type T{i} = Int")
        return tmp_path / f"chain{n}" / "f0.schema.haus"

    most, more = read_sources(chain(256)), read_sources(chain(257))
    limit = sys.getrecursionlimit()
    sys.setrecursionlimit(3000)
    try:
        assert "T1" in haus.compile(most)
        with pytest.raises(HausSchemaFileError) as info:
            haus.compile(more)
    finally:
        sys.setrecursionlimit(limit)
    assert info.value.code == "too-many-files"


def test_reading_stops_before_it_opens_one_file_too_many(tmp_path: Path, monkeypatch: pytest.MonkeyPatch) -> None:
    """Spec §13.3: the 256-file limit holds while reading, not only when compiling what was read."""
    entry = many_files(tmp_path, 400)
    opened = count_opens(monkeypatch)
    sources = read_sources(entry)
    assert len(opened) == len(set(opened)) == 256
    with pytest.raises(HausSchemaFileError) as info:
        haus.compile(sources)
    assert (info.value.code, info.value.line) == ("too-many-files", 256)
    # The same for texts given in code.
    texts = {f"f{i}.schema.haus": f"type T{i} = Int" for i in range(1, 400)}
    with pytest.raises(HausSchemaFileError) as info:
        haus.compile(Sources.make(entry.read_text("utf-8"), texts))
    assert (info.value.code, info.value.line) == ("too-many-files", 256)


def test_reading_stops_at_the_first_error(tmp_path: Path, monkeypatch: pytest.MonkeyPatch) -> None:
    """Files are read in the order the compile loads them, so nothing after an import that fails is needed."""
    write(tmp_path / "main.schema.haus", "import ./a (A)\nimport ./none (N)\nimport ./z (Z)\ntype Root = Int")
    write(tmp_path / "a.schema.haus", "import ./b (B)\ntype A = B")
    write(tmp_path / "b.schema.haus", "type B = Int")
    write(tmp_path / "z.schema.haus", "type Z = Int")
    opened = count_opens(monkeypatch)
    sources = read_sources(tmp_path / "main.schema.haus")
    assert opened == ["main.schema.haus", "a.schema.haus", "b.schema.haus"]
    with pytest.raises(HausSchemaFileError) as info:
        haus.compile(sources)
    assert (info.value.code, info.value.line) == ("import-not-found", 2)


def test_each_directory_is_listed_once(tmp_path: Path, monkeypatch: pytest.MonkeyPatch) -> None:
    """However many files import from it: listing a directory of thousands of files for every import took minutes."""
    n = 30
    for i in range(n):
        imports = "".join(f"import ./f{j} (T{j})\nimport ../lib/f{j} (U{j})\n" for j in range(i + 1, n))
        write(tmp_path / "app" / f"f{i}.schema.haus", f"{imports}type T{i} = Int")
        imports = "".join(f"import ./f{j} (U{j})\n" for j in range(i + 1, n))
        write(tmp_path / "lib" / f"f{i}.schema.haus", f"{imports}type U{i} = Int")
    listed: list[object] = []
    real_scandir = os.scandir

    def counting_scandir(path: Any = ".") -> Any:
        listed.append(path)
        return real_scandir(path)

    monkeypatch.setattr(os, "scandir", counting_scandir)
    sources = read_sources(tmp_path / "app" / "f0.schema.haus", root="..")
    assert len(sources.files) > 800
    assert len(listed) == 3, listed  # app, lib and the root above them


def test_the_limits_of_a_whole_build(tmp_path: Path, monkeypatch: pytest.MonkeyPatch) -> None:
    """spec §13.3: all the texts of a build together, and the entries of all the directories it lists."""
    write(tmp_path / "a.schema.haus", "import ./b (B)\ntype A = { b: B }")
    write(tmp_path / "b.schema.haus", "type B = Int")
    size = sum((tmp_path / f).stat().st_size for f in ("a.schema.haus", "b.schema.haus"))
    build = partial(load_schema, tmp_path / "a.schema.haus")
    for total, entries in ((size, 2), (size - 1, 2), (size, 1)):
        monkeypatch.setattr(_resolve, "MAX_TOTAL_SIZE", total)
        monkeypatch.setattr(_resolve, "MAX_LISTED_ENTRIES", entries)
        if (total, entries) == (size, 2):
            assert "A" in build()
            continue
        with pytest.raises(HausSchemaFileError) as e:
            build()
        assert (e.value.code, e.value.line) == ("too-many-files", 1)
    # Texts given as values count too.
    monkeypatch.setattr(_packages, "MAX_TOTAL_SIZE", 40)
    with pytest.raises(HausSchemaFileError) as e:
        haus.compile("type A = Int //" + "é" * 13)
    assert e.value.code == "too-many-files"
    assert "A" in haus.compile("type A = Int //" + "é" * 12)


def test_each_file_is_read_once(tmp_path: Path, monkeypatch: pytest.MonkeyPatch) -> None:
    write(tmp_path / "common.schema.haus", "type C = Int")
    write(tmp_path / "a.schema.haus", "import ./common (C)\nimport @acme/money (Money)\ntype A = C")
    write(tmp_path / "b.schema.haus", "import ./common (C)\nimport @acme/money (Money)\ntype B = C")
    money = package(tmp_path / "vendor" / "money", "@acme/money")
    opened = count_opens(monkeypatch)
    # The package given twice: the manifest is read once, for listing the packages and comparing copies.
    resolver = FileResolver(tmp_path, [money, money])
    compile_schema("import ./a (A)\nimport ./b (B)\ntype Root = { a: A, b: B }", resolver=resolver)
    assert sorted(opened) == ["a.schema.haus", "b.schema.haus", "common.schema.haus", "package.haus", "schema.haus"]


@symlinks
def test_a_file_in_two_roles_is_read_once(tmp_path: Path, monkeypatch: pytest.MonkeyPatch) -> None:
    """Spec §13.3: by its real path, whatever it is read as; each role's checks still apply."""
    app = tmp_path / "app"
    write(app / "x.schema.haus", "type X = Int")
    write(app / "a.schema.haus", "import ./x (X)\nimport @acme/money (Money)\ntype Root = { x: X, m: Money }")
    (app / "pyproject.toml").symlink_to("x.schema.haus")  # a link: names no project, and is not read
    money = package(tmp_path / "vendor" / "money", "@acme/money")
    opened = count_opens(monkeypatch)
    schema = load_schema(app / "a.schema.haus", packages=[money])
    assert schema["Root"].parse("{ x: 1, m: Money(1.5, EUR) }") is not None
    assert sorted(opened) == ["a.schema.haus", "package.haus", "schema.haus", "x.schema.haus"]
    assert schema.file.imported["X"].id == "./x#X"
    # The root, imported again in a cycle, is not read again.
    write(app / "x.schema.haus", "import ./a (Root)\ntype X = Int")
    opened.clear()
    with pytest.raises(HausSchemaFileError) as info:
        load_schema(app / "a.schema.haus", packages=[money])
    assert info.value.code == "import-cycle"
    # Read before compiling: the package given too (packages.md §2, reading is separate from compiling).
    assert sorted(opened) == ["a.schema.haus", "package.haus", "schema.haus", "x.schema.haus"]
    # A package's manifest that is a link to a file read as a schema is still refused, unread as a manifest.
    write(app / "x.schema.haus", "type X = Int")
    (money / "package.haus").unlink()
    (money / "package.haus").symlink_to(app / "x.schema.haus")
    with pytest.raises(HausSchemaFileError) as info:
        load_schema(app / "a.schema.haus", packages=[money])
    assert info.value.code == "package-path"


def test_messages_escape_and_shorten_text_from_files(tmp_path: Path) -> None:
    name = "@acme/" + "x" * 60 + "\\u{1b}[2J\\u{202e}"  # haus escapes in the manifest
    write(tmp_path / "money" / "package.haus", '{ name: "' + name + '", version: "1.0.0" }')
    write(tmp_path / "money" / "schema.haus", MONEY)
    reason = failure("package-manifest", USE, FileResolver(tmp_path, [tmp_path / "money"]))
    assert "\x1b" not in reason and "\u202e" not in reason
    assert '"@acme/' + "x" * 33 + '…"' in reason
    write(tmp_path / "money" / "package.haus", '{ name: "@acme/money", version: "1.0.0-\\u{202e}\\u{1b}" }')
    reason = failure("package-manifest", USE, FileResolver(tmp_path, [tmp_path / "money"]))
    assert '"1.0.0-\\u{202E}\\u{1B}"' in reason
    # Tokens of a schema file, too.
    e = compile_error('type Root = Int\n"' + "x" * 100 + '"')
    assert "x" * 40 not in str(e) and "'" + "x" * 39 + "…'" in str(e)


def test_a_manifest_that_is_not_haus_is_not_quoted(tmp_path: Path) -> None:
    write(tmp_path / "money" / "package.haus", "{ name: do-not-print")
    write(tmp_path / "money" / "schema.haus", MONEY)
    reason = failure("package-manifest", USE, FileResolver(tmp_path, [tmp_path / "money"]))
    assert "do-not-print" not in reason and "is not haus" in reason


def test_a_schema_file_that_is_not_utf8(tmp_path: Path) -> None:
    (tmp_path / "bad.schema.haus").write_bytes(b"type T = \xff")
    reason = failure("invalid-utf8", "import ./bad (T)\ntype Root = T", FileResolver(tmp_path))
    assert "is not UTF-8" in reason


def test_a_major_version_is_compared_as_text(tmp_path: Path) -> None:
    resolver = FileResolver(tmp_path, [package(tmp_path / "money", "@acme/money", "1.0.0")])
    for major in ["18446744073709551617", "1" + "0" * 40]:
        assert "wants major version" in failure("import-version", f"import @acme/money@{major} (Money)", resolver)


@pytest.mark.parametrize(
    ("package_json", "error"),
    [
        ('{ "name": "@acme/money", "version": "1.0.0" }', None),
        ('{ "name": "@acme/money" }', None),  # no version to check
        ('{ "version": 2 }', None),  # checked only when it is a string
        ('{ "version": "1.1.0" ', None),  # not JSON: no version
        ('["1.1.0"]', None),  # not an object: no version
        ('{ "version": "1.1.0" }', "its package.haus says version 1.0.0, its package.json version 1.1.0"),
        ('{ "version": "1.0.0+build.5" }', "its package.json version 1.0.0+build.5"),  # compared as text
        ('{ "version": "1.0.0 do-not-print" }', "a version that isn't a semantic version"),
    ],
)
def test_the_version_of_a_package_json_next_to_the_manifest(
    tmp_path: Path, package_json: str, error: str | None
) -> None:
    """Spec §13.3: a package given explicitly is checked against its package.json too."""
    money = package(tmp_path / "money", "@acme/money", "1.0.0")
    write(money / "package.json", package_json)
    resolver = FileResolver(tmp_path, [money])
    if error is None:
        compile_schema(USE, resolver=resolver)
    else:
        reason = failure("package-version", USE, resolver)
        assert error in reason and "do-not-print" not in reason


@symlinks
def test_a_package_json_next_to_the_manifest_that_is_a_link_is_ignored(tmp_path: Path) -> None:
    """Spec §13.3: outside npm mode (Python has none) it only gives a version, and one that can't be read
    gives none: the link is not followed, and the package is used."""
    money = package(tmp_path / "money", "@acme/money", "1.0.0")
    write(tmp_path / "secret" / "package.json", '{ "version": "9.9.9-do-not-print" }')
    (money / "package.json").symlink_to(tmp_path / "secret" / "package.json")
    compile_schema(USE, resolver=FileResolver(tmp_path, [money]))


# ── packages given as file trees in code (spec §13.3, `packages.explicit.file-tree`) ──


def zipped(tmp_path: Path, files: dict[str, str | bytes]) -> zipfile.Path:
    """A zip file with `files`, as an `importlib.resources` `Traversable` (as for a package installed zipped)."""
    with zipfile.ZipFile(tmp_path / "schemas.zip", "w") as z:
        for name, data in files.items():
            z.writestr(name, data)
    return zipfile.Path(zipfile.ZipFile(tmp_path / "schemas.zip"))


def test_a_package_may_be_a_file_tree(tmp_path: Path) -> None:
    tree = zipped(
        tmp_path,
        {
            "money/package.haus": '{ name: "@acme/money", version: "1.0.0" }',
            "money/schema.haus": MONEY,
            "money/package.json": '{ "version": "1.0.0" }',
            "geo/package.haus": '{ name: "@acme/geo", version: "2.0.0" }',
            "geo/schema.haus": "import @acme/money@1 (Money)\ntype Fee = Money",
            "README.md": "not a package",
        },
    )
    assert not isinstance(tree, os.PathLike)
    for resolver in [
        FileResolver(tmp_path, [tree / "money"]),
        FileResolver(tmp_path, {"@acme/money": tree / "money"}),
        FileResolver(tmp_path, folders=[tree]),
    ]:
        assert compile_schema(USE, resolver=resolver).file.imported["Money"].id == "@acme/money@1#Money"
    s = compile_schema("import @acme/geo@2 (Fee)\ntype Root = Fee", resolver=FileResolver(tmp_path, folders=[tree]))
    assert s.file.imported["Fee"].id == "@acme/geo@2#Fee"
    write(tmp_path / "app" / "main.schema.haus", USE)
    assert load_schema(tmp_path / "app" / "main.schema.haus", packages=[tree / "money"])["Root"].id == "./main#Root"
    # Given alone, not in a list: a mistake.
    with pytest.raises(TypeError):
        FileResolver(tmp_path, tree / "money")  # type: ignore[arg-type]


@symlinks
def test_a_namespace_package_tree_follows_no_links(tmp_path: Path) -> None:
    """A namespace package's `importlib.resources` tree (a `MultiplexedPath`) lists `Path`s: its files and
    subdirectories are read as a directory's, so a link is never followed (spec §13.3)."""
    from importlib.resources.readers import MultiplexedPath

    write(tmp_path / "elsewhere" / "manifest", '{ name: "@acme/money", version: "1.0.0" }')
    linked = tmp_path / "ns" / "money"
    write(linked / "schema.haus", MONEY)
    (linked / "package.haus").symlink_to(tmp_path / "elsewhere" / "manifest")
    package(tmp_path / "elsewhere" / "geo", "@acme/geo")
    (tmp_path / "ns" / "geo").symlink_to(tmp_path / "elsewhere" / "geo")
    write(tmp_path / "app" / "main.schema.haus", USE)
    with pytest.raises(HausSchemaFileError) as info:
        load_schema(tmp_path / "app" / "main.schema.haus", packages=[MultiplexedPath(linked)])
    assert info.value.code == "package-path"
    # In a folder: the package with a linked manifest is skipped, and so is a subdirectory that is a link.
    with pytest.raises(HausSchemaFileError) as info:
        load_schema(tmp_path / "app" / "main.schema.haus", package_folders=[MultiplexedPath(tmp_path / "ns")])
    assert info.value.code == "import-not-found" and "ns/money" in str(info.value)
    geo = "import @acme/geo@1 (Money)\ntype Root = Money"
    write(tmp_path / "app" / "geo.schema.haus", geo)
    with pytest.raises(HausSchemaFileError) as info:
        load_schema(tmp_path / "app" / "geo.schema.haus", package_folders=[MultiplexedPath(tmp_path / "ns")])
    assert info.value.code == "import-not-found"


def test_a_file_tree_package_follows_the_rules_of_a_directory(tmp_path: Path) -> None:
    manifest = '{ name: "@acme/money", version: "1.0.0" }'
    tree = zipped(
        tmp_path,
        {
            "nomanifest/schema.haus": MONEY,
            "spelled/Package.haus": manifest,
            "spelled/schema.haus": MONEY,
            "noschema/package.haus": manifest,
            "wrongcase/package.haus": manifest,
            "wrongcase/Schema.haus": MONEY,
            "version/package.haus": manifest,
            "version/schema.haus": MONEY,
            "version/package.json": '{ "version": "1.1.0" }',
            "lenient/package.haus": manifest,
            "lenient/schema.haus": MONEY,
            "lenient/package.json": "not json",
            "big/package.haus": manifest,
            "big/schema.haus": MONEY + "// " + "x" * (1024 * 1024),
            "dir/package.haus": manifest,
            "dir/schema.haus/x": "a directory",
            "imports/package.haus": manifest,
            "imports/schema.haus": "import ./x (X)\ntype Money = X",
            "imports/x.schema.haus": "type X = Int",
        },
    )
    for name in ["nomanifest", "spelled"]:
        with pytest.raises(ModuleError, match=r"has no package\.haus") as info:
            FileResolver(tmp_path, [tree / name])
        assert info.value.code == "import-not-found"
    assert "has no schema.haus" in failure("import-not-found", USE, FileResolver(tmp_path, [tree / "noschema"]))
    assert "has no schema.haus" in failure("import-not-found", USE, FileResolver(tmp_path, [tree / "wrongcase"]))
    reason = failure("package-version", USE, FileResolver(tmp_path, [tree / "version"]))
    assert "1.0.0" in reason and "1.1.0" in reason and str(tmp_path) not in reason
    compile_schema(USE, resolver=FileResolver(tmp_path, [tree / "lenient"]))
    assert "larger than 1024 KiB" in failure("file-too-large", USE, FileResolver(tmp_path, [tree / "big"]))
    assert "not a regular file" in failure("package-path", USE, FileResolver(tmp_path, [tree / "dir"]))
    reason = failure("package-path", USE, FileResolver(tmp_path, [tree / "imports"]))
    assert "can't import files, only packages by name" in reason
    # Two trees with one name and other files: two packages.
    other = tmp_path / "other"
    other.mkdir()
    newer = zipped(
        other,
        {
            "vendor/money/package.haus": '{ name: "@acme/money", version: "1.1.0" }',
            "vendor/money/schema.haus": MONEY,
            "vendor/geo/package.haus": '{ name: "@acme/geo", version: "1.0.0" }',
            "vendor/geo/schema.haus": "type Geo = Int",
            "vendor/geo/package.json": '{ "version": "1.2.0" }',
        },
    )
    failure("duplicate-package", USE, FileResolver(tmp_path, [tree / "lenient", newer / "vendor" / "money"]))
    # In a folder, a subdirectory with another version is skipped, and named by the folder and its own name.
    reason = failure(
        "import-not-found",
        "import @acme/geo (Geo)\ntype Root = Geo",
        FileResolver(tmp_path, folders=[newer / "vendor"]),
    )
    assert "vendor/geo" in reason
