"""The parser, the canonical writer and the decoder take time linear in the input (spec §7, §9.8),
as go/linear_test.go checks for Go: a duplicate-key check that scans a list, rereading the text
from every error, or copying a container at every level would make crafted inputs quadratic.

Each case runs at n / 4 and at 4n; linear time grows about 16x, quadratic 256x, and the test asks for
less than 64x: caches alone make linear work look up to twice as slow at the larger size, so the limit
is far from both. The best of a few runs of each counts, and a busy machine gets a few more tries.
"""

from __future__ import annotations

import gc
import time
from collections.abc import Callable

import pytest

import haus
from haus import Limits, Record, String, Value, Variant
from haus._scan import quote_for_message
from haus._value import array_unchecked, variant_unchecked
from haus.schema import Nothing, compile_schema, parse_schema_file

RUNS = 5
TRIES = 4
MIN_RUN = 0.020
"""The shortest time one measured run lasts, in seconds."""
DEEP = Limits(max_depth=haus.MAX_SUPPORTED_DEPTH)


def fastest(f: Callable[[], object]) -> float:
    """The shortest time per call of `f` over `RUNS` runs, with the garbage collector off as `timeit`
    has it: a collection during a run costs time for every object alive, not for the work being timed.

    Each run starts after a collection, and repeats the call until it lasts at least `MIN_RUN`: a clock
    that ticks coarsely (Windows) would measure a fast call as 0 and make any ratio huge.
    """
    best = float("inf")
    collecting = gc.isenabled()
    gc.disable()
    try:
        for _ in range(RUNS):
            gc.collect()
            calls, start = 0, time.perf_counter()
            while calls == 0 or time.perf_counter() - start < MIN_RUN:
                f()
                calls += 1
            best = min(best, (time.perf_counter() - start) / calls)
    finally:
        if collecting:
            gc.enable()
    return best


def assert_linear(n: int, work: Callable[[int], Callable[[], object]]) -> None:
    small, large = work(n // 4), work(4 * n)
    # Warm up both sizes: caches (of key texts, compiled patterns) are filled before anything is timed.
    small()
    large()
    ratio = 0.0
    for _ in range(TRIES):
        ratio = fastest(large) / max(fastest(small), 1e-6)
        if ratio < 64:
            return
    pytest.fail(f"16x the input took {ratio:.1f}x the time")


def joined(n: int, open_: str, close: str, entry: Callable[[int], str]) -> str:
    return open_ + ", ".join(map(entry, range(n))) + close


def parsing(text: str, limits: Limits = haus.DEFAULT_LIMITS) -> Callable[[], object]:
    return lambda: haus.parse_all(text, limits=limits)


def failing(text: str) -> Callable[[], object]:
    """Text that is valid up to its very end: the error is found after the whole text is read twice."""

    def run() -> None:
        with pytest.raises(haus.HausSyntaxError):
            haus.parse_all(text)

    return run


PARSE_CASES: dict[str, tuple[int, Callable[[int], str], Limits]] = {
    "many keys": (5_000, lambda n: joined(n, "{ ", " }", lambda i: f"k{i}: {i}"), haus.DEFAULT_LIMITS),
    "keys alike": (5_000, lambda n: joined(n, "{ ", " }", lambda i: f"{'a' * 40}{i:08}: 1"), haus.DEFAULT_LIMITS),
    "many small records": (
        2_000,
        lambda n: joined(n, "[", "]", lambda i: f'{{ a: {i}, b: "x", c: None, d: Some([1, 2]) }}'),
        haus.DEFAULT_LIMITS,
    ),
    "long string": (50_000, lambda n: '"' + "abc\\n\\u{1F600}é" * (n // 10) + '"', haus.DEFAULT_LIMITS),
    "deep nesting": (100, lambda n: "[" * n + "]" * n, DEEP),
    "deep payloads": (100, lambda n: "Some(" * n + "1" + ")" * n, DEEP),
    "many short values": (10_000, lambda n: joined(n, "[", "]", lambda i: str(i % 10)), haus.DEFAULT_LIMITS),
    "comments": (2_000, lambda n: joined(n, "[", "]", lambda i: f"/* {i} */ {i} // x\n"), haus.DEFAULT_LIMITS),
}


@pytest.mark.parametrize("name", PARSE_CASES)
def test_parse_is_linear(name: str) -> None:
    n, text, limits = PARSE_CASES[name]
    assert_linear(n, lambda n: parsing(text(n), limits))


ERROR_CASES: dict[str, Callable[[int], str]] = {
    "unclosed": lambda n: joined(n, "[", "", lambda i: f'{{ a: {i}, b: "x" }}'),
    "duplicate key at the end": lambda n: joined(n, "{ ", ", k0: 1 }", lambda i: f"k{i}: {i}"),
}


@pytest.mark.parametrize("name", ERROR_CASES)
def test_errors_are_found_in_linear_time(name: str) -> None:
    assert_linear(2_000, lambda n: failing(ERROR_CASES[name](n)))


STREAM_CASES: dict[str, tuple[str, str]] = {
    "empty arrays": ("[", "[],"),
    "small records": ("[", '{ a: "x", b: [1, T(2)] },'),
    "deep": ("", "[1, "),
    "deeper than a run skips": ("[", "[[[[[1]]]]],"),
    "brackets before a comment": ("[", "[ [ [ x /* /* */ */ ] ] ],"),
    "empty strings": ("[", '"",'),
    "escapes": ("[", '"\\"\\\\",'),
    "one long string of escapes": ('"', "\\\\"),
    "byte strings": ("[", 'x"00",'),
    "block strings": ("[", '"""\n a "" \\"\n""",'),
    "words with an x": ("[", 'Tax"a",'),
}


@pytest.mark.parametrize("name", STREAM_CASES)
def test_the_stream_scanner_is_linear(name: str) -> None:
    """Finding the commas between values, in one value that never ends: nothing is parsed."""
    start, unit = STREAM_CASES[name]

    def scanning(n: int) -> Callable[[], object]:
        chunk = unit * n
        return lambda: haus.StreamReader().push(start + chunk)

    assert_linear(2_000, scanning)


def test_canonical_is_linear() -> None:
    def record(n: int) -> Value:
        return Record({f"key {i}": String("a\tb") for i in range(n)})

    def nested(n: int) -> Value:
        """Deeper than a constructor builds (spec §7): made as the encoders make values."""
        v: Value = haus.Array(())
        for _ in range(n):
            v = variant_unchecked("Some", (array_unchecked((v,)),))
        return v

    assert_linear(5_000, lambda n: (lambda v: lambda: haus.canonical(v))(record(n)))
    assert_linear(1_000, lambda n: (lambda v: lambda: haus.canonical(v))(nested(n)))


def test_schema_warnings_are_linear() -> None:
    """Each warning's line and column come from an index of the lines, not from counting from the start."""

    def compiling(n: int) -> Callable[[], object]:
        # A long comment before them: each place is far from the start.
        text = "/*" + "x" * (1_000 * n) + "*/\n" + "".join(f'@since{i}("1") type T{i} = Int\n' for i in range(n))
        return lambda: parse_schema_file(text).warnings

    assert_linear(250, compiling)


def _type(name: str, conditions: str, binder: str = "s", argument: str = "String", value: str = '""') -> str:
    rule = f'  by "x"\n  where {name}({binder}): {conditions}\n  ok {name}({value})\n  bad {name}({value})\n'
    return f"type {name} = closed < {name} {argument} >\n{rule}"


def _each(n: int, line: Callable[[int], str], between: str = "") -> str:
    return between.join(map(line, range(n)))


SCHEMAS: dict[str, tuple[int, Callable[[int], str]]] = {
    "names, the last first": (2000, lambda n: _each(n, lambda i: f"type A{i} = A{i + 1}\n") + f"type A{n} = Int"),
    "names used": (
        1000,
        lambda n: (
            _each(n, lambda i: f"type A{i + 1} = A{i}\ntype U{i} = {{ x: A{n}, y: Array A{n} }}\n")
            + "type A0 = { z: Int }"
        ),
    ),
    "records in records": (1000, lambda n: "type R0 = Int\n" + _each(n, lambda i: f"type R{i + 1} = {{ x: R{i} }}\n")),
    "spreads that double": (
        500,
        lambda n: (
            "type R0 = { x: Int }\n" + _each(n, lambda i: f"type R{i + 1} = {{ a: {{ ...R{i} }}, b: {{ ...R{i} }} }}\n")
        ),
    ),
    "generics around generics": (
        500,
        lambda n: (
            "type P a b = { x: a, y: b }\ntype F0 a = { z: a }\n"
            + _each(n, lambda i: f"type F{i + 1} a = F{i} (P a a)\n")
            + f"type Root = F{n} Int"
        ),
    ),
    "a long name spread often": (
        250,
        lambda n: f'type R = {{ "{"k" * 200 * n}": Int }}\n' + _each(n, lambda i: f"type S{i} = {{ ...R }}\n"),
    ),
    "a case of many arguments spread often": (
        500,
        lambda n: (
            f"type V = < A {_each(n, lambda i: 'Int', ' ')} >\n"
            + _each(n, lambda i: f"type S{i} = < ...V | B S{i} >\n")
            + "type K = Secret Int\n"
        ),
    ),
    "types without a value": (
        1000,
        lambda n: _each(n, lambda i: f"type E{i} = {{ next: E{(i + 1) % n}, n: Int }}\n"),
    ),
    "functions, the next calling the one before": (
        1000,
        lambda n: (
            "fn f0(x) = x\n" + _each(n, lambda i: f"fn f{i + 1}(x) = f{i}(x)\n") + _type("T", f"f{n}(len(s)) > 0")
        ),
    ),
    "a function for each condition": (
        500,
        lambda n: (
            _each(n, lambda i: f"fn f{i}(x) = x + {i}\n") + _each(n, lambda i: _type(f"T{i}", f"f{i}(len(s)) > 0"))
        ),
    ),
    "functions and the conditions of one pattern": (
        1000,
        lambda n: (
            _each(n, lambda i: f"fn f{i}(x) = x + {i}\n")
            + 'pattern p = {a: ""} where '
            + _each(n, lambda i: f"f{i}(len(a)) >= 0", ", ")
        ),
    ),
    "captures and the conditions of one pattern": (
        1000,
        lambda n: (
            "pattern p = "
            + _each(n, lambda i: f'{{c{i}: ""}} ')
            + '"a" where '
            + _each(n, lambda i: f"len(c{i}) <= 0", ", ")
        ),
    ),
    "an `is` with a capture for each condition": (
        1000,
        lambda n: _type("T", _each(n, lambda i: f"s is {{c{i}: lower}}", ", ")),
    ),
    "patterns, the next naming the one before": (
        1000,
        lambda n: 'pattern p0 = "a"\n' + _each(n, lambda i: f"pattern p{i + 1} = p{i}\n") + _type("T", f"s is p{n}"),
    ),
    "names nothing reads": (
        1000,
        lambda n: _type(
            "T",
            "len(s0) > 0",
            _each(n, lambda i: f"s{i}", ", "),
            _each(n, lambda i: "String", " "),
            _each(n, lambda i: '""', ", "),
        ),
    ),
    "instances of a type with spreads of no field": (
        1000,
        lambda n: (
            f"type E = {{}}\ntype G a = {{ {'...E, ' * n}x: a }}\n"
            + _each(n, lambda i: f"type A{i} = G B{i}\ntype B{i} = Int\n")
        ),
    ),
    "instances of a type with spreads of no case": (
        1000,
        lambda n: (
            f"type E = < >\ntype G a = < {'...E | ' * n}X a >\n"
            + _each(n, lambda i: f"type A{i} = G B{i}\ntype B{i} = Int\n")
        ),
    ),
    "parameters, each in a case of its own": (
        1000,
        lambda n: f"type G {_each(n, lambda i: f'p{i}', ' ')} = < {_each(n, lambda i: f'C{i} p{i}', ' | ')} >\n",
    ),
    "calls in an argument that isn't needed": (
        1000,
        lambda n: (
            f"fn {'g' * n}(x) = x\nfn f(x) = 1\nfn h(x) = {'g' * n}(x)\n"
            + _type("T", f"f({_each(n, lambda i: f'h({i})', ' + ')}) == 1")
        ),
    ),
    "integer captures inside each other": (
        1000,
        lambda n: _type("T", "s is " + _each(100, lambda i: f"{{a{i}: ") + '"1" ' * n + "in 0..9}" * 100),
    ),
    "parts repeated no times": (1000, lambda n: _type("T", "s is " + '("a" "b"*200)*0 ' * n)),
    "examples": (1000, lambda n: _type("T", "len(s) > 0") + _each(n, lambda i: f'  ok T("{i}")\n')),
}


@pytest.mark.parametrize("name", SCHEMAS)
def test_loading_a_schema_is_linear(name: str) -> None:
    """Loading takes time in proportion to the text and the load cost (spec §14), also in schemas of many small parts
    of two kinds, where looking through one kind for each of the other would be quadratic."""
    n, text = SCHEMAS[name]

    def loading(n: int) -> Callable[[], object]:
        schema = text(n)

        def load() -> None:
            try:
                compile_schema(schema)
            except haus.HausError as e:
                assert e.code in ("schema-too-large", "rule-too-large")

        return load

    assert_linear(n // 4, loading)


def test_a_long_doc_comment_is_linear() -> None:
    def compiling(n: int) -> Callable[[], object]:
        return lambda: parse_schema_file("// x\n" * n + "type T = Int")

    assert_linear(20_000, compiling)


def test_quoting_a_long_text_costs_what_is_shown() -> None:
    long = "\x01" * 16_000_000
    started = time.perf_counter()
    for _ in range(20):
        assert quote_for_message(long) == "\\u{1}" * 7 + "…"
    assert time.perf_counter() - started < 1


def test_decode_is_linear() -> None:
    s = compile_schema("type T = Array { a: Int, b: String, c: Maybe (Array Float64) }")

    def text(n: int) -> str:
        return joined(n, "[", "]", lambda i: f'{{ a: {i}, b: "x{i}", c: Some([1.5, {i}]) }}')

    assert_linear(1_000, lambda n: (lambda t: lambda: s["T"].parse(t))(text(n)))


@pytest.mark.parametrize("form", ["haus", "json"])
def test_many_small_records_of_a_wide_type_are_linear(form: str) -> None:
    """Spec §15: a record costs what is in it, not what its type lists: n records of a type with n fields."""

    def work(n: int) -> Callable[[], object]:
        fields = _each(n, lambda i: f"f{i}?: Int32", ", ")
        t = compile_schema(f"type T = Array < R {{ {fields} }} | S {{ {fields} }} >")["T"]
        value = t.parse(joined(n, "[", "]", lambda i: f"R {{ f{i}: {i} }}, S {{}}"))
        if form == "haus":
            encoded = t.encode(value)
            return lambda: (t.decode(encoded), t.encode(value))
        text = t.to_json(value)
        return lambda: (t.from_json(text), t.to_json(value))

    assert_linear(500, work)


def test_types_around_a_secret_are_found_in_linear_time() -> None:
    def work(n: int) -> Callable[[], object]:
        types = _each(n, lambda i: f"type T{i} = {{ a?: T{i + 1}, b?: Maybe T{i + 1} }}\n")
        text = types + f"type T{n} = {{ k: Secret String, back?: T0 }}"
        return lambda: compile_schema(text)

    assert_linear(500, work)


def test_copies_of_a_case_share_the_decoders_of_its_arguments() -> None:
    """Spec §14, "The work of loading": n variants that each copy a case of n arguments."""

    def work(n: int) -> Callable[[], object]:
        arguments = _each(n, lambda i: "Int32", " ")
        types = _each(n, lambda i: f"type S{i} = < ...V | B >\n")
        fields = _each(n, lambda i: f"f{i}: S{i}", ", ")
        text = f"type V = < A {arguments} >\n{types}type T = {{ k?: Secret Int32, {fields} }}"
        value = joined(n, "{ ", " }", lambda i: f"f{i}: B")
        return lambda: compile_schema(text)["T"].parse(value)

    assert_linear(250, work)


def test_a_chain_of_maybes_is_linear_and_takes_no_stack() -> None:
    """Which form of JSON each uses depends on the one inside it (spec §16.3)."""

    def work(n: int) -> Callable[[], object]:
        text = "type M0 = Int32\n" + _each(n, lambda i: f"type M{i + 1} = Maybe M{i}\n")

        def run() -> None:
            schema = compile_schema(text)
            for i in range(n, 0, -1):
                schema[f"M{i}"].to_json(Nothing())

        return run

    assert_linear(500, work)


FORMAT_CASES: dict[str, tuple[int, Callable[[int], str]]] = {
    "many keys": (5_000, lambda n: joined(n, "{ ", " }", lambda i: f'k{i}: "v{i}"')),
    "long line": (20_000, lambda n: joined(n, "[", "]", lambda i: str(i % 10))),
    "long string": (50_000, lambda n: '"' + "abc\\n\\u{1F600}é" * (n // 10) + '"'),
    "wide payload": (5_000, lambda n: joined(n, "P(", ")", lambda i: f"Q({i}, R)")),
    "deep nesting": (100, lambda n: "[" * n + "]" * n),
    "deep payloads": (100, lambda n: "Some(" * n + "1" + ")" * n),
    "deep payloads never on one line": (100, lambda n: "T(1, " * n + "{ a: 1 }" + ")" * n),
    "deep arrays never on one line": (60, lambda n: "T([1, " * n + "{ a: 1 }" + "])" * n),
    "deep record payloads": (60, lambda n: "T({ a: " * n + "1" + " })" * n),  # two levels each
    "many comments": (2_000, lambda n: joined(n, "[", "]", lambda i: f"/* {i} */ {i} // x\n\n")),
    "stream": (5_000, lambda n: "".join(f"{{ a: [{i}] }},\n" for i in range(n))),
    "long comments": (100, lambda n: "// " + "x" * (100 * n) + "\n/* " + "y\n" * (10 * n) + "*/ 1"),
}


@pytest.mark.parametrize("style", ["pretty", "compact", "minimised"])
@pytest.mark.parametrize("name", FORMAT_CASES)
def test_format_is_linear(name: str, style: haus.Style) -> None:
    """Formatting text takes time linear in the text. The pretty layout indents nothing here: with
    indentation, the text of deep nesting is itself quadratic in the depth."""
    n, text = FORMAT_CASES[name]

    def work(n: int) -> Callable[[], object]:
        t = text(n)
        return lambda: haus.format(t, style=style, indent=0, limits=DEEP)

    assert_linear(n, work)


@pytest.mark.parametrize("style", ["pretty", "compact", "minimised"])
def test_writing_is_linear(style: haus.Style) -> None:
    def record(n: int) -> Value:
        return Record({f"key {i}": String("a\tb") for i in range(n)})

    def nested(n: int) -> Value:
        """Up to 480 levels, as a parser with the largest depth limit reads them (spec §7)."""
        v: Value = Variant("Leaf", (haus.Number("1"),))
        for i in range(n):
            v = variant_unchecked("Some", (array_unchecked((v,)), haus.Number(str(i))))
        return v

    def writing(v: Value) -> Callable[[], object]:
        return lambda: haus.stringify(v, style=style, indent=0)

    assert_linear(5_000, lambda n: writing(record(n)))
    assert_linear(60, lambda n: writing(nested(n)))  # two levels each
