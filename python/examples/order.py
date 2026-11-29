"""The same order, decoded with the schema's own types and with the app's codecs. The same steps as
rust/examples/order and go/examples/order, on the same files. Run: `uv run python examples/order.py` (in python/).
"""

from __future__ import annotations

import datetime as dt
from dataclasses import dataclass
from decimal import Decimal
from pathlib import Path
from typing import Any

import haus
from haus import Codec, Variant
from haus.schema import HausDecodeError, Tagged, Unknown, date_as_date, format_path

EXAMPLES = Path(__file__).resolve().parents[2] / "examples"
MONEY = "@haus-fmt/money@1#Money"
LAT_LNG = "@haus-fmt/geo@1#LatLng"


@dataclass(frozen=True, slots=True)
class Amount:
    cents: int
    currency: str


@dataclass(frozen=True, slots=True)
class Pending:
    pass


@dataclass(frozen=True, slots=True)
class Shipped:
    tracking: str


@dataclass(frozen=True, slots=True)
class Cancelled:
    pass


Status = Pending | Shipped | Cancelled


@dataclass(frozen=True, slots=True)
class Order:
    """The app's type for the schema's Root, with the codecs' types."""

    id: int
    customer: str
    placed: dt.date
    total: Amount
    deliver_to: tuple[float, float]  # (lng, lat)
    status: Status


def _cents(money: Tagged) -> Amount:
    """`Money(44.40, EUR)` as cents: the rule iso has checked the currency before this codec runs."""
    amount, currency = money.payload if isinstance(money.payload, tuple) else ("", None)
    exact = Decimal(str(amount))
    exponent = exact.as_tuple().exponent
    if not isinstance(exponent, int) or exponent < -2:
        raise ValueError(f"{amount} has more than 2 decimal places")
    assert isinstance(currency, Unknown)
    return Amount(int(exact.scaleb(2)), currency.tag)


def _money(a: Amount) -> Tagged:
    return Tagged("Money", (str(Decimal(a.cents).scaleb(-2)), Unknown(Variant(a.currency))))


cents = Codec(MONEY, _cents, _money)
geo_json = Codec(LAT_LNG, lambda p: (p.payload[1], p.payload[0]), lambda lng_lat: Tagged("LatLng", lng_lat[::-1]))


def _status(s: Tagged) -> Status:
    match s:
        case Tagged("Shipped", {"tracking": str(tracking)}):
            return Shipped(tracking)
        case Tagged("Pending"):
            return Pending()
        case _:
            return Cancelled()


def _order(r: dict[str, Any]) -> Order:
    """The codec for Root: it gets the value the schema decoded, after the packages' rules and the other codecs
    (its fields are their host values)."""
    customer = r["customer"].payload[0]
    return Order(r["id"], customer, r["placed"], r["total"], r["deliverTo"], _status(r["status"]))


def _root(o: Order) -> dict[str, object]:
    match o.status:
        case Shipped(tracking):
            status = Tagged("Shipped", {"tracking": tracking})
        case Pending():
            status = Tagged("Pending")
        case Cancelled():
            status = Tagged("Cancelled")
    return {
        "id": o.id,
        "customer": Tagged("UserId", (o.customer,)),
        "placed": o.placed,
        "total": o.total,
        "deliverTo": o.deliver_to,
        "status": status,
    }


def main() -> None:
    # The schema imports the official packages @haus-fmt/money and @haus-fmt/geo, which are built in, with their
    # rules: nothing gives them to the compile. Reading the files is a step of its own; compiling reads none.
    sources = haus.read_sources(EXAMPLES / "order.schema.haus")
    plain = haus.compile(sources)
    typed = plain.with_codec(cents, geo_json, date_as_date, Codec(plain["Root"].id, _order, _root))
    text = (EXAMPLES / "order.haus").read_text("utf-8")

    # Without codecs: Money is Money(Decimal, Currency), the Decimal as its exact text.
    p = plain.decode("Root", text)
    amount, currency = p["total"].payload
    print(f"plain:  {p['customer'].payload[0]} pays {amount} {currency.tag}")

    # With codecs: an Order, whose fields have the codecs' types.
    order: Order = typed.decode("Root", text)
    lng, lat = order.deliver_to
    print(f"typed:  {order.customer} pays {order.total.cents} cents, deliver to [lng, lat] [{lng}, {lat}]")
    print(f"placed: {order.placed.isoformat()}, a {order.placed.strftime('%A')}")

    # Variants are classes: match on them.
    match order.status:
        case Shipped(tracking):
            print(f"status: shipped, tracking {tracking}")
        case Pending() | Cancelled():
            print("status: not on its way")

    # Encoding with the same codecs gives back the same haus text.
    print(haus.stringify(typed.encode("Root", order), style="compact"))

    # The packages' rules are on by default: Eur is a valid tag, but not ISO-shaped, with codecs or without.
    # Codecs add rules of their own.
    for label, schema, changed in (
        ("Eur without codecs", plain, text.replace("EUR", "Eur", 1)),
        ("44.405 with codecs", typed, text.replace("44.40", "44.405", 1)),
    ):
        try:
            schema.decode("Root", changed)
        except HausDecodeError as e:
            rule = f", rule {e.rule}" if e.rule else ""
            print(f"{label}: {format_path(e.path)}: type {e.type}{rule}: {e.reason} [{e.code}]")


if __name__ == "__main__":
    main()
