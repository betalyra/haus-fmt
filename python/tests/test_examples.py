"""The examples in python/examples run and print what the other bindings' examples print (the messages of
errors are each binding's own: spec §17 fixes codes, not messages)."""

from __future__ import annotations

import runpy
import tomllib
from pathlib import Path

import pytest

import haus

EXAMPLES = Path(__file__).resolve().parents[1] / "examples"


def run(name: str, capsys: pytest.CaptureFixture[str]) -> list[str]:
    runpy.run_path(str(EXAMPLES / f"{name}.py"), run_name="__main__")
    return capsys.readouterr().out.splitlines()


def test_the_version_is_the_packages() -> None:
    project = tomllib.loads((EXAMPLES.parent / "pyproject.toml").read_text("utf-8"))["project"]
    assert haus.__version__ == project["version"]


def test_quickstart(capsys: pytest.CaptureFixture[str]) -> None:
    assert run("quickstart", capsys) == [
        "thread by ada: 15 levels, 30 likes",
        'Comment { author: "me", at: Instant("2026-11-16T09:00:00Z"), text: "+1", likes: 1, replies: [] }',
        'error: expected Int, found string "lots" at $.likes',
    ]


def test_order(capsys: pytest.CaptureFixture[str]) -> None:
    out = run("order", capsys)
    assert out[:5] == [
        "plain:  usr_ada pays 44.40 EUR",
        "typed:  usr_ada pays 4440 cents, deliver to [lng, lat] [-9.1393, 38.7223]",
        "placed: 2026-11-09, a Monday",
        "status: shipped, tracking DE-4711",
        '{ id: 7, customer: UserId("usr_ada"), placed: Date("2026-11-09"), total: Money(44.40, EUR),'
        ' deliverTo: LatLng(38.7223, -9.1393), status: Shipped { tracking: "DE-4711" } }',
    ]
    # The packages' rules are always checked (packages.md §6): rejected without codecs too.
    assert out[5].startswith("Eur without codecs: $.total[1]: type @haus-fmt/money@1#Currency: ")
    assert out[5].endswith("[rule-rejected]")
    assert out[6].startswith("44.405 with codecs: $.total: type @haus-fmt/money@1#Money: ")
    assert out[6].endswith("44.405 has more than 2 decimal places [codec-rejected]")
