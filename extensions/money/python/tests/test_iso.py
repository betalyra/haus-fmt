"""The compatibility package haus_money: the rule iso is built into `haus`, its codec gives a currency's tag.
The rule's vectors run in `python/tests/test_rule_vectors.py`."""

from __future__ import annotations

import haus
import pytest
from haus.schema import HausDecodeError, HausEncodeError, Tagged

import haus_money

ORDER = haus.compile("import @haus-fmt/money (Money)\ntype Order = { total: Money, refunds: Array Money }").with_codec(
    *haus_money.iso
)["Order"]


def test_the_package_is_the_one_built_in() -> None:
    assert haus_money.package.name == "@haus-fmt/money"
    assert haus_money.package.manifest == (haus_money.PACKAGE / "package.haus").read_text("utf-8")
    assert haus_money.package.schema == (haus_money.PACKAGE / "schema.haus").read_text("utf-8")
    given = haus.read_sources(haus_money.PACKAGE / "schema.haus", packages=[haus_money.PACKAGE])
    assert haus.compile(given)["Money"].id == haus_money.MONEY  # the same files: one package


def test_the_currency_is_its_tag() -> None:
    assert ORDER.parse("{ total: Money(19.90, EUR), refunds: [] }") == {
        "total": Tagged("Money", ("19.90", "EUR")),
        "refunds": (),
    }


@pytest.mark.parametrize("amount", ["19.90", "-3", "0.00005", "1.5e3", "15e2", "-0", "-0.00"])
def test_the_amount_is_kept_exactly(amount: str) -> None:
    text = f"{{ total: Money({amount}, EUR), refunds: [] }}"
    assert ORDER.canonical(ORDER.parse(text)) == f"{{refunds:[],total:Money({amount},EUR)}}"


def test_the_rule_applies_inside_imported_types() -> None:
    with pytest.raises(HausDecodeError, match="Usd is not a currency of the iso rule") as e:
        ORDER.parse("{ total: Money(1, EUR), refunds: [Money(1, Usd)] }")
    assert (e.value.code, e.value.path) == ("rule-rejected", ("refunds", 0, 1))
    assert (e.value.type, e.value.rule) == (haus_money.CURRENCY, "iso")


@pytest.mark.parametrize("currency", ["Eur", "EURO", "EU", "E1R", "EUR(1)", "EUR { x: 1 }", "E_R"])
def test_it_rejects_other_shapes(currency: str) -> None:
    with pytest.raises(HausDecodeError):
        ORDER.parse(f"{{ total: Money(1, {currency}), refunds: [] }}")


def test_it_checks_what_it_encodes() -> None:
    with pytest.raises(HausEncodeError):
        ORDER.encode({"total": Tagged("Money", ("1", "eur")), "refunds": ()})
    with pytest.raises(HausEncodeError):
        ORDER.encode({"total": Tagged("Money", ("1", 978)), "refunds": ()})


def test_json_goes_through_the_codec() -> None:
    order = ORDER.parse("{ total: Money(19.90, EUR), refunds: [] }")
    assert ORDER.from_json(ORDER.to_json(order)) == order


def test_the_rule_is_haus_own() -> None:
    assert haus_money.currency_rule is haus.schema.currency_rule
    assert haus_money.is_currency("EUR") and not haus_money.is_currency("Eur")
