"""The depth limit when schema-based JSON is read is that of the haus value (spec §7.3, §16 "Limits"), whatever
brackets JSON writes for it."""

import pytest

import haus
from haus import Limits
from haus.schema import HausDecodeError, HausEncodeError, compile_schema, format_path

SCHEMA = compile_schema("""
import std/time (Date)
import std/uuid (Uuid)

type Node = {
  record?: Node,
  maybe?: Maybe Node,
  twice?: Maybe (Maybe Node),
  array?: Array Node,
  map?: Map Node,
  variant?: Shape,
  result?: Result Int32 Node,
  any?: Any,
  maybeAny?: Maybe Any,
  maybeMap?: Maybe (Map Int32),
  maybeDate?: Maybe Date,
  date?: Date,
  uuid?: Uuid,
  secret?: Secret Node,
  maybeSecret?: Maybe (Secret Node),
}

type Shape = < Fields { node?: Node } | Named Node | One (Array Node) | Two Int32 Node | Unit >
type Hidden = { key: Secret (Array Odd) }
type Odd = < Odd { _tag: Int32 } >
""")
NODE = SCHEMA["Node"]

MEMBERS = [
    ('"maybe":null', 1),
    ('"twice":{"_tag":"None"}', 1),
    ('"variant":{"_tag":"Unit"}', 1),
    ('"any":{"_tag":"T"}', 1),
    ('"ignored":[[]]', 1),
    ('"record":{}', 2),
    ('"maybe":{}', 2),
    ('"twice":{"_tag":"Some","value":null}', 2),
    ('"twice":{"_tag":"Some","value":{}}', 3),
    ('"array":[]', 2),
    ('"array":[{}]', 3),
    ('"map":{}', 2),
    ('"map":{"k":{}}', 3),
    ('"variant":{"_tag":"Fields"}', 2),
    ('"variant":{"_tag":"Fields","node":{}}', 3),
    ('"variant":{"_tag":"Named"}', 2),
    ('"variant":{"_tag":"Named","maybe":{}}', 3),
    ('"variant":{"_tag":"One","value":[]}', 3),
    ('"variant":{"_tag":"Two","values":[1,{}]}', 3),
    ('"variant":{"_tag":"New","a":1}', 2),
    ('"variant":{"_tag":"New","a":[]}', 3),
    ('"variant":{"_tag":"New","_args":["x"]}', 2),
    ('"variant":{"_tag":"New","_args":[{"_rec":{}}]}', 2),
    ('"variant":{"_tag":"New","_args":[[]]}', 3),
    ('"result":{"_tag":"Err","value":1}', 2),
    ('"result":{"_tag":"Ok","value":{}}', 2),
    ('"any":[]', 2),
    ('"any":{"_rec":{}}', 2),
    ('"any":{"_tag":"T","_args":["x"]}', 2),
    ('"any":{"_tag":"T","_args":[{"_rec":{}}]}', 2),
    ('"any":[[]]', 3),
    ('"maybeAny":{"_rec":{}}', 2),
    ('"maybeAny":[]', 3),
    ('"maybeMap":{"k":1}', 2),
    ('"date":"2026-01-01"', 2),
    ('"maybeDate":"2026-01-01"', 3),
    ('"uuid":"01890a5d-ac96-774b-bcce-b302099a8057"', 2),
    ('"secret":{}', 2),
    ('"maybeSecret":{}', 2),
    ('"maybeSecret":{"array":[]}', 3),
]
"""Members of a `Node`, and the levels of the haus value of the node with it."""


def within(member: str, n: int) -> str:
    return '{"maybe":' * n + "{" + member + "}" + "}" * n


@pytest.mark.parametrize(("member", "levels"), MEMBERS)
def test_json_is_read_to_the_depth_of_its_haus_value(member: str, levels: int) -> None:
    for depth in range(1, 9):
        limits = Limits(max_depth=depth)
        if depth >= levels:
            node = NODE.from_json(within(member, depth - levels), limits=limits)
            # What is read can be written with the same limits, and no lower ones.
            value = NODE.encode(node, limits=limits, reveal_secrets=True)
            NODE.to_json(node, limits=limits, reveal_secrets=True)
            assert haus.parse(haus.stringify(value), limits=limits) == value
            if depth == levels and depth > 1:
                for write in (NODE.encode, NODE.to_json):
                    with pytest.raises(HausEncodeError):
                        write(node, limits=Limits(max_depth=depth - 1), reveal_secrets=True)
        with pytest.raises(HausDecodeError) as e:
            NODE.from_json(within(member, max(depth + 1 - levels, 0)), limits=limits)
        assert e.value.code == "nesting-too-deep" or ("ecret" in member and e.value.code == "invalid-secret")


@pytest.mark.parametrize(
    ("text", "depth", "code", "place"),
    [
        ('{"secret":{}}', 1, "invalid-secret", "$.secret"),
        ('{"maybeSecret":{}}', 1, "nesting-too-deep", "$.maybeSecret"),
        ('{"maybeSecret":{"array":[]}}', 2, "invalid-secret", "$.maybeSecret"),
    ],
)
def test_a_level_too_deep_in_a_secret_is_the_secrets_error(text: str, depth: int, code: str, place: str) -> None:
    with pytest.raises(HausDecodeError) as e:
        NODE.from_json(text, limits=Limits(max_depth=depth))
    assert (e.value.code, format_path(e.value.path)) == (code, place)


def test_a_secret_without_a_json_form_is_the_secrets_error() -> None:
    hidden = SCHEMA["Hidden"]
    value = hidden.decode(haus.parse("{ key: [Odd { _tag: 1 }] }"))
    with pytest.raises(HausEncodeError) as e:
        hidden.to_json(value, reveal_secrets=True)
    assert (e.value.code, format_path(e.value.path)) == ("invalid-secret", "$.key")
    assert "_tag" not in str(e.value) and e.value.__cause__ is None
