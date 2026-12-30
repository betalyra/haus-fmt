# mypy: disable-error-code="no-any-return"
# (A trampolined step gets its sub-steps' results as Any: `_trampoline`.)
"""Expressions of the rule language (rules.md §6, §7.2, §9.4): their kinds, and the programs they compile to.

A function is never written out in place of its calls: its parameters take their kinds at its first call, where its
body is checked for kinds once (§6.4), and `Operations` compiles each distinct call once. Every pass recurses through
`_trampoline`.
"""

from __future__ import annotations

import operator
from collections.abc import Callable, Iterable, Mapping, Sequence
from dataclasses import dataclass
from decimal import Decimal
from functools import partial
from math import ceil, log2
from typing import Any, Literal, Never, TypeAlias, cast

from .._scan import quote_for_message as quote
from ._syntax import (
    Call,
    Chain,
    Cmp,
    Default,
    Expr,
    If,
    InRange,
    InSet,
    Logic,
    Name,
    Neg,
    NegLit,
    Not,
    Num,
    Paren,
    Str,
)
from ._trampoline import Step, run

INT64_MIN = -(2**63)
INT64_MAX = 2**63 - 1
LEN_MAX = 16_777_216
"""The default text limit of core §7: the interval of `len(x)` is 0..LEN_MAX (§6.5)."""

Interval: TypeAlias = tuple[int, int]

INTEGER_TYPES: Mapping[str, Interval] = {
    "Int8": (-(2**7), 2**7 - 1),
    "Int16": (-(2**15), 2**15 - 1),
    "Int32": (-(2**31), 2**31 - 1),
    "Int64": (INT64_MIN, INT64_MAX),
    "UInt8": (0, 2**8 - 1),
    "UInt16": (0, 2**16 - 1),
    "UInt32": (0, 2**32 - 1),
}
"""Binder names of these types are integers, with the type's range (§6.1, §6.5)."""
COMPARED_ONLY = frozenset(("Int", "UInt64", "Decimal", "Float32", "Float64"))
"""Binder names of these types are compared only (§6.6)."""
FLOAT_LIMITS: Mapping[str, int] = {"Float64": 2**53, "Float32": 2**24}

Kind: TypeAlias = str
"""`int`, `text`, `bytes`, `collection`, `fraction`, `cond`, or `num:<Type>` for a compared-only number of a type."""
INT, TEXT, BYTES, COLLECTION, FRACTION, COND = "int", "text", "bytes", "collection", "fraction", "cond"


def binder_kind(type_name: str) -> Kind | None:
    """The kind of a binder name for an argument of this prelude type, or None (it can only be skipped)."""
    if type_name in INTEGER_TYPES:
        return INT
    if type_name in COMPARED_ONLY:
        return f"num:{type_name}"
    return {"String": TEXT, "Bytes": BYTES, "Array": COLLECTION, "Map": COLLECTION}.get(type_name)


def describe(kind: Kind) -> str:
    if kind.startswith("num:"):
        return f"a {kind[4:]} (compared only)"
    return {
        INT: "an integer",
        TEXT: "a text",
        BYTES: "bytes",
        COLLECTION: "an array or a map",
        FRACTION: "a number with a fraction (compared with a Decimal only)",
        COND: "a condition",
    }[kind]


@dataclass(frozen=True, slots=True)
class Var:
    """A name in scope: a binder name, a capture, or a function's parameter (its argument's kind)."""

    kind: Kind
    capture: bool = False
    absent: bool = False
    """A capture that may be absent (§5.4): used only in `has` and `??`."""


@dataclass(slots=True, eq=False)
class Function:
    """A `fn` definition, checked where it is defined; its kinds are fixed at its first call (§6.4)."""

    name: str
    params: tuple[str, ...]
    body: Expr
    pos: int
    nodes: int
    """The nodes of its body, as written (§7.2)."""
    used: bool = False
    param_kinds: tuple[Kind, ...] | None = None
    kind: Kind | None = None


def _literal(e: Expr) -> bool:
    """A number literal, possibly negated: `3`, `-3` (not `(3)`, §6.2)."""
    return isinstance(e, Num | NegLit)


def _whole(e: Expr) -> bool:
    return isinstance(e, Num | NegLit) and not e.fraction


def nodes(e: Expr) -> int:
    """The nodes of an expression, as it is written (§7.2)."""
    total = 0
    stack = [e]
    while stack:
        x = stack.pop()
        match x:
            case Paren(inner):
                stack.append(inner)
                continue
            case Chain(rest=rest):
                total += len(rest)
            case Logic(items=items):
                total += len(items) - 1
            case InSet(items=items):
                total += 1 + len(items)
            case Call("has"):
                total += 1
                continue
            case _:
                total += 1
        stack.extend(children(x))
    return total


def names(e: Expr) -> set[str]:
    """The names written in `e` (not inside function bodies)."""
    out: set[str] = set()
    stack = [e]
    while stack:
        x = stack.pop()
        if isinstance(x, Name):
            out.add(x.name)
        stack.extend(children(x))
    return out


# ── definition-time checks of a function body (§6.4) ──────────


def check_body(fn: Function, functions: Mapping[str, Function], invalid: Callable[[str, int], Never]) -> None:
    """What §6.4 lets a body hold: its parameters, `len`, earlier functions with their arity, `*`, `div` and `mod`
    with their literals, and no `has` or `??`. Kinds are checked at each call."""
    params = set(fn.params)

    def walk(e: Expr) -> Step[None]:
        match e:
            case Name(name, pos):
                if name not in params:
                    invalid(
                        f"{quote(name)} is not a parameter of {quote(fn.name)}:"
                        " a function's body sees only its parameters",
                        pos,
                    )
            case Default(pos=pos):
                invalid("?? applies to captures only, never in a function's body", pos)
            case Call("has", _, pos):
                invalid("has applies to captures only, never in a function's body", pos)
            case Call(name, args, pos):
                if name != "len":
                    callee = functions.get(name)
                    if callee is None:
                        invalid(
                            f"{quote(name)} is not a function defined before {quote(fn.name)}",
                            pos,
                        )
                    callee.used = True
                for a in args:
                    yield walk(a)
                arity(e, functions, invalid)
            case Chain():
                literals(e, invalid)
                yield walk(e.first)
                for _, x in e.rest:
                    yield walk(x)
            case _:
                for x in children(e):
                    yield walk(x)

    run(walk(fn.body))


def children(e: Expr) -> tuple[Expr, ...]:
    match e:
        case Paren(inner) | Neg(inner) | Not(inner):
            return (inner,)
        case Call(args=args):
            return args
        case Chain(first, rest):
            return (first, *(x for _, x in rest))
        case Cmp(_, left, right):
            return (left, right)
        case InRange(x, lo, hi):
            return (x, lo, hi)
        case InSet(x=x):
            return (x,)
        case Logic(items=items):
            return items
        case If(c, a, b):
            return (c, a, b)
        case _:
            return ()


def arity(e: Call, functions: Mapping[str, Function], invalid: Callable[[str, int], Never]) -> None:
    want = 1 if e.name in ("len", "has") else len(functions[e.name].params)
    if len(e.args) != want:
        invalid(f"{quote(e.name)} takes {want} argument{'' if want == 1 else 's'}, not {len(e.args)}", e.pos)


def literals(e: Chain, invalid: Callable[[str, int], Never]) -> None:
    """`a * b` has a number literal as one operand; `a div k` and `a mod k` a positive literal `k` (§6.2)."""
    for i, (op, x) in enumerate(e.rest):
        if op == "*":
            if not (_literal(x) or (i == 0 and _literal(e.first))):
                invalid("* needs a number literal as one of its operands (3 or -3; (3) is no literal)", x.pos)
        elif op in ("div", "mod") and not (isinstance(x, Num) and not x.fraction and x.value > 0):
            invalid(f"{op} takes a positive number literal on its right", x.pos)


# ── kinds (§6.1, §6.2) ─────────────────────────────────────────


class Kinds:
    """Checks the kinds of expressions in a scope; `rule-invalid` at the first error, in source order."""

    def __init__(
        self, functions: Mapping[str, Function], invalid: Callable[[str, int], Never], step: Callable[[int], object]
    ) -> None:
        self.functions = functions
        self.invalid = invalid
        self.step = step
        """Counts the work (core §14, "A meter for loading")."""

    def check_cond(self, e: Expr, env: Mapping[str, Var]) -> None:
        k = self.kind_of(e, env)
        if k != COND:
            self.invalid(f"a condition is needed here, and this is {describe(k)}", e.pos)

    def kind_of(self, e: Expr, env: Mapping[str, Var]) -> Kind:
        self.step(nodes(e))
        return run(self.kind(e, env))

    def capture(self, name: str, pos: int, env: Mapping[str, Var], what: str) -> Var:
        v = env.get(name)
        if v is None or not v.capture:
            self.invalid(f"{what} applies to a capture, and {quote(name)} is none", pos)
        return v

    def kind(self, e: Expr, env: Mapping[str, Var]) -> Step[Kind]:
        bad = self.invalid
        match e:
            case Num() | NegLit():
                return FRACTION if e.fraction else INT
            case Str():
                return TEXT
            case Name(name, pos):
                v = env.get(name)
                if v is None:
                    bad(f"{quote(name)} is not defined here (names are defined before their use)", pos)
                if v.absent:
                    bad(
                        f"the capture {quote(name)} may be absent:"
                        f" use it as has({quote(name)}) or {quote(name)} ?? default",
                        pos,
                    )
                return v.kind
            case Paren(inner):
                return (yield self.kind(inner, env))
            case Neg(inner, pos):
                if (k := (yield self.kind(inner, env))) != INT:
                    bad(f"unary minus takes an integer, not {describe(k)}", pos)
                return INT
            case Not(inner, pos):
                if (k := (yield self.kind(inner, env))) != COND:
                    bad(f"not takes a condition, not {describe(k)}", pos)
                return COND
            case Default(name, d, pos):
                v = self.capture(name, pos, env, "??")
                if (INT if _whole(d) else TEXT if isinstance(d, Str) else None) != v.kind:
                    bad(
                        f"the default of {quote(name)} ?? is {'a number' if v.kind == INT else 'a string'} literal",
                        d.pos,
                    )
                return v.kind
            case Call("has", args, pos):
                if len(args) != 1:
                    bad(f"has takes 1 argument, not {len(args)}", pos)
                if not isinstance(arg := args[0], Name):
                    bad("has applies to a capture", args[0].pos)
                self.capture(arg.name, arg.pos, env, "has")
                return COND
            case Call("len", args, pos):
                if len(args) != 1:
                    bad(f"len takes 1 argument, not {len(args)}", pos)
                if (k := (yield self.kind(args[0], env))) not in (TEXT, BYTES, COLLECTION):
                    bad(f"len takes a text, bytes, an array or a map, not {describe(k)}", args[0].pos)
                return INT
            case Call(name, args, pos):
                fn = self.functions.get(name)
                if fn is None:
                    bad(f"{quote(name)} is not a function defined before its use", pos)
                fn.used = True
                arity(e, self.functions, bad)
                kinds: list[Kind] = []
                for a in args:
                    kinds.append((yield self.kind(a, env)))
                    if kinds[-1] == FRACTION:
                        bad(f"an argument is not {describe(FRACTION)}", a.pos)
                given = tuple(kinds)
                if fn.param_kinds is not None:
                    if given != fn.param_kinds:
                        expected = ", ".join(describe(k) for k in fn.param_kinds)
                        bad(f"{quote(name)} takes {expected}, the kinds of its first call (§6.4)", pos)
                    assert fn.kind is not None
                    return fn.kind
                fn.param_kinds = given
                self.step(fn.nodes)
                params = {p: Var(k) for p, k in zip(fn.params, given, strict=True)}
                result: Kind = yield self.kind(fn.body, params)
                fn.kind = result
                return result
            case Chain(first, rest):
                literals(e, bad)
                for x in (first, *(x for _, x in rest)):
                    if (k := (yield self.kind(x, env))) != INT:
                        bad(f"arithmetic takes integers, not {describe(k)}", x.pos)
                return INT
            case Cmp(op, left, right, pos):
                lk = yield self.kind(left, env)
                rk = yield self.kind(right, env)
                self.compared(op, left, lk, right, rk, pos)
                return COND
            case InRange(x, lo, hi, pos):
                xk = yield self.kind(x, env)
                if xk.startswith("num:"):
                    for end in (lo, hi):
                        if not _literal(end):
                            bad(f"the ends of a range on {describe(xk)} are number literals", end.pos)
                        self.number_literal(xk, end)
                    return COND
                if xk != INT:
                    bad(f"in a..b takes an integer or a compared-only number, not {describe(xk)}", pos)
                for end in (lo, hi):
                    if (k := (yield self.kind(end, env))) != INT:
                        bad(f"the ends of a range are integers, not {describe(k)}", end.pos)
                return COND
            case InSet(x, items, pos):
                xk = yield self.kind(x, env)
                if xk == TEXT:
                    if not all(isinstance(i, Str) for i in items):
                        bad("a set for a text holds string literals", pos)
                elif xk == INT or xk.startswith("num:"):
                    for i in items:
                        if not _literal(i):
                            bad("a set for a number holds number literals", i.pos)
                        self.number_literal(xk, i)
                else:
                    bad(f"in {{…}} takes an integer, a text or a compared-only number, not {describe(xk)}", pos)
                return COND
            case Logic(op, items):
                for x in items:
                    if (k := (yield self.kind(x, env))) != COND:
                        bad(f"{op} takes conditions, not {describe(k)}", x.pos)
                return COND
            case If(c, a, b, pos):
                if (k := (yield self.kind(c, env))) != COND:
                    bad(f"if takes a condition, not {describe(k)}", c.pos)
                ak = yield self.kind(a, env)
                bk = yield self.kind(b, env)
                if ak != bk or ak not in (INT, COND):
                    bad("the branches of if are two integers or two conditions", pos)
                return ak

    def number_literal(self, kind: Kind, e: Expr) -> None:
        """A number literal beside a number of the kind `kind` (§6.6): one with a fraction only beside a `Decimal`,
        and beside a float one that it holds exactly, at most 2^53 (Float64) or 2^24 (Float32)."""
        if not isinstance(e, Num | NegLit):
            return
        if e.fraction and kind != "num:Decimal":
            self.invalid(f"a number with a fraction is compared with a Decimal only, not with {describe(kind)}", e.pos)
        limit = FLOAT_LIMITS.get(kind[4:]) if kind.startswith("num:") else None
        if limit is not None and e.value > limit:
            self.invalid(f"a literal compared with a {kind[4:]} is at most {limit} in magnitude", e.pos)

    def compared(self, op: str, left: Expr, lk: Kind, right: Expr, rk: Kind, pos: int) -> None:
        if lk == rk and (lk in (INT, TEXT) or lk.startswith("num:")):
            if lk == TEXT and op not in ("==", "!="):
                self.invalid(f"texts compare only with == and !=, not {op}", pos)
            return
        if lk.startswith("num:") and _literal(right):
            self.number_literal(lk, right)
            return
        if rk.startswith("num:") and _literal(left):
            self.number_literal(rk, left)
            return
        self.invalid(f"{op} compares {describe(lk)} with {describe(rk)}", pos)


# ── programs (§7.2) ────────────────────────────────────────────

Reads: TypeAlias = Literal["argument", "capture", "number", "uint64"]
"""What an operand is read from, where an operation on it takes steps for each character (§7.5): a `String` itself, a
text capture, an `Int` or a `Decimal`, a `UInt64`."""


@dataclass(frozen=True, slots=True, eq=False)
class Input:
    """An argument or a capture that a program reads."""

    argument: int
    """The clause's argument it is, or is a capture of."""
    reads: Reads | None = None


_UNKNOWN = object()


@dataclass(slots=True, eq=False)
class Op:
    """An operand of a program: an input, a literal, or an operation on others. One object for the same operator on the
    same operands (§7.2)."""

    code: str
    args: tuple[Op, ...]
    extra: Any = None
    """The `Input`, a comparison's operator, a set's elements, the default of `??`."""
    interval: Interval | None = None
    """Of an integer (§6.5)."""
    source: Input | None = None
    """What its value is read from, character by character."""
    constant: Any = _UNKNOWN
    """Its value, if it depends on literals only: worked out once, when the schema is loaded."""

    @property
    def known(self) -> bool:
        return self.constant is not _UNKNOWN

    @property
    def operations(self) -> int:
        """What it counts of the operations for one value (§7.4)."""
        if self.code in ("input", "literal"):
            return 0
        return set_cost(len(self.extra[0])) if self.code == "set" else 1

    def steps(self) -> dict[int, int]:
        """The steps it takes for each character of an argument (§7.5), by the argument."""
        out: dict[int, int] = {}
        for x in self.args:
            if x.source is None:
                continue
            n = 0
            reads = x.source.reads
            if self.code == "set":
                n = set_cost(len(self.extra[0]))
            elif self.code == "len":
                n = 1 if reads == "argument" else 0
            elif self.code in ("compare", "range"):
                n = 0 if reads == "uint64" else 1
            if n:
                out[x.source.argument] = n
        return out


def _literal_value(e: Num | NegLit | Str) -> int | Decimal | str:
    if isinstance(e, NegLit):
        return e.value.copy_negate() if isinstance(e.value, Decimal) else -e.value
    return e.value


def set_cost(k: int) -> int:
    """The operations of a lookup in a set of `k` elements, and its steps for each character: 1 + ⌈log₂ k⌉."""
    return 1 + ceil(log2(k))


class Absent:
    """The value of a capture that took no part in the match."""

    __slots__ = ()

    def __repr__(self) -> str:
        return "ABSENT"


ABSENT = Absent()

_untyped = cast(Any, operator)
"""`operator`, for its functions without full types."""
_COMPARE: Mapping[str, Callable[[Any, Any], bool]] = {
    "==": operator.eq,
    "!=": operator.ne,
    "<": operator.lt,
    "<=": operator.le,
    ">": operator.gt,
    ">=": operator.ge,
}
_INFIX: Mapping[str, Callable[[Any, Any], Any]] = {
    "+": operator.add,
    "-": operator.sub,
    "*": operator.mul,
    "div": _untyped.floordiv,
    "mod": operator.mod,
    "and": _untyped.and_,
    "or": _untyped.or_,
}


def _result(code: str, extra: Any, x: Sequence[Any]) -> Any:
    """What an operation gives, from its `extra` and its operands. Every one is total (§9.4)."""
    match code:
        case "neg":
            return -x[0]
        case "not":
            return not x[0]
        case "if":
            return x[1] if x[0] else x[2]
        case "len":
            return len(x[0])
        case "compare":
            return _COMPARE[extra](x[0], x[1])
        case "range":
            return x[1] <= x[0] <= x[2]
        case "set":
            return x[0] in extra[1]
        case _:
            return _INFIX[code](x[0], x[1])


class Operations:
    """The operations of a file's rules, each compiled once. An expression that doesn't fit 64 bits (§6.5) is an error
    of a later step than the size of the rule: it is kept in `problems`, in source order."""

    def __init__(
        self, functions: Mapping[str, Function], pay: Callable[[int, int], object], step: Callable[[int], object]
    ) -> None:
        self.functions = functions
        self.pay = pay
        """Counts a function's nodes towards the load cost before its body is compiled for a call, at a place."""
        self.step = step
        """Counts the work (core §14, "A meter for loading")."""
        self.made: dict[tuple[object, ...], Op] = {}
        self.sets: dict[int, tuple[int, tuple[Any, ...], frozenset[Any]]] = {}
        """Of each set written, by its id, the number of its elements' tuple, the tuple and the elements to look up."""
        self.set_numbers: dict[tuple[Any, ...], int] = {}
        self.problems: list[tuple[str, int]] = []

    # ── operands ──

    def op(self, code: str, args: tuple[Op, ...], extra: Any = None, key: object = None) -> Op:
        at = (code, key, *args)
        if (made := self.made.get(at)) is None:
            made = self.made[at] = Op(code, args, extra)
            if all(a.known for a in args):
                made.constant = _result(code, extra, [a.constant for a in args])
        return made

    def literal(self, value: int | Decimal | str) -> Op:
        """A literal; numbers of equal value are one, whole ones with their interval (§7.2)."""
        key = ("literal", isinstance(value, str), value)
        if (known := self.made.get(key)) is None:
            interval = (value, value) if isinstance(value, int) else None
            known = self.made[key] = Op("literal", (), value, interval, constant=value)
        return known

    def problem(self, reason: str, pos: int) -> None:
        self.problems.append((reason, pos))

    def fit(self, value: int, pos: int) -> None:
        """A literal that takes part in arithmetic fits 64 bits, before a minus (§6.5)."""
        if value > INT64_MAX:
            self.problem(f"the literal {value} doesn't fit 64 bits", pos)

    def integer(self, code: str, args: tuple[Op, ...], interval: Interval, pos: int) -> Op:
        """An operation that gives an integer: one that may not fit 64 bits is a problem, and is not worked out."""
        if (made := self.made.get((code, None, *args))) is not None:
            return made
        fits = interval[0] >= INT64_MIN and interval[1] <= INT64_MAX
        if not fits:
            self.problem(
                f"an integer expression may not fit 64 bits: its interval is {interval[0]}..{interval[1]}", pos
            )
            interval = max(interval[0], INT64_MIN), min(interval[1], INT64_MAX)
            interval = min(interval), max(interval)
        made = self.made[(code, None, *args)] = Op(code, args, None, interval)
        if fits and all(a.known for a in args):
            made.constant = _result(code, None, [a.constant for a in args])
        return made

    def set_of(self, e: InSet) -> tuple[int, tuple[Any, ...], frozenset[Any]]:
        if (known := self.sets.get(id(e))) is None:
            elements = tuple(map(_literal_value, e.items))
            number = self.set_numbers.setdefault(elements, len(self.set_numbers))
            known = self.sets[id(e)] = number, elements, frozenset(elements)
        return known

    # ── expressions ──

    def compile(self, e: Expr, env: Mapping[str, Op], calls: dict[tuple[object, ...], Op]) -> Op:
        """The operand `e` is, with the names of `env`; `calls` are the distinct calls of its program so far."""
        return run(self.walk(e, env, calls))

    def walk(self, e: Expr, env: Mapping[str, Op], calls: dict[tuple[object, ...], Op], free: bool = False) -> Step[Op]:
        """`free`: beside a compared-only number, where a literal may have any size (§6.5)."""
        match e:
            case Num(value, pos=pos):
                if not free and isinstance(value, int):
                    self.fit(value, pos)
                return self.literal(value)
            case NegLit(value, pos=pos):
                if not free and isinstance(value, int):
                    self.fit(value, pos)
                return self.literal(_literal_value(e))
            case Str(value):
                return self.literal(value)
            case Name(name):
                return env[name]
            case Paren(inner):
                return (yield self.walk(inner, env, calls))
            case Neg(inner, pos):
                x: Op = yield self.walk(inner, env, calls)
                lo, hi = _interval(x)
                return self.integer("neg", (x,), (-hi, -lo), pos)
            case Not(inner):
                return self.op("not", ((yield self.walk(inner, env, calls)),))
            case Default(name, d):
                return self.default(env[name], d)
            case Call("has", (Name(name),)):
                return self.op("has", (env[name],))
            case Call("len", (arg,)):
                x = yield self.walk(arg, env, calls)
                return self.length(x)
            case Call(name, args, pos):
                given: list[Op] = []
                for a in args:
                    given.append((yield self.walk(a, env, calls)))
                key = (name, *given)
                if (known := calls.get(key)) is None:
                    fn = self.functions[name]
                    self.pay(fn.nodes, pos)
                    self.step(fn.nodes)
                    known = calls[key] = yield self.walk(fn.body, dict(zip(fn.params, given, strict=True)), calls)
                return known
            case Chain(first, rest, pos):
                acc: Op = yield self.walk(first, env, calls)
                for op, x_ in rest:
                    x = yield self.walk(x_, env, calls)
                    acc = self.integer(op, (acc, x), _combined(op, _interval(acc), _interval(x), _whole(x_)), pos)
                return acc
            case Cmp(op, left, right):
                l_op: Op = yield self.walk(left, env, calls, True)
                r_op: Op = yield self.walk(right, env, calls, True)
                if l_op.interval is not None and r_op.interval is not None:
                    for side in (left, right):
                        if isinstance(side, Num | NegLit) and isinstance(side.value, int):
                            self.fit(side.value, side.pos)
                return self.op("compare", (l_op, r_op), op, op)
            case InRange(x_, lo_, hi_):
                x = yield self.walk(x_, env, calls)
                lo_op: Op = yield self.walk(lo_, env, calls, x.interval is None)
                hi_op: Op = yield self.walk(hi_, env, calls, x.interval is None)
                return self.op("range", (x, lo_op, hi_op))
            case InSet(x_):
                x = yield self.walk(x_, env, calls)
                number, elements, lookup = self.set_of(e)
                if x.interval is not None:
                    for item, value in zip(e.items, elements, strict=True):
                        if not INT64_MIN <= value <= INT64_MAX:
                            self.problem(f"the literal {quote(str(Decimal(value)))} doesn't fit 64 bits", item.pos)
                return self.op("set", (x,), (elements, lookup), number)
            case Logic(op, items):
                acc = yield self.walk(items[0], env, calls)
                for x_ in items[1:]:
                    acc = self.op(op, (acc, (yield self.walk(x_, env, calls))))
                return acc
            case If(c, then, else_, pos):
                cond: Op = yield self.walk(c, env, calls)
                yes: Op = yield self.walk(then, env, calls)
                no: Op = yield self.walk(else_, env, calls)
                if yes.interval is None or no.interval is None:
                    return self.op("if", (cond, yes, no))
                hull = min(yes.interval[0], no.interval[0]), max(yes.interval[1], no.interval[1])
                return self.integer("if", (cond, yes, no), hull, pos)
            case _:
                raise AssertionError(f"an expression the kinds refuse: {type(e).__name__}")

    def length(self, x: Op) -> Op:
        if (made := self.made.get(("len", None, x))) is None:
            made = self.made[("len", None, x)] = Op("len", (x,), None, (0, LEN_MAX))
            if x.known:
                made.constant = len(x.constant)
        return made

    def default(self, x: Op, d: Expr) -> Op:
        assert isinstance(d, Num | NegLit | Str)
        value = _literal_value(d)
        interval = None
        if x.interval is not None and isinstance(value, int):
            self.fit(abs(value), d.pos)
            interval = min(x.interval[0], value), max(x.interval[1], value)
        key = ("??", value, x)
        if (made := self.made.get(key)) is None:
            made = self.made[key] = Op("??", (x,), value, interval, x.source)
        return made


def _interval(x: Op) -> Interval:
    assert x.interval is not None
    return x.interval


def _combined(op: str, a: Interval, b: Interval, right_literal: bool) -> Interval:
    """The interval of `a op b` (§6.5); one operand of `*` is a literal, so its interval is one number."""
    match op:
        case "+":
            return a[0] + b[0], a[1] + b[1]
        case "-":
            return a[0] - b[1], a[1] - b[0]
        case "*":
            k, other = (b[0], a) if right_literal else (a[0], b)
            ends = other[0] * k, other[1] * k
            return min(ends), max(ends)
        case "div":
            return a[0] // b[0], a[1] // b[0]
        case _:
            return 0, b[0] - 1


def needed(roots: Iterable[Op], found: dict[Op, None], most: int) -> None:
    """Adds to `found` the operations that `roots` take their results from (§7.2), stopping above `most`."""
    stack = list(roots)
    while stack and len(found) <= most:
        x = stack.pop()
        if x not in found and x.code != "literal":
            found[x] = None
            stack.extend(x.args)


# ── running a program (§9.4) ───────────────────────────────────

Values: TypeAlias = list[Any]
"""The values of a clause's programs, each at its place: the inputs, the constants, and the operations' results."""
Instruction: TypeAlias = tuple[Callable[[Any, Any], Any] | None, int, int, int, int]
"""`(function, place, a, b, c)`: puts `function` of the values at `a` and `b` at `place`; without a function, the value
at `b` if the one at `a` is true, and else the one at `c`."""


@dataclass(frozen=True, slots=True)
class Program:
    """Conditions that are checked one after the other, with nothing between them."""

    code: Sequence[Instruction]
    """The operations of all of them, in the order to run them."""
    checks: Sequence[tuple[int, str | None]]
    """The place of each condition's result, and its `otherwise`."""


class Compiler:
    """Compiles the conditions of a clause, in order, to programs on the same values: an operation that several take is
    worked out by the first one that needs it. Both sides of `and`, `or` and `if` are worked out, and all the conditions
    of a program before the first is checked, which can't fail."""

    def __init__(self, inputs: Mapping[Op, int]) -> None:
        self.places = dict(inputs)
        self.values: Values = [None] * len(inputs)
        """What a check starts from: the constants at their places, None at the others."""
        self.took_part: dict[Op, int] = {}
        """Of each `??`, the place of whether its capture took part in the match."""

    def condition(self, root: Op, floats: Iterable[Op], code: list[Instruction]) -> int:
        """Adds the instructions of a condition; the place of its result. A NaN among `floats`, which isn't equal to
        itself, fails it (§6.6)."""
        place = self.operand(root, code)
        for x in floats:
            number = self.put(code, operator.eq, self.places[x], self.places[x])
            place = self.put(code, _untyped.and_, number, place)
        return place

    def operand(self, root: Op, code: list[Instruction]) -> int:
        """Adds the instructions that `root` needs and that no program has yet; the place of its result."""
        stack = [root]
        while stack:
            x = stack[-1]
            if x in self.places:
                stack.pop()
            elif x.known:
                self.places[x] = self.constant(x.constant)
            elif waiting := [a for a in x.args if a not in self.places]:
                stack.extend(reversed(waiting))
            elif x.code == "compare" and all(isinstance(a.extra, str) for a in x.args):
                self.places[x] = self.texts(x, code)
            elif x.code == "set" and x.args[0].code == "??" and isinstance(x.args[0].extra, str):
                self.places[x] = self.text_in_set(x, code)
            else:
                self.places[x] = self.operation(x, [self.places[a] for a in x.args], code)
        return self.places[root]

    def constant(self, value: object) -> int:
        self.values.append(value)
        return len(self.values) - 1

    def put(
        self, code: list[Instruction], function: Callable[[Any, Any], Any] | None, a: int, b: int, c: int = 0
    ) -> int:
        """Adds an instruction; the place of its result."""
        code.append((function, place := self.constant(None), a, b, c))
        return place

    def texts(self, x: Op, code: list[Instruction]) -> int:
        """Adds a comparison of two texts that may both be literals of the schema: one is the default of a `??`, the
        other one too, or a literal. Whether two literals are the same is worked out once, here: comparing them for
        each value would take a time that depends on their length (§7.2). In the other comparisons one is a text of the
        value, whose length bounds them."""
        test, (a, b) = _COMPARE[x.extra], x.args
        place = self.constant(test(a.extra, b.extra))
        if b.code == "??":
            found = self.put(code, test, self.constant(a.extra), self.places[b.args[0]])
            place = self.put(code, None, self.took_part[b], found, place)
        if a.code == "??":
            found = self.put(code, test, self.places[a.args[0]], self.places[b])
            place = self.put(code, None, self.took_part[a], found, place)
        return place

    def text_in_set(self, x: Op, code: list[Instruction]) -> int:
        """Adds membership of a `??` with a text default in a set of text literals: whether the default is in the set
        is worked out once, here, so a check never hashes or compares a long default literal (§7.2)."""
        a = x.args[0]
        members = x.extra[1]
        default_in = self.constant(a.extra in members)
        found = self.put(code, operator.contains, self.constant(members), self.places[a.args[0]])
        return self.put(code, None, self.took_part[a], found, default_in)

    def operation(self, x: Op, args: Sequence[int], code: list[Instruction]) -> int:
        """Adds the instructions of an operation on the values at `args`; the place of its result."""
        put = partial(self.put, code)

        match x.code:
            case "has":
                return put(operator.is_not, args[0], self.constant(ABSENT))
            case "??":
                there = self.took_part[x] = put(operator.is_not, args[0], self.constant(ABSENT))
                return put(None, there, args[0], self.constant(x.extra))
            case "if":
                return put(None, *args)
            case "neg":
                return put(operator.sub, self.constant(0), args[0])
            case "not":
                return put(operator.is_, args[0], self.constant(False))
            case "len":
                return put(_untyped.call, self.constant(len), args[0])
            case "compare":
                return put(_COMPARE[x.extra], *args)
            case "range":
                above, below = put(operator.le, args[1], args[0]), put(operator.le, args[0], args[2])
                return put(_untyped.and_, above, below)
            case "set":
                return put(operator.contains, self.constant(x.extra[1]), args[0])
            case infix:
                return put(_INFIX[infix], *args)


def failure(program: Program, v: Values, otherwise: str) -> str | None:
    """Runs a program on its clause's values, which it changes: the message of the first condition that doesn't hold,
    `otherwise` if it has none of its own; None if all hold."""
    for function, place, a, b, c in program.code:
        if function is not None:
            v[place] = function(v[a], v[b])
        else:
            v[place] = v[b] if v[a] else v[c]
    for place, own in program.checks:
        if not v[place]:
            return own or otherwise
    return None
