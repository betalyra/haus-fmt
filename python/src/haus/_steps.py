"""Recursion of any depth without Python's call stack.

The recursion limit belongs to the application: it holds for the whole process, so a library can't raise it, and a
caller may have used most of it. So code that recurses over nested data runs a few levels as plain calls and leaves
the rest for `run`: where it stops, it returns a `Later`, a generator that `run` drives on a stack of its own.

- A function returns its result, or a `Later` of it. `call_later(f, ...)` is the call `f(...)`, made by `run`.
- A generator `yield`s a `Later` to get its result back, or its error at the `yield`, as from a call. What it
  returns is its result, or a `Later` whose result is its own.

    >>> def nested(n: int) -> Step[int]:
    ...     return 0 if n == 0 else 1 + (yield Later(nested(n - 1)))
    >>> run(Later(nested(100_000)))
    100000

The rule language's own `_rulelang/_trampoline.py` is the same idea with every call left for later.
"""

from __future__ import annotations

from collections.abc import Callable, Generator
from typing import Any, ParamSpec, TypeAlias, TypeVar

T = TypeVar("T")
R = TypeVar("R")
P = ParamSpec("P")

Step: TypeAlias = "Generator[Later, Any, T | Later]"
"""A computation of a `T` in progress: see the module's documentation."""


class Later:
    """A result not computed yet. A class of its own, so that it is never taken for a result."""

    __slots__ = ("step",)

    def __init__(self, step: Step[Any]) -> None:
        self.step = step


def call_later(f: Callable[P, object], *args: P.args, **kwargs: P.kwargs) -> Later:
    """`f(...)`, called by `run`, from its few frames."""

    def step() -> Step[object]:
        return f(*args, **kwargs)
        yield  # pragma: no cover

    return Later(step())


def then(x: T | Later, f: Callable[[T], R | Later]) -> R | Later:
    """`f(x)`, now or once `x` is there."""
    if type(x) is not Later:
        return f(x)  # type: ignore[arg-type]

    def step() -> Step[R]:
        return f((yield x))

    return Later(step())


def run(x: object) -> Any:
    """The result of `x`: every `Later` in it, computed one at a time from here."""
    if type(x) is not Later:
        return x
    step = x.step
    waiting: list[Step[Any]] = []
    value: Any = None
    error: BaseException | None = None
    try:
        while True:
            # An error is thrown into the generator that waits for the result outside the `except` that caught it, so
            # that an error raised in its place doesn't carry it as its context (a `Secret` hides the errors inside).
            try:
                wanted = step.send(value) if error is None else step.throw(error)
            except StopIteration as stop:
                value, error = stop.value, None
                if type(value) is Later:
                    step, value = value.step, None
                    continue
            except BaseException as e:
                value, error = None, e
            else:
                waiting.append(step)
                step, value, error = wanted.step, None, None
                continue
            if not waiting:
                break
            step = waiting.pop()
        if error is not None:
            raise error
        return value
    finally:
        del error  # it holds this frame, by its traceback
