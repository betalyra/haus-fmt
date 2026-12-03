"""Recursion without the call stack.

The rule language reads text nested 2000 levels deep and more (rules.md §7.7), deeper than
Python's default recursion limit. Every recursive pass over its syntax is written as a generator
that `yield`s the generator of each sub-call and gets its result back; `run` drives them with a
stack of its own, so the depth of the text costs heap, not frames.

    >>> def depth(n: int) -> Step[int]:
    ...     return 0 if n == 0 else 1 + (yield depth(n - 1))
    >>> run(depth(100_000))
    100000
"""

from __future__ import annotations

from collections.abc import Generator
from typing import Any, TypeAlias, TypeVar, cast

T = TypeVar("T")

Step: TypeAlias = Generator[Any, Any, T]
"""A recursive computation: it yields the `Step` of each sub-call and returns its result."""


def run(step: Step[T]) -> T:
    """The result of `step`, with every sub-call it yields run on a stack of generators."""
    stack: list[Step[Any]] = [step]
    value: Any = None
    while True:
        try:
            sub = stack[-1].send(value)
        except StopIteration as stop:
            stack.pop()
            if not stack:
                return cast("T", stop.value)
            value = stop.value
        else:
            stack.append(sub)
            value = None


def done(value: T) -> Step[T]:
    """A step that returns `value` at once: for passes whose leaves need no recursion."""
    return value
    yield  # pragma: no cover
