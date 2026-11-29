"""The compatibility package haus_uuid: its codecs, with the rule rfc9562 built into `haus`, on its edge cases.
The rule's vectors run in `python/tests/test_rule_vectors.py`."""

from __future__ import annotations

import uuid
from typing import Any

import haus
import pytest
from haus import Codec
from haus.schema import HausDecodeError, HausEncodeError, Tagged

import haus_uuid

BASE = haus.compile(haus.Sources.make("import @haus-fmt/uuid (Uuid)").with_package(haus_uuid.package.shape_only()))
"""The schema alone, the rule off: to write texts the rule rejects."""

ID = "0190c7a8-5b6e-7d3f-9a41-6c2e8f1b0d57"
USER = "import @haus-fmt/uuid (Uuid)\ntype User = { id: Uuid, friends: Array Uuid }"
TEXT = f'{{ id: Uuid("{ID}"), friends: [Uuid("00000000-0000-0000-0000-000000000000")] }}'
REJECTED = [
    ID.upper(),
    f"{{{ID}}}",
    f"urn:uuid:{ID}",
    ID.replace("-", ""),
    ID[1:],
    ID + "0",
    " " + ID,
    ID + "\n",
    ID[:35] + "\N{ARABIC-INDIC DIGIT SEVEN}",  # a digit that isn't ASCII
    "",
    "0190c7a-85b6e-7d3f-9a41-6c2e8f1b0d57",
    ID.replace("-", "0", 1),
    ID.replace("d", "g"),
]


CANONICAL = f'{{friends:[Uuid("00000000-0000-0000-0000-000000000000")],id:Uuid("{ID}")}}'


def _uuid_text(text: str) -> str:
    """`Uuid("…")` with the text quoted, as haus writes it."""
    return BASE["Uuid"].canonical(Tagged("Uuid", (text,)))


def test_the_text_as_a_str() -> None:
    user = haus.compile(USER).with_codec(*haus_uuid.rfc9562)["User"]
    assert user.parse(TEXT) == {"id": ID, "friends": ("00000000-0000-0000-0000-000000000000",)}
    assert user.canonical(user.parse(TEXT)) == CANONICAL


def test_the_text_as_a_uuid() -> None:
    user = haus.compile(USER).with_codec(*haus_uuid.rfc9562_as_uuid)["User"]
    v = user.parse(TEXT)
    assert v == {"id": uuid.UUID(ID), "friends": (uuid.UUID(int=0),)}
    assert user.canonical(v) == CANONICAL
    assert user.canonical({"id": uuid.UUID(int=2**128 - 1), "friends": ()}) == (
        '{friends:[],id:Uuid("ffffffff-ffff-ffff-ffff-ffffffffffff")}'
    )


@pytest.mark.parametrize("codecs", [haus_uuid.rfc9562, haus_uuid.rfc9562_as_uuid], ids=["str", "uuid.UUID"])
@pytest.mark.parametrize("text", REJECTED)
def test_every_other_spelling_is_rejected(text: str, codecs: tuple[Codec[Any], ...]) -> None:
    assert not haus_uuid.is_uuid(text)
    user = haus.compile(USER).with_codec(*codecs)["User"]
    with pytest.raises(HausDecodeError) as e:
        user.parse(f"{{ id: {_uuid_text(text)}, friends: [] }}")
    assert e.value.code == "rule-rejected"


def test_no_version_is_checked() -> None:
    for version in "0123456789abcdef":
        assert haus_uuid.is_uuid(f"0190c7a8-5b6e-{version}d3f-{version}a41-6c2e8f1b0d57")


def test_it_applies_inside_imported_types() -> None:
    user = haus.compile(USER).with_codec(*haus_uuid.rfc9562)["User"]
    with pytest.raises(HausDecodeError) as e:
        user.parse(f'{{ id: Uuid("{ID}"), friends: [Uuid("{ID.upper()}")] }}')
    assert (e.value.code, e.value.path) == ("rule-rejected", ("friends", 0))


def test_it_checks_what_it_encodes() -> None:
    user = haus.compile(USER).with_codec(*haus_uuid.rfc9562)["User"]
    with pytest.raises(HausEncodeError):
        user.encode({"id": ID.upper(), "friends": ()})
    as_uuid = haus.compile(USER).with_codec(*haus_uuid.rfc9562_as_uuid)["User"]
    with pytest.raises(HausEncodeError):
        as_uuid.encode({"id": ID, "friends": ()})


def test_json_goes_through_the_codec() -> None:
    user = haus.compile(USER).with_codec(*haus_uuid.rfc9562_as_uuid)["User"]
    v = user.parse(TEXT)
    assert user.from_json(user.to_json(v)) == v
