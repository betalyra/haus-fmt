"""Rules of the standard modules and packages (packages.md §3, §4, §6; core §13.2): written in their schemas,
checked by the rule engine on every value, before codecs, on the value the schema decoded; the standard
modules and the official packages built in, byte for byte their files, and not replaceable; a manifest with
the field `rules` of packages.md 0.2 is `package-manifest`."""

from __future__ import annotations

from pathlib import Path
from uuid import UUID

import pytest

import haus
from haus import Codec, Package, Sources, Variant
from haus._packages import OFFICIAL_DIRECTORIES, official_packages
from haus._std import STD_MODULES, std_schema
from haus.schema import HausDecodeError, HausEncodeError, HausSchemaFileError, Secret, Tagged, Unknown, load_schema

REPO = Path(__file__).resolve().parents[2]
ACME_MANIFEST = '{ name: "@acme/ids", version: "1.0.0" }'
ACME_SCHEMA = (
    "type Id = closed < Id String >\n"
    '  by "a ULID: 26 digits and capital letters"\n'
    '  where Id(s): s is (digit | upper)*26        otherwise "not a ULID"\n'
    '  ok  Id("01ARZ3NDEKTSV4RRFFQ69G5FAV")\n'
    '  bad Id("x")\n'
    "type Other = Int\n"
)
ACME = Package.make(manifest=ACME_MANIFEST, schema=ACME_SCHEMA)
USES_ACME = "import @acme/ids (Id)\ntype Order = { id: Id }"
ROOT = (
    "import @haus-fmt/money (Money)\nimport @haus-fmt/geo (BBox, LatLng)\n"
    "type Root = { m?: Money, box?: BBox, at?: LatLng }"
)


def error(run: object) -> HausSchemaFileError:
    with pytest.raises(HausSchemaFileError) as e:
        assert callable(run)
        run()
    return e.value


@pytest.mark.parametrize(("name", "directory"), OFFICIAL_DIRECTORIES.items())
def test_the_built_in_packages_are_the_extensions_files(name: str, directory: str) -> None:
    """packages.md §3: byte for byte the files of `extensions/<name>` at the version this library ships."""
    built_in = official_packages()[name]
    assert built_in.manifest == (REPO / "extensions" / directory / "package.haus").read_text("utf-8")
    assert built_in.schema == (REPO / "extensions" / directory / "schema.haus").read_text("utf-8")
    assert sorted(official_packages()) == ["@haus-fmt/geo", "@haus-fmt/money", "@haus-fmt/net"]


@pytest.mark.parametrize("module", STD_MODULES)
def test_the_built_in_standard_modules_are_the_spec_files(module: str) -> None:
    """core §13.2: the standard modules' schemas, byte for byte `spec/std/<name>.schema.haus`, with their types."""
    text = std_schema(module)
    assert text == (REPO / "spec" / f"{module}.schema.haus").read_text("utf-8")
    assert [d.name for d in haus.schema.parse_schema_file(text).definitions] == list(STD_MODULES[module])


def test_the_official_rules_are_always_checked() -> None:
    s = haus.compile(ROOT)
    assert s.decode("Root", "{ m: Money(44.40, EUR) }") == {"m": Tagged("Money", ("44.40", Unknown(Variant("EUR"))))}
    with pytest.raises(HausDecodeError) as e:
        s.decode("Root", "{ m: Money(44.40, Eur) }")
    assert (e.value.code, e.value.path, e.value.type) == ("rule-rejected", ("m", 1), "@haus-fmt/money@1#Currency")
    assert e.value.to_json()["type"] == "@haus-fmt/money@1#Currency" and "rule" not in e.value.to_json()
    assert e.value.reason == "a currency is three capital letters A-Z, without payload" and e.value.__cause__ is None
    with pytest.raises(HausDecodeError) as e:
        s.decode("Root", "{ at: LatLng(91, 0) }")
    assert (e.value.code, e.value.type) == ("rule-rejected", "@haus-fmt/geo@1#LatLng")


def test_a_package_s_rule_is_in_its_schema() -> None:
    """packages.md §6: a package's rule loads with it, and nothing else is needed."""
    s = haus.compile(Sources.make(USES_ACME).with_package(ACME))
    assert s.decode("Order", '{ id: Id("01ARZ3NDEKTSV4RRFFQ69G5FAV") }') == {
        "id": Tagged("Id", ("01ARZ3NDEKTSV4RRFFQ69G5FAV",))
    }
    with pytest.raises(HausDecodeError) as e:
        s.decode("Order", '{ id: Id("x") }')
    assert (e.value.code, e.value.path, e.value.type, e.value.reason) == (
        "rule-rejected",
        ("id",),
        "@acme/ids@1#Id",
        "not a ULID",
    )


def test_a_rule_rejection_when_encoding_and_inside_a_secret() -> None:
    """packages.md §6: when encoding, `cannot-encode` at the type's place; inside a `Secret`, `invalid-secret`."""
    s = haus.compile("import @haus-fmt/money (Currency)\ntype K = { c: Currency, s?: Secret Currency }")
    with pytest.raises(HausEncodeError) as e:
        s.encode("K", {"c": Unknown(Variant("Eur"))})
    assert (e.value.code, e.value.path) == ("cannot-encode", ("c",))
    with pytest.raises(HausDecodeError) as d:
        s.decode("K", "{ c: EUR, s: Eur }")
    assert (d.value.code, d.value.path, d.value.type) == ("invalid-secret", ("s",), None)
    assert s.encode("K", {"c": Unknown(Variant("EUR")), "s": Secret(Unknown(Variant("CHF")))}, reveal_secrets=True)


def test_a_looser_codec_never_lets_a_value_pass_a_rule() -> None:
    """packages.md §6: `Money(19.90, Bitcoin)` is `rule-rejected` whatever codecs are set for Currency and Money."""
    looser = Codec("@haus-fmt/money@1#Currency", lambda u: "any", lambda _: Unknown(Variant("EUR")))
    money = Codec("@haus-fmt/money@1#Money", lambda m: m, lambda m: m)
    s = haus.compile(ROOT).with_codec(looser, money)
    assert s.decode("Root", "{ m: Money(1, EUR) }") == {"m": Tagged("Money", ("1", "any"))}
    for text in ("{ m: Money(19.90, Bitcoin) }", "{ m: Money(1, Eur) }"):
        with pytest.raises(HausDecodeError) as e:
            s.decode("Root", text)
        assert (e.value.code, e.value.path, e.value.type) == ("rule-rejected", ("m", 1), "@haus-fmt/money@1#Currency")


def test_an_inner_codec_never_changes_what_an_outer_rule_sees() -> None:
    """packages.md §6: `BBox`'s rule sees its corners as decoded `LatLng`s, whatever a codec for `LatLng` makes."""
    as_dict = Codec(
        "@haus-fmt/geo@1#LatLng",
        lambda p: {"lat": p.payload[0], "lng": p.payload[1]},
        lambda d: Tagged("LatLng", (d["lat"], d["lng"])),
    )
    s = haus.compile(ROOT).with_codec(as_dict)
    box = s.decode("Root", "{ box: BBox(LatLng(1, 2), LatLng(3, 4)) }")["box"]
    assert box == Tagged("BBox", ({"lat": 1.0, "lng": 2.0}, {"lat": 3.0, "lng": 4.0}))
    assert haus.canonical(s.encode("Root", {"box": box})) == "{box:BBox(LatLng(1,2),LatLng(3,4))}"
    with pytest.raises(HausDecodeError) as e:
        s.decode("Root", "{ box: BBox(LatLng(3, 2), LatLng(1, 4)) }")
    assert (e.value.code, e.value.type) == ("rule-rejected", "@haus-fmt/geo@1#BBox")


def test_std_uuid_is_a_standard_module_with_its_rule() -> None:
    """core §13.2: `Uuid` of std/uuid, decoded as stdlib `uuid.UUID` with its rule; its id is `std/uuid#Uuid`."""
    s = haus.compile("import std/uuid (Uuid)\ntype T = { id: Uuid }")
    assert s["Uuid"].id == "std/uuid#Uuid"
    value = '{ id: Uuid("0190c7a8-5b6e-7d3f-9a41-6c2e8f1b0d57") }'
    expected = UUID("0190c7a8-5b6e-7d3f-9a41-6c2e8f1b0d57")
    assert s.decode("T", value) == {"id": expected}
    assert s["T"].canonical({"id": expected}) == '{id:Uuid("0190c7a8-5b6e-7d3f-9a41-6c2e8f1b0d57")}'
    json = '{"id":"0190c7a8-5b6e-7d3f-9a41-6c2e8f1b0d57"}'
    assert s["T"].to_json(s.decode("T", value)) == json
    assert s["T"].from_json(json) == {"id": expected}
    with pytest.raises(HausDecodeError) as e:
        s["T"].from_json('{"id":"0190C7A8-5B6E-7D3F-9A41-6C2E8F1B0D57"}')
    assert (e.value.code, e.value.path, e.value.type) == ("rule-rejected", ("id",), "std/uuid#Uuid")
    with pytest.raises(HausDecodeError) as e:
        s["T"].from_json('{"id":{"_tag":"Uuid","value":"0190c7a8-5b6e-7d3f-9a41-6c2e8f1b0d57"}}')
    assert (e.value.code, e.value.path) == ("type-mismatch", ("id",))
    with pytest.raises(HausDecodeError) as e:
        s.decode("T", '{ id: Uuid("0190C7A8-5B6E-7D3F-9A41-6C2E8F1B0D57") }')
    assert (e.value.code, e.value.path, e.value.type) == ("rule-rejected", ("id",), "std/uuid#Uuid")
    assert error(lambda: haus.compile("import std/uuid (Guid)\ntype T = Guid")).code == "unknown-import"
    assert "import it with: import std/uuid (Uuid)" in str(error(lambda: haus.compile("type T = Uuid")))


def test_the_former_package_haus_fmt_uuid_gets_a_hint() -> None:
    """core §13.2 (prelude.std.uuid-moved): `import-not-found`, with a hint to import std/uuid."""
    e = error(lambda: haus.compile("import @haus-fmt/uuid@1 (Uuid)\ntype T = Uuid"))
    assert e.code == "import-not-found" and "import std/uuid (Uuid)" in e.hint
    assert "std/uuid" not in error(lambda: haus.compile("import @acme/uuid (Uuid)\ntype T = Uuid")).hint.split("`")[0]


def test_std_time_is_checked_by_the_rule_engine() -> None:
    """core §15: a string std/time's rule rejects is `invalid-time` at the string, with the rule's message."""
    s = haus.compile("import std/time (Date, Duration)\ntype T = { on: Date, for?: Duration }")
    assert s.decode("T", '{ on: Date("2024-02-29"), for: Duration("PT1H30M") }') == {
        "on": "2024-02-29",
        "for": "PT1H30M",
    }
    with pytest.raises(HausDecodeError) as e:
        s.decode("T", '{ on: Date("2026-02-30") }')
    assert (e.value.code, e.value.path, e.value.type) == ("invalid-time", ("on", 0), None)
    assert e.value.reason == '"2026-02-30" is not a valid Date: the month has no such day'
    with pytest.raises(HausDecodeError) as e:
        s["T"].from_json('{"on": "2026-11-09", "for": "PT"}')
    assert (e.value.code, e.value.path) == ("invalid-time", ("for",))
    assert e.value.reason.endswith("a duration has at least one component")
    with pytest.raises(HausEncodeError) as f:
        s.encode("T", {"on": "2026-13-01"})
    assert (f.value.code, f.value.path) == ("cannot-encode", ("on",))


def test_an_official_package_cant_be_replaced(tmp_path: Path) -> None:
    """packages.md §3: a copy with an official name must be byte for byte the built-in one, imported or not."""
    fake = Package.make(manifest='{ name: "@haus-fmt/money", version: "1.0.2" }', schema="type Money = String")
    e = error(lambda: haus.compile(Sources.make("type T = Int").with_package(fake)))
    assert e.code == "duplicate-package" and "can't be replaced" in str(e)
    folder = tmp_path / "schemas" / "money"
    folder.mkdir(parents=True)
    (folder / "package.haus").write_text('{ name: "@haus-fmt/money", version: "1.0.2" }')
    (folder / "schema.haus").write_text("type Money = String\n")
    (tmp_path / "a.schema.haus").write_text("type T = Int\n")
    sources = haus.read_sources(tmp_path / "a.schema.haus", folders=[tmp_path / "schemas"])
    assert error(lambda: haus.compile(sources)).code == "duplicate-package"


def write_package(directory: Path, manifest: str, schema: str) -> None:
    directory.mkdir(parents=True)
    # newline="": the files' bytes equal the value's text (no \r\n on Windows), so the two are one package.
    (directory / "package.haus").write_text(manifest, newline="")
    (directory / "schema.haus").write_text(schema, newline="")


def test_packages_are_values_and_reading_is_apart_from_compiling(tmp_path: Path) -> None:
    """packages.md §2, §3: a package given by its directory wins over one found in a folder; a value and a folder's
    copy that differ are two packages with one name."""
    for where, version in (("vendor/ids", "1.0.0"), ("schemas/ids", "1.1.0")):
        write_package(tmp_path / where, ACME_MANIFEST.replace("1.0.0", version), ACME_SCHEMA)
    (tmp_path / "a.schema.haus").write_text(USES_ACME)
    sources = haus.read_sources(tmp_path / "a.schema.haus", packages=[tmp_path / "vendor/ids"], folders=["schemas"])
    (tmp_path / "a.schema.haus").write_text("not read again")
    s = haus.compile(sources.with_package(ACME))  # equal files: one package
    assert s.file.imported["Id"].id == "@acme/ids@1#Id"
    in_folder = haus.read_sources(tmp_path / "a.schema.haus", folders=["schemas"])
    assert "Id" not in haus.compile(Sources.make("type T = Int").with_package(ACME)).types
    with pytest.raises(HausSchemaFileError):  # the text now there doesn't parse: it was read again
        haus.compile(in_folder.with_package(ACME))
    (tmp_path / "a.schema.haus").write_text(USES_ACME)
    in_folder = haus.read_sources(tmp_path / "a.schema.haus", folders=["schemas"])
    e = error(lambda: haus.compile(in_folder.with_package(ACME)))
    assert e.code == "duplicate-package" and "two packages are called @acme/ids" in str(e)


def test_load_schema_reads_the_schemas_of_the_packages_it_needs(tmp_path: Path) -> None:
    """packages.md §2 (packages.read.lazy): a package that no import reaches and nothing is compared with may have a
    schema that can't be used; its manifest, and its package.json if it is given by its directory, are checked."""

    def manifest(name: str) -> str:
        return ACME_MANIFEST.replace("@acme/ids", name)

    app = tmp_path / "app.schema.haus"
    app.write_text("import @acme/mid (Mid)\ntype Root = Mid")
    write_package(tmp_path / "all/mid", manifest("@acme/mid"), "import @acme/ids (Id)\ntype Mid = Id")
    write_package(tmp_path / "all/ids", ACME_MANIFEST, ACME_SCHEMA)
    write_package(tmp_path / "all/other", manifest("@acme/other"), "x" * (1 << 20 | 1))
    directories = [tmp_path / "all" / name for name in ("mid", "ids", "other")]
    for given in ({"packages": directories}, {"package_folders": [tmp_path / "all"]}):
        assert load_schema(app, **given)["Root"].id == "./app#Root"  # type: ignore[arg-type]
    # Reading alone reads every package given.
    assert error(lambda: haus.read_sources(app, packages=directories)).code == "file-too-large"
    # An import that reaches it, directly or through another package.
    app.write_text("import @acme/other (X)\ntype Root = X")
    assert error(lambda: load_schema(app, packages=directories)).code == "file-too-large"
    app.write_text("import @acme/none (X)\ntype Root = X")
    e = error(lambda: load_schema(app, packages=directories))
    assert e.code == "import-not-found" and "@acme/other" in str(e)
    # What is checked whatever the schema imports: another version, and another package of one name.
    app.write_text("type Root = Int")
    load_schema(app, packages=directories)
    write_package(tmp_path / "ids2", ACME_MANIFEST.replace("1.0.0", "1.1.0"), ACME_SCHEMA)
    assert error(lambda: load_schema(app, packages=[*directories, tmp_path / "ids2"])).code == "duplicate-package"
    (tmp_path / "ids2/package.json").write_text('{ "version": "9.0.0" }')
    assert error(lambda: load_schema(app, packages=[tmp_path / "ids2"])).code == "package-version"
    write_package(tmp_path / "money", '{ name: "@haus-fmt/money", version: "1.0.0" }', "type Money = Int")
    assert error(lambda: load_schema(app, packages=[tmp_path / "money"])).code == "duplicate-package"


def test_two_packages_with_one_name_fail_every_compile() -> None:
    """packages.md §3 (packages.duplicates.eager): checked when the compile starts, whether a schema imports the
    name or not."""
    other = Package.make(manifest=ACME_MANIFEST.replace("1.0.0", "1.1.0"), schema=ACME_SCHEMA)
    e = error(lambda: haus.compile(Sources.make("type T = Int").with_package(ACME, other)))
    assert e.code == "duplicate-package" and "two packages are called @acme/ids" in str(e)
    assert "T" in haus.compile(Sources.make("type T = Int").with_package(ACME, ACME)).types


def test_the_official_scope_is_reserved() -> None:
    """packages.md §3: a package named in @haus-fmt/ that isn't built in breaks the rules of a manifest's name."""
    for name in ("@haus-fmt/uuid", "@haus-fmt/money2"):
        e = error(lambda name=name: Package.make(manifest=f'{{ name: "{name}", version: "1.0.0" }}', schema=""))
        assert e.code == "package-manifest" and name in str(e)


@pytest.mark.parametrize("rules", ['{ "Id": "ulid" }', "{}", '"ulid"'])
def test_a_manifest_with_the_rules_field_is_package_manifest(rules: str, tmp_path: Path) -> None:
    """packages.md §4: the field `rules` of draft 0.2, of any value, in a value, a package's directory, or a folder
    when the schema reaches the package; a folder's package that isn't reached is no error."""
    manifest = f'{{ name: "@acme/ids", version: "1.0.0", rules: {rules} }}'
    e = error(lambda: Package.make(manifest=manifest, schema=ACME_SCHEMA))
    assert e.code == "package-manifest" and "@acme/ids" in str(e) and "rules" in str(e)
    write_package(tmp_path / "vendor/ids", manifest, ACME_SCHEMA)
    assert error(lambda: haus.read_package(tmp_path / "vendor/ids")).code == "package-manifest"
    (tmp_path / "a.schema.haus").write_text(USES_ACME)
    e = error(lambda: haus.read_sources(tmp_path / "a.schema.haus", packages=[tmp_path / "vendor/ids"]))
    assert e.code == "package-manifest"
    sources = haus.read_sources(tmp_path / "a.schema.haus", folders=[tmp_path / "vendor"])
    assert error(lambda: haus.compile(sources)).code == "package-manifest"
    assert haus.compile(Sources.make("type T = Int").with_package(*sources.packages))
    (tmp_path / "b.schema.haus").write_text("type T = Int")
    assert haus.compile(haus.read_sources(tmp_path / "b.schema.haus", folders=[tmp_path / "vendor"]))


def test_net_is_built_in_with_its_rules() -> None:
    """packages.md §3: `@haus-fmt/net` is built in; each of its types checks its rule, decoding and encoding."""
    s = haus.compile("import @haus-fmt/net (Url, Email, Ipv4, Ipv6, Ip)\ntype U = { home: Url, mail?: Email, at?: Ip }")
    assert s.decode("U", '{ home: Url("https://example.org/a?b#c") }') == {
        "home": Tagged("Url", ("https://example.org/a?b#c",))
    }
    for text, place, type_ in (
        ('{ home: Url("example.org") }', ("home",), "@haus-fmt/net@1#Url"),
        ('{ home: Url("a:"), mail: Email("jan.@example.org") }', ("mail",), "@haus-fmt/net@1#Email"),
        ('{ home: Url("a:"), at: Ip("fe80::1%eth0") }', ("at",), "@haus-fmt/net@1#Ip"),
    ):
        with pytest.raises(HausDecodeError) as e:
            s.decode("U", text)
        assert (e.value.code, e.value.path, e.value.type) == ("rule-rejected", place, type_)
    with pytest.raises(HausEncodeError) as f:
        s.encode("U", {"home": Tagged("Url", ("//example.org",))})
    assert (f.value.code, f.value.path) == ("cannot-encode", ("home",))
