"""Schema files (`.schema.haus`, spec §14): read, resolve and check them.

    import std/time (Instant)            built in (spec §13.2)
    import @haus-fmt/money (Money)       a schema package, found by a ModuleResolver
    import ./common (Address)            a schema file next to this one
    type Comment = < Comment { author: String, at: Instant, replies: Array Comment } >

`parse_schema_file` loads the file and those it imports (`_Loader`; their syntax is in `_schema_syntax`), builds
their types (`_compiled`) and their rules (`_rulelang`). The result is a set of resolved types (`_types`) that
`haus.schema` turns into decoders. What a schema costs to load is counted before the work is done, and bounded (spec
§14, "The compiled schema and its cost"): `schema-too-large`. Errors are `HausSchemaFileError`, with the position in
the schema file.
"""

from __future__ import annotations

import re
from collections.abc import Iterable, Iterator, Mapping, Sequence
from dataclasses import dataclass
from functools import partial
from typing import Never, Protocol

from ._compiled import PRELUDE_GENERIC, CompiledTypes, Def, Unit, compile_types
from ._error_codes import ErrorCode
from ._errors import HausSyntaxError
from ._rulelang import Arg, CaseShape, FileRules, LoadCost, RuleDef, TypeInfo, load_rules
from ._schema_syntax import (
    FILE_PATH,
    PATH_NAME,
    AppNode,
    HausSchemaFileError,
    ImportDecl,
    Lines,
    NameNode,
    RawWarning,
    SchemaParser,
    TypeDecl,
    VariantNode,
    VarNode,
    escape,
    quote,
    without_attributes,
)
from ._std import STD_MODULES, STD_TIME, std_schema
from ._types import (
    ATTRIBUTES,
    BUILTINS,
    MAX_WARNINGS,
    ArrayType,
    Attribute,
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
    SchemaFile,
    SchemaWarning,
    SecretType,
    StdType,
    Type,
    VariantType,
    deprecation,
    deprecation_note,
    record_of,
)
from ._value import Value

__all__ = [
    "ATTRIBUTES",
    "BUILTINS",
    "FILE_PATH",
    "MAX_FILES",
    "MAX_WARNINGS",
    "PATH_NAME",
    "ArrayType",
    "Attribute",
    "BuiltinType",
    "Case",
    "Declarations",
    "Definition",
    "Field",
    "HausSchemaFileError",
    "Instance",
    "MapType",
    "MaybeType",
    "ModuleError",
    "ModuleResolver",
    "NoPayload",
    "Payload",
    "PositionalPayload",
    "RecordPayload",
    "RecordType",
    "RefType",
    "ResolvedModule",
    "SchemaFile",
    "SchemaWarning",
    "SecretType",
    "StdType",
    "Type",
    "VariantType",
    "compile_report",
    "declarations",
    "deprecation",
    "deprecation_note",
    "escape",
    "parse_rules_file",
    "parse_schema_file",
    "parse_std_module",
    "quote",
    "read_rules_file",
    "record_of",
    "without_attributes",
]

_MOVED_MODULES = {"std/money": "@haus-fmt/money"}
_MOVED_PACKAGES = {"@haus-fmt/uuid": "std/uuid"}
"""Former packages whose types are in a standard module now (spec §13.2): a hint when no package of the name is
given."""
MAX_FILES = 256
"""The schema files in one schema, the root included (spec §13.3)."""


# ── imports ──────────────────────────────────────────────────


@dataclass(frozen=True, slots=True)
class ResolvedModule:
    """A schema file found for an import."""

    key: str
    """Unique for each file (e.g. its absolute path); passed back as `from_key` for its own imports."""
    id: str
    """The file's identity: `@haus-fmt/money@1` for a package's schema, `./` and the path from the root without
    `.schema.haus` for other files (`./billing/order`, spec §13.3)."""
    text: str
    version: str | None = None
    """The package version (semver), checked against an `@major` in the import."""
    path: str | None = None
    """Where the file is, for messages (such as its path relative to the build's root); by default `key`."""


class ModuleResolver(Protocol):
    """Finds the schema files imports name, when the schema is built (never while data is parsed, §9.2)."""

    def resolve(self, module: str, from_key: str | None) -> ResolvedModule:
        """`module` as written without `@major` (`@haus-fmt/money`, `./common`), imported by `from_key`.

        Raise an exception with a readable message when it can't be found (code
        `import-not-found`), or a `ModuleError` for another code.
        """
        ...


class ModuleError(Exception):
    """An error a resolver raises for a code other than `import-not-found`.

    `package-path`: a file outside its package; `package-manifest`: a broken
    manifest; `duplicate-package`: two packages with one name (spec §13.3).
    The message never quotes a file the resolver refused to read.
    """

    def __init__(self, code: ErrorCode, message: str) -> None:
        super().__init__(message)
        self.code: ErrorCode = code


def _listed(names: Iterable[str]) -> str:
    """Up to ten names, each as a message quotes it, and how many there are if there are more."""
    ns = list(names)
    shown = ", ".join(map(quote, ns[:10]))
    return shown if len(ns) <= 10 else f"{shown}, … ({len(ns)})"


_MAX_RESOLVER_MESSAGE = 4096
"""The characters shown of a resolver's own message, which may name several files."""
_PACKAGE_OR_FILE = re.compile(r"@[^/]+/|\.\.?/")
_PACKAGE_IMPORT = re.compile(r"(@[a-z0-9][a-z0-9._-]*+(?<!\.)/[a-z0-9][a-z0-9._-]*+(?<!\.))(?:@([0-9]+))?")
"""A package import, its name in lowercase (neither part ends in a dot) and its major version (spec §13.3)."""
_PACKAGE_ID = re.compile(r"(@[^@/]+/[^@/]+)@[0-9]+")
"""The id of a package's schema, `@org/name@major`, with the package's name."""


@dataclass(frozen=True, slots=True)
class _Place:
    """Where a file is imported: its errors are reported at the import in the file the build started from, with the
    place in each file on the way (spec §13.3, "Imports")."""

    text: str
    importer: _Place | None = None
    module: str = ""
    """The module as the importer writes it, for messages."""
    pos: int = 0
    """The place of the import in the importer's text."""

    def fail(
        self,
        code: ErrorCode,
        reason: str,
        pos: int,
        *,
        hint: str | None = None,
        expected: str | None = None,
        found: str | None = None,
    ) -> Never:
        chain: list[str] = []
        place = self
        while place.importer is not None:
            at = HausSyntaxError.at(place.text, pos, code, reason)
            chain.append(f"{place.module} ({at.line}:{at.column}): ")
            place, pos = place.importer, place.pos
        at = HausSyntaxError.at(place.text, pos, code, reason)
        reason = "".join(reversed(chain)) + reason
        raise HausSchemaFileError(
            reason, at.offset, at.line, at.column, code, hint=hint, expected=expected, found=found
        )


@dataclass(slots=True)
class _File:
    """A schema file whose imports are being loaded."""

    unit: Unit
    place: _Place
    key: str | None
    types: list[TypeDecl]
    imports: Iterator[ImportDecl]
    waits_for: ImportDecl | None = None
    """The import whose file is being loaded."""


class _Loader:
    """Loads a schema's files, each once and after those it imports."""

    def __init__(self, resolver: ModuleResolver | None, *, runner: bool = False) -> None:
        self.resolver = resolver
        self.runner = runner
        """A batch runner's reading (rules/formats.md, Appendix A): imports read for their syntax only, a type defined
        twice and `closed < >` with a rule left to the rule checks (`rule-invalid`)."""
        self.loaded: list[Unit] = []
        """Every file, once loaded, the files it imports before it."""
        self.files = 0
        """The schema files so far (spec §13.3, packages.limits.schema-files)."""
        self.units: dict[str, Unit] = {}
        self.open: list[_File] = []
        """The files being loaded, each imported by the one before it."""
        self.open_keys: set[str] = set()
        self.packages: dict[str, ResolvedModule] = {}
        """The package with each name: one schema reaches one package per name."""

    def load(self, text: str, key: str | None, id: str | None) -> Unit:
        """The file a build starts from, and every file it reaches."""
        root = self.start(_Place(text), key, id)
        while self.open:
            file = self.open[-1]
            if file.waits_for is not None:
                self.import_names(file.unit, file.waits_for, self.loaded[-1])
                file.waits_for = None
            for imp in file.imports:
                if (dep := self.imported(file, imp)) is None:
                    file.waits_for = imp
                    break
                self.import_names(file.unit, imp, dep)
            else:
                for decl in file.types:
                    self.define(file.unit, decl)
                self.open.pop()
                self.open_keys.discard(file.key or "")
                self.loaded.append(file.unit)
        return root

    def start(self, place: _Place, key: str | None, id: str | None, *, standard: bool = False) -> Unit:
        """Reads a file and puts it among those being loaded. A `standard` module, built in, is none of the
        schema's files."""
        if not standard:
            if self.files >= MAX_FILES:
                place.fail("too-many-files", f"more than {MAX_FILES} schema files are imported", 0)
            self.files += 1
        parser = SchemaParser(place.text, place.fail, runner=self.runner)
        imports, types = parser.parse_file()
        unit = Unit(place.importer is None, id, place.text, place.fail, parser.warnings, items=parser.items)
        unit.is_standard = standard
        if key is not None:
            self.units[key] = unit
        self.open.append(_File(unit, place, key, types, iter(imports if not self.runner else ())))
        self.open_keys.add(key or "")
        return unit

    def imported(self, file: _File, imp: ImportDecl) -> Unit | None:
        """The file `imp` names, or None once it is found and has to be loaded first."""
        fail, module = file.unit.fail, imp.module
        if module.startswith("std/"):
            if module not in STD_MODULES:
                moved = _MOVED_MODULES.get(module)
                fail(
                    "unknown-module",
                    f"{module} is no longer a standard module; it is the package {moved}: import {moved}"
                    f" ({_listed(n for n, _ in imp.names)})"
                    if moved
                    else f"unknown standard module {escape(module)} (there is {', '.join(STD_MODULES)})",
                    imp.pos,
                )
            if module == STD_TIME:
                return _STD_TIME_UNIT
            key = f"\0{module}"
            if (cached := self.units.get(key)) is None:
                self.start(_Place(std_schema(module), file.place, module, imp.pos), key, module, standard=True)
            return cached
        if not _PACKAGE_OR_FILE.match(module):
            fail(
                "unknown-module",
                f"unknown module {escape(module)}: import std/…, a package @org/name or a file ./name",
                imp.pos,
            )
        if module.startswith("@") and not _PACKAGE_IMPORT.fullmatch(module):
            fail(
                "unknown-module",
                f"unknown module {escape(module)}: a package name is @org/name in lowercase (a-z, 0-9, -, ., _;"
                " no dot at the end)",
                imp.pos,
            )
        r = self.resolve(file, imp)
        # The entry file by its key, or a file with its id (spec §13.3, "Identity").
        if r.key in self.open_keys or (module.startswith(".") and r.id == self.open[0].unit.id):
            fail("import-cycle", f"import cycle: {escape(module)} imports this file again", imp.pos)
        if (cached := self.units.get(r.key)) is None:
            self.start(_Place(r.text, file.place, escape(module), imp.pos), r.key, r.id)
        return cached

    def resolve(self, file: _File, imp: ImportDecl) -> ResolvedModule:
        fail, shown = file.unit.fail, escape(imp.module)
        if self.resolver is None:
            fail(
                "import-unavailable",
                f"can't import {shown}: no module resolver (only std modules can be imported here)",
                imp.pos,
            )
        package = _PACKAGE_IMPORT.fullmatch(imp.module)
        module, major = (package[1], package[2]) if package else (imp.module, None)
        try:
            r = self.resolver.resolve(module, file.key)
        except Exception as e:  # the resolver's own errors, reported at the import
            code: ErrorCode = e.code if isinstance(e, ModuleError) else "import-not-found"
            moved = _MOVED_PACKAGES.get(module) if code == "import-not-found" else None
            fail(
                code,
                f"can't import {shown}: {quote(str(e), _MAX_RESOLVER_MESSAGE)}",
                imp.pos,
                hint=None
                if moved is None
                else f"{module} is no longer a package: its types are in the standard module {moved} (spec §13.2);"
                f" import {moved} ({_listed(n for n, _ in imp.names)})",
            )
        # Major versions compare as text: `@18446744073709551616` is valid, and no package has it.
        if major is not None and r.version is not None and r.version.split(".")[0] != major:
            fail(
                "import-version",
                f"{shown} wants major version {quote(major)}, but version {quote(r.version)} was found",
                imp.pos,
            )
        if r.version is not None and (named := _PACKAGE_ID.fullmatch(r.id)):
            seen = self.packages.setdefault(named[1], r)
            if seen.key != r.key:
                fail(
                    "duplicate-package",
                    f"{shown}: two packages are called {quote(named[1])}: {quote(seen.version or '?')}"
                    f" ({escape(seen.path or seen.key)}) and {quote(r.version)} ({escape(r.path or r.key)});"
                    " install one copy",
                    imp.pos,
                )
        return r

    def import_names(self, unit: Unit, imp: ImportDecl, dep: Unit) -> None:
        has = dep.std if dep is _STD_TIME_UNIT else dep.own
        for name, pos in imp.names:
            if name not in has:
                listed = f" (it has {_listed(has)})" if has else ""
                unit.fail("unknown-import", f"{escape(imp.module)} has no type {quote(name)}{listed}", pos)
            if name in unit.std or name in unit.scope:
                unit.fail("duplicate-import", f"{quote(name)} is imported twice", pos)
            if dep is _STD_TIME_UNIT:
                unit.std[name] = name
            else:
                unit.scope[name] = dep.own[name]

    def define(self, unit: Unit, decl: TypeDecl) -> None:
        name, fail = decl.name, unit.fail
        if name in unit.own:
            if self.runner:
                return  # rule-invalid, at its place among the rule checks
            fail("duplicate-type", f"type {quote(name)} is defined twice", decl.pos)
        if name in unit.scope or name in unit.std:
            fail("duplicate-type", f"type {quote(name)} is already imported", decl.pos)
        if name in BUILTINS or name in PRELUDE_GENERIC:
            fail("redefine-prelude", f"{name} is a prelude type and can't be redefined", decl.pos)
        seen: set[str] = set()
        for p, pos in decl.params:
            if p.startswith("_"):
                fail("invalid-parameter", f"type parameter {quote(p)} must start with a lowercase letter", pos)
            if p in seen:
                fail("invalid-parameter", f"parameter {quote(p)} appears twice", pos)
            seen.add(p)
        unit.own[name] = unit.scope[name] = Def.of(decl, unit)


_STD_TIME_UNIT = Unit(
    False, STD_TIME, "", _Place("").fail, [], std={name: name for name in STD_MODULES[STD_TIME]}, is_standard=True
)
"""`std/time` as files import it: its types are the binding's own (`StdType`), not read from its text."""


# ── the whole check ──────────────────────────────────────────


class _Checker:
    """Loads every file, builds their types and compiles their rules (spec §13.3, §14)."""

    def __init__(self, resolver: ModuleResolver | None, *, runner: bool = False, limited: bool = True) -> None:
        self.runner = runner
        self.core_error: ErrorCode | None = None
        """In a batch runner, the code of the first error of core §14, which it doesn't report when loading."""
        self.loader = _Loader(resolver, runner=runner)
        self.cost = LoadCost(0, _Place("").fail, limited=limited)
        """What the schema costs to load: one budget for every file, each once (spec §14)."""
        self.rules: list[tuple[Unit, FileRules]] = []
        """The rules of each file."""

    def check(self, text: str, key: str | None, id: str | None) -> SchemaFile:
        root = self.loader.load(text, key, id)
        units = self.loader.loaded
        self.cost.characters = sum(len(u.text) for u in units)
        types = compile_types([d for u in units for d in u.own.values()], self.cost, runner=self.runner)
        self.core_error = next((d.bad for d in root.own.values() if d.bad is not None), None)
        shapes = _Shapes(types, self.cost)
        for unit in units:
            budget = LoadCost(len(unit.text), unit.fail, limited=False) if unit.is_standard else self.cost
            self.rules.append((unit, load_rules(self.definitions(unit, types, shapes), unit.fail, budget)))
        steps: dict[tuple[str, tuple[int, ...]], int] = {}
        for _, rules in self.rules:
            steps.update(rules.own_steps)
        for _, rules in self.rules:
            rules.add_nested_steps(steps, self.cost)
        imported = [u for u in units if u is not root and not u.is_standard]
        (warnings, *others), left_out = (((),), 0) if self.runner else _warnings([root, *imported], types)
        return SchemaFile(
            tuple(d.definition for d in root.own.values()),
            dict(root.std),
            {name: d.definition for name, d in root.scope.items() if d.unit is not root},
            id,
            warnings,
            {name: types.instances[d] for name, d in root.scope.items() if d in types.instances},
            {rule.type: rule for _, rules in self.rules for rule in rules.compiled},
            {u.id or "": w for u, w in zip(imported, others, strict=False) if w},
            left_out,
            self.cost.again(_Place("").fail),
            frozenset(d.definition.id for u in units for d in u.own.values()),
        )

    def definitions(self, unit: Unit, types: CompiledTypes, shapes: _Shapes) -> list[TypeInfo | RuleDef]:
        """A file's definitions in source order, each type's with what its rule needs to know of it."""

        def info(decl: TypeDecl) -> TypeInfo:
            d = unit.own[decl.name]
            inst = types.instances.get(d)
            own = frozenset(c.tag for c in decl.body.cases) if isinstance(decl.body, VariantNode) else frozenset[str]()
            return TypeInfo(
                decl.name,
                d.definition.id,
                decl.pos,
                decl.rule,
                bool(decl.params),
                decl.direct_variant,
                own,
                shapes.cases(inst) if inst is not None and decl.rule is not None else {},
                partial(shapes.example_problem, inst),
                d.decl is not decl,
                self.undefined_name(decl, unit) if self.runner and decl.rule is not None else None,
                d.paid,
            )

        return [info(item) if isinstance(item, TypeDecl) else item for item in unit.items]

    def undefined_name(self, decl: TypeDecl, unit: Unit) -> str | None:
        """In a batch runner, the first type name `decl`'s shape reaches that its file lacks, or a parameter a type
        doesn't have (`closed < T tring >`) (rules.md App. A)."""
        decls, seen = [decl], set[str]()
        while decls:
            current = decls.pop()
            params = {p for p, _ in current.params}
            for n in current.nodes:
                match n:
                    case VarNode(name):
                        if name not in params:
                            return name
                        continue
                    case NameNode(name) | AppNode(name):
                        names: Sequence[str] = (name,)
                    case _:
                        names = [sp.name for sp in n.spreads]
                for name in names:
                    if (d := unit.scope.get(name)) is not None:
                        if name not in seen:
                            seen.add(name)
                            decls.append(d.decl)
                    elif name not in BUILTINS and name not in PRELUDE_GENERIC:
                        return name
        return None

    def report(self) -> list[str]:
        """The compile report of the schema checked (test-suite/rules/formats.md, Appendix B)."""
        cost = self.cost
        out = [f"cost {cost.total} {cost.entries} {cost.pairs}"]
        for unit, rules in self.rules:
            if not unit.is_standard:
                for d in unit.own.values():
                    out.append(f"type {d.definition.id} {d.entries} {rules.operations.get(d.definition.id, 0)}")
                out += rules.report("" if unit.id is None else f"{unit.id}#")
        return sorted(out, key=str.encode)


class _Shapes:
    """What rules need to know of the shapes of types."""

    def __init__(self, types: CompiledTypes, cost: LoadCost) -> None:
        from ._decode import Builder

        self.definitions = {inst: d for d, inst in types.instances.items()}
        self.builder = Builder({}, None, cost.step)
        """The decoders of the shapes, for examples: rules not applied."""

    def cases(self, inst: Instance) -> Mapping[str, CaseShape]:
        body = inst.body
        return {c.tag: self.case(c.payload) for c in body.cases} if isinstance(body, VariantType) else {}

    def case(self, p: Payload) -> CaseShape:
        match p:
            case NoPayload():
                return CaseShape(None)
            case PositionalPayload(items) if p.record is None:
                return CaseShape(tuple(map(self.arg, items)))
            case _:
                return CaseShape((Arg(None),))

    def arg(self, t: Type) -> Arg:
        match t:
            case BuiltinType(name):
                return Arg(name)
            case ArrayType():
                return Arg("Array")
            case MapType():
                return Arg("Map")
            case RefType(inst):
                return Arg(None, partial(self.single_case, inst))
            case _:
                return Arg(None)

    def single_case(self, inst: Instance) -> tuple[str, str, CaseShape] | None:
        """The one case of a type name defined directly as a closed variant with exactly one case (rules.md §4.2):
        the type's id, the tag and its shape."""
        if (d := self.definitions.get(inst)) is None or not d.decl.direct_variant:
            return None
        match inst.body:
            case VariantType((case,), open=False):
                return d.definition.id, case.tag, self.case(case.payload)
            case _:
                return None

    def example_problem(self, inst: Instance | None, value: Value) -> str | None:
        """Why `value` is no value of the type's shape, rules not applied (rules.md §4.4), or None."""
        from ._decode import decode
        from ._errors import HausDecodeError
        from ._limits import DEFAULT_LIMITS

        if inst is None:
            return "no shape"
        try:
            decode(self.builder.build(inst), value, DEFAULT_LIMITS)
        except HausDecodeError as e:
            return e.reason
        return None


def _warnings(units: Sequence[Unit], types: CompiledTypes) -> tuple[list[tuple[SchemaWarning, ...]], int]:
    """The warnings about each file, in source order, the first `MAX_WARNINGS` of all, and how many more there are
    (spec §14). Only what is reported gets its message and its place."""
    out: list[tuple[SchemaWarning, ...]] = []
    room, left_out = MAX_WARNINGS, 0
    for unit, found in zip(units, types.warnings(units), strict=True):
        raw: list[RawWarning] = [*unit.warnings, *found]
        shown = sorted(raw, key=lambda w: w.pos)[:room]
        room -= len(shown)
        left_out += len(raw) - len(shown)
        lines = Lines(unit.text) if shown else None
        out.append(
            tuple(SchemaWarning(w.kind, w.message(), w.pos, w.end, *lines.place(w.pos)) for w in shown) if lines else ()
        )
    return out, left_out


MAX_SCHEMA_SIZE = 1024 * 1024
"""A schema's text, given in code or in a file, is at most 1 MiB as UTF-8 (spec §13.3, `file-too-large`)."""


def check_size(text: str, what: str = "the schema") -> None:
    """`file-too-large` for a schema's text of more than 1 MiB as UTF-8, given in code or in a file (spec §13.3)."""
    if len(text) * 4 > MAX_SCHEMA_SIZE and len(text.encode("utf-8", "surrogatepass")) > MAX_SCHEMA_SIZE:
        raise HausSchemaFileError(f"{what} is larger than {MAX_SCHEMA_SIZE // 1024} KiB", 0, 1, 1, "file-too-large")


def parse_schema_file(
    text: str, *, resolver: ModuleResolver | None = None, key: str | None = None, id: str | None = None
) -> SchemaFile:
    """Parse and check a schema file and the files it imports (spec §13.3, §14).

    `resolver` finds imported packages and files (without one, only std modules can be
    imported); `key` is the root file's key for it (e.g. its path), and `id` its identity.
    Raises `HausSchemaFileError`; the text is at most 1 MiB (`file-too-large`).
    """
    check_size(text)
    return _Checker(resolver).check(text, key, id)


def parse_std_module(module: str) -> SchemaFile:
    """A standard module's own schema, which no budget counts (spec §14)."""
    return _Checker(None, limited=False).check(std_schema(module), None, module)


def compile_report(
    text: str, *, resolver: ModuleResolver | None = None, key: str | None = None, id: str | None = "./schema"
) -> list[str]:
    """What a schema costs to load and its rules to check, line by line, for comparing two implementations
    (test-suite/rules/formats.md, Appendix B); `error CODE` for one that doesn't load.

    >>> compile_report("type P = { x: Int, y: Int }")
    ['cost 160 5 0', 'type ./schema#P 5 0']
    """
    checker = _Checker(resolver)
    try:
        check_size(text)
        checker.check(text, key, id)
    except HausSchemaFileError as e:
        return [f"error {e.code}"]
    return checker.report()


@dataclass(frozen=True, slots=True)
class Declarations:
    """What a schema file imports and defines, read without checking it (for reading its relative files, and for
    a package's `rules` field, packages.md §4)."""

    imports: tuple[str, ...]
    """The modules imported, as written."""
    types: Mapping[str, tuple[int, bool]]
    """Each type defined: its number of parameters, and whether it is a `Stream`."""


def declarations(text: str) -> Declarations | None:
    """The imports and type definitions of a schema file, or None for one that doesn't parse (checking it
    reports why)."""
    try:
        imports, types = SchemaParser(text, _Place(text).fail).parse_file()
    except HausSchemaFileError:
        return None
    stream = {d.name for d in types if isinstance(d.body, AppNode) and d.body.head == "Stream"}
    return Declarations(tuple(i.module for i in imports), {d.name: (len(d.params), d.name in stream) for d in types})


def read_rules_file(text: str) -> tuple[SchemaFile, ErrorCode | None]:
    """Read a rules file as a batch runner does (rules/formats.md, Appendix A): a schema file whose imports are read for
    their syntax only, where a type defined twice and `closed < >` with a rule are the rule checks' errors
    (`rule-invalid`), and whose errors of core §14 aren't reported: the file, and the first such error's code (its
    types don't compile). Raises `HausSchemaFileError`."""
    checker = _Checker(None, runner=True)
    file = checker.check(text, None, None)
    return file, checker.core_error


def parse_rules_file(text: str) -> SchemaFile:
    """`read_rules_file`'s file."""
    return read_rules_file(text)[0]
