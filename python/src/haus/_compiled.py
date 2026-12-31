# mypy: disable-error-code="no-any-return"
# (A trampolined step gets its sub-steps' results as Any: `_trampoline`.)
"""The compiled schema (spec §14, "The compiled schema and its cost"): the definitions of a schema's files checked,
counted and built into types.

`compile_types` goes through the definitions a few times, each time over their nodes in the order they were read
(`TypeDecl.nodes`, the inner ones first), so that nothing here recurses for a type, a reference or a spread:

1. each definition by itself: every name known, with as many arguments as it takes (`_Checker.check`);
2. generic types that would grow without bound (§9.10), and what each definition stands for once the names it goes
   through are followed (`Def.head`), which every recursion must reach (§9.9);
3. the order in which spreads copy (`_Checker.spread_order`), and by it the entries of each definition: known by
   arithmetic, and added to the load cost before anything is copied;
4. the types, one instance after another, each generic instance counted before it is made (`_Types`).
"""

from __future__ import annotations

from collections.abc import Callable, Collection, Iterable, Iterator, Mapping, Sequence, Set
from dataclasses import dataclass, field
from functools import partial
from typing import Never, TypeAlias, TypeVar

from ._error_codes import ErrorCode
from ._rulelang import MANY, LoadCost, RuleDef, Step, run
from ._schema_syntax import (
    AppNode,
    CaseNode,
    Fail,
    HausSchemaFileError,
    NameNode,
    Node,
    RawWarning,
    RecordNode,
    Spread,
    TypeDecl,
    VariantNode,
    VarNode,
    quote,
)
from ._std import STD_MODULES
from ._types import (
    BUILTINS,
    ArrayType,
    BuiltinType,
    Case,
    Definition,
    Field,
    Instance,
    MapType,
    MaybeType,
    NoPayload,
    Payload,
    PositionalPayload,
    RecordPayload,
    RecordType,
    RefType,
    SecretType,
    StdType,
    Type,
    VariantType,
    deprecation,
    deprecation_note,
)

PRELUDE_GENERIC: Mapping[str, int] = {"Array": 1, "Map": 1, "Maybe": 1, "Result": 2, "Secret": 1, "Stream": 1}
"""The prelude's types with parameters, and how many."""
_MAX_SECRETS = 4
"""How many `Secret`s may stand directly around each other (spec §14)."""
_MOVED_TYPES = {
    **dict.fromkeys(("Money", "Currency"), "@haus-fmt/money"),
    **dict.fromkeys(("LatLng", "BBox"), "@haus-fmt/geo"),
    **dict.fromkeys(("Url", "HttpUrl", "Email", "Ipv4", "Ipv6", "Ip"), "@haus-fmt/net"),
    **{name: module for module, names in STD_MODULES.items() for name in names},
}
"""Where a type that isn't imported may be from."""

_StructNode: TypeAlias = RecordNode | VariantNode


@dataclass(slots=True, eq=False)
class Unit:
    """One schema file: the root, or one it imports."""

    root: bool
    id: str | None
    text: str
    fail: Fail
    warnings: list[RawWarning]
    own: dict[str, Def] = field(default_factory=dict[str, "Def"])
    """Its own definitions: what other files can import."""
    scope: dict[str, Def] = field(default_factory=dict[str, "Def"])
    """Every named type in scope: its own and imported ones."""
    std: dict[str, str] = field(default_factory=dict[str, str])
    items: list[TypeDecl | RuleDef] = field(default_factory=list["TypeDecl | RuleDef"])
    """Its type definitions and rule-language definitions, in source order (rules.md §8.1)."""
    is_standard: bool = False
    """A standard module loaded as a schema file (std/uuid): it costs nothing, and its types can't be spread."""


@dataclass(slots=True, eq=False)
class Def:
    """A type definition of a file, and what is found out about it."""

    decl: TypeDecl
    unit: Unit
    definition: Definition
    params: dict[str, int]
    """Its parameters, each with its index."""
    stream: bool
    """`type Events = Stream Event`."""
    bad: ErrorCode | None = None
    """In a batch runner, the error of core §14 it has: its type is then `Any` (rules/formats.md, Appendix A)."""
    head: Head | None = None
    through: list[Def] = field(default_factory=list["Def"])
    """The definitions its head was found through."""
    spreads: list[Def] = field(default_factory=list["Def"])
    """The definitions spread somewhere in it."""
    occurring: dict[int, tuple[int, ...]] = field(default_factory=dict[int, tuple[int, ...]])
    """For each record or variant written in it, by its id, the parameters that occur in it."""
    entries: int = 0
    """Its type nodes and members (spec §14, "The load cost")."""
    paid: int = 0
    """The entries paid for it and its instances so far."""

    @staticmethod
    def of(decl: TypeDecl, unit: Unit) -> Def:
        params = tuple(p for p, _ in decl.params)
        definition = Definition(
            name=decl.name,
            id=decl.name if unit.id is None else f"{unit.id}#{decl.name}",
            module=unit.id,
            params=params,
            doc=decl.doc,
            source=unit.text[decl.doc_start : decl.end].strip(),
            attributes=decl.attributes,
            offset=decl.pos,
        )
        stream = isinstance(decl.body, AppNode) and decl.body.head == "Stream"
        return Def(decl, unit, definition, {p: i for i, p in enumerate(params)}, stream)

    @property
    def body(self) -> Node:
        """What it defines; of a `Stream`, its items."""
        body = self.decl.body
        return body.args[0] if self.stream and isinstance(body, AppNode) and body.args else body

    def fail(self, code: ErrorCode, reason: str, pos: int, *, hint: str | None = None) -> Never:
        self.unit.fail(code, reason, pos, hint=hint)


@dataclass(frozen=True, slots=True)
class Head:
    """What a definition stands for, once the names it goes through are followed: a node written in `owner` that is
    no name for another definition, or one of the definition's own parameters."""

    node: Node | int
    owner: Def
    secrets: int
    """The `Secret`s around it."""


def _plural(n: int) -> str:
    return "" if n == 1 else "s"


def _wrong_arity(d: Def, pos: int, at: Def, given: int) -> Never:
    n, name = len(d.params), d.decl.name
    if not n:
        at.fail("wrong-arity", f"{quote(name)} takes no arguments", pos)
    got = f", got {given}" if given else ""
    at.fail("wrong-arity", f"{quote(name)} needs {n} argument{_plural(n)} ({_applied(d)}){got}", pos)


def _applied(d: Def) -> str:
    """`Pair a b`: how the type is written with its parameters, as a message quotes it."""
    return quote(" ".join((d.decl.name, *d.definition.params[:20])))


# ── the definitions, checked and counted ─────────────────────


class _Checker:
    def __init__(self, defs: Sequence[Def], cost: LoadCost, runner: bool) -> None:
        self.defs = defs
        self.cost = cost
        self.runner = runner
        self.sizes: dict[int, int] = {}
        """How many members each record and variant has, spreads included, by the node's id."""
        self.copying: dict[int, list[Spread]] = {}
        """The spreads of each that copy something, for its instances: the others are not looked at again."""
        self.names: dict[int, tuple[str, ...]] = {}
        """The names of the members of each record and variant, spreads included, by the node's id."""

    def attempt(self, d: Def, step: Callable[[Def], object]) -> None:
        """A check of core §14. A batch runner reports none of their errors when loading (formats.md, Appendix A)."""
        at(self.cost, d)
        if not self.runner:
            step(d)
        elif d.bad is None:
            try:
                step(d)
            except HausSchemaFileError as e:
                if e.code == "step-budget":
                    raise
                d.bad = e.code

    # ── each definition by itself ──

    def check(self, d: Def) -> None:
        """Every name in `d` is known, and used with as many arguments as it takes."""
        self.cost.step(len(d.decl.nodes))
        for n in d.decl.nodes:
            match n:
                case VarNode(name, pos):
                    if name not in d.params:
                        d.fail("unknown-parameter", f"unknown type parameter {quote(name)}", pos)
                case NameNode(name, pos):
                    self.reference(d, name, 0, pos)
                case AppNode(name, args, pos):
                    self.reference(d, name, len(args), pos)
                    if name == "Stream" and n is not d.decl.body:
                        d.fail(
                            "misplaced-stream",
                            "Stream can only be the whole type of a definition: type Events = Stream Event",
                            pos,
                        )
                case RecordNode(spreads=spreads) | VariantNode(spreads=spreads):
                    want = "record" if isinstance(n, RecordNode) else "variant"
                    self.cost.step(len(spreads))
                    d.spreads += (self.spread(d, sp, want) for sp in spreads)

    def reference(self, d: Def, name: str, given: int, pos: int) -> None:
        if (to := d.unit.scope.get(name)) is not None:
            if given != len(to.params):
                _wrong_arity(to, pos, d, given)
            if to.stream:
                d.fail(
                    "misplaced-stream",
                    f"{quote(name)} is a Stream; a stream can only be the whole file, not part of a type",
                    pos,
                )
        elif (arity := PRELUDE_GENERIC.get(name)) is not None:
            if given != arity:
                d.fail("wrong-arity", f"{name} needs {arity} argument{_plural(arity)}", pos)
        elif name not in d.unit.std and name not in BUILTINS:
            self.unknown(d, name, pos)
        elif given:
            d.fail("wrong-arity", f"{quote(name)} takes no arguments", pos)

    def unknown(self, d: Def, name: str, pos: int) -> Never:
        if (module := _MOVED_TYPES.get(name)) is None:
            d.fail("unknown-type", f"unknown type {quote(name)}", pos)
        how = f"import it with: import {module} ({name})"
        d.fail("unknown-type", f"unknown type {name}; {how}", pos, hint=f"I{how[1:]}.")

    def spread(self, d: Def, sp: Spread, want: str) -> Def:
        """The definition `...Name` copies from; what it stands for is looked at in `spread_order`."""
        name = quote(sp.name)
        if (to := d.unit.scope.get(sp.name)) is None:
            if sp.name not in d.unit.std and sp.name not in BUILTINS and sp.name not in PRELUDE_GENERIC:
                self.unknown(d, sp.name, sp.pos)
            d.fail("invalid-spread", f"{name} is not a {want}, so it can't be spread here", sp.pos)
        if to.params:
            d.fail(
                "invalid-spread",
                f"{name} has parameters ({_applied(to)}); only a type without parameters can be spread",
                sp.pos,
            )
        if to.stream:
            d.fail("invalid-spread", f"{name} is a Stream and can't be spread", sp.pos)
        return to

    # ── what names stand for ──

    def find_head(self, d: Def) -> None:
        """Sets `d.head` (§9.9): a definition that comes back to itself before a record field, an array element or
        a payload has none."""
        run(self._head_of(d, set()))

    def _head_of(self, d: Def, busy: set[Def]) -> Step[Head]:
        if d.head is None:
            if d in busy:
                d.fail(
                    "unguarded-recursion",
                    f"type {quote(d.decl.name)} refers to itself without a record, array or variant in between",
                    d.decl.pos,
                )
            busy.add(d)
            head: Head = yield self._head(d, d.body, busy, d.through)
            d.head = head
        return d.head

    def _head(self, d: Def, node: Node, busy: set[Def], through: list[Def]) -> Step[Head]:
        """What `node`, written in `d`, stands for."""
        secrets = 0
        while True:
            self.cost.step(1)
            match node:
                case VarNode(name):
                    return Head(d.params[name], d, secrets)
                case AppNode("Secret", (item,)):
                    secrets, node = secrets + 1, item
                    continue
                case NameNode(name) | AppNode(name) if (to := d.unit.scope.get(name)) is not None:
                    if to.bad is not None:
                        return Head(node, d, secrets)
                    through.append(to)
                    head: Head = to.head or (yield self._head_of(to, busy))
                    secrets += head.secrets
                    if isinstance(head.node, int):  # the argument given for one of its parameters
                        assert isinstance(node, AppNode)
                        node = node.args[head.node]
                        continue
                    return Head(head.node, head.owner, secrets)
                case _:
                    return Head(node, d, secrets)

    def head_in(self, d: Def, node: Node) -> Head:
        """What `node`, written in `d`, stands for, once every definition's head is found."""
        return run(self._head(d, node, set(), []))

    def struct_of(self, d: Def) -> tuple[_StructNode, Def] | None:
        """The record or variant a definition stands for, and the definition it is written in."""
        head = d.head
        if head is None or head.secrets or not isinstance(head.node, RecordNode | VariantNode):
            return None
        return head.node, head.owner

    # ── spreads ──

    def spread_order(self) -> list[Def]:
        """The definitions, each after those its spreads copy from and the names those go through."""
        order: list[Def] = []
        done: set[Def] = set()
        open_: set[Def] = set()

        def needs(d: Def) -> Iterator[Def]:
            self.cost.step(1 + len(d.spreads) + len(d.through))
            return iter((*d.spreads, *d.through))

        for start in self.defs:
            work = [] if start in done else [(start, needs(start))]
            open_.update(d for d, _ in work)
            while work:
                d, rest = work[-1]
                if (to := next((x for x in rest if x not in done), None)) is None:
                    work.pop()
                    open_.discard(d)
                    done.add(d)
                    order.append(d)
                elif to not in open_:
                    open_.add(to)
                    work.append((to, needs(to)))
                elif to.bad is None:
                    self.attempt(to, self.fail_cycle)
        return order

    def fail_cycle(self, d: Def) -> Never:
        d.fail(
            "spread-cycle",
            f"type {quote(d.decl.name)} spreads itself (directly or through another type)",
            d.decl.pos,
        )

    def count(self, d: Def) -> None:
        """`d.entries`, and the members of each record and variant in it (`sizes`), from those it spreads."""
        sizes = self.sizes
        entries = len(d.decl.nodes)
        self.cost.step(entries + len(d.spreads))
        for n in d.decl.nodes:
            if isinstance(n, RecordNode | VariantNode):
                size = len(n.fields) if isinstance(n, RecordNode) else len(n.cases)
                copying = self.copying[id(n)] = list[Spread]()
                for sp in n.spreads:
                    if copied := sizes[id(self.spread_struct(d, n, sp))]:
                        copying.append(sp)
                        size += copied
                sizes[id(n)] = size = min(size, MANY)
                entries += size
        d.entries = min(entries, MANY)

    def spread_struct(self, d: Def, n: _StructNode, sp: Spread) -> _StructNode:
        """The record or variant `sp`, in the record or variant `n`, copies from."""
        found = self.struct_of(d.unit.scope[sp.name])
        want = "record" if isinstance(n, RecordNode) else "variant"
        if found is None or type(found[0]) is not type(n) or found[1].bad or d.unit.scope[sp.name].bad:
            d.fail("invalid-spread", f"{quote(sp.name)} is not a {want}, so it can't be spread here", sp.pos)
        if found[1].unit.is_standard:
            d.fail("invalid-spread", f"{quote(sp.name)} is a type of a standard module, which can't be spread", sp.pos)
        return found[0]

    def members_once(self, d: Def) -> None:
        """No field and no tag twice, those that spreads copy included."""
        self.cost.step(d.entries)
        for n in d.decl.nodes:
            if isinstance(n, RecordNode | VariantNode):
                seen: dict[str, Spread | None] = {}
                for name, sp, pos in self.member_names(d, n):
                    if name in seen:
                        self.fail_twice(d, n, name, seen[name], sp, pos)
                    seen[name] = sp
                self.names[id(n)] = tuple(seen)

    def member_names(self, d: Def, n: _StructNode) -> Iterator[tuple[str, Spread | None, int]]:
        own = [(f.key, f.pos) for f in n.fields] if isinstance(n, RecordNode) else [(c.tag, c.pos) for c in n.cases]
        for m in in_order(own, self.copying[id(n)]):
            if isinstance(m, Spread):
                for name in self.names[id(self.spread_struct(d, n, m))]:
                    yield name, m, m.pos
            else:
                yield m[0], None, m[1]

    def fail_twice(self, d: Def, n: Node, name: str, first: Spread | None, sp: Spread | None, pos: int) -> Never:
        """A field or tag that appears twice: where each one came from."""
        what, code = _TWICE[type(n)]
        where = " and ".join(f"from ...{quote(x.name)}" for x in (first, sp) if x is not None)
        d.fail(code, f"{what} {quote(name)} appears twice" + (f" ({where})" if where else ""), pos)


_TWICE: Mapping[type[Node], tuple[str, ErrorCode]] = {
    RecordNode: ("field", "duplicate-field"),
    VariantNode: ("tag", "duplicate-tag"),
}


_M = TypeVar("_M")


def in_order(own: Sequence[_M], spreads: Sequence[Spread]) -> Iterator[_M | Spread]:
    """Own fields or cases and spreads, in the order they are written."""
    at = 0
    for sp in spreads:
        yield from own[at : sp.at]
        yield sp
        at = sp.at
    yield from own[at:]


# ── generic types that grow (§9.10) ──────────────────────────

_ParamNode: TypeAlias = tuple[Def, int]
"""A type parameter of a definition, by its index: a node of the parameter graph (§9.10)."""


@dataclass(frozen=True, slots=True)
class _ParamEdge:
    """Parameter `source` occurs in the argument a reference (at `pos`) passes to parameter `target`;
    expanding when the argument isn't `source` itself."""

    source: _ParamNode
    target: _ParamNode
    expanding: bool
    pos: int


def _param_edges(d: Def, cost: LoadCost) -> list[_ParamEdge]:
    """The edges of the parameter graph from `d`'s parameters. Sets `d.occurring` on the way."""
    at(cost, d)
    cost.step(len(d.decl.nodes))
    edges: list[_ParamEdge] = []
    stack: list[tuple[int, ...]] = []  # the parameters that occur in each node read that isn't part of another yet

    def take(n: int) -> list[tuple[int, ...]]:
        parts = stack[len(stack) - n :]
        del stack[len(stack) - n :]
        return parts

    for n in d.decl.nodes:
        match n:
            case VarNode(name):
                stack.append((d.params[name],))
                continue
            case AppNode(name, args, pos):
                parts = take(len(args))
                if (to := d.unit.scope.get(name)) is not None:
                    for i, (arg, inside) in enumerate(zip(args, parts, strict=True)):
                        edges += (_ParamEdge((d, p), (to, i), not isinstance(arg, VarNode), pos) for p in inside)
            case RecordNode(fields=fields):
                parts = take(len(fields))
            case VariantNode(cases=cases):
                parts = take(sum(len(c.args) for c in cases))
            case _:
                parts = []
        cost.step(sum(map(len, parts)))
        inside = tuple(dict.fromkeys(p for part in parts for p in part))
        if isinstance(n, RecordNode | VariantNode):
            d.occurring[id(n)] = inside
        stack.append(inside)
    return edges


_N = TypeVar("_N")


def components(nodes: Iterable[_N], edges: Callable[[_N], Collection[_N]], cost: LoadCost) -> dict[_N, int]:
    """The strongly connected components of a graph: each node's number (Tarjan's algorithm, without recursion)."""
    index: dict[_N, int] = {}
    low: dict[_N, int] = {}
    component: dict[_N, int] = {}
    stack: list[_N] = []
    work: list[tuple[_N, Iterator[_N]]] = []

    def visit(n: _N) -> None:
        index[n] = low[n] = len(index)
        stack.append(n)
        out = edges(n)
        cost.step(1 + len(out))
        work.append((n, iter(out)))

    count = 0
    for start in nodes:
        if start in index:
            continue
        visit(start)
        while work:
            n, out = work[-1]
            if (m := next(out, None)) is not None:
                if m not in index:
                    visit(m)
                elif m not in component:
                    low[n] = min(low[n], index[m])
                continue
            work.pop()
            if work:
                parent = work[-1][0]
                low[parent] = min(low[parent], low[n])
            if low[n] == index[n]:
                while True:
                    m = stack.pop()
                    component[m] = count
                    if m == n:
                        break
                count += 1
    return component


def _shortest_path(start: _N, goal: _N, edges: Callable[[_N], Sequence[_N]]) -> list[_N]:
    """The nodes of a shortest path from `start` to `goal` (breadth first), both included; `goal` must be reachable."""
    parent: dict[_N, _N | None] = {start: None}
    queue = [start]
    i = 0
    while i < len(queue) and goal not in parent:
        for m in edges(queue[i]):
            if m not in parent:
                parent[m] = queue[i]
                queue.append(m)
        i += 1
    path = [goal]
    while (p := parent[path[-1]]) is not None:
        path.append(p)
    return path[::-1]


def _check_growth(defs: Sequence[Def], cost: LoadCost) -> None:
    """§9.10, the expansive-cycle rule: a graph with one node per type parameter of every definition, and for
    each reference `B t1 … tn` in the body of `A`, an edge from each parameter of `A` that occurs in `ti` to the
    i-th parameter of `B`, expanding when `ti` isn't that parameter itself. An expanding edge on a cycle (both
    ends in one strongly connected component) means instances could grow without bound; without one there are
    finitely many. The first such edge (definitions and references in order) is reported.
    """
    edges = [e for d in defs if d.params for e in _param_edges(d, cost)]
    out: dict[_ParamNode, list[_ParamNode]] = {}
    for e in edges:
        out.setdefault(e.source, []).append(e.target)
    component = components((e.source for e in edges), lambda n: out.get(n, ()), cost)
    growing = next((e for e in edges if e.expanding and component[e.source] == component[e.target]), None)
    if growing is None:
        return
    (d, index), target = growing.source, growing.target
    name, param = quote(d.decl.name), quote(d.definition.params[index])
    if growing.source == target:
        d.fail(
            "growing-recursion",
            f"{name} passes its parameter {param} to itself inside a bigger type: instances could grow without bound",
            growing.pos,
        )
    to = "itself" if target[0] is d else quote(target[0].decl.name)
    same = component[growing.source]
    path = _shortest_path(target, growing.source, lambda n: [m for m in out.get(n, []) if component[m] == same])
    names = [quote(n[0].decl.name) for n in (growing.source, *path[:-1][:9])]
    cycle = " → ".join([*names, *(["…"] if len(path) > 10 else []), quote(path[-1][0].decl.name)])
    d.fail(
        "growing-recursion",
        f"{name} passes its parameter {param} to {to} inside a bigger type, and it comes back ({cycle}): "
        "instances could grow without bound",
        growing.pos,
    )


# ── the types ────────────────────────────────────────────────

_Key: TypeAlias = "str | Instance | int | tuple[object, ...]"
"""What makes two arguments the same (spec §14, "Instances"): the name of a prelude or standard type, a named type's
instance, or a prelude type's or a written record's or variant's parts, themselves keys numbered by `_Types.number`."""

_ANY = BuiltinType("Any")
_BUILTIN = {name: BuiltinType(name) for name in BUILTINS}
_STD: dict[str, StdType] = {name: StdType(name) for names in STD_MODULES.values() for name in names}


def _prelude(name: str, args: Sequence[Type]) -> Type:
    """An application of one of the prelude's types: `Array Int`."""
    match name:
        case "Array":
            return ArrayType(args[0])
        case "Map":
            return MapType(args[0])
        case "Maybe":
            return MaybeType(args[0])
        case "Secret":
            return SecretType(args[0])
        case _:
            err, ok = (PositionalPayload((x,), parameter=True) for x in args)
            return VariantType((Case("Err", err), Case("Ok", ok)), open=False)


_NO_PAYLOAD = NoPayload()


class _Types:
    """Builds the type of each instance once, from its definition's nodes and its arguments."""

    def __init__(self, cost: LoadCost, copying: Mapping[int, Sequence[Spread]]) -> None:
        self.cost = cost
        self.copying = copying
        """The spreads that copy something in each record and variant, by the node's id."""
        self.instances: dict[tuple[object, ...], Instance] = {}
        """Every instance, by its definition and its arguments' keys."""
        self.numbers: dict[tuple[object, ...], int] = {}
        self.todo: dict[Instance, tuple[Def, tuple[_Key, ...]]] = {}
        """The instances not built yet."""
        self.found: list[Instance] = []
        """Every instance, in the order they were found."""
        self.secrets: list[tuple[SecretType, Def]] = []
        self.structs: list[_Struct] = []
        """Every record and variant built, each after those written inside it."""

    def number(self, key: _Key) -> _Key:
        return self.numbers.setdefault(key, len(self.numbers)) if isinstance(key, tuple) else key

    def instance(self, d: Def, args: tuple[Type, ...] = (), keys: tuple[_Key, ...] = ()) -> Instance:
        numbers = tuple(map(self.number, keys))
        if (known := self.instances.get((d, *numbers))) is not None:
            return known
        if args:
            pay(self.cost, d)
        inst = self.instances[(d, *numbers)] = Instance(d.definition, args)
        inst.stream = d.stream
        self.todo[inst] = d, numbers
        self.found.append(inst)
        return inst

    def finish(self, inst: Instance) -> None:
        """Builds `inst` and the types it only gives a name to, and sets what they stand for."""
        chain: list[Instance] = []
        while True:
            if (job := self.todo.pop(inst, None)) is None:
                resolved = inst.resolved
                break
            inst.body = _ANY if job[0].bad is not None else self.build(inst, *job)
            chain.append(inst)
            if not isinstance(inst.body, RefType):
                resolved = inst.body
                break
            inst = inst.body.instance
        for x in chain:
            x.resolved = resolved

    def build(self, inst: Instance, d: Def, keys: tuple[_Key, ...]) -> Type:
        at(self.cost, d)
        self.cost.step(d.entries)
        stack: list[tuple[Type, _Key]] = []

        def take(n: int) -> list[tuple[Type, _Key]]:
            parts = stack[len(stack) - n :]
            del stack[len(stack) - n :]
            return parts

        scope = d.unit.scope
        for n in d.decl.nodes:
            t: Type
            key: _Key
            match n:
                case NameNode(name):
                    if (to := scope.get(name)) is not None:
                        ref = self.instance(to)
                        t, key = ref.ref, ref
                    else:
                        t, key = _BUILTIN.get(name) or _STD[name], name
                case VarNode(name):
                    i = d.params[name]
                    t, key = inst.args[i], keys[i]
                case AppNode(name, args):
                    parts = take(len(args))
                    types, inner = tuple(t for t, _ in parts), tuple(k for _, k in parts)
                    if (to := scope.get(name)) is not None:
                        ref = self.instance(to, types, inner)
                        t, key = ref.ref, ref
                    elif name == "Stream":
                        t, key = parts[0]
                    else:
                        t = _prelude(name, types)
                        key = (name, *map(self.number, inner))
                        if isinstance(t, SecretType):
                            self.secrets.append((t, d))
                        elif isinstance(t, VariantType):
                            self.add_variant(t, t.cases)
                case RecordNode():
                    t = self.record(n, [t for t, _ in take(len(n.fields))], scope)
                    key = (id(n), *(keys[i] for i in d.occurring.get(id(n), ())))
                case VariantNode(cases=cases):
                    t = self.variant(n, [t for t, _ in take(sum(len(c.args) for c in cases))], scope)
                    key = (id(n), *(keys[i] for i in d.occurring.get(id(n), ())))
            stack.append((t, key))
        return stack[0][0]

    def record(self, n: RecordNode, types: list[Type], scope: Mapping[str, Def]) -> RecordType:
        own = [Field(f.key, f.optional, t, f.attributes) for f, t in zip(n.fields, types, strict=True)]
        fields: list[Field] = []
        for m in in_order(own, self.copying[id(n)]):
            if isinstance(m, Spread):
                copied = self.instance(scope[m.name]).resolved
                assert isinstance(copied, RecordType)
                fields += copied.fields
            else:
                fields.append(m)
        # Open or closed is decided here alone, never by what is spread in.
        t = RecordType(tuple(fields), closed=n.closed)
        self.structs.append(t)
        return t

    def variant(self, n: VariantNode, types: list[Type], scope: Mapping[str, Def]) -> VariantType:
        rest = iter(types)
        own = [Case(c.tag, _payload(c, tuple(next(rest) for _ in c.args)), c.attributes) for c in n.cases]
        cases: list[Case] = []
        for m in in_order(own, self.copying[id(n)]):
            if isinstance(m, Spread):
                copied = self.instance(scope[m.name]).resolved
                assert isinstance(copied, VariantType)
                cases += copied.cases
            else:
                cases.append(m)
        t = VariantType(tuple(cases), open=not n.closed)
        self.add_variant(t, own)
        return t

    def add_variant(self, t: VariantType, own: Iterable[Case]) -> None:
        """Lists a variant among the structures, after the arguments of its own cases: those of a copied case are
        listed already, once for all its copies (spec §14, "The work of loading")."""
        self.structs += [c.payload for c in own if isinstance(c.payload, PositionalPayload)]
        self.structs.append(t)

    def check_secrets(self) -> None:
        """A `Secret` directly around another, also through names, nests at most 4 levels (spec §14)."""
        depth: dict[int, int] = {}
        for start, d in self.secrets:
            chain: list[Type] = []
            t: Type = start
            while isinstance(t, SecretType) and id(t) not in depth:
                chain.append(t)
                t = t.item.instance.resolved if isinstance(t.item, RefType) else t.item
            self.cost.step(1 + len(chain))
            n = depth.get(id(t), 0)
            for x in reversed(chain):
                n = depth[id(x)] = n + 1
            if n > _MAX_SECRETS:
                d.fail("type-too-deep", f"Secrets nested directly deeper than {_MAX_SECRETS} levels", d.decl.pos)


def _payload(c: CaseNode, args: tuple[Type, ...]) -> Payload:
    if not args:
        return _NO_PAYLOAD
    if len(args) == 1:
        if isinstance(c.args[0], RecordNode) and isinstance(args[0], RecordType):
            return RecordPayload(args[0])
        # Never a record case, even where the argument given is a record (spec §15).
        return PositionalPayload(args, parameter=isinstance(c.args[0], VarNode))
    return PositionalPayload(args)


def at(cost: LoadCost, d: Def) -> None:
    """`d` is what is being loaded, where the meter's error is reported."""
    cost.fail, cost.pos = d.unit.fail, d.decl.pos


def pay(cost: LoadCost, d: Def) -> None:
    """Counts the entries of `d`, or of an instance of it, before it is made; a standard module's cost nothing."""
    if d.unit.is_standard:
        return
    cost.turn(d.definition.id, d.decl.name, d.paid)
    d.paid += d.entries
    if cost.add(d.entries):
        d.fail("schema-too-large", cost.reason(), d.decl.pos)


# ── types without a value (§14) ──────────────────────────────


def _reached(t: Type) -> Type | Instance:
    """`t`, or the instance a name stands for."""
    return t.instance if isinstance(t, RefType) else t


_Struct: TypeAlias = RecordType | VariantType | PositionalPayload
"""What needs values of its parts to have one. The arguments of a case are a structure of their own: a spread copies
the case and shares them, so they are looked at once, not again for each copy."""


def _parts(t: Type | Instance | PositionalPayload) -> Iterator[Type | Instance | PositionalPayload]:
    """What a type refers to directly."""
    match t:
        case Instance(body=body):
            yield _reached(body)
        case ArrayType(item) | MapType(item) | MaybeType(item) | SecretType(item):
            yield _reached(item)
        case RecordType(fields):
            yield from (_reached(f.type) for f in fields)
        case VariantType(cases):
            for c in cases:
                match c.payload:
                    case RecordPayload(record):
                        yield record
                    case PositionalPayload() as arguments:
                        yield arguments
                    case NoPayload():
                        pass
        case PositionalPayload(items):
            yield from map(_reached, items)
        case _:
            pass


def _needs(t: _Struct) -> Sequence[tuple[Type | PositionalPayload, ...]]:
    """What a value of `t` needs a value of: one of the tuples, each whole."""
    match t:
        case PositionalPayload(items):
            return [items]
        case RecordType(fields):
            return [tuple(f.type for f in fields if not f.optional)]
        case VariantType(cases, open=False):
            return [
                (c.payload.record,)
                if isinstance(c.payload, RecordPayload)
                else (c.payload,)
                if isinstance(c.payload, PositionalPayload)
                else ()
                for c in cases
            ]
        case _:
            return [()]


def _without_value(structs: Sequence[_Struct], instances: Iterable[Instance], cost: LoadCost) -> set[Instance]:
    """The instances that no finite value has and that lead back to themselves."""

    def known(t: Type | PositionalPayload) -> bool:
        while isinstance(t, SecretType | RefType):
            t = t.item if isinstance(t, SecretType) else t.instance.resolved
        return id(t) in having or not isinstance(t, _Struct)

    having: set[int] = set()
    left = list(structs)
    # In the order they were built most types are settled at once; what is left waits for what it needs.
    for _ in range(2):
        cost.step(sum(map(_size, left)))
        left = [t for t in left if not _settles(t, known, having)]
    if left:
        cost.step(2 * sum(map(_size, left)))
        _settle(left, having)
    empty = [i for i in instances if not known(i.ref)]
    if not empty:
        return set()
    nodes: dict[int, Type | Instance | PositionalPayload] = {}

    def edges(n: int) -> list[int]:
        parts = [(id(x), x) for x in _parts(nodes[n])]
        nodes.update(parts)
        return [i for i, _ in parts]

    nodes.update((id(i), i) for i in empty)
    component = components([id(i) for i in empty], edges, cost)
    size: dict[int, int] = {}
    for c in component.values():
        size[c] = size.get(c, 0) + 1
    return {i for i in empty if size[component[id(i)]] > 1}


def _size(t: _Struct) -> int:
    """A structure and its parts."""
    match t:
        case PositionalPayload(items):
            return 1 + len(items)
        case RecordType(fields):
            return 1 + len(fields)
        case VariantType(cases):
            return 1 + len(cases)


def _settles(t: _Struct, known: Callable[[Type | PositionalPayload], bool], having: set[int]) -> bool:
    if any(all(map(known, need)) for need in _needs(t)):
        having.add(id(t))
        return True
    return False


def _settle(left: Sequence[_Struct], having: set[int]) -> None:
    """Adds to `having` each type of `left` with a value: when the last one that a case or a record waits for has
    one, so has it."""
    waiting: dict[int, list[tuple[_Struct, list[int]]]] = {}
    ready: list[_Struct] = []

    def struct(t: Type | PositionalPayload) -> Type | PositionalPayload:
        while isinstance(t, SecretType | RefType):
            t = t.item if isinstance(t, SecretType) else t.instance.resolved
        return t

    for t in left:
        for need in _needs(t):
            open_ = [s for s in map(struct, need) if isinstance(s, _Struct) and id(s) not in having]
            count = [len(open_)]
            if not open_:
                ready.append(t)
            for s in open_:
                waiting.setdefault(id(s), []).append((t, count))
    while ready:
        t = ready.pop()
        if id(t) in having:
            continue
        having.add(id(t))
        for owner, count in waiting.pop(id(t), ()):
            count[0] -= 1
            if not count[0]:
                ready.append(owner)


# ── the whole ────────────────────────────────────────────────


@dataclass(slots=True)
class CompiledTypes:
    """The types of a schema's definitions."""

    instances: Mapping[Def, Instance]
    """The type of each definition without parameters."""
    checker: _Checker
    types: _Types

    def warnings(self, units: Iterable[Unit]) -> Iterator[list[RawWarning]]:
        """What a tool should point out in each file besides its attributes (spec §14), in no order."""
        empty = _without_value(self.types.structs, self.types.found, self.types.cost)
        recursive = {i.definition.id for i in empty}
        clashes: dict[int, str | None] = {}
        for unit in units:
            yield self.warnings_of(unit, recursive, clashes)

    def warnings_of(self, unit: Unit, recursive: Set[str], clashes: dict[int, str | None]) -> list[RawWarning]:
        """The warnings of one file. `recursive`: the ids of the types without a value; `clashes`: of the records looked
        at so far, by their nodes, the field that has no schema-based JSON form."""
        out: list[RawWarning] = []
        for d in unit.own.values():
            at(self.types.cost, d)
            self.types.cost.step(d.entries + len(d.spreads))
            old = deprecation(d.decl.attributes) is not None
            if d.definition.id in recursive:
                end = d.decl.name_pos + len(d.decl.name)
                message = partial(
                    "{} has no value: every one would hold another, without end".format, quote(d.decl.name)
                )
                out.append(RawWarning("uninhabited-type", message, d.decl.name_pos, end))
            for n in d.decl.nodes:
                match n:
                    case NameNode(name, pos) | AppNode(name, _, pos) if not old:
                        self.deprecated(unit, name, pos, out)
                    case RecordNode(spreads=spreads) | VariantNode(spreads=spreads):
                        for sp in spreads:
                            if not old:
                                self.deprecated(unit, sp.name, sp.pos, out)
                            self.dropped_rule(unit.scope[sp.name], sp, out)
                        for c in n.cases if isinstance(n, VariantNode) else ():
                            self.no_json(d, c, clashes, out)
                    case _:
                        pass
        return out

    def deprecated(self, unit: Unit, name: str, pos: int, out: list[RawWarning]) -> None:
        """A use of a deprecated type. Not in a deprecated definition: they go together."""
        used = unit.scope.get(name)
        if used is not None and deprecation(used.decl.attributes) is not None:
            message = partial(_note, name, used)
            out.append(RawWarning("deprecated", message, pos, pos + len(name)))

    def dropped_rule(self, d: Def, sp: Spread, out: list[RawWarning]) -> None:
        """A spread copies the cases of a type and not its rule."""
        found = self.checker.struct_of(d)
        if found is not None and found[1].decl.rule is not None and found[0] is found[1].decl.body:
            message = partial(
                "...{} copies the cases without the rule of the type: use the type in a payload to keep it".format,
                quote(sp.name),
            )
            out.append(RawWarning("spread-drops-rule", message, sp.pos, sp.pos + len(sp.name)))

    def no_json(self, d: Def, c: CaseNode, clashes: dict[int, str | None], out: list[RawWarning]) -> None:
        """A record case with a field `_tag` or `_args` has no schema-based JSON form (spec §16.3). The record is
        written in the case, by name, through aliases or applied (`Circle Disc`), never as a type parameter."""
        if len(c.args) != 1 or isinstance(c.args[0], VarNode):
            return
        head = self.checker.head_in(d, c.args[0])
        if head.secrets or not isinstance(head.node, RecordNode):
            return
        key = id(head.node)
        if key not in clashes:
            clashes[key] = next((f for f in self.checker.names[key] if f in ("_tag", "_args")), None)
        if (field_ := clashes[key]) is not None:
            message = partial(
                "{} has a field named {}, so it has no schema-based JSON form".format, quote(c.tag), field_
            )
            out.append(RawWarning("no-json-form", message, c.pos, c.pos + len(c.tag)))


def _note(name: str, used: Def) -> str:
    return deprecation_note(name, used.decl.attributes) or ""


def compile_types(defs: Sequence[Def], cost: LoadCost, *, runner: bool = False) -> CompiledTypes:
    """Checks the definitions of every file of a schema (spec §14), and builds their types."""
    checker = _Checker(defs, cost, runner)
    for d in defs:
        checker.attempt(d, checker.check)
    good = [d for d in defs if d.bad is None]
    while True:
        try:
            _check_growth(good, cost)
            break
        except HausSchemaFileError as e:
            if not runner or e.code == "step-budget":
                raise
            for d in good:
                if d.params:  # some of them grow: a batch runner compares none of them (rules/formats.md, Appendix A)
                    d.bad = e.code
            good = [d for d in good if d.bad is None]
    for d in good:
        checker.attempt(d, checker.find_head)
    order = [d for d in checker.spread_order() if d.bad is None]
    for d in order:
        checker.attempt(d, checker.count)
        if d.bad is None:
            pay(cost, d)
    for d in order:
        checker.attempt(d, checker.members_once)
    types = _Types(cost, checker.copying)
    instances = {d: types.instance(d) for d in defs if not d.params}
    for d in order:  # what a spread copies from is built before it
        if not d.params:
            types.finish(instances[d])
    for inst in types.found:  # which grows as instances are found
        types.finish(inst)
    types.check_secrets()
    return CompiledTypes(instances, checker, types)
