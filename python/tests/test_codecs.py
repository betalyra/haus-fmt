"""Codecs (spec §13.4, packages.md §7): host types chosen by type id, set on a compiled schema."""

from __future__ import annotations

import datetime as dt
from collections.abc import Callable, Mapping
from decimal import Decimal
from typing import cast

import pytest

import haus
from haus import Codec, Variant
from haus.schema import (
    HausDecodeError,
    HausEncodeError,
    Tagged,
    Unknown,
    compile_schema,
    date_as_date,
    decimal_as_decimal,
    instant_as_datetime,
)

_MONEY = "type Money = closed < Money Decimal Currency >\ntype Currency = < >"


def _three_letters(value: Unknown) -> str:
    if len(value.value.tag) != 3:
        raise ValueError("not three letters")
    return value.value.tag


def _unknown(value: object) -> Unknown:
    if not isinstance(value, str) or len(value) != 3:
        raise ValueError("not three letters")
    return Unknown(Variant(value))


THREE_LETTERS = Codec("./schema#Currency", _three_letters, _unknown)
"""A codec for `type Currency = < >` in a schema from text (its id is `./schema#Currency`, spec §13.3): the tag, of
three letters."""


def test_codecs_are_opt_in_host_types() -> None:
    text = "import std/time (Date, Instant)\ntype T = { d: Date, at: Instant, amount: Decimal }"
    s = compile_schema(text).with_codec(date_as_date, instant_as_datetime, decimal_as_decimal)
    t = s.decode("T", '{ d: Date("2026-11-13"), at: Instant("2026-11-13T10:00:00.250+01:00"), amount: 15e2 }')
    assert t["d"] == dt.date(2026, 11, 13)
    assert t["at"] == dt.datetime(2026, 11, 13, 9, 0, 0, 250000, tzinfo=dt.UTC)
    assert t["amount"] == Decimal("1500")
    # Lossy, as documented: the fraction's spelling and the exponent change.
    assert s["T"].canonical(t) == '{amount:1.5e3,at:Instant("2026-11-13T10:00:00.250000+01:00"),d:Date("2026-11-13")}'
    with pytest.raises(HausDecodeError, match="codec for std/time#Date") as e:
        s.decode("T", '{ d: Date("0000-01-01"), at: Instant("2026-11-13T10:00:00Z"), amount: 1 }')
    assert (e.value.code, e.value.path) == ("codec-rejected", ("d",))  # datetime.date has no year 0
    with pytest.raises(HausEncodeError, match="codec"):
        s.encode("T", {"d": "2026-11-13", "at": t["at"], "amount": Decimal(1)})


def test_a_codec_set_is_one_per_id_and_for_a_type_that_can_have_one() -> None:
    """packages.md §7: two codecs for one id, a generic type or a Stream are mistakes of the configuration; an
    id no type has gives the warning `unused-codec`."""
    s = compile_schema(_MONEY + "\ntype Pair a = { a: a, b: a }\ntype Log = Stream Money")
    with pytest.raises(ValueError, match=r"two codecs for \./schema#Currency"):
        s.with_codec(THREE_LETTERS, THREE_LETTERS)
    with pytest.raises(ValueError, match=r"two codecs for \./schema#Currency"):
        s.with_codec(THREE_LETTERS).with_codec(THREE_LETTERS)
    with pytest.raises(ValueError, match="Log is a Stream: set the codec for Money"):
        s.with_codec(Codec(s["Log"].id, lambda x: x, lambda x: x))
    with pytest.raises(ValueError, match="Pair is a generic type"):
        s.with_codec(Codec("./schema#Pair", lambda x: x, lambda x: x))  # a generic type has no SchemaType
    with pytest.raises(ValueError, match="generic"):
        s.with_codec(Codec("prelude#Maybe", lambda x: x, lambda x: x))
    unused = s.with_codec(Codec("@haus-fmt/money@2#Money", lambda x: x, lambda x: x))
    assert [(w.code, w.line) for w in unused.warnings] == [("unused-codec", 0)]
    assert "@haus-fmt/money@2#Money" in unused.warnings[0].message
    # Every schema has the types of the prelude and the standard modules, whether it uses them or not.
    plain = compile_schema("type T = { a: String }")
    uuid = Codec("std/uuid#Uuid", lambda x: x, lambda x: x)
    assert plain.with_codec(decimal_as_decimal, date_as_date, instant_as_datetime, uuid).warnings == ()
    assert [w.code for w in plain.with_codec(Codec("std/time#Dat", lambda x: x, lambda x: x)).warnings] == [
        "unused-codec"
    ]
    # So is a type of an imported file that the schema only spreads, or doesn't use.
    files = {"o.schema.haus": "type A = { a: Int }\ntype B = { ...A }\ntype C = { c: Int }"}
    s = haus.compile(haus.Sources.make("import ./o (B)\ntype T = { b: B }", files))
    for id, codes in {"./o#A": [], "./o#B": [], "./o#C": [], "./o#D": ["unused-codec"]}.items():
        assert [w.code for w in s.with_codec(Codec(id, lambda x: x, lambda x: x)).warnings] == codes


def test_a_codec_applies_to_a_record_case_by_name() -> None:
    plain = compile_schema("type R = { w: Int32 }\ntype V = < Box R >")
    width = Codec(plain["R"].id, lambda r: cast("Mapping[str, int]", r)["w"], lambda w: {"w": w})
    s = plain.with_codec(width)
    assert s["V"].parse("Box { w: 7 }") == Tagged("Box", cast("dict[str, object]", 7))
    assert s["V"].to_json(Tagged("Box", cast("dict[str, object]", 7))) == '{"_tag":"Box","w":7}'
    assert s["V"].from_json('{"_tag":"Box","w":7}') == Tagged("Box", cast("dict[str, object]", 7))


def test_codecs_in_one_value_run_inside_out() -> None:
    """Spec §13.4: a part's codec runs before the codec of the value that holds it; the first that
    rejects gives the error, at its own place (`$[1]` for the currency inside the money)."""
    ran: list[str] = []

    def currency(value: Unknown) -> str:
        ran.append("Currency")
        if len(value.value.tag) != 3:
            raise ValueError(f"{value.value.tag} is not a currency")
        return value.value.tag

    def money(value: Tagged) -> object:
        ran.append("Money")
        assert isinstance(value.payload, tuple)
        amount = value.payload[0]
        if isinstance(amount, str) and amount.startswith("-"):
            raise ValueError("a negative amount")
        return value.payload

    plain = compile_schema(_MONEY + "\ntype Order = { total: Money }")
    s = plain.with_codec(
        Codec(plain["Money"].id, money, lambda v: Tagged("Money", cast("tuple[object, ...]", v))),
        Codec(plain["Currency"].id, currency, lambda v: Unknown(Variant(str(v)))),
    )
    assert s.decode("Order", "{ total: Money(19.90, EUR) }") == {"total": ("19.90", "EUR")}
    assert ran == ["Currency", "Money"]
    for text, path in [("{ total: Money(-1, EURO) }", "$.total[1]"), ("{ total: Money(-1, EUR) }", "$.total")]:
        with pytest.raises(HausDecodeError) as e:
            s.decode("Order", text)
        assert (e.value.to_json()["path"], e.value.code) == (path, "codec-rejected"), text


def test_a_codec_rejection_is_codec_rejected_with_its_cause() -> None:
    """Spec §13.4: the codec's type id, a JSON member, and the codec's own exception as the cause; no rule."""
    currency = compile_schema(_MONEY).with_codec(THREE_LETTERS)["Currency"]
    assert currency.parse("CHF") == "CHF" and currency.canonical("CHF") == "CHF"
    runs: tuple[Callable[[], object], ...] = (
        lambda: currency.parse("EURO"),
        lambda: currency.from_json('{"_tag":"EURO"}'),
    )
    for run in runs:
        with pytest.raises(HausDecodeError) as e:
            run()
        assert (e.value.code, e.value.path, e.value.type) == ("codec-rejected", (), "./schema#Currency")
        assert isinstance(e.value.__cause__, ValueError) and str(e.value.__cause__) == "not three letters"
        assert e.value.to_json()["type"] == "./schema#Currency" and "rule" not in e.value.to_json()


def test_codec_errors_inside_a_secret_and_when_encoding() -> None:
    """Spec §13.4, §15: inside a `Secret` every error is `invalid-secret` at the secret; a host value a codec
    can't encode is `cannot-encode` at the codec's type's place."""
    s = compile_schema(_MONEY + "\ntype T = { key: Secret Currency }").with_codec(THREE_LETTERS)
    with pytest.raises(HausDecodeError) as e:
        s.decode("T", "{ key: EURO }")
    assert (e.value.code, e.value.path) == ("invalid-secret", ("key",)) and "EURO" not in str(e.value)
    with pytest.raises(HausEncodeError) as f:
        s.encode("Money", Tagged("Money", ("1", "EURO")))
    assert (f.value.code, f.value.path) == ("cannot-encode", (1,))


def test_codecs_for_the_prelude_and_std_apply_inside_every_type() -> None:
    """Spec §13.4: a codec for `prelude#Decimal` applies to every `Decimal`, an official package's included."""
    s = haus.compile(
        "import @haus-fmt/money (Money)\nimport std/time (Instant)\ntype Paid = { at: Instant, total: Money }"
    ).with_codec(decimal_as_decimal, instant_as_datetime)
    paid = s.decode("Paid", '{ at: Instant("2026-11-13T10:00:00Z"), total: Money(19.90, EUR) }')
    assert paid["at"] == dt.datetime(2026, 11, 13, 10, tzinfo=dt.UTC)
    assert paid["total"] == Tagged("Money", (Decimal("19.90"), Unknown(Variant("EUR"))))
