"""The quickstart: data checked by its schema, decoding, encoding and errors. The same steps as
rust/examples/quickstart and go/examples/quickstart, on the same files.
Run: `uv run python examples/quickstart.py` (in python/).
"""

from __future__ import annotations

from dataclasses import replace
from pathlib import Path
from typing import Any

import haus
from haus.schema import HausDecodeError, Tagged

EXAMPLES = Path(__file__).resolve().parents[2] / "examples"
REPLY = 'Comment { author: "me", at: Instant("2026-11-16T09:00:00Z"), text: "+1", likes: 0, replies: [] }'


def fields(comment: Tagged) -> dict[str, Any]:
    """The record of a `Comment { … }`, which the schema checked."""
    assert isinstance(comment.payload, dict)
    return comment.payload


def likes(comment: Tagged) -> int:
    f = fields(comment)
    return int(f["likes"]) + sum(likes(r) for r in f["replies"])


def depth(comment: Tagged) -> int:
    return 1 + max((depth(r) for r in fields(comment)["replies"]), default=0)


def main() -> None:
    # Read the schema file and what it imports, then compile it (the compile reads nothing).
    schema = haus.compile(haus.read_sources(EXAMPLES / "thread.schema.haus"))

    # 1. The thread, checked with its schema: Root is a Comment, whose replies are Comments.
    thread: Tagged = schema.decode("Root", (EXAMPLES / "thread.haus").read_text("utf-8"))
    print(f"thread by {fields(thread)['author']}: {depth(thread)} levels, {likes(thread)} likes")

    # 2. Decode haus text with the schema, change it, encode it back. Decoded values are frozen: a new one is
    # built from the parts.
    reply: Tagged = schema.decode("Comment", REPLY)
    liked = replace(reply, payload={**fields(reply), "likes": fields(reply)["likes"] + 1})
    print(haus.stringify(schema.encode("Comment", liked), style="compact"))

    # 3. A value that doesn't match the schema is an error that says where.
    try:
        schema.decode("Comment", REPLY.replace("likes: 0", 'likes: "lots"'))
    except HausDecodeError as e:
        print(f"error: {e}")


if __name__ == "__main__":
    main()
