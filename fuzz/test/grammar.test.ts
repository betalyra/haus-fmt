/** The grammar as data, reading with it, and the counts of the complete lists. */
import { assert, describe, it } from "@effect/vitest"
import { Array, Iterable, Option, Record, Result, Schema, String } from "effect"
import { rowsOf, write } from "../src/grammar/derivation.ts"
import { fits, isRight, type TextCase } from "../src/grammar/expected.ts"
import { anyTokens, brokenTexts, hausTexts, rightWords, wrongWords } from "../src/grammar/haus-texts.ts"
import { type Complete, derivations, ofSize, share, sizeUpTo, upTo } from "../src/grammar/list.ts"
import { read } from "../src/grammar/read.ts"
import { conditions, patterns } from "../src/grammar/rule-lists.ts"
import { brokenTypes, schemaTypes, wrongFiles } from "../src/grammar/schema-types.ts"
import { LOOKED_FOR, typeErrors } from "../src/grammar/type-errors.ts"
import { readGrammar } from "../src/grammar/w3c.ts"
import { CONDITIONS, unexplained, withWords } from "../src/grammar/words.ts"
import { grammar, grammarText } from "./spec.ts"

const counts = <A>(list: Complete<A>, from: number, to: number) => Array.map(Array.range(from, to), (n) => sizeUpTo(list, n))
const all = <A>(list: Complete<A>, tokens: number) => Array.fromIterable(upTo(list, tokens))
const codesOf = (c: TextCase) => (c.expected._tag === "Wrong" ? c.expected.codes : [])

describe("the grammar as data", () => {
  it("has each definition, and none twice", () => {
    assert.strictEqual(Record.size(grammar), 86)
    assert.deepStrictEqual(readGrammar('a ::= "x" b ::= "y" a ::= "z"'), Result.fail({ near: "a ::=" }))
  })
  it("has each definition that the code names: a new name there would quietly find nothing", () => {
    const named = [...LOOKED_FOR, ...Array.flatMap(CONDITIONS, (c) => [c.of, ...(c.inside === undefined ? [] : [c.inside])])]
    assert.deepStrictEqual(Array.filter(named, (name) => !Record.has(grammar, name)), [])
  })
  it("says of each definition how to write it: a new one needs tokens, or words in words.ts", () => {
    assert.deepStrictEqual(unexplained(grammar), [])
    const changed = (from: string, to: string) => unexplained(Result.getOrThrow(readGrammar(String.replace(from, to)(grammarText))))
    assert.deepStrictEqual(changed("atom        ::= type_name", "atom ::= [%#] type_name"), ["atom"])
    assert.deepStrictEqual(changed("ident       ::=", 'lost ::= "x"\nident ::='), ["lost"])
  })
  it("says where a text isn't in the notation", () => {
    assert.deepStrictEqual(readGrammar('a ::= "x" ( b'), Result.fail({ near: "b" }))
    assert.isTrue(Result.isFailure(readGrammar('a ::= ) "x"')))
  })
})

describe("reading", () => {
  const file = read(grammar, "file")
  const schema = read(grammar, "schema_file")
  it("keeps to what stands in the grammar's comments", () => {
    const right = ["\uFEFF1", "/* a /* b */ c */", "// x ]", "A \t{}", '["""\n"""]', "1/**/", "[1,]", '"\\u{10FFFF}\\u{D7FF}"']
    const wrong = ["007", "1.", "/* a /*/", "/* a */ b */", "// x\r1", "A\n(1)", "A()", "1 2", '{"""\n""": 1}', '"""\na"""b"""', "[1-2]", '"\\u{D800}"', '"\\u{110000}"']
    assert.deepStrictEqual(Array.filter(right, (t) => Result.isFailure(file(t))), [])
    assert.deepStrictEqual(Array.filter(wrong, (t) => Result.isSuccess(file(t))), [])
  })
  it("knows a word from the start of a longer one", () => {
    const rule = (condition: string) => `type T = < A Int32 > by "x" where A(n): ${condition} ok A(1) bad A(0)`
    assert.isTrue(Result.isSuccess(schema(rule("n in 0..5 otherwise \"m\""))))
    assert.isTrue(Result.isFailure(schema(rule("n in 0..5otherwise \"m\""))))
    assert.isTrue(Result.isFailure(schema(rule("2in 0..5"))))
    assert.isTrue(Result.isSuccess(schema(rule("index == 1"))))
    assert.isTrue(Result.isFailure(schema(rule("n in 0.. 1."))))
    assert.isTrue(Result.isFailure(schema(rule("in == 1"))))
    // 1_a is no count followed by the pattern _a.
    assert.isTrue(Result.isFailure(schema(rule("s is digit*1_a"))))
    assert.isTrue(Result.isSuccess(schema(rule("s is digit*1 _a"))))
    assert.isTrue(Result.isFailure(schema(rule('A is "a" ?'))))
    // Two parts of a pattern stand apart.
    const tag = (pattern: string) => `type T = < > by "x" where tag is ${pattern} ok A bad B`
    assert.deepStrictEqual(Array.filter(['"" "A"', '""/**/"A"', '("A"|"B")', '"A"\n(upper)'], (p) => Result.isFailure(schema(tag(p)))), [])
    assert.deepStrictEqual(Array.filter(['"""A"', '"A"upper', 'upper"A"', 'upper("A")', '("A")("B")', '"A"?"B"', '{a: "A"}"B"'], (p) => Result.isSuccess(schema(tag(p)))), [])
  })
  it("wants the imports first, and a case after a bar", () => {
    assert.isTrue(Result.isSuccess(schema("import std/time (Date) import ./a (A) type T = < | A >")))
    assert.isTrue(Result.isFailure(schema("type T = A import ./a (A)")))
    assert.isTrue(Result.isFailure(schema("type T = < | >")))
  })
  it("says where a text goes wrong, and what could have stood there", () => {
    const miss = Result.getOrThrow(Result.flip(file("{ a 1 }")))
    assert.deepStrictEqual(miss, { at: 4, wanted: [":"] })
  })
  it("reads right words of every kind", () => assert.deepStrictEqual(Array.filter(rightWords, (c) => Result.isFailure(file(c.text))), []))
})

describe("complete lists", () => {
  it("has the counts that the plan's prototype had, with its words", () => {
    const value = derivations(grammar, withWords({ basic_string: ['"a"', '"b"'], block_string: [] }))("value")
    assert.deepStrictEqual(counts(value, 4, 10), [29, 106, 288, 856, 2370, 8684, 27610])
    assert.deepStrictEqual(counts(patterns(grammar, 1), 4, 7), [1260, 8548, 58644, 406892])
  })
  it("has these counts: a change here is a change of what the fuzzer tries", () => {
    assert.deepStrictEqual(counts(hausTexts(grammar), 0, 10), [1, 7, 15, 60, 141, 554, 1509, 5715, 17047, 63288, 201755])
    assert.deepStrictEqual(counts(anyTokens(grammar), 0, 5), [1, 18, 307, 5220, 88741, 1508598])
    assert.deepStrictEqual(counts(schemaTypes(grammar), 1, 7), [6, 38, 238, 1548, 10384, 71544, 503482])
    assert.deepStrictEqual(counts(conditions(grammar), 1, 6), [6, 18, 534, 2138, 38592, 197062])
    assert.deepStrictEqual(counts(brokenTexts(grammar), 1, 5), [120, 440, 3140, 9620, 50920])
  })
  it("every entry is there once, and in the same place each time", () => {
    const list = hausTexts(grammar)
    const texts = Array.map(all(list, 6), (c) => c.text)
    assert.strictEqual(Array.dedupe(texts).length, sizeUpTo(list, 6))
    assert.deepStrictEqual(Array.map(all(list, 6), (c) => c.text), texts)
    assert.deepStrictEqual(Array.map(Array.makeBy(list.size(5), (i) => list.at(5, i).text), (t) => t), Array.map(Array.fromIterable(ofSize(list, 5)), (c) => c.text))
  })
  it("shares are the whole list, once", () => {
    const entries = Array.range(1, 20)
    assert.deepStrictEqual(Array.flatMap([0, 1, 2], (k) => Array.fromIterable(share(3, k)(entries))).length, 20)
    assert.deepStrictEqual(Array.fromIterable(share(3, 4)(entries)), [2, 5, 8, 11, 14, 17, 20])
  })
  it("a large list isn't made to take its first entries", () =>
    assert.strictEqual(Array.fromIterable(Iterable.take(ofSize(schemaTypes(grammar), 12), 3)).length, 3))
})

describe("made and read are the same", () => {
  const [blanks, needed] = [read(grammar, "ws"), read(grammar, "ws1")]
  const rowsOfBlank = (blank: string) => [...rowsOf(Result.getOrThrow(blanks(blank))), ...rowsOf(Result.getOrElse(needed(blank), () => []))]
  const same = (start: string, words = withWords({})) => {
    const [list, reading] = [derivations(grammar, words)(start), read(grammar, start)]
    return (tokens: number, index: number, gap: string) => {
      const size = list.size(tokens)
      if (size === 0) return true
      const made = list.at(tokens, index % size)
      return Result.match(reading(write(gap)(made)), {
        onFailure: () => false,
        onSuccess: (found) => {
          const lost = Array.difference(rowsOf(made), rowsOf(found))
          // What the blanks look like is known only when a text is written.
          const fresh = Array.difference(rowsOf(found), [...rowsOf(made), ...Array.flatMap(["", " ", gap], rowsOfBlank)])
          return Array.isReadonlyArrayEmpty(lost) && Array.every(fresh, (row) => /^variant: (?:no|some) \[/.test(row))
        },
      })
    }
  }
  const Tokens = Schema.Int.check(Schema.isBetween({ minimum: 0, maximum: 12 }))
  const Index = Schema.Int.check(Schema.isBetween({ minimum: 0, maximum: 2 ** 40 }))
  const Gap = Schema.Literals(["", " ", "\n", "/**/", " // x\n"])
  const [haus, type, pattern, condition] = [same("file"), same("type"), same("pattern"), same("cond")]
  it.prop("haus texts", [Tokens, Index, Gap], ([n, i, gap]) => haus(n, i, gap))
  it.prop("types", [Tokens, Index, Gap], ([n, i, gap]) => type(n, i, gap))
  it.prop("patterns", [Tokens, Index, Gap], ([n, i, gap]) => pattern(n, i, gap))
  it.prop("conditions", [Tokens, Index, Gap], ([n, i, gap]) => condition(n, i, gap))
})

describe("what is expected", () => {
  it("of a text, by its first mistake", () => {
    const codes = Record.fromIterableWith(all(anyTokens(grammar), 3), (c) => [c.text, codesOf(c)])
    assert.deepStrictEqual(codes["{ a"], ["missing-colon"])
    assert.deepStrictEqual(codes["{ A"], ["uppercase-key"])
    assert.deepStrictEqual(codes["A \n ("], ["payload-newline"])
    assert.deepStrictEqual(codes["A ( )"], ["empty-payload"])
    assert.deepStrictEqual(codes["[ 1 }"], ["unexpected-closer"])
    assert.deepStrictEqual(codes["[ 1 ]"], [])
  })
  it("a key twice is wrong, though the grammar takes it", () => {
    const twice = Iterable.filter(ofSize(hausTexts(grammar), 9), (c) => !isRight(c))
    assert.deepStrictEqual(Array.dedupe(Array.flatMap(Array.fromIterable(twice), codesOf)), ["duplicate-key"])
  })
  it("of a type, by the rules of §14", () => {
    const codes = Record.fromIterableWith(all(schemaTypes(grammar), 5), (c) => [String.split("type T")(c.text)[1] ?? "", codesOf(c)])
    assert.deepStrictEqual(codes[" = T\n"], ["unguarded-recursion"])
    assert.deepStrictEqual(codes[" = Int Int\n"], ["wrong-arity"])
    assert.deepStrictEqual(codes[" = closed < >\n"], ["closed-empty-variant"])
    assert.deepStrictEqual(codes[" = < A | A >\n"], ["duplicate-tag"])
    assert.deepStrictEqual(codes[" = < A | B >\n"], [])
    assert.deepStrictEqual(codes[" = < ...R >\n"], ["invalid-spread"])
    assert.deepStrictEqual(codes[" a = Maybe a\n"], [])
  })
  it("of a record's fields, its own and copied ones", () => {
    const errors = (type: string) => Result.getOrThrow(Result.map(read(grammar, "type")(type), typeErrors({ names: { Int: { arity: 0 }, R: { arity: 0, fields: ["a"] } }, self: "T", params: [] })))
    assert.deepStrictEqual(errors("{ a : Int , b : Int , ...R }"), ["duplicate-field"])
    assert.deepStrictEqual(errors("{ a : Int , a ? : Int }"), ["duplicate-field"])
    assert.deepStrictEqual(errors("{ ...R , ...R }"), ["duplicate-field"])
    assert.deepStrictEqual(errors("{ b : { a : Int } , ...R }"), [])
  })
  it("of each edit, which says what it did", () => {
    const edits = Array.filter(all(brokenTexts(grammar), 1), (c) => String.startsWith('"1"')(c.mistake ?? ""))
    assert.deepStrictEqual(Array.map(Array.take(edits, 4), (c) => [c.mistake, c.text, ...codesOf(c)]), [
      ['"1" left out', ""],
      ['"1" doubled', "1 1", "missing-comma"],
      ['"1" after its neighbour', "1"],
      ['"1" exchanged for ","', ",", "expected-value"],
    ])
  })
  it("exactly one code for one mistake", () => {
    const wrong = [...all(brokenTexts(grammar), 4), ...all(wrongWords(grammar), 4), ...wrongFiles]
    assert.deepStrictEqual(Array.filter(wrong, (c) => !isRight(c) && codesOf(c).length !== 1), [])
    // In a type a mistake can make a second one: `Maybe Int` without its first word is right, `R` doubled has two readings.
    assert.isAbove(Array.countBy(all(brokenTypes(grammar), 4), (c) => codesOf(c).length === 1), 4000)
  })
  it("fits only the answer that it names", () => {
    const [right] = all(hausTexts(grammar), 1)
    const wrong = wrongFiles[0]
    assert.isTrue(right !== undefined && fits(right.expected, Option.none()) && !fits(right.expected, Option.some("missing-comma")))
    assert.isTrue(wrong !== undefined && fits(wrong.expected, Option.some("duplicate-type")) && !fits(wrong.expected, Option.none()) && !fits(wrong.expected, Option.some("other")))
  })
})
