/**
 * The rule language's syntax (spec/rules.md §3): its definitions (`chars`,
 * `fn`, `pattern … [where …]`) and the rule after a type's definition
 * (`by "…"`, clauses, `ok`/`bad` examples). The schema file's parser
 * (schema-file.ts) reads the core's productions and hands these to
 * `ruleReader` where they start: one parser for the whole grammar.
 *
 * Blanks, comments and basic strings are the core's, read by the data parser,
 * with the core's error codes; an example is a haus value, read by the data
 * parser too. Patterns, expressions and binders nest at most 128 levels
 * (rules.md §7.6), so they are read on the call stack.
 */
import { codePoints, isDigit, isIdentChar, quoteText } from "../chars.js"
import { HausSyntaxError, START, type ErrorCode } from "../errors.js"
import { DEFAULT_LIMITS, Parser } from "../parser.js"
import type { Value } from "../value.js"
import { numberLiteral, type Literal, type TextLiteral } from "./literal.js"

/** A load check's error (rules.md §8.3): the place is the caller's, the definition being checked. */
export class RuleError extends Error {
  constructor(readonly code: "rule-invalid" | "rule-too-large" | "rule-example" | "schema-too-large" | "step-budget", message: string) {
    super(message)
  }
}

// ── the syntax tree ──────────────────────────────────────────

/** `group`, `paren`: written in parentheses. A literal in parentheses is no literal (rules.md §6.2). */
export type PatAst = (
  | { readonly k: "str"; readonly text: string }
  | { readonly k: "range"; readonly lo: string; readonly hi: string }
  | { readonly k: "ref"; readonly name: string }
  | { readonly k: "seq" | "alt"; readonly items: readonly PatAst[] }
  | { readonly k: "opt"; readonly p: PatAst }
  /** `star`: written `p*` (one node more than `p`), not `p*0..` (rules.md §7.3). */
  | { readonly k: "rep"; readonly p: PatAst; readonly min: number; readonly max: number | undefined; readonly star?: true; readonly reversed?: true }
  | { readonly k: "cap"; readonly name: string; readonly p: PatAst; readonly range: readonly [Expr, Expr] | undefined }
) & { readonly group?: true }

export type Expr = (
  | { readonly k: "lit"; readonly v: Literal }
  | { readonly k: "var"; readonly name: string }
  | { readonly k: "call"; readonly name: string; readonly args: readonly Expr[] }
  | { readonly k: "dflt"; readonly name: string; readonly v: Literal }
  /** A comparison: `==`, `!=`, `<`, `<=`, `>`, `>=`. */
  | { readonly k: "bin"; readonly op: string; readonly a: Expr; readonly b: Expr }
  /**
   * Operators of one precedence level in a row (`a + b - c`, `x and y and z`): left-associative, one node per
   * operator and no level, kept flat so that every pass loops over it, however long. `ops[i]` joins the value of
   * `xs[0..i]` with `xs[i + 1]`; at least one operator.
   */
  | { readonly k: "chain"; readonly xs: readonly Expr[]; readonly ops: readonly string[] }
  | { readonly k: "not" | "neg"; readonly a: Expr }
  | { readonly k: "if"; readonly c: Expr; readonly t: Expr; readonly e: Expr }
  | { readonly k: "inr"; readonly a: Expr; readonly lo: Expr; readonly hi: Expr }
  | { readonly k: "ins"; readonly a: Expr; readonly set: LiteralSet }
  | { readonly k: "is"; readonly name: string; readonly p: PatAst }
) & { readonly paren?: true }

/** The elements of `in { … }` as written; `id` is the same for sets of equal elements in the same order. */
export interface LiteralSet { readonly items: readonly Literal[]; readonly id: string }

/** A condition, with its `otherwise` message and the start of its text (for messages). */
export interface Cond { readonly e: Expr; readonly msg: string | undefined; readonly src: string }
/** What a clause's binder puts in an argument: a name, `_`, or the case of an inner closed variant. */
export type Sub = string | Binder
export interface Binder { readonly tag: string; readonly subs: readonly Sub[] }
/** `where Tag(…): conditions` (a case clause) or `where tag is PATTERN [otherwise "…"]` (a tag clause). */
export type Clause =
  | { readonly k: "case"; readonly binder: Binder; readonly conds: readonly Cond[] }
  | { readonly k: "tag"; readonly p: PatAst; readonly msg: string | undefined }
/** `ok VALUE` or `bad VALUE`: the value as the data parser read it, and its text. */
export interface Example { readonly ok: boolean; readonly value: Value; readonly text: string }
/** A type's rule: `by`, its clauses in source order, its examples. */
export interface Rule {
  readonly by: string
  readonly clauses: readonly Clause[]
  readonly examples: readonly Example[]
}
/** An item of a `chars` definition: one character, a range, or a character set. */
export type ClassItem = { readonly k: "char"; readonly s: string } | { readonly k: "range"; readonly lo: string; readonly hi: string } | { readonly k: "ref"; readonly name: string }
/** A definition of the rule language at the top level of a schema file, with where it starts. */
export type Definition = (
  | { readonly k: "class"; readonly name: string; readonly items: readonly ClassItem[] }
  | { readonly k: "fn"; readonly name: string; readonly params: readonly string[]; readonly body: Expr }
  | { readonly k: "pattern"; readonly name: string; readonly p: PatAst; readonly conds: readonly Cond[] }
) & { readonly pos: number }

// ── words ────────────────────────────────────────────────────

/** The words of the rule language (rules.md §3.1): they end a pattern and can't name anything, nor be type parameters. */
export const WORDS: ReadonlySet<string> = new Set([
  "type", "fn", "pattern", "chars", "where", "is", "otherwise", "in", "by", "ok", "bad", "tag",
  "if", "then", "else", "and", "or", "not", "div", "mod", "has", "len",
])
/** The built-in character sets: they can't name anything either, nor be type parameters. */
export const CLASS_NAMES: ReadonlySet<string> = new Set(["digit", "upper", "lower", "alpha", "alnum"])
/** The words that start a definition of the rule language at the top level of a schema file. */
export const DEFINITION_WORDS: ReadonlySet<string> = new Set(["chars", "fn", "pattern"])
const TOP = new Set(["type", "fn", "pattern", "chars"])
/** Not a word, and no name either (rules.md §3.1): it ends a pattern and a named pattern's conditions. */
const IMPORT = "import"
/** Levels of nesting of a pattern, an expression or a binder, as written (rules.md §7.6). */
const MAX_NESTING = 128
/** The characters of a number of the rule language, `_` counted (rules.md §3.2), as a number literal of the core (core §7). */
const MAX_NUMBER = 1000

/** The core's errors that keep their codes inside an example (rules.md §8.1); any other is `schema-syntax`. */
const EXAMPLE_CODES: ReadonlySet<ErrorCode> = new Set<ErrorCode>([
  "invalid-utf8", "stray-slash", "unterminated-comment", "lone-carriage-return", "control-character", "bidi-control",
  "unterminated-string", "string-line-break", "invalid-escape", "invalid-unicode-escape",
  "block-string-opening", "block-string-closing", "block-string-indent", "unterminated-block-string",
  "number-too-long", "exponent-too-large", "nesting-too-deep",
])

// ── tokens ───────────────────────────────────────────────────

/** A token, with where it starts and ends (some tokens may have no blank between them). A string that doesn't read carries its error. */
interface Token {
  readonly t: "id" | "num" | "str" | "op" | "end"
  readonly v: string
  readonly at: number
  readonly end: number
  readonly error?: HausSyntaxError
}

const OPS = ["..", "??", "==", "!=", "<=", ">=", "(", ")", "{", "}", "[", "]", "<", ">", ",", ":", "|", "?", "*", "=", "+", "-", "."]
const IDENT = /[A-Za-z_][A-Za-z0-9_]*/y
/** Digits with single `_` between them, and a fraction (rules.md §3.2); its value without the `_`. */
const NUMBER = /[0-9](?:_?[0-9])*(?:\.[0-9](?:_?[0-9])*)?/y

/** Fails with a schema file's error at an offset of its text. */
export type Fail = (code: ErrorCode, reason: string, pos: number) => never

/**
 * The tokens of the rule language from `pos`, read one at a time: the core's blanks and comments between them,
 * its basic strings. A string ends at its first unescaped quote: `"""a"` starts with `""`, never a block string
 * (rules.md §3.2).
 */
function tokens(text: string, data: Parser, fail: Fail) {
  const trivia = (p: number): number => {
    try {
      return data.triviaEnd(p)
    } catch (e) {
      if (e instanceof HausSyntaxError) fail(e.code, e.reason, e.offset)
      throw e
    }
  }
  const word = (re: RegExp, at: number) => ((re.lastIndex = at), re.exec(text)?.[0])
  return (p: number): Token => {
    const at = trivia(p)
    if (at >= text.length) return { t: "end", v: "", at, end: at }
    const c = text[at]!
    const id = word(IDENT, at)
    if (id !== undefined) return { t: "id", v: id, at, end: at + id.length }
    const num = word(NUMBER, at)
    if (num !== undefined) return { t: "num", v: num.replaceAll("_", ""), at, end: at + num.length }
    if (c === '"') {
      try {
        const { value, end } = data.basicStringAt(at)
        return { t: "str", v: value, at, end }
      } catch (e) {
        if (e instanceof HausSyntaxError) return { t: "str", v: "", at, end: at + 1, error: e }
        throw e
      }
    }
    // Any other character is a token of its own, an error only where the parser meets it.
    const op = OPS.find((o) => text.startsWith(o, at)) ?? String.fromCodePoint(text.codePointAt(at)!)
    return { t: "op", v: op, at, end: at + op.length }
  }
}

/**
 * The names a file defines with `chars`, `fn` and `pattern`, wherever they stand: no capture, parameter or binder
 * may take one (rules.md §3.1). Read from the tokens up to the first that doesn't read; the parser then reports
 * that one.
 */
export function definedNames(text: string): ReadonlySet<string> {
  const names = new Set<string>()
  if (!/\b(?:chars|fn|pattern)\b/.test(text)) return names
  const stop = (): never => {
    throw stop
  }
  const next = tokens(text, new Parser(text, START, DEFAULT_LIMITS), stop)
  try {
    let previous: Token | undefined
    for (let t = next(text.startsWith("\ufeff") ? 1 : 0); t.t !== "end"; t = next(t.end)) {
      if (t.t === "id" && previous?.t === "id" && DEFINITION_WORDS.has(previous.v)) names.add(t.v)
      previous = t
    }
  } catch (e) {
    if (e !== stop) throw e
  }
  return names
}

// ── the reader ───────────────────────────────────────────────

/** The grammar's precedence levels, loosest first: `or`, `and`, `not` and a comparison, `+` and `-`, `*`, `div` and `mod`. */
type Level = 0 | 1 | 2 | 3 | 4
const [OR, AND, NOT, SUM, TERM] = [0, 1, 2, 3, 4] as const

/**
 * The reader of a schema file's rule-language parts: `definition(pos)` reads a `chars`, `fn` or `pattern`
 * definition starting at `pos`, `rule(pos)` the rule starting with `by` at `pos`; each gives where it ends, for
 * the schema file's parser to go on from. `defined` are the file's `chars`, `fn` and `pattern` names.
 */
export function ruleReader(text: string, fail: Fail, defined: ReadonlySet<string>) {
  const data = new Parser(text, START, DEFAULT_LIMITS)
  const lexAt = tokens(text, data, fail)
  /** Tokens read ahead from `next`; `lastEnd` is the end of the last one taken (or of an example). */
  let buffer: Token[] = []
  let next = 0
  let lastEnd = 0
  let depth = 0

  const start = (pos: number) => {
    buffer = []
    next = pos
    lastEnd = pos
    depth = 0
  }
  const peek = (k = 0): Token => {
    while (buffer.length <= k) {
      const t = lexAt(next)
      buffer.push(t)
      next = t.t === "end" ? t.at : t.end
    }
    return buffer[k]!
  }
  const take = (): Token => {
    const t = peek()
    if (t.error) fail(t.error.code, t.error.reason, t.error.offset)
    buffer.shift()
    lastEnd = t.end
    return t
  }
  /** Back to reading at `pos`, dropping what was read ahead (after an example, which the data parser read). */
  const resume = (pos: number) => {
    buffer = []
    next = pos
    lastEnd = pos
  }
  const is = (v: string, k = 0) => peek(k).v === v && peek(k).t !== "str"
  const isWord = () => peek().t === "id" && WORDS.has(peek().v)
  const found = () => (peek().t === "end" ? "the end of the file" : `"${quoteText(peek().v)}"`)
  const syntax = (what: string): never => fail("schema-syntax", `${what}, found ${found()}`, peek().at)
  const eat = (v: string) => (is(v) ? take() : syntax(`expected ${v}`))
  const ident = () => (peek().t === "id" ? take().v : syntax("expected a name"))
  /** A name being defined or bound: not a word of the language, `import`, a built-in character set or `_`. */
  const fresh = () =>
    isWord() || is("_") || is(IMPORT) || (peek().t === "id" && CLASS_NAMES.has(peek().v))
      ? syntax("a word of the rule language, import, a built-in character set or _ can't be a name")
      : ident()
  /** A capture's, a parameter's or a binder's name: as `fresh`, and not a character set, pattern or function of the file. */
  const bound = () => (peek().t === "id" && defined.has(peek().v) ? syntax("a character set, pattern or function name can't name a capture, a parameter or a binder's argument") : fresh())
  const string = () => (peek().t === "str" ? take().v : syntax("expected a string"))
  const texts = new Map<string, TextLiteral>()
  /** A string literal: equal ones of the file are one object, so that comparing two takes no time (rules.md §7.2). */
  const textLiteral = (): TextLiteral => {
    const value = string()
    let known = texts.get(value)
    if (known === undefined) texts.set(value, (known = { k: "str", id: `"${texts.size}`, value, length: codePoints(value) }))
    return known
  }
  /**
   * A number of the rule language (rules.md §3.2): no leading zero, at most `MAX_NUMBER` characters as written, and
   * directly after it no letter, digit or `_`, nor a `.` that isn't `..`.
   */
  const number = (): string => {
    const t = peek()
    if (t.t !== "num") return syntax("expected a number")
    // No regular expression: compiling one takes more stack than may be left inside 128 parentheses.
    if (text[t.at] === "0" && (text[t.at + 1] === "_" || isDigit(text.charCodeAt(t.at + 1)))) syntax("a number has no leading zero")
    if (text[t.end] === "_" || (text[t.end] === "." && text[t.end + 1] !== ".")) syntax("a number is digits with single _ between them, and a fraction with a digit after the '.'")
    if (isIdentChar(text.charCodeAt(t.end))) syntax("a blank must stand between a number and a word")
    if (t.end - t.at > MAX_NUMBER) fail("number-too-long", `a number of more than ${MAX_NUMBER} characters`, t.at)
    return take().v
  }
  const nat = (): bigint => (peek().t === "num" && peek().v.includes(".") ? syntax("a count takes no fraction") : BigInt(number()))
  /** A count of a pattern as a number. One beyond 2^53 is as good as 2^53 − 1: either costs more than any schema may (`sizeOf`). */
  const count = (n: bigint): number => Math.min(Number(n), Number.MAX_SAFE_INTEGER)
  /** The next token follows the last one without a blank. */
  const touching = () => lastEnd === peek().at
  /** One level of nesting: groups, captures, parentheses, call arguments, `not`, unary `-`, `if` (rules.md §7.6). */
  const enter = (): void => {
    if (++depth > MAX_NESTING) fail("rule-too-large", `nesting deeper than ${MAX_NESTING} levels`, peek().at)
  }
  const leave = <T>(v: T): T => (depth--, v)

  // ── patterns ──
  // Alternatives, sequences and counts are loops: only what is written inside brackets recurses.
  const pattern = (): PatAst => {
    const alts: PatAst[] = []
    for (;;) {
      const items: PatAst[] = []
      for (;;) {
        items.push(postfix(primary()))
        if (!startsPrim()) break
        if (touching()) syntax("a blank must stand between two parts of a pattern")
      }
      alts.push(items.length === 1 ? items[0]! : { k: "seq", items })
      if (!is("|")) return alts.length === 1 ? alts[0]! : { k: "alt", items: alts }
      take()
    }
  }
  /** A character set or named pattern (`pname ::= [a-z_] …`): not `_`, a word, or `import`, so a pattern ends at an import; an uppercase word (a tag) is no pname. */
  const isPname = () => peek().t === "id" && /^[a-z_]/.test(peek().v) && !isWord() && !is("_") && !is(IMPORT)
  const startsPrim = () => peek().t === "str" || is("(") || is("{") || isPname()
  /** `p?`, `p*`, `p*n`, `p*n..m`, `p*n..`: written without blanks. */
  const postfix = (p: PatAst): PatAst => {
    if ((is("?") || is("*")) && !touching()) syntax("no blank before ? or *")
    if (is("?")) return take(), { k: "opt", p }
    if (!is("*")) return p
    take()
    if (peek().t !== "num" || !touching()) return { k: "rep", p, min: 0, max: undefined, star: true }
    const min = nat()
    if (!is("..") || !touching()) return { k: "rep", p, min: count(min), max: count(min) }
    take()
    if (peek().t !== "num" || !touching()) return { k: "rep", p, min: count(min), max: undefined }
    const max = nat()
    return { k: "rep", p, min: count(min), max: count(max), ...(max < min ? { reversed: true } : {}) }
  }
  /** `"a".."f"`, written without blanks, after its first string. */
  const range = (lo: string): { readonly k: "range"; readonly lo: string; readonly hi: string } => {
    take()
    if (peek().t !== "str" || !touching()) syntax('a range is written "a".."f", without blanks')
    return { k: "range", lo, hi: string() }
  }
  const primary = (): PatAst => {
    if (peek().t === "str") {
      const lo = string()
      return is("..") && touching() ? range(lo) : { k: "str", text: lo }
    }
    if (is("(")) {
      take()
      enter()
      const p = leave(pattern())
      eat(")")
      return { ...p, group: true }
    }
    if (is("{")) {
      take()
      enter()
      const name = bound()
      eat(":")
      const p = pattern()
      const ends = is("in") ? [(take(), sum()), (eat(".."), sum())] as const : undefined
      eat("}")
      return leave({ k: "cap", name, p, range: ends })
    }
    if (!startsPrim()) syntax("expected a pattern")
    return { k: "ref", name: ident() }
  }

  // ── expressions ──
  // One function for each level of precedence (rules.md §3.3), its operators a loop: only what is written inside
  // brackets, `not`, `-` and `if` recurse.
  const expr = (): Expr => {
    if (!is("if")) return disjunction()
    take()
    enter()
    const c = expr()
    eat("then")
    const t = expr()
    eat("else")
    return leave({ k: "if", c, t, e: expr() })
  }
  /** One precedence level: its operands and operators in a flat chain (a single operand stands alone). */
  const chain = (ops: readonly string[], operand: () => Expr): Expr => {
    const xs = [operand()]
    const seen: string[] = []
    while (ops.some((o) => is(o))) {
      seen.push(take().v)
      xs.push(operand())
    }
    return seen.length === 0 ? xs[0]! : { k: "chain", xs, ops: seen }
  }
  const disjunction = (): Expr => chain(["or"], conjunction)
  const conjunction = (): Expr => chain(["and"], negation)
  const negation = (): Expr => {
    if (!is("not")) return comparison()
    take()
    enter()
    return leave({ k: "not", a: negation() })
  }
  const sum = (): Expr => chain(["+", "-"], term)
  const term = (): Expr => chain(["*", "div", "mod"], unary)
  const comparison = (): Expr => {
    const a = sum()
    if (["==", "!=", "<", "<=", ">", ">="].some((o) => is(o))) return { k: "bin", op: take().v, a, b: sum() }
    if (!is("in")) return a
    take()
    if (!is("{")) return { k: "inr", a, lo: sum(), hi: (eat(".."), sum()) }
    take()
    const items = [literal()]
    while (is(",")) {
      take()
      items.push(literal())
    }
    eat("}")
    return { k: "ins", a, set: { items, id: items.map((x) => x.id).join() } }
  }
  const unary = (): Expr => {
    if (is("-")) {
      take()
      // `-5` is a literal, also with blanks between, and no level; `-x` and `-(5)` are a unary minus (rules.md §6.2).
      if (peek().t === "num") return { k: "lit", v: numberLiteral(number(), true) }
      enter()
      return leave({ k: "neg", a: unary() })
    }
    if (peek().t === "num") return { k: "lit", v: numberLiteral(number()) }
    if (peek().t === "str") return { k: "lit", v: textLiteral() }
    if (is("(")) {
      take()
      enter()
      const e = leave(expr())
      eat(")")
      return { ...e, paren: true }
    }
    // `has` and `len` stand only as calls; any other word of the language or built-in character set is no name here either.
    const builtin = (is("has") || is("len")) && is("(", 1)
    const name = builtin ? ident() : fresh()
    if (is("(")) {
      take()
      enter()
      const args: Expr[] = []
      if (!is(")")) {
        args.push(expr())
        while (is(",")) {
          take()
          args.push(expr())
        }
      }
      eat(")")
      return leave({ k: "call", name, args })
    }
    if (!is("??")) return { k: "var", name }
    take()
    return { k: "dflt", name, v: literal() }
  }
  /** An element of a set, or the default after `??`; a negative literal is one token there, `-5` (rules.md §3.2). */
  const literal = (): Literal => {
    if (peek().t === "str") return textLiteral()
    if (!is("-")) return numberLiteral(number())
    take()
    if (peek().t !== "num" || !touching()) syntax("a negative literal is written -5, without a blank")
    return numberLiteral(number(), true)
  }

  // ── conditions, binders, examples ──
  const cond = (): Cond => {
    const from = peek().at
    const isCond = peek().t === "id" && is("is", 1)
    const e: Expr = isCond ? { k: "is", name: fresh(), p: (take(), pattern()) } : expr()
    const to = lastEnd
    const msg = is("otherwise") ? (take(), string()) : undefined
    return { e, msg, src: text.slice(from, Math.min(to, from + 80)).trim().replace(/\s+/g, " ") }
  }
  /** Conditions separated by commas, a trailing comma allowed before what ends them (rules.md §3.3). */
  const conds = (): Cond[] => {
    const cs = [cond()]
    while (is(",")) {
      take()
      if (peek().t === "end" || is("@") || (peek().t === "id" && (TOP.has(peek().v) || is(IMPORT) || is("ok") || is("bad") || is("where")))) break
      cs.push(cond())
    }
    return cs
  }
  const binder = (): Binder => {
    const tag = ident()
    if (!is("(")) return { tag, subs: [] }
    take()
    const arg = (): Sub => {
      if (is("_")) return (take(), "_")
      if (peek().t === "id" && is("(", 1)) {
        enter()
        return leave(binder())
      }
      return bound()
    }
    const subs = [arg()]
    while (is(",")) {
      take()
      subs.push(arg())
    }
    eat(")")
    return { tag, subs }
  }
  /** `ok VALUE, …` / `bad VALUE, …`: each value one example; no comma after the last (rules.md §3.3, §4.4). */
  const examples = (): Example[] => {
    const ok = take().v === "ok"
    const list = [example(ok)]
    while (is(",")) {
      take()
      if (peek().t === "end" || is(",") || is("@") || isWord() || is(IMPORT)) syntax("expected a value after the comma (no comma after an example's last value)")
      list.push(example(ok))
    }
    return list
  }
  /** One example's haus value, read by the data parser (core §7's default limits). */
  const example = (ok: boolean): Example => {
    const from = peek().at
    try {
      const { value, end } = data.valueAt(from)
      resume(end)
      return { ok, value, text: text.slice(from, end) }
    } catch (e) {
      if (!(e instanceof HausSyntaxError)) throw e
      return fail(EXAMPLE_CODES.has(e.code) ? e.code : "schema-syntax", `an example must be one haus value: ${e.reason}`, e.offset)
    }
  }
  const classItem = (): ClassItem => {
    if (peek().t !== "str") return isPname() ? { k: "ref", name: ident() } : syntax("expected a character, a range or a character set")
    const lo = string()
    return is("..") && touching() ? range(lo) : { k: "char", s: lo }
  }

  return {
    /** `chars …`, `fn …` or `pattern …` at `pos` (its word): the definition, and where it ends. */
    definition(pos: number): { readonly definition: Definition; readonly end: number } {
      start(pos)
      const kw = take().v
      const done = (definition: Definition) => ({ definition, end: lastEnd })
      if (kw === "chars") {
        const name = fresh()
        eat("=")
        const items = [classItem()]
        while (is("|")) {
          take()
          items.push(classItem())
        }
        return done({ k: "class", name, items, pos })
      }
      if (kw === "fn") {
        const name = fresh()
        eat("(")
        const params: string[] = []
        if (!is(")")) {
          params.push(bound())
          while (is(",")) {
            take()
            params.push(bound())
          }
        }
        eat(")")
        eat("=")
        return done({ k: "fn", name, params, body: expr(), pos })
      }
      const name = fresh()
      eat("=")
      const p = pattern()
      return done({ k: "pattern", name, p, conds: is("where") ? (take(), conds()) : [], pos })
    },
    /** The rule at `pos` (its `by`): `by`, the clauses, the examples (at least one), and where it ends. */
    rule(pos: number): { readonly rule: Rule; readonly end: number } {
      start(pos)
      take()
      const by = string()
      const clauses: Clause[] = []
      while (is("where")) {
        take()
        if (is("tag") && is("is", 1)) {
          take()
          take()
          const p = pattern()
          clauses.push({ k: "tag", p, msg: is("otherwise") ? (take(), string()) : undefined })
        } else {
          const b = binder()
          eat(":")
          clauses.push({ k: "case", binder: b, conds: conds() })
        }
      }
      if (!is("ok") && !is("bad")) syntax("a rule ends with its examples (ok …, bad …)")
      const list: Example[] = []
      while (is("ok") || is("bad")) for (const x of examples()) list.push(x)
      return { rule: { by, clauses, examples: list }, end: lastEnd }
    },
  }
}
