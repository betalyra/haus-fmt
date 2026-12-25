# mypy: disable-error-code="no-any-return"
# (A trampolined step gets its sub-steps' results as Any: `_trampoline`.)
"""Expressions of the rule language (rules.md §6, §7.4, §7.5, §9.4): kinds, intervals, sizes, and code.

Every pass recurses through `_trampoline`. A function is never inlined to be checked: its parameters
take their kinds at its first call, where its body is checked for kinds once (§6.4); its intervals
are checked once per combination of its arguments' intervals, and its sizes are forms in
its parameters (`NodeForm`, `DepthForm`), so `f_i(x) = f_(i-1)(x) + f_(i-1)(x)` costs one step per
function. Only `compile` inlines, after the limits of §7 have bounded the result to 4096 nodes;
the code it gives is postfix, run by a loop (`evaluate`).
"""

from __future__ import annotations

import re
from collections.abc import Callable, Mapping, Sequence
from dataclasses import dataclass, field
from decimal import Decimal
from functools import partial
from typing import Any, Never, TypeAlias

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
from ._trampoline import Step, done, run

INT64_MIN = -(2**63)
INT64_MAX = 2**63 - 1
LEN_MAX = 16_777_216
"""The string limit of core §7: the interval of `len(x)` is 0..LEN_MAX (§6.5)."""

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
"""`int`, `text`, `bytes`, `cond`, or `num:<Type>` for a compared-only number of a type."""
INT, TEXT, BYTES, COND = "int", "text", "bytes", "cond"


def binder_kind(type_name: str) -> Kind | None:
    """The kind of a binder name for an argument of this prelude type, or None (it can only be skipped)."""
    if type_name in INTEGER_TYPES:
        return INT
    if type_name in COMPARED_ONLY:
        return f"num:{type_name}"
    return {"String": TEXT, "Bytes": BYTES}.get(type_name)


def describe(kind: Kind) -> str:
    if kind.startswith("num:"):
        return f"a {kind[4:]} (compared only)"
    return {INT: "an integer", TEXT: "a text", BYTES: "bytes", COND: "a condition"}[kind]


@dataclass(frozen=True, slots=True)
class Var:
    """A name in scope: a binder name, a capture, or a function's parameter (its argument's kind)."""

    kind: Kind
    capture: bool = False
    absent: bool = False
    """A capture that may be absent (§5.4): used only in `has` and `??`."""
    interval: Interval | None = None
    """For an integer: its interval (§6.5), once known."""


NodeForm: TypeAlias = tuple[int, tuple[int, ...]]
"""Nodes as a form in a function's parameters: `c + Σ cⱼ · nodes(argⱼ)` (§7.4)."""
DepthForm: TypeAlias = tuple[int, tuple[int | None, ...]]
"""Depth as a form in a function's parameters: `max(D, max over j of dⱼ + depth(argⱼ))` (§7.5)."""


@dataclass(slots=True, eq=False)
class Function:
    """A `fn` definition, checked where it is defined; its kinds are fixed at its first call (§6.4)."""

    name: str
    params: tuple[str, ...]
    body: Expr
    pos: int
    nodes: NodeForm = (0, ())
    depth: DepthForm = (0, ())
    used: bool = False
    param_kinds: tuple[Kind, ...] | None = None
    kind: Kind | None = None
    intervals: dict[tuple[Interval | None, ...], Interval | None] = field(
        default_factory=dict[tuple[Interval | None, ...], Interval | None]
    )


def _literal(e: Expr) -> bool:
    """A number literal, possibly negated: `3`, `-3` (not `(3)`, §6.2)."""
    return isinstance(e, Num | NegLit)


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
        elif op in ("div", "mod") and not (isinstance(x, Num) and x.value > 0):
            invalid(f"{op} takes a positive number literal on its right", x.pos)


# ── kinds (§6.1, §6.2) ─────────────────────────────────────────


class Kinds:
    """Checks the kinds of expressions in a scope; `rule-invalid` at the first error, in source order."""

    def __init__(self, functions: Mapping[str, Function], invalid: Callable[[str, int], Never]) -> None:
        self.functions = functions
        self.invalid = invalid

    def check_cond(self, e: Expr, env: Mapping[str, Var]) -> None:
        k = run(self.kind(e, env))
        if k != COND:
            self.invalid(f"a condition is needed here, and this is {describe(k)}", e.pos)

    def kind_of(self, e: Expr, env: Mapping[str, Var]) -> Kind:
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
                return INT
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
                if (v.kind == INT) != _literal(d):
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
                if (k := (yield self.kind(args[0], env))) not in (TEXT, BYTES):
                    bad(f"len takes a text or bytes, not {describe(k)}", args[0].pos)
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
                given = tuple(kinds)
                if fn.param_kinds is not None:
                    if given != fn.param_kinds:
                        expected = ", ".join(describe(k) for k in fn.param_kinds)
                        bad(f"{quote(name)} takes {expected}, the kinds of its first call (§6.4)", pos)
                    assert fn.kind is not None
                    return fn.kind
                fn.param_kinds = given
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
                        self.float_literal(xk, end)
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
                        self.float_literal(xk, i)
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

    def float_literal(self, kind: Kind, e: Expr) -> None:
        """A literal compared with a float fits it exactly: at most 2^53 (Float64) or 2^24 (Float32) (§6.6)."""
        limit = FLOAT_LIMITS.get(kind[4:]) if kind.startswith("num:") else None
        if limit is not None and isinstance(e, Num | NegLit) and e.value > limit:
            self.invalid(f"a literal compared with a {kind[4:]} is at most {limit} in magnitude", e.pos)

    def compared(self, op: str, left: Expr, lk: Kind, right: Expr, rk: Kind, pos: int) -> None:
        if lk == rk and (lk in (INT, TEXT) or lk.startswith("num:")):
            if lk == TEXT and op not in ("==", "!="):
                self.invalid(f"texts compare only with == and !=, not {op}", pos)
            return
        if lk.startswith("num:") and _literal(right):
            self.float_literal(lk, right)
            return
        if rk.startswith("num:") and _literal(left):
            self.float_literal(rk, left)
            return
        self.invalid(f"{op} compares {describe(lk)} with {describe(rk)}", pos)


# ── intervals (§6.5) ───────────────────────────────────────────


class Intervals:
    """Gives every integer expression its interval, and checks that each fits 64 bits (`rule-invalid`)."""

    def __init__(self, functions: Mapping[str, Function], invalid: Callable[[str, int], Never]) -> None:
        self.functions = functions
        self.invalid = invalid

    def fit(self, iv: Interval, pos: int) -> Interval:
        if iv[0] < INT64_MIN or iv[1] > INT64_MAX:
            self.invalid(f"an integer expression may not fit 64 bits: its interval is {iv[0]}..{iv[1]}", pos)
        return iv

    def literal(self, value: int, pos: int) -> None:
        if value > INT64_MAX:
            self.invalid(f"the literal {value} doesn't fit 64 bits", pos)

    def check(self, e: Expr, env: Mapping[str, Var]) -> Interval | None:
        return run(self.walk(e, env))

    def walk(self, e: Expr, env: Mapping[str, Var]) -> Step[Interval | None]:
        match e:
            case Num(value, pos):
                self.literal(value, pos)
                return (value, value)
            case NegLit(value, pos):
                self.literal(value, pos)
                return (-value, -value)
            case Str():
                return None
            case Name(name):
                v = env[name]
                return v.interval if v.kind == INT else None
            case Paren(inner):
                return (yield self.walk(inner, env))
            case Neg(inner, pos):
                iv = yield self.walk(inner, env)
                assert iv is not None
                return self.fit((-iv[1], -iv[0]), pos)
            case Default(name, d, pos):
                v = env[name]
                if v.kind != INT:
                    return None
                assert isinstance(d, Num | NegLit) and v.interval is not None
                self.literal(d.value, d.pos)
                dv = d.value if isinstance(d, Num) else -d.value
                return self.fit((min(v.interval[0], dv), max(v.interval[1], dv)), pos)
            case Call("len", args):
                yield self.walk(args[0], env)
                return (0, LEN_MAX)
            case Call("has"):
                return None
            case Call():
                return (yield self.call(e, env))
            case Chain(first, rest, pos):
                acc = yield self.walk(first, env)
                assert acc is not None
                for op, x in rest:
                    iv = yield self.walk(x, env)
                    assert iv is not None
                    match op:
                        case "+":
                            acc = (acc[0] + iv[0], acc[1] + iv[1])
                        case "-":
                            acc = (acc[0] - iv[1], acc[1] - iv[0])
                        case "*":
                            k = iv[0] if _literal(x) else acc[0]
                            other = acc if _literal(x) else iv
                            a, b = other[0] * k, other[1] * k
                            acc = (min(a, b), max(a, b))
                        case "div":
                            acc = (acc[0] // iv[0], acc[1] // iv[0])
                        case _:
                            acc = (0, iv[0] - 1)
                    acc = self.fit(acc, pos)
                return acc
            case If(c, a, b, pos):
                yield self.walk(c, env)
                ia = yield self.walk(a, env)
                ib = yield self.walk(b, env)
                if ia is None or ib is None:
                    return None
                return self.fit((min(ia[0], ib[0]), max(ia[1], ib[1])), pos)
            case InSet(x=x):
                yield self.walk(x, env)
                return None
            case _:
                for x in children(e):
                    yield self.walk(x, env)
                return None

    def call(self, e: Call, env: Mapping[str, Var]) -> Step[Interval | None]:
        fn = self.functions[e.name]
        args: list[Interval | None] = []
        for a in e.args:
            args.append((yield self.walk(a, env)))
        key = tuple(args)
        if key in fn.intervals:
            return fn.intervals[key]
        inner = {p: Var(INT if iv is not None else TEXT, interval=iv) for p, iv in zip(fn.params, key, strict=True)}
        result = yield self.walk(fn.body, inner)
        fn.intervals[key] = result
        return result


# ── sizes (§7.4, §7.5) ─────────────────────────────────────────


def node_form(e: Expr, params: Sequence[str], functions: Mapping[str, Function]) -> NodeForm:
    """The nodes of `e` after inlining functions, as a form in `params` (§7.4)."""
    index = {p: i for i, p in enumerate(params)}
    zero = (0,) * len(params)

    def add(*forms: NodeForm) -> NodeForm:
        return (sum(f[0] for f in forms), tuple(map(sum, zip(*(f[1] for f in forms), strict=True))) or zero)

    def walk(e: Expr) -> Step[NodeForm]:
        match e:
            case Name(name) if name in index:
                return (0, tuple(1 if i == index[name] else 0 for i in range(len(params))))
            case Num() | NegLit() | Str() | Name() | Default() | Call("has"):
                return (1, zero)
            case Paren(inner):
                return (yield walk(inner))
            case Neg(inner) | Not(inner):
                return add((1, zero), (yield walk(inner)))
            case Call("len", args):
                return add((1, zero), (yield walk(args[0])))
            case Call(name, args):
                fn = functions[name]
                base, weights = fn.nodes
                out: NodeForm = (base, zero)
                for w, a in zip(weights, args, strict=True):
                    f = yield walk(a)
                    w = w or 1
                    out = add(out, (w * f[0], tuple(w * c for c in f[1])))
                return out
            case InSet(x, items):
                return add((1 + len(items), zero), (yield walk(x)))
            case _:
                parts: list[NodeForm] = []
                for x in children(e):
                    parts.append((yield walk(x)))
                own = len(parts) - 1 if isinstance(e, Chain | Logic) else 1
                return add((own, zero), *parts)

    return run(walk(e))


def depth_form(e: Expr, params: Sequence[str], functions: Mapping[str, Function]) -> DepthForm:
    """The depth of `e` after inlining functions, as a form in `params` (§7.5)."""
    index = {p: i for i, p in enumerate(params)}
    none: tuple[int | None, ...] = (None,) * len(params)

    def shift(f: DepthForm, k: int) -> DepthForm:
        return (f[0] + k, tuple(None if d is None else d + k for d in f[1]))

    def most(*forms: DepthForm) -> DepthForm:
        ds = tuple(
            max((d for d in col if d is not None), default=None) for col in zip(*(f[1] for f in forms), strict=True)
        )
        return (max(f[0] for f in forms), ds or none)

    def walk(e: Expr) -> Step[DepthForm]:
        match e:
            case Name(name) if name in index:
                return (0, tuple(0 if i == index[name] else None for i in range(len(params))))
            case Num() | NegLit() | Str() | Name() | Default() | Call("has"):
                return (0, none)
            case Paren(inner) | Neg(inner) | Not(inner):
                return shift((yield walk(inner)), 1)
            case Call("len", args):
                return shift((yield walk(args[0])), 1)
            case Call(name, args):
                fn = functions[name]
                d_body, ds = fn.depth
                parts: list[DepthForm] = [(d_body, none)]
                for d, a in zip(ds, args, strict=True):
                    parts.append(shift((yield walk(a)), d or 0))
                return shift(most(*parts), 1)
            case InSet(x=x):
                return (yield walk(x))
            case _:
                forms: list[DepthForm] = [(0, none)]
                for x in children(e):
                    forms.append((yield walk(x)))
                return shift(most(*forms), 1) if isinstance(e, If) else most(*forms)

    return run(walk(e))


# ── code (§9.4) ────────────────────────────────────────────────

# Postfix code: a list of (opcode, argument). Every operation is total, so both sides of `and`, `or`
# and `if` are evaluated (§9.4 allows it), and the code has no jumps.
PUSH, VAR, HAS, DEFAULT, LEN, NEG, ADD, SUB, MUL, DIV, MOD, CMP, RANGE, SET, NOT, AND, OR, IF = range(18)

Code: TypeAlias = list[tuple[int, Any]]


class Absent:
    """The value of a capture that took no part in the match."""

    __slots__ = ()

    def __repr__(self) -> str:
        return "ABSENT"


ABSENT = Absent()


def compile_expr(e: Expr, functions: Mapping[str, Function]) -> Code:
    """Postfix code for `e`, with functions inlined (bounded by §7.4's 4096 nodes)."""

    def walk(e: Expr, args: Mapping[str, Code]) -> Step[Code]:
        match e:
            case Num(v):
                return [(PUSH, v)]
            case NegLit(v):
                return [(PUSH, -v)]
            case Str(v):
                return [(PUSH, v)]
            case Name(name):
                return list(args[name]) if name in args else [(VAR, name)]
            case Paren(inner):
                return (yield walk(inner, args))
            case Neg(inner):
                return [*(yield walk(inner, args)), (NEG, None)]
            case Not(inner):
                return [*(yield walk(inner, args)), (NOT, None)]
            case Default(name, d):
                return [(DEFAULT, (name, d.value if not isinstance(d, NegLit) else -d.value))]
            case Call("has", (Name(name),)):
                return [(HAS, name)]
            case Call("len", (arg,)):
                return [*(yield walk(arg, args)), (LEN, None)]
            case Call(name, call_args):
                fn = functions[name]
                bound: dict[str, Code] = {}
                for p, a in zip(fn.params, call_args, strict=True):
                    bound[p] = yield walk(a, args)
                return (yield walk(fn.body, bound))
            case Chain(first, rest):
                code = yield walk(first, args)
                for op, x in rest:
                    code += yield walk(x, args)
                    code.append(({"+": ADD, "-": SUB, "*": MUL, "div": DIV, "mod": MOD}[op], None))
                return code
            case Cmp(op, left, right):
                return [*(yield walk(left, args)), *(yield walk(right, args)), (CMP, op)]
            case InRange(x, lo, hi):
                return [*(yield walk(x, args)), *(yield walk(lo, args)), *(yield walk(hi, args)), (RANGE, None)]
            case InSet(x, items):
                values = frozenset(i.value if not isinstance(i, NegLit) else -i.value for i in items)
                return [*(yield walk(x, args)), (SET, values)]
            case Logic(op, items):
                code = []
                for x in items:
                    code += yield walk(x, args)
                return [*code, (AND if op == "and" else OR, len(items))]
            case If(c, a, b):
                return [*(yield walk(c, args)), *(yield walk(a, args)), *(yield walk(b, args)), (IF, None)]
            case _:  # pragma: no cover - the checks leave no other form
                return (yield done([]))

    return run(walk(e, {}))


_CMP: Mapping[str, Callable[[Any, Any], bool]] = {
    "==": lambda a, b: a == b,
    "!=": lambda a, b: a != b,
    "<": lambda a, b: a < b,
    "<=": lambda a, b: a <= b,
    ">": lambda a, b: a > b,
    ">=": lambda a, b: a >= b,
}


def evaluate(code: Code, env: Mapping[str, object]) -> Any:
    """Runs postfix code. Integers are exact; floats, `Decimal`s and ints compare by value."""
    stack: list[Any] = []
    push, pop = stack.append, stack.pop
    for op, arg in code:
        if op == PUSH:
            push(arg)
        elif op == VAR:
            push(env[arg])
        elif op == HAS:
            push(env[arg] is not ABSENT)
        elif op == DEFAULT:
            v = env[arg[0]]
            push(arg[1] if v is ABSENT else v)
        elif op == LEN:
            push(len(pop()))
        elif op == NEG:
            push(-pop())
        elif op == NOT:
            push(not pop())
        elif op == CMP:
            b = pop()
            push(_CMP[arg](pop(), b))
        elif op == RANGE:
            hi, lo = pop(), pop()
            push(lo <= pop() <= hi)
        elif op == SET:
            push(pop() in arg)
        elif op in (AND, OR):
            vals = stack[-arg:]
            del stack[-arg:]
            push(all(vals) if op == AND else any(vals))
        elif op == IF:
            b, a = pop(), pop()
            push(a if pop() else b)
        else:
            b, a = pop(), pop()
            if op == ADD:
                push(a + b)
            elif op == SUB:
                push(a - b)
            elif op == MUL:
                push(a * b)
            elif op == DIV:
                push(a // b)
            else:
                push(a % b)
    return stack[-1]


Program: TypeAlias = Callable[[Mapping[str, object]], Any]
"""Compiled code: the value of an expression in an environment."""

_NESTING = 40
"""The deepest expression made a Python function; deeper ones are run by `evaluate`, which needs no stack."""

_INFIX = {ADD: "+", SUB: "-", MUL: "*", DIV: "//", MOD: "%"}
_SOURCE_NAME = re.compile(r"[A-Za-z_][A-Za-z0-9_]*")
"""The names `program` writes into generated source (§3.1's names; binder names of tags too)."""


def program(code: Code) -> Program:
    """`code` as a Python function, compiled once from the postfix code, for speed: the same operations in
    the same order as `evaluate`, but `and`, `or` and `if` evaluate only what decides them, which changes
    no result, as every operation is total (§9.4). Constants are passed by name, never written into the
    source; names are written as string literals (`repr`). Code nested too deep for Python's parser is
    run by `evaluate`."""
    consts: dict[str, object] = {"A": ABSENT}
    stack: list[tuple[str, int]] = []  # each operand's source and its nesting

    def var(name: object) -> str:
        # Defence in depth: only a name of the rule language (§3.1) is written into the source, as a literal.
        if not isinstance(name, str) or _SOURCE_NAME.fullmatch(name) is None:
            raise ValueError(f"not a name of the rule language: {name!r}")
        return repr(name)

    def const(v: object) -> str:
        if type(v) is int:
            return f"({int.__repr__(v)})"
        name = f"K{len(consts)}"
        consts[name] = v
        return name

    def take(n: int) -> tuple[list[str], int]:
        items = stack[-n:]
        del stack[-n:]
        return [s for s, _ in items], max(d for _, d in items) + 1

    for op, arg in code:
        if op == PUSH:
            stack.append((const(arg), 0))
        elif op == VAR:
            stack.append((f"e[{var(arg)}]", 0))
        elif op == HAS:
            stack.append((f"(e[{var(arg)}] is not A)", 0))
        elif op == DEFAULT:
            stack.append((f"(_ if (_ := e[{var(arg[0])}]) is not A else {const(arg[1])})", 0))
        else:
            arity = {LEN: 1, NEG: 1, NOT: 1, SET: 1, RANGE: 3, IF: 3, AND: arg, OR: arg}.get(op, 2)
            (xs, depth) = take(arity)
            if op == LEN:
                src = f"len({xs[0]})"
            elif op == NEG:
                src = f"(-{xs[0]})"
            elif op == NOT:
                src = f"(not {xs[0]})"
            elif op == SET:
                src = f"({xs[0]} in {const(arg)})"
            elif op == RANGE:
                src = f"({xs[1]} <= {xs[0]} <= {xs[2]})"
            elif op == IF:
                src = f"({xs[1]} if {xs[0]} else {xs[2]})"
            elif op in (AND, OR):
                src = "(" + f" {'and' if op == AND else 'or'} ".join(xs) + ")"
            elif op == CMP:
                assert arg in _CMP
                src = f"({xs[0]} {arg} {xs[1]})"
            else:
                src = f"({xs[0]} {_INFIX[op]} {xs[1]})"
            if depth > _NESTING:
                return partial(evaluate, code)
            stack.append((src, depth))
    namespace: dict[str, object] = {"__builtins__": {"len": len}, **consts}
    return eval(compile(f"lambda e: {stack[-1][0]}", "<rule>", "eval"), namespace)


def number_value(x: object) -> int | float | Decimal:
    """A compared-only number as Python compares it: exactly."""
    assert isinstance(x, int | float | Decimal)
    return x
