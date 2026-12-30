/** Complete lists of the rule language: patterns, each with every short text, and conditions, each with a few values. */
import { Array, Option, Result } from "effect"
import { write } from "./derivation.ts"
import { type Complete, derivations, map } from "./list.ts"
import { withOneMistake } from "./mistakes.ts"
import { read } from "./read.ts"
import { refusedWith, type RuleCase, textsOf, type Tried, typeWith } from "./rule-case.ts"
import { joined, signs } from "./tokens.ts"
import type { Grammar } from "./w3c.ts"
import { type Words, withWords } from "./words.ts"

/** One place in a file of rules, and all that the grammar lets stand there. */
interface Place {
  readonly start: string
  readonly words: Words
  readonly file: (text: string) => string
  readonly cases: ReadonlyArray<Tried>
}

const PATTERNS = (longest: number): Place => ({
  start: "pattern",
  words: withWords({
    basic_string: ['"a"', '"1"'],
    pname: ["digit", "p"],
    name: ["x", "y"],
    nat: ["0", "2"],
    // The ends of a capture's range. Calculations with edge numbers are in ./operators.ts.
    sum: ["0", "9"],
  }),
  // `p` has a capture and a condition of its own: it may not be repeated.
  file: (text) => `pattern p = {z: "a"}? "1" where has(z) otherwise "z"\n\n${typeWith("String", "s", [`s is ${text}`], '""')}`,
  cases: Array.map(textsOf(["a", "1"], longest), (s) => ({ type: "T", s })),
})

/** `n` is a number, `s` a text, `x` a capture that may be absent, and `f` a function that `U` calls, so that it is never unused. */
const CONDITIONS: Place = {
  start: "cond",
  words: withWords({ name: ["n", "s", "x", "f"], decnum: ["1"], basic_string: ['"a"'], pattern: ['"a"'] }),
  file: (text) =>
    `fn f(y) = y\n\ntype U = closed < U Int32 >\n  by "test"\n  where U(m): f(m) == m\n  ok U(1)\n  bad U(1)\n\n${typeWith("Int32 String", "n, s", ['s is {x: "a"}? "b"* otherwise "is"', text], '1, ""')}`,
  cases: Array.cartesianWith(["-1", "0", "1", "2"], ['""', '"a"', '"b"'], (n, s) => ({ type: "=T", s: `T(${n}, ${s})` })),
}

const inFile = (place: Place, text: string): RuleCase => ({ text: place.file(text), cases: place.cases, expect: Option.none(), derivation: Option.none() })

const all = (grammar: Grammar, place: Place, gap: string): Complete<RuleCase> =>
  map(derivations(grammar, place.words)(place.start), (derivation) => ({ ...inFile(place, write(gap)(derivation)), derivation: Option.some(derivation) }))
/** For places where the rest of the file takes ways of its own: the coverage table reads the whole file. */
const allRead = (grammar: Grammar, place: Place): Complete<RuleCase> => map(all(grammar, place, " "), (c) => ({ ...c, derivation: Option.none() }))

/** Each with one mistake. Where the tokens no longer follow the grammar the file has to be refused for that; else Lean says. */
const broken = (grammar: Grammar, place: Place): Complete<RuleCase> => {
  // In a short rule and not by itself: a comma after a condition starts another one, or ends the clause.
  const reading = read(grammar, "rule")
  const inRule = (text: string): string => `by "" where T(s): s is ${place.start === "pattern" ? "" : '"", '}${text}\nok T bad T`
  const letters = [...signs(grammar, place.start), ...Array.dedupe(Array.flatten(Array.getSomes(Array.map(["basic_string", "name", "pname", "decnum", "nat"], (of) => Option.fromUndefinedOr(place.words[of])))))]
  return withOneMistake<RuleCase>(derivations(grammar, place.words)(place.start), Array.append(letters, "nobody"), (tokens) => ({
    ...inFile(place, joined(tokens)),
    expect: Result.match(reading(inRule(joined(tokens))), { onFailure: () => Option.some(refusedWith("schema-syntax")), onSuccess: () => Option.none() }),
  }))
}

/** Patterns, each with every text of up to `longest` letters. */
export const patterns = (grammar: Grammar, longest: number, gap = " "): Complete<RuleCase> => all(grammar, PATTERNS(longest), gap)
export const brokenPatterns = (grammar: Grammar): Complete<RuleCase> => broken(grammar, PATTERNS(1))
export const conditions = (grammar: Grammar, gap = " "): Complete<RuleCase> => all(grammar, CONDITIONS, gap)
export const brokenConditions = (grammar: Grammar): Complete<RuleCase> => broken(grammar, CONDITIONS)

/** A rule, whole: by a tag clause or a case clause, with binders and examples. */
const RULE: Place = {
  start: "rule",
  words: withWords({ basic_string: ['"b"'], tag: ["T"], name: ["n"], cond: ["n > 0"], pattern: ["upper"], value: ["T(1)"] }),
  file: (text) => `type T = < T Int32 >\n  ${text}\n`,
  cases: Array.map(["T(1)", "T(0)", "T", "Tt"], (s) => ({ type: "=T", s })),
}
const CALL = typeWith("String", "s", ["f(1) == 1"], '""')
const FUNCTION: Place = {
  start: "fndef",
  words: withWords({ name: ["f", "y"], expr: ["1", "y"] }),
  file: (text) => `${text}\n\n${CALL}`,
  cases: [{ type: "T", s: "" }],
}
const NAMED_PATTERN: Place = {
  start: "patdef",
  words: withWords({ name: ["p"], pattern: ['{x: "a"}', "p"], cond: ["1 > 0", "has(x)", '"a" == "b"'] }),
  file: (text) => `${text}\n\n${typeWith("String", "s", ["s is p"], '""')}`,
  cases: Array.map(["", "a", "b"], (s) => ({ type: "T", s })),
}
const CHARACTER_SET: Place = {
  start: "charsdef",
  words: withWords({ name: ["c"], pname: ["digit", "c"], basic_string: ['"a"', '"z"', '""'] }),
  file: (text) => `${text}\n\n${typeWith("String", "s", ["s is c"], '""')}`,
  cases: Array.map(["", "a", "b", "z", "1", "aa"], (s) => ({ type: "T", s })),
}
/** The definitions of a file of rules, each by itself and in use: a rule takes ten tokens at least, the others up to eight. */
export const definitions = (grammar: Grammar) => ({
  rule: allRead(grammar, RULE),
  function: allRead(grammar, FUNCTION),
  pattern: allRead(grammar, NAMED_PATTERN),
  chars: allRead(grammar, CHARACTER_SET),
})

/** Longer than any list goes: what needs many tokens to be there once. */
export const moreRules: ReadonlyArray<RuleCase> = [{
  text: `chars hex = digit | "a".."f"\n\nfn largest(a, b) = if a > b then a else b\n\n${typeWith("String", "s", [
    's is {x: hex*1_0..1_1}? "." {y: digit*1..2 in 0..1_0 + 5}',
    'largest(len(s), 1_000) == 1_000 otherwise "long"',
    "len(s) in 0..1_00",
    'not (y in {1, 2, 3_0}) or has(x) and (x ?? "") in {"", "aaaaaaaaaa"}',
  ], '""')}`,
  cases: Array.map([".0", ".1", ".15", ".16", "aaaaaaaaaa.2", "0123456789a.30"], (s) => ({ type: "T", s })),
  expect: Option.none(),
  derivation: Option.none(),
}, {
  // The blank that must stand between two parts of a pattern, in every form.
  text: typeWith("String", "s", ['s is "a" "b"\n"c"/**/"d" /**/ \t// e\n"f"'], '""'),
  cases: Array.map(["abcdf", "abcd", "ab"], (s) => ({ type: "T", s })),
  expect: Option.none(),
  derivation: Option.none(),
}, {
  text: typeWith("Decimal", "d", ["d != 1_0.2_5", "d in {0.5, 1_1.0}", "d in 0.25..2_0"], "1"),
  cases: Array.map(["0.5", "10.25", "11", "0.50"], (d) => ({ type: "=T", s: `T(${d})` })),
  expect: Option.none(),
  derivation: Option.none(),
}]
