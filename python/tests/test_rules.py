"""Packages' rules (packages.md §4, §6, §7): by type id, on by default, checked before codecs on the value the
schema decoded; `missing-rule`, `shape_only` and `with_rule`; packages as values; the official packages built
in and not replaceable."""

from __future__ import annotations

from pathlib import Path

import pytest

import haus
from haus import Codec, Package, Sources, Variant
from haus.schema import HausDecodeError, HausEncodeError, HausSchemaFileError, MissingRule, Secret, Tagged, Unknown

ACME_MANIFEST = '{ name: "@acme/ids", version: "1.0.0", rules: { "Id": "ulid" } }'
ACME_SCHEMA = "type Id = closed < Id String >\ntype Other = Int\n"
ACME = Package.make(manifest=ACME_MANIFEST, schema=ACME_SCHEMA)
USES_ACME = "import @acme/ids (Id)\ntype Order = { id: Id }"
ROOT = (
    "import @haus-fmt/money (Money)\nimport @haus-fmt/geo (BBox, LatLng)\n"
    "type Root = { m?: Money, box?: BBox, at?: LatLng }"
)


def ulid(value: object) -> str | None:
    match value:
        case Tagged("Id", (str(text),)) if len(text) == 26:
            return None
        case _:
            return "not a ULID"


def error(run: object) -> HausSchemaFileError:
    with pytest.raises(HausSchemaFileError) as e:
        assert callable(run)
        run()
    return e.value


def test_the_official_rules_are_on_by_default() -> None:
    s = haus.compile(ROOT)
    assert s.decode("Root", "{ m: Money(44.40, EUR) }") == {"m": Tagged("Money", ("44.40", Unknown(Variant("EUR"))))}
    with pytest.raises(HausDecodeError) as e:
        s.decode("Root", "{ m: Money(44.40, Eur) }")
    assert (e.value.code, e.value.path) == ("rule-rejected", ("m", 1))
    assert (e.value.type, e.value.rule) == ("@haus-fmt/money@1#Currency", "iso")
    assert e.value.to_json()["type"] == "@haus-fmt/money@1#Currency" and e.value.to_json()["rule"] == "iso"
    assert "Eur is not a currency" in str(e.value) and e.value.__cause__ is None
    with pytest.raises(HausDecodeError) as e:
        s.decode("Root", "{ at: LatLng(91, 0) }")
    assert (e.value.code, e.value.type, e.value.rule) == ("rule-rejected", "@haus-fmt/geo@1#LatLng", "wgs84")


def test_a_rule_rejection_when_encoding_and_inside_a_secret() -> None:
    """packages.md §6: when encoding, `cannot-encode` at the type's place; inside a `Secret`, `invalid-secret`."""
    s = haus.compile("import @haus-fmt/money (Currency)\ntype K = { c: Currency, s?: Secret Currency }")
    with pytest.raises(HausEncodeError) as e:
        s.encode("K", {"c": Unknown(Variant("Eur"))})
    assert (e.value.code, e.value.path) == ("cannot-encode", ("c",))
    with pytest.raises(HausDecodeError) as d:
        s.decode("K", "{ c: EUR, s: Eur }")
    assert (d.value.code, d.value.path, d.value.type, d.value.rule) == ("invalid-secret", ("s",), None, None)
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
        assert (e.value.code, e.value.path, e.value.rule) == ("rule-rejected", ("m", 1), "iso")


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


def test_missing_rule_shape_only_and_with_rule() -> None:
    """packages.md §7: a reached type with a rule needs its implementation, or the package taken shape-only."""
    sources = Sources.make(USES_ACME)
    e = error(lambda: haus.compile(sources.with_package(ACME)))
    # At no place (packages.md §7): no position in the message, no line or column in the JSON.
    assert e.code == "missing-rule" and (e.line, e.column) == (0, 0)
    assert "@acme/ids@1#Id has the rule ulid" in str(e) and "with_rule" in str(e) and "shape_only" in str(e)
    assert str(e) == e.reason
    assert e.missing == (MissingRule("@acme/ids@1#Id", "ulid"),)
    assert e.to_json()["missing"] == [{"type": "@acme/ids@1#Id", "rule": "ulid"}]
    assert "line" not in e.to_json() and "column" not in e.to_json()
    assert "missing" not in error(lambda: haus.compile(Sources.make("type T = Nope"))).to_json()
    loose = haus.compile(sources.with_package(ACME.shape_only()))
    assert loose.decode("Order", '{ id: Id("x") }') == {"id": Tagged("Id", ("x",))}
    strict = haus.compile(sources.with_package(ACME.with_rule("Id", ulid)))
    assert strict.decode("Order", '{ id: Id("01ARZ3NDEKTSV4RRFFQ69G5FAV") }')
    with pytest.raises(HausDecodeError) as d:
        strict.decode("Order", '{ id: Id("x") }')
    assert (d.value.code, d.value.type, d.value.rule) == ("rule-rejected", "@acme/ids@1#Id", "ulid")
    # A type that isn't reached needs no rule; a rule for a type the manifest gives none is a mistake.
    assert haus.compile(Sources.make("import @acme/ids (Other)\ntype T = Other").with_package(ACME))
    with pytest.raises(ValueError, match="gives Other no rule"):
        ACME.with_rule("Other", ulid)
    # The official packages can be taken shape-only too.
    money = haus.compile(Sources.make(ROOT).with_package(haus_official("@haus-fmt/money").shape_only()))
    assert money.decode("Root", "{ m: Money(1, Eur) }")


def haus_official(name: str) -> Package:
    """The built-in official package, as a value: the same files, so it is the same package."""
    from haus._packages import official_packages

    return official_packages()[name]


def test_an_official_package_cant_be_replaced(tmp_path: Path) -> None:
    """packages.md §3: a copy with an official name must be byte for byte the built-in one, imported or not."""
    fake = Package.make(manifest='{ name: "@haus-fmt/money", version: "1.0.1" }', schema="type Money = String")
    e = error(lambda: haus.compile(Sources.make("type T = Int").with_package(fake)))
    assert e.code == "duplicate-package" and "can't be replaced" in str(e)
    folder = tmp_path / "schemas" / "money"
    folder.mkdir(parents=True)
    (folder / "package.haus").write_text('{ name: "@haus-fmt/money", version: "1.0.1" }')
    (folder / "schema.haus").write_text("type Money = String\n")
    (tmp_path / "a.schema.haus").write_text("type T = Int\n")
    sources = haus.read_sources(tmp_path / "a.schema.haus", folders=[tmp_path / "schemas"])
    assert error(lambda: haus.compile(sources)).code == "duplicate-package"


def test_packages_are_values_and_reading_is_apart_from_compiling(tmp_path: Path) -> None:
    """packages.md §2, §3: a package given by its directory wins over one found in a folder; a value and a folder's
    copy that differ are two packages with one name; the rules field is checked, with its rule documents."""
    for where, version in (("vendor/ids", "1.0.0"), ("schemas/ids", "1.1.0")):
        d = tmp_path / where
        (d / "rules").mkdir(parents=True)
        # newline="": the files' bytes equal the value's text (no \r\n on Windows), so the two are one package.
        (d / "package.haus").write_text(ACME_MANIFEST.replace("1.0.0", version), newline="")
        (d / "schema.haus").write_text(ACME_SCHEMA, newline="")
        (d / "rules" / "ulid.md").write_text("# ulid\n")
    (tmp_path / "a.schema.haus").write_text(USES_ACME)
    sources = haus.read_sources(tmp_path / "a.schema.haus", packages=[tmp_path / "vendor/ids"], folders=["schemas"])
    (tmp_path / "a.schema.haus").write_text("not read again")
    s = haus.compile(sources.with_package(ACME.with_rule("Id", ulid)))  # equal files: one package
    assert s.file.imported["Id"].id == "@acme/ids@1#Id"
    in_folder = haus.read_sources(tmp_path / "a.schema.haus", folders=["schemas"])
    assert "Id" not in haus.compile(Sources.make("type T = Int").with_package(ACME.shape_only())).types
    with pytest.raises(HausSchemaFileError):  # the text now there doesn't parse: it was read again
        haus.compile(in_folder.with_package(ACME.shape_only()))
    (tmp_path / "a.schema.haus").write_text(USES_ACME)
    in_folder = haus.read_sources(tmp_path / "a.schema.haus", folders=["schemas"])
    e = error(lambda: haus.compile(in_folder.with_package(ACME.shape_only())))
    assert e.code == "duplicate-package" and "two packages are called @acme/ids" in str(e)
    # A package read from files needs its rule documents; one made from plain data has no files.
    (tmp_path / "vendor/ids/rules/ulid.md").unlink()
    broken = haus.read_package(tmp_path / "vendor/ids").shape_only()
    e = error(lambda: haus.compile(Sources.make(USES_ACME).with_package(broken)))
    assert e.code == "package-manifest" and "rules/ulid.md" in str(e)


@pytest.mark.parametrize(
    ("rules", "why"),
    [
        ('"Id"', "not a record"),
        ('{ "Id": 1 }', "no rule name"),
        ('{ "Id": "Ulid" }', "no rule name"),
        ('{ "Nope": "ulid" }', "doesn't define"),
        ('{ "Pair": "ulid" }', "parameters or is a Stream"),
        ('{ "Log": "ulid" }', "parameters or is a Stream"),
    ],
)
def test_the_rules_field_is_checked(rules: str, why: str) -> None:
    """packages.md §4: also for a package taken shape-only, when the schema reaches it."""
    p = Package.make(
        manifest=f'{{ name: "@acme/ids", version: "1.0.0", rules: {rules} }}',
        schema=ACME_SCHEMA + "type Pair a = { a: a }\ntype Log = Stream Int\n",
    )
    e = error(lambda: haus.compile(Sources.make(USES_ACME).with_package(p.shape_only())))
    assert e.code == "package-manifest" and why in str(e)
